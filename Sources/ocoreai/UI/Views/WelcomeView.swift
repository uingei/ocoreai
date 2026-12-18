// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// WelcomeView.swift. The first-run surface (P9 slice 2): one phase at a time,
/// honest copy, and always a way out — the non-happy states' contract
/// (`UI/AGENTS.md`). The view renders `FirstRunDriver.shared.phase`; every
/// decision it shows was made in `FirstRunState`/`FirstRunDriver`, whose
/// weight-free gates hold. Pixels follow decisions, never lead them.
///
/// What the view does not own: the progress row during a flow-driven download
/// reads `ModelManager.waitFace` — the same face the Models page renders — so
/// bytes, percent and Stop are one truth, not a copy. The verified answer and
/// the failure reason render verbatim: the app claims only what it actually
/// received (invariant 2), and both strings are data the decision core composed.

import SwiftUI

struct WelcomeView: View {
    @Environment(\.ocoreaiTheme) private var theme

    // Singletons the shell already shares. Reading them inside `body` is what
    // makes the Observation tracker re-render the flow on every phase change.
    private var driver: FirstRunDriver { FirstRunDriver.shared }
    private var modelManager: ModelManager { ModelManager.shared }
    private var defaultModelId: String { FirstRunDriver.effectiveDefaultModelId() }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.windowBg)
    }

    @ViewBuilder
    private var content: some View {
        switch driver.phase {
        case .checking:
            checkingState
        case .needsModel:
            catalogState
        case .downloading:
            progressState
        case .loading:
            loadingState
        case .verifying:
            verifyingState
        case .verified(let answer):
            verifiedState(answer)
        case .failed(let reason):
            failedState(reason)
        case .done:
            // Unreachable by routing (the shell leaves this view at `.done`).
            // If it ever renders, the routing is the defect — not a blank screen.
            EmptyView()
        }
    }

    // MARK: - Phases

    private var checkingState: some View {
        VStack(spacing: 14) {
            spinner(StringKey.firstRunChecking.l)
            caption(StringKey.firstRunChecking.l)
        }
        .padding(40)
    }

    private var catalogState: some View {
        VStack(spacing: 14) {
            Text(StringKey.firstRunTitle.l)
                .font(.ocoreaiText(22))

            Text(StringKey.firstRunNeedsModelDesc.l)
                .font(.ocoreaiText(14))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)

            // The default is a measured fact (the engine's own config), so it
            // renders as one — selectable, monospaced, never paraphrased.
            Text(defaultModelId)
                .font(.ocoreaiMono(12))
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 6))

            Button {
                driver.confirmDownload()
            } label: {
                Text(StringKey.firstRunDownloadAction.l)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 6)

            chooseAnotherModel
        }
        .padding(40)
    }

    private var progressState: some View {
        VStack(spacing: 14) {
            // The Models page's own face: bytes, percent and Stop are one truth.
            switch modelManager.waitFace(for: defaultModelId) {
            case .downloading(let progress, let stoppable):
                ZStack {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(CircularProgressViewStyle(tint: theme.accent))
                        .scaleEffect(1.15)
                    if stoppable { stopButton }
                }
                Text("\(Int(progress.fraction * 100))%")
                    .font(.ocoreaiMono(8))
                    .foregroundStyle(theme.textTertiary)
            case .loadingWithoutBytes(let stoppable):
                ZStack {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: theme.accent))
                        .scaleEffect(1.15)
                    if stoppable { stopButton }
                }
            case .idle:
                spinner(StringKey.firstRunDownloading.l)
            }
            caption(StringKey.firstRunDownloading.l)
        }
        .padding(40)
        .task(id: modelManager.waitFace(for: defaultModelId).isLive) {
            await modelManager.runWaitTicker()
        }
    }

    private var loadingState: some View {
        VStack(spacing: 14) {
            spinner(StringKey.firstRunLoading.l)
            // A spinner with no name is indistinguishable from a hung app: the
            // load names its subject with the same monospace chip the catalog
            // and progress states use.
            Text(defaultModelId)
                .font(.ocoreaiMono(12))
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 6))
            caption(StringKey.firstRunLoading.l)
            // A load can outlast the user's patience (a 35B prewarm is minutes), and the
            // file's own contract says "always a way out": the load phases ride the same
            // parked `bypass()` the catalog and failure states use. The chat lane's
            // `failureFace` answers a still-loading default with the loading face and the
            // Models step, so entering early degrades honestly.
            skipIntoApp
        }
        .padding(40)
    }

    private var verifyingState: some View {
        VStack(spacing: 14) {
            spinner(StringKey.firstRunVerifying.l)
            caption(StringKey.firstRunVerifying.l)
            skipIntoApp
        }
        .padding(40)
    }

    private func verifiedState(_ answer: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle")
                .font(.ocoreaiText(44, weight: .light))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            Text(StringKey.firstRunVerifiedTitle.l)
                .font(.ocoreaiText(22))

            Text(StringKey.firstRunAnswerLabel.l)
                .font(.ocoreaiText(12))
                .foregroundStyle(theme.textTertiary)

            // The engine's own reply, verbatim — the proof the flow exists for.
            Text(answer)
                .font(.ocoreaiMono(13))
                .textSelection(.enabled)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 6))

            Button {
                driver.finish()
            } label: {
                Text(StringKey.firstRunContinueAction.l)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 6)
        }
        .padding(40)
    }

    private func failedState(_ reason: String) -> some View {
        VStack(spacing: 14) {
            Text(StringKey.firstRunFailedTitle.l)
                .font(.ocoreaiText(22))

            // The reason is data (framework-quoted, composed by the decision
            // core): it renders verbatim and stays selectable.
            Text(reason)
                .font(.ocoreaiText(13))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            HStack(spacing: 12) {
                Button {
                    Task { await driver.retry() }
                } label: {
                    Text(StringKey.retryAction.l)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

                chooseAnotherModel
            }
        }
        .padding(40)
    }

    // MARK: - Pieces

    private var chooseAnotherModel: some View {
        Button(StringKey.firstRunChooseAnotherModel.l) {
            driver.bypass()
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.textTertiary)
    }

    /// Same parked `bypass()` as `chooseAnotherModel`, named for what it does mid-load:
    /// enter the app while the load continues in the background; the flow parks, it is
    /// not `.done`, and an unready default still meets the flow next launch.
    private var skipIntoApp: some View {
        Button(StringKey.firstRunSkipAction.l) {
            driver.bypass()
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.textTertiary)
    }

    private var stopButton: some View {
        Button {
            modelManager.cancelDownload()
        } label: {
            Image(systemName: "stop.circle")
                .font(.ocoreaiText(16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(StringKey.stopDownloadAction.l)
        .accessibilityHint(StringKey.stopDownloadHint.l)
    }

    private func spinner(_ label: String) -> some View {
        ProgressView()
            .controlSize(.large)
            .accessibilityLabel(label)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.ocoreaiText(14))
            .foregroundStyle(theme.textSecondary)
    }
}
