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
    @State private var reasoningOptions: ReasoningEffortOptions?
    @State private var optionsModelID = ""
    @State private var selectionModelID = ""
    @State private var isResolving = true
    @State private var resolution = 0

    private var defaultLabel: String {
        if let defaultValue = reasoningOptions?.defaultValue {
            return String(
                format: StringKey.modelParamModelDefaultWithValue.l, defaultValue)
        }
        return StringKey.modelParamModelDefault.l
    }

    private var currentLabel: String {
        selection ?? defaultLabel
    }

    var body: some View {
        Group {
            if modelId.isEmpty || isResolving {
                EmptyView()
            } else if optionsModelID == modelId, let reasoningOptions,
                !reasoningOptions.values.isEmpty
            {
                Menu {
                    Button {
                        selection = nil
                    } label: {
                        HStack {
                            Text(defaultLabel)
                            Spacer()
                            if selection == nil {
                                Image(systemName: "checkmark")
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    ForEach(reasoningOptions.values, id: \.self) { opt in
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
                        .frame(maxWidth: 180, alignment: .leading)
                }
                .fixedSize()
                .accessibilityLabel(StringKey.reasoningEffortLabel.l)
                .accessibilityValue(currentLabel)
            } else {
                EmptyView()
            }
        }
        .task(id: modelId) {
            resolution += 1
            let request = resolution
            isResolving = true
            reasoningOptions = nil
            optionsModelID = ""
            selectionModelID = modelId
            guard !modelId.isEmpty else {
                isResolving = false
                return
            }
            selection = SettingsStore.shared.loadSamplingConfig(for: modelId).reasoningEffort
            let loaded = await ModelManager.shared.reasoningEffortOptions(for: modelId)
            guard !Task.isCancelled, request == resolution else { return }
            reasoningOptions = loaded
            optionsModelID = modelId
            isResolving = false
        }
        .onChange(of: selection) { _, newValue in
            guard !isResolving, selectionModelID == modelId else { return }
            Task {
                var cfg = SettingsStore.shared.loadSamplingConfig(for: modelId)
                guard cfg.reasoningEffort != newValue else { return }
                cfg.reasoningEffort = newValue
                await SettingsStore.shared.saveSamplingConfig(cfg, for: modelId)
            }
        }
    }
}
