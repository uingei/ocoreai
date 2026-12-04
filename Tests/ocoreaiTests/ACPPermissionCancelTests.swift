// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// `session/cancel` must resolve the permission requests it parks (12-04 full-repo
/// review F3 — codex #58350's ownership link, on the ACP side): a continuation
/// parked on `session/request_permission` is cancel-blind, so cancelling the turn
/// task alone leaves a stopped turn parked until the editor answers that request or
/// the connection drops. Driving a live parked-permission cancel needs a real
/// editor (probe 62's territory); this scan pins the wiring at each of the seats.
/// Red sample: delete the resolution loop in `handleCancel` and the filter pin
/// goes red.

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

struct ACPPermissionCancelTests {
    @Test(
        "the session→request mapping is registered, resolved on cancel, and cleared at every exit")
    func cancelResolutionWired() throws {
        let text = codeOnly(try source("Sources/ocoreai/ACP/ACPAgent.swift"))
        // Registration at ask time (askClientAbout).
        #expect(text.contains("permissionSessionOf[requestID] = sessionId"))
        // handleCancel resolves this session's parked requests.
        #expect(text.contains("permissionSessionOf.filter({ $0.value == sessionId }).keys"))
        // Both answer seats drop the mapping: the response line (receiveResponse)
        // and the cancel loop (handleCancel).
        #expect(
            text.components(separatedBy: "permissionSessionOf.removeValue(forKey: requestID)").count
                - 1 == 2)
        // EOF clears both maps (clientGone).
        #expect(text.contains("permissionSessionOf.removeAll()"))
    }
}
