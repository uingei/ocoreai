// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Central tool registry. Actor-isolated, concurrent-safe registration and dispatch.
///
/// Security: checkFn preflight with TTL cache. Loop detection keys on process-local
/// `String.hashValue` for both the arguments and the answer, in-process identity only,
/// never persisted, never a security boundary (see `checkLoop`).
/// Audit: every tool call is logged via AuditTrail with trace ID and duration.
import Foundation
import Logging

/// Whitelist surface: filter produced tool specs down to the client-
/// declared names. OpenAI wire semantics, `tools[]` in the request IS the
/// tool whitelist for that call, so the advertised surface must be exactly
/// those names. A declared name that is not registered simply stays absent
/// (it has no spec); ordering follows the passed spec order. Zero forced
/// casts: the `function`/`name` slots are read with `as?` guards only.
///
/// Deliberately a module-level free function (not an actor method): the
/// engine's injection sites are nonisolated while `ToolRegistry` is
/// actor-isolated; a pure function over the already-produced specs sidesteps
/// the isolation seam entirely.
func toolSurfaceWhitelist(_ specs: [[String: any Sendable]], to names: [String]) -> [[String:
    any Sendable]]
{
    // Order = DECLARED order (wire order), not specs order: `specs` derives
    // from a [String: ToolEntry] dictionary whose values order is unstable,
    // so "spec order" is a fiction. Declared order is the only deterministic
    // order available, and it is also what OpenAI clients expect (grammar
    // branches and tool_choice:\"required\" first-tool tie-breaks ride order).
    var byName: [String: [String: any Sendable]] = [:]
    byName.reserveCapacity(specs.count)
    for spec in specs {
        guard
            let functionDict = spec["function"] as? [String: any Sendable],
            let name = functionDict["name"] as? String
        else { continue }
        byName[name] = spec
    }
    // seen-set: duplicate declared names must not duplicate the spec (the old
    // specs.filter shape was dedup-by-construction; preserve that invariant).
    var seen: Set<String> = []
    return names.compactMap { name in
        guard seen.insert(name).inserted else { return nil }
        return byName[name]
    }
}

/// JSON value → the `any Sendable` shape a `ToolSpec` slot holds.
///
/// Built structurally instead of casting a `[String: Any]` to
/// `[String: any Sendable]`: that implicit bridge is a runtime conformance check
/// which traps or silently drops the value depending on what the caller sent, and
/// a tool declaration must not half-arrive. Anything unrecognizable becomes
/// `NSNull` rather than disappearing with no trace.
func sendableJSONValue(_ value: Any) -> any Sendable {
    if let o = value as? [String: Any] {
        var out: [String: any Sendable] = [:]
        out.reserveCapacity(o.count)
        for (key, nested) in o { out[key] = sendableJSONValue(nested) }
        return out
    }
    if let a = value as? [Any] {
        return a.map { sendableJSONValue($0) }
    }
    if let s = value as? String { return s }
    if let n = value as? NSNumber {
        // NSNumber bridges Bool and numeric types through the same class on
        // Darwin: test the ObjC type encoding before falling back to intValue.
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
        if n.objCType.pointee == 0x64 /* 'd' double */ { return n.doubleValue }
        return n.intValue
    }
    if value is NSNull { return NSNull() }
    return NSNull()
}

/// `InferenceOptions.declaredToolSpecsJSON` → the spec dictionaries the surface is
/// built from. Malformed JSON or a non-array body yields `[]`: a declaration the
/// engine cannot read must not become a partial declaration.
func declaredToolSpecs(fromJSON json: String?) -> [[String: any Sendable]] {
    guard let json, let data = json.data(using: .utf8) else { return [] }
    guard
        let decoded = try? JSONSerialization.jsonObject(with: data),
        let array = decoded as? [Any]
    else { return [] }
    return array.compactMap { element in
        (sendableJSONValue(element) as? [String: any Sendable])
    }
}

/// The injection surface for one inference request. THE single choke (10-06
/// live-evidence flip, see `InferenceOptions.declaredToolNames`).
///
/// First principles: a model instructed over an advertised tool list will act
/// on it even when the caller never wanted tools (observed: 39-tool surface
/// on a no-tools request → hallucinated tool call → corrective echo →
/// assistant content became the corrective text). The wire default is now
/// ZERO tools; agentic clients declare their surface explicitly.
///
/// A declared name this server cannot execute is still **declared to the model**, using
/// the caller's own schema (`declaredSpecs`). Dropping it — this choke's pre-10-18 shape —
/// leaves a client that declared `get_weather` with no tool block at all: no call is
/// possible, and the answer comes back as prose with `finish_reason: stop` and zero
/// signal (measured 10-18, `mlx-community/gemma-4-e2b-it-4bit`). OpenAI wire semantics
/// put the caller in charge of executing what the caller declared (vllm/sglang never
/// execute at all), so the surface is the declaration; `localNames` — the subset this
/// server can run — is what decides dispatch.
/// Declaration, grammar and validation keep to one truth set; execution
/// ownership is a separate axis, not a reason to hide the declaration.
///
/// By default a registered name keeps the registry's schema (it is the schema this
/// server actually enforces at dispatch); a caller-only name carries the caller's.
/// External wire callers can instead opt into caller ownership, in which case their
/// spec wins a collision and the name is not locally executable.
///
/// `route` mirrors the engine log tags (`full route` / `whitelist route` /
/// `no-tools route`) so the log line is a testable assertion, not prose, and
/// reports the local/caller-owned split rather than a count that hides it.
func resolveToolSurface(
    specs: [[String: any Sendable]],
    declaredNames: [String]?,
    declaredSpecsJSON: String? = nil,
    callerOwnsDeclaredTools: Bool = false
) -> (surface: [[String: any Sendable]], localNames: Set<String>, route: String) {
    let declaredSpecs = declaredToolSpecs(fromJSON: declaredSpecsJSON)
    guard let declared = declaredNames else {
        return ([], [], "no-tools route (client declared no tools[])")
    }
    if declared.isEmpty {
        return ([], [], "no-tools route (declared [])")
    }
    var registryByName: [String: [String: any Sendable]] = [:]
    registryByName.reserveCapacity(specs.count)
    for spec in specs {
        guard
            let functionDict = spec["function"] as? [String: any Sendable],
            let name = functionDict["name"] as? String
        else { continue }
        registryByName[name] = spec
    }
    var callerByName: [String: [String: any Sendable]] = [:]
    if !declaredSpecs.isEmpty {
        callerByName.reserveCapacity(declaredSpecs.count)
        for spec in declaredSpecs {
            guard
                let functionDict = spec["function"] as? [String: any Sendable],
                let name = functionDict["name"] as? String
            else { continue }
            callerByName[name] = spec
        }
    }
    // DECLARED order (wire order), deduped by name. Same invariants as
    // `toolSurfaceWhitelist`, which this now supersets with the caller's specs.
    var seen: Set<String> = []
    var surface: [[String: any Sendable]] = []
    var localNames: Set<String> = []
    var callerOwned = 0
    for name in declared {
        guard seen.insert(name).inserted else { continue }
        if callerOwnsDeclaredTools, let spec = callerByName[name] {
            surface.append(spec)
            callerOwned += 1
        } else if let spec = registryByName[name] {
            surface.append(spec)
            localNames.insert(name)
        } else if let spec = callerByName[name] {
            surface.append(spec)
            callerOwned += 1
        }
    }
    let callerLabel = callerOwnsDeclaredTools ? "caller-owned" : "caller-only"
    return (
        surface,
        localNames,
        "whitelist route (\(localNames.count) local + \(callerOwned) \(callerLabel) of \(declared.count))"
    )
}

