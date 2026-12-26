// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// MCP stdio client: connects an external MCP server subprocess over stdio pipes.
/// Every lifecycle step goes through the actor mailbox. The subprocess is managed by
/// Foundation.Process + Pipe, and the read/write sides pair with ``MCPStdioTransport``
/// in pipe mode.
///
/// Note: MCP stdio subprocess is macOS-only (Process unavailable on iOS).
import Foundation
import Logging

#if canImport(Darwin)
import Darwin
#endif

/// Connection status of an external MCP server.
enum MCPClientConnectionStatus: String, Codable {
    case disconnected
    case connecting
    case connected
    case error
}

/// External MCP server client: spawns the subprocess, sends and receives JSON-RPC.
actor MCPStdioClient {
    let endpoint: MCPEndpoint
    private(set) var status: MCPClientConnectionStatus = .disconnected
    /// The highest MCP spec version this endpoint supports (declared at initialize; the
    /// server picks a version no later than this one).
    ///
    /// **2025-06-18** is this client's consumption boundary:
    /// - form-mode elicitation (`elicitation/create`) was introduced in that version
    ///   (spec text: "newly introduced in this version"; codex's legacy baseline is the
    ///   same V_2025_06_18);
    /// - URL-mode elicitation (2025-11-25+) and message limits (2026-07-28) are later
    ///   surfaces this client does not consume, so neither version is declared.
    static let supportedProtocolVersion = "2025-06-18"
    /// The initialize negotiation result: the server returns the chosen protocolVersion
    /// (`nil` = malformed response).
    private(set) var negotiatedProtocolVersion: String?
    #if os(macOS)
    private var process: Process?
    #else
    /// iOS: no Process support. Connection always fails
    private var processHandle: Int?
    #endif
    private let transport: MCPStdioTransport
    private let log: Logger
    private var lastError: String?
    private var nextID: Int = 0
    /// Manual-disconnect flag: when true, request() keeps the connection disconnected
    /// instead of auto-reconnecting. An unexpected child exit leaves it false, so
    /// request() reconnects (matching codex reconnect_failed_startup).
    private var manualDisconnect: Bool = false
    /// Successful reconnects (exact-value assertion): reconnectOrFail() adds 1 on success,
    /// connect() (first or manual reconnect) resets 0; failures do not count.
    private(set) var reconnectionAttempts: Int = 0
    /// The child's last exit signal (SIGTERM = 15 etc.); on a normal exit, the exit code
    /// itself. Exact-value test anchor.
    private(set) var childExitStatus: Int32?
    /// Answers inbound requests (server→client): returns the response line to write back,
    /// `nil` = do not answer (notification or unanswerable). Once wired, `waitForResponse`
    /// routes every method-bearing line here first. Without this routing layer an elicit
    /// line is consumed as a tools/call response (elicitation servers hang; calls return
    /// scrambled junk).
    private let incomingRequestHandler: (@Sendable (String) async -> String?)?
    /// Count of answered inbound requests, by method. Exact-value test surface
    /// (elicit→1, ping→1).
    private(set) var inboundResponses: [String: Int] = [:]

    /// The two budgets in force for this connection, fixed once at construction
    /// (endpoint override → bridge config → ``MCPTimeouts`` hard defaults). This is the
    /// one place that decides how long an external server may wait.
    private let budgets: MCPRPCBudgets

    /// The bounded stderr tail of the child (where diagnosis evidence lives). The writer
    /// is the drain thread ``startStderrDrain`` starts, the reader is this actor: one
    /// object, so the reported cause and the received cause cannot fork (one decision,
    /// one home).
    private let stderrTail = MCPStderrTail()

    // MARK: - Initialization

    init(
        endpoint: MCPEndpoint,
        transport: MCPStdioTransport,
        log: Logger = Logger(label: "ocoreai.mcp.client"),
        incomingRequestHandler: (@Sendable (String) async -> String?)? = nil,
        configStartupTimeout: TimeInterval? = nil,
        configToolTimeout: TimeInterval? = nil,
    ) {
        self.endpoint = endpoint
        self.transport = transport
        self.log = log
        self.incomingRequestHandler = incomingRequestHandler
        self.budgets = MCPRPCBudgets.resolve(
            endpointStartup: endpoint.startupTimeoutSeconds,
            endpointTool: endpoint.toolTimeoutSeconds,
            configStartup: configStartupTimeout,
            configTool: configToolTimeout)
    }

    // MARK: - Connection management

    /// Connects to the external MCP server (spawns the subprocess).
    /// - Throws: launch failure or initialize timeout.
    func connect() async throws {
        #if os(iOS)
        throw MCPClientError.platformNotSupported
        #endif

        #if os(macOS)
        guard process == nil else {
            log.warning("Already connected to '\(endpoint.name)'")
            return
        }
        // Manual reconnect or first connect: clear the disconnect flag, reset the counter,
        // then take the one path through attemptConnection.
        manualDisconnect = false
        reconnectionAttempts = 0
        try await attemptConnection()
        #endif
    }

    /// Disconnects (terminates the subprocess).
    func disconnect() async {
        log.info("Disconnecting from '\(endpoint.name)'")
        manualDisconnect = true
        await cleanup()
    }

    // MARK: - JSON-RPC exchange

    /// Sends a JSON-RPC request and waits for the response (status/disconnect guards).
    /// - Returns: the response JSON string.
    /// - Throws: a protocol error or a timeout.
    func request(
        _ method: String, params: [String: Any]?, phase: MCPRPCPhase = .tool
    ) async throws -> String {
        // Disconnected or errored: throw straight away, no retry (codex stays disconnected
        // after reconnect_failed_startup).
        if status != .connected {
            throw MCPClientError.notConnected(endpoint.name, stderr: stderrTail.snapshot())
        }
        // Unexpected child exit (status==.connected but the process is dead): auto-reconnect.
        #if os(macOS)
        if let process = process, !process.isRunning {
            try await reconnectOrFail()
        }
        #endif
        let id = nextID
        nextID += 1
        return try await sendRPC(
            id: id, method: method, params: params, timeout: timeout(for: phase))
    }

    /// Which budget a request uses: handshake/discovery takes startup, tool calls take
    /// tool. The rule lives on the type, so call sites never carry a number.
    private func timeout(for phase: MCPRPCPhase) -> TimeInterval {
        switch phase {
        case .startup: budgets.startupSeconds
        case .tool: budgets.toolSeconds
        }
    }

    /// Raw RPC without the status guard (the internal initialize handshake; status is not yet .connected there).
    private func sendRPC(
        id: Int, method: String, params: [String: Any]?, timeout: TimeInterval
    ) async throws -> String {
        var req: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method,
            "id": id,
        ]
        if let params {
            req["params"] = params
        }
        let reqJSON = try serializeJSON(req)
        _ = await transport.writeDirect(reqJSON)
        return try await withTimeout(seconds: timeout) {
            try await self.waitForResponse(timeout: timeout)
        }
    }

    /// Timeout wrapper: run the operation and the timer side by side, take the first finisher.
    private func withTimeout(
        seconds: Double, operation: @Sendable @escaping () async throws -> String
    ) async throws -> String {
        try await withThrowingTaskGroup(of: Result<String, Error>.self) { group in
            group.addTask {
                do {
                    return try await .success(operation())
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return .failure(
                    MCPClientError.timeout(
                        self.endpoint.name, seconds, stderr: self.stderrTail.snapshot()))
            }

            for try await result in group {
                group.cancelAll()
                switch result {
                case .success(let value): return value
                case .failure(let error): throw error
                }
            }
            throw MCPClientError.timeout(self.endpoint.name, seconds, stderr: stderrTail.snapshot())
        }
    }

    /// Lists the tools the external server offers.
    func listTools() async throws -> [[String: Any]] {
        let response = try await request("tools/list", params: [:], phase: .startup)
        return parseToolsListResponse(response)
    }

    /// Lists the tools the external server offers as raw JSON (Sendable-safe).
    func listToolsRaw() async throws -> String {
        try await request("tools/list", params: [:], phase: .startup)
    }

    /// Calls a tool on the external server.
    /// - Returns: the content array of the tool result.
    func callTool(_ name: String, arguments: [String: Any]) async throws -> [[String: String]] {
        let params: [String: Any] = ["name": name, "arguments": arguments]
        let response = try await request("tools/call", params: params)
        return parseToolCallResponse(response)
    }

    // MARK: - Status

    /// The cross-actor exit for the budgets in force. An actor's stored property cannot
    /// be referenced from outside, so the exit collapses into one method and the rule and
    /// the reading stay one home (tests and the bridge log both read here).
    func budget() -> MCPRPCBudgets { budgets }

    // MARK: - Internals

    /// Launches the subprocess.
    #if os(macOS)
    private func launchProcess(
        stdin: Pipe,
        stdout: Pipe,
        stderr: Pipe,
    ) throws -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = [endpoint.stdioCommand] + endpoint.stdioArgs

        proc.standardInput = stdin
        proc.standardOutput = stdout
        // stderr goes to the drain thread into the bounded tail. Setting `nil` would wire
        // the child's stderr to /dev/null: a server that crashes at startup would leave only
        // "exited with status N", while those stderr lines are the cause (bind conflicts).
        proc.standardError = stderr

        // Child exit: capture the termination status as an exact value (reconnect detection anchor).
        proc.terminationHandler = { [weak self] proc in
            self?.onChildExit(proc)
        }

        // Strip server secrets (OCOREAI_API_KEYS, OCOREAI_ADMIN_KEYS),
        // MCP servers are third-party code that receive the env at exec.
        proc.environment = ChildProcessEnv.sanitized()

        try proc.run()
        return proc
    }
    #endif

    /// Sends the MCP initialize request.
    private func sendInitialize() async throws {
        let resp = try await sendRPC(
            id: 0, method: "initialize",
            params: [
                "protocolVersion": Self.supportedProtocolVersion,
                "capabilities": [
                    "roots": ["listChanged": true],
                    // MCP spec (2025-06-18, client/elicitation): Clients that support
                    // elicitation MUST declare the elicitation capability during
                    // initialization.
                    "elicitation": [:] as [String: Any],
                ],
                "clientInfo": [
                    "name": "ocoreai-mcp-bridge",
                    // The bridge IS the app. Peer-visible identity must match
                    // the artifact on disk, never a frozen literal.
                    "version": AppInfo.shortVersion,
                ],
            ],
            timeout: budgets.startupSeconds)
        // Consume the negotiation: the server returns the chosen protocolVersion.
        self.negotiatedProtocolVersion =
            Self.parsedProtocolVersion(from: resp)
        // Send the initialized notification (its response is ignored).
        let notifJSON = try serializeJSON(["jsonrpc": "2.0", "method": "notifications/initialized"])
        _ = await transport.writeDirect(notifJSON)
    }

    /// Extracts the negotiated `protocolVersion` from an initialize response (`{"result":{"protocolVersion":...}}`).
    static func parsedProtocolVersion(from responseJSON: String) -> String? {
        guard
            let data = responseJSON.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = obj["result"] as? [String: Any]
        else { return nil }
        return result["protocolVersion"] as? String
    }

    /// Waits for one JSON-RPC **response** line from the pipe (inbound requests are
    /// answered and consumed first, then the wait continues).
    ///
    /// Every loop iteration checks:
    /// - `Task.isCancelled`: the outer withTimeout's cancelAll() took effect, so exit
    ///   immediately, never spin.
    /// - Dead process: the child exited, the pipe is EOF, a nil read means nothing, and the
    ///   error goes up for the reconnect path.
    /// - **Inbound request** (method-bearing): route to `incomingRequestHandler`, answer
    ///   it, keep waiting. MCP stdio is bidirectional, and an elicitation server sends
    ///   `elicit`/`ping` before the tools/call answer (codex `555b82afa9`
    ///   user-verification). Without an answer surface these lines are either returned as
    ///   the response (scrambled call results) or the server waits forever.
    private func waitForResponse(timeout: TimeInterval) async throws -> String {
        // No deadline of its own here: the caller's withTimeout in sendRPC is the only
        // owner (a second home would make whatever the config declares pointless). The loop
        // converges on two facts: `transport.readLine()` waits at most 50 ms per call
        // (MCPStdioTransport.readLine contract), and each round opens with Task.isCancelled.
        // cancelAll from outside ends it.
        while true {
            if Task.isCancelled {
                throw MCPClientError.timeout(endpoint.name, timeout, stderr: stderrTail.snapshot())
            }
            // Dead-process guard: the child exited, the pipe is EOF, a read would block forever.
            #if os(macOS)
            if let proc = process, !proc.isRunning {
                throw MCPClientError.childExited(
                    proc.terminationStatus, stderr: await stderrEvidence())
            }
            #endif
            let line: String?
            do {
                line = try await transport.readLine()
            } catch {
                throw MCPClientError.protocolError(
                    error.localizedDescription, stderr: stderrTail.snapshot())
            }
            guard let line, !line.isEmpty else {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            // Inbound request (server→client, method-bearing): answer it, never return it to the caller.
            if let data = line.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let method = obj["method"] as? String
            {
                if let handler = incomingRequestHandler {
                    if let response = await handler(line) {
                        _ = await transport.writeDirect(response)
                        inboundResponses[method, default: 0] += 1
                        log.info("Responded to inbound '\(method)' from '\(endpoint.name)'")
                    }
                } else {
                    log.warning("Dropping unhandled inbound '\(method)' from '\(endpoint.name)'")
                }
                continue
            }
            if let data = line.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let error = obj["error"] as? [String: Any]
            {
                let msg = error["message"] as? String ?? "Unknown error"
                throw MCPClientError.protocolError(msg, stderr: stderrTail.snapshot())
            }
            return line
        }
    }

    /// Cleans up the subprocess and the transport.
    private func cleanup() async {
        await cleanupProcess()
        await transport.close()  // Actor close() handles pipe cleanup internally
        status = .disconnected
        #if os(macOS)
        process = nil
        #else
        processHandle = nil
        #endif
    }

    // MARK: - Child lifecycle (reconnect detection + auto recovery)

    /// Termination handler, called when the child exits (Process schedules it on an
    /// internal thread; a Task jumps back into the actor's isolation).
    /// - After a manual disconnect: record only, never reconnect.
    /// - Unexpected exit: status stays `.connected` (the next request() detects and
    ///   reconnects); the termination status is captured for exact-value tests.
    /// Process is unavailable on iOS, and the caller launchProcess is os(macOS), so the same gate holds here.
    #if os(macOS)
    nonisolated private func onChildExit(_ proc: Process) {
        let code: Int32 = proc.terminationStatus
        let signal: Int32 = proc.terminationReason == .uncaughtSignal ? proc.terminationStatus : 0
        // Jump back into the actor domain to update state.
        Task {
            await self.applyChildExit(status: code, signal: signal)
        }
    }
    #endif

    private func applyChildExit(status: Int32, signal: Int32) {
        self.childExitStatus = signal != 0 ? signal : status
        // status stays .connected (the next request() sees process.isRunning==false).
        // reconnectionAttempts is NOT incremented here: reconnectOrFail() adds per attempt
        // and attemptConnection() resets on success, so an unexpected exit never miscounts.
    }

    /// Starts one drain for stderr: writes into ``MCPStderrTail`` and logs line by line
    /// (codex `executor_process_transport.rs:465-487` does both). The log is for the field;
    /// the tail is for this caller's refusal text.
    ///
    /// Blocking `read(2)`, not `FileHandle.read(upToCount:)`: the latter measured 13–23 s per
    /// line on this host's macOS 27 beta (the same measurement sits in the
    /// ``MCPStdioTransport`` header; stdout already moved to the raw fd). The pipe decides
    /// the thread's lifetime: the child exits ⇒ the write end closes ⇒ `read` returns 0 ⇒
    /// the thread ends itself. The closure **strongly holds** the `Pipe`, so the fd cannot be
    /// closed early by Foundation's deinit while the thread reads. No manual `close`: `Pipe`
    /// closes the fd on release, and closing twice would hit a reused fd number.
    private func startStderrDrain(_ pipe: Pipe) {
        let tail = stderrTail
        let log = self.log
        let program = endpoint.stdioCommand
        // `.userInitiated`, not `.utility`: the drain's output is the sentence a caller reads
        // at the moment of failure, and at utility QoS a loaded host starved it past the whole
        // evidence window (measured 10-26, full suite: 150 ms after a child's exit the tail
        // held 0 lines and had not reached EOF -- the block had not started). The bytes are
        // not lost, they sit in the pipe; only the diagnosis was late.
        DispatchQueue.global(qos: .userInitiated).async {
            let fd = pipe.fileHandleForReading.fileDescriptor
            guard fd >= 0 else {
                _ = tail.finish()
                return
            }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    for line in tail.append(Data(buffer[0 ..< n])) {
                        log.info("MCP server stderr (\(program)): \(line)")
                    }
                    continue
                }
                if n < 0, errno == EINTR { continue }
                break  // n == 0: EOF (the child exited or closed stderr); other errors end it too
            }
            if let last = tail.finish() {
                log.info("MCP server stderr (\(program)): \(last)")
            }
        }
    }

    /// Takes the evidence. Already-held evidence, or a pipe at EOF (nothing was ever
    /// written), returns at once; only "the child just died and the last lines may sit in
    /// the pipe" polls, capped at 40×25 ms = 1 s (the reader needs EOF to collect the rest;
    /// probes measure in seconds, so this window changes no budget).
    ///
    /// Deliberately a **count**, not `ContinuousClock.now + …`: this file's gate
    /// (`MCPTimeoutDeliveryTests.scanFloors`) rules that a response wait carries exactly one
    /// deadline and it belongs to the caller. This is a bounded clean-up poll, not a response
    /// wait. A count neither brushes that rule nor can ever read as a second budget home
    /// (a second absolute deadline in this same file is precisely why that gate exists).
    private func stderrEvidence() async -> String? {
        if let early = stderrTail.snapshot() { return early }
        if stderrTail.isEnded() { return nil }
        // 1 s of 25 ms looks, not 150 ms: the first look is free when the tail already has
        // bytes, and the ceiling exists for the one case the probe caught -- a drain block the
        // scheduler had not started 150 ms after the child died. Counted, not clocked, so this
        // stays a bounded clean-up poll and never reads as a second response deadline
        // (`MCPTimeoutDeliveryTests.scanFloors` owns that rule).
        for _ in 0 ..< 40 {
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(25))
            if stderrTail.isEnded() || stderrTail.snapshot() != nil { break }
        }
        return stderrTail.snapshot()
    }

    /// Recovers the connection after an unexpected exit.
    /// Success → `.connected`; failure → `.error` (later request() throws straight away,
    /// no retry, matching codex rmcp_client reconnect_failed_startup).
    private func connectViaPipeline() async throws {
        #if os(macOS)
        try await attemptConnection()
        #else
        throw MCPClientError.platformNotSupported
        #endif
    }

    /// Runs one full connection attempt (spawn the subprocess + initialize).
    /// Success → `.connected` and reconnectionAttempts resets; failure → `.error`.
    private func attemptConnection() async throws {
        #if os(macOS)
        guard process == nil else {
            log.warning("Already connected to '\(endpoint.name)'")
            return
        }
        status = .connecting
        lastError = nil
        do {
            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            // A new child is a new account: the previous round's cause of death must not leak into this round's diagnosis.
            stderrTail.reset()
            let proc = try launchProcess(stdin: stdinPipe, stdout: stdoutPipe, stderr: stderrPipe)
            process = proc
            startStderrDrain(stderrPipe)
            await transport.configurePipeMode(stdinPipe: stdinPipe, stdoutPipe: stdoutPipe)
            try await sendInitialize()
            status = .connected
            log.info("Connected to '\(endpoint.name)' (pid: \(proc.processIdentifier))")
        } catch {
            // A failed handshake must not orphan the spawned child: a server that never
            // answers `initialize` keeps running with the pipes this scope is about to
            // drop. Same escalation as disconnect.
            await cleanupProcess()
            process = nil
            status = .error
            // Keep both the type and the evidence: folding .childExited / .timeout into
            // .protocolError would leave the caller unable to tell "crashed" from "no answer".
            let enriched: MCPClientError
            if let mcp = error as? MCPClientError {
                enriched = mcp.withStderr(await stderrEvidence())
            } else {
                enriched = MCPClientError.protocolError(
                    error.localizedDescription, stderr: await stderrEvidence())
            }
            lastError = enriched.localizedDescription
            log.error("Connection failed for '\(endpoint.name)': \(enriched)")
            throw enriched
        }
        #else
        throw MCPClientError.platformNotSupported
        #endif
    }

    func reconnectOrFail() async throws {
        #if os(macOS)
        // The child has exited: clean up, then reconnect.
        if let proc = process {
            _ = proc.terminationStatus  // make sure terminationStatus has synced
            // Still running (extreme race): escalate so it cannot wedge the pipe or
            // outlive the reconnect — SIGTERM → grace → SIGKILL, the disconnect path's shape.
            await Self.terminateWithEscalation(proc)
            process = nil
            await transport.close()
        }
        status = .disconnected
        do {
            try await connectViaPipeline()
            reconnectionAttempts += 1  // only successful reconnects count
        } catch {
            status = .error
            // A failed reconnect still carries evidence: the new child's stderr answers why it will not wake.
            throw MCPClientError.notConnected(endpoint.name, stderr: await stderrEvidence())
        }
        #else
        throw MCPClientError.platformNotSupported
        #endif
    }

    // MARK: - Test hooks (exact-value tests drive the reconnect path with a simulated child crash)

    /// Terminates the child (simulating a crash) without triggering cleanup. The process
    /// handle and status==.connected stay, so the next request() hits the detection path and auto-reconnects.
    func testTerminateChild() {
        #if os(macOS)
        process?.terminate()
        #endif
    }

    /// Whether the child is still running (test polling anchor).
    func testChildRunning() -> Bool {
        #if os(macOS)
        return process?.isRunning ?? false
        #else
        return false
        #endif
    }

    /// Child PID (tests assert the new process differs from the old one).
    func testChildPID() -> Int32 {
        #if os(macOS)
        return process?.processIdentifier ?? -1
        #else
        return -1
        #endif
    }

    /// Last error description (tests assert the exact value).
    func testLastError() -> String? { lastError }

    /// Inbound-response counts by method. Exact-value test surface (elicit→1, ping→1).
    func testInboundResponses() -> [String: Int] { inboundResponses }

    /// Snapshot of the child's stderr tail (test surface: was the evidence really taken, was it truncated).
    func testStderrTail() -> String? { stderrTail.snapshot() }

    /// Terminates the child with escalation (see ``terminateWithEscalation(_:graceSeconds:)``).
    private func cleanupProcess() async {
        #if os(macOS)
        guard let proc = process else { return }
        await Self.terminateWithEscalation(proc)
        #endif
    }

    /// SIGTERM → bounded grace → SIGKILL. House shape: `ExecSessions` (killGraceSeconds,
    /// forceKill). `terminate()` alone leaves a child that ignores SIGTERM running after
    /// cleanup drops the handle — and MCP children are third-party code, the population
    /// least likely to behave. The bounded wait polls `isRunning`; by the time it reads
    /// false Foundation has reaped the child, so the status is readable straight after
    /// (ExecSessions' probe note). Testable on its own: a child that traps SIGTERM away
    /// must still be dead when this returns.
    ///
    /// The gate wraps the whole declaration, not just the body: a `Process`-typed
    /// parameter does not exist on iOS, so a body-only gate still fails the signature
    /// line (iOS compile-only leg, convicted 12-09 by `de71ca5d` riding it red 5 days).
    /// Same shape as `onChildExit` above.
    #if os(macOS)
    static func terminateWithEscalation(_ proc: Process, graceSeconds: TimeInterval = 2) async {
        guard proc.isRunning else { return }
        proc.terminate()
        let deadline = Date().addingTimeInterval(graceSeconds)
        while proc.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
    }
    #endif

    // MARK: - JSON helpers

    private func serializeJSON(_ obj: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: .sortedKeys)
        return String(decoding: data, as: UTF8.self)
    }

    /// Parses the tools/list response body.
    private func parseToolsListResponse(_ json: String) -> [[String: Any]] {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = obj["result"] as? [String: Any],
            let list = result["tools"] as? [[String: Any]]
        else {
            return []
        }
        return list
    }

    /// Parses the tools/call response body (Sendable-compatible). Delegates to
    /// `MCPBridge.parseToolCallJSON`, the single source of the structuredContent precedence chain (codex baseline).
    private func parseToolCallResponse(_ json: String) -> [[String: String]] {
        return MCPBridge.parseToolCallJSON(json)
    }
}

