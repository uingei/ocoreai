// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ContextWindowPolicy: adjudicates where the effective context window comes from (pure function, zero disk, zero network).
///
/// The pinned gap (measured 2026-10-12): every budget surface (the ChatView gauge /
/// `get_context_remaining` / auto-compression / the 400 wall) read only
/// `getSamplingConfig(modelId:).maxContextWindow`, which stays nil until a human sends
/// `PATCH {"max_context_window":N}`, and the GUI exposes no such control (grep
/// `maxContextWindow` in `Sources/ocoreai/UI/` = 0). So a model whose local
/// `mlx-community/gemma-4-e2b-it-4bit/config.json` plainly declares
/// `text_config.max_position_embeddings = 131072` behaves as if its capacity were
/// unknowable. This suite pins the corrected adjudication value by value.
///
/// Reference: `mlx-swift-lm` `KVCacheLayerStatus.CapacitySource`
/// (`.modelDefined`/`.requested`/`.unbounded`) — the same provenance axis lifted one level;
/// `RoPEUtils.swift:521` `maxPositionEmbeddings ?? 131072` (131072 is upstream's own default).
import Foundation
import Testing

@testable import ocoreai

@Suite("ContextWindowPolicy.resolve")
struct ResolveTests {

    /// With no human override, the model's own declared window must become the budget. This is the cut that was fixed.
    @Test("no override → model-declared window becomes the cap")
    func declaredBecomesCapWithoutOverride() {
        let r = ContextWindowPolicy.resolve(override: nil, declared: 131_072)
        #expect(r.tokens == 131_072)
        #expect(r.source == .modelDefined)
        #expect(r.isKnown)
    }

    /// An explicit override always beats the declared value (the human decides), and provenance records requested.
    @Test("override wins over declared")
    func overrideWins() {
        let r = ContextWindowPolicy.resolve(override: 65_536, declared: 131_072)
        #expect(r.tokens == 65_536)
        #expect(r.source == .requested)
    }

    /// Neither present → unknown; never fabricate a number (the codex `unknown` path).
    @Test("both absent → unknown, never a fabricated budget")
    func bothAbsent() {
        let r = ContextWindowPolicy.resolve(override: nil, declared: nil)
        #expect(r.tokens == nil)
        #expect(r.source == .unknown)
        #expect(!r.isKnown)
        #expect(r.tokensOrZero == 0)
    }

    /// A non-positive value = treated as missing: a real config.json never yields 0/negative
    /// (`ModelStore.contextLength` already filters `> 0`), while overriding to 0 would silently disable every budget surface.
    @Test("non-positive override falls through to declared")
    func nonPositiveOverrideFallsThrough() {
        let zero = ContextWindowPolicy.resolve(override: 0, declared: 131_072)
        #expect(zero.tokens == 131_072)
        #expect(zero.source == .modelDefined)

        let negative = ContextWindowPolicy.resolve(override: -1, declared: 131_072)
        #expect(negative.tokens == 131_072)
        #expect(negative.source == .modelDefined)
    }

    @Test("non-positive declared is not a window")
    func nonPositiveDeclaredIsUnknown() {
        #expect(ContextWindowPolicy.resolve(override: nil, declared: 0).source == .unknown)
        #expect(ContextWindowPolicy.resolve(override: nil, declared: -5).tokens == nil)
    }

    /// Once the window is knowable, the budget arithmetic and the 400 wall take effect together (the 131072 boundary pinned value by value).
    @Test("declared window arms the wall at its exact boundary")
    func wallArmsAtBoundary() {
        let cap = ContextWindowPolicy.resolve(override: nil, declared: 131_072).tokens
        #expect(!promptExceedsContextWindow(promptTokens: 131_072, maxContextWindow: cap))
        #expect(promptExceedsContextWindow(promptTokens: 131_073, maxContextWindow: cap))
        // Before the fix cap == nil → a prompt of any size never hits the wall and slams into the engine.
        #expect(!promptExceedsContextWindow(promptTokens: 10_000_000, maxContextWindow: nil))
    }

    /// The gauge's remainder and `get_context_remaining` are one function (single source of truth).
    @Test("declared window yields a real meter remainder")
    func meterRemainder() {
        let cap = ContextWindowPolicy.resolve(override: nil, declared: 131_072).tokens
        #expect(ContextRemaining.tokensRemaining(limit: cap, used: 130_000) == 1_072)
        #expect(ContextRemaining.tokensRemaining(limit: cap, used: 131_072) == 0)
        #expect(ContextRemaining.tokensRemaining(limit: cap, used: 200_000) == 0)
        #expect(ContextRemaining.tokensRemaining(limit: nil, used: 10) == nil)
    }
}

