// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ModelView. Model management: load, switch, quantize with inline search
/// Fast Path: reads directly from EnginePool (no HTTP)
/// @Observable pattern. i18n via StringKey. Accessibility: full VoiceOver.
/// Search/download + local model list delegated to shared ModelManager (see ModelManager.swift).
///
/// FIX: Extracted nested @ViewBuilder properties into separate View structs to
/// prevent ConditionalTypeDescriptor recursion overflow (52k+ _makeViewList frames).
/// Each dedicated View resets the conditional metadata chain.

import SwiftUI

struct ModelView: View {
    // Unified model manager. Search/download + local models + sampling config merge
    @State private var modelManager: ModelManager
    @State private var editingModelId: String = ""

    @Environment(\.ocoreaiTheme) private var theme

    init() {
        _modelManager = State(initialValue: ModelManager.shared)
    }

    var body: some View {
        // macOS: TextField keyboard input requires Form for proper responder chain
        Form {
            Section(StringKey.tabModels.l) {
                searchBoxCard

                // Search results. Delegated to dedicated View to break ConditionalTypeDescriptor chain
                ModelSearchResultsView(modelManager: modelManager)

                // Error. Unified OcoreaiErrorBanner
                if let error = modelManager.currentError {
                    OcoreaiErrorBanner(error: error) { modelManager.currentError = nil }
                }

                // B4 fix: inline params instead of .sheet. User preference: inline embedding
                if !editingModelId.isEmpty {
                    ModelParamsView(modelId: editingModelId)
                        .transition(.opacity.combined(with: .slide))
                }

                // Local models. Delegated to dedicated View to break ConditionalTypeDescriptor chain
                ModelLocalListView(
                    modelManager: modelManager,
                    onEdit: { modelId in
                        editingModelId = modelId
                    })

                // M7: ready-model directory (就绪模型目录)。所有已就绪模型的统一登记簿
                if !modelManager.readyRootPath.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.gearshape")
                            .font(.ocoreaiMono(9))
                        Text(StringKey.readyRootHint.l)
                            .font(.ocoreaiText(11))
                        Text(modelManager.readyRootPath)
                            .font(.ocoreaiMono(10))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(theme.textTertiary)
                    .help(modelManager.readyRootPath)
                }
            }
        }
        .formStyle(.grouped)
        .background(theme.windowBg)
        .task {
            await modelManager.loadModels()
        }
        .task {
            // The page's render driver for live bytes. One loop for every row, alive exactly
            // while this page is (see `ModelManager.runWaitTicker`).
            await modelManager.runWaitTicker()
        }
        .animation(reduceMotion ? nil : .smooth, value: editingModelId)
        .accessibilityLabel(StringKey.tabModels.l)
    }

    @ViewBuilder
    private var searchBoxCard: some View {
        Picker(StringKey.modelSearchSelectHub.l, selection: $modelManager.selectedSource) {
            ForEach(HubSource.allCases, id: \.self) { s in
                Text(s.rawValue).tag(s)
            }
        }
        .pickerStyle(.segmented).frame(maxWidth: .infinity)

        TextField(
            modelManager.selectedSource == .huggingFace
                ? StringKey.modelSearchHFHub.l
                : StringKey.modelSearchModelScope.l,
            text: $modelManager.searchQuery,
        )
        .disableAutocorrection(true)
        .onSubmit {
            Task { await modelManager.search(modelManager.searchQuery) }
        }

        // macOS Form intercepts .onSubmit for row navigation. Use a button as the primary trigger
        Button(action: { Task { await modelManager.search(modelManager.searchQuery) } }) {
            Image(systemName: "magnifyingglass").font(.ocoreaiText(12))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .frame(width: 80)
        .accessibilityLabel(StringKey.modelSearchSearching.l)

        if modelManager.isSearching {
            HStack {
                ProgressView()
                Text(StringKey.modelSearchSearching.l).foregroundStyle(theme.textSecondary)
                Spacer()
            }
        }
    }
}

