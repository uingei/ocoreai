// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ModelStore (就绪模型目录). Unit tests
///
/// Coverage:
/// - repo encoding/decoding (HubCache-compatible `models--<ns>--<name>`)
/// - 就绪判定: valid / zero-byte / missing safetensors
/// - hubReadyDir: new-root snapshots layout + legacy home-cache fallback
/// - msReadyDir: master/main revision resolution
/// - discoverReady: mixed HF + MS + local tree, dedup
/// - removeReady: removal across new + legacy roots
///
/// M7: omlx 对齐"就绪模型目录"层。omlx 对应物 `~/.omlx/models`(settings.py:44/232)。

import Foundation
import Testing

@testable import ocoreai

@Suite("ModelStore: 就绪模型目录", .serialized)
struct ModelStoreTests {

    // MARK: - helpers

    @discardableResult
    private static func file(at url: URL, contents: Data = Data([1, 2, 3])) throws -> URL {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url)
        return url
    }

    private static var tmpRoot: URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ocoreai-modelstore-tests-\(UUID().uuidString.prefix(8))")
    }

    // MARK: - repo encoding

    @Test("encodeHubRepo matches HubCache models-- convention")
    func encodeMatchesHubCache() {
        #expect(ModelStore.encodeHubRepo("org/name") == "models--org--name")
        #expect(ModelStore.encodeHubRepo("a/b/c") == "models--a--b--c")
        #expect(ModelStore.encodeHubRepo("org/name.v2") == "models--org--name.v2")
    }

    @Test("encode/decode roundtrip preserves repo id")
    func roundtrip() {
        // Domain contract: hub repo ids are 2-segment (owner/repo). Same as
        // huggingface_hub's python `--` cache encoding. No deeper nesting exists,
        // so decode only needs to split on the first `--`.
        let samples = ["org/name", "org/x--weird", "ns/model.final"]
        for s in samples {
            let encoded = ModelStore.encodeHubRepo(s)
            #expect(
                ModelStore.decodeHubRepo(encoded).flatMap { "\($0.namespace)/\($0.name)" } == s,
                "roundtrip failed for \(s)")
        }
        #expect(ModelStore.decodeHubRepo("not--encoded") == nil)
        #expect(ModelStore.decodeHubRepo("models--") == nil)
    }

    // MARK: - 就绪判定

    @Test("hasValidSafetensors: valid file accepted, zero-byte rejected, missing dir false")
    func validSafetensors() throws {
        let root = Self.tmpRoot
        let fm = FileManager.default

        // valid
        let good = try Self.file(
            at: root.appendingPathComponent("hf/models--org--good/snapshots/main/model.safetensors")
        )
        #expect(ModelStore.hasValidSafetensors(in: good.deletingLastPathComponent()))

        // zero-byte = incomplete download → not ready
        let zeroDir = root.appendingPathComponent("hf/models--org--zero/snapshots/main")
        let zeroFile = zeroDir.appendingPathComponent("model.safetensors")
        try fm.createDirectory(at: zeroDir, withIntermediateDirectories: true)
        try Data().write(to: zeroFile)
        #expect(!ModelStore.hasValidSafetensors(in: zeroDir))

        // missing dir
        #expect(!ModelStore.hasValidSafetensors(in: root.appendingPathComponent("nope")))

        try? fm.removeItem(at: root)
    }

    @Test(
        "hasValidSafetensors: a symlinked weights dir reads ready; a broken or empty link does not")
    func symlinkedWeightsDir() throws {
        // Measured 12-07: `contentsOfDirectory(at:)` throws on a directory symlink, so a
        // linked weights dir (the external-disk layout) was invisible with no error.
        let root = Self.tmpRoot
        let fm = FileManager.default
        let outside = root.appendingPathComponent("outside/my-model")
        _ = try Self.file(at: outside.appendingPathComponent("model.safetensors"))
        let link = root.appendingPathComponent("models/org/my-model")
        try fm.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(ModelStore.hasValidSafetensors(in: link), "the link must read as its target")

        // A link to zero-byte weights stays not-ready: the retry must not launder the gate.
        let zeroTarget = root.appendingPathComponent("outside/zero-model")
        try fm.createDirectory(at: zeroTarget, withIntermediateDirectories: true)
        try Data().write(to: zeroTarget.appendingPathComponent("model.safetensors"))
        let zeroLink = root.appendingPathComponent("models/org/zero-model")
        try fm.createSymbolicLink(at: zeroLink, withDestinationURL: zeroTarget)
        #expect(!ModelStore.hasValidSafetensors(in: zeroLink))

        // A broken link stays invisible (the missing file is already the verdict).
        let broken = root.appendingPathComponent("models/org/broken")
        try fm.createSymbolicLink(
            at: broken, withDestinationURL: root.appendingPathComponent("gone"))
        #expect(!ModelStore.hasValidSafetensors(in: broken))

        try? fm.removeItem(at: root)
    }

    // MARK: - hubReadyDir

    @Test("hubReadyDir resolves new-root snapshot, then legacy home cache")
    func hubReadyDirResolution() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("root")
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // New root: blobs + snapshots/main (python-compatible layout)
        _ = try Self.file(
            at: rootURL.appendingPathComponent("huggingface/models--org--ready/blobs/abc.weight"))
        let newSnap = try Self.file(
            at:
                rootURL
                .appendingPathComponent("huggingface")
                .appendingPathComponent("models--org--ready")
                .appendingPathComponent("snapshots")
                .appendingPathComponent("main")
                .appendingPathComponent("model.safetensors"))
        _ = newSnap

        // env redirect → root points at our tmp tree
        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        #expect(
            // /var ↔ /private/var macOS symlink. Compare standardized paths
            ModelStore.hubReadyDir("org/ready")?.standardizedFileURL.path
                == newSnap.deletingLastPathComponent().standardizedFileURL.path,
            "expected snapshots/main to be the ready dir")

        // Legacy layout A only (no new root copy) → still found
        let legacyA =
            home
            .appendingPathComponent(".cache")
            .appendingPathComponent("huggingface")
            .appendingPathComponent("hub")
            .appendingPathComponent("models--other--legacy")
            .appendingPathComponent("snapshots")
            .appendingPathComponent("main")
            .appendingPathComponent("model.safetensors")
        try Self.file(at: legacyA)
        #expect(ModelStore.hubReadyDir("other/legacy") != nil)

        // Missing repo → nil
        #expect(ModelStore.hubReadyDir("org/missing") == nil)

        // cleanup (only legacy dir we created. Never touch other users' caches)
        try? fm.removeItem(at: legacyA.deletingLastPathComponent())
        try? fm.removeItem(at: rootURL)
    }

    // MARK: - msReadyDir

    @Test("msReadyDir resolves master revision first, main second")
    func msReadyDirResolution() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("root")
        let fm = FileManager.default

        // master ready(规范平铺,omlx 对齐)
        let master = try Self.file(
            at:
                rootURL
                .appendingPathComponent("org/a/model.safetensors"))
        // main ready(遗留三级:msRoot/modelscope/org/b/main)
        let main = try Self.file(
            at:
                rootURL
                .appendingPathComponent("modelscope/org/b/main/model.safetensors"))
        _ = (master, main)

        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        #expect(ModelStore.msReadyDir("org/a") == master.deletingLastPathComponent())
        #expect(ModelStore.msReadyDir("org/b") == main.deletingLastPathComponent())
        #expect(ModelStore.msReadyDir("org/c") == nil)

        try? fm.removeItem(at: rootURL)
    }

    // MARK: - discoverReady

    @Test("discoverReady finds HF + MS + local models, deduped by id")
    func discoverReady() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("root")
        let fm = FileManager.default

        func touch(_ rel: String) throws -> URL {
            let url = rootURL.appendingPathComponent(rel)
            return try Self.file(at: url)
        }

        _ = try touch("huggingface/models--ns--hf1/snapshots/main/model.safetensors")
        _ = try touch("org/ms1/model.safetensors")  // 规范平铺(omlx 对齐)
        _ = try touch("modelscope/legacy-ms/m1/master/model.safetensors")  // 遗留三级
        _ = try touch("local/mylocal/model.safetensors")
        // incomplete (zero bytes) must NOT be discovered
        let brokenDir =
            rootURL
            .appendingPathComponent("huggingface/models--ns--broken/snapshots/main")
        let broken = brokenDir.appendingPathComponent("weights.safetensors")
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        try Data().write(to: broken)

        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        let ready = ModelStore.discoverReady()
        let ids = Set(ready.map(\.id))

        #expect(ids.contains("hf:ns/hf1"), "HF ready model missing: \(ids)")
        #expect(ids.contains("mscope:org/ms1"), "MS flat ready model missing: \(ids)")
        #expect(ids.contains("mscope:legacy-ms/m1"), "MS legacy ready model missing: \(ids)")
        #expect(
            ids.contains(where: { $0.hasSuffix("local/mylocal") }),
            "local ready model missing: \(ids)")
        #expect(!ids.contains("hf:ns/broken"), "incomplete model must not be ready: \(ids)")

        // all ready models resolve to an existing weights dir
        for m in ready where m.id != "hf:ns/broken" {
            #expect(fm.fileExists(atPath: m.weightsDir.path), "\(m.id) weights missing")
        }

        try? fm.removeItem(at: rootURL)
    }

    // MARK: - removeReady

    @Test("removeReady deletes new root + legacy location for both providers")
    func removeReady() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("root")
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // 规范平铺写入(root/org/del,omlx 对齐)+ 遗留三级(msRoot/modelscope/org/del/…)
        _ = try Self.file(
            at:
                rootURL
                .appendingPathComponent("org/del/model.safetensors"))
        _ = try Self.file(
            at:
                rootURL
                .appendingPathComponent("modelscope/org/del/master/model.safetensors"))
        _ = try Self.file(
            at:
                home
                .appendingPathComponent(
                    ".cache/huggingface/hub/models--org--del/snapshots/main/model.safetensors"))

        let msFlat =
            home
            .appendingPathComponent("Library/Caches/ocoreai-modelstore-tests")
            .appendingPathComponent("ms/ns/repoX")
        _ = try Self.file(at: msFlat.appendingPathComponent("master/model.safetensors"))

        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        try ModelStore.removeReady(repoId: "org/del", source: "huggingFace")
        #expect(
            !fm.fileExists(
                atPath:
                    rootURL
                    .appendingPathComponent("huggingface/models--org--del").path))
        #expect(
            !fm.fileExists(
                atPath:
                    home
                    .appendingPathComponent(".cache/huggingface/hub/models--org--del").path))

        // MS 删除:规范平铺 org/repoY + 遗留三级 modelscope/org/repoY 一次清净(同一 repoId)
        _ = try Self.file(
            at:
                rootURL
                .appendingPathComponent("org/repoY/model.safetensors"))
        _ = try Self.file(
            at:
                rootURL
                .appendingPathComponent("modelscope/org/repoY/master/model.safetensors"))
        try ModelStore.removeReady(repoId: "org/repoY", source: "modelScope")
        let dbgTree = { () -> String in
            var lines: [String] = []
            if let e = fm.enumerator(at: rootURL, includingPropertiesForKeys: nil) {
                while let u = e.nextObject() as? URL { lines.append(u.path) }
            }
            return lines.joined(separator: "\n")
        }()
        #expect(
            !fm.fileExists(atPath: rootURL.appendingPathComponent("org/repoY").path),
            "flat removed. root=\(ModelStore.root.path) msRepoDir=\(ModelStore.msRepoDir("org/repoY").path) msBases=\(ModelStore.msBases().map(\.path))\nREMAIN:\n\(dbgTree)"
        )
        #expect(
            !fm.fileExists(
                atPath:
                    rootURL
                    .appendingPathComponent("modelscope/org/repoY").path))

        try? fm.removeItem(at: msFlat)
        try? fm.removeItem(at: rootURL)
    }

    // MARK: - MS 平铺规范布局(omlx 对齐)

    @Test("msRepoDir is flat root/<org>/<name>; msReadyDir honors valid safetensors")
    func msFlatLayout() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("msflat")
        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        let dir = ModelStore.msRepoDir("org/name")
        let fm = FileManager.default
        #expect(
            dir.path == rootURL.appendingPathComponent("org/name").path,
            "flat repo dir, no provider/rev layer")
        #expect(
            ModelStore.msRepoDir("a/b/c").path == rootURL.appendingPathComponent("a/b/c").path,
            "3-segment id flattens, no provider/rev injection")
        #expect(ModelStore.msReadyDir("org/name") == nil, "empty repo not ready")

        _ = try Self.file(at: dir.appendingPathComponent("model.safetensors"))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("model.safetensors").path))
        let gotR = ModelStore.msReadyDir("org/name")
        let fileList: [String] =
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.map(
                \.lastPathComponent) ?? []
        #expect(
            gotR != nil && gotR!.path == dir.path,
            "flat ready = repo dir (path identity). hasValid=\(ModelStore.hasValidSafetensors(in: dir)) gotR=\(gotR?.path ?? "nil") dir=\(dir.path) list=\(fileList)"
        )

        // 遗留三级(root/modelscope/leg/x/main)仍可读。omlx 对齐后新布局优先、旧布局兜底
        let legacyReady = try Self.file(
            at:
                rootURL
                .appendingPathComponent("modelscope/leg/x/main/model.safetensors"))
        #expect(
            ModelStore.msReadyDir("leg/x") == legacyReady.deletingLastPathComponent(),
            "legacy three-level base still resolved")

        try? fm.removeItem(at: rootURL)
    }

    // MARK: - CoreAI 资产就绪判定

    /// 资产运行时可用性门。CoreAI 资产(.aimodel/.aimodelc)仅在 macOS 27+/iOS 27+ 可加载;
    /// macOS 26 runner 上"资产目录不可见"才是正确行为, 资产就绪断言在这些面直接跳过。
    private static var coreAIAssetRuntimeAvailable: Bool {
        if #available(macOS 27.0, iOS 27.0, *) { return true }
        return false
    }

    @Test(
        "discoverReady accepts CoreAI asset dirs (no safetensors) under local/ and flat root/org/name/"
    )
    func discoverReadyAcceptsCoreAIAssets() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("root")
        let fm = FileManager.default

        // 资产目录: 含 .aimodelc / .aimodel,无 safetensors。消费层必须识别为 ready
        _ = try Self.file(at: rootURL.appendingPathComponent("local/qwen25-1.5b/main.aimodelc"))
        _ = try Self.file(
            at: rootURL.appendingPathComponent("Qwen/Qwen2.5-1.5B-Instruct/model.aimodel"))
        // 对照: 空资产目录(无 aimodel)不得漏入列表
        let emptyDir = rootURL.appendingPathComponent("Qwen/EmptyDir")
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)

        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        let found = ModelStore.discoverReady()
        let ids = Set(found.map(\.id))

        // 平台无关契约: 无资产目录永远不得漏入
        #expect(
            !ids.contains("mscope:Qwen/EmptyDir"),
            "asset-less dir must NOT surface: \(ids)")

        if Self.coreAIAssetRuntimeAvailable {
            // 27+ 面: 资产目录可加载 → 必须 ready,且 weightsDir 指向资产目录本身
            #expect(
                ids.contains(where: { $0.contains("qwen25-1.5b") }),
                "local/ CoreAI asset dir must be ready: \(ids)")
            #expect(
                ids.contains("mscope:Qwen/Qwen2.5-1.5B-Instruct"),
                "flat root/<org>/<name>/ CoreAI asset dir must be ready: \(ids)")
            let mscopeHit = found.first { $0.id == "mscope:Qwen/Qwen2.5-1.5B-Instruct" }
            #expect(
                mscopeHit?.weightsDir.standardizedFileURL.path
                    == rootURL
                    .appendingPathComponent("Qwen/Qwen2.5-1.5B-Instruct")
                    .standardizedFileURL.path,
                "weightsDir must be the asset dir itself")
        } else {
            // < 27 面(macOS 26 runner 等): 资产目录无人可加载 → 就绪表必须不可见
            // (isReadyModelDir 文档语义: "asset-only dir is … invisible")
            #expect(
                !ids.contains(where: { $0.contains("qwen25-1.5b") }),
                "asset-only dir must be invisible on non-CoreAI platforms: \(ids)")
            #expect(
                !ids.contains("mscope:Qwen/Qwen2.5-1.5B-Instruct"),
                "asset-only dir must be invisible on non-CoreAI platforms: \(ids)")
        }

        try? fm.removeItem(at: rootURL)
    }

    @Test(
        "discoverReady surfaces the REAL export layout (bundle root: metadata.json + tokenizer/ + <name>.aimodel dir)"
    )
    func discoverReadyAcceptsRealExportLayout() async throws {
        let rootURL = Self.tmpRoot.appendingPathComponent("root-real")
        let fm = FileManager.default
        let bundle =
            rootURL
            .appendingPathComponent("Qwen2.5-1.5B-CoreAI")
            .appendingPathComponent("qwen2_5_1_5b_instruct_4bit_weights_8bit_kv_cache_dynamic")

        // metadata.json. Assets.main declares the .aimodel (mirror of the real export)
        let meta =
            #"{"metadata_version":"0.2","kind":"llm","assets":{"main":"qwen2_5_1_5b_instruct_4bit_weights_8bit_kv_cache_dynamic.aimodel"}}"#
            .data(using: .utf8)!
        _ = try Self.file(at: bundle.appendingPathComponent("metadata.json"), contents: meta)
        // tokenizer/ sibling (embedded_tokenizer mirrors the file, harmless)
        _ = try Self.file(at: bundle.appendingPathComponent("tokenizer/tokenizer.json"))
        // the .aimodel is a DIRECTORY (bundle) holding the weights. This is the real shape
        _ = try Self.file(
            at:
                bundle
                .appendingPathComponent(
                    "qwen2_5_1_5b_instruct_4bit_weights_8bit_kv_cache_dynamic.aimodel/main.mlirb"))

        let lease = await ProcessGlobalLease(envKeys: ["OCOREAI_MODELS_DIR"])
        defer { lease.release() }
        setenv("OCOREAI_MODELS_DIR", rootURL.path, 1)
        defer { unsetenv("OCOREAI_MODELS_DIR") }

        let expectedId =
            "mscope:Qwen2.5-1.5B-CoreAI/qwen2_5_1_5b_instruct_4bit_weights_8bit_kv_cache_dynamic"
        let hit = ModelStore.discoverReady().first { $0.id == expectedId }
        if Self.coreAIAssetRuntimeAvailable {
            #expect(hit != nil, "real export layout must surface as ready")
            #expect(
                hit?.weightsDir.standardizedFileURL.path == bundle.standardizedFileURL.path,
                "weightsDir must be the bundle root (engine resolves the .aimodel via assets.main)")
        } else {
            // < 27 面: 纯资产 bundle 无人可加载 → 就绪表必须不可见
            #expect(hit == nil, "asset-only bundle must be invisible on non-CoreAI platforms")
        }

        try? fm.removeItem(at: rootURL)
    }

    // MARK: - context window discovery

    @Test("contextLength reads config truth, never fabricates")
    func contextLengthFromConfig() throws {
        let dir = Self.tmpRoot.appendingPathComponent("ctx")
        // primary key
        _ = try Self.file(
            at: dir.appendingPathComponent("config.json"),
            contents: Data("{\"max_position_embeddings\": 131072}".utf8))
        #expect(ModelStore.contextLength(weightsDir: dir) == 131072)
        // explicit max_context_length wins over max_position_embeddings
        _ = try Self.file(
            at: dir.appendingPathComponent("config.json"),
            contents: Data(
                "{\"max_context_length\": 8192, \"max_position_embeddings\": 131072}".utf8))
        #expect(ModelStore.contextLength(weightsDir: dir) == 8192)
        // multimodal: text_config fallback
        _ = try Self.file(
            at: dir.appendingPathComponent("config.json"),
            contents: Data("{\"text_config\": {\"max_position_embeddings\": 32768}}".utf8))
        #expect(ModelStore.contextLength(weightsDir: dir) == 32768)
        // zero/negative is not a capability. Refuse rather than report
        _ = try Self.file(
            at: dir.appendingPathComponent("config.json"),
            contents: Data("{\"max_position_embeddings\": 0}".utf8))
        #expect(ModelStore.contextLength(weightsDir: dir) == nil)
        // missing config -> nil (unknown != fabricated default)
        let bare = Self.tmpRoot.appendingPathComponent("bare")
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        #expect(ModelStore.contextLength(weightsDir: bare) == nil)
    }
}
