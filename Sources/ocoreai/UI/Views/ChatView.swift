// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ChatView. Streaming chat with model selector, mid-stream interrupt, suggestion chips
/// ViewModel + .task{await vm.load()} + ViewState state machine
/// Theme-driven: all colors resolve through @Environment(\.ocoreaiTheme)
/// @Observable pattern: @State + Observable instead of @StateObject
/// Accessibility: full VoiceOver support, Dynamic Type, reduced motion
/// Accessibility: ChatBubble uses accessibilityGroup() for semantic hierarchy
/// Reduced Motion: all animations respect .accessibilityReduceMotion

import SwiftUI

#if os(macOS)
import AppKit
#endif

#if os(macOS)
import UniformTypeIdentifiers
#endif

#if os(iOS)
import PhotosUI
#endif

/// Stable identity wrapper for chat messages. Uses UUID string for deterministic identity
///
/// Mirrors ChatMessage structure: flat `content` for compatibility + optional `parts`
/// for structured rendering (text/reasoning/toolCall/image segments).
///
/// `displayContent` is the rendering source: uses `parts` if available, falls back to `content`.
struct ChatBubbleMessage: Identifiable, Hashable {
    let id: String  // stable UUID-based identity
    let role: String
    let content: String
    /// Flat fallback text (compatibility + streaming)
    let parts: [TranscriptPart]?
    /// Structured semantic blocks
    let timestamp: Date
    let imageURLs: [String]
    /// Base64 data URLs for inline image preview
    let interrupted: Bool
    /// true when truncated by user cancel. Drives UI badge

    /// Rendering content: structured parts preferred, flat content as fallback
    var displayContent: String {
        if let parts, !parts.isEmpty {
            return parts.compactMap {
                switch $0 {
                case .text(let t): return t
                case .reasoning(let r): return r
                case .toolCall(let tc): return "[Tool: \(tc.name)]"
                case .compactionNote(let n):
                    return "[Compacted: \(n) earlier message(s) removed to fit the context window]"
                case .truncatedByBudget:
                    return "[Output truncated — may be incomplete]"
                case .emptyTurn: return nil
                case .image: return nil
                case .video: return nil
                }
            }.joined(separator: "\n")
        }
        return content
    }

    /// Has structured content for rich rendering?
    var hasParts: Bool {
        parts != nil && !(parts?.isEmpty ?? true)
    }

    init(id: String, role: String, content: String, timestamp: Date, imageURLs: [String] = []) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.imageURLs = imageURLs
        self.parts = nil
        self.interrupted = false
    }

    /// Convert ChatViewModel.ChatMessage → ChatBubbleMessage (preserves parts and interrupted)
    init(from cm: ChatMessage) {
        self.id = cm.id.uuidString
        self.role = cm.role
        self.content = cm.content
        self.parts = cm.parts
        self.timestamp = cm.timestamp
        self.imageURLs = cm.imageURLs
        self.interrupted = cm.interrupted
    }
}

struct ChatView: View {
    @State private var chatState: ChatState
    // Note: ModelManager is accessed via .shared singleton to avoid dual @State binding
    // of the same @Observable instance (SwiftUI observation reader collision → crash)
    @Environment(\.ocoreaiTheme) private var theme
    // Note: model selection stays view-local (selection state, not user content)
    @State private var currentModel = ""
    @State private var activeTask: Task<Void, Never>? = nil
    @State private var steerTask: Task<Void, Never>? = nil
    // NB: composer draft (chatState.inputText / pendingAttachments) lives in `ChatState.shared`,
    // lifted out of view-local @State so it survives TabDetailView recreation
    // (codex #46750 "preserve startup drafts"). Do NOT reintroduce @State copies.

    // NSEvent monitor handle. Disposed on .onDisappear to prevent leak
    #if os(macOS)
    @State private var _keyboardMonitor: Any? = nil
    #endif

    // Drag-and-drop feedback. HIG: a drop target must LOOK like one while a
    // drag hovers it. Ingest policy itself lives in ComposerIngest/ChatState.
    @State private var isDropTargeted = false

    /// This model's context window plus its provenance, resolved by the pool.
    /// Refreshed when the picked model changes, so the watermark can say whether
    /// the cap it is metering against came from the model or from the user.
    @State private var windowReport: ResolvedContextWindow =
        ResolvedContextWindow(tokens: nil, source: .unknown)

    // Multimodal controls panel. Collapsed by default
    @State private var showMultimodal = false

    /// Context details are deliberately opt-in: the composer keeps a small
    /// percentage, while the popover carries the exact token accounting.
    @State private var showsContextDetails = false

    // confirmation dialog for destructive operations (HIG requirement)
    @State private var showClearConfirmation = false

    // Image attachments. Lifted to ChatState.shared (codex #46750); binding below
    // references chatState.pendingAttachments directly.
    #if os(iOS)
    // iOS photo picker. PhotosPicker (iOS 16+, HIG-compliant)
    @State private var showPhotoPicker = false
    @State private var photoPickerItems: [PhotosUI.PhotosPickerItem] = []
    #endif

    // streaming reasoning block collapse state. Default COLLAPSED: the answer
    // is the product, raw thinking is a disclosure, not the first screen
    // (consumer-facing "breathable" default; owner can still expand inline).
    @State private var showStreamingReasoning = false

    // Shared settings observation. Per-turn telemetry is an owner opt-in
    // (consumer default OFF), see SettingsState.showPerformanceMetrics.
    @State private var settingsState: SettingsState

    init() {
        _chatState = State(initialValue: ChatState.shared)
        _settingsState = State(initialValue: SettingsState.shared)
    }

    /// Dispose NSEvent monitor handle. Cancels DispatchSource to break RC cycle on tab switch
    private func disposeKeyboardMonitor() {
        #if os(macOS)
        if let monitor = self._keyboardMonitor as? DispatchSource {
            monitor.cancel()
        }
        self._keyboardMonitor = nil
        #endif
    }

    private var isStreaming: Bool {
        // Use loading as the primary signal. ActiveTask is only for cancellation
        chatState.loading
    }

    private var isConnected: Bool {
        chatState.connected
    }

    private var models: [String] {
        ModelManager.shared.modelIdStrings()
    }

    private var defaultModelID: String {
        OcoreaiEngine.shared.activeEnginePool?.config.defaultModelId ?? ""
    }

    /// Model id the chat is bound to: the selected model, or the pool's configured
    /// default when none is selected. Same resolution the send path uses.
    private var resolvedModelId: String {
        currentModel.isEmpty ? defaultModelID : currentModel
    }

    /// Only an explicit picker choice may change the bound model. Session
    /// restoration updates `currentModel` separately and must not fork a chat.
    private func selectModel(_ model: String) {
        currentModel = model
        chatState.selectModel(model, defaultModelID: defaultModelID)
    }

