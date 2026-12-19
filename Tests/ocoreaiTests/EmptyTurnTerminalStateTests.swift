// Copyright © 2026 uingeai.
// Licensed under MIT.
/// EmptyTurnTerminalStateTests.swift. An assistant turn that produced nothing
/// owes the user a word and a record: the terminal part names the silence in
/// session, the persist predicate stores a row that showed cards or thinking,
/// and the restore path re-opens the word from the row's own emptiness.
///
/// Strategy: @testable import against the real production types (same as
/// ChatViewModelBehavioralTests). No mocks, no live DB: `fromMessageModel` is
/// the restore seam and is directly callable.

import Foundation
import Testing

@testable import ocoreai

// MARK: - The persist predicate

@Suite("ChatState: assistantTurnIsPersistable — a row is stored when the turn showed anything")
struct AssistantPersistPredicateTests {

    @Test("A text turn persists")
    func textTurn() {
        #expect(
            ChatState.assistantTurnIsPersistable(
                cleanedText: "answer", toolCallCount: 0, hasReasoning: false,
                hasEmptyTurnWord: false))
    }

    @Test("Space-only text is not a turn that showed anything")
    func spaceText() {
        #expect(
            !ChatState.assistantTurnIsPersistable(
                cleanedText: "   ", toolCallCount: 0, hasReasoning: false,
                hasEmptyTurnWord: false))
    }

    @Test("A tool-card-only turn persists (it vanished on reload before)")
    func toolOnlyTurn() {
        #expect(
            ChatState.assistantTurnIsPersistable(
                cleanedText: "", toolCallCount: 1, hasReasoning: false,
                hasEmptyTurnWord: false))
    }

    @Test("A reasoning-only turn persists (the thinking is the record)")
    func reasoningOnlyTurn() {
        #expect(
            ChatState.assistantTurnIsPersistable(
                cleanedText: "", toolCallCount: 0, hasReasoning: true,
                hasEmptyTurnWord: false))
    }

    @Test("An empty-turn word persists (the silence is the record)")
    func emptyTurnWord() {
        #expect(
            ChatState.assistantTurnIsPersistable(
                cleanedText: "", toolCallCount: 0, hasReasoning: false,
                hasEmptyTurnWord: true))
    }
}

// MARK: - The terminal-word rule

@Suite("ChatState: appendingEmptyTurnWordIfNeeded — silence gets a word, speech does not")
struct EmptyTurnWordRuleTests {

    @Test("No parts at all gets the word")
    func emptyParts() {
        let out = ChatState.appendingEmptyTurnWordIfNeeded([])
        #expect(out == [.emptyTurn])
    }

    @Test("Reasoning-only parts get the word after the thinking")
    func reasoningOnly() {
        let out = ChatState.appendingEmptyTurnWordIfNeeded([.reasoning("thought")])
        #expect(out == [.reasoning("thought"), .emptyTurn])
    }

    @Test("A text turn keeps its parts untouched")
    func textTurn() {
        let out = ChatState.appendingEmptyTurnWordIfNeeded([.text("answer")])
        #expect(out == [.text("answer")])
    }

    @Test("A card-only turn is silence after a dispatch; the word is appended")
    func toolCards() {
        // A denied call ends the turn with its card as the last part and no
        // answer behind it; the card must not stand in for the outcome word.
        let card = TranscriptPart.toolCall(
            ToolCallPart(callId: "c1", name: "exec_command"))
        let out = ChatState.appendingEmptyTurnWordIfNeeded([card])
        #expect(out == [card, .emptyTurn])
    }

    @Test("Text behind the cards keeps the turn untouched")
    func cardThenText() {
        let card = TranscriptPart.toolCall(
            ToolCallPart(callId: "c1", name: "exec_command"))
        let out = ChatState.appendingEmptyTurnWordIfNeeded([card, .text("done")])
        #expect(out == [card, .text("done")])
    }

    @Test("The budget badge already names a terminus; no word is appended")
    func budgetBadge() {
        let out = ChatState.appendingEmptyTurnWordIfNeeded([.truncatedByBudget])
        #expect(out == [.truncatedByBudget])
    }
}

// MARK: - The part itself

@Suite("TranscriptPart.emptyTurn — always visible, never part of flat text")
struct EmptyTurnPartTests {

    @Test("The part is visible by default: it is the only record of silence")
    func visible() {
        #expect(TranscriptPart.emptyTurn.visibleByDefault)
    }

    @Test("A parts-only empty turn carries empty flat content")
    func flatTextSkipsTheWord() {
        let msg = ChatMessage(role: "assistant", parts: [.emptyTurn])
        #expect(msg.content == "")
        #expect(msg.textContent == "")
    }
}

// MARK: - The restore path

@Suite("ChatState.fromMessageModel — a stored empty row re-opens with the word")
struct EmptyTurnRestoreTests {

    private func row(
        content: String, calls: [ToolCallRecord]? = nil, reasoning: String? = nil,
        truncated: Bool = false
    ) -> MessageModel {
        MessageModel(
            id: 1, sessionId: 1, role: "assistant", content: content,
            createdAt: Date(timeIntervalSince1970: 0), tokenCount: 1,
            toolCalls: calls, reasoning: reasoning, truncated: truncated,
            embedVector: nil)
    }

    @MainActor @Test("An empty stored row re-opens as the empty-turn word, not a blank bubble")
    func emptyRow() {
        let msg = ChatState.shared.fromMessageModel(row(content: ""))
        #expect(msg.parts == [.emptyTurn])
    }

    @MainActor @Test("A space-only stored row is the same record as an empty one")
    func whitespaceRow() {
        let msg = ChatState.shared.fromMessageModel(row(content: "   "))
        #expect(msg.parts == [.emptyTurn])
    }

    @MainActor @Test("A reasoning-only row re-opens with the word after the thinking")
    func reasoningRow() {
        let msg = ChatState.shared.fromMessageModel(row(content: "", reasoning: "thought"))
        #expect(msg.parts == [.reasoning("thought"), .emptyTurn])
    }

    @MainActor @Test("A truncated row keeps its badge and gains no word")
    func truncatedRow() {
        let msg = ChatState.shared.fromMessageModel(row(content: "", truncated: true))
        #expect(msg.parts == [.truncatedByBudget])
    }

    @MainActor @Test("A text row stays the flat legacy message")
    func textRow() {
        let msg = ChatState.shared.fromMessageModel(row(content: "answer"))
        #expect(msg.parts == nil)
        #expect(msg.content == "answer")
    }
}
