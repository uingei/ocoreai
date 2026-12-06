// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// GlobalCrashHandlerTests.swift. The crash handler must not reinstall a POSIX
/// signal handler: one that calls Foundation (as the removed one did) is not
/// async-signal-safe and deadlocks on the very crash it exists for — convicted
/// 12-04, resolved 12-06 by aligning macOS with the iOS path (no signal
/// handlers; the OS reports signal crashes, richer than any hand-rolled log).
/// These pin both halves of that resolution: the deadlock-prone install stays
/// gone, and the surviving exception path stays. A scan that read nothing would
/// pass vacuously, so the source lookup fails loudly when the file is missing.
import Foundation
import Testing

@testable import ocoreai

/// Path lookup without fixed hops: a scan that read nothing reads like a passing one.
private func source(_ relative: String) throws -> String {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for _ in 0 ..< 8 {
        let candidate = dir.appendingPathComponent(relative)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return try String(contentsOf: candidate, encoding: .utf8)
        }
        let parent = dir.deletingLastPathComponent()
        if parent.path == dir.path { break }
        dir = parent
    }
    struct MissingSource: Error { let path: String }
    throw MissingSource(path: "\(dir.path)/\(relative)")
}

private func codeOnly(_ text: String) -> String {
    text.components(separatedBy: "\n")
        .filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("//") && !t.hasPrefix("*") && !t.hasPrefix("/*")
        }
        .joined(separator: "\n")
}

@Suite("GlobalCrashHandler — no async-unsafe POSIX signal handler")
struct GlobalCrashHandlerTests {

    private static let path = "Sources/ocoreai/Security/GlobalCrashHandler.swift"

    @Test("no signal() / sigaction() install — the deadlock-prone path stays removed")
    func noPosixSignalHandler() throws {
        let code = codeOnly(try source(Self.path))
        // The regression is a re-added handler; the C APIs it calls are the
        // precise thing to pin. The header's prose ("signal crashes", "POSIX
        // signal handler", "async-signal-safe") carries no `(`, so it does not
        // trip this — only a real call site does.
        #expect(
            !code.contains("signal("), "a POSIX signal() install reappeared in GlobalCrashHandler")
        #expect(
            !code.contains("sigaction("), "a sigaction() install reappeared in GlobalCrashHandler")
    }

    @Test("the exception path is intact — NSUncaughtExceptionHandler is still the crash surface")
    func exceptionHandlerIntact() throws {
        let code = codeOnly(try source(Self.path))
        #expect(
            code.contains("NSSetUncaughtExceptionHandler"),
            "the exception handler is the surviving crash surface; removing it too would leave none"
        )
    }
}
