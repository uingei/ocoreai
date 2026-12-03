# Apple product practice. What "真正成熟" means, read at the corpus objects (12-03)

The owner's ruling chain (12-03) convicted eight turns of reading comparators as verdict sources and never
as products. This file is the corrected reading: the practice of a mature native Apple product, each line
cited at a file on this machine (`~/references`, read-only), then the delta this tree owes. It is the wedge
rounds' knowledge base; `comparator-repos.md` keeps the per-tree registry, this file keeps the method.

## What ocoreai IS (owner correction 12-03: "感觉你没搞清楚 ocoreai 是啥产品")

Root § Identity said it all along: **an agent** made for open models, natively local on Apple silicon —
it sees, hears, speaks and codes, in one binary; deepest slice the coding/computer agent
(Execute → Verify → Recover); perception and multimodal are product surfaces, not demos; the two engines
are a property of the agent ("自带"), not a product of their own. So: **product = the agent app**; its faces
in order — GUI (primary: Welcome, chat/task, sessions, approvals, Models browser with the measured badges),
ACP (editors drive OUR agent), wire (other harnesses borrow our engine — a channel, not the product), CLI
verbs. The 12-03 study rounds drifted the wedge toward the serving-engine genre (`serve` → `Ready` →
harness-config), which is splash/omlx/mlx-serve/ollama's genre — a shelf where entering means chasing their
tag counts. The corpus teaches the WHOLE by division (second pass 12-04, read at the objects — which convicted my
first-draft shelf claim "goose = no engine"): codex/claude-code = agent with no local engine;
omlx/splash/mlx-serve = engine with no agent; **goose is the nearest neighbor and the serious one** — agent
product + desktop + CLI + ACP backend, plus in-process local models (`crates/goose/providers/avian.rs`,
`local_inference.rs` — GGUF via llama.cpp, "without Ollama or a separate inference server"), compaction as
its own crate, and `oi-kit`, the kit seam others build agents from. What goose does NOT ship: native Apple
shape (Tauri/Rust cross-platform), per-checkpoint MEASURED verdicts, ANE/CoreAI, eyes/ears feature families,
the regime (notary/entitlements/diagnostics per practice 2-5). So the empty shelf is narrower and truer:
**the assembled whole IN native Apple form WITH measured honesty** — that exact intersection is the product.
Each borrowed practice below therefore reads as: serves the agent app first, the channel second. Execution order flips accordingly: **P9
(Welcome → first real task in the GUI) is the first slice**, P8/P3 next, and P6's splash grammar moves to
the README's wire-channel section, no longer the first screen.

## The eight practices, each with the file that teaches it

1. **The release is a transaction with evidence, not an event.** `Rapid-MLX/RELEASE.md`: the only manual act
   is merging one commit `chore: bump version to X.Y.Z` carrying a **non-empty** user-readable
   `docs/release-notes/vX.Y.Z.md` (a `check_release_notes.py` gate refuses the bump without it); a preflight
   run's URL is pasted into the PR and verified against the live head by `version-check.yml`; publishing waits
   at a protected environment where a reviewer approves the exact SHA. And its own prose stays honest:
   operator steps "must not be described as already fully automated". This is also the shipped answer to our
   ruled-but-unbuilt release-credential split.
2. **The updater is a library with named duties.** `apps/rapid-mac/Package.swift`: Sparkle pinned exact,
   owning background checks/downloads, install-on-quit, authorization when `/Applications` is unwritable, and
   atomic replacement — with an in-tree fallback kept only as migration for key-less builds. Notify-only
   (`Core/UpdateCheck.swift`) is not a genre state, it is a half.
3. **Honesty machinery has a cost contract and a stability law.** `MTPLX/mtplx/demotions.py`: one
   process-wide demotion ledger ("Nothing goes slow in silence"); each `KIND` carries its plain-English
   meaning; the keys are a public surface — "add, never rename"; the header prices the hot path (dictionary
   increment, no device read, no sync, no formatting, no lock, with the thread justification). Three readers:
   `/health`, the per-request record, `doctor --explain` — "a slow request can be explained from the product,
   without a debug switch and without reading source."
