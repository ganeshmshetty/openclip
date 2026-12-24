// ExtensionTrustStore.swift
// OpenClip
//
// Single owner for reads and writes across the five extension-trust settings keys.
import Foundation

public struct ExtensionTrustStore: Sendable {
    private let settings: any SettingsStore

    public init(settings: any SettingsStore) {
        self.settings = settings
    }

    public func evaluate(
        actions: [any Action],
        in directory: URL,
        appVersion: String,
        precomputedPackages: [String: ExtensionPrecomputedPackage] = [:]
    ) -> ExtensionGatePlan {
        let plan = ExtensionTrustGate.evaluate(
            actions: actions,
            in: directory,
            trust: settings.get(.extensionTrust),
            hashes: settings.get(.extensionTrustHashes),
            sources: settings.get(.extensionSources),
            isMigrated: settings.get(.extensionTrustMigrated),
            hashSchemes: settings.get(.extensionTrustHashSchemes),
            appVersion: appVersion,
            precomputedPackages: precomputedPackages
        )
        if plan.trustChanged { settings.set(.extensionTrust, value: plan.trust) }
        if plan.hashesChanged { settings.set(.extensionTrustHashes, value: plan.hashes) }
        if plan.hashSchemesChanged { settings.set(.extensionTrustHashSchemes, value: plan.hashSchemes) }
        if plan.sourcesChanged { settings.set(.extensionSources, value: plan.sources) }
        if plan.migratedChanged { settings.set(.extensionTrustMigrated, value: plan.isMigrated) }
        return plan
    }

    public func source(for packageID: String) -> ExtensionSource? {
        settings.get(.extensionSources)[packageID].flatMap(ExtensionSource.init)
    }

    public func setSource(_ source: String, for packageID: String) {
        var sources = settings.get(.extensionSources)
        sources[packageID] = source
        settings.set(.extensionSources, value: sources)
    }

    public func isTrusted(packageID: String) -> Bool {
        settings.get(.extensionTrust)[packageID] == ExtensionTrustState.trusted.rawValue
    }

    public func isRevoked(packageID: String) -> Bool {
        settings.get(.extensionTrust)[packageID] == ExtensionTrustState.revoked.rawValue
    }

    /// Records the package source (defaulting to `.package` if none exists) and clears prior
    /// trust/hash/scheme entries for `.store` or `.package` installs unless revoked. Returns `isRevoked`.
    @discardableResult
    public func preparePackageInstall(packageID: String, explicitSource: String?) -> Bool {
        if let explicitSource {
            setSource(explicitSource, for: packageID)
        } else if settings.get(.extensionSources)[packageID] == nil {
            setSource(ExtensionSource.package.rawValue, for: packageID)
        }

        let effectiveSource = source(for: packageID)
        let currentTrust = settings.get(.extensionTrust)[packageID]
        let revoked = currentTrust == ExtensionTrustState.revoked.rawValue
        if (effectiveSource == .store || effectiveSource == .package), !revoked {
            if currentTrust != nil {
                var trust = settings.get(.extensionTrust)
                trust.removeValue(forKey: packageID)
                settings.set(.extensionTrust, value: trust)
            }
            var hashes = settings.get(.extensionTrustHashes)
            if hashes.removeValue(forKey: packageID) != nil {
                settings.set(.extensionTrustHashes, value: hashes)
            }
            var schemes = settings.get(.extensionTrustHashSchemes)
            if schemes.removeValue(forKey: packageID) != nil {
                settings.set(.extensionTrustHashSchemes, value: schemes)
            }
        }
        return revoked
    }

    public func trust(packageID: String, hash: String) {
        var trust = settings.get(.extensionTrust)
        trust[packageID] = ExtensionTrustState.trusted.rawValue
        settings.set(.extensionTrust, value: trust)
        recordHash(hash, for: packageID)
    }

    public func trustDeveloperCopy(packageID: String, hash: String?) {
        setSource(ExtensionSource.developer.rawValue, for: packageID)
        var trust = settings.get(.extensionTrust)
        trust[packageID] = ExtensionTrustState.trusted.rawValue
        settings.set(.extensionTrust, value: trust)
        if let hash {
            recordHash(hash, for: packageID)
        }
    }

    public func remove(packageID: String) {
        var sources = settings.get(.extensionSources)
        sources.removeValue(forKey: packageID)
        settings.set(.extensionSources, value: sources)
        var trust = settings.get(.extensionTrust)
        trust.removeValue(forKey: packageID)
        settings.set(.extensionTrust, value: trust)
        var hashes = settings.get(.extensionTrustHashes)
        hashes.removeValue(forKey: packageID)
        settings.set(.extensionTrustHashes, value: hashes)
        var schemes = settings.get(.extensionTrustHashSchemes)
        schemes.removeValue(forKey: packageID)
        settings.set(.extensionTrustHashSchemes, value: schemes)
    }

    private func recordHash(_ hash: String, for packageID: String) {
        var hashes = settings.get(.extensionTrustHashes)
        hashes[packageID] = hash
        settings.set(.extensionTrustHashes, value: hashes)
        var schemes = settings.get(.extensionTrustHashSchemes)
        schemes[packageID] = ExtensionPackageHashResolver.currentSchemeVersion
        settings.set(.extensionTrustHashSchemes, value: schemes)
    }
}
