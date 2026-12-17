// AppIdentity+AppKit.swift
// OpenSelection
//
// AppKit convenience initializer for AppIdentity.
import AppKit
import Foundation
import OpenSelectionCore

extension AppIdentity {
    public init(_ app: NSRunningApplication?) {
        self.init(
            bundleIdentifier: app?.bundleIdentifier,
            localizedName: app?.localizedName,
            processIdentifier: app?.processIdentifier,
            executablePath: app?.executableURL?.path
        )
    }
}
