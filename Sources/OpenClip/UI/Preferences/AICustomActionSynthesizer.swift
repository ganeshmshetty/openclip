// AICustomActionSynthesizer.swift
// OpenClip
//
// Models, JSON manifest decoder, prompt, AI synthesis service, and parse-only JavaScript
// syntax validator for generating custom actions from natural language.

import AppKit
import Core
import Foundation
import JavaScriptCore

// MARK: - Inferred Delivery Mode

public enum AIActionDeliveryMode: String, CaseIterable, Identifiable, Sendable, Hashable, Equatable {
    case replace = "replace"
    case copy = "copy"
    case preview = "preview"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .replace: return String(localized: "Paste")
        case .copy: return String(localized: "Copy")
        case .preview: return String(localized: "Show")
        }
    }

    public var icon: String {
        switch self {
        case .replace: return "arrow.triangle.2.circlepath"
        case .copy: return "doc.on.doc"
        case .preview: return "eye"
        }
    }
}

// MARK: - Synthesis Model

public struct AICustomActionSynthesis: Sendable, Equatable {
    public var title: String
    public var description: String
    public var iconSymbol: String
    public var kind: String // "javascript", "shell", "url", "textsnippet"
    public var scriptCode: String
    public var urlTemplate: String?
    public var delivery: AIActionDeliveryMode
    public var isAsync: Bool
    public var syntaxWarning: String?

    public init(
        title: String,
        description: String,
        iconSymbol: String,
        kind: String,
        scriptCode: String,
        urlTemplate: String? = nil,
        delivery: AIActionDeliveryMode,
        isAsync: Bool = false,
        syntaxWarning: String? = nil
    ) {
        self.title = title
        self.description = description
        self.iconSymbol = iconSymbol
        self.kind = kind
        self.scriptCode = scriptCode
        self.urlTemplate = urlTemplate
        self.delivery = delivery
        self.isAsync = isAsync
        self.syntaxWarning = syntaxWarning
    }

    public var payloadContent: String {
        get {
            if kind == "url" {
                return urlTemplate ?? scriptCode
            }
            return scriptCode
        }
        set {
            if kind == "url" {
                urlTemplate = newValue
            } else {
                scriptCode = newValue
            }
        }
    }

    public var payloadHeaderLabel: String {
        switch kind {
        case "url": return "URL TEMPLATE"
        case "shell": return "SHELL SCRIPT"
        case "textsnippet", "snippet": return "TEXT SNIPPET"
        default: return "JAVASCRIPT (JSC)"
        }
    }
}

// MARK: - Manifest Decoding Payload

private struct AIManifestResponse: Decodable {
    let identifier: String?
    let name: String?
    let description: String?
    let action: ActionDetail?
    let actions: [ActionDetail]?
    let topLevelAction: ActionDetail?

    struct ActionDetail: Decodable {
        let title: String?
        let icon: String?
        let type: String?
        let scriptCode: String?
        let url: String?
        let output: String?
        let result: String?
        let isAsync: Bool?

        enum CodingKeys: String, CodingKey {
            case title
            case name
            case icon
            case symbol
            case iconName
            case type
            case kind
            case scriptCode
            case script
            case code
            case url
            case urlTemplate
            case template
            case output
            case result
            case delivery
            case isAsync
        }

