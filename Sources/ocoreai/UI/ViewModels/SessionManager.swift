// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Session Manager. Bridges SessionCompressor with SwiftUI

import Foundation
import Logging
import Observation

@Observable
@MainActor
final class SessionManager {
    /// Shared singleton. Survives view recreation (tab switch, NavigationSplitView).
    static let shared = SessionManager()
    init() {}

    /// Seam for tests: the ledger a fresh instance writes (RoutingPolicy suite's pattern).
    var settings: SettingsStore = .shared

    // MARK: - Session data

    private(set) var sessions: [SessionModel] = []
    private(set) var selectedSession: SessionModel?
    private(set) var sessionSummary: String?
    var recentSessions: [SessionModel] { Array(sessions.prefix(8)) }

    // MARK: - Memory data

    private(set) var memoryEvents: [MemoryEvent] = []
    private(set) var memorySearchResults: [MemoryEvent] = []

    // MARK: - UI state

    var searchQuery: String = ""
    var memorySearchQuery: String = ""
    var isLoading: Bool = false
    var errorMessage: String?

    // MARK: - Engine access
    private var compressor: SessionCompressor? {
        OcoreaiEngine.shared.activeSessionCompressor
    }

    /// Summary fetch task. Cancel on rapid switch to prevent stale summary overwriting.
    private var _summaryTask: Task<Void, Never>?

    // MARK: - Lifecycle

    /// `restoreSelection` is false for background refreshes that must not rebind
    /// the open transcript, such as a stale model-switch refresh.
    func load(restoreSelection: Bool = true) async {
        guard let compressor else {
            errorMessage = StringKey.sessionCompressorUnavailable.l
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            sessions = try await compressor.listSessions(limit: 200)
            if restoreSelection {
                // P8: auto-restore previously selected session
                await restoreLastSelectedSession()
            }
        } catch {
            errorMessage = StringKey.sessionLoadFailed.l
        }
    }

    func selectSession(_ session: SessionModel) async {
        selectedSession = session
        // P8: persist selected session ID for restore on next app launch
        settings.lastSessionId = session.id
        // Clear stale error when user selects a session
        errorMessage = nil
        // Cancel previous summary fetch. Rapid session switching would otherwise
        // let stale results overwrite the current session's summary.
        _summaryTask?.cancel()
        _summaryTask = Task { @MainActor [weak self] in
            guard let self, let compressor else { return }
            do {
                sessionSummary = try await compressor.getSessionSummary(session.id)
            } catch {
                sessionSummary = nil
                self.errorMessage = StringKey.sessionSummaryLoadFailed.l
            }
        }
        // The transcript loads here, not in ChatView: selecting happens on the 会话
        // page, where ChatView is not installed, so no view-side observer of this
        // selection can ever fire (measured 12-19: pressing a session on a fresh
        // build rendered its summary panel while 聊天 stayed at the welcome state).
        await ChatState.shared.reloadSession(for: session)
    }

    /// The live chat opened its own SQLite session (first message in
    /// `ensureSession`, model switch in `onModelChanged`, worktree create). The
    /// ledger follows the conversation the user is actually in, so resume and the
    /// 会话 panel land on it instead of a stale press.
    func adoptActiveSession(_ id: Int64) {
        settings.lastSessionId = id
        if let s = sessions.first(where: { $0.id == id }) {
            selectedSession = s
        }
    }

    /// Clear the active-chat pointer without deleting any session rows.
    func clearActiveSession() {
        selectedSession = nil
        sessionSummary = nil
        settings.lastSessionId = nil
        errorMessage = nil
    }

    private var didRestore = false

    /// Run the boot-time restore once even when the 会话 page is never opened —
    /// the owner's daily route is 仪表盘 → 聊天, and `load()` (the only restore
    /// caller) otherwise runs only from SessionView. Skips, retrying on the next
    /// chat appear, while the engine has not installed a compressor yet.
    func ensureRestored() async {
        guard !didRestore else { return }
        guard OcoreaiEngine.shared.activeSessionCompressor != nil else { return }
        didRestore = true
        await load()
    }

    func deleteSession(_ session: SessionModel) async {
        guard let compressor else { return }
        do {
            try await compressor.deleteSession(session.id)
            sessions.removeAll { $0.id == session.id }
            if selectedSession?.id == session.id {
                selectedSession = nil
                sessionSummary = nil
                // P8: clear persisted selection if deleted session was the last selected
                if settings.lastSessionId == session.id {
                    settings.lastSessionId = nil
                }
                // The deleted session supplied the active worktree. Drop the
                // pointer (otherwise exec/file keep reading the orphaned dir).
                SessionWorkspace.clear()
            }
        } catch {
            errorMessage = StringKey.sessionDeleteFailed.l
        }
    }

