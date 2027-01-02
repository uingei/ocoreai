import Foundation
import Testing

@testable import ocoreai

private final class ModelSwitchGate {
    var entered = false
    var released = false
}

@Suite("ChatState: model switch serialization")
struct ChatStateModelSwitchTests {
    private static func session(_ id: Int64, modelId: String) -> SessionModel {
        SessionModel(
            id: id, modelId: modelId, createdAt: .now, updatedAt: .now,
            messageCount: 0, tokenCount: 0, summary: nil, ttlDays: 0,
            workspaceDirectory: nil)
    }

    @MainActor private static func makeState() -> ChatState {
        let state = ChatState()
        state.turnEndVoiceStopHook = {}
        state.turnEndApprovalClosureHook = {}
        state.refreshSessionsForModelSwitch = {}
        state.sessionCompressorProvider = { nil }
        return state
    }

    @MainActor @Test("the same pending model choice is idempotent")
    func samePendingChoiceIsIdempotent() async {
        let state = Self.makeState()
        state.bindTranscript(to: Self.session(1, modelId: "model-a"))
        let gate = ModelSwitchGate()
        var unloadCount = 0
        var createCount = 0
        var activateCount = 0
        var refreshCount = 0
        state.unloadModelForModelSwitch = { _ in
            unloadCount += 1
            gate.entered = true
            while !gate.released { await Task.yield() }
            return true
        }
        state.createSessionForModelSwitch = { _, _, _ in
            createCount += 1
            return 42
        }
        state.refreshSessionsForModelSwitch = { refreshCount += 1 }
        state.activateSessionForModelSwitch = { _ in activateCount += 1 }

        state.onModelChanged(newModelId: "model-b")
        while !gate.entered { await Task.yield() }
        let task = state.pendingUnloadTask
        state.onModelChanged(newModelId: "model-b")
        #expect(unloadCount == 1)
        #expect(createCount == 0)

        gate.released = true
        if let task { await task.value }
        #expect(createCount == 1)
        #expect(refreshCount == 1)
        #expect(activateCount == 1)
        #expect(state.sessionId == 42)
        #expect(state.activeModelId == "model-b")
        #expect(!state.loading)
    }

    @MainActor @Test("a session reload invalidates an in-flight model switch before it commits")
    func reloadInvalidatesModelSwitch() async {
        let state = Self.makeState()
        state.bindTranscript(to: Self.session(1, modelId: "model-a"))
        let gate = ModelSwitchGate()
        var activations: [Int64] = []
        state.unloadModelForModelSwitch = { _ in true }
        state.createSessionForModelSwitch = { _, _, _ in
            gate.entered = true
            while !gate.released { await Task.yield() }
            return 99
        }
        state.activateSessionForModelSwitch = { activations.append($0) }

        state.onModelChanged(newModelId: "model-b")
        while !gate.entered { await Task.yield() }
        let task = state.pendingUnloadTask
        await state.reloadSession(for: Self.session(2, modelId: "model-c"))
        gate.released = true
        if let task { await task.value }

        #expect(state.sessionId == 1)
        #expect(state.activeModelId == "model-a")
        #expect(activations.isEmpty)
    }

    @MainActor @Test("a newer model choice wins after an older refresh suspends")
    func newerChoiceWinsAfterOlderRefresh() async {
        let state = Self.makeState()
        state.bindTranscript(to: Self.session(1, modelId: "model-a"))
        let oldRefresh = ModelSwitchGate()
        let newRefresh = ModelSwitchGate()
        defer {
            oldRefresh.released = true
            newRefresh.released = true
        }
        var activations: [Int64] = []
        var refreshCount = 0
        state.unloadModelForModelSwitch = { _ in true }
        state.createSessionForModelSwitch = { _, _, modelId in
            modelId == "model-b" ? Int64(20) : Int64(30)
        }
        state.refreshSessionsForModelSwitch = {
            refreshCount += 1
            let gate = refreshCount == 1 ? oldRefresh : newRefresh
            gate.entered = true
            while !gate.released { await Task.yield() }
        }
        state.activateSessionForModelSwitch = { id in activations.append(id) }

        state.onModelChanged(newModelId: "model-b")
        while !oldRefresh.entered { await Task.yield() }
        let oldTask = state.pendingUnloadTask
        state.onModelChanged(newModelId: "model-c")
        while !newRefresh.entered { await Task.yield() }
        let newTask = state.pendingUnloadTask

        newRefresh.released = true
        if let newTask { await newTask.value }
        #expect(state.activeModelId == "model-c")
        #expect(state.sessionId == 30)

        oldRefresh.released = true
        if let oldTask { await oldTask.value }
        #expect(state.activeModelId == "model-c")
        #expect(state.sessionId == 30)
        #expect(activations == [30])
    }

