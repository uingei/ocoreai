// Copyright © 2026 uingei@163.com.
/// ConfigRecoveryTests.swift. Last-known-good config recovery (hermes `de2d6a1b93` pattern)
///
/// Exact-value assertions (test-quality rule, no count>N):
///   * good-path layout is exactly `<dir>/backups/config/config.yaml.good`,
///   * snapshot round-trips decode to the EXACT same AppConfig,
///   * corrupt main file + usable snapshot → restored EXACT config, corrupt file
///     left on disk byte-for-byte (inspectable, NOT clobbered),
///   * no snapshot → nil; corrupt snapshot → nil,
///   * unverified (corrupt) write does NOT refresh the good snapshot (stale value kept),
///   * verified write DOES refresh the good snapshot (new exact value visible).
///
/// All paths are injected. Tests never touch `~/.ocoreai`.

import Foundation
import Logging
import Testing
import Yams

@testable import ocoreai

@Suite("ConfigRecovery — last-known-good config recovery")
struct ConfigRecoveryTests {
    // MARK: - Fixture

    private static let logger = Logger(label: "test.config-recovery")

    /// A valid config with EXACT, distinguishable values (round-trip fingerprint).
    private static func exactConfig() -> AppConfig {
        var c = AppConfig()
        c.backend.maxConcurrentSessions = 18
        c.agent.approvalPolicy = "never"
        if var m = c.models["default"] {
            m.modelId = "fixture-model-0"
            c.models["default"] = m
        }
        return c
    }

    private static func writeConfig(_ config: AppConfig, to path: String) throws {
        let yaml = try YAMLEncoder().encode(config)
        try yaml.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
    }

    /// Fresh temp dir + valid config at `configPath`; yields (configPath, goodPath).
    private static func fixture() throws -> (String, String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cfgrec_\(UUID().uuidString.prefix(8))")
        let configPath = dir.appendingPathComponent("config.yaml").path
        try FileManager.default.createDirectory(atPath: dir.path, withIntermediateDirectories: true)
        try writeConfig(exactConfig(), to: configPath)
        return (configPath, ConfigRecovery.goodPath(forConfigPath: configPath))
    }

