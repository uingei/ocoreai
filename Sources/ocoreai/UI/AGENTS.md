# UI — the surface must not outclaim the engine

`Sources/ocoreai/UI/`: `Application.swift`, `Views/`, `ViewModels/`, `Models/`, `Theme/`, plus the
dashboard. Root `AGENTS.md` governs; invariant 2 there (the surface never claims more than the engine
delivered) is *this* subtree's whole job.

## State by authority
- Engine actors own engine/model truth (what is loaded, KV pressure, prefix reuse).
  `SessionManager` + SQLite own durable sessions. A `@MainActor` view model owns this window's
  presentation only. A stream/continuation owns one turn, never the app.
- Persisted keys declare their scope — global | session | model | window. A key that is too broad is
  how one session's setting bleeds into another (cf. `SessionIsolationTests`).
- Paint optimistically, roll back visibly; a stale async result must never overwrite newer intent
  (generation counter or request token). Keep reference identity on no-ops so SwiftUI does not
  invalidate a heavy tree for nothing.

## Attention belongs to the user
- No navigation, focus change, sheet or announcement just because something *happened* in the
  background (model loaded, tool finished, a log line appeared). Offer an affordance; leave the
  foreground where the user put it.
- One cancel gesture, exactly one effect. Keyboard ownership follows focus.
- Expensive surfaces (live tools, video, terminals) stay alive when hidden.
- Five non-happy states, each owing honest copy and a way out. Named today: empty (`chatWelcomeTitle`),
  loading, degraded/stopped/failed (one readout per engine state, each with an affordance:
  `DashboardHealth`), recovery (`retryAction`). Reconnecting is not: 0 hits for `reconnect` in the
  string table — measured, not claimed. Say "heuristic tokenizer", say "model not loaded"; never render blank
  (`ThirdPartyNoticesView` is the pattern: absent texts ⇒ the panel says so).

## On anything user-visible, the HIG is the authority
Not codex, not mlx-swift-lm (it ships no GUI). Duties: ⌘ coverage and a sane focus order for
primary actions, `Cmd+,` grouped Settings, `textSelection` on anything readable, accessibility labels,
Dark Mode + Dynamic Type, destructive-confirmation wording, and answering in the medium the user used
— this app hears and speaks, so a voice turn ends in voice, not in text the user must read.
- Ornament is not information: delete slogans, explanatory paragraphs and secondary labels. If a screen is
  unreadable once they are gone, the defect is the layout — fix the layout, not the labels.
- A container's `.accessibilityLabel` without an `.accessibilityElement` is a defect, not a label: it
  replaces every leaf text's content with the label and emits one element per leaf (measured live and in
  a minimal repro, 12-18). Fold with `children: .ignore` when the container is one statement (a metric
  tile), keep children with `children: .contain` when they stay readable (a page, a message bubble),
  hide decorative symbols. Verify claims with the live AX tree, not the modifier list — a label can
  silence a whole screen while every modifier looks right.
- Colored pictographs are not icons: `Image(systemName:)` for icons, `↓ ★ ·` as punctuation, emoji only where emoji *is* the data. Gate: Class-K.
Measured thinness, floored as ceilings (a `>=` floor cannot see a defect grow): `keyboardShortcut`
in 6 files, `textSelection` in 6, `accessibilityLabel` in 17, across every `Sources/` file.
(12-05: WelcomeView took the first two to 6 — its HIG duties are a primary action per phase,
selectable proof/failure text, and labelled spinners; the accessibility ceiling held at 17.)
<!-- claim:ui_keyboard_shortcut_files<=6 :: git grep -l keyboardShortcut -- Sources | wc -l -->
<!-- claim:ui_text_selection_files<=6 :: git grep -l textSelection -- Sources | wc -l -->
<!-- claim:ui_accessibility_files<=17 :: git grep -l accessibilityLabel -- Sources | wc -l -->
Gate for the keyboard contract: `UIFocusDisciplineTests` pins the single focus site, the one key monitor,
the ⌘ map (⌘↵, ⇧⌘V, Esc, ⌘, and ⌘1–⌘8 derived from `AppTab`'s sidebar groups) — a self-flooring scan.

## iOS parity — compile gates settled, runtime not
- Checked against the iPhoneOS SDK rather than from memory: `HSplitView` is `@available(iOS,
  unavailable)`; `navigationSubtitle` needs iOS 26 while the target is `.iOS(.v17)`; `UIPasteboard`
  exposes `data(forPasteboardType:)` (`UIPasteboard.h`), not AppKit's `data(forType:)`. Sites:
  `UI/Views/ProjectsView.swift`, `UI/ViewModels/ChatState+ComposerIngest.swift`.
- Ruled out as false positives: `keyboardShortcut` and `.help` (iOS 14+), `UTType`,
  `AVCaptureDevice.requestAccess`.
- The macOS-only *tools* (move/click/drag/scroll/type/key, `inspect_ui` via AX,
  `open`/`activate`/`list_apps`) are correct platform semantics, not parity debt.
- iOS **runtime** is unverified on this host: `xcodebuild` cannot run in the agent sandbox, so CI's
  `build-ios` job is the compile authority and nobody should claim iOS behaviour. MCP/Security
  undecided; `ChatView`/`MultimodalControls` need live checks.

## Capability strings
Anything the GUI asserts about capability reads `/v1/capabilities` or the model manifest — the same
source the engine used — never a literal typed into a view.


## GUI end-to-end — measured scope

`verify-gui-window.sh` asserts what a user would see: a layer-0 window of believable size, and with
`SHOT=1` a frame with content (distinct-colour floor ≥64). Pixels are claimed only where they were
captured: fatal by default (what CI runs); local release passes `GUI_REQUIRE_PIXELS=0` and says the
evidence was skipped. `scripts/e2e-gui-app.sh` adds
the model-dependent half (version == tag, the :8080 listener *is* the bundle binary, one real completion
`'OCOREAI_GUI_E2E_OK'` on the pinned first-run checkpoint, graceful SIGTERM). None of it licenses
"the GUI works": the bridge is opt-in (App Store builds serve nothing) and CI skips the completion leg.
Accessibility-driven control was unverified until 12-15, when it was driven by hand on the installed
bundle — sidebar rows, the model menu and its rows, the composer and the reply — with nothing gated
from it, so "a driver exists here" is not "a gate exists"; shape and caveats: `docs/agent/open-items.md`
§ "GUI e2e proves the window, not the driving".
Their seam is `ChatState.chat` (`ViewModels/ChatViewModel.swift`); `ChatView.sendMessage` delegates to it.
`ChatStateSendPathTests` executes it (live: `OCOREAI_GUI_LIVE=1`).

## Verification in this subtree
- `make test FILTER='UIFocusDisciplineTests'` — ⌘ coverage and tab numbering follow the sidebar. A
  filtered route drops the XCTest half and must say so (`docs/agent/build-gate-reality.md`).
- `make test FILTER='ChatStateSendPathTests'` — the send path is executed at its real seam, and
  `PresentationEchoGuardTests` pins that our own read-echo chrome is stripped, not forwarded.
- `GUI_REQUIRE_PIXELS=1 scripts/e2e-gui-app.sh` — the only honest claim about pixels here, and it
  is opt-in for the model-dependent leg (the copy above must never be read as "the GUI works").
