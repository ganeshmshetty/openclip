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
        var preDepth = 0
        var rowHasCell = false
        var i = 0

        func appendScalar(_ scalar: Unicode.Scalar) {
            if preDepth > 0 {
                pendingSpace = false
                output.unicodeScalars.append(scalar)
                return
            }
            if isHTMLSpace(scalar) {
                pendingSpace = true
                return
            }
            if pendingSpace {
                if let last = output.unicodeScalars.last, last != "\n", last != " ", last != "\t" {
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

        func appendCellSeparator() {
            pendingSpace = false
            guard !output.isEmpty, output.unicodeScalars.last != "\n" else { return }
            output.append("\t")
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
                } else if tag == "pre" {
                    if isClosing {
                        if preDepth > 0 { preDepth -= 1 }
                        appendBlockBoundary()
                    } else {
                        appendBlockBoundary()
                        preDepth += 1
                    }
                } else if tag == "td" || tag == "th" {
                    if !isClosing {
                        if rowHasCell {
                            appendCellSeparator()
                        } else {
                            rowHasCell = true
                        }
                    }
                } else if htmlBlockTags.contains(tag) {
                    if tag == "table" || tag == "tr" {
                        rowHasCell = false
                    }
                    appendBlockBoundary()
                }
                i = j + 1
            } else if scalar == "&" {
                var j = i + 1
                let limit = min(scalars.count, i + 64)
                while j < limit, scalars[j] != ";", scalars[j] != "&", scalars[j] != "<", !isHTMLSpace(scalars[j]) {
                    j += 1
                }
                if j < scalars.count, scalars[j] == ";", j > i + 1 {
                    let entity = scalarString(scalars[(i + 1)..<j])
                    if let decoded = decodeHTMLEntity(entity) {
                        for decodedScalar in decoded.unicodeScalars { appendScalar(decodedScalar) }
                        i = j + 1
                        continue
                    }
                    if isHTMLEntityCandidate(entity) {
                        return nil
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
        var codepage = 1252
        var fallbackCounts: [Int] = []
        var fallbackCount = 1
        var pendingHighSurrogate: UInt16?
        var i = 0

        func appendScalar(_ scalar: Unicode.Scalar) {
            output.append(contentsOf: String(scalar).utf8)
        }

        while i < bytes.count {
            let byte = bytes[i]
            if byte == 0x0A || byte == 0x0D {
                i += 1
                continue
            }
            if pendingHighSurrogate != nil {
                guard byte == 0x5C, i + 1 < bytes.count, bytes[i + 1] == 0x75 else { return nil }
            }
            switch byte {
            case 0x7B:
                if let end = rtfSkippableGroupEnd(bytes, at: i) {
                    i = end
                } else {
                    fallbackCounts.append(fallbackCount)
                    i += 1
                }
            case 0x7D:
                if let previous = fallbackCounts.popLast() {
                    fallbackCount = previous
                }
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
                    guard let scalar = rtfScalar(for: (high << 4) | low, codepage: codepage) else {
                        return nil
                    }
                    appendScalar(scalar)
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
                    case "tab":
                        output.append(0x09)
                    case "uc":
                        fallbackCount = max(0, parameter ?? 1)
                    case "ansicpg":
                        guard let parameter, rtfEncoding(for: parameter) != nil else { return nil }
                        codepage = parameter
                    case "u":
                        if let parameter {
                            guard parameter >= -32768, parameter <= 65535 else { return nil }
                            let codeUnit = parameter < 0 ? parameter + 65536 : parameter
                            guard codeUnit >= 0, codeUnit <= 65535 else { return nil }
                            let unit = UInt16(codeUnit)
                            j = skipRTFFallbackCharacters(bytes, from: j, count: fallbackCount)
                            if let high = pendingHighSurrogate {
                                guard unit >= 0xDC00, unit <= 0xDFFF else { return nil }
                                let scalarValue = 0x10000
                                    + ((UInt32(high) - 0xD800) << 10)
                                    + (UInt32(unit) - 0xDC00)
                                guard let scalar = UnicodeScalar(scalarValue) else { return nil }
                                appendScalar(scalar)
                                pendingHighSurrogate = nil
                            } else if unit >= 0xD800, unit <= 0xDBFF {
                                pendingHighSurrogate = unit
                            } else if unit >= 0xDC00, unit <= 0xDFFF {
                                return nil
                            } else {
                                guard let scalar = UnicodeScalar(UInt32(unit)) else { return nil }
                                appendScalar(scalar)
                            }
                        }
                    default:
                        break
                    }
                    i = j
                } else {
                    switch next {
                    case 0x7E:
                        if let scalar = UnicodeScalar(0x00A0) {
                            appendScalar(scalar)
                        }
                    case 0x5F:
                        output.append(0x2D)
                    default:
                        break
                    }
                    i += 2
                }
            default:
                guard let scalar = rtfScalar(for: byte, codepage: codepage) else { return nil }
                appendScalar(scalar)
                i += 1
            }
        }
        guard pendingHighSurrogate == nil else { return nil }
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

    private static func scalarString(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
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

    private static let htmlNamedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}", "iexcl": "\u{00A1}", "cent": "\u{00A2}", "pound": "\u{00A3}",
        "curren": "\u{00A4}", "yen": "\u{00A5}", "brvbar": "\u{00A6}", "sect": "\u{00A7}",
        "uml": "\u{00A8}", "copy": "\u{00A9}", "ordf": "\u{00AA}", "laquo": "\u{00AB}",
        "not": "\u{00AC}", "shy": "\u{00AD}", "reg": "\u{00AE}", "macr": "\u{00AF}",
        "deg": "\u{00B0}", "plusmn": "\u{00B1}", "sup2": "\u{00B2}", "sup3": "\u{00B3}",
        "acute": "\u{00B4}", "micro": "\u{00B5}", "para": "\u{00B6}", "middot": "\u{00B7}",
        "cedil": "\u{00B8}", "sup1": "\u{00B9}", "ordm": "\u{00BA}", "raquo": "\u{00BB}",
        "frac14": "\u{00BC}", "frac12": "\u{00BD}", "frac34": "\u{00BE}", "iquest": "\u{00BF}",
        "Agrave": "\u{00C0}", "Aacute": "\u{00C1}", "Acirc": "\u{00C2}", "Atilde": "\u{00C3}",
        "Auml": "\u{00C4}", "Aring": "\u{00C5}", "AElig": "\u{00C6}", "Ccedil": "\u{00C7}",
        "Egrave": "\u{00C8}", "Eacute": "\u{00C9}", "Ecirc": "\u{00CA}", "Euml": "\u{00CB}",
        "Igrave": "\u{00CC}", "Iacute": "\u{00CD}", "Icirc": "\u{00CE}", "Iuml": "\u{00CF}",
        "ETH": "\u{00D0}", "Ntilde": "\u{00D1}", "Ograve": "\u{00D2}", "Oacute": "\u{00D3}",
        "Ocirc": "\u{00D4}", "Otilde": "\u{00D5}", "Ouml": "\u{00D6}", "times": "\u{00D7}",
        "Oslash": "\u{00D8}", "Ugrave": "\u{00D9}", "Uacute": "\u{00DA}", "Ucirc": "\u{00DB}",
        "Uuml": "\u{00DC}", "Yacute": "\u{00DD}", "THORN": "\u{00DE}", "szlig": "\u{00DF}",
        "agrave": "\u{00E0}", "aacute": "\u{00E1}", "acirc": "\u{00E2}", "atilde": "\u{00E3}",
        "auml": "\u{00E4}", "aring": "\u{00E5}", "aelig": "\u{00E6}", "ccedil": "\u{00E7}",
        "egrave": "\u{00E8}", "eacute": "\u{00E9}", "ecirc": "\u{00EA}", "euml": "\u{00EB}",
        "igrave": "\u{00EC}", "iacute": "\u{00ED}", "icirc": "\u{00EE}", "iuml": "\u{00EF}",
        "eth": "\u{00F0}", "ntilde": "\u{00F1}", "ograve": "\u{00F2}", "oacute": "\u{00F3}",
        "ocirc": "\u{00F4}", "otilde": "\u{00F5}", "ouml": "\u{00F6}", "divide": "\u{00F7}",
        "oslash": "\u{00F8}", "ugrave": "\u{00F9}", "uacute": "\u{00FA}", "ucirc": "\u{00FB}",
        "uuml": "\u{00FC}", "yacute": "\u{00FD}", "thorn": "\u{00FE}", "yuml": "\u{00FF}",
        "OElig": "\u{0152}", "oelig": "\u{0153}", "Scaron": "\u{0160}", "scaron": "\u{0161}",
        "Yuml": "\u{0178}", "fnof": "\u{0192}", "circ": "\u{02C6}", "tilde": "\u{02DC}",
        "Zcaron": "\u{017D}", "zcaron": "\u{017E}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}",
        "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}",
        "ndash": "\u{2013}", "mdash": "\u{2014}", "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "sbquo": "\u{201A}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}",
        "dagger": "\u{2020}", "Dagger": "\u{2021}", "bull": "\u{2022}", "hellip": "\u{2026}",
        "permil": "\u{2030}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}", "euro": "\u{20AC}",
        "trade": "\u{2122}",
        "larr": "\u{2190}", "uarr": "\u{2191}", "rarr": "\u{2192}", "darr": "\u{2193}",
        "harr": "\u{2194}", "minus": "\u{2212}", "lowast": "\u{2217}", "radic": "\u{221A}",
        "infin": "\u{221E}", "ne": "\u{2260}", "le": "\u{2264}", "ge": "\u{2265}",
        "sdot": "\u{22C5}", "part": "\u{2202}", "nabla": "\u{2207}", "isin": "\u{2208}",
        "notin": "\u{2209}", "ni": "\u{220B}", "prod": "\u{220F}", "sum": "\u{2211}",
        "spades": "\u{2660}", "clubs": "\u{2663}", "hearts": "\u{2665}", "diams": "\u{2666}",
        "AMP": "&", "LT": "<", "GT": ">", "QUOT": "\"", "COPY": "\u{00A9}",
        "REG": "\u{00AE}", "TRADE": "\u{2122}"
    ]

    private static func decodeHTMLEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#") {
            let payload = entity.dropFirst()
            let value: UInt32?
            if payload.hasPrefix("x") || payload.hasPrefix("X") {
                let digits = payload.dropFirst()
                guard !digits.isEmpty, digits.allSatisfy(isASCIIHexDigitCharacter) else { return nil }
                value = UInt32(digits, radix: 16)
            } else {
                guard !payload.isEmpty, payload.allSatisfy(isASCIIDigitCharacter) else { return nil }
                value = UInt32(payload, radix: 10)
            }
            guard let value, let scalar = UnicodeScalar(value) else { return nil }
            return String(scalar)
        }
        return htmlNamedEntities[entity]
    }

    private static func isHTMLEntityCandidate(_ entity: String) -> Bool {
        guard let first = entity.unicodeScalars.first else { return false }
        if first == "#" { return true }
        return entity.unicodeScalars.allSatisfy(isASCIIAlphanumeric)
    }

    private static func isASCIIDigitCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        return scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isASCIIHexDigitCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first,
              scalar.value <= 0x7F else { return false }
        return hexNibble(UInt8(scalar.value)) != nil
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

    private static func rtfEncoding(for codepage: Int) -> String.Encoding? {
        switch codepage {
        case 1250: return .windowsCP1250
        case 1251: return .windowsCP1251
        case 1252: return .windowsCP1252
        case 1253: return .windowsCP1253
        case 1254: return .windowsCP1254
        default: return nil
        }
    }

    private static func rtfScalar(for byte: UInt8, codepage: Int) -> Unicode.Scalar? {
        guard let encoding = rtfEncoding(for: codepage) else { return nil }
        if let decoded = String(bytes: [byte], encoding: encoding),
           decoded.unicodeScalars.count == 1,
           let scalar = decoded.unicodeScalars.first {
            return scalar
        }
        return UnicodeScalar(UInt32(byte))
    }

    private static func skipRTFFallbackCharacters(_ bytes: [UInt8], from start: Int, count: Int) -> Int {
        var j = start
        var remaining = max(0, count)
        while remaining > 0, j < bytes.count {
            let byte = bytes[j]
            if byte == 0x0A || byte == 0x0D {
                j += 1
                continue
            }
            if byte == 0x7B || byte == 0x7D {
                break
            }
            if byte == 0x5C {
                guard j + 1 < bytes.count else {
                    j += 1
                    break
                }
                let next = bytes[j + 1]
                if next == 0x27 {
                    if j + 3 < bytes.count,
                       hexNibble(bytes[j + 2]) != nil,
                       hexNibble(bytes[j + 3]) != nil {
                        j += 4
                    } else {
                        j = min(j + 2, bytes.count)
                    }
                } else if isASCIIAlpha(next) {
                    var k = j + 1
                    while k < bytes.count, isASCIIAlpha(bytes[k]) { k += 1 }
                    if k < bytes.count, bytes[k] == 0x2D { k += 1 }
                    while k < bytes.count, isASCIIDigit(bytes[k]) { k += 1 }
                    if k < bytes.count, bytes[k] == 0x20 { k += 1 }
                    j = k
                } else {
                    j += 2
                }
            } else {
                j += 1
            }
            remaining -= 1
        }
        return j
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
