// ExtensionTrustGate.swift
// OpenClip
//
// Fail-closed consent gate. Resolves each package's trust state and returns the action list plus
// the settings writes and events to apply. Pure Core; no side effects besides file reads.
import Foundation

public enum ExtensionGateReason: Sendable, Equatable {
    case notEnabled
    case filesChanged
    case needsNewerApp(required: String)
    case revoked

    /// Plist-safe encoding for `UNNotificationContent.userInfo`; `needsNewerApp` carries its version after a colon.
    public var plistTag: String {
        switch self {
        case .notEnabled: return "notEnabled"
        case .filesChanged: return "filesChanged"
        case .revoked: return "revoked"
        case .needsNewerApp(let required): return "needsNewerApp:\(required)"
        }
    }

    /// Reverse of `plistTag`. Unknown tags return nil.
    public init?(plistTag: String) {
        switch plistTag {
        case "notEnabled": self = .notEnabled
        case "filesChanged": self = .filesChanged
        case "revoked": self = .revoked
        default:
            if plistTag.hasPrefix("needsNewerApp:") {
                self = .needsNewerApp(required: String(plistTag.dropFirst("needsNewerApp:".count)))
            } else {
                return nil
            }
        }
    }
}

/// Placeholder registered in place of a gated package's actions. `isEnabled` is true so the row
/// appears; the gate, not the enable toggle, blocks execution.
public struct GatedExtensionAction: Action {
    public let packageID: String
    public let title: String
    public let icon: ActionIcon
    public let chrome: ActionChrome
    public let reason: ExtensionGateReason

    public init(packageID: String, title: String, icon: ActionIcon, chrome: ActionChrome, reason: ExtensionGateReason) {
        self.packageID = packageID
        self.title = title
        self.icon = icon
        self.chrome = chrome
        self.reason = reason
    }

    public var id: String { packageID }

    @MainActor
    public func isEnabled(for context: ActionContext) -> Bool { true }

    @MainActor
    public func perform(_ context: ActionContext) async throws -> ActionResult {
        .toast(StatusFeedback(message: Self.reviewMessage(for: reason), style: .info))
    }

    public static func reviewMessage(for reason: ExtensionGateReason) -> String {
        switch reason {
        case .notEnabled: return "This extension isn't enabled yet — review it in Preferences."
        case .filesChanged: return "This extension was disabled because its files changed — review it in Preferences."
        case .needsNewerApp(let required): return "This extension needs OpenClip \(required) or newer."
        case .revoked: return "This extension is disabled — enable it in Preferences."
        }
    }
}

/// The result of one gating pass: the actions to register plus the settings writes to apply.
public struct ExtensionGatePlan: Sendable {
    public let actions: [any Action]
    public let trust: [String: String]
    public let hashes: [String: String]
    public let sources: [String: String]
    public let isMigrated: Bool
    public let events: [ExtensionTrustChange]
    public let trustChanged: Bool
    public let hashesChanged: Bool
    public let sourcesChanged: Bool
    public let migratedChanged: Bool
    public let hashSchemes: [String: Int]
    public let hashSchemesChanged: Bool

    public init(actions: [any Action], trust: [String: String], hashes: [String: String], sources: [String: String], isMigrated: Bool, events: [ExtensionTrustChange], trustChanged: Bool, hashesChanged: Bool, sourcesChanged: Bool, migratedChanged: Bool, hashSchemes: [String: Int], hashSchemesChanged: Bool) {
        self.actions = actions
        self.trust = trust
        self.hashes = hashes
        self.sources = sources
        self.isMigrated = isMigrated
        self.events = events
        self.trustChanged = trustChanged
        self.hashesChanged = hashesChanged
        self.sourcesChanged = sourcesChanged
        self.migratedChanged = migratedChanged
        self.hashSchemes = hashSchemes
        self.hashSchemesChanged = hashSchemesChanged
    }
}

