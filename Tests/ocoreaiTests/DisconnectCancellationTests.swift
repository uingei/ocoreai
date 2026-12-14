// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// DisconnectCancellationTests.swift. When the client leaves, the turn dies — the bridge
/// fact, the NIO premise under it, and the wiring that makes every wire generation face
/// depend on both.
///
/// The convicted defect (probe 31's xfail legs, measured 10-22 and again 12-13):
/// Hummingbird never cancels a running responder task when the socket closes, so an
/// abandoned turn kept the GPU busy and held its pool slot — the 12-13 board's eval
/// client died at 180 s and the next two tasks were refused `Engine busy` behind the
/// orphan.
///
/// The premise that convicted the first cut of the fix (measured 12-14 on a live server):
/// every Hummingbird child channel sets `allowRemoteHalfClosure` (Server.swift:296), so a
/// peer's FIN closes only the INPUT side — the channel stays active, `closeFuture` never
/// fires, and an abandoned 2000-token POST ran to completion (144 s) under a
/// closeFuture-only watch. The signal that does fire is NIO's `ChannelEvent.inputClosed`
/// user event. The tests below mirror the production channel options, so a regression to
/// the blind future reddens them.
///
/// Each half is pinned here: the bridge (inputClosed → token cancelled; full close →
/// token cancelled), the premise (on a half-closure channel the peer's close fires
/// `inputClosed` and does NOT complete `closeFuture`), and the wiring (every generation
/// call site in the four wire handlers carries a token; the token is born at the one seam
/// that sees the channel; every generation route hands it over).

import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
import NIOPosix
import Testing

@testable import ocoreai

@Suite("Disconnect bridge — the token dies with the channel")
struct DisconnectCancellationTests {

    /// The production shape: a child channel with `allowRemoteHalfClosure` (what
    /// Hummingbird's `Server.swift:296` sets on every connection), the seam binding a
    /// token, and the peer leaving with neither side ever writing a byte — the
    /// non-stream abandon shape, where the server has no write that could fail.
    /// `inputClosed` must end the token, and `closeFuture` must NOT have fired: the
    /// second assertion is the distinction that convicted the closeFuture-only first cut.
    @Test("a peer close on a half-closure channel ends the token via inputClosed, not closeFuture")
    func peerCloseEndsTheBoundToken() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        // defer cannot await, and `syncShutdownGracefully` is unavailable here; the
        // callback form shuts the group down on its own queue as the test unwinds.
        defer { group.shutdownGracefully { _ in } }

