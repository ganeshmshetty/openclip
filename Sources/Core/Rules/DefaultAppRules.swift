// DefaultAppRules.swift
// OpenClip
//
// Builds OpenClip's default AppRule catalog from OpenSelectionCore.AppMatching.
import Foundation
import OpenSelectionCore

public enum DefaultAppRules: Sendable {
    public static let processNamePrefix = AppMatching.processNamePrefix
    public static let executablePathPrefix = AppMatching.executablePathPrefix

    public static func matchesValue(pattern: String, value: String) -> Bool {
        AppMatching.matches(pattern: pattern, bundleID: value)
    }

    public static func matches(pattern: String, bundleID: String) -> Bool {
        AppMatching.matches(pattern: pattern, bundleID: bundleID)
    }

    public static func matches(pattern: String, identity: AppIdentity) -> Bool {
        AppMatching.matches(pattern: pattern, identity: identity)
    }

    public static func matchesAny(_ patterns: [String], bundleID: String) -> Bool {
        AppMatching.matchesAny(patterns, bundleID: bundleID)
    }

    public static var safariGroup: [String] { AppMatching.safariGroup }
    public static var chromiumGroup: [String] { AppMatching.chromiumGroup }
    public static var firefoxGroup: [String] { AppMatching.firefoxGroup }
    public static var arcGroup: [String] { AppMatching.arcGroup }
    public static var microsoftOfficeGroup: [String] { AppMatching.microsoftOfficeGroup }
    public static var nativeApps: [String] { AppMatching.nativeApps }
    public static var keyboardCopyApps: [String] { AppMatching.keyboardCopyApps }
    public static var menuCopyApps: [String] { AppMatching.menuCopyApps }
    public static var disabledApps: [String] { AppMatching.disabledApps }
    public static var denyPasteApps: [String] { AppMatching.denyPasteApps }

    public static let catalog: [AppRule] = [
        AppRule(
            bundleIdentifiers: AppMatching.disabledApps,
            disabled: true
        ),
        AppRule(
            bundleIdentifiers: AppMatching.nativeApps,
            retrievalMode: .axTextControl
        ),
        AppRule(
            bundleIdentifiers: AppMatching.safariGroup,
            retrievalMode: .axWebArea
        ),
        AppRule(
            bundleIdentifiers: AppMatching.chromiumGroup,
            retrievalMode: .axWebArea
        ),
        AppRule(
            bundleIdentifiers: AppMatching.firefoxGroup,
            retrievalMode: .axWebArea
        ),
        AppRule(
            bundleIdentifiers: AppMatching.arcGroup,
            retrievalMode: .axWebArea
        ),
        AppRule(
            bundleIdentifiers: AppMatching.keyboardCopyApps,
            retrievalMode: .keyboardCopy
        ),
        AppRule(
            bundleIdentifiers: AppMatching.menuCopyApps,
            retrievalMode: .menuCopy
        ),
        AppRule(
            bundleIdentifiers: AppMatching.denyPasteApps,
            denyPaste: true
        )
    ]
}
