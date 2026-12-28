// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Application entry point. MacOS 14+ / iOS 17+ / iPadOS 17+
///
/// HIG-compliant structure:
///   • macOS: single-instance Window (not WindowGroup), standard title bar
///   • NavigationSplitView: sidebar + detail (two-column)
///   • Settings via Cmd+, (CommandGroup replacing: .appSettings)
///   • Sidebar driven by AppState.selectedTab (single source of truth)
///   • Keyboard shortcuts localized via StringKey.l
///
/// @Observable pattern: AppState is now Observable; accessed as computed property.

import Foundation
import Logging
import SwiftUI

/// Real process entry. Branches once, then delegates:
///   • `ocoreai serve` → `HeadlessServer.run()` (windowless AppKit runloop,
///     engine + HTTP bridge, SIGTERM/stdin-EOF shutdown). This is the fix
///     for the headless-boot gap: previously the engine only booted via
///     SwiftUI View instantiation, which never happens without WindowServer.
///   • `ocoreai --version` / `-v` → print the bundle version, exit 0.
///   • `ocoreai --help` / `-h` / `help` → usage, exit 0.
///   • `ocoreai connect …` → `HarnessConnect` (see its header). Exits with its own code.
///   • `ocoreai acp` → `ACPAgentRuntime` (see its header). Windowless engine, no HTTP bridge, and
///     Agent Client Protocol messages on stdio, which is how an editor drives this agent.
///   • `ocoreai serve --help` → the same usage, exit 0; any other argument after `serve` →
///     usage on stderr and exit 64 (`EX_USAGE`), booting nothing.
///   • anything else → `OcoreaiGUIApp.main()`. The untouched SwiftUI path,
///     byte-identical to the previous `@main struct OcoreaiApp: App`.
@main
struct OcoreaiApp {
    static func main() {
        // Hearing engine self-probe (internal transport. See HearingReadiness): the parent
        // re-execs this binary in probe mode so a SIGTRAP inside Apple's Speech framework
        // kills a throwaway child instead of the app. Checked before every other branch, so
        // probe mode can never boot the GUI or bind a port.
        if HearingSelfProbe.isRequested(arguments: CommandLine.arguments) {
            HearingSelfProbe.run(arguments: CommandLine.arguments)
        }
        if let report = CLIMode.informationalReport(for: CommandLine.arguments) {
            // The report owns its trailing newline. `print` would append a second one to the
            // OpenAPI document, whose canonical text already ends in `\n`, and stdout is how
            // `make openapi` writes the committed artefact, so a stray byte there is a stale
            // contract in git rather than a cosmetic one.
            FileHandle.standardOutput.write(
                Data((report.hasSuffix("\n") ? report : report + "\n").utf8))
            exit(0)
        }
        switch HarnessConnect.request(for: CommandLine.arguments) {
        case .notConnect: break
        case .help:
            FileHandle.standardOutput.write(Data((HarnessConnect.usageText() + "\n").utf8))
            exit(0)
        case .noHarness:
            FileHandle.standardError.write(
                Data(
                    (HarnessConnect.usageText() + "\n\nocoreai: 'connect' needs a harness name\n")
                        .utf8))
            exit(64)  // EX_USAGE
        case .unknownHarness(let name):
            FileHandle.standardError.write(
                Data(
                    ("ocoreai: connect does not know harness \"\(name)\" — supported: "
                        + HarnessConnect.harnesses.keys.sorted().joined(separator: ", ") + "\n")
                        .utf8))
            exit(64)
        case .refused(let unrecognized):
            FileHandle.standardError.write(
                Data(
                    ("ocoreai: 'connect' cannot honour \"" + unrecognized.joined(separator: "\" \"")
                        + "\" — see `ocoreai connect --help`\n").utf8))
            exit(64)
        case .run(let harness, let binaryName, let dryRun, let harnessArgs):
            exit(
                HarnessConnect.run(
                    harness: harness, binaryName: binaryName,
                    dryRun: dryRun, harnessArgs: harnessArgs))
        }
        switch ACPMode.request(for: CommandLine.arguments) {
        case .notACP: break
        case .help:
            FileHandle.standardOutput.write(Data((ACPMode.usageText() + "\n").utf8))
            exit(0)
        case .refused(let unrecognized):
            // Same rule as `serve`: a token this face cannot honour is named before anything boots,
            // because after it boots the only reader of the refusal is a log line in a subprocess
            // the editor already thinks it is talking to.
            FileHandle.standardError.write(
                Data(
                    ("ocoreai: 'acp' takes no arguments — \""
                        + unrecognized.joined(separator: "\" \"")
                        + "\" would have been ignored. See `ocoreai acp --help`.\n").utf8))
            exit(64)  // EX_USAGE
        case .run:
            #if os(macOS)
            ACPAgentRuntime.run()
            #else
            FileHandle.standardError.write(
                Data("ocoreai: 'acp' is a macOS face — there is no windowless host here\n".utf8))
            exit(64)
            #endif
        }
        switch HeadlessMode.serveRequest(for: CommandLine.arguments) {
        case .run:
            HeadlessServer.run()
        case .help:
            // The other half of the same answer: a stranger's first try is `serve --help`, and
            // until now that token booted a production server against the caller's own data.
            FileHandle.standardOutput.write(Data((CLIMode.usageText() + "\n").utf8))
            exit(0)
        case .refused(let unrecognized):
            // `serve` consumes no arguments, so honouring the invocation silently would mean
            // serving on a configuration nobody asked for. Name the tokens, print the real
            // configuration channel, and leave the exit code for a script to read.
            let refusal =
                CLIMode.usageText()
                + "\n\nocoreai: 'serve' takes no arguments — \""
                + unrecognized.joined(separator: "\" \"")
                + "\" would have been ignored. Configure the bridge with the environment "
                + "variables above (OCOREAI_HOST, OCOREAI_PORT)."
            FileHandle.standardError.write(Data((refusal + "\n").utf8))
            exit(64)  // EX_USAGE
        case .notServe:
            OcoreaiGUIApp.main()
        }
    }
}

