// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Clock namespace. The two primitives of codex's `clock` namespace (0.150.1 HEAD, line-aligned):
///
///   curr_time  no args, returns the current UTC time `YYYY-MM-DD HH:MM:SS UTC`
///   sleep      `duration_ms` 1..43,200,000 (12 h) pauses the agent loop, reports the elapsed seconds
///
/// Baselines: codex `core/src/tools/handlers/current_time.rs` (NAMESPACE=`"clock"`,
/// TOOL_NAME=`"curr_time"`, output `current_time: "YYYY-MM-DD HH:MM:SS UTC"`)
/// + `core/src/tools/handlers/sleep.rs` (MAX_SLEEP_DURATION_MS=`12*60*60*1000`=43,200,000;
/// report=`Wall time: {wall_time_seconds:.4} seconds\n{Sleep completed.|Sleep interrupted by new input.`).
///
/// Position: codex-baseline general agent-loop primitives (read the time / wait under control).
/// Before this batch ocoreai registered neither (the info tool only has status/version/uptime;
/// ExecSessions' `Thread.sleep` is internal poll pacing, not a tool surface). ocoreai's tool names
/// are codex's exact `TOOL_NAME` values (`curr_time` / `sleep`), keeping the toolset's semantic
/// surface aligned with the upstream baseline (same precedent as the three `unified_exec` names and
/// the `view_image` shape alignment).
///
/// "New input wakes the wait early" is wired (10-21, borrowed from codex #55644 `305db3808c`).
/// That codex fix targets injections arriving *before* the wait/sleep starts: codex previously woke
/// only on a change over the activity subscription, so an injection already queued in turn_state
/// could not interrupt the wait it caused.
///
/// The ocoreai shape differs and is simpler: `SteerQueue.pendingCount(sessionKey:)` reads the
/// **current depth**, not a change notification, so "injected before the wait began" is covered by
/// construction; the cost is polling on a beat (see `SystemSleepBackend`: each round sleeps one
/// poll interval, never the deadline, per the AGENTS.md concurrency rule). The session key's one
/// setting point is `ToolRegistry.call` (propagated via `ToolInvocationContext.conversationKey`).
///
/// `SleepSteerWakeTests` pins both directions: a steer queued first must interrupt (the forward
/// case = the one codex fixed); a steer already drained must wake nobody again (the reverse case =
/// codex `take`s `has_pending_injection` clean together with the items). With no session key (MCP
/// entry / GUI disk-read / unit tests) the wait sleeps the full duration and reports
/// `Sleep completed.`, never claiming it can interrupt a steer on someone else's conversation.
import Foundation

// MARK: - curr_time

/// The time-provider seam. The one "real clock" boundary. The production implementation reads
/// `Date()`; tests inject a fixed timestamp so the report asserts offline (no wall clock touched).
protocol ClockTimeProvider: Sendable {
    func now() -> Date
}

struct SystemClockTimeProvider: ClockTimeProvider, @unchecked Sendable {
    // No shared mutable state (every now() reads Date() independently), so @unchecked Sendable is safe.
    nonisolated func now() -> Date { Date() }
}

/// The real-delay seam. The one "actually wait" boundary. Production uses `Task.sleep` (never
/// blocks the actor executor, matching ExecSessions' `Thread.sleep` discipline); tests inject a
/// fake that does not wait. The 12 h ceiling can be triggered safely, with duration and report
/// shape asserted offline, never slowing CI.
/// The endgame of one bounded wait: slept through, or woken early by this conversation's input.
enum SleepOutcome: Equatable, Sendable {
    case completed
    case interrupted
}

protocol SleepBackend: Sendable {
    /// Wait at most `milliseconds`; when `wakeCheck` says this conversation has input waiting,
    /// return `.interrupted` immediately.
    ///
    /// Check once before the first slice. This is exactly the case codex #55644 fixed: input
    /// queued **before** the wait starts must also end this wait.
    nonisolated func sleep(
        milliseconds: Int, wakeCheck: @escaping @Sendable () -> Bool
    ) async -> SleepOutcome
}

