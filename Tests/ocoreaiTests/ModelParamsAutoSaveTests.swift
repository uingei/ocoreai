import Foundation
import Testing

@testable import ocoreai

@MainActor
private final class AutoSaveLog {
    var temperatures: [Float] = []
    var events: [String] = []

    func record(_ config: ModelSamplingConfig, for modelId: String) {
        temperatures.append(config.temperature)
        events.append(modelId)
    }
}

@MainActor
private final class AutoSaveGate {
    var started = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor @Suite("ModelParams auto-save", .serialized)
struct ModelParamsAutoSaveTests {
    @Test("rapid edits leave only the latest snapshot")
    func rapidEditsLeaveLatestSnapshot() async throws {
        let view = ModelParamsView(modelId: "test-model")
        let log = AutoSaveLog()
        let save: @MainActor (ModelSamplingConfig, String) async -> Void = { config, modelId in
            log.record(config, for: modelId)
        }
        var first = ModelSamplingConfig.default
        first.temperature = 0.1
        var second = ModelSamplingConfig.default
        second.temperature = 0.2

        view.scheduleAutoSave(config: first, modelId: "model", delay: .milliseconds(80), save: save)
        view.scheduleAutoSave(
            config: second, modelId: "model", delay: .milliseconds(10), save: save)
        try await Task.sleep(for: .milliseconds(160))

        #expect(log.temperatures == [0.2])
    }

    @Test("a newer save waits for an in-flight older save")
    func newerSaveWaitsForInFlightOlderSave() async throws {
        let view = ModelParamsView(modelId: "test-model")
        let log = AutoSaveLog()
        let gate = AutoSaveGate()
        let save: @MainActor (ModelSamplingConfig, String) async -> Void = { config, _ in
            if config.temperature == 0.1 {
                log.events.append("first:start")
                await gate.wait()
                log.events.append("first:end")
            } else {
                log.events.append("second:end")
            }
        }
        var first = ModelSamplingConfig.default
        first.temperature = 0.1
        var second = ModelSamplingConfig.default
        second.temperature = 0.2

        view.scheduleAutoSave(config: first, modelId: "model", delay: .zero, save: save)
        for _ in 0 ..< 20 where !gate.started { await Task.yield() }
        view.scheduleAutoSave(config: second, modelId: "model", delay: .zero, save: save)
        try await Task.sleep(for: .milliseconds(30))
        let beforeRelease = log.events
        gate.release()
        for _ in 0 ..< 40 where log.events.count < 3 { try await Task.sleep(for: .milliseconds(5)) }

        #expect(gate.started)
        #expect(beforeRelease == ["first:start"])
        #expect(log.events == ["first:start", "first:end", "second:end"])
    }

    @Test("draining without cancellation preserves the pending save")
    func drainingWithoutCancellationPreservesPendingSave() async throws {
        let view = ModelParamsView(modelId: "test-model")
        let log = AutoSaveLog()
        let save: @MainActor (ModelSamplingConfig, String) async -> Void = { config, modelId in
            log.record(config, for: modelId)
        }
        var config = ModelSamplingConfig.default
        config.temperature = 0.3

        view.scheduleAutoSave(
            config: config, modelId: "model", delay: .milliseconds(20), save: save)
        await view.drainAutoSave(cancel: false)

        #expect(log.temperatures == [0.3])
    }

    @Test("draining during a newer edit preserves ordering")
    func drainingDuringNewerEditPreservesOrdering() async throws {
        let view = ModelParamsView(modelId: "test-model")
        let log = AutoSaveLog()
        let gate = AutoSaveGate()
        let save: @MainActor (ModelSamplingConfig, String) async -> Void = { config, _ in
            if config.temperature == 0.1 {
                log.events.append("first:start")
                await gate.wait()
                log.events.append("first:end")
            } else {
                log.events.append("second:end")
            }
        }
        var first = ModelSamplingConfig.default
        first.temperature = 0.1
        var second = ModelSamplingConfig.default
        second.temperature = 0.2

        view.scheduleAutoSave(config: first, modelId: "model", delay: .zero, save: save)
        for _ in 0 ..< 20 where !gate.started { await Task.yield() }
        let drain = Task { await view.drainAutoSave(cancel: false) }
        await Task.yield()
        view.scheduleAutoSave(config: second, modelId: "model", delay: .zero, save: save)
        gate.release()
        await drain.value

        #expect(log.events == ["first:start", "first:end", "second:end"])
    }
}