    // MARK: - Worktree session (codex Agent axis)

    /// Create a new blank session bound to a git worktree of the configured
    /// workspace (codex `new_worktree` / `worktree_startup`: cached default branch,
    /// no fetch, blank session bound to the new tree; retain the checkout + report
    /// the path on failure so it can be `git worktree remove`d by hand). On success
    /// the worktree is bound to the active session, selected, and the chat tab is
    /// reloaded into the blank session so `exec_command` / file tools land there.
    func createWorktreeSession() async {
        guard let compressor else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // Source repo = configured workspace directory (else the server cwd).
            let source = WorkspaceContext.configuredDirectory()
            let created = try await SessionWorkspace.createWorktreeSession(repoRoot: source)
            // Blank session bound to the new worktree (codex: no initial turn).
            let modelId =
                OcoreaiEngine.shared.activeEnginePool?.config.defaultModelId ?? "default"
            let newId = try await compressor.createSession(modelId: modelId)
            // Persist the session↔worktree binding (survives restart); blank
            // session is bound before reload so the chat loads into it.
            try await compressor.bindWorkspace(created.root, for: newId)
            // Project container: a session created while a project is open
            // files into it (project_id + folder inheritance. The verified
            // ExecTools.effectiveCwd / FileTools.resolve chain).
            if let project = ProjectStore.shared.selectedProject {
                await ProjectStore.shared.addSession(newId, to: project)
            }
            // Bind the new (blank) session to the worktree; promote + select.
            if let fresh = try await compressor.getSession(newId) {
                sessions.removeAll { $0.id == newId }
                sessions.insert(fresh, at: 0)
                selectedSession = fresh
            }
            // A created session is the active chat: the ledger must know, or the
            // next launch resumes a stale conversation instead of this worktree.
            adoptActiveSession(newId)
            SessionWorkspace.setDirectory(created.root)
            let m = selectedSession
            Task { @MainActor in
                if let m { await ChatState.shared.reloadSession(for: m) }
            }
        } catch let SessionWorkspace.WorktreeError.notARepository(path) {
            errorMessage = String(format: StringKey.worktreeNotRepo.l, path)
        } catch let SessionWorkspace.WorktreeError.noDefaultBranch(path) {
            errorMessage = String(format: StringKey.worktreeNoBranch.l, path)
        } catch let SessionWorkspace.WorktreeError.gitFailed(step, detail) {
            errorMessage = String(format: StringKey.worktreeGitFailed.l, step, detail)
        } catch {
            errorMessage = StringKey.worktreeCreateFailed.l
        }
    }

    // MARK: - Memory

    func searchMemory(_ query: String) async {
        guard let compressor, !query.isEmpty else { return }
        do {
            memorySearchResults = try await compressor.searchMemoryEvents(query: query, limit: 50)
        } catch {
            memorySearchResults = []
            errorMessage = StringKey.memorySearchFailed.l
        }
    }

    func loadMemoryForSession(_ session: SessionModel) async {
        guard let compressor else { return }
        do {
            memoryEvents = try await compressor.searchMemoryEvents(
                query: session.modelId,
                sessionId: session.id,
                limit: 30,
            )
        } catch {
            memoryEvents = []
            errorMessage = StringKey.memoryLoadFailed.l
        }
    }

    // MARK: - Search sessions

    func searchSessions(_ query: String) -> [SessionModel] {
        guard !query.isEmpty else { return sessions }
        return sessions.filter { $0.modelId.localizedCaseInsensitiveContains(query) }
    }

    // MARK: - Session Restore

    /// P8: Auto-restore the previously selected session after listSessions loads.
    /// Selects the persisted session if it still exists and reloads its messages
    /// into ChatState so the chat tab is ready on app launch.
    private func restoreLastSelectedSession() async {
        guard let persistedId = settings.lastSessionId else { return }
        guard let session = sessions.first(where: { $0.id == persistedId }) else {
            // Persisted session was deleted or expired. Clean up
            settings.lastSessionId = nil
            return
        }
        selectedSession = session
        // The transcript reload is awaited so `load()` returning means the chat is
        // bound (ChatView reads the bound model right after). A transcript already
        // bound to this session — the ledger adopts the live chat — skips it.
        guard ChatState.shared.sessionId != session.id else { return }
        await ChatState.shared.reloadSession(for: session)
    }
}
