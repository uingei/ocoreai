// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ExecSessionsTests. Session exec surface (exec_shell / write_stdin /
/// exec_poll, `ExecSessionManager`) exact-value gate.
///
/// Additive to the pinned `ExecCommandToolTests` (blocking `exec_command`):
/// - spawn: fast command completes inside the yield window
///   (`completed` + `exit code: 0`)
/// - spawn: long command outlives the window
///   (`completed == false`, `exit code: -1` while alive)
/// - write_stdin interactive: `cat` echoes stdin → round-trip
/// - exec_poll: pure poll returns the same report shape, no stdin touch
/// - kill: SIGTERM → exit code 143, terminated note
/// - kill/poll after a later spawn: a finished session stays addressable
///   (retention = idle TTL + ceiling, not "drop all finished at spawn")
/// - clampYieldMs: exact bounds 250 / 30_000 (codex `mod.rs` constants)
/// - truncate: boundary at maxReportChars (parity with ExecTools)
/// - destructive gate: exec_shell `.ask` w/o broker → denied, handler
///   must NOT run (regression contract, mirrors exec_command gate)
/// - bootstrap: the three tools are registered in the shell toolset
///
/// Every test that spawns a live child calls `shutdown()` on the shared
/// manager via `defer`. The suite must leave zero live processes.
import Foundation
import Testing

@testable import ocoreai

// NOTE on test isolation: all suites share `ExecSessionManager.shared`.
// Tests that spawn a LIVE child must kill their specific session id before
// finishing (per-test scope); NONE of them call the global `shutdown()`,
// a global kill racing a parallel suite's live child is exactly the failure
// this suite must not reproduce. Orphaned children at process exit are
// harmless (stdin pipe closes → EOF; `sleep` is reaped when the runner dies,
// and the next run's fresh process never sees them).

// MARK: - Pure helpers (no actor hop)

@Suite("ExecSessionManager — pure helpers (exact values)")
struct ExecSessionsHelperTests {

    @Test("clampYieldMs — below floor → 250, in range → identity, above ceiling → 30_000")
    func clampYieldBounds() {
        #expect(ExecSessionManager.clampYieldMs(1) == 250)
        #expect(ExecSessionManager.clampYieldMs(0) == 250)
        #expect(ExecSessionManager.clampYieldMs(-500) == 250)
        #expect(ExecSessionManager.clampYieldMs(250) == 250)
        #expect(ExecSessionManager.clampYieldMs(10_000) == 10_000)
        #expect(ExecSessionManager.clampYieldMs(30_000) == 30_000)
        #expect(ExecSessionManager.clampYieldMs(60_000) == 30_000)
        #expect(ExecSessionManager.clampYieldMs(10 * 60 * 1000) == 30_000)
    }

    @Test("clamp defaults — floor 250 / ceiling 30_000 / default 10_000 (codex parity)")
    func clampConstants() {
        #expect(ExecSessionManager.clampMinYieldMs == 250)
        #expect(ExecSessionManager.clampMaxYieldMs == 30_000)
        #expect(ExecSessionManager.defaultYieldMs == 10_000)
    }

    @Test("retention budget — live 16, finished 32, idle 1h")
    func retentionConstants() {
        #expect(ExecSessionManager.maxLive == 16)
        #expect(ExecSessionManager.maxFinished == 32)
        #expect(ExecSessionManager.finishedIdleSeconds == 3_600)
    }

