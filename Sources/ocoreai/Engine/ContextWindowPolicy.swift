// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ContextWindowPolicy. The single honest source for "how many tokens does this
/// model's window hold", and where that number came from.
///
/// Resolution ladder: human override (`PATCH max_context_window` / Params sheet) →
/// model-declared (`ModelStore.contextLength` over `config.json`) → unknown. Unknown
/// stays `nil` — never a fabricated default. The window is a property of the model,
/// deviated from only by an explicit human override.
///
/// Provenance survives the resolution: `ResolvedContextWindow.source` rides with the number and
/// is logged at the wall, rendered in the GUI (`ModelParamsView`, `ChatView.contextWatermark`)
/// and published on the wire (`/v1/models`: `max_model_len` is the EFFECTIVE window this resolver
/// returns, `max_model_len_basis` names its source — the vllm dialect, `openai/models/
/// serving.py:64-66`, read 11-30; the 11-28 measured lie is closed and recorded in CHANGELOG).
///
/// Still OWNER'S CALL: whether to also clamp an inherited window to what this machine can hold
/// (no memory-based clamp exists; the declared window arms compaction and the 400 wall). See
/// CHANGELOG 10-12 (有效上下文窗口) and `docs/agent/open-items.md`.
///
/// Mirrors `mlx-swift-lm` `KVCacheLayerStatus.CapacitySource` — same provenance axis one level
/// up (session window, not per-layer cache bound); vocabulary reused deliberately.
import Foundation

// MARK: - Provenance

/// Where a resolved context window came from.
enum ContextWindowSource: String, Sendable, Hashable {
    /// A human set it (`PATCH max_context_window` / the Params sheet override).
    case requested
    /// The model declared it (`config.json`, via `ModelStore.contextLength`).
    case modelDefined
    /// Nothing declares a window. Report no number rather than invent one.
    case unknown

    /// The word `max_model_len_basis` publishes so an HTTP client can tell a serving
    /// promise from a checkpoint ceiling. `nil` for `.unknown`: no number rides, so no
    /// word may either (`GET /v1/models` omits `max_model_len` there, never 0).
    var wireWord: String? {
        switch self {
        case .requested: return "requested"
        case .modelDefined: return "model_defined"
        case .unknown: return nil
        }
    }
}

// MARK: - Resolved window

/// A context window plus the claim that justifies it.
struct ResolvedContextWindow: Sendable, Hashable {
    /// Tokens available to prompt + completion. `nil` = genuinely unknown.
    let tokens: Int?
    let source: ContextWindowSource

    /// What the model itself declares, kept even when an override wins, so a UI can
    /// say "you set 32K; the model declares 131K" instead of hiding the difference.
    /// `nil` when nothing was declared for this model.
    let declared: Int?

    /// `declared` defaults to `nil` so a caller that only has the resolved number
    /// (an engine reply, a test fixture) can build one without inventing a claim
    /// about what the model said.
    init(tokens: Int?, source: ContextWindowSource, declared: Int? = nil) {
        self.tokens = tokens
        self.source = source
        self.declared = declared
    }

    /// Tokens as an `Int` when known, `0` when unknown, for consumers that need a
    /// single numeric surface (e.g. `ModelID.maxContext`, whose `contextString`
    /// already renders 0 as "no badge").
    var tokensOrZero: Int { tokens ?? 0 }

    var isKnown: Bool { tokens != nil }
}

// MARK: - Policy

enum ContextWindowPolicy {
    /// Resolve the effective window: explicit override wins, else the model's own
    /// declaration, else unknown.
    ///
    /// Non-positive values are treated as absent: `0`/negative cannot come from a
    /// real `config.json` (`ModelStore.contextLength` filters `> 0`) and a
    /// `PATCH {"max_context_window": 0}` is a client bug, not a zero-token model,
    /// honouring it would silently disable every budget surface.
    ///
    /// - Parameters:
    ///   - override: `ModelSamplingConfig.maxContextWindow` for this model, if set.
    ///   - declared: `ModelStore.contextLength` for this model's weights, if parsable.
    static func resolve(override: Int?, declared: Int?) -> ResolvedContextWindow {
        if let override, override > 0 {
            return ResolvedContextWindow(tokens: override, source: .requested, declared: declared)
        }
        if let declared, declared > 0 {
            return ResolvedContextWindow(
                tokens: declared, source: .modelDefined, declared: declared)
        }
        return ResolvedContextWindow(tokens: nil, source: .unknown, declared: nil)
    }

