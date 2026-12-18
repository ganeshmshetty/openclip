// AppRule.swift
// OpenSelectionCore
//
// Per-application capture and enablement rules, plus internal cursor and gate policies.
internal import Foundation

public struct AppRule: Sendable, Equatable, Codable {
    public var capture: CapturePolicy
    public var isDisabled: Bool

    public init(
        capture: CapturePolicy = .automatic,
        isDisabled: Bool = false
    ) {
        self.capture = capture
        self.isDisabled = isDisabled
    }

    public static let `default` = AppRule()
}

package enum SelectionCursor: String, Sendable, Codable, CaseIterable {
    case beam, arrow, pointingHand, other, unknown
}

package struct SelectionGate: Sendable, Equatable, Codable {
    package var skipRoles: Set<String>
    package var allowedCursors: Set<SelectionCursor>

    package init(
        skipRoles: Set<String> = [],
        allowedCursors: Set<SelectionCursor> = [.beam, .arrow, .pointingHand, .unknown]
    ) {
        self.skipRoles = skipRoles
        self.allowedCursors = allowedCursors
    }

    package static let `default` = SelectionGate(
        skipRoles: [
            "AXButton", "AXCheckBox", "AXColorWell", "AXDateField", "AXDisclosureTriangle",
            "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuButton", "AXMenuItem",
            "AXPopUpButton", "AXRadioButton", "AXScrollBar", "AXSlider", "AXTimeField",
            "AXToolbar", "AXValueIndicator"
        ],
        allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
    )

    package static let lenient = SelectionGate(
        skipRoles: [],
        allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
    )
}