    /// Composer model menu. The menu presents above the composer on macOS and iOS.
    private var modelSelectorMenu: some View {
        Menu {
            ForEach(models, id: \.self) { model in
                Button {
                    selectModel(model)
                } label: {
                    HStack {
                        Text(model)
                        Spacer()
                        if model == currentModel {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            Divider()
            Button {
                selectModel("")
            } label: {
                HStack {
                    Text(StringKey.defaultModel.l)
                    Spacer()
                    if currentModel.isEmpty {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                    }
                }
            }
        } label: {
            Label(
                resolvedModelId.isEmpty ? StringKey.noModelSelected.l : resolvedModelId,
                systemImage: "brain",
            )
            .font(.ocoreaiText(11))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 180, alignment: .leading)
        }
        .accessibilityLabel(StringKey.modelSelectorLabel.l)
        .accessibilityValue(
            resolvedModelId.isEmpty ? StringKey.modelSelectorValueDefault.l : resolvedModelId)
    }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader
            Divider().accessibilityHidden(true)
            messageList
            if showMultimodal {
                Divider().accessibilityHidden(true)
                MultimodalControls()
                    .padding(.horizontal)
                    .padding(.top, 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            inputBar
        }
        .background(theme.windowBg)
        //  .task{} lifecycle: start health polling + load models
        .task {
            chatState.start()
            // Boot resume must not depend on ever opening the 会话 page (the owner's
            // route is 仪表盘 → 聊天); restore binds the transcript inside SessionManager.
            await SessionManager.shared.ensureRestored()
            await ModelManager.shared.loadModels()
            let idStrings = ModelManager.shared.modelIdStrings()
            // The picker shows the model the bound transcript was written with.
            // Seeding the list default instead mismatches `activeModelId`, and the
            // next model-change creates a fresh session — forking the open chat.
            if currentModel.isEmpty {
                if let bound = chatState.activeModelId, !bound.isEmpty {
                    currentModel = bound
                } else if idStrings.isEmpty {
                    // No local models yet. Use configured default model ID
                    currentModel =
                        OcoreaiEngine.shared.activeEnginePool?.config.defaultModelId ?? ""
                } else {
                    currentModel = idStrings.first ?? ""
                }
            }
        }
        // Provenance rides the model picker: switching models re-reads that model's
        // window (override -> declared -> unknown) from the SAME resolver the engine
        // budgets with.
        .task(id: currentModel) {
            windowReport = await ModelManager.shared.resolvedContextWindow(for: currentModel)
        }
        // dispose keyboard monitor on disappear to prevent event monitor leak
        .onDisappear {
            disposeKeyboardMonitor()
            chatState.stop()
        }
        // dispose-before-register. Rapid tab switching spawns duplicate monitors
        // that outlive the view because onDisappear never fires for the replaced view
        #if os(macOS)
        .onAppear {
            disposeKeyboardMonitor()
            _keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let cmd = event.modifierFlags.contains(.command)
                let opt = event.modifierFlags.contains(.option)
                // ⌘+Return. Send message (even when TextField not focused).
                // P2 fix: use keyEquivalent instead of hardcoded keyCode (keyCode varies by layout).
                if cmd && event.characters == "\r" {
                    guard !isStreaming else { return event }
                    guard chatState.inputText.trimmingCharacters(in: .whitespaces).isEmpty else {
                        sendMessage()
                        return NSEvent()
                    }
                    return event
                }
                // ⌘+Option+M. Toggle multimodal panel
                if cmd && opt, let c = event.characters {
                    if c.lowercased() == "m" {
                        showMultimodal.toggle()
                        return NSEvent()
                    }
                }
                // Esc. Interrupt streaming (keyboard-only work style, HIG inputs;
                // mirrors codex TUI Esc→interrupt). Guarded on isStreaming so Esc
                // always falls through to TextField/editing when idle.
                if event.keyCode == 53 && isStreaming {
                    stopStreaming()
                    return NSEvent()
                }
                return event
            }
        }
        #endif
        // Session selection reloads the transcript at its declaration site
        // (SessionManager.selectSession). A view-side observer here was measured
        // (12-19) to fire never: selection happens on the 会话 page, where this
        // view is not installed, and 聊天 then showed the welcome state over an
        // 8-message session.
        // Voice loop: observe MultimodalState.pendingVoiceTranscript via @Observable,
        // replaces NotificationCenter (avoids cross-module coupling through @Observable singleton)
        #if os(macOS)
        .onChange(of: MultimodalState.shared.pendingVoiceTranscript) { _, transcript in
            if let transcript, !transcript.isEmpty {
                sendVoiceMessage(transcript)
            }
        }
        #endif
        // 自主回路切片 1+4：点"查看"= 批准 → 只读观察 + 对话注入 + 草稿入输入框。
        // 观察消息 role="system"（`ChatView:707` 把它提进 systemPrompt，模型下一轮可见）。
        .onChange(of: AppState.shared.proactiveObservation) { _, obs in
            guard let obs, !obs.text.isEmpty else {
                AppState.shared.proactiveObservation = nil
                return
            }
            ChatState.shared.messages.append(ChatMessage(role: "system", content: obs.text))
            chatState.inputText = obs.draft
            AppState.shared.proactiveObservation = nil
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    chatState.startNewChat()
                } label: {
                    Label(StringKey.newChat.l, systemImage: "square.and.pencil")
                }
                .accessibilityLabel(StringKey.newChat.l)
                .accessibilityHint(StringKey.newChatHint.l)
                .disabled(isStreaming || resolvedModelId.isEmpty)
            }
            // HIG-02: destructive non-modal operations shouldn't be in .primaryAction,
            //  .automatic is the neutral placement for secondary/destructive toolbar items
            ToolbarItem(placement: .automatic) {
                Button(role: .destructive) {
                    showClearConfirmation = true
                } label: {
                    Label(StringKey.clear.l, systemImage: "trash")
                }
                .accessibilityLabel(StringKey.clearConversationLabel.l)
                .accessibilityHint(StringKey.clearConversationHint.l)
                .disabled(isStreaming)
            }
        }
        // confirmation dialog for clear conversation (HIG: destructive actions must confirm)
        .confirmationDialog(
            StringKey.clearConversationTitle.l,
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(StringKey.clearAllAction.l, role: .destructive) {
                chatState.resetConversation()
            }
            Button(StringKey.cancelButton.l, role: .cancel) {}
        } message: {
            Text(StringKey.clearConversationMessage.l)
        }
        // P0: Show error banner when chat inference fails
        .overlay(alignment: .bottom) {
            InferenceErrorOverlay(chatState: chatState)
        }
        // P1: Transient channel shift toast (auto-dismiss 3s)
        .overlay(alignment: .bottom) {
            ChannelShiftToastOverlay(toast: AppState.shared.channelShiftToast)
        }
        // Agent approval banner. Codex `ExecApprovalRequest` → 三档裁决
        .overlay(alignment: .bottom) {
            ApprovalBanner(appState: AppState.shared)
        }
        // B4 fix: removed .sheet. Model search/load already available via Models tab
        // A session load is not a model choice. Refresh only the picker; calling
        // onModelChanged here would fork the session being reopened.
        .onChange(of: chatState.sessionBindingRevision) { _, _ in
            guard let bound = chatState.activeModelId, !bound.isEmpty else { return }
            currentModel = bound
        }
        // `.contain`: a bare label on the page root reached the composer (measured in the
        // live AX tree) — attach/toggle/send/field all announced "聊天 ocoreai" and lost
        // their own labels. As a named group the page keeps its description instead.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StringKey.chatLabel.l)
        // iOS photo picker sheet. PhotosPicker (iOS 16+, HIG-compliant)
        #if os(iOS)
        .sheet(isPresented: $showPhotoPicker) {
            // `label:` on the `maxSelectionCount:` init expects a `@Sendable () -> some View`
            // closure (SwiftUI overlay, iOS 27 SDK). Use the positional String-title init
            // (no `label:` param). SDK-verified (L148, `S : StringProtocol`).
            PhotosUI.PhotosPicker(
                StringKey.attachFiles.l,
                selection: $photoPickerItems,
                maxSelectionCount: 5,
                preferredItemEncoding: .automatic
            )
            .onChange(of: photoPickerItems) {
                processPhotoPickerItems(Array(photoPickerItems))
            }
        }
        #endif
    }