/// External MCP client errors.
enum MCPClientError: Error, LocalizedError {
    /// Not connected. `stderr` = the evidence the child itself left during the last
    /// connection attempt (nil = there truly was none).
    case notConnected(String, stderr: String?)
    /// Timeout, carrying the budget in force: "how long counts as a timeout" is a contract
    /// quantity the caller needs. Reporting only "timed out" sends people to look up a
    /// default that does not exist in the code.
    case timeout(String, TimeInterval, stderr: String?)
    case protocolError(String, stderr: String?)
    /// The child exited (the termination status rides along). The caller splits reconnect vs give up on it.
    case childExited(Int32, stderr: String?)
    case platformNotSupported

    // Same-name constructors without evidence: most sites genuinely have no stderr, and a
    // `nil` at every call site is noise. The evidence-bearing sites must write it out; those
    // are what this diagnosis exists for.
    static func notConnected(_ name: String) -> MCPClientError { .notConnected(name, stderr: nil) }
    static func timeout(_ name: String, _ seconds: TimeInterval) -> MCPClientError {
        .timeout(name, seconds, stderr: nil)
    }
    static func protocolError(_ detail: String) -> MCPClientError {
        .protocolError(detail, stderr: nil)
    }
    static func childExited(_ status: Int32) -> MCPClientError { .childExited(status, stderr: nil) }

