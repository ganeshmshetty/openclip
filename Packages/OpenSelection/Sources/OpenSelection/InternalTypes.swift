// InternalTypes.swift
// OpenSelection
//
// Internal/package domain types bridging SelectionCenter configuration,
// capture strategies, layout normalization, and OpenSelectionCore public models.
package import AppKit
package import CoreGraphics
package import Foundation
package import OpenSelectionCore

extension TargetApp {
    package init(_ app: NSRunningApplication?) {
        self.init(
            bundleID: app?.bundleIdentifier,
            name: app?.localizedName,
            pid: app?.processIdentifier,
            executablePath: app?.executableURL?.path
        )
    }
}

package enum InternalStrategy: String, Sendable, Codable, Equatable, CaseIterable {
    case axTextControl = "ax-text-control"
    case axWebArea = "ax-web-area"
    case browserScript = "browser-script"
    case menuCopy = "menu-copy"
    case keyboardCopy = "keyboard-copy"
    case officeScript = "office-script"

    package var cascadeStage: CascadeStage? {
        switch self {
        case .axTextControl: .axText
        case .axWebArea: .axWeb
        case .officeScript: .officeScript
        case .menuCopy: .menuCopy
        case .keyboardCopy: .keyboardCopy
        case .browserScript: nil
        }
    }

    package var captureSource: CaptureSource {
        switch self {
        case .axTextControl, .axWebArea: .accessibility
        case .menuCopy, .keyboardCopy: .copy
        case .officeScript, .browserScript: .script
        }
    }
}

package enum InternalReadStatus: String, Sendable, Codable, Equatable {
    case selection
    case noSelection
    case targetChanged
    case timedOut
    case copyBlocked
    case cancelled
    case clipboardFallback
    case policyBlocked
    case busy
    case failed
    case tooLarge
    case overlayActive
    case pasteboardDenied
    case slowPasteboard
    case copyEvidenceMissing

    package func toNonSelectionOutcome() -> CaptureOutcome {
        switch self {
        case .selection, .clipboardFallback, .noSelection:
            return .empty
        case .policyBlocked:
            return .blocked(.ruleDisabled)
        case .overlayActive:
            return .blocked(.overlayActive)
        case .pasteboardDenied:
            return .blocked(.pasteboardDenied)
        case .slowPasteboard:
            return .blocked(.slowPasteboard)
        case .copyEvidenceMissing:
            return .blocked(.copyEvidenceMissing)
        case .copyBlocked:
            return .blocked(.copyBlocked)
        case .targetChanged:
            return .failed(.targetChanged)
        case .timedOut:
            return .failed(.timedOut)
        case .busy:
            return .failed(.busy)
        case .cancelled:
            return .failed(.cancelled)
        case .tooLarge:
            return .failed(.tooLarge)
        case .failed:
            return .failed(.internalError)
        }
    }
}

