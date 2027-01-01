// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// FMToolBridge.swift. Bridge between ocoreai ToolRegistry and FoundationModels.Tool
///
/// Adapts ocoreai's tool infrastructure to the FM SDK's Tool protocol conformance,
/// enabling proper tool routing through the FM path (macOS 27+).

import Foundation
import Logging
import MLXLLM
import MLXLMCommon

#if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
import FoundationModels

// MARK: - FM Tool Proxy

/// Adapts a ToolRegistry entry → FoundationModels.Tool protocol conformant type.
///
/// 契约(代码即文档): Arguments = GeneratedContent(非 String)。
/// SDK swiftinterface 明文: 标量 Arguments(String/Int/Double/Float/Decimal/Bool)
/// 的 `parameters` 便捷实现全标 unavailable("Use '@Generable' struct instead")。
/// parse 通道 = Arguments.init(_ content: GeneratedContent)。模型生成的工具参数
/// 是结构体 {…}(GeneratedContent.Kind.structure),String 通道拿不到 → 运行期
/// 报 "Failed to parse generated content"(SDK 运行期抛,ocoreai/三仓全树零命中)。
/// GeneratedContent 自身 conform Generable 且自带 .jsonString。结构动态工具
/// (27 内置 + MCP)的 Arguments 唯一恒等类型;@Generable 结构体需编译期定型,
/// 覆盖不了运行期注册的 MCP 工具面。
///
/// The `parameters` property builds a GenerationSchema from the tool's JSON
/// schema by serializing → Codable init. The SDK's authoritative path.
///
/// NOTE: We use `FoundationModels.Tool` fully qualified everywhere to avoid
/// collision with `MLXLMCommon.Tool` (struct, not protocol).
@available(macOS 27.0, iOS 27.0, *)
struct FMToolProxy: FoundationModels.Tool {
    typealias Arguments = FoundationModels.GeneratedContent
    typealias Output = String

    let name: String
    let description: String
    let parameters: FoundationModels.GenerationSchema
    let includesSchemaInInstructions: Bool

    /// Closure that forwards to ToolRegistry.call
    let _dispatch: @Sendable (String, String) async throws -> String

    init(
        name: String,
        description: String,
        parameters: FoundationModels.GenerationSchema,
        dispatch: @Sendable @escaping (String, String) async throws -> String
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.includesSchemaInInstructions = true
        self._dispatch = dispatch
    }

    // MARK: - Tool protocol

    /// Forward to ToolRegistry.call with proper error handling.
    /// ToolRegistry.call() expects (name, JSON string) signature.
    /// arguments 是 GeneratedContent(非 String)— 经 .jsonString 取
    /// 回模型生成的原始 JSON;structure 参数在 String 通道上必丢。
    @concurrent func call(arguments: FoundationModels.GeneratedContent) async throws -> String {
        try await _dispatch(name, arguments.jsonString)
    }

    // MARK: - Factory

    /// Build a [any FoundationModels.Tool] array from toToolSpecs output.
    /// - Parameter turnToken: The owning turn's audit key, forwarded to every dispatch so the
    ///   FM lane's records attribute to the turn like every other lane's
    ///   (`Models/ClaimVsAudit.swift`). nil unkeys the records. The old behaviour.
    static func tools(
        from registry: ToolRegistry,
        toolSpecs: [[String: any Sendable]],
        log logger: Logging.Logger,
        headless: Bool = false,
        turnToken: String? = nil,
        workspaceDirectory: String? = nil
    ) -> [any FoundationModels.Tool] {
        var result: [any FoundationModels.Tool] = []
        for spec in toolSpecs {
            guard
                let funcDict = spec["function"] as? [String: any Sendable],
                let toolName = funcDict["name"] as? String,
                let toolDesc = funcDict["description"] as? String,
                let toolParams = funcDict["parameters"] as? [String: any Sendable]
            else { continue }

            let schema = tryToBuildSchema(from: toolParams, name: toolName, logger: logger)
            guard let schema else {
                // A tool with an unusable schema is worse than no tool. Skip it.
                continue
            }
            let proxy = FMToolProxy(
                name: toolName,
                description: toolDesc,
                parameters: schema,
                dispatch: { toolName, args in
                    do {
                        return try await registry.call(
                            toolName, arguments: args, headless: headless,
                            turnToken: turnToken, workspaceDirectory: workspaceDirectory)
                    } catch {
                        // Tool-failure recovery (codex semantics, mirrors the
                        // MLX path EngineInference L2683-2690): a handler-level
                        // failure (e.g. edit_file refusing a partial edit) is
                        // returned to the model AS a tool-result error string so
                        // it can self-correct and retry. Instead of propagating
                        // `throw` to the FM SDK, which terminates the whole
                        // generation with a 500 and zero recovery path.
                        // E2E 09-10 repro: 4B guess-wrong oldString → hard 500.
                        logger.warning(
                            "FM tool '\(toolName)' failed — surfacing to model: \(error)")
                        return "[tool_error: \(error.localizedDescription)]"
                    }
                }
            )
            result.append(proxy)
        }
        return result
    }

