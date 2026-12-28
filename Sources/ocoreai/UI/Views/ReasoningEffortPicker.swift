// Copyright © 2026 uingei@163.com.
// Licensed under MIT.

/// ReasoningEffortPicker. Chat-composer reasoning-effort selector.
///
/// Per-model config (`ModelSamplingConfig.reasoningEffort`), loaded and saved via
/// `SettingsStore` (save also pushes `pool.updateSamplingConfig`). Extracted as a
/// dedicated View so the ChatView `.toolbar` expression stays within the compiler's
/// type-check budget — the codebase had ConditionalTypeDescriptor overflow before
/// extracting nested views.

import SwiftUI

struct ReasoningEffortPicker: View {
    let modelId: String
    @State private var selection: String? = nil

    /// codex `ReasoningEffort` word table; the model is the source of truth for
    /// which subset it accepts. nil = model default.
    private static let options = ["low", "medium", "high", "xhigh", "max", "ultra"]

    var body: some View {
        if modelId.isEmpty {
            EmptyView()
        } else {
            Picker(StringKey.reasoningEffortLabel.l, selection: $selection) {
                Text(StringKey.modelParamDefaults.l).tag(String?.none)
                ForEach(Self.options, id: \.self) { opt in
                    Text(opt).tag(String?.some(opt))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .task(id: modelId) {
                selection = SettingsStore.shared.loadSamplingConfig(for: modelId).reasoningEffort
            }
            .onChange(of: selection) { _, newValue in
                Task {
                    var cfg = SettingsStore.shared.loadSamplingConfig(for: modelId)
                    guard cfg.reasoningEffort != newValue else { return }
                    cfg.reasoningEffort = newValue
                    await SettingsStore.shared.saveSamplingConfig(cfg, for: modelId)
                }
            }
            .accessibilityLabel(StringKey.reasoningEffortLabel.l)
        }
    }
}