    /// The stderr evidence this diagnosis carries (`nil` = there truly was none; never an invented "probably because").
    var stderrEvidence: String? {
        switch self {
        case .notConnected(_, let tail), .protocolError(_, let tail): return tail
        case .timeout(_, _, let tail), .childExited(_, let tail): return tail
        case .platformNotSupported:
            return nil
        }
    }

    /// Folds evidence into the diagnosis. The one landing point. Existing evidence is never
    /// overwritten: stating the same cause twice says nothing (`attemptConnection` re-wraps an
    /// inner error that already carries evidence, and the ?? here blocks the duplicate).
    func withStderr(_ tail: String?) -> MCPClientError {
        guard let tail, !tail.isEmpty else { return self }
        switch self {
        case .notConnected(let name, let existing):
            return .notConnected(name, stderr: existing ?? tail)
        case .timeout(let name, let seconds, let existing):
            return .timeout(name, seconds, stderr: existing ?? tail)
        case .protocolError(let detail, let existing):
            return .protocolError(detail, stderr: existing ?? tail)
        case .childExited(let status, let existing):
            return .childExited(status, stderr: existing ?? tail)
        case .platformNotSupported: return self
        }
    }

    /// The verdict alone (no evidence). The one home of these texts; do not copy a second one.
    var headline: String {
        switch self {
        case .notConnected(let name, _):
            "MCP client for '\(name)' is not connected"
        case .timeout(let name, let seconds, _):
            "MCP server '\(name)' did not answer within \(MCPTimeouts.describe(seconds))"
        case .protocolError(let detail, _):
            "MCP protocol error: \(detail)"
        case .childExited(let code, _):
            "MCP server process exited with status \(code)"
        case .platformNotSupported:
            "MCP stdio subprocess is not supported on this platform"
        }
    }