    /// Try to construct a GenerationSchema from JSON. Returns nil when the
    /// schema shape is incompatible (FM will refuse the tool; that is
    /// worse than no tool, unlike the old fake-empty-schema fallback).
    private static func tryToBuildSchema(
        from json: [String: any Sendable],
        name: String,
        logger: Logging.Logger
    ) -> FoundationModels.GenerationSchema? {
        // GenerationSchema 的 Codable
        // 是 canonical 形状（必须带 "x-order"/"title"），OpenAI 风格 JSON
        // （"type":"object","properties":...）直接 decode 必 keyNotFound。
        // 正路 = SDK 公开的 DynamicGenerationSchema 树 → GenerationSchema(root:deps:)。
        // `json` is always `[String: any Sendable]`; covariant conversion to `[String: Any]`.
        let dict: [String: Any] = json
        if let dynamic = Self.makeDynamicSchema(from: dict, name: name) {
            if let schema = try? FoundationModels.GenerationSchema(
                root: dynamic, dependencies: []
            ) {
                return schema
            }
        }
        // 兜底：输入若已是 canonical 形状（含 "x-order"），保留原 decode 路。
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
            let schema = try? JSONDecoder().decode(
                FoundationModels.GenerationSchema.self, from: data
            )
        {
            return schema
        }
        logger.warning(
            "FMToolProxy: schema conversion failed for \(name) — tool skipped")
        return nil
    }

    /// OpenAI/JSON-Schema 风格 dict → DynamicGenerationSchema 树。
    /// 递归处理 type/properties/required/items/enum，覆盖 ocoreai 21 内置工具的
    /// 全部实际形状（string/integer/number/boolean/array<scalar>/array<object>）。
    static func makeDynamicSchema(
        from schema: [String: Any],
        name: String
    ) -> FoundationModels.DynamicGenerationSchema? {
        let type = schema["type"] as? String ?? "object"

        // 标量映射。Generable 原生类型
        switch type {
        case "string":
            return FoundationModels.DynamicGenerationSchema(type: String.self, guides: [])
        case "integer", "int64", "int32":
            return FoundationModels.DynamicGenerationSchema(type: Int.self, guides: [])
        case "number", "float", "double":
            return FoundationModels.DynamicGenerationSchema(type: Double.self, guides: [])
        case "boolean":
            return FoundationModels.DynamicGenerationSchema(type: Bool.self, guides: [])
        default:
            break
        }

        if type == "array" {
            let itemSchema = (schema["items"] as? [String: Any]) ?? ["type": "string"]
            guard
                let itemDynamic = makeDynamicSchema(
                    from: itemSchema, name: "\(name).items"
                )
            else { return nil }
            return FoundationModels.DynamicGenerationSchema(arrayOf: itemDynamic)
        }

        if type == "object" {
            let props = (schema["properties"] as? [String: [String: Any]]) ?? [:]
            let required = Set(schema["required"] as? [String] ?? [])
            var dynamicProps: [FoundationModels.DynamicGenerationSchema.Property] = []
            for (propName, propSchema) in props {
                guard
                    let child = makeDynamicSchema(
                        from: propSchema, name: "\(name).\(propName)"
                    )
                else { return nil }
                dynamicProps.append(
                    FoundationModels.DynamicGenerationSchema.Property(
                        name: propName,
                        description: propSchema["description"] as? String,
                        schema: child,
                        isOptional: !required.contains(propName)
                    )
                )
            }
            return FoundationModels.DynamicGenerationSchema(
                name: name,
                description: schema["description"] as? String,
                properties: dynamicProps
            )
        }

        // 不认识的类型（enum/object-const 等）→ 降级 string 而非整体放弃
        return FoundationModels.DynamicGenerationSchema(type: String.self, guides: [])
    }
}

// MARK: - Transcript helpers

@available(macOS 27.0, iOS 27.0, *)
enum FMTranscriptHelpers {
    // Transcript.Prompt takes [Transcript.Segment]. Distinct from FoundationModels.Prompt (PromptRepresentable)
    typealias TMEntry = FoundationModels.Transcript.Entry
    typealias TMSegment = FoundationModels.Transcript.Segment
    typealias TTPrompt = FoundationModels.Transcript.Prompt

