import Foundation
// GrammarSchemaRegressionTests.swift. Locks buildGrammarSchema JSON serializability.
// Regression: toAny 只剥一层 AnyCodable, 嵌套 schema(深度>=2)
// 导致 JSONSerialization "Invalid type in JSON write (__SwiftValue)" NSException,
// ObjC 异常 try? 接不住 → 进程死(带 tools 的 HTTP 请求全崩)。旧实现上 test1 的
// 嵌套 wire 即复现崩溃形态。
import Testing

@testable import ocoreai

@Suite("grammar schema JSON serializability (E2E crash regression)")
struct GrammarSchemaRegressionTests {

    // 探针原形: echo 工具, properties 内嵌 type/description(深度 2)+ required 数组。
    @Test("nested echo schema serializes (old code: NSException crash)")
    func nestedEchoSchemaSerializes() throws {
        let wire = """
            [{"type":"function","function":{"name":"echo","description":"Echo back EXACTLY the text.",
              "parameters":{"type":"object",
                 "properties":{"text":{"type":"string","description":"Text to echo verbatim."}},
                 "required":["text"]}}}]
            """
        let tools = try JSONDecoder().decode([ToolDef].self, from: Data(wire.utf8))
        let out = buildGrammarSchema(from: tools)
        #expect(out != nil, "expected grammar schema, got nil")
        guard let out else { return }
        #expect(out.contains("\"oneOf\""))
        #expect(out.contains("\"const\":\"echo\""))
        #expect(out.contains("\"arguments\""))
        // 深度 2 的 type/description 必须存活
        #expect(out.contains("\"text\""))
        #expect(out.contains("verbatim"))
        #expect(out.contains("\"required\":[\"name\",\"arguments\"]"))
    }

    // 多工具 + 数组 items 参数: 全深度可序列化。
    @Test("two tools with array items serialize")
    func twoToolsArrayItemsSerialize() throws {
        let wire = """
            [
             {"type":"function","function":{"name":"curr_time","description":"Get UTC time.",
              "parameters":{"type":"object","properties":{},"required":[]}}},
             {"type":"function","function":{"name":"list","description":"List files.",
              "parameters":{"type":"object","properties":
                 {"paths":{"type":"array","items":{"type":"string"}}},
                 "required":["paths"]}}}
            ]
            """
        let tools = try JSONDecoder().decode([ToolDef].self, from: Data(wire.utf8))
        let out = buildGrammarSchema(from: tools)
        #expect(out != nil, "expected grammar schema, got nil")
        guard let out else { return }
        #expect(out.contains("curr_time"))
        #expect(out.contains("list"))
        #expect(out.contains("items"))
    }

    // 空/nil tools → nil(契约, 不产出空 oneOf)。
    @Test("empty or nil tools gives nil")
    func emptyToolsNil() {
        #expect(buildGrammarSchema(from: nil) == nil)
        #expect(buildGrammarSchema(from: []) == nil)
    }