        let box = NIOLockedValueBox<InferenceCancellation?>(nil)
        let closeSawBox = NIOLockedValueBox<Bool>(false)
        let server = ServerBootstrap(group: group)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                box.withLockedValue { $0 = DisconnectCancellation.cancellable(on: channel) }
                closeSawBox.withLockedValue { $0 = false }
                channel.closeFuture.whenComplete { _ in
                    closeSawBox.withLockedValue { $0 = true }
                }
                return channel.eventLoop.makeSucceededFuture(())
            }
        let serverChannel = try await server.bind(host: "127.0.0.1", port: 0).get()
        let port = try #require(serverChannel.localAddress?.port)

        let client = try await ClientBootstrap(group: group)
            .connect(host: "127.0.0.1", port: port).get()

        // The client leaves mid-"turn": neither side ever wrote a byte.
        try await client.close().get()

        // The accept→init hop is the server event loop's; poll for the birth, then
        // for the death, so a slow accept reads as a wait instead of a nil.
        func poll(_ gives: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(5)
            while !gives(), ContinuousClock.now < deadline {
                // A swallowed sleep error (test cancellation) falls to the deadline
                // exit below, which reports the state the poll actually saw.
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return gives()
        }
        let born = await poll { box.withLockedValue { $0 } != nil }
        #expect(born, "the server never initialized the accepted child channel")
        let token = try #require(box.withLockedValue { $0 })
        let died = await poll { token.isCancelled }
        #expect(
            died,
            "a peer close must fire inputClosed and cancel the bound token — the half-closure channel never completes closeFuture"
        )
        // Give a blind closeFuture-only watch its chance to be right, then convict it.
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(
            !closeSawBox.withLockedValue { $0 },
            "closeFuture fired on a half-closure channel — the premise inverted; re-read the NIO EOF path before trusting either signal"
        )
        try await serverChannel.close().get()
    }

    /// The second signal's arm: a FULL close (RST, server-side shutdown) fires no
    /// `inputClosed`, and `closeFuture` is the one signal it completes.
    @Test("a server-side full close ends the token via closeFuture")
    func serverSideCloseEndsTheBoundToken() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { group.shutdownGracefully { _ in } }

        let box = NIOLockedValueBox<InferenceCancellation?>(nil)
        let childBox = NIOLockedValueBox<(any Channel)?>(nil)
        let server = ServerBootstrap(group: group)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                box.withLockedValue { $0 = DisconnectCancellation.cancellable(on: channel) }
                childBox.withLockedValue { $0 = channel }
                return channel.eventLoop.makeSucceededFuture(())
            }
        let listenChannel = try await server.bind(host: "127.0.0.1", port: 0).get()
        let port = try #require(listenChannel.localAddress?.port)
        _ = try await ClientBootstrap(group: group)
            .connect(host: "127.0.0.1", port: port).get()

        // No peer close: the server closes the accepted child — the full-close shape.
        // (Closing the LISTEN channel would close nothing the token is bound to.)
        // The accept→init hop is the server event loop's, so poll for the child the
        // same way the peer-close arm polls for the token's birth.
        let childDeadline = ContinuousClock.now + .seconds(5)
        var child = childBox.withLockedValue { $0 }
        while child == nil, ContinuousClock.now < childDeadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
            child = childBox.withLockedValue { $0 }
        }
        let acceptedChild = try #require(child, "the server never initialized the accepted child")
        try await acceptedChild.close().get()

        let token = try #require(box.withLockedValue { $0 })
        let deadline = ContinuousClock.now + .seconds(5)
        while !token.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(token.isCancelled, "a full close must cancel the bound token via closeFuture")
    }

    @Test("a nil channel yields a plain cancellable token")
    func nilChannelYieldsPlainToken() {
        let token = DisconnectCancellation.cancellable(on: nil)
        #expect(!token.isCancelled)
        token.cancel()
        #expect(token.isCancelled, "the caller's own seam must still reach the token")
    }

    @Test("the watcher fires on inputClosed and leaves the pipeline")
    func watcherFiresAndRemovesItself() throws {
        let channel = EmbeddedChannel()
        let token = DisconnectCancellation.cancellable(on: channel)
        #expect(!token.isCancelled, "a live channel must not cancel the turn")
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
        #expect(token.isCancelled, "inputClosed must cancel the bound token")
        // The watcher removed itself: a second event finds no handler to fire through,
        // and the pipeline no longer carries the per-request object.
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
        #expect(token.isCancelled)
        try channel.close().wait()
    }
}

@Suite("Disconnect wiring — one seam, every generation site")
struct DisconnectWiringTests {
    private struct MissingRepoFile: Error, CustomStringConvertible {
        let path: String
        var description: String { "no repo file at \(path) (walked up from \(#filePath))" }
    }

    /// Repo-root walk, the `EmbedderRefusalWiringTests` shape: a scan that cannot find
    /// its files reports itself instead of passing vacuously.
    private static func repoRoot() throws -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0 ..< 6 {
            if FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("Sources/ocoreai").path)
            {
                return dir
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        throw MissingRepoFile(path: "Sources/ocoreai under \(dir.path)")
    }