    // MARK: - Header

    private var chatHeader: some View {
        HStack(spacing: 6) {
            Spacer()

            Circle()
                .fill(isConnected ? theme.greenDot : theme.amberDot)
                .frame(width: 6, height: 6)
                .shadow(
                    color: (isConnected ? theme.greenDot : theme.amberDot).opacity(0.4), radius: 2
                )
                .accessibilityHidden(true)
            Text(isConnected ? StringKey.localLabel.l : StringKey.chatLoading.l)
                .font(.ocoreaiText(10))
                .foregroundStyle(theme.textSecondary)
                .accessibilityLabel(
                    isConnected ? StringKey.chatConnected.l : StringKey.chatLoading.l)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Message List

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if chatState.messages.isEmpty, chatState.responseText.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(chatState.messages) { msg in
                            ChatBubble(message: ChatBubbleMessage(from: msg))
                                .id(msg.id)
                        }
                        // Streaming preview. Show assistant's partial response in real-time.
                        // P0-2 fix: use responseTextDisplay (strips <thinking> tags) so raw
                        // reasoning markup doesn't render in the live preview.
                        if !chatState.responseTextDisplay.isEmpty {
                            VStack(spacing: 4) {
                                ChatHeader(isUser: false, timestamp: Date())
                                // collapsible streaming reasoning block,
                                // users can toggle visibility via header button.
                                if !chatState.currentReasoningText.isEmpty {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Button {
                                            withAnimationRespectingAccessibility {
                                                showStreamingReasoning.toggle()
                                            }
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: "brain")
                                                    .font(.ocoreaiText(10))
                                                    .foregroundStyle(theme.textTertiary)
                                                Text(StringKey.systemReasoningSection.l)
                                                    .font(.ocoreaiText(11, weight: .medium))
                                                    .foregroundStyle(theme.textTertiary)
                                                Spacer()
                                                Image(
                                                    systemName: showStreamingReasoning
                                                        ? "chevron.down" : "chevron.right"
                                                )
                                                .font(.ocoreaiText(9))
                                                .foregroundStyle(theme.textTertiary)
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 4)
                                        }
                                        .buttonStyle(.plain)
                                        // Disclose control: it is the ONLY
                                        // expand/collapse affordance. The body
                                        // appears inline when expanded, so the
                                        // button keeps full a11y here; state is
                                        // exposed via .accessibilityValue. Was
                                        // `accessibilityHidden(true)` under the
                                        // "body is always inline" assumption,
                                        // which held only when it defaulted
                                        // expanded.
                                        .accessibilityValue(
                                            showStreamingReasoning
                                                ? StringKey.a11yThinkingExpanded.l
                                                : StringKey.a11yThinkingCollapsed.l)
                                        if showStreamingReasoning {
                                            Text(chatState.currentReasoningText)
                                                .font(.ocoreaiText(13))
                                                .foregroundStyle(theme.textSecondary)
                                                .lineSpacing(2)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 8)
                                                .background(
                                                    theme.cardBg,
                                                    in: RoundedRectangle(cornerRadius: 8))
                                        }
                                    }
                                    .padding(.horizontal, 4)
                                    .background(
                                        theme.cardBg, in: RoundedRectangle(cornerRadius: 14)
                                    )
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    .animation(
                                        reduceMotion
                                            ? nil
                                            : .spring(response: 0.25, dampingFraction: 0.9),
                                        value: chatState.currentReasoningText)
                                }
                                MarkdownMessage(content: chatState.responseTextDisplay)
                                    .opacity(0.85)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                                // Live streaming metrics indicator. Owner opt-in only.
                                // Consumer-facing default: the answer streams clean;
                                // tok/s / TTFT / token meters ("how many liters of
                                // air") are surfaced only when the owner enables them
                                // in Settings → Performance.
                                // The tok/s half of this row cannot render as written: interim
                                // chunks carry `tokPerSec: nil` (`DirectInferenceClient.swift:545`)
                                // and the rate rides the terminal chunk (:627), which lands in the
                                // same MainActor turn that clears `responseText` and sets
                                // `loading = false` (`ChatState.chat()`'s common exit),
                                // so by the first frame that could
                                // draw it, `isStreaming` is already false. Measured: zero sightings
                                // across two live turns polled at 20 ms. The fix is a placement
                                // call (a finished turn's rate), not a value to fabricate.
                                if isStreaming && settingsState.showPerformanceMetrics {
                                    HStack(spacing: 8) {
                                        if let tok = chatState.currentTokPerSec {
                                            Text(
                                                "\(String(format: "%.1f", tok)) \(StringKey.tokPerSec.l)"
                                            )
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(theme.textTertiary)
                                        }
                                        Divider().frame(height: 12)
                                        if let ttft = chatState.currentTTFTMs {
                                            Text(
                                                "\(StringKey.chatTTFT.l) \(String(format: "%.0f", ttft))ms"
                                            )
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(theme.textTertiary)
                                        }
                                        if let rtc = chatState.currentReasoningTokenCount {
                                            Divider().frame(height: 12)
                                            Text(String(format: StringKey.reasoningTokMeter.l, rtc))
                                                .font(.system(.caption, design: .monospaced))
                                                .foregroundStyle(theme.textTertiary)
                                        }
                                        if let proposed = chatState.currentMTPDraftProposed,
                                            let accepted = chatState.currentMTPDraftAccepted
                                        {
                                            Divider().frame(height: 12)
                                            Text(
                                                String(
                                                    format: StringKey.mtpMeter.l, accepted, proposed
                                                )
                                            )
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(theme.textTertiary)
                                        }
                                    }
                                    .transition(.opacity)
                                }
                            }
                            .padding()
                            // `.contain` so the reader reaches the streaming text:
                            // a container `.accessibilityLabel` without an
                            // `.accessibilityElement` overwrites every leaf's content
                            // (header, answer, meters) with the label.
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(StringKey.assistantTyping.l)
                            .accessibilityHidden(false)
                        } else if isStreaming {
                            // No text yet. Show typing indicator with phase context
                            // so users see what the engine is actually doing instead
                            // of staring at three bouncing dots.
                            HStack {
                                Spacer(minLength: 26)  // Align with assistant avatar
                                VStack(alignment: .leading, spacing: 10) {
                                    TypingIndicator()
                                    if let phaseLabel = chatState.phaseLabel {
                                        Text(phaseLabel)
                                            .font(.ocoreaiText(10))
                                            .foregroundStyle(theme.textTertiary)
                                            .lineLimit(1)
                                            .accessibilityHidden(true)
                                    }
                                    // P0: Lane badge, which pipeline served this turn:
                                    // Metal (GPU), CoreAI (ANE, where available), or the
                                    // guard lane (caches/speculation dropped). It is not a
                                    // claim that the compute device was switched: the Metal
                                    // device is fixed when the ModelContainer loads.
                                    if let ch = chatState.currentComputeChannel {
                                        HStack(spacing: 4) {
                                            Image(systemName: ch.badgeIcon)
                                            Text(ch.badgeLabel)
                                        }
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(ComputeChannelUI.colorFor(ch))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            ComputeChannelUI.colorFor(ch).opacity(0.12),
                                            in: Capsule()
                                        )
                                        .transition(.opacity)
                                    }
                                }
                            }
                            .padding()
                            .transition(.opacity)
                            // No container label: `TypingIndicator` folds and names
                            // itself, and a label without an `.accessibilityElement`
                            // here would overwrite its leaf texts instead of naming
                            // the row.
                        }
                        // Scroll anchor for automatic scroll-to-bottom
                        Color.clear
                            .frame(height: 1)
                            .id("bottom")
                    }
                    .padding()
                }
            }
            // HIG: keep scroll indicators visible so users can manually scroll
            // when not at the bottom of the chat.
            //  .scrollIndicators(.automatic) is the default; we do not force .never.
            //  .defaultScrollAnchor is the native SwiftUI mechanism for chat auto-scroll.
            // Applied here so the framework keeps bottom-aligned during token-by-token growth.
            // The two .onChange handlers below handle explicit state transitions
            // (new message added / responseText cleared) where the anchor alone is insufficient.
            .defaultScrollAnchor(.bottom)
            .onChange(of: chatState.messages.count) {
                withAnimationRespectingAccessibility {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: chatState.responseText) {
                withAnimationRespectingAccessibility {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
        .accessibilityLabel(StringKey.messagesLabel.l)
    }

    // MARK: - Streaming Preview

    // streamingPreview dead code removed. MessageList renders inline (lines 290–310)

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.ocoreaiText(44, weight: .light))
                .foregroundStyle(theme.textTertiary)
                .accessibilityHidden(true)

            Text(StringKey.chatWelcomeTitle.l)
                .font(.ocoreaiText(22))

            Text(StringKey.chatWelcomeDesc.l)
                .font(.ocoreaiText(14))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding()

            LazyVStack(spacing: 8) {
                suggestionChip(StringKey.chatSuggestionExplainMlx.l)
                suggestionChip(StringKey.chatSuggestionCompareCoreAi.l)
                suggestionChip(StringKey.chatSuggestionDebugSwiftui.l)
            }
            .padding(.top, 8)
        }
        .padding(40)
        .transition(.opacity)
    }

    private func suggestionChip(_ text: String) -> some View {
        Button {
            chatState.inputText = text
        } label: {
            Text(text)
                .font(.ocoreaiText(13))
                .foregroundStyle(theme.accent)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.accentSoft)
                .clipShape(Capsule())
        }
        .accessibilityLabel("\(StringKey.suggestionHint.l): \(text)")
        .accessibilityHint(StringKey.suggestionHint.l)
    }

    // MARK: - Session Context Watermark

    /// Session-level context window watermark (used / window).
    /// The compact control stays in the composer; exact tokens and provenance
    /// open in a popover. A `nil` window (model has no configured cap) hides
    /// the control entirely — codex `unknown` path: no fabricated budget.
    /// Resolved through the codex-aligned `ContextRemaining` pure function so
    /// UI and the `get_context_remaining` tool stay on one definition.
    @ViewBuilder private var contextWatermark: some View {
        if let used = chatState.contextUsedTokens,
            let remaining = chatState.contextRemainingTokens,
            let limit = chatState.contextWindowLimit
        {
            let fraction = min(1.0, Double(used) / Double(limit))
            // HIG status visibility: the meter must READ its pressure. An
            // always-accent bar says nothing at 100%. Tier by fraction like a
            // disk gauge: calm → amber (compact soon) → red (turn will wall).
            let meterColor: Color =
                fraction >= 0.95
                ? theme.tintRed : fraction >= 0.8 ? theme.tintOrange : theme.accent
            Button {
                showsContextDetails.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "circle.circle")
                        .font(.ocoreaiText(10))
                    Text("\(Int(fraction * 100))%")
                        .font(.ocoreaiText(11, weight: .medium))
                        .monospacedDigit()
                }
                .foregroundStyle(meterColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(theme.inputBg, in: Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsContextDetails, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(meterColor)
                        .accessibilityLabel(StringKey.contextMeterLabel.l)
                        .accessibilityValue(
                            String(format: StringKey.contextMeter.l, used, limit, remaining))
                    Text(
                        String(format: StringKey.contextMeter.l, used, limit, remaining)
                    )
                    .font(.system(.body, design: .monospaced))
                    // Where this limit came from. Labelled only when the number the pool
                    // reports is the number being metered: a caption that describes a
                    // different window than the bar is measuring would be a worse lie
                    // than no caption at all.
                    if windowReport.tokens == limit,
                        let provenance = ContextWindowPolicy.provenanceLabel(for: windowReport)
                    {
                        Text(provenance)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                .padding(14)
                .frame(width: 250, alignment: .leading)
            }
            .accessibilityLabel(StringKey.contextMeterLabel.l)
            .accessibilityValue(
                String(format: StringKey.contextMeter.l, used, limit, remaining))
        }
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        VStack(spacing: 8) {
            // Attachment preview strip. Shows thumbnails of attached images
            if !chatState.pendingAttachments.isEmpty {
                HStack(spacing: 8) {
                    ForEach(chatState.pendingAttachments) { attachment in
                        ZStack(alignment: .topTrailing) {
                            InlineImagePreview(dataURL: attachment.dataURL)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .background(theme.inputBg)

                            Button {
                                chatState.pendingAttachments.removeAll { $0.id == attachment.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.ocoreaiText(10))
                                    .foregroundStyle(theme.redDot)
                                    .background(theme.cardBg, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: 4, y: 4)
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal)
                .frame(height: 56)
            }

            // Recover 片 1：任务态面板（update_plan 持久化快照；nil/空 = 不渲染 = 零 chrome 噪声）
            if let planSnapshot = PlanTaskStore.shared.current, !planSnapshot.items.isEmpty {
                PlanCard(snapshot: planSnapshot)
                    .padding(.horizontal)
            }

            // 自主回路切片 1：主动建议条（只提案、永不自动执行；点"查看"= 填入输入框待审）
            ProactiveSuggestionBar(appState: AppState.shared)

            // Composer surface: the text is the primary layer and its controls
            // share the same visual container. Keeping the field opaque would
            // create a second card inside the composer.
            VStack(spacing: 10) {
                TextField(StringKey.chatPlaceholder.l, text: $chatState.inputText, axis: .vertical)
                    .font(.ocoreaiText(15))
                    .textFieldStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 42)
                    .submitLabel(.send)
                    .onSubmit { sendMessage() }
                    .accessibilityLabel(StringKey.messageInputLabel.l)
                    .accessibilityHint(StringKey.messageInputHint.l)

                HStack(spacing: 8) {
                    // Attachment button
                    Button {
                        pickImages()
                    } label: {
                        Image(systemName: "plus.circle")
                            .font(.title3)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StringKey.attachFiles.l)
                    .accessibilityHint(StringKey.attachFilesHint.l)

                    Button {
                        showMultimodal.toggle()
                    } label: {
                        Image(systemName: "camera.viewfinder")
                            .font(.title3)
                            .foregroundStyle(showMultimodal ? theme.accent : theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StringKey.multimodalToggleLabel.l)
                    .accessibilityHint(StringKey.multimodalToggleHint.l)

                    modelSelectorMenu
                    ReasoningEffortPicker(modelId: resolvedModelId)
                    contextWatermark
                    Spacer(minLength: 4)

                    Button {
                        if isStreaming {
                            // Streaming + text present → this is a STEER (route it live);
                            // the stop control remains reachable via the dedicated
                            // stop affordance once the field is empty, and Esc anywhere.
                            let trimmed = chatState.inputText.trimmingCharacters(
                                in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                stopStreaming()
                            } else {
                                sendVoiceMessage(trimmed)
                            }
                        } else {
                            sendMessage()
                        }
                    } label: {
                        if isStreaming {
                            Image(
                                systemName:
                                    chatState.inputText.trimmingCharacters(
                                        in: .whitespacesAndNewlines
                                    ).isEmpty
                                    ? "stop.circle.fill" : "bolt.circle.fill"
                            )
                            .font(.title2)
                            .foregroundStyle(
                                chatState.inputText.trimmingCharacters(
                                    in: .whitespacesAndNewlines
                                ).isEmpty
                                    ? theme.redDot : theme.accent
                            )
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        isStreaming
                            ? (chatState.inputText.trimmingCharacters(
                                in: .whitespacesAndNewlines
                            ).isEmpty
                                ? StringKey.stopStreamingLabel.l : StringKey.composerSteerLabel.l)
                            : StringKey.sendMessageLabel.l
                    )
                    .accessibilityHint(
                        isStreaming
                            ? StringKey.composerSteerHint.l : StringKey.sendMessageHint.l
                    )
                    // Stop stays reachable while streaming; plain send needs content.
                    .disabled(
                        !isStreaming
                            && chatState.inputText.trimmingCharacters(in: .whitespaces).isEmpty
                            && chatState.pendingAttachments.isEmpty)
                }
                // Steering queue chip. Truthful badge: engine drains decrement it,
                // turn-end flush zeroes it. Only ever visible while streaming.
                if chatState.pendingSteerCount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.badge.clock")
                            .font(.ocoreaiText(9))
                        Text("\(StringKey.composerSteerQueued.l) · \(chatState.pendingSteerCount)")
                            .font(.ocoreaiText(10, weight: .medium))
                    }
                    .foregroundStyle(theme.accent)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(StringKey.composerSteerQueued.l) \(chatState.pendingSteerCount)")
                }
            }
            .padding(10)
            .background(
                theme.cardBg, in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(theme.inputBorder.opacity(0.6), lineWidth: 0.5)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 12)
        // MARK: - Front door: what the user holds in their hand reaches the agent
        // Policy = ComposerIngest, funnel = ChatState.ingestFileURLs. The same
        // door the picker now uses, so drop / paste / pick can never disagree.
        .dropDestination(for: URL.self) { urls, _ in
            chatState.ingestFileURLs(urls).landed > 0
        } isTargeted: { targeted in
            // HIG: a drop target must LOOK like one while a drag hovers it.
            isDropTargeted = targeted
        }
        // Selected text dragged in is content, not a refusal.
        .dropDestination(for: String.self) { strings, _ in
            let dropped = strings.joined()
            guard !dropped.isEmpty else { return false }
            chatState.inputText += dropped
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(
                        theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 3])
                    )
                    .background(
                        theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14)
                    )
                    .overlay {
                        Label(StringKey.dropFilesHint.l, systemImage: "tray.and.arrow.down.fill")
                            .font(.ocoreaiText(12, weight: .semibold))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(theme.cardBg, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(theme.accent.opacity(0.4), lineWidth: 0.5))
                    }
                    .allowsHitTesting(false)
            }
        }
        #if os(macOS)
        // ⌘V on a screenshot or a Finder copy. The field editor sometimes keeps
        // ⌘V for itself, which is why Edit ▸ Paste Image or Files (⇧⌘V) exists
        // as the guaranteed route. This is the one people actually reach for.
        .onPasteCommand(of: [.fileURL, .image, .png, .jpeg, .tiff, .heic]) { providers in
            Task { @MainActor in
                await chatState.ingest(itemProviders: providers)
            }
        }
        #endif
    }

    // MARK: - Image Picker

    /// Image picker. Disk I/O and compression offloaded to background to avoid main-thread blocking
    @MainActor
    private func pickImages() {
        #if os(macOS)
        let panel = NSOpenPanel()
        // The button has always been labelled "Attach Files", so the panel must
        // offer FILES: allowed types DERIVE from the ingest policy, so "what the
        // panel offers" and "what the engine accepts" can never drift apart again.
        panel.allowedContentTypes = ComposerIngest.allowedContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true

        panel.begin { response in
            guard response == .OK else { return }
            // One funnel for every door (drop / paste / picker): size caps,
            // compression, and honest per-file refusals live in the funnel.
            chatState.ingestFileURLs(panel.urls)
        }
        #else
        // iOS. Present PhotosPicker sheet (iOS 16+, HIG-compliant)
        showPhotoPicker = true
        #endif
    }

    #if os(iOS)
    // Process PhotosPicker items: load image data, compress, create base64 attachments
    private func processPhotoPickerItems(_ items: [PhotosUI.PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task.detached(priority: .utility) {
            let maxFileSize = 10 * 1024 * 1024
            var attachmentsToAppend: [ChatState.AttachedImage] = []
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        continue
                    }
                    guard data.count <= maxFileSize else {
                        continue
                    }
                    let compressed = compressImage(data)
                    attachmentsToAppend.append(
                        ChatState.AttachedImage(
                            dataURL: "data:image/jpeg;base64,\(compressed.base64EncodedString())"
                        ))
                } catch {
                    // Skip items that fail to load
                }
            }
            await MainActor.run {
                ChatState.shared.pendingAttachments.append(contentsOf: attachmentsToAppend)
            }
        }
    }
    #endif

    // MARK: - Actions

    private func sendMessage() {
        sendVoiceMessage(chatState.inputText.trimmingCharacters(in: .whitespaces))
    }

    // Voice-to-voice: send transcript from STT. Skips setting chatState.inputText
    // so the user can still type while voice loop is active
    private func sendVoiceMessage(_ text: String) {
        let hasText = !text.isEmpty
        guard hasText || !chatState.pendingAttachments.isEmpty else { return }
        // Mid-turn steering: while a stream is active, a send is NOT a new
        // request. It is a course-correction. Route to the steer path instead
        // of swallowing it behind the old `!isStreaming` guard (that guard made
        // the live agent deaf to the user for the whole turn. The chat-shell
        // failure mode; Hermes-style steering is the fix). Attachments/voice
        // do not steer (queue-only modalities need a fresh turn) → fall back.
        if isStreaming {
            guard hasText, chatState.pendingAttachments.isEmpty, steerTask == nil else { return }
            let originalInput = chatState.inputText
            steerTask = Task { @MainActor in
                let accepted = await chatState.submitSteer(text)
                if accepted {
                    // Do not erase text typed while the durable write was in flight.
                    if chatState.inputText == originalInput {
                        chatState.inputText = ""
                    } else if chatState.inputText.hasPrefix(originalInput) {
                        chatState.inputText = String(
                            chatState.inputText.dropFirst(originalInput.count))
                    }
                }
                steerTask = nil
            }
            return
        }
        let modelID = resolvedModelId
        // A turn must not run a model with no generation head, nor begin an unconfirmed
        // download (P12): both gates run before the composer is touched, so the typed
        // text survives the refusal and the banner offers the confirmed act.
        if chatState.refuseTurnIfModelIsEmbedder(modelID) { return }
        if chatState.refuseTurnIfModelNotDownloaded(modelID) { return }
        chatState.inputText = ""
        let currentAttachments = chatState.pendingAttachments
        chatState.pendingAttachments.removeAll()

        // Use regular Task (not detached) so cancellation propagates
        // and MainActor context is captured for updating chatState
        // Reset activeTask on completion so isStreaming unblocks future sends
        // Pure-image send: pass empty text (no hard-coded English placeholder into
        // the user bubble / SQLite); attachment thumbnails render inline instead.
        activeTask = Task { @MainActor in
            await chatState.chat(
                text.isEmpty ? "" : text, model: modelID, attachments: currentAttachments)
            activeTask = nil
        }
    }

    private func stopStreaming() {
        // P0-3: propagate cancellation to both the Task layer and the InferenceCancellation layer
        chatState.cancelInference()
        activeTask?.cancel()
    }
}