/// SwiftUI scene graph (formerly `@main struct OcoreaiApp: App`). `@main`
/// moved to the branching entry above. Exactly one process entry allowed.
struct OcoreaiGUIApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        // macOS: single-instance window. HIG compliant
        Window("ocoreai", id: "main") {
            OcoreaiShellView()
        }
        //  .windowResizability(.default) is the macOS standard. .contentSize
        // can cause window activation issues with TextField focus (radar 91608726)
        .windowStyle(.titleBar)
        // Settings via Cmd+,. MacOS standard
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .undoRedo) {
                Button(StringKey.undoAction.l, action: { AppState.shared.performUndo() })
                    .disabled(!AppState.shared.hasUndo)
                    .keyboardShortcut("z", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) {
                Button(StringKey.tabSettings.l) {
                    AppState.shared.selectedTab = .settings
                }
                // Replacing .appSettings removes the system item, so the ⌘, it used to
                // carry has to be declared here or the Settings key is gone.
                .keyboardShortcut(",", modifiers: .command)
            }
            // Edit ▸ Paste Image or Files. The guaranteed route for a clipboard
            // screenshot or Finder copy, because the text field's own field editor
            // claims plain-text ⌘V. ⇧⌘V never collides with it.
            CommandGroup(after: .pasteboard) {
                Button(StringKey.pasteAttachment.l) {
                    _ = ChatState.shared.ingestPasteboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandMenu(StringKey.navigationTitle.l) {
                // ⌘1–⌘8 follow the sidebar's own order (AppTab.serverGroup +
                // workflowGroup + systemGroup, minus Settings, which owns ⌘,):
                // muscle memory and eye order must not be two different truths.
                Button(StringKey.tabDashboard.l) {
                    AppState.shared.selectedTab = .dashboard
                }
                .keyboardShortcut("1")
                Button(StringKey.tabChat.l) {
                    AppState.shared.selectedTab = .chat
                }
                .keyboardShortcut("2")
                Button(StringKey.tabProjects.l) {
                    AppState.shared.selectedTab = .projects
                }
                .keyboardShortcut("3")
                Button(StringKey.tabModels.l) {
                    AppState.shared.selectedTab = .models
                }
                .keyboardShortcut("4")
                Button(StringKey.tabSessions.l) {
                    AppState.shared.selectedTab = .sessions
                }
                .keyboardShortcut("5")
                Button(StringKey.tabSkills.l) {
                    AppState.shared.selectedTab = .skills
                }
                .keyboardShortcut("6")
                Button(StringKey.tabSystem.l) {
                    AppState.shared.selectedTab = .system
                }
                .keyboardShortcut("7")
                Button(StringKey.tabStatus.l) {
                    AppState.shared.selectedTab = .status
                }
                .keyboardShortcut("8")
            }
        }
        #else
        WindowGroup {
            OcoreaiShellView()
        }
        #endif
    }
}