    @Test(
        "finishedToCollect — idle past the TTL first, then the oldest past the ceiling",
        arguments: [
            (ceiling: 3, expected: [Int]()),  // at the ceiling: nothing goes
            (ceiling: 2, expected: [7]),  // one over: the oldest fresh goes
            (ceiling: 1, expected: [7, 8]),
            (ceiling: 0, expected: [7, 8, 9]),  // ceiling 0 collects every finished entry
        ])
    func finishedRetentionFreshOnly(ceiling: Int, expected: [Int]) {
        let fresh = [(id: 7, ageSeconds: 5.0), (id: 8, ageSeconds: 3.0), (id: 9, ageSeconds: 1.0)]
        #expect(
            ExecSessionManager.finishedToCollect(fresh, idleSeconds: 60, ceiling: ceiling)
                == expected)
    }

    @Test("finishedToCollect — aged entries leave regardless of the ceiling, survivors exact")
    func finishedRetentionMixed() {
        let agedOnly = [(id: 1, ageSeconds: 3_600.0), (id: 2, ageSeconds: 61.0)]
        #expect(
            ExecSessionManager.finishedToCollect(agedOnly, idleSeconds: 60, ceiling: 2) == [1, 2])
        let mixed = [
            (id: 1, ageSeconds: 120.0), (id: 2, ageSeconds: 10.0), (id: 3, ageSeconds: 2.0),
        ]
        #expect(
            ExecSessionManager.finishedToCollect(mixed, idleSeconds: 60, ceiling: 1) == [1, 2])
        #expect(
            ExecSessionManager.finishedToCollect(mixed, idleSeconds: 60, ceiling: 2) == [1])
        #expect(ExecSessionManager.finishedToCollect([], idleSeconds: 60, ceiling: 2) == [])
    }

    @Test("clampEmptyYieldMs — codex empty-poll regime 5_000–300_000 (process_manager.rs:828)")
    func clampEmptyYieldBounds() {
        #expect(ExecSessionManager.clampEmptyYieldMs(1) == 5_000)
        #expect(ExecSessionManager.clampEmptyYieldMs(0) == 5_000)
        #expect(ExecSessionManager.clampEmptyYieldMs(-5_000) == 5_000)
        #expect(ExecSessionManager.clampEmptyYieldMs(250) == 5_000)  // below floor → floor
        #expect(ExecSessionManager.clampEmptyYieldMs(5_000) == 5_000)
        #expect(ExecSessionManager.clampEmptyYieldMs(29_999) == 29_999)
        #expect(ExecSessionManager.clampEmptyYieldMs(30_000) == 30_000)  // in-band, no cap at 30_000
        #expect(ExecSessionManager.clampEmptyYieldMs(300_000) == 300_000)
        #expect(ExecSessionManager.clampEmptyYieldMs(600_000) == 300_000)  // above ceiling → ceil
        #expect(ExecSessionManager.clampEmptyYieldMs(10 * 60 * 1000) == 300_000)
        #expect(ExecSessionManager.emptyYieldMinMs == 5_000)
        #expect(ExecSessionManager.emptyYieldMaxMs == 300_000)
        #expect(ExecSessionManager.emptyYieldDefaultMs == 5_000)
    }

    // The truncation boundary used to be pinned here against `ExecSessionManager.truncate`.
    // That copy is gone: the sessioned surface routes its report through `ExecTools.format`,
    // and `ExecCommandToolTests.truncateBoundary` pins the same bytes exactly. What is left
    // to pin is the part only this surface can prove — the shared contract reaches a live
    // child's report, silence included. That test lives in `ExecSessionsSpawnTests`.
}

// MARK: - Spawn (yield + persist)

@Suite("ExecSessionManager — spawn")
struct ExecSessionsSpawnTests {

