// AIConfigureForm.swift
// OpenClip
//
// Reusable AI engine + provider configuration form, shared by the AI preferences
// tab and the first-launch onboarding flow so both surfaces expose the same settings.
import SwiftUI
import AppKit
import Core

@MainActor
public struct AIConfigureForm: View {
    /// `true` when the caller supplies the surrounding `Form` (AI preferences); `false` renders a self-contained form for onboarding.
    private let embedded: Bool

    @ObservedObject private var aiManager = AIServiceManager.shared

    @State private var fetchedCloudModels: [String] = []
    @State private var isFetchingCloudModels: Bool = false
    @State private var cloudFetchError: String? = nil
    @State private var cloudFetchGeneration: Int = 0
    @State private var draftCloudAPIKey: String
    @State private var cloudAPIKeyCommitTask: Task<Void, Never>?
    @State private var cloudKeyDebounceTask: Task<Void, Never>?
    @State private var cloudURLDebounceTask: Task<Void, Never>?
    @FocusState private var cloudAPIKeyFocused: Bool

    @State private var fetchedLocalModels: [String]?
    @State private var isFetchingLocalModels: Bool = false
    @State private var localFetchError: String? = nil
    @State private var localFetchGeneration: Int = 0
    @State private var localFetchEndpoint: String?

    @State private var fetchedCLIModels: [String] = []
    @State private var isFetchingCLIModels: Bool = false
    @State private var configuredCLIModel: String?

    @State private var cliReadiness: [CLIPreset: CLIReadiness] = [:]
    @State private var checkingCLI: Set<CLIPreset> = []
    @State private var cliReadinessGeneration = 0
    @State private var customReadinessTask: Task<Void, Never>?
    @State private var pendingSetupRefresh = false
    @State private var installingCLI: Set<CLIPreset> = []
    @State private var installError: String?

    public init(embedded: Bool = false) {
        self.embedded = embedded
        _draftCloudAPIKey = State(initialValue: AIServiceManager.shared.cloudAPIKey)
    }