package struct InternalConfiguration: @unchecked Sendable, Equatable {
    package var axReadTimeout: TimeInterval
    package var axMaxConcurrentInspects: Int
    package var pasteboardCopyTimeout: TimeInterval
    package var multiProcessCopyTimeout: TimeInterval
    package var lateCopyGrace: TimeInterval
    package var webAreaSettleInterval: TimeInterval
    package var webAreaSettleMaxRetries: Int
    package var evidenceSettleInterval: TimeInterval
    package var evidenceSettleMaxRetries: Int
    package var pasteboard: NSPasteboard
    package var transientMarkers: Bool
    package var restoreDelay: TimeInterval
    package var copyVirtualKey: CGKeyCode
    package var ancestorWalkDepth: Int
    package var officeScriptTimeout: TimeInterval
    package var pasteVirtualKey: CGKeyCode
    package var pasteProbeTimeout: TimeInterval
    package var pasteProbeMaxConcurrent: Int
    package var maxTextLength: Int
    package var excludedBundleIDs: Set<String>

    package init(
        axReadTimeout: TimeInterval = 0.5,
        axMaxConcurrentInspects: Int = 4,
        pasteboardCopyTimeout: TimeInterval = 0.25,
        multiProcessCopyTimeout: TimeInterval = 0.4,
        lateCopyGrace: TimeInterval = 0.25,
        webAreaSettleInterval: TimeInterval = 0.05,
        webAreaSettleMaxRetries: Int = 6,
        evidenceSettleInterval: TimeInterval = 0.05,
        evidenceSettleMaxRetries: Int = 2,
        pasteboard: NSPasteboard = .general,
        transientMarkers: Bool = true,
        restoreDelay: TimeInterval = 0.25,
        copyVirtualKey: CGKeyCode = 0x08,
        ancestorWalkDepth: Int = 25,
        officeScriptTimeout: TimeInterval = 0.25,
        pasteVirtualKey: CGKeyCode = 0x09,
        pasteProbeTimeout: TimeInterval = 0.4,
        pasteProbeMaxConcurrent: Int = 4,
        maxTextLength: Int = 10_485_760,
        excludedBundleIDs: Set<String> = AppRules.defaultExcludedBundleIDs
    ) {
        self.axReadTimeout = axReadTimeout
        self.axMaxConcurrentInspects = axMaxConcurrentInspects
        self.pasteboardCopyTimeout = pasteboardCopyTimeout
        self.multiProcessCopyTimeout = multiProcessCopyTimeout
        self.lateCopyGrace = lateCopyGrace
        self.webAreaSettleInterval = webAreaSettleInterval
        self.webAreaSettleMaxRetries = webAreaSettleMaxRetries
        self.evidenceSettleInterval = evidenceSettleInterval
        self.evidenceSettleMaxRetries = evidenceSettleMaxRetries
        self.pasteboard = pasteboard
        self.transientMarkers = transientMarkers
        self.restoreDelay = restoreDelay
        self.copyVirtualKey = copyVirtualKey
        self.ancestorWalkDepth = ancestorWalkDepth
        self.officeScriptTimeout = officeScriptTimeout
        self.pasteVirtualKey = pasteVirtualKey
        self.pasteProbeTimeout = pasteProbeTimeout
        self.pasteProbeMaxConcurrent = pasteProbeMaxConcurrent
        self.maxTextLength = maxTextLength
        self.excludedBundleIDs = excludedBundleIDs
    }

    package static let `default` = InternalConfiguration()
}

