// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// BuiltInTools. Registers essential tools into ToolRegistry on boot.
///
/// Each tool corresponds to a real capability (info, skill lookup, audit query).
///
/// Typed tools: use ``ToolEntry.typed(name:toolset:argsType:handler:)`` for
/// compile-safe argument decoding. Mirrors Foundation Models ``Tool<Arguments, Output>``
/// pattern without requiring the framework.
import Foundation

/// Runs a blocking synchronous file-tool body on a background queue.
/// House discipline (ClockTools' header: a blocking wait never rides the caller's
/// executor; `ExecTools.run` wraps `runSync` in the same shape): the `.py` verdict
/// spawns py_compile and polls with `Thread.sleep` up to
/// `PostWriteSyntax.timeoutSeconds`, and the file I/O around it blocks too — both
/// move off whatever actor mailbox or cooperative-pool thread the tool dispatch
/// rides. The body stays bounded (I/O + the verdict ceiling).
private func offPool<Result: Sendable>(
    _ body: @escaping @Sendable () throws -> Result
) async throws -> Result {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                cont.resume(returning: try body())
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}

/// Bootstrap the tool registry with built-in tools.
///
/// - Parameters:
///   - registry: The tool registry to populate.
///   - skillRegistry: Optional skill registry for skill-related tools.
///   - updatePlanEnabled: `update_plan` opt-in (**default false** = codex `#41744` baseline;
///     `tools.update_plan.enabled` default→false; ocoreai has no plan prompt-hint injection
///     surface, so the off-path matches upstream: no registration means no guidance; registered
///     only when explicitly true).
///   - planRecovery: the task-state checkpoint consumer (Recover slice 1; nil = pure in-memory event surface).
///   - toolSurfaceReachableEnabled: `tool_search` opt-in (**default false**, same boot-time route as
///     `updatePlanEnabled`): registered only when on, so an off build's surface is byte-identical.
///     The per-turn arm choice lives in `ToolSurfaceCuration.apply(reachable:)`.
func bootstrapBuiltInTools(
    registry: ToolRegistry,
    skillRegistry: SkillRegistry? = nil,
    updatePlanEnabled: Bool = false,
    planRecovery: PlanRecoverySeam? = nil,
    toolSurfaceReachableEnabled: Bool = false,
) async {
    // ── info ────────────────────────────────────────────────────────────────
    struct InfoArgs: Codable {
        let topic: String?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "info",
            toolset: "system",
            argsType: InfoArgs.self,
            description:
                "Query ocoreai runtime info: status, version, uptime, or capabilities",
            schema: ToolSchema(
                parameters: [
                    "topic": ToolParameter(
                        type: .string,
                        description:
                            "One of: status | version | uptime | capabilities (default: status)"
                    )
                ],
                required: []
            )
        ) { args in
            let capabilitiesSummary = RuntimeCapability.lines
                .map { "\($0.name)=\($0.available ? "on" : "off")" }
                .joined(separator: ", ")
            switch args.topic ?? "status" {
            case "status": return "ocoreai runtime v\(AppInfo.shortVersion) — healthy"
            case "version": return AppInfo.shortVersion
            case "uptime": return "uptime: \(ProcessInfo.processInfo.systemUptime)"
            case "capabilities", "capability":
                return
                    "Runtime on \(RuntimeCapability.osName) \(RuntimeCapability.osVersion) (\(RuntimeCapability.arch)); capabilities: \(capabilitiesSummary)"
            default: return "topic '\(args.topic ?? "unknown")' not recognized"
            }
        }
    )

    // ── skills_list ────────────────────────────────────────────────────────
    if let sr = skillRegistry {
        struct SkillsListArgs: Codable {
            let category: String?
        }

        try? await registry.register(
            ToolEntry.typed(
                name: "skills_list",
                toolset: "skills",
                argsType: SkillsListArgs.self,
                description: "List available skills, optionally filtered by category",
                schema: ToolSchema(
                    parameters: [
                        "category": ToolParameter(
                            type: .string,
                            description:
                                "Optional category filter (e.g. 'devops', 'web'). "
                                + "Omit to list every skill."
                        )
                    ],
                    required: []
                )
            ) { [sr] args in
                let names: [String] =
                    if let cat = args.category, !cat.isEmpty {
                        await sr.lookupCategory(cat).map(\.name)
                    } else {
                        await sr.list()
                    }
                if names.isEmpty {
                    return "no skills found"
                }
                return names.joined(separator: ", ")
            }
        )
    }

    // ── skills_lookup ──────────────────────────────────────────────────────
    if let sr = skillRegistry {
        struct SkillsLookupArgs: Codable {
            let name: String
        }

        try? await registry.register(
            ToolEntry.typed(
                name: "skills_lookup",
                toolset: "skills",
                argsType: SkillsLookupArgs.self,
                description: "Get a skill's name, description, and category",
                schema: ToolSchema(
                    parameters: [
                        "name": ToolParameter(
                            type: .string,
                            description: "Skill name (hyphens/underscores, max 64)"
                        )
                    ]
                )
            ) { [sr] args in
                guard !args.name.isEmpty else { return "error: name required" }
                guard let skill = await sr.lookup(args.name) else {
                    return "skill '\(args.name)' not found"
                }
                return "\(skill.name)\n\(skill.description)\nCategory: \(skill.category)"
            }
        )
    }

    // ── skills_view ────────────────────────────────────────────────────────
    if let sr = skillRegistry {
        struct SkillsViewArgs: Codable {
            let name: String
            let file: String?
        }

        try? await registry.register(
            ToolEntry.typed(
                name: "skills_view",
                toolset: "skills",
                argsType: SkillsViewArgs.self,
                description: "Read a skill's full content (or a specific file within it)",
                schema: ToolSchema(
                    parameters: [
                        "name": ToolParameter(
                            type: .string,
                            description: "Skill name (hyphens/underscores, max 64)"
                        ),
                        "file": ToolParameter(
                            type: .string,
                            description:
                                "Optional file path relative to the skill directory, "
                                + "e.g. 'references/api.md'. Omit for SKILL.md."
                        ),
                    ],
                    required: ["name"]
                )
            ) { [sr] args in
                guard !args.name.isEmpty else { return "error: name required" }
                if let file = args.file {
                    // Delegated to skill system. Return path for later resolve
                    return "resolve: \(args.name)/\(file)"
                }
                guard let skill = await sr.lookup(args.name) else {
                    return "skill '\(args.name)' not found"
                }
                return skill.promptContent
            }
        )
    }

    // ── read_file ───────────────────────────────────────────────────────────
    struct ReadFileArgs: Codable {
        let path: String
        let offset: Int?
        let limit: Int?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "read_file",
            toolset: "files",
            argsType: ReadFileArgs.self,
            description:
                "Read a text file line-by-line (1-based offset/limit); PDFs are read natively via their text layer",
            schema: ToolSchema(
                parameters: [
                    "path": ToolParameter(
                        type: .string, description: "File path (absolute, ~, or cwd-relative)"),
                    "offset": ToolParameter(
                        type: .integer, description: "1-based first line to read (default 1)"),
                    "limit": ToolParameter(
                        type: .integer, description: "Max lines to read (default 2000)"),
                ], required: ["path"])
        ) { args in
            try FileTools.read(path: args.path, offset: args.offset, limit: args.limit)
        }
    )

    // ── write_file ──────────────────────────────────────────────────────────
    struct WriteFileArgs: Codable {
        let path: String
        let content: String
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "write_file",
            toolset: "files",
            argsType: WriteFileArgs.self,
            description: "Write (create or replace) a text file; verified by read-back",
            schema: ToolSchema(
                parameters: [
                    "path": ToolParameter(
                        type: .string,
                        description:
                            "Path relative to the working directory, KEEPING every folder the user "
                            + "named (asked for build/report.txt → path = build/report.txt). "
                            + "Missing folders are created."),
                    "content": ToolParameter(type: .string, description: "Full new content"),
                ], required: ["path", "content"]),
            isDestructive: true
        ) { args in
            let path = args.path
            let content = args.content
            return try await offPool { try FileTools.write(path: path, content: content) }
        }
    )

    // ── edit_file ───────────────────────────────────────────────────────────
    struct EditFileArgs: Codable {
        let path: String
        let oldString: String
        let newString: String
        let occurrences: Int?
        let replaceAll: Bool?

        // The one deliberate snake_case wire name in this toolset: `replace_all` is what
        // every mainstream agent tool calls this knob, so it is the spelling a model has
        // already seen (measured 10-22: with `occurrences` alone the model read the count and
        // asked the user instead of retrying). AGENTS.md: a knob the wire accepts must reach
        // the engine, `EditMismatchRecoveryTests.wireKnobReachesTheEngine` decodes this exact JSON
        enum CodingKeys: String, CodingKey {
            case path
            case oldString
            case newString
            case occurrences
            case replaceAll = "replace_all"
        }
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "edit_file",
            toolset: "files",
            argsType: EditFileArgs.self,
            description:
                "Search-and-replace in one file, verified by read-back. By default oldString must "
                + "occur exactly once. To replace every occurrence, pass replace_all: true. If a "
                + "refusal reports how many occurrences it found, retry this call yourself with "
                + "replace_all: true (or the count it names) — do not ask the user for it.",
            schema: ToolSchema(
                parameters: [
                    "path": ToolParameter(type: .string, description: "File path to edit"),
                    "oldString": ToolParameter(
                        type: .string,
                        description: "Exact text to find (must occur exactly `occurrences` times)"),
                    "newString": ToolParameter(
                        type: .string,
                        description:
                            "Replacement text; empty deletes the matched text but the FILE still "
                            + "exists. Deleting, renaming or moving a file itself is a shell "
                            + "operation — use exec_command."),
                    "occurrences": ToolParameter(
                        type: .integer,
                        description: "Expected match count (default 1); a different count found is"
                            + " refused before writing"),
                    "replace_all": ToolParameter(
                        type: .boolean,
                        description: "Replace every occurrence of oldString, whatever the count"
                            + " (use this for \"replace all/every occurrence\" requests)"),
                ], required: ["path", "oldString", "newString"]),
            isDestructive: true
        ) { args in
            let path = args.path
            let oldString = args.oldString
            let newString = args.newString
            let occurrences = args.occurrences
            let replaceAll = args.replaceAll
            return try await offPool {
                try FileTools.editFile(
                    path: path,
                    oldString: oldString,
                    newString: newString,
                    occurrences: occurrences,
                    replaceAll: replaceAll
                )
            }
        }
    )

    // ── edit_lines ──────────────────────────────────────────────────────────
    struct EditLinesArgs: Codable {
        let path: String
        let startLine: Int
        let endLine: Int
        let newText: String

        // snake_case on the wire: it is the spelling line-range editors use in the agents a model
        // has already seen, for the same reason `replace_all` above is snake_case (AGENTS.md: a
        // knob the wire accepts must reach the engine).
        enum CodingKeys: String, CodingKey {
            case path
            case startLine = "start_line"
            case endLine = "end_line"
            case newText = "new_text"
        }
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "edit_lines",
            toolset: "files",
            argsType: EditLinesArgs.self,
            description:
                "Replace, insert, or delete a numbered line range in one file, verified by "
                + "read-back. Line numbers are the `N|` numbers read_file prints (1-based). To "
                + "rewrite lines 7-9 pass start_line 7, end_line 9 and new_text holding the "
                + "replacement lines; to insert without deleting pass end_line = start_line - 1; "
                + "empty new_text deletes the range. Prefer this over edit_file straight after "
                + "read_file: cite the lines you saw instead of reproducing their bytes. "
                + "A line number past the end clamps onto the append position and says so; a "
                + "range that already reads exactly as new_text answers OK-no-change, not a "
                + "refusal — the file is left as it is.",
            schema: ToolSchema(
                parameters: [
                    "path": ToolParameter(type: .string, description: "File path to edit"),
                    "start_line": ToolParameter(
                        type: .integer,
                        description:
                            "First line to replace, 1-based, exactly as read_file printed it; "
                            + "total_lines + 1 appends at end of file, and any larger number "
                            + "lands there too (the result names both numbers)"),
                    "end_line": ToolParameter(
                        type: .integer,
                        description:
                            "Last line to replace, inclusive; start_line - 1 inserts without "
                            + "deleting"),
                    "new_text": ToolParameter(
                        type: .string,
                        description:
                            "Replacement lines; empty deletes the line range but the FILE still "
                            + "exists. Deleting, renaming or moving a file itself is a shell "
                            + "operation — use exec_command."),
                ], required: ["path", "start_line", "end_line", "new_text"]),
            isDestructive: true
        ) { args in
            let path = args.path
            let startLine = args.startLine
            let endLine = args.endLine
            let newText = args.newText
            return try await offPool {
                try FileTools.editLines(
                    path: path, startLine: startLine, endLine: endLine, newText: newText)
            }
        }
    )

    // ── search_files ────────────────────────────────────────────────────────
    struct SearchFilesArgs: Codable {
        let path: String
        let pattern: String
        let target: String?
        let limit: Int?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "search_files",
            toolset: "files",
            argsType: SearchFilesArgs.self,
            description:
                "Search by filename glob (files mode) or content substring (content mode)",
            schema: ToolSchema(
                parameters: [
                    "path": ToolParameter(
                        type: .string, description: "Directory (or file) to search in"),
                    "pattern": ToolParameter(
                        type: .string,
                        description:
                            "Filename glob (* supported) in files mode, substring in content mode"),
                    "target": ToolParameter(
                        type: .string, description: "files (default) or content"),
                    "limit": ToolParameter(type: .integer, description: "Max results (default 50)"),
                ], required: ["path", "pattern"])
        ) { args in
            try FileTools.search(
                path: args.path, pattern: args.pattern, target: args.target, limit: args.limit)
        }
    )

    // ── exec_command ────────────────────────────────────────────────────────
    // Baseline: codex unified exec, `ToolName::plain("exec_command")`
    // (`core/src/unified_exec/process_manager.rs:1308`), zsh (`core/src/shell.rs`),
    // `ExecApprovalRequest` gating before execution (approval = user-side).
    struct ExecCommandArgs: Codable {
        let cmd: String
        let workdir: String?
        let timeoutMs: Int?

        private enum CodingKeys: String, CodingKey {
            case cmd, command, workdir, cwd
            case timeoutMs = "timeout_ms"
            case timeoutSeconds
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let canonicalCommand = try container.decodeIfPresent(String.self, forKey: .cmd)
            let legacyCommand = try container.decodeIfPresent(String.self, forKey: .command)
            guard let command = canonicalCommand ?? legacyCommand else {
                throw DecodingError.keyNotFound(
                    CodingKeys.cmd,
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "expected cmd or legacy command"))
            }
            cmd = command
            let canonicalWorkdir = try container.decodeIfPresent(String.self, forKey: .workdir)
            let legacyCwd = try container.decodeIfPresent(String.self, forKey: .cwd)
            workdir = canonicalWorkdir ?? legacyCwd
            if let timeoutMs = try container.decodeIfPresent(Int.self, forKey: .timeoutMs) {
                self.timeoutMs = timeoutMs
            } else {
                let legacySeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
                // Clamp before changing units so an untrusted legacy integer cannot overflow.
                self.timeoutMs = legacySeconds.map {
                    min(max($0, ExecTools.minTimeoutSeconds), ExecTools.maxTimeoutSeconds) * 1000
                }
            }
        }

        var timeoutSeconds: Int? {
            guard let timeoutMs = timeoutMs else { return nil }
            guard timeoutMs > 0 else { return timeoutMs }
            return timeoutMs / 1000 + (timeoutMs % 1000 == 0 ? 0 : 1)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(cmd, forKey: .cmd)
            try container.encodeIfPresent(workdir, forKey: .workdir)
            try container.encodeIfPresent(timeoutMs, forKey: .timeoutMs)
        }
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "exec_command",
            toolset: "shell",
            argsType: ExecCommandArgs.self,
            description:
                "Run a shell command via /bin/zsh -c and return stdout, stderr, and exit code",
            schema: ToolSchema(
                parameters: [
                    "cmd": ToolParameter(
                        type: .string, description: "Shell command line to execute under zsh"),
                    "workdir": ToolParameter(
                        type: .string,
                        description:
                            "Optional working directory (absolute, `~`-expanded, or relative)"),
                    "timeout_ms": ToolParameter(
                        type: .integer,
                        description:
                            "Optional timeout in milliseconds (clamped to 1–300 seconds, default 60)"
                    ),
                ], required: ["cmd"]),
            isDestructive: true
        ) { args in
            try await ExecTools.run(
                command: args.cmd,
                cwd: args.workdir,
                timeoutSeconds: args.timeoutSeconds ?? ExecTools.defaultTimeoutSeconds
            )
        }
    )

    // ── exec_shell / write_stdin / exec_poll. Session exec surface ────────
    // Baseline: codex `unified_exec` (references/codex, HEAD):
    //  - `exec_command` yield form (`tools/handlers/unified_exec/exec_command.rs`,
    //     `core/src/unified_exec/mod.rs` `clamp_yield_time` 250–30_000ms
    //     default 10_000) → ocoreai `exec_shell`: spawn, yield ≤ yieldMs,
    //     return a session the model keeps polling.
    //  - `write_stdin` (`tools/handlers/unified_exec/write_stdin.rs`,
    //     `process_manager.rs:824-832` dual regime): non-empty write clamps
    //     to 250–30_000 (default 250); **empty poll clamps to 5_000–300_000
    //     (default 5_000**, `DEFAULT_MAX_BACKGROUND_TERMINAL_TIMEOUT_MS`) →
    //     ocoreai `write_stdin` mirrors both forms + both clamp branches.
    //  - `exec_poll`: poll-only alias of the same drain (empty regime).
    // Additive to `exec_command` (pinned blocking contract, 9-test gate in
    // `ExecCommandToolTests.swift`): `exec_command` stays for short
    // block-and-report; the session trio serves long-running / interactive
    // children (dev servers, REPLs, watch builds).
    struct ExecShellArgs: Codable {
        let command: String
        let cwd: String?
        let yieldMs: Int?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "exec_shell",
            toolset: "shell",
            argsType: ExecShellArgs.self,
            description:
                "Start a long-running / interactive shell session via /bin/zsh -c. "
                + "Returns a session id plus the output produced during the yield "
                + "window (clamped to 250–30000 ms, default 10000). Keep the id, "
                + "then drive the child with `write_stdin` (send stdin, optionally "
                + "yield) or `exec_poll` (yield without writing). For one-shot "
                + "commands, prefer `exec_command`.",
            schema: ToolSchema(
                parameters: [
                    "command": ToolParameter(
                        type: .string, description: "Shell command line to run under zsh"),
                    "cwd": ToolParameter(
                        type: .string,
                        description: "Optional working directory (absolute, `~`-expanded)"),
                    "yieldMs": ToolParameter(
                        type: .integer,
                        description: "How long to wait for output before returning "
                            + "(ms; clamped to 250–30000, default 10000)"),
                ], required: ["command"]),
            isDestructive: true
        ) { args in
            let res = try await ExecSessionManager.shared.spawn(
                command: args.command,
                cwd: args.cwd,
                yieldMs: args.yieldMs ?? ExecSessionManager.defaultYieldMs
            )
            let status =
                res.completed
                ? "finished"
                : "alive — send stdin with `write_stdin`, collect more output with `exec_poll`"
            return "\(res.report)\nsession_id: \(res.sessionId) (\(status))"
        }
    )

    struct WriteStdinArgs: Codable {
        let sessionId: Int
        let chars: String
        let yieldTimeMs: Int?

        private enum CodingKeys: String, CodingKey {
            case sessionId = "session_id"
            case legacySessionId = "sessionId"
            case chars, data
            case yieldTimeMs = "yield_time_ms"
            case yieldMs
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let canonicalSession = try container.decodeIfPresent(Int.self, forKey: .sessionId)
            let legacySession = try container.decodeIfPresent(Int.self, forKey: .legacySessionId)
            guard let session = canonicalSession ?? legacySession else {
                throw DecodingError.keyNotFound(
                    CodingKeys.sessionId,
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "expected session_id or legacy sessionId"))
            }
            sessionId = session
            let canonicalChars = try container.decodeIfPresent(String.self, forKey: .chars)
            let legacyData = try container.decodeIfPresent(String.self, forKey: .data)
            chars = canonicalChars ?? legacyData ?? ""
            let canonicalYield = try container.decodeIfPresent(Int.self, forKey: .yieldTimeMs)
            let legacyYield = try container.decodeIfPresent(Int.self, forKey: .yieldMs)
            yieldTimeMs = canonicalYield ?? legacyYield
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sessionId, forKey: .sessionId)
            try container.encode(chars, forKey: .chars)
            try container.encodeIfPresent(yieldTimeMs, forKey: .yieldTimeMs)
        }
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "write_stdin",
            toolset: "shell",
            argsType: WriteStdinArgs.self,
            description:
                "Write text to a shell session's stdin (no implicit newline), then "
                + "yield up to `yield_time_ms` and return the new output. With empty "
                + "`chars` this is a pure poll (the stdin pipe is never touched).",
            schema: ToolSchema(
                parameters: [
                    "session_id": ToolParameter(
                        type: .integer, description: "Session id returned by `exec_shell`"),
                    "chars": ToolParameter(
                        type: .string,
                        description: "Text to write to the child's stdin "
                            + "(default empty = poll only)"),
                    "yield_time_ms": ToolParameter(
                        type: .integer,
                        description: "How long to wait for output after the write "
                            + "(ms; non-empty write clamped 250–30000, default 250)"),
                ], required: ["session_id"]),
            isDestructive: true
        ) { args in
            let res = try await ExecSessionManager.shared.writeStdin(
                sessionId: args.sessionId,
                data: args.chars,
                yieldMs: args.yieldTimeMs
            )
            let status =
                res.completed
                ? "finished"
                : "alive — more input: `write_stdin`, more output: `exec_poll`"
            return "\(res.report)\nsession_id: \(args.sessionId) (\(status))"
        }
    )

    struct ExecPollArgs: Codable {
        let sessionId: Int
        let yieldMs: Int?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "exec_poll",
            toolset: "shell",
            argsType: ExecPollArgs.self,
            description:
                "Yield up to `yieldMs` on a shell session and return the new output "
                + "(no stdin write). A finished session returns its final report.",
            schema: ToolSchema(
                parameters: [
                    "sessionId": ToolParameter(
                        type: .integer, description: "Session id returned by `exec_shell`"),
                    "yieldMs": ToolParameter(
                        type: .integer,
                        description: "How long to wait for output "
                            + "(ms; empty poll clamped 5000–300000, default 5000)"),
                ], required: ["sessionId"]),
            isDestructive: true
        ) { args in
            let res = try await ExecSessionManager.shared.poll(
                sessionId: args.sessionId,
                yieldMs: args.yieldMs
            )
            let status =
                res.completed
                ? "finished"
                : "alive — send input with `write_stdin`"
            return "\(res.report)\nsession_id: \(args.sessionId) (\(status))"
        }
    )

    // ── view_image ──────────────────────────────────────────────────────────
    // Baseline: codex `view_image` (`core/src/tools/handlers/view_image_spec.rs`,
    // `VIEW_IMAGE_TOOL_NAME` = "view_image"). "View a local image file from the
    // filesystem when visual inspection is needed." One required `path`;
    // optional `detail` ("high" | "original"). ocoreai's pre-flight half:
    // verify the file is a real decodable image + report true WxH (ImageIO).
    struct ViewImageArgs: Codable {
        let path: String
        let detail: String?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "view_image",
            toolset: "files",
            argsType: ViewImageArgs.self,
            description:
                "Verify an on-disk image file is a real decodable image and report "
                + "its path, extension, MIME, byte size, and true pixel dimensions",
            schema: ToolSchema(
                parameters: [
                    "path": ToolParameter(
                        type: .string,
                        description: "Filesystem path to an image file (absolute, `~`, or relative)"
                    ),
                    "detail": ToolParameter(
                        type: .string,
                        description:
                            "Detail level: `high` (default) or `original` (echo of the "
                            + "codex spec vocabulary; ocoreai does not resize)"),
                ], required: ["path"])
        ) { args in
            let report = try ViewImage.run(path: args.path, detail: args.detail)
            return ViewImage.reportString(report)
        }
    )

    // ── echo ────────────────────────────────────────────────────────────────
    struct EchoArgs: Codable {
        let message: String?
    }

    try? await registry.register(
        ToolEntry.typed(
            name: "echo",
            toolset: "debug",
            argsType: EchoArgs.self,
            description: "Debug: return the given message verbatim",
            schema: ToolSchema(
                parameters: [
                    "message": ToolParameter(
                        type: .string,
                        description: "Text to return verbatim"
                    )
                ],
                required: []
            )
        ) { args in
            args.message ?? ""
        }
    )

    // ── get_context_remaining ────────────────────────────────────────────────
    // codex `get_context_remaining` (06d2c64, line-aligned): no args, reports the remaining tokens
    // of the current context window. Truth = the promptTokenCount (used) computed every turn at
    // the turn entry (ChatHandler) plus the model window (limit), written into ContextStatusStore;
    // this tool reads and computes `max(0, limit - used)`. No window or no active session → unknown.
    // Baselines: codex core/src/session/context_window.rs (tokens_remaining) +
    // core/src/context/token_budget_context.rs:170-172 (report verbatim).
    let contextStore = ContextStatusStore.shared
    try? await registry.register(GetContextRemainingClient.toolEntry(store: contextStore))
    // First-class tool for getting information. Baseline: codex ToolSpec::WebSearch (tool_spec.rs:39).
    // First principle: retrieval itself needs no model. The default path is direct search (HTML
    // SERP, no key, no model; cn.bing verified by a live run); OCRE_SEARCH_MODE=backend/auto falls
    // back to ollama-mediated search.
    try? await registry.register(DirectWebSearch.toolEntry())

    // ── web_fetch ──────────────────────────────────────────────────────────
    // Reads the rendered content of a known URL (WebKit backend). Orthogonal to web_search:
    // web_search finds answers, web_fetch reads one specific page (JS-rendered sites are
    // unreachable by plain HTTP; WebKit reaches them).
    try? await registry.register(WebFetchClient.toolEntry())

    // ── view_screen ────────────────────────────────────────────────────────
    // The agent-reachable surface of the vision axis: capture the current screen and OCR its text
    // (text channel, no pixels). Reuses the proven ScreenshotService (ScreenCaptureKit) + VisionOCR
    // infrastructure; PerceptionEngine already consumes the same pipeline on the UI side, so this
    // tool adds the agent surface.
    try? await registry.register(ScreenCaptureClient.toolEntry())

    // ── observe_state ──────────────────────────────────────────────────────
    // The agent self-query surface of the perception axis: read-only latest frames per
    // PerceptionEngine channel plus freshness. Truth source = PerceptionEngine.shared.buffer (the
    // same ring buffer the UI injection path uses), zero sensor side effects.
    try? await registry.register(ObserveStateClient.toolEntry())

    // ── system_info ────────────────────────────────────────────────────────
    // Device identity + resource capacity, an active query (same "system state" family as
    // observe_state, separate axes with no overlap): observe_state(.system stream) gives
    // thermal/mem-pressure/low-power (passive, needs the channel open); system_info gives
    // platform/arch/os/cpu/ram/disk (active, immediate, no prior state). ProcessInfo +
    // compile-time arch + resourceValues are first-class on iOS 17 and macOS 14, so registration
    // is cross-platform (not #if'd to macOS). Read-only snapshot → isDestructive=false (like
    // observe_state, no approval); missing fields are never fabricated.
    try? await registry.register(SystemInfoClient.toolEntry())

    #if os(macOS)
    // ── desktop control axis ────────────────────────────────────────────────
    // The action half (input axis) of computer use. The perception axis (seeing) existed; the
    // action axis (click/key/drag/scroll/type) was zero repo-wide before this batch. Aligned with
    // codex `computer_use` (codex-rs/features/src/lib.rs:1468, Stage::Stable, default_enabled:
    // true): a first-class axis, reachable by default. Safety: all 6 carry isDestructive → per-call
    // approval ask (the registration declaration is the gate, see ToolRegistry.securityPrecheck);
    // without Accessibility permission → honest report (trustedStatus on the tool surface, never a
    // pretended dispatch); headless → the existing fail-closed refusal.
    try? await registry.register(MoveMouseClient.toolEntry())
    try? await registry.register(ClickClient.toolEntry())
    try? await registry.register(DragClient.toolEntry())
    try? await registry.register(ScrollClient.toolEntry())
    try? await registry.register(TypeTextClient.toolEntry())
    try? await registry.register(KeyPressClient.toolEntry())

    // ── inspect_ui ────────────────────────────────────────────────────────
    // The structured UI semantics layer that perception and action both lacked. Perception had
    // pixels (view_screen) + OCR; action had blind-coordinate CGEvent. Neither answers "is this a
    // button? where is its center? did the value change after the action?", so driving stayed
    // open-loop. AX (the AXUIElement tree) is Apple's official interface for letting programs
    // understand and drive UI, and it fills three gaps at once:
    //   1. Exact targeting. Element centers feed click instead of blind coordinates.
    //   2. Post-action verification. Reading value/state closes the action→verify loop.
    //   3. Semantic understanding. role/title sit one dimension above pixel OCR.
    // Read-only, zero side effects, isDestructive: false, no approval (same pattern as observe_state).
    try? await registry.register(InspectUIClient.toolEntry())

    // ── app lifecycle: open_app / activate_app / list_apps ──────────────
    // The 6 desktop primitives act on the current frontmost app, but making a target app
    // frontmost had only the indirect shell `open` path before: no idempotence across repeated
    // launches, no precise bundle-id addressing, no honest failure reason. NSWorkspace (not
    // deprecated): urlForApplication(withBundleIdentifier:) + openApplication(at:configuration:)
    // (10.15+; every launchApplication* is deprecated) + activate(from:options:) (the macOS 14
    // signature). A deep Apple platform surface, same domain as AX (perception), CGEvent (action),
    // AppKit (lifecycle). open/activate have side effects → approval gate; list_apps is read-only
    // → no approval (same pattern as inspect_ui).
    try? await registry.register(OpenAppClient.toolEntry())
    try? await registry.register(ActivateAppClient.toolEntry())
    try? await registry.register(ListAppsClient.toolEntry())
    #endif

    // ── check_tools ────────────────────────────────────────────────────────
    // The agent self-query surface of the Verify stage: reads the durable audit trace's tool
    // execution truth (success/error/timeout counts plus failure detail). AuditTrail's only reader
    // before this was the SystemViewModel display; this tool closes the write→persist→read chain
    // so the model answers task completion from audit truth instead of self-report. Read-only,
    // zero side effects.
    try? await registry.register(CheckToolsClient.toolEntry())

    // ── clipboard: read_clipboard / write_clipboard ──────────────────────
    // The cross-app data channel. The clipboard is first-class on both iOS 17 (UIPasteboard) and
    // macOS 14 (NSPasteboard), and ChatView already consumes the same surface. So this is not
    // #if'd to macOS (a different axis from the macOS-only desktop-control/AX/app-lifecycle
    // semantics): registered cross-platform. read is read-only, no approval; write changes global
    // state → approval gate.
    try? await registry.register(ReadClipboardClient.toolEntry())
    try? await registry.register(WriteClipboardClient.toolEntry())

    // ── open_url: route a URL to the system handler app ────────────────────
    // URL routing for autonomous computer operation, a different axis from open_app (launch a
    // local GUI app by name, macOS NSWorkspace): open_url routes by URL scheme — http→browser,
    // mailto→Mail, tel→Phone, custom→the registered handler app, universal link→handler. On iOS
    // this is the agent's **only active channel** to external apps (no NSWorkspace, no CGEvent);
    // on macOS it is not equivalent to shell `open -a X` (shell launches an app but carries no URL
    // payload). Cross-platform gate basis (same rule as clipboard/system_info): macOS 14
    // NSWorkspace.shared.open(url)→Bool (not deprecated, 10.15+), iOS 17
    // UIApplication.shared.open(url) async→Bool (not deprecated). Both platforms first-class →
    // cross-platform registration. Side effects (launching an external app) → isDestructive:true
    // → approval gate.
    try? await registry.register(OpenURLClient.toolEntry())

    // ── transcribe_audio ───────────────────────────────────────────────────
    // The agent-reachable surface of the hearing axis: reuses the built audio infrastructure
    // instead of building another. LocalSTT (L3, macOS 26 / iOS 26+ offline Speech framework file
    // recognition) + AudioIO's live-mic fallback ladder. Returns recognized text (text channel,
    // not audio). The infrastructure is already consumed by UI press-to-talk and
    // MultimodalHandler (HTTP /v1/multimodal); this tool adds the agent surface, the same shape as
    // view_screen.
    try? await registry.register(TranscribeAudioClient.toolEntry())

    // ── speak ──────────────────────────────────────────────────────────────
    // The agent-reachable surface of the speech-feedback axis: reuses AudioIO.speak +
    // PersonalVoiceTTS (L1, the user's own voice; deployment floor 14/17 → eligible on all eight
    // versions). MultimodalSpeakHandler (HTTP) already uses the same seam; this tool wires it to
    // the surface the model can schedule.
    try? await registry.register(SpeakClient.toolEntry())

    // ── generate_video ─────────────────────────────────────────────────────
    // The agent-reachable surface of the video-generation axis: reuses the absorbed video
    // infrastructure. WanPipeline (a coreai-models conformer, gated at 27) → [CGImage], +
    // VideoWriter (coreai-models Output, pure AVFoundation) → mp4/gif/apng/webp. Below the floor,
    // no CoreAI, or weights undeployed → honest report, never a silent failure.
    try? await registry.register(GenerateVideoClient.toolEntry())

    // ── clock ──────────────────────────────────────────────────────────────
    // Two agent-loop primitives from codex's `clock` namespace (0.150.1 HEAD): read the time +
    // controlled wait. curr_time: no args, UTC `YYYY-MM-DD HH:MM:SS UTC` (codex current_time.rs).
    // sleep: `duration_ms` 1..43,200,000 (12 h), reports elapsed wall-clock seconds (codex
    // sleep.rs). Before this batch ocoreai registered neither: the agent inferred time from
    // info.uptime and waited only through exec sleep in a child process. Naming, values, and
    // report shape align line by line with codex.
    // update_plan aligns with codex on the tool surface (#41630: tool name, argument surface, and
    // output format match upstream's exact values) and on the default (#41744:
    // `tools.update_plan.enabled` defaults **false**, opt-in, registered only when explicitly on;
    // the off-path carries no guidance, same as upstream). On the ocoreai side "on" = Settings
    // `settings.updatePlan.enabled` (injected via `Bootstrap/updatePlanEnabled`). get_plan is
    // update_plan's model-side read surface (Recover slice 1's agent-side loop): it reads this
    // session's durable snapshot (`PlanTaskStore.shared.current`, the same source as the UI panel)
    // so a resumed run can ask "which step is done". Same gate: with the plan namespace off, the
    // read and write surfaces vanish together (never "read on, write off").
    if updatePlanEnabled {
        try? await registry.register(
            UpdatePlanClient.toolEntry(publisher: nil, recovery: planRecovery))
        try? await registry.register(GetPlanClient.toolEntry())
    }

    // clock, codex 0.150.1 baseline (curr_time / sleep keep codex's exact names).
    try? await registry.register(CurrTimeClient.toolEntry())
    try? await registry.register(SleepClient.toolEntry())

    // tool_search: the reachable tool surface's one declared door, registered only while the
    // opt-in was on at boot (the update_plan route). Off = today's surface, byte for byte.
    if toolSurfaceReachableEnabled {
        try? await registry.register(ToolSearchTool.toolEntry(registry: registry))
    }
}
