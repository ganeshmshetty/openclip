// RichPasteboardPayload.swift
// OpenClip
//
// Pure Core value type representing multi-type clipboard content (plain text, RTF, HTML, and raw
// pasteboard flavors). Used by ActionResult.pasteContent and ActionResult.copyContent to support
// rich text formatting and app-private types.
import Foundation
import OpenSelectionCore

public struct RichPasteboardPayload: Sendable, Equatable {
    public var plainText: String?
    public var rtf: String?
    public var html: String?
    /// Raw representations captured from the source pasteboard. When non-empty these are the source
    /// of truth and are written verbatim; `plainText`/`rtf`/`html` are the fallback.
    public var flavors: [PasteboardFlavor]

    public init(
        plainText: String? = nil,
        rtf: String? = nil,
        html: String? = nil,
        flavors: [PasteboardFlavor] = []
    ) {
        self.plainText = plainText
        self.rtf = rtf
        self.html = html
        self.flavors = flavors
    }
}