@Suite("ContextWindowPolicy.overrideTokens")
struct OverrideLookupTests {

    /// The override table is keyed by bare canonical id; a request carrying an `hf:`/`mscope:`
    /// prefix must still hit it, or an override the human set would not take effect for them.
    @Test("prefixed request finds bare-canonical override")
    func prefixedRequestFindsBareOverride() {
        let table: [String: ModelSamplingConfig] = [
            "mlx-community/Qwen3.6-27B-oQ4e-mtp": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 32_768
                return c
            }()
        ]
        #expect(
            ContextWindowPolicy.overrideTokens(
                in: table, for: "hf:mlx-community/Qwen3.6-27B-oQ4e-mtp"
            ) {
                $0.maxContextWindow
            } == 32_768)
        #expect(
            ContextWindowPolicy.overrideTokens(
                in: table, for: "mscope:mlx-community/Qwen3.6-27B-oQ4e-mtp"
            ) {
                $0.maxContextWindow
            } == 32_768)
    }

    /// The reverse: when the table stores prefixed keys, a bare request hits them too.
    @Test("bare request finds prefixed override")
    func bareRequestFindsPrefixedOverride() {
        let table: [String: ModelSamplingConfig] = [
            "hf:mlx-community/LFM2.5-Embedding-350M-4bit": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 128_000
                return c
            }()
        ]
        #expect(
            ContextWindowPolicy.overrideTokens(
                in: table, for: "mlx-community/LFM2.5-Embedding-350M-4bit"
            ) {
                $0.maxContextWindow
            } == 128_000)
    }

    /// The same must hold for the ModelScope prefix, or only the HF half got fixed.
    @Test("bare request finds mscope-prefixed override")
    func bareRequestFindsMscopeOverride() {
        let table: [String: ModelSamplingConfig] = [
            "mscope:Qwen/Qwen2.5-7B-Instruct": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 32_768
                return c
            }()
        ]
        #expect(
            ContextWindowPolicy.overrideTokens(
                in: table, for: "Qwen/Qwen2.5-7B-Instruct"
            ) { $0.maxContextWindow } == 32_768)
    }

    /// The old spelling `huggingface:` is a legacy prefix the repo acknowledges
    /// (`ModelStore.normalizeModelId` strips it), so a table storing the old spelling must still hit.
    @Test("legacy huggingface prefix resolves")
    func legacyPrefixResolves() {
        let table: [String: ModelSamplingConfig] = [
            "huggingface:org/model": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 8_192
                return c
            }()
        ]
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "org/model") { $0.maxContextWindow }
                == 8_192)
    }

    /// Cross-hub ambiguity is inherent to the id space: a same-named repo on two hubs is two
    /// models. The contract = hit the first in a fixed order, inspectable and deliberately
    /// changeable after inspection; not arbitrary lexicographic order.
    @Test("cross-hub collision resolves by documented precedence")
    func crossHubCollisionIsDeterministic() {
        let table: [String: ModelSamplingConfig] = [
            "hf:shared/name": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 4_096
                return c
            }(),
            "mscope:shared/name": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 16_384
                return c
            }(),
        ]
        // Order pin: the order of candidateKeys IS the adjudication order.
        #expect(
            ContextWindowPolicy.candidateKeys(for: "shared/name")
                == [
                    "shared/name", "hf:shared/name", "huggingface:shared/name",
                    "mscope:shared/name",
                ])
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "shared/name") {
                $0.maxContextWindow
            }
                == 4_096)
        // An explicitly prefixed request is immune to the ambiguity; each hits its own value.
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "mscope:shared/name") {
                $0.maxContextWindow
            } == 16_384)
    }

    /// An id that matches nothing still returns nil; more candidate keys must not let it collide with a neighbour's config.
    @Test("unmatched id still yields nil, never a neighbour's window")
    func unmatchedIdYieldsNil() {
        let table: [String: ModelSamplingConfig] = [
            "hf:other/name": {
                var c = ModelSamplingConfig()
                c.maxContextWindow = 2_048
                return c
            }()
        ]
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "unrelated/name") {
                $0.maxContextWindow
            } == nil)
    }

    /// An override field of nil (never set) → nil, handing back to the declared value; not a hit on a 0.
    @Test("unset override yields nil")
    func unsetOverrideYieldsNil() {
        let table: [String: ModelSamplingConfig] = ["org/name": .default]
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "org/name") { $0.maxContextWindow }
                == nil)
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "hf:org/name") {
                $0.maxContextWindow
            }
                == nil)
        // A wholly unrecognized id → nil
        #expect(
            ContextWindowPolicy.overrideTokens(in: table, for: "other/name") { $0.maxContextWindow }
                == nil)
    }
}