/// Root Shell View. Two-column: sidebar + detail, HIG compliant

struct OcoreaiShellView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    // derive theme directly from colorScheme. Eliminates one-frame white flash
    // where @State initialized from hardcoded .light
    private var theme: OcoreaiTheme {
        OcoreaiTheme.theme(from: colorScheme)
    }
    @Bindable private var appState = AppState.shared

    var body: some View {
        // First-run routing (P9 slice 2): a stranger's first screen is the flow,
        // a returning or bypassed machine gets the normal UI. The lifecycle
        // modifiers live on the wrapper, not on the shell: the engine must boot
        // while Welcome owns the window, because the flow resolves its facts from
        // the pool — and `initialize()` is idempotent, so the shell's own arrival
        // never re-runs it.
        Group {
            if FirstRunDriver.shared.bypassed || FirstRunDriver.shared.phase == .done {
                shell
            } else {
                WelcomeView()
            }
        }
        .environment(\.ocoreaiTheme, theme)
        // ScenePhase .inactive (command-tab, alert popup) should not throttle
        // polling, only background truly means the user isn't looking.
        .onChange(of: scenePhase) { _, phase in
            appState.isForeground = (phase != .background)
        }
        .onAppear {
            appState.initialize()
            FirstRunDriver.shared.start()
        }
        .onDisappear {
            appState.shutdown()
        }
        // `.contain` is load-bearing: a label without an element turns every leaf
        // under it into this label's content (the welcome screen announced its
        // buttons as "ocoreai"), so children stay enumerated and keep their own text.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StringKey.appLabel.l)
        .frame(minWidth: 580, minHeight: 420)
    }

    private var shell: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            TabDetailView()
        }
        .navigationSplitViewStyle(.balanced)
    }
}

// MARK: - Detail Router

private struct TabDetailView: View {
    @Bindable private var appState = AppState.shared

    var body: some View {
        content
            .navigationTitle(appState.selectedTab.title)
            .accessibilityLabel("\(appState.selectedTab.title) \(StringKey.appTitle.l)")
    }

    @ViewBuilder
    private var content: some View {
        switch appState.selectedTab {
        case .dashboard: DashboardView()
        case .chat: ChatView()
        case .projects: ProjectsView()
        case .models: ModelView()
        case .sessions: SessionView()
        case .skills: SkillsView()
        case .system: SystemView()
        case .settings: SettingsView()
        case .status: StatusView()
        }
    }

}

// MARK: - Sidebar

private struct SidebarView: View {
    @Bindable private var appState = AppState.shared
    @State private var sessionManager = SessionManager.shared

    var body: some View {
        sidebarBody
            .listStyle(.sidebar)
            .accessibilityLabel(StringKey.sidebarNavigation.l)
            .task(id: appState.isConnected) {
                guard appState.isConnected else { return }
                await sessionManager.ensureRestored()
            }
    }

