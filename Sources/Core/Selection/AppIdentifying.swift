// AppIdentifying.swift
// OpenClip
//
// OpenClip-specific extensions on OpenSelectionCore.TargetApp.

import Foundation
import OpenSelectionCore

extension TargetApp {
    /// Identifier an app rule can target this app by: bundle ID, or a scoped
    /// `process:`/`path:` pattern for bundle-less processes.
    public var ruleIdentifier: String? {
        if let bundleID, !bundleID.isEmpty { return bundleID }
        if let processName, !processName.isEmpty { return DefaultAppRules.processNamePrefix + processName }
        if let executablePath, !executablePath.isEmpty { return DefaultAppRules.executablePathPrefix + executablePath }
        return nil
    }
}