    /// Build a transcript.instructions entry with system instructions + tool definitions.
    static func instructionsEntry(
        systemInstructions: String?,
        tools: [any FoundationModels.Tool]?
    ) -> TMEntry? {
        guard let instr = systemInstructions, !instr.isEmpty else { return nil }
        let toolDefArray: [FoundationModels.Transcript.ToolDefinition]
        if let tools {
            toolDefArray = tools.map { FoundationModels.Transcript.ToolDefinition(tool: $0) }
        } else {
            toolDefArray = []
        }
        return TMEntry.instructions(
            FoundationModels.Transcript.Instructions(
                segments: [
                    TMSegment.text(FoundationModels.Transcript.TextSegment(content: instr))
                ],
                toolDefinitions: toolDefArray
            )
        )
    }

    /// Convert Chat.Message (MLXLMCommon) to transcript prompt/response entries.
    /// Handles text + image attachments.
    static func chatMessageEntries(
        from messages: [MLXLMCommon.Chat.Message]
    ) -> [TMEntry] {
        var entries: [TMEntry] = []

        for msg in messages {
            switch msg.role {
            case .user:
                var segments: [TMSegment] = []
                if !msg.content.isEmpty {
                    segments.append(
                        .text(FoundationModels.Transcript.TextSegment(content: msg.content)))
                }
                // NOTE: Transcript path carries text only. Transcript.ImageAttachment has
                // no public initializer (opaque SDK type), so image segments cannot be
                // constructed here. An SDK API-surface constraint, not a pending task.
                // Core value (tools/reasoning/sampling) is fully unlocked without images.
                _ = msg.images  // avoid unused warning
                if !segments.isEmpty {
                    entries.append(
                        TMEntry.prompt(
                            TTPrompt(segments: segments)
                        ))
                }
            case .assistant:
                if !msg.content.isEmpty {
                    entries.append(
                        TMEntry.response(
                            FoundationModels.Transcript.Response(segments: [
                                TMSegment.text(
                                    FoundationModels.Transcript.TextSegment(content: msg.content))
                            ])
                        ))
                }
            default:
                break
            }
        }

        return entries
    }

    /// Extract the primary user prompt text from the last user message in the array.
    /// Used by the FM path to pass actual user input instead of an empty string.
    static func lastUserPromptText(from messages: [MLXLMCommon.Chat.Message]) -> String {
        for msg in messages.reversed() {
            if msg.role == .user && !msg.content.isEmpty {
                return msg.content
            }
        }
        return " "  // fallback: non-empty placeholder for FM SDK safety
    }

    /// Build the full transcript from instructions + message history.
    static func build(
        systemInstructions: String?,
        messages: [MLXLMCommon.Chat.Message],
        tools: [any FoundationModels.Tool]?
    ) -> FoundationModels.Transcript {
        var entries: [TMEntry] = []
        if let instrEntry = instructionsEntry(
            systemInstructions: systemInstructions,
            tools: tools
        ) {
            entries.append(instrEntry)
        }
        entries.append(contentsOf: chatMessageEntries(from: messages))
        return FoundationModels.Transcript(entries: entries)
    }
}

// MARK: - FM Session Error Classifier

/// Classify a `LanguageModelSession` throw into the human/UI-facing error
/// message.
///
/// Context exhaustion is the ONLY case that gets a bespoke surface,
/// "start a fresh conversation", for parity with the non-FM path's
/// `AppError.contextWindowExhausted(postTokens:cap:)` (OpenAIModels.swift).
/// The SDK payload (`ContextSizeExceeded { contextSize, tokenCount }`)
/// carries the real numbers, so both are surfaced instead of a bare
/// `localizedDescription` that would loop the user into a pointless retry.
///
/// Every other throw, `rateLimited`, `refusal`, `timeout`, the
/// `unsupported*` family, and any non-FM error. Surfaces its
/// `localizedDescription` verbatim. Isolated here (not inlined in the catch
/// site) so the classification is unit-testable against real
/// `LanguageModelError` values instead of a `count > N` smoke check.
@available(macOS 27.0, iOS 27.0, *)
enum FMErrorClassifier {
    static func message(for error: Error) -> String {
        if let fmError = error as? FoundationModels.LanguageModelError,
            case .contextSizeExceeded(let detail) = fmError
        {
            return "Context window exhausted: \(detail.tokenCount) tokens "
                + "vs context \(detail.contextSize) — start a fresh conversation"
        }
        return error.localizedDescription
    }
}

// MARK: - FM option resolver

