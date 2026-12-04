// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
import Foundation

/// One-shot resume gate for continuations that wrap SDK callbacks.
///
/// Root § Code Conventions: a continuation wrapped around an SDK callback needs
/// a deadline. The callback and the deadline race, so the gate is exactly-once:
/// a double resume is a crash, a missed resume parks the caller forever. Same
/// shape as the three sites this consolidates: `OpenBox.resumeOnce`
/// (AppLifecycleTools, 30 s launch), `FrameCaptureDelegate.fire` (CaptureService,
/// 8 s frame), `ProbeLanding` (HearingEngineProbe, 20 s probe).
final class ResumeOnce: @unchecked Sendable {
    // Justification: the only mutable state is `fired`, and every access is
    // under `lock`; `body()` runs inside the lock and only resumes a
    // continuation, which schedules rather than re-enters the box.
    private let lock = NSLock()
    private var fired = false

    /// Runs `body` on the first call only; returns whether this caller won.
    @discardableResult
    func fire(_ body: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !fired else { return false }
        fired = true
        body()
        return true
    }
}
