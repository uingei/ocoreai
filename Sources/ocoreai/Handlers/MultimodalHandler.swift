// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Multimodal Server Handler. Camera/audio/screen I/O and multimodal chat integration
///
/// Honesty contract for the three routes below (AGENTS.md invariant 2. The surface never
/// claims more than the engine delivered):
///
///   - A capture response's `success` is *derived* from whether bytes came back. Before
///     this file had `CaptureResponse.init(dataType:dataURL:message:)`, the microphone
///     "recording started" leg returned `success: true` with `dataURL: null`. A client
///     that trusted `success` wrote an empty sample and never learned why.
///   - `POST /v1/multimodal/status` publishes `MultimodalDeviceFacts.gather()` next to the
///     toggles: a toggle is intent, permission and device presence are facts, and this host
///     is a live counter-example (camera/mic denied, 0 devices visible, 180 voices).
///   - `/v1/multimodal/speak` reports success only once it knows the text is non-empty and
///     at least one voice is installed, `AudioIO.speak` silently returns on empty text.

import Foundation
/// Cross-platform: HTTPTypes + Hummingbird available on macOS, iOS, iPadOS
import HTTPTypes
import Hummingbird
import Logging
import NIOCore

/// Request: POST /v1/multimodal/capture. Capture camera frame, audio sample, or screen
struct CaptureRequest: Codable {
    enum CaptureType: String, Codable {
        case camera, microphone, screen
    }

    let type: CaptureType
}

/// Response: multimodal capture result
struct CaptureResponse: Codable {
    let success: Bool
    let dataType: String
    let dataURL: String?
    let message: String?

    init(success: Bool, dataType: String, dataURL: String?, message: String?) {
        self.success = success
        self.dataType = dataType
        self.dataURL = dataURL
        self.message = message
    }

    /// The capture-path initializer: `success` is derived from the payload, so
    /// "`success: true`, here are no bytes" is not constructible on a capture leg.
    init(dataType: String, dataURL: String?, message: String) {
        self.init(success: dataURL != nil, dataType: dataType, dataURL: dataURL, message: message)
    }
}

/// Request: POST /v1/multimodal/speak. TTS output
struct SpeakRequest: Codable {
    let text: String
}

/// Request: POST /v1/multimodal/status. Get/set multimodal toggles
struct StatusRequest: Codable {
    var cameraEnabled: Bool?
    var microphoneEnabled: Bool?
    var speakerEnabled: Bool?
    var screenCaptureEnabled: Bool?
}

/// Response: `POST /v1/multimodal/status`.
///
/// Three bands, in the order a reader should consult them: the caller's **intent**
/// (`*Enabled`), the **measured facts** (`*Permission`, `*Count`, omitted when the count
/// could not be taken), and the **verdict** per channel (`*Status`, from
/// `ChannelReadiness.vocabulary`) with `limitations` naming every reason a verdict is not
/// `ready`. Intent and fact disagree routinely; the verdict is the honest answer to "can
/// this box see / hear / speak right now".
struct StatusResponse: Codable {
    let cameraEnabled: Bool
    let microphoneEnabled: Bool
    let speakerEnabled: Bool
    let screenCaptureEnabled: Bool

    let cameraPermission: DevicePermission
    let microphonePermission: DevicePermission
    let speechRecognitionPermission: DevicePermission
    let screenPermission: DevicePermission

    let cameraDeviceCount: Int?
    let microphoneDeviceCount: Int?
    let speechVoiceCount: Int?

    let cameraStatus: ChannelReadiness
    let microphoneStatus: ChannelReadiness
    let speakerStatus: ChannelReadiness
    let screenStatus: ChannelReadiness
    let transcriptionStatus: ChannelReadiness

    /// What the screen channel has actually delivered in this process
    /// (`notAttempted` / `captured` / `failed`). This is the evidence behind
    /// `screenStatus == ready`: the grant alone is not enough, because on the box this
    /// ships from capture fails while the grant is on. Absent `screenDeliveryError` means
    /// nothing measured failed, not that nothing could.
    let screenDelivery: ScreenDelivery
    /// What ScreenCaptureKit said on the attempt that produced no frame. Omitted unless
    /// `screenDelivery == failed`. The convention is to omit, never to null.
    let screenDeliveryError: String?
    /// Duration of that last attempt in ms: a 190 ms refusal and a timeout are different
    /// failures, and the number is what tells them apart.
    let screenDeliveryLatencyMs: Int?

    /// The measured hearing axis (`HearingReadiness`): permission + locale resolution +
    /// out-of-process engine probe, with the verdict derived from those. Omitted when the
    /// caller asked before it was measured. Absence is "not measured", never "fine".
    let hearing: HearingReadiness?

