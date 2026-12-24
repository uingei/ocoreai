// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ExecTools. Real shell-command execution for the agent tool surface.
///
/// Closes the coding-agent action loop (product goal: a coding agent must be
/// able to RUN what it edits): the registry's destructive blacklist already
/// reserved `execute_code` (ToolRegistry L40) but no command tool existed,
/// the surface was edit-only.
///
/// Baseline: codex `exec_command` (unified exec,
/// `core/src/unified_exec/process_manager.rs:1308` `ToolName::plain("exec_command")`)
/// Zsh via `core/src/shell.rs`, per-command timeout + cwd, approval on
/// destructive calls. ocoreai keeps the name/shape, drops codex's remote-env /
/// async-watcher planes (out of scope; user mandate: no multi-agent surface).
///
/// Safety invariants (LLM inputs are untrusted):
/// - `timeoutSeconds` clamped to 1…300. The model cannot self-extend it.
/// - stdout/stderr land in temp FILES (not pipes) → no pipe-full deadlock;
///   the child can be killed at the deadline and `waitUntilExit` still returns.
/// - On-disk capture capped (`maxDiskOutputBytes`). A runaway writer is
///   terminated, never allowed to fill the disk.
/// - Report truncated to `maxReportChars` head+tail so one call cannot
///   balloon the model context.
/// - Execution runs on a background dispatch queue, never on the
///   cooperative thread pool (a 300 s sleep must not hang the app).
/// - `isDestructive: true` → routes through the ApprovalBroker gate
///   (ToolRegistry.call hook `.ask`). Approval is user-side, not model-side.
import Foundation

#if os(macOS)
import Darwin
#endif

enum ExecTools {
    // Bounds. Every resource dimension is explicitly capped.
    static let maxTimeoutSeconds = 300  // hard upper clamp (LLM cannot exceed)
    static let minTimeoutSeconds = 1
    static let defaultTimeoutSeconds = 60
    static let maxDiskOutputBytes = 262_144  // 256KB per-stream capture cap (disk)
    static let maxReportChars = 12_000  // head (6k) + tail (6k) in the report
    static let killGraceSeconds: TimeInterval = 2  // SIGTERM → SIGKILL window
    static let pollInterval: TimeInterval = 0.05

    /// What a command that put no bytes on either stream answers with. One home:
    /// `ExecSessions`' report goes through ``format(_:)`` as well, so both exec
    /// surfaces state the silence identically.
    static let noOutputLine = "(no output: the command wrote nothing to stdout or stderr)"

    enum StopReason: String, Sendable {
        case none
        case timeout
        case outputCap
    }

