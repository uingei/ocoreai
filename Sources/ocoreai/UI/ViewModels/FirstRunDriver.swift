// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// FirstRunDriver.swift. The observable driver of the first-run flow (P9 slice 2).
///
/// What this file is: the piece that turns `FirstRunState`'s pure decisions into app
/// behaviour — it reads machine facts from the seams that already publish them
/// (`EnginePool.listModels`, the download progress store, `ModelStore`'s ready dirs),
/// publishes a `FirstRunPhase` for `WelcomeView`, and drives the flow's own
/// download/load/check tail. What it is not: a view, a second source of truth, or a
/// new signal — every fact and every decision has its existing home.
///
/// Ownership rule (12-05 ruling, decision ①): only the flow's own download or load
/// earns the acceptance tail. A machine serving the default at boot resolves to
/// `.done` with no verification; a load that arrives by prewarm or by the user's own
/// Models-tab act resolves to `.done` too. Verification runs only when this driver
/// kicked the load (`flowDrove`).
///
/// Boundaries, stated: an engine that never comes up is the app-level failure
/// surface (circuit breaker, the dashboard's Start engine); the flow neither
/// duplicates nor hides it — while the pool is absent the phase stays `.checking`,
/// and a recorded startup failure publishes `.failed` whose way out is wired to the
/// engine's own `retryStart`. Hub routing for the kick is the loader's own (primary
/// + measured fallback, `MLXBridge.loadFromHubWithFallback`); the driver adds no
/// hub preference of its own.
///
/// Concurrency: `@MainActor`; the ticker sleeps one poll interval per iteration,
/// never the deadline. Kick and check each run as one task that publishes its own
/// terminal phase; the ticker never awaits them — facts render the liveness.
///
/// Test seams: `readFacts` / `kickLoad` / `runCheck` / `readEngineTrouble` /
/// `retryEngine` / `sleepNanos` are vars. Tests inject scripts and closures and
/// drive `tick()` / `settle()` / `retry()` directly — no wall clock, no engine, no
/// disk in any assertion.

import Foundation
import Logging
import Observation

@MainActor @Observable
final class FirstRunDriver {
    /// Production singleton. Tests construct their own instance with injected seams.
    static let shared = FirstRunDriver()

    init() {}

    // MARK: Observable state — the view's only inputs

    private(set) var phase: FirstRunPhase = .checking
    /// "Choose another model" was taken: the shell routes to the normal UI for this
    /// launch. The flow parks, it is not `.done` — a stranger who never got the
    /// default ready meets the flow again on the next launch.
    private(set) var bypassed = false

    // MARK: Seams (production reads live ones; tests inject)

    /// Machine facts, or nil while the engine pool does not exist yet — the phase
    /// stays `.checking`, which is exactly "boot: machine facts not resolved yet".
    var readFacts: @MainActor () async -> FirstRunFacts? = {
        await FirstRunDriver.liveFacts(defaultModelId: FirstRunDriver.effectiveDefaultModelId())
    }
    /// The flow's own tracked load: ModelManager's download+load seam, which owns
    /// the progress row and the Stop affordance.
    var kickLoad: @MainActor () async -> KickOutcome = {
        await FirstRunDriver.liveKick(defaultModelId: FirstRunDriver.effectiveDefaultModelId())
    }
    /// The acceptance tail, over the same lane chat uses.
    var runCheck: @MainActor () async -> FirstRunPhase = {
        await FirstRunDriver.liveCheck(defaultModelId: FirstRunDriver.effectiveDefaultModelId())
    }
    /// A recorded engine startup failure. The cause is the framework's own message
    /// (`lastStartupFailure`), quoted by the view, never paraphrased here.
    var readEngineTrouble: @MainActor () -> (failed: Bool, cause: String?) = {
        let engine = OcoreaiEngine.shared
        var failed = engine.lastStartupFailure != nil
        if case .error = engine.lifecycleState { failed = true }
        return (failed, engine.lastStartupFailure)
    }
    /// The engine's own recovery affordance (the dashboard's Start engine route).
    var retryEngine: @MainActor () async -> Void = {
        await OcoreaiEngine.shared.retryStart()
    }
    /// One poll interval; the ticker sleeps this between ticks, never longer.
    var pollIntervalNanos: UInt64 = 1_000_000_000
    var sleepNanos: (UInt64) async -> Void = { nanos in
        try? await Task.sleep(nanoseconds: nanos)
    }

