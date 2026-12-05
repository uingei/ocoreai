// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// FirstRunState.swift. The first-run decision core (P9, owner ruling 12-03).
///
/// What this file is: the pure phase resolution plus the verification runner of the
/// acceptance tail (P12). What it is not: a view, a driver, or a store — the observable
/// driver and the Welcome surface consume it in the next slice. The split is deliberate:
/// the decisions a stranger's first run makes must be reachable from weight-free tests
/// before any pixels exist, and a decision that cannot be tested is a claim.
///
/// The flow (practice 8, read at the object — TensorFold's `start --check`: the first run
/// ends with proof, not instructions):
///   needsModel → (confirm) → downloading → loading → verifying → verified(answer) → done
/// Any step can land on `failed(reason:)` — one of the five non-happy states
/// (`UI/AGENTS.md`): honest copy, and always a way out (retry, or choose another model).
///
/// Two documented decisions:
/// • A machine already serving the default at boot resolves to `.done`: first-run friction
///   is for strangers, and an engine that is serving needs no acceptance turn to be
///   believed. The verification tail applies to the flow's own path — the download or
///   load the flow drove itself.
/// • Verification requires a completed, non-empty REAL answer, not a match against an
///   expected string. The probe is fixed and small; the answer is the engine's own and is
///   shown verbatim (invariant 2: the app calls itself ready from a reply it actually
///   received). A model that answers "Ready." still proved the chain.
///
/// Failure reasons are data, English, framework-quoted — the rendering surface decides
/// localization in the view slice, the way `AppError` copy already does.

import Foundation

/// One resolved state of the first-run flow. Exact values; the gate pins every rung.
enum FirstRunPhase: Equatable, Sendable {
    /// Boot: machine facts not resolved yet.
    case checking
    /// The default model is not on disk. The catalog step: download AFTER confirmation (P12).
    case needsModel
    /// Bytes are in flight. Progress belongs to the download store, never to this enum.
    case downloading
    /// Bytes landed; the engine is loading the model.
    case loading
    /// One real verification turn is in flight (P12's acceptance tail).
    case verifying
    /// A real, completed answer. The app calls itself ready from here.
    case verified(answer: String)
    /// Honest failure with a way out — retry, or choose another model.
    case failed(reason: String)
    /// The flow is complete, or a returning machine never needed it: the normal UI.
    case done
}

/// The facts a phase resolves from. All four are published by existing seams
/// (ModelManager's local/serving sets and its download flag, the engine's readiness);
/// nothing here invents a signal.
struct FirstRunFacts: Equatable, Sendable {
    var defaultModelCached: Bool
    var defaultModelServing: Bool
    var downloadActive: Bool
    var loadActive: Bool
}

/// Pure resolution: the exact decision a view renders is reachable from a test with no
/// engine, no store, no disk. Precedence is liveness-first — a serving model ends the
/// question; in-flight work outranks what it will become; a cached-but-idle default is
/// the load step's (the driver kicks the tracked load on arrival, so the fact set flips
/// to `loadActive` on the next resolve).
enum FirstRunResolver {
    static func resolve(_ facts: FirstRunFacts) -> FirstRunPhase {
        if facts.defaultModelServing { return .done }
        if facts.downloadActive { return .downloading }
        if facts.loadActive { return .loading }
        if facts.defaultModelCached { return .loading }
        return .needsModel
    }
}

/// The acceptance tail (P12), as a runner the gate drives without an engine.
enum FirstRunVerification {
    /// The fixed probe: small, model-agnostic, answered verbatim.
    static let probePrompt = "Reply with exactly one short word: READY"
    static let probeMaxTokens = 32

    /// The lane: a closure returning the engine's answer. Production builds it over
    /// `DirectInferenceClient.complete` — the same client the chat uses, so the check
    /// proves the real lane, not a copy of it. Tests inject it; every rung is weight-free.
    typealias Lane = () async throws -> String

    static func run(modelId: String, lane: Lane) async -> FirstRunPhase {
        do {
            let answer = try await lane()
            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failed(
                    reason:
                        "the model loaded but replied with nothing — retry the check, or choose another model"
                )
            }
            return .verified(answer: trimmed)
        } catch {
            return .failed(
                reason:
                    "the check turn failed: \(error.localizedDescription) — retry, or choose another model"
            )
        }
    }

    /// The production lane: one real turn through the shared client.
    static func productionLane(modelId: String) -> Lane {
        {
            let request = InferenceRequest(
                modelId: modelId,
                messages: [.init(role: "user", content: probePrompt)],
                maxTokens: probeMaxTokens,
            )
            let result = try await DirectInferenceClient.shared.complete(request: request)
            return result.content
        }
    }
}
