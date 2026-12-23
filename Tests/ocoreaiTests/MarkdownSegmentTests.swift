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