    @MainActor @Test("reselecting the active model cancels a pending switch before commit")
    func reselectingActiveModelCancelsPendingSwitch() async {
        let state = Self.makeState()
        state.bindTranscript(to: Self.session(1, modelId: "model-a"))
        let refresh = ModelSwitchGate()
        var activations: [Int64] = []
        state.unloadModelForModelSwitch = { _ in true }
        state.createSessionForModelSwitch = { _, _, _ in 99 }
        state.refreshSessionsForModelSwitch = {
            refresh.entered = true
            while !refresh.released { await Task.yield() }
        }
        state.activateSessionForModelSwitch = { id in activations.append(id) }

        state.selectModel("model-b", defaultModelID: "model-a")
        while !refresh.entered { await Task.yield() }
        let task = state.pendingUnloadTask

        state.selectModel("model-a", defaultModelID: "model-a")
        #expect(state.pendingUnloadTask == nil)
        #expect(state.activeModelId == "model-a")
        #expect(state.sessionId == 1)

        refresh.released = true
        if let task { await task.value }
        #expect(state.activeModelId == "model-a")
        #expect(state.sessionId == 1)
        #expect(activations.isEmpty)
        #expect(!state.loading)
    }

    @MainActor @Test("model switch copies durable history before rebinding")
    func modelSwitchCopiesDurableHistory() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat_model_switch_\(UUID().uuidString).sqlite").path
        let store = SQLiteStore(path: path)
        try await store.open()
        let compressor = SessionCompressor(store: store, fts: FTS5Search(store: store))
        let oldID = try await compressor.createSession(modelId: "model-a")
        _ = try await compressor.addMessage(
            sessionId: oldID, role: "user", content: "persist me", tokenCount: 7)

        let state = Self.makeState()
        state.sessionCompressorProvider = { compressor }
        state.bindTranscript(to: Self.session(oldID, modelId: "model-a"))
        state.messages = [ChatMessage(role: "user", content: "persist me")]
        state.unloadModelForModelSwitch = { _ in true }
        state.activateSessionForModelSwitch = { _ in }

        state.onModelChanged(newModelId: "model-b")
        if let task = state.pendingUnloadTask { await task.value }

        let newID = try #require(state.sessionId)
        #expect(newID != oldID)
        #expect(state.activeModelId == "model-b")
        #expect(state.messages.map(\.content) == ["persist me"])
        let rows = try await compressor.getMessages(newID, limit: 10)
        #expect(rows.map(\.content) == ["persist me"])
        #expect(try await compressor.countMessages(oldID) == 1)
        await store.close()
    }

    @MainActor @Test("model switch preserves an interrupted response in the durable fork")
    func modelSwitchPreservesInterruptedResponse() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat_model_switch_interrupt_\(UUID().uuidString).sqlite").path
        let store = SQLiteStore(path: path)
        try await store.open()
        let compressor = SessionCompressor(store: store, fts: FTS5Search(store: store))
        let oldID = try await compressor.createSession(modelId: "model-a")
        _ = try await compressor.addMessage(
            sessionId: oldID, role: "user", content: "persist me", tokenCount: 7)

        let state = Self.makeState()
        state.sessionCompressorProvider = { compressor }
        state.bindTranscript(to: Self.session(oldID, modelId: "model-a"))
        state.messages = [ChatMessage(role: "user", content: "persist me")]
        state.responseText = "partial answer"
        state.loading = true
        state.unloadModelForModelSwitch = { _ in true }
        state.activateSessionForModelSwitch = { _ in }

        state.onModelChanged(newModelId: "model-b")
        if let task = state.pendingUnloadTask { await task.value }

        let newID = try #require(state.sessionId)
        let rows = try await compressor.getMessages(newID, limit: 10)
        #expect(rows.count == 2)
        #expect(rows.contains { $0.content == "persist me" })
        #expect(rows.contains { $0.interrupted && $0.content.contains("partial answer") })
        await store.close()
    }

    @MainActor @Test("a failed model-switch fork leaves the original binding intact")
    func failedModelSwitchLeavesBinding() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat_model_switch_failure_\(UUID().uuidString).sqlite").path
        let store = SQLiteStore(path: path)
        try await store.open()
        let compressor = SessionCompressor(store: store, fts: FTS5Search(store: store))
        let oldID = try await compressor.createSession(modelId: "model-a")

        let state = Self.makeState()
        state.sessionCompressorProvider = { compressor }
        state.bindTranscript(to: Self.session(oldID, modelId: "model-a"))
        let revision = state.sessionBindingRevision
        state.createSessionForModelSwitch = { _, _, _ in
            throw SQLiteError.executionFailed(detail: "injected fork failure")
        }
        state.unloadModelForModelSwitch = { _ in true }

        state.onModelChanged(newModelId: "model-b")
        if let task = state.pendingUnloadTask { await task.value }

        #expect(state.sessionId == oldID)
        #expect(state.activeModelId == "model-a")
        #expect(state.errorMessage != nil)
        #expect(state.sessionBindingRevision == revision + 1)
        await store.close()
    }
}
