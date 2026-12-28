// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ChatState session ID clearing and lifecycle. Opaque identifier cleanup,
/// cancel/inference interrupt, undo semantics, and model-switch safety.
///
/// The `resetConversation` drivers hold a `ProcessGlobalLease`: that method clears the
/// process-wide workspace anchor unconditionally (`ChatViewModel`), and an unleased nil
/// there sent another suite's relative `write_file` to the repo root (the 11-27 `x.py`).

import Foundation
import Testing
import ocoreaiTestUtilities

@testable import ocoreai

@Suite("SessionManager: resume ledger adoption")
struct SessionResumeLedgerTests {

    @MainActor
    @Test("adoptActiveSession writes the ledger exactly; absent id fabricates no selection")
    func adoptWritesLedger() {
        // The session page is not the only writer of "which chat is active": the
        // first message (ensureSession) and a model switch each open a new SQLite
        // session. If the ledger does not follow them, resume lands on a stale
        // conversation and the boot sync hijacks the live one.
        let suite = UserDefaults(suiteName: "test.ocoreai.adopt.\(UUID().uuidString)")!
        let m = SessionManager()
        m.settings = SettingsStore(defaults: suite)
        #expect(m.settings.lastSessionId == nil)
        m.adoptActiveSession(4242)
        #expect(m.settings.lastSessionId == 4242)
        // 4242 is not in the (unloaded) session list: the pointer stays nil
        // instead of claiming a session the manager never read.
        #expect(m.selectedSession == nil)
    }

    @MainActor
    @Test("clearActiveSession clears the ledger without deleting session rows")
    func clearActiveSessionClearsLedger() {
        let suite = UserDefaults(suiteName: "test.ocoreai.clear.\(UUID().uuidString)")!
        let m = SessionManager()
        m.settings = SettingsStore(defaults: suite)
        m.settings.lastSessionId = 42
        m.clearActiveSession()
        #expect(m.settings.lastSessionId == nil)
        #expect(m.selectedSession == nil)
    }
}

@Suite("ChatState: sessionId and activeModelId lifecycle")
struct ChatStateSessionTests {

