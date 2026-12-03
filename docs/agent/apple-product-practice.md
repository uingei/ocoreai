# Apple product practice. What "真正成熟" means, read at the corpus objects (12-03)

The owner's ruling chain (12-03) convicted eight turns of reading comparators as verdict sources and never
as products. This file is the corrected reading: the practice of a mature native Apple product, each line
cited at a file on this machine (`~/references`, read-only), then the delta this tree owes. It is the wedge
rounds' knowledge base; `comparator-repos.md` keeps the per-tree registry, this file keeps the method.

## The seven practices, each with the file that teaches it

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

## The delta this tree owes (each line names its practice number and its existing seam)

| # | Delta | Seam that already exists |
|---|---|---|
| P1 | Release transaction: bump-commit + mandatory `docs/release-notes/vX.Y.Z.md` + evidence gate + reviewer environment (resolves the 12-03 credential-split ruling with the read shape above) | `package.yml` build half, `version.sh` |
| P2 | Signed in-app updates (Sparkle exact-pin or App Store auto-update); `UpdateCheck` demotes to migration fallback | `Core/UpdateCheck.swift` |
| P3 | One Swift demotion ledger with MTPLX's cost contract and "add, never rename" keys; readers `/v1/stats`, the per-turn `metrics` receipt, a doctor face — assembling today's fragments (`capacityDisposition`, `max_model_len_basis`, `not_observed`, `EngineEvents.passthroughReason`) into one named mechanism | `EngineEvents`, `/v1/stats` (probe 37), `metrics` (11-30) |
| P4 | One-click redacted diagnostics export + `ocoreai doctor` | os.Logger sites (2 since 12-03), `/v1/stats` |
| P5 | `docs/internals.md`: per-subsystem engine doc (weight load, KV/prefix, lanes, ANE/CoreAI window, failure traces) — the content exists scattered in area guides | `Sources/ocoreai/Engine/AGENTS.md` et al. |
| P6 | First screen rebuilt to splash grammar: dmg + brew, `ocoreai serve` → `Ready`, `ocoreai codex` verb, model×draft×measured table (gallery already renders cells) | `scripts/install.sh`, gallery sync, probe 64 |
| P7 | entitlements content read and pinned with per-key reasons; crash-handler reality check; About panel | `ocoreai.entitlements`, `PrivacyInfo.xcprivacy` (two copies — one home) |
| P8 | Harness integration as a product verb: GUI/dashboard button that WRITES the codex/opencode provider config for the user, and `ocoreai launch codex` handing the harness our resident-model catalog (practices 6-7) | probe 64 face (codex live), `endpoints[]`, `GET /v1/models` |
| P9 | Welcome first-run: three guided steps to one real task (model dir → start → download → answer) | `loadProgress`, `DownloadProgressStore`, LFM3 default |
| P10 | Knob code: every user-facing toggle graduates to a settings-UI entry; the `OCOREAI_*` behavior family audited against that rule (no silent env-only switches) | `SettingsStore`, Config struct, `.env.example` |
| P11 | Release channels (`X.Y.Z.dev1/rc1` tags) + a named `patches/` home for pinned-upstream local fixes | `version.sh`, coreai fork headers, pin policy |

Notarisation remains the owner's certificate act (passport, practice 1-2 shared precondition).
