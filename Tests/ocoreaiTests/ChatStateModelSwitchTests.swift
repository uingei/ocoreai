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

    @MainActor @Test("a newer model choice wins after an older activation suspends")
    func newerChoiceWinsAfterActivation() async {
        let state = Self.makeState()
        state.bindTranscript(to: Self.session(1, modelId: "model-a"))
        let oldActivation = ModelSwitchGate()
        let newActivation = ModelSwitchGate()
        defer {
            oldActivation.released = true
            newActivation.released = true
        }
        var activations: [Int64] = []
        state.unloadModelForModelSwitch = { _ in true }
        state.createSessionForModelSwitch = { modelId in
            modelId == "model-b" ? Int64(20) : Int64(30)
        }
        state.activateSessionForModelSwitch = { id in
            activations.append(id)
            let gate = id == 20 ? oldActivation : newActivation
            gate.entered = true
            while !gate.released { await Task.yield() }
        }

        state.onModelChanged(newModelId: "model-b")
        while !oldActivation.entered { await Task.yield() }
        let oldTask = state.pendingUnloadTask
        state.onModelChanged(newModelId: "model-c")
        while !newActivation.entered { await Task.yield() }
        let newTask = state.pendingUnloadTask

        newActivation.released = true
        if let newTask { await newTask.value }
        #expect(state.activeModelId == "model-c")
        #expect(state.sessionId == 30)

        oldActivation.released = true
        if let oldTask { await oldTask.value }
        #expect(state.activeModelId == "model-c")
        #expect(state.sessionId == 30)
        #expect(activations == [20, 30])
    }
}
