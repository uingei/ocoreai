// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Why a gate here: `POST /v1/multimodal/capture` points this box's camera, microphone and
/// screen at a wire caller, and the 12-03 ruling put the user's off-toggle on that path
/// with a named refusal. The toggle is intent about exposing the sensors; a wire capture
/// may not reach a service while it is off. The refusal speaks the face's own dialect
/// (200 + `success: false`, inheriting `no-store` from `captureWireResponse`), and its
/// recovery names the toggle's set/get home.
///
/// The scan arm floors itself: a gate or either seat gone leaves the slice empty, which
/// is a red, not a vacuous pass.

import Foundation
import Testing

@testable import ocoreai

private func captureToggleRoot() -> URL {
    var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while root.path != "/",
        !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
    {
        root.deleteLastPathComponent()
    }
    #expect(root.path != "/", "repo root not found from \(#filePath)")
    return root
}

@Suite("capture toggle gate — the wire path owes the user's off-toggle a named refusal")
struct CaptureToggleGateTests {

    @Test("a turned-off channel is refused by name, with the recovery spelled out")
    func turnedOffIsRefusedByName() throws {
        let refusal = try #require(
            captureToggleRefusal(
                channel: "camera", dataType: "image/jpeg", toggleKey: "cameraEnabled",
                toggleEnabled: false))
        #expect(refusal.success == false, "a refusal that reports success is the old defect")
        #expect(refusal.dataType == "image/jpeg")
        #expect(refusal.dataURL == nil)
        let message = try #require(refusal.message)
        #expect(message.contains("camera is turned off"), "the channel is not named: \(message)")
        #expect(
            message.contains("POST /v1/multimodal/status") && message.contains("cameraEnabled"),
            "the recovery does not name the toggle's home: \(message)")
    }

    @Test("every channel's refusal names its own key, so the recovery is never the wrong one")
    func everyChannelNamesItsOwnKey() throws {
        let cases: [(channel: String, key: String, dataType: String)] = [
            ("camera", "cameraEnabled", "image/jpeg"),
            ("microphone", "microphoneEnabled", "audio/caf"),
            ("screen", "screenCaptureEnabled", "image/png"),
        ]
        for testCase in cases {
            let refusal = try #require(
                captureToggleRefusal(
                    channel: testCase.channel, dataType: testCase.dataType,
                    toggleKey: testCase.key, toggleEnabled: false))
            #expect(refusal.message?.contains(testCase.key) == true)
            #expect(refusal.message?.contains(testCase.channel) == true)
        }
    }

    @Test("a turned-on channel passes the toggle seat silently")
    func turnedOnPasses() {
        #expect(
            captureToggleRefusal(
                channel: "microphone", dataType: "audio/caf", toggleKey: "microphoneEnabled",
                toggleEnabled: true) == nil)
    }

    @Test("the shared gate reads the toggle before the permission seat")
    func gateReadsToggleBeforePermission() throws {
        let source = try String(
            contentsOf: captureToggleRoot().appendingPathComponent(
                "Sources/ocoreai/Handlers/MultimodalHandler.swift"),
            encoding: .utf8)
        guard let gateStart = source.range(of: "private func captureGate") else {
            Issue.record("captureGate is gone — the scan's premise died with it")
            return
        }
        guard
            let gateEnd = source[gateStart.upperBound...]
                .range(of: "private func captureFailureNote")
        else {
            Issue.record("captureFailureNote anchor gone — the slice cannot be bounded")
            return
        }
        let gate = String(source[gateStart.upperBound ..< gateEnd.lowerBound])
        guard let toggleSeat = gate.range(of: "captureToggleRefusal("),
            let permissionSeat = gate.range(of: "captureAttempt(")
        else {
            Issue.record("the gate lost one of its two seats — a vacuous slice is not a green")
            return
        }
        #expect(
            toggleSeat.lowerBound < permissionSeat.lowerBound,
            "the permission seat runs before the toggle seat — intent is checked after the OS")
    }
}
