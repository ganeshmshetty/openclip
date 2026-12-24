import os
import XCTest
@testable import OpenClip

@MainActor
final class AIProviderTests: XCTestCase {

    // MARK: - Apple Intelligence

    func testAppleIntelligenceRejectsEmptyText() async {
        let provider = AppleIntelligenceProvider()
        do {
            _ = try await provider.process(prompt: "Summarize", text: "   \n")
            XCTFail("Expected emptyInput error")
        } catch let error as AIError {
            XCTAssertEqual(error, .emptyInput)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Cloud API

    func testAnthropicStreamErrorStopsPartialResponse() async {
        let lines = AsyncStream<String> { continuation in
            continuation.yield(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Draft fragment"}}"#)
            continuation.yield(#"data: {"type":"error","error":{"type":"overloaded_error","message":"Private provider detail"}}"#)
            continuation.yield(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Late chunk"}}"#)
            continuation.finish()
        }
        var chunks: [String] = []
        do {
            try await CloudAPIProvider.readAnthropicEvents(lines) { chunks.append($0) }
            XCTFail("A provider error must not complete the partial answer")
        } catch AIError.providerUnavailable(let message) {
            XCTAssertFalse(message.contains("Private provider detail"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(chunks, ["Draft fragment"])
    }

    func testAnthropicStreamErrorWithoutDetailsStillFails() async {
        let lines = AsyncStream<String> { continuation in
            continuation.yield(#"data: {"type":"error"}"#)
            continuation.finish()
        }
        do {
            try await CloudAPIProvider.readAnthropicEvents(lines) { _ in XCTFail("Unexpected text") }
            XCTFail("An error event must fail even without an error body")
        } catch AIError.providerUnavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAnthropicStreamSkipsNonTextEventsAndYieldsCompleteAnswer() async throws {
        let lines = AsyncStream<String> { continuation in
            continuation.yield("event: ping")
            continuation.yield(#"data: {"type":"ping"}"#)
            continuation.yield(#"data: {"type":"unknown_future_event"}"#)
            continuation.yield(#"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Private reasoning"}}"#)
            continuation.yield(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Complete "}}"#)
            continuation.yield(#"data:{"delta":{"text":"answer"}}"#)
            continuation.yield(#"data: {"type":"message_stop"}"#)
            continuation.finish()
        }
        var answer = ""
        try await CloudAPIProvider.readAnthropicEvents(lines) { answer += $0 }
        XCTAssertEqual(answer, "Complete answer")
    }

    func testCloudAPIRejectsMissingKey() async {
        let provider = CloudAPIProvider(apiKey: "", model: "gpt-4o-mini")
        do {
            _ = try await provider.process(prompt: "Fix", text: "hello")
            XCTFail("Expected missingAPIKey")
        } catch let error as AIError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Local LLM

    func testLocalModelPickerKeepsAnUnlistedSavedModel() {
        let options = AIConfigureForm.localModelOptions(
            primary: "preset-default", current: "saved-model", discovered: ["another-model", "loaded-model"]
        )

        XCTAssertEqual(options.models, ["default", "another-model", "loaded-model", "saved-model"])
        XCTAssertTrue(options.isUnlisted)
    }

    func testLocalModelPickerStopsWarningWhenTheModelIsListed() {
        let options = AIConfigureForm.localModelOptions(
            primary: "preset-default", current: "saved-model", discovered: ["saved-model", "another-model", "saved-model"]
        )

        XCTAssertEqual(options.models, ["default", "saved-model", "another-model"])
        XCTAssertFalse(options.isUnlisted)
    }

    func testLocalModelPickerKeepsFallbackChoicesWithoutDiscovery() {
        let options = AIConfigureForm.localModelOptions(
            primary: "preset-default", current: "saved-model", discovered: nil
        )

        XCTAssertEqual(options.models, ["default", "preset-default", "saved-model"])
        XCTAssertFalse(options.isUnlisted)
    }

    func testLocalModelPickerWarnsWhenDiscoveryReportsNoModels() {
        let options = AIConfigureForm.localModelOptions(
            primary: "preset-default", current: "saved-model", discovered: []
        )

        XCTAssertEqual(options.models, ["default", "saved-model"])
        XCTAssertTrue(options.isUnlisted)
    }

    func testLocalModelPickerTreatsSpecialChoicesAsSeparateFromServerModels() {
        for selection in ["", "default", "custom"] {
            let options = AIConfigureForm.localModelOptions(
                primary: "preset-default", current: selection, discovered: ["default", "", "custom", "loaded-model"]
            )

            XCTAssertEqual(options.models, ["default", "loaded-model"])
            XCTAssertFalse(options.isUnlisted)
        }
    }

    func testLocalDiscoveryFallsBackToNativeTagsAfterAnEmptyCompatibilityList() async throws {
        let models = try await discoverLocalModels(
            compatibility: #"{"data":[]}"#,
            native: #"{"models":[{"name":"second"},{"name":"first"}]}"#
        )

        XCTAssertEqual(models, ["first", "second"])
    }

    func testLocalDiscoveryReturnsAnEmptyListWhenOneEndpointReportsNoModels() async throws {
        let compatibility = try await discoverLocalModels(compatibility: #"{"data":[]}"#, native: nil)
        let native = try await discoverLocalModels(compatibility: nil, native: #"{"models":[]}"#)

        XCTAssertEqual(compatibility, [])
        XCTAssertEqual(native, [])
    }

    func testLocalDiscoveryFailsWhenNeitherEndpointReturnsAList() async {
        do {
            _ = try await discoverLocalModels(compatibility: #"{"error":"unavailable"}"#, native: nil)
            XCTFail("Expected invalidResponse")
        } catch let error as AIError {
            XCTAssertEqual(error, .invalidResponse)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func discoverLocalModels(compatibility: String?, native: String?) async throws -> [String] {
        try await LocalLLMProvider.fetchAvailableModels(baseURL: "http://localhost:1234/v1") { request in
            let url = try XCTUnwrap(request.url)
            let body = url.path == "/v1/models" ? compatibility : native
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: body == nil ? 503 : 200, httpVersion: nil, headerFields: nil
            ))
            return (Data((body ?? "").utf8), response)
        }
    }

    func testLocalLLMNormalizesEmptyBaseURLAndModel() {
        let provider = LocalLLMProvider(baseURL: "", model: "  ")
        XCTAssertEqual(provider.baseURL, "http://localhost:1234/v1")
        XCTAssertEqual(provider.model, "default")
    }

    func testLocalLLMStripsTrailingSlash() {
        let provider = LocalLLMProvider(baseURL: "http://localhost:1234/v1/", model: "default")
        XCTAssertEqual(provider.baseURL, "http://localhost:1234/v1")
    }

    func testLocalLLMRejectsEmptyText() async {
        let provider = LocalLLMProvider(baseURL: "http://localhost:1234/v1", model: "default")
        do {
            _ = try await provider.process(prompt: "Summarize", text: "\t")
            XCTFail("Expected emptyInput")
        } catch let error as AIError {
            XCTAssertEqual(error, .emptyInput)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOnlyOllamaPresetDisablesThinking() {
        for preset in LocalLLMPreset.allCases {
            XCTAssertEqual(preset.disablesThinking, preset == .ollama, preset.rawValue)
        }
    }

    func testOMLXPresetUsesLoopbackOpenAICompatibleEndpoint() {
        XCTAssertEqual(LocalLLMPreset(rawValue: "omlx"), .omlx)
        XCTAssertEqual(LocalLLMPreset.omlx.displayName, "oMLX")
        XCTAssertEqual(LocalLLMPreset.omlx.defaultBaseURL, "http://127.0.0.1:8000/v1")
        XCTAssertEqual(LocalLLMPreset.omlx.primaryModel, "default")
    }

    func testPresetProviderAndModelOverrides() {
        let manager = AIServiceManager.shared
        let saved = manager.presets
        let previousProvider = manager.activeProviderRaw
        defer { manager.presets = saved; manager.activeProviderRaw = previousProvider }
        manager.activeProviderRaw = "cli"
        manager.presets = [
            AIActionPreset(id: "plain", title: "Plain", prompt: "p"),
            AIActionPreset(id: "local", title: "Local", prompt: "p", provider: "local", model: "medgemma"),
            AIActionPreset(id: "modelOnly", title: "Model", prompt: "p", model: "sonnet"),
            AIActionPreset(id: "bogus", title: "Bogus", prompt: "p", provider: "nope")
        ]
        XCTAssertEqual(manager.provider(forPresetID: nil).type, .cli)
        XCTAssertEqual(manager.provider(forPresetID: "plain").type, .cli)
        XCTAssertEqual(manager.provider(forPresetID: "bogus").type, .cli)
        XCTAssertEqual(manager.provider(forPresetID: "modelOnly").type, .cli)
        let local = manager.provider(forPresetID: "local") as? LocalLLMProvider
        XCTAssertNotNil(local)
        XCTAssertEqual(local?.model, "medgemma")
    }

    func testPresetsWithoutOverridesStillDecode() throws {
        let old = Data(#"[{"id":"x","title":"X","prompt":"p","isEnabled":true}]"#.utf8)
        let decoded = try JSONDecoder().decode([AIActionPreset].self, from: old)
        XCTAssertNil(decoded[0].provider)
        XCTAssertNil(decoded[0].model)
    }

    func testLocalLLMKeepsThinkingByDefault() {
        XCTAssertFalse(LocalLLMProvider(baseURL: "http://localhost:1234/v1", model: "default").disableThinking)
        XCTAssertTrue(LocalLLMProvider(baseURL: "http://localhost:11434/v1", model: "qwen3.5:4b", disableThinking: true).disableThinking)
    }

    func testChatRequestOmitsReasoningEffortByDefault() throws {
        let body = OpenAIChatRequest(model: "m", messages: [.init(role: "user", content: "hi")], stream: true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertNil(json["reasoning_effort"])
        XCTAssertEqual(json["stream"] as? Bool, true)
    }

    func testChatRequestEncodesReasoningEffort() throws {
        let body = OpenAIChatRequest(model: "m", messages: [.init(role: "user", content: "hi")], stream: true, reasoningEffort: "none")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertEqual(json["reasoning_effort"] as? String, "none")
        XCTAssertEqual(json["model"] as? String, "m")
    }

    // MARK: - CLI Provider

    func testCLIProviderInitialization() {
        let provider = CLIProvider(preset: .claude, customCommand: "", modelOverride: "sonnet")
        XCTAssertEqual(provider.type, .cli)
        XCTAssertEqual(provider.preset, .claude)
        XCTAssertEqual(provider.modelOverride, "sonnet")
    }

    func testCLIPresetLoginCommandsAndModels() {
        XCTAssertEqual(CLIPreset.claude.loginCommand, "claude auth login")
        XCTAssertEqual(CLIPreset.codex.loginCommand, "codex login")
        XCTAssertEqual(CLIPreset.copilot.loginCommand, "copilot login")
        XCTAssertEqual(CLIPreset.copilot.binaryName, "copilot")
        XCTAssertFalse(CLIPreset.claude.authHelpText.isEmpty)
        XCTAssertTrue(CLIPreset.claude.defaultModels.contains("sonnet"))
        XCTAssertFalse(CLIPreset.claude.defaultModels.contains("claude-3-7-sonnet-latest"))
        XCTAssertFalse(CLIPreset.copilot.defaultModels.contains("gpt-4o"))
        XCTAssertEqual(CLITool.tool(for: .codex)?.documentedAliases, [])
    }

    func testConfiguredCLIModelFoldsIntoResolvedModels() {
        let codex = AIConfigureForm.resolvedCLIModels(
            fetched: [],
            preset: .codex,
            configured: "gpt-configured",
            current: ""
        )
        XCTAssertEqual(codex, ["default", "gpt-configured"])

        let copilot = AIConfigureForm.resolvedCLIModels(
            fetched: [],
            preset: .copilot,
            configured: "kimi-k3",
            current: "custom-choice"
        )
        XCTAssertEqual(copilot.prefix(2).map { $0 }, ["default", "kimi-k3"])
        XCTAssertTrue(copilot.contains("auto"))
        XCTAssertEqual(copilot.last, "custom-choice")

        let fetched = AIConfigureForm.resolvedCLIModels(
            fetched: ["live-model"],
            preset: .codex,
            configured: "gpt-configured",
            current: ""
        )
        XCTAssertEqual(fetched, ["default", "gpt-configured", "live-model"])
    }

    func testCLIPresetsDisableThinkingWhereSupported() {
        XCTAssertEqual(CLIPreset.claude.thinkingDisabledEnvironment["MAX_THINKING_TOKENS"], "0")
        XCTAssertEqual(CLIPreset.codex.thinkingDisabledArguments, ["-c", "model_reasoning_effort=none"])
        XCTAssertTrue(CLIPreset.claude.thinkingDisabledArguments.isEmpty)
        XCTAssertTrue(CLIPreset.codex.thinkingDisabledEnvironment.isEmpty)
        for preset in [CLIPreset.copilot, .custom] {
            XCTAssertTrue(preset.thinkingDisabledEnvironment.isEmpty, preset.rawValue)
            XCTAssertTrue(preset.thinkingDisabledArguments.isEmpty, preset.rawValue)
        }
    }

    func testEffectiveCLIModelResolution() {
        let manager = AIServiceManager.shared
        let previousCLIModel = manager.cliModel
        let previousCLICustomModel = manager.cliCustomModel
        defer {
            manager.cliModel = previousCLIModel
            manager.cliCustomModel = previousCLICustomModel
        }

        manager.cliModel = "default"
        XCTAssertEqual(manager.effectiveCLIModel, "")

        manager.cliModel = "sonnet"
        XCTAssertEqual(manager.effectiveCLIModel, "sonnet")

        manager.cliModel = "custom"
        manager.cliCustomModel = "claude-3-7-sonnet-20250219"
        XCTAssertEqual(manager.effectiveCLIModel, "claude-3-7-sonnet-20250219")
    }

    func testCLIProviderRejectsEmptyText() async {
        let provider = CLIProvider(preset: .claude)
        do {
            _ = try await provider.process(prompt: "Summarize", text: "  ")
            XCTFail("Expected emptyInput")
        } catch let error as AIError {
            XCTAssertEqual(error, .emptyInput)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Manager

    func testAIServiceManagerProviderTypes() {
        let manager = AIServiceManager.shared
        let previous = manager.activeProviderRaw
        defer { manager.activeProviderRaw = previous }

        // Pin availability: CI has no on-device model, and .apple would otherwise downgrade to .local.
        // The downgrade itself is covered by testAppleIntelligenceSupportCheckAndUnsupportedFallback.
        AppleIntelligenceAvailability.statusOverride = .available
        defer { AppleIntelligenceAvailability.statusOverride = nil }

        manager.activeProviderType = .apple
        XCTAssertEqual(manager.currentProvider.type, .apple)

        manager.activeProviderType = .local
        XCTAssertEqual(manager.currentProvider.type, .local)

        manager.activeProviderType = .cli
        XCTAssertEqual(manager.currentProvider.type, .cli)

        manager.activeProviderType = .cloud
        XCTAssertEqual(manager.currentProvider.type, .cloud)
    }

    func testAIErrorDescriptionsArePresent() {
        let errors: [AIError] = [
            .emptyInput,
            .missingAPIKey,
            .invalidURL("bad"),
            .invalidResponse,
            .httpStatus(500, "boom"),
            .httpStatus(404, nil),
            .unsupportedModel("gemini"),
            .providerUnavailable("Apple Intelligence is not available on this device"),
            .requestTooLarge,
            .cancelled
        ]
        for error in errors {
            XCTAssertFalse(error.errorDescription?.isEmpty ?? true)
        }
    }

    // MARK: - Extract Result & Reasoning Tags

    func testExtractResultText() {
        XCTAssertEqual(AIRequestSupport.extractResultText("<result>Clean text</result>"), "Clean text")
        XCTAssertEqual(AIRequestSupport.extractResultText("<output>Clean output</output>"), "Clean output")
        
        // DeepSeek/reasoning <think> tag stripping
        let thinkingOutput = "<think>Analyzing grammar and spelling...</think><result>Corrected sentence.</result>"
        XCTAssertEqual(AIRequestSupport.extractResultText(thinkingOutput), "Corrected sentence.")

        // Unclosed <think> during streaming should return empty to suppress raw thinking tokens
        let partialThink = "<think>Analyzing user prompt..."
        XCTAssertEqual(AIRequestSupport.extractResultText(partialThink), "")

        // Unclosed <result> tag during streaming should return in-progress content
        let partialResult = "<result>In progress streaming text"
        XCTAssertEqual(AIRequestSupport.extractResultText(partialResult), "In progress streaming text")

        // Empty closed tags should fall back to original text rather than returning closing tag
        XCTAssertEqual(AIRequestSupport.extractResultText("<result></result>"), "<result></result>")
        XCTAssertEqual(AIRequestSupport.extractResultText("<output>   </output>"), "<output>   </output>")

        XCTAssertEqual(AIRequestSupport.extractResultText("Simple raw response"), "Simple raw response")

        // Title tags are stripped from result text
        let withTitle = "<title>Fix Spelling</title><result>Fixed text.</result>"
        XCTAssertEqual(AIRequestSupport.extractResultText(withTitle), "Fixed text.")
        XCTAssertEqual(AIRequestSupport.extractTitleText(withTitle), "Fix Spelling")

        // Incomplete/unclosed <title> suppresses output until result starts
        XCTAssertEqual(AIRequestSupport.extractResultText("<title>In progress title..."), "")
        XCTAssertEqual(AIRequestSupport.extractTitleText("<title>In progress title..."), nil)
    }

    func testParsingFastPathsAndCompleteOrUnclosedTags() {
        let thinkOpen = "\u{3C}think\u{3E}"
        let thinkClose = "\u{3C}/think\u{3E}"
        XCTAssertEqual(AIRequestSupport.extractResultText("  Plain text without markup  "), "Plain text without markup")
        XCTAssertNil(AIRequestSupport.extractTitleText("Plain text without markup"))
        XCTAssertEqual(AIRequestSupport.extractResultText("Keep <b>inline</b> markup"), "Keep <b>inline</b> markup")

        XCTAssertEqual(
            AIRequestSupport.extractResultText(thinkOpen + "reasoning" + thinkClose + "<result>Complete result</result>"),
            "Complete result"
        )
        XCTAssertEqual(AIRequestSupport.extractResultText(thinkOpen + "still reasoning"), "")
        XCTAssertEqual(AIRequestSupport.extractResultText("<title>Complete Title</title><result>Body</result>"), "Body")
        XCTAssertEqual(AIRequestSupport.extractTitleText("<title>Complete Title</title><result>Body</result>"), "Complete Title")
        XCTAssertEqual(AIRequestSupport.extractResultText("<title>Incomplete title"), "")
        XCTAssertNil(AIRequestSupport.extractTitleText("<title>Incomplete title"))
        XCTAssertEqual(AIRequestSupport.extractResultText("<result>Complete result</result>"), "Complete result")
        XCTAssertEqual(AIRequestSupport.extractResultText("<result>Unclosed result"), "Unclosed result")
        XCTAssertEqual(AIRequestSupport.extractResultText("<output>Complete output</output>"), "Complete output")
        XCTAssertEqual(AIRequestSupport.extractResultText("<output>Unclosed output"), "Unclosed output")
        XCTAssertEqual(AIRequestSupport.extractResultText("<RESULT>Uppercase tags</RESULT>"), "Uppercase tags")
    }

    func testTitleSanitization() {
        XCTAssertEqual(AIRequestSupport.extractTitleText("<title>  \"Clean Title\"  </title>"), "Clean Title")
        XCTAssertEqual(AIRequestSupport.extractTitleText("<title>«French Translator»</title>"), "French Translator")
        XCTAssertEqual(AIRequestSupport.extractTitleText("<title><title>Nested</title></title>"), "Nested")
    }

    func testCloudAPIEffectiveBaseURL() {
        let defaultOpenAI = CloudAPIProvider(apiKey: "key", model: "gpt-4o", serviceProvider: .openai)
        XCTAssertEqual(defaultOpenAI.effectiveBaseURL, "https://api.openai.com/v1")

        let customAnthropic = CloudAPIProvider(apiKey: "key", model: "claude-3-5-sonnet", serviceProvider: .anthropic, customBaseURL: "https://my-proxy.internal/v1")
        XCTAssertEqual(customAnthropic.effectiveBaseURL, "https://my-proxy.internal/v1")
    }

    func testSystemPromptAndUserContentFormatting() {
        let customPrompt = "Translate into pirate English"
        let systemPrompt = AIRequestSupport.systemPrompt(for: customPrompt)
        XCTAssertTrue(systemPrompt.contains("Task:\nTranslate into pirate English"))
        XCTAssertTrue(systemPrompt.contains("Return only the requested deliverable"))
        XCTAssertTrue(systemPrompt.contains("<result>...</result>"))

        let emptyTaskPrompt = AIRequestSupport.systemPrompt(for: "  ")
        XCTAssertFalse(emptyTaskPrompt.contains("Task:"))

        let userContent = AIRequestSupport.userContent(for: "Hello World")
        XCTAssertEqual(userContent, "<text>\nHello World\n</text>")
    }

    // MARK: - Apple Intelligence availability

    func testAppleIntelligenceAvailabilityMessagesAreActionable() {
        let statuses: [AppleIntelligenceAvailability.Status] = [
            .available, .unsupportedOS, .deviceNotEligible, .notEnabled, .modelNotReady, .unknown
        ]
        for status in statuses {
            XCTAssertFalse(AppleIntelligenceAvailability.statusLabel(for: status).isEmpty)
            XCTAssertFalse(AppleIntelligenceAvailability.unavailableExplanation(for: status).isEmpty)
        }
        XCTAssertTrue(AppleIntelligenceAvailability.Status.available.isAvailable)
        XCTAssertFalse(AppleIntelligenceAvailability.Status.notEnabled.isAvailable)
    }

    func testAppleIntelligenceSupportCheckAndUnsupportedFallback() {
        XCTAssertTrue(AppleIntelligenceAvailability.Status.available.isSupported)
        XCTAssertTrue(AppleIntelligenceAvailability.Status.notEnabled.isSupported)
        XCTAssertTrue(AppleIntelligenceAvailability.Status.modelNotReady.isSupported)
        XCTAssertFalse(AppleIntelligenceAvailability.Status.unsupportedOS.isSupported)
        XCTAssertFalse(AppleIntelligenceAvailability.Status.deviceNotEligible.isSupported)

        // When device is not eligible (e.g. Intel or unsupported macOS):
        AppleIntelligenceAvailability.statusOverride = .deviceNotEligible
        defer { AppleIntelligenceAvailability.statusOverride = nil }

        XCTAssertFalse(AppleIntelligenceAvailability.isSupported)
        XCTAssertFalse(AIProviderType.supportedCases.contains(.apple))
        XCTAssertEqual(AIProviderType.supportedCases, [.local, .cli, .cloud])

        // AIServiceManager must fallback from .apple to .local on unsupported machines
        let manager = AIServiceManager.shared
        let previous = manager.activeProviderRaw
        defer { manager.activeProviderRaw = previous }
        manager.activeProviderRaw = "apple"
        XCTAssertEqual(manager.activeProviderType, .local)
        XCTAssertEqual(manager.activeProviderRaw, "apple", "The fallback must not overwrite the saved choice")

        // The same saved choice applies again once the hardware or build supports it.
        AppleIntelligenceAvailability.statusOverride = .available
        XCTAssertEqual(manager.activeProviderType, .apple)
    }

    // MARK: - Structured output contract

    func testStructuredSystemPromptDropsTagInstructions() {
        let structured = AIRequestSupport.systemPrompt(for: "Summarize", structuredResult: true)
        XCTAssertFalse(structured.contains("<result>...</result>"))
        XCTAssertTrue(structured.contains("`result` field"))
        XCTAssertTrue(structured.contains("Task:\nSummarize"))

        let tagged = AIRequestSupport.systemPrompt(for: "Summarize", structuredResult: false)
        XCTAssertTrue(tagged.contains("<result>...</result>"))
    }

    func testTaggedResponseRoundTripsThroughExtractors() {
        let tagged = AIRequestSupport.taggedResponse(result: "Fixed text.", title: "Fix Spelling")
        XCTAssertEqual(AIRequestSupport.extractResultText(tagged), "Fixed text.")
        XCTAssertEqual(AIRequestSupport.extractTitleText(tagged), "Fix Spelling")

        let resultOnly = AIRequestSupport.taggedResponse(result: "Only result")
        XCTAssertEqual(AIRequestSupport.extractResultText(resultOnly), "Only result")
        XCTAssertNil(AIRequestSupport.extractTitleText(resultOnly))

        let blankTitle = AIRequestSupport.taggedResponse(result: "Body", title: "   ")
        XCTAssertFalse(blankTitle.contains("<title>"))
        XCTAssertEqual(AIRequestSupport.extractResultText(blankTitle), "Body")
    }

    func testTaggedResponseWithEmptyResultIsNotDetectableByExtractor() {
        // Regression: an empty body falls back to the raw `<result></result>` wrapper, so the
        // extractor cannot flag it. AppleIntelligenceProvider must check the typed field instead.
        let empty = AIRequestSupport.taggedResponse(result: "")
        XCTAssertEqual(empty, "<result></result>")
        XCTAssertFalse(AIRequestSupport.extractResultText(empty).isEmpty)
    }

    func testTaggedResponseStripsLeakedTagMarkup() {
        // Guided generation can echo tag markup from a text-shaped prompt into a field; it must not survive.
        let leaked = AIRequestSupport.taggedResponse(
            result: "<result>Fixed text.</result>",
            title: "<title>Fix Spelling</title>"
        )
        XCTAssertEqual(AIRequestSupport.extractResultText(leaked), "Fixed text.")
        XCTAssertEqual(AIRequestSupport.extractTitleText(leaked), "Fix Spelling")
        XCTAssertFalse(leaked.contains("<title><title>"))
    }

    // MARK: - #43: cancellation must not read as clean completion

    /// Lets the test cancel the producing task while the consumer stays subscribed.
    private final class ProducerBox: @unchecked Sendable {
        var task: Task<Void, Never>?
    }

    func testFinishStreamThrowsCancellationForCancelledTask() async {
        let box = ProducerBox()
        let stream = AsyncThrowingStream<String, Error> { continuation in
            box.task = Task {
                while !Task.isCancelled { await Task.yield() }
                AIRequestSupport.finishStream(continuation)
            }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        box.task?.cancel()

        do {
            for try await _ in stream {}
            XCTFail("A cancelled producer must throw CancellationError, not finish cleanly")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testFinishStreamCompletesCleanlyForLiveTask() async {
        let stream = AsyncThrowingStream<String, Error> { continuation in
            Task {
                continuation.yield("chunk")
                AIRequestSupport.finishStream(continuation)
            }
        }

        var received: [String] = []
        do {
            for try await chunk in stream { received.append(chunk) }
        } catch {
            XCTFail("A live producer must finish cleanly, got \(error)")
        }
        XCTAssertEqual(received, ["chunk"])
    }

    // MARK: - AIHTTPStreamTransport offline streaming tests

    private final class RecordedRequests: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [URLRequest] = []

        func append(_ request: URLRequest) {
            lock.lock()
            items.append(request)
            lock.unlock()
        }

        var snapshot: [URLRequest] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private func collectStream(_ stream: AsyncThrowingStream<String, Error>) async throws -> [String] {
        var chunks: [String] = []
        for try await chunk in stream {
            chunks.append(chunk)
        }
        return chunks
    }

    func testCloudOpenAICompatibleStreamsSSEAndStopsAtDone() async throws {
        let recorded = RecordedRequests()
        let sse = """
        data: {"choices":[{"delta":{"content":"Hello "}}]}
        data: {"choices":[{"delta":{"content":"world"}}]}
        data: [DONE]
        data: {"choices":[{"delta":{"content":"ignored"}}]}
        """
        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            return .init(statusCode: 200, body: sse)
        }
        let provider = CloudAPIProvider(
            apiKey: "sk-test",
            model: "o3-mini",
            serviceProvider: .openai,
            transport: transport
        )

        let chunks = try await collectStream(provider.processStream(prompt: "Greet", text: "hi"))
        XCTAssertEqual(chunks, ["Hello ", "world"])
        let req = try XCTUnwrap(recorded.snapshot.first)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        let body = try XCTUnwrap(req.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "developer")
    }

    func testCloudHTTPErrorCapsErrorBodyAndMapsToHTTPStatus() async throws {
        let oversized = String(repeating: "E", count: 2500)
        let capturedLimit = OSAllocatedUnfairLock(initialState: 0)
        let transport = AIHTTPStreamTransport { _ in
            AIHTTPStreamTransport.Response(
                statusCode: 429,
                isHTTP: true,
                readErrorBody: { limit in
                    capturedLimit.withLock { $0 = limit }
                    return Data(oversized.prefix(limit).utf8)
                },
                lines: { AsyncThrowingStream { $0.finish() } }
            )
        }
        let provider = CloudAPIProvider(
            apiKey: "sk-test",
            model: "gpt-4o-mini",
            serviceProvider: .openai,
            transport: transport
        )

        do {
            _ = try await collectStream(provider.processStream(prompt: "Greet", text: "hi"))
            XCTFail("Expected AIError.httpStatus")
        } catch AIError.httpStatus(let code, let message) {
            XCTAssertEqual(code, 429)
            XCTAssertEqual(capturedLimit.withLock { $0 }, AIHTTPStreamTransport.maxErrorBodyBytes)
            XCTAssertEqual(message?.count, 200)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCloudAnthropicErrorEventThrowsProviderUnavailableAndSendsHeaders() async throws {
        let recorded = RecordedRequests()
        let sse = """
        data: {"type":"content_block_delta","delta":{"text":"Part"}}
        data: {"type":"error","error":{"message":"Secret detail"}}
        data: {"type":"content_block_delta","delta":{"text":"After"}}
        """
        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            return .init(statusCode: 200, body: sse)
        }
        let provider = CloudAPIProvider(
            apiKey: "ant-key",
            model: "claude-sonnet-4-5",
            serviceProvider: .anthropic,
            transport: transport
        )

        do {
            _ = try await collectStream(provider.processStream(prompt: "Fix", text: "hi"))
            XCTFail("Expected AIError.providerUnavailable")
        } catch AIError.providerUnavailable(let message) {
            XCTAssertFalse(message.contains("Secret detail"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let req = try XCTUnwrap(recorded.snapshot.first)
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), "ant-key")
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
    }

    func testCloudGeminiStreamsSSEAndSendsAPIKeyHeader() async throws {
        let recorded = RecordedRequests()
        let sse = """
        data: {"candidates":[{"content":{"parts":[{"text":"Alpha "}]}}]}
        data: {"candidates":[{"content":{"parts":[{"text":"Beta"}]}}]}
        """
        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            return .init(statusCode: 200, body: sse)
        }
        let provider = CloudAPIProvider(
            apiKey: "gem-key",
            model: "gemini-2.5-flash",
            serviceProvider: .google,
            transport: transport
        )

        let chunks = try await collectStream(provider.processStream(prompt: "Go", text: "hi"))
        XCTAssertEqual(chunks, ["Alpha ", "Beta"])
        let req = try XCTUnwrap(recorded.snapshot.first)
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), "gem-key")
        XCTAssertTrue(req.url?.absoluteString.hasSuffix(":streamGenerateContent?alt=sse") == true)
    }

    func testLocalLLMStreamsOpenAICompatibleSSEAndStopsAtDone() async throws {
        let recorded = RecordedRequests()
        let sse = """
        data: {"choices":[{"delta":{"content":"Local "}}]}
        data: {"choices":[{"delta":{"content":"OK"}}]}
        data: [DONE]
        data: {"choices":[{"delta":{"content":"trailing"}}]}
        """
        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            return .init(statusCode: 200, body: sse)
        }
        let provider = LocalLLMProvider(
            baseURL: "http://localhost:11434/v1",
            model: "qwen2.5",
            disableThinking: true,
            transport: transport
        )

        let chunks = try await collectStream(provider.processStream(prompt: "Go", text: "hi"))
        XCTAssertEqual(chunks, ["Local ", "OK"])
        XCTAssertEqual(recorded.snapshot.count, 1)
        let req = try XCTUnwrap(recorded.snapshot.first)
        XCTAssertEqual(req.url?.path, "/v1/chat/completions")
        let body = try XCTUnwrap(req.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["reasoning_effort"] as? String, "none")
    }

    func testLocalLLMFallsBackToOllamaNDJSONOnChatFailure() async throws {
        let recorded = RecordedRequests()
        let ndjson = """
        {"response":"Ollama ","done":false}
        {"response":"reply","done":true}
        {"response":"ignored","done":false}
        """
        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            if request.url?.path == "/v1/chat/completions" {
                return .init(statusCode: 404, body: "not found")
            }
            return .init(statusCode: 200, body: ndjson)
        }
        let provider = LocalLLMProvider(
            baseURL: "http://localhost:11434/v1",
            model: "llama3.2",
            disableThinking: true,
            transport: transport
        )

        let chunks = try await collectStream(provider.processStream(prompt: "Go", text: "hi"))
        XCTAssertEqual(chunks, ["Ollama ", "reply"])
        XCTAssertEqual(recorded.snapshot.map { $0.url?.path }, ["/v1/chat/completions", "/api/generate"])
        let ollamaBody = try XCTUnwrap(recorded.snapshot.last?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: ollamaBody) as? [String: Any])
        XCTAssertEqual(json["think"] as? Bool, false)
    }

    func testLocalLLMCancellationDoesNotFallBackToOllama() async throws {
        let recorded = RecordedRequests()
        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            throw CancellationError()
        }
        let provider = LocalLLMProvider(
            baseURL: "http://localhost:11434/v1",
            model: "llama3.2",
            transport: transport
        )

        do {
            _ = try await collectStream(provider.processStream(prompt: "Go", text: "hi"))
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertEqual(recorded.snapshot.map { $0.url?.path }, ["/v1/chat/completions"])
    }

    func testLocalLLMConsumerCancellationStopsStreamWithoutFallback() async throws {
        let recorded = RecordedRequests()
        let firstChunkSent = expectation(description: "first SSE chunk yielded")
        let producerTerminated = expectation(description: "underlying line stream terminated")
        let lineContinuationBox = OSAllocatedUnfairLock<AsyncThrowingStream<String, Error>.Continuation?>(initialState: nil)

        let transport = AIHTTPStreamTransport { request in
            recorded.append(request)
            return AIHTTPStreamTransport.Response(
                statusCode: 200,
                isHTTP: true,
                readErrorBody: { _ in Data() },
                lines: {
                    AsyncThrowingStream { continuation in
                        lineContinuationBox.withLock { $0 = continuation }
                        continuation.onTermination = { _ in
                            producerTerminated.fulfill()
                        }
                        continuation.yield(#"data: {"choices":[{"delta":{"content":"First"}}]}"#)
                        firstChunkSent.fulfill()
                    }
                }
            )
        }
        let provider = LocalLLMProvider(
            baseURL: "http://localhost:11434/v1",
            model: "llama3.2",
            transport: transport
        )

        let consumer = Task { () -> [String] in
            var chunks: [String] = []
            do {
                for try await chunk in provider.processStream(prompt: "Go", text: "hi") {
                    chunks.append(chunk)
                }
            } catch {}
            return chunks
        }

        await fulfillment(of: [firstChunkSent], timeout: 2.0)
        // Ensure the consumer is suspended waiting on the second line before cancelling.
        try await Task.sleep(nanoseconds: 20_000_000)
        consumer.cancel()

        await fulfillment(of: [producerTerminated], timeout: 2.0)
        let received = await consumer.value
        lineContinuationBox.withLock { $0?.finish() }

        XCTAssertEqual(received, ["First"])
        XCTAssertEqual(recorded.snapshot.map { $0.url?.path }, ["/v1/chat/completions"])
    }
}
