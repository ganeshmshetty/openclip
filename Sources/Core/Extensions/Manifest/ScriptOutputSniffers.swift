// ScriptOutputSniffers.swift
// OpenClip
//
// Heuristics for legacy extensions that declare no `output` contract in their manifest.
import Foundation

public enum ScriptOutputSniffers {
    private static let jsArrowExpressionRegex = try! NSRegularExpression(
        pattern: #"(?:(?:var|let|const)\s+)?(?:action|main)\s*=\s*(?:async\s*)?(?:\([^)]*\)|[a-zA-Z0-9_]+)\s*=>\s*([^{\s\n;][^;\n]*)"#
    )
    private static let jsNonTextArrowResultRegex = try! NSRegularExpression(
        pattern: #"=>\s*(?:undefined|null|true|false)\b"#
    )
    private static let jsEntryHeaderRegex = try! NSRegularExpression(
        pattern: #"(?:(?:async\s+)?function\s+(?:action|main)\s*\([^)]*\)|(?:(?:var|let|const)\s+)?(?:action|main)\s*=\s*(?:async\s*)?(?:function\s*\([^)]*\)|\([^)]*\)\s*=>|[a-zA-Z0-9_]+\s*=>))\s*\{"#
    )
    private static let jsReturnTextRegex = try! NSRegularExpression(
        pattern: #"return\s+(?!(?:true|false|undefined|null)\b)[^;}\s]"#
    )
    private static let appleScriptExplicitReturnRegex = try! NSRegularExpression(
        pattern: #"return\s+(?!\s*["']["']|missing value\b)\S+"#
    )
    private static let shellGUIRunnerRegex = try! NSRegularExpression(
        pattern: #"(?:swift\s+|main\.swift|largetype)"#
    )
    private static let stdoutProducerRegexes: [NSRegularExpression] = [
        #"echo\s"#,
        #"printf\s"#,
        #"cat\s"#,
        #"cat$"#,
        #"\|\s*implode"#,
        #"type:\"copy\""#
    ].map { try! NSRegularExpression(pattern: $0) }

