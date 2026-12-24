// AppRule.swift
// OpenClip
//
// Defines OpenClip-owned application policy overrides (user rules, hotkey-only mode,
// and website rules) layered onto OpenSelectionCore.AppRules.
import Foundation
import OpenSelectionCore

/// Legacy `retrieval-mode` values persisted in user `rules.json` files.
public enum AppRetrievalMode: String, Codable, Sendable, Equatable, CaseIterable {
    case axTextControl = "ax-text-control"
    case axWebArea = "ax-web-area"
    case browserScript = "browser-script"
    case menuCopy = "menu-copy"
    case keyboardCopy = "keyboard-copy"
    case officeScript = "office-script"

    public var capturePolicy: CapturePolicy {
        switch self {
        case .axTextControl:
            return .automatic
        case .axWebArea:
            return CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        case .browserScript:
            return CapturePolicy(allowed: [.accessibility, .script, .keyboardCopy], preferCopy: false)
        case .menuCopy:
            return CapturePolicy(allowed: [.menuCopy], preferCopy: true)
        case .keyboardCopy:
            return CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
        case .officeScript:
            return CapturePolicy(allowed: [.script, .accessibility, .keyboardCopy], preferCopy: false)
        }
    }
}

/// OpenClip-owned selection gate policy controlling skipped AX roles and allowed mouse cursors.
public struct SelectionGatePolicy: Sendable, Equatable, Codable {
    public enum Cursor: String, Sendable, Codable, CaseIterable {
        case beam, arrow, pointingHand, other, unknown

        public var openSelectionCursor: SelectionCursor {
            switch self {
            case .beam: .beam
            case .arrow: .arrow
            case .pointingHand: .pointingHand
            case .other: .other
            case .unknown: .unknown
            }
        }
    }

    public var skipRoles: Set<String>
    public var allowedCursors: Set<Cursor>

    public var openSelectionGate: SelectionGate {
        SelectionGate(
            skipRoles: skipRoles,
            allowedCursors: Set(allowedCursors.map(\.openSelectionCursor))
        )
    }

    public init(
        skipRoles: Set<String> = [],
        allowedCursors: Set<Cursor> = [.beam, .arrow, .pointingHand, .unknown]
    ) {
        self.skipRoles = skipRoles
        self.allowedCursors = allowedCursors
    }

    public static let `default` = SelectionGatePolicy(
        skipRoles: [
            "AXButton", "AXCheckBox", "AXColorWell", "AXDateField", "AXDisclosureTriangle",
            "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuButton", "AXMenuItem",
            "AXPopUpButton", "AXRadioButton", "AXScrollBar", "AXSlider", "AXTimeField",
            "AXToolbar", "AXValueIndicator"
        ],
        allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
    )

    public static let lenient = SelectionGatePolicy(
        skipRoles: [],
        allowedCursors: [.beam, .arrow, .pointingHand, .unknown]
    )
}

