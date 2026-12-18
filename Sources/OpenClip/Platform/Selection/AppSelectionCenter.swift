// AppSelectionCenter.swift
// OpenClip
//
// Owns OpenClip's shared SelectionCenter instance and bridges NSRunningApplication to TargetApp.
import AppKit
import Core
import OpenSelection
import OpenSelectionCore

@MainActor
public enum AppSelectionCenter {
    public static var shared = SelectionCenter(rules: RuleEngine.shared.selectionRules)
}

extension TargetApp {
    public init(_ app: NSRunningApplication) {
        self.init(
            bundleID: app.bundleIdentifier,
            name: app.localizedName,
            pid: app.processIdentifier,
            executablePath: app.executableURL?.path
        )
    }

    public static func from(_ app: NSRunningApplication?) -> TargetApp {
        app.map(TargetApp.init) ?? TargetApp()
    }
}