// MARK: - Search Results (dedicated View to prevent ConditionalTypeDescriptor recursion)

private struct ModelSearchResultsView: View {
    let modelManager: ModelManager
    @Environment(\.ocoreaiTheme) private var theme

    var body: some View {
        let hasResults = !modelManager.hfResults.isEmpty || !modelManager.msResults.isEmpty
        let hasQuery = !modelManager.searchQuery.isEmpty

        if hasQuery || hasResults {
            if modelManager.isSearching {
                searchingPlaceholder
            } else if modelManager.selectedSource == .huggingFace, !modelManager.hfResults.isEmpty {
                HFResultsList(modelManager: modelManager, theme: theme)
            } else if modelManager.selectedSource == .modelScope, !modelManager.msResults.isEmpty {
                MSResultsList(modelManager: modelManager, theme: theme)
            } else if hasResults {
                FallbackResultsView(modelManager: modelManager, theme: theme)
            } else {
                emptySearchState
            }
        }
    }

    private var searchingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView().scaleEffect(1.2)
            Text(StringKey.modelSearchSearching.l).foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
    }

    private var emptySearchState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.ocoreaiText(28, weight: .light))
                .foregroundStyle(theme.textTertiary)
            Text(StringKey.modelSearchEmpty.l).font(.ocoreaiText(13)).foregroundStyle(
                theme.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
}

// MARK: - HF Results

private struct HFResultsList: View {
    let modelManager: ModelManager
    let theme: OcoreaiTheme

    var body: some View {
        LazyVStack(spacing: 8) {
            ForEach(Array(modelManager.hfResults.prefix(30).enumerated()), id: \.offset) {
                _, model in
                let subParts: [String] = [
                    model.pipelineTag ?? "",
                    Self.shortNumber(model.downloads ?? 0, suffix: "↓"),
                    model.sizeString,
                ].filter { !$0.isEmpty }
                let mlxBadge: String = model.isMLXCompatible ? "MLX" : ""
                let sub = [mlxBadge, subParts.joined(separator: " · ")].filter { !$0.isEmpty }
                    .joined(separator: " · ")
                ModelResultRow(
                    display: model.id, sub: sub, modelId: model.id,
                    modelManager: modelManager, theme: theme,
                    license: model.licenseSlug)
            }
        }
    }

    private static func shortNumber(_ n: Int, suffix: String) -> String {
        if n >= 1_000_000 {
            return String(format: "%.1fm\(suffix)", Double(n) / 1_000_000)
        } else if n >= 1_000 {
            return String(format: "%.0fk\(suffix)", Double(n) / 1_000)
        }
        return "\(n)\(suffix)"
    }
}

// MARK: - MS Results

private struct MSResultsList: View {
    let modelManager: ModelManager
    let theme: OcoreaiTheme

    var body: some View {
        LazyVStack(spacing: 8) {
            ForEach(Array(modelManager.msResults.prefix(30).enumerated()), id: \.offset) {
                _, model in
                let subParts: [String] = [
                    model.description ?? "",
                    Self.shortStars(model.stars),
                    Self.shortNumber(model.downloads, suffix: "↓"),
                    model.storageSize ?? "",
                ].filter { !$0.isEmpty }
                ModelResultRow(
                    display: model.path, sub: subParts.joined(separator: " · "),
                    modelId: model.path,
                    modelManager: modelManager, theme: theme,
                    license: model.license?.lowercased())
            }
        }
    }

    private static func shortStars(_ n: Int) -> String {
        n > 0 ? "★\(n)" : ""
    }

    private static func shortNumber(_ n: Int, suffix: String) -> String {
        if n >= 1_000_000 {
            return String(format: "%.1fm\(suffix)", Double(n) / 1_000_000)
        } else if n >= 1_000 {
            return String(format: "%.0fk\(suffix)", Double(n) / 1_000)
        }
        return "\(n)\(suffix)"
    }
}