package struct CapturedSelection: Sendable, Equatable {
    package let text: String
    package let bounds: CGRect?
    package let html: String?
    package let rtfData: Data?
    package let flavors: [PasteboardFlavor]
    package let strategy: InternalStrategy
    package let isEditable: Bool

    package init(
        text: String,
        bounds: CGRect? = nil,
        html: String? = nil,
        rtfData: Data? = nil,
        flavors: [PasteboardFlavor] = [],
        strategy: InternalStrategy = .axTextControl,
        isEditable: Bool = false
    ) {
        self.text = text
        self.bounds = bounds
        self.html = html
        self.rtfData = rtfData
        self.flavors = flavors
        self.strategy = strategy
        self.isEditable = isEditable
    }

    func normalizedText() -> String {
        if text.contains("\n") || text.contains("\r") {
            return text
        }
        if let html, !html.isEmpty, Self.htmlIndicatesLineBreaks(html),
           let extracted = Self.plainText(fromHTML: html),
           !extracted.isEmpty, extracted.contains("\n") {
            return extracted
        }
        if let rtfData, !rtfData.isEmpty, Self.rtfContainsParagraphBreak(rtfData),
           let extracted = Self.plainText(fromRTFData: rtfData),
           !extracted.isEmpty, extracted.contains("\n") {
            return extracted
        }
        return text
    }

    func toSelection(
        app: TargetApp,
        formats: ContentFormats,
        isEditable: Bool? = nil
    ) -> Selection {
        let finalText = normalizedText()
        let includeHTML = formats.contains(.html)
        let includeRTF = formats.contains(.rtf)
        let includeFlavors = formats.contains(.rawFlavors)

        let rich: RichText?
        if includeHTML || includeRTF || includeFlavors {
            let outHTML = includeHTML ? html : nil
            let outRTF = includeRTF ? rtfData : nil
            let outFlavors = includeFlavors ? flavors : []
            if outHTML != nil || outRTF != nil || !outFlavors.isEmpty {
                rich = RichText(html: outHTML, rtf: outRTF, flavors: outFlavors)
            } else {
                rich = nil
            }
        } else {
            rich = nil
        }

        return Selection(
            text: finalText,
            bounds: bounds,
            app: app,
            rich: rich,
            source: strategy.captureSource,
            isEditable: isEditable ?? self.isEditable
        )
    }

    private static let htmlBlockTags: Set<String> = [
        "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "pre", "section", "article", "header", "footer",
        "table", "ul", "ol", "dl", "dt", "dd"
    ]

    private static let rtfSkippedDestinations: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "object",
        "header", "footer", "headerl", "headerr", "headerf",
        "footerl", "footerr", "footerf", "listtable", "listoverridetable",
        "revtbl", "rsidtbl", "generator", "xmlnstbl", "themedata",
        "colorschememapping", "latentstyles", "datastore", "filetbl",
        "fldinst", "bkmkstart", "bkmkend", "shp", "shpinst", "nonshppict"
    ]

    static func htmlIndicatesLineBreaks(_ html: String) -> Bool {
        let scalars = Array(html.unicodeScalars)
        var blockCount = 0
        var i = 0
        while i < scalars.count {
            guard scalars[i] == "<" else {
                i += 1
                continue
            }
            var j = i + 1
            if j < scalars.count, scalars[j] == "/" || scalars[j] == "!" || scalars[j] == "?" {
                i = j + 1
                continue
            }
            while j < scalars.count, isHTMLSpace(scalars[j]) { j += 1 }
            let nameStart = j
            while j < scalars.count, isASCIIAlphanumeric(scalars[j]) { j += 1 }
            guard j > nameStart else {
                i += 1
                continue
            }
            if j < scalars.count {
                let boundary = scalars[j]
                guard isHTMLSpace(boundary) || boundary == ">" || boundary == "/" else {
                    i = j
                    continue
                }
            }
            let tag = lowercaseASCII(scalars[nameStart..<j])
            if tag == "br" { return true }
            if htmlBlockTags.contains(tag) {
                blockCount += 1
                if blockCount >= 2 { return true }
            }
            i = j
        }
        return false
    }

    static func rtfContainsParagraphBreak(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        var i = 0
        while i < bytes.count {
            guard bytes[i] == 0x5C, i + 1 < bytes.count else {
                i += 1
                continue
            }
            let next = bytes[i + 1]
            if next == 0x5C || next == 0x7B || next == 0x7D {
                i += 2
            } else if next == 0x27 {
                i += 4
            } else if isASCIIAlpha(next) {
                var j = i + 1
                while j < bytes.count, isASCIIAlpha(bytes[j]) { j += 1 }
                let word = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                if word == "par" || word == "line" { return true }
                if j < bytes.count, bytes[j] == 0x2D { j += 1 }
                while j < bytes.count, isASCIIDigit(bytes[j]) { j += 1 }
                i = j
            } else {
                i += 2
            }
        }
        return false
    }

    static func plainText(fromHTML html: String) -> String? {
        let scalars = Array(html.unicodeScalars)
        var output = String()
        output.reserveCapacity(html.utf8.count)
        var pendingSpace = false
        var i = 0

        func appendScalar(_ scalar: Unicode.Scalar) {
            if isHTMLSpace(scalar) {
                pendingSpace = true
                return
            }
            if pendingSpace {
                if let last = output.unicodeScalars.last, last != "\n", last != " " {
                    output.unicodeScalars.append(" ")
                }
                pendingSpace = false
            }
            output.unicodeScalars.append(scalar)
        }

        func appendBlockBoundary() {
            pendingSpace = false
            guard !output.isEmpty, output.unicodeScalars.last != "\n" else { return }
            output.append("\n")
        }

        while i < scalars.count {
            let scalar = scalars[i]
            if scalar == "<" {
                if matchesASCII(scalars, at: i, "<!--") {
                    i = skipHTMLComment(scalars, from: i + 4)
                    continue
                }
                var j = i + 1
                var quote: Unicode.Scalar?
                while j < scalars.count {
                    let c = scalars[j]
                    if let activeQuote = quote {
                        if c == activeQuote { quote = nil }
                    } else if c == "\"" || c == "'" {
                        quote = c
                    } else if c == ">" {
                        break
                    }
                    j += 1
                }
                guard j < scalars.count else {
                    appendScalar(scalar)
                    i += 1
                    continue
                }
                var k = i + 1
                while k < j, isHTMLSpace(scalars[k]) { k += 1 }
                var isClosing = false
                if k < j, scalars[k] == "/" {
                    isClosing = true
                    k += 1
                }
                let nameStart = k
                while k < j, isASCIIAlphanumeric(scalars[k]) || scalars[k] == "-" || scalars[k] == ":" {
                    k += 1
                }
                let tag = lowercaseASCII(scalars[nameStart..<k])
                if !isClosing && (tag == "script" || tag == "style") {
                    i = skipHTMLElement(scalars, from: j + 1, tag: tag)
                    continue
                }

                if tag == "br" {
                    if !output.isEmpty {
                        pendingSpace = false
                        output.append("\n")
                    }
                } else if htmlBlockTags.contains(tag) {
                    appendBlockBoundary()
                }
                i = j + 1
            } else if scalar == "&" {
                var j = i + 1
                let limit = min(scalars.count, i + 16)
                while j < limit, scalars[j] != ";", scalars[j] != "&", scalars[j] != "<", !isHTMLSpace(scalars[j]) {
                    j += 1
                }
                if j < scalars.count, scalars[j] == ";" {
                    let entity = lowercaseASCII(scalars[(i + 1)..<j])
                    if let decoded = decodeHTMLEntity(entity) {
                        for decodedScalar in decoded.unicodeScalars { appendScalar(decodedScalar) }
                        i = j + 1
                        continue
                    }
                }
                appendScalar(scalar)
                i += 1
            } else {
                appendScalar(scalar)
                i += 1
            }
        }

        let extracted = output.trimmingCharacters(in: TextSanitizer.invisibleCharacterSet)
        return extracted.isEmpty ? nil : extracted
    }

    static func plainText(fromRTFData data: Data) -> String? {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count / 2)
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            switch byte {
            case 0x7B:
                if let end = rtfSkippableGroupEnd(bytes, at: i) {
                    i = end
                } else {
                    i += 1
                }
            case 0x7D:
                i += 1
            case 0x5C:
                guard i + 1 < bytes.count else {
                    i += 1
                    continue
                }
                let next = bytes[i + 1]
                if next == 0x5C || next == 0x7B || next == 0x7D {
                    output.append(next)
                    i += 2
                } else if next == 0x27 {
                    guard i + 3 < bytes.count,
                          let high = hexNibble(bytes[i + 2]),
                          let low = hexNibble(bytes[i + 3]) else {
                        i += 2
                        continue
                    }
                    appendRTFByte((high << 4) | low, to: &output)
                    i += 4
                } else if isASCIIAlpha(next) {
                    var j = i + 1
                    while j < bytes.count, isASCIIAlpha(bytes[j]) { j += 1 }
                    let word = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                    var sign = 1
                    if j < bytes.count, bytes[j] == 0x2D {
                        sign = -1
                        j += 1
                    }
                    let digitStart = j
                    while j < bytes.count, isASCIIDigit(bytes[j]) { j += 1 }
                    let parameter = j > digitStart
                        ? Int(String(decoding: bytes[digitStart..<j], as: UTF8.self)).map { $0 * sign }
                        : nil
                    if j < bytes.count, bytes[j] == 0x20 { j += 1 }
                    switch word {
                    case "par", "line":
                        output.append(0x0A)
                    case "u":
                        if let parameter {
                            let codeUnit = parameter < 0 ? parameter + 65536 : parameter
                            if let scalar = UnicodeScalar(UInt32(codeUnit)) {
                                output.append(contentsOf: String(scalar).utf8)
                            }
                            if j < bytes.count, bytes[j] == 0x3F { j += 1 }
                        }
                    case "tab":
                        output.append(0x09)
                    default:
                        break
                    }
                    i = j
                } else {
                    switch next {
                    case 0x7E:
                        if let scalar = UnicodeScalar(0x00A0) {
                            output.append(contentsOf: String(scalar).utf8)
                        }
                    case 0x5F:
                        output.append(0x2D)
                    default:
                        break
                    }
                    i += 2
                }
            case 0x0A, 0x0D:
                i += 1
            default:
                output.append(byte)
                i += 1
            }
        }
        let extracted = String(decoding: output, as: UTF8.self)
            .trimmingCharacters(in: TextSanitizer.invisibleCharacterSet)
        return extracted.isEmpty ? nil : extracted
    }

    private static func isHTMLSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}"
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x30 && value <= 0x39)
            || (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
    }

    private static func lowercaseASCII(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let value = scalar.value
        if value >= 0x41 && value <= 0x5A, let lowered = UnicodeScalar(value + 0x20) {
            return lowered
        }
        return scalar
    }

    private static func lowercaseASCII(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        for scalar in scalars {
            view.append(lowercaseASCII(scalar))
        }
        return String(view)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    private static func matchesASCII(_ scalars: [Unicode.Scalar], at index: Int, _ literal: String) -> Bool {
        let expected = Array(literal.unicodeScalars)
        guard index + expected.count <= scalars.count else { return false }
        for offset in 0..<expected.count where scalars[index + offset] != expected[offset] {
            return false
        }
        return true
    }

    private static func skipHTMLComment(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var i = start
        while i + 2 < scalars.count {
            if scalars[i] == "-", scalars[i + 1] == "-", scalars[i + 2] == ">" {
                return i + 3
            }
            i += 1
        }
        return scalars.count
    }

    private static func skipHTMLElement(_ scalars: [Unicode.Scalar], from start: Int, tag: String) -> Int {
        let tagScalars = Array(tag.unicodeScalars)
        var i = start
        while i + tagScalars.count + 1 < scalars.count {
            if scalars[i] == "<", scalars[i + 1] == "/" {
                var matches = true
                for offset in 0..<tagScalars.count {
                    if i + 2 + offset >= scalars.count
                        || lowercaseASCII(scalars[i + 2 + offset]) != tagScalars[offset] {
                        matches = false
                        break
                    }
                }
                if matches {
                    var j = i + 2 + tagScalars.count
                    while j < scalars.count, scalars[j] != ">" { j += 1 }
                    return min(j + 1, scalars.count)
                }
            }
            i += 1
        }
        return scalars.count
    }

    private static func decodeHTMLEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#") {
            let payload = entity.dropFirst()
            let value: UInt32?
            if payload.hasPrefix("x") || payload.hasPrefix("X") {
                value = UInt32(payload.dropFirst(), radix: 16)
            } else {
                value = UInt32(payload, radix: 10)
            }
            guard let value, let scalar = UnicodeScalar(value) else { return nil }
            return String(scalar)
        }
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        case "ndash": return "\u{2013}"
        case "mdash": return "\u{2014}"
        case "hellip": return "\u{2026}"
        case "copy": return "\u{00A9}"
        case "reg": return "\u{00AE}"
        case "trade": return "\u{2122}"
        case "lsquo": return "\u{2018}"
        case "rsquo": return "\u{2019}"
        case "ldquo": return "\u{201C}"
        case "rdquo": return "\u{201D}"
        case "bull": return "\u{2022}"
        case "middot": return "\u{00B7}"
        case "laquo": return "\u{00AB}"
        case "raquo": return "\u{00BB}"
        case "times": return "\u{00D7}"
        case "divide": return "\u{00F7}"
        case "deg": return "\u{00B0}"
        case "plusmn": return "\u{00B1}"
        case "euro": return "\u{20AC}"
        case "pound": return "\u{00A3}"
        case "yen": return "\u{00A5}"
        case "cent": return "\u{00A2}"
        case "sect": return "\u{00A7}"
        case "para": return "\u{00B6}"
        case "micro": return "\u{00B5}"
        default: return nil
        }
    }

    private static func rtfSkippableGroupEnd(_ bytes: [UInt8], at start: Int) -> Int? {
        var j = start + 1
        while j < bytes.count, bytes[j] == 0x20 || bytes[j] == 0x09 || bytes[j] == 0x0A || bytes[j] == 0x0D {
            j += 1
        }
        guard j < bytes.count, bytes[j] == 0x5C else { return nil }
        j += 1
        guard j < bytes.count else { return nil }
        if bytes[j] == 0x2A {
            return skipBalancedRTFGroup(bytes, from: start)
        }
        let nameStart = j
        while j < bytes.count, isASCIIAlpha(bytes[j]) { j += 1 }
        guard j > nameStart else { return nil }
        let word = String(decoding: bytes[nameStart..<j], as: UTF8.self).lowercased()
        guard rtfSkippedDestinations.contains(word) else { return nil }
        return skipBalancedRTFGroup(bytes, from: start)
    }

    private static func skipBalancedRTFGroup(_ bytes: [UInt8], from start: Int) -> Int {
        var depth = 0
        var i = start
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 0x7B {
                depth += 1
                i += 1
            } else if byte == 0x7D {
                depth -= 1
                i += 1
                if depth == 0 { return i }
            } else if byte == 0x5C {
                guard i + 1 < bytes.count else { return bytes.count }
                i += bytes[i + 1] == 0x27 ? 4 : 2
            } else {
                i += 1
            }
        }
        return bytes.count
    }

    private static func appendRTFByte(_ byte: UInt8, to output: inout [UInt8]) {
        let scalar: UnicodeScalar
        switch byte {
        case 0x80: scalar = "\u{20AC}"
        case 0x82: scalar = "\u{201A}"
        case 0x83: scalar = "\u{0192}"
        case 0x84: scalar = "\u{201E}"
        case 0x85: scalar = "\u{2026}"
        case 0x86: scalar = "\u{2020}"
        case 0x87: scalar = "\u{2021}"
        case 0x88: scalar = "\u{02C6}"
        case 0x89: scalar = "\u{2030}"
        case 0x8A: scalar = "\u{0160}"
        case 0x8B: scalar = "\u{2039}"
        case 0x8C: scalar = "\u{0152}"
        case 0x8E: scalar = "\u{017D}"
        case 0x91: scalar = "\u{2018}"
        case 0x92: scalar = "\u{2019}"
        case 0x93: scalar = "\u{201C}"
        case 0x94: scalar = "\u{201D}"
        case 0x95: scalar = "\u{2022}"
        case 0x96: scalar = "\u{2013}"
        case 0x97: scalar = "\u{2014}"
        case 0x98: scalar = "\u{02DC}"
        case 0x99: scalar = "\u{2122}"
        case 0x9A: scalar = "\u{0161}"
        case 0x9B: scalar = "\u{203A}"
        case 0x9C: scalar = "\u{0153}"
        case 0x9E: scalar = "\u{017E}"
        case 0x9F: scalar = "\u{0178}"
        default: scalar = UnicodeScalar(UInt32(byte)) ?? "\u{FFFD}"
        }
        output.append(contentsOf: String(scalar).utf8)
    }
}