public struct AppPolicyContext: Sendable {
    public static let denyPastePatterns: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "co.zeit.hyper",
        "dev.warp.*",
        "com.github.wez.wezterm",
        "org.tabby",
        "com.raphaelamorim.rio",
        "com.waveterm.terminal",
        "org.contour-terminal.contour",
        "com.github.swordfeng.cool-retro-term",
        "cool-retro-term",
        "org.qtermy",
        "com.termius.*",
        "com.crystallogic.termius",
        "io.coressh.shell",
        "com.panic.Prompt",
        "com.panic.Prompt3",
        "com.lemonmojo.RoyalTSX.*",
        "com.vandyke.SecureCRT",
        "com.emtec.*",
        "com.decentsockets.Serial",
        "org.xquartz.*",
        "org.macosforge.xquartz.X11",
        "com.carnationsoftware.macwise",
        "com.subsquid.extraterm",
        "extraterm"
    ]

    public static func isBuiltInPasteDenied(for app: TargetApp) -> Bool {
        denyPastePatterns.contains { AppRules.matches(pattern: $0, app: app) }
    }

    /// Underlying selection rule resolved from `AppRules.builtIn` + user overrides.
    public let selectionRule: OpenSelectionCore.AppRule
    /// Suppresses the automatic popup on text selection; OpenClip will only trigger via explicit hotkey.
    public let hotkeyOnly: Bool
    /// Apps opting into menu-based copy read selected text via the AX Edit ▸ Copy menu item.
    public let useMenuCopy: Bool
    /// Force a text result to be delivered as a copy instead of a paste, even when the app lists a
    /// Paste command.
    public let denyPaste: Bool
    public let gate: SelectionGatePolicy
    /// Website-specific rules controlling popup and hotkey behavior on matching pages.
    public let websiteRules: [WebsiteRule]
    private let explicitWebArea: Bool

    /// Disables OpenClip entirely for the matching application (no popup, hotkeys ignored).
    public var disabled: Bool { selectionRule.isDisabled }
    public var capture: CapturePolicy { selectionRule.capture }
    /// Page patterns covered by any website rule. Kept for callers checking blocked patterns.
    public var blockedWebsitePatterns: [String] { websiteRules.map(\.pattern) }

    public static let `default` = AppPolicyContext()

    public init(
        selectionRule: OpenSelectionCore.AppRule,
        hotkeyOnly: Bool = false,
        useMenuCopy: Bool = false,
        denyPaste: Bool = false,
        gate: SelectionGatePolicy = .default,
        websiteRules: [WebsiteRule] = [],
        explicitWebArea: Bool = false
    ) {
        self.selectionRule = selectionRule
        self.hotkeyOnly = hotkeyOnly
        self.useMenuCopy = useMenuCopy
        self.denyPaste = denyPaste
        self.gate = gate
        self.websiteRules = websiteRules
        self.explicitWebArea = explicitWebArea
    }

    public init(
        disabled: Bool = false,
        hotkeyOnly: Bool = false,
        denyPaste: Bool = false,
        useMenuCopy: Bool = false,
        capture: CapturePolicy = .automatic,
        gate: SelectionGatePolicy = .default,
        websiteRules: [WebsiteRule] = []
    ) {
        let resolvedCapture = useMenuCopy && capture == .automatic
            ? CapturePolicy(allowed: [.menuCopy], preferCopy: true)
            : capture
        self.init(
            selectionRule: OpenSelectionCore.AppRule(
                capture: resolvedCapture,
                gate: gate.openSelectionGate,
                isDisabled: disabled
            ),
            hotkeyOnly: hotkeyOnly,
            useMenuCopy: useMenuCopy,
            denyPaste: denyPaste,
            gate: gate,
            websiteRules: websiteRules
        )
    }

    public init(
        disabled: Bool = false,
        hotkeyOnly: Bool = false,
        denyPaste: Bool = false,
        useMenuCopy: Bool = false,
        retrievalMode: AppRetrievalMode,
        gate: SelectionGatePolicy = .default,
        websiteRules: [WebsiteRule] = []
    ) {
        self.init(
            selectionRule: OpenSelectionCore.AppRule(
                capture: retrievalMode.capturePolicy,
                gate: gate.openSelectionGate,
                isDisabled: disabled
            ),
            hotkeyOnly: hotkeyOnly,
            useMenuCopy: useMenuCopy,
            denyPaste: denyPaste,
            gate: gate,
            websiteRules: websiteRules,
            explicitWebArea: retrievalMode == .axWebArea || retrievalMode == .browserScript
        )
    }

    public init(
        disabled: Bool = false,
        hotkeyOnly: Bool = false,
        denyPaste: Bool = false,
        useMenuCopy: Bool = false,
        retrievalMode: AppRetrievalMode? = nil,
        gate: SelectionGatePolicy = .default,
        blockedWebsitePatterns: [String]
    ) {
        let websites = blockedWebsitePatterns.map { WebsiteRule(pattern: $0, mode: .disabled) }
        if let retrievalMode {
            self.init(
                disabled: disabled,
                hotkeyOnly: hotkeyOnly,
                denyPaste: denyPaste,
                useMenuCopy: useMenuCopy,
                retrievalMode: retrievalMode,
                gate: gate,
                websiteRules: websites
            )
        } else {
            self.init(
                disabled: disabled,
                hotkeyOnly: hotkeyOnly,
                denyPaste: denyPaste,
                useMenuCopy: useMenuCopy,
                gate: gate,
                websiteRules: websites
            )
        }
    }

    public func usesKeyboardCopySurface(for app: TargetApp) -> Bool {
        guard !denyPaste, !useMenuCopy, !explicitWebArea else { return false }
        guard !BrowserClassifier.isBrowser(bundleIdentifier: app.bundleID) else { return false }
        return capture.allowed == [.keyboardCopy] || capture.allowed == [.accessibility, .keyboardCopy]
    }

    public func websiteMode(for url: URL) -> WebsiteRuleMode? {
        WebsiteRule.resolveMode(for: url, in: websiteRules)
    }

    public func isWebsiteBlocked(_ url: URL) -> Bool {
        websiteMode(for: url) != nil
    }

    public func isWebsiteDisabled(_ url: URL) -> Bool {
        websiteMode(for: url) == .disabled
    }

    public func isWebsiteHotkeyOnly(_ url: URL) -> Bool {
        websiteMode(for: url) == .hotkeyOnly
    }
}

/// User-configured application rule persisted in `~/.openclip/rules.json`.
public struct UserAppRule: Codable, Sendable, Equatable, Identifiable {
    public var id: String { bundleIdentifiers.first ?? UUID().uuidString }
    public let bundleIdentifiers: [String]
    public let disabled: Bool?
    public let hotkeyOnly: Bool?
    public let useMenuCopy: Bool?
    public let denyPaste: Bool?
    public let retrievalMode: AppRetrievalMode?
    public let gate: SelectionGatePolicy?

    public init(
        bundleIdentifiers: [String],
        disabled: Bool? = nil,
        hotkeyOnly: Bool? = nil,
        useMenuCopy: Bool? = nil,
        denyPaste: Bool? = nil,
        retrievalMode: AppRetrievalMode? = nil,
        gate: SelectionGatePolicy? = nil
    ) {
        self.bundleIdentifiers = bundleIdentifiers
        self.disabled = disabled
        self.hotkeyOnly = hotkeyOnly
        self.useMenuCopy = useMenuCopy
        self.denyPaste = denyPaste
        self.retrievalMode = retrievalMode
        self.gate = gate
    }

    public enum CodingKeys: String, CodingKey {
        case bundleIdentifiers = "bundle-identifiers"
        case disabled = "disabled"
        case hotkeyOnly = "hotkey-only"
        case useMenuCopy = "use-menu-copy"
        case denyPaste = "deny-paste"
        case retrievalMode = "retrieval-mode"
        case gate = "gate"
    }
}