// MARK: - Fallback Results (dedicated View to break conditional chain)

private struct FallbackResultsView: View {
    let modelManager: ModelManager
    let theme: OcoreaiTheme

    var body: some View {
        if !modelManager.hfResults.isEmpty {
            HFResultsList(modelManager: modelManager, theme: theme)
        } else if !modelManager.msResults.isEmpty {
            MSResultsList(modelManager: modelManager, theme: theme)
        }
    }
}

// MARK: - Result Row (pure data view, no conditionals)

private struct ModelResultRow: View {
    let display: String
    let sub: String
    let modelId: String
    let modelManager: ModelManager
    let theme: OcoreaiTheme
    /// License shown BEFORE the download click. Clicking download is
    /// accepting the terms, and "know what you're accepting" is the
    /// first-principles duty of a model browser (HF model cards do this;
    /// a row that hides the license until after the fact fails it).
    /// nil = source carries no license metadata → show nothing.
    var license: String? = nil
    /// Bytes safely resumable on disk (temps with identity sidecars).
    /// 0 = nothing partial; queried off-body in `.task` (shallow FS walk).
    @State private var resumableBytes: Int64 = 0

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(theme.accentSoft).frame(width: 28, height: 28)
                Image(systemName: "cloud").font(.ocoreaiText(11)).foregroundStyle(theme.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(display).font(.ocoreaiText(14)).fontWeight(.semibold).lineLimit(1)
                // The badge claims "resume me from N"; a live transfer makes that stale prose,
                // the ring on the right is the current fact. One gate (the wait face) decides
                // both halves, so badge and ring can never contradict each other.
                if resumableBytes > 0, !modelManager.waitFace(for: modelId).isLive {
                    // HIG honesty: partial bytes on disk are user-visible state.
                    // A plain download arrow would imply "from zero"; it won't.
                    Label(
                        String(
                            format: StringKey.resumableBadgeFormat.l,
                            Self.byteString(resumableBytes)),
                        systemImage: "arrow.clockwise.circle"
                    )
                    .font(.ocoreaiText(10))
                    .foregroundStyle(theme.accent)
                } else {
                    HStack(spacing: 6) {
                        Text(sub).font(.ocoreaiText(11)).foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                        if let license, !license.isEmpty {
                            // Uppercase-ish chip: licenses are short nouns;
                            // "apache-2.0" reads as legal text, "Apache-2.0"
                            // reads as a badge. Capitalize the first letter only.
                            Text(license.prefix(1).uppercased() + license.dropFirst())
                                .font(.ocoreaiText(10))
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .overlay(
                                    Capsule().stroke(theme.cardBorder, lineWidth: 1)
                                )
                                .accessibilityLabel(
                                    String(format: StringKey.licenseBadgeA11yFormat.l, license))
                        }
                    }
                }
            }
            Spacer()
            downloadButton
        }
        .padding(10).modifier(theme.cardStyle())
        .task(id: modelManager.waitFace(for: modelId).isLive) {
            // Refresh after every wait-face transition, whoever began the fetch (cancel leaves
            // bytes → badge must appear; success promotes → badge must die; a prewarm finishing
            // re-answers even though this window never held the task).
            resumableBytes = await Self.queryResumableBytes(modelId: modelId)
        }
    }

    private static func queryResumableBytes(modelId: String) async -> Int64 {
        await Task.detached(priority: .utility) {
            let identity = ModelIdentity.parse(modelId)
            switch identity.source {
            case .modelScope(let repoId):
                return ModelScopeDownloader.resumableBytes(in: ModelStore.msRepoDir(repoId))
            case .huggingFace(let repoId):
                // SDK blobs live at hubRoot/models--<org>--<name>/blobs
                // (HubCache.repoDirectory naming. Verified against the pin).
                let encoded = repoId.replacingOccurrences(of: "/", with: "--")
                return ModelScopeDownloader.hfIncompleteBytes(
                    inBlobsDir: ModelStore.hubRoot
                        .appendingPathComponent("models--\(encoded)")
                        .appendingPathComponent("blobs"))
            case .local:
                return 0
            }
        }.value
    }

    private static func byteString(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        let mb = Double(bytes) / 1_048_576
        if mb >= 1 { return String(format: "%.0f MB", mb) }
        return String(format: "%.0f KB", Double(bytes) / 1024)
    }

    /// The tappable Stop center. HIG: every long-running operation stays cancellable from where
    /// its progress is visible. Bytes survive the stop (resume keeps the offset), so pausing
    /// costs nothing. It renders only when `stoppable`, which is true only for the window that
    /// owns the task. An engine-initiated wait is shown honestly, affordance and all.
    private var stopButton: some View {
        Button {
            modelManager.cancelDownload()
        } label: {
            Image(systemName: "stop.circle.fill")
                .font(.ocoreaiText(13))
                .foregroundStyle(theme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(StringKey.stopDownloadAction.l)
        .accessibilityHint(StringKey.stopDownloadHint.l)
    }

    @ViewBuilder
    private var downloadButton: some View {
        // Gated on the wait face (store bytes ∥ this window's task), not on `downloadingModelId`
        // alone. A boot prewarm lands gigabytes while that flag is empty, and this is the page
        // the failure banner routes a waiting user to.
        switch modelManager.waitFace(for: modelId) {
        case .downloading(let progress, let stoppable):
            VStack(spacing: 2) {
                ZStack {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(CircularProgressViewStyle(tint: theme.accent))
                        .scaleEffect(1.15)
                    if stoppable {
                        stopButton
                    }
                }
                Text("\(Int(progress.fraction * 100))%")
                    .font(.ocoreaiMono(8))
                    .foregroundStyle(theme.textTertiary)
                DownloadStatsView(
                    completed: progress.completedBytes,
                    total: progress.totalBytes,
                    throughput: progress.throughputBytesPerSec,
                    theme: theme
                )
            }
        case .loadingWithoutBytes(let stoppable):
            ZStack {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: theme.accent))
                    .scaleEffect(1.15)
                if stoppable {
                    stopButton
                }
            }
        case .idle:
            Button {
                Task {
                    let ok = await modelManager.load(modelId)
                    if ok {
                        await modelManager.refreshLocalModels()
                    }
                }
            } label: {
                Image(systemName: "arrow.down.circle.fill").font(.title3).foregroundStyle(
                    theme.accent)
            }
            .disabled(modelManager.isDownloading)
        }
    }
}

