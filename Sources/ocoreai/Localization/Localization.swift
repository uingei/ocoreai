// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Lightweight i18n layer. Code-based locale mapping.
/// Zero Xcode dependency, swappable at runtime, full fallback chain.
///
/// Design:
/// - StringKey enum: each UI string gets a typed key. Compile-time safe, no typos.
/// - Locale enum: supported locales.
/// - StringKey.localized(for:) resolves via fallback chain: locale → base (en).
/// - String key extension for quick inline use: key.l
/// - Locale key extension: key.l(in: .zh)
import Foundation

// MARK: - Supported Locales

/// Locales supported by ocoreai. Expand this array to add new languages.
public enum OCALocale: String, CaseIterable, Sendable {
    /// English (base language. Fallback for missing translation)
    case en
    /// Simplified中文。简体中文
    case zhHans
    /// 日本語
    case ja
    /// 한국어
    case ko
    /// Français
    case fr
    /// Español
    case es

    public var displayName: String {
        switch self {
        case .en: "English"
        case .zhHans: "简体中文"
        case .ja: "日本語"
        case .ko: "한국어"
        case .fr: "Français"
        case .es: "Español"
        }
    }

    /// BCP 47 language tag
    public var bcp47Tag: String {
        switch self {
        case .en: "en"
        case .zhHans: "zh-Hans"
        case .ja: "ja"
        case .ko: "ko"
        case .fr: "fr"
        case .es: "es"
        }
    }

    /// The bare ISO-639 primary subtag ("en", "zh", …).
    ///
    /// `AVSpeechSynthesisVoice` reports `language` as a *region* variant
    /// ("en-GB", "zh-CN"), which never equals a script tag, so the
    /// `PersonalVoiceTTS` exact→prefix matching ladder resolves a Chinese
    /// selection only when handed this bare code, not "zh-Hans".
    /// Recognizers (`SFSpeechRecognizer` / `LocalSTT`) take `bcp47Tag`
    /// instead. Script-accurate, where zh-Hans ≠ zh-Hant.
    public var languageCode: String {
        Locale(identifier: bcp47Tag).language.languageCode?.identifier ?? "en"
    }

    /// Locales with a complete translation table: every `StringKey` resolves in both tables, which
    /// `LocaleResolutionTests` proves in each direction, so no key count is restated here.
    /// Single source of truth for UI pickers. Never hardcode a language list,
    /// derive it from what `resolve()` actually has. Adding ja/ko/fr/es requires
    /// a full table entry before adding it here.
    public static let availableLocales: [OCALocale] = [.en, .zhHans]

    /// The user's explicit language choice, or `.systemLocale()` for
    /// first-run / never-changed. Reads the same UserDefaults key as
    /// `SettingsStore.appLocale` so Settings persistence and runtime
    /// rendering stay in lockstep without a second storage location.
    /// HIG: a picker that is persisted must affect the rendered UI. The
    /// previous behaviour persisted but rendered the system locale, making
    /// the picker decorative. This closes that.
    public static func userSelected() -> OCALocale {
        if let raw = UserDefaults.standard.string(forKey: "settings.app.locale"),
            let locale = OCALocale(rawValue: raw),
            availableLocales.contains(locale)
        {
            return locale
        }
        return .systemLocale()
    }

    /// Detect user locale from system. Falls back to ``.en``.
    /// Uses `Locale.preferredLanguages` which returns full BCP 47 tags (e.g. "zh-Hans-CN").
    public static func systemLocale() -> OCALocale {
        // preferredLanguages returns e.g. ["zh-Hans-CN", "en-US"]
        let preferredTags = Locale.preferredLanguages
        // Match from most-specific to least-specific so "zh-Hans-CN" hits zhHans before en
        for tag in preferredTags {
            for locale in OCALocale.allCases.sorted(by: { $0.bcp47Tag.count > $1.bcp47Tag.count })
            where tag.starts(with: locale.bcp47Tag) {
                return locale
            }
        }
        return .en
    }
}

// MARK: - String Keys (type-safe)

/// Every UI string gets a typed key. New text = new key + translations.
/// No runtime string literal lookup. Compile-time safe.
public enum StringKey: String, CaseIterable, Sendable {
    // Dashboard,
    case systemOnline = "Dashboard.SystemOnline"
    case systemStatusLabel = "Dashboard.SystemStatusLabel"
    case backend = "Dashboard.Backend"
    case systemLoading = "Dashboard.SystemLoading"
    case systemStopping = "Dashboard.SystemStopping"
    case systemDegraded = "Dashboard.Degraded"
    case systemStopped = "Dashboard.Stopped"
    case systemFailedFormat = "Dashboard.FailedFormat"
    case startBackendAction = "Dashboard.StartBackend"
    case lastFailureCausePrefix = "Dashboard.LastFailureCause"
    case staleMetricsBadge = "Dashboard.StaleMetricsBadge"
    case metrics = "Dashboard.Metrics"
    case throughput = "Dashboard.Throughput"
    case ttft = "Dashboard.TTFT"
    case ttfb = "Dashboard.TTFB"
    case gpuMemory = "Dashboard.GPUMemory"
    case kvCache = "Dashboard.KVCache"
    case kvEvictions = "Dashboard.KVEvictions"
    case sessions = "Dashboard.Sessions"
    case modelsLoaded = "Dashboard.ModelsLoaded"
    case inferences = "Dashboard.Inferences"
    case rateLimit = "Dashboard.RateLimit"
    case uptime = "Dashboard.Uptime"
    case avgInfer = "Dashboard.AvgInfer"
    case tokenThroughput = "Dashboard.TokenThroughput"
    case gpuMemoryKVCache = "Dashboard.GPUMemoryKVCache"
    case loadingMetrics = "Dashboard.LoadingMetrics"

    // Chat,
    case chatPlaceholder = "Chat.Placeholder"
    case interruptedLabel = "Chat.InterruptedLabel"
    case truncatedBadge = "Chat.TruncatedBadge"
    case emptyTurnBadge = "Chat.EmptyTurnBadge"
    // Chat file-change review (inline diffs),
    case diffCreated = "Chat.Diff.Created"
    case diffModified = "Chat.Diff.Modified"
    case diffAddedLines = "Chat.Diff.AddedLines"
    case diffRemovedLines = "Chat.Diff.RemovedLines"
    case diffElidedLines = "Chat.Diff.ElidedLines"
    // Chat phases (progress display),
    case phasePreparing = "Chat.Phase.Preparing"
    case phasePrefilling = "Chat.Phase.Prefilling"
    case phasePrefillingProgress = "Chat.Phase.PrefillingProgress"
    case phaseGenerating = "Chat.Phase.Generating"
    case phaseToolExecuting = "Chat.Phase.ToolExecuting"
    // Channel shift toast,
    case channelShiftThermal = "Chat.ChannelShift.Thermal"
    case channelShiftMemory = "Chat.ChannelShift.Memory"
    case channelShiftA11y = "Chat.ChannelShift.A11y"
    // Attachment,
    case attachFiles = "Attach.Files"
    case attachFilesHint = "Attach.FilesHint"
    case videoPlaceholder = "Attach.VideoPlaceholder"
    case tokPerSec = "Chat.TokPerSec"
    case chatTTFT = "Chat.TTFT"
    case perfStatsToggle = "Chat.PerfStatsToggle"
    // Worktree session (codex Agent axis),
    case worktreeNew = "Chat.WorktreeNew"
    case worktreeNotRepo = "Chat.WorktreeNotRepo"
    case worktreeNoBranch = "Chat.WorktreeNoBranch"
    case worktreeGitFailed = "Chat.WorktreeGitFailed"
    case worktreeCreateFailed = "Chat.WorktreeCreateFailed"

    // Hub Tokens,
    case hubTokensTitle = "Settings.HubTokensTitle"
    case hubTokensHint = "Settings.HubTokensHint"
    case hubHuggingFace = "Settings.HubHuggingFace"
    case hubModelScope = "Settings.HubModelScope"
    case hfMirrorToggle = "Settings.HFMirrorToggle"
    case hfMirrorHint = "Settings.HFMirrorHint"
    case hfEndpointStatus = "Settings.HFEndpointStatus"
    case hfEndpointSourceEnvironment = "Settings.HFEndpointSourceEnvironment"
    case hfEndpointSourceMirrorEnv = "Settings.HFEndpointSourceMirrorEnv"
    case hfEndpointSourcePersistedToggle = "Settings.HFEndpointSourcePersistedToggle"
    case hfEndpointSourceDefault = "Settings.HFEndpointSourceDefault"
    case notConfigured = "Common.NotConfigured"
    case enterTokenPlaceholder = "Common.EnterTokenPlaceholder"

    // Settings,
    case settingsTitle = "Settings.Title"
    case serverAddress = "Settings.ServerAddress"
    case port = "Settings.Port"
    case verifyConnection = "Settings.VerifyConnection"
    case connected = "Settings.Connected"
    case disconnected = "Settings.Disconnected"
    case serverSection = "Settings.ServerSection"
    case ensureBackend = "Settings.EnsureBackend"
    case performanceSection = "Settings.PerformanceSection"
    case pollInterval = "Settings.PollInterval"
    case chartWindow = "Settings.ChartWindow"
    case chartWindowHint = "Settings.ChartWindowHint"
    case kvCacheSection = "Settings.KVCacheSection"
    case kvQuantToggle = "Settings.KVQuantToggle"
    case kvQuantToggleHint = "Settings.KVQuantToggleHint"
    case kvQuantBits = "Settings.KVQuantBits"
    case kvBudget = "Settings.KVBudget"
    case specDecodingSection = "Settings.SpecDecodingSection"
    case specDecodingToggle = "Settings.SpecDecodingToggle"
    case specDecodingMode = "Settings.SpecDecodingMode"
    case specDecodingModeMtp = "Settings.SpecDecodingModeMTP"
    case specDecodingModeTraditional = "Settings.SpecDecodingModeTraditional"
    case specDecodingHint = "Settings.SpecDecodingHint"
    case specDecodingFooter = "Settings.SpecDecodingFooter"
    case routingPolicySection = "Settings.RoutingPolicySection"
    case routingPolicyBalanced = "Settings.RoutingPolicyBalanced"
    case routingPolicyPerformance = "Settings.RoutingPolicyPerformance"
    case routingPolicyEfficiency = "Settings.RoutingPolicyEfficiency"
    case routingPolicyFooter = "Settings.RoutingPolicyFooter"
    case planSection = "Settings.PlanSection"
    case planToggle = "Settings.PlanToggle"
    case planHint = "Settings.PlanHint"
    case planCardTitle = "PlanCard.Title"
    case logsSection = "Settings.LogsSection"
    case logLevel = "Settings.LogLevel"
    case profileToggle = "Settings.ProfileToggle"
    case profileToggleHint = "Settings.ProfileToggleHint"
    case appSection = "Settings.AppSection"
    case localePicker = "Settings.LocalePicker"
    case themeMode = "Settings.ThemeMode"
    case themeModeAuto = "Settings.ThemeModeAuto"
    case themeModeLight = "Settings.ThemeModeLight"
    case themeModeDark = "Settings.ThemeModeDark"
    case aboutSection = "Settings.AboutSection"
    case version = "Settings.Version"
    case resetSettings = "Settings.ResetSettings"
    case resetConfirm = "Settings.ResetConfirm"
    case customSystemPrompt = "Settings.CustomSystemPrompt"
    case customSystemPromptHint = "Settings.CustomSystemPromptHint"
    case customSystemPromptPlaceholder = "Settings.CustomSystemPromptPlaceholder"
    case workspace = "Settings.Workspace"
    case workspaceHint = "Settings.WorkspaceHint"
    case workspacePlaceholder = "Settings.WorkspacePlaceholder"

