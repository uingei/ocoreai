// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Root § Code Conventions: "A continuation wrapped around an SDK callback needs a
/// deadline." The three sites that lacked one (12-04 full-repo review F1/F7) are
/// pinned here: every `withCheckedContinuation` in these files rides a `ResumeOnce`
/// box and a sleeping deadline task, and every ceiling is an exact value. The scan
/// floors its own hit counts — a scan that stopped matching passes vacuously
/// otherwise. Red sample: delete one box or one deadline task and the per-file
/// counts go red. The live-behaviour leg (the callbacks actually stalling) needs a
/// real SDK failure and stays a probe-side observation, not a unit claim.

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

private func count(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

struct SDKContinuationDeadlineTests {
    @Test("SpeechTools: both cloud-STT continuations carry a deadline race")
    func speechToolsDeadlines() throws {
        let text = codeOnly(try source("Sources/ocoreai/Tools/SpeechTools.swift"))
        #expect(count("withCheckedContinuation", in: text) == 2)
        #expect(count("ResumeOnce()", in: text) == 2)
        // Each continuation: one callback fire + one deadline fire.
        #expect(count("box.fire", in: text) == 4)
        #expect(text.contains("Task.sleep"))
    }

    @Test("ScreenshotService and PersonalVoiceTTS: one deadline race each")
    func screenshotAndVoiceDeadlines() throws {
        let shot = codeOnly(try source("Sources/ocoreai/Multimodal/ScreenshotService.swift"))
        #expect(count("withCheckedContinuation", in: shot) == 1)
        #expect(count("ResumeOnce()", in: shot) == 1)
        #expect(shot.contains("captureTimeoutSeconds"))

        let voice = codeOnly(try source("Sources/ocoreai/Multimodal/PersonalVoiceTTS.swift"))
        #expect(count("withCheckedContinuation", in: voice) == 1)
        #expect(count("ResumeOnce()", in: voice) == 1)
        #expect(voice.contains("authorizationTimeoutSeconds"))
    }

    @Test("AudioIO and the composer paste bridges carry the same deadline race")
    func audioAndPasteBridges() throws {
        let audio = codeOnly(try source("Sources/ocoreai/Multimodal/AudioIO.swift"))
        #expect(count("withCheckedContinuation", in: audio) == 1)
        #expect(count("ResumeOnce()", in: audio) == 1)

        let paste =
            codeOnly(
                try source("Sources/ocoreai/UI/ViewModels/ChatState+ComposerIngest.swift"))
        #expect(count("withCheckedContinuation", in: paste) == 2)
        #expect(count("ResumeOnce()", in: paste) == 2)
    }

    @Test("the ceilings are the pinned values, and unknown duration falls back honestly")
    func ceilingValues() throws {
        #expect(PlatformSTTTranscriber.authorizationTimeoutSeconds == 120)
        #expect(AudioIO.authorizationTimeoutSeconds == 120)
        #expect(ChatState.pasteLoadTimeoutSeconds == 30)
        #expect(PlatformSTTTranscriber.recognitionFloorSeconds == 60)
        #expect(PlatformSTTTranscriber.recognitionPerSecondFactor == 2)
        #expect(PlatformSTTTranscriber.recognitionOverheadSeconds == 30)
        #expect(PlatformSTTTranscriber.recognitionCeilingSeconds == 900)
        #expect(PlatformSTTTranscriber.recognitionUnknownDurationSeconds == 300)
        #expect(ScreenshotService.captureTimeoutSeconds == 10)
        #expect(PersonalVoiceTTS.authorizationTimeoutSeconds == 120)
        // A URL whose duration cannot be read falls to the stated fallback, not to 0
        // (a zero deadline would fire before the callback could ever land).
        let missing = URL(fileURLWithPath: "/nonexistent/ocoreai-deadline-probe.m4a")
        #expect(PlatformSTTTranscriber.recognitionBudget(for: missing) == 300)
    }
}
