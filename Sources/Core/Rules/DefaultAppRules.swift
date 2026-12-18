// DefaultAppRules.swift
// OpenClip
//
// OpenClip helpers for matching scoped application rule identifiers against OpenSelectionCore.AppRules.
import Foundation
import OpenSelectionCore

public enum DefaultAppRules: Sendable {
    public static let processNamePrefix = "process:"
    public static let executablePathPrefix = "path:"

    public static func matches(pattern: String, bundleID: String) -> Bool {
        AppRules.matches(pattern: pattern, bundleID: bundleID)
    }

    public static func matches(pattern: String, app: TargetApp) -> Bool {
        AppRules.matches(pattern: pattern, app: app)
    }
}