4. **Support and incident paths are product surfaces.** `apps/rapid-mac/Sources/Rapid/DiagnosticsBundle.swift`:
   one-click "Export diagnostics…" for non-technical users; the report redacts home/username, passes logs
   through a scrubber so tokens cannot ride, and the machine section carries only facts telemetry already
   reports. `splash/docs/internals.md` (4 091 lines) documents every engine subsystem per section — weight
   loading, kernels, sparse attention, Neural Engine prefill, residency/KV, admission/eviction, disk tier, and
   § "Failures and crash traces"; `splash/SECURITY.md` states the threat model in plain words including that
   crash traces can hold private conversation data.
5. **The installer and the app are engineered modules, not one-liners.** `splash/install/` is a package
   (assembly, cached, clients, families, gguf, hub, launcher, local, models, paths) behind the `curl` line;
   `splash/app/` is a Swift package with its own Tests. `rapid-mac` carries the boring maturity list: per-target
   entitlements with each key's reason in prose (JIT/library-validation flagged informationally for notary,
   microphone on the helper only), a signal-safe pure-C crash handler (Swift static reads compile to
   `_swift_beginAccess`, which is async-signal-unsafe), `SingleInstanceGuard`, `LegacyPreferenceCleanup`,
   `AboutPanel`, menu-bar residency.
6. **The first screen is the product.** `splash/README.md`: one value line, dmg-drag install, `brew install`,
   first run prints `Ready`, and each harness arrives as a verb of the product (`splash codex`,
   `splash opencode`, `splash hermes`); the supported-model × draft table is printed in the README. Docs:
   9 296 lines across api/models/server/internals/validate — the docs ARE a surface, with the model table as
   its promise layer.

7. **The agent product: serving shaped for harnesses, integration without config editing**
   (`omlx/` — read at the object 12-03, after its wire behavior had already moved our 11-30 `metrics` ruling
   without its product ever being read). The thesis is agent-readiness as engineering: tiered KV (hot RAM +
   cold SSD) survives mid-conversation context change "making local LLMs practical for real coding work with
   tools like Claude Code"; § "Claude Code Optimization" reports the model's REAL context window so the
   harness auto-compacts, plus SSE keep-alive through long prefill. Delivery: a Welcome screen with three
   steps (model dir → server start → first download); one-click harness setup for eight harnesses from the
   admin dashboard, "no manual config editing required"; `omlx launch codex` starts the harness server-side
   and hands it a catalog of every resident model so `/model` and the app picker stay live; a menu-bar app +
   a `~/.omlx/bin/omlx` shim (terminal AND Apple Shortcuts) all consume ONE admin API — one authority, many
   skins. Its agent rules (`AGENTS.md`) carry a knob code that indicts our flag piles: no fix by disabling a
   feature or adding a switch, no constant tuning without a confirmed cause, **no behavior env var — a
   toggle a user needs becomes a setting with a settings-UI entry**; per-model settings are three dataclasses
   (`Server/Model/SchedulerSettings`) mirrored in UI. Upstream fixes ride a named `omlx/patches/` module per
   patch against the pinned mlx — our coreai-header stamps and pin policy want that home. Release channels
   are tags too (`v0.8.5.dev1 → rc1 → v0.8.5`, 153 tags, active daily); 5 README locales; the brew tap
   formula lives in-tree. (Owner standing ruling unchanged: oMLX is not a concurrency baseline — what is
   borrowed here is product practice, not load numbers.)