    private static func cleanup(_ dir: String) {
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: - Path layout (exact)

    @Test("goodPath is <configDir>/backups/config/config.yaml.good (exact layout)")
    func goodPathLayoutExact() {
        let cfg = "/home/u/.ocoreai/config.yaml"
        #expect(
            ConfigRecovery.goodPath(forConfigPath: cfg)
                == "/home/u/.ocoreai/backups/config/config.yaml.good",
            "got \(ConfigRecovery.goodPath(forConfigPath: cfg))"
        )
        let bare = "/tmp/x"
        #expect(
            ConfigRecovery.goodPath(forConfigPath: bare) == "/tmp/backups/config/config.yaml.good")
    }

    // MARK: - Decode (valid / invalid)

    @Test("decode: valid YAML round-trips to the EXACT same AppConfig")
    func decodeRoundTripExact() throws {
        let (cfg, _) = try Self.fixture()
        defer { Self.cleanup(((cfg as NSString).deletingLastPathComponent)) }

        let decoded = try ConfigRecovery.decode(at: cfg)
        #expect(decoded == Self.exactConfig(), "decoded config must equal the exact fixture")
        #expect(decoded.backend.maxConcurrentSessions == 18)
    }

    @Test("decode: corrupt YAML throws (does NOT silently return defaults)")
    func decodeCorruptThrows() throws {
        let (cfg, dir) = try Self.fixture()
        defer { Self.cleanup(dir) }
        try Data("this: is: not: valid: yaml: [[[".utf8).write(to: URL(fileURLWithPath: cfg))

        var threw = false
        do {
            _ = try ConfigRecovery.decode(at: cfg)
        } catch {
            threw = true
        }
        #expect(threw, "corrupt YAML must throw, not decode to defaults")
    }

    @Test("decode: valid YAML failing validation throws (e.g. an unknown approval policy)")
    func decodeInvalidConfigThrows() throws {
        var c = Self.exactConfig()
        c.agent.approvalPolicy = "sometimes"  // not an ApprovalPolicy → ConfigValidationError
        let (cfg, dir) = try Self.fixture()
        defer { Self.cleanup(dir) }
        try Self.writeConfig(c, to: cfg)

        var threw = false
        do {
            _ = try ConfigRecovery.decode(at: cfg)
        } catch {
            threw = true
        }
        #expect(threw, "an approval policy outside ApprovalPolicy must fail validation in decode")
    }

    // MARK: - Snapshot

    @Test("snapshotGood: exact file at good-path, mode 0600, decodes to the exact fixture")
    func snapshotExact() throws {
        let (cfg, good) = try Self.fixture()
        defer { Self.cleanup(((cfg as NSString).deletingLastPathComponent)) }

        try ConfigRecovery.snapshotGood(
            configDirectory: ((cfg as NSString).deletingLastPathComponent), logger: Self.logger)

        #expect(FileManager.default.fileExists(atPath: good))
        let perms =
            try FileManager.default.attributesOfItem(atPath: good)[.posixPermissions] as? NSNumber
        #expect(
            perms?.int16Value == 0o600,
            "good snapshot must be 0600, got \(String(describing: perms))")
        let decoded = try ConfigRecovery.decode(at: good)
        #expect(decoded == Self.exactConfig())
    }

    @Test("verifyAndSnapshot: secures the source config and its directory")
    func verifyAndSnapshotSecuresSource() throws {
        let (cfg, _) = try Self.fixture()
        let dir = (cfg as NSString).deletingLastPathComponent
        defer { Self.cleanup(dir) }
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cfg)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir)

        #expect(
            ConfigRecovery.verifyAndSnapshot(configDirectory: dir, logger: Self.logger))
        let filePerms =
            try fm.attributesOfItem(atPath: cfg)[.posixPermissions] as? NSNumber
        let dirPerms =
            try fm.attributesOfItem(atPath: dir)[.posixPermissions] as? NSNumber
        #expect(filePerms?.int16Value == 0o600, "source config must be 0600")
        #expect(dirPerms?.int16Value == 0o700, "config directory must be 0700")
    }

    @Test("writeConfigText: creates a private directory and exact private file")
    func writeConfigTextSecuresNewFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cfgwrite_\(UUID().uuidString.prefix(8))")
        defer { Self.cleanup(root.path) }
        let dir = root.appendingPathComponent("nested/.ocoreai")
        let cfg = dir.appendingPathComponent("config.yaml")
        let text = "agent:\n  approvalPolicy: never\n"

        try ConfigRecovery.writeConfigText(text, toConfigDirectory: dir.path)

        #expect(try String(contentsOf: cfg, encoding: .utf8) == text)
        let filePerms =
            try FileManager.default.attributesOfItem(atPath: cfg.path)[.posixPermissions]
            as? NSNumber
        let dirPerms =
            try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions]
            as? NSNumber
        #expect(filePerms?.int16Value == 0o600, "written config must be 0600")
        #expect(dirPerms?.int16Value == 0o700, "new config directory must be 0700")
    }

    // MARK: - Restore (the core recovery guarantees)

    @Test(
        "restore: corrupt main + good snapshot → EXACT restored config, corrupt file NOT clobbered")
    func restoreKeepsCorruptFileAndRecoversExact() throws {
        let (cfg, _) = try Self.fixture()
        defer { Self.cleanup(((cfg as NSString).deletingLastPathComponent)) }

        try ConfigRecovery.snapshotGood(
            configDirectory: ((cfg as NSString).deletingLastPathComponent), logger: Self.logger)
        let corruptBytes = "***"
        try corruptBytes.data(using: .utf8)?.write(to: URL(fileURLWithPath: cfg))

        let restored = ConfigRecovery.restoreLastGood(forCorruptFileAt: cfg, logger: Self.logger)
        #expect(restored != nil, "usable snapshot must restore")
        #expect(restored == Self.exactConfig(), "restored config must be the EXACT snapped fixture")
        #expect(restored?.agent.approvalPolicy == "never")

        // Corrupt user file untouched. User can inspect/diff it.
        let onDisk = try Data(contentsOf: URL(fileURLWithPath: cfg))
        // `corruptBytes` is a source literal. UTF-8 representation is guaranteed by
        // language semantics, so build the expected bytes directly (no optional guard,
        // no dead `#expect(false)` sentinel branch).
        let corruptData = Data(corruptBytes.utf8)
        #expect(onDisk == corruptData, "corrupt user file must NOT be overwritten")
    }

    @Test("restore: no snapshot → nil (fresh install path, caller generates defaults)")
    func restoreNoSnapshotNil() throws {
        let (cfg, dir) = try Self.fixture()
        defer { Self.cleanup(dir) }
        try Data("!!!not yaml!!!".utf8).write(to: URL(fileURLWithPath: cfg))

        #expect(ConfigRecovery.restoreLastGood(forCorruptFileAt: cfg, logger: Self.logger) == nil)
    }

    @Test("restore: snapshot itself corrupt → nil (never restores an invalid good copy)")
    func restoreCorruptSnapshotNil() throws {
        let (cfg, good) = try Self.fixture()
        defer { Self.cleanup(((cfg as NSString).deletingLastPathComponent)) }

        try ConfigRecovery.snapshotGood(
            configDirectory: ((cfg as NSString).deletingLastPathComponent), logger: Self.logger)
        // Corrupt the snapshot itself.
        try Data(":::::".utf8).write(to: URL(fileURLWithPath: good))
        try Data("###".utf8).write(to: URL(fileURLWithPath: cfg))

        #expect(ConfigRecovery.restoreLastGood(forCorruptFileAt: cfg, logger: Self.logger) == nil)
    }

    // MARK: - verifyAndSnapshot (save path)

    @Test("verifyAndSnapshot: verified write refreshes good with the NEW exact value")
    func verifiedWriteRefreshesGood() throws {
        let (cfg, good) = try Self.fixture()
        defer { Self.cleanup(((cfg as NSString).deletingLastPathComponent)) }

        // First good = fixture.
        try ConfigRecovery.snapshotGood(
            configDirectory: ((cfg as NSString).deletingLastPathComponent), logger: Self.logger)

        // Save a NEW config to the main path, then verify+snapshot.
        var updated = Self.exactConfig()
        updated.backend.maxConcurrentSessions = 19
        try Self.writeConfig(updated, to: cfg)

        let ok = ConfigRecovery.verifyAndSnapshot(
            configDirectory: ((cfg as NSString).deletingLastPathComponent), logger: Self.logger)
        #expect(ok == true)
        let redecoded = try ConfigRecovery.decode(at: good)
        #expect(
            redecoded.backend.maxConcurrentSessions == 19,
            "good must reflect the new verified value, got \(redecoded.backend.maxConcurrentSessions)"
        )
    }

    @Test(
        "verifyAndSnapshot: corrupt write returns false AND does NOT clobber the known-good value")
    func unverifiedWriteKeepsStaleGood() throws {
        let (cfg, good) = try Self.fixture()
        defer { Self.cleanup(((cfg as NSString).deletingLastPathComponent)) }

        try ConfigRecovery.snapshotGood(
            configDirectory: ((cfg as NSString).deletingLastPathComponent),
            logger: Self.logger)  // good = fixture (sessions 18)

        // Simulate a failed save: main file is now corrupt.
        try Data("broken:".utf8).write(to: URL(fileURLWithPath: cfg))
        let ok = ConfigRecovery.verifyAndSnapshot(
            configDirectory: ((cfg as NSString).deletingLastPathComponent), logger: Self.logger)
        #expect(ok == false, "round-trip verification of a corrupt file must fail")

        let goodNow = try ConfigRecovery.decode(at: good)
        #expect(
            goodNow.backend.maxConcurrentSessions == 18,
            "good snapshot must keep the last KNOWN-GOOD value (18), got \(goodNow.backend.maxConcurrentSessions)"
        )
        // And it must still be recoverable from the corrupt main file.
        #expect(
            ConfigRecovery.restoreLastGood(forCorruptFileAt: cfg, logger: Self.logger)
                == Self.exactConfig())
    }
}

// MARK: - ConfigSystem failure-order (create path). Integration-level, exact

@Suite("ConfigSystem — corrupt config never clobbers the user file")
struct ConfigSystemCorruptionTests {
    // ConfigSystem's paths are process-global (`~/.ocoreai`), so this suite
    // verifies the GUARANTEE at the ConfigRecovery boundary that `create()` relies
    // on: [corrupt main] + [good snapshot] → `restoreLastGood` returns the exact
    // original and leaves the corrupt file intact; without a snapshot → nil.
    private static let logger = Logger(label: "test.config-system")

    @Test(
        "no-snapshot corrupt main → nil (create() would then saveDefault WITHOUT touching the corrupt file first)"
    )
    func freshInstallCorruptGoesToDefaults() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cfgsys_\(UUID().uuidString.prefix(8))").path
        let cfg = dir + "/config.yaml"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let corrupt = "nope: [corrupt"
        try corrupt.data(using: .utf8)?.write(to: URL(fileURLWithPath: cfg))
        #expect(ConfigRecovery.restoreLastGood(forCorruptFileAt: cfg, logger: Self.logger) == nil)
    }
}