// MARK: - Byte helpers for download progress display

/// Download stats sub-view: bytes downloaded/total and throughput.
/// Extracted so we can compute local strings before building Text views.
private struct DownloadStatsView: View {
    let completed: Int64
    let total: Int64
    let throughput: Double?
    let theme: OcoreaiTheme

    private static func byteString(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        if bytes >= 1_073_741_824 {
            return String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
        } else if bytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576)
        } else if bytes >= 1_024 {
            return String(format: "%.1f KB", Double(bytes) / 1_024)
        }
        return "\(bytes) B"
    }

    private static func byteRateString(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_073_741_824 {
            return String(format: "%.1f GB", bytesPerSec / 1_073_741_824)
        } else if bytesPerSec >= 1_048_576 {
            return String(format: "%.1f MB", bytesPerSec / 1_048_576)
        } else if bytesPerSec >= 1_024 {
            return String(format: "%.1f KB", bytesPerSec / 1_024)
        }
        return "\(Int(bytesPerSec)) B"
    }

    var body: some View {
        let downloaded = Self.byteString(completed)
        let totalStr = Self.byteString(total)
        let bytesLine = downloaded + (totalStr.isEmpty ? "" : " / \(totalStr)")

        VStack(spacing: 1) {
            Text(bytesLine)
                .font(.ocoreaiMono(8))
                .foregroundStyle(theme.textTertiary)
            if let tp = throughput, tp > 0 {
                Text("\(Self.byteRateString(tp))/s")
                    .font(.ocoreaiMono(8))
                    .foregroundStyle(theme.accent.opacity(0.8))
            }
        }
    }
}

