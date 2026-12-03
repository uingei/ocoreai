// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Bidirectional MCP client + server pair. A tool call takes the local
/// ToolRegistry first (zero hops), fans out to external servers on a local miss,
/// caches results (`MCPCallCache`), and external server lifecycle is owned here.
/// Actor-isolated; every state change goes through the mailbox.

import CryptoKit
import Foundation
import Logging

// MARK: - External endpoint

/// Connection info for one external MCP server.
public struct MCPEndpoint: Codable, Sendable {
    /// Unique server name.
    public let name: String

    /// stdio command path (npx, uvx, python).
    public let stdioCommand: String

    public let stdioArgs: [String]

    /// Advertised capabilities (tools, resources).
    public let capabilities: [String]

    /// Per-endpoint startup (initialize + first tools/list) timeout override, seconds.
    /// `nil` = ``MCPBridgeConfig/startupTimeoutSeconds``. Key name matches codex
    /// `config/src/mcp_types.rs:272` (`startup_timeout_sec`).
    public var startupTimeoutSeconds: TimeInterval? = nil

    /// Per-endpoint tools/call timeout override, seconds.
    /// `nil` = ``MCPBridgeConfig/toolTimeoutSeconds``. Key name matches codex
    /// `config/src/mcp_types.rs:276` (`tool_timeout_sec`).
    public var toolTimeoutSeconds: TimeInterval? = nil

    public init(
        name: String,
        stdioCommand: String,
        stdioArgs: [String] = [],
        capabilities: [String] = ["tools"],
        startupTimeoutSeconds: TimeInterval? = nil,
        toolTimeoutSeconds: TimeInterval? = nil,
    ) {
        self.name = name
        self.stdioCommand = stdioCommand
        self.stdioArgs = stdioArgs
        self.capabilities = capabilities
        self.startupTimeoutSeconds = startupTimeoutSeconds
        self.toolTimeoutSeconds = toolTimeoutSeconds
    }
}

// MARK: - Endpoint Status enum

extension MCPEndpoint {
    /// Server connection state.
    public enum Status: String, Codable, Sendable {
        case disconnected
        case connecting
        case connected
        case errored
    }
}

// MARK: - Connected endpoint state

/// State wrapper for a live endpoint.
private struct EndpointHandle {
    let endpoint: MCPEndpoint

    var status: MCPEndpoint.Status

    /// Server capabilities, filled after initialize.
    var serverCapabilities: [String: String]

    var lastError: String?

    var connectedAt: Date?

    /// The budget the engine actually applied, read back from the client after a
    /// successful connect. The ledger publishes this number, never the one the request
    /// carried: the surface claims only what the engine delivered (invariant 2).
    /// nil until connected.
    var appliedBudget: MCPRPCBudgets?

    init(endpoint: MCPEndpoint, status: MCPEndpoint.Status = .disconnected) {
        self.endpoint = endpoint
        self.status = status
        serverCapabilities = [:]
        lastError = nil
        connectedAt = nil
        appliedBudget = nil
    }
}

// MARK: - Bridge configuration

public struct MCPBridgeConfig: Sendable {
    public var callCacheEnabled: Bool

    public var callCacheMaxEntries: Int

    public var callCacheTTLSeconds: TimeInterval

    /// Startup (initialize + first tools/list) deadline for external servers, seconds.
    /// Delivered: `MCPStdioClient` puts deadlines on both calls with it. The knob before
    /// it was declared and read by nobody; `MCPTimeoutDeliveryTests` scans this file and
    /// goes red the day such a knob returns. Provenance of the old name: `MCPTimeouts.swift`.
    public var startupTimeoutSeconds: TimeInterval

    /// tools/call deadline for external servers, seconds. Delivered like startup.
    /// Separate because a tool call is the task itself: a fixed 15 s kills a busy MCP
    /// tool, while the local shell tool allows 300 s (`ExecTools`).
    public var toolTimeoutSeconds: TimeInterval

    public var fanOutStrategy: MCPEndpoint.FanOutStrategy

    public static let `default`: MCPBridgeConfig = .init()

    public init(
        callCacheEnabled: Bool = true,
        callCacheMaxEntries: Int = 256,
        callCacheTTLSeconds: TimeInterval = 60,
        startupTimeoutSeconds: TimeInterval = MCPTimeouts.startupDefault,
        toolTimeoutSeconds: TimeInterval = MCPTimeouts.toolDefault,
        fanOutStrategy: MCPEndpoint.FanOutStrategy = .parallel,
    ) {
        self.callCacheEnabled = callCacheEnabled
        self.callCacheMaxEntries = callCacheMaxEntries
        self.callCacheTTLSeconds = callCacheTTLSeconds
        self.startupTimeoutSeconds = startupTimeoutSeconds
        self.toolTimeoutSeconds = toolTimeoutSeconds
        self.fanOutStrategy = fanOutStrategy
    }
}

extension MCPEndpoint {
    public enum FanOutStrategy: String, Sendable {
        /// Ask every external server at once (faster P95, higher concurrent cost).
        case parallel
        /// Ask servers one by one (cheaper, slower P95).
        case serial
        /// Ask in order until one returns.
        case firstResponse
    }
}

// MARK: - MCPBridge Actor