    enum KickOutcome {
        case loaded
        /// The load failed; the string is the cause in the framework's own words.
        case failed(String)
        /// The user pressed Stop. ModelManager keeps the temp bytes, so the next
        /// tap resumes from offset — this is a pause, not a defect.
        case cancelled
    }

    private var flowDrove = false
    private var started = false
    private var tickerTask: Task<Void, Never>?
    private var kickTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private let logger = Logger(label: "ocoreai")

    // MARK: Lifecycle — the view's affordances

    /// Called once when the shell appears; idempotent. Starts the fact ticker that
    /// resolves and drives the flow.
    func start() {
        guard !started else { return }
        started = true
        startTicker()
    }

    /// The catalog step's confirmation (P12: download AFTER confirmation). The only
    /// route from `.needsModel` into the flow's own download.
    func confirmDownload() {
        guard phase == .needsModel, kickTask == nil else { return }
        startKick()
    }

    /// The proof was seen; the flow is over. `.verified` is the only entry.
    func finish() {
        guard case .verified = phase else { return }
        publish(.done)
    }

    /// The way out of `.failed`: one explicit re-entry — resolve once, re-drive.
    /// Asynchronous because an engine failure asks the engine's own recovery first;
    /// the ticker restarts only after that answer, so neither a test nor a
    /// double-tap races a half-restarted engine. A check failure re-checks (the
    /// model is serving); a load failure re-kicks; a cancel never lands here — it
    /// publishes `.needsModel`, which waits for confirmation again.
    func retry() async {
        guard case .failed = phase else { return }
        publish(.checking)
        kickTask = nil
        checkTask = nil
        if readEngineTrouble().failed {
            await retryEngine()
        }
        await tick()
        startTicker()
    }

    /// "Choose another model": the shell routes to the normal UI for this launch and
    /// the flow parks. The phase stays what it was — bypass is not `.done`, and a
    /// parked flow never claims completion it did not reach.
    func bypass() {
        guard !bypassed, phase != .done else { return }
        bypassed = true
        tickerTask?.cancel()
        tickerTask = nil
    }

    /// Test seam: awaits any in-flight kick or check so a test drives the flow to
    /// its terminal phase deterministically — no wall clock, no engine.
    func settle() async {
        while let task = kickTask ?? checkTask {
            _ = await task.value
        }
    }

    // MARK: The ticker

