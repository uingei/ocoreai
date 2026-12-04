// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// OOMGuard. Quantization downgrade chain for GPU memory protection.
///
/// On Apple Silicon UMA, CPU and GPU share the same physical memory. There is
/// no separate "GPU memory" to fall back to. Switching inference to CPU does NOT
/// free memory; it only makes it slower. Therefore the downgrade chain is:
/// UMA-correct downgrade chain: 8bit → 4bit → hard refuse.
///
/// Each level is logged and emitted as an event for monitoring.
import Foundation
import Logging

/// Quantization levels in the downgrade chain.
///
/// UMA-correct direction: 8bit (high precision, more memory) → 4bit
/// (low precision, less memory) → hard refuse. Each step releases
/// approximate weight memory (vocab_size × 4 bytes for the transition
/// from fp16→nf4).
public enum QuantizationLevel: String, Sendable, Codable {
    case bits8
    /// 8-bit quantization (higher precision, more memory)
    case bits4
    /// 4-bit quantization (lower precision, less memory)
    case refuse/// Hard refuse — all requests rejected
}

/// OOMGuard event for monitoring
public struct OOMEvent: Sendable, Codable {
    public let timestamp: Date
    public let triggerLevel: MemoryLevel
    public let fromLevel: QuantizationLevel
    public let toLevel: QuantizationLevel
    public let memoryUsedGB: Double
    public let memoryBudgetGB: Double

    public init(
        timestamp: Date,
        triggerLevel: MemoryLevel,
        fromLevel: QuantizationLevel,
        toLevel: QuantizationLevel,
        memoryUsedGB: Double,
        memoryBudgetGB: Double,
    ) {
        self.timestamp = timestamp
        self.triggerLevel = triggerLevel
        self.fromLevel = fromLevel
        self.toLevel = toLevel
        self.memoryUsedGB = memoryUsedGB
        self.memoryBudgetGB = memoryBudgetGB
    }
}

/// OOMGuard manager. Responds to memory pressure by downgrading quantization.
actor OOMGuard {
    private var currentLevel: QuantizationLevel = .bits8
    private let logger: Logger
    private var eventHistory: [OOMEvent] = []
    private let maxHistoryDepth = 50

    /// Budget tracking. Updated by MemoryTracker via ``updateUsage(_:budget:)``.
    private var budgetBytes: UInt64 = 0
    private var budgetBytesUsed: UInt64 = 0

    /// Minimum quantization level before hard refuse.
    var minLevel: QuantizationLevel = .refuse

    /// Maximum allowed requests at current level.
    var maxRequests: [QuantizationLevel: Int] = [
        .bits4: 16,
        .bits8: 8,
        .refuse: 0,
    ]

    /// Initialize OOMGuard.
    init(log: Logger = Logger(label: "ocoreai.scheduler.oomguard")) {
        logger = log
    }

    // MARK: - Budget Sync (called by MemoryTracker)

    /// Update budget and usage from the memory tracker.
    func updateUsage(_ used: UInt64, budget: UInt64) {
        budgetBytesUsed = used
        budgetBytes = budget
    }

    // MARK: - State

    /// Get current quantization level.
    func currentQuantization() -> QuantizationLevel {
        currentLevel
    }

    /// Budget snapshot for user-facing error messages. How much is used and
    /// what the budget is, so an OOM refusal can say "currently X of Y"
    /// instead of a bare "refused" (vllm-metal #756 error-quality bar:
    /// current state + concrete next step).
    func budgetSnapshot() -> (usedGB: Double, budgetGB: Double) {
        (
            usedGB: Double(budgetBytesUsed) / 1_073_741_824.0,
            budgetGB: Double(budgetBytes) / 1_073_741_824.0
        )
    }

    /// Get recent downgrade events.
    /// - Parameter count: Number of events to return (default: 10).
    func recentEvents(count: Int = 10) -> [OOMEvent] {
        Array(eventHistory.suffix(count))
    }

    // MARK: - Downgrade Chain

    /// Called when memory tracker signals a new level.
    /// - Parameter level: Current memory level from tracker.
    ///
    /// UMA-correct downgrade: 8bit → 4bit → refuse.
    /// CPU fallback removed. On UMA it doesn't free memory, only adds latency.
    ///
    /// Recovery is part of the chain, not an afterthought. Measured 12-04 read: the pre-fix
    /// `.normal` branch rescued only `.bits4`, so one sustained ≥80%-of-budget episode (tracker
    /// `.oom`, `MemoryTracker.checkAllocationLevel`) latched `.refuse` forever — the tracker
    /// keeps firing as bytes free back (`App.swift` wires the callback once), `submit` keeps
    /// throwing `.oomRefused` (SchedulerActor), and nothing in production calls `setLevel`.
    /// A server that permanently refuses after a pressure spike is a liveness defect wearing
    /// a memory-protection coat.
    func respond(to level: MemoryLevel) {
        let fromLevel = currentLevel
        switch level {
        case .normal:
            // Full recovery rung: from 4-bit, or out of refuse once pressure is fully past.
            if currentLevel == .bits4 || currentLevel == .refuse {
                currentLevel = .bits8
                emitEvent(from: fromLevel, to: .bits8, trigger: level)
            }
        case .warning:
            // Downgrade to 4-bit (releases ~vocab_size × 4 bytes of weight memory); from
            // refuse this lifts the refusal while keeping the degraded posture — one rung
            // up per trigger, mirroring the downgrade ladder rung-for-rung.
            if currentLevel == .bits8 || currentLevel == .refuse {
                currentLevel = .bits4
                emitEvent(from: fromLevel, to: .bits4, trigger: level)
            }
        case .critical:
            // Force to 4-bit if still at 8-bit, or lift refuse to the degraded rung.
            if currentLevel == .bits8 || currentLevel == .refuse {
                currentLevel = .bits4
                emitEvent(from: fromLevel, to: .bits4, trigger: level)
            }
        case .oom:
            // Start refusing new requests
            currentLevel = .refuse
            emitEvent(from: fromLevel, to: .refuse, trigger: level)
        }
    }

    /// Check if a new request should be accepted.
    /// - Returns: true if the request can be queued.
    func shouldAcceptRequest() -> Bool {
        currentLevel != .refuse
    }

    // MARK: - Manual Override

    /// Manually set quantization level (for admin overrides).
    /// - Parameter level: Desired quantization level.
    func setLevel(_ level: QuantizationLevel) {
        let fromLevel = currentLevel
        currentLevel = level
        emitEvent(from: fromLevel, to: level, trigger: .normal)
        logger.info("OOMGuard override: \(fromLevel.rawValue) → \(level.rawValue)")
    }

    // MARK: - Internal

    private func emitEvent(from: QuantizationLevel, to: QuantizationLevel, trigger: MemoryLevel) {
        let event = OOMEvent(
            timestamp: Date(),
            triggerLevel: trigger,
            fromLevel: from,
            toLevel: to,
            memoryUsedGB: Double(budgetBytesUsed) / 1_073_741_824.0,
            memoryBudgetGB: Double(budgetBytes) / 1_073_741_824.0,
        )
        eventHistory.append(event)
        if eventHistory.count > maxHistoryDepth {
            eventHistory.removeFirst()
        }
        if to == .refuse {
            logger.critical("OOMGuard: HARD REFUSE — all requests rejected")
        } else {
            logger.info(
                "OOMGuard: \(from.rawValue) → \(to.rawValue) (trigger: \(trigger.rawValue))")
        }
    }
}
