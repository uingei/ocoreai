// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// GlobalCrashHandler. Uncaught-exception handler + crash log persistence.
///
/// Purpose: when an ObjC exception escapes, write a structured log to
/// `~/Library/Application Support/ocoreai/logs/` before exit.
///
/// Why there is NO POSIX signal handler (this file used to install one): a
/// signal handler runs on the crash thread at an arbitrary point — including
/// inside malloc with its lock held — so it may only call async-signal-safe
/// functions. The handler it replaced called Foundation throughout (date
/// formatting, `Thread.callStackSymbols`, an atomic file write), none of it
/// async-signal-safe: a SIGSEGV landing inside malloc made it allocate on the
/// held lock and hang — no log, no OS report — and SIGSEGV→`abort()`→SIGABRT
/// ran it twice. Thread safety is not signal safety. The OS already reports
/// signal crashes (richer, in DiagnosticReports); this covers the exception
/// path, which runs in a normal context where Foundation is safe. This matches
/// the iOS path, which never installed signal handlers.

import Foundation

#if os(macOS)
import AppKit

// MARK: - Public entry

/// Call once at app startup.
public func registerGlobalCrashHandlers() {
    _ = CrashHandler.register()
    NSLog("[ocoreai] Global crash handlers registered")
}

// MARK: - Crash Handler
private final class CrashHandler: @unchecked Sendable {
    /// `@unchecked Sendable` is safe: all static state is immutable after registration,
    /// registration happens once on startup (single-threaded), and handlers are fire-and-forget.

    // MARK: - Register

    @discardableResult
    static func register() -> Bool {
        installUncaughtExceptionHandler()
        return true
    }

    // MARK: - NSUncaughtExceptionHandler

    private static func installUncaughtExceptionHandler() {
        NSSetUncaughtExceptionHandler(exceptionHandler)
    }

    private static let exceptionHandler: @convention(c) (NSException?) -> Void = { exception in
        writeCrash(kind: "uncaught_exception", info: exceptionInfo(exception))
        if let old = NSGetUncaughtExceptionHandler() {
            // Fallback: create a dummy exception so the OS reporter has something to print
            old(
                exception
                    ?? NSException(
                        name: NSExceptionName("CrashException"),
                        reason: "Unknown crash", userInfo: nil))
        }
        exit(1)  // already crashing — no need to go through
    }

    private static func exceptionInfo(_ e: NSException?) -> String {
        var lines: [String] = []
        if let name = e?.name {
            lines.append("Name: \(name.rawValue)")
        }
        if let reason = e?.reason {
            lines.append("Reason: \(reason)")
        }
        if let userInfo = e?.userInfo, !userInfo.isEmpty {
            lines.append("UserInfo: \(userInfo)")
        }
        if let callStack = e?.callStackReturnAddresses {
            lines.append("CallStack: \(callStack.map { String(format: "0x%lx", $0) })")
        }
        return lines.joined(separator: "; ")
    }

    // MARK: - Crash log persistence

    /// Writes `~/Library/Application Support/ocoreai/logs/crash-<timestamp>.log`.
    /// Called only from the uncaught-exception handler, which runs in a normal
    /// context — Foundation is safe there (it is NOT safe in a signal handler;
    /// see the file header for why there is none).
    private static func writeCrash(kind: String, info: String) {
        guard
            let basePath = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first
        else { return }

        let logsDir = basePath.appendingPathComponent("ocoreai/logs", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        } catch {
            return  // best-effort only
        }

        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: Date())
        let filename = "crash-\(timestamp)-\(ProcessInfo.processInfo.processIdentifier).log"
        let fileURL = logsDir.appendingPathComponent(filename)

        var lines: [String] = []
        lines.append("=== ocoreai Crash Log ===")
        lines.append("Kind: \(kind)")
        lines.append("Date: \(formatter.string(from: Date()))")
        lines.append("PID: \(ProcessInfo.processInfo.processIdentifier)")
        lines.append("OS: macos-\(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("Info: \(info)")
        lines.append("")

        // Capture system memory info
        var memSize: Int64 = 0
        var size = MemoryLayout<Int64>.stride
        sysctlbyname("hw.memsize", &memSize, &size, nil, 0)
        lines.append("PhysicalMemory: \(memSize / 1024 / 1024) MB")

        // Thread dump from Foundation
        let threadDump = Thread.callStackSymbols
        if !threadDump.isEmpty {
            lines.append("=== Thread Dump ===")
            lines.append(contentsOf: threadDump)
        }

        let content = lines.joined(separator: "\n")

        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            fputs("\(content)\n", stderr)
        } catch {
            // silent. We're already crashing
        }
    }
}

#endif

#if os(iOS)

public func registerGlobalCrashHandlers() {
    // iOS: no POSIX signal handlers (system handles it)
    let cHandler: @convention(c) (NSException?) -> Void = { exception in
        guard let e = exception else { return }
        let log = "Exception: \(e.name.rawValue), Reason: \(e.reason ?? "unknown")"
        fputs("\(log)\n", stderr)
    }
    NSSetUncaughtExceptionHandler(cHandler)
}

#endif