    /// One line per channel that is not `ready`. Empty means every channel measured ready,
    /// never "empty because nothing was checked".
    let limitations: [String]
}

/// Pure composition of the status payload, no MainActor, no AVFoundation, so the exact
/// wire content is assertable without hardware (`MultimodalStatusHonestyTests`).
func makeMultimodalStatusResponse(
    toggles: (camera: Bool, microphone: Bool, speaker: Bool, screen: Bool),
    facts: MultimodalDeviceFacts,
    hearing: HearingReadiness? = nil,
) -> StatusResponse {
    var limitations = facts.limitations
    if let hearing {
        // The hearing seam measures more than the device-facts snapshot (it adds locale
        // resolution and the engine probe), so its line replaces the snapshot's rather than
        // sitting next to it as a second opinion on the same channel.
        limitations.removeAll { $0.hasPrefix("transcription:") }
        if let line = hearing.limitation { limitations.append(line) }
    }
    return StatusResponse(
        cameraEnabled: toggles.camera,
        microphoneEnabled: toggles.microphone,
        speakerEnabled: toggles.speaker,
        screenCaptureEnabled: toggles.screen,
        cameraPermission: facts.cameraPermission,
        microphonePermission: facts.microphonePermission,
        speechRecognitionPermission: facts.speechRecognitionPermission,
        screenPermission: facts.screenPermission,
        cameraDeviceCount: facts.cameraDeviceCount,
        microphoneDeviceCount: facts.microphoneDeviceCount,
        speechVoiceCount: facts.speechVoiceCount,
        cameraStatus: facts.cameraStatus,
        microphoneStatus: facts.microphoneStatus,
        speakerStatus: facts.speakerStatus,
        screenStatus: facts.screenStatus,
        // Prefer the verdict that rests on more measurement when both exist (see `hearing`).
        transcriptionStatus: hearing?.verdict ?? facts.transcriptionStatus,
        screenDelivery: facts.screenDelivery,
        screenDeliveryError: facts.screenDeliveryError,
        screenDeliveryLatencyMs: facts.screenDeliveryLatencyMs,
        hearing: hearing,
        limitations: limitations,
    )
}

/// Every capture-leg response is built here, so no leg can ship without `no-store`: the
/// payload carries raw frame/audio bytes as a `data:` URL, and a cached refusal would keep
/// answering "refused" after the user grants the channel.
func captureWireResponse(_ response: CaptureResponse) throws -> Response {
    try Response.json(response, extraHeaders: [.cacheControl: "no-store"])
}

/// Handle multimodal capture (camera frame, audio recording, or screen)
func multimodalCaptureHandler(
    request: CaptureRequest,
    logger: Logger,
) async throws -> Response {
    switch request.type {
    case .camera:
        let captureService = await CaptureService.shared
        if let refusal = try await captureGate(
            channel: .camera,
            dataType: "image/jpeg",
            alreadyRunning: await captureService.isCapturing,
        ) {
            return refusal
        }
        logger.info("Multimodal: capturing camera frame")
        if await !captureService.isCapturing {
            _ = await captureService.startCapture()
        }
        if let frameURL = await captureService.captureFrame() {
            await MainActor.run {
                MultimodalState.shared.cameraSnapshot = frameURL
            }
            return try captureWireResponse(
                CaptureResponse(
                    dataType: "image/jpeg",
                    dataURL: frameURL,
                    message: "Frame captured",
                ))
        }
        return try captureWireResponse(
            CaptureResponse(
                dataType: "image/jpeg",
                dataURL: nil,
                message: await captureFailureNote(
                    channel: "camera",
                    serviceReason: await captureService.lastFrameError,
                    fallback: "No frame captured",
                ),
            ))

    case .microphone:
        let audioIO: AudioIO = await AudioIO.shared
        if let refusal = try await captureGate(
            channel: .microphone,
            dataType: "audio/caf",
            alreadyRunning: await audioIO.isRecording,
        ) {
            return refusal
        }
        logger.info("Multimodal: toggling microphone recording")
        if let audioData = await audioIO.toggleRecording() {
            return try captureWireResponse(
                CaptureResponse(
                    dataType: "audio/caf",
                    dataURL: audioData,
                    message: "Audio captured",
                ))
        }
        // Two-phase surface: this call started a recording rather than returning one.
        // That is progress, not a delivered sample, so `success` stays false, and if the
        // recorder never started (denied / no device) say so instead of implying a
        // recording is running.
        if await audioIO.isRecording {
            return try captureWireResponse(
                CaptureResponse(
                    dataType: "audio/caf",
                    dataURL: nil,
                    message: "Recording started — call capture again to collect the sample",
                ))
        }
        return try captureWireResponse(
            CaptureResponse(
                dataType: "audio/caf",
                dataURL: nil,
                message: await captureFailureNote(
                    channel: "microphone",
                    fallback: "Recording did not start — no microphone available",
                ),
            ))

    case .screen:
        let screenshotService = await ScreenshotService.shared
        if let refusal = try await captureGate(
            channel: .screen,
            dataType: "image/png",
            alreadyRunning: await screenshotService.isCapturing,
        ) {
            return refusal
        }
        logger.info("Multimodal: capturing screen")
        if let frameURL = await screenshotService.captureScreen() {
            await MainActor.run {
                MultimodalState.shared.screenSnapshot = frameURL
            }
            return try captureWireResponse(
                CaptureResponse(
                    dataType: "image/png",
                    dataURL: frameURL,
                    message: "Screen captured",
                ))
        }
        return try captureWireResponse(
            CaptureResponse(
                dataType: "image/png",
                dataURL: nil,
                message: await captureFailureNote(
                    channel: "screen",
                    serviceReason: await screenshotService.lastError,
                    fallback: "No screen frame captured",
                ),
            ))
    }
}

