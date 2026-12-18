// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// DashboardView. Live system metrics with auto-refresh, charts, and theme styling
///
/// Systematic improvements (p1-dashboard):
/// - 14-metric grid: throughput, latency, memory, cache, scheduler, rate limit
/// - Dual-line chart: GPU mem + KV cache trend
/// - System info card: uptime, rate limit rejections, infer throughput
/// - i18n: all user-facing text routed through StringKey localization layer
/// - Chart bounds: explicit Date range instead of open-ended ...
/// - @Observable data flow, no @EnvironmentObject
/// - Accessibility: full VoiceOver labels, hidden decorative elements, chart text alternatives

import Charts
import SwiftUI

struct DashboardView: View {
    @State private var dashboardState: DashboardState
    @Environment(\.ocoreaiTheme) private var theme

    init() {
        _dashboardState = State(initialValue: DashboardState.shared)
    }

    var body: some View {
        ScrollView {
            content
        }
        .background(theme.windowBg)
        .task {
            await dashboardState.startPolling()
        }
        .onDisappear {
            dashboardState.stopPolling()
        }
        .accessibilityLabel(StringKey.dashboardLabel.l)
    }

    // MARK: - Uptime

    /// Engine uptime. Sourced from DashboardState singleton so it survives
    /// tab switches and view recreation. Falls back to .now during the first
    /// frame before polling starts.
    private var engineUptime: TimeInterval {
        dashboardState.launchTime.map { max(1.0, Date().timeIntervalSince($0)) }
            ?? 1.0
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        // Health indicator bar
        healthBar
            .padding(.horizontal, 20)
            .padding(.top, 16)

        failureCauseRow
            .padding(.horizontal, 20)

        // The last values the engine produced stay on screen, with the health bar saying
        // whether they are still moving: erasing them at stop would remove the only baseline
        // the user has for "it was running a minute ago".
        if dashboardState.metricsSnapshot != .empty {
            metricsSection
            systemInfoSection
            if dashboardState.tokenHistory.count > 1 {
                tokenThroughputChartSection
            }
            if dashboardState.memoryHistory.count > 1 {
                gpuMemoryChartSection
            }
        } else {
            loadingPlaceholder
        }
    }

    // MARK: - Health Bar

