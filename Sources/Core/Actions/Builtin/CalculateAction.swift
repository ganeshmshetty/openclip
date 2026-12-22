// CalculateAction.swift
// OpenClip
//
// Builtin action that evaluates arithmetic expressions found in the selection.
import Foundation

public struct CalculateAction: ConfigurableAction {
    private static let allowedCharacterSet = CharacterSet(charactersIn: "0123456789.+-*/%^() ")
    private static let decimalTokenRegex = try? NSRegularExpression(pattern: #"[0-9]+(?:[.,][0-9]+)+"#)

    public let id = "builtin.calculate"
    public var title: String { String(localized: "Calculate") }
    public let preferenceIconName = "equal.circle"
    public let icon = ActionIcon.symbol("equal.circle")
    public var chrome: ActionChrome { ActionChrome(isInlineResult: true, outputKind: .text, recommendedResult: .pasteOrCopy) }

    public init() {}

    public func evaluateSynchronously(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty && trimmed.count <= 200,
              let sanitized = sanitize(trimmed),
              containsMathIntent(sanitized),
              let result = evaluateExpression(sanitized) else {
            return nil
        }
        let formatted = formatResult(result)
        return formatted.isEmpty ? nil : formatted
    }
    
    @MainActor
    public func isEnabled(for context: ActionContext) -> Bool {
        let text = context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty && text.count <= 200 else { return false }
        
        guard let sanitized = sanitize(text), containsMathIntent(sanitized) else { return false }
        return evaluateExpression(sanitized) != nil
    }
    
    @MainActor
    public func perform(_ context: ActionContext) async throws -> ActionResult {
        let text = context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sanitized = sanitize(text),
              let result = evaluateExpression(sanitized) else {
            return .none
        }
        let resultString = formatResult(result)
        // Never return `.text("")`: it would paste nothing and delete the selection (#50).
        guard !resultString.isEmpty else { return .none }
        return .text(resultString)
    }
    
    private func sanitize(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        
        let currencies = ["$", "€", "£", "¥", "₹", "₩", "₽", "฿", "¢"]
        for sym in currencies {
            s = s.replacingOccurrences(of: sym, with: "")
        }
        
        s = s.replacingOccurrences(of: "=", with: " ")
             .replacingOccurrences(of: "?", with: " ")

        s = s.replacingOccurrences(of: "×", with: "*")
             .replacingOccurrences(of: "÷", with: "/")
             .replacingOccurrences(of: "·", with: "*")

        // macOS smart dashes.
        s = s.replacingOccurrences(of: "–", with: "-") // En-dash
             .replacingOccurrences(of: "—", with: "-") // Em-dash
             .replacingOccurrences(of: "−", with: "-") // Unicode minus

        // Spaced x/X means multiplication ("5 x 10").
        s = s.replacingOccurrences(of: " x ", with: " * ")
             .replacingOccurrences(of: " X ", with: " * ")

        s = normalizeSeparators(s)

        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        guard s.unicodeScalars.allSatisfy({ Self.allowedCharacterSet.contains($0) }) else { return nil }

        return s
    }

    /// Resolves '.' and ',' as decimal or thousands separators per token (US and European input).
    func normalizeSeparators(_ text: String) -> String {
        guard text.contains(",") else { return text }

        guard let regex = Self.decimalTokenRegex else {
            return text
        }

        var s = text
        let nsString = s as NSString
        let matches = regex.matches(in: s, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else { return s }

        let isSystemCommaDecimal = Locale.current.decimalSeparator == ","

        for match in matches.reversed() {
            let tokenRange = match.range
            guard let swiftRange = Range(tokenRange, in: s) else { continue }
            let token = String(s[swiftRange])
            guard token.contains(",") else { continue }

            let normalizedToken: String
            if token.contains(".") {
                if let lastDot = token.lastIndex(of: "."),
                   let lastComma = token.lastIndex(of: ","),
                   lastDot < lastComma {
                    // Dot precedes comma: European style ("1.250,50" -> "1250.50")
                    var t = token.replacingOccurrences(of: ".", with: "")
                    t = t.replacingOccurrences(of: ",", with: ".")
                    normalizedToken = t
                } else {
                    // Comma precedes dot: US style ("1,250.50" -> "1250.50")
                    normalizedToken = token.replacingOccurrences(of: ",", with: "")
                }
            } else {
                let parts = token.split(separator: ",")
                if parts.count > 2 {
                    normalizedToken = token.replacingOccurrences(of: ",", with: "")
                } else if parts.count == 2 {
                    let intPart = parts[0]
                    let fracPart = parts[1]
                    // Exactly 3 fractional digits after a non-zero integer is a thousands separator
                    // ("1,250") unless the system uses a comma decimal; otherwise a decimal ("12,5").
                    if fracPart.count != 3 || intPart == "0" || isSystemCommaDecimal {
                        normalizedToken = "\(intPart).\(fracPart)"
                    } else {
                        normalizedToken = token.replacingOccurrences(of: ",", with: "")
                    }
                } else {
                    normalizedToken = token.replacingOccurrences(of: ",", with: ".")
                }
            }

            s.replaceSubrange(swiftRange, with: normalizedToken)
        }

        return s
    }

    private func containsMathIntent(_ text: String) -> Bool {
        let operators = CharacterSet(charactersIn: "+-*/%^()")
        return text.unicodeScalars.contains { operators.contains($0) }
    }

    private func evaluateExpression(_ sanitized: String) -> Double? {
        return MathEvaluator.evaluate(sanitized)
    }
    
    private func formatResult(_ value: Double) -> String {
        if value.isInfinite || value.isNaN {
            return ""
        }
        if value.truncatingRemainder(dividingBy: 1) == 0 && abs(value) < 1e15 {
            return String(format: "%.0f", value)
        } else {
            var result = String(format: "%.6f", value)
            while result.contains(".") && result.hasSuffix("0") {
                result.removeLast()
            }
            if result.hasSuffix(".") {
                result.removeLast()
            }
            return result
        }
    }
}
