// VanillaStreamingDeltaTests.swift. The streamed deltas of the vanilla strategy must
// concatenate to the decoded text — upstream coreai-models #568 found they did not: a token
// that merges into the previous grapheme (combining mark, ZWJ emoji, the \n of a \r\n pair)
// leaves the Character count unchanged, and a Character-wise diff re-emits the whole text.
// Our constrained/pipelined forks carried the scalar fix; the vanilla fork lagged until the
// port of e0be0c0. Byte-per-token mock vocabulary, so every Unicode scalar arrives alone.
import Foundation
import Testing
import Tokenizers

@testable import ocoreai

#if canImport(CoreAI)

@available(macOS 27.0, iOS 27.0, *)
private struct DeltaTestConfig: Codable, Sendable {
    var maxContextLength: Int { 2048 }
    var prefillChunkSize: Int { 512 }
    var chunkThreshold: Int { 256 }
}

@available(macOS 27.0, iOS 27.0, *)
extension DeltaTestConfig: InferenceConfiguration {}

@available(macOS 27.0, iOS 27.0, *)
private final class DeltaReasonBox: @unchecked Sendable {
    // @unchecked Sendable: written once by the sequence, read by the harness, one consumer.
    private var _reason: InferenceStopReason?
    var reason: InferenceStopReason? { _reason }
    func set(_ r: InferenceStopReason) { _reason = r }
}

/// Yields the scripted token ids one per `next()`, then ends the stream.
@available(macOS 27.0, iOS 27.0, *)
private final class ScriptedTokenSequence: InferenceOutputSequence, @unchecked Sendable {
    // @unchecked Sendable: `cursor` advances under one sequential consumer.
    private let tokens: [Int32]
    private var cursor = 0
    private let store = DeltaReasonBox()
    var stopReason: InferenceStopReason? { store.reason }
    func setStopReason(_ reason: InferenceStopReason) { store.set(reason) }

    init(tokens: [Int32]) { self.tokens = tokens }

    struct Iterator: AsyncIteratorProtocol {
        let seq: ScriptedTokenSequence
        mutating func next() async throws -> InferenceOutput? {
            guard seq.cursor < seq.tokens.count else { return nil }
            let token = seq.tokens[seq.cursor]
            seq.cursor += 1
            return InferenceOutput(tokenId: token, logits: nil)
        }
    }
    func makeAsyncIterator() -> Iterator { .init(seq: self) }
}

@available(macOS 27.0, iOS 27.0, *)
private final class ScriptedTokenEngine: InferenceEngine, @unchecked Sendable {
    // @unchecked Sendable: `tokens` is immutable after init.
    typealias TokenId = Int32
    typealias Config = DeltaTestConfig

    let tokens: [Int32]
    init(tokens: [Int32]) { self.tokens = tokens }

    var supportsLogits: Bool { false }
    var lastPrefixHitCount: Int { 0 }
    var processedTokenCount: Int { 0 }
    var isBusy: Bool { false }
    var config: DeltaTestConfig { DeltaTestConfig() }

    func reset() async throws {}
    func reset(to tokenIndex: Int) async throws {}
    func warmup(queryLength: Int, sampling: SamplingConfiguration?) async throws {}
    func cancel() async throws {}

    func generate(
        with input: [Int32],
        samplingConfiguration: SamplingConfiguration,
        inferenceOptions: InferenceOptions
    ) async throws -> ScriptedTokenSequence {
        ScriptedTokenSequence(tokens: tokens)
    }
}

@available(macOS 27.0, iOS 27.0, *)
private struct ByteTokenizer: Tokenizers.Tokenizer, Sendable {
    let vocabSize: Int
    init(vocabSize: Int = 256) { self.vocabSize = vocabSize }

    var bosToken: String? { nil }
    var bosTokenId: Int? { nil }
    var eosToken: String? { nil }
    var eosTokenId: Int? { nil }
    var unknownToken: String? { "<unk>" }
    var unknownTokenId: Int? { 0 }
    var hasChatTemplate: Bool { false }

    func encode(text: String) -> [Int] {
        Array(text.utf8).map { Int($0) }.filter { $0 < vocabSize }
    }
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { encode(text: text) }
    func callAsFunction(_ text: String, addSpecialTokens: Bool) -> [Int] { encode(text: text) }

