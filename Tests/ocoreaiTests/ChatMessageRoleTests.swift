import Foundation
import Testing

@testable import ocoreai

@Suite("Chat message role boundary", .serialized)
struct ChatMessageRoleTests {
    private func request(messages: [Message]) -> ChatCompletionRequest {
        ChatCompletionRequest(model: "m", messages: messages)
    }

    @Test("the five wire roles are accepted and normalized without changing payload")
    func supportedRolesAreNormalized() throws {
        let roles = [
            "system", "developer", "user", "assistant", "tool",
            "SYSTEM", "DEVELOPER", "USER", "ASSISTANT", "TOOL",
        ]
        let messages = roles.map { Message(role: $0, content: "hello") }
        let normalized = try request(messages: messages).validatedMessages()
        #expect(
            normalized.map(\.role) == [
                "system", "developer", "user", "assistant", "tool",
                "system", "developer", "user", "assistant", "tool",
            ])
        #expect(
            normalized.map { $0.textContent() } == Array(repeating: "hello", count: roles.count))

        let original = Message(
            role: "TOOL", content: .text("result"), name: "caller", toolCalls: nil,
            toolCallID: "call-1")
        let preserved = try request(messages: [original]).validatedMessages().first
        #expect(preserved?.role == "tool")
        #expect(preserved?.name == "caller")
        #expect(preserved?.toolCallID == "call-1")
        #expect(preserved?.textContent() == "result")
    }

    @Test("unknown and empty roles are refused with their exact index and value")
    func unknownRolesAreNamedRefusals() {
        for (index, role) in [(0, "oracle"), (1, "")] {
            let messages =
                (0 ..< index).map { _ in Message(role: "user", content: "hi") }
                + [Message(role: role, content: "hi")]
            do {
                _ = try request(messages: messages).validatedMessages()
                Issue.record("role \(role) must be refused")
            } catch let error as AppError {
                guard case .invalidParameter(let param, let message, let value) = error else {
                    Issue.record("expected invalidParameter, got \(error)")
                    continue
                }
                #expect(param == "messages[\(index)].role")
                #expect(value == role)
                #expect(message.contains("unsupported message role"))
                #expect(message.contains("developer"))
                #expect(error.status == .badRequest)
            } catch {
                Issue.record("unexpected error for role \(role): \(error)")
            }
        }
    }

    @Test("Responses validates original input indices and normalizes mapped roles")
    func responsesRolesUseInputPaths() throws {
        let valid = try JSONDecoder().decode(
            ResponsesRequest.self,
            from: Data(
                #"{"model":"m","instructions":"Be terse.","input":[{"type":"message","role":"DEVELOPER","content":"x"},{"type":"message","role":"USER","content":"y"}]}"#
                    .utf8))
        try ResponsesWire.validateMessageRoles(valid)
        let mapped = ResponsesWire.chatRequest(from: valid)
        #expect(mapped.messages.map(\.role) == ["system", "developer", "user"])

        let cases = [
            (#"[{"type":"message","role":"oracle","content":"x"}]"#, 0, "oracle"),
            (#"[{"type":"reasoning","id":"r"},{"type":"message","role":"","content":"x"}]"#, 1, ""),
        ]
        for (input, index, role) in cases {
            let body = "{\"model\":\"m\",\"input\":\(input)}"
            let request = try JSONDecoder().decode(
                ResponsesRequest.self,
                from: Data(body.utf8))
            do {
                try ResponsesWire.validateMessageRoles(request)
                Issue.record("Responses role \(role) must be refused")
            } catch let error as AppError {
                guard case .invalidParameter(let param, _, let value) = error else {
                    Issue.record("expected invalidParameter, got \(error)")
                    continue
                }
                #expect(param == "input[\(index)].role")
                #expect(value == role)
                #expect(error.status == .badRequest)
            } catch {
                Issue.record("unexpected Responses error: \(error)")
            }
        }
    }
}
