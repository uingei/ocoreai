/// EngineHandleTerminationTests.swift. Pin who may raise the caller's cancellation token.
///
/// Why a gate here: the token the caller hands a stream is its stop *intent*, and lanes
/// read it after the turn to decide what the surface says. When `continuation.onTermination`
/// raised it on `.finished` too, a normal eos completion looked like a client cancel: the
/// GUI direct lane cut its own stream loop and labelled the finished turn 「已中断」
/// (measured live 12-18: `StdTurn reason=eos`, bubble "...[已中断]"). ACP closed the same
/// class 11-30 with `turnClientStops`; this is the mechanism home. The third arm pins the
/// other half of the same live measurement: the finished answer rendered a second time as a
/// lingering streaming preview (`chat()`'s exit must clear `responseText`).
import Foundation
import Testing

@testable import ocoreai

private enum DemoError: Error { case stop }

@Suite("EngineHandle — the caller token rides consumer intent, not stream end")
struct EngineHandleTerminationTests {

    @Test("cancelled raises; finished does not")
    func predicate() {
        #expect(EngineHandle.cancelsCallerToken(on: .cancelled))
        #expect(!EngineHandle.cancelsCallerToken(on: .finished(nil)))
        // A completion that carries an error is still a completion: the engine
        // stopped by itself, not because the consumer stopped reading.
        #expect(!EngineHandle.cancelsCallerToken(on: .finished(DemoError.stop)))
    }

    @Test("both stream facades gate the raise through the one predicate")
    func bothSitesRouteThroughThePredicate() throws {
        let root = repoRoot(from: #filePath)
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/ocoreai/Engine/EngineHandle.swift"),
            encoding: .utf8)
        // Floor: the scan read the file it claims to read.
        #expect(source.contains("func generateFromMessages"), "wrong file or a gutted one")
        let flat = source.components(separatedBy: .whitespacesAndNewlines).joined()
        let gated = "ifEngineHandle.cancelsCallerToken(on:term){cancellation.cancel()}"
        #expect(
            flat.components(separatedBy: gated).count - 1 == 2,
            "both generate routes must gate the raise through the predicate, exactly once each")
        #expect(
            !flat.contains("onTermination={@Sendable_term{cancellation.cancel()}"),
            "an ungated onTermination autocancels normal completion — the stop-word lie shape")
    }

    @Test("chat()'s common exit clears the live preview the transcript already owns")
    func finalizationClearsResponseText() throws {
        let root = repoRoot(from: #filePath)
        let source = try String(
            contentsOf: root.appendingPathComponent(
                "Sources/ocoreai/UI/ViewModels/ChatViewModel.swift"),
            encoding: .utf8)
        // Floor: the scan read the file it claims to read.
        #expect(source.contains("cancelInference()"), "wrong file or a gutted one")
        let flat = source.components(separatedBy: .whitespacesAndNewlines).joined()
        let marker = "PerceptionEngine.shared.inferenceEnded()"
        guard let start = flat.range(of: marker) else {
            Issue.record("the common-exit finalization moved — the scan is stale")
            return
        }
        guard
            let end = flat.range(
                of: "currentTokPerSec=nil", range: start.upperBound ..< flat.endIndex)
        else {
            Issue.record("finalization does not end at the telemetry reset — wrong slice")
            return
        }
        #expect(
            flat[start.upperBound ..< end.lowerBound].contains("responseText=\"\""),
            "left set, responseTextDisplay renders the finished answer again below its bubble"
        )
    }

    private func repoRoot(from path: String) -> URL {
        var repoRoot = URL(fileURLWithPath: path).deletingLastPathComponent()
        while repoRoot.path != "/",
            !FileManager.default.fileExists(
                atPath: repoRoot.appendingPathComponent("Package.swift").path)
        {
            repoRoot.deleteLastPathComponent()
        }
        if repoRoot.path == "/" {
            Issue.record("repo root not found from \(path)")
        }
        return repoRoot
    }
}