    @Test("fast command completes inside yield window (exit 0, completed report)")
    func spawnCompletes() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let res = try await m.spawn(command: "echo exec-shell-ok-431", yieldMs: 5000)
        #expect(res.completed)
        #expect(res.report.contains("exec-shell-ok-431"))
        #expect(res.report.contains("exit code: 0"))
        #expect(res.report.contains("end of process output"))
        #expect(res.sessionId >= 1)
    }

    /// The sessioned surface shares `ExecTools`' report, so the silence it now states is
    /// this surface's promise too: `true` writes nothing and exits 0.
    @Test("a command that writes nothing says so (shared silence contract)")
    func spawnSilent() async throws {
        let m = ExecSessionManager.shared
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let res = try await m.spawn(command: "true", yieldMs: 5000)
        #expect(res.completed)
        #expect(res.report == ExecTools.noOutputLine + "\nend of process output\nexit code: 0")
    }

    @Test("non-zero exit (7) surfaces in the completed report")
    func spawnExit7() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let res = try await m.spawn(
            command: "echo out-line; echo err-line >&2; exit 7", yieldMs: 5000)
        #expect(res.completed)
        #expect(res.report.contains("out-line"))
        #expect(res.report.contains("--- stderr ---"))
        #expect(res.report.contains("err-line"))
        #expect(res.report.contains("exit code: 7"))
    }

    @Test("back-to-back reaped children finalize on wall clock (runner wedge regression)")
    func spawnExitCascade() async throws {
        // Regression guard for the macOS 26 CI hang: the finalize path
        // must read `terminationStatus` of an already-reaped child
        // WITHOUT a second blocking `waitUntilExit()`. On the macOS 26
        // runner that redundant wait wedged the whole 60-min job right
        // at this exact test class. N back-to-back spawn→poll cycles
        // must all land with their EXACT exit codes inside a hard wall
        // clock. A stall now shows up as a bounded local failure
        // (seconds), not an unbounded CI timeout.
        //
        // 09-15 flake fix: the yield contract is best-effort "≤ yieldMs",
        // under CI load the reaper can legitimately take >500ms, in which
        // case `spawn` CORRECTLY returns `completed: false` (codex regime
        // semantics, `drainBlocking` finalizes only if the child is dead in
        // window). The old hard `spawn.completed` assertion punished that
        // correct behavior → CI flake. Finalization is now asserted AFTER a
        // poll (empty-stdin regime clamps to a 5s finalize window; an
        // already-finalized session short-circuits at `writeStdin` L344),
        // which is deterministic once the child is dead. Exact exit codes
        // 7–11 are still the assertion (weak "count>0" assertions stay
        // rejected per test-quality ironclad rules).
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let t0 = Date()
        for i in 0 ..< 5 {
            let status = 7 + i
            let res = try await m.spawn(command: "exit \(status)", yieldMs: 500)
            // Poll finalizes the reaped child; a wedged reaper would keep
            // returning !completed → the exact-exit assertion below then
            // fails fast (bounded), exactly the regression this class guards.
            let poll = try await m.poll(sessionId: res.sessionId, yieldMs: 200)
            #expect(poll.completed, "cycle \(i) did not finalize via poll")
            #expect(poll.report.contains("end of process output"))
            #expect(poll.report.contains("exit code: \(status)"), "poll cycle \(i)")
        }
        let dt = Date().timeIntervalSince(t0)
        #expect(dt < 15, "spawn/poll cycles must stay on wall clock, got \(dt)s")
    }

    @Test("live child outlives yield window → not completed, exit placeholder -1")
    func spawnStillAlive() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let t0 = Date()
        let res = try await m.spawn(command: "sleep 30", yieldMs: 400)
        #expect(!res.completed)
        #expect(res.report.contains("exit code: -1"))
        #expect(res.report.contains("end of process output"))
        // 400ms yield must NOT block the actor executor for seconds.
        #expect(Date().timeIntervalSince(t0) < 15)
        let id = res.sessionId
        // The session is pollable after the yield window.
        #expect(await m.contains(id))
        let poll = try await m.poll(sessionId: id, yieldMs: 300)
        #expect(!poll.completed)
        #expect(poll.report.contains("exit code: -1"))
        // Per-test cleanup: kill OUR session only (never the global
        // shutdown. Other suites may own live children in parallel).
        let note = try await m.kill(sessionId: id)
        #expect(note.contains("terminated"))
        let after = try await m.poll(sessionId: id, yieldMs: 300)
        #expect(after.completed)
    }

    @Test("empty command → zsh no-op exit 0 (NOT a crash)")
    func spawnEmptyCommand() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let res = try await m.spawn(command: "", yieldMs: 3000)
        #expect(res.completed)
        #expect(res.report.contains("exit code: 0"))
    }
}

// MARK: - Interactive (write_stdin / exec_poll)

@Suite("ExecSessionManager — interactive (write_stdin / exec_poll)")
struct ExecSessionsInteractiveTests {

    @Test("write_stdin round-trip — `cat` echoes stdin bytes to stdout")
    func stdinRoundTrip() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let spawn = try await m.spawn(command: "cat", yieldMs: 3000)
        #expect(!spawn.completed, "cat must stay alive waiting on stdin")
        #expect(spawn.report.contains("exit code: -1"))

