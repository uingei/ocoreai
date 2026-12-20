# Upstream report draft — region checker rejects `Task` capture list (mlx-swift-lm)

Filing is token-gated (this host's PAT cannot write off-own-repo). Owner pastes the body below
into `ml-explore/mlx-swift-lm` as a new issue. Duplicate check re-verified 12-20: repo search
`region isolation` in issues returns 0. apple/swift has 7+ open reports of this checker family
(e.g. #88569).

---

**Title:** Region-based isolation checker rejects the `Task` capture list in `streamMap` — Xcode 26.6 error, green on Xcode 27.2

**Body:**

On the macOS-26 GitHub runner (macOS 26.7.3 / 25G342, image 20261207.0551.1, Xcode 26.6 17F113),
compiling `MLXLMCommon` at `dd9d655bc52963a955f2adc593c1b91c9554906c` fails with:

```
Libraries/MLXLMCommon/ChatSession.swift:1483:20: error: pattern that the region-based isolation
checker does not understand how to check. Please file a bug
```

The compile line for the target adds no concurrency flags beyond `-swift-version 6` — the checker
runs by default in Swift 6 mode.

The pattern is `Task`'s capture list in `streamMap` (`ChatSession.swift:1482-1488`), including the
renamed capture `generateParameters = parameters`:

```swift
let task = Task {
    [
        model,
        instructions, processing, tools, toolDispatch,
        additionalContext, cache, loadedDraftModel, generateParameters = parameters,
        components, speculativeDecoding, steeringRequests
    ] in
    defer {
        steering.finish()
        steeringRequests.remove(steering)
    }
    ...
```

What we have ruled out, with evidence:

- **Not the line alone.** `191bdfa76336a5103bc5e8d8687f03ba57cc4532` contains the same line and
  built green in our CI on the same runner day. The trigger appeared with the `191bdfa76..dd9d655bc`
  window's changes to the same file (#801 cache moves, #928 checkpoints, #856 pipeline parallelism).
- **Not our build settings.** The same window builds green in this package's own CI, and our build
  injects nothing into this target beyond `-swift-version 6`.
- **Toolchain-version-specific.** The identical revision compiles green on Xcode 27.2 (27B52) on our
  downstream host — a release build of this exact pin shipped locally 12-20. Every runner image of
  `macos-26` we can select carries only Xcode 26.4.1–26.6, so we cannot dodge it by version selection.
- **Not dodgeable by pin choice.** `ChatSession.swift` is byte-identical between `3e0795833ee882be42b8291e979a27e868f7ab9a`
  and `dd9d655bc`, and the failure reproduces in the Debug batch-mode leg, so every revision from
  `3e07958` onward carries the trigger as compiled today.

Impact: we are pinned to `191bdfa76` and blocked from the `191bdfa76..dd9d655bc` window, which
includes the Qwen4 MoE (Qwen4-35B-A3B) support we need downstream.

Asks, either of:

1. A shape workaround for the capture list (e.g. hoisting the renamed capture into a local) once
   the checker family lands, since the apple/swift fix will not reach the pinned runner toolchain
   for months; or
2. Confirmation of which apple/swift report this duplicates so downstream can track one number.

Happy to re-run our CI legs against any candidate shape change.
