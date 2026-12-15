// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ModelStore.swift. The single source of truth for the ready-model directory.
///
/// M7: the omlx-aligned ready-model directory layer. The unified register for every hub
/// download and local model. omlx counterparts: `~/.omlx/models` (`settings.py:44`
/// DEFAULT_BASE_PATH; `settings.py:232` get_model_dirs; `admin/routes.py:297` HF lands straight in model_dir).
///
/// Layout (all under root, isomorphic to omlx `~/.omlx/models`):
/// ```
/// <root>/huggingface/models--<ns>--<name>/   HubCache native layout (blobs/ + snapshots/<rev>/…),
///                                            hard-forced by the swift-huggingface library shape (HubCache
///                                            has only the .environment / .cacheDirectory inits,
///                                            .build/checkouts/swift-huggingface HubCache.swift:85,93),
///                                            resumable download ✓, interoperable with the Python huggingface home cache ✓
/// <root>/<ns>/<name>/                         ModelScope flat. Aligned with omlx (no /{revision} tier;
///                                            omlx/admin/ms_downloader.py: "Preserve {owner}/{model}
///                                            layout to match other tools (LMStudio, huggingface-cli)")
/// <root>/local/<name>/                        models the user placed themselves
/// ```
///
/// Root: `$OCOREAI_MODELS_DIR` > `~/.ocoreai/models` (platform-independent; aligned with omlx
/// `~/.omlx/models`, settings.py:209 "[] means ~/.omlx/models").
/// Old scattered locations (discovery and cleanup only, never moved into or written): the old
/// default root (Application Support / .local/share), the old `modelscope/<ns>/<name>/<rev>/`
/// three-tier, the HF home cache `~/.cache/huggingface/hub`, `Caches/org.ml-explore.mlx-swift-lm`,
/// `Caches/ocoreai/modelscope`.
///
/// This file decides which directory counts as a ready model. The download side (MS/HF), the
/// load side (`MLXBridge.readyWeightsDir`), and the UI side (listing/removal) all take paths
/// from here; no site may assemble a Caches path on its own.

import Foundation
import HuggingFace

enum ModelStore {

    // MARK: - Directory naming (strictly consistent with the downstream layout)

    /// HF HubCache repo-directory prefix (`HubCache.swift:115`: `<kind>--<ns>--<name>`, kind=model).
    static let hubRepoPrefix = "models--"

    static let hubSubRoot = "huggingface"
    static let msSubRoot = "modelscope"
    static let localSubRoot = "local"

    /// The official ModelScope API root domain (single source, shared by three readers:
    /// `ModelScopeSearchClient` / `ModelScopeDownloader` / `HubConfigFetcher`). The canonical
    /// value aligns with the upstream omlx Python SDK (`ms_downloader.py`) and SearchClient's
    /// existing default `modelscope.cn` (root domain, not the www alias). Mirror/proxy stays
    /// overridable through the `MODELSCOPE_ENDPOINT` environment variable (see
    /// ModelStore.defaultModelScopeEndpoint).
    static let modelScopeDefaultBaseURL = "https://modelscope.cn"

    // MARK: - Root directory