/// Package metadata gathered during the off-main-actor directory scan so the trust gate does not
/// re-read manifests or re-hash package contents on the main actor.
public struct ExtensionPrecomputedPackage: Sendable, Equatable {
    public let manifest: ExtensionMetadata?
    public let manifestURL: URL?
    public let scriptURL: URL?
    public let minOpenClipVersion: String?
    public let packageHash: String?

    public init(
        manifest: ExtensionMetadata? = nil,
        manifestURL: URL? = nil,
        scriptURL: URL? = nil,
        minOpenClipVersion: String? = nil,
        packageHash: String? = nil
    ) {
        self.manifest = manifest
        self.manifestURL = manifestURL
        self.scriptURL = scriptURL
        self.minOpenClipVersion = minOpenClipVersion ?? manifest?.minOpenClipVersion
        self.packageHash = packageHash
    }
}

public enum ExtensionTrustGate {
    public static func evaluate(
        actions: [any Action],
        in directory: URL,
        trust: [String: String],
        hashes: [String: String],
        sources: [String: String],
        isMigrated: Bool,
        hashSchemes: [String: Int],
        precomputedPackages: [String: ExtensionPrecomputedPackage],
        appVersion: String
    ) -> ExtensionGatePlan {
        evaluate(
            actions: actions,
            in: directory,
            trust: trust,
            hashes: hashes,
            sources: sources,
            isMigrated: isMigrated,
            hashSchemes: hashSchemes,
            appVersion: appVersion,
            precomputedPackages: precomputedPackages
        )
    }