// MARK: - Chat Bubble

struct ChatBubble: View {
    let message: ChatBubbleMessage

    @Environment(\.ocoreaiTheme) private var theme

    // Edit-and-resend lives on the shared state so a row recreation cannot
    // discard a half-typed correction; same singleton pattern as ChatView.
    @State private var chatState: ChatState = .shared
    @State private var hovering = false
    @FocusState private var editorFocused: Bool

    private var isUser: Bool {
        message.role == "user"
    }

    private var messageUUID: UUID? {
        UUID(uuidString: message.id)
    }

    private var isEditing: Bool {
        isUser && messageUUID != nil && chatState.editingMessageID == messageUUID
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if !isUser {
                Image(systemName: "cpu")
                    .font(.ocoreaiText(12, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 26, height: 26)
                    .background(theme.accentSoft)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                ChatHeader(isUser: isUser, timestamp: message.timestamp)

                // Inline image previews (from user chatState.pendingAttachments)
                if !message.imageURLs.isEmpty {
                    imagePreview
                }

                // Edit mode replaces the bubble in place (HIG: keep the user
                // where they are. A sheet would move the thing they are fixing).
                if isEditing {
                    editEditor
                } else if let parts = message.parts, !parts.isEmpty, !isUser {
                    // Structured content takes precedence over flat content
                    TranscriptContentView(parts: parts, isUser: isUser)
                } else {
                    // Fallback: flat content (legacy messages + user input)
                    ChatMessageInner(text: message.displayContent, isUser: isUser)
                }
                // Interrupted indicator. Shows when generation was cancelled
                if message.interrupted, !isUser {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.circle")
                            .font(.ocoreaiText(10))
                            .accessibilityHidden(true)
                        Text(StringKey.interruptedLabel.l)
                            .font(.ocoreaiText(10))
                    }
                    .foregroundStyle(.tertiary)
                }

                // Recoverability affordance: correct the instruction in place
                // instead of appending a correction underneath the wrong answer.
                // Always present at low opacity (a hidden affordance is not an
                // affordance), brighter on hover.
                if isUser, !isEditing {
                    Button {
                        guard let uuid = messageUUID else { return }
                        chatState.beginEdit(id: uuid, text: message.content)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pencil")
                            Text(StringKey.editMessage.l)
                        }
                        .font(.ocoreaiText(10))
                        .foregroundStyle(hovering ? theme.accent : theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StringKey.editAndResend.l)
                }
            }
            // `.contain` so the reader reaches the message's own text: a bare label +
            // `.isStaticText` here announced the bubble as one repeated speaker name and
            // buried the content (same container-label overwrite measured on the dashboard).
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                "\(isUser ? StringKey.youLabel.l : StringKey.ocoreaiLabel.l) — \(message.timestamp, formatter: timeFormatter)"
            )
            .contextMenu {
                #if os(macOS)
                Button(StringKey.copyMessage.l) {
                    NSPasteboard.general.setString(message.content, forType: .string)
                }
                if message.role == "user" {
                    Divider()
                    Button(StringKey.editAndResend.l) {
                        guard let uuid = UUID(uuidString: message.id) else { return }
                        chatState.beginEdit(id: uuid, text: message.content)
                    }
                    Button(StringKey.regenerateMessage.l) {
                        guard let uuid = UUID(uuidString: message.id) else { return }
                        ChatState.shared.resendFromMessage(with: uuid)
                    }
                }
                #else
                Button(StringKey.copyMessage.l) {
                    UIPasteboard.general.string = message.content
                }
                if message.role == "user" {
                    Divider()
                    Button(StringKey.editAndResend.l) {
                        guard let uuid = UUID(uuidString: message.id) else { return }
                        chatState.beginEdit(id: uuid, text: message.content)
                    }
                    Button(StringKey.regenerateMessage.l) {
                        guard let uuid = UUID(uuidString: message.id) else { return }
                        ChatState.shared.resendFromMessage(with: uuid)
                    }
                }
                #endif
            }
            .onHover { hovering = $0 }

