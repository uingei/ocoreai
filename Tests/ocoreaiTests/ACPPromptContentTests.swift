import Foundation
import Testing

@testable import ocoreai

@Suite("ACP prompt content conversion")
struct ACPPromptContentTests {
    @Test("resource_link is accepted as an explicit name and URI reference")
    func resourceLinkIsAccepted() throws {
        let block = try JSONDecoder().decode(
            ACPPromptBlock.self,
            from: Data(
                #"{"type":"resource_link","uri":"file:///tmp/notes.md","name":"notes.md"}"#
                    .utf8))

        let result = ACPAgent.renderPromptBlocks([
            ACPPromptBlock(
                type: "text", text: "compare", resource: nil, uri: nil, name: nil, title: nil),
            block,
        ])

        #expect(result.refusal == nil)
        #expect(result.text == "compare\n\n[notes.md](file:///tmp/notes.md)")
    }

    @Test("resource_link title labels the reference and a link alone is enough")
    func resourceLinkTitleAndStandalone() throws {
        let block = try JSONDecoder().decode(
            ACPPromptBlock.self,
            from: Data(
                #"{"type":"resource_link","uri":"file:///tmp/notes.md","name":"notes.md","title":"Project notes"}"#
                    .utf8))

        let result = ACPAgent.renderPromptBlocks([block])

        #expect(result.refusal == nil)
        #expect(result.text == "[Project notes](file:///tmp/notes.md)")
    }

    @Test("resource_link without required identity is refused by name")
    func resourceLinkMissingIdentityIsRefused() throws {
        let block = try JSONDecoder().decode(
            ACPPromptBlock.self,
            from: Data(#"{"type":"resource_link","uri":"file:///tmp/notes.md"}"#.utf8))

        let result = ACPAgent.renderPromptBlocks([block])

        #expect(result.text == nil)
        #expect(
            result.refusal == "prompt carries a resource_link without non-empty uri and name")
    }

    @Test("embedded text resources keep their existing representation")
    func embeddedTextResourceIsPreserved() throws {
        let block = try JSONDecoder().decode(
            ACPPromptBlock.self,
            from: Data(
                #"{"type":"resource","resource":{"uri":"file:///tmp/a.txt","text":"hello"}}"#
                    .utf8))

        let result = ACPAgent.renderPromptBlocks([block])

        #expect(result.refusal == nil)
        #expect(result.text == "«file:///tmp/a.txt»\nhello")
    }
}