    struct Result: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
        let stop: StopReason
        let timeoutSeconds: Int
    }

    /// Report format (exact, testable):
    /// ```
    /// (no output: the command wrote nothing to stdout or stderr)   (only when BOTH are empty)
    /// <stdout (truncated if needed)>
    /// --- stderr ---            (only when stderr non-empty)
    /// <stderr (truncated if needed)>
    /// end of process output
    /// exit code: N
    /// timed out after Ns (SIGTERM, then SIGKILL)   (only on timeout)
    /// output exceeded 256KB capture cap; process terminated  (only on cap)
    /// ```
    ///
    /// The silence line is a fact about the command, not an absence of one. With neither
    /// stream carrying a byte the report used to be the bare marker pair, and a small
    /// checkpoint reads "nothing above the verdict" as either a failure or a licence to
    /// invent output. SWE-agent's ACI finding 4 states the rule
    /// (`~/references/SWE-agent/docs/background/aci.md`): an empty command output is
    /// reported, never left implicit.
    static func format(_ r: Result) -> String {
        var parts: [String] = []
        let out = truncate(r.stdout)
        let err = truncate(r.stderr)
        if out.isEmpty, err.isEmpty {
            parts.append(noOutputLine)
        } else {
            if !out.isEmpty { parts.append(out) }
            if !err.isEmpty {
                parts.append("--- stderr ---")
                parts.append(err)
            }
        }
        parts.append("end of process output")
        parts.append("exit code: \(r.exitCode)")
        switch r.stop {
        case .none:
            break
        case .timeout:
            parts.append("timed out after \(r.timeoutSeconds)s (SIGTERM, then SIGKILL)")
        case .outputCap:
            parts.append(
                "output exceeded \(maxDiskOutputBytes) byte capture cap; process terminated")
        }
        return parts.joined(separator: "\n")
    }

    /// Head+tail truncation of an over-long stream.
    static func truncate(_ s: String) -> String {
        if s.count <= maxReportChars { return s }
        let half = maxReportChars / 2
        let head = String(s.prefix(half))
        let tail = String(s.suffix(half))
        return head + "\n[TRUNCATED \(s.count) total; showing first \(half) + last \(half) chars]\n"
            + tail
    }

    /// `~`-expand a path (LLM outputs often use `~/…`).
    static func expand(_ path: String) -> String {
        if path == "~" || path.hasPrefix("~/") {
            return NSHomeDirectory() + String(path.dropFirst())
        }
        return path
    }

    /// Execute `command` under `/bin/zsh -c` with optional `cwd` + timeout.
    /// - Returns: the formatted report (stdout/stderr/exit code/stop note).
    /// - Throws: start failures as `ToolError`; iOS throws (no POSIX Process).
    static func run(
        command: String,
        cwd: String? = nil,
        timeoutSeconds: Int = defaultTimeoutSeconds
    ) async throws -> String {
        #if os(macOS)
        let clamped = min(max(timeoutSeconds, minTimeoutSeconds), maxTimeoutSeconds)
        let (dir, cwdNote) = try resolveCwd(cwd)
        let result = try await withCheckedThrowingContinuation {
            (
                cont: CheckedContinuation<Result, Error>
            ) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    cont.resume(
                        returning: try runSync(
                            command: command,
                            cwd: dir,
                            timeoutSeconds: clamped))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        let report = format(result)
        return cwdNote.map { "\($0)\n\(report)" } ?? report
        #else
        _ = (command, cwd, timeoutSeconds)
        throw ToolError.checkFailed(
            "exec_command is unavailable on iOS (POSIX Process is macOS-only)")
        #endif
    }

    /// Effective working directory: explicit `cwd` wins; otherwise the active
    /// session's working directory (worktree session); otherwise the configured
    /// workspace (codex `turn_environment.cwd()` default). Without a workspace the
    /// process inherits the server's cwd (pre-callback behavior).
    static func effectiveCwd(_ cwd: String?) -> String? {
        if let cwd, !cwd.isEmpty { return cwd }
        return SessionWorkspace.currentDirectory() ?? WorkspaceContext.configuredDirectory()
    }

    /// Resolve a caller-supplied `cwd` into a directory the child can start in, plus a note
    /// for the caller when the resolution had to move. Both exec lanes come through here, so
    /// the default and the refusal cannot disagree.
    ///
    /// A `cwd` naming a *file* is the most common slip on this surface (measured: three lost
    /// tasks in two scored runs), and the launch error it produces. "The operation couldn't
    /// be completed. Not a directory". Reads as though the operand were missing, so the
    /// model abandons a task it could have finished. The intent is unambiguous: run in the
    /// file's directory and say so.
    static func resolveCwd(_ cwd: String?) throws -> (dir: String?, note: String?) {
        guard let cwd, !cwd.isEmpty else { return (effectiveCwd(nil), nil) }
        // A relative `cwd` anchors on the workspace, exactly as `FileTools.resolve` anchors a
        // relative `path`. The schema promises both, and a tool pair disagreeing about where
        // "src" is makes a written file unreadable by the command that was meant to check it.
        let path: String = {
            let expanded = expand(cwd)
            guard !(expanded as NSString).isAbsolutePath else { return expanded }
            let anchor = effectiveCwd(nil) ?? FileManager.default.currentDirectoryPath
            return (anchor as NSString).appendingPathComponent(expanded)
        }()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            throw ToolError.invalidParameter(
                "cwd \"\(cwd)\" is not an existing directory — pass a directory, or omit cwd "
                    + "to use \(effectiveCwd(nil) ?? FileManager.default.currentDirectoryPath)")
        }
        guard !isDir.boolValue else { return (path, nil) }
        let parent = (path as NSString).deletingLastPathComponent
        return (parent, "[cwd] \"\(cwd)\" is a file, not a directory — ran in \(parent)")
    }

    #if os(macOS)
    private static func runSync(
        command: String,
        cwd: String?,
        timeoutSeconds: Int
    ) throws -> Result {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        if let cwd, !cwd.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: expand(cwd))
        }

        // Capture streams to temp files (not pipes): a killed child cannot
        // deadlock us, and `waitUntilExit` is always reachable.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ocoreai_exec_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outURL = dir.appendingPathComponent("out")
        let errURL = dir.appendingPathComponent("err")
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        guard let outHandle = FileHandle(forWritingAtPath: outURL.path),
            let errHandle = FileHandle(forWritingAtPath: errURL.path)
        else {
            throw ToolError.executionFailed(ToolError.checkFailed("cannot open capture files"))
        }
        proc.standardOutput = outHandle
        proc.standardError = errHandle
        proc.standardInput = FileHandle.nullDevice

        // Strip server secrets. Shell commands run with full parent env otherwise.
        proc.environment = ChildProcessEnv.sanitized()

        do {
            try proc.run()
        } catch {
            outHandle.closeFile()
            errHandle.closeFile()
            throw ToolError.executionFailed(error)
        }

        var stop: StopReason = .none
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while proc.isRunning {
            let grewPastCap =
                fileBytes(outURL) > maxDiskOutputBytes
                || fileBytes(errURL) > maxDiskOutputBytes
            if grewPastCap && stop == .none {
                stop = .outputCap
            }
            if Date() >= deadline && stop == .none {
                stop = .timeout
            }
            if stop != .none {
                terminateProc(proc)
            } else {
                Thread.sleep(forTimeInterval: pollInterval)
            }
        }
        proc.waitUntilExit()
        outHandle.closeFile()
        errHandle.closeFile()

        let outData = (try? Data(contentsOf: outURL)) ?? Data()
        let errData = (try? Data(contentsOf: errURL)) ?? Data()
        return Result(
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self),
            exitCode: proc.terminationStatus,
            stop: stop,
            timeoutSeconds: timeoutSeconds
        )
    }

    /// SIGTERM → grace → SIGKILL ladder (deterministic termination).
    // Internal, not private: `SessionWorkspace.waitBounded` escalates through the
    // same SIGTERM → grace → SIGKILL ladder instead of carrying a second copy.
    static func terminateProc(_ proc: Process) {
        let pid = proc.processIdentifier
        proc.terminate()
        let grace = Date().addingTimeInterval(killGraceSeconds)
        while proc.isRunning && Date() < grace {
            Thread.sleep(forTimeInterval: pollInterval)
        }
        if proc.isRunning {
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    private static func fileBytes(_ url: URL) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return 0
        }
        return (attrs[.size] as? Int) ?? 0
    }
    #endif
}