/// The disk → budget end-to-end pin: nothing covered this before, and this is the cut that
/// was fixed. The window's true value always sat in `config.json`; it just never reached the
/// budget surface. Here a fixture reproduces the real shapes (top-level / `text_config`
/// nesting / three-key precedence), pinning the `ModelStore.contextLength` →
/// `ContextWindowPolicy.resolve` chain, runnable on a clean CI machine without a locally
/// downloaded model.
@Suite("ContextWindowPolicy — disk config → effective budget")
struct DiskToBudgetTests {

    private func weightsDir(named name: String, configJSON: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-window-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(configJSON.utf8).write(to: dir.appendingPathComponent("config.json"))
        return dir
    }

    /// Real-device shape: `text_config.max_position_embeddings = 131072`
    /// (`~/.ocoreai/models/mlx-community/gemma-4-e2b-it-4bit/config.json`).
    /// No human override → that value must become the budget, provenance = modelDefined.
    @Test("nested text_config window becomes the effective cap")
    func nestedTextConfigResolves() throws {
        let dir = try weightsDir(
            named: "nested",
            configJSON: """
                {"model_type":"mm_gemma","text_config":{"hidden_size":2880,\
                "max_position_embeddings":131072,"num_hidden_layers":46}}
                """)
        defer { try? FileManager.default.removeItem(at: dir) }
        let declared = ModelStore.contextLength(weightsDir: dir)
        #expect(declared == 131_072)
        let resolved = ContextWindowPolicy.resolve(override: nil, declared: declared)
        #expect(resolved.tokens == 131_072)
        #expect(resolved.source == .modelDefined)
    }

    /// Key precedence matches `HubConfigFetcher`'s order: a top-level `max_context_length` beats
    /// `max_position_embeddings` / `n_ctx`。
    @Test("key precedence matches the fetcher order")
    func keyPrecedence() throws {
        let dir = try weightsDir(
            named: "precedence",
            configJSON: """
                {"max_context_length":262144,"max_position_embeddings":131072,"n_ctx":4096}
                """)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ModelStore.contextLength(weightsDir: dir) == 262_144)

        let noTop = try weightsDir(
            named: "no-top",
            configJSON: """
                {"max_position_embeddings":131072,"n_ctx":4096}
                """)
        defer { try? FileManager.default.removeItem(at: noTop) }
        #expect(ModelStore.contextLength(weightsDir: noTop) == 131_072)

        let onlyCtx = try weightsDir(
            named: "only-nctx",
            configJSON: """
                {"n_ctx":8192}
                """)
        defer { try? FileManager.default.removeItem(at: onlyCtx) }
        #expect(ModelStore.contextLength(weightsDir: onlyCtx) == 8_192)
    }

    /// Honest contract: missing key / no config / non-positive → nil (unknown), never falling
    /// back to the 131072 default. Upstream `RoPEUtils`'s `?? 131072` is a default it uses to
    /// build its own ModelConfig; the capability-discovery surface must not inherit it.
    @Test("absent or non-positive keys report unknown, never a fabricated default")
    func absentKeysStayUnknown() throws {
        let empty = try weightsDir(
            named: "empty",
            configJSON: """
                {"model_type":"llama","vocab_size":151643}
                """)
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(ModelStore.contextLength(weightsDir: empty) == nil)
        let resolved = ContextWindowPolicy.resolve(override: nil, declared: nil)
        #expect(resolved.tokens == nil && resolved.source == .unknown)

        let zero = try weightsDir(
            named: "zero",
            configJSON: """
                {"max_position_embeddings":0,"n_ctx":-1}
                """)
        defer { try? FileManager.default.removeItem(at: zero) }
        #expect(ModelStore.contextLength(weightsDir: zero) == nil)

        let missing = URL(
            fileURLWithPath: "/tmp/ctx-window-missing-\(UUID().uuidString)", isDirectory: true)
        #expect(ModelStore.contextLength(weightsDir: missing) == nil)
    }

    /// Override and declaration both present: the human decides, but the log/UI must read this as requested.
    @Test("override wins on disk-resolved values and keeps provenance")
    func overrideWinsFromDisk() throws {
        let dir = try weightsDir(
            named: "override",
            configJSON: """
                {"text_config":{"max_position_embeddings":131072}}
                """)
        defer { try? FileManager.default.removeItem(at: dir) }
        let declared = ModelStore.contextLength(weightsDir: dir)
        let resolved = ContextWindowPolicy.resolve(override: 32_768, declared: declared)
        #expect(resolved.tokens == 32_768)
        #expect(resolved.source == .requested)
        #expect(resolved.source.rawValue == "requested")
    }
}