// MARK: - Local Models List (dedicated View to break conditional chain)

private struct ModelLocalListView: View {
    let modelManager: ModelManager
    let onEdit: (String) -> Void

    var body: some View {
        if modelManager.localModels.isEmpty {
            ModelEmptyState(modelManager: modelManager)
        } else {
            ModelListContent(modelManager: modelManager, onEdit: onEdit)
        }
    }
}

// MARK: - Local Models Content

private struct ModelListContent: View {
    let modelManager: ModelManager
    let onEdit: (String) -> Void

    var body: some View {
        Text(StringKey.sectionModels.l).font(.ocoreaiText(13)).foregroundStyle(.secondary).bold()
        LazyVStack(spacing: 8) {
            ForEach(modelManager.localModels, id: \.id) { model in
                // Model status: the pool's own loading state (engine truth, carried on the
                // entry) ∥ this page's wait face, `downloadingModelId` alone hid a
                // disk-backed load the page never started.
                let isCurrentlyLoading =
                    model.isPoolLoading || modelManager.waitFace(for: model.id).isLive
                let isCurrentlyServing = modelManager.servingModelIds.contains(model.id)
                LiveModelCard(
                    model: model, isDownloading: isCurrentlyLoading, isServing: isCurrentlyServing,
                    onEdit: {
                        onEdit(model.id)
                    },
                    onDelete: {
                        Task {
                            let ok = await modelManager.deleteModel(model.id)
                            if ok {
                                await modelManager.refreshLocalModels()
                            }
                        }
                    })
            }
        }
    }
}

// MARK: - Empty State with Quick Load recommendations

private struct ModelEmptyState: View {
    @Environment(\.ocoreaiTheme) private var theme
    // modelManager is @Observable passed from parent. Use stored property, not @State
    let modelManager: ModelManager
    @State private var quickLoading: String?

    init(modelManager: ModelManager) {
        self.modelManager = modelManager
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "brain.head.profile")
                .font(.ocoreaiText(36, weight: .light))
                .foregroundStyle(theme.textTertiary)
            Text(StringKey.noModelsLoaded.l)
                .font(.ocoreaiText(14))
                .foregroundStyle(theme.textSecondary)

            Text(StringKey.modelSearchQuickLoad.l)
                .font(.ocoreaiText(12, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
                .padding(.top, 8)

            // Quick load cards
            LazyVStack(spacing: 8) {
                ForEach(ModelManager.recommendedModels) { rec in
                    quickLoadCard(rec: rec)
                }
            }
        }
        .padding(16)
        .modifier(theme.cardStyle())
        .accessibilityLabel(StringKey.noModelsLoaded.l)
    }

    @ViewBuilder
    private func quickLoadCard(rec: ModelManager.RecommendedQuickModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu")
                .font(.ocoreaiText(14))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(rec.id)
                    .font(.ocoreaiText(13))
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Text(rec.descriptionKey.l)
                    .font(.ocoreaiText(10))
                    .foregroundStyle(theme.textTertiary)
            }

            Spacer()