package struct InternalReadResponse: Sendable {
    package let result: CapturedSelection?
    package let isEditable: Bool
    package let traceID: UInt64?
    package let status: InternalReadStatus

    package init(
        result: CapturedSelection? = nil,
        isEditable: Bool = false,
        status: InternalReadStatus,
        traceID: UInt64? = nil
    ) {
        self.traceID = traceID
        self.result = result
        self.isEditable = isEditable
        self.status = status
    }
}

package enum CopyFallbackMode: Sendable, Equatable {
    case disabled
    case automatic
    case explicit
}

internal enum PasteboardPriority: Int, Comparable, Sendable {
    case backgroundCapture = 0
    case userAction = 1

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

package struct InternalReadOptions: Sendable, Equatable {
    package var trigger: TriggerSource
    package var isSelectAll: Bool
    package var copyFallback: CopyFallbackMode
    package var requireCopyEvidence: Bool

    package init(
        trigger: TriggerSource = .programmatic,
        isSelectAll: Bool = false,
        copyFallback: CopyFallbackMode = .automatic,
        requireCopyEvidence: Bool = true
    ) {
        self.trigger = trigger
        self.isSelectAll = isSelectAll
        self.copyFallback = copyFallback
        self.requireCopyEvidence = requireCopyEvidence
    }

    package var allowCopyFallback: Bool {
        copyFallback != .disabled
    }

    package static let `default` = InternalReadOptions()
}
