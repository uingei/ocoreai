// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Why a gate here: `POST /v1/multimodal/capture` points this box's camera, microphone and
/// screen at a wire caller, and the 12-03 ruling put per-request loopback discrimination on
/// that face. The peer address is the connection's own, read off the context's channel —
/// never a header — so a key held on another machine is not a caller on this machine. The
/// refusal speaks the face's own dialect (200 + `success: false`, `no-store` inherited),
/// and it precedes body decoding, so a remote caller never reaches the parser either.
///
/// The scan arm floors itself: a gone route or a lost seat reddens instead of passing
/// vacuously.

import Darwin
import Foundation
import NIOCore
import Testing

@testable import ocoreai

private func loopbackRoot() -> URL {
    var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while root.path != "/",
        !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
    {
        root.deleteLastPathComponent()
    }
    #expect(root.path != "/", "repo root not found from \(#filePath)")
    return root
}

private func v4Peer(_ text: String) -> SocketAddress {
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    _ = withUnsafeMutablePointer(to: &addr.sin_addr) { inet_pton(AF_INET, text, $0) }
    return SocketAddress(addr)
}

private func v6Peer(_ text: String) -> SocketAddress {
    var addr = sockaddr_in6()
    addr.sin6_family = sa_family_t(AF_INET6)
    _ = withUnsafeMutablePointer(to: &addr.sin6_addr) { inet_pton(AF_INET6, text, $0) }
    return SocketAddress(addr)
}

@Suite("capture loopback gate — the face answers callers on this box only")
struct CaptureLoopbackGateTests {

    @Test("127.0.0.0/8 and ::1 are this box; everything else is not")
    func loopbackPredicateExactValues() {
        #expect(capturePeerIsLoopback(v4Peer("127.0.0.1")))
        #expect(capturePeerIsLoopback(v4Peer("127.9.9.9")), "the whole /8 is this box")
        #expect(!capturePeerIsLoopback(v4Peer("10.0.0.1")))
        #expect(!capturePeerIsLoopback(v4Peer("192.168.1.5")))
        #expect(!capturePeerIsLoopback(v4Peer("0.0.0.0")))
        #expect(capturePeerIsLoopback(v6Peer("::1")))
        #expect(!capturePeerIsLoopback(v6Peer("::2")))
        #expect(
            !capturePeerIsLoopback(v6Peer("::ffff:127.0.0.1")),
            "a mapped address is not read as local; the face refuses it by name")
        #expect(!capturePeerIsLoopback(nil), "a missing address is not this box")
    }

    @Test("a remote caller is refused by name; a local caller passes silently")
    func remoteRefusalNamesItself() throws {
        let refusal = try #require(captureRemoteRefusal(peer: v4Peer("10.0.0.1")))
        #expect(refusal.success == false)
        #expect(refusal.dataURL == nil)
        let message = try #require(refusal.message)
        #expect(message.contains("loopback"), "the policy is not named: \(message)")
        #expect(message.contains("10.0.0.1"), "the peer is not named: \(message)")
        #expect(captureRemoteRefusal(peer: v4Peer("127.0.0.1")) == nil)
        #expect(captureRemoteRefusal(peer: v6Peer("::1")) == nil)
        #expect(
            captureRemoteRefusal(peer: nil) != nil,
            "a missing address is refused, not trusted")
    }

    @Test("the capture route refuses a remote peer before it decodes the body")
    func routeRefusesBeforeDecoding() throws {
        let source = try String(
            contentsOf: loopbackRoot().appendingPathComponent(
                "Sources/ocoreai/Router/ChatCompletionsRouter.swift"),
            encoding: .utf8)
        guard let routeStart = source.range(of: #"routes.post("/v1/multimodal/capture")"#) else {
            Issue.record("the capture route is gone — the scan's premise died with it")
            return
        }
        guard let routeEnd = source[routeStart.upperBound...].range(of: "routes.post(") else {
            Issue.record("no following route to bound the closure")
            return
        }
        let closure = String(source[routeStart.upperBound ..< routeEnd.lowerBound])
        guard let refusalSeat = closure.range(of: "captureRemoteRefusal("),
            let decodeSeat = closure.range(of: "request.decode")
        else {
            Issue.record("the closure lost one of its two seats")
            return
        }
        #expect(
            refusalSeat.lowerBound < decodeSeat.lowerBound,
            "the body is decoded before the peer is read — a remote caller reaches the parser")
    }
}