    public static func evaluate(
        actions: [any Action],
        in directory: URL,
        trust: [String: String],
        hashes: [String: String],
        sources: [String: String],
        isMigrated: Bool,
        hashSchemes: [String: Int],
        appVersion: String,
        precomputedPackages: [String: ExtensionPrecomputedPackage] = [:]
    ) -> ExtensionGatePlan {
        var trust = trust
        var hashes = hashes
        var hashSchemes = hashSchemes
        let sources = sources
        let currentScheme = ExtensionPackageHashResolver.currentSchemeVersion
        var newMigrated = isMigrated
        var migratedChanged = false
        var trustChanged = false
        var hashesChanged = false
        var hashSchemesChanged = false
        let sourcesChanged = false
        var events: [ExtensionTrustChange] = []
        var result: [any Action] = []

        var packages: [String: [any Action]] = [:]
        for action in actions {
            guard let packageID = ActionIdentity.extensionPackageID(of: action) else {
                result.append(action)
                continue
            }
            packages[packageID, default: []].append(action)
        }

        for (packageID, packageActions) in packages.sorted(by: { $0.key < $1.key }) {
            let representative = packageActions[0]
            let name = {
                if case .extensionPkg(let packageName) = representative.chrome.badge { return packageName }
                return packageID
            }()
            let icon = representative.icon
            let chrome = ActionChrome(
                badge: .extensionPkg(name),
                rowStyle: .standard,
                popupBehavior: .perform,
                source: .extensionPkg(packageID: packageID)
            )
            let precomputed = precomputedPackages[packageID]
            let currentHash: String?
            let required: String?
            if let precomputed {
                currentHash = precomputed.packageHash
                required = precomputed.minOpenClipVersion
            } else {
                currentHash = ExtensionPackageHashResolver.packageHash(for: representative, in: directory)
                required = ExtensionManifestStore.manifest(forPackageID: packageID, in: directory)?.minOpenClipVersion
            }
            let baselineScheme = hashSchemes[packageID] ?? 0
            let record = trust[packageID]
            let source = sources[packageID].flatMap(ExtensionSource.init)
            let isDeveloperSource = source?.isDeveloper ?? false
            let compatible = isCompatible(appVersion: appVersion, required: required)

            func gated(_ reason: ExtensionGateReason) {
                result.append(GatedExtensionAction(packageID: packageID, title: name, icon: icon, chrome: chrome, reason: reason))
            }
            func real() {
                result.append(contentsOf: packageActions)
            }
            /// Records that the stored baseline now uses the current digest, so a package that was
            /// missing from an earlier scan still migrates when it reappears.
            func markSchemeCurrent() {
                if hashSchemes[packageID] != currentScheme {
                    hashSchemes[packageID] = currentScheme
                    hashSchemesChanged = true
                }
            }
            /// Trusts only when the content fingerprint resolved; otherwise persists nothing.
            func writeTrusted() -> Bool {
                guard let currentHash else { return false }
                if trust[packageID] != "trusted" || hashes[packageID] != currentHash {
                    trust[packageID] = "trusted"
                    hashes[packageID] = currentHash
                    trustChanged = true
                    hashesChanged = true
                }
                markSchemeCurrent()
                return true
            }

            if (source == .store || source == .package), record == nil {
                // Fresh install is consent. extensionSources is seeded before load; don't consult the migration flag here.
                if writeTrusted() {
                    if compatible { real() } else { gated(.needsNewerApp(required: required ?? "")) }
                } else {
                    gated(.filesChanged)
                }
            } else if record == "revoked" {
                // Explicit user "no" survives updates regardless of source.
                gated(.revoked)
            } else if record == "trusted", let currentHash, hashes[packageID] == currentHash {
                markSchemeCurrent()
                if compatible { real() } else { gated(.needsNewerApp(required: required ?? "")) }
            } else if record == "trusted" {
                if isDeveloperSource, let currentHash {
                    // Developer workspace: hot-reload on edits, so refresh the stored fingerprint.
                    hashes[packageID] = currentHash
                    hashesChanged = true
                    markSchemeCurrent()
                    if compatible { real() } else { gated(.needsNewerApp(required: required ?? "")) }
                } else if let currentHash,
                          baselineScheme != currentScheme,
                          let baselineHash = ExtensionPackageHashResolver.baselineHash(for: representative, in: directory, scheme: baselineScheme),
                          hashes[packageID] == baselineHash {
                    // The retired scheme reproduces the stored baseline, so only the digest format
                    // changed. A mismatch means the files drifted and stays gated.
                    hashes[packageID] = currentHash
                    hashesChanged = true
                    markSchemeCurrent()
                    if compatible { real() } else { gated(.needsNewerApp(required: required ?? "")) }
                } else {
                    // Store/packaged: unexpected drift disables silently; only update or user toggle re-trusts.
                    trust[packageID] = "seen"
                    trustChanged = true
                    gated(.filesChanged)
                }
            } else if record == nil {
                if !newMigrated {
                    // First launch after upgrade: auto-trust everything present.
                    if writeTrusted() {
                        if compatible { real() } else { gated(.needsNewerApp(required: required ?? "")) }
                    } else {
                        gated(.filesChanged)
                    }
                } else {
                    trust[packageID] = "seen"
                    trustChanged = true
                    gated(.notEnabled)
                }
            } else {
                // "seen"
                gated(.notEnabled)
            }
        }

        if !newMigrated {
            newMigrated = true
            migratedChanged = true
        }

        return ExtensionGatePlan(
            actions: result,
            trust: trust,
            hashes: hashes,
            sources: sources,
            isMigrated: newMigrated,
            events: events,
            trustChanged: trustChanged,
            hashesChanged: hashesChanged,
            sourcesChanged: sourcesChanged,
            migratedChanged: migratedChanged,
            hashSchemes: hashSchemes,
            hashSchemesChanged: hashSchemesChanged
        )
    }

    public static func isCompatible(appVersion: String, required: String?) -> Bool {
        guard let required, let requirement = SemanticVersion.parse(required),
              let running = SemanticVersion.parse(appVersion) else {
            // Absent/malformed requirement or unreadable running version → treat as compatible.
            return true
        }
        return running >= requirement
    }
}