// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// The first-run decision core (P9/P12 slice 1): every rung of the phase resolution by
/// exact value, the verification runner's three outcomes, and the probe's shape. The
/// resolver is pure — no engine, no store, no disk — so these run weight-free. Red
/// samples: inverting any precedence rung, or letting an empty answer verify, reddens
/// the arm that names it.

import Foundation
import Testing

@testable import ocoreai

struct FirstRunStateTests {
    @Test("a serving machine ends the question — returning users never see first-run friction")
    func servingDone() {
        #expect(
            FirstRunResolver.resolve(
                FirstRunFacts(
                    defaultModelCached: true, defaultModelServing: true,
                    downloadActive: false, loadActive: false)) == .done)
    }

    @Test("in-flight work outranks what it will become")
    func inFlightPrecedence() {
        #expect(
            FirstRunResolver.resolve(
                FirstRunFacts(
                    defaultModelCached: false, defaultModelServing: false,
                    downloadActive: true, loadActive: false)) == .downloading)
        #expect(
            FirstRunResolver.resolve(
                FirstRunFacts(
                    defaultModelCached: false, defaultModelServing: false,
                    downloadActive: false, loadActive: true)) == .loading)
    }

    @Test("a cached-but-idle default belongs to the load step")
    func cachedIdleIsLoading() {
        #expect(
            FirstRunResolver.resolve(
                FirstRunFacts(
                    defaultModelCached: true, defaultModelServing: false,
                    downloadActive: false, loadActive: false)) == .loading)
    }

    @Test("a stranger on a clean machine gets the catalog step")
    func strangerNeedsModel() {
        #expect(
            FirstRunResolver.resolve(
                FirstRunFacts(
                    defaultModelCached: false, defaultModelServing: false,
                    downloadActive: false, loadActive: false)) == .needsModel)
    }

    @Test("verification: a real answer verifies, verbatim")
    func verifiedVerbatim() async {
        let phase = await FirstRunVerification.run(modelId: "m") { "READY" }
        #expect(phase == .verified(answer: "READY"))
    }

    @Test("verification: whitespace-only is an empty answer, not a verified one")
    func whitespaceOnlyFails() async {
        let phase = await FirstRunVerification.run(modelId: "m") { "  \n " }
        guard case .failed(let reason) = phase else {
            Issue.record("expected failed, got \(phase)")
            return
        }
        #expect(reason.contains("retry"))
        #expect(reason.contains("choose another model"))
    }

    @Test("verification: a thrown lane failure names the cause and keeps the way out")
    func thrownFails() async {
        struct Boom: Error {}
        let phase = await FirstRunVerification.run(modelId: "m") { throw Boom() }
        guard case .failed(let reason) = phase else {
            Issue.record("expected failed, got \(phase)")
            return
        }
        #expect(reason.hasPrefix("the check turn failed:"))
        #expect(reason.contains("choose another model"))
    }

    @Test("the probe is small, fixed, and model-agnostic")
    func probeShape() {
        #expect(FirstRunVerification.probeMaxTokens <= 64)
        #expect(!FirstRunVerification.probePrompt.isEmpty)
    }
}