    // Perception,
    case perceptionSection = "Settings.PerceptionSection"
    case perceptionToggle = "Settings.PerceptionToggle"
    case perceptionToggleHint = "Settings.PerceptionToggleHint"
    case perceptionFilesystem = "Settings.PerceptionFilesystem"
    case perceptionInternet = "Settings.PerceptionInternet"
    case perceptionNetwork = "Settings.PerceptionNetwork"
    case perceptionSystem = "Settings.PerceptionSystem"
    case perceptionSpeaker = "Settings.PerceptionSpeaker"
    case perceptionPowerProfile = "Settings.PerceptionPowerProfile"
    case perceptionPowerProfileNormal = "Settings.PerceptionPowerNormal"
    case perceptionPowerProfileReduced = "Settings.PerceptionPowerReduced"
    case perceptionPowerProfileMinimal = "Settings.PerceptionPowerMinimal"
    case perceptionAudio = "Settings.PerceptionAudio"
    case perceptionAudioHint = "Settings.PerceptionAudioHint"

    // Voice Feedback (L1 Personal Voice + L3 STT engine)
    case voiceFeedbackSection = "Settings.VoiceFeedbackSection"
    case personalVoiceToggle = "Settings.PersonalVoiceToggle"
    case personalVoiceHint = "Settings.PersonalVoiceHint"
    case personalVoiceRequest = "Settings.PersonalVoiceRequest"
    case sttEngine = "Settings.SttEngine"
    case sttEngineHint = "Settings.SttEngineHint"
    case sttEngineAuto = "Settings.SttEngineAuto"
    case sttEngineCloud = "Settings.SttEngineCloud"
    case sttEngineLocal = "Settings.SttEngineLocal"

    // Navigation,
    case tabDashboard = "Navigation.Dashboard"
    case tabChat = "Navigation.Chat"
    case tabModels = "Navigation.Models"
    case tabStatus = "Navigation.Status"
    case tabSettings = "Navigation.Settings"
    case navigationTitle = "Navigation.Title"
    case sidebarNavigation = "Navigation.Sidebar"

    // Sidebar Sections,
    case sectionServer = "Sidebar.Section.Server"
    case sectionWorkflow = "Sidebar.Section.Workflow"
    case sectionSystem = "Sidebar.Section.System"
    case sectionModels = "Sidebar.Section.Models"
    case readyRootHint = "Models.ReadyRootHint"

    // Quick Metrics,

    // Chat,
    case chatWelcomeTitle = "Chat.WelcomeTitle"
    case chatWelcomeDesc = "Chat.WelcomeDesc"
    case chatSuggestionExplainMlx = "Chat.SuggestionExplainMlx"
    case chatSuggestionCompareCoreAi = "Chat.SuggestionCompareCoreAi"
    case chatSuggestionDebugSwiftui = "Chat.SuggestionDebugSwiftui"

    // Models,
    case noModelsLoaded = "Models.NoModelsLoaded"
    case modelNotReadyTitle = "Models.NotReadyTitle"
    case modelNotReadyAction = "Models.NotReadyAction"
    case modelNotDownloadedTitle = "Models.NotDownloadedTitle"
    case modelDownloadAction = "Models.DownloadAction"
    case modelIsEmbedderTitle = "Models.IsEmbedderTitle"
    case loadingSessions = "Sessions.Loading"
    case loadingConfig = "Config.Loading"
    case modelLoadError = "Models.LoadError"
    case modelDeleteError = "Models.DeleteError"
    case modelDeleteButton = "Models.DeleteButton"
    case modelViewDeleteConfirmTitle = "Models.DeleteConfirmTitle"
    case modelViewDeleteConfirmMessage = "Models.DeleteConfirmMessage"
    case modelViewDeleteConfirmAction = "Models.DeleteConfirmAction"
    case modelViewDeleteCancelAction = "Models.DeleteCancelAction"
    case stopDownloadAction = "Models.StopDownloadAction"
    case resumableBadgeFormat = "Models.ResumableBadge"
    case licenseBadgeA11yFormat = "Models.LicenseBadgeA11y"
    case stopDownloadHint = "A11y.StopDownloadHint"

    // Multimodal,
    case multimodalTitle = "Multimodal.Title"
    case multimodalCamera = "Multimodal.Camera"
    case multimodalLiveFeed = "Multimodal.LiveFeed"
    case multimodalMic = "Multimodal.Mic"
    case multimodalSpeaker = "Multimodal.Speaker"
    case multimodalTtsHint = "Multimodal.TtsHint"
    case multimodalToggleLabel = "Multimodal.ToggleLabel"
    case multimodalToggleHint = "Multimodal.ToggleHint"
    case multimodalScreen = "Multimodal.Screen"
    case multimodalScreenCaptureLabel = "Multimodal.ScreenCaptureLabel"
    case multimodalScreenCaptureHint = "Multimodal.ScreenCaptureHint"
    case multimodalScreenLiveFeed = "Multimodal.ScreenLiveFeed"
    case multimodalScreenCaptureActive = "Multimodal.ScreenCaptureActive"
    case multimodalSTTPartialLabel = "Multimodal.STTPartialLabel"

    // Dashboard,
    case dashboardTitle = "Dashboard.Title"
    case dashboardTokenChartDesc = "Dashboard.TokenChartDesc"
    case dashboardMemChartDesc = "Dashboard.MemChartDesc"

    // ViewState,

    // Status Pill,
    case statusRunning = "Status.Running"
    case statusStarting = "Status.Starting"
    case statusStopping = "Status.Stopping"
    case statusStopped = "Status.Stopped"
    case statusError = "Status.Error"
    case dismissError = "Status.DismissError"
    case retryAction = "Status.RetryAction"

    // LogLevel Display Names,
    case logLevelDebug = "LogLevel.Debug"
    case logLevelInfo = "LogLevel.Info"
    case logLevelWarning = "LogLevel.Warning"
    case logLevelError = "LogLevel.Error"

    // Accessibility Labels,
    case appLabel = "A11y.AppLabel"
    case appTitle = "A11y.AppTitle"
    case modelSelectorLabel = "A11y.ModelSelectorLabel"
    case modelSelectorValueDefault = "A11y.ModelSelectorValueDefault"
    case clearConversationLabel = "A11y.ClearConversationLabel"
    case clearConversationHint = "A11y.ClearConversationHint"
    case chatLabel = "A11y.ChatLabel"
    case chatConnected = "A11y.ChatConnected"
    case chatLoading = "A11y.ChatLoading"
    case messagesLabel = "A11y.MessagesLabel"
    case assistantTyping = "A11y.AssistantTyping"
    case messageInputLabel = "A11y.MessageInputLabel"
    case messageInputHint = "A11y.MessageInputHint"
    case stopStreamingLabel = "A11y.StopStreamingLabel"
    case sendMessageLabel = "A11y.SendMessageLabel"
    case sendMessageHint = "A11y.SendMessageHint"
    case composerSteerLabel = "Composer.SteerLabel"
    case composerSteerHint = "Composer.SteerHint"
    case composerSteerQueued = "Composer.SteerQueued"
    case steerPersistenceFailed = "Composer.SteerPersistenceFailed"
    case youLabel = "A11y.YouLabel"
    case ocoreaiLabel = "A11y.OcoreaiLabel"
    case suggestionHint = "A11y.SuggestionHint"
    case localLabel = "A11y.LocalLabel"
    case dashboardLabel = "A11y.DashboardLabel"
    case areaGraphTokenDesc = "A11y.AreaGraphTokenDesc"
    case areaGraphGpuDesc = "A11y.AreaGraphGpuDesc"
    case kvCacheLineDesc = "A11y.KVCacheLineDesc"
    case modelStartingLabel = "A11y.ModelStartingLabel"
    case modelServingLabel = "A11y.ModelServingLabel"
    case modelStoppedLabel = "A11y.ModelStoppedLabel"
    case multimodalControlsLabel = "A11y.MultimodalControlsLabel"
    case enableCameraLabel = "A11y.EnableCameraLabel"
    case enableCameraHint = "A11y.EnableCameraHint"
    case cameraPreviewLabel = "A11y.CameraPreviewLabel"
    case captureFrameLabel = "A11y.CaptureFrameLabel"
    case captureFrameHint = "A11y.CaptureFrameHint"
    case enableMicLabel = "A11y.EnableMicLabel"
    case enableMicHint = "A11y.EnableMicHint"
    case stopRecordingLabel = "A11y.StopRecordingLabel"
    case stopRecordingHint = "A11y.StopRecordingHint"
    case startRecordingLabel = "A11y.StartRecordingLabel"
    case startRecordingHint = "A11y.StartRecordingHint"
    case lastTranscriptLabel = "A11y.LastTranscriptLabel"
    case enableSpeakerLabel = "A11y.EnableSpeakerLabel"
    case enableSpeakerHint = "A11y.EnableSpeakerHint"
    case ttsActiveLabel = "A11y.TtsActiveLabel"
    case statusIndicatorsLabel = "A11y.StatusIndicatorsLabel"

    // Accessibility,
    case engineNotAvailable = "Engine.NotAvailable"

    // Status Dot Labels,
    case statusCameraActive = "Status.CameraActive"
    case statusRecording = "Status.Recording"
    case statusSpeaking = "Status.Speaking"
    case statusActive = "Status.Active"
    case statusInactive = "Status.Inactive"

    // Accessibility label templates,
    case a11yStatus = "A11y.Status"
    case a11yModel = "A11y.Model"
    case a11yComputeChannel = "A11y.ComputeChannel"
    case a11yMemoryGuard = "A11y.MemoryGuard"
    case a11yCodeBlock = "A11y.CodeBlock"
    case a11yLoadModel = "A11y.LoadModel"

    // Model param label,
    case reasoningEffortLabel = "ModelParam.ReasoningEffort"

    // Chat inference meters,
    case reasoningTokMeter = "Chat.ReasoningTokMeter"  // "reasoning: %d tok"
    case mtpMeter = "Chat.MTPMeter"  // "mtp: %d/%d"
    case contextMeter = "Chat.ContextMeter"  // "ctx: %d/%d (%d left)"
    case contextMeterLabel = "Chat.ContextMeterLabel"
    // Context-window provenance (who decided this number),
    case contextWindowFromModel = "Chat.ContextWindowFromModel"
    case contextWindowSetManually = "Chat.ContextWindowSetManually"

    // Settings / About,
    case aboutTitle = "About.Title"
    case aboutVersionFormat = "About.VersionFormat"
    case checkForUpdates = "About.CheckForUpdates"
    case checkingForUpdates = "About.CheckingForUpdates"
    case updatesUpToDate = "About.UpdatesUpToDate"
    case updateAvailablePrompt = "About.UpdateAvailablePrompt"
    case updateUnavailable = "About.UpdateUnavailable"
    case thirdPartyNotices = "About.ThirdPartyNotices"
    case thirdPartyNoticesIntro = "About.ThirdPartyNoticesIntro"
    case thirdPartyNoticesUnavailable = "About.ThirdPartyNoticesUnavailable"
    case thirdPartyNoticesApple = "About.ThirdPartyNoticesApple"
    case thirdPartyNoticesAppleDetail = "About.ThirdPartyNoticesAppleDetail"
    case thirdPartyNoticesDependencies = "About.ThirdPartyNoticesDependencies"
    case thirdPartyNoticesDependenciesDetail = "About.ThirdPartyNoticesDependenciesDetail"
    case thirdPartyNoticesVendored = "About.ThirdPartyNoticesVendored"
    case thirdPartyNoticesVendoredDetail = "About.ThirdPartyNoticesVendoredDetail"
    case thirdPartyNoticesCodex = "About.ThirdPartyNoticesCodex"
    case thirdPartyNoticesFrameworks = "About.ThirdPartyNoticesFrameworks"
    case capabilityBackend = "About.CapabilityBackend"
    case capabilityUnavailable = "About.CapabilityUnavailable"
    case capabilityOn = "About.CapabilityOn"
    case capabilityOff = "About.CapabilityOff"
    case capabilityA11yOn = "About.CapabilityA11yOn"
    case capabilityA11yOff = "About.CapabilityA11yOff"
    // Model Info,
    // VLM badge,
    case modelInfoVLM = "ModelInfo.VLM"
    // Vocab size,