    // `response_format:{"type":"json_object"}` carries no schema (OpenAI's spec says so),
    // so THIS function's fallback decides what "give me JSON" constrains. It used to be
    // `{"type":"object","properties":{}}`, which tells the grammar that no key is legal:
    // the only generatable answer is the empty object. Measured 10-18 on this host at
    // temp 0, `json_object` → `'{}'` (2 completion tokens) for a prompt that names two
    // keys, while `json_schema` carrying `{"type":"object"}` → `{"answer":8,...}` (20).
    // vllm and sglang both map this mode to `{"type":"object"}`:
    // vllm/parser/abstract_parser.py:277, sglang/srt/entrypoints/openai/protocol.py:1191.
    @Test("json_object maps to an OPEN object — naming zero keys used to pin the answer to {}")
    func jsonObjectMapsToOpenObject() throws {
        let rf = try JSONDecoder().decode(
            ResponseFormat.self, from: Data(#"{"type":"json_object"}"#.utf8))
        let out = buildGrammarSchema(from: nil, responseFormat: rf)
        #expect(out == #"{"type":"object"}"#, "json_object must stay open, got \(out ?? "nil")")
        #expect(
            !(out?.contains("properties") ?? false),
            "the fallback pins a key list again — an empty list means only {} is legal")
    }

    /// Same fallback serves a `json_schema` that arrived without a schema body, so the
    /// same pin would silently empty those replies too.
    @Test("json_schema without a schema body stays open")
    func jsonSchemaWithoutSchemaStaysOpen() throws {
        let rf = try JSONDecoder().decode(
            ResponseFormat.self, from: Data(#"{"type":"json_schema"}"#.utf8))
        let out = buildGrammarSchema(from: nil, responseFormat: rf)
        #expect(
            out == #"{"type":"object"}"#,
            "schema-less json_schema must stay open, got \(out ?? "nil")")
    }

    /// One home, enforced mechanically: the zero-key literal must not come back anywhere
    /// in Sources. It had four copies (handler fallback + three constrained-decoding
    /// paths), and four copies is four chances to silently return `{}`.
    @Test("no second copy of the zero-key object schema survives in Sources")
    func zeroKeyLiteralAbsentFromSources() throws {
        var url = URL(fileURLWithPath: #filePath)
        var root: URL?
        for _ in 0 ..< 8 {
            url.deleteLastPathComponent()
            if FileManager.default.fileExists(
                atPath: url.appendingPathComponent("Package.swift").path)
            {
                root = url
                break
            }
        }
        guard let root else { throw CocoaError(.fileReadNoSuchFile) }
        let needle = #"{"type":"object","properties":{}}"#
        var scanned = 0
        var offenders: [String] = []
        guard
            let walk = FileManager.default.enumerator(
                at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
        else { throw CocoaError(.fileReadNoSuchFile) }
        for case let file as URL in walk {
            guard file.pathExtension == "swift" else { continue }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            scanned += 1
            // Comments are dropped first (same convention as the `git grep` claim markers):
            // the schema's own doc comment quotes the defective literal to explain why it
            // is gone, and prose is not a second copy of it.
            let code =
                text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                    if trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*")
                    {
                        return ""
                    }
                    guard let cut = line.range(of: "//") else { return String(line) }
                    return String(line[..<cut.lowerBound])
                }
                .joined(separator: "\n")
            // Backslashes stripped so an escaped Swift literal matches as well as raw text.
            if code.replacingOccurrences(of: "\\", with: "").contains(needle) {
                offenders.append(file.lastPathComponent)
            }
        }
        #expect(
            scanned >= 200,
            "the scan saw only \(scanned) Swift files — it is not looking at the tree")
        #expect(
            offenders.isEmpty,
            "the zero-key object schema is back in \(offenders) — that schema means only {} is legal"
        )
    }

    /// The shape a client really sends when it wants both: `tools[]` + `response_format`
    /// in one turn, `tool_choice` unset/auto. One structural tag with two arms — the
    /// caller's JSON answers, the tool envelope grounds (a turn that must read before it
    /// answers emits the call, then answers on the next turn). sglang composes the same
    /// or-form for auto (`serving_chat.py:3285`, `function_call_parser.py:714`); a
    /// schema-level `anyOf` of both was measured dead on this engine (the document
    /// finished after one brace) and must not come back.
    @Test("tools + json_object: one tag, arms = open object then envelope")
    func jsonObjectWithTagEnvelope() throws {
        let tools = try decodeTools(
            """
            [{"type":"function","function":{"name":"echo","description":"Echo back.",
              "parameters":{"type":"object",
                 "properties":{"text":{"type":"string"}}, "required":["text"]}}}]
            """)
        let rf = try JSONDecoder().decode(
            ResponseFormat.self, from: Data(#"{"type":"json_object"}"#.utf8))
        let out = try #require(buildGrammarSchema(from: tools, responseFormat: rf, toolChoice: nil))
        let armsValue = try tagArms(out)
        let arms = try #require(armsValue)
        #expect(arms.count == 2)
        let answer = arms[0]
        #expect(
            grammarSchemaString(answer) == jsonObjectSchema,
            "json_object's answer arm must be the open object, got \(arms[0])")
        let envelope = arms[1]
        #expect(envelope["type"] as? String == "array", "the envelope arm lost its array root")
        #expect(out.contains("\"const\":\"echo\""), "the declared tool vanished from the tag")
    }

    @Test("tools + json_schema auto: the caller's schema is arm zero, envelope arm one")
    func jsonSchemaWithTagEnvelope() throws {
        let tools = try decodeTools(
            """
            [{"type":"function","function":{"name":"edit_file","description":"Edit a file.",
              "parameters":{"type":"object","properties":{"path":{"type":"string"}},
               "required":["path"]}}}]
            """)
        let rf = try JSONDecoder().decode(
            ResponseFormat.self,
            from: Data(
                #"""
                {"type":"json_schema","json_schema":{"name":"answer",
                 "schema":{"type":"object","properties":{"n":{"type":"integer"}},
                          "required":["n"]}}}
                """#.utf8))
        let out = try #require(
            buildGrammarSchema(from: tools, responseFormat: rf, toolChoice: "auto"))
        let armsValue = try tagArms(out)
        let arms = try #require(armsValue)
        #expect(arms.count == 2)
        let answer = arms[0]
        #expect(answer["type"] as? String == "object")
        #expect(
            (answer["properties"] as? [String: Any])?["n"] != nil,
            "the caller's key vanished: \(arms[0])")
        let envelope = arms[1]
        #expect(envelope["type"] as? String == "array")
        #expect(out.contains("\"const\":\"edit_file\""), "the declared tool vanished from the tag")
    }

    /// The source decides which xgrammar constructor a string reaches; a schema root and
    /// a tag root must never alias in the constraint cache or the wrong compile entry.
    @Test("GrammarSchemaSource classifies by the parsed root, not convention")
    func sourceClassification() throws {
        #expect(
            GrammarSchemaSource(serialized: jsonObjectSchema) == .json(jsonObjectSchema))
        let tools = try decodeTools(
            """
            [{"type":"function","function":{"name":"echo","description":"Echo back.",
              "parameters":{"type":"object",
                 "properties":{"text":{"type":"string"}}, "required":["text"]}}}]
            """)
        let tag = try #require(
            grammarTagString(answer: ["type": "object"], tools: ["type": "array"]))
        #expect(GrammarSchemaSource(serialized: tag) == .structuralTag(tag))
        // A caller schema that literally names "structural_tag" as a property type still
        // classifies as json: the sentinel is the ROOT type key plus a format sibling.
        let lookalike = #"{"type":"string","description":"structural_tag"}"#
        #expect(GrammarSchemaSource(serialized: lookalike) == .json(lookalike))
        let source = GrammarSchemaSource(serialized: tag)
        #expect(source.reserveArms == [#"{"type":"object"}"#, #"{"type":"array"}"#])
        #expect(source.callerAnswerSchema == #"{"type":"object"}"#)
        #expect(
            GrammarSchemaSource(serialized: jsonObjectSchema).callerAnswerSchema == jsonObjectSchema
        )
    }

    /// Pull the `json_schema` arms out of a tag string, in order.
    private func tagArms(_ tag: String) throws -> [[String: Any]]? {
        guard case .structuralTag = GrammarSchemaSource(serialized: tag) else { return nil }
        let root = try object(Data(tag.utf8))
        let format = try #require(root["format"] as? [String: Any])
        #expect(format["type"] as? String == "or", "the tag root is not an or-format")
        let elements = try #require(format["elements"] as? [[String: Any]])
        return elements.map { element in
            #expect(element["type"] as? String == "json_schema")
            return (element["json_schema"] as? [String: Any]) ?? [:]
        }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A demand IS the answer shape: `tool_choice: "required"`/pinned function means the
    /// caller asked for a call, so the envelope constrains alone even with a JSON
    /// `response_format` alongside it. Sglang's `required`-only rule, same direction.
    @Test("tool_choice required keeps the envelope alone, and constrains")
    func demandKeepsEnvelopeAlone() throws {
        let tools = try decodeTools(
            """
            [{"type":"function","function":{"name":"echo","description":"Echo back.",
              "parameters":{"type":"object","properties":{"text":{"type":"string"}},
               "required":["text"]}}}]
            """)
        let rf = try JSONDecoder().decode(
            ResponseFormat.self, from: Data(#"{"type":"json_object"}"#.utf8))
        let out = try #require(
            buildGrammarSchema(from: tools, responseFormat: rf, toolChoice: "required"))
        #expect(out.contains("\"oneOf\""), "a demand must produce the envelope")
        #expect(out.contains("\"const\":\"echo\""), "the demanded tool is missing")
        #expect(out.contains("\"arguments\""), "the envelope lost its arguments key")
        #expect(
            shouldConstrainOutput(declaredTools: tools, responseFormat: rf, toolChoice: "required"),
            "a demand is the case the grammar exists for")
    }

    /// JSON with no tools on the wire is the grammar's own job and stays constrained.
    @Test("json alone stays just the caller's schema")
    func jsonAloneStaysConstrained() throws {
        let rf = try JSONDecoder().decode(
            ResponseFormat.self,
            from: Data(
                #"""
                {"type":"json_schema","json_schema":{"name":"answer",
                 "schema":{"type":"object","properties":{"n":{"type":"integer"}},
                          "required":["n"]}}}
                """#.utf8))
        let out = try #require(buildGrammarSchema(from: nil, responseFormat: rf, toolChoice: nil))
        let root = try JSONDecoder().decode([String: AnyCodable].self, from: Data(out.utf8))
        #expect(root["type"]?.value as? String == "object")
        #expect((root["properties"]?.value as? [String: Any])?["n"] != nil)
        #expect(
            shouldConstrainOutput(declaredTools: nil, responseFormat: rf, toolChoice: nil),
            "a JSON-only turn must stay grammar-constrained — that shape is decidable")
    }

    @Test("the open-object string and the open-object dict form are one decision")
    func openObjectFormsAgree() throws {
        #expect(grammarSchemaString(["type": "object"]) == jsonObjectSchema)
    }
}

private func decodeTools(_ json: String) throws -> [ToolDef] {
    try JSONDecoder().decode([ToolDef].self, from: Data(json.utf8))
}

// MARK: - The shape a `/v1/messages` client asks for

/// `/v1/messages` has no `response_format`, that is the OpenAI spelling. Its shape request is
/// `output_config.format`, and the comparator translates that into the OpenAI field its grammar
/// builder already understands (`vllm/entrypoints/anthropic/serving.py:745-761`,
/// `_handle_output_config`: same type, schema forwarded whole, name taken from the type).
/// Measured 10-31 before that mapping existed here: a body with `output_config.format` and the
/// same body without it produced byte-identical responses. While this repo's DTO declared a
/// `response_format` key that the grammar site overrode with a literal `nil` twice and the
/// translation a third time. A client asking for JSON got prose and a 200 either way.
@Suite("output_config.format — the shape asked for on /v1/messages reaches the grammar")
struct AnthropicOutputConfigGrammarTests {

    /// One schema, spelled once: the two faces must end up asking for exactly this, so the
    /// comparison below is between two grammar strings, not two descriptions of intent.
    private static let schemaJSON =
        #"{"type":"object","properties":{"answer":{"type":"integer"}},"required":["answer"]}"#

    /// The shape request in Anthropic's vocabulary (`schema` is the wire key the comparator's
    /// protocol declares for it).
    private static let asked =
        #""output_config":{"format":{"type":"json_schema","schema":"# + schemaJSON + "}}"

    private static func anthropicBody(_ tail: String) -> String {
        let base = #"{"model":"m","max_tokens":64,"messages":[{"role":"user","content":"hi"}]"#
        return tail.isEmpty ? base + "}" : base + "," + tail + "}"
    }

    private static func mapped(_ tail: String) throws -> ChatCompletionRequest {
        let req = try JSONDecoder().decode(
            AnthropicMessageRequest.self, from: Data(anthropicBody(tail).utf8))
        return try toChatCompletionRequest(req)
    }

    @Test("the mapping is the comparator's: same type, forwarded schema, name from the type")
    func mapsToTheGrammarVocabulary() throws {
        let chat = try Self.mapped(Self.asked)
        let format = try #require(chat.responseFormat)
        #expect(format.type == "json_schema")
        // vllm names the schema after the format type; the name is not a client concept here.
        #expect(format.jsonSchema?.name == "json_schema")
        let forwarded = String(
            decoding: try JSONEncoder().encode(format.jsonSchema?.schema), as: UTF8.self)
        #expect(forwarded.contains("answer"), "the schema did not survive the map: \(forwarded)")
        #expect(forwarded.contains("integer"))
        #expect(
            forwarded.contains("required"),
            "a lost required list tells the grammar nothing is mandatory")
    }

    @Test("a shape request alone engages the constraint; an absent one does not")
    func engagesTheConstraint() throws {
        let asked = try Self.mapped(Self.asked)
        #expect(
            shouldConstrainOutput(
                declaredTools: nil, responseFormat: asked.responseFormat, toolChoice: nil),
            "a shape request with no tools must still constrain — same rule as the chat face")
        let plain = try Self.mapped("")
        #expect(
            !shouldConstrainOutput(
                declaredTools: nil, responseFormat: plain.responseFormat, toolChoice: nil),
            "nothing asked, nothing constrained — the floor under the assertion above")
    }

    @Test("both faces end up asking for the same grammar")
    func sameGrammarOnBothFaces() throws {
        let viaAnthropic = try Self.mapped(Self.asked)
        let openAIWire =
            #"{"model":"m","messages":["#
            + #"{"role":"user","content":"hi"}],"response_format":{"type":"json_schema","#
            + #""json_schema":{"name":"json_schema","schema":"#
            + Self.schemaJSON + #"}}}"#
        let viaOpenAI = try JSONDecoder().decode(
            ChatCompletionRequest.self, from: Data(openAIWire.utf8))
        #expect(viaOpenAI.responseFormat != nil, "the OpenAI face did not decode its own shape")
        let a = try #require(buildGrammarSchema(from: viaAnthropic))
        let b = try #require(buildGrammarSchema(from: viaOpenAI))
        let canonicalA = try Self.canonical(a)
        let canonicalB = try Self.canonical(b)
        #expect(canonicalA == canonicalB, "one client intent, two grammars: \(a) vs \(b)")
        #expect(a.contains("answer"), "the grammar lost the property the client named: \(a)")
    }

    @Test("absent config, no format, an unknown type, and an empty schema are all prose")
    func nothingAskedIsNoConstraint() throws {
        #expect(try Self.mapped("").responseFormat == nil)
        #expect(try Self.mapped(#""output_config":{}"#).responseFormat == nil)
        #expect(
            try Self.mapped(#""output_config":{"format":{"type":"xml"}}"#).responseFormat == nil,
            "an unknown type is not guessed at — the `thinking.type` rule, same file")
        #expect(
            try Self.mapped(
                #""output_config":{"format":{"type":"json_schema","schema":{}}}"#
            ).responseFormat == nil, "an empty schema constrains nothing; vllm's guard skips it")
    }

    /// Same grammar, not same bytes: the schema travels as `[String: AnyCodable]`, so key order
    /// in the serialized grammar is unspecified and a byte claim here would flake on a runtime
    /// that hashes differently. Sorting the keys asserts the content. The property set, the
    /// required list, the types. Without pinning an order nobody promised.
    private static func canonical(_ json: String) throws -> String {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return String(
            decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            as: UTF8.self)
    }
}
