// AppFilter.swift
// OpenClip
//
// Identities that must never be targeted: OpenClip itself, universal system chrome/input methods
// from OpenSelectionCore, and clipboard managers with their own popup. App categories (VMs,
// remotes, emulators, editors) are default-disabled rules instead, so a user can re-enable them.
import Foundation
import OpenSelectionCore

public struct AppFilter: Sendable {
    public static let excludedBundleIDPatterns: [String] = [
        "com.openclip.*",      // Never trigger on ourselves
        "com.pilotmoon.popclip"
    ]

    public static func isExcluded(bundleID: String) -> Bool {
        if AppMatching.universalExcludedBundleIDs.contains(bundleID) {
            return true
        }
        return AppMatching.matchesAny(excludedBundleIDPatterns, bundleID: bundleID)
    }
}
