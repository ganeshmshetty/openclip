// AIProviderModelLoader.swift
// OpenClip
//
// Shared generation-counter-guarded model loader and error state for AI configuration forms.

import Combine
import Core
import Foundation

@MainActor
final class AIProviderModelLoader: ObservableObject {
    @Published private(set) var cloudModels: [String] = []
    @Published private(set) var isFetchingCloud = false
    @Published private(set) var cloudError: String?

    @Published private(set) var localModels: [String]?
    @Published private(set) var isFetchingLocal = false
    @Published private(set) var localError: String?
    @Published private(set) var localEndpoint: String?

    @Published private(set) var cliModels: [String] = []
    @Published private(set) var configuredCLIModel: String?
    @Published private(set) var isFetchingCLI = false

    private var cloudGeneration = 0
    private var localGeneration = 0
    private var cliGeneration = 0

    func resetCloud() {
        cloudGeneration += 1
        isFetchingCloud = false
        cloudModels = []
        cloudError = nil
    }

    func resetLocalIfEndpointChanged(_ endpoint: String) {
        guard localEndpoint != endpoint else { return }
        localGeneration += 1
        localEndpoint = nil
        localModels = nil
        localError = nil
        isFetchingLocal = false
    }

    func resetCLI() {
        cliGeneration += 1
        isFetchingCLI = false
        cliModels = []
        configuredCLIModel = nil
    }

    func fetchCloudModels(
        apiKey: String,
        provider: CloudServiceProvider,
        customBaseURL: String,
        isStillCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        cloudGeneration += 1
        let generation = cloudGeneration
        isFetchingCloud = true
        cloudError = nil
        do {
            let models = try await CloudAPIProvider.fetchAvailableModels(
                apiKey: apiKey,
                provider: provider,
                customBaseURL: customBaseURL
            )
            guard generation == cloudGeneration, !Task.isCancelled, isStillCurrent() else { return }
            cloudModels = models
            isFetchingCloud = false
            CloudModelCatalog.save(models, for: provider)
        } catch is CancellationError {
            if generation == cloudGeneration {
                isFetchingCloud = false
            }
        } catch {
            guard generation == cloudGeneration, !Task.isCancelled, isStillCurrent() else { return }
            cloudError = Self.errorMessage(from: error)
            cloudModels = []
            isFetchingCloud = false
        }
    }

    func fetchLocalModels(
        baseURL: String,
        isStillCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        localGeneration += 1
        let generation = localGeneration
        if localEndpoint != baseURL {
            localModels = nil
        }
        localEndpoint = baseURL
        isFetchingLocal = true
        localError = nil
        do {
            let models = try await LocalLLMProvider.fetchAvailableModels(baseURL: baseURL)
            guard generation == localGeneration, !Task.isCancelled else { return }
            isFetchingLocal = false
            guard isStillCurrent() else { return }
            localModels = models
        } catch is CancellationError {
            if generation == localGeneration {
                isFetchingLocal = false
            }
        } catch {
            guard generation == localGeneration, !Task.isCancelled else { return }
            isFetchingLocal = false
            guard isStillCurrent() else { return }
            localError = Self.errorMessage(from: error)
            localModels = nil
        }
    }

    func fetchCLIModels(
        for preset: CLIPreset,
        includeConfiguredModel: Bool = true,
        isStillCurrent: @escaping @MainActor () -> Bool = { true }
    ) async {
        cliGeneration += 1
        let generation = cliGeneration
        if includeConfiguredModel {
            configuredCLIModel = nil
        }
        isFetchingCLI = true
        if includeConfiguredModel {
            async let configuredTask = Task.detached(priority: .utility) {
                CLIProvider.inspectConfiguredModel(for: preset)
            }.value
            let models = await CLIProvider.fetchAvailableModels(for: preset)
            let configured = await configuredTask
            guard generation == cliGeneration, !Task.isCancelled, isStillCurrent() else { return }
            configuredCLIModel = configured
            cliModels = models
            isFetchingCLI = false
        } else {
            let models = await CLIProvider.fetchAvailableModels(for: preset)
            guard generation == cliGeneration, !Task.isCancelled, isStillCurrent() else { return }
            cliModels = models
            isFetchingCLI = false
        }
    }

    func fetchModels(for type: AIProviderType, aiManager: AIServiceManager) async {
        switch type {
        case .local:
            let endpoint = aiManager.localURL
            await fetchLocalModels(baseURL: endpoint) { aiManager.localURL == endpoint }
        case .cli:
            let preset = aiManager.cliPreset
            await fetchCLIModels(for: preset, includeConfiguredModel: false) { aiManager.cliPreset == preset }
        case .cloud:
            let key = aiManager.cloudAPIKey
            let provider = aiManager.cloudServiceProvider
            let customURL = aiManager.cloudCustomURL
            guard !key.isEmpty || provider == .openrouter else {
                resetCloud()
                return
            }
            await fetchCloudModels(apiKey: key, provider: provider, customBaseURL: customURL) {
                aiManager.cloudServiceProvider == provider
                    && aiManager.cloudCustomURL == customURL
                    && aiManager.cloudAPIKey == key
            }
        case .apple:
            break
        }
    }

    private static func errorMessage(from error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