/// Routes tool calls across the local registry and external servers.
actor MCPBridge {
    // MARK: - State

    /// Global registry: external MCP tools get registered into it here.
    private let toolRegistry: ToolRegistry

    private let server: MCPServer

    private let callCache: MCPCallCache

    private let config: MCPBridgeConfig

    private var endpointHandles: [String: EndpointHandle] = [:]

    private var externalClients: [String: MCPStdioClient] = [:]

    private let log: Logger

    // MARK: - Initialization

    init(
        toolRegistry: ToolRegistry,
        transport: MCPStdioTransport,
        endpoints: [MCPEndpoint] = [],
        bridgeConfig: MCPBridgeConfig = .default,
        log: Logger = Logger(label: "ocoreai.mcp.bridge"),
    ) {
        self.toolRegistry = toolRegistry
        server = MCPServer(registry: toolRegistry, transport: transport, log: log)
        callCache = MCPCallCache(
            maxEntries: bridgeConfig.callCacheMaxEntries,
            ttlSeconds: bridgeConfig.callCacheTTLSeconds,
        )
        config = bridgeConfig
        self.log = log

        for ep in endpoints {
            endpointHandles[ep.name] = EndpointHandle(endpoint: ep)
        }

        log.info(
            "MCPBridge initialized: local registry + \(endpoints.count) external endpoints, cache=\(bridgeConfig.callCacheEnabled)"
        )
    }

    // MARK: - Message handling

    /// Handles one inbound line from the stdio client.
    func handleLine(_ line: String) async -> String? {
        guard !line.isEmpty else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let cmdResponse = await handleBridgeCommand(trimmed) {
            return cmdResponse
        }

        // Forward to the local MCP server. The only caller is the HTTP POST /mcp route,
        // whose client cannot answer an approval card, so this line declares its channel:
        // headless, refused fail-closed at the gate (codex codex-rs/exec/src/lib.rs:566).
        return await server.dispatch(trimmed, headless: true)
    }

    /// Routes `$bridge/` management commands; nil for anything else.
    private func handleBridgeCommand(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let method = obj["method"] as? String
        else {
            return nil
        }

        // Non-bridge methods fall through to MCPServer.
        guard method.hasPrefix("$bridge/") else { return nil }

        let reqID = obj["id"] as Any?

        switch method {
        case "$bridge/endpoint/list":
            return jsonResult(listEndpoints(), id: reqID)
        case "$bridge/endpoint/connect":
            guard let params = obj["params"] as? [String: Any],
                let name = params["name"] as? String,
                let command = params["command"] as? String
            else {
                return jsonError("Missing required params: name, command", code: -32602, id: reqID)
            }
            let args = params["args"] as? [String] ?? []
            let caps = params["capabilities"] as? [String] ?? []
            // Response budgets are overridable (codex `startup_timeout_sec` /
            // `tool_timeout_sec`). Out-of-range values are refused here by field name,
            // range, and sent value: a mistyped number must not buy a silent wait.
            let startupOverride: TimeInterval?
            let toolOverride: TimeInterval?
            do {
                startupOverride = try Self.wireTimeout(
                    params: params, key: "startup_timeout_sec",
                    configDefault: config.startupTimeoutSeconds)
                toolOverride = try Self.wireTimeout(
                    params: params, key: "tool_timeout_sec",
                    configDefault: config.toolTimeoutSeconds)
            } catch {
                // Any failure on these two params is invalid params: -32602 names field, range, sent value.
                return jsonError(error.localizedDescription, code: -32602, id: reqID)
            }
            do {
                try await connectEndpoint(
                    name: name, command: command, args: args, capabilities: caps,
                    startupTimeoutSeconds: startupOverride,
                    toolTimeoutSeconds: toolOverride)
                return jsonResult(["endpoint": name, "status": "connected"], id: reqID)
            } catch {
                return jsonError(
                    "Connect failed: \(error.localizedDescription)", code: -32603, id: reqID)
            }
        case "$bridge/endpoint/disconnect":
            guard let params = obj["params"] as? [String: Any],
                let name = params["name"] as? String
            else {
                return jsonError("Missing required param: name", code: -32602, id: reqID)
            }
            await disconnectEndpoint(name: name)
            return jsonResult(["endpoint": name, "status": "disconnected"], id: reqID)
        case "$bridge/status":
            return jsonResult(bridgeStatus(), id: reqID)
        case "$bridge/cache/clear":
            await callCache.clear()
            return jsonResult(["cache": "cleared"], id: reqID)
        case "$bridge/cache/status":
            return await jsonResult(callCache.status(), id: reqID)
        default:
            return nil
        }
    }

    // MARK: - Tool routing

    /// Routes a tool call to its handler: cache, local registry, then external fan-out.
    func routeToolCall(_ toolName: String, arguments: String) async throws -> String {
        // 1. Cache check
        if config.callCacheEnabled {
            let cacheKey = cacheKey(for: toolName, args: arguments)
            if let cached = await callCache.get(cacheKey) {
                log.debug("Cache hit: \(toolName)")
                return cached
            }
        }

        // 2. Local ToolRegistry, through a dispatched tools/call.
        do {
            let result = try await callLocalTool(toolName, arguments: arguments)
            if config.callCacheEnabled {
                let cacheKey = cacheKey(for: toolName, args: arguments)
                await callCache.set(cacheKey, value: result)
            }
            return result
        } catch {
            log.debug("Local registry miss: \(toolName)")
        }

        // 3. Fan-out to external MCP servers.
        // Security gate FIRST (codex #41094 parity: MCP calls are first-class
        // approval objects, not hook-enumerated). `securityGate(forExternalTool:)`
        // routes through `ToolRegistry.securityPrecheckExternal`: a deny/ask
        // matching hook short-circuits here (deny → throw, ask → broker); a
        // call NO hook claims still raises the approval surface
        // (codex `OnRequest` default). Never silently forwarded. A broker-less
        // `.ask` throws `ToolError.denied`; with a broker the call suspends
        // for a user decision (approve-once / approve-for-session / deny).
        do {
            try await securityGate(forExternalTool: toolName, arguments: arguments)
            let externalResult = try await routeToExternalServers(toolName, arguments: arguments)
            if config.callCacheEnabled {
                let cacheKey = cacheKey(for: toolName, args: arguments)
                await callCache.set(cacheKey, value: externalResult)
            }
            return externalResult
        } catch {
            log.warning("Tool routing failed for '\(toolName)': \(error.localizedDescription)")
            throw MCPBridgeError.routingFailed(toolName, reason: error.localizedDescription)
        }
    }

    /// Security gate before forwarding a call to an external MCP server.
    /// Wraps `ToolRegistry.securityPrecheckExternal`. External tool names are
    /// unbounded (server-manifest driven), so a call no hook claims still
    /// routes through the broker where the approval policy decides
    /// (codex `ApprovalAction::McpToolCall` first-class approval). Exposed for tests:
    /// deny/ask must throw before `forwardToolCall` runs; allow must not.
    func securityGate(forExternalTool toolName: String, arguments: String) async throws {
        try await toolRegistry.securityPrecheckExternal(toolName: toolName, arguments: arguments)
    }

    /// Calls a local tool through MCPServer dispatch.
    private func callLocalTool(_ toolName: String, arguments: String) async throws -> String {
        guard !toolName.isEmpty else {
            throw MCPBridgeError.routingFailed(toolName, reason: "Empty tool name")
        }

        let params: [String: Any] =
            if let data = arguments.data(using: .utf8),
                let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                ["name": toolName, "arguments": parsed]
            } else {
                ["name": toolName, "arguments": [:]]
            }

        let jsonRpcReq: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "tools/call",
            "id": "local-bridge",
            "params": params,
        ]

        guard
            let reqJSON = try? JSONSerialization.data(
                withJSONObject: jsonRpcReq, options: .sortedKeys),
            let reqStr = String(data: reqJSON, encoding: .utf8)
        else {
            throw MCPBridgeError.routingFailed(
                toolName, reason: "Failed to serialize tool call request")
        }

        guard let response = await server.dispatch(reqStr),
            let respData = response.data(using: .utf8),
            let respObj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
            let result = respObj["result"] as? [String: Any]
        else {
            throw MCPBridgeError.routingFailed(
                toolName, reason: "Local tool not found or execution failed")
        }

        // A protocol-level miss (no content and no structuredContent in result) must throw
        // as a local miss, so the call reaches the external path and its security gate.
        // decodeToolCallResult's fallback block is a failure hint, not a success: never let it return here.
        let hasContent = (result["content"] as? [[String: Any]]) != nil
        let hasStructured =
            result["structuredContent"] != nil && !(result["structuredContent"] is NSNull)
        guard hasContent || hasStructured else {
            throw MCPBridgeError.routingFailed(
                toolName, reason: "Local tool not found or execution failed")
        }

        // Error response first: its semantics outrank content parsing (throw stays).
        if (result["isError"] as? Bool) == true {
            let first = (result["content"] as? [[String: Any]])?.first
            let errText = (first?["text"] as? String) ?? "Local tool execution failed"
            throw MCPBridgeError.routingFailed(toolName, reason: errText)
        }

        // Decode through the single source of truth: structuredContent outranks content (codex baseline).
        let blocks = Self.decodeToolCallResult(result)
        let rendered = Self.renderToolResultBlocks(blocks)

        guard !rendered.isEmpty else {
            throw MCPBridgeError.routingFailed(toolName, reason: "No text content in response")
        }

        return rendered
    }

    /// Routes the call to connected external servers per fan-out strategy.
    private func routeToExternalServers(
        _ toolName: String,
        arguments: String,
    ) async throws -> String {
        let clientNames = endpointHandles.values
            .filter { $0.status == .connected && $0.endpoint.capabilities.contains("tools") }
            .map(\.endpoint.name)

        guard !clientNames.isEmpty else {
            throw MCPBridgeError.noServerAvailable(toolName)
        }

        let argsDict: [String: Any] =
            if let data = arguments.data(using: .utf8),
                let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                parsed
            } else {
                [:]
            }

        switch config.fanOutStrategy {
        case .parallel:
            return try await routeParallel(toolName, arguments: argsDict, names: clientNames)
        case .serial:
            return try await routeSerial(toolName, arguments: argsDict, names: clientNames)
        case .firstResponse:
            return try await routeFirstResponse(toolName, arguments: argsDict, names: clientNames)
        }
    }

    /// Parallel fan-out: call every external server at once, return the first success.
    private func routeParallel(
        _ toolName: String,
        arguments: [String: Any],
        names: [String],
    ) async throws -> String {
        let resolvedClients = [(String, MCPStdioClient)](
            names.compactMap { name in
                let client = self.externalClients[name]
                return client.map { (name, $0) }
            })

        let argsJsonStr: String
        do {
            let data = try JSONSerialization.data(withJSONObject: arguments, options: [])
            argsJsonStr = String(decoding: data, as: UTF8.self)
        } catch {
            log.error("Tool args serialization failed for \(toolName): \(error)")
            argsJsonStr = "{}"
        }

        return try await withThrowingTaskGroup(of: String.self) { group in
            for (_, client) in resolvedClients {
                group.addTask { @Sendable [weak self] in
                    guard let s = self else { throw MCPBridgeError.externalProcessNotManaged }
                    return try await s.forwardToolCall(
                        to: client, tool: toolName, args: argsJsonStr)
                }
            }

            for try await result in group {
                return result
            }

            // All tasks returned without throwing (should not happen in practice).
            throw MCPBridgeError.allExternalServersFailed(toolName)
        }
    }

    /// Serial fan-out: try each server in order.
    private func routeSerial(
        _ toolName: String,
        arguments: [String: Any],
        names: [String],
    ) async throws -> String {
        let argsJsonStr: String
        do {
            let data = try JSONSerialization.data(withJSONObject: arguments, options: [])
            argsJsonStr = String(decoding: data, as: UTF8.self)
        } catch {
            log.error("Tool args serialization failed for \(toolName): \(error)")
            argsJsonStr = "{}"
        }

        var lastError: Error?

        for clientName in names {
            guard let client = externalClients[clientName] else { continue }
            do {
                let result = try await forwardToolCall(
                    to: client, tool: toolName, args: argsJsonStr)
                log.info("External tool call success: \(toolName) → \(clientName)")
                return result
            } catch {
                lastError = error
                log.warning("External tool failed \(toolName) → \(clientName): \(error)")
            }
        }

        throw lastError ?? MCPBridgeError.allExternalServersFailed(toolName)
    }

    /// First-response fan-out: identical to serial, keeps only the first result.
    private func routeFirstResponse(
        _ toolName: String,
        arguments: [String: Any],
        names: [String],
    ) async throws -> String {
        try await routeSerial(toolName, arguments: arguments, names: names)
    }

    /// Render MCP content blocks into one tool-result string.
    ///
    /// Text blocks are joined verbatim. Media blocks (image/audio) are valid
    /// MCP `tools/call` results but this tool-result channel is text-only
    /// (`ChatSession.toolDispatch` returns `String`,
    /// `MLXLMCommon/ChatSession.swift:387`. Upstream API surface, not ocoreai
    // anchor:mlx-swift-lm Libraries/MLXLMCommon/ChatSession.swift public var toolDispatch
    /// choice), so they render as an explicit `[<type>]` placeholder: the agent
    /// learns content existed and of what kind instead of the call failing or
    /// the content vanishing (old local/handler paths both did).
    /// Baseline: codex `75cb7c903d` "Preserve MCP tool output as content items"
    /// Non-text content must survive the tool-result channel.
    // MARK: - tools/call response decoding (structuredContent single source)

    /// Decodes a full JSON-RPC tools/call response (the `result` wrapper included).
    /// Entry for the external stdio client path; the local dispatch path calls
    /// `decodeToolCallResult` directly.
    static func parseToolCallJSON(_ json: String) -> [[String: String]] {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = obj["result"] as? [String: Any]
        else {
            return [["type": "text", "text": "Failed to parse response"]]
        }
        return decodeToolCallResult(result)
    }

    /// Decodes the tools/call `result` object into content blocks (the single source
    /// of truth for both dispatch paths).
    ///
    /// Truth chain from codex (`codex-rs/protocol/src/models.rs:2227-2266`):
    /// - `structuredContent` not null → serialized, ahead of `content` (the model's
    ///   structured semantic view);
    /// - missing or explicit null → fall back to the `content` array (text verbatim;
    ///   non-text blocks collapse to a `[type]` placeholder in the renderer);
    /// - neither → a failure hint block.
    static func decodeToolCallResult(_ result: [String: Any]) -> [[String: String]] {
        // codex: a non-null structuredContent owns the output (serialized, ahead of content).
        if let structured = result["structuredContent"], !(structured is NSNull) {
            return [["type": "text", "text": serializeStructuredContent(structured)]]
        }

        guard let content = result["content"] as? [[String: Any]] else {
            return [["type": "text", "text": "Failed to parse response"]]
        }
        // Flatten each block to [String: String] for Sendable (the renderer reads only text and type).
        return content.map { block -> [String: String] in
            var coerced: [String: String] = [:]
            for (key, value) in block {
                coerced[key] = String(describing: value)
            }
            return coerced
        }
    }

    /// Serializes structuredContent to a compact JSON string.
    ///
    /// MCP spec (2025-06-18) makes structuredContent an arbitrary JSON value: object,
    /// array, string, number, and boolean are all legal. `JSONSerialization` rejects
    /// top-level scalars and arrays (`isValidJSONObject` allows only NSDictionary and
    /// NSArray), so everything goes through `JSONEncoder` + `JSONValue` (Codable).
    /// `JSONValue` and `toJSONValue` are internal; the test target reaches them by
    /// `@testable import`, the existing repo convention.
    internal static func serializeStructuredContent(_ value: Any) -> String {
        let encoder = JSONEncoder()
        guard let jv = Self.toJSONValue(value), let data = try? encoder.encode(jv)
        else {
            // Non-JSON input (a Date, say): degrade to the Swift description, never swallow it.
            return String(describing: value)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func toJSONValue(_ v: Any) -> JSONValue? {
        if v is NSNull { return .null }
        // NSNumber/Bool bridging is ambiguous: `1 as? Bool` and `true as? Int` both
        // succeed, so any fixed order distorts one. Judge by underlying type identity:
        // JSONSerialization emits CFBoolean (@?) for true/false; every other NSNumber is numeric.
        if let num = v as? NSNumber {
            if CFGetTypeID(num as CFTypeRef) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            return .number(num.doubleValue)
        }
        if let b = v as? Bool { return .bool(b) }
        if let s = v as? String { return .string(s) }
        if let arr = v as? [Any] {
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for el in arr {
                guard let jv = toJSONValue(el) else { return nil }
                out.append(jv)
            }
            return .array(out)
        }
        if let obj = v as? [String: Any] {
            var d: [String: JSONValue] = [:]
            d.reserveCapacity(obj.count)
            for (k, val) in obj {
                guard let jv = toJSONValue(val) else { return nil }
                d[k] = jv
            }
            return .object(d)
        }
        return nil
    }

    // MARK: - JSON value type (arbitrary structuredContent encoding)

    /// MCP `structuredContent` is an arbitrary JSON value (object, array, string,
    /// number, bool, null). `JSONEncoder` and `JSONSerialization` reject top-level
    /// scalars and arrays, so this type encodes all of them.
    enum JSONValue: Codable, Sendable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([JSONValue])
        case object([String: JSONValue])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() {
                self = .null
                return
            }
            if let b = try? c.decode(Bool.self) {
                self = .bool(b)
                return
            }
            if let i = try? c.decode(Int.self) {
                self = .number(Double(i))
                return
            }
            if let d = try? c.decode(Double.self) {
                self = .number(d)
                return
            }
            if let s = try? c.decode(String.self) {
                self = .string(s)
                return
            }
            if let a = try? c.decode([JSONValue].self) {
                self = .array(a)
                return
            }
            if let o = try? c.decode([String: JSONValue].self) {
                self = .object(o)
                return
            }
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "Unsupported JSON value")
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let b): try c.encode(b)
            case .number(let d): try c.encode(d)
            case .string(let s): try c.encode(s)
            case .array(let a): try c.encode(a)
            case .object(let o): try c.encode(o)
            }
        }
    }

    static func renderToolResultBlocks(_ blocks: [[String: String]]) -> String {
        var parts: [String] = []
        for block in blocks {
            if let text = block["text"], !text.isEmpty {
                parts.append(text)
            } else if let type = block["type"] {
                parts.append("[\(type)]")
            }
        }
        return parts.joined(separator: "\n---\n")
    }

    /// Forwards a tool call to one client and merges the content blocks into a string.
    private func forwardToolCall(
        to client: MCPStdioClient,
        tool: String,
        args jsonStr: String,
    ) async throws -> String {
        var argsDict: [String: Any] = [:]
        if let data = jsonStr.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            argsDict = parsed
        } else if !jsonStr.isEmpty {
            log.warning("Failed to parse tool args JSON for \(tool): \(jsonStr.prefix(80))")
        }

        let contentBlocks = try await client.callTool(tool, arguments: argsDict)
        let rendered = Self.renderToolResultBlocks(contentBlocks)
        guard !rendered.isEmpty else {
            throw MCPClientError.protocolError("No text content in tool response")
        }
        return rendered
    }

    // MARK: - Endpoint management

    /// Discover tools from an MCP endpoint and register them to the global ToolRegistry.
    /// Tools are tagged with `mcpSource` so they can be batch-unregistered on disconnect.
    private func discoverAndRegisterTools(client: MCPStdioClient, source: String) async throws {
        // Use raw JSON to avoid Sendable boundary issue with [[String: Any]] across actors
        let rawJSON = try await client.listToolsRaw()

        // Parse on MCPBridge side (same actor context)
        guard let data = rawJSON.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = obj["result"] as? [String: Any],
            let tools = result["tools"] as? [[String: Any]]
        else {
            log.info("Endpoint \(source) has no tools to discover")
            return
        }

        guard !tools.isEmpty else {
            log.info("Endpoint \(source) has no tools to discover")
            return
        }

        for toolInfo in tools {
            let toolName = (toolInfo["name"] as? String) ?? ""
            guard !toolName.isEmpty else { continue }
            // The tool-level description must pass through: the model needs to see what an external tool does.
            let mcpDescription = (toolInfo["description"] as? String) ?? ""

            // Build schema from MCP inputSchema
            // Argument-shape fidelity: number stays fractional, object keeps nested
            // properties, array keeps items, required keeps its subset.
            let inputSchema = toolInfo["inputSchema"] as? [String: Any] ?? [:]
            let inputRequired = inputSchema["required"] as? [String]
            func mapMCPParam(_ dict: [String: Any], name: String) -> ToolParameter {
                func firstNonEmpty(_ v: Any?) -> String {
                    guard let s = v as? String, !s.isEmpty else { return "" }
                    return s
                }
                let typeString = (dict["type"] as? String)?.lowercased() ?? "string"
                let description = firstNonEmpty(dict["description"])
                switch typeString {
                case "string":
                    if let items = dict["items"] as? [String: Any] {
                        // A string with items is a string array (e.g. tags).
                        return ToolParameter(
                            type: .array,
                            description: description,
                            items: mapMCPParam(items, name: "\(name).items")
                        )
                    }
                    return ToolParameter.string
                case "integer":
                    return ToolParameter.integer
                case "number":
                    // JSON Schema "number" = float
                    return ToolParameter.number
                case "boolean":
                    return ToolParameter(type: .boolean, description: description)
                case "array":
                    var items = ToolParameter.string
                    if let it = dict["items"] as? [String: Any] {
                        items = mapMCPParam(it, name: "\(name).items")
                    }
                    return ToolParameter(type: .array, description: description, items: items)
                case "object":
                    var children: [String: ToolParameter] = [:]
                    for (subName, subInfo) in (dict["properties"] as? [String: Any] ?? [:]) {
                        if let subDict = subInfo as? [String: Any] {
                            children[subName] = mapMCPParam(subDict, name: "\(name).\(subName)")
                        }
                    }
                    let subRequired = dict["required"] as? [String]
                    return ToolParameter(
                        type: .object,
                        description: description,
                        required: subRequired,
                        properties: children
                    )
                default:
                    return ToolParameter(type: .string, description: description)
                }
            }
            var parameters: [String: ToolParameter] = [:]
            for (paramName, paramInfo) in (inputSchema["properties"] as? [String: Any] ?? [:]) {
                if let dict = paramInfo as? [String: Any] {
                    parameters[paramName] = mapMCPParam(dict, name: paramName)
                }
            }
            let schema = ToolSchema(parameters: parameters, required: inputRequired)

            // Handler forwards calls to the MCP client via the bridge
            let handler: @Sendable (String) async throws -> String = { arguments in
                let results = try await self.forwardToolCall(
                    name: toolName, arguments: arguments, source: source)
                let rendered = Self.renderToolResultBlocks(results)
                return rendered.isEmpty ? "(no content)" : rendered
            }

            let entry = ToolEntry(
                name: toolName,
                toolset: "mcp:\(source)",
                schema: schema,
                description: mcpDescription,
                handler: handler,
                mcpSource: source,
            )

            try await toolRegistry.register(entry)
            log.info("Registered MCP tool: \(toolName) [mcp:\(source)]")
        }

        log.info("Discovered \(tools.count) tools from endpoint \(source)")
    }

    /// Forward a tool call to the MCP client for the given source endpoint.
    /// Called from outside the MCPBridge actor (e.g., ToolRegistry handler dispatch).
    private func forwardToolCall(name: String, arguments: String, source: String) async throws
        -> [[String: String]]
    {
        guard let client = externalClients[source] else {
            throw MCPBridgeError.noServerAvailable(source)
        }

        // Parse arguments JSON
        let argsData = arguments.data(using: .utf8)
        let argsMap: [String: Any]
        if let data = argsData,
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            argsMap = parsed
        } else if !arguments.isEmpty {
            log.warning(
                "Failed to parse tool arguments JSON for \(name): \(arguments.prefix(80))")
            argsMap = [:]
        } else {
            argsMap = [:]
        }

        let results = try await client.callTool(name, arguments: argsMap)
        return results
    }

    /// Ledger rule: the applied budget wins; otherwise the about-to-apply value from the one resolver point.
    nonisolated fileprivate static func effectiveBudget(
        for handle: EndpointHandle, config: MCPBridgeConfig
    ) -> MCPRPCBudgets {
        handle.appliedBudget
            ?? MCPRPCBudgets.resolve(
                endpointStartup: handle.endpoint.startupTimeoutSeconds,
                endpointTool: handle.endpoint.toolTimeoutSeconds,
                configStartup: config.startupTimeoutSeconds,
                configTool: config.toolTimeoutSeconds)
    }

    /// Reads one response budget from `$bridge/endpoint/connect` params.
    ///
    /// Absent = `nil` (the bridge config decides); a non-number or out-of-range value
    /// throws, and the caller answers JSON-RPC -32602 naming field, range, and sent
    /// value. Never round silently: the caller must know whether its override took effect.
    nonisolated static func wireTimeout(
        params: [String: Any], key: String, configDefault: TimeInterval
    ) throws -> TimeInterval? {
        guard params[key] != nil else { return nil }
        guard let raw = params[key] as? NSNumber else {
            let sent = String(describing: params[key])
            throw MCPTimeoutError.notANumber(field: key, sent: sent)
        }
        return try MCPTimeouts.resolve(
            field: key, explicit: raw.doubleValue, fallback: configDefault)
    }

    /// Connects an external MCP endpoint: spawn the child, initialize, discover tools.
    ///
    /// The two timeouts are per-endpoint overrides (nil = config). Their range was already
    /// checked by `wireTimeout`, so nothing is checked twice (one decision, one home).
    func connectEndpoint(
        name: String,
        command: String,
        args: [String],
        capabilities: [String],
        startupTimeoutSeconds: TimeInterval? = nil,
        toolTimeoutSeconds: TimeInterval? = nil,
    ) async throws {
        let ep = MCPEndpoint(
            name: name,
            stdioCommand: command,
            stdioArgs: args,
            capabilities: capabilities,
            startupTimeoutSeconds: startupTimeoutSeconds,
            toolTimeoutSeconds: toolTimeoutSeconds,
        )

        var handle = EndpointHandle(endpoint: ep, status: .connecting)
        endpointHandles[name] = handle

        do {
            let transport = MCPStdioTransport(log: Logger(label: "ocoreai.mcp.client.\(name)"))
            let client = MCPStdioClient(
                endpoint: ep, transport: transport, log: log,
                incomingRequestHandler: { line in
                    await self.respondInboundRequest(line, from: name)
                },
                configStartupTimeout: config.startupTimeoutSeconds,
                configToolTimeout: config.toolTimeoutSeconds)
            try await client.connect()

            handle.status = .connected
            handle.connectedAt = Date()
            endpointHandles[name] = handle
            externalClients[name] = client

            let argLine = args.joined(separator: " ")
            let applied = await client.budget()
            handle.appliedBudget = applied
            endpointHandles[name] = handle
            log.info(
                "Endpoint \(name) connected: \(command) \(argLine) \(applied.logWord)")

            // Discover tools from this endpoint and register them to ToolRegistry
            try await discoverAndRegisterTools(client: client, source: name)
        } catch {
            handle.status = .errored
            handle.lastError = error.localizedDescription
            endpointHandles[name] = handle
            log.error("Connect endpoint \(name) failed: \(error)")
            throw error
        }
    }

    /// Disconnects an external MCP endpoint.
    func disconnectEndpoint(name: String) async {
        // Unregister tools from this MCP source before disconnecting
        await toolRegistry.unregisterToolsFromSource(name)

        if let client = externalClients[name] {
            Task { @Sendable in
                await client.disconnect()
            }
        }
        externalClients.removeValue(forKey: name)

        if var handle = endpointHandles[name] {
            handle.status = .disconnected
            endpointHandles[name] = handle
        }

        log.info("Endpoint \(name) disconnected")
    }

    // MARK: - Status

    private func bridgeStatus() -> [String: Any] {
        var connected = 0
        for handle in endpointHandles.values where handle.status == .connected {
            connected += 1
        }

        return [
            "server": "ocoreai-mcp",
            "version": AppInfo.shortVersion,
            "endpoints": endpointHandles.count,
            "connectedEndpoints": connected,
            "cacheEnabled": config.callCacheEnabled,
            // The default budget for endpoints without an override. A timeout changes
            // caller behaviour, so the value must be published to be verifiable.
            "startupTimeoutSeconds": config.startupTimeoutSeconds,
            "toolTimeoutSeconds": config.toolTimeoutSeconds,
        ]
    }

    /// Lists the registered remote endpoints.
    func listEndpoints() -> [[String: Any]] {
        endpointHandles.values.map { handle in
            [
                "name": handle.endpoint.name,
                "command": handle.endpoint.stdioCommand,
                "args": handle.endpoint.stdioArgs,
                "capabilities": handle.endpoint.capabilities,
                "status": handle.status.rawValue,
                "lastError": handle.lastError as Any,
                // Effective budget: a connected endpoint reports the two numbers its client
                // applied; an unconnected one reports the value the same rule resolves. The
                // operator sees the max wait per call without guessing a constant.
                "startupTimeoutSeconds": Self.effectiveBudget(for: handle, config: config)
                    .startupSeconds,
                "toolTimeoutSeconds": Self.effectiveBudget(for: handle, config: config).toolSeconds,
            ]
        }
    }

    /// Sendable endpoint summary for cross-actor use.
    struct MCPEndpointSummaryItem: Codable, Identifiable {
        var id: String {
            name
        }

        let name: String
        let command: String
        let status: String
    }

    func listEndpointSummaries() -> [MCPEndpointSummaryItem] {
        endpointHandles.values.map { handle in
            MCPEndpointSummaryItem(
                name: handle.endpoint.name,
                command: handle.endpoint.stdioCommand,
                status: handle.status.rawValue,
            )
        }
    }

    // MARK: - Cache

    func clearCache() async {
        await callCache.clear()
    }

    // MARK: - JSON helpers

    private func jsonResult(_ body: Any) -> String {
        jsonResult(body, id: nil)
    }

    private func jsonResult(_ body: Any, id: Any?) -> String {
        var dict: [String: Any] = ["jsonrpc": "2.0", "result": body]
        if let id { dict["id"] = id }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)
        else {
            log.error("Failed to serialize JSON-RPC result for id: \(id ?? "nil")")
            return jsonError("Internal serialization error", code: -32603, id: id)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func jsonError(_ message: String, code: Int) -> String {
        jsonError(message, code: code, id: nil)
    }

    private func jsonError(_ message: String, code: Int, id: Any?) -> String {
        let errorObj: [String: Any] = ["code": code, "message": message]
        var dict: [String: Any] = ["jsonrpc": "2.0", "error": errorObj]
        if let id { dict["id"] = id }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)
        else {
            log.error("Failed to serialize JSON-RPC error for id: \(id ?? "nil")")
            // Fallback: guaranteed-serializable error response
            return #"{"jsonrpc":"2.0","error":{"code":-32603,"message":"Internal error"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Cache key

    private func cacheKey(for toolName: String, args: String) -> String {
        let hash = Insecure.MD5.hash(data: args.data(using: .utf8) ?? Data())
        let hashStr = hash.map { String(format: "%02x", $0) }.joined()
        return "\(toolName):\(hashStr)"
    }

    // MARK: - Test hooks (shutdown assertion surface)

    /// Child PID of each external endpoint's client (-1 = no client or no process).
    /// Tests assert liveness flips across shutdown (terminate took effect).
    func testClientPIDs() async -> [String: Int32] {
        var m: [String: Int32] = [:]
        for (name, client) in externalClients {
            m[name] = await client.testChildPID()
        }
        return m
    }

    /// Endpoint status snapshot (tests assert each handle is .disconnected or absent after shutdown).
    func testEndpointStatuses() -> [String: String] {
        var m: [String: String] = [:]
        for (name, handle) in endpointHandles {
            m[name] = handle.status.rawValue
        }
        return m
    }

    /// Whether each client's child is still running (process-handle level, zombie-safe).
    /// All false after shutdown: terminate took effect, no orphan survives.
    func testClientChildRunning() async -> [String: Bool] {
        var m: [String: Bool] = [:]
        for (name, client) in externalClients {
            m[name] = await client.testChildRunning()
        }
        return m
    }

    // MARK: - Shutdown

    /// Gracefully shuts down every resource.
    ///
    /// Contract: every connected external endpoint is fully torn down,
    /// `client.disconnect()` → `cleanup()` → `cleanupProcess()` → `proc.terminate()`,
    /// before the dictionaries are dropped. (Mirror of codex rmcp-client
    /// `stdio_server_launcher` teardown: the transport process is terminated at
    /// scope end. Dropping the reference alone leaves the spawned child running
    /// as an orphan, `npx`/`uvx`/`python` MCP servers outlive the app.)
    func shutdown() async {
        for epName in Array(endpointHandles.keys) where externalClients[epName] != nil {
            log.info("Tearing down external endpoint: \(epName)")
            await self.disconnectEndpoint(name: epName)
        }
        externalClients.removeAll()
        endpointHandles.removeAll()
        log.info("MCPBridge shutdown complete")
    }

    // MARK: - Inbound request responses (MCP stdio is bidirectional)

    /// The response surface for inbound requests from external MCP servers
    /// (`MCPStdioClient.incomingRequestHandler`).
    ///
    /// MCP stdio is bidirectional JSON-RPC: an elicitation server sends `elicit`
    /// (user-verification) and `ping` requests *before* the `tools/call` answer (the
    /// server side of codex `555b82afa9` "Add opt-in MCP user-verification transport").
    /// Response semantics:
    /// - `elicitation/create` → the approval gate decides (`securityElicitationAccepts`:
    ///   `.never` declines, `.auto` accepts, `.interactive` suspends for a UI verdict) →
    ///   wire `{"action":"accept","content":{...}}` or `{"action":"decline"}` (the MCP
    ///   elicitation response shape).
    /// - `ping` → `{}` empty result (MCP spec: no data).
    /// - notification → `nil` (no answer); any other inbound request → no guess, no
    ///   answer (`nil`), warning logged.
    /// - Returns: the JSON-RPC response line to write back; `nil` = do not answer.
    func respondInboundRequest(_ line: String, from endpointName: String) async -> String? {
        guard
            let data = line.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let method = obj["method"] as? String,
            !method.hasPrefix("notifications/")
        else {
            return nil
        }
        let id = obj["id"] as Any?
        switch method {
        // The spec (2025-06-18 client/elicitation) wire method name is `elicitation/create`
        // (codex constant `MCP_ELICITATION_CREATE_METHOD`); a spec server's request would
        // otherwise fall into `default` and be dropped.
        case "elicitation/create":
            let params = obj["params"] as? [String: Any]
            if let message = params?["message"] as? String {
                do {
                    try await toolRegistry.securityElicitationAccepts(
                        server: endpointName, message: message)
                } catch {
                    // The spec's three-action model: decline is an explicit refusal, content omitted.
                    let decline: [String: Any] = [
                        "jsonrpc": "2.0", "id": id as Any, "result": ["action": "decline"],
                    ]
                    return Self.inboundResponseJSON(decline)
                }
            }
            // Accepted: in form-mode `content` carries the form data. This client has no
            // interactive form surface, so it answers with empty content under gate semantics
            // (the server applies the schema default). That stays compatible with the spec's
            // "action: accept + content matching the request schema": content may be omitted
            // when there is nothing to submit, as URL-mode does explicitly.
            let accept: [String: Any] = [
                "jsonrpc": "2.0", "id": id as Any, "result": ["action": "accept"],
            ]
            return Self.inboundResponseJSON(accept)
        case "ping":
            let pong: [String: Any] = [
                "jsonrpc": "2.0", "id": id as Any, "result": [:] as [String: Any],
            ]
            return Self.inboundResponseJSON(pong)
        default:
            log.warning(
                "Unrecognized inbound request '\(method)' from '\(endpointName)' — no response")
            return nil
        }
    }

    /// Serializes the inbound response line. JSON key order carries no meaning. On a
    /// serialization failure the fixed safe shape answers: a wrong shape beats returning
    /// nil and leaving the server waiting.
    private static func inboundResponseJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict)
        else {
            return #"{"jsonrpc":"2.0","result":{"action":"decline"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Snapshot of inbound responses each client answered (test assertion surface).
    func testClientElicitationStats(name: String) async -> (elicitationCount: Int, pongCount: Int) {
        guard let client = externalClients[name] else {
            return (0, 0)
        }
        let m = await client.testInboundResponses()
        return (m["elicitation/create"] ?? 0, m["ping"] ?? 0)
    }
}

// MARK: - Bridge errors

public enum MCPBridgeError: Error, Sendable {
    case routingFailed(String, reason: String)
    case noServerAvailable(String)
    case allExternalServersFailed(String)
    case externalProcessNotManaged

    var localizedDescription: String {
        switch self {
        case .routingFailed(let tool, let reason):
            "Tool '\(tool)' routing failed: \(reason)"
        case .noServerAvailable(let tool):
            "No MCP server available for tool '\(tool)'"
        case .allExternalServersFailed(let tool):
            "All external servers failed for tool '\(tool)'"
        case .externalProcessNotManaged:
            "External process management not yet integrated"
        }
    }
}

// MARK: - Date extension

extension Date {
    fileprivate var iso8601String: String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: self)
    }
}