    /// Locate a user override for `modelId` in a per-model config table, matching
    /// BOTH id spellings: the Params sheet and `PATCH` may address a model by its
    /// bare canonical id (`org/repo`) while the pool key carries an `hf:`/`mscope:`
    /// prefix, or the reverse. Matching only one spelling turns one override into
    /// two silently different configs. The same id-space tearing that
    /// `ModelManager.mergeLocalModels` fixes for the models list.
    ///
    /// Lookup order is deterministic and documented: the id exactly as given, then
    /// its canonical form (`ModelStore.normalizeModelId`), then each prefixed form.
    /// A bare id can address two hubs at once (`hf:org/repo` and `mscope:org/repo`
    /// are different models); the first hit in that order wins rather than leaving
    /// the caller with an unanswerable tie, and `ContextWindowPolicyTests`
    /// pins the choice so a future reorder is a deliberate, reviewed change.
    static func overrideTokens<T>(
        in overrides: [String: T], for modelId: String, extract: (T) -> Int?
    ) -> Int? {
        for key in candidateKeys(for: modelId) {
            if let hit = overrides[key].flatMap(extract) { return hit }
        }
        return nil
    }

    /// The id spellings a config table may be keyed by, in lookup order.
    ///
    /// The prefix vocabulary mirrors what `ModelStore.normalizeModelId` strips
    /// (`ModelStore.swift:96-101`: `hf:` / `huggingface:` / `mscope:`;
    /// `ModelIdentity.swift:6` records that this set is duplicated across the
    /// repo). Used here for LOOKUP only. Never to mint an id, which stays the
    /// job of `ModelIdentity.prefixedId`.
    static func candidateKeys(for modelId: String) -> [String] {
        let canonical = ModelStore.normalizeModelId(modelId)
        var keys = [modelId]
        if canonical != modelId { keys.append(canonical) }
        for prefix in ["hf:", "huggingface:", "mscope:"] {
            let prefixed = prefix + canonical
            if !keys.contains(prefixed) { keys.append(prefixed) }
        }
        return keys
    }

    // MARK: - Human-facing surface (Params sheet / watermark)

    /// Token count rendered the way the models page already renders it
    /// (`ModelID.contextString`: 131072 -> "131K"), so one number never looks like
    /// two different numbers depending on which screen reads it.
    static func shortTokens(_ tokens: Int) -> String {
        tokens >= 1_000 ? "\(tokens / 1_000)K" : "\(tokens)"
    }

    /// Where the displayed number came from, in words a human can read. `nil` when
    /// the window is unknown. The surfaces that hide the number hide the caption
    /// too, rather than captioning a budget that does not exist.
    static func provenanceLabel(for resolved: ResolvedContextWindow) -> String? {
        switch resolved.source {
        case .modelDefined: return StringKey.contextWindowFromModel.l
        case .requested: return StringKey.contextWindowSetManually.l
        case .unknown: return nil
        }
    }

    /// Parse a window a human typed into the Params sheet: `32768`, `32k`, `1M`
    /// (case-insensitive), thousands separators tolerated.
    ///
    /// Empty, unparseable, and non-positive input all return `nil`, which means
    /// *inherit from the model*. Never "zero tokens". Honouring `0` would turn
    /// every budget surface off while looking like a configured cap.
    ///
    /// Overflowing input returns `nil`. A window that cannot be represented cannot
    /// be honoured, and trapping here would be a crash. The boundary is exactly
    /// Int64: `999999999999m` (≈1.05e18) still fits and is honoured as typed,
    /// while `9999999999999m` (≈1.05e19) does not fit and is refused. Whether a
    /// huge-but-representable window should additionally be clamped to what this
    /// machine can hold is a separate, undecided sizing question (see this file's
    /// decision status). It is NOT silently decided here.
    static func parseOverride(_ text: String) -> Int? {
        let cleaned =
            text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty else { return nil }
        var multiplier = 1
        var digits = cleaned
        if cleaned.hasSuffix("k") {
            multiplier = 1_024
            digits = String(cleaned.dropLast())
        } else if cleaned.hasSuffix("m") {
            multiplier = 1_024 * 1_024
            digits = String(cleaned.dropLast())
        }
        guard
            let value = Int(digits.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0
        else { return nil }
        let scaled = value.multipliedReportingOverflow(by: multiplier)
        guard !scaled.overflow, scaled.partialValue > 0 else { return nil }
        return scaled.partialValue
    }
}