        init(
            title: String? = nil,
            icon: String? = nil,
            type: String? = nil,
            scriptCode: String? = nil,
            url: String? = nil,
            output: String? = nil,
            result: String? = nil,
            isAsync: Bool? = nil
        ) {
            self.title = title
            self.icon = icon
            self.type = type
            self.scriptCode = scriptCode
            self.url = url
            self.output = output
            self.result = result
            self.isAsync = isAsync
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.title = try container.decodeIfPresent(String.self, forKey: .title)
                ?? container.decodeIfPresent(String.self, forKey: .name)
            self.icon = try container.decodeIfPresent(String.self, forKey: .icon)
                ?? container.decodeIfPresent(String.self, forKey: .symbol)
                ?? container.decodeIfPresent(String.self, forKey: .iconName)
            self.type = try container.decodeIfPresent(String.self, forKey: .type)
                ?? container.decodeIfPresent(String.self, forKey: .kind)
            self.scriptCode = try container.decodeIfPresent(String.self, forKey: .scriptCode)
                ?? container.decodeIfPresent(String.self, forKey: .script)
                ?? container.decodeIfPresent(String.self, forKey: .code)
            self.url = try container.decodeIfPresent(String.self, forKey: .url)
                ?? container.decodeIfPresent(String.self, forKey: .urlTemplate)
                ?? container.decodeIfPresent(String.self, forKey: .template)
            self.output = try container.decodeIfPresent(String.self, forKey: .output)
            self.result = try container.decodeIfPresent(String.self, forKey: .result)
                ?? container.decodeIfPresent(String.self, forKey: .delivery)

            if let boolVal = try? container.decodeIfPresent(Bool.self, forKey: .isAsync) {
                self.isAsync = boolVal
            } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .isAsync) {
                self.isAsync = strVal.lowercased() == "true"
            } else {
                self.isAsync = nil
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case identifier
        case name
        case description
        case action
        case actions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.identifier = try container.decodeIfPresent(String.self, forKey: .identifier)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
        self.action = try container.decodeIfPresent(ActionDetail.self, forKey: .action)
        self.actions = try container.decodeIfPresent([ActionDetail].self, forKey: .actions)
        if self.action == nil && (self.actions?.isEmpty ?? true) {
            self.topLevelAction = try? ActionDetail(from: decoder)
        } else {
            self.topLevelAction = nil
        }
    }

    var resolvedAction: ActionDetail? {
        action ?? actions?.first ?? topLevelAction
    }
}

// MARK: - AI Generation Service

@MainActor
public enum AICustomActionService {

    private static let systemPromptText: String = """
    You are an expert OpenClip macOS extension architect.
    Your job is to generate a valid, self-contained OpenClip extension manifest according to the user's request.

    OUTPUT FORMAT:
    Output your answer or response inside <result>...</result> tags.
    Inside <result>, output ONLY a valid JSON object matching the openclip.json schema below. Do not wrap in markdown fences or include explanations.

    SCHEMA:
    {
      "identifier": "com.openclip.user.<slug>",
      "name": "<Concise Action Name>",
      "description": "<Concise 1-sentence description of what this action does>",
      "action": {
        "title": "<Concise Title>",
        "icon": "<SF Symbol name, e.g. textformat, curlybraces, arrow.triangle.2.circlepath, doc.on.clipboard, terminal, wand.and.stars, link>",
        "type": "javascript",
        "scriptCode": "<JavaScript function action(text) { ... }>",
        "output": "text",
        "result": "<paste-or-copy | copy | preview>",
        "isAsync": false
      }
    }

    RULES:
    1. Default to "type": "javascript".
       - Entry point function MUST be: function action(text) { ... }
       - Return the transformed text as a string.
       - If calling web APIs, use openclip.fetch(url, options) and set "isAsync": true.
       - macOS JavaScriptCore environment: NO browser DOM (no window, document, atob, btoa). Implement algorithms (e.g. Base64, hashing, formatting) in pure JS.
       - For web searches or opening links, use "type": "url" with "url": "https://...{query}".
    2. Infer Delivery ("result"):
       - "paste-or-copy": When the action transforms selected text (e.g. format, convert, case change, translate).
       - "copy": When the action extracts or generates text to save to clipboard.
       - "preview": When the action calculates stats, counts, or informational preview without replacing.
    3. SF Symbol: Choose an existing, relevant SF Symbol name for macOS 14+.
    \(AIRequestSupport.standalonePromptMarker)
    """