@Suite("ContextWindowPolicy — human-typed window and provenance label")
struct HumanSurfaceTests {

    /// A window typed by hand in the GUI must be exact value for value: the K/M suffix is the
    /// inverse of the models-page rendering ("131K"), so what the user sees and what they type are one notation.
    @Test("typed windows parse exactly, K/M suffixes included")
    func typedWindowsParseExactly() {
        #expect(ContextWindowPolicy.parseOverride("32768") == 32_768)
        #expect(ContextWindowPolicy.parseOverride("32k") == 32_768)
        #expect(ContextWindowPolicy.parseOverride("32K") == 32_768)
        #expect(ContextWindowPolicy.parseOverride(" 8 K ") == 8_192)
        #expect(ContextWindowPolicy.parseOverride("1m") == 1_048_576)
        #expect(ContextWindowPolicy.parseOverride("1,024") == 1_024)
        #expect(ContextWindowPolicy.parseOverride("131072") == 131_072)
    }

    /// Empty / garbage / non-positive is always nil = "inherit the model's declaration." Treating
    /// 0 as a legal ceiling would make every budget surface look configured while all are off. That is a lie, not a budget.
    @Test("empty, garbage, and non-positive input mean inherit, never zero")
    func invalidInputMeansInherit() {
        for text in ["", "   ", "0", "-1", "abc", "k", "1kk", "1.5", "0k"] {
            #expect(
                ContextWindowPolicy.parseOverride(text) == nil,
                "input \"\(text)\" must not mint a cap")
        }
    }

    /// The boundary is pinned at Int64: representable values are accepted (≈1.05e18),
    /// unrepresentable ones are refused rather than trapping into a crash. Whether to also clamp
    /// against local memory = the open decision annotated in this file; we do not decide it for the user here.
    @Test("overflow boundary is exactly Int64, and never traps")
    func overflowBoundaryIsInt64() {
        // 999999999999 * 1024 * 1024 ≈ 1.05e18. Representable, honoured as typed.
        #expect(
            ContextWindowPolicy.parseOverride("999999999999m") == 999_999_999_999 * 1_024 * 1_024)
        // One more digit overflows Int64 (≈1.05e19). Refused, not trapped.
        #expect(ContextWindowPolicy.parseOverride("9999999999999m") == nil)
        #expect(ContextWindowPolicy.parseOverride("99999999999999999999") == nil)
    }

    /// The rendering notation matches the models page (`ModelID.contextString`): the same number
    /// must not grow two looks on different screens.
    @Test("short token rendering matches the models page")
    func shortTokensRendering() {
        #expect(ContextWindowPolicy.shortTokens(131_072) == "131K")
        #expect(ContextWindowPolicy.shortTokens(128_000) == "128K")
        #expect(ContextWindowPolicy.shortTokens(1_000) == "1K")
        #expect(ContextWindowPolicy.shortTokens(512) == "512")
    }

    /// "the model's declared 131K" and "the 32K you set by hand" are two different statements and
    /// must be distinguishable; when the window is unknown the label disappears with it (no caption on a budget that does not exist).
    @Test("provenance separates model-declared from hand-set and vanishes when unknown")
    func provenanceSeparatesModelFromHandSet() {
        let fromModel = ContextWindowPolicy.resolve(override: nil, declared: 131_072)
        let handSet = ContextWindowPolicy.resolve(override: 32_768, declared: 131_072)
        let unknown = ContextWindowPolicy.resolve(override: nil, declared: nil)
        let modelLabel = ContextWindowPolicy.provenanceLabel(for: fromModel)
        let manualLabel = ContextWindowPolicy.provenanceLabel(for: handSet)
        #expect(modelLabel != nil && manualLabel != nil)
        #expect(modelLabel != manualLabel, "model-declared and hand-set must read differently")
        #expect(ContextWindowPolicy.provenanceLabel(for: unknown) == nil)
    }

    /// When the override wins it must still carry the model's own declaration, or the params card
    /// can only vaguely say "leave blank to inherit" and cannot report the number it inherits.
    @Test("declared window survives an override so the hint can name it")
    func declaredSurvivesOverride() {
        #expect(
            ContextWindowPolicy.resolve(override: 32_768, declared: 131_072).declared == 131_072)
        #expect(
            ContextWindowPolicy.resolve(override: nil, declared: 131_072).declared == 131_072)
        #expect(ContextWindowPolicy.resolve(override: nil, declared: nil).declared == nil)
    }
}
