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
        state.createSessionForModelSwitch = { _ in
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
        state.createSessionForModelSwitch = { _ in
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
        state.createSessionForModelSwitch = { modelId in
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
        state.createSessionForModelSwitch = { _ in 99 }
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
}
