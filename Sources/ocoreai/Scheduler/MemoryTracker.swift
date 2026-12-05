// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// MemoryTracker. GPU memory budget monitoring with OOM alerts.
///
/// On Apple Silicon UMA, GPU/CPU share physical RAM. There is no separate
/// "GPU memory" to query. Uses `host_page_size` + `host_info` / `vm_statistics`
/// for system-level memory pressure monitoring (authoritative on UMA).
///
/// Fallback: allocation accounting when Darwin API is unavailable.
import Foundation
import Logging

#if os(macOS) || os(iOS)
@preconcurrency import Darwin
#endif

/// OOM severity levels for the downgrade chain.
public enum MemoryLevel: String, Sendable, Codable {
    /// < 20% used
    case normal
    /// 20-50% used. Consider downgrading
    case warning
    /// 50-80% used. Force downgrade
    case critical
    /// > 80% used — start refusing new requests
    case oom
}

/// MemoryTracker monitors memory and triggers OOMGuard.
///
/// Uses Darwin host API for authoritative memory pressure on Apple Silicon UMA.
/// Falls back to allocation accounting when Darwin API is unavailable.
/// GPU telemetry: ``gpuActiveBytes`` tracks MLX GPU active memory independently
/// of our own allocation accounting. On UMA, CPU/GPU share RAM so both matter.
///
/// Reference: vm_statistics.6. Host_statistics64(HOST_VM_INFO64)
actor MemoryTracker {
    private let budgetBytes: UInt64

    /// Ocoreai's own KV cache reservations (allocation / deallocation accounting).
    /// Independent of system-wide memory. This tracks what **we** have allocated.
    private var reservedBytes: UInt64 = 0

    /// GPU active memory from MLX Memory.activeMemory, not included in reservedBytes.
    /// Updated via reportGPUActiveBytes(). On UMA this is real pressure on system RAM.
    private var gpuActiveBytes: UInt64 = 0

    private let logger: Logger

    /// Memory level history for hysteresis
    private var levelHistory: [MemoryLevel] = []
    private let hysteresisWindow = 3

    /// Current memory level
    private(set) var currentLevel: MemoryLevel = .normal

    /// Callback to notify OOMGuard of level changes.
    private var oomCallback: (@Sendable (MemoryLevel) async -> Void)?

    /// Delivery chain: one task per level transition, each linked to the previous
    /// transition's task, so delivery order == transition order. Independent
    /// `Task { }` per transition (the shape this replaced) carries no cross-
    /// transition ordering: actor re-entrancy at the await points let a later
    /// transition's callback reach OOMGuard first, and a latched `.refuse` with no
    /// further transition left to lift it is the one-way latch the 12-04 fix removed
    /// (CHANGELOG: OOMGuard refuse ladder), resurrected through a scheduling window.
    private var deliveryTask: Task<Void, Never>?

    /// Reference to OOMGuard for budget sync.
    private let oomGuard: OOMGuard?

    /// Optional override for the whole-machine usage reading. `nil` (production
    /// default) → ``pollSystemMemory()``. Tests inject a pinned value so the
    /// headroom path is hermetic (independent of the machine's real load).
    private let systemUsageOverride: (@Sendable () -> UInt64?)?

    // MARK: - System Memory Polling

    /// Read current memory usage from system statistics via ProcessInfo.
    ///
    /// `ProcessInfo.globalMemoryPressure` gives the system-level memory
    /// pressure state. This is the most direct way to know if the system
    /// is under memory pressure without raw kernel calls.
    ///
    /// For byte-level detail we also use `ProcessInfo.activeProcessorCount`
    /// combined with the known budget to estimate pressure.
    private func pollSystemMemory() -> UInt64? {
        #if os(macOS) || os(iOS)
        // Use sysctl hw.memsize to get total physical RAM, then combine with
        // host_page_size + vm_statistics for used memory.
        var pageSize: UInt64 = 4096
        var size1 = MemoryLayout<Int>.size
        sysctlbyname("vm.pagesize", &pageSize, &size1, nil, 0)

        // vm_statistics64: required by HOST_VM_INFO64 (host_statistics64 expects
        // the 64-bit layout, which also carries compressor_page_count). Using the
        // 32-bit vm_statistics here is a type-contract violation (UB) and silently
        // drops compressed-page accounting. Reference: omlx SystemStatsSampler.swift.
        var vmStat = vm_statistics64()
        var count: mach_msg_type_number_t = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        )

        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(
                    mach_host_self(),
                    HOST_VM_INFO64,
                    intPtr,
                    &count,
                )
            }
        }

        guard kr == KERN_SUCCESS else {
            logger.warning("MemoryTracker: host_statistics64 failed: \(kr)")
            return nil
        }

        // active + inactive + wire + compressor pages = true physical RAM in use
        // on Apple UMA. compressor_page_count accounts for 10–20% compressed pages
        // that the legacy vm_statistics layout cannot represent.
        let usedPages =
            UInt64(vmStat.active_count)
            + UInt64(vmStat.inactive_count)
            + UInt64(vmStat.wire_count)
            + UInt64(vmStat.compressor_page_count)
        return usedPages * pageSize
        #else
        return nil
        #endif
    }

    /// Snapshot current system memory usage (does NOT touch reservedBytes).
    ///
    /// Tries the injected override (tests) or Darwin kernel poll first.
    /// Returns system-wide used memory. Advisory for the level chain and
    /// logging. Falls back to `reservedBytes` when both are unavailable.
    func currentUsage() -> UInt64 {
        if let systemUsage = systemUsageOverride?() ?? pollSystemMemory() {
            checkSystemLevel(using: systemUsage)
            return systemUsage
        }
        // Fallback: report our own accounting when system poll is unavailable
        return reservedBytes
    }

    // MARK: - Registration

    /// Register an OOM callback.
    func setOOMCallback(_ callback: @escaping @Sendable (MemoryLevel) async -> Void) {
        oomCallback = callback
    }

    // MARK: - Tracking

    /// Report a memory allocation.
    /// - Parameter bytes: Number of bytes allocated.
    func allocation(_ bytes: UInt64) {
        reservedBytes += bytes
        checkAllocationLevel()
    }

    /// Report a memory deallocation.
    /// - Parameter bytes: Number of bytes freed.
    func deallocation(_ bytes: UInt64) {
        // Floor BEFORE the subtraction: `max(0, reservedBytes - bytes)` evaluates its
        // argument first, and an over-release trapped the process on UInt64 arithmetic
        // overflow (measured 12-04, crash report: this exact line, driven by
        // MemoryTrackerDeliveryOrderTests). Same species and same lesson as the
        // `max_tokens:-5` SIGTRAP the KVCacheBudget floor exists for (SchedulerActor's
        // comment, measured 10-17): a floor that cannot trap.
        reservedBytes = reservedBytes > bytes ? reservedBytes - bytes : 0
        checkAllocationLevel()
    }

    /// Report GPU active memory from MLX `Memory.activeMemory`.
    /// - Parameter bytes: MLX GPU actively used bytes.
    ///
    /// Updates ``gpuActiveBytes`` without touching ``reservedBytes``. Consumers:
    /// the HardwareRouter channel recommendation (via AdmissionGate.queryHeadroom)
    /// and engine-pool/inference telemetry. It is NOT part of the admission headroom
    /// math (budget − our reservations) nor of the level chain (``checkAllocationLevel``
    /// reads ``reservedBytes`` only); ``currentUsage()`` returns the whole-machine
    /// poll — or ``reservedBytes`` as fallback — and never sums this value in.
    func reportGPUActiveBytes(_ bytes: UInt64) {
        gpuActiveBytes = bytes
        checkAllocationLevel()
    }

    /// Get current GPU active memory (from last `reportGPUActiveBytes` call).
    func gpuActiveMemoryBytes() -> UInt64 {
        gpuActiveBytes
    }

    /// Snapshot of current memory level.
    func snapshot() -> MemoryLevel {
        currentLevel
    }

    /// Current usage percentage (0.0 - 1.0).
    func usageFraction() -> Double {
        guard budgetBytes > 0 else { return 1.0 }
        return Double(reservedBytes) / Double(budgetBytes)
    }

    /// Return the configured budget in bytes (for AdmissionGate headroom calc).
    func getBudget() -> UInt64 {
        budgetBytes
    }

    // MARK: - Initialization

    /// Initialize with a memory budget in bytes.
    /// - Parameters:
    ///   - budgetBytes: Maximum memory allocation in bytes.
    ///   - systemUsageOverride: Test-only injection for the whole-machine
    ///     usage reading (production passes `nil` → host_statistics64 poll).
    init(
        budgetBytes: UInt64,
        oomGuard: OOMGuard? = nil,
        systemUsageOverride: (@Sendable () -> UInt64?)? = nil,
        log: Logger = Logger(label: "ocoreai.scheduler.memory"),
    ) {
        self.budgetBytes = budgetBytes
        self.oomGuard = oomGuard
        self.systemUsageOverride = systemUsageOverride
        logger = log

        #if os(macOS) || os(iOS)
        let budgetGB = Double(budgetBytes) / 1_073_741_824
        log.info(
            "MemoryTracker: Darwin polling enabled (budget: \(String(format: "%.1f", budgetGB))GB)")
        #else
        log.warning("MemoryTracker: Darwin polling unavailable — using accounting-only mode")
        #endif
    }

    // MARK: - Internal

    /// Check and update memory level from our own allocation accounting.
    private func checkAllocationLevel() {
        guard budgetBytes > 0 else { return }
        let fraction = Double(reservedBytes) / Double(budgetBytes)
        let newLevel: MemoryLevel =
            if fraction < 0.2 {
                .normal
            } else if fraction < 0.5 {
                .warning
            } else if fraction < 0.8 {
                .critical
            } else {
                .oom
            }

        levelHistory.append(newLevel)
        if levelHistory.count > hysteresisWindow {
            levelHistory.removeFirst()
        }

        // Hysteresis: require consistent readings before changing level
        if levelHistory.count >= hysteresisWindow, newLevel != currentLevel {
            let allSame = levelHistory.allSatisfy { $0 == newLevel }
            if allSame {
                let pct = Int(fraction * 100)
                logger.warning(
                    "Memory level: \(currentLevel.rawValue) → \(newLevel.rawValue) (\(pct)%)")
                currentLevel = newLevel
                // Usage is captured at transition time, not read at delivery time;
                // the chain keeps delivery in transition order (see deliveryTask).
                let usage = reservedBytes
                let budget = budgetBytes
                let previous = deliveryTask
                deliveryTask = Task {
                    await previous?.value
                    if let oomg = oomGuard {
                        await oomg.updateUsage(usage, budget: budget)
                    }
                    if let callback = oomCallback {
                        await callback(newLevel)
                    }
                }
            }
        }
    }

    /// Check system-wide memory usage for advisory logging only.
    /// Does NOT modify currentLevel or levelHistory, that belongs exclusively
    /// to checkAllocationLevel, which tracks what we actually allocated.
    /// Mixing system-level readings (denominator: physical RAM) with
    /// allocation-level readings (denominator: our budget) would produce
    /// incorrect ratios since systemUsage >> budgetBytes.
    ///
    /// FIX: Previously this appended to levelHistory using systemUsage / budgetBytes,
    /// which is always >>1.0 → permanently stuck at .oom. Now purely advisory.
    private func checkSystemLevel(using systemUsage: UInt64) {
        // Advisory logging. System memory stats may be useful for debugging
        // but should not drive the degradation chain (that's what allocation
        // tracking is for).
        let usageGB = Double(systemUsage) / 1_073_741_824
        logger.info("System memory: \(String(format: "%.1f", usageGB))GB in use")
    }
}
