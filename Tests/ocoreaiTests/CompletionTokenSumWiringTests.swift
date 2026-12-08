// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Why a gate here: a two-step `curr_time` loop measured 12-08 reported
/// `completion_tokens: 53` against 77 tokens of delivered visible text — the
/// std lane took the FIRST `.info`'s per-step count and the MTP lane the LAST,
/// so every tool-loop step after the first vanished from the wire number. One
/// `.info` fires per `generate()` call and the tool loop runs one call per step;
/// the turn's total is the sum. The scans floor themselves (the file must carry
/// the loop marker and normalize to a substantial size) and pin multiplicity:
/// summing twice would double-count, and either old shape reappearing reddens.

import Foundation
import Testing

@testable import ocoreai

private func count(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

@Suite("completion-token sum wiring — every generate() step of a turn is counted")
struct CompletionTokenSumWiringTests {

    @Test("both lanes sum the per-step counts, exactly once each")
    func bothLanesSumExactlyOnce() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var repoRoot = root
        while repoRoot.path != "/",
            !FileManager.default.fileExists(
                atPath: repoRoot.appendingPathComponent("Package.swift").path)
        {
            repoRoot.deleteLastPathComponent()
        }
        #expect(repoRoot.path != "/", "repo root not found from \(#filePath)")

        let source = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "Sources/ocoreai/Engine/EngineInference.swift"),
            encoding: .utf8)
        // Floor: the scan read the file it claims to read, not an empty neighbour.
        #expect(source.contains("streamDetailsLoop"), "wrong file or a gutted one")
        let flat = source.components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(
            flat.count > 100_000, "normalized source is \(flat.count) chars — the scan did not run")

        #expect(
            count("(actualTokenCount??0)+completionInfo.generationTokenCount", in: flat) == 1,
            "the std lane must sum its per-step counts exactly once")
        #expect(
            count("(localTokenCount??0)+completionInfo.generationTokenCount", in: flat) == 1,
            "the MTP lane must sum its per-step counts exactly once")
    }

    @Test("the first-wins and last-wins shapes stay retired")
    func retiredShapesStayRetired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var repoRoot = root
        while repoRoot.path != "/",
            !FileManager.default.fileExists(
                atPath: repoRoot.appendingPathComponent("Package.swift").path)
        {
            repoRoot.deleteLastPathComponent()
        }
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "Sources/ocoreai/Engine/EngineInference.swift"),
            encoding: .utf8)
        let flat = source.components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(
            count(
                "ifactualTokenCount==nil{actualTokenCount=completionInfo.generationTokenCount",
                in: flat) == 0,
            "the std lane's first-wins shape is back — multi-step turns under-report again")
        #expect(
            count("localTokenCount=completionInfo.generationTokenCount", in: flat) == 0,
            "the MTP lane's last-wins shape is back — the final step alone rides the wire")
    }
}