    public var body: some View {
        if embedded {
            sections
        } else {
            Form {
                sections
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private var sections: some View {
        Group {
            Section(header: Text("Provider Settings")) {
                Picker("Select a Provider", selection: Binding(
                    get: { aiManager.activeProviderType.rawValue },
                    set: { newValue in
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            aiManager.activeProviderRaw = newValue
                        }
                    }
                )) {
                    ForEach(availableProviders, id: \.1) { (label, value) in
                        Text(label).tag(value)
                    }
                }

                if AppleIntelligenceAvailability.isSupported && aiManager.activeProviderType == .apple {
                    let status = AppleIntelligenceAvailability.current
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "applelogo")
                                .font(.system(size: 14, weight: .medium))
                            Text("Apple Intelligence")
                                .font(.system(size: 13, weight: .medium))

                            HStack(spacing: 6) {
                                Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundColor(status.isAvailable ? .green : .orange)
                                Text(AppleIntelligenceAvailability.statusLabel(for: status))
                                    .foregroundColor(status.isAvailable ? .secondary : .orange)
                            }
                            .font(.caption)
                        }

                        if !status.isAvailable {
                            Text(AppleIntelligenceAvailability.unavailableExplanation(for: status))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                } else if aiManager.activeProviderType == .local {
                    Picker("Server Type", selection: $aiManager.localPreset) {
                        ForEach(LocalLLMPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .onChange(of: aiManager.localPreset) { _ in
                        fetchLocalModels()
                    }

                    TextField("Server Endpoint", text: $aiManager.localURL, prompt: Text(aiManager.localPreset.defaultBaseURL))
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: aiManager.localURL) { _, endpoint in
                            if localFetchEndpoint != endpoint {
                                localFetchGeneration += 1
                                localFetchEndpoint = nil
                                fetchedLocalModels = nil
                                localFetchError = nil
                                isFetchingLocalModels = false
                            }
                        }

                    HStack(spacing: 8) {
                        Picker("Model", selection: Binding(
                            get: { aiManager.localModel.isEmpty ? "default" : aiManager.localModel },
                            set: { aiManager.localModel = $0 }
                        )) {
                            ForEach(localModelOptions.models, id: \.self) { m in
                                Text(modelDisplayName(m)).tag(m)
                            }
                            Text("Custom…").tag("custom")
                        }

                        Button(action: fetchLocalModels) {
                            if isFetchingLocalModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                        }
                        .buttonStyle(.borderless)
                        .help("Fetch loaded models from local server")
                        .disabled(isFetchingLocalModels)
                    }

                    if aiManager.localModel == "custom" {
                        TextField("Custom Model Name", text: $aiManager.localCustomModel, prompt: Text("e.g. qwen2.5-coder-7b-instruct"))
                            .textFieldStyle(.roundedBorder)
                    }

                    if localModelOptions.isUnlisted {
                        Text("The selected model is not listed by the local server.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    if localFetchEndpoint == aiManager.localURL, let localFetchError {
                        HStack(spacing: 4) {
                            Text("Status:")
                                .foregroundColor(.secondary)

                            Text(localFetchError)
                                .foregroundColor(.red)
                        }
                        .font(.caption)
                        .padding(.vertical, 2)
                    }
                } else if aiManager.activeProviderType == .cli {
                    Picker("CLI Tool", selection: $aiManager.cliPreset) {
                        ForEach(CLIPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .onChange(of: aiManager.cliPreset) { _ in
                        fetchCLIModels()
                    }

                    if aiManager.cliPreset == .custom {
                        TextField("Execution Command", text: $aiManager.cliCustomCommand, prompt: Text("e.g. llm -m claude-3-5-sonnet"))
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: aiManager.cliCustomCommand) { _ in
                                scheduleCustomReadiness()
                            }

                        TextField("Auth Check Command (Optional)", text: $aiManager.cliCustomAuthCommand, prompt: Text("e.g. llm models or test probe command"))
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: aiManager.cliCustomAuthCommand) { _ in
                                scheduleCustomReadiness()
                            }

                        if let note = customCommandValidation {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("Selected text will be piped to stdin with $OPENCLIP_PROMPT and $OPENCLIP_TEXT set.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        selectedCLIStatusRow

                        HStack(spacing: 8) {
                            Text("Model")
                            Spacer(minLength: 12)
                            SearchableModelPicker(
                                title: "Model",
                                selection: $aiManager.cliModel,
                                models: resolvedCLIModels,
                                customTag: "custom",
                                displayName: modelDisplayName
                            )

                            Button(action: fetchCLIModels) {
                                if isFetchingCLIModels {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.borderless)
                            .help("Detect available models from CLI")
                            .disabled(isFetchingCLIModels)
                        }

                        if aiManager.cliModel == "custom" {
                            TextField("Custom Model Identifier", text: $aiManager.cliCustomModel, prompt: Text("Model id or alias"))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                } else if aiManager.activeProviderType == .cloud {
                    Picker("Service Provider", selection: $aiManager.cloudServiceProvider) {
                        ForEach(CloudServiceProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .onChange(of: aiManager.cloudServiceProvider) { _ in
                        cloudURLDebounceTask?.cancel()
                        fetchedCloudModels = []
                        cloudFetchError = nil
                        refreshCloudModelsIfStale()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            TextField("Base Endpoint URL", text: $aiManager.cloudCustomURL)
                                .textFieldStyle(.roundedBorder)
                                .help(aiManager.cloudDefaultURL)

                            if aiManager.cloudServiceProvider != .custom {
                                Button {
                                    aiManager.cloudCustomURL = ""
                                } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                }
                                .buttonStyle(.borderless)
                                .help("Reset to Default")
                                .accessibilityLabel(Text("Reset to Default"))
                                .disabled(aiManager.cloudCustomURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        if aiManager.cloudServiceProvider != .custom {
                            Text("Leave empty to use the provider default.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: CloudEndpointKey(
                        provider: aiManager.cloudServiceProvider,
                        customURL: aiManager.cloudCustomURL
                    )) { oldValue, newValue in
                        // Switching providers changes the computed `cloudCustomURL`; only user edits on the same provider should debounce-refetch.
                        guard oldValue.provider == newValue.provider else { return }
                        cloudURLDebounceTask?.cancel()
                        fetchedCloudModels = []
                        cloudFetchError = nil
                        cloudURLDebounceTask = Task {
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            guard !Task.isCancelled else { return }
                            guard aiManager.activeProviderType == .cloud else { return }
                            fetchCloudModels()
                        }
                    }

                    SecureField("API Key", text: Binding(
                        get: { draftCloudAPIKey },
                        set: { newValue in
                            draftCloudAPIKey = newValue
                            scheduleCloudAPIKeyCommit()
                        }
                    ))
                    .focused($cloudAPIKeyFocused)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        commitCloudAPIKeyNow()
                    }
                    .onChange(of: cloudAPIKeyFocused) { _, focused in
                        if !focused {
                            commitCloudAPIKeyNow()
                        }
                    }
                    .onChange(of: aiManager.cloudAPIKey) { _, newKey in
                        cloudKeyDebounceTask?.cancel()
                        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            cloudFetchGeneration += 1
                            isFetchingCloudModels = false
                            fetchedCloudModels = []
                            cloudFetchError = nil
                            return
                        }
                        cloudKeyDebounceTask = Task {
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            guard !Task.isCancelled else { return }
                            guard aiManager.activeProviderType == .cloud else { return }
                            fetchCloudModels()
                        }
                    }

                    HStack(spacing: 8) {
                        Text("Model")
                        Spacer(minLength: 12)
                        SearchableModelPicker(
                            title: "Model",
                            selection: $aiManager.cloudModel,
                            models: resolvedCloudModels,
                            customTag: "custom",
                            displayName: modelDisplayName
                        )

                        Button(action: fetchCloudModels) {
                            if isFetchingCloudModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                        }
                        .buttonStyle(.borderless)
                        .help("Fetch available models live from API")
                        .disabled(!canFetchCloudModels || isFetchingCloudModels)
                    }

                    if isCloudModelUnlisted {
                        Text("This model is not in the provider's current list. It may have been retired.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    if aiManager.cloudModel == "custom" {
                        TextField("Custom Model Identifier", text: $aiManager.cloudCustomModel, prompt: Text("e.g. gpt-6.1-terra or claude-sonnet-5-5"))
                            .textFieldStyle(.roundedBorder)
                    }

                    if let cloudFetchError {
                        Text("Query failed: \(cloudFetchError)")
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .disabled(!aiManager.isAIEnabled)
        }
        .onAppear {
            draftCloudAPIKey = aiManager.cloudAPIKey
            if aiManager.activeProviderType == .cli {
                refreshCLIReadiness()
                fetchCLIModels()
            } else if aiManager.activeProviderType == .local {
                fetchLocalModels()
            } else if aiManager.activeProviderType == .cloud {
                refreshCloudModelsIfStale()
            }
        }
        .task(id: aiManager.cliPreset) {
            await loadConfiguredCLIModel(for: aiManager.cliPreset)
        }
        .onDisappear {
            commitCloudAPIKeyNow()
            cloudKeyDebounceTask?.cancel()
            cloudURLDebounceTask?.cancel()
            customReadinessTask?.cancel()
        }
        .onChange(of: aiManager.cloudAPIKey) { _, newKey in
            if draftCloudAPIKey != newKey {
                cloudAPIKeyCommitTask?.cancel()
                cloudAPIKeyCommitTask = nil
                draftCloudAPIKey = newKey
            }
        }
        .onChange(of: aiManager.activeProviderRaw) { newRaw in
            commitCloudAPIKeyNow()
            cloudKeyDebounceTask?.cancel()
            if newRaw == AIProviderType.cli.rawValue {
                refreshCLIReadiness()
                fetchCLIModels()
            } else if newRaw == AIProviderType.local.rawValue {
                fetchLocalModels()
            } else if newRaw == AIProviderType.cloud.rawValue {
                refreshCloudModelsIfStale()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { notification in
            guard pendingSetupRefresh,
                  let app = notification.object as? NSRunningApplication,
                  app.bundleIdentifier == Bundle.main.bundleIdentifier else { return }
            pendingSetupRefresh = false
            refreshCLIReadiness()
        }
        .alert("Install failed", isPresented: Binding(
            get: { installError != nil },
            set: { if !$0 { installError = nil } }
        )) {
            Button("OK", role: .cancel) { installError = nil }
        } message: {
            Text(installError ?? "")
        }
    }

    private var canFetchCloudModels: Bool {
        !aiManager.cloudAPIKey.isEmpty || aiManager.cloudServiceProvider == .openrouter
    }

    private func scheduleCloudAPIKeyCommit() {
        cloudAPIKeyCommitTask?.cancel()
        cloudAPIKeyCommitTask = nil
        guard draftCloudAPIKey != aiManager.cloudAPIKey else { return }
        cloudAPIKeyCommitTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            cloudAPIKeyCommitTask = nil
            commitCloudAPIKeyNow()
        }
    }

    private func commitCloudAPIKeyNow() {
        cloudAPIKeyCommitTask?.cancel()
        cloudAPIKeyCommitTask = nil
        guard draftCloudAPIKey != aiManager.cloudAPIKey else { return }
        aiManager.cloudAPIKey = draftCloudAPIKey
        draftCloudAPIKey = aiManager.cloudAPIKey
    }

    private func refreshCloudModelsIfStale() {
        guard canFetchCloudModels else { return }
        if let cached = CloudModelCatalog.cached(for: aiManager.cloudServiceProvider), CloudModelCatalog.isFresh(cached) { return }
        fetchCloudModels()
    }

    // MARK: - Intelligent Model Resolution

    private var localModelOptions: (models: [String], isUnlisted: Bool) {
        Self.localModelOptions(
            primary: aiManager.localPreset.primaryModel,
            current: aiManager.localModel,
            discovered: localFetchEndpoint == aiManager.localURL ? fetchedLocalModels : nil
        )
    }

    nonisolated static func localModelOptions(
        primary: String,
        current: String,
        discovered: [String]?
    ) -> (models: [String], isUnlisted: Bool) {
        let source = discovered ?? [primary]
        var seen: Set<String> = ["", "default", "custom"]
        var models = ["default"] + source.filter { seen.insert($0).inserted }
        let hasNamedSelection = !current.isEmpty && current != "default" && current != "custom"
        if hasNamedSelection && seen.insert(current).inserted {
            models.append(current)
        }
        let isUnlisted = hasNamedSelection && discovered.map { !$0.contains(current) } == true
        return (models, isUnlisted)
    }

    private var resolvedCLIModels: [String] {
        Self.resolvedCLIModels(
            fetched: fetchedCLIModels,
            preset: aiManager.cliPreset,
            configured: configuredCLIModel,
            current: aiManager.cliModel
        )
    }

    nonisolated static func resolvedCLIModels(
        fetched: [String],
        preset: CLIPreset,
        configured: String?,
        current: String
    ) -> [String] {
        let source = fetched.isEmpty ? preset.defaultModels : fetched
        var list = ["default"]
        if let configured, !configured.isEmpty, configured != "default", !list.contains(configured) {
            list.append(configured)
        }
        for model in source where model != "default" && model != "custom" && !list.contains(model) {
            list.append(model)
        }
        if !current.isEmpty && current != "custom" && !list.contains(current) {
            list.append(current)
        }
        return list
    }

    private func loadConfiguredCLIModel(for preset: CLIPreset) async {
        configuredCLIModel = nil
        let model = await Task.detached(priority: .utility) {
            CLIProvider.inspectConfiguredModel(for: preset)
        }.value
        guard !Task.isCancelled, aiManager.cliPreset == preset else { return }
        configuredCLIModel = model
    }

    private var resolvedCloudModels: [String] {
        let provider = aiManager.cloudServiceProvider
        return ["default"] + CloudModelCatalog.choices(
            live: fetchedCloudModels,
            cached: CloudModelCatalog.cached(for: provider),
            provider: provider,
            current: aiManager.cloudModel
        )
    }

    private var isCloudModelUnlisted: Bool {
        CloudModelCatalog.isUnlisted(
            aiManager.cloudModel,
            live: fetchedCloudModels,
            cached: CloudModelCatalog.cached(for: aiManager.cloudServiceProvider)
        )
    }

    private func modelDisplayName(_ model: String) -> String {
        if model == "default" {
            return "Default"
        }
        return model
    }

    // MARK: - Actions

    /// Shown only after a custom command is entered, and only when that command does not check out.
    private var customCommandValidation: String? {
        let trimmed = aiManager.cliCustomCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !checkingCLI.contains(.custom) else { return nil }
        guard let status = cliReadiness[.custom], status.state != .ready, status.state != .unspecified else { return nil }
        return status.hint.isEmpty ? nil : status.hint
    }

    private var selectedCLIStatusRow: some View {
        let preset = aiManager.cliPreset
        let status = cliReadiness[preset]
        let checking = checkingCLI.contains(preset)
        let hasStatus = status?.showsStatus == true
        return HStack(spacing: 8) {
            if let status, hasStatus {
                Circle()
                    .fill(status.state == .ready ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(status.title)
                    .foregroundStyle(status.state == .ready ? Color.primary : Color.orange)
                    .lineLimit(1)
                    .layoutPriority(1)
                if status.state == .ready, let version = status.version, !version.isEmpty {
                    Text(version)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if let title = status.setupActionTitle, let command = status.fixCommand {
                    if status.state == .notInstalled {
                        if installingCLI.contains(preset) {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button(title) {
                                installCLI(preset)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .help(Text(command))
                        }
                    } else {
                        Button(title) {
                            runInTerminal(command)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help(Text(preset.authHelpText))
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                Text("Checking…")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }

            Button(action: refreshCLIReadiness) {
                if checking && hasStatus {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(.borderless)
            .help("Re-check CLI status")
            .accessibilityLabel(Text("Re-check CLI status"))
            .disabled(checking)
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func installCLI(_ preset: CLIPreset) {
        guard !installingCLI.contains(preset) else { return }
        installingCLI.insert(preset)
        Task {
            let result = await CLIProvider.install(preset)
            await MainActor.run {
                installingCLI.remove(preset)
                if result.succeeded {
                    CLIProvider.invalidateExecutableCache()
                    refreshCLIReadiness()
                } else {
                    let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    installError = trimmed.isEmpty ? String(localized: "Install failed") : String(trimmed.suffix(1_200))
                }
            }
        }
    }

    nonisolated private static func posixSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runInTerminal(_ command: String) {
        let isCatalogCommand = CLITool.catalog.contains {
            $0.signInCommand == command || $0.installCommand == command
        }
        guard isCatalogCommand else {
            Log.presentation.error("Refused to run unrecognized CLI setup command in Terminal")
            return
        }
        Task { @MainActor in
            let scriptURL: URL? = await Task.detached(priority: .userInitiated) {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("openclip-cli-\(UUID().uuidString).command")
                let quotedPath = Self.posixSingleQuote(url.path)
                let script = """
                #!/bin/zsh
                __openclip_script=\(quotedPath)
                trap 'rm -f -- "$__openclip_script"' EXIT
                \(command)
                status=$?
                echo
                if [ $status -eq 0 ]; then
                    echo "Done."
                else
                    echo "Command failed with exit code $status."
                fi
                echo "Press Return to close this window."
                read -r
                """
                do {
                    try script.write(to: url, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
                    return url
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    Log.presentation.error("Failed to run CLI setup command: \(error.localizedDescription)")
                    return nil
                }
            }.value
            guard let scriptURL else { return }
            pendingSetupRefresh = true
            NSWorkspace.shared.open(scriptURL)
        }
    }

    private func scheduleCustomReadiness() {
        customReadinessTask?.cancel()
        let command = aiManager.cliCustomCommand
        let auth = aiManager.cliCustomAuthCommand
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cliReadiness[.custom] = .unspecified()
            checkingCLI.remove(.custom)
            return
        }
        checkingCLI.insert(.custom)
        customReadinessTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            let status = await CLIProvider.readiness(for: .custom, customCommand: command, customAuthCommand: auth)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.aiManager.cliCustomCommand == command,
                      self.aiManager.cliCustomAuthCommand == auth else { return }
                self.cliReadiness[.custom] = status
                self.checkingCLI.remove(.custom)
            }
        }
    }

    private func refreshCLIReadiness() {
        CLIProvider.invalidateExecutableCache()
        cliReadinessGeneration += 1
        let generation = cliReadinessGeneration
        let presets = CLIPreset.allCases
        let customCmd = aiManager.cliCustomCommand
        let customAuthCmd = aiManager.cliCustomAuthCommand
        checkingCLI = Set(presets)
        Task {
            await withTaskGroup(of: (CLIPreset, CLIReadiness).self) { group in
                for preset in presets {
                    group.addTask {
                        let status = await CLIProvider.readiness(
                            for: preset,
                            customCommand: customCmd,
                            customAuthCommand: customAuthCmd
                        )
                        return (preset, status)
                    }
                }
                for await (preset, status) in group {
                    await MainActor.run {
                        guard self.cliReadinessGeneration == generation else { return }
                        if preset == .custom,
                           self.aiManager.cliCustomCommand != customCmd
                            || self.aiManager.cliCustomAuthCommand != customAuthCmd {
                            self.checkingCLI.remove(preset)
                            return
                        }
                        self.cliReadiness[preset] = status
                        self.checkingCLI.remove(preset)
                    }
                }
            }
        }
    }

    private func fetchCLIModels() {
        let preset = aiManager.cliPreset
        isFetchingCLIModels = true
        Task {
            async let configuredModel = Task.detached(priority: .utility) {
                CLIProvider.inspectConfiguredModel(for: preset)
            }.value
            let models = await CLIProvider.fetchAvailableModels(for: preset)
            let configured = await configuredModel
            await MainActor.run {
                guard aiManager.cliPreset == preset else { return }
                self.configuredCLIModel = configured
                self.fetchedCLIModels = models
                self.isFetchingCLIModels = false
            }
        }
    }

    private func fetchCloudModels() {
        cloudFetchGeneration += 1
        let currentGeneration = cloudFetchGeneration
        let targetProvider = aiManager.cloudServiceProvider
        let targetCustomURL = aiManager.cloudCustomURL
        let targetAPIKey = aiManager.cloudAPIKey

        isFetchingCloudModels = true
        cloudFetchError = nil
        Task {
            do {
                let models = try await CloudAPIProvider.fetchAvailableModels(
                    apiKey: targetAPIKey,
                    provider: targetProvider,
                    customBaseURL: targetCustomURL
                )
                await MainActor.run {
                    guard currentGeneration == self.cloudFetchGeneration,
                          aiManager.cloudServiceProvider == targetProvider,
                          aiManager.cloudCustomURL == targetCustomURL,
                          aiManager.cloudAPIKey == targetAPIKey else {
                        return
                    }
                    self.fetchedCloudModels = models
                    self.isFetchingCloudModels = false
                    CloudModelCatalog.save(models, for: targetProvider)
                }
            } catch {
                await MainActor.run {
                    guard currentGeneration == self.cloudFetchGeneration,
                          aiManager.cloudServiceProvider == targetProvider,
                          aiManager.cloudCustomURL == targetCustomURL,
                          aiManager.cloudAPIKey == targetAPIKey else {
                        return
                    }
                    self.cloudFetchError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.fetchedCloudModels = []
                    self.isFetchingCloudModels = false
                }
            }
        }
    }

    private func fetchLocalModels() {
        localFetchGeneration += 1
        let currentGeneration = localFetchGeneration
        let targetURL = aiManager.localURL
        if localFetchEndpoint != targetURL {
            fetchedLocalModels = nil
        }
        localFetchEndpoint = targetURL

        isFetchingLocalModels = true
        localFetchError = nil
        Task { @MainActor in
            let result: Result<[String], Error>
            do {
                result = .success(try await LocalLLMProvider.fetchAvailableModels(baseURL: targetURL))
            } catch {
                result = .failure(error)
            }

            guard currentGeneration == localFetchGeneration else { return }
            isFetchingLocalModels = false
            guard aiManager.localURL == targetURL else { return }

            switch result {
            case .success(let models):
                fetchedLocalModels = models
            case .failure(let error):
                localFetchError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                fetchedLocalModels = nil
            }
        }
    }

    private var availableProviders: [(String, String)] {
        AIProviderType.supportedCases.map { type in
            let label: String
            switch type {
            case .apple: label = String(localized: "Apple")
            case .local: label = String(localized: "Local")
            case .cli: label = String(localized: "CLI")
            case .cloud: label = String(localized: "Cloud")
            }
            return (label, type.rawValue)
        }
    }
}

private struct CloudEndpointKey: Equatable {
    let provider: CloudServiceProvider
    let customURL: String
}

