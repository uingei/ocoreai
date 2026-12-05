// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Prewarm eligibility (12-05 conviction): the boot prewarm LOADS a model whose
/// weights are already on disk; it never DOWNLOADS one. Measured on a cold bundle:
/// the prewarm opened a 1.3 GB transfer before any confirmation, so P12's
/// download-after-confirmation was structurally unreachable on a stranger's
/// machine — and `prewarmDefaultModel`'s own caller comment already promised the
/// opposite ("never a download-forcing path without an existing cache entry").
/// Exact values, host-independent: the root is a leased temp dir with a planted
/// ready layout, so no host disk state enters an assertion. Red samples: widening
/// the hub rung back to "any hub id is eligible" reddens the uncached arm; making
/// the cached rung always false reddens the planted arm.

import Foundation
import Testing

@testable import ocoreai

struct PrewarmEligibilityTests {
    @Test(
        "eligibility is disk truth: planted ready model yes, uncached hub id no, local paths by existence"
    )
    func eligibilityFollowsDisk() async throws {
        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("prewarm-eligibility-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            lease.release()
            try? FileManager.default.removeItem(at: root)
        }
        setenv("OCOREAI_MODELS_DIR", root.path, 1)

        // Plant a ready model in the ModelScope flat layout: <root>/<ns>/<name>/
        // holding one non-empty .safetensors — hasValidSafetensors' own contract.
        let planted = root.appendingPathComponent("ocoreai-test/Eligible-4bit", isDirectory: true)
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try Data([0x00]).write(to: planted.appendingPathComponent("model.safetensors"))

        let localFile = root.appendingPathComponent("local-model")
        try Data([0x00]).write(to: localFile)

        #expect(
            EnginePool.prewarmEligible("ocoreai-test/Eligible-4bit") == true,
            "a hub id whose weights are on disk is exactly what prewarm loads")
        #expect(
            EnginePool.prewarmEligible("ocoreai-test/Not-Downloaded-4bit") == false,
            "an uncached hub id must not open a transfer at boot — the stranger's download is the flow's confirmed act"
        )
        #expect(EnginePool.prewarmEligible(localFile.path) == true)
        #expect(EnginePool.prewarmEligible(root.appendingPathComponent("gone").path) == false)
        #expect(EnginePool.prewarmEligible("not-a-model-id") == false)
    }
}
