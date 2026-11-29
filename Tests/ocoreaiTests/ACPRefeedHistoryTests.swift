// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
// ACPRefeedHistoryTests. Gates the fifth seat of the `(role, content)` flattening class:
// `session/load`'s refeed, the only history a resumed ACP conversation ever shows the
// engine (the process is new; the pool holds nothing).
//
// Why a gate here: the replay streamed every stored tool call and its recorded result to
// the client, and the refeed then dropped both — measured 11-29 against a scripted-seeded
// store reopened on gemma-4-e2b-it: pre-fix the model answered `search_files … pattern:
// port` (a fabricated call, no planted marker), post-fix `read_file … 57432`. The live
// two-process leg (seed turn, reboot, load, ask) is the §8 arm of probe 62.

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

private func matchCount(_ pattern: String, in text: String) -> Int {
    guard
        let re = try? NSRegularExpression(
            pattern: pattern, options: [.anchorsMatchLines])
    else { return -1 }
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).count
}

private func storedRow(
    role: String, content: String, calls: [ToolCallRecord]? = nil
) -> MessageModel {
    MessageModel(
        id: 1, sessionId: 1, role: role, content: content,
        createdAt: Date(timeIntervalSince1970: 0), tokenCount: 1,
        toolCalls: calls, reasoning: nil, embedVector: nil)
}

private func record(
    _ id: String, _ name: String, _ args: [String: String], result: String? = nil
) -> ToolCallRecord {
    ToolCallRecord(
        callId: id, toolName: name, arguments: args,
        resultSummary: result, durationMs: nil)
}

@Suite("ACP refeed — a resumed conversation re-feeds the tool exchange it just replayed")
struct ACPRefeedHistoryTests {