struct SystemSleepBackend: SleepBackend, @unchecked Sendable {
    // No shared mutable state (every sleep is an independent Task), so @unchecked Sendable is safe.
    /// Poll beat: each round sleeps one interval, never the deadline (AGENTS.md concurrency rule:
    /// a loop that sleeps to the deadline holds the waiter for the whole window no matter when the
    /// condition clears). 100 ms keeps a steer-wake imperceptible to the human without spinning hot.
    static let pollIntervalMs = 100

    nonisolated func sleep(
        milliseconds: Int, wakeCheck: @escaping @Sendable () -> Bool
    ) async -> SleepOutcome {
        var remaining = milliseconds
        while remaining > 0 {
            if wakeCheck() { return .interrupted }
            let slice = min(remaining, Self.pollIntervalMs)
            _ = try? await Task.sleep(nanoseconds: UInt64(slice) * 1_000_000)
            remaining -= slice
        }
        // The full duration has been slept; reporting interrupted now would claim a wait shorter
        // than what happened. A steer arriving only inside the last slice still enters the next
        // turn through the normal steer seam.
        return .completed
    }
}

/// `curr_time` pure core: fixed UTC format, no args. Format baseline = the codex
/// `current_time.rs` output schema description "Current UTC time formatted as YYYY-MM-DD HH:MM:SS UTC.".
enum ClockCurrentTime {
    /// Fixed UTC formatter (one per process, no per-call alloc; the 10-digit-second exact-value
    /// anchor `2026-08-27 12:34:56 UTC` asserts offline).
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// Report shape: `<YYYY-MM-DD HH:MM:SS> UTC` (exact, assertable offline).
    static func report(date: Date) -> String { formatter.string(from: date) + " UTC" }
}

// MARK: - sleep

/// `sleep` pure core: codex `sleep.rs` `MAX_SLEEP_DURATION_MS` = `12*60*60*1000`.
enum ClockSleep {
    /// Longest single pause = 12 h (codex's exact value).
    static let maxDurationMs = 43_200_000
    /// Smallest valid value = 1 ms (the lower bound of codex's `if !(1..=MAX_SLEEP_DURATION_MS)`).
    static let minDurationMs = 1

    struct Built: Equatable {
        let durationMs: Int
        let ok: Bool
    }

    /// `nil` (the model sent nothing) → refuse (codex `required: vec!["duration_ms"]`, never
    /// missing); `0`/negative → refuse (the lower bound of codex's `!(1..=MAX)`); above
    /// `maxDurationMs` → refuse (never a silent clamp; report the out-of-range value honestly so
    /// the model decides to shorten).
    static func build(_ raw: Int?) -> Built {
        guard let v = raw else { return Built(durationMs: 0, ok: false) }
        guard v >= minDurationMs, v <= maxDurationMs else { return Built(durationMs: v, ok: false) }
        return Built(durationMs: v, ok: true)
    }

    /// Report (codex `sleep.rs`'s original shape): `Wall time: {elapsed:.4f} seconds\n{message}`,
    /// message ∈ {`Sleep completed.`, `Sleep interrupted by new input.`}.
    ///
    /// `outcome` has no default. This word must come from the endgame the backend actually
    /// measured. A `.completed` default would let any caller that forgot the endgame default to
    /// claiming "slept through", which reports a wait shorter than what happened (invariant 2).
    static func report(elapsedSeconds: Double, outcome: SleepOutcome) -> String {
        let message =
            outcome == .interrupted ? "Sleep interrupted by new input." : "Sleep completed."
        return "Wall time: \(String(format: "%.4f", elapsedSeconds)) seconds\n\(message)"
    }

    /// The out-of-range refusal report (codex `RespondToModel("duration_ms must be between 1 and 43200000")`).
    static func outOfRange(raw: Int?) -> String {
        let got = raw.map(String.init) ?? "nil"
        return
            "sleep: error: duration_ms must be between \(minDurationMs) and \(maxDurationMs) (got \(got))"
    }
}

// MARK: - Wake seam (who can end this wait)

