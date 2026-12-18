// AppRule.swift
// OpenSelectionCore
//
// Per-application capture, gate, and enablement rules, plus cursor and gate policies.
internal import Foundation

public struct AppRule: Sendable, Equatable, Codable {
    public var capture: CapturePolicy
    public var gate: SelectionGate
    public var isDisabled: Bool

    public init(
        capture: CapturePolicy = .automatic,
        gate: SelectionGate = .default,
        isDisabled: Bool = false
    ) {
        self.capture = capture
        self.gate = gate
        self.isDisabled = isDisabled
    }

    public static let `default` = AppRule()
}

public enum SelectionCursor: String, Sendable, Codable, CaseIterable {
    case beam, arrow, pointingHand, other, unknown
}

public struct SelectionGate: Sendable, Equatable, Codable {
    public var skipRoles: Set<String>
    public var allowedCursors: Set<SelectionCursor>

    public init(
        skipRoles: Set<String> = [],
        allowedCursors: Set<SelectionCursor> = [.beam, .arrow, .pointingHand, .unknown]
    ) {
        self.skipRoles = skipRoles
        self.allowedCursors = allowedCursors
    }

    public static let `default` = SelectionGate(
        skipRoles: [
            "AXButton", "AXCheckBox", "AXColorWell", "AXDateField", "AXDisclosureTriangle",
            "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuButton", "AXMenuItem",
            "AXPopUpButton", "AXRadioButton", "AXScrollBar", "AXSlider", "AXTimeField",
            "AXToolbar", "AXValueIndicator"
        ],
        allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
    )

    public static let lenient = SelectionGate(
        skipRoles: [],
        allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
    )
}