            if isUser { Spacer(minLength: 16) }
        }
    }

    // MARK: Edit-and-resend editor

    private var editorText: Binding<String> {
        Binding(
            get: { chatState.editingText },
            set: { chatState.editingText = $0 }
        )
    }

    private func submitEdit() {
        guard let uuid = messageUUID else { return }
        Task { @MainActor in
            await chatState.commitEdit(of: uuid)
        }
    }

    private var editEditor: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: editorText)
                .font(.ocoreaiText(13))
                .foregroundStyle(theme.text)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 64, maxHeight: 220)
                .background(theme.inputBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(theme.accent, lineWidth: 1)
                )
                .focused($editorFocused)
                .onAppear { editorFocused = true }
            HStack(spacing: 8) {
                Text(StringKey.editShortcutHint.l)
                    .font(.ocoreaiText(10))
                    .foregroundStyle(theme.textTertiary)
                Button(StringKey.cancelButton.l) {
                    chatState.cancelEdit()
                }
                .keyboardShortcut(.cancelAction)
                Button(StringKey.editSendAction.l) {
                    submitEdit()
                }
                // ⌘↵ resends. Deliberately NOT .defaultAction: a default button
                // claims plain ↵ for the whole window, which would make it
                // impossible to type a newline in this very editor.
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
            }
        }
        .accessibilityElement(children: .contain)
    }

    // Create on first access so the initializer runs on @MainActor.
    // Non-Sendable static let would fail Swift 6 cross-actor checks.
    private static let sharedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private var timeFormatter: DateFormatter {
        Self.sharedTimeFormatter
    }

    /// Inline image preview strip for data URL images
    private var imagePreview: some View {
        HStack(spacing: 6) {
            ForEach(message.imageURLs.indices, id: \.self) { index in
                let dataURL = message.imageURLs[index]
                InlineImagePreview(dataURL: dataURL)
                    .frame(height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(theme.textTertiary.opacity(0.3), lineWidth: 0.5),
                    )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(false)
    }
}

/// Non-binding image preview for static data URLs (used in chat bubbles)
private struct InlineImagePreview: View {
    let dataURL: String

    var body: some View {
        #if os(iOS)
        if let imageAny = dataURL.dataURLImage, let uiImage = imageAny as? UIImage {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        }
        #else
        if let imageAny = dataURL.dataURLImage, let nsImage = imageAny as? NSImage {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        }
        #endif
    }
}

struct ChatHeader: View {
    let isUser: Bool
    let timestamp: Date

    @Environment(\.ocoreaiTheme) private var theme

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        HStack(spacing: 6) {
            Text(isUser ? StringKey.youLabel.l : StringKey.ocoreaiLabel.l)
                .font(.ocoreaiText(11, weight: .medium))
                .foregroundStyle(theme.textSecondary)

            Text(Self.timeFormatter.string(from: timestamp))
                .font(.ocoreaiMono(10))
                .foregroundStyle(theme.textTertiary.opacity(0.6))
        }
        .accessibilityHidden(true)  // Redundant with ChatBubble label
    }
}

