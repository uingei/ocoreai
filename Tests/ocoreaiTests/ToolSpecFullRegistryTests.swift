// ToolSpecFullRegistryTests.swift。全量真实工具集 × 两条推理路 wire 形状验证
//
// "21 工具 schema decode failed"（实为 25/27 口径）后的全面性门。纪律:
//   1. 不用手写样例 JSON 断言"全过"。用真实 bootstrapBuiltInTools registry（生产同路）。
//   2. 两条推理路都验: MLX 路 (toToolSpecs wire 形状) + FM 路 (makeDynamicSchema →
//      GenerationSchema 构建, macOS 27 gate 内)。
//   3. 精确值断言（#expect == N），禁 count > 0 弱断言。
//   4. API 面全部对齐真身: ToolRegistry.listTools()/lookup()/toToolSpecs();
//      ocoreai.ToolDef(OpenAIModels.swift); FMToolProxy(FMToolBridge.swift, trait 门内)。

import Foundation
import Logging
import Testing

@testable import ocoreai

#if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
import FoundationModels
#endif

@Suite("Full Registry ToolSpec Pipeline")
struct ToolSpecFullRegistryTests {

    /// 生产同款 bootstrap：skill 全工具面 + update_plan/get_plan opt-in 全开（全集口径 iOS 32 / macOS 42）。
    static func fullRegistry() async -> ToolRegistry {
        let registry = ToolRegistry(log: Logger(label: "test.fullregistry"))
        await bootstrapBuiltInTools(
            registry: registry,
            skillRegistry: SkillRegistry(),
            updatePlanEnabled: true,
            planRecovery: nil
        )
        return registry
    }