    /// Verdict + evidence: with no stderr it matches the old text word for word (appended, never rewritten).
    var errorDescription: String? {
        guard let tail = stderrEvidence, !tail.isEmpty else { return headline }
        return "\(headline) — stderr: \(tail)"
    }
}

/// The response budgets in force for one external MCP connection, seconds.
///
/// Sendable + one exit method: an actor's stored properties cannot be read across actors,
/// so "read the value in force" collapses into one type. The published surface, the log, and
/// the tests all read the two numbers the engine actually uses, never a second copy.
struct MCPRPCBudgets: Sendable, Equatable {
    let startupSeconds: TimeInterval
    let toolSeconds: TimeInterval

    /// The ONE budget resolution point: the client assembles itself with it, and the bridge
    /// ledger publishes the two about-to-apply numbers through it before any connect. Both
    /// readers take the same rule, so the surface cannot report a number the engine does not use.
    ///
    /// Out-of-range wire values were already refused at `$bridge/endpoint/connect` (field,
    /// range, sent value); clamping into allowedRange here means one caller bug costs one
    /// rounding, never a hang.
    static func resolve(
        endpointStartup: TimeInterval?,
        endpointTool: TimeInterval?,
        configStartup: TimeInterval?,
        configTool: TimeInterval?
    ) -> MCPRPCBudgets {
        MCPRPCBudgets(
            startupSeconds: MCPTimeouts.clamped(
                endpointStartup ?? configStartup ?? MCPTimeouts.startupDefault),
            toolSeconds: MCPTimeouts.clamped(
                endpointTool ?? configTool ?? MCPTimeouts.toolDefault))
    }

    /// One-line readable form for the log (`Logger.Message` rejects multi-line literal concatenation).
    var logWord: String {
        "startupTimeout=\(MCPTimeouts.describe(startupSeconds)) toolTimeout=\(MCPTimeouts.describe(toolSeconds))"
    }
}

/// Which response budget one JSON-RPC takes. The rule is a type; each number has one home.
enum MCPRPCPhase {
    /// Handshake and discovery: `initialize`, `tools/list`.
    case startup
    /// The task itself: `tools/call`.
    case tool
}
