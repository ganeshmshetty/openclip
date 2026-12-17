// Selection.swift
// OpenSelectionCore
//
// Pure Sendable selection read payload, rich-content formats, and write replacement payload.
public import CoreGraphics
public import Foundation

public struct ContentFormats: OptionSet, Sendable, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let plainText  = ContentFormats(rawValue: 1 << 0)
    public static let html       = ContentFormats(rawValue: 1 << 1)
    public static let rtf        = ContentFormats(rawValue: 1 << 2)
    public static let rawFlavors = ContentFormats(rawValue: 1 << 3)

    public static let text: ContentFormats = [.plainText]
    public static let rich: ContentFormats = [.plainText, .html, .rtf, .rawFlavors]
}

public struct RichText: Sendable, Equatable {
    public let html: String?
    public let rtf: Data?
    public let flavors: [PasteboardFlavor]

    public init(html: String? = nil, rtf: Data? = nil, flavors: [PasteboardFlavor] = []) {
        self.html = html
        self.rtf = rtf
        self.flavors = flavors
    }
}

/// Pure Sendable read result. `text` is already sanitized and layout-normalized during capture.
public struct Selection: Sendable, Equatable {
    public let text: String
    public let bounds: CGRect?
    public let app: TargetApp
    public let rich: RichText?
    public let source: CaptureSource
    public let isEditable: Bool
    public let traceID: UInt64?

    public init(
        text: String,
        bounds: CGRect? = nil,
        app: TargetApp = TargetApp(),
        rich: RichText? = nil,
        source: CaptureSource = .accessibility,
        isEditable: Bool = false,
        traceID: UInt64? = nil
    ) {
        self.text = text
        self.bounds = bounds
        self.app = app
        self.rich = rich
        self.source = source
        self.isEditable = isEditable
        self.traceID = traceID
    }
}

public enum Replacement: Sendable, Equatable {
    case plain(String)
    case rich(plainText: String, content: RichText)
}