    private func startTicker() {
        guard tickerTask == nil else { return }
        tickerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.flowOver {
                await self.tick()
                if Task.isCancelled || self.flowOver { break }
                await self.sleepNanos(self.pollIntervalNanos)
            }
            self.tickerTask = nil
        }
    }

    /// Terminal for this launch: done, proof awaiting acknowledgment, failure
    /// awaiting retry, or bypassed. `.needsModel` is NOT terminal — the ticker keeps
    /// watching so a download started elsewhere flips the catalog step.
    private var flowOver: Bool {
        if bypassed || phase == .done { return true }
        switch phase {
        case .verified, .failed: return true
        default: return false
        }
    }

    /// One resolve-and-act cycle. Internal so tests drive the flow tick by tick
    /// without wall clock; production reaches it through the ticker and `retry()`.
    func tick() async {
        guard let facts = await readFacts() else {
            // No pool: the engine is starting (.checking), or it recorded a startup
            // failure (.failed with the way out). The cause stays the framework's
            // own record — the view quotes it, this file does not invent one.
            let trouble = readEngineTrouble()
            if trouble.failed {
                publish(
                    .failed(
                        reason:
                            "the engine failed to start (\(trouble.cause ?? "no cause recorded")) — retry, or choose another model"
                    ))
            } else {
                publish(.checking)
            }
            return
        }
        // A check owns the phase while it runs; it publishes its own terminal.
        if checkTask != nil { return }
        switch FirstRunResolver.resolve(facts) {
        case .done:
            if flowDrove {
                startCheck()  // The flow's own arrival earns the acceptance tail.
            } else {
                publish(.done)  // Ruling decision ①: serving without the flow's hand.
            }
        case .loading:
            publish(.loading)
            // A failing load releases its slot before the kick task resumes to
            // publish; a tick inside that hop must not start a second load and
            // clobber the first task's handle (gate: kickInFlightIsNotReKicked).
            // A failing load releases its slot before the kick task resumes to
            // publish; a tick inside that hop must not start a second load and
            // clobber the first task's handle (gate: kickInFlightIsNotReKicked).
            if facts.defaultModelCached, !facts.loadActive, !facts.downloadActive,
                kickTask == nil
            {
                startKick()  // The resolver's rung: cached but idle → the driver kicks.
            }
        case .downloading:
            publish(.downloading)  // Ours (kickTask) or someone else's — the row renders it.
        case .needsModel:
            publish(.needsModel)  // Static until confirmDownload(); the ticker keeps watching.
        case .checking, .verifying, .verified, .failed:
            break  // Owned by a task, or static; nothing the ticker adds.
        }
    }

    private func startKick() {
        flowDrove = true
        kickTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.kickLoad()
            self.kickTask = nil
            switch outcome {
            case .loaded:
                break  // The next tick sees serving; flowDrove earns the check.
            case .failed(let cause):
                self.publish(
                    .failed(
                        reason:
                            "the model could not be loaded: \(cause) — retry, or choose another model"
                    ))
            case .cancelled:
                // The user's Stop, not a defect: bytes are kept, the next tap
                // resumes (ModelManager's cancel contract). Back to the catalog.
                self.publish(.needsModel)
            }
        }
    }

    private func startCheck() {
        checkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.publish(.verifying)
            let result = await self.runCheck()
            self.checkTask = nil
            self.publish(result)
        }
    }

    private func publish(_ newPhase: FirstRunPhase) {
        // A no-op keeps reference identity so SwiftUI does not invalidate for
        // nothing (UI/AGENTS.md). The log line is the consumer-read of the flow:
        // a serve session can answer "what did the first run do" by grep.
        guard phase != newPhase else { return }
        phase = newPhase
        logger.info("First-run phase: \(phase)")
    }

    // MARK: Production seams — facts and routes that already exist

    static func effectiveDefaultModelId() -> String {
        OcoreaiEngine.shared.activeEnginePool?.config.defaultModelId ?? ""
    }

    /// Facts from the seams that already publish them: `listModels` (serving/loading,
    /// both id spellings normalized), the progress store (bytes, keyed by repoId),
    /// `ModelStore`'s ready dirs (disk). Nil while the pool is absent.
    @MainActor
    static func liveFacts(defaultModelId: String) async -> FirstRunFacts? {
        guard let pool = OcoreaiEngine.shared.activeEnginePool else { return nil }
        let key = ModelStore.normalizeModelId(defaultModelId)
        var serving = false
        var loadActive = false
        for entry in await pool.listModels() {
            guard ModelStore.normalizeModelId(entry["id"] ?? "") == key else { continue }
            if (entry["state"] ?? "ready") == "loading" {
                loadActive = true
            } else {
                serving = true
            }
        }
        let identity = ModelIdentity.parse(defaultModelId)
        let downloadActive = OcoreaiDownloadProgress.shared.isDownloading(identity.repoId)
        let cached = ModelStore.hasReadyWeights(identity.repoId)
        return FirstRunFacts(
            defaultModelCached: cached, defaultModelServing: serving,
            downloadActive: downloadActive, loadActive: loadActive)
    }

    @MainActor
    static func liveKick(defaultModelId: String) async -> KickOutcome {
        let manager = ModelManager.shared
        let ok = await manager.load(defaultModelId)
        if ok { return .loaded }
        // ModelManager keeps currentError nil on a user cancel by contract ("user-
        // initiated cancel is NOT an error to report"), so nil here means Stop.
        if let error = manager.currentError {
            return .failed(error.localizedDescription)
        }
        return .cancelled
    }

    @MainActor
    static func liveCheck(defaultModelId: String) async -> FirstRunPhase {
        await FirstRunVerification.run(
            modelId: defaultModelId,
            lane: FirstRunVerification.productionLane(modelId: defaultModelId))
    }
}