    public static func generate(userPrompt: String) async throws -> AICustomActionSynthesis {
        let aiManager = AIServiceManager.shared
        guard aiManager.isAIEnabled else {
            throw AIError.providerUnavailable(String(localized: "AI features are disabled. Please enable AI in Preferences → AI."))
        }

        let provider = aiManager.currentProvider
        let fullInstruction = "\(systemPromptText)\n\nUser Request: \(userPrompt.trimmingCharacters(in: .whitespacesAndNewlines))"

        let rawResponse = try await provider.process(prompt: fullInstruction, text: "")
        let jsonString = cleanJSONResponse(rawResponse)

        guard let data = jsonString.data(using: .utf8) else {
            throw AIError.invalidResponse
        }

        let manifest: AIManifestResponse
        do {
            manifest = try JSONDecoder().decode(AIManifestResponse.self, from: data)
        } catch {
            throw AIError.invalidResponse
        }

        guard let action = manifest.resolvedAction,
              action.type != nil || action.scriptCode != nil || action.url != nil || manifest.name != nil else {
            throw AIError.invalidResponse
        }

        let rawType = (action.type ?? "javascript").lowercased()
        let kind: String
        switch rawType {
        case "url", "websearch", "web", "search", "openurl":
            kind = "url"
        case "shell", "shellinline", "shellscript", "script", "bash", "zsh", "sh":
            kind = "shell"
        case "textsnippet", "text_snippet", "snippet", "text", "template":
            kind = "textsnippet"
        default:
            kind = "javascript"
        }

        var scriptCode = action.scriptCode ?? ""
        var urlTemplate = action.url
        if kind == "url" {
            if urlTemplate == nil || urlTemplate?.isEmpty == true {
                urlTemplate = scriptCode.isEmpty ? nil : scriptCode
            }
        } else if kind == "textsnippet" {
            if scriptCode.isEmpty, let template = urlTemplate, !template.isEmpty {
                scriptCode = template
            }
        }

        var isAsync = action.isAsync ?? false
        if kind == "javascript" && (scriptCode.contains("openclip.fetch") || scriptCode.contains("async ") || scriptCode.contains("await ")) {
            isAsync = true
        }

        var syntaxWarning: String? = nil
        if kind == "javascript" && !scriptCode.isEmpty {
            if let warning = validateJavaScriptSyntax(scriptCode) {
                syntaxWarning = warning
                Log.ai.error("AI generated JavaScript with syntax issue: \(warning)")
            }
        }

        let delivery: AIActionDeliveryMode
        let resString = (action.result ?? "").lowercased()
        if resString == "copy" {
            delivery = .copy
        } else if resString == "preview" || resString == "open" {
            delivery = .preview
        } else {
            delivery = .replace
        }

        let title = action.title ?? manifest.name ?? "Custom Action"
        let description = manifest.description ?? ""
        let icon = sanitizeIcon(action.icon ?? "wand.and.stars", kind: kind)

        return AICustomActionSynthesis(
            title: title,
            description: description,
            iconSymbol: icon,
            kind: kind,
            scriptCode: scriptCode,
            urlTemplate: urlTemplate,
            delivery: delivery,
            isAsync: isAsync,
            syntaxWarning: syntaxWarning
        )
    }

    public static func cleanJSONResponse(_ raw: String) -> String {
        let extracted = AIRequestSupport.extractResultText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstBrace = extracted.firstIndex(of: "{"),
           let lastBrace = extracted.lastIndex(of: "}"),
           firstBrace < lastBrace {
            return String(extracted[firstBrace...lastBrace])
        }
        var text = extracted
        if text.hasPrefix("```") {
            let lines = text.components(separatedBy: "\n")
            if lines.count >= 2 {
                let stripped = lines.dropFirst().dropLast().joined(separator: "\n")
                text = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    /// Parse-only validation via `new Function(__src)` so untrusted model output is never executed.
    public static func validateJavaScriptSyntax(_ script: String) -> String? {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let context = JSContext() else { return nil }
        context.setObject(trimmed, forKeyedSubscript: "__src" as NSString)
        let result = context.evaluateScript(
            "(function() { try { new Function(__src); return null; } catch (e) { return String(e); } })()"
        )
        if let exception = context.exception, !exception.isUndefined {
            return exception.toString()
        }
        guard let result, !result.isNull, !result.isUndefined else { return nil }
        return result.toString()
    }

    private static func defaultIcon(for kind: String) -> String {
        switch kind {
        case "url": return "safari"
        case "shell": return "terminal"
        case "textsnippet", "snippet": return "text.quote"
        default: return "wand.and.stars"
        }
    }

    private static func sanitizeIcon(_ icon: String, kind: String) -> String {
        var clean = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("symbol(") && clean.hasSuffix(")") {
            clean = String(clean.dropFirst(7).dropLast(1))
        }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, NSImage(systemSymbolName: clean, accessibilityDescription: nil) != nil else {
            return defaultIcon(for: kind)
        }
        return clean
    }
}