/// The tool surface a COUNTING pass must render into its template feed: exactly the
/// ``resolveToolSurface`` output an engine turn of the same declaration would get, so
/// `count_tokens` predicts the prompt the engine will prefill instead of a tools-blind
/// half of it (measured 11-27: 5 410 counted against 12 577 prefilled on a 12-tool
/// request). `nil` declared names = no-tools route, `[]` = declared empty → zero tools.
func toolSurfaceForCount(
    registry: ToolRegistry?,
    declaredNames: [String]?,
    declaredTools: [ToolDef]?,
    callerOwnsDeclaredTools: Bool = false
) async -> [[String: any Sendable]] {
    guard let declaredNames, !declaredNames.isEmpty else { return [] }
    let registrySpecs: [[String: any Sendable]] =
        if let registry { await registry.toToolSpecs() } else { [] }
    return resolveToolSurface(
        specs: registrySpecs,
        declaredNames: declaredNames,
        declaredSpecsJSON: openAIToolSpecsJSON(from: declaredTools),
        callerOwnsDeclaredTools: callerOwnsDeclaredTools
    ).surface
}

actor ToolRegistry {
    /// Audit trail for tool execution logging (nil = auditing disabled)
    private let auditTrail: AuditTrail?
    /// Codex-aligned lifecycle hooks for PreToolUse veto / PostToolUse observation.
    /// Default empty → hooks are opt-in via a non-empty `[Hook]` (e.g. `auditPolicy`,
    /// `destructiveOnly`, etc.). A `nil` matcher means the hook applies to every tool.
    /// See `Agents/Hooks/ToolHookRunner.swift` for the surface and semantics.
    internal let hookRunner: ToolHookRunner
    /// Read-only tool lookup table (published after registration changes)
    private var tools: [String: ToolEntry] = [:]
    /// Toolset → [tool name] mapping for batch queries
    private var byToolset: [String: [String]] = [:]
    /// Read-only whitelist. These tools may execute concurrently
    private let readOnlyWhitelist: Set<String>
    /// Destructive blacklist. These tools must execute serially
    private let destructiveBlacklist: Set<String>

    /// Loop detection: tracks (tool_name, last_input_hash) to prevent cycles
    /// Identical-call history for the loop net, bucketed by the conversation that made the call.
    ///
    /// A loop is a property of one agent's turn sequence, so the streak has to live in that
    /// conversation's bucket: measured 10-21, four `sleep(duration_ms:8000)` calls from four
    /// *different* sessions within 60 s tripped `loopDetected` on the fourth, because the
    /// registry is process-wide and keyed only on (tool, args). One client's repeats therefore
    /// refused another client's legitimate call. The same cross-conversation interference this
    /// repo already closed on the session pool (`SessionIsolationTests`) and on the steer wake
    /// (`ToolInvocationContext.conversationKey`).
    ///
    /// Calls with no conversation key (inbound MCP `tools/call`, a proactive GUI read, a unit
    /// harness) share one `process` bucket, which keeps the net intact where no identity exists
    /// rather than disabling it.
    private var executionHistory:
        [(scope: String, name: String, hash: String, time: ContinuousClock.Instant)] = []

    /// Bucket for calls that arrive without a conversation. See ``executionHistory``.
    static let loopScopeNoConversation = "process"
    private let maxHistoryDepth = 3

    /// Zero-new-information accounting for one exact call, and the end of its rope.
    ///
    /// Two kinds of event count, because both produce nothing: a refusal (the call never
    /// ran, and `executionHistory` records only attempts that reached the handler, so
    /// before this ladder a refusal advanced no state and the same `loopDetected` was
    /// renewable forever) and a byte-identical answer (the call ran and said exactly what
    /// the model already had). Only a DIFFERENT answer resets it. A *different tool*
    /// succeeding says nothing about whether this call has anything left to give, and
    /// clearing on any success let a caller alternate two calls forever without either
    /// strike climbing.
    ///
    /// Scope is the turn where the lane can name one (`call(..., turnToken:)`), matching
    /// codex's per-turn accounting (`AGENTS.md` § Open records the divergence this closes);
    /// where no token exists the conversation is the scope and `ladderMemory` is the only
    /// expiry, so a runaway. Measured at ~0.6 s per round. Cannot outwait it.
    private struct ZeroGain {
        var identicalAnswers = 0
        var refusals = 0
        var answer = ""
        var last: ContinuousClock.Instant
        var strikes: Int { identicalAnswers + refusals }
    }
    private var zeroGain: [String: ZeroGain] = [:]
    private var zeroGainOrder: [String] = []
    /// Memory hygiene only. The registry outlives every conversation. Dropping in
    /// insertion order mirrors `recordExecution`'s trim.
    private let zeroGainCapacity = 100
    /// Eight zero-new-information events for one call, terminal on the ninth. Measured,
    /// not picked: at two strikes the net cut a task that would have escaped (one eval
    /// task took two refusals, then finished its fix; CHANGELOG `loop-stall`). The
    /// runaway this exists for never escapes at any count, so the cap only has to clear
    /// what a recovering model demonstrably needed. Re-measure it, do not tune it blind.
    private let maxZeroGainStrikes = 8
    /// How long a ladder entry survives when no turn token scopes it.
    private let ladderMemory: Duration = .seconds(600)

    /// Attempts one turn has made, and when it last asked. Scoped exactly like the loop net's
    /// turn scope and aged the same way: the registry is process-wide and outlives every
    /// conversation. Refused attempts count, because a refusal that cost the turn nothing is a
    /// refusal that can be renewed (the lesson ``ZeroGain`` records).
    private struct TurnAttempts {
        var attempts = 0
        var last: ContinuousClock.Instant
    }
    private var turnAttempts: [String: TurnAttempts] = [:]
    private var turnAttemptOrder: [String] = []
    private let turnAttemptCapacity = 100

    /// Exec failure circuit breaker (absorbs codex #41454 `GoalAccountingState`).
    ///
    /// Scope: the tools that RUN a command. codex counts failures of `exec`, and its `exec`
    /// is the one-shot runner (`ToolName::plain("exec_command")`, ExecTools.swift:11) plus
    /// the trio that drives a live session. The set named only the trio, so the mechanism
    /// whose entire purpose is to stop an agent grinding a failing exec surface was inert
    /// for the tool the default toolset actually runs, and both breaker tests exercised
    /// `exec_shell`, so nothing covered the name that matters.
    ///
    /// Count: a handler execution failure (reaching the catch below). Preflight errors
    /// (notFound / denied / loop) throw BEFORE `do`. They are not handler failures and do
    /// not count (codex: `Blocked` / `Failed{handler_executed:false}` do not advance the
    /// streak).
    ///
    /// What that excludes, deliberately and identically to upstream: a command that RUNS and
    /// exits non-zero is a delivered result, not a handler failure (codex maps `Ok(_)` to
    /// `Completed{success}`, and only `Failed{handler_executed:true}` advances the streak,
    /// `accounting.rs:143-149`, `registry.rs:885-888`). So this breaker stops a broken run
    /// surface (spawn/exec errors), not a failing program; the "grinding a red test" shape is
    /// the verify gap (`docs/agent/long-horizon-goal.md`), not this net.
    /// Trips: 3 consecutive handler failures → the 4th call is refused before the handler
    /// runs (codex: `consecutive_execution_failure_turns >= 3` blocks the goal).
    /// Divergence, kept on purpose: upstream counts per TURN and blocks the GOAL
    /// (`accounting.rs:151-172`); we count per CALL inside a conversation and refuse the
    /// call, because there is no goal object on the wire faces to block. Consequence: ours
    /// trips sooner than codex would on the same transcript.
    /// Resets: a successful tool call in the same scope (codex: `successful_tool`) and TTL
    /// expiry (same 60s window convention as the loop net above).
    ///
    /// Streaks are bucketed per conversation, for the reason `executionHistory` already
    /// records: the registry is process-wide, and three failures from three clients inside
    /// the window must not refuse a fourth client's command.
    private var execFailureStreaks: [String: (streak: Int, last: ContinuousClock.Instant)] = [:]
    private let execFailureThreshold = 3
    private let execFailureTTL: Duration
    private let execHostTools: Set<String>

    /// 审批 broker（codex `ExecApprovalRequest` 通路）；`nil` 时 `.ask` 保持硬拒
    /// （回归保护：无 UI 面时不得静默放行）。
    private let approvalBroker: ApprovalBroker?
    let logger: Logger

    init(
        readOnlyWhitelist: [String] = ["search_files", "read_file", "memory_search"],
        destructiveBlacklist: [String] = [
            "write_file", "delete_file", "exec_command", "execute_code",
            "exec_shell", "write_stdin", "exec_poll",
        ],
        auditTrail: AuditTrail? = nil,
        hooks: [Hook] = [],
        approvalBroker: ApprovalBroker? = nil,
        /// TTL for the exec-host failure breaker. `.zero` = never trippable
        /// (used by tests to exercise the expiry branch deterministically).
        execFailureTTL: Duration = .seconds(60),
        execHostTools: Set<String>? = nil,
        log: Logger = Logger(label: "ocoreai.tools.registry"),
    ) {
        self.readOnlyWhitelist = Set(readOnlyWhitelist)
        self.destructiveBlacklist = Set(destructiveBlacklist)
        self.auditTrail = auditTrail
        self.hookRunner = ToolHookRunner(hooks: hooks)
        self.approvalBroker = approvalBroker
        self.execFailureTTL = execFailureTTL
        // `nil` = the default run surface (an empty set is a caller saying "no tool
        // runs", which must stay meaningful).
        if let runTools = execHostTools {
            self.execHostTools = runTools
        } else {
            self.execHostTools = Self.execHostToolNames
        }
        logger = log
    }

    /// The tools that RUN a command. One home for the set the exec breaker scopes to and
    /// the verify surface asks about ("did anything execute against what was written?").
    /// A second copy elsewhere is where one of them would drift. `nonisolated` so the
    /// synchronous audit rendering can read it; the value is an immutable Set of String.
    nonisolated static let execHostToolNames: Set<String> = [
        "exec_command", "exec_shell", "write_stdin", "exec_poll",
    ]

    // MARK: - Registration

    /// Register a new tool entry.
    /// - Parameter entry: The tool to register.
    /// - Throws: ``ToolError`` if a tool with the same name already exists.
    func register(_ entry: ToolEntry) async throws {
        guard tools[entry.name] == nil else {
            logger.warning("Tool '\(entry.name)' already registered — skipping")
            return
        }

        // Preflight checkFn
        let check = await entry.checkFn()
        if !check {
            // Silent-failure fix: 旧行为只 throw, 调用方 27 处 `try?` 全部
            // silent-swallow, tool 默默消失用户无法察觉. 现补 warning 日志
            // (0 cost, 不改变 API 签名, try? 调用点零改动), 失败原因
            // (平台门/权限/依赖缺失)留痕于 audit/日志, 可事后审计.
            logger.warning(
                "Tool '\(entry.name)' checkFn failed — not registered (preflight rejected)"
            )
            throw ToolError.checkFailed(entry.name)
        }

        tools[entry.name] = entry
        // Index by toolset
        byToolset[entry.toolset, default: []].append(entry.name)
        logger.info("Registered tool: \(entry.name) [\(entry.toolset)]")
    }

    // MARK: - Lookup

    /// Find a tool by name
    func lookup(_ name: String) -> ToolEntry? {
        tools[name]
    }

    /// List all registered tool names
    func listTools() -> [String] {
        Array(tools.keys).sorted()
    }

    /// List all registered tool entries (name + schema). Used to expose tools
    /// to Fast Path callers for function calling.
    func listToolEntries() -> [(name: String, toolset: String, schema: ToolSchema)] {
        tools.values.compactMap { entry in
            (entry.name, entry.toolset, entry.schema)
        }
    }

    /// Convert all registered tools to OpenAI-format ToolDef array.
    /// Bridges ToolRegistry → InferenceRequest / AgentLoop tool definitions.
    func toToolDefs() -> [ToolDef] {
        tools.values.compactMap { entry in
            entry.toToolDef()
        }
    }

    /// List tools in a specific toolset
    func listByToolset(_ toolset: String) -> [String] {
        byToolset[toolset] ?? []
    }

    /// List tools registered from a specific MCP endpoint source.
    func listByMcpSource(_ source: String) -> [String] {
        tools.values.filter { $0.mcpSource == source }.map(\.name)
    }

    /// Get schema for a tool
    func schema(for name: String) -> ToolSchema? {
        tools[name]?.schema
    }

    // MARK: - Execution

    /// Shared security preflight for a tool call. PreToolUse hooks (allow/deny/ask)
    /// and the user-approval broker (`.ask` → pending → decision).
    ///
    /// Codex baseline: the `ExecApprovalRequest` chokepoint applies to **all**
    /// tool execution, including MCP-routed sensitive actions (#41094 routes
    /// marked MCP actions to the synchronous reviewer). ocoreai parity: this is
    /// the single gate. Local tools via `call`, external MCP tools via
    /// `MCPBridge.routeToExternalServers`. The hook's reason always carries the
    /// gate context (`.ask(let reason)`); hooks with `matcher == nil` apply to
    /// every tool (codex "no matcher → global"), so MCP tool names need no
    /// per-name enumeration.
    ///
    /// Extracted from `call`. Local-tool behavior is unchanged: same verdict
    /// order, same broker path, same deny reasons, same log lines.
    /// Security preflight for **local** tool calls: a hook verdict governs; a call no
    /// hook claims is gated by what the tool declared at registration
    /// (`ToolEntry.isDestructive` ∪ blacklist). The gate reads the declaration, so a new
    /// side-effecting tool is under approval before anyone adds it to a matcher.
    /// - Throws: ``ToolError/denied(reason:):`` on `.deny` or user denial.
    func securityPrecheck(
        toolName: String, arguments: String, headless: Bool = false
    ) async throws {
        // An ask only means something where someone can answer it: with no broker wired
        // there is no adjudicator, and this stays the hooks-only surface harnesses use.
        let ungated: HookVerdict =
            (approvalBroker != nil && isDestructive(toolName))
            ? .ask(reason: "destructive tool call")
            : .allow
        try await securityGate(
            toolName: toolName, arguments: arguments,
            ungated: ungated, headless: headless
        )
    }

    /// Security gate for **external (MCP)** tool calls. Codex makes MCP calls
    /// first-class approval objects: `ApprovalAction::McpToolCall`
    /// (`core/src/tools/approvals.rs:112`) is decided by the approval policy,
    /// not by hook enumeration, `mcp_tool_call.rs:1497` (`OnRequest` default
    /// → user approval surface; policy `Never` → denied). External tool names
    /// are unbounded (server-manifest driven), so a per-MCP-name hook is not
    /// the model: a call no hook claims still routes through the broker, where
    /// the policy decides,
    ///   - `.never`  → broker auto-denies          (codex `Never` → denied)
    ///   - `.auto`   → broker auto-approves        (codex sandbox-allow surface)
    ///   - `.interactive` (default) → user decides (codex `OnRequest` default)
    ///   - no broker wired → hard deny (same regression protection as local)
    /// Without this, MCP calls bypassed approval under the default wiring
    /// (7-name local hook never matches an external name → `.allow`).
    /// - Throws: ``ToolError/denied(reason:):`` on deny path.
    func securityPrecheckExternal(toolName: String, arguments: String) async throws {
        try await securityGate(
            toolName: toolName, arguments: arguments,
            ungated: .ask(
                reason: "External MCP tool — operator approval required (no hook claims this call)"),
            headless: false
        )
    }

    /// 外部 MCP server 的 elicit（user-verification）请求裁决面。
    ///
    /// codex `555b82afa9`（Add opt-in MCP user-verification transport）：
    /// verification 请求路由到 approval surface，**不静默 cancel**。
    /// `.never` → deny；`.auto` → pass；`.interactive` → 用户裁决（挂起/恢复）。
    /// ocoreai 同语义：复用 `securityGate` 同一 chokepoint（与
    /// `securityPrecheckExternal` 同路），不建第二条判定路径。
    /// - Throws: ``ToolError/denied(reason:):`` on decline path（caller 映射为 wire `decline`）。
    func securityElicitationAccepts(server: String, message: String) async throws {
        try await securityGate(
            toolName: "mcp_elicit[\(server)]",
            arguments: message.isEmpty ? "(no message)" : message,
            ungated: .ask(
                reason: "External MCP server '\(server)' is requesting user confirmation (elicit)"),
            headless: false
        )
    }

    /// Shared gate body. `ungated` = effective verdict when NO hook claims the
    /// call (local: `.allow`; external: `.ask` → policy/broker decides).
    private func securityGate(
        toolName: String, arguments: String, ungated: HookVerdict, headless: Bool = false
    ) async throws {
        // PreToolUse hook veto. Codex `HookEventName.preToolUse`.
        // A single deny/ask from any matching hook short-circuits here,
        // BEFORE the ungated fallback applies. A `nil`/`"*"` matcher hook
        // applies to every tool (mirrors codex "no matcher → global"), that
        // remains the way to force-deny a specific external tool by name.
        let verdict = await hookRunner.evaluatePreToolUse(
            toolName: toolName, arguments: arguments)
        let effective: HookVerdict
        if case .allow = verdict {
            effective = ungated
        } else {
            effective = verdict
        }
        switch effective {
        case .deny(let reason):
            logger.info("Tool '\(toolName)' denied by PreToolUse hook")
            throw ToolError.denied(reason: reason)
        case .ask(let reason):
            // User-approval gate. Codex `ExecApprovalRequest` → TUI cell →
            // `ReviewDecision`.
            //
            // headless surface（wire HTTP 消费者、非 GUI / in-process 客户端）：
            // codex `codex-rs/exec/src/lib.rs:566`. Headless 消费者无法被询问
            // 审批，`.interactive`（`.ask`）裁决被 coerce 为 fail-closed 拒绝，
            // 不 park 在 broker（外部进程不能替本机 GUI 的人审批）。
            //
            // 策略分流（App.swift 把 SettingsStore.approvalPolicy 注入 broker
            // 构造，UI 热切 setPolicy）：
            //  • `.auto`. Codex 沙箱语义「不问、放行」；headless 与 GUI 同等
            //     语义（策略显式选择自主），不应被 headless 短路误杀。
            //  • `.never`. Broker 内即拒；headless 同样拒绝（原因串对齐）。
            //  • `.interactive`。保留 headless fail-closed 回归（pin 测试
            //     `headlessAskIsDeniedFailClosed`）。
            //
            // 无 broker：所有 `.ask` 均 fail-closed（headless 或非 headless），
            // 不静默放行。
            if let broker = approvalBroker {
                let policy = await broker.policy
                switch policy {
                case .auto:
                    logger.info("Tool '\(toolName)' auto-approved (policy: auto)")
                    break
                case .never:
                    // Contract alignment: the .never reject reason
                    // is the broker's canonical "auto-denied" string
                    // (pinned by ApprovalTests:289). My gate must not
                    // invent a parallel string or two contracts emerge.
                    let denyReason = "auto-denied"
                    logger.info("Tool '\(toolName)' auto-denied (policy: never)")
                    throw ToolError.denied(reason: denyReason)
                case .interactive:
                    if headless {
                        let denyReason =
                            "denied: interactive approval is not available on this (headless) channel"
                        logger.info(
                            "Tool '\(toolName)' requires approval but caller is headless — denying fail-closed"
                        )
                        throw ToolError.denied(reason: denyReason)
                    }
                    let decision = await broker.request(
                        toolName: toolName, arguments: arguments, reason: reason)
                    switch decision {
                    case .approved, .approvedForSession:
                        break
                    case .denied(let denyReason):
                        logger.info("Tool '\(toolName)' denied by user")
                        throw ToolError.denied(reason: denyReason)
                    }
                }
            } else {
                logger.info("Tool '\(toolName)' requires approval (no broker) — denying")
                if headless {
                    logger.info("Tool '\(toolName)' headless — no broker available — fail-closed")
                }
                throw ToolError.denied(reason: reason)
            }
        case .allow:
            break
        }
    }

    /// Dispatch a tool call after safety checks.
    /// - Parameters:
    ///   - name: Tool name to invoke
    ///   - arguments: JSON-encoded argument string
    ///   - caller: Optional caller identity for audit trail (default: "unknown")
    ///   - conversationKey: The conversation that owns this call, when the caller has one,
    ///     the exact string ``SteerQueue`` is keyed by, published to
    ///     ``ToolInvocationContext/conversationKey`` for the duration of the handler so a
    ///     waiting tool can tell whose input may end its wait. `nil` (an inbound MCP
    ///     `tools/call`, a proactive GUI read, a unit harness) means no conversation owns it,
    ///     and the tool must not claim session-scoped behaviour.
    ///   - workspaceDirectory: Explicit per-turn cwd. Nil preserves the active session/global
    ///     fallback; a non-nil value covers the whole call, including security hooks.
    ///   - onExecutionStart: Called once with the clock instant the **execution window** opens,
    ///     after the approval decision, so a human's thinking time is never billed to the tool
    ///     (codex #57207 attributes the approval wait apart; the transcript chip is named for the
    ///     tool). A denied call never fires it, and its caller times the whole denial if it wants one.
    /// - Returns: Tool result string
    /// - Throws: ``ToolError`` on validation or execution failure
    func call(
        _ name: String, arguments: String, caller: String = "unknown", headless: Bool = false,
        conversationKey: String? = nil, turnToken: String? = nil,
        workspaceDirectory: String? = nil,
        onExecutionStart: (@Sendable (ContinuousClock.Instant) -> Void)? = nil
    ) async throws -> String {
        guard let workspaceDirectory else {
            return try await callImpl(
                name, arguments: arguments, caller: caller, headless: headless,
                conversationKey: conversationKey, turnToken: turnToken,
                onExecutionStart: onExecutionStart)
        }
        return try await SessionWorkspace.$workspaceDirectory.withValue(workspaceDirectory) {
            try await callImpl(
                name, arguments: arguments, caller: caller, headless: headless,
                conversationKey: conversationKey, turnToken: turnToken,
                onExecutionStart: onExecutionStart)
        }
    }

    private func callImpl(
        _ name: String, arguments: String, caller: String = "unknown", headless: Bool = false,
        conversationKey: String? = nil, turnToken: String? = nil,
        onExecutionStart: (@Sendable (ContinuousClock.Instant) -> Void)? = nil
    ) async throws -> String {
        // 0a. Exec-host state guard (absorbs codex #41454): a blocked exec host
        //      is refused BEFORE any hook/approval. Asking the user for a call
        //      we know we will refuse is a wart, and codex blocks the goal
        //      before the exec attempt itself.
        // The owning conversation scopes the breaker, the loop net and the audit for
        // this call; one binding so no site re-derives it and drifts.
        let loopScope = conversationKey ?? Self.loopScopeNoConversation
        // Two scopes, on purpose. Authorization, steering and audit follow the
        // conversation (who is allowed, whose input can interrupt, whose log this is).
        // Loop accounting follows the TURN. The unit codex counts in, so a call that was
        // refused while the model was stuck does not stay charged against it for the rest
        // of the day, and a fresh message buys a fresh budget. Without a token the turn
        // cannot be named, so the conversation stands in and `ladderMemory` is the only
        // expiry: degradation, not a disabled net.
        let turnScope = turnToken == nil ? loopScope : "\(loopScope)#\(turnToken!)"
        try checkExecBreaker(name: name, scope: loopScope)

        // The turn's own ceiling, counted here because this is the choke every dispatch crosses:
        // both engine lanes, the direct GUI calls and external MCP `tools/call`. A ceiling a lane
        // could decline to install is not a ceiling. Without a turn token there is no turn to
        // bound, and stretching a per-turn ceiling over a conversation would refuse honest work
        // later (``TurnBudget``'s contract).
        let turnDecision: TurnBudget.Decision? =
            turnToken == nil ? nil : accountTurnAttempt(scope: turnScope)
        if case .refuse(let attempts, let cap)? = turnDecision {
            // Refused before the preflight: asking the person to approve a call the turn may no
            // longer afford is the wart `checkExecBreaker` refuses for the same reason.
            // The log line is what a board trace reads: a refusal that reached the ceiling and a
            // refusal that was too tight look identical in a score, and differ entirely in this line.
            logger.warning(
                "Turn tool budget exhausted for '\(name)': attempt \(attempts) of ceiling \(cap)"
            )
            throw ToolError.turnBudgetExhausted(attempts: attempts, cap: cap)
        }

        // 0. Security preflight (PreToolUse hooks + approval broker gate),
        //    shared with the external-MCP path (see `securityPrecheck`).
        try await securityPrecheck(toolName: name, arguments: arguments, headless: headless)

        // The human (or hook) wait above is the person's time, not the tool's. From here the
        // window is machine work, and that is the window the caller's duration is allowed to
        // carry. A caller that reports one passes this instant to its timing home.
        onExecutionStart?(ContinuousClock.now)

        // 1. Lookup
        guard let entry = tools[name] else {
            throw ToolError.notFound(name)
        }

        // 2. Loop detection keyed on what the call would return, hashed process-locally
        //    (String.hashValue, in-process identity only, never persisted, never a
        //    security boundary). `loopIdentity` folds a file's freshness into a read's
        //    identity so a re-read after an edit is not mistaken for a repeat.
        let inputHash = String(
            format: "%llX",
            Self.loopIdentity(name: name, arguments: arguments)
                .hashValue)
        try checkLoop(
            entry: entry, inputHash: inputHash,
            scope: turnScope,
            arguments: arguments)

        // 3. Destructive calls were gated at the security precheck above. No lock lives
        //    here: both lanes hand calls to the registry one at a time (native loop,
        //    MTP per-iteration), so serialization is not this registry's claim to make.

        // 4. Begin audit trail
        let token: AuditToken?
        if let at = auditTrail {
            let argsMap: [String: String] =
                if let data = arguments.data(using: .utf8),
                    let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: String]
                {
                    decoded
                } else {
                    ["raw": arguments]
                }
            token = await at.beginCall(
                caller: caller, toolName: name, toolset: entry.toolset, arguments: argsMap)
        } else {
            token = nil
        }

        // 5. Execute
        //    PostToolUse hooks fire AFTER the handler returns, on both success and
        //    failure paths, so an observation hook can log both outcomes (codex
        //    semantics. Hooks are observation-only here; the verdict is ignored).
        do {
            // The owning conversation travels here and nowhere else: one task local, set at
            // the single chokepoint every dispatch goes through, so a tool that waits can ask
            // "is input pending for THIS turn?" without inventing a second identity (codex
            // #55644. Input injected before a wait must still interrupt it).
            let result = try await ToolInvocationContext.$conversationKey.withValue(
                conversationKey
            ) {
                try await entry.handler(arguments)
            }
            recordExecution(
                name, hash: inputHash,
                scope: turnScope)
            // Exec-breaker reset (codex #41454: any successful tool clears the
            // streak in the turn). Success of ANY tool, not just the exec
            // surface. Breaks the "consecutive" run, matching `successful_tool`.
            resetExecBreaker(scope: loopScope)
            // Did this call answer anything new, or repeat itself word for word? That is the
            // only evidence the ladder cares about (see `ZeroGain`).
            recordLadderAnswer(
                scope: turnScope, name: name, inputHash: inputHash, result: result)
            // Complete audit on success
            if let t = token {
                await auditTrail?.completeToken(t, status: .success, result: result)
            }
            // Claim/audit cross-check input (Models/ClaimVsAudit.swift): this is the one
            // chokepoint every dispatch goes through. Native ChatSession loop, MTP loop,
            // direct GUI calls and external MCP `tools/call`, so "did this turn change any
            // file" is answered here and nowhere else. A shell call is not a witnessed write
            // (`WriteEvidence.unobserved`): a read-only-`curl` turn must not claim a mutation
            // and silence the honesty line.
            let evidence = ToolMutationLedger.writeEvidence(
                name: name, isReadOnly: isReadOnly(name))
            if evidence == .reported {
                await ToolMutationLedger.shared.record(
                    SuccessfulMutation(
                        tool: name, target: Self.mutationTarget(in: arguments),
                        turnToken: turnToken))
            }
            await ToolAttemptLedger.shared.record(
                ToolAttempt(
                    tool: name, target: Self.mutationTarget(in: arguments),
                    evidence: evidence, outcome: .succeeded, failure: nil,
                    turnToken: turnToken))
            await hookRunner.firePostToolUse(
                toolName: name, arguments: arguments, result: result, error: nil)
            // Secret redaction (codex main-axis baseline, `secrets/sanitizer.rs`):
            // a tool result is the agent's highest-traffic secret leak surface,
            // shell `stdout`, `.env`, and config content reach the model context
            // and a later turn can echo it out (chat / SSE client / memory).
            // Best-effort, well-known shapes only; see SecretRedactor for scope.
            let redacted = SecretRedactor.redact(result)
            // Halfway to the ceiling the model is told, on the channel it already reads. The
            // ladder above saw the un-appended bytes, so a warning cannot make two answers look
            // different to the zero-gain net.
            if case .warn(let used, let cap)? = turnDecision {
                return redacted + "\n" + TurnBudget.warningLine(used: used, cap: cap)
            }
            return redacted
        } catch {
            // Count the attempt even when it FAILS: the loop net (L183 / checkLoop)
            // must see repeated identical calls, and a tool that keeps erroring was
            // previously invisible to it, only the success path (L225) recorded.
            // That let an agent grind a broken tool with identical args past the
            // declared "≥ maxHistoryDepth identical calls" cap. See
            // ToolRegistryTests.repeatedFailuresAreLoopDetected for the exact-value lock.
            recordExecution(
                name, hash: inputHash,
                scope: turnScope)
            // Exec-breaking (codex #41454): a HANDLER failure on the exec surface
            // advances the consecutive-failure streak. Only exec-host tools count
            // (codex scopes to `exec`); only failures that got this far count
            // (preflight rejections threw earlier and are not handler failures).
            recordExecFailure(name: name, scope: loopScope)
            // The failure half of the audit record (Models/ClaimVsAudit.swift): successes alone
            // cannot tell "tried and missed" from "never tried", and only the chokepoint knows
            // that a handler was reached at all.
            await ToolAttemptLedger.shared.record(
                ToolAttempt(
                    tool: name, target: Self.mutationTarget(in: arguments),
                    evidence: ToolMutationLedger.writeEvidence(
                        name: name, isReadOnly: isReadOnly(name)),
                    outcome: .failed, failure: Self.failureLine(of: error),
                    turnToken: turnToken))
            // Complete audit on error
            if let t = token {
                await auditTrail?.completeToken(
                    t, status: .error, result: error.localizedDescription)
            }
            await hookRunner.firePostToolUse(
                toolName: name, arguments: arguments, result: nil,
                error: error.localizedDescription)
            // If handler already threw a ToolError, re-throw without double-wrapping
            if let toolErr = error as? ToolError {
                throw toolErr
            }
            let sanitized = sanitizeError(error)
            throw ToolError.executionFailed(sanitized)
        }
    }

    // MARK: - Safety

    /// The thing a mutating call acted on, for the audit notice ("app.toml", not "edit_file").
    /// Nil when the arguments name nothing file-like: the notice then falls back to tool names
    /// rather than guessing a path.
    static func mutationTarget(in arguments: String) -> String? {
        guard let data = arguments.data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for key in ["path", "file_path", "file", "filename", "command", "cmd"] {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// One redacted line naming why a dispatched call failed.
    ///
    /// Multi-line refusals (`edit_file` quotes the file's own lines back) would bury the cause in
    /// an audit line meant to name it, and a secret on line 3 must not travel further than the
    /// tool result already carried it, so: redact, then take the first non-empty line, capped.
    static func failureLine(of error: Error) -> String {
        let text = SecretRedactor.redact(error.localizedDescription)
        let line =
            text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init)
            ?? text
        if line.count <= ToolAttemptLedger.failureLineLimit {
            return line
        }
        let end = line.index(line.startIndex, offsetBy: ToolAttemptLedger.failureLineLimit)
        return String(line[..<end]) + "…"
    }

    /// Check if a tool is read-only (safe for concurrent execution)
    func isReadOnly(_ name: String) -> Bool {
        readOnlyWhitelist.contains(name)
    }

    /// Check if a tool is destructive (must serialize)
    func isDestructive(_ name: String) -> Bool {
        destructiveBlacklist.contains(name) || tools[name]?.isDestructive == true
    }

    /// Sanitize error output to prevent prompt injection
    private func sanitizeError(_ error: Error) -> Error {
        let msg = error.localizedDescription
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return NSError(
            domain: "ocoreai.tool.sanitized", code: 0, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    /// Identical-call loop detection, within one conversation's recent history.
    private func checkLoop(
        entry: ToolEntry,
        inputHash: String,
        scope: String,
        arguments: String
    ) throws {
        // Clean old entries (> 60 seconds)
        let now = ContinuousClock.now
        executionHistory.removeAll { $0.time.duration(to: now) >= .seconds(60) }
        pruneLadder(now: now)

        // Check for recent identical calls (cycle = same tool + same input ≥ maxDepth times)
        let recentCount = executionHistory.count(where: {
            $0.scope == scope && $0.name == entry.name && $0.hash == inputHash
        })

        guard recentCount < maxHistoryDepth else {
            // A bare `loopDetected(read_file)` is a wall: it names neither what was repeated
            // nor what to do instead, and the model answers it by repeating again (measured:
            // 68 identical refusals in one 21-task scoreboard run). Same discipline as
            // `nearestLinesHint` for `edit_file`. The refusal stays strict, the message
            // becomes correctable.
            let remedy: String
            if entry.name == "read_file" || entry.name == "search_files" {
                remedy =
                    "what it returned is already in this conversation — stop re-reading and act:"
                    + " apply the change now with edit_lines (the `N|` numbers you read) or"
                    + " edit_file, or answer the user with what you have"
            } else {
                remedy =
                    "do not send this call again unchanged — vary the arguments, use another tool,"
                    + " or answer the user with what you have"
            }
            // A refusal is an event that produced nothing, so it climbs the ladder; the
            // first ones still read as correctable feedback, and past the cap the verdict
            // turns terminal instead of repeating the same sentence louder.
            let key = ladderKey(scope: scope, name: entry.name, inputHash: inputHash)
            var gain = zeroGain[key] ?? ZeroGain(last: now)
            if zeroGain[key] == nil { zeroGainOrder.append(key) }
            gain.refusals += 1
            gain.last = now
            zeroGain[key] = gain

            if gain.strikes > maxZeroGainStrikes {
                throw ToolError.loopStalled(
                    "\(entry.name) with \(Self.loopSignature(arguments)) produced nothing new "
                        + "\(gain.strikes) times in a row (\(gain.identicalAnswers) byte-identical "
                        + "answers, \(gain.refusals) refusals) — it will NOT run again this "
                        + "turn. Sending it again changes nothing: act on what you already have "
                        + "(edit_lines takes the `N|` numbers you read) or answer the user "
                        + "with what you have.")
            }
            throw ToolError.loopDetected(
                "\(entry.name) with \(Self.loopSignature(arguments)) called \(recentCount + 1) "
                    + "times in 60 s — \(remedy)")
        }
    }

    /// What this call would actually return, as far as the loop net can tell.
    ///
    /// A `read_file` whose file changed since the last read carries new information even
    /// when the arguments match byte for byte. Refusing that call is doubly wrong: it
    /// blocks the model from verifying its own edit (Execute → Verify is the mission's
    /// spine), and it makes the refusal's own sentence. "what it returned is already in
    /// this conversation". Untrue. Statting one file is what makes that sentence honest.
    /// Other tools keep argument identity; the answer digest in `recordLadderAnswer` still
    /// catches their repeats one step later, once the bytes prove nothing changed.
    static func loopIdentity(name: String, arguments: String) -> String {
        guard name == "read_file",
            let data = arguments.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let raw = obj["path"] as? String
        else {
            return arguments
        }
        let attrs = try? FileManager.default.attributesOfItem(
            atPath: FileTools.resolve(raw).path)
        let size = (attrs?[.size] as? Int) ?? -1
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        return "\(arguments)|\(size)|\(mtime)"
    }

    /// A short fingerprint of the repeated call. Only addressing keys are echoed: an argument
    /// may hold file content, and a refusal travels back into model context as a wire surface,
    /// so a tool result is not where a body gets quoted (see `SecretRedactor`'s reasoning).
    static func loopSignature(_ arguments: String) -> String {
        guard let data = arguments.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return "the same arguments"
        }
        let keys = [
            "path", "pattern", "query", "command", "url", "offset", "start_line", "end_line",
        ]
        var parts: [String] = []
        for key in keys {
            guard let value = obj[key] else { continue }
            if let text = value as? String {
                parts.append("\(key)=\(text.prefix(80))")
            } else if let number = value as? Int {
                parts.append("\(key)=\(number)")
            } else if let flag = value as? Bool {
                parts.append("\(key)=\(flag)")
            }
        }
        return parts.isEmpty ? "the same arguments" : parts.joined(separator: ", ")
    }

    /// Record a successful execution for loop detection
    private func recordExecution(_ name: String, hash: String, scope: String) {
        executionHistory.append(
            (scope: scope, name: name, hash: hash, time: ContinuousClock.now))
        // Trim history
        if executionHistory.count > 100 {
            executionHistory.removeFirst(50)
        }
    }

    // MARK: - Exec-host failure breaker (absorbs codex #41454)

    /// Refuse an exec-surface call once 3 consecutive handler failures are recorded
    /// within the TTL window for this conversation (codex `execution_failure_goal`: `>= 3`).
    private func checkExecBreaker(name: String, scope: String) throws {
        // TTL: a streak older than the window no longer counts. The same 60s convention as
        // `checkLoop` above. A `.zero` TTL therefore means "always stale", i.e. the breaker
        // is never trippable, which is how tests exercise the expiry branch.
        guard let recorded = execFailureStreaks[scope] else { return }
        if recorded.last.duration(to: .now) >= execFailureTTL {
            execFailureStreaks[scope] = nil
            return
        }
        guard
            execHostTools.contains(name),
            recorded.streak >= execFailureThreshold
        else { return }
        logger.warning(
            "Exec-host breaker engaged: \(recorded.streak) consecutive handler failures (window \(execFailureTTL.formatted())) — refusing '\(name)'"
        )
        throw ToolError.breakerEngaged(name)
    }

    /// A successful tool call clears the consecutive-failure run for its own conversation
    /// (codex: `successful_tool` in the turn resets `consecutive_execution_failure_turns`).
    /// Other conversations' streaks are left alone. One client's good run does not buy
    /// another client's breaker back.
    private func resetExecBreaker(scope: String) {
        execFailureStreaks[scope] = nil
    }

    /// The one key shape for the ladder, shared by the refusal path and the answer path so
    /// "the same call" cannot mean two different things.
    private func ladderKey(
        scope: String, name: String, inputHash: String
    ) -> String {
        "\(scope)|\(name)|\(inputHash)"
    }

    /// Whether this call added information. Identical bytes mean it did not, and that is
    /// counted; different bytes are the ONE event that makes repeating legitimate, so they
    /// clear the ladder for this call (and only for this call).
    private func recordLadderAnswer(
        scope: String, name: String, inputHash: String, result: String
    ) {
        let key = ladderKey(scope: scope, name: name, inputHash: inputHash)
        let digest = String(format: "%llX", result.hashValue)
        var gain = zeroGain[key] ?? ZeroGain(last: ContinuousClock.now)
        if zeroGain[key] == nil { zeroGainOrder.append(key) }
        if gain.answer.isEmpty {
            gain.answer = digest
        } else if gain.answer == digest {
            gain.identicalAnswers += 1
        } else {
            gain = ZeroGain(answer: digest, last: ContinuousClock.now)
        }
        gain.last = ContinuousClock.now
        zeroGain[key] = gain
        pruneLadder(now: gain.last)
    }

    /// Age out entries the ladder can no longer attribute to a live turn, and cap the map:
    /// the registry is process-wide and outlives every conversation.
    private func pruneLadder(now: ContinuousClock.Instant) {
        zeroGain = zeroGain.filter { $0.value.last.duration(to: now) < ladderMemory }
        zeroGainOrder = zeroGainOrder.filter { zeroGain[$0] != nil }
        while zeroGainOrder.count > zeroGainCapacity {
            // Oldest first, unconditionally: a dropped entry re-enters fresh on its next call.
            let dropped = zeroGainOrder.removeFirst()
            zeroGain[dropped] = nil
        }
    }

    /// Count one attempt against its turn and return what the turn may still do.
    ///
    /// Called before the preflight, so the count answers "what did this turn ask for", not
    /// "what did this turn get". Returns the decision for the attempt just counted.
    private func accountTurnAttempt(scope: String) -> TurnBudget.Decision {
        let now = ContinuousClock.now
        var entry = turnAttempts[scope] ?? TurnAttempts(last: now)
        if turnAttempts[scope] == nil { turnAttemptOrder.append(scope) }
        entry.attempts += 1
        entry.last = now
        turnAttempts[scope] = entry
        pruneTurnAttempts(now: now)
        return TurnBudget.decision(attempts: entry.attempts)
    }

    /// Age out turns no live request has touched and cap the map, on `pruneLadder`'s pattern.
    /// A dropped turn re-enters fresh, which costs a runaway its head start, not the net.
    private func pruneTurnAttempts(now: ContinuousClock.Instant) {
        turnAttempts = turnAttempts.filter { $0.value.last.duration(to: now) < ladderMemory }
        turnAttemptOrder = turnAttemptOrder.filter { turnAttempts[$0] != nil }
        while turnAttemptOrder.count > turnAttemptCapacity {
            let dropped = turnAttemptOrder.removeFirst()
            turnAttempts[dropped] = nil
        }
    }

    /// Count a handler failure on the run surface (codex: `Failed { handler_executed: true }`
    /// on `exec` only). Non-exec tools are ignored. Codex does not let other tool failures
    /// advance the exec-failure goal.
    private func recordExecFailure(name: String, scope: String) {
        guard execHostTools.contains(name) else { return }
        let now = ContinuousClock.now
        let prior = execFailureStreaks[scope]
        let carried =
            prior != nil && prior!.last.duration(to: now) < execFailureTTL
        execFailureStreaks[scope] = (
            streak: carried ? prior!.streak + 1 : 1, last: now
        )
        // Long-lived server: drop streaks whose window has closed, so the map cannot grow
        // with every session that ever failed an exec.
        if execFailureStreaks.count > 64 {
            for key in execFailureStreaks.keys.filter({
                execFailureStreaks[$0]!.last.duration(to: now) >= execFailureTTL
            }) {
                execFailureStreaks[key] = nil
            }
        }
    }

    // MARK: - Lifecycle

    /// Unregister a single tool by name.
    /// - Returns: `true` if the tool was found and removed.
    func unregister(_ toolName: String) -> Bool {
        guard let entry = tools.removeValue(forKey: toolName) else {
            logger.warning("Unregister miss: \(toolName)")
            return false
        }
        // Remove from toolset index
        if var names = byToolset[entry.toolset] {
            names.removeAll { $0 == toolName }
            if names.isEmpty {
                byToolset.removeValue(forKey: entry.toolset)
            } else {
                byToolset[entry.toolset] = names
            }
        }
        logger.info("Unregistered tool: \(toolName)")
        return true
    }

    /// Batch-unregister all tools that came from a specific MCP endpoint.
    func unregisterToolsFromSource(_ source: String) {
        let toolNames = listByMcpSource(source)
        _ = toolNames.map { unregister($0) }
        if !toolNames.isEmpty {
            logger.info("Batch-unregistered \(toolNames.count) tools from MCP source: \(source)")
        }
    }

    /// Convert all registered tools to MLXLMCommon-style `[ToolSpec]` for ChatSession.
    /// ToolSpec == `[String: any Sendable]` matching upstream OpenAI function-calling schema.
    /// Each parameter includes `["type": ..., "description": ...]` dict. Aligns with
    /// upstream ToolParameter.schema behavior (MLXLMCommon/Tool/ToolParameter.swift).
    ///
    /// array 参数带 `items`、object 参数带 `required`（递归）。否则嵌套
    /// 结构全丢（update_plan.plan 变裸 array<string>）。对齐上游
    /// `ToolParameterType.schemaType`（array→items / object→required）+ ocoreai 自有
    /// `buildParametersJSON()`（ToolEntry.swift），三处同形（合成分一律排序，见 ToolSchemaCanonical）。
    func toToolSpecs() -> [[String: any Sendable]] {
        tools.values.map { entry in
            func propSchema(_ param: ToolParameter) -> [String: any Sendable] {
                var s: [String: any Sendable] = ["type": param.type.rawValue]
                if !param.description.isEmpty {
                    s["description"] = param.description
                }
                if let items = param.items {
                    s["items"] = propSchema(items)
                }
                if let required = param.required, !required.isEmpty {
                    s["required"] = required
                }
                if let properties = param.properties, !properties.isEmpty {
                    var props: [String: any Sendable] = [:]
                    for (k, v) in properties { props[k] = propSchema(v) }
                    s["properties"] = props
                }
                return s
            }
            var properties: [String: any Sendable] = [:]
            for (paramName, param) in entry.schema.parameters {
                properties[paramName] = propSchema(param)
            }
            var params: [String: any Sendable] = ["type": "object", "properties": properties]
            // Explicit required subset (MCP inputSchema.required, passed through faithfully)
            // wins: the caller's ordering belongs to the request and stays untouched.
            // No declaration (built-in convention: every property required) → synthesize in
            // SORTED order. Dictionary iteration order rides a per-process hash seed, so raw
            // order changes bytes across restarts (the 10-23 class). Rule and reasoning:
            // ToolSchemaCanonical; live gate: probe 33 (byte compare across cold starts).
            if let req = entry.schema.required {
                params["required"] = req
            } else if !entry.schema.parameters.isEmpty {
                params["required"] = ToolSchemaCanonical.sortedRequired(
                    entry.schema.parameters.keys)
            }
            return [
                "type": "function" as any Sendable,
                "function": [
                    "name": entry.name as any Sendable,
                    // 描述透传: 优先用工具自带 description;缺失时回退
                    // 干净合成行(绝不泄源码文本如 `\(entry.name)` 插值被转义后的字面量).
                    "description":
                        (entry.description.isEmpty
                        ? "Tool: \(entry.name) [\(entry.toolset)]"
                        : entry.description) as any Sendable,
                    "parameters": params as any Sendable,
                ] as [String: any Sendable],
            ] as [String: any Sendable]
        }
    }
}