    @MainActor @Test("startNewChat clears draft and active ledger without keeping undo")
    func startNewChatClearsDraftAndLedger() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState()
        defer { s.resetForTesting() }
        let suite = UserDefaults(suiteName: "test.ocoreai.newChat.\(UUID().uuidString)")!
        let manager = SessionManager()
        manager.settings = SettingsStore(defaults: suite)
        manager.settings.lastSessionId = 42
        s.messages = [ChatMessage(role: "user", content: "old")]
        s.inputText = "draft"
        s.pendingAttachments = [
            ChatState.AttachedImage(dataURL: "data:image/png;base64,AA")
        ]
        s.responseText = "partial"
        s.startNewChat(sessionManager: manager)
        #expect(s.messages.isEmpty)
        #expect(s.inputText.isEmpty)
        #expect(s.pendingAttachments.isEmpty)
        #expect(!s.hasUndo)
        #expect(s.sessionId == nil)
        #expect(manager.settings.lastSessionId == nil)
    }

    @MainActor @Test("resetConversation clears messages, responseText, errorMessage")
    func resetClearsState() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "test")]
        s.resetConversation()
        #expect(s.messages.isEmpty)
        #expect(s.responseText.isEmpty)
        #expect(s.errorMessage == nil)
    }

    @MainActor @Test("resetConversation registers undo action")
    func resetRegistersUndo() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "test")]
        s.resetConversation()
        #expect(s.hasUndo)
    }

    @MainActor @Test("undoReset restores messages after reset")
    func undoRestoresAfterReset() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "hello")]
        s.resetConversation()
        #expect(s.messages.isEmpty)
        s.undoReset()
        #expect(s.messages.count == 1)
        #expect(s.messages[0].content == "hello")
    }

    @MainActor @Test("undoReset consumes snapshot — double undo is a no-op")
    func doubleUndoIsNoOp() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "hello")]
        s.resetConversation()
        s.undoReset()
        #expect(s.messages.count == 1)
        s.undoReset()
        #expect(!s.hasUndo)
    }

    @MainActor @Test("cancelInference preserves partial as interrupted message")
    func cancelPreservesPartial() throws {
        let s = ChatState.shared
        defer { s.resetForTesting() }
        let countBefore = s.messages.count
        s.loading = true
        s.responseText = "partial response"
        s.cancelInference()
        // cancelInference appends interrupted assistant message when responseText is non-empty
        #expect(s.messages.count == countBefore + 1)
        #expect(s.messages.last?.interrupted == true)
        #expect(!s.loading)
    }

    @MainActor @Test("cancelInference with empty responseText does nothing to messages")
    func cancelEmptyPreservesNothing() throws {
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "hi")]
        s.loading = true
        s.responseText = ""
        s.cancelInference()
        // No interrupted message appended when responseText is empty
        #expect(s.messages.count == 1)
        #expect(!s.loading)
    }

    @MainActor @Test("cancelInference is idempotent — double cancel is safe")
    func doubleCancelSafe() throws {
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.cancelInference()
        s.cancelInference()
        #expect(!s.loading)
        #expect(s.messages.isEmpty)
    }

    @MainActor @Test("onModelChanged cancels inference and preserves message history")
    func modelChangeCancelsAndPreserves() throws {
        let s = ChatState.shared
        defer { s.resetForTesting() }
        let countBefore = s.messages.count
        let userMsg = ChatMessage(role: "user", content: "keep me")
        s.messages.append(userMsg)
        s.loading = true
        s.responseText = "partial"
        s.onModelChanged(newModelId: "new-model")
        // cancelInference inside onModelChanged appends interrupted message, user msg preserved
        #expect(s.messages.count == countBefore + 2)
        #expect(!s.loading)
    }

    @MainActor @Test("onModelChanged with no active inference is safe")
    func modelChangeNoInferenceSafe() throws {
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "keep")]
        s.loading = false
        s.onModelChanged(newModelId: "new-model")
        #expect(!s.loading)
        #expect(s.messages.count == 1)
    }

    @MainActor @Test("B3: resetConversation closes the stream append gate (no ghost resumption)")
    func resetClosesAppendGate() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "hi")]
        s.responseText = "partial"
        s.resetConversation()
        // Core invariant of the fix: after reset the in-flight-stream re-append path is
        // CLOSED. Before the fix resetConversation left _cancelledByUI == false (gate
        // open), allowing the running stream tail to resurrect the cleared conversation.
        #expect(s.responseText.isEmpty)
        #expect(s._cancelledByUI == true)  // gate CLOSED — in-flight tail can't re-append
    }

    @MainActor @Test("B3: partial response survives reset as recoverable interrupted message")
    func resetRecoversPartialViaUndo() async throws {
        let lease = await ProcessGlobalLease()
        defer { lease.release() }
        let s = ChatState.shared
        defer { s.resetForTesting() }
        s.messages = [ChatMessage(role: "user", content: "hi")]
        s.responseText = "partial"
        s.resetConversation()
        // resetConversation clears the UI, but the partial is preserved (interrupted
        // assistant) inside the undo snapshot. Recoverable, not lost or resurrected.
        #expect(s.messages.isEmpty)
        #expect(s.hasUndo)
        s.undoReset()
        #expect(s.messages.count == 2)
        #expect(s.messages.last?.interrupted == true)
        #expect(s.messages.last?.content.contains("partial") == true)
    }

    @MainActor
    @Test("session binding advances the picker revision even when the model is unchanged")
    func sessionBindingAdvancesRevisionForSameModel() {
        func session(_ id: Int64, modelId: String) -> SessionModel {
            SessionModel(
                id: id, modelId: modelId, createdAt: .now, updatedAt: .now,
                messageCount: 0, tokenCount: 0, summary: nil, ttlDays: 0,
                workspaceDirectory: nil)
        }

        let s = ChatState()
        s.bindTranscript(to: session(1, modelId: "model-a"))
        #expect(s.sessionBindingRevision == 1)
        s.bindTranscript(to: session(2, modelId: "model-a"))
        #expect(s.sessionId == 2)
        #expect(s.activeModelId == "model-a")
        #expect(s.sessionBindingRevision == 2)
        s.bindTranscript(to: session(3, modelId: "model-b"))
        #expect(s.activeModelId == "model-b")
        #expect(s.sessionBindingRevision == 3)
    }
}