    // Chart Axis Labels (macOS Charts),
    case chartGB = "Chart.GB"

    // Default Model,
    case defaultModel = "Model.Default"
    case noModelSelected = "Model.NoModelSelected"
    case clear = "Chat.Clear"
    // Refresh,
    // Retry,
    case tryAgain = "Action.TryAgain"
    // Copy,
    case copyMessage = "Action.CopyMessage"
    // Undo,
    case undoAction = "Action.Undo"
    // Regenerate,
    case regenerateMessage = "Action.RegenerateMessage"
    // Edit-and-resend (in-place instruction correction),
    case editMessage = "Action.Edit"
    case editAndResend = "Action.EditAndResend"
    case editSendAction = "Action.Resend"
    case editShortcutHint = "Chat.EditShortcutHint"
    case editNothingToSend = "Chat.EditNothingToSend"
    // Copy code,
    case copyCode = "Action.CopyCode"
    // Code language fallback,
    case codeLanguageFallback = "Markdown.CodeLanguageFallback"
    // Model param placeholder,
    case paramPlaceholder = "ModelParam.Placeholder"
    // Model error,
    case modelErrorOccurred = "Models.ErrorOccurred"

    // Sessions,
    case tabSessions = "Tab.Sessions"
    case newChat = "Chat.NewChat"
    case newChatHint = "A11y.NewChatHint"
    case recentChats = "Chat.RecentChats"
    case openSession = "Session.Open"
    case sessionSearchPlaceholder = "Session.SearchPlaceholder"
    case sessionListEmpty = "Session.ListEmpty"
    case sessionSelectHint = "Session.SelectHint"
    case sessionDelete = "Session.Delete"
    case sessionDeleteConfirm = "Session.DeleteConfirm"
    case sessionSummary = "Session.Summary"
    case sessionModel = "Session.Model"
    case sessionCreatedAt = "Session.CreatedAt"
    case sessionMessageCount = "Session.MessageCount"
    case sessionTokenCount = "Session.TokenCount"
    case memoryTitle = "Session.MemoryTitle"
    case memorySearchPlaceholder = "Session.MemorySearchPlaceholder"

    // Skills,
    case tabSkills = "Tab.Skills"
    case skillListEmpty = "Skill.ListEmpty"
    case skillName = "Skill.Name"
    case skillCategory = "Skill.Category"
    case skillDescription = "Skill.Description"
    case skillTags = "Skill.Tags"
    case skillContentTitle = "Skill.ContentTitle"
    case skillDependencies = "Skill.Dependencies"
    case skillAll = "Skill.All"

    // System,
    case tabSystem = "Tab.System"
    case systemMCPSection = "System.MCPSection"
    case systemMCPEmpty = "System.MCPEmpty"
    case systemMCPConnected = "System.MCPConnected"
    case systemMCPDisconnected = "System.MCPDisconnected"
    case systemMCPName = "System.MCPName"
    case systemMCPCommand = "System.MCPCommand"
    case systemToolsSection = "System.ToolsSection"
    case systemToolsEmpty = "System.ToolsEmpty"
    case systemAuditSection = "System.AuditSection"
    case systemAuditEmpty = "System.AuditEmpty"
    case systemAuditStatus = "System.AuditStatus"
    case systemReasoningSection = "System.ReasoningSection"
    case a11yThinkingExpanded = "A11y.ThinkingExpanded"
    case a11yThinkingCollapsed = "A11y.ThinkingCollapsed"
    case errorEngineBusy = "Error.EngineBusy"
    case systemClearAudit = "System.ClearAudit"
    case systemClearAuditConfirm = "System.ClearAuditConfirm"

    // Per-model Inference Params,
    case modelParamsTitle = "Models.ParamsTitle"
    case modelParamTemperature = "Models.ParamTemperature"
    case modelParamTemperatureHint = "Models.ParamTemperatureHint"
    case modelParamTopP = "Models.ParamTopP"
    case modelParamTopPHint = "Models.ParamTopPHint"
    case modelParamTopK = "Models.ParamTopK"
    case modelParamTopKHint = "Models.ParamTopKHint"
    case modelParamMaxTokens = "Models.ParamMaxTokens"
    case modelParamMaxTokensHint = "Models.ParamMaxTokensHint"
    case modelParamRepeatPenalty = "Models.ParamRepeatPenalty"
    case modelParamRepeatPenaltyHint = "Models.ParamRepeatPenaltyHint"
    case modelParamMinP = "Models.ParamMinP"
    case modelParamMinPHint = "Models.ParamMinPHint"
    case modelParamSeed = "Models.ParamSeed"
    case modelParamSeedHint = "Models.ParamSeedHint"
    case modelParamMaxKV = "Models.ParamMaxKV"
    case modelParamMaxKVHint = "Models.ParamMaxKVHint"
    case modelParamContextWindow = "Models.ParamContextWindow"
    case modelParamContextWindowHint = "Models.ParamContextWindowHint"
    case modelParamContextWindowUnknown = "Models.ParamContextWindowUnknown"
    case modelParamRepeatWindow = "Models.ParamRepeatWindow"
    case modelParamRepeatWindowHint = "Models.ParamRepeatWindowHint"
    case modelParamRepeatCtx = "Models.ParamRepeatCtx"
    case modelParamRepeatCtxHint = "Models.ParamRepeatCtxHint"
    case modelParamPresenceCtx = "Models.ParamPresenceCtx"
    case modelParamPresenceCtxHint = "Models.ParamPresenceCtxHint"
    case modelParamFrequencyCtx = "Models.ParamFrequencyCtx"
    case modelParamFrequencyCtxHint = "Models.ParamFrequencyCtxHint"
    case modelParamFrequencyPenalty = "Models.ParamFrequencyPenalty"
    case modelParamPresencePenalty = "Models.ParamPresencePenalty"
    case modelParamReasoningEffort = "Models.ParamReasoningEffort"
    case modelParamReasoningEffortHint = "Models.ParamReasoningEffortHint"
    case modelParamSave = "Models.ParamSave"
    case modelParamReset = "Models.ParamReset"
    case modelParamDefaults = "Models.ParamDefaults"
    case modelParamModelDefault = "Models.ParamModelDefault"
    case modelParamModelDefaultWithValue = "Models.ParamModelDefaultWithValue"
    case modelParamReasoningUnavailable = "Models.ParamReasoningUnavailable"
    case modelViewTapToEdit = "Models.TapToEdit"

    // Chat i18n gaps (UX-03 fix),
    case clearConversationTitle = "Chat.ClearConversationTitle"
    case clearAllAction = "Chat.ClearAllAction"
    case clearConversationMessage = "Chat.ClearConversationMessage"
    case generationFailed = "Chat.GenerationFailed"
    /// The `loading` face of the five non-happy states (`UI/AGENTS.md`): the engine refused with
    /// `model_loading`, which is a wait it measured, not a failure. Says only what the refusal
    /// proves. Never "downloading", which a map/warm wait would not be.
    case modelLoadingTitle = "Chat.ModelLoadingTitle"
    /// The load was refused for good: the weights are there, this build has no runtime
    /// for that architecture. A wait copy ("still loading") would promise a flip that
    /// never comes; the exit is choosing or deleting the model, so it offers Models.
    case modelUnsupportedTitle = "Chat.ModelUnsupportedTitle"
    // Composer front door: drop / paste / non-image attachments,
    case attachUnsupportedType = "Chat.AttachUnsupportedType"
    case attachTooLarge = "Chat.AttachTooLarge"
    case attachUnreadable = "Chat.AttachUnreadable"
    case pasteAttachment = "Chat.PasteAttachment"
    case dropFilesHint = "Chat.DropFilesHint"
    // Context compaction visibility (codex #42319 parity),
    case contextCompactedBadge = "Chat.ContextCompacted"
    case skillRegistryUnavailable = "Common.SkillRegistryUnavailable"
    case sessionCompressorUnavailable = "Common.SessionCompressorUnavailable"
    case sessionLoadFailed = "Common.SessionLoadFailed"
    case sessionSummaryLoadFailed = "Common.SessionSummaryLoadFailed"
    case sessionDeleteFailed = "Common.SessionDeleteFailed"
    case modelSwitchFailed = "Common.ModelSwitchFailed"
    case projectNameRequired = "Project.NameRequired"
    case projectCreateFailed = "Project.CreateFailed"
    case projectDeleteFailed = "Project.DeleteFailed"
    case tabProjects = "Project.Tab"
    case projectNew = "Project.New"
    case projectAllowCoding = "Project.AllowCoding"
    case projectChooseFolder = "Project.ChooseFolder"
    case projectFiles = "Project.Files"
    case projectSessions = "Project.Sessions"
    case projectDeleteConfirm = "Project.DeleteConfirm"
    case projectNoFolder = "Project.NoFolder"
    case projectEmptyFiles = "Project.EmptyFiles"
    case projectNamePlaceholder = "Project.NamePlaceholder"
    case memorySearchFailed = "Common.MemorySearchFailed"
    case memoryLoadFailed = "Common.MemoryLoadFailed"
    case settingsResetToDefaults = "Settings.ResetToDefaults"
    case cancelButton = "Common.Cancel"

    // Model Search,
    case modelSearchQuickLoad = "ModelSearch.QuickLoad"
    case modelSearchSelectHub = "ModelSearch.SelectHub"
    case modelSearchHFHub = "ModelSearch.HFHub"
    case modelSearchModelScope = "ModelSearch.ModelScope"
    case modelSearchSearching = "ModelSearch.Searching"
    case modelSearchAction = "ModelSearch.Action"
    case modelSearchDismiss = "ModelSearch.Dismiss"
    case modelSearchNoResults = "ModelSearch.NoResults"
    case modelSearchFailedFormat = "ModelSearch.FailedFormat"
    case modelSearchFailedHFHint = "ModelSearch.FailedHFHint"
    case modelSearchFailedMSHint = "ModelSearch.FailedMSHint"
    case modelSearchEmpty = "ModelSearch.Empty"

    // Agent tool approval (codex AskForApproval 形状),
    case agentApprovalSection = "Agent.ApprovalSection"
    case agentApprovalPolicy = "Agent.ApprovalPolicy"
    case agentApprovalInteractive = "Agent.ApprovalInteractive"
    case agentApprovalAuto = "Agent.ApprovalAuto"
    case agentApprovalNever = "Agent.ApprovalNever"
    case agentApprovalHint = "Agent.ApprovalHint"
    case agentApproveOnce = "Agent.ApproveOnce"
    case agentApproveSession = "Agent.ApproveSession"
    case agentDeny = "Agent.Deny"

    // Proactive suggestion (autonomous-loop slice 1),
    case proactiveNewFile = "Proactive.NewFile"
    case proactiveActionView = "Proactive.ActionView"
    case proactiveDismiss = "Proactive.Dismiss"
    case proactiveDraft = "Proactive.Draft"
    case proactiveObservation = "Proactive.Observation"
    case proactiveReadFailed = "Proactive.ReadFailed"

    // System notification (approval banner),
    case approvalNotificationTitle = "Approval.NotificationTitle"
    case approvalNotificationBody = "Approval.NotificationBody"

    // Quick-load recommended models,
    case quickModelLFM3 = "QuickModel.LFM3"
    case quickModelQwen35 = "QuickModel.Qwen35"
    case quickModelQwen38 = "QuickModel.Qwen38"
    case quickModelQwen36 = "QuickModel.Qwen36"
    case quickModelQwen4A3B = "QuickModel.Qwen4A3B"
    case quickModelGemmaE2B = "QuickModel.GemmaE2B"
    case quickModelGemma26B = "QuickModel.Gemma26B"

