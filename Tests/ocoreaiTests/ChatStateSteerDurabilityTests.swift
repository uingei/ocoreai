// Copyright © 2026 uingei.
// Licensed under MIT.

import Foundation
import Testing

@testable import ocoreai

private final class SteerSubmissionGate {
    var entered = false
    var released = false
}

@Suite("ChatState steer durable admission")
struct ChatStateSteerDurabilityTests {
    private enum TestError: Error {
        case writeFailed
    }

    private static func session(_ id: Int64) -> SessionModel {
        SessionModel(
            id: id, modelId: "model-a", createdAt: .now, updatedAt: .now,
            messageCount: 0, tokenCount: 0, summary: nil, ttlDays: 0,
            workspaceDirectory: nil)
    }

    @MainActor
    @Test("a failed durable write does not accept or enqueue a steer")
    func failedWriteDoesNotAdmit() async {
        let key = "steer-red-\(UUID().uuidString)"
        let state = ChatState(sessionId: 41, inferenceSessionId: key)
        var writeCount = 0
        state.persistSteerHook = { _, _, _ in
            writeCount += 1
            throw TestError.writeFailed
        }
        defer { SteerQueue.shared.discard(sessionKey: key) }

        let accepted = await state.submitSteer("please change course")

        #expect(writeCount == 1)
        #expect(accepted == false)
        #expect(state.messages.isEmpty)
        #expect(SteerQueue.shared.pendingCount(sessionKey: key) == 0)
        #expect(state.errorMessage != nil)
        state.errorMessage = nil
        #expect(state.steerPersistenceFailed == false)
    }

    @MainActor
    @Test("a successful durable write precedes queue admission")
    func successfulWritePrecedesAdmission() async {
        let key = "steer-green-\(UUID().uuidString)"
        let state = ChatState(sessionId: 42, inferenceSessionId: key)
        var observed: (Int64, String, String)?
        state.persistSteerHook = { sessionID, role, content in
            #expect(SteerQueue.shared.pendingCount(sessionKey: key) == 0)
            observed = (sessionID, role, content)
        }
        defer { SteerQueue.shared.discard(sessionKey: key) }

        let accepted = await state.submitSteer("  please change course  ")

        #expect(accepted)
        #expect(observed?.0 == 42)
        #expect(observed?.1 == "user")
        #expect(observed?.2 == "» please change course")
        #expect(state.messages.map(\.content) == ["» please change course"])
        #expect(SteerQueue.shared.drain(sessionKey: key).map(\.text) == ["please change course"])
    }

    @MainActor
    @Test("a binding change during write does not admit a stale steer")
    func bindingChangeDoesNotAdmit() async {
        let key = "steer-stale-\(UUID().uuidString)"
        let state = ChatState(sessionId: 41, inferenceSessionId: key)
        state.persistSteerHook = { _, _, _ in
            state.bindTranscript(to: Self.session(43))
        }
        defer { SteerQueue.shared.discard(sessionKey: key) }

        let accepted = await state.submitSteer("please change course")

        #expect(accepted == false)
        #expect(state.messages.isEmpty)
        #expect(SteerQueue.shared.pendingCount(sessionKey: key) == 0)
    }

    @MainActor
    @Test("a second submission cannot overtake an in-flight durable write")
    func concurrentSubmissionIsSerialized() async {
        let key = "steer-serial-\(UUID().uuidString)"
        let state = ChatState(sessionId: 44, inferenceSessionId: key)
        let gate = SteerSubmissionGate()
        state.persistSteerHook = { _, _, _ in
            gate.entered = true
            while !gate.released {
                await Task.yield()
            }
        }
        defer { SteerQueue.shared.discard(sessionKey: key) }

        let first = Task { await state.submitSteer("first") }
        while !gate.entered {
            await Task.yield()
        }
        let second = await state.submitSteer("second")
        #expect(second == false)
        gate.released = true
        #expect(await first.value)
        #expect(SteerQueue.shared.drain(sessionKey: key).map(\.text) == ["first"])
    }
}