/// Pure option-decision resolvers extracted verbatim from
/// `runInferenceBody`'s macOS-27 FM bridge, so the giant body keeps only
/// control flow while the SDK-API mapping decisions live in one named,
/// reviewable place. Byte-identical behavior: same inputs → same outputs.
/// Compiled only under the FoundationModelsIntegration trait + SDK ≥27
/// (same umbrella as FMToolProxy / FMTranscriptHelpers above).
@available(macOS 27.0, iOS 27.0, *)
enum FMOptionResolver {
    /// GenerationOptions.SamplingMode resolution.
    /// SDK SamplingMode factory methods (static, not init):
    ///   .greedy, .random(top:seed:), .random(probabilityThreshold:seed:)
    static func samplingMode(
        from sampling: SamplingConfiguration
    ) -> GenerationOptions.SamplingMode? {
        if sampling.mode == .greedy {
            .greedy
        } else if let topK = sampling.topK, sampling.mode != .default {
            .random(top: topK, seed: sampling.seed.map { UInt64($0) })
        } else if let topP = sampling.topP, sampling.mode != .default {
            .random(probabilityThreshold: topP, seed: sampling.seed.map { UInt64($0) })
        } else {
            nil
        }
    }

    /// Tool-calling mode resolution. Mode must match actual tool state.
    /// Using .allowed when no tools exist causes FM SDK to inject tool-calling
    /// template markers into the prompt. Triggering spurious tool responses
    /// from models that don't actually know tools. Use .disallowed when empty.
    /// Upstream ToolCallingModeResolution supports .allowed / .required / .disallowed.
    /// .required enables think-then-call reasoning phase before tool dispatch.
    static func toolCallingMode(
        toolsPresent: Bool,
        explicitToolChoice: String?
    ) -> FoundationModels.GenerationOptions.ToolCallingMode {
        guard toolsPresent else {
            // No tools. Force .disallowed regardless of user preference
            return .disallowed
        }
        // Tools available. Resolve mode from explicit option or default to .allowed
        switch explicitToolChoice?.lowercased() {
        case "required": return .required
        case "disallowed": return .disallowed
        default: return .allowed
        }
    }

    /// ContextOptions: reasoning level resolution.
    /// SDK ReasoningLevel: .light, .moderate, .deep, .custom(String)
    /// Upstream Executor.respond() routing: thinkingEnabled() maps
    /// .light/.moderate/.deep → true; .custom("no_think") → false.
    /// When user provides explicit reasoningLevel, honor it.
    /// When only boolean reasoning toggle, default to .deep.
    static func contextOptions(
        explicitReasoningLevel: String?,
        enableReasoning: Bool?,
        log: Logging.Logger
    ) -> ContextOptions {
        if let levelStr = explicitReasoningLevel {
            switch levelStr.lowercased() {
            case "light":
                log.info("Reasoning level: .light")
                return ContextOptions(reasoningLevel: .light)
            case "moderate":
                log.info("Reasoning level: .moderate")
                return ContextOptions(reasoningLevel: .moderate)
            case "deep":
                log.info("Reasoning level: .deep")
                return ContextOptions(reasoningLevel: .deep)
            default:
                if enableReasoning == true {
                    return ContextOptions(reasoningLevel: .deep)
                } else {
                    return ContextOptions()
                }
            }
        } else if enableReasoning == true {
            // Legacy boolean path. Defaults to .deep for alignment
            log.info("Reasoning enabled via ContextOptions.reasoningLevel=.deep")
            return ContextOptions(reasoningLevel: .deep)
        } else {
            return ContextOptions()
        }
    }

    /// Guided-generation schema resolution: grammarSchema (standard JSON Schema)
    /// → FoundationModels.GenerationSchema via the DynamicGenerationSchema tree
    /// (same route as FMToolProxy. GenerationSchema's Codable is the canonical
    /// shape with x-order/title, so a plain JSON Schema must NOT be decoded).
    /// A structural tag carries no or-format here, so this lane takes its answer arm
    /// while the native template routes calls — the answer-only form sglang gives its
    /// response-template detectors.
    /// Returns nil when absent or malformed (caller falls back to unguided).
    static func guidedSchema(
        from grammarSchema: String?
    ) -> FoundationModels.GenerationSchema? {
        (try? {
            guard
                let schemaJSON = grammarSchema.flatMap({
                    GrammarSchemaSource(serialized: $0).callerAnswerSchema
                }),
                let data = schemaJSON.data(using: .utf8),
                let dict = try JSONSerialization.jsonObject(with: data)
                    as? [String: Any]
            else { return nil as FoundationModels.GenerationSchema? }
            guard
                let dynamic = FMToolProxy.makeDynamicSchema(
                    from: dict, name: "guided"
                )
            else { return nil }
            return try FoundationModels.GenerationSchema(
                root: dynamic, dependencies: [])
        }()) ?? nil
    }
}

#endif  // FoundationModelsIntegration
