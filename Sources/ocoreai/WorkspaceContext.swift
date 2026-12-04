// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// WorkspaceContext. Working-directory + project-instruction (AGENTS.md) discovery.
///
/// Policy, not a port (owner, 11-03): the rules below are ocoreai's own. This is what we deliver, and
/// `WorkspaceContextTests` pins each one. A codex-style loader (`core/src/agents_md.rs`) accepts the same
/// shape, which is why the shape looks familiar; it is not the source of any rule, and its line numbers are
/// not quoted here. Nothing re-verifies them (`anchor:codex` markers: 0), so do not quote them as current.
/// - Root markers: `.git`, walking up from the cwd; with no marker only the cwd itself is considered.
/// - Collect `AGENTS.override.md` / `AGENTS.md` from the project root DOWN to the cwd (inclusive),
///   concatenated in that order (root first); the override wins per level, one doc per level at most.
/// - Budget: 32 KiB for the whole chain. The last doc that exceeds what is left is truncated, and the
///   cut is disclosed.
/// - Discovered docs are model-visible instructions.
///
/// ocoreai alignment: the same discovery/order/budget semantics as a pure,
/// sendable value layer under `UserDefaults.standard` key
/// `settings.agent.workspaceDirectory` (written by the Settings UI, read by
/// the server), no actor seam, callable from nonisolated injection sites.

import Foundation

enum WorkspaceContext {
    /// Our cap on the injected chain: 32 KiB, in two homes. Here and the budget sentence at the top of
    /// `AGENTS.md`. Kept equal by `InstructionBudgetSingleSourceTests` (the docs contract's third pin left
    /// with the bespoke docs gates, 11-16). It is a policy we chose, not a host's loan.
    static let maxDocBytes = 32 * 1024

    /// Our root marker: `.git` (compat: `agents_md.rs` defaults to the same).
    static let projectRootMarkers = [".git"]

    /// Per-level candidate filenames, preference order (compat: the same two names, same order):
    /// `AGENTS.override.md` then `AGENTS.md`.
    static let candidateFilenames = ["AGENTS.override.md", "AGENTS.md"]

    /// Headless anchor: `OCOREAI_WORKSPACE`. A `serve` process has no Settings UI to
    /// write `UserDefaults`, and `SessionWorkspace.setDirectory` is called only from the
    /// UI (`ChatViewModel`, `SessionManager`), so before this, every relative path a wire
    /// client sent anchored to the *process* cwd, and the model was never told which.
    /// Measured 10-22 (`scripts/eval/`): 5 of 9 task failures were
    /// `edit_file: cannot read (missing or non-UTF8): calc.py`. The natural relative path
    /// a coding prompt produces, resolved somewhere the file was not. Env precedes the
    /// stored setting because a headless operator states it per run.
    static let workspaceEnvironmentKey = "OCOREAI_WORKSPACE"

    /// Headless opt-in for one thing only: may a wire turn carry this server's workspace
    /// instructions. Default absent = no. Measured 12-03 on this host against a live `serve`: a
    /// caller that sent `{"messages":[{"role":"user","content":"hi"}]}` to `/v1/chat/completions`
    /// was answered with `systemChars=19 365` while the same server with no workspace stated sent
    /// `systemChars=2 692`, because the compat faces appended this server's own instruction chain
    /// to a stranger's prompt. The kept codex transcript shows the cost
    /// (`docs/agent/open-items.md`, the Codex row): it read our README's probe lines out of its own
    /// prompt, decided "the task seems to be about running probes", and one run wrote a deliverable
    /// into the battery's directory because the injected chain named that path. vllm, sglang and
    /// ollama serve only what the caller sends. The lane that IS this server's agent states the env:
    /// `scripts/eval/run.sh`, whose anchor and `with_docs` arms are priced on the injected
    /// `working_directory:` line (`WorkspaceContext.environmentDirectory`'s 10-22 measurement).
    static let wireInstructionsEnvironmentKey = "OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS"