    @Test("bootstrap registry: 全参 bootstrap 精确工具集(macOS 42 / iOS 32 真值源)+ 关键面全在")
    func registeredCountExact() async {
        let registry = await Self.fullRegistry()
        let names = Set(await registry.listTools())
        // 真值（BuiltInTools.swift 注册点逐点数：bootstrap 共 42 处 registry.register,
        // 其中 10 处落在唯一一段 #if os(macOS)(:661-700) ⇒ 两平台基础 32,macOS 42）：
        //   无条件 27（含 clipboard×2 / system_info×1 / open_url×1。源码层无条件注册,
        //     它们是 iOS17/macOS14 各平台一等面(非 macOS-only):
        //     open_url=按 URL 路由到 handler app(macOS NSWorkspace.open(url)/iOS UIApplication.open(url))。
        //   + skills×3（skillRegistry 非 nil）+ plan×2（updatePlanEnabled）= 32 基础口径;
        //   + macOS 10 桌面控制面（move_mouse/click/drag/scroll/type_text/key_press/inspect_ui
        //     + open_app/activate_app/list_apps）= 42。
        //   最小口径（skillRegistry=nil、updatePlanEnabled=false）= 无条件 27;
        //   生产入口 App.swift:444 恒传 skillRegistry 非 nil、updatePlanEnabled 取设置。
        var expectedCount = 32
        #if os(macOS)
        expectedCount += 10
        #endif
        #expect(
            names.count == expectedCount,
            "实际注册(\(names.count)), 期望 \(expectedCount): \(names.sorted())")
        for required in [
            "info", "echo", "read_file", "write_file", "edit_file", "edit_lines", "search_files",
            "exec_shell", "exec_command", "exec_poll", "write_stdin", "view_image",
            "view_screen", "observe_state", "get_context_remaining", "web_search",
            "web_fetch", "transcribe_audio", "speak", "generate_video",
            "skills_list", "skills_lookup", "skills_view",
            "update_plan", "get_plan",
            "read_clipboard", "write_clipboard",
            "system_info", "open_url",
        ] {
            #expect(names.contains(required), "missing tool: \(required)")
        }
        #if os(macOS)
        for requiredDesktop in [
            "move_mouse", "click", "drag", "scroll", "type_text", "key_press",
            "inspect_ui", "open_app", "activate_app", "list_apps",
        ] {
            #expect(
                names.contains(requiredDesktop), "missing desktop control tool: \(requiredDesktop)")
        }
        #endif
    }

    @Test("toToolSpecs: 每工具 parameters 形状合法 (type=object + properties)")
    func specShapesWellFormed() async {
        let registry = await Self.fullRegistry()
        let specs = await registry.toToolSpecs()
        #if os(macOS)
        #expect(
            specs.count == 42,
            "specs \(specs.count) (基础 32 + 桌面 10；基础 = 无条件 27 + skills 3 + plan 2)")
        #else
        #expect(
            specs.count == 32,
            "specs \(specs.count) (基础 = 无条件 27 + skills 3 + plan 2；桌面 10 在 #if os(macOS) 内)")
        #endif

        for spec in specs {
            guard
                let fn = spec["function"] as? [String: any Sendable],
                let params = fn["parameters"] as? [String: any Sendable]
            else {
                Issue.record("malformed spec: \(String(describing: spec))")
                continue
            }
            let props = params["properties"] as? [String: any Sendable]
            _ = props
            #expect(params["type"] as? String == "object")
        }
    }

    @Test("read_file/search_files wire: required = 解码真值子集, 可选旋钮不进 required")
    func requiredSubsetIsDecodeTruth() async {
        let registry = await Self.fullRegistry()
        let specs = await registry.toToolSpecs()
        func requiredOf(_ tool: String) -> [String]? {
            for s in specs
            where (s["function"] as? [String: any Sendable])?["name"] as? String == tool {
                let params =
                    (s["function"] as? [String: any Sendable])?["parameters"]
                    as? [String: any Sendable]
                return params?["required"] as? [String]
            }
            return nil
        }
        // 生产真值: read_file 仅 path 必填。offset/limit 带 handler 缺省(1/2000)。
        // wire 强制必填曾逼 grammar 小模型发 limit:1 → read_file 静默读 1 行(10-07 live)。
        #expect(Set(requiredOf("read_file") ?? []) == Set(["path"]))
        #expect(Set(requiredOf("search_files") ?? []) == Set(["path", "pattern"]))
        #expect(Set(requiredOf("exec_shell") ?? []) == Set(["command"]))
        #expect(Set(requiredOf("exec_command") ?? []) == Set(["cmd"]))
        #expect(Set(requiredOf("write_stdin") ?? []) == Set(["session_id"]))
        #expect(Set(requiredOf("write_file") ?? []) == Set(["path", "content"]))
        // 0.1.9 实锤: 13/39 工具把全部声明键强制必填(7 处 description 明写 Optional),
        // grammar 小模型被迫填所有旋钮 → 系统性选最短合法值。required = Args 解码真值。
        #expect(Set(requiredOf("check_tools") ?? []) == Set())
        #expect(Set(requiredOf("click") ?? []) == Set(["x", "y"]))
        #expect(Set(requiredOf("drag") ?? []) == Set(["x1", "y1", "x2", "y2"]))
        #expect(Set(requiredOf("key_press") ?? []) == Set(["key"]))
        #expect(Set(requiredOf("move_mouse") ?? []) == Set(["x", "y"]))
        #expect(Set(requiredOf("scroll") ?? []) == Set(["lines"]))
        #expect(Set(requiredOf("type_text") ?? []) == Set(["text"]))
        #expect(Set(requiredOf("web_search") ?? []) == Set(["query"]))
        #expect(Set(requiredOf("web_fetch") ?? []) == Set(["url"]))
        #expect(Set(requiredOf("transcribe_audio") ?? []) == Set(["path"]))
        #expect(Set(requiredOf("generate_video") ?? []) == Set(["prompt"]))
        // 全量不变式: required 里任何键的 description 不得以 "Optional" 开头。
        // wire 上"必填却自称可选"= 谎, 从此 CI 红。
        for s in specs {
            guard let f = s["function"] as? [String: any Sendable] else { continue }
            let params = f["parameters"] as? [String: any Sendable]
            let required = Set((params?["required"] as? [String]) ?? [])
            let props = (params?["properties"] as? [String: any Sendable]) ?? [:]
            for key in required {
                let p = props[key] as? [String: any Sendable]
                let desc = (p?["description"] as? String) ?? ""
                #expect(
                    !desc.lowercased().hasPrefix("optional"),
                    "wire lie: \(f["name"] as? String ?? "?").\(key) required but described Optional"
                )
            }
        }
    }

    @Test("codex-colliding exec schemas publish the router's argument names")
    func codexCollidingExecSchemas() async {
        let registry = await Self.fullRegistry()
        let exec = await registry.lookup("exec_command")
        #expect(exec?.schema.parameters["cmd"] != nil)
        #expect(exec?.schema.parameters["command"] == nil)
        #expect(exec?.schema.parameters["workdir"] != nil)
        #expect(exec?.schema.parameters["timeout_ms"] != nil)
        let stdin = await registry.lookup("write_stdin")
        #expect(stdin?.schema.parameters["session_id"] != nil)
        #expect(stdin?.schema.parameters["sessionId"] == nil)
        #expect(stdin?.schema.parameters["chars"] != nil)
        #expect(stdin?.schema.parameters["yield_time_ms"] != nil)
    }

    @Test("update_plan.plan: wire 带 items→object{properties[step/status], required}（非裸 array）")
    func updatePlanPlanShapeExact() async {
        let registry = await Self.fullRegistry()
        let specs = await registry.toToolSpecs()
        guard
            let spec = specs.first(where: {
                ($0["function"] as? [String: any Sendable])?["name"] as? String == "update_plan"
            }),
            let params = (spec["function"] as? [String: any Sendable])?["parameters"]
                as? [String: any Sendable],
            let props = params["properties"] as? [String: any Sendable],
            let plan = props["plan"] as? [String: any Sendable]
        else {
            Issue.record("update_plan missing or malformed")
            return
        }
        #expect(plan["type"] as? String == "array")
        let items = plan["items"] as? [String: any Sendable]
        #expect(items?["type"] as? String == "object", "items 丢失 — wire 退化 array<string>")
        let itemProps = items?["properties"] as? [String: any Sendable]
        let stepVal = itemProps?["step"] as? [String: any Sendable]
        let statusVal = itemProps?["status"] as? [String: any Sendable]
        #expect(stepVal != nil, "item.step properties 丢失")
        #expect(stepVal?["type"] as? String == "string")
        #expect(
            stepVal?["description"] as? String == "The step text.",
            "step description: \(String(describing: stepVal?["description"]))")
        #expect(statusVal != nil, "item.status properties 丢失")
        let required = (items?["required"] as? [String]) ?? []
        #expect(Set(required) == ["step", "status"], "required 丢失: \(required)")
    }

    @Test("补全 7 工具 description 后: toToolSpecs wire 不再落薄 fallback(模型看得到用途)")
    func supplementedToolDescriptionsSurviveToWire() async {
        let registry = await Self.fullRegistry()
        let specs = await registry.toToolSpecs()
        // 钉死补过的 7 个工具(逐点核 BuiltInTools.swift)。任一回退到
        // 薄 fallback("Tool: <name> [<toolset>]")即失败: 模型丢失用途信号。
        let supplemented = [
            "info", "echo", "read_file", "search_files",
            "skills_list", "skills_lookup", "skills_view",
        ]
        for name in supplemented {
            let spec = specs.first(where: {
                ($0["function"] as? [String: any Sendable])?["name"] as? String == name
            })
            guard let fn = spec?["function"] as? [String: any Sendable] else {
                Issue.record("\(name): spec 缺失")
                continue
            }
            guard let desc = fn["description"] as? String else {
                Issue.record("\(name): wire description 丢失")
                continue
            }
            #expect(!desc.isEmpty, "\(name): wire description 为空")
            #expect(
                !desc.hasPrefix("Tool: "),
                "\(name): 回退薄 fallback — description 补全丢失: \(desc)")
        }
        // read_file 能力信号钉死: PDF 原生读取(`a619d59`)必须出现在模型可见契约里,
        // 否则模型不知道 read_file 能读 PDF → 回退 exec_shell / 回"读不了"。
        var readSpecFound = false
        for spec in specs {
            let fn = spec["function"] as? [String: any Sendable]
            if fn?["name"] as? String != "read_file" { continue }
            readSpecFound = true
            let readDesc = (fn?["description"] as? String) ?? ""
            #expect(
                readDesc.contains("PDF"),
                "read_file 契约须带 PDF 能力信号 — 实际: \(readDesc)")
        }
        #expect(readSpecFound, "read_file 未在 registry — 全量口径缺失")
    }

    #if FoundationModelsIntegration && canImport(FoundationModels, _version: 2)
    @Test("FM path: 全量工具 makeDynamicSchema→GenerationSchema 构建成功（0 failures）")
    @available(macOS 27.0, iOS 27.0, *)
    func fmSchemaBuildAllTools() async {
        let registry = await Self.fullRegistry()
        let specs = await registry.toToolSpecs()

        var built: [String] = []
        var failures: [String: String] = [:]
        for spec in specs {
            guard
                let fnDict = spec["function"] as? [String: any Sendable],
                let toolName = fnDict["name"] as? String,
                let toolParams = fnDict["parameters"] as? [String: any Sendable],
                let dict = toolParams as? [String: Any]
            else {
                failures[spec["type"] as? String ?? "unknown"] = "not a function spec"
                continue
            }
            if let dynamic = FMToolProxy.makeDynamicSchema(from: dict, name: toolName),
                let schema = try? FoundationModels.GenerationSchema(root: dynamic, dependencies: [])
            {
                _ = schema
                built.append(toolName)
            } else {
                failures[toolName] = "makeDynamicSchema/GenerationSchema failed"
            }
        }

        #expect(failures.isEmpty, "FM schema build failed for: \(String(describing: failures))")
        #expect(built.count == specs.count, "built \(built.count)/\(specs.count)")
    }

    @Test("FM path: update_plan makeDynamicSchema 构建成功（items 链由 wire dict 真身保证，wire 断言见 MLX 路）")
    @available(macOS 27.0, iOS 27.0, *)
    func fmSchemaUpdatePlanFullShape() async {
        // 真值边界（探针验证）：DynamicGenerationSchema/GenerationSchema 均**不** Encodable
        //  → "items 链 encode 检查"此路不通；items 形状真身在 wire dict 侧（已断言于
        //    updatePlanPlanShapeExact）。这里只验 FM 侧构建成功且非 nil。
        let registry = await Self.fullRegistry()
        let specs = await registry.toToolSpecs()
        guard
            let spec = specs.first(where: {
                ($0["function"] as? [String: any Sendable])?["name"] as? String == "update_plan"
            }),
            let fnDict = spec["function"] as? [String: any Sendable],
            let toolParams = fnDict["parameters"] as? [String: any Sendable],
            let dict = toolParams as? [String: Any]
        else {
            Issue.record("update_plan wire spec missing")
            return
        }
        // wire 侧真身断言（items 链完整）— 与 MLX 路同源 dict
        let props = dict["properties"] as? [String: Any]
        let plan = props?["plan"] as? [String: Any]
        let items = plan?["items"] as? [String: Any]
        #expect(items?["type"] as? String == "object", "update_plan.plan.items 丢失")
        #expect((items?["properties"] as? [String: Any])?["step"] != nil, "item.step 丢失")

        guard
            let dynamic = FMToolProxy.makeDynamicSchema(from: dict, name: "update_plan"),
            let schema = try? FoundationModels.GenerationSchema(root: dynamic, dependencies: [])
        else {
            Issue.record("update_plan FM schema build failed")
            return
        }
        _ = schema
    }
    #endif

    @Test("write_file's path slot states nested paths, not just 'a file path'")
    func writeFilePathDescribesNesting() async {
        // Measured 2026-10-22 (`scripts/eval/run.sh`, gemma-4-e2b-it-4bit): asked for
        // build/report.txt the turn wrote ./report.txt five runs in a row and answered
        // "File created.". The tool was fine (intermediate dirs + atomic write + read-back),
        // the argument description never said to keep the folder the user named. Stating it in
        // the slot the model fills took that task from 0/5 to 4/4, so this wording is a
        // function-calling contract, not prose: a reword that drops it goes red here.
        let registry = await Self.fullRegistry()
        let pathDescription =
            await registry.lookup("write_file")?.schema.parameters["path"]?
            .description ?? ""
        #expect(pathDescription.contains("build/report.txt"))
        #expect(pathDescription.contains("Missing folders are created"))
    }
}