    // First-run flow (P9). The verified answer and the failure reason are data,
    // not keys — the view renders them verbatim.
    case firstRunTitle = "FirstRun.Title"
    case firstRunChecking = "FirstRun.Checking"
    case firstRunNeedsModelDesc = "FirstRun.NeedsModelDesc"
    case firstRunDownloadAction = "FirstRun.DownloadAction"
    case firstRunDownloading = "FirstRun.Downloading"
    case firstRunLoading = "FirstRun.Loading"
    case firstRunVerifying = "FirstRun.Verifying"
    case firstRunVerifiedTitle = "FirstRun.VerifiedTitle"
    case firstRunAnswerLabel = "FirstRun.AnswerLabel"
    case firstRunContinueAction = "FirstRun.ContinueAction"
    case firstRunFailedTitle = "FirstRun.FailedTitle"
    case firstRunChooseAnotherModel = "FirstRun.ChooseAnotherModel"
    case firstRunSkipAction = "FirstRun.SkipAction"
}

// MARK: - Translation Table (per locale)

extension StringKey {
    /// Quick inline access to resolved string.
    /// Honors the user's language choice (Settings ▸ App Preferences),
    /// falling back to the system locale on first run / never-changed.
    public var l: String {
        localized(for: .userSelected())
    }

    /// Resolve via fallback chain: requested locale → base (en).
    public func localized(for locale: OCALocale = .userSelected()) -> String {
        resolve(key: self, locale: locale)
    }
}

