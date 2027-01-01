import Foundation
import Testing

@testable import ocoreai

@Suite("AppState channel-shift toast", .serialized)
struct AppStateChannelShiftToastTests {
    private func event(from: ComputeChannel, to: ComputeChannel, timestamp: Date)
        -> ThermalPressureEvent
    {
        ThermalPressureEvent(from: from, to: to, trigger: "thermal", timestamp: timestamp)
    }

    @MainActor @Test("an older dismissal cannot clear a newer toast")
    func olderDismissalDoesNotClearNewerToast() async throws {
        let state = AppState()
        let first = event(from: .gpu, to: .ane, timestamp: Date())
        let second = event(from: .ane, to: .cpu, timestamp: Date().addingTimeInterval(1))

        state.channelShiftToastDismissalDelay = .milliseconds(20)
        let firstTask = Task { await state.onThermalPressureEvent(first) }
        await Task.yield()

        state.channelShiftToastDismissalDelay = .milliseconds(120)
        let secondTask = Task { await state.onThermalPressureEvent(second) }
        await secondTask.value
        await firstTask.value

        #expect(state.channelShiftToast == .init(event: second))

        try await Task.sleep(for: .milliseconds(140))
        #expect(state.channelShiftToast == nil)
    }

    @MainActor @Test("the event callback returns before the toast is dismissed")
    func callbackDoesNotWaitForDismissal() async throws {
        let state = AppState()
        let event = event(from: .gpu, to: .ane, timestamp: Date())
        state.channelShiftToastDismissalDelay = .milliseconds(80)

        await state.onThermalPressureEvent(event)

        #expect(state.channelShiftToast == .init(event: event))
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.channelShiftToast == nil)
    }
}