/// The permission gate shared by all three capture legs: answer the request from the
/// measured permission instead of discovering it by opening a modal dialog nobody on the
/// other end of a socket can answer (measured 10-14: the camera leg parked for ≥45s behind
/// `AVCaptureDevice.requestAccess`). `nil` means the channel may be touched.
///
/// The user's off-toggle is read first (ruled 12-03): it is intent about exposing this
/// box's sensors, and it outranks a stream that is still stopping — the toggle's `didSet`
/// stops the service, so "on and streaming" is the only state a capture may reach.
///
/// A channel already streaming skips the permission gate. It could only have started with
/// a grant, and refusing it now would break a working capture.
private func captureGate(
    channel: CaptureRequest.CaptureType,
    dataType: String,
    alreadyRunning: Bool,
) async throws -> Response? {
    let (toggleEnabled, toggleKey) = await MainActor.run {
        let state = MultimodalState.shared
        switch channel {
        case .camera: return (state.cameraEnabled, "cameraEnabled")
        case .microphone: return (state.microphoneEnabled, "microphoneEnabled")
        case .screen: return (state.screenCaptureEnabled, "screenCaptureEnabled")
        }
    }
    if let refusal = captureToggleRefusal(
        channel: channel.rawValue, dataType: dataType, toggleKey: toggleKey,
        toggleEnabled: toggleEnabled
    ) {
        if channel == .screen {
            // A refused screen leg moves the verdict (04de56b7): a status still reading
            // `unknown` afterwards quotes a state the refusal just disproved — probe 04
            // §3b convicted the toggle exception to that rule on 12-08.
            await MainActor.run {
                ScreenDeliveryRecord.failed(
                    reason: "\(channel.rawValue) is turned off", latencyMs: nil)
            }
        }
        return try captureWireResponse(refusal)
    }
    guard !alreadyRunning else { return nil }
    let channelName = channel.rawValue
    let permission = await MainActor.run {
        MultimodalDeviceFacts.permissionsOnly().permission(forChannel: channelName)
    }
    guard
        case .refuse(let reason) = captureAttempt(
            channel: channelName, permission: permission
        )
    else {
        return nil
    }
    if channel == .screen {
        // The permission read IS a measurement, so the refusal moves the verdict: probe 04
        // §3b pairs this refusal with the status read seconds later, and a status still
        // reading `unknown` after this refusal quotes a permission the leg just disproved.
        await MainActor.run { ScreenDeliveryRecord.failed(reason: reason, latencyMs: nil) }
    }
    return try captureWireResponse(
        CaptureResponse(dataType: dataType, dataURL: nil, message: "Capture refused — \(reason)"))
}

/// The named refusal the capture face owes a channel the user turned off (ruled 12-03:
/// the user's off-toggle gates the wire path). The recovery names the toggle's set/get
/// home, because a refusal without a way out trains dismissal. `nil` = the toggle lets
/// the request through to the permission gate.
func captureToggleRefusal(
    channel: String,
    dataType: String,
    toggleKey: String,
    toggleEnabled: Bool,
) -> CaptureResponse? {
    guard !toggleEnabled else { return nil }
    return CaptureResponse(
        dataType: dataType,
        dataURL: nil,
        message:
            "Capture refused — \(channel) is turned off; enable it with POST /v1/multimodal/status {\"\(toggleKey)\": true} or the app's toggle"
    )
}