    #if os(macOS)
    private var sidebarBody: some View {
        List(selection: $appState.selectedTab) {
            sidebarSections
        }
    }
    #else
    // iOS: `List(selection:)` is unavailable. Rows drive `selectedTab`
    // via their Button action instead (macOS keeps binding selection).
    private var sidebarBody: some View {
        List {
            sidebarSections
        }
    }
    #endif

    @ViewBuilder
    private var sidebarSections: some View {
        sidebarSection(
            icon: "server.rack", title: StringKey.sectionServer.l, tabs: AppTab.serverGroup)
        recentChatsSection
        sidebarSection(
            icon: "brain.head.profile", title: StringKey.sectionWorkflow.l,
            tabs: AppTab.workflowGroup)
        sidebarSection(
            icon: "gearshape.2", title: StringKey.sectionSystem.l, tabs: AppTab.systemGroup)
    }

    @ViewBuilder
    private var recentChatsSection: some View {
        if !sessionManager.recentSessions.isEmpty {
            Section {
                ForEach(sessionManager.recentSessions, id: \.id) { session in
                    Button {
                        Task {
                            await sessionManager.selectSession(session)
                            appState.selectedTab = .chat
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.summary ?? session.modelId)
                                .font(.ocoreaiText(12))
                                .lineLimit(1)
                            Text(session.modelId)
                                .font(.ocoreaiText(10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(session.summary ?? session.modelId)
                    .accessibilityHint(StringKey.openSession.l)
                }
            } header: {
                Text(StringKey.recentChats.l)
            }
        }
    }

    private func sidebarSection(icon: String, title: String, tabs: [AppTab]) -> some View {
        Section {
            ForEach(tabs) { tab in
                #if os(macOS)
                SidebarRow(tab: tab)
                    .tag(tab)
                #else
                Button(action: { appState.selectedTab = tab }) {
                    SidebarRow(tab: tab)
                }
                .buttonStyle(.plain)
                #endif
            }
        } header: {
            SectionHeaderLabel(icon: icon, title: title)
        }
    }
}

private struct SidebarRow: View {
    let tab: AppTab

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tab.icon)
                .font(.ocoreaiText(14, weight: .medium))
                .frame(width: 22, height: 22)
                .symbolRenderingMode(.monochrome)
                // Decorative: a label on the row would otherwise reach this image too and
                // VoiceOver reads every sidebar row twice (measured in the live AX tree).
                .accessibilityHidden(true)
            Text(tab.title)
                .font(.ocoreaiText(14))
        }
        // List(selection:) already provides selection state, accent highlighting,
        // and VoiceOver traits, no need to duplicate those responsibilities.
    }
}

private struct SectionHeaderLabel: View {
    let icon: String
    let title: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.ocoreaiText(11, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .kerning(0.6)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
    }
}

// MARK: - macOS App Delegate