    /// The defect's exact shape: an assistant row with text and one recorded call whose
    /// result was earned. The engine list must carry the call fields and the result entry;
    /// dropping them is what answered `search_files` for a stored `read_file`.
    @Test("calls and recorded results ride the refeed")
    func callsAndResultsRide() throws {
        let row = storedRow(
            role: "assistant", content: "Working on it.",
            calls: [
                record(
                    "call_p1", "read_file", ["path": "port-probe.txt", "marker": "57432"],
                    result: "port: 57432")
            ])
        let entries = acpAssistantRefeedEntries(from: row)
        #expect(entries.count == 2, "assistant call entry then its recorded result")
        let assistant = entries[0]
        #expect(assistant.role == "assistant" && assistant.textContent() == "Working on it.")
        #expect(assistant.toolCalls?.count == 1)
        #expect(assistant.toolCalls?.first?.id == "call_p1")
        #expect(assistant.toolCalls?.first?.function.name == "read_file")
        // Arguments are asserted parsed: the DTO carries them as a JSON string, and the
        // template keys off the object, so key order is nobody's promise — membership is.
        let argsData = assistant.toolCalls?.first?.function.arguments.data(using: .utf8)
        let args =
            argsData.flatMap { try? JSONSerialization.jsonObject(with: $0) }
            as? [String: String]
        #expect(args?["marker"] == "57432", "got \(args.debugDescription)")
        let result = entries[1]
        #expect(result.role == "tool")
        #expect(result.textContent() == "port: 57432")
        #expect(result.toolCallID == "call_p1")
        #expect(
            result.name == "read_file",
            "the result names its tool: the stored record is the caller, not the refeed's guess")
    }

    /// A tool-call turn with empty content is the common shape (the text lands in the
    /// calls). The old refeed appended nothing for it — the call vanished whole.
    @Test("a call-only assistant row survives")
    func callOnlySurvives() {
        let row = storedRow(
            role: "assistant", content: "",
            calls: [record("c1", "f", ["k": "v"], result: nil)])
        let entries = acpAssistantRefeedEntries(from: row)
        #expect(entries.count == 1, "no recorded result, so no invented result row")
        #expect(entries[0].role == "assistant" && entries[0].toolCalls?.count == 1)
    }

    /// An unrecorded result never returns as a fabricated one — the same rule the replay
    /// UI holds ("a recorded failure never replays as a completion", and its inverse).
    @Test("a call without a recorded result re-feeds open, never answered")
    func openCallStaysOpen() {
        let row = storedRow(
            role: "assistant", content: "working",
            calls: [record("c1", "f", [:], result: nil)])
        let entries = acpAssistantRefeedEntries(from: row)
        #expect(entries.count == 1)
        #expect(!entries.contains { $0.role == "tool" })
    }

    /// A plain text turn keeps exactly what it kept before — one entry, no invented keys.
    @Test("a plain assistant row refeeds as one text entry")
    func plainRow() {
        let entries = acpAssistantRefeedEntries(from: storedRow(role: "assistant", content: "hi"))
        #expect(entries.count == 1)
        #expect(entries[0].role == "assistant" && entries[0].toolCalls == nil)
        #expect(acpAssistantRefeedEntries(from: storedRow(role: "assistant", content: "")).isEmpty)
    }

    /// The stored argument map round-trips to a JSON object string; the empty map is `{}`.
    @Test("stored arguments round-trip to an object string")
    func argsRoundTrip() throws {
        let text = acpStoredArgsJSON(["path": "a.txt", "n": "3"])
        let data = try #require(text.data(using: .utf8))
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(obj == ["path": "a.txt", "n": "3"])
        #expect(acpStoredArgsJSON([:]) == "{}")
    }

    /// The seats: the turn consumes `Message`-typed refeed built through the entry mapper,
    /// and the flattened `Message(role:content:)` map that defined the defect is gone.
    @Test("the load and prompt seats are wired to the typed refeed")
    func seatsAreWired() throws {
        let agent = try codeOnly(source("Sources/ocoreai/ACP/ACPAgent.swift"))
        #expect(
            matchCount("refeed\\.append\\(contentsOf: acpAssistantRefeedEntries\\(", in: agent)
                >= 1,
            "session/load no longer builds the assistant refeed through the entry mapper")
        #expect(
            matchCount(
                #"refeed\.map \{ Message\(role: \$0\.role, content: \$0\.content\) \}"#, in: agent)
                == 0,
            "the flattened refeed map is back — a resumed session would answer without its tool history"
        )
        #expect(
            matchCount(#"\[TranscriptEntry\]"#, in: agent) == 0,
            "the ACP refeed is back on (role, content) pairs instead of the DTO the engine consumes"
        )
    }

    /// The stop word: `cancelled` may only come from the client's own stop, never from the
    /// request token — `EngineHandle` raises that one in `continuation.onTermination`, which
    /// fires on a normal completion too (measured 11-29: every completed real-lane turn
    /// answered `cancelled`; probe 62 §2 holds the live leg). The scans bind the shape: the
    /// verdict reads the dedicated stop token, the loop break reads it, and `session/cancel`
    /// raises it.
    @Test("the stop verdict reads the client's word, not the engine's stream-end flag")
    func stopHonestyIsWired() throws {
        let agent = try codeOnly(source("Sources/ocoreai/ACP/ACPAgent.swift"))
        #expect(
            matchCount("cancelled: cancellation\\.isCancelled", in: agent) == 0,
            "the prompt result is back to reading the engine-raised request flag as a client cancel"
        )
        #expect(
            matchCount("cancelled: clientStop\\.isCancelled", in: agent) >= 1,
            "the stop verdict no longer reads the per-turn client stop token")
        #expect(
            matchCount("Task\\.isCancelled \\|\\| clientStop\\.isCancelled", in: agent) >= 1,
            "the stream loop no longer breaks on the client's word")
        #expect(
            matchCount(#"turnClientStops\[sessionId\]\?\.cancel\(\)"#, in: agent) >= 1,
            "session/cancel no longer raises the client stop token — nothing would say cancelled")
    }
}
