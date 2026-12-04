// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// The three file-write tools route their blocking bodies through `offPool`
/// (12-04 full-repo review F6): the `.py` verdict spawns py_compile and polls with
/// `Thread.sleep` up to `PostWriteSyntax.timeoutSeconds`, and house discipline
/// (ClockTools' header; `ExecTools.run`'s wrapping of `runSync`) puts blocking
/// synchronous work behind a background dispatch so the caller's executor — actor
/// mailbox or cooperative-pool thread — is never held. Red sample: unwrap one
/// handler and the call count goes red.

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

/// Prose must not satisfy a wiring scan: comment lines are stripped before counting.
private func codeOnly(_ text: String) -> String {
    text.components(separatedBy: "\n")
        .filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("//") && !t.hasPrefix("*") && !t.hasPrefix("/*")
        }
        .joined(separator: "\n")
}

struct FileToolOffPoolWiringTests {
    @Test("write_file / edit_file / edit_lines each ride the background boundary exactly once")
    func handlersRideOffPool() throws {
        let text = codeOnly(try source("Sources/ocoreai/Tools/BuiltInTools.swift"))
        // Three call sites (the helper's definition does not match "offPool {").
        #expect(text.components(separatedBy: "offPool {").count - 1 == 3)
        // Each FileTools entry point is reached from inside its wrapper only.
        #expect(text.components(separatedBy: "try FileTools.write(").count - 1 == 1)
        #expect(text.components(separatedBy: "try FileTools.editFile(").count - 1 == 1)
        #expect(text.components(separatedBy: "try FileTools.editLines(").count - 1 == 1)
    }
}