#if os(macOS)
@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        // Single-instance gate BEFORE any UI boots (native double-click
        // semantics): if another live instance owns the flock, bring ITS
        // window forward and exit immediately. The user's second click is
        // a summon, not a spawn. Same lock object as OcoreaiEngine.start()
        // uses (flock is per-fd; one holder object shared across both
        // paths keeps acquisition idempotent). Crash-safe: kernel releases.
        switch OcoreaiEngine.shared.singleInstance.tryAcquire() {
        case .busy(let pid):
            Logger(label: "ocoreai").error(
                "Second instance refused — activating holder pid \(pid.map(String.init) ?? "?")"
            )
            if let pid, let holder = NSRunningApplication(processIdentifier: pid) {
                holder.activate(options: [.activateIgnoringOtherApps])
            }
            NSApplication.shared.terminate(nil)
            return
        default:
            break  // acquired / skipped / unavailable — proceed normally
        }

        // Register global crash handlers early. Captures inference OOM, segfault, etc.
        registerGlobalCrashHandlers()

        // MARK: - HF Hub Environment Configuration

        // Disable xet (Rust-based) downloader to prevent cooperative cancellation failure.
        // xet swallows Python exceptions in its Rust frame, causing Task cancellation to hang.
        // Disable xet backend to avoid HuggingFace cache corruption on macOS (MLX upstream pattern).
        setenv("HF_HUB_DISABLE_XET", "1", 1)

        // HF_ENDPOINT: single choke with the App/HeadlessServer rules,
        // operator explicit HF_ENDPOINT is never clobbered (the old
        // unconditional `if let mirror … setenv(_, 1)` overwrote it), and the
        // persisted GUI toggle survives relaunch.
        HFMirrorPolicy.apply()

        // Startup hub-reachability probe (10-06 live evidence: huggingface.co
        // unreachable for hours while api.github.com was fine. GFW-style
        // partial blocking). The embedding circuit breaker absorbs the storm
        // but says nothing ACTIONABLE; a local-first app must tell the user
        // which network face is down and what the lever is. Deliberately
        // does NOT auto-switch to a mirror: model provenance trust is a
        // user decision (hf-mirror.com serves identical blobs but is a
        // third-party relay. The user opts in via HF_ENDPOINT_MIRROR).
        Task.detached(priority: .utility) {
            // When a mirror endpoint is already configured, huggingface.co
            // unreachability is expected AND irrelevant. Don't warn.
            let endpoint = ProcessInfo.processInfo.environment["HF_ENDPOINT"] ?? ""
            if !endpoint.isEmpty && !endpoint.contains("huggingface.co") { return }
            var req = URLRequest(url: URL(string: "https://huggingface.co/api/models")!)
            req.timeoutInterval = 8
            let reachable: Bool
            if let (_, resp) = try? await URLSession.shared.data(for: req),
                let http = resp as? HTTPURLResponse
            {
                reachable = (200 ..< 400).contains(http.statusCode)
            } else {
                reachable = false
            }
            if !reachable {
                Logger(label: "ocoreai.network").warning(
                    "huggingface.co unreachable at startup — semantic embeddings & new-model downloads will stay offline-degraded (breaker throttles retries). Existing cached models unaffected. To use a mirror: relaunch with HF_ENDPOINT_MIRROR=https://hf-mirror.com"
                )
            }
        }

        // macOS HIG: activate application so it becomes key window immediately
        // This prevents the terminal/console from stealing keyboard focus
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)

        // Explicit SIGTERM ownership (macOS GUI apps: default disposition
        // demonstrably did NOT terminate. Live repro 2026-10-09: two
        // SIGTERMs survived, the port closed but the process lingered,
        // poisoning the next launch's port + single-instance checks).
        // Install the SAME source headless uses: beginShutdown drains the
        // engine (30s bounded) with a 35s force-exit ceiling, then
        // NSApplication.terminate. Idempotent (shutdownStarted latch).
        HeadlessRuntime.installShutdownSignal()

        // Ensure the main window becomes key & ordered front
        if let mainWindow = NSApp.mainWindow {
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Cmd+Q / Quit path: kick the same bounded drain the SIGTERM path
        // uses (idempotent via shutdownStarted latch; the terminate(nil)
        // inside beginShutdown is a harmless re-entry during termination).
        HeadlessRuntime.beginShutdown(reason: "applicationWillTerminate")

        // exec_sessions: terminate any live shell sessions (SIGTERM → 2s
        // grace → SIGKILL, mirrors ExecTools.terminateProc) + drop their
        // temp capture dirs. Bounded wait so a hung child never blocks
        // the AppKit termination path indefinitely.
        let group = DispatchGroup()
        group.enter()
        Task {
            _ = await ExecSessionManager.shared.shutdown()
            group.leave()
        }
        _ = group.wait(timeout: .now() + 5)
    }
}
#endif