    private var healthBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(healthColor)
                .frame(width: 8, height: 8)
                .shadow(color: healthColor.opacity(0.3), radius: 2)
                .accessibilityHidden(true)
            Text(dashboardState.health.label)
                .font(.ocoreaiText(14, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .accessibilityLabel(
                    "\(StringKey.systemStatusLabel.l): \(dashboardState.health.label)"
                )
                .accessibilityAddTraits(.isStaticText)
            if dashboardState.metricsAreStale {
                Text(StringKey.staleMetricsBadge.l)
                    .font(.ocoreaiText(10))
                    .foregroundStyle(theme.amberDot)
                    .accessibilityLabel(StringKey.staleMetricsBadge.l)
            }
            if let affordance = dashboardState.health.affordanceLabelKey {
                Button(action: recoverFromHealth) {
                    Text(affordance.l)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(affordance.l)
            }
            // P1: Channel baseline badge
            if dashboardState.isLive,
                let channel = AppState.shared.currentBaselineChannel
            {
                HStack(spacing: 3) {
                    Image(systemName: channel.badgeIcon)
                        .font(.system(.caption2))
                    Text(channel.badgeLabel)
                        .font(.system(.caption2, design: .monospaced))
                }
                .foregroundStyle(ComputeChannelUI_colorFor(channel))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(ComputeChannelUI_colorFor(channel).opacity(0.12))
                .clipShape(Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    channel == .cpu
                        ? StringKey.a11yMemoryGuard.l
                        : "\(StringKey.a11yComputeChannel.l): \(channel.badgeLabel)")
            }
            Spacer()
            if dashboardState.health == .online {
                Text(uptimeLabel)
                    .font(.ocoreaiMono(11))
                    .foregroundStyle(theme.textTertiary)
                    .accessibilityLabel("\(StringKey.uptime.l): \(uptimeLabel)")
            }
        }
    }

    /// Colour per engine state; `.stopped` is not an alarm, so it stays neutral.
    private var healthColor: Color {
        switch dashboardState.health {
        case .online: theme.greenDot
        case .starting, .stopping: theme.blueDot
        case .degraded: theme.amberDot
        case .stopped: theme.textTertiary
        case .failed: theme.redDot
        }
    }

    /// The way out each resting state owes. Tab navigation happens only because the
    /// user pressed this button. A background state change never moves the foreground.
    private func recoverFromHealth() {
        switch dashboardState.health {
        case .degraded: AppState.shared.selectedTab = .system
        case .stopped: Task { await OcoreaiEngine.shared.start() }
        case .failed: Task { await OcoreaiEngine.shared.retryStart() }
        default: break
        }
    }

    /// The engine's own words for why it failed: diagnostics, quoted verbatim rather
    /// than paraphrased, under a label that already names the state.
    @ViewBuilder
    private var failureCauseRow: some View {
        if case .failed = dashboardState.health,
            let cause = OcoreaiEngine.shared.lastStartupFailure
        {
            Text(String(format: StringKey.lastFailureCausePrefix.l, cause))
                .font(.ocoreaiText(11))
                .foregroundStyle(theme.redDot)
                .accessibilityLabel(String(format: StringKey.lastFailureCausePrefix.l, cause))
        }
    }

    // MARK: - Metrics Grid (9 tiles)

    private var metricsSection: some View {
        let snap = dashboardState.metricsSnapshot
        return VStack(alignment: .leading, spacing: 8) {
            Text(StringKey.metrics.l)
                .font(.ocoreaiText(15, weight: .semibold))
                .padding(.horizontal, 20)
                .padding(.top, 12)

            LazyVGrid(
                columns: [
                    GridItem(.flexible()),
                    GridItem(.flexible()),
                    GridItem(.flexible()),
                ],
                spacing: 12,
            ) {
                // Row 1: Throughput & Latency
                MetricTile(
                    title: StringKey.throughput.l,
                    bigVal: String(format: "%.1f", snap.tokensPerSecond),
                    subVal: "tok/s",
                    icon: "bolt.horizontal.fill",
                    tint: theme.tintBlue)

                MetricTile(
                    title: StringKey.ttft.l,
                    bigVal: latencyOrDash(snap.ttftMs),
                    subVal: snap.inferenceCount == 0 ? "" : "ms",
                    icon: "timer",
                    tint: theme.tintOrange)

                MetricTile(
                    title: StringKey.ttfb.l,
                    bigVal: latencyOrDash(snap.ttfbMs),
                    subVal: snap.inferenceCount == 0 ? "" : "ms",
                    icon: "shippingbox.fill",
                    tint: theme.tintGreen)

                // Row 2: Memory
                MetricTile(
                    title: StringKey.gpuMemory.l,
                    bigVal: String(format: "%.2f", snap.gpuMemoryUsage),
                    subVal: "GB",
                    icon: "memorychip",
                    tint: theme.tintPurple)

                MetricTile(
                    title: StringKey.kvCache.l,
                    bigVal: snap.formattedBytes(snap.kvCacheBytes),
                    subVal: "",
                    icon: "internaldrive.fill",
                    tint: theme.tintCyan)

                MetricTile(
                    title: StringKey.kvEvictions.l,
                    bigVal: String(snap.kvCacheEvictions),
                    subVal: "",
                    icon: "arrow.triangle.2.circlepath",
                    tint: theme.tintRed)

                // Row 3: Scheduler
                MetricTile(
                    title: StringKey.sessions.l,
                    bigVal: String(snap.activeSessions),
                    subVal: "",
                    icon: "person.3.fill",
                    tint: theme.tintYellow)

                MetricTile(
                    title: StringKey.modelsLoaded.l,
                    bigVal: String(snap.loadedModels),
                    subVal: "",
                    icon: "brain.head.profile",
                    tint: theme.tintPink)

                MetricTile(
                    title: StringKey.inferences.l,
                    bigVal: String(snap.inferenceCount),
                    subVal: avgInferPerMs,
                    icon: "cpu",
                    tint: theme.tintTeal)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        // No section-level label: the "Metrics" heading is already a text element, and a
        // label on a multi-child container overwrites its leaves in the AX tree.
    }

    private var avgInferPerMs: String {
        let count = snapInferenceCount
        // Before the first completed inference a "0 ms" latency is not a measurement, it is
        // an absence wearing a number's clothes (invariant 2). Dash it, and dash the tile's
        // latency too — `inferenceCount == 0` is exactly "no sample has been taken yet".
        if count == 0 { return "" }
        return String(format: "%.0f ms", Double(snapInferenceDurationMs) / Double(count))
    }

    private func latencyOrDash(_ ms: Double) -> String {
        snapInferenceCount == 0 ? "—" : String(format: "%.0f", ms)
    }

    private var snapInferenceCount: Int64 {
        dashboardState.metricsSnapshot.inferenceCount
    }

    private var snapInferenceDurationMs: Double {
        dashboardState.metricsSnapshot.inferenceDurationMs
    }

    // MARK: - System Info Card

    private var systemInfoSection: some View {
        HStack(spacing: 16) {
            InfoBadge(
                icon: "shield.checkered",
                label: StringKey.rateLimit.l,
                value: String(dashboardState.metricsSnapshot.rateLimitRejections))
            InfoBadge(
                icon: "clock.arrow.circlepath",
                label: StringKey.uptime.l,
                value: uptimeLabel)
            InfoBadge(
                icon: "bolt.fill",
                label: StringKey.avgInfer.l,
                value: String(format: "%.1f it/s", inferItPerS))
        }
        .padding(12)
        .background(theme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
        // No section label: it overwrote all six badge texts with "系统信息" in the live
        // AX tree. Each InfoBadge announces its own label: value.
    }

    // MARK: - Charts

    private var tokenThroughputChartSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(StringKey.tokenThroughput.l, systemImage: "chart.xyaxis.line")
                .font(.ocoreaiText(15, weight: .semibold))

            Chart(dashboardState.tokenHistory) { point in
                AreaMark(
                    x: .value("Time", point.timestamp),
                    y: .value("tok/s", point.tokensPerSecond),
                )
                .foregroundStyle(theme.accent.opacity(0.15))
                .interpolationMethod(.catmullRom)
                .accessibilityLabel(StringKey.areaGraphTokenDesc.l)

                LineMark(
                    x: .value("Time", point.timestamp),
                    y: .value("tok/s", point.tokensPerSecond),
                )
                .foregroundStyle(theme.accent)
                .interpolationMethod(.catmullRom)
                .accessibilityHidden(true)  // Covered by area mark label
            }
            .frame(height: 180)
            .chartXAxis(.hidden)
            .chartXScale(domain: tokenChartDomain)
            // Text alternative for screen readers
            .accessibilityLabel(StringKey.dashboardTokenChartDesc.l)
        }
        .padding()
        .background(theme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
    }

    private var gpuMemoryChartSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(StringKey.gpuMemoryKVCache.l, systemImage: "memorychip")
                .font(.ocoreaiText(15, weight: .semibold))

            Chart(dashboardState.memoryHistory) { point in
                // GPU Memory area + line
                AreaMark(
                    x: .value("Time", point.timestamp),
                    y: .value("GB", point.gpuMemoryUsage),
                )
                .foregroundStyle(theme.tintPurple.opacity(0.15))
                .interpolationMethod(.catmullRom)
                .accessibilityLabel(StringKey.areaGraphGpuDesc.l)

                LineMark(
                    x: .value("Time", point.timestamp),
                    y: .value("GB", point.gpuMemoryUsage),
                )
                .foregroundStyle(theme.tintPurple)
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .accessibilityHidden(true)  // covered by area mark

                // KV Cache dashed line
                LineMark(
                    x: .value("Time", point.timestamp),
                    y: .value("GB", point.kvCacheGB),
                )
                .foregroundStyle(theme.tintCyan)
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .accessibilityLabel(StringKey.kvCacheLineDesc.l)
            }
            .frame(height: 180)
            .chartXAxis(.hidden)
            .chartLegend(.visible)
            .chartYAxisLabel(StringKey.chartGB.l, alignment: .leading)
            .chartXScale(domain: memoryChartDomain)
            // Text alternative for screen readers
            .accessibilityLabel(StringKey.dashboardMemChartDesc.l)
        }
        .padding()
        .background(theme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    // MARK: - Chart domain helpers

    private var tokenChartDomain: ClosedRange<Date> {
        let base = dashboardState.tokenHistory.last?.timestamp ?? .now
        // Use chart window setting for upper bound. Date.distantFuture causes chart scale overflow
        let window = max(SettingsStore.shared.chartWindowSec, 30)
        let lower = base.addingTimeInterval(-Double(window))
        return lower ... base.addingTimeInterval(5)
    }

    private var memoryChartDomain: ClosedRange<Date> {
        let base = dashboardState.memoryHistory.last?.timestamp ?? .now
        let window = max(SettingsStore.shared.chartWindowSec, 30)
        let lower = base.addingTimeInterval(-Double(window))
        return lower ... base.addingTimeInterval(5)
    }

    // MARK: - Uptime helpers

    private var uptimeSeconds: Double {
        engineUptime
    }

    private var uptimeLabel: String {
        let secs = Int(uptimeSeconds)
        let h = secs / 3600
        let m = (secs % 3600) / 60
        let s = secs % 60
        if h > 0 { return String(format: "%dh %dm %ds", h, m, s) }
        if m > 0 { return String(format: "%dm %ds", m, s) }
        return String(format: "%ds", s)
    }

    private var inferItPerS: Double {
        let count = dashboardState.metricsSnapshot.inferenceCount
        guard count > 0 else { return 0 }
        return Double(count) / uptimeSeconds
    }

    // MARK: - Loading Placeholder

    private var loadingPlaceholder: some View {
        ProgressView(StringKey.loadingMetrics.l)
            .progressViewStyle(CircularProgressViewStyle(tint: theme.accent))
            .padding(40)
            .accessibilityLabel(StringKey.loadingMetrics.l)
    }
}

// MARK: - Reusable Metric Tile

private struct MetricTile: View {
    let title: String
    let bigVal: String
    let subVal: String
    let icon: String
    let tint: Color

    @Environment(\.ocoreaiTheme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.ocoreaiText(16))
                .foregroundStyle(tint)
                .frame(height: 24)
                .accessibilityHidden(true)

            Text(bigVal)
                .font(.ocoreaiMono(16, weight: .bold))
                .lineLimit(1)

            HStack(spacing: 4) {
                Text(title)
                    .font(.ocoreaiText(10))
                    .foregroundStyle(theme.textSecondary)
                if !subVal.isEmpty {
                    Text(subVal)
                        .font(.ocoreaiText(9))
                        .foregroundStyle(theme.textTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(theme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        // Fold the tile's texts into one element. A bare `.accessibilityLabel` on a
        // container does not fold — it replaces every leaf text's content with the label
        // and emits one element per leaf (measured in the live AX tree): each tile read 3×.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(bigVal)\(subVal.isEmpty ? "" : " \(subVal)")")
        .accessibilityAddTraits(.isStaticText)
    }
}

// MARK: - Info Badge

private struct InfoBadge: View {
    let icon: String
    let label: String
    let value: String

    @Environment(\.ocoreaiTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.ocoreaiText(12))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.ocoreaiText(9))
                    .foregroundStyle(theme.textTertiary)
                Text(value)
                    .font(.ocoreaiMono(12, weight: .semibold))
                    .foregroundStyle(theme.text)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
        .accessibilityAddTraits(.isStaticText)
    }
}

// MARK: - Preview (Xcode only. #Preview requires PreviewsMacros plugin)

// MARK: - P1: Channel color helper

/// P1: Shared color mapping for ``ComputeChannel`` so DashboardView can render
/// channel badges without importing ChatView internals.
private func ComputeChannelUI_colorFor(_ ch: ComputeChannel) -> Color {
    switch ch {
    case .gpu: return .blue
    case .ane: return .green
    case .cpu: return .orange
    }
}
