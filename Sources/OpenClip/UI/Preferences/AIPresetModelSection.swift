// AIPresetModelSection.swift
// OpenClip
//
// Lets one AI action run on its own provider and model instead of the global choice.
import SwiftUI
import Core

struct AIPresetModelSection: View {
    @Binding var provider: String?
    @Binding var model: String?
    @ObservedObject private var aiManager = AIServiceManager.shared
    @StateObject private var modelLoader = AIProviderModelLoader()

    @State private var isCustom = false

    private static let customTag = "__custom__"

    private var effectiveType: AIProviderType {
        AIServiceManager.resolvedProviderType(override: provider, fallback: aiManager.activeProviderType)
    }

    var body: some View {
        SettingsCard("Model") {
            VStack(spacing: 0) {
                SettingsRow(title: "Provider", info: "Run this action on a different provider than the one chosen in AI settings. Keys and endpoints still come from AI settings.") {
                    Picker("Provider", selection: Binding(
                        get: { provider ?? "" },
                        set: { provider = $0.isEmpty ? nil : $0; model = nil; isCustom = false }
                    )) {
                        Text("Default").tag("")
                        ForEach(AIProviderType.supportedCases) { type in
                            Text(type.shortTitle).tag(type.rawValue)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                if effectiveType != .apple {
                    SettingsDivider(insetLeading: SettingsDesignTokens.sectionCardPaddingH)

                    SettingsRow(title: "Model") {
                        SearchableModelPicker(
                            title: "Model",
                            selection: modelSelection,
                            models: choices,
                            customTag: Self.customTag,
                            defaultTag: "",
                            displayName: { $0 }
                        )
                    }

                    if isCustom {
                        TextField("Model identifier", text: Binding(
                            get: { model ?? "" },
                            set: { model = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
                        .padding(.bottom, SettingsDesignTokens.sectionCardPaddingV)
                    }

                    if isCloudModelUnlisted {
                        Text("This model is not in the provider's current list. It may have been retired.")
                            .font(.caption)
                            .foregroundColor(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
                            .padding(.bottom, SettingsDesignTokens.sectionCardPaddingV)
                    }

                    if let modelFetchError {
                        Text("Query failed: \(modelFetchError)")
                            .font(.caption)
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
                            .padding(.bottom, SettingsDesignTokens.sectionCardPaddingV)
                    }
                }
            }
        }
        .task(id: modelFetchKey) {
            await modelLoader.fetchModels(for: effectiveType, aiManager: aiManager)
        }
        .onAppear { isCustom = model.map { !$0.isEmpty && !choices.contains($0) } ?? false }
    }

    private var modelFetchKey: String {
        switch effectiveType {
        case .local: return "local:\(aiManager.localURL)"
        case .cli: return "cli:\(aiManager.cliPreset.rawValue)"
        case .cloud: return "cloud:\(aiManager.cloudServiceProvider.rawValue):\(aiManager.cloudCustomURL):\(aiManager.cloudAPIKey.hashValue)"
        case .apple: return "apple"
        }
    }

    private var modelFetchError: String? {
        switch effectiveType {
        case .local: return modelLoader.localEndpoint == aiManager.localURL ? modelLoader.localError : nil
        case .cloud: return modelLoader.cloudError
        case .cli, .apple: return nil
        }
    }

    private var isCloudModelUnlisted: Bool {
        guard effectiveType == .cloud else { return false }
        return CloudModelCatalog.isUnlisted(
            model,
            live: modelLoader.cloudModels,
            cached: CloudModelCatalog.cached(for: aiManager.cloudServiceProvider)
        )
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { isCustom ? Self.customTag : (model ?? "") },
            set: { picked in
                if picked == Self.customTag {
                    isCustom = true
                } else {
                    isCustom = false
                    model = picked.isEmpty ? nil : picked
                }
            }
        )
    }

    private var choices: [String] {
        var list: [String]
        switch effectiveType {
        case .local:
            let discovered = modelLoader.localEndpoint == aiManager.localURL ? (modelLoader.localModels ?? []) : []
            list = discovered.isEmpty ? aiManager.localPreset.defaultModels : discovered
        case .cli:
            list = modelLoader.cliModels.isEmpty ? aiManager.cliPreset.defaultModels : modelLoader.cliModels
        case .cloud:
            list = CloudModelCatalog.choices(
                live: modelLoader.cloudModels,
                cached: CloudModelCatalog.cached(for: aiManager.cloudServiceProvider),
                provider: aiManager.cloudServiceProvider,
                current: nil
            )
        case .apple:
            list = []
        }
        list.removeAll { $0 == "default" || $0 == "custom" }
        if let model, !model.isEmpty, !isCustom, !list.contains(model) { list.insert(model, at: 0) }
        return list
    }
}

private extension AIProviderType {
    var shortTitle: String {
        switch self {
        case .apple: return String(localized: "Apple")
        case .local: return String(localized: "Local")
        case .cli: return String(localized: "CLI")
        case .cloud: return String(localized: "Cloud")
        }
    }
}
