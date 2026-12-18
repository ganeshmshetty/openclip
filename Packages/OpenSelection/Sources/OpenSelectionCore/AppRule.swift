// AppRule.swift
// OpenSelectionCore
//
// Per-application capture, gate, pasteability, and enablement rules.
internal import Foundation

public struct AppRule: Sendable, Equatable, Codable {
    public enum Cursor: String, Sendable, Codable, CaseIterable {
        case beam, arrow, pointingHand, other, unknown
    }

    public struct Gate: Sendable, Equatable, Codable {
        public var skipRoles: Set<String>
        public var allowedCursors: Set<Cursor>

        public init(
            skipRoles: Set<String> = [],
            allowedCursors: Set<Cursor> = [.beam, .arrow, .pointingHand, .unknown]
        ) {
            self.skipRoles = skipRoles
            self.allowedCursors = allowedCursors
        }

        public static let `default` = Gate(
            skipRoles: [
                "AXButton", "AXCheckBox", "AXColorWell", "AXDateField", "AXDisclosureTriangle",
                "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuButton", "AXMenuItem",
                "AXPopUpButton", "AXRadioButton", "AXScrollBar", "AXSlider", "AXTimeField",
                "AXToolbar", "AXValueIndicator"
            ],
            allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
        )

        public static let lenient = Gate(
            skipRoles: [],
            allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
        )
    }

    public var capture: CapturePolicy
    public var gate: Gate
    public var allowsPaste: Bool?      // nil = probe live; false = never paste (e.g. terminals)
    public var isDisabled: Bool

    public init(
        capture: CapturePolicy = .automatic,
        gate: Gate = .default,
        allowsPaste: Bool? = nil,
        isDisabled: Bool = false
    ) {
        self.capture = capture
        self.gate = gate
        self.allowsPaste = allowsPaste
        self.isDisabled = isDisabled
    }

    public static let `default` = AppRule()
}