    func decode(tokens: [Int]) -> String {
        String(
            decoding: tokens.filter { (0 ..< vocabSize).contains($0) }.map {
                UInt8(truncatingIfNeeded: $0)
            }, as: UTF8.self)
    }
    func decode(tokens: [Int], skipSpecialTokens: Bool) -> String { decode(tokens: tokens) }

    func tokenize(text: String) -> [String] {
        Array(text.utf8).map { String(decoding: [$0], as: UTF8.self) }
    }
    func convertTokenToId(_ token: String) -> Int? {
        guard let first = token.unicodeScalars.first else { return nil }
        let code = Int(first.value)
        return (0 ..< vocabSize).contains(code) ? code : nil
    }
    func convertTokensToIds(_ tokens: [String]) -> [Int?] { tokens.map { convertTokenToId($0) } }
    func convertIdToToken(_ id: Int) -> String? {
        guard (0 ..< vocabSize).contains(id) else { return nil }
        return String(decoding: [UInt8(id)], as: UTF8.self)
    }
    func convertIdsToTokens(_ ids: [Int]) -> [String?] { ids.map { convertIdToToken($0) } }

    func applyChatTemplate(messages: [Tokenizers.Message]) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Tokenizers.Message], tools: [Tokenizers.ToolSpec]?) throws
        -> [Int]
    {
        []
    }
    func applyChatTemplate(
        messages: [Tokenizers.Message], tools: [Tokenizers.ToolSpec]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] { [] }
    func applyChatTemplate(
        messages: [Tokenizers.Message], chatTemplate: Tokenizers.ChatTemplateArgument
    ) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Tokenizers.Message], chatTemplate: String) throws -> [Int] {
        []
    }
    func applyChatTemplate(
        messages: [Tokenizers.Message], chatTemplate: Tokenizers.ChatTemplateArgument?,
        addGenerationPrompt: Bool, truncation: Bool, maxLength: Int?, tools: [Tokenizers.ToolSpec]?
    ) throws -> [Int] { [] }
    func applyChatTemplate(
        messages: [Tokenizers.Message], chatTemplate: Tokenizers.ChatTemplateArgument?,
        addGenerationPrompt: Bool, truncation: Bool, maxLength: Int?,
        tools: [Tokenizers.ToolSpec]?, additionalContext: [String: any Sendable]?
    ) throws -> [Int] { [] }
}

@Suite(
    "vanilla streaming deltas concatenate to the decoded text (coreai-models #568)",
    .enabled(if: PlatformPremise.hasMacOS27))
struct VanillaStreamingDeltaTests {
    // Upstream's corpus for the defect: a combining mark, a ZWJ family sequence, plus the
    // \r\n pair that merges into one Character. A lone ZH string would pass the old code —
    // these are the shapes that caught it.
    private static let texts = [
        "cafe\u{0301} au lait",
        "family \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} ok",
        "line1\r\nline2 done",
    ]

    @Test("every streamed delta set reassembles exactly the decoded text", arguments: texts)
    @available(macOS 27.0, iOS 27.0, *)
    func deltasReassemble(_ text: String) async throws {
        let tokenizer = ByteTokenizer(vocabSize: 256)
        let bytes = Array(text.utf8).map(Int32.init)
        let engine = ScriptedTokenEngine(tokens: bytes)

        let sequence = try await VanillaDecodingStrategy().decode(
            from: .rawText("go"),
            tokenizer: tokenizer,
            inferenceEngine: engine,
            samplingConfiguration: SamplingConfiguration(temperature: 0),
            options: InferenceOptions(maxTokens: bytes.count + 8, includeLogits: false),
            stopSequences: StopSequences(for: tokenizer)
        )

        var streamed = ""
        for try await result in sequence {
            streamed += result.text ?? ""
        }
        // The old Character-wise diff re-emitted the whole text at the merge token; any
        // drift from byte-exact equality is that defect returning.
        #expect(
            streamed == text, "streamed \(streamed.debugDescription) ≠ \(text.debugDescription)")
    }
}

#endif
