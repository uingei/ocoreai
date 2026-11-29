// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// `usage` 旁边的 `metrics` 时长字段(`TurnTimingMetrics`)的 wire 形状与接线门禁。
///
/// 立起它的实测事实(`docs/agent/open-items.md`,11-29):同一台机器同一 prompt,前缀缓存
/// 命中与否让 TTFT 相差 13×(1.89 s vs 0.14 s),而 `usage` 只说 token 数,预算本地一轮
/// 的 harness 没有任何可预算的时长字段(42 次 permission-classifier 超时的一条 transcript)。
/// 形状取 vllm 的同座字段(`completion/serving.py:651-681`,11-30 重读):旁挂、按Instant
/// 缺席省略、永不估计。
///
/// 钉住的形状(纯 Codable,不依赖 EnginePool):
///   - 值存在 → 键名是 vllm 方言的 `time_to_first_token_ms` / `turn_duration_ms`,值精确。
///   - 观测不到的 Instant → 整键消失(omit, never estimate、`prompt_tokens_details` 同规则);
///     非流式 lane 没有首 token Instant,所以它只发 `turn_duration_ms`。
///   - `metrics` 为 nil → 响应里连 `"metrics"` 键都没有,不发空对象。
///   - 毫秒落 0.1 网格:比这个数的含义更细的精度不许上线。
///   - 一次测量、两个读者:流式面 usage chunk 与 `/metrics` 直方图读同一个 `inferenceDurationMs`;
///     出现第二个测量点即两个数对一轮,scan 变红(含自设命中数下限)。

import Foundation
import Testing

@testable import ocoreai

@Suite("TurnTimingMetrics — usage 旁的时长 (pure Codable + wiring scan)")
struct TurnTimingMetricsTests {

    private func encode(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @Test("只有 turn_duration_ms 时,time_to_first_token_ms 整键省略(非流式面的构造)")
    func nonStreamShapeOmitsTheUnobservedInstant() throws {
        let body = try encode(TurnTimingMetrics(turnDurationMs: 1234.5))
        #expect(body.contains(#""turn_duration_ms":1234.5"#))
        #expect(!body.contains("time_to_first_token_ms"))
    }

    @Test("两个 Instant 都被观测时,键名是 vllm 方言且值精确")
    func bothFieldsEncodeWithVllmNames() throws {
        let body = try encode(
            TurnTimingMetrics(timeToFirstTokenMs: 88.2, turnDurationMs: 1400.0))
        #expect(body.contains(#""time_to_first_token_ms":88.2"#))
        #expect(body.contains(#""turn_duration_ms":1400"#))
    }

    @Test("毫秒落 0.1 网格:更细的 Instant 精度不许以假精度上线")
    func roundingSitsOnTheTenthGrid() {
        #expect(TurnTimingMetrics.rounded(1.234) == 1.2)
        #expect(TurnTimingMetrics.rounded(0.04) == 0.0)
        #expect(TurnTimingMetrics.rounded(1000.0) == 1000.0)
        #expect(TurnTimingMetrics.rounded(99.96) == 100.0)
    }

    @Test("非流式响应:metrics 嵌套在 usage 旁边,TTFT 键不在其中;nil 时无 metrics 键")
    func nonStreamResponseCarriesDurationOnly() throws {
        let completion = ChatCompletion(
            id: "req-x", created: 1, model: "m",
            choices: [
                CompletionChoice(message: AssistantMessage(content: "ok"), finishReason: "stop")
            ],
            usage: Usage(input: 10, output: 2),
            audioInput: nil,
            metrics: TurnTimingMetrics(turnDurationMs: 7.5))
        let body = try encode(completion)
        #expect(body.contains(#""metrics":{"turn_duration_ms":7.5}"#))
        #expect(!body.contains("time_to_first_token_ms"))

        let bare = ChatCompletion(
            id: "req-y", created: 1, model: "m",
            choices: [
                CompletionChoice(message: AssistantMessage(content: "ok"), finishReason: "stop")
            ],
            usage: Usage(input: 10, output: 2), audioInput: nil)
        let bareBody = try encode(bare)
        #expect(!bareBody.contains("\"metrics\""))
    }

    @Test("流式 usage chunk:metrics 与 usage 同 chunk 出现且值精确")
    func usageChunkCarriesTimingBesideUsage() throws {
        let chunk = ChatCompletionChunk(
            id: "req-z", created: 1, model: "m", choices: [],
            usage: Usage(input: 10, output: 2),
            metrics: TurnTimingMetrics(timeToFirstTokenMs: 12.3, turnDurationMs: 45.6))
        let body = try encode(chunk)
        // 逐键断言:JSONEncoder 的键序不是契约(Darwin 实测逆序声明序输出)。
        #expect(body.contains(#""usage":"#))
        #expect(body.contains(#""time_to_first_token_ms":12.3"#))
        #expect(body.contains(#""turn_duration_ms":45.6"#))
    }

    /// 一次测量、两个读者(「count and engine read one number」的同一规则):流式面的时长只在
    /// 结算处量一次,usage chunk 与 `observeInferenceDuration` 读同一个数。第二个测量点出现,
    /// 等于同一轮出现两个墙钟数,histogram 与 wire 就会各说各话。命中数自设下限:
    /// `startTime.duration(to: ContinuousClock.now)` 恰 2(非流式一处、流式一处),TTFT 测量恰 1。
    @Test("ChatHandler 只有一处墙钟测量被两个读者共享(scan 自钉命中数)")
    func oneMeasurementTwoReaders() throws {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var source: String?
        while source == nil {
            let candidate = dir.appendingPathComponent("Sources/ocoreai/Handlers/ChatHandler.swift")
            if FileManager.default.fileExists(atPath: candidate.path) {
                source = try String(contentsOf: candidate, encoding: .utf8)
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        guard let source else {
            Issue.record("找不到 Sources/ocoreai/Handlers/ChatHandler.swift")
            return
        }

        func count(_ needle: String) -> Int {
            source.components(separatedBy: needle).count - 1
        }
        #expect(count("startTime.duration(to: ContinuousClock.now)") == 2)
        #expect(count("startTime.duration(to: ttfbTimeVal)") == 1)
        // usage chunk 读结算处的数,直方图也读它;任何一个改回自测即红。
        #expect(count("turnDurationMs: TurnTimingMetrics.rounded(inferenceDurationMs)") == 1)
        #expect(count("ms: inferenceDurationMs,") == 1)
        // 非流式面唯一的填点是响应组装处。
        #expect(count("TurnTimingMetrics(turnDurationMs:") == 1)
    }
}