    private static func firstMatchRange(of regex: NSRegularExpression, in text: String) -> Range<String.Index>? {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: fullRange) else { return nil }
        return Range(match.range, in: text)
    }

    private static func containsMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: fullRange) != nil
    }

    public static func jsProducesText(code: String) -> Bool {
        // 1. Arrow function with expression body.
        if let match = firstMatchRange(of: jsArrowExpressionRegex, in: code) {
            let matchedStr = String(code[match])
            // Non-text literals (void/undefined/null/boolean) are not text.
            return !containsMatch(jsNonTextArrowResultRegex, in: matchedStr)
        }

        // 2. Action/main entry function with block body.
        if let match = firstMatchRange(of: jsEntryHeaderRegex, in: code) {
            let openBraceIndex = code.index(before: match.upperBound)
            if let body = extractBracedBlock(from: code, openBrace: openBraceIndex) {
                return bodyHasReturnText(body)
            }
        }

        // Fallback: no action/main entry found, scan the whole script.
        return bodyHasReturnText(code)
    }

    private static func bodyHasReturnText(_ body: String) -> Bool {
        containsMatch(jsReturnTextRegex, in: body)
    }

    private static func extractBracedBlock(from text: String, openBrace: String.Index) -> String? {
        guard openBrace < text.endIndex, text[openBrace] == "{" else { return nil }
        var depth = 0
        var currentIndex = openBrace
        var quote: Character?
        var inLineComment = false
        var inBlockComment = false
        var inRegex = false
        var inRegexClass = false
        var escaped = false
        var lastSignificant: Character?

        let regexPredecessors: Set<Character> = ["=", "(", ",", ":", "[", "!", "&", "|", "?", ";", "{", "}", "~", "^", "+", "-", "*", "%", "<", ">"]

        while currentIndex < text.endIndex {
            let char = text[currentIndex]
            let nextIndex = text.index(after: currentIndex)

            if inLineComment {
                if char == "\n" || char == "\r" {
                    inLineComment = false
                }
                currentIndex = nextIndex
                continue
            }

            if inBlockComment {
                if char == "*", nextIndex < text.endIndex, text[nextIndex] == "/" {
                    inBlockComment = false
                    currentIndex = text.index(after: nextIndex)
                    continue
                }
                currentIndex = nextIndex
                continue
            }

            if inRegex {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "[" {
                    inRegexClass = true
                } else if char == "]" && inRegexClass {
                    inRegexClass = false
                } else if char == "/" && !inRegexClass {
                    inRegex = false
                    lastSignificant = "/"
                } else if char == "\n" || char == "\r" {
                    inRegex = false
                    inRegexClass = false
                }
                currentIndex = nextIndex
                continue
            }

            if let activeQuote = quote {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == activeQuote {
                    quote = nil
                    lastSignificant = activeQuote
                }
                currentIndex = nextIndex
                continue
            }

            if char == "/" && nextIndex < text.endIndex {
                let nextChar = text[nextIndex]
                if nextChar == "/" {
                    inLineComment = true
                    currentIndex = text.index(after: nextIndex)
                    continue
                }
                if nextChar == "*" {
                    inBlockComment = true
                    currentIndex = text.index(after: nextIndex)
                    continue
                }
                if let prev = lastSignificant, regexPredecessors.contains(prev) {
                    inRegex = true
                    inRegexClass = false
                    currentIndex = nextIndex
                    continue
                }
            }

            if char == "\"" || char == "'" || char == "`" {
                quote = char
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    return String(text[openBrace...currentIndex])
                }
            }

            if !char.isWhitespace {
                lastSignificant = char
            }
            currentIndex = nextIndex
        }
        return String(text[openBrace...])
    }

    public static func appleScriptProducesText(code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }

        // Explicit non-empty return counts regardless of side-effects.
        let hasExplicitReturn = containsMatch(appleScriptExplicitReturnRegex, in: trimmed)
        if hasExplicitReturn {
            return true
        }

        if trimmed.contains("return \"\"") || trimmed.contains("return ''") || trimmed.contains("return missing value") {
            return false
        }

        if trimmed.hasPrefix("say ") { return false }
        if trimmed.contains("tell application \"System Events\"") && trimmed.contains("keystroke") {
            return false
        }
        if trimmed.contains("do shell script") && trimmed.contains("main.sh") {
            return false
        }
        return true
    }

    public static func shellProducesText(code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }

        // QuickLook previews print nothing unless stdout is produced.
        if let qlRange = trimmed.range(of: "qlmanage") {
            let after = String(trimmed[qlRange.upperBound...])
            if !hasStdoutProducer(after) && !hasStdoutProducer(trimmed) {
                return false
            }
        }

        // Backgrounded with stdout sent to /dev/null.
        if (trimmed.contains(">/dev/null") || trimmed.contains("> /dev/null")) && trimmed.contains("&") {
            if !hasStdoutProducer(trimmed) {
                return false
            }
        }

        // GUI runners (swift, largetype) print nothing to stdout.
        if let guiRange = firstMatchRange(of: shellGUIRunnerRegex, in: trimmed) {
            let after = String(trimmed[guiRange.upperBound...])
            if !hasStdoutProducer(after) && !hasStdoutProducer(trimmed) {
                return false
            }
        }

        if trimmed.contains("| open ") || trimmed.contains("| /usr/bin/open ") {
            return false
        }

        if trimmed.contains("open -a ") || trimmed.contains("open -f ") || trimmed.contains("open -g ") {
            if !hasStdoutProducer(trimmed) {
                return false
            }
        }

        // Toast-only JSON effects (e.g. Harper) print nothing.
        if trimmed.contains("{\"type\":\"toast\"") || trimmed.contains("{type:\"toast\"") {
            if !trimmed.contains("| implode") && !trimmed.contains("type:\"copy\"") {
                return false
            }
        }

        return true
    }

    private static func hasStdoutProducer(_ text: String) -> Bool {
        stdoutProducerRegexes.contains { containsMatch($0, in: text) }
    }
}