    static func wireInstructionsEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment[wireInstructionsEnvironmentKey] == "1"
    }

    static func environmentDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard let raw = environment[workspaceEnvironmentKey], !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir),
            isDir.boolValue
        else { return nil }
        return expanded
    }

    /// The workspace directory the operator configured, or nil when unset/invalid.
    /// `OCOREAI_WORKSPACE` first (headless serve, CI), then the shared
    /// `UserDefaults.standard` domain the Settings UI writes, so GUI and server still
    /// see one source of truth and a headless run can state one too.
    static func configuredDirectory(defaults: UserDefaults = .standard) -> String? {
        if let env = environmentDirectory() {
            return env
        }
        guard
            let raw = defaults.string(forKey: settingsKey),
            !raw.isEmpty
        else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir),
            isDir.boolValue
        {
            return expanded
        }
        return nil
    }

    /// Settings persistence key (single source of truth).
    static let settingsKey = "settings.agent.workspaceDirectory"

    /// Project root: nearest ancestor (from cwd, inclusive) containing any
    /// configured root marker; falls back to the cwd itself when unmarked, so a
    /// bare directory still gets a `working_directory` line.
    /// - Parameter cwd: working directory (absolute, `~` expanded by caller).
    /// - Parameter fm: injectable for tests.
    static func projectRoot(
        cwd: String,
        markers: [String] = projectRootMarkers,
        fm: FileManager = .default
    ) -> String {
        let start = (cwd as NSString).expandingTildeInPath
        var cursor = URL(fileURLWithPath: start).standardizedFileURL
        while true {
            for marker in markers {
                if fm.fileExists(atPath: cursor.appendingPathComponent(marker).path) {
                    return cursor.path
                }
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path || parent.path == "/" {
                break
            }
            cursor = parent
        }
        return start
    }

    /// Discovered instruction-file paths in concatenation order: project root
    /// down to the cwd (inclusive), at most one doc per level (override
    /// preferred). Empty when nothing is found along the chain.
    static func instructionFiles(
        cwd: String,
        filenames: [String] = candidateFilenames,
        fm: FileManager = .default
    ) -> [String] {
        let start = (cwd as NSString).expandingTildeInPath
        let startURL = URL(fileURLWithPath: start).standardizedFileURL
        let rootURL = URL(fileURLWithPath: projectRoot(cwd: start, fm: fm)).standardizedFileURL

        // Chain cwd → root, then reverse: the injected order is root first, cwd last.
        var chain: [URL] = []
        var cursor = startURL
        while true {
            chain.append(cursor.standardizedFileURL)
            if cursor.standardizedFileURL == rootURL {
                break
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path || parent.path == "/" {
                break
            }
            cursor = parent
        }
        chain.reverse()

        var files: [String] = []
        for dir in chain {
            for name in filenames {
                let candidate = dir.appendingPathComponent(name).standardizedFileURL
                var isDir: ObjCBool = false
                // isDirectory is OUT: true ⇒ it's a dir (skip); a regular file has it false.
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                    files.append(candidate.path)
                    break  // one doc per level (override already read)
                }
            }
        }
        return files
    }

    /// One discovered doc's fate under the byte budget. The single measurement behind
    /// BOTH disclosures (the line the model reads and the row `/v1/capabilities`
    /// publishes), because two homes for one verdict is how a surface ends up claiming
    /// more than the injector did (AGENTS.md invariant 2).
    struct InstructionDoc: Encodable, Equatable, Sendable {
        /// Path exactly as the model sees it. Every doc is already headed by it.
        let path: String
        /// Wire label: the same path below the project root, that root written as
        /// `<root>`. `/v1/capabilities` is public (it bypasses `AuthMiddleware`), and an
        /// absolute path is somebody's home directory; `<root>/Engine/AGENTS.md` is just
        /// as actionable for a client deciding whether to trust the instructions.
        let label: String
        let bytesTotal: Int
        let bytesInjected: Int
        /// `whole` | `truncated` | `dropped`. The last two used to be silent.
        let state: String

        /// `path` is deliberately not encoded: it is what the notice needs and what a
        /// public endpoint must not publish. A client that needs the absolute path owns
        /// the workspace and already knows it.
        /// So the row is write-only by design: making it `Decodable` would force the
        /// field back onto the wire or push a defaulted empty path into a measured row.
        private enum CodingKeys: String, CodingKey {
            case label
            case bytesTotal
            case bytesInjected
            case state
        }
    }

    /// What the injector spent of the project-instruction budget, measured off the files
    /// it read. The disclosure itself is borrowed, not invented: deepseek-harness states the cut inside the
    /// injected text and pins the wording as a fixture (in *that* tree, under `snapshots/session/`), and a
    /// codex-style loader logs the same event. A cut the model cannot see is how a truncated rule starts
    /// reading as a complete one.
    struct InstructionBudget: Encodable, Equatable, Sendable {
        /// The cap honoured for this assembly (`maxDocBytes` unless a caller passed one).
        let maxBytes: Int
        /// Doc bytes injected; the `working_directory` line is not counted, so this is
        /// comparable with `maxBytes` (counting the header overstated the spend).
        let injectedBytes: Int
        let docCount: Int
        let truncatedDocs: Int
        let droppedDocs: Int
        let docs: [InstructionDoc]
    }

    static let emptyBudget = InstructionBudget(
        maxBytes: maxDocBytes, injectedBytes: 0, docCount: 0, truncatedDocs: 0, droppedDocs: 0,
        docs: [])

    /// One pass over the chain, two consumers: the section to inject and the measurement
    /// of what fell off it. Splitting these into two walkers is what let the prompt and
    /// the wire disagree about the same bytes.
    static func assemble(
        cwd: String,
        maxBytes: Int = maxDocBytes,
        fm: FileManager = .default
    ) -> (section: String, budget: InstructionBudget) {
        let trimmed = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", emptyBudget) }
        let root = projectRoot(cwd: trimmed, fm: fm)
        var remaining = maxBytes
        var docs: [InstructionDoc] = []
        var bodies: [String] = []
        for path in instructionFiles(cwd: trimmed, fm: fm) {
            // Size first: a doc that never fits the budget is named as dropped without
            // paying to read it. A stat failure skips the doc, exactly as the pre-
            // disclosure code skipped an unreadable one, no new state for a case nobody
            // observed.
            guard let total = fileSize(path, fm) else { continue }
            if remaining <= 0 {
                docs.append(
                    InstructionDoc(
                        path: path, label: wireLabel(path: path, root: root),
                        bytesTotal: total, bytesInjected: 0, state: "dropped"))
                continue
            }
            guard let data = fm.contents(atPath: path) else { continue }
            let slice = data.prefix(remaining)
            remaining -= slice.count
            let text = String(decoding: slice, as: UTF8.self)
            docs.append(
                InstructionDoc(
                    path: path, label: wireLabel(path: path, root: root),
                    bytesTotal: data.count, bytesInjected: slice.count,
                    state: slice.count == data.count ? "whole" : "truncated"))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            bodies.append(path + "\n---\n" + text)
        }
        let budget = InstructionBudget(
            maxBytes: maxBytes,
            injectedBytes: docs.reduce(0) { $0 + $1.bytesInjected },
            docCount: docs.count,
            truncatedDocs: docs.filter { $0.state == "truncated" }.count,
            droppedDocs: docs.filter { $0.state == "dropped" }.count,
            docs: docs)
        var parts: [String] = ["working_directory: \(trimmed)"]
        if let notice = noticeLine(for: budget) { parts.append(notice) }
        parts.append(contentsOf: bodies)
        return ("# Workspace\n" + parts.joined(separator: "\n\n"), budget)
    }

    /// Byte size of a discovered doc, or nil when it cannot be measured.
    private static func fileSize(_ path: String, _ fm: FileManager) -> Int? {
        guard let attributes = try? fm.attributesOfItem(atPath: path) else { return nil }
        return (attributes[.size] as? NSNumber)?.intValue
    }

    /// `<root>/…` label for the wire; a path outside the project root falls back to its
    /// last component rather than publishing the absolute path.
    private static func wireLabel(path: String, root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return (path as NSString).lastPathComponent }
        return "<root>/" + path.dropFirst(prefix.count)
    }

    /// The line the model reads when something fell off. Nil when every doc went in
    /// whole, because a notice that fires on nothing trains a reader to ignore it.
    /// Wording follows the deepseek-harness fixture ("…budget 700 bytes: truncated …
    /// from 1900 to 292 bytes"): the cut is stated in the same text it happens to, so a
    /// truncated rule can never read as a complete one.
    static func noticeLine(for budget: InstructionBudget) -> String? {
        let cuts = budget.docs.filter { $0.state != "whole" }
        guard !cuts.isEmpty else { return nil }
        let clauses = cuts.map { doc in
            doc.state == "truncated"
                ? "truncated \(doc.path) from \(doc.bytesTotal) to \(doc.bytesInjected) bytes"
                : "dropped \(doc.path) (\(doc.bytesTotal) bytes)"
        }
        return "Workspace instruction budget \(budget.maxBytes) bytes: "
            + clauses.joined(separator: "; ")
    }

    /// Assemble the model-visible workspace section for `cwd`: the working
    /// directory line, the budget notice when a doc fell off, then every
    /// discovered project instruction doc (root → cwd), byte-budgeted to
    /// `maxBytes` across all docs (the last doc that fits what is left is truncated).
    /// The `working_directory` line is
    /// always present when `cwd` is set. It tells the model where relative paths
    /// and exec_commands land, even when no AGENTS.md exists. Empty string only
    /// for an empty `cwd`.
    static func buildSection(
        cwd: String,
        maxBytes: Int = maxDocBytes,
        fm: FileManager = .default
    ) -> String {
        assemble(cwd: cwd, maxBytes: maxBytes, fm: fm).section
    }

    /// The instruction budget for the same chain the prompt is assembled from, for
    /// `/v1/capabilities`: one resolver, so the wire cannot report a cut the prompt hid
    /// nor hide one the prompt announced.
    static func instructionBudget(
        cwd: String,
        maxBytes: Int = maxDocBytes,
        fm: FileManager = .default
    ) -> InstructionBudget {
        assemble(cwd: cwd, maxBytes: maxBytes, fm: fm).budget
    }
}