8. **The agent-product surfaces** (second pass 12-04, objects read this round).
   - **Onboarding is an acceptance test.** `TensorFold/README.md`: one invocation
     (`brew install … && tensorfold start --check`) installs, picks a catalog model THAT FITS THE MACHINE,
     downloads the pinned checkpoint *after confirmation*, serves, sends one test prompt, prints one reply and
     stops — the first run ends with proof, not instructions.
   - **The voice is a versioned artifact.** `hermes-agent/SOUL.md`: one paragraph of behavioral identity
     ("match the length of your reply to the weight of the ask… finished work gets a short report of what
     changed, what's verified, what's left… Agree because it's right, not because the user said it").
   - **Eyes and ears are feature families, not toggles.** `apps/rapid-mac/Sources/Rapid/Dictation/`: hotkey,
     HUD, recorder, injector (types into other apps), enable-policy, history, snapshot — seven named parts;
     `ComputerUse/`: a per-target `BrowserAutomationAuthorizer` plus its own server/manager/viewmodel split.
   - **Release prose is user-observable behavior, platform-tagged, honest about giving up.**
     `claude-code/CHANGELOG.md` (25 274 lines): every line names a surface a user can feel ("Added a line
     that says when automatic compaction gives up"; "Windows: Fixed…"), links the issue, and never ships an
     internal refactor as an entry.
   - **The kit seam is a product decision.** `goose`: `oi-kit` = state machine + operations (tool execution,
     approvals, compaction) + providers + context management as the reusable core; the app is its first
     customer. Our implicit kit (`EnginePool` + `ToolRegistry` + `SessionManager` + steer/approval seams)
     deserves the same named boundary — it is also the channel where our agent becomes others' infrastructure.

## The delta this tree owes (each line names its practice number and its existing seam)

| # | Delta | Seam that already exists |
|---|---|---|
| P1 | Release transaction: bump-commit + mandatory `docs/release-notes/vX.Y.Z.md` + evidence gate + reviewer environment (resolves the 12-03 credential-split ruling with the read shape above) | `package.yml` build half, `version.sh` |
| P2 | Signed in-app updates (Sparkle exact-pin or App Store auto-update); `UpdateCheck` demotes to migration fallback | `Core/UpdateCheck.swift` |
| P3 | One Swift demotion ledger with MTPLX's cost contract and "add, never rename" keys; readers `/v1/stats`, the per-turn `metrics` receipt, a doctor face — assembling today's fragments (`capacityDisposition`, `max_model_len_basis`, `not_observed`, `EngineEvents.passthroughReason`) into one named mechanism | `EngineEvents`, `/v1/stats` (probe 37), `metrics` (11-30) |
| P4 | One-click redacted diagnostics export + `ocoreai doctor` | os.Logger sites (2 since 12-03), `/v1/stats` |
| P5 | `docs/internals.md`: per-subsystem engine doc (weight load, KV/prefix, lanes, ANE/CoreAI window, failure traces) — the content exists scattered in area guides | `Sources/ocoreai/Engine/AGENTS.md` et al. |
| P6 | SECONDARY (product correction 12-03): the README's wire-channel section in splash grammar — dmg + brew, `ocoreai serve` → `Ready`, model×draft×measured table (gallery renders cells); the primary first screen is P9's app, not the serve story | `scripts/install.sh`, gallery sync, probe 64 |
| P7 | entitlements content read and pinned with per-key reasons; crash-handler reality check; About panel | `ocoreai.entitlements`, `PrivacyInfo.xcprivacy` (two copies — one home) |
| P8 | Harness integration as a product verb: GUI/dashboard button that WRITES the codex/opencode provider config for the user, and `ocoreai launch codex` handing the harness our resident-model catalog (practices 6-7) | probe 64 face (codex live), `endpoints[]`, `GET /v1/models` |
| P9 | **FIRST SLICE (owner ruling 12-03)**: the app's Welcome first-run — three guided steps to one real task in the GUI (model dir → start → download with progress → first chat/coding answer), then the session persists visibly | `loadProgress`, `DownloadProgressStore`, `ChatState`, `SessionManager`, LFM3 default |
| P10 | Knob code: every user-facing toggle graduates to a settings-UI entry; the `OCOREAI_*` behavior family audited against that rule (no silent env-only switches) | `SettingsStore`, Config struct, `.env.example` |
| P11 | Release channels (`X.Y.Z.dev1/rc1` tags) + a named `patches/` home for pinned-upstream local fixes | `version.sh`, coreai fork headers, pin policy |
| P12 | Welcome's last step is a `--check`-style acceptance test: machine-fit model, download after confirmation, ONE verified real answer before the app calls itself ready (practice 8) | P9 slice, `EnginePool` fit data, `ModelWaitFace` |
| P13 | The agent's voice as a versioned artifact (SOUL-shaped file feeding `SystemPromptBuilder`), with its own adjudication row, not prompt code scatter | `SystemPromptBuilder.swift` |
| P14 | Dictation and computer-use promoted to feature families: hotkey + HUD + injector + enable-policy; per-target authorizer for browser/screen actions | `MultimodalState` toggles, `captureGate`, `securityPrecheck` |
| P15 | Release-notes entry law: user-observable, platform-tagged, issue-linked, honest about give-ups — the shape P1's mandatory file must follow | `docs/release-notes/` (P1) |
| P16 | Name the kit seam (state machine / operations / approvals / compaction / providers) as an explicit boundary before anyone external builds on the agent | `EnginePool`, `ToolEntry`, `SessionManager` |

Notarisation remains the owner's certificate act (passport, practice 1-2 shared precondition).
