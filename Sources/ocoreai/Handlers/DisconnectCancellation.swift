// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// DisconnectCancellation.swift. The one home of "the client left, the turn dies" on the
/// wire faces.
///
/// The measured gap this closes: Hummingbird never cancels a running responder task when
/// the socket closes — its public `RequestContext` exposes no liveness handle, and the SSE
/// continuation's `onTermination` fires only on the handler's own `finish()` or on
/// consumer-task cancellation, neither of which a departed client causes (measured 10-22,
/// probe 31: an abandoned 200-token turn ran to completion on both faces; convicted again
/// 12-13 when an abandoned non-stream POST held its pool slot past the caller's 180 s
/// timeout and the next two board tasks were refused `Engine busy`).
///
/// The disconnect signal is NOT the channel's close future: every child channel sets
/// `allowRemoteHalfClosure` (hummingbird `Server.swift:296`), so a peer's FIN closes only
/// the input side — the channel stays active and `closeFuture` says nothing while the turn
/// burns GPU (measured 12-14: the first cut of this seam watched `closeFuture` alone and an
/// abandoned 2000-token POST ran it to completion, 144 s). What fires on the FIN is NIO's
/// `ChannelEvent.inputClosed` user event; `DisconnectWatchHandler` (added per request, at
/// the pipeline tail, where the async-channel handler forwards events to) cancels the
/// token on it. `closeFuture` stays as the second signal for full closes — RST and
/// server-side shutdown, which fire no `inputClosed`. Both cancels are idempotent on the
/// one token; `InferenceCancellation` is the token the engine's generation loops already
/// check on every iteration, so the cancelled turn lands on the shipped `.done(.cancelled)`
/// path (rollback, books nothing) with no new engine mechanism.
import NIOCore
import NIOHTTPTypes

enum DisconnectCancellation {
    /// A cancellable token bound to the request's channel: the peer's close cancels the
    /// token, and the engine's per-iteration `isCancelled` checks stop the turn.
    ///
    /// `nil` channel = no socket to watch (an in-process caller, a test): a plain
    /// cancellable token, cancellable only by the caller's own seams.
    ///
    /// The watcher is per request and removes itself when `inputClosed` fires; a watcher
    /// whose request completed normally stays until the channel's own end (its cancel is
    /// then a no-op), so a long-lived keep-alive connection carries one small watcher per
    /// request until it closes. Per-request connections — every curl-shaped client —
    /// carry none: the client's FIN fires `inputClosed` right after the response.
    static func cancellable(on channel: (any Channel)?) -> InferenceCancellation {
        let token = InferenceCancellation.cancellable()
        guard let channel else { return token }
        // Full closes (RST, server shutdown): no `inputClosed` is fired for these, and
        // the future is the one signal they complete. If the channel is already gone the
        // watcher add below fails and this fires instead — the two arms cover each other.
        channel.closeFuture.whenComplete { _ in token.cancel() }
        // Fire-and-forget by design: a failed add means the channel is closed (the
        // closeFuture arm above already cancelled) or the pipeline refuses late additions
        // — in both cases the token stays cancellable by the caller's own seams. The add
        // hops to the event loop; a close landing inside that hop is missed, and the
        // consequence is the status quo ante (the turn runs), never a wrong cancel.
        channel.pipeline
            .addHandler(DisconnectWatchHandler(cancellation: token))
            .whenFailure { _ in }
        return token
    }
}

/// The per-request disconnect watcher: cancels the bound token when the peer closes its
/// side of a half-closure channel, then leaves the pipeline.
///
/// Added at the tail, after the async-channel handler, which forwards user events to it
/// (`NIOAsyncChannelHandler.userInboundEventTriggered`). Immutable apart from NIO's own
/// pipeline plumbing, so the thread-safe `addHandler` overload accepts it.
final class DisconnectWatchHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPRequestPart
    typealias InboundOut = HTTPRequestPart

    private let cancellation: InferenceCancellation

    init(cancellation: InferenceCancellation) {
        self.cancellation = cancellation
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        context.fireUserInboundEventTriggered(event)
        guard event as? ChannelEvent == .inputClosed else { return }
        cancellation.cancel()
        // The channel is half-dead and this request's watcher has fired; the closeFuture
        // arm owns the rest of the channel's life.
        _ = context.pipeline.removeHandler(context: context)
    }
}