            if quickLoading == rec.id {
                ZStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    // Stop lives on the quick row too. HIG: cancellable
                    // wherever progress shows. Bytes survive; next tap resumes.
                    if modelManager.isDownloading {
                        Button {
                            modelManager.cancelDownload()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.ocoreaiText(12))
                                .foregroundStyle(theme.textSecondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(StringKey.stopDownloadAction.l)
                        .accessibilityHint(StringKey.stopDownloadHint.l)
                    }
                }
            } else {
                Button {
                    Task {
                        quickLoading = rec.id
                        _ = await modelManager.quickLoad(rec)
                        quickLoading = nil
                    }
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.accent)
                }
                .accessibilityLabel("\(StringKey.a11yLoadModel.l) \(rec.id)")
            }
        }
        .padding(10)
        .background(theme.cardBg.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Live Model Card

private struct LiveModelCard: View {
    let model: ModelID
    let isDownloading: Bool
    let isServing: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(\.ocoreaiTheme) private var theme
    @State private var showDeleteAlert = false

    var body: some View {
        Button {
            onEdit()
        } label: {
            cardContent
        }
        .buttonStyle(.plain)
        .confirmationDialog(
            StringKey.modelViewDeleteConfirmTitle.l,
            isPresented: $showDeleteAlert,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                onDelete()
            } label: {
                Text(StringKey.modelViewDeleteConfirmAction.l)
            }
            Button(StringKey.modelViewDeleteCancelAction.l, role: .cancel) {}
        } message: {
            Text(String(format: StringKey.modelViewDeleteConfirmMessage.l, model.id))
        }
        .accessibilityLabel(StringKey.modelViewTapToEdit.l)
    }

    /// Determine the appropriate status from the model's lifecycle state.
    private var modelStatus: SPStatus {
        if isDownloading { return .starting }  // Blue = loading
        if isServing { return .running }  // Green = serving
        return .stopped  // Gray = idle
    }

    /// Accessibility label describing the current status.
    private var statusA11yLabel: String {
        if isDownloading { return StringKey.modelStartingLabel.l }
        if isServing { return StringKey.modelServingLabel.l }
        return StringKey.modelStoppedLabel.l
    }

    private var cardContent: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(theme.accentSoft).frame(width: 32, height: 32)
                Image(systemName: model.isVlm ? "eye" : "cpu")
                    .font(.ocoreaiText(13, weight: .medium))
                    .foregroundStyle(theme.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                // Model name + metadata pills row
                HStack(spacing: 6) {
                    Text(model.id)
                        .font(.ocoreaiText(15))
                        .fontWeight(.semibold)
                        .lineLimit(1)

                    // VLM badge
                    if model.isVlm {
                        Text(StringKey.modelInfoVLM.l)
                            .font(.ocoreaiMono(9))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 4))
                    }

                    // Context window badge
                    if !model.contextString.isEmpty {
                        Text(model.contextString)
                            .font(.ocoreaiMono(9))
                            .foregroundStyle(theme.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                theme.textTertiary.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 4))
                    }
                }

                // Detail row: tokenizer + vocab
                HStack(spacing: 12) {
                    if !model.tokenizer.isEmpty {
                        Label(model.tokenizer, systemImage: "text.format")
                            .font(.ocoreaiText(10))
                            .foregroundStyle(theme.textTertiary)
                    }
                    if !model.vocabString.isEmpty {
                        Label(model.vocabString, systemImage: "character.bubble.fill")
                            .font(.ocoreaiText(10))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
            }

            Spacer()

            if model.paramsCustomized {
                Image(systemName: "slider.horizontal.3").font(.ocoreaiText(11))
                    .foregroundStyle(theme.accent)
                    .accessibilityLabel(StringKey.modelParamTemperature.l)
                    .accessibilityHidden(true)
            }

            // Status pill: starting (blue) = loading, stopping (orange) = serving, running (green) = idle
            StatusPill(status: modelStatus, compact: false)
                .accessibilityLabel(statusA11yLabel)

            Button(role: .destructive) {
                showDeleteAlert = true
            } label: {
                Image(systemName: "trash")
                    .font(.ocoreaiText(12))
                    .foregroundStyle(.red.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StringKey.modelDeleteButton.l)

            Image(systemName: "gearshape").font(.ocoreaiText(12))
                .foregroundStyle(theme.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(8)
        .modifier(theme.cardStyle())
        // `.contain`: the card is a group (badges, status, delete button), not one string.
        // A bare label here would overwrite every leaf text with "Model: <id>" in the AX
        // tree (measured on the dashboard's tiles), erasing the pills and the delete action.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(StringKey.a11yModel.l): \(model.id)")
    }
}
