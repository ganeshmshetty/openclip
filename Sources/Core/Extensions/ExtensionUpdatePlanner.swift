// ExtensionUpdatePlanner.swift
// OpenClip
//
// Decides which installed store packages have a newer version available. Pure Core — the app
// target gathers the inputs (store listings + installed manifest versions) and calls this.
import Foundation

public struct InstalledPackageVersion: Sendable, Equatable {
    public let packageID: String
    public let installedVersion: String?
    public let source: String

    public init(packageID: String, installedVersion: String?, source: String) {
        self.packageID = packageID
        self.installedVersion = installedVersion
        self.source = source
    }
}

/// One store-sourced package with a newer version available, ready to show in the UI.
public struct UpdatableExtension: Identifiable, Equatable, Sendable {
    public let packageID: String
    public let name: String
    public let installedVersion: String
    public let availableVersion: String

    public var id: String { packageID }

    public init(packageID: String, name: String, installedVersion: String, availableVersion: String) {
        self.packageID = packageID
        self.name = name
        self.installedVersion = installedVersion
        self.availableVersion = availableVersion
    }
}

public enum ExtensionUpdatePlanner {
    /// Store-sourced packages whose semver-parseable available version is strictly newer than the
    /// installed manifest version (and compatible with `appVersion` when provided).
    /// Missing/unparseable versions on either side → not updatable.
    public static func updatableExtensions(
        storeItems: [ExtensionItem],
        installed: [InstalledPackageVersion],
        appVersion: String? = nil
    ) -> [UpdatableExtension] {
        // Coalesce duplicate listings deterministically: later entries override earlier ones, so a
        // malformed response with repeated IDs can't trap in Dictionary(uniqueKeysWithValues:).
        let storeByID = storeItems.reduce(into: [String: ExtensionItem]()) { result, item in
            result[item.id] = item
        }
        return installed.compactMap { pkg in
            guard pkg.source == "store",
                  let storeItem = storeByID[pkg.packageID],
                  let available = storeItem.version,
                  let installed = pkg.installedVersion,
                  let availableVersion = SemanticVersion.parse(available),
                  let installedVersion = SemanticVersion.parse(installed),
                  availableVersion > installedVersion else { return nil }
            if let appVersion,
               !ExtensionTrustGate.isCompatible(appVersion: appVersion, required: storeItem.minOpenClipVersion) {
                return nil
            }
            return UpdatableExtension(
                packageID: pkg.packageID,
                name: storeItem.name,
                installedVersion: installed,
                availableVersion: available
            )
        }.sorted { $0.packageID < $1.packageID }
    }

    public static func updatablePackageIDs(
        storeItems: [ExtensionItem],
        installed: [InstalledPackageVersion],
        appVersion: String? = nil
    ) -> [String] {
        updatableExtensions(storeItems: storeItems, installed: installed, appVersion: appVersion)
            .map(\.packageID)
    }
}