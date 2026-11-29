// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
//
// GuidedHistoryPairingTests. Gates the two seats that flattened tool-call history to
// `(role, content)` after the 11-16 std-lane fix: the guided lane's prompt pair, and the
// count seam's template dict.
//
// Why a gate here: a legal tool-loop turn reached the grammar-constrained prompt without
// the assistant's calls and without the tool result's id/name, and the entry count read the
// same loss. Measured 11-29 on gemma-4-e2b-it: 2 781 prompt tokens at the engine, 892 at
// both flattened feeds, and the constrained answer was about a result it had never seen.
// These tests assert each field the pair and the dict must carry, the shapes they land on,
// and the seats that build them. The live legs (parity arms and a planted value) are
// probe 57 §7, this host's checkpoint tier.

import Foundation
import Testing

// Selective: a plain `import MLXLMCommon` would shadow the DTO's `Message` and `ToolCall`
// below with upstream's own top-level types of the same name.
import enum MLXLMCommon.Chat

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

private func dtoCall(_ id: String, _ name: String, _ arguments: String) -> ToolCall {
    ToolCall(id: id, function: ToolCallFunction(name: name, arguments: arguments))
}

@Suite("guided lane history — the pair carries, the rebuild preserves, the seats are wired")
struct GuidedHistoryPairingTests {

    /// The defect's exact shape in DTO form: an assistant run with one call and a result
    /// that answers it with no caller-supplied name. Every tool field must arrive in the
    /// pair; a silent drop here is what billed 892 for a 2 781-token prompt.
    @Test("the pair carries calls, the result id, and the correlated name")
    func pairCarriesToolFields() {
        let pairs = guidedGenPairs(
            from: [
                Message(role: "user", content: "read config.yaml"),
                Message(
                    role: "assistant", content: nil,
                    toolCalls: [dtoCall("call_1", "read_file", #"{"path":"config.yaml"}"#)]),
                Message(role: "tool", content: .text("port: 57432"), toolCallID: "call_1"),
            ],
            toolNamesByID: ["call_1": "read_file"])

        #expect(pairs.count == 3)
        #expect(pairs[0].role == "user" && pairs[0].content == "read config.yaml")
        #expect(pairs[0].toolCalls == nil && pairs[0].toolResultID == nil)

        let assistant = pairs[1]
        #expect(assistant.role == "assistant")
        #expect(
            assistant.content == "",
            "a tool-call turn with null content stays empty, not defaulted text")
        #expect(assistant.toolCalls?.count == 1, "the call must ride in the pair")
        #expect(assistant.toolCalls?.first?.id == "call_1")
        #expect(assistant.toolCalls?.first?.function.name == "read_file")
        // Argument payload, asserted as bytes: the pair must not trade the schema for nothing.
        let args = assistant.toolCalls?.first?.function.arguments
        let encoded = args.flatMap {
            String(data: (try? JSONEncoder().encode($0)) ?? Data(), encoding: .utf8)
        }
        #expect(encoded == "{\"path\":\"config.yaml\"}", "got \(encoded ?? "nil")")

        let result = pairs[2]
        #expect(result.role == "tool")
        #expect(result.content == "port: 57432")
        #expect(result.toolResultID == "call_1")
        #expect(
            result.toolResultName == "read_file",
            "no caller name means the correlation rung names the result")
    }

    /// A caller-supplied name wins over the correlation rung — the same ladder the
    /// ChatSession feed reads (`ToolResultNameTests` gates the other half of that ladder).
    @Test("the caller's own tool name wins")
    func callerNameWins() {
        let pairs = guidedGenPairs(
            from: [
                Message(
                    role: "tool", content: .text("ok"), name: "caller_label",
                    toolCallID: "c1")
            ],
            toolNamesByID: ["c1": "registry_name"])
        #expect(pairs[0].toolResultName == "caller_label")
        #expect(pairs[0].toolResultID == "c1")
    }

    /// A result with no id is the boundary's problem, not the pair's: it must still ride as
    /// plain text (exactly what the ChatSession feed builds for it), never as invented metadata.
    @Test("a result without an id pairs as plain text")
    func uncorrelatedResultStaysPlain() {
        let pairs = guidedGenPairs(from: [Message(role: "tool", content: "ok")], toolNamesByID: [:])
        #expect(pairs[0].toolResultID == nil && pairs[0].toolResultName == nil)
        let messages = guidedChatMessages(from: pairs, instructions: nil)
        #expect(messages.count == 1)
        #expect(messages[0].tool == nil, "no metadata means no Tool, same as the ChatSession feed")
    }

    /// Parts content flattens like the ChatSession feed: text parts joined by one space.
    @Test("parts content flattens to the same bytes the other feed renders")
    func partsFlatten() {
        let msg = Message(
            role: "user",
            content: .parts([
                ContentPart(type: "text", text: "alpha", imageUrl: nil),
                ContentPart(type: "text", text: "beta", imageUrl: nil),
            ]))
        let pairs = guidedGenPairs(from: [msg], toolNamesByID: [:])
        #expect(pairs[0].content == "alpha beta")
    }

    /// The rebuild lands each pair on the factory the ChatSession feed uses: a call turn
    /// carries `Tool` metadata, a tool role without metadata stays plain, and an unknown
    /// wire role lands on `.user` — the old `Role(rawValue:) ?? .system` promoted
    /// `developer`-shaped roles to system text, which this lane alone did.
    @Test("the rebuild picks the same factories as the ChatSession feed")
    func rebuildShapes() throws {
        let pairs = [
            GuidedGenPair(
                role: "user", content: "q", toolCalls: nil, toolResultID: nil, toolResultName: nil),
            GuidedGenPair(
                role: "assistant", content: "",
                toolCalls: [mLXToolCall(from: dtoCall("c1", "f", "{}"))],
                toolResultID: nil, toolResultName: nil),
            GuidedGenPair(
                role: "tool", content: "r", toolCalls: nil, toolResultID: "c1", toolResultName: "f"),
            GuidedGenPair(
                role: "developer", content: "x", toolCalls: nil, toolResultID: nil,
                toolResultName: nil),
        ]
        let messages = guidedChatMessages(from: pairs, instructions: nil)
        #expect(messages.count == 4)
        #expect(messages[0].role == .user && messages[0].tool == nil)
        #expect(messages[1].role == .assistant && messages[1].tool != nil)
        #expect(messages[2].role == .tool && messages[2].tool != nil)
        #expect(
            messages[3].role == .user,
            "an unknown role must not be promoted to system text")
    }

    /// The trailing empty assistant turn is stripped so the template leaves the turn open —
    /// but an assistant run left open AT THE END with calls is a legal shape completion
    /// answers, and the old rule would delete it now that calls survive the pair.
    @Test("the open-run tail survives the empty-assistant strip")
    func openRunTailSurvives() {
        let plainTail = [
            GuidedGenPair(
                role: "user", content: "q", toolCalls: nil, toolResultID: nil, toolResultName: nil),
            GuidedGenPair(
                role: "assistant", content: "", toolCalls: nil, toolResultID: nil,
                toolResultName: nil),
        ]
        #expect(guidedChatMessages(from: plainTail, instructions: nil).count == 1)

        let openRun = [
            GuidedGenPair(
                role: "user", content: "q", toolCalls: nil, toolResultID: nil, toolResultName: nil),
            GuidedGenPair(
                role: "assistant", content: "",
                toolCalls: [mLXToolCall(from: dtoCall("c1", "f", "{}"))],
                toolResultID: nil, toolResultName: nil),
        ]
        let kept = guidedChatMessages(from: openRun, instructions: nil)
        #expect(
            kept.count == 2, "an open tool-call run must not be stripped into an orphaned question")
        #expect(kept.last?.tool != nil)
    }

    /// The lane prepares its own prompt, so instructions ride in the pair rebuild. The
    /// pairs come from `nonSystemMessages` upstream, so a pair list can never open on a
    /// system turn — the never-double rule of `promptMessagesCarryingInstructions` is the
    /// host's, gated with the margin probe; the leg here is that this lane's rebuild
    /// reaches it at all: instructions first, history after, nothing dropped in between.
    @Test("instructions prepend in front of the rebuilt history")
    func instructionsPrepend() {
        let pairs = [
            GuidedGenPair(
                role: "user", content: "q", toolCalls: nil, toolResultID: nil, toolResultName: nil),
            GuidedGenPair(
                role: "assistant", content: "",
                toolCalls: [mLXToolCall(from: dtoCall("c1", "f", "{}"))],
                toolResultID: nil, toolResultName: nil),
        ]
        let withInstructions = guidedChatMessages(from: pairs, instructions: "SYS")
        #expect(withInstructions.count == 3)
        #expect(withInstructions[0].role == .system && withInstructions[0].content == "SYS")
        #expect(withInstructions[1].content == "q")
        #expect(
            withInstructions[2].tool != nil, "prepend must not flatten the tail it passes through")
    }

    /// Invariant 2's seat: a lane that prefills the tool block must BILL it. The handler
    /// keeps its entry estimate only while this lane's `.done` events say nothing, so every
    /// terminal `.done` must carry the prepared prompt's size (measured pre-fix: `.done`
    /// passed nil, and usage published 892 for a prompt that rendered 2 781). Five
    /// emissions exist — cancelled, stop-sequence, loop-normal, absorb, error — and the
    /// floor names that count so a silently dropped site goes red.
    @Test("every guided `.done` carries the prepared prompt count")
    func billingIsWired() throws {
        let guided = try codeOnly(source("Sources/ocoreai/Engine/EngineInferenceGuided.swift"))
        let carried = matchCount("promptTokenCount: preparedPromptTokens", in: guided)
        #expect(
            carried >= 5,
            "only \(carried) .done sites carry the prepared count; the lane emitted 5")
        #expect(guided.contains("let preparedPromptTokens = lmInput.text.tokens.size"))
    }

    /// The pair must be built from the DTOs at the caller's seat — the flattened
    /// `mlxMessages.map` is the exact shape that lost the metadata, and `Chat.Message.Tool`
    /// cannot be read back to repair it at the other end.
    @Test("the guided call site builds pairs from the DTOs, not the flattened map")
    func callSiteIsWired() throws {
        let host = try codeOnly(source("Sources/ocoreai/Engine/EngineInference.swift"))
        #expect(
            matchCount("messagePairs: guidedGenPairs\\(", in: host) >= 1,
            "the guided call seat no longer builds pairs from the wire DTOs")
        #expect(
            matchCount("messagePairs: mlxMessages\\.map", in: host) == 0,
            "the flattened pair map is back — history would lose tool metadata again")
    }

    // MARK: - The count seam (same class, fourth seat)

    /// The count seam's dict is the key the chat template reads. Measured 11-29: the count's
    /// `(role, content)`-only dict billed a 2 781-token tool exchange at 892, because the
    /// template could not correlate the calls to their result. The key set here mirrors the
    /// engine feed's `MessageGenerator.addToolMetadata` exactly — arguments as an object,
    /// `tool_call_id`/`name` on the result — asserted as raw values so a dropped key is red.
    @Test("the count-seam dict carries the pairing the template correlates on")
    func countDictCarriesToolFields() {
        let names = ["call_1": "read_file"]
        let assistant = countTemplateDict(
            Message(
                role: "assistant", content: nil,
                toolCalls: [dtoCall("call_1", "read_file", #"{"path":"a.txt"}"#)]),
            flattened: "", toolNamesByID: names)
        #expect(assistant["role"] as? String == "assistant")
        #expect(assistant["content"] as? String == "")
        let calls = assistant["tool_calls"] as? [[String: any Sendable]]
        #expect(
            calls?.count == 1, "the count dict must carry the call or the template drops the run")
        let fn = calls?.first?["function"] as? [String: any Sendable]
        #expect(fn?["name"] as? String == "read_file")
        #expect(
            (fn?["arguments"] as? [String: any Sendable])?["path"] as? String == "a.txt",
            "arguments ride as a parsed object, the feed's shape, not the raw string")

        let result = countTemplateDict(
            Message(role: "tool", content: .text("ok"), toolCallID: "call_1"),
            flattened: "ok", toolNamesByID: names)
        #expect(result["tool_call_id"] as? String == "call_1")
        #expect(result["name"] as? String == "read_file", "the correlation rung names the result")

        // A plain turn stays exactly role+content — no keys the template never reads.
        let plain = countTemplateDict(
            Message(role: "user", content: "hi"), flattened: "hi", toolNamesByID: [:])
        #expect(Set(plain.keys) == ["role", "content"])
    }

    /// `mLXToolCall` (engine) and `countTemplateDict` (count) now share one arguments parser.
    /// An args string that is not a JSON object must yield an empty object, never trap — a
    /// count that crashes on malformed bytes is worse than one that under-reads.
    @Test("shared arguments parser: object in, empty object on non-object, no trap")
    func sharedArgsParser() {
        let ok = sendableJSONArguments(from: #"{"n":3,"deep":{"k":[1,2]}}"#)
        // `n` lands as a Double, not an Int: JSONSerialization returns NSNumber and the
        // Double rung is checked first — this parser's exact pre-existing order, shared
        // verbatim with the engine feed so count and engine cannot disagree.
        #expect(ok["n"] as? Double == 3)
        #expect((ok["deep"] as? [String: any Sendable]) != nil)
        #expect(sendableJSONArguments(from: "not json").isEmpty)
        #expect(
            sendableJSONArguments(from: "[1,2]").isEmpty,
            "a top-level array is not an argument object")
    }

    /// The count path must route through the tool-aware dict builder, not reflatten to
    /// `(role, content)` — the exact regression that took the count from 2 781 back to 892.
    @Test("the count path builds tool-aware dicts, not the flattened pair")
    func countPathIsWired() throws {
        let pool = try codeOnly(source("Sources/ocoreai/Engine/EnginePool.swift"))
        #expect(
            matchCount("countTemplateDict\\(", in: pool) >= 1,
            "EnginePool.tokenize no longer builds tool-aware dicts")
        #expect(
            matchCount(#"\["role": msg\.role, "content": text\]"#, in: pool) == 0,
            "the count seam is back to the flattened `[role, content]` dict — tool history would under-count"
        )
    }
}