// MARK: - Transcript Content View

/// Renders structured TranscriptPart messages with semantic-aware layout:
/// - `.text` → Markdown rendering (existing MarkdownMessage)
/// - `.reasoning` → Collapsible section with "thinking" label
/// - `.toolCall` → Compact badge/chip showing tool name + result
/// - `.image` → Inline image display
///
/// Matches Apple FM Transcript presentation patterns: reasoning is collapsible,
/// tool calls are informational badges, text flows through markdown rendering.
struct TranscriptContentView: View {
    let parts: [TranscriptPart]
    let isUser: Bool

    @Environment(\.ocoreaiTheme) private var theme
    @State private var expandedReasoning: Set<Int> = []

    private func toggleReasoning(_ index: Int) {
        if expandedReasoning.contains(index) {
            expandedReasoning.remove(index)
        } else {
            expandedReasoning.insert(index)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                switch part {
                case .text(let text):
                    MarkdownMessage(content: text)
                        .padding(12)
                        .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 14))

                case .reasoning(let text):
                    reasoningSection(text: text, index: idx)

                case .toolCall(let tc):
                    // File edits become inline review cards (Bionic parity);
                    // every other tool keeps the compact badge.
                    if FileDiffCard.isReviewable(tc) {
                        FileDiffCard(call: tc)
                    } else {
                        toolCallBadge(tc)
                    }

                case .compactionNote(let removed):
                    // Context auto-compacted before this turn (codex #42319
                    // "live compaction status", surfaced as a per-turn badge).
                    HStack(spacing: 6) {
                        Image(systemName: "scissors")
                            .font(.ocoreaiText(10))
                            .foregroundStyle(theme.tintYellow)
                            .frame(width: 20, height: 20)
                            .background(theme.tintYellow.opacity(0.15), in: Circle())

                        Text(String(format: StringKey.contextCompactedBadge.l, removed))
                            .font(.ocoreaiText(11, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.rowSep, lineWidth: 1))

                case .truncatedByBudget:
                    // Output hit the token budget before finishing (reasoning
                    // ran out of budget / max response tokens). The user's only
                    // signal the answer is INCOMPLETE. Without it a truncated
                    // response renders as a normal ending (GAP-4 close).
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.ocoreaiText(10))
                            .foregroundStyle(theme.tintRed)
                            .frame(width: 20, height: 20)
                            .background(theme.tintRed.opacity(0.15), in: Circle())

                        Text(StringKey.truncatedBadge.l)
                            .font(.ocoreaiText(11, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10).stroke(
                            theme.tintRed.opacity(0.4), lineWidth: 1))

                case .emptyTurn:
                    // The turn produced nothing. The word names that terminus so
                    // the bubble is not blank and the user knows a resend is the
                    // way out; neutral tint, because silence is not an error.
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.bubble.right.slash")
                            .font(.ocoreaiText(10))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: 20, height: 20)
                            .background(theme.rowSep, in: Circle())