    /// The unified ready-model root (aligned with omlx `~/.omlx/models`, settings.py:209):
    /// `$OCOREAI_MODELS_DIR` > `~/.ocoreai/models` (platform-independent).
    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["OCOREAI_MODELS_DIR"],
            !override.isEmpty
        {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".ocoreai")
            .appendingPathComponent("models")
    }

    /// The old default root (legacy, discovery and cleanup only, never written):
    /// macOS `~/Library/Application Support/ocoreai/models`; elsewhere `~/.local/share/ocoreai/models`.
    static var legacyRoot: URL {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        #if os(macOS)
        return
            home
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("ocoreai")
            .appendingPathComponent("models")
        #else
        return
            home
            .appendingPathComponent(".local")
            .appendingPathComponent("share")
            .appendingPathComponent("ocoreai")
            .appendingPathComponent("models")
        #endif
    }

    /// The HF hub root (root/huggingface). The argument to `HubCache(cacheDirectory:)`.
    static var hubRoot: URL { root.appendingPathComponent(hubSubRoot) }

    /// Strip the store/source prefix from a wire id (`hf:org/name` /
    /// `huggingface:org/name` / `mscope:org/name` → `org/name`); local
    /// absolute paths pass through untouched. Shared by `/v1/models`
    /// listing and the PATCH sampling existence gate so the two can never
    /// disagree about what an id means.
    static func normalizeModelId(_ raw: String) -> String {
        if raw.hasPrefix("hf:"), raw != "hf:" { return String(raw.dropFirst(3)) }
        if raw.hasPrefix("huggingface:") { return String(raw.dropFirst(12)) }
        if raw.hasPrefix("mscope:"), raw != "mscope:" { return String(raw.dropFirst(7)) }
        return raw
    }

    /// The file set a model download must contain.
    ///
    /// One home: the HF lane, the ModelScope lane and the dry-run plan all ask for the same
    /// globs, so a plan can never report a smaller hole than the download it describes digs.
    /// Same set as upstream `modelDownloadPatterns` (pin `635290754`,
    /// `Libraries/MLXLMCommon/ModelFactory.swift:8`), redefined here because upstream declares
    /// it `package`-scoped and it is not visible across the package boundary.
    static let modelDownloadPatterns = ["*.safetensors", "*.json", "*.jinja"]

    /// The `HubClient` anchored to the ready directory (authentication through `.environment`,
    /// same route as the old macro path; cache pinned to `hubRoot`). The SDK's `detectHost()`
    /// reads HF_ENDPOINT, so SettingsStore.useHFMirror's setenv is the live switch (applied on
    /// every construction; official by default — a mirror is a third-party relay and the user
    /// opts in explicitly).
    static func readyHubClient() -> HuggingFace.HubClient {
        ensureLayout()
        return HuggingFace.HubClient(cache: HuggingFace.HubCache(cacheDirectory: hubRoot))
    }

    /// The ModelScope root (root/modelscope).
    static var msRoot: URL { root.appendingPathComponent(msSubRoot) }

    /// The user-placed-model root (root/local).
    static var localRoot: URL { root.appendingPathComponent(localSubRoot) }

    // MARK: - ModelScope layout (omlx-aligned)

    /// The MS ready repo directory (the canonical write position, omlx flat):
    /// `root/<ns>/<name>/`, no /{revision} tier; omlx/admin/ms_downloader.py:885
    /// `target_dir = self._model_dir / task.repo_id`, comment "Preserve {owner}/{model} layout
    /// to match other tools (LMStudio, huggingface-cli)".
    static func msRepoDir(_ repoId: String) -> URL {
        var dir = root
        for part in repoId.split(separator: "/") where !part.isEmpty {
            dir = dir.appendingPathComponent(String(part))
        }
        return dir
    }

    /// The MS legacy three-tier bases (discovery and cleanup only, never written):
    /// `.../<base-modelscope>/<ns>/<name>/<rev>/` = old default root/modelscope, old canonical
    /// root/modelscope (the 54f92b7 era), old Caches ocoreai/modelscope.
    static func msBases() -> [URL] {
        var bases: [URL] = [
            legacyRoot.appendingPathComponent(msSubRoot),
            root.appendingPathComponent(msSubRoot),
        ]
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            bases.append(caches.appendingPathComponent("ocoreai/modelscope"))
        }
        return bases
    }

    // MARK: - Legacy placements (discovery and cleanup only, never moved into or written)

    /// The HF-side legacy bases: old default root + home cache (`.cache/huggingface/hub`) +
    /// Caches flat (`org.ml-explore.mlx-swift-lm`). Shared by resolve/discover/remove.
    static func legacyHFBases() -> [URL] {
        var bases: [URL] = [legacyRoot]
        let home = URL(fileURLWithPath: NSHomeDirectory())
        bases.append(
            home
                .appendingPathComponent(".cache")
                .appendingPathComponent("huggingface")
                .appendingPathComponent("hub"))
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            bases.append(caches.appendingPathComponent("org.ml-explore.mlx-swift-lm"))
        }
        return bases
    }

    /// Ensures the ready root exists (idempotent) — only `root`.
    /// Aligned with omlx (one root `~/.omlx/models`, no provider subdirectories): every model
    /// lands in `root/<org>/<name>/`, and the download source (HF/MS) never partitions the disk.
    /// hubRoot/msRoot/localRoot stay lazy-read by their own discovery/legacy fallbacks and are
    /// no longer pre-created by the layout layer. Pre-creating them re-spawned the three empty
    /// directories `models/{huggingface,modelscope,local}` at every launch (the user stated
    /// plainly: they should not exist).
    @discardableResult
    static func ensureLayout() -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    // MARK: - Repo-name encoding (HubCache-compatible: `/` ↔ `--`)

    /// `"org/name"` → `"models--org--name"` (the first `/` → the first `--`).
    static func encodeHubRepo(_ repoId: String) -> String {
        var out = hubRepoPrefix
        let parts = repoId.components(separatedBy: "/")
        for (i, p) in parts.enumerated() {
            if i > 0 { out.append("--") }
            out.append(p)
        }
        return out
    }

    /// `"models--org--name"` → `("org","name")` (split at the first `--`; the name may itself contain `--`).
    /// A directory without the `models--` prefix returns nil.
    static func decodeHubRepo(_ dirName: String) -> (namespace: String, name: String)? {
        guard dirName.hasPrefix(hubRepoPrefix) else { return nil }
        let raw = String(dirName.dropFirst(hubRepoPrefix.count))
        guard let dash = raw.firstRange(of: "--") else { return nil }
        let namespace = String(raw[..<dash.lowerBound])
        let name = String(raw[dash.upperBound...])
        guard !namespace.isEmpty, !name.isEmpty else { return nil }
        return (namespace, name)
    }

    // MARK: - Readiness and directory resolution

    /// The directory holds a non-empty `.safetensors`.
    static func hasValidSafetensors(in dir: URL) -> Bool {
        let fm = FileManager.default
        // `contentsOfDirectory(at:)` throws on a directory SYMBOLIC LINK (measured live
        // 12-07: a real dir under root enumerates, a linked one reads invisible with no
        // error). A linked weights dir is the legitimate external-disk layout, so enumerate
        // through the target on the retry. Identity stays the root path: only this probe
        // resolves, the published id and weightsDir never become the outside path.
        let entries =
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]))
            ?? (try? fm.contentsOfDirectory(
                at: dir.standardizedFileURL.resolvingSymlinksInPath(),
                includingPropertiesForKeys: [.fileSizeKey]))
        guard fm.fileExists(atPath: dir.path), let files = entries else { return false }
        for item in files where item.pathExtension == "safetensors" {
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0 { return true }
        }
        return false
    }

    /// Readiness gate for "ready model dirs": a non-empty `safetensors` (MLX/Hub weights)
    /// OR. On a platform that can run Core AI. A Core AI asset (`.aimodel` / `.aimodelc`).
    ///
    /// A dir with neither stays invisible (e.g. the orphan 09-14 812MB partial download
    /// of Qwen2.5-0.5B. Metadata only, no weights, no asset). On platforms without Core
    /// AI (< macOS 27 / iOS 27) an asset-only dir is loadable by nobody, so it is invisible.
    private static func isReadyModelDir(_ dir: URL) -> Bool {
        if hasValidSafetensors(in: dir) { return true }
        if #available(macOS 27.0, iOS 27.0, *) {
            return hasCoreAIAsset(at: dir)
        }
        return false
    }

    /// Core AI asset extension probe. The single source of truth for "is this a Core AI
    /// asset (a file or bundle root directory holding `.aimodel` / `.aimodelc`)".
    ///
    /// Mirrors upstream coreai-models `ModelStructure.assetExtensions` +
    /// `ModelBundle.resolveAssetURL` (asset check). Pure `FileManager`, no CoreAI import,
    /// compiled on every platform, so UI-layer readiness checks can call it from un-gated
    /// code. `PreparedModel.hasCoreAIAsset` (CoreAIEngine, gated file) delegates here.
    static func hasCoreAIAsset(at url: URL) -> Bool {
        let extensions: Set<String> = ["aimodel", "aimodelc"]
        // A path ending in a known asset extension IS the asset (asset bundles
        // are themselves directories, so check this before scanning as a dir).
        if extensions.contains(url.pathExtension) { return true }
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil
            )
        } catch {
            return false
        }
        return entries.contains { extensions.contains($0.pathExtension) }
    }

    /// Are this repo's weights already on disk, in any ready layout (hub snapshot,
    /// MS flat/legacy)? One home for "bytes here": the boot prewarm's eligibility
    /// and the first-run driver's cached fact both ask it, so neither can invent a
    /// second spelling of ready.
    static func hasReadyWeights(_ repoId: String) -> Bool {
        hubReadyDir(repoId) != nil || msReadyDir(repoId) != nil
    }

    /// The HF repo's ready directory. Resolved in order, returning the first candidate that
    /// holds a non-empty safetensors:
    /// 1) new root `root/huggingface/models--<ns>--<name>/snapshots/<rev>/` (HubCache shape, the write anchor)
    /// 2) the same shape under the old default root (historical `Application Support/ocoreai/models/huggingface/…`)
    /// 3) the HF home cache `~/.cache/huggingface/hub/…` (shared with Python clients)
    /// 4) Caches flat `org.ml-explore.mlx-swift-lm/<repoId>/` (the early macro default)
    static func hubReadyDir(_ repoId: String) -> URL? {
        let encoded = encodeHubRepo(repoId)
        for base in [hubRoot, legacyRoot.appendingPathComponent(hubSubRoot)] {
            if let dir = snapshotDir(of: base.appendingPathComponent(encoded)) {
                return dir
            }
        }
        if let dir = snapshotDir(of: legacyHFBases()[1].appendingPathComponent(encoded)) {
            return dir
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        if let caches {
            let legacyBase = caches.appendingPathComponent("org.ml-explore.mlx-swift-lm")
            for sub in [encoded, repoId] {
                let dir = legacyBase.appendingPathComponent(sub)
                if hasValidSafetensors(in: dir) { return dir }
            }
        }
        return nil
    }

    /// Resolves a directory in HubCache shape: `snapshots/<first-valid-rev>/` first, else the flat directory itself.
    static func snapshotDir(of repoDir: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: repoDir.path) else { return nil }
        let snapshots = repoDir.appendingPathComponent("snapshots")
        if let kids = try? FileManager.default.contentsOfDirectory(
            at: snapshots, includingPropertiesForKeys: nil)
        {
            for kid in kids where hasValidSafetensors(in: kid) { return kid }
        }
        if hasValidSafetensors(in: repoDir) { return repoDir }
        return nil
    }

    /// The MS ready directory. (1) the canonical flat `root/<ns>/<name>/` (omlx-aligned), then
    /// (2) the legacy three-tier `msBases()/<ns>/<name>/<rev>/` (rev order: master → main → any existing).
    static func msReadyDir(_ repoId: String) -> URL? {
        let fm = FileManager.default
        let flat = msRepoDir(repoId)
        if hasValidSafetensors(in: flat) { return flat }
        for base in msBases() {
            let repoBase = base.appendingPathComponent(repoId)
            guard fm.fileExists(atPath: repoBase.path),
                let entries = try? fm.contentsOfDirectory(
                    at: repoBase, includingPropertiesForKeys: nil)
            else { continue }
            let all = entries.filter { $0.hasDirectoryPath }
            for rev in ["master", "main"] {
                let revDir = repoBase.appendingPathComponent(rev)
                if hasValidSafetensors(in: revDir) { return revDir }
            }
            if let first = all.first(where: { hasValidSafetensors(in: $0) }) {
                return first
            }
        }
        return nil
    }

    // MARK: - Ready-model discovery (dedup, source-independent)

    /// One ready-model entry.
    struct ReadyModel: Hashable, Sendable {
        /// EnginePool's id convention: hub models carry a prefix (`hf:`/`mscope:`), local models are absolute paths.
        let id: String
        /// The weights directory (for loading).
        let weightsDir: URL
        let isVlm: Bool
        /// The context window the server can serve, tokens. Read from the weights directory's
        /// `config.json` key `max_position_embeddings` (fallback `n_ctx`, then the same key
        /// inside `text_config`; the same resolution order as HubConfigFetcher); no config →
        /// nil (unknown ≠ a false claim). One disk read yields it, same source and order as the
        /// `max_context_length` resolved at load time by `EnginePool`/`HubConfigFetcher`, so the
        /// wire capability is never a guess.
        /// `var` + default: Swift's member initializer does NOT generate a parameter for a
        /// defaulted `let` (extra argument error); only `var` becomes a defaulted init parameter.
        var contextLength: Int? = nil
        /// Whether the checkpoint is a drafter-only artifact: it takes a turn on no face.
        /// Set by ``discoverReady`` from the checkpoint's own `model_type`.
        var isDrafterOnly: Bool = false
    }

    /// `model_type` values that name a drafter-only checkpoint — a checkpoint upstream loads
    /// only as a speculative drafter, so requesting it as a target dies at the factory with
    /// `unsupportedModelType` (measured live 12-09: `Unsupported model type: qwen3_5_mtp`).
    /// Upstream keeps its layout table private, so the names are restated here from
    /// mlx-swift-lm `Libraries/MLXLLM/Models/Qwen35MTP.swift:389` (`qwen3_5_mtp`/`qwen3_8_mtp`
    /// marked `.standalone`) and `Libraries/MLXVLM/Models/Gemma4Assistant.swift:45,441`
    /// (the two gemma assistant drafters).
    ///
    /// If upstream later learns to serve one of these as a target, this list is stale in the
    /// safe direction: the checkpoint stays off the chat picker while the engine's own 400
    /// `model_unsupported` remains the backstop for anything the list misses. Only an observed
    /// refusal may set `/v1/models` `state: "unsupported"` (`EnginePool.unsupportedLoads`),
    /// so this fact never denies a capability on the wire.
    static let drafterOnlyModelTypes: Set<String> = [
        "qwen3_5_mtp", "qwen3_8_mtp", "gemma4_assistant", "gemma4_unified_assistant",
    ]

    /// The checkpoint's declared `model_type`, nil when unreadable. Top level only: a
    /// composite target declares its own type there, not the drafter's.
    static func modelType(weightsDir: URL) -> String? {
        guard
            let data = try? Data(contentsOf: weightsDir.appendingPathComponent("config.json")),
            let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return config["model_type"] as? String
    }

    static func isDrafterOnlyArtifact(weightsDir: URL) -> Bool {
        guard let modelType = modelType(weightsDir: weightsDir) else { return false }
        return drafterOnlyModelTypes.contains(modelType)
    }

    /// Resolve a ready model's served context window from its on-disk config.
    /// Same key order as ``HubConfigFetcher`` (max_context_length →
    /// max_position_embeddings → n_ctx, top level then `text_config`), but
    /// the DEFAULT differs by honesty contract: the fetcher needs *a* value
    /// to build a ModelConfig, so it defaults 131_072; discovery exposes the
    /// capability, so absent keys report nil rather than a fabricated bound.
    /// Canonical "does this checkpoint accept images" predicate for the whole app.
    ///
    /// ONE truth source, because there were three disagreeing ones (proven
    /// 2026-10-12): discovery here tested only `preprocessor_config.json`, while
    /// the loader (`MLXModelLoader.isVLMModel`, MLXBridge) tested only
    /// `processor_config.json`. Consequence on the installed default model
    /// (gemma-4-e2b-it-4bit, which ships `processor_config.json` and NOT
    /// `preprocessor_config.json`): the engine loaded a real VLM container and
    /// answered an image correctly ("Red"), while `GET /v1/models` published
    /// `vlm:false` and the GUI hid the vision badge. A capability the product
    /// has but denies on the wire, so standard clients refuse to attach images.
    /// The inverse also held: an older checkpoint shipping only
    /// `preprocessor_config.json` was advertised as a VLM but loaded as a plain
    /// LLM, which cannot take images at all.
    ///
    /// Accepted set mirrors upstream mlx-swift-lm `VLMModelFactory.loadProcessorConfig`
    /// (Libraries/MLXVLM/VLMModelFactory.swift:549-556), which reads
    /// `preprocessor_config.json` first and falls back to `processor_config.json`
    /// Same two filenames, applied one level up (discovery instead of loading).
    static func hasVisionProcessor(
        at dir: URL, fileManager fm: FileManager = .default
    ) -> Bool {
        for name in ["preprocessor_config.json", "processor_config.json"] {
            if fm.fileExists(atPath: dir.appendingPathComponent(name).path) { return true }
        }
        return false
    }

    static func contextLength(weightsDir: URL) -> Int? {
        guard
            let data = try? Data(contentsOf: weightsDir.appendingPathComponent("config.json")),
            let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        func resolveInt(_ key: String) -> Int? {
            if let v = config[key] as? NSNumber, v.intValue > 0 { return v.intValue }
            if let tc = config["text_config"] as? [String: Any],
                let v = tc[key] as? NSNumber, v.intValue > 0
            {
                return v.intValue
            }
            return nil
        }
        return resolveInt("max_context_length") ?? resolveInt("max_position_embeddings")
            ?? resolveInt("n_ctx")
    }

    /// Scans the new root plus the old scattered locations and returns every ready model (a
    /// non-empty safetensors present). Deduplication: one (source, repoId) keeps the first hit
    /// (the new layout wins).
    static func discoverReady() -> [ReadyModel] {
        let fm = FileManager.default
        var out: [ReadyModel] = []
        var seen = Set<String>()
        // One site for the artifact fact, so every discovery route (hub, legacy, local)
        // answers it the same way.
        func add(_ m: ReadyModel) {
            var m = m
            m.isDrafterOnly = isDrafterOnlyArtifact(weightsDir: m.weightsDir)
            let key = m.id
            if seen.insert(key).inserted { out.append(m) }
        }

        // 1) HF. New root + old home cache (models-- encoded directories).
        let hubBases = [
            hubRoot,
            URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent(".cache").appendingPathComponent("huggingface")
                .appendingPathComponent("hub"),
        ]
        for base in hubBases where fm.fileExists(atPath: base.path) {
            if let entries = try? fm.contentsOfDirectory(
                at: base, includingPropertiesForKeys: nil)
            {
                for entry in entries {
                    guard let (ns, name) = decodeHubRepo(entry.lastPathComponent) else { continue }
                    let repoId = "\(ns)/\(name)"
                    guard let dir = snapshotDir(of: entry) else { continue }
                    add(
                        ReadyModel(
                            id: "hf:\(repoId)",
                            weightsDir: dir,
                            isVlm: hasVisionProcessor(at: dir),
                            contextLength: contextLength(weightsDir: dir)
                        ))
                }
            }
        }
        // Legacy layout B, flat directories (org.ml-explore.mlx-swift-lm/<repoId>/).
        let legacyB = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("org.ml-explore.mlx-swift-lm")
        if let legacyB, fm.fileExists(atPath: legacyB.path),
            let repos = try? fm.contentsOfDirectory(at: legacyB, includingPropertiesForKeys: nil)
        {
            for repo in repos {
                if isReadyModelDir(repo) {
                    add(
                        ReadyModel(
                            id: "hf:\(repo.lastPathComponent)",
                            weightsDir: repo,
                            isVlm: hasVisionProcessor(at: repo),
                            contextLength: contextLength(weightsDir: repo)))
                }
            }
        }

        // 2) ModelScope. Direct scan of the new flat root/<ns>/<name>/ (omlx-aligned; provider
        // reserved directories excluded).
        let reserved = Set([hubSubRoot, localSubRoot, msSubRoot])
        if let orgEntries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil)
        {
            for org in orgEntries {
                guard
                    org.hasDirectoryPath,
                    !reserved.contains(org.lastPathComponent),
                    let names = try? fm.contentsOfDirectory(
                        at: org, includingPropertiesForKeys: nil)
                else { continue }
                for name in names {
                    if isReadyModelDir(name) {
                        add(
                            ReadyModel(
                                id: "mscope:\(org.lastPathComponent)/\(name.lastPathComponent)",
                                weightsDir: name,
                                isVlm: hasVisionProcessor(at: name),
                                contextLength: contextLength(weightsDir: name)))
                    }
                }
            }
        }
        // 2b) MS legacy three-tier <base>/<ns>/<name>/<rev>/: old default root / old canonical root / old Caches.
        for base in msBases() where fm.fileExists(atPath: base.path) {
            guard
                let nsList = try? fm.contentsOfDirectory(
                    at: base, includingPropertiesForKeys: nil)
            else { continue }
            for ns in nsList {
                guard
                    let nameList = try? fm.contentsOfDirectory(
                        at: ns, includingPropertiesForKeys: nil)
                else { continue }
                for name in nameList {
                    guard
                        let revs = try? fm.contentsOfDirectory(
                            at: name, includingPropertiesForKeys: nil)
                    else { continue }
                    if let ready = revs.first(where: { isReadyModelDir($0) }) {
                        add(
                            ReadyModel(
                                id: "mscope:\(ns.lastPathComponent)/\(name.lastPathComponent)",
                                weightsDir: ready,
                                isVlm: hasVisionProcessor(at: ready),
                                contextLength: contextLength(weightsDir: ready)))
                    }
                }
            }
        }

        // 3) Local. <root>/local/<name>/
        if fm.fileExists(atPath: localRoot.path),
            let names = try? fm.contentsOfDirectory(at: localRoot, includingPropertiesForKeys: nil)
        {
            for dir in names where isReadyModelDir(dir) {
                add(
                    ReadyModel(
                        id: dir.standardizedFileURL.path,
                        weightsDir: dir.standardizedFileURL,
                        isVlm: hasVisionProcessor(at: dir),
                        contextLength: contextLength(weightsDir: dir)))
            }
        }

        return out
    }

    // MARK: - Cleanup (delete = remove the directory; legacy locations are hit too, nothing is moved)

    /// Removes every local placement of one hub model (the new canonical position + all legacy
    /// positions). The `local` source is not handled here. `source` accepts only `"huggingFace"`
    /// / `"modelScope"` (any other value throws `removeNotApplicable`).
    static func removeReady(repoId: String, source: String) throws {
        enum ModelStoreError: Error, Equatable {
            case removeNotApplicable(source: String)
        }

        let fm = FileManager.default
        func rm(_ url: URL) throws {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }

        switch source {
        case "huggingFace":
            let encoded = encodeHubRepo(repoId)
            // HubCache shape: new root + old default root + home cache.
            for base in [
                hubRoot, legacyRoot.appendingPathComponent(hubSubRoot), legacyHFBases()[1],
            ] {
                try rm(base.appendingPathComponent(encoded))
            }
            // Early-macro Caches flat (both directory-name shapes).
            if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
                .first
            {
                let legacyBase = caches.appendingPathComponent("org.ml-explore.mlx-swift-lm")
                try rm(legacyBase.appendingPathComponent(encoded))
                try rm(legacyBase.appendingPathComponent(repoId))
            }
        case "modelScope":
            // New flat: root/<ns>/<name>/; legacy three-tier: the whole repo directory under each legacy base /<ns>/<name>/.
            try rm(msRepoDir(repoId))
            for base in msBases() {
                try rm(base.appendingPathComponent(repoId))
            }
        default:
            throw ModelStoreError.removeNotApplicable(source: source)
        }
    }
}
