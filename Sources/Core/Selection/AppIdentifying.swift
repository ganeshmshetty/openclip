// AppIdentifying.swift
// OpenClip
//
// OpenClip-specific extensions on OpenSelectionCore.AppIdentity.

import Foundation
import OpenSelectionCore

extension AppIdentity {
    /// Identifier an app rule can target this app by: bundle ID, or a scoped
    /// `process:`/`path:` pattern for bundle-less processes.
    public var ruleIdentifier: String? {
        if let bundleIdentifier, !bundleIdentifier.isEmpty { return bundleIdentifier }
        if let processName, !processName.isEmpty { return AppMatching.processNamePrefix + processName }
        if let executablePath, !executablePath.isEmpty { return AppMatching.executablePathPrefix + executablePath }
        return nil
    }
}

