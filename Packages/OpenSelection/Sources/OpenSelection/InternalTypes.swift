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

    @MainActor
    func normalizedText() -> String {
        if text.contains("\n") || text.contains("\r") {
            return text
        }
        if let html, !html.isEmpty, Self.hasBlockTags(html),
           let extracted = Self.plainText(fromHTML: html), !extracted.isEmpty {
            return extracted
        }
        if let rtfData, !rtfData.isEmpty,
           let extracted = Self.plainText(fromRTFData: rtfData), !extracted.isEmpty {
            return extracted
        }
        return text
    }

    @MainActor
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

    static func hasBlockTags(_ html: String) -> Bool {
        html.range(of: "<(p|br|div|li|tr|h[1-6])[\\s/>]", options: [.regularExpression, .caseInsensitive]) != nil
    }

    @MainActor
    static func plainText(fromHTML html: String) -> String? {
        guard let data = html.data(using: .utf8) else { return nil }
        if let attributed = try? NSAttributedString(
            data: data,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue
            ],
            documentAttributes: nil
        ) {
            let extracted = attributed.string.trimmingCharacters(in: TextSanitizer.invisibleCharacterSet)
            return extracted.isEmpty ? nil : extracted
        }
        return nil
    }

    @MainActor
    static func plainText(fromRTFData data: Data) -> String? {
        guard let attributed = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
        let extracted = attributed.string.trimmingCharacters(in: TextSanitizer.invisibleCharacterSet)
        return extracted.isEmpty ? nil : extracted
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