        let id = spawn.sessionId
        let w = try await m.writeStdin(sessionId: id, data: "ping-431", yieldMs: 4000)
        // cat flushes line-buffered; 'ping-431' without newline still
        // reaches the write() → visible in the delta.
        #expect(w.report.contains("ping-431"))
        #expect(!w.completed)

        // exec_poll (no stdin write) on a `cat` that hasn't EOF: no new
        // bytes, still alive, same report shape.
        let p = try await m.poll(sessionId: id, yieldMs: 500)
        #expect(!p.completed)
        #expect(p.report.contains("end of process output"))

        // Kill (SIGTERM) to end the session: signal-status semantics give
        // "exit code: 15" (see ExecSessionsKillTests.killLive).
        _ = try await m.kill(sessionId: id)
        let after = try? await m.poll(sessionId: id, yieldMs: 500)
        #expect(after?.completed == true)
        #expect(after?.report.contains("exit code: 15") == true)
    }

    @Test("write_stdin on unknown session → ToolError")
    func stdinUnknownSession() async {
        let m = ExecSessionManager.shared
        #expect(
            (try? await m.writeStdin(sessionId: 999_999, data: "x", yieldMs: 500)) == nil,
            "expected an error for an unknown session")
    }

    @Test("poll on unknown session → ToolError")
    func pollUnknownSession() async {
        let m = ExecSessionManager.shared
        #expect((try? await m.poll(sessionId: 888_888, yieldMs: 500)) == nil)
    }
}

// MARK: - Kill

@Suite("ExecSessionManager — kill")
struct ExecSessionsKillTests {

    @Test("kill live child → SIGTERM + termination note + exact signal status")
    func killLive() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let spawn = try await m.spawn(command: "sleep 30", yieldMs: 300)
        #expect(!spawn.completed)
        let id = spawn.sessionId
        let t0 = Date()
        let note = try await m.kill(sessionId: id)
        let dt = Date().timeIntervalSince(t0)
        #expect(note.contains("terminated"))
        #expect(note.contains("SIGTERM"))
        // 2s grace + margin (zsh exits after its child is reaped).
        #expect(dt < 12, "kill should bound within grace+margin, got \(dt)s")
        let after = try await m.poll(sessionId: id, yieldMs: 500)
        #expect(after.completed)
        // POSIX: `terminationStatus()` reports the raw signal number on a
        // signalled death (waitpid semantics); 128+143 is only the SHELL
        // convention. SIGTERM = 15 → "exit code: 15".
        #expect(after.report.contains("exit code: 15"))
    }

    @Test("kill already-finished session → idempotent note, no throw")
    func killFinished() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let spawn = try await m.spawn(command: "echo done-431", yieldMs: 5000)
        #expect(spawn.completed)
        let note = try await m.kill(sessionId: spawn.sessionId)
        #expect(note.contains("already finished"))
        #expect(note.contains("exit code: 0"))
    }

    /// The regression: `makeRoom()` used to drop every finished session at the head of every
    /// spawn, so the idempotent answer documented by `kill`/`poll`/`write_stdin` was unreachable
    /// as soon as anything else ran. A contract that only holds while nothing else happens is
    /// not a contract. Retention (idle TTL + ceiling) bounds finished entries instead.
    @Test("a later spawn does not erase a finished session — every consumer still reaches it")
    func finishedSessionSurvivesNextSpawn() async throws {
        let m = ExecSessionManager.shared
        // Nil-cwd spawn reads the process-global cwd anchor (SessionWorkspace +
        // OCOREAI_WORKSPACE); measured 12-10 a foreign suite's window deleted its dir
        // between the read and the launch. The victim leases too (11-27 ruling).
        let lease = await ProcessGlobalLease(envKeys: [WorkspaceContext.workspaceEnvironmentKey])
        defer { lease.release() }
        let first = try await m.spawn(command: "echo retained-one", yieldMs: 5_000)
        #expect(first.completed)
        let second = try await m.spawn(command: "echo retained-two", yieldMs: 5_000)
        #expect(second.completed)

        let note = try await m.kill(sessionId: first.sessionId)
        #expect(note.contains("already finished"))
        #expect(note.contains("exit code: 0"))
        let polled = try await m.poll(sessionId: first.sessionId, yieldMs: 500)
        #expect(polled.completed)
        #expect(polled.report.contains("retained-one"))
        let wrote = try await m.writeStdin(sessionId: first.sessionId)
        #expect(wrote.completed)
        let addressable = await m.contains(first.sessionId)
        #expect(addressable)
    }

    @Test("kill unknown session → ToolError")
    func killUnknown() async {
        let m = ExecSessionManager.shared
        #expect((try? await m.kill(sessionId: 777_777)) == nil)
    }
}