    private static func source(_ relative: String) throws -> String {
        let url = try repoRoot().appendingPathComponent(relative)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MissingRepoFile(path: relative)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func count(_ pattern: String, in text: String) -> Int {
        var n = 0
        var rest = Substring(text)
        while let r = rest.range(of: pattern) {
            n += 1
            rest = rest[r.upperBound...]
        }
        return n
    }

    /// The call's text from its name through the matching close paren (depth-counted;
    /// the names end at their own "(", so depth starts at 1 — and the arguments at
    /// these sites carry no paren-bearing string literals).
    private static func callSites(withName name: String, in text: String) -> [String] {
        var sites: [String] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
            let range = text.range(of: name, range: searchStart ..< text.endIndex)
        {
            searchStart = range.upperBound
            var depth = 1
            var end = range.upperBound
            while end < text.endIndex {
                let ch = text[end]
                if ch == "(" {
                    depth += 1
                } else if ch == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                end = text.index(after: end)
            }
            guard end < text.endIndex else { continue }
            sites.append(String(text[range.lowerBound ... end]))
        }
        return sites
    }

    @Test("every wire-face generation call carries a token — the convicted class, floored")
    func everyGenerationCallCarriesAToken() throws {
        let files = [
            "Sources/ocoreai/Handlers/ChatHandler.swift",
            "Sources/ocoreai/Handlers/CompletionsHandler.swift",
            "Sources/ocoreai/Handlers/AnthropicMessagesHandler.swift",
            "Sources/ocoreai/Handlers/ResponsesHandler.swift",
        ]
        var sites = 0
        for file in files {
            let text = try Self.source(file)
            for name in ["handle.generateFromMessages(", "try await generateTextCompletion("] {
                for call in Self.callSites(withName: name, in: text) {
                    sites += 1
                    #expect(
                        call.contains("cancellation:"),
                        "\(file): a generation call with no cancellation token — an abandoned client's turn would run to completion (probe 31's convicted class)"
                    )
                }
            }
        }
        #expect(
            sites == 10,
            "the scan matched \(sites) of the 10 known call sites — a new generation call site owes this floor an update AND a token"
        )
    }

    /// The wire boundary mints no token of its own: every token a route can hand a
    /// generation face is born at the seam that watches the channel. The GUI
    /// (`ChatViewModel`'s stop button) and ACP (`ACPAgent`'s client-intent token) sit
    /// outside this boundary — their disconnect/stop signals are their own seams, not
    /// a channel close — so the scan covers Handlers/ + Router/ only.
    @Test("the wire boundary mints no unwatched token — the seam is its one birth")
    func wireBoundaryMintsNoUnwatchedToken() throws {
        let root = try Self.repoRoot()
        var hits: [(file: String, count: Int)] = []
        for dir in ["Sources/ocoreai/Handlers", "Sources/ocoreai/Router"] {
            if let en = FileManager.default.enumerator(
                at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
            {
                for case let url as URL in en where url.pathExtension == "swift" {
                    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    let n = Self.count("InferenceCancellation.cancellable()", in: text)
                    if n > 0 { hits.append((file: url.lastPathComponent, count: n)) }
                }
            }
        }
        #expect(
            hits.count == 1 && hits[0].file == "DisconnectCancellation.swift"
                && hits[0].count == 1,
            "raw `InferenceCancellation.cancellable()` belongs to the seam alone; a wire file that mints its own gets no channel-close watch (got \(hits))"
        )
    }

    @Test("every generation route hands the context's token to its handler")
    func routesHandTheToken() throws {
        let text = try Self.source("Sources/ocoreai/Router/ChatCompletionsRouter.swift")
        #expect(
            Self.count("cancellation: context.cancellation", in: text) == 6,
            "six generation dispatches owe the token: chat, completions, messages, responses, and the /v1 auto-route's two"
        )
        #expect(
            Self.count("DisconnectCancellation.cancellable(on: source.channel)", in: text) == 1,
            "the context's init is the one seam that sees the channel; the birth must stay there")
    }
}
