// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// AudioIOTranscriptTests.swift. The transcript a live-mic session ends with
/// (`AudioIO.finalTranscript`): exact values for the four fact combinations.
/// Pure — no microphone, no Speech framework, no host premise; the choice the
/// view and the agent receive is pinned here, not inferred from a recording.
import Testing

@testable import ocoreai

@Suite("AudioIO — final transcript selection (pure)")
struct AudioIOTranscriptTests {

    @Test("final text wins when the recognizer delivered one")
    func finalWins() {
        #expect(
            AudioIO.finalTranscript(recognized: "hello world", partial: "hello") == "hello world")
    }

    @Test("a session that ends before isFinal keeps its best partial")
    func partialRescues() {
        #expect(AudioIO.finalTranscript(recognized: "", partial: "hello worl") == "hello worl")
    }

    @Test("neither arrived → nil, not an empty transcript")
    func neitherIsNil() {
        #expect(AudioIO.finalTranscript(recognized: "", partial: "") == nil)
    }

    @Test("the chosen transcript is returned verbatim, never trimmed or merged")
    func verbatim() {
        #expect(
            AudioIO.finalTranscript(recognized: "  READY.  ", partial: "READY") == "  READY.  ")
    }
}