enum L10nTables {
    /// Base translations (en). Fallback for missing.
    static let base: [StringKey: String] = [
        // Dashboard
        .systemOnline: "System Online",
        .systemStatusLabel: "System status",
        .backend: "Backend",
        .systemLoading: "System Loading",
        .systemStopping: "Stopping\u{2026}",
        .systemDegraded: "Degraded \u{2014} inference runs, a subsystem is offline",
        .systemStopped: "Engine not running",
        .systemFailedFormat: "Startup failed \u{00b7} %d attempts",
        .startBackendAction: "Start engine",
        .lastFailureCausePrefix: "Last failure: %@",
        .staleMetricsBadge: "No live data",
        .metrics: "Metrics",
        .throughput: "Throughput",
        .ttft: "TTFT",
        .chatTTFT: "TTFT",
        .perfStatsToggle: "Show per-turn stats (tok/s, TTFT, token meters)",
        .ttfb: "TTFB",
        .gpuMemory: "GPU Memory",
        .kvCache: "KV Cache",
        .kvEvictions: "KV Evictions",
        .sessions: "Sessions",
        .modelsLoaded: "Models Loaded",
        .inferences: "Inferences",
        .rateLimit: "Rate Limit",
        .uptime: "Uptime",
        .avgInfer: "Avg Infer",
        .tokenThroughput: "Token Throughput",
        .gpuMemoryKVCache: "GPU Memory & KV Cache",
        .loadingMetrics: "Loading metrics...",

        // Chat
        .chatPlaceholder: "Type a message...",
        .attachFiles: "Attach Files",
        .attachFilesHint: "Choose images, documents, code, or PDFs to attach",
        .attachUnsupportedType:
            "%@ can't be attached — unsupported type (.%@). Drop text, code, PDF, or images instead.",
        .attachTooLarge: "%@ is %@ MB — attachments are capped at %@ MB.",
        .attachUnreadable:
            "Can't read %@ — it may have moved, or this app lacks permission to open it.",
        .pasteAttachment: "Paste Image or Files",
        .dropFilesHint: "Drop images, documents, or code",
        .videoPlaceholder: "Video",
        .worktreeNew: "New Worktree Session",
        .worktreeNotRepo: "Not a git repository: %s",
        .worktreeNoBranch:
            "%s has no resolvable default branch (needs a remote or local main/master)",
        .worktreeGitFailed: "git step failed at %s: %s",
        .worktreeCreateFailed: "Failed to create worktree session",
        .interruptedLabel: "Interrupted",
        .truncatedBadge: "Output cut off by the token budget — the response may be incomplete",
        .emptyTurnBadge: "The model produced no answer this turn",
        .diffCreated: "Created",
        .diffModified: "Modified",
        .diffAddedLines: "+%d",
        .diffRemovedLines: "−%d",
        .diffElidedLines: "… %d unchanged line(s)",
        .tokPerSec: "Tok/S",
        .phasePreparing: "Preparing model…",
        .phasePrefilling: "Prefilling context…",
        .phasePrefillingProgress: "Context: %d/%d (%d%%)",
        .phaseGenerating: "Generating…",
        .phaseToolExecuting: "Running tool: %s",
        .channelShiftThermal: "Heat guard on",
        .channelShiftMemory: "Memory guard on",
        .channelShiftA11y: "%@ — %@",

        // Settings
        .settingsTitle: "Settings",
        .serverAddress: "Server Address",
        .port: "Port",
        .verifyConnection: "Verify Connection",
        .connected: "Connected",
        .disconnected: "Disconnected",
        .serverSection: "Server",
        .ensureBackend: "Ensure the backend is running and reachable",
        .performanceSection: "Performance",
        .pollInterval: "Metrics Poll Interval",
        .chartWindow: "Chart History Window",
        .chartWindowHint: "Number of seconds to display in charts",
        .kvCacheSection: "KV Cache",
        .kvQuantToggle: "Enable Quantization Downgrade",
        .kvQuantToggleHint: "Auto-downgrade KV cache from FP16 → INT4 to save memory",
        .kvQuantBits: "Quantization Bits",
        .kvBudget: "KV Cache Budget (GB)",
        .specDecodingSection: "Speculative Decoding",
        .specDecodingToggle: "Enable Speculative Decoding",
        .specDecodingMode: "Decoding Mode",
        .specDecodingModeMtp: "MTP (Multi-Token Prediction)",
        .specDecodingModeTraditional: "Traditional (Draft Model)",
        .specDecodingHint: "MTP uses the main model's built-in MTP layers for speculation",
        .specDecodingFooter: "Speculative decoding can significantly improve throughput",
        .routingPolicySection: "Routing Policy",
        .routingPolicyBalanced: "Balanced",
        .routingPolicyPerformance: "Performance",
        .routingPolicyEfficiency: "Efficiency",
        .routingPolicyFooter:
            "How eagerly ocoreai guards memory and heat. Tighter policies trim the session prefix cache and background sampling sooner; the compute device itself never changes. Applies on next launch.",
        .planSection: "Planning",
        .planToggle: "Enable update_plan (agent to-do list)",
        .planHint:
            "Disabled by default (upstream baseline: opt-in). When enabled, the agent maintains a task list (update_plan: add / reorder / complete) visible in chat.",
        .planCardTitle: "Task",
        .logsSection: "Logs & Profiling",
        .logLevel: "Log Level",
        .profileToggle: "Enable Performance Profiling",
        .profileToggleHint: "Record timing hooks for inference pipeline",
        .appSection: "Application",
        .localePicker: "Language",
        .themeMode: "Theme",
        .themeModeAuto: "Auto",
        .themeModeLight: "Light",
        .themeModeDark: "Dark",
        .aboutSection: "About",
        .version: "Version",
        .resetSettings: "Reset All Settings",
        .resetConfirm: "Are you sure? This wipes all saved settings.",
        .customSystemPrompt: "Custom System Prompt",
        .customSystemPromptHint:
            "Your custom instructions are prepended to the system prompt with highest priority.",
        .customSystemPromptPlaceholder:
            "e.g. Be concise and answer in the user's preferred language.",
        .workspace: "Workspace",
        .workspaceHint:
            "Project directory the coding agent works in: exec commands and file tools land here, and AGENTS.md files in it are injected into the system prompt.",
        .workspacePlaceholder: "e.g. ~/code/my-project",

        // Perception
        .perceptionSection: "Perception",
        .perceptionToggle: "Enable Continuous Perception",
        .perceptionToggleHint:
            "Monitor camera, screen, network, system, speaker, filesystem, and internet for contextual awareness",
        .perceptionFilesystem: "Filesystem Monitoring",
        .perceptionInternet: "Internet Awareness",
        .perceptionNetwork: "Network Quality",
        .perceptionSystem: "System Context",
        .perceptionSpeaker: "Speaker Feedback",
        .perceptionPowerProfile: "Sampling Rate",
        .perceptionPowerProfileNormal: "Normal",
        .perceptionPowerProfileReduced: "Reduced",
        .perceptionPowerProfileMinimal: "Minimal",
        .perceptionAudio: "Ambient Audio",
        .perceptionAudioHint:
            "Continuously transcribe ambient speech into agent context (off by default)",
        .voiceFeedbackSection: "Voice Feedback",
        .personalVoiceToggle: "Personal Voice",
        .personalVoiceHint:
            "Speak replies in your own voice. Once on, authorize in System Settings ▸ Privacy & Security ▸ Personal Voice.",
        .personalVoiceRequest: "Request Personal Voice…",
        .sttEngine: "Transcription Engine",
        .sttEngineHint:
            "Voice-to-text for the microphone. Local runs fully on-device (macOS 26 / iOS 26+); Cloud uses system dictation on every version.",
        .sttEngineAuto: "Auto (local on 26+, cloud below)",
        .sttEngineCloud: "Cloud dictation",
        .sttEngineLocal: "Local (on-device)",
        .agentApprovalSection: "Tool Approval",
        .agentApprovalPolicy: "Approval Policy",
        .agentApprovalInteractive: "Ask when risky (default)",
        .agentApprovalAuto: "Auto-approve risky calls",
        .agentApprovalNever: "Always deny risky calls",
        .agentApprovalHint: "Risky tools: write_file, edit_file.",
        .agentApproveOnce: "Allow once",
        .agentApproveSession: "Allow for this session",
        .agentDeny: "Deny",

        .proactiveNewFile: "New file arrived: %@"
            + " — should I take a look?",
        .proactiveActionView: "View",
        .proactiveDismiss: "Dismiss",
        .proactiveDraft: "New file arrived: %@ "
            + "— please review it at its full path: %@"
            + " (read-only; do not modify).",
        .proactiveObservation:
            "I just opened %@ (read-only). Here is what it looks like:\n\n%@\n\nDraft (your message, not yet sent): %@",
        .proactiveReadFailed:
            "I tried to read %@ (read-only) but couldn't. Reason: %@\nDraft (your message, not yet sent): %@",

        .hubTokensTitle: "Hub Tokens",
        .hubTokensHint:
            "Tokens for accessing model hubs (HuggingFace, ModelScope). HF_TOKEN / MODELSCOPE_TOKEN env vars take precedence.",
        .hfMirrorToggle: "Use hf-mirror.com",
        .hfMirrorHint:
            "Downloads and searches route through the hf-mirror.com relay when huggingface.co is unreachable. Blobs are byte-identical; the relay is third-party — turn it off for strict provenance.",
        .hfEndpointStatus: "Endpoint: %@ · %@",
        .hfEndpointSourceEnvironment: "pinned by HF_ENDPOINT (env wins; toggle is inert)",
        .hfEndpointSourceMirrorEnv: "selected by HF_ENDPOINT_MIRROR",
        .hfEndpointSourcePersistedToggle: "selected by this toggle",
        .hfEndpointSourceDefault: "default",
        .notConfigured: "Not configured",
        .enterTokenPlaceholder: "Enter token...",
        .hubHuggingFace: "HuggingFace",
        .hubModelScope: "ModelScope",

        // Navigation
        .tabDashboard: "Dashboard",
        .tabChat: "Chat",
        .tabModels: "Models",
        .tabStatus: "Status",
        .tabSettings: "Settings",
        .navigationTitle: "Navigation",
        .sidebarNavigation: "Navigation",

        // Sidebar Sections
        .sectionServer: "Server",
        .sectionModels: "Models",
        .readyRootHint: "Ready models",
        .sectionSystem: "System",
        .sectionWorkflow: "Workflow",

        // Quick Metrics

        // Chat
        .chatWelcomeTitle: "Start a conversation",
        .chatWelcomeDesc: "Send a message to begin local AI inference",
        .chatSuggestionExplainMlx: "Explain MLX tensor operations",
        .chatSuggestionCompareCoreAi: "Compare CoreAI vs MLX on Apple Silicon",
        .chatSuggestionDebugSwiftui: "Debug my SwiftUI view hierarchy",

        // Models
        .noModelsLoaded: "No models loaded",
        .modelNotReadyTitle: "No model selected — download one to start chatting.",
        .modelNotReadyAction: "Go to Models",
        .modelNotDownloadedTitle: "Model %@ is not downloaded — download it to start chatting.",
        .modelDownloadAction: "Download",
        .modelIsEmbedderTitle:
            "Model %@ is an embedding model — choose a chat model to start chatting.",
        .loadingSessions: "Loading Sessions",
        .loadingConfig: "Loading Settings",
        .paramPlaceholder: "Value",
        .reasoningEffortLabel: "Reasoning Effort",
        .reasoningTokMeter: "reasoning: %d tok",
        .mtpMeter: "mtp: %d/%d",
        .contextMeter: "ctx: %d/%d (%d left)",
        .contextMeterLabel: "Context usage",
        .contextWindowFromModel: "from model",
        .contextWindowSetManually: "set by you",
        .modelLoadError: "Load Failed",
        .modelDeleteError: "Delete Failed",
        .modelDeleteButton: "Delete",
        .modelViewDeleteConfirmTitle: "Delete Model",
        .modelViewDeleteConfirmMessage:
            "This will remove %@ from memory and delete all cached files. This cannot be undone.",
        .modelViewDeleteConfirmAction: "Delete",
        .modelViewDeleteCancelAction: "Cancel",
        .stopDownloadAction: "Stop download",
        .resumableBadgeFormat: "%@ resumable — tap download to resume",
        .licenseBadgeA11yFormat: "License: %@",
        .stopDownloadHint: "Stops now; downloaded bytes are kept and the next attempt resumes",

        // Multimodal
        .multimodalTitle: "Multimodal I/O",
        .multimodalCamera: "Camera (Eyes)",
        .multimodalLiveFeed: "Live Feed",
        .multimodalMic: "Microphone (Ears)",
        .multimodalSpeaker: "Speaker (Mouth)",
        .multimodalScreen: "Screen (Desktop)",
        .multimodalTtsHint: "TTS is active — assistant responses will be spoken aloud",
        .multimodalToggleLabel: "Toggle Multimodal Controls",
        .multimodalToggleHint: "Show/hide camera, microphone, and speaker controls",
        .multimodalScreenCaptureLabel: "Capture Screen",
        .multimodalScreenCaptureHint: "Take a screenshot of the current display",
        .multimodalScreenLiveFeed: "Screen Feed",
        .multimodalScreenCaptureActive: "Capturing",
        .multimodalSTTPartialLabel: "Live Transcription",

        // Dashboard
        .dashboardTitle: "Dashboard",
        .dashboardTokenChartDesc: "Token throughput chart",
        .dashboardMemChartDesc: "Memory chart: GPU usage and KV cache trends",

        // ViewState

        // Status Pill
        .statusRunning: "Running",
        .statusStarting: "Starting",
        .statusStopping: "Stopping",
        .statusStopped: "Stopped",
        .statusError: "Error",
        .dismissError: "Dismiss error",
        .retryAction: "Retry",

        // LogLevel display names
        .logLevelDebug: "Debug",
        .logLevelInfo: "Info",
        .logLevelWarning: "Warning",
        .logLevelError: "Error",

        // Accessibility Labels
        .appLabel: "ocoreai",
        .appTitle: "ocoreai",
        .modelSelectorLabel: "Model Selector",
        .modelSelectorValueDefault: "No model selected",
        .clearConversationLabel: "Clear Conversation",
        .clearConversationHint: "Removes all messages from this conversation",
        .chatLabel: "Chat",
        .chatConnected: "Local backend connected",
        .chatLoading: "Backend loading",
        .messagesLabel: "Messages",
        .assistantTyping: "Assistant typing",
        .messageInputLabel: "Message Input",
        .messageInputHint: "Type your message and press Enter to send",
        .stopStreamingLabel: "Stop Streaming",
        .composerSteerLabel: "Steer this turn",
        .composerSteerHint: "Send a course-correction to the running turn without stopping it",
        .composerSteerQueued: "Steering queued",
        .steerPersistenceFailed:
            "Couldn't save this steering message. Your text is still in the composer; try again.",
        .sendMessageLabel: "Send Message",
        .sendMessageHint: "Tap to send your message",
        .youLabel: "You",
        .ocoreaiLabel: "ocoreai",
        .suggestionHint: "Tap to use this suggestion as your message",
        .localLabel: "Local",
        .dashboardLabel: "Dashboard",
        .areaGraphTokenDesc: "Area graph showing token throughput over time",
        .areaGraphGpuDesc: "Area graph showing GPU memory usage over time",
        .kvCacheLineDesc: "KV cache usage line graph",
        .modelStartingLabel: "Model is starting",
        .modelServingLabel: "Model is serving inference",
        .modelStoppedLabel: "Model is stopped",
        .multimodalControlsLabel: "Multimodal Controls",
        .enableCameraLabel: "Enable Camera",
        .enableCameraHint: "Turn camera on or off",
        .cameraPreviewLabel: "Camera live feed preview",
        .captureFrameLabel: "Capture Frame",
        .captureFrameHint: "Take a snapshot from the camera",
        .enableMicLabel: "Enable Microphone",
        .enableMicHint: "Turn microphone on or off",
        .stopRecordingLabel: "Stop Recording",
        .stopRecordingHint: "Stop the current audio recording",
        .startRecordingLabel: "Start Recording",
        .startRecordingHint: "Begin recording audio",
        .lastTranscriptLabel: "Last transcript",
        .enableSpeakerLabel: "Enable Speaker",
        .enableSpeakerHint: "Turn text-to-speech on or off",
        .ttsActiveLabel: "Text-to-speech is active",
        .statusIndicatorsLabel: "Multimodal status indicators",

        // Status dot labels
        .statusCameraActive: "Camera Active",
        .statusRecording: "Recording",
        .statusSpeaking: "Speaking",
        .statusActive: "Active",
        .statusInactive: "Inactive",

        // A11y templates
        .a11yStatus: "Status",
        .a11yModel: "Model",
        .a11yComputeChannel: "Channel",
        .a11yMemoryGuard: "Memory guard active",
        .a11yCodeBlock: "Code block",
        .a11yLoadModel: "Load",

        // Settings / About
        .aboutTitle: "ocoreai",
        .aboutVersionFormat: "v%@ · macOS 14+ / iOS 17+",
        .checkForUpdates: "Check for Updates…",
        .checkingForUpdates: "Checking…",
        .updatesUpToDate: "You're up to date.",
        .updateAvailablePrompt: "Version %@ is available. Open the release page?",
        .updateUnavailable: "Update check unavailable — check your connection.",
        .thirdPartyNotices: "Third-Party Notices…",
        .thirdPartyNoticesIntro:
            "ocoreai's own code is MIT. Everything it links or derives from keeps its own terms, reproduced in full below.",
        .thirdPartyNoticesUnavailable:
            "This build carries no third-party license texts — run scripts/bundle-licenses.sh when packaging.",
        .thirdPartyNoticesApple: "Derived from Apple",
        .thirdPartyNoticesAppleDetail:
            "Files derived from apple/coreai-models keep Apple's copyright header. The BSD-3 text below is the upstream LICENSE, byte-verified during packaging.",
        .thirdPartyNoticesDependencies: "Linked dependencies",
        .thirdPartyNoticesDependenciesDetail:
            "BSD-3 and Apache-2.0 require the license text to travel with the product, so each one ships inside the app.",
        .thirdPartyNoticesVendored: "Vendored files",
        .thirdPartyNoticesVendoredDetail:
            "These third-party files ship in our source tree instead of as packages. Each one is recorded in THIRD-PARTY-LICENSES/manifest.json with its SHA-256, and the digest is re-checked against the file on every audit.",
        .thirdPartyNoticesCodex:
            "openai/codex is a semantic reference only: it is Rust, it is not linked, and no codex source is redistributed here.",
        .thirdPartyNoticesFrameworks:
            "Apple system frameworks are linked by macOS at runtime and are not redistributed; they stay subject to Apple's platform terms.",
        .capabilityBackend: "Backends",
        .capabilityUnavailable: "Unavailable",
        .capabilityOn: "On",
        .capabilityOff: "Off",
        .capabilityA11yOn: "enabled",
        .capabilityA11yOff: "disabled",

        // Model info
        .modelInfoVLM: "Vision",

        // Chart axis labels
        .chartGB: "GB",

        // Per-model inference params
        .modelParamsTitle: "Inference Parameters",
        .modelParamTemperature: "Temperature",
        .modelParamTemperatureHint: "Controls randomness (0.0–2.0)",
        .modelParamTopP: "Top P",
        .modelParamTopPHint: "Nucleus sampling threshold",
        .modelParamTopK: "Top K",
        .modelParamTopKHint: "Keep K most likely tokens",
        .modelParamMaxTokens: "Max Tokens",
        .modelParamMaxTokensHint: "Maximum output tokens",
        .modelParamRepeatPenalty: "Repeat Penalty",
        .modelParamRepeatPenaltyHint: "Penalty for repeated tokens (>1.0)",
        .modelParamFrequencyPenalty: "Frequency Penalty",
        .modelParamPresencePenalty: "Presence Penalty",
        .modelParamReasoningEffort: "Reasoning Effort",
        .modelParamReasoningEffortHint:
            "Only effort levels measured from this model's chat template are offered. Model default inherits its native setting.",
        .modelParamMinP: "Min P",
        .modelParamMinPHint: "Min-p threshold (0.0–1.0)",
        .modelParamSeed: "Seed",
        .modelParamSeedHint: "Deterministic sampling seed",
        .modelParamMaxKV: "Max KV Cache",
        .modelParamMaxKVHint: "Max KV cache size (enables rotating cache)",
        .modelParamContextWindow: "Context Window",
        .modelParamContextWindowHint: "Model declares %@ — empty inherits, smaller caps budgets.",
        .modelParamContextWindowUnknown: "No window declared — set one to arm budgets.",
        .modelParamRepeatWindow: "Repeat Pen. Window",
        .modelParamRepeatWindowHint: "Recent-token window for repeat penalty",
        .modelParamRepeatCtx: "Repeat Ctx Size",
        .modelParamRepeatCtxHint: "Context window for repeat penalty",
        .modelParamPresenceCtx: "Presence Ctx Size",
        .modelParamPresenceCtxHint: "Context window for presence penalty",
        .modelParamFrequencyCtx: "Frequency Ctx Size",
        .modelParamFrequencyCtxHint: "Context window for frequency penalty",
        .modelParamSave: "Save",
        .modelParamReset: "Reset to Defaults",
        .modelParamDefaults: "Defaults",
        .modelParamModelDefault: "Model default",
        .modelParamModelDefaultWithValue: "Model default (%@)",
        .modelParamReasoningUnavailable: "Not available for this model",
        .modelViewTapToEdit: "Tap to edit parameters",

        // Models
        .defaultModel: "Configured default model",
        .noModelSelected: "No Model",
        .clear: "Clear",

        // Chat i18n gaps (UX-03)
        .clearConversationTitle: "Clear Conversation?",
        .clearAllAction: "Clear All",
        .clearConversationMessage:
            "This will delete all messages in this chat. You can undo with ⌘Z.",
        .generationFailed: "Generation failed",
        .modelLoadingTitle: "Model is still loading",
        .modelUnsupportedTitle:
            "This model's architecture is not supported by this engine — choose or remove another model",
        .contextCompactedBadge: "%d earlier message(s) compacted to fit the context window",
        .skillRegistryUnavailable: "Skill registry not available",
        .sessionCompressorUnavailable: "Session compressor not available",
        .sessionLoadFailed: "Failed to load sessions",
        .sessionSummaryLoadFailed: "Failed to load session summary",
        .sessionDeleteFailed: "Failed to delete session",
        .modelSwitchFailed: "Failed to switch model; the conversation was left unchanged",
        .projectNameRequired: "Project name is required",
        .projectCreateFailed: "Failed to create project",
        .projectDeleteFailed: "Failed to delete project",
        .tabProjects: "Projects",
        .projectNew: "New Project",
        .projectAllowCoding: "Allow coding",
        .projectChooseFolder: "Choose a folder to work in",
        .projectFiles: "Project Files",
        .projectSessions: "Sessions",
        .projectDeleteConfirm: "Delete this project? Its sessions stay in Sessions.",
        .projectNoFolder: "No folder bound — chat & docs only",
        .projectEmptyFiles: "No files in this folder yet",
        .projectNamePlaceholder: "Project name",
        .memorySearchFailed: "Memory search failed",
        .memoryLoadFailed: "Failed to load memory",
        .settingsResetToDefaults: "Settings reset to defaults",
        .cancelButton: "Cancel",
        .tryAgain: "Try Again",
        .copyMessage: "Copy Message",
        .undoAction: "Undo",
        .regenerateMessage: "Regenerate",
        .editMessage: "Edit",
        .editAndResend: "Edit & Resend",
        .editSendAction: "Resend",
        .editShortcutHint: "⌘↵ resend · Esc cancel",
        .editNothingToSend: "Nothing to resend — the message is empty.",
        .copyCode: "Copy Code",

        // Markdown fallback
        .codeLanguageFallback: "code",

        // Sessions
        .tabSessions: "Sessions",
        .newChat: "New Chat",
        .newChatHint: "Start a new conversation without deleting this one",
        .recentChats: "Recent Chats",
        .openSession: "Open in Chat",
        .sessionSearchPlaceholder: "Search sessions...",
        .sessionListEmpty: "No sessions yet",
        .sessionSelectHint: "Select a session to view details",
        .sessionDelete: "Delete Session",
        .sessionDeleteConfirm: "Delete this session? All messages will be lost.",
        .sessionSummary: "Session Summary",
        .sessionModel: "Model",
        .sessionCreatedAt: "Started",
        .sessionMessageCount: "Messages",
        .sessionTokenCount: "Tokens",
        .memoryTitle: "Memory Events",
        .memorySearchPlaceholder: "Search memory...",

        // Skills
        .tabSkills: "Skills",
        .skillListEmpty: "No skills registered",
        .skillName: "Name",
        .skillCategory: "Category",
        .skillDescription: "Description",
        .skillTags: "Tags",
        .skillContentTitle: "Content",
        .skillDependencies: "Dependencies",
        .skillAll: "All",

        // System
        .tabSystem: "System",
        .systemMCPSection: "MCP Servers",
        .systemMCPEmpty: "No MCP servers connected",
        .systemMCPConnected: "Connected",
        .systemMCPDisconnected: "Disconnected",
        .systemMCPName: "Server",
        .systemMCPCommand: "Command",
        .systemToolsSection: "Tools",
        .systemToolsEmpty: "No tools registered",
        .systemAuditSection: "Audit Trail",
        .systemAuditEmpty: "No audit entries",
        .systemAuditStatus: "Status",
        .systemReasoningSection: "Reasoning Pipeline",
        .a11yThinkingExpanded: "expanded",
        .a11yThinkingCollapsed: "collapsed",
        .errorEngineBusy: "A previous reply is still generating. Tap Retry to ask again.",
        .systemClearAudit: "Clear Audit Log",
        .systemClearAuditConfirm: "Clear all audit trail entries?",

        // Model Search
        .modelSearchQuickLoad: "Quick Load",
        .modelSearchSelectHub: "Select Hub",
        .modelSearchHFHub: "Search HF Hub…",
        .modelSearchModelScope: "Search ModelScope…",
        .modelSearchSearching: "Searching…",
        .modelSearchAction: "Search",
        .modelSearchDismiss: "Dismiss",
        .modelSearchNoResults: "No models found for your search",
        .modelSearchFailedFormat: "%1$@ search failed: %2$@",
        .modelSearchFailedHFHint:
            "If your network cannot reach huggingface.co, enable the HF mirror in Settings.",
        .modelSearchFailedMSHint:
            "If your network cannot reach modelscope.cn, switch source to Hugging Face.",
        .modelSearchEmpty: "No results found",
        .engineNotAvailable: "Engine not available",

        // Model search
        .modelErrorOccurred: "An error occurred",

        // System notification. Approval banner
        .approvalNotificationTitle: "ocoreai needs your approval",
        .approvalNotificationBody: "%1$@: %2$@\nClick to return to the conversation and decide.",

        // Quick-load recommended models
        .quickModelLFM3: "LFM3 1.7B 4-bit · the default · ~945 MB",
        .quickModelQwen35: "Qwen3.5 0.8B 4-bit · light and fast · ~652 MB",
        .quickModelQwen38: "Qwen3.8 27B 4-bit · strong reasoning · ~16.1 GB",
        .quickModelQwen36: "Qwen3.6 35B MoE 4-bit · strong reasoning · ~20.4 GB",
        .quickModelQwen4A3B: "Qwen4 35B-A3B MoE 4-bit · self-spec MTP · ~35.2 GB",
        .quickModelGemmaE2B: "Gemma 4 E2B 4-bit · lightweight instruction-tuned · ~3.58 GB",
        .quickModelGemma26B: "Gemma 4 26B 4-bit · strong hybrid attention · ~15.4 GB",

        // First-run flow (P9)
        .firstRunTitle: "Get set up",
        .firstRunChecking: "Checking this machine…",
        .firstRunNeedsModelDesc:
            "The default model isn't on this machine yet. Download it, and ocoreai verifies the whole chain with one real answer before it calls itself ready.",
        .firstRunDownloadAction: "Download & set up",
        .firstRunDownloading: "Downloading…",
        .firstRunLoading: "Loading the model…",
        .firstRunVerifying: "Verifying with one real question…",
        .firstRunVerifiedTitle: "The chain is verified.",
        .firstRunAnswerLabel: "The model answered:",
        .firstRunContinueAction: "Start working",
        .firstRunFailedTitle: "Setup failed",
        .firstRunChooseAnotherModel: "Choose another model",
        .firstRunSkipAction: "Skip — enter the app",
    ]

