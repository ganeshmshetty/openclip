// AICustomActionBuilder.swift
// OpenClip
//
// Single-file builder for creating custom actions from natural language using AI.
// Produces self-contained openclip.json extension manifests directly, with zero-effort
// AI behavior inference, clean abstraction, a mini code peek, and swift spring animations.

import SwiftUI
import Core

// MARK: - Builder Card View

public struct AICustomActionBuilderCard: View {
    @ObservedObject private var aiManager = AIServiceManager.shared
    @ObservedObject private var router = SettingsRouter.shared

    private enum BuilderPhase: Equatable {
        case idle
        case generating(prompt: String)
        case result
        case error(message: String)
    }

    @SwiftUI.State private var phase: BuilderPhase = .idle
    @SwiftUI.State private var promptInput: String = ""
    @SwiftUI.State private var synthesis: AICustomActionSynthesis = AICustomActionSynthesis(
        title: "",
        description: "",
        iconSymbol: "wand.and.stars",
        kind: "javascript",
        scriptCode: "",
        delivery: .replace
    )
    @SwiftUI.State private var isEditingCode: Bool = false
    @SwiftUI.State private var codeDraft: String = ""
    @SwiftUI.State private var showSuccessBadge: Bool = false
    @SwiftUI.State private var generationTask: Task<Void, Never>?
    @FocusState private var isPromptFocused: Bool

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch phase {
            case .idle:
                idlePromptView
            case .generating(let prompt):
                generatingView(prompt: prompt)
            case .result:
                resultCardView
            case .error(let message):
                errorView(message: message)
            }
        }
        .padding(.vertical, 4)
        .onDisappear {
            generationTask?.cancel()
            generationTask = nil
        }
    }

    // MARK: - Subviews

    private var idlePromptView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showSuccessBadge {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(String(localized: "Action Added"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                }
                .transition(.opacity.combined(with: .scale))
            }

            if !aiManager.isAIEnabled {
                HStack(spacing: 8) {
                    Text(String(localized: "AI is currently disabled."))
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                    Button(String(localized: "Enable in AI Settings")) {
                        router.push(.ai)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .buttonStyle(.link)
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ZStack(alignment: .topTrailing) {
                        TextField(
                            "",
                            text: $promptInput,
                            prompt: Text(String(localized: "Describe what to create (e.g. Format JSON)")),
                            axis: .vertical
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .lineLimit(3...8)
                        .labelsHidden()
                        .focused($isPromptFocused)
                        .padding(.trailing, promptInput.isEmpty ? 0 : 20)

                        if !promptInput.isEmpty {
                            Button {
                                promptInput = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(SettingsDesignTokens.tertiaryText)
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "Clear"))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 72, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(
                                        isPromptFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12),
                                        lineWidth: 1
                                    )
                            )
                    )

                    // Bottom Row: 2 normal examples on left, Liquid Glass Generate button on right
                    HStack(alignment: .center, spacing: 8) {
                        HStack(spacing: 6) {
                            suggestionChip(String(localized: "Format JSON"), prompt: "Format and pretty-print JSON")
                            suggestionChip(String(localized: "Extract URLs"), prompt: "Extract all URLs from text")
                        }

                        Spacer()

                        generateButton
                    }
                }
            }
        }
    }

    private var isPromptEmpty: Bool {
        promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var generateButton: some View {
        if #available(macOS 26.0, *) {
            Button {
                startGeneration()
            } label: {
                Label(String(localized: "Generate"), systemImage: "sparkle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SettingsDesignTokens.glassButtonBlue)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
            }
            .buttonStyle(.plain)
            .background(.ultraThinMaterial, in: .capsule)
            .glassEffect(.regular.tint(SettingsDesignTokens.glassButtonBlue.opacity(0.18)).interactive(), in: .capsule)
            .contentShape(Capsule())
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(isPromptEmpty)
            .opacity(isPromptEmpty ? 0.45 : 1.0)
        } else {
            Button {
                startGeneration()
            } label: {
                Label(String(localized: "Generate"), systemImage: "sparkle")
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accentColor)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(isPromptEmpty)
        }
    }

    private func suggestionChip(_ label: String, prompt: String) -> some View {
        Button {
            promptInput = prompt
            startGeneration()
        } label: {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(SettingsDesignTokens.secondaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .settingsGlassCapsule()
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func generatingView(prompt: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Synthesizing action…"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SettingsDesignTokens.primaryText)

                Text(prompt)
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer()

            Button(String(localized: "Cancel")) {
                generationTask?.cancel()
                generationTask = nil
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    phase = .idle
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(SettingsDesignTokens.secondaryText)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .settingsGlassCapsule()
            .contentShape(Capsule())
        }
        .padding(.vertical, 4)
        .onDisappear {
            generationTask?.cancel()
            generationTask = nil
        }
    }

    @ViewBuilder
    private var resultCardView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SettingsIconTile(
                    systemImage: synthesis.iconSymbol,
                    tint: SettingsDesignTokens.iconTileColor(forSystemImage: synthesis.iconSymbol),
                    size: 32
                )

                VStack(alignment: .leading, spacing: 2) {
                    TextField(
                        "",
                        text: $synthesis.title,
                        prompt: Text(String(localized: "Action Title"))
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .textFieldStyle(.plain)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                    .labelsHidden()

                    if !synthesis.description.isEmpty {
                        Text(synthesis.description)
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsDesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Text(engineLabel(for: synthesis.kind))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(Color.primary.opacity(0.06))
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "BEHAVIOR"))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(SettingsDesignTokens.tertiaryText)

                HStack(spacing: 6) {
                    ForEach(AIActionDeliveryMode.allCases, id: \.self) { mode in
                        let isSelected = (synthesis.delivery == mode)
                        Button {
                            synthesis.delivery = mode
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 10))
                                Text(mode.label)
                                    .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                            }
                            .foregroundStyle(isSelected ? SettingsDesignTokens.primaryText : SettingsDesignTokens.secondaryText)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.primary.opacity(0.1) : Color.primary.opacity(0.04))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !synthesis.payloadContent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(synthesis.payloadHeaderLabel)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(SettingsDesignTokens.tertiaryText)

                        Spacer()

                        Button(isEditingCode ? String(localized: "Done") : (synthesis.kind == "url" ? String(localized: "Edit URL ↗") : String(localized: "Edit Code ↗"))) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if !isEditingCode {
                                    codeDraft = synthesis.payloadContent
                                } else {
                                    synthesis.payloadContent = codeDraft
                                    if synthesis.kind == "javascript" {
                                        synthesis.syntaxWarning = AICustomActionService.validateJavaScriptSyntax(codeDraft)
                                    }
                                }
                                isEditingCode.toggle()
                            }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(.link)
                    }

                    if isEditingCode {
                        TextEditor(text: $codeDraft)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(height: 120)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                                    )
                            )
                    } else {
                        miniCodeBox(code: synthesis.payloadContent)
                    }

                    if let warning = synthesis.syntaxWarning, !warning.isEmpty {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                            Text(warning)
                                .font(.system(size: 10))
                                .foregroundStyle(SettingsDesignTokens.secondaryText)
                                .lineLimit(2)
                        }
                        .padding(.top, 1)
                    }
                }
            }

            Divider()
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                Button(String(localized: "Discard")) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        phase = .idle
                        isEditingCode = false
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(SettingsDesignTokens.secondaryText)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .settingsGlassCapsule()
                .contentShape(Capsule())

                Spacer()

                if #available(macOS 26.0, *) {
                    Button {
                        saveAction()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                            Text(String(localized: "Add Action"))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(SettingsDesignTokens.glassButtonBlue)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                    }
                    .buttonStyle(.plain)
                    .background(.ultraThinMaterial, in: .capsule)
                    .glassEffect(.regular.tint(SettingsDesignTokens.glassButtonBlue.opacity(0.18)).interactive(), in: .capsule)
                    .contentShape(Capsule())
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button {
                        saveAction()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                            Text(String(localized: "Add Action"))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func miniCodeBox(code: String) -> some View {
        let lines = code.components(separatedBy: "\n").prefix(3)
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(index + 1)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(SettingsDesignTokens.tertiaryText)
                        .frame(width: 14, alignment: .trailing)

                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(SettingsDesignTokens.primaryText)
                        .lineLimit(1)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func errorView(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(String(localized: "Unable to Generate Action"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsDesignTokens.primaryText)
            }

            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(SettingsDesignTokens.secondaryText)

            HStack(spacing: 8) {
                Button(String(localized: "Try Again")) {
                    startGeneration()
                }
                .controlSize(.small)

                Button(String(localized: "Dismiss")) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        phase = .idle
                    }
                }
                .controlSize(.small)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 4)
        .onDisappear {
            generationTask?.cancel()
            generationTask = nil
        }
    }

    // MARK: - Logic

    private func startGeneration() {
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            phase = .generating(prompt: trimmed)
        }

        generationTask?.cancel()
        generationTask = Task {
            do {
                let result = try await AICustomActionService.generate(userPrompt: trimmed)
                guard !Task.isCancelled, phase == .generating(prompt: trimmed) else { return }
                self.synthesis = result
                self.codeDraft = result.payloadContent
                withAnimation(.spring(response: 0.4, dampingFraction: 0.78)) {
                    phase = .result
                }
            } catch is CancellationError {
                // Cancelled by user; ignore
            } catch {
                guard !Task.isCancelled, phase == .generating(prompt: trimmed) else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    phase = .error(message: error.localizedDescription)
                }
            }
        }
    }

    private func saveAction() {
        var currentSynthesis = synthesis
        if isEditingCode {
            currentSynthesis.payloadContent = codeDraft
            if currentSynthesis.kind == "javascript" {
                currentSynthesis.syntaxWarning = AICustomActionService.validateJavaScriptSyntax(codeDraft)
            }
        }

        let id = "custom.\(UUID().uuidString.prefix(8).lowercased())"
        let title = currentSynthesis.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Custom Action" : currentSynthesis.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let icon = currentSynthesis.iconSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "wand.and.stars" : currentSynthesis.iconSymbol

        let replaceSelection = (currentSynthesis.delivery == .replace)
        let actionType: CustomActionType
        switch currentSynthesis.kind {
        case "url":
            let template = currentSynthesis.payloadContent.trimmingCharacters(in: .whitespacesAndNewlines)
            actionType = .openURL(urlTemplate: template)
        case "textsnippet", "snippet":
            actionType = .textSnippet(template: currentSynthesis.payloadContent)
        case "shell":
            actionType = .shellScript(script: currentSynthesis.payloadContent, replaceSelection: replaceSelection)
        default: // javascript
            actionType = .javaScript(script: currentSynthesis.payloadContent, isAsync: currentSynthesis.isAsync, replaceSelection: replaceSelection)
        }

        let newAction = CustomAction(
            id: id,
            title: title,
            iconName: icon,
            type: actionType
        )

        do {
            try CustomActionManifestWriter.write(action: newAction)
        } catch {
            Log.extensions.error("Failed to write custom action manifest '\(id, privacy: .public)': \(error.localizedDescription)")
            router.notifyError(
                title: String(localized: "Unable to Save Changes"),
                message: error.localizedDescription
            )
            return
        }

        ActionCoordinator.shared.saveCustomAction(newAction)

        // Persist the Behavior per action id: Copy and Show share a manifest (only `replaceSelection`), so the choice would be lost.
        let deliveryPreference: ResultDeliveryPreference?
        switch currentSynthesis.delivery {
        case .replace: deliveryPreference = nil
        case .copy: deliveryPreference = .copy
        case .preview: deliveryPreference = .preview
        }
        ActionCustomizationManager.shared.setDeliveryPreference(deliveryPreference, for: id)

        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            phase = .idle
            promptInput = ""
            isEditingCode = false
            showSuccessBadge = true
        }

        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation(.easeInOut(duration: 0.2)) {
                showSuccessBadge = false
            }
        }
    }

    private func engineLabel(for kind: String) -> String {
        switch kind {
        case "url": return "URL"
        case "shell": return "Shell"
        case "textsnippet": return "Snippet"
        default: return "JavaScript"
        }
    }
}