/// The one decision point for "does this conversation already have input waiting".
///
/// It reads only `SteerQueue.pendingCount(sessionKey:)`: the same key and the same dictionary the
/// engine's steer uses, never a second identity (env var / model id / process-global flag). A
/// drained steer's count drops to zero, so a steer already delivered to the model naturally cannot
/// wake the next wait (codex #55644 clears `has_pending_injection` with `std::mem::take` together
/// with the items, the same direction).
enum SleepWake {

    /// No conversation in place (MCP `tools/call`, GUI disk-read, FoundationModels route, unit
    /// tests) ⇒ no input can end this wait: sleep the full duration and report `Sleep completed.`.
    static let never: @Sendable () -> Bool = { false }

    /// Conversation in place: each poll round reads the **current depth**. Reading depth instead of
    /// subscribing to changes covers codex #55644's case (input queued before the wait starts) by
    /// construction, needing no extra pending flag.
    static func session(_ sessionKey: String) -> @Sendable () -> Bool {
        return { SteerQueue.shared.pendingCount(sessionKey: sessionKey) > 0 }
    }

    /// Which one this call uses is decided only by the one session-key source
    /// (`ToolInvocationContext.conversationKey`; the only setting point is `ToolRegistry.call`).
    static func forCurrentInvocation() -> @Sendable () -> Bool {
        guard let sessionKey = ToolInvocationContext.conversationKey else { return never }
        return session(sessionKey)
    }
}

// MARK: - Clients (seam + args binding)

enum CurrTimeClient {

    static let toolName = "curr_time"

    static func toolEntry(provider: ClockTimeProvider = SystemClockTimeProvider()) -> ToolEntry {
        ToolEntry.typed(
            name: toolName,
            toolset: "clock",
            argsType: Args.self,
            description:
                "Return the current time in UTC, formatted as `YYYY-MM-DD HH:MM:SS UTC`. "
                + "Use to check the wall clock before scheduling, comparing timestamps, "
                + "or deciding to wait; pairs with `sleep` to pace a turn.",
            schema: ToolSchema(parameters: [:])
        ) { _ in
            ClockCurrentTime.report(date: provider.now())
        }
    }

    struct Args: Codable, Sendable {}

    static func runForTool(provider: ClockTimeProvider = SystemClockTimeProvider()) -> String {
        ClockCurrentTime.report(date: provider.now())
    }
}

enum SleepClient {

    static let toolName = "sleep"

    static func toolEntry(backend: SleepBackend = SystemSleepBackend()) -> ToolEntry {
        ToolEntry.typed(
            name: toolName,
            toolset: "clock",
            argsType: Args.self,
            description:
                "Pause execution for `duration_ms` milliseconds (1...43200000, i.e. up to 12 h). "
                + "The wait ends early when new input arrives for this conversation (reported as "
                + "`Sleep interrupted by new input.`); otherwise it sleeps the full duration and "
                + "reports `Sleep completed.`. Both forms give the elapsed wall-clock time. Use "
                + "to pace retries or wait for an external condition whose readiness you can "
                + "re-check after the pause.",
            schema: ToolSchema(parameters: [
                "duration_ms": ToolParameter(
                    type: .integer,
                    description:
                        "How long to sleep in milliseconds. Must be between 1 and 43200000."
                )
            ])
        ) { args in
            await runForTool(
                durationMs: args.duration_ms,
                wakeCheck: SleepWake.forCurrentInvocation(),
                backend: backend
            )
        }
    }

    struct Args: Codable, Sendable {
        let duration_ms: Int?
    }

    static func runForTool(
        durationMs: Int?,
        wakeCheck: @escaping @Sendable () -> Bool,
        backend: SleepBackend = SystemSleepBackend()
    ) async -> String {
        let built = ClockSleep.build(durationMs)
        guard built.ok else { return ClockSleep.outOfRange(raw: durationMs) }
        let start = DispatchTime.now()
        let outcome = await backend.sleep(milliseconds: built.durationMs, wakeCheck: wakeCheck)
        let elapsed =
            Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
        return ClockSleep.report(elapsedSeconds: elapsed, outcome: outcome)
    }
}