    /// Translation overrides per locale (zh-Hans).
    static let zh: [StringKey: String] = [
        .systemOnline: "系统在线",
        .systemStatusLabel: "系统状态",
        .backend: "后端服务",
        .systemLoading: "系统加载中",
        .systemStopping: "正在停止\u{2026}",
        .systemDegraded: "降级 \u{2014} 推理仍可用，有子系统离线",
        .systemStopped: "引擎未运行",
        .systemFailedFormat: "启动失败 \u{00b7} 已试 %d 次",
        .startBackendAction: "启动引擎",
        .lastFailureCausePrefix: "上次失败原因：%@",
        .staleMetricsBadge: "暂无实时数据",
        .metrics: "指标",
        .throughput: "吞吐量",
        .ttft: "首字延迟",
        .ttfb: "首字节延迟",
        .gpuMemory: "GPU 显存",
        .kvCache: "KV 缓存",
        .kvEvictions: "KV 驱逐",
        .sessions: "会话",
        .modelsLoaded: "已加载模型",
        .inferences: "推理数",
        .rateLimit: "速率限制",
        .uptime: "运行时间",
        .avgInfer: "平均推理",
        .tokenThroughput: "Token 吞吐量",
        .gpuMemoryKVCache: "GPU 显存与 KV 缓存",
        .loadingMetrics: "加载指标中...",
        .chatPlaceholder: "输入消息…",
        .attachFiles: "附加文件",
        .attachFilesHint: "选择要附加的图片、文档、代码或 PDF",
        .attachUnsupportedType: "无法附加 %@：不支持的类型（.%@）。请拖入文本、代码、PDF 或图片。",
        .attachTooLarge: "%@ 为 %@ MB——附件上限为 %@ MB。",
        .attachUnreadable: "无法读取 %@——文件可能已移动，或本应用没有打开它的权限。",
        .pasteAttachment: "粘贴图片或文件",
        .dropFilesHint: "可拖入图片、文档或代码",
        .videoPlaceholder: "视频",
        .worktreeNew: "新工作树会话",
        .worktreeNotRepo: "不是 git 仓库: %s",
        .worktreeNoBranch: "%s 无可解析的默认分支(需 remote 或本地 main/master)",
        .worktreeGitFailed: "git 步骤失败于 %s: %s",
        .worktreeCreateFailed: "创建 worktree 会话失败",
        .interruptedLabel: "已中断",
        .truncatedBadge: "输出因 token 预算被截断，回复可能不完整",
        .emptyTurnBadge: "本轮模型没有产生回答",
        .diffCreated: "新建",
        .diffModified: "修改",
        .diffAddedLines: "+%d",
        .diffRemovedLines: "−%d",
        .diffElidedLines: "… %d 行未改动",
        .tokPerSec: "Token/s",
        .chatTTFT: "首 Token",
        .perfStatsToggle: "显示每轮统计（tok/s、TTFT、token 计数）",
        .phasePreparing: "准备模型中…",
        .phasePrefilling: "填充上下文中…",
        .phasePrefillingProgress: "上下文: %d/%d (%d%%)",
        .phaseGenerating: "正在生成…",
        .phaseToolExecuting: "运行工具: %s",
        .channelShiftThermal: "热力护栏启动",
        .channelShiftMemory: "内存护栏启动",
        .channelShiftA11y: "%@ — %@",
        .loadingSessions: "加载会话中…",
        .loadingConfig: "加载配置中…",
        .paramPlaceholder: "数值",
        .reasoningEffortLabel: "推理强度",
        .reasoningTokMeter: "推理: %d tok",
        .mtpMeter: "mtp: %d/%d",
        .contextMeter: "上下文: %d/%d (余 %d)",
        .contextMeterLabel: "上下文用量",
        .contextWindowFromModel: "模型声明",
        .contextWindowSetManually: "你已设置",
        .settingsTitle: "设置",
        .serverAddress: "服务器地址",
        .port: "端口",
        .verifyConnection: "验证连接",
        .connected: "已连接",
        .disconnected: "未连接",
        .serverSection: "服务器",
        .ensureBackend: "确保推理后端正在运行并可访问",
        .performanceSection: "性能",
        .pollInterval: "指标轮询间隔",
        .chartWindow: "图表历史窗口",
        .chartWindowHint: "图表中展示的历史秒数",
        .kvCacheSection: "KV 缓存",
        .kvQuantToggle: "启用量化降级",
        .kvQuantToggleHint: "自动将 KV 缓存从 FP16 降级到 INT4 以节省内存",
        .kvQuantBits: "量化精度",
        .kvBudget: "KV 缓存预算（GB）",
        .specDecodingSection: "推测解码",
        .specDecodingToggle: "启用推测解码",
        .specDecodingMode: "解码模式",
        .specDecodingModeMtp: "MTP（多 Token 预测）",
        .specDecodingModeTraditional: "传统（草稿模型）",
        .specDecodingHint: "MTP 使用主模型内置 MTP 层进行推测",
        .specDecodingFooter: "推测解码可显著提升生成吞吐量，重启应用后生效",
        .routingPolicySection: "算力路由策略",
        .routingPolicyBalanced: "均衡",
        .routingPolicyPerformance: "性能优先",
        .routingPolicyEfficiency: "能效优先",
        .routingPolicyFooter: "设置 ocoreai 对内存与热力压力的反应速度：越激进就越早收紧会话前缀缓存与后台采样；计算设备本身不会切换。下次启动生效。",
        .planSection: "计划",
        .planToggle: "启用 update_plan（agent 任务清单）",
        .planHint: "默认关闭（对齐上游 opt-in 基线）。开启后 agent 维护可见的任务清单（update_plan：增 / 改序 / 完成）。",
        .planCardTitle: "任务",
        .logsSection: "日志与性能分析",
        .logLevel: "日志级别",
        .profileToggle: "启用性能分析",
        .profileToggleHint: "记录推理流水线性能指标",
        .appSection: "应用",
        .localePicker: "语言",
        .themeMode: "主题",
        .themeModeAuto: "自动",
        .themeModeLight: "浅色",
        .themeModeDark: "深色",
        .aboutSection: "关于",
        .version: "版本",
        .resetSettings: "恢复默认设置",
        .resetConfirm: "确定吗？这将清除所有已保存的设置。",
        .customSystemPrompt: "自定义系统提示",
        .customSystemPromptHint: "自定义指令会以最高优先级注入到系统提示中。",
        .customSystemPromptPlaceholder: "例如：保持简洁，使用用户首选语言回答。",
        .workspace: "工作目录",
        .workspaceHint: "编码智能体的项目目录：命令与文件工具在此目录执行；其中的 AGENTS.md 会注入系统提示。",
        .workspacePlaceholder: "例如：~/code/my-project",

        // Perception
        .perceptionSection: "感知",
        .perceptionToggle: "启用持续感知",
        .perceptionToggleHint: "监控摄像头、屏幕、网络、系统状态、扬声器、文件系统和互联网以获取上下文感知",
        .perceptionFilesystem: "文件系统监控",
        .perceptionInternet: "互联网感知",
        .perceptionNetwork: "网络质量",
        .perceptionSystem: "系统状态",
        .perceptionSpeaker: "扬声器反馈",
        .perceptionPowerProfile: "采样速率",
        .perceptionPowerProfileNormal: "标准",
        .perceptionPowerProfileReduced: "降低",
        .perceptionPowerProfileMinimal: "最低",
        .perceptionAudio: "环境语音",
        .perceptionAudioHint: "持续将环境语音转写为 agent 上下文（默认关闭）",
        .voiceFeedbackSection: "语音反馈",
        .personalVoiceToggle: "个人声线",
        .personalVoiceHint:
            "以你的声线朗读回复。开启后请前往 系统设置 ▸ 隐私与安全性 ▸ 个人声线 完成授权。",
        .personalVoiceRequest: "请求个人声线授权…",
        .sttEngine: "语音转写引擎",
        .sttEngineHint:
            "麦克风输入的语音转写。本地引擎完全在设备端运行（macOS 26 / iOS 26+）；云端引擎在全部版本可用（系统听写）。",
        .sttEngineAuto: "自动（26+ 本地 / 旧版云端）",
        .sttEngineCloud: "云端听写",
        .sttEngineLocal: "本地（设备端）",
        .agentApprovalSection: "工具审批",
        .agentApprovalPolicy: "审批策略",
        .agentApprovalInteractive: "高危时询问（默认）",
        .agentApprovalAuto: "自动放行高危调用",
        .agentApprovalNever: "一律拒绝高危调用",
        .agentApprovalHint: "高危工具：write_file、edit_file。",
        .agentApproveOnce: "允许本次",
        .agentApproveSession: "本会话内允许",
        .agentDeny: "拒绝",

        .proactiveNewFile: "检测到新文件：%@　要我看一眼吗？",
        .proactiveActionView: "查看",
        .proactiveDismiss: "忽略",
        .proactiveDraft: "检测到新文件：%@（完整路径：%@）。\n请按该路径用只读方式查看内容（read_file / view_image，不修改）。",
        .proactiveObservation: "已读取：%@（只读观察）：\n\n%@\n\n草稿（尚未发送）：%@\n",
        .proactiveReadFailed: "我无法只读访问：%@。原因：%@\n草稿（尚未发送）：%@\n",

        // Navigation
        .tabDashboard: "仪表盘",
        .tabChat: "聊天",
        .tabModels: "模型",
        .tabStatus: "状态",
        .tabSettings: "设置",
        .navigationTitle: "导航",

        // Chat
        .chatWelcomeTitle: "开始对话",
        .chatWelcomeDesc: "发送消息以开始本地 AI 推理",
        .chatSuggestionExplainMlx: "解释 MLX 张量运算",
        .chatSuggestionCompareCoreAi: "比较 CoreAI 和 MLX 在 Apple Silicon 上的表现",
        .chatSuggestionDebugSwiftui: "调试 SwiftUI 视图层级",

        // Models
        .noModelsLoaded: "未加载模型",
        .modelNotReadyTitle: "尚未选择模型 — 下载一个模型即可开始对话。",
        .modelNotReadyAction: "前往模型页",
        .modelNotDownloadedTitle: "模型 %@ 尚未下载 — 下载后即可开始对话。",
        .modelDownloadAction: "下载",
        .modelIsEmbedderTitle: "模型 %@ 是嵌入模型 — 请选择对话模型开始聊天。",
        .modelLoadError: "加载失败",
        .modelDeleteError: "删除失败",
        .modelDeleteButton: "删除",
        .modelViewDeleteConfirmTitle: "删除模型",
        .modelViewDeleteConfirmMessage: "此操作将从内存中移除 %@ 并删除所有缓存文件，无法撤销。",
        .modelViewDeleteConfirmAction: "删除",
        .modelViewDeleteCancelAction: "取消",
        .stopDownloadAction: "停止下载",
        .resumableBadgeFormat: "可续传 %@ — 点击下载从断点继续",
        .licenseBadgeA11yFormat: "许可证：%@",
        .stopDownloadHint: "现在停止；已下载的字节将保留，下次从断点继续",

        // Multimodal
        .multimodalTitle: "多模态输入/输出",
        .multimodalCamera: "摄像头（视觉）",
        .multimodalLiveFeed: "实时画面",
        .multimodalMic: "麦克风（听觉）",
        .multimodalSpeaker: "扬声器（语音）",
        .multimodalScreen: "屏幕（桌面捕获）",
        .multimodalTtsHint: "TTS 已激活 — 助手回复将以语音播报",
        .multimodalToggleLabel: "多模态控制",
        .multimodalToggleHint: "显示/隐藏摄像头、麦克风和扬声器控制",
        .multimodalScreenCaptureLabel: "捕获屏幕",
        .multimodalScreenCaptureHint: "截取当前显示器画面",
        .multimodalScreenLiveFeed: "屏幕画面",
        .multimodalScreenCaptureActive: "捕获中",
        .multimodalSTTPartialLabel: "实时转录",

        // Chat i18n gaps (UX-03)
        .clearConversationTitle: "清空对话？",
        .clearAllAction: "全部清空",
        .clearConversationMessage: "此操作将删除当前对话的所有消息。可使用 ⌘Z 撤销。",
        .generationFailed: "生成失败",
        .modelLoadingTitle: "模型仍在加载中",
        .modelUnsupportedTitle: "此引擎不支持该模型的架构 — 请选择或移除其他模型",
        .contextCompactedBadge: "已压缩 %d 条早期消息以适配上下文窗口",
        .skillRegistryUnavailable: "技能注册表不可用",
        .sessionCompressorUnavailable: "会话压缩器不可用",
        .sessionLoadFailed: "加载会话失败",
        .sessionSummaryLoadFailed: "加载会话摘要失败",
        .sessionDeleteFailed: "删除会话失败",
        .modelSwitchFailed: "切换模型失败，对话保持不变",
        .projectNameRequired: "请填写项目名",
        .projectCreateFailed: "创建项目失败",
        .projectDeleteFailed: "删除项目失败",
        .tabProjects: "项目",
        .projectNew: "新建项目",
        .projectAllowCoding: "允许编码",
        .projectChooseFolder: "选择一个工作目录",
        .projectFiles: "项目文件",
        .projectSessions: "会话",
        .projectDeleteConfirm: "删除该项目？其中的会话会保留到「会话」列表。",
        .projectNoFolder: "未绑定目录 — 仅聊天与文档",
        .projectEmptyFiles: "该目录暂无文件",
        .projectNamePlaceholder: "项目名称",
        .memorySearchFailed: "记忆搜索失败",
        .memoryLoadFailed: "加载记忆失败",
        .settingsResetToDefaults: "设置已恢复默认",

        // Missing zhHans keys (P1 fix: 18 keys)
        .enterTokenPlaceholder: "输入 Token…",
        .hubHuggingFace: "HuggingFace",
        .hubModelScope: "ModelScope",
        .hubTokensHint: "模型 Hub 访问 Token（HuggingFace、ModelScope）。安全存储在 macOS 钥匙串中。",
        .hfMirrorToggle: "使用 hf-mirror.com 镜像",
        .hfMirrorHint:
            "当 huggingface.co 不可达时，下载与搜索改走 hf-mirror.com 中继。文件与其逐字节一致，但中继为第三方托管——需要严格来源可信时请关闭。",
        .hfEndpointStatus: "当前端点：%@ · %@",
        .hfEndpointSourceEnvironment: "已被 HF_ENDPOINT 环境变量锁定（env 优先，此开关暂不起作用）",
        .hfEndpointSourceMirrorEnv: "由 HF_ENDPOINT_MIRROR 选定",
        .hfEndpointSourcePersistedToggle: "由本开关选定",
        .hfEndpointSourceDefault: "默认",
        .hubTokensTitle: "Hub Token",
        .notConfigured: "未配置",
        .sectionModels: "模型",
        .readyRootHint: "就绪模型目录",
        .sectionServer: "服务",
        .sectionSystem: "系统",
        .sectionWorkflow: "工作流",
        .sidebarNavigation: "导航",
        .cancelButton: "取消",

        // Dashboard
        .dashboardTitle: "仪表盘",
        .dashboardTokenChartDesc: "Token 吞吐量图表",
        .dashboardMemChartDesc: "内存图表：GPU 显存与 KV 缓存",

        // ViewState

        // Status Pill
        .statusRunning: "运行中",
        .statusStarting: "启动中",
        .statusStopping: "停止中",
        .statusStopped: "已停止",
        .statusError: "错误",
        .dismissError: "关闭错误",
        .retryAction: "重试",

        // LogLevel display names
        .logLevelDebug: "调试",
        .logLevelInfo: "信息",
        .logLevelWarning: "警告",
        .logLevelError: "错误",

        // Accessibility Labels
        .appLabel: "ocoreai",
        .appTitle: "ocoreai",
        .modelSelectorLabel: "模型选择器",
        .modelSelectorValueDefault: "未选择模型",
        .clearConversationLabel: "清空对话",
        .clearConversationHint: "移除此对话的所有消息",
        .chatLabel: "聊天",
        .chatConnected: "本地后端已连接",
        .chatLoading: "后端加载中",
        .messagesLabel: "消息",
        .assistantTyping: "助手正在输入",
        .messageInputLabel: "消息输入框",
        .messageInputHint: "输入消息后按回车发送",
        .stopStreamingLabel: "停止流式输出",
        .composerSteerLabel: "引导本轮",
        .composerSteerHint: "不打断当前回复，向进行中的一轮发送方向修正",
        .composerSteerQueued: "待引导",
        .steerPersistenceFailed: "无法保存这次方向修正。文本仍在输入框中，请重试。",
        .sendMessageLabel: "发送消息",
        .sendMessageHint: "点击发送你的消息",
        .youLabel: "你",
        .ocoreaiLabel: "ocoreai",
        .suggestionHint: "点击使用此建议作为你的消息",
        .localLabel: "本地",
        .dashboardLabel: "仪表盘",
        .areaGraphTokenDesc: "显示 Token 吞吐量随时间变化的区域图",
        .areaGraphGpuDesc: "显示 GPU 显存使用随时间变化的区域图",
        .kvCacheLineDesc: "KV 缓存使用量折线图",
        .modelStartingLabel: "模型加载中",
        .modelServingLabel: "模型推理中",
        .modelStoppedLabel: "模型已停止",
        .multimodalControlsLabel: "多模态控制",
        .enableCameraLabel: "启用摄像头",
        .enableCameraHint: "打开或关闭摄像头",
        .cameraPreviewLabel: "摄像头实时画面预览",
        .captureFrameLabel: "捕获帧",
        .captureFrameHint: "从摄像头拍摄快照",
        .enableMicLabel: "启用麦克风",
        .enableMicHint: "打开或关闭麦克风",
        .stopRecordingLabel: "停止录音",
        .stopRecordingHint: "停止当前录音",
        .startRecordingLabel: "开始录音",
        .startRecordingHint: "开始录制音频",
        .lastTranscriptLabel: "最后语音识别结果",
        .enableSpeakerLabel: "启用扬声器",
        .enableSpeakerHint: "打开或关闭语音合成",
        .ttsActiveLabel: "语音合成已激活",
        .statusIndicatorsLabel: "多模态状态指示器",

        // Status dot labels
        .statusCameraActive: "摄像头活动中",
        .statusRecording: "录音中",
        .statusSpeaking: "语音播放中",
        .statusActive: "活动中",
        .statusInactive: "非活动",

        // A11y templates
        .a11yStatus: "状态",
        .a11yModel: "模型",
        .a11yComputeChannel: "通道",
        .a11yMemoryGuard: "内存护栏已启动",
        .a11yCodeBlock: "代码块",
        .a11yLoadModel: "加载",

        // Settings / About
        .aboutTitle: "ocoreai",
        .aboutVersionFormat: "v%@ · macOS 14+ / iOS 17+",
        .checkForUpdates: "检查更新…",
        .checkingForUpdates: "检查中…",
        .updatesUpToDate: "已是最新版本。",
        .updateAvailablePrompt: "新版本 %@ 可用。打开发布页下载？",
        .updateUnavailable: "暂无法检查更新——请检查网络连接。",
        .thirdPartyNotices: "第三方许可…",
        .thirdPartyNoticesIntro:
            "ocoreai 自身代码采用 MIT。它链接或派生的每个组件各自保留其条款，全文列于下方。",
        .thirdPartyNoticesUnavailable:
            "此构建未包含第三方许可文本——打包时请执行 scripts/bundle-licenses.sh。",
        .thirdPartyNoticesApple: "源自 Apple",
        .thirdPartyNoticesAppleDetail:
            "派生自 apple/coreai-models 的文件保留 Apple 版权头。下方 BSD-3 全文即上游 LICENSE，打包时已逐字节校验。",
        .thirdPartyNoticesDependencies: "链接的依赖",
        .thirdPartyNoticesDependenciesDetail:
            "BSD-3 与 Apache-2.0 要求许可文本随产品一同分发，因此每个依赖的全文都打进应用内。",
        .thirdPartyNoticesVendored: "随源码分发的文件",
        .thirdPartyNoticesVendoredDetail:
            "这些第三方文件以副本形式放在本仓库源码树中，而非包依赖。每个都连同 SHA-256 记录在 THIRD-PARTY-LICENSES/manifest.json，审计时会拿文件本体重新核算该摘要。",
        .thirdPartyNoticesCodex:
            "openai/codex 仅作语义参照：它是 Rust，未被链接，本应用不重分发其源码。",
        .thirdPartyNoticesFrameworks:
            "Apple 系统框架由 macOS 在运行时链接，不随本应用重分发，仍受 Apple 平台条款约束。",
        .capabilityBackend: "推理后端",
        .capabilityUnavailable: "不可用",
        .capabilityOn: "启用",
        .capabilityOff: "未启用",
        .capabilityA11yOn: "项已启用",
        .capabilityA11yOff: "项未启用",

        // Model info
        .modelInfoVLM: "多模态",

        // Chart
        .chartGB: "GB",

        // Models
        .defaultModel: "配置的默认模型",
        .noModelSelected: "未选择模型",
        .clear: "清空",
        .tryAgain: "重试",
        .copyMessage: "复制消息",
        .undoAction: "撤销",
        .regenerateMessage: "重新生成",
        .editMessage: "编辑",
        .editAndResend: "编辑并重发",
        .editSendAction: "重新发送",
        .editShortcutHint: "⌘↵ 重发 · Esc 取消",
        .editNothingToSend: "没有可重发的内容——消息为空。",
        .copyCode: "复制代码",

        // Sessions
        .tabSessions: "会话",
        .newChat: "新聊天",
        .newChatHint: "开始新对话，保留当前对话",
        .recentChats: "最近聊天",
        .openSession: "在聊天中打开",
        .sessionSearchPlaceholder: "搜索会话...",
        .sessionListEmpty: "暂无会话",
        .sessionSelectHint: "选择会话查看详情",
        .sessionDelete: "删除会话",
        .sessionDeleteConfirm: "确定删除此会话？所有消息将丢失。",
        .sessionSummary: "会话摘要",
        .sessionModel: "模型",
        .sessionCreatedAt: "开始于",
        .sessionMessageCount: "消息",
        .sessionTokenCount: "Token 数",
        .memoryTitle: "记忆事件",
        .memorySearchPlaceholder: "搜索记忆...",

        // Skills
        .tabSkills: "技能",
        .skillListEmpty: "暂无技能",
        .skillName: "名称",
        .skillCategory: "分类",
        .skillDescription: "描述",
        .skillTags: "标签",
        .skillContentTitle: "内容",
        .skillDependencies: "依赖",

        // System
        .tabSystem: "系统",
        .systemMCPSection: "MCP 服务",
        .systemMCPEmpty: "未连接 MCP 服务",
        .systemMCPConnected: "已连接",
        .systemMCPDisconnected: "未连接",
        .systemMCPName: "服务名称",
        .systemMCPCommand: "命令",
        .systemToolsSection: "工具",
        .systemToolsEmpty: "暂无工具",
        .systemAuditSection: "审计日志",
        .systemAuditEmpty: "暂无审计记录",
        .systemAuditStatus: "状态",
        .systemReasoningSection: "推理管线",
        .a11yThinkingExpanded: "已展开",
        .a11yThinkingCollapsed: "已折叠",
        .errorEngineBusy: "上一条回复仍在生成中，可直接重试。",
        .systemClearAudit: "清空审计日志",
        .systemClearAuditConfirm: "清空所有审计记录？",

        // Skills
        .skillAll: "全部",

        // Per-model inference params
        .modelParamsTitle: "推理参数",
        .modelParamTemperature: "温度",
        .modelParamTemperatureHint: "控制随机性 (0.0–2.0)",
        .modelParamTopP: "Top P",
        .modelParamTopPHint: "核采样阈值",
        .modelParamTopK: "Top K",
        .modelParamTopKHint: "保留 K 个最可能的 token",
        .modelParamMaxTokens: "最大 Token 数",
        .modelParamMaxTokensHint: "最大输出 token 数",
        .modelParamRepeatPenalty: "重复惩罚",
        .modelParamRepeatPenaltyHint: "重复 token 的惩罚系数",
        .modelParamFrequencyPenalty: "频率惩罚",
        .modelParamPresencePenalty: "存在惩罚",
        .modelParamReasoningEffort: "推理强度",
        .modelParamReasoningEffortHint:
            "仅显示由此模型 chat-template 实测的推理强度；模型默认继承其原生设置。",
        .modelParamMinP: "最小 P",
        .modelParamMinPHint: "最小概率阈值 (0.0–1.0)",
        .modelParamSeed: "种子",
        .modelParamSeedHint: "确定性采样种子",
        .modelParamMaxKV: "最大 KV 缓存",
        .modelParamMaxKVHint: "最大 KV 缓存大小（启用轮转缓存）",
        .modelParamContextWindow: "上下文窗口",
        .modelParamContextWindowHint: "模型声明 %@，留空即继承，更小值收紧各处预算。",
        .modelParamContextWindowUnknown: "未声明窗口，设置后才启用预算。",
        .modelParamRepeatWindow: "重复惩罚窗口",
        .modelParamRepeatWindowHint: "重复惩罚的近期 token 窗口",
        .modelParamRepeatCtx: "重复上下文大小",
        .modelParamRepeatCtxHint: "重复惩罚的上下文窗口",
        .modelParamPresenceCtx: "存在上下文大小",
        .modelParamPresenceCtxHint: "存在惩罚的上下文窗口",
        .modelParamFrequencyCtx: "频率上下文大小",
        .modelParamFrequencyCtxHint: "频率惩罚的上下文窗口",
        .modelParamSave: "保存",
        .modelParamReset: "恢复默认",
        .modelParamDefaults: "默认值",
        .modelParamModelDefault: "模型默认",
        .modelParamModelDefaultWithValue: "模型默认（%@）",
        .modelParamReasoningUnavailable: "此模型暂不可用",
        .modelViewTapToEdit: "点击编辑参数",

        // Model Search
        .modelSearchQuickLoad: "快速加载",
        .modelSearchSelectHub: "选择源",
        .modelSearchHFHub: "搜索 HuggingFace Hub…",
        .modelSearchModelScope: "搜索 ModelScope…",
        .modelSearchSearching: "搜索中…",
        .modelSearchAction: "搜索",
        .modelSearchDismiss: "关闭",
        .modelSearchNoResults: "未找到匹配的模型",
        .modelSearchFailedFormat: "%1$@ 搜索失败：%2$@",
        .modelSearchFailedHFHint: "若网络无法访问 huggingface.co，请在「设置」中开启 HF 镜像。",
        .modelSearchFailedMSHint: "若网络无法访问 modelscope.cn，请切换来源为 Hugging Face。",
        .modelSearchEmpty: "未找到结果",
        .engineNotAvailable: "引擎不可用",

        // Model search
        .codeLanguageFallback: "代码",
        .modelErrorOccurred: "发生错误",

        // System notification. Approval banner
        .approvalNotificationTitle: "ocoreai 需要你的批准",
        .approvalNotificationBody: "%1$@：%2$@\n点击返回对话裁决。",

        // Quick-load recommended models
        .quickModelLFM3: "LFM3 1.7B 4-bit · 默认模型 · ~945 MB",
        .quickModelQwen35: "Qwen3.5 0.8B 4-bit · 轻量快速 · ~652 MB",
        .quickModelQwen38: "Qwen3.8 27B 4-bit · 强推理 · ~16.1 GB",
        .quickModelQwen36: "Qwen3.6 35B MoE 4-bit · 强推理 · ~20.4 GB",
        .quickModelQwen4A3B: "Qwen4 35B-A3B MoE 4-bit · 自投机 MTP · ~35.2 GB",
        .quickModelGemmaE2B: "Gemma 4 E2B 4-bit · 轻量指令微调 · ~3.58 GB",
        .quickModelGemma26B: "Gemma 4 26B 4-bit · 强混合注意力 · ~15.4 GB",

        // 首跑流程(P9)
        .firstRunTitle: "开始设置",
        .firstRunChecking: "正在检查这台机器…",
        .firstRunNeedsModelDesc:
            "默认模型还没在这台机器上。下载它,ocoreai 会用一次真实回答验证整条链路,然后才宣布就绪。",
        .firstRunDownloadAction: "下载并开始",
        .firstRunDownloading: "正在下载…",
        .firstRunLoading: "正在加载模型…",
        .firstRunVerifying: "正在用一次真实提问验证…",
        .firstRunVerifiedTitle: "链路验证通过。",
        .firstRunAnswerLabel: "模型的回答:",
        .firstRunContinueAction: "开始使用",
        .firstRunFailedTitle: "设置失败",
        .firstRunChooseAnotherModel: "选择其他模型",
        .firstRunSkipAction: "跳过，进入应用",
    ]

}

private func resolve(key: StringKey, locale: OCALocale) -> String {
    if locale == .zhHans, let override = L10nTables.zh[key] {
        return override
    }
    return L10nTables.base[key] ?? "\u{26A0}\u{FE0F} \(key.rawValue)"
}