// MARK: - Destructive gate (parity with exec_command gate contract)

@Suite("ToolRegistry — exec_shell destructive gate")
struct ExecShellApprovalTests {
    struct GateArgs: Codable, Sendable { let marker: String }

    @Test("exec_shell .ask with no broker → denied + handler must NOT run")
    func askNoBroker() async {
        let registry = ToolRegistry(
            hooks: [
                Hook.pre(matcher: ToolMatcher("exec_shell,exec_command")) { _ in
                    .ask(reason: "destructive tool call")
                }
            ],
            approvalBroker: nil
        )
        let marker = NSTemporaryDirectory() + "execshellgate_\(UUID().uuidString)"
        let entry = ToolEntry.typed(
            name: "exec_shell", toolset: "shell", argsType: GateArgs.self,
            description: "gated", isDestructive: true
        ) { args in
            _ = FileManager.default.createFile(atPath: args.marker, contents: nil)
            return "RAN"
        }
        do {
            try await registry.register(entry)
        } catch {}
        do {
            _ = try await registry.call("exec_shell", arguments: #"""marker":"\#(marker)"""#)
            #expect(Bool(false), "expected denied")
        } catch let e as ToolError {
            guard case .denied = e else {
                #expect(Bool(false), "expected ToolError.denied, got \(e)")
                return
            }
        } catch {
            #expect(Bool(false), "expected ToolError.denied, got \(error)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: marker))
    }
}

// MARK: - Bootstrap registration

@Suite("bootstrapBuiltInTools — exec session surface registered")
struct ExecSessionsBootstrapTests {

    @Test("write_stdin accepts codex and legacy argument names")
    func writeStdinAcceptsCanonicalAndLegacyNames() async {
        let registry = ToolRegistry(hooks: [], approvalBroker: nil)
        await bootstrapBuiltInTools(registry: registry, skillRegistry: nil)
        for (id, arguments) in [
            (999_999, #"{"session_id":999999,"chars":"x","yield_time_ms":250}"#),
            (999_998, #"{"sessionId":999998,"data":"x","yieldMs":250}"#),
        ] {
            do {
                _ = try await registry.call("write_stdin", arguments: arguments)
                #expect(Bool(false), "expected an unknown-session refusal for \(id)")
            } catch let error as ToolError {
                #expect(
                    error.localizedDescription.contains("unknown exec session \(id)"),
                    "arguments did not reach the session handler: \(error)")
            } catch {
                #expect(Bool(false), "unexpected error for \(id): \(error)")
            }
        }
    }

    @Test("all three session tools are registered in the shell toolset")
    func registered() async throws {
        let registry = ToolRegistry(hooks: [], approvalBroker: nil)
        await bootstrapBuiltInTools(registry: registry, skillRegistry: nil)
        let names = await registry.listTools()
        #expect(names.contains("exec_command"), "baseline: \(names)")
        for tool in ["exec_shell", "write_stdin", "exec_poll"] {
            #expect(names.contains(tool), "missing \(tool): \(names)")
        }
    }

    @Test("exec_shell call through the real chokepoint (no hook → allow)")
    func callthrough() async throws {
        let registry = ToolRegistry(hooks: [], approvalBroker: nil)
        await bootstrapBuiltInTools(registry: registry, skillRegistry: nil)
        let out = try await registry.call(
            "exec_shell",
            arguments: "{\"command\":\"echo bootstrap-shell-431\",\"yieldMs\":5000}")
        #expect(out.contains("bootstrap-shell-431"))
        #expect(out.contains("exit code: 0"))
        #expect(out.contains("session_id:"))
        // No global shutdown here: that suite may run in parallel with
        // interactive-suite tests that own live children. A global kill
        // would be a cross-test corruption, not a cleanup.
    }
}
