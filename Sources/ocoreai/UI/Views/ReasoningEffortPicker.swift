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

    private var currentLabel: String {
        selection ?? StringKey.modelParamDefaults.l
    }

    var body: some View {
        if modelId.isEmpty {
            EmptyView()
        } else {
            Menu {
                Button {
                    selection = nil
                } label: {
                    HStack {
                        Text(StringKey.modelParamDefaults.l)
                        Spacer()
                        if selection == nil {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                }
                ForEach(Self.options, id: \.self) { opt in
                    Button {
                        selection = opt
                    } label: {
                        HStack {
                            Text(opt)
                            Spacer()
                            if selection == opt {
                                Image(systemName: "checkmark")
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            } label: {
                Label(currentLabel, systemImage: "slider.horizontal.3")
                    .font(.ocoreaiText(11))
                    .lineLimit(1)
                    .frame(maxWidth: 120, alignment: .leading)
            }
            .fixedSize()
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
            .accessibilityValue(currentLabel)
        }
    }
}