/// Whether `address` names this box — 127.0.0.0/8 or ::1, read off the wire bytes so the
/// host's endianness never enters the question. Everything else is not: a missing address,
/// a unix peer, an IPv4-mapped v6 — the capture face refuses them by name (ruled 12-03).
func capturePeerIsLoopback(_ address: SocketAddress?) -> Bool {
    guard let address else { return false }
    switch address {
    case .v4(let v4):
        return withUnsafeBytes(of: v4.address.sin_addr) { $0.first == 127 }
    case .v6(let v6):
        return withUnsafeBytes(of: v6.address.sin6_addr) { bytes in
            bytes.count == 16 && bytes[15] == 1 && bytes.prefix(15).allSatisfy { $0 == 0 }
        }
    case .unixDomainSocket:
        return false
    }
}

/// The capture face answers callers on this box only (ruled 12-03: per-request loopback
/// discrimination). The peer is the connection's own address, read per request off the
/// context's channel — a key held on another machine is not a caller on this machine.
/// `nil` = the caller is on this box.
func captureRemoteRefusal(peer: SocketAddress?) -> CaptureResponse? {
    guard capturePeerIsLoopback(peer) else {
        return CaptureResponse(
            dataType: "unknown",
            dataURL: nil,
            message:
                "Capture refused — this face answers loopback callers only; peer \(peer?.description ?? "unknown") is not this machine"
        )
    }
    return nil
}

/// The measured reason a channel produced nothing, appended to a capture failure message.
///
/// Precedence: what the capture service observed (the specific failure. Throttle, stalled
/// sensor, no photo output) beats what the OS facts say (permission / no device), which
/// beats the bare fallback. Silent: no TCC prompt, and a `serviceReason` costs nothing.
private func captureFailureNote(
    channel: String,
    serviceReason: String? = nil,
    fallback: String,
) async -> String {
    if let serviceReason, !serviceReason.isEmpty {
        return "\(fallback) — \(serviceReason)"
    }
    let facts = await MainActor.run { MultimodalDeviceFacts.permissionsOnly() }
    guard let reason = facts.limitation(forChannel: channel) else { return fallback }
    return "\(fallback) — \(reason)"
}

/// Handle TTS speech output
func multimodalSpeakHandler(
    request: SpeakRequest,
    logger: Logger,
) async throws -> Response {
    guard await MultimodalState.shared.speakerEnabled else {
        return try Response.json(
            CaptureResponse(
                success: false,
                dataType: "tts",
                dataURL: nil,
                message: "Speaker is disabled",
            ))
    }
    // `AudioIO.speak` returns silently on empty text, so without this guard an empty
    // request used to answer `success: true` having queued nothing.
    let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
        return try Response.json(
            CaptureResponse(
                success: false,
                dataType: "tts",
                dataURL: nil,
                message: "Nothing to speak — text is empty",
            ))
    }
    // Voices are the asset TTS needs; tier support alone does not make this box able to
    // talk (a system with no installed voices synthesizes nothing).
    let voiceCount = await MainActor.run { MultimodalDeviceFacts.voiceCount() }
    if voiceCount == 0 {
        return try Response.json(
            CaptureResponse(
                success: false,
                dataType: "tts",
                dataURL: nil,
                message: "No installed speech voices — cannot synthesize",
            ))
    }
    logger.info(
        "Multimodal: speaking text (\(text.count) chars, \(voiceCount.map(String.init) ?? "?") voices)"
    )
    await AudioIO.shared.speak(text)
    return try Response.json(
        CaptureResponse(
            success: true,
            dataType: "tts",
            dataURL: nil,
            message: "Speaking",
        ))
}

/// Handle multimodal status query/update
func multimodalStatusHandler(
    request: StatusRequest?,
    logger _: Logger,
) async throws -> Response {
    let togglesAndFacts:
        (
            toggles: (camera: Bool, microphone: Bool, speaker: Bool, screen: Bool),
            facts: MultimodalDeviceFacts,
        ) = await MainActor.run {
            let state = MultimodalState.shared
            if let req = request {
                if let camera = req.cameraEnabled { state.cameraEnabled = camera }
                if let mic = req.microphoneEnabled { state.microphoneEnabled = mic }
                if let spk = req.speakerEnabled { state.speakerEnabled = spk }
                if let screen = req.screenCaptureEnabled { state.screenCaptureEnabled = screen }
            }
            return (
                (
                    camera: state.cameraEnabled,
                    microphone: state.microphoneEnabled,
                    speaker: state.speakerEnabled,
                    screen: state.screenCaptureEnabled,
                ),
                MultimodalDeviceFacts.gather(),
            )
        }
    // `probeEngine: false`. A status query answers from the cached probe outcome. The probe
    // runs in front of the first real transcription attempt instead, where the wait is
    // already expected and the answer is about to matter.
    let hearing = await Hearing.measure(probeEngine: false)
    let result = makeMultimodalStatusResponse(
        toggles: togglesAndFacts.toggles,
        facts: togglesAndFacts.facts,
        hearing: hearing,
    )
    return try Response.json(result)
}
