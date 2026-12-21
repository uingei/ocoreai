// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
// coreai-models #640 ported: a numeric literal past the Double range (e.g. -9.9e999)
// parses to an infinity NSNumber, and JSONSerialization.data(withJSONObject:) raises
// an Objective-C exception on inf/NaN — `try?` cannot catch it, the process aborts.
// Reachable from model output alone: any tool call with an oversized float argument
// on the CoreAI lane would kill the whole server. Such values are kept as strings;
// the call survives to a schema rejection instead.

import Foundation
import Testing

@testable import ocoreai

@Suite("ToolCallParser — out-of-range floats stay parseable (#640)")
struct ToolCallFloatOverflowTests {

    private func parse(arguments: String) -> [ToolCallParser.Event] {
        var p = ToolCallParser()
        var out: [ToolCallParser.Event] = []
        let json = "{\"name\":\"configure\",\"arguments\":\(arguments)}"
        out += p.consume("\u{8958}")
        out += p.consume(json)
        out += p.consume("\u{8959}")
        out += p.flush()
        return out
    }

    @Test("out-of-range decimal survives as a string, call not lost")
    func outOfRangeStaysString() throws {
        let events = parse(arguments: #"{"big":-9.9e999,"ok":1}"#)
        guard
            case .toolCall(_, let name, let argsJSON)? = events.first(where: {
                if case .toolCall = $0 { return true }
                return false
            })
        else {
            Issue.record("expected the tool call to survive, got \(events)")
            return
        }
        #expect(name == "configure")
        let argsData = try #require(argsJSON.data(using: .utf8))
        let args = try #require(
            JSONSerialization.jsonObject(with: argsData) as? [String: Any])
        #expect(args["big"] as? String == "-inf")
        #expect((args["ok"] as? NSNumber)?.intValue == 1)
    }

    @Test("finite arguments are untouched")
    func finiteArgumentsUntouched() throws {
        let events = parse(arguments: #"{"ratio":0.5}"#)
        guard
            case .toolCall(_, _, let argsJSON)? = events.first(where: {
                if case .toolCall = $0 { return true }
                return false
            })
        else {
            Issue.record("expected a tool call")
            return
        }
        let argsData = try #require(argsJSON.data(using: .utf8))
        let args = try #require(
            JSONSerialization.jsonObject(with: argsData) as? [String: Any])
        #expect((args["ratio"] as? NSNumber)?.doubleValue == 0.5)
    }
}