                        Text(StringKey.emptyTurnBadge.l)
                            .font(.ocoreaiText(11, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10).stroke(theme.rowSep, lineWidth: 1))

                case .image(let url):
                    InlineImagePreview(dataURL: url)
                        .frame(height: 96)
                        .padding(.horizontal, 12)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .background(theme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 14))

                case .video(let videoUrl):
                    // Mirrors upstream MLXChatExample MediaPreviewView: VideoPlayer + AVPlayer
                    // for displaying video chatState.pendingAttachments from VLM multimodal input.
                    InlineVideoPreview(videoURL: videoUrl)
                        .frame(height: 120)
                        .padding(.horizontal, 12)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .background(theme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .multilineTextAlignment(.leading)
    }

    // MARK: - Reasoning Section (Collapsible)

    @ViewBuilder
    private func reasoningSection(text: String, index: Int) -> some View {
        let isExpanded = expandedReasoning.contains(index)
        Button {
            withAnimationRespectingAccessibility { toggleReasoning(index) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                // Header row. Always visible
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(.ocoreaiText(10))
                        .foregroundStyle(theme.textTertiary)
                    Text(StringKey.systemReasoningSection.l)
                        .font(.ocoreaiText(11, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.ocoreaiText(10))
                        .foregroundStyle(theme.textTertiary)
                        .rotationEffect(isExpanded ? .degrees(180) : .degrees(0))
                }
                // Expanded reasoning body
                if isExpanded {
                    Text(text)
                        .font(.ocoreaiText(13))
                        .foregroundStyle(theme.textSecondary)
                        .lineSpacing(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
        .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Tool Call Badge

    @ViewBuilder
    private func toolCallBadge(_ tc: ToolCallPart) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.ocoreaiText(10))
                .foregroundStyle(theme.accent)
                .frame(width: 20, height: 20)
                .background(theme.accentSoft, in: Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(tc.name)
                    .font(.ocoreaiText(11, weight: .medium))
                    .foregroundStyle(theme.accent)
                if let summary = tc.resultSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.ocoreaiText(10))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }

            if let dur = tc.durationMs, dur > 0 {
                Spacer()
                Text(String(format: "%.0fms", dur))
                    .font(.ocoreaiMono(9))
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.cardBg, in: Capsule())
    }
}

// MARK: - Preview

/// #Preview requires Xcode PreviewsMacros plugin. Disabled for swift build.
/// For live previews open the project in Xcode instead.

// MARK: - Error Overlay Component
// Extracted from ChatView body to keep the main view body small for type-checking.
struct InferenceErrorOverlay: View {
    var chatState: ChatState
    @Environment(\.ocoreaiTheme) var theme

    var body: some View {
        if let errorMsg = chatState.errorMessage {
            HStack(spacing: 8) {
                Text(errorMsg)
                    .font(.ocoreaiText(12))
                    .foregroundStyle(theme.redDot)
                    .lineLimit(3)
                if let refused = chatState.refusedDownloadModelId {
                    // The refused turn's act: download the named model through the same
                    // tracked-load seam the first-run flow uses (progress + Stop live on
                    // the Models page, one home), then route there. The tap IS the
                    // confirmation P12 asks for.
                    Button {
                        chatState.errorMessage = nil
                        chatState.refusedDownloadModelId = nil
                        AppState.shared.selectedTab = .models
                        Task { await ModelManager.shared.load(refused) }
                    } label: {
                        Text(StringKey.modelDownloadAction.l)
                            .font(.ocoreaiText(12, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(StringKey.modelDownloadAction.l)
                } else if chatState.modelNotReady {
                    // First-launch dead-end prevention: a missing model is not a
                    // retry-able transient. Route the user to download it.
                    Button {
                        AppState.shared.selectedTab = .models
                        chatState.errorMessage = nil
                        chatState.modelNotReady = false
                    } label: {
                        Text(StringKey.modelNotReadyAction.l)
                            .font(.ocoreaiText(12, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(StringKey.modelNotReadyAction.l)
                }
                Spacer()
                // Retry button. Re-attempt inference with the last user input
                if !chatState.steerPersistenceFailed {
                    Button {
                        chatState.retryLastMessage()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StringKey.retryAction.l)
                }
                Button {
                    chatState.errorMessage = nil
                    chatState.refusedDownloadModelId = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StringKey.dismissError.l)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.cardBg.opacity(0.95))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, 8)
            .accessibilityLabel(StringKey.statusError.l)
        }
    }
}

// MARK: - Channel Shift Toast Overlay

/// P1: Transient toast shown at the bottom when HardwareRouter shifts channels.
/// Auto-dismisses after 3s via AppState.
struct ChannelShiftToastOverlay: View {
    var toast: ChannelShiftToast?
    @Environment(\.ocoreaiTheme) var theme

    var body: some View {
        if let toast {
            HStack(spacing: 6) {
                // One mark, not an A→B device diagram: nothing migrates between
                // accelerators at runtime (the device is bound at ModelContainer load),
                // so "GPU → CPU" depicted a switch that never happened. This block
                // also used to render the literal text "arrow.right". The symbol NAME
                //, because it was a Text, not an Image.
                Image(systemName: toast.to.badgeIcon)
                    .font(.system(.caption))
                    .foregroundStyle(ComputeChannelUI.colorFor(toast.to))
                Text(
                    toast.trigger == "thermal"
                        ? StringKey.channelShiftThermal.l
                        : StringKey.channelShiftMemory.l
                )
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(theme.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.cardBg.opacity(0.95))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, 40)  // Above error overlay to avoid collision
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: toast)
            .accessibilityLabel(toast.accessibilityLabel)
        }
    }
}

/// P1: Accessibility label for the pressure toast.
extension ChannelShiftToast {
    var accessibilityLabel: String {
        String(
            format: StringKey.channelShiftA11y.l,
            to.badgeLabel,
            trigger == "thermal"
                ? StringKey.channelShiftThermal.l
                : StringKey.channelShiftMemory.l)
    }
}

// MARK: - Channel badge color provider

/// SwiftUI-side color and label mapping for ``ComputeChannel`` badges.
/// Lives here (not in HardwareRouter) to keep the scheduler module SwiftUI-free.
/// Badge label uses a generic abbreviation (GPU/ANE/CPU) since these are accelerator names,
/// not user-facing strings. Consistent with macOS Activity Monitor conventions.
private enum ComputeChannelUI {
    static func colorFor(_ ch: ComputeChannel) -> Color {
        switch ch {
        case .gpu: return .blue
        case .ane: return .green
        case .cpu: return .orange
        }
    }
}

// MARK: - Agent Approval Banner

/// 高危工具审批 banner. Codex `ExecApprovalRequest` → TUI approvals cell 形状。
/// 呈现：工具名 + 参数 snippet（`ApprovalCore.snippet` 已截断）+ 三档裁决按钮。
/// 空 pending → 不占位（`EmptyView`）。
struct ApprovalBanner: View {
    var appState: AppState
    @Environment(\.ocoreaiTheme) private var theme

    var body: some View {
        let rows = appState.pendingApprovals
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows, id: \.id) { row in
                    approvalRow(row)
                    if row.id != rows.last?.id {
                        Divider().background(theme.cardBorder)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.cardBg.opacity(0.97))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(theme.accent.opacity(0.5), lineWidth: 1)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 44)  // Clear error + channel-shift toasts
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: rows.count)
        }
    }

    @ViewBuilder
    private func approvalRow(_ row: PendingApproval) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield")
                    .foregroundStyle(theme.accent)
                Text(row.toolName)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.text)
                Text("· \(row.reason)")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            if !row.snippet.isEmpty {
                Text(row.snippet)
                    .font(.caption)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button(StringKey.agentApproveOnce.l) {
                    appState.approveOnce(row)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button(StringKey.agentApproveSession.l) {
                    appState.approveForSession(row)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(StringKey.agentDeny.l, role: .destructive) {
                    appState.denyApproval(row)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - Proactive Suggestion Bar (autonomous-loop slice 1)

/// 主动建议条：呈现 `ProactiveSuggestionStore.current`。
/// 契约。**只提案、永不自动执行**：
/// - "查看" = 把草稿填入输入框（用户审完自己按发送，发送权在用户手里）
/// - "忽略" = 清场
/// 无待呈递建议 → `EmptyView`（不占位）。
struct ProactiveSuggestionBar: View {
    var appState: AppState
    @Environment(\.ocoreaiTheme) private var theme
    @Bindable var store = ProactiveSuggestionStore.shared

    var body: some View {
        if let s = store.current {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(theme.accent)
                let fileName = s.fileName
                Text(String(format: StringKey.proactiveNewFile.l, fileName))
                    .font(.callout)
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(StringKey.proactiveActionView.l) {
                    Task {
                        let obs = await appState.observeAndAccept()
                        AppState.shared.proactiveObservation = obs
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button(StringKey.proactiveDismiss.l, role: .destructive) {
                    appState.dismissProactiveSuggestion()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.cardBg.opacity(0.97))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(theme.accent.opacity(0.4), lineWidth: 1)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .accessibilityElement(children: .contain)
        }
    }
}
