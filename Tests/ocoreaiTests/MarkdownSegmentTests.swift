// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// MarkdownSegmentTests. A message that opens with a fence renders its code as code.
///
/// `parseSegments` splits on ``` and alternates text/code. Parity is positional:
/// an empty part — a message starting with ```, an empty fence pair — consumes
/// its toggle like any other. While empties were skipped before the toggle,
/// every fence-first message lost its code block to the plain-text branch: no
/// code styling, no language label, no copy button, language name rendered as
/// the first line of prose. Fence-first is the dominant shape of a coding
/// agent's answer, so the transcript showed raw source for most code replies.

import Foundation
import Testing

@testable import ocoreai

@Suite("Markdown segment parsing: fence parity")
struct MarkdownSegmentTests {

    private func kinds(_ content: String) -> [String] {
        SegmentedContent.parseSegments(content).map { segment in
            switch segment.0 {
            case .text: return "text"
            case .code(let language): return "code:\(language)"
            }
        }
    }

    @Test("a fence-first message keeps its code block")
    func fenceFirstStaysCode() {
        #expect(kinds("```python\nprint(1)\n```") == ["code:python"])
    }

    @Test("fence-first code keeps its body and language verbatim")
    func fenceFirstBody() {
        let segments = SegmentedContent.parseSegments("```python\nprint(1)\n```")
        #expect(segments.count == 1)
        #expect(segments[0].1 == "print(1)")
        #expect(segments[0].2 == "python")
    }

    @Test("text before and after a fence is unchanged")
    func textThenFence() {
        #expect(
            kinds("Hello\n```python\nprint(1)\n```\nBye") == ["text", "code:python", "text"])
    }

    @Test("a streaming unclosed fence at message start renders as code so far")
    func streamingUnclosed() {
        #expect(kinds("```python\nprint(1)\n") == ["code:python"])
    }

    @Test("two fenced blocks keep their order and languages")
    func twoBlocks() {
        #expect(
            kinds("A\n```py\nx\n```\nB\n```js\ny\n```") == ["text", "code:py", "text", "code:js"])
    }

    @Test("an empty fence pair adds no segment")
    func emptyFencePair() {
        #expect(kinds("before\n```\n```\nafter") == ["text", "text"])
    }
}

@Suite("Markdown prose decode: one seam for both branches")
struct MarkdownProseDecodeTests {

    @Test("prose between fences decodes inline markdown")
    func fencedProseDecodes() throws {
        let message = "Before **bold** after\n```python\nprint(1)\n```\nTail *it* end"
        let prose = SegmentedContent.parseSegments(message).compactMap { segment -> String? in
            if case .text = segment.0 { return segment.1 }
            return nil
        }
        #expect(prose.count == 2)
        // The parser hands the seam the raw markers; the seam consumes them.
        #expect(prose[0] == "Before **bold** after")
        #expect(prose[1] == "Tail *it* end")
        let first = try #require(InlineMarkdownText.decodedInline(prose[0]))
        #expect(String(first.characters) == "Before bold after")
        let last = try #require(InlineMarkdownText.decodedInline(prose[1]))
        #expect(String(last.characters) == "Tail it end")
    }

    @Test("the unfenced branch decodes through the same seam")
    func unfencedUsesSameSeam() throws {
        let decoded = try #require(InlineMarkdownText.decodedInline("Hello **world**"))
        #expect(String(decoded.characters) == "Hello world")
    }
}
