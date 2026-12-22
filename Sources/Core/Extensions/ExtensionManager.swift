// ExtensionManager.swift
// OpenClip
//
// Discovers, loads, and manages installed extensions from disk. `group` actions stay schema-only.
// Registration goes through the onRegister/onUnregister callbacks wired by ActionCoordinator;
// this file never touches ActionRegistry directly.
import Foundation




private struct ExtensionScanResult: Sendable {
    let actions: [any Action]
    let packages: [String: ExtensionPrecomputedPackage]
}

@MainActor
public final class ExtensionManager: Sendable {
    public static let shared = ExtensionManager()
    
    /// Wired by `ActionCoordinator.loadInitialState()`.
    public var onRegister: ((any Action) -> Void)?
    public var onUnregister: ((String) -> Void)?
    
    public private(set) var loadedActions: [any Action] = []
    public var actionFactory: (any ActionFactory)?
    public var optionWriter: (any ActionOptionWriting)?
    public var optionReader: (any ActionOptionReading)?
    
    /// Trust-gate persistence. When nil, gating is skipped; production sets it in AppDelegate.
    public var settingsStore: (any SettingsStore)?
    
    /// App version for `minOpenClipVersion` checks; overridable for tests.
    public var appVersionProvider: @Sendable () -> String = {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }
    
    /// Trust events for the app target to surface as user notifications.
    public var onTrustChange: ((ExtensionTrustChange) -> Void)?
    /// Called after a reload swaps the registered action set; the app target clears compiled predicates here.
    public var onReloaded: (@MainActor () -> Void)?
    
    private var activeLoadTask: Task<Void, Never>?

    private init() {}

    /// Returns the manager to its pristine state; test-isolation hook for the shared singleton.
    public func reset() {
        activeLoadTask?.cancel()
        activeLoadTask = nil
        loadedActions = []
        onRegister = nil
        onUnregister = nil
        actionFactory = nil
        optionWriter = nil
        optionReader = nil
        settingsStore = nil
        appVersionProvider = {
            (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
        }
        onTrustChange = nil
        onReloaded = nil
    }
    
    public func loadExtensions(from url: URL = Constants.extensionsDirectory) async {
        while let inFlight = activeLoadTask {
            await inFlight.value
        }
        let task = Task { @MainActor in
            await self.performLoadExtensions(from: url)
        }
        activeLoadTask = task
        await task.value
        if activeLoadTask == task {
            activeLoadTask = nil
        }
    }

    private func performLoadExtensions(from url: URL) async {
        let factory = self.actionFactory
        let scan = await Task.detached {
            // Use the type name, not `Self`: `Self.X` in a Task.detached closure trips a Swift 6 isolation bug.
            return await ExtensionManager.scanDirectory(url, factory: factory)
        }.value
        let scanned = scan.actions
        
        let finalActions: [any Action]
        if let settings = self.settingsStore {
            let plan = ExtensionTrustGate.evaluate(
                actions: scanned,
                in: url,
                trust: settings.get(.extensionTrust),
                hashes: settings.get(.extensionTrustHashes),
                sources: settings.get(.extensionSources),
                isMigrated: settings.get(.extensionTrustMigrated),
                hashSchemes: settings.get(.extensionTrustHashSchemes),
                appVersion: self.appVersionProvider(),
                precomputedPackages: scan.packages
            )
            if plan.trustChanged { settings.set(.extensionTrust, value: plan.trust) }
            if plan.hashesChanged { settings.set(.extensionTrustHashes, value: plan.hashes) }
            if plan.hashSchemesChanged { settings.set(.extensionTrustHashSchemes, value: plan.hashSchemes) }
            if plan.sourcesChanged { settings.set(.extensionSources, value: plan.sources) }
            if plan.migratedChanged { settings.set(.extensionTrustMigrated, value: plan.isMigrated) }
            finalActions = plan.actions
            for event in plan.events {
                onTrustChange?(event)
            }
        } else {
            finalActions = scanned
        }
        
        // Register refreshed actions first so any transitioning actions (e.g. active <-> gated)
        // are already present in registeredActions before obsolete temporary IDs are unregistered.
        for action in finalActions {
            onRegister?(action)
        }
        let newIDs = Set(finalActions.map { $0.id })
        for oldAction in self.loadedActions where !newIDs.contains(oldAction.id) {
            onUnregister?(oldAction.id)
        }
        self.loadedActions = finalActions
        onReloaded?()
    }
    
    /// Installs a package (.openclipext folder, .zip, or script file) into ~/.openclip/extensions.
    /// Explicitly revoked packages stay revoked across installs and updates until re-enabled in Preferences
    /// (or uninstalled first). When `expectedPackageID` is set, rejects packages whose identifier differs.
    /// Set `requireCompatibleAppVersion` to abort before replacing an installed package if the incoming
    /// manifest is unreadable/invalid or declares a `minOpenClipVersion` newer than the running app.
    public func installExtension(
        from sourceURL: URL,
        targetDir: URL = Constants.extensionsDirectory,
        source: String? = nil,
        expectedPackageID: String? = nil,
        requireCompatibleAppVersion: Bool = false
    ) async throws -> [any Action] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: targetDir.path) {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }
        
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw NSError(domain: "ExtensionManager", code: 404, userInfo: [NSLocalizedDescriptionKey: "Extension file does not exist."])
        }

        let destinationURL: URL
        let hadExistingPackageOnDisk: Bool
        if isDir.boolValue {
            try validateIncomingPackage(
                at: sourceURL,
                expectedPackageID: expectedPackageID,
                requireCompatibleAppVersion: requireCompatibleAppVersion
            )
            let folderName = sourceURL.lastPathComponent
            destinationURL = targetDir.appendingPathComponent(folderName)
            hadExistingPackageOnDisk = fm.fileExists(atPath: destinationURL.path)
            if hadExistingPackageOnDisk {
                try fm.removeItem(at: destinationURL)
            }
            try fm.copyItem(at: sourceURL, to: destinationURL)
        } else if sourceURL.pathExtension.lowercased() == "zip" {
            let stagingDir = targetDir.appendingPathComponent(".install_staging_\(UUID().uuidString)")
            
            // 1. Validate entries for containment BEFORE extraction to prevent Zip-Slip
            try await ExtensionManager.validateZipEntries(at: sourceURL, stagingDir: stagingDir)

            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stagingDir) }

            // Shared async runner, never waitUntilExit on the main actor; a non-zero exit throws here.
            _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                arguments: ["-q", sourceURL.path, "-d", stagingDir.path],
                environment: [:]
            ))
            // Find the .openclipext folder within the staging dir, skipping __MACOSX and hidden dirs.
            let stagedItems = ((try? fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let candidateDirs = stagedItems.filter { item in
                let name = item.lastPathComponent
                guard !name.hasPrefix("."), name != "__MACOSX" else { return false }
                var d: ObjCBool = false
                fm.fileExists(atPath: item.path, isDirectory: &d)
                return d.boolValue && Constants.isPathSafe(destinationURL: item, baseDirectory: stagingDir)
            }
            let packageURL = candidateDirs.first(where: { ExtensionManifestStore.manifestFileURL(in: $0) != nil })
                ?? candidateDirs.first(where: { $0.pathExtension.lowercased() == "openclipext" })
                ?? (ExtensionManifestStore.manifestFileURL(in: stagingDir) != nil ? stagingDir : candidateDirs.first)
                ?? stagingDir

            if packageURL == stagingDir {
                let macosxURL = stagingDir.appendingPathComponent("__MACOSX")
                if fm.fileExists(atPath: macosxURL.path) {
                    try? fm.removeItem(at: macosxURL)
                }
            }

            guard Constants.isPathSafe(destinationURL: packageURL, baseDirectory: stagingDir) else {
                throw NSError(domain: "ExtensionManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "Archive contains an unsafe path."])
            }
            try validateIncomingPackage(
                at: packageURL,
                expectedPackageID: expectedPackageID,
                requireCompatibleAppVersion: requireCompatibleAppVersion
            )

            let folderName: String
            if packageURL == stagingDir {
                folderName = Self.resolvedRootZipFolderName(stagingDir: stagingDir, sourceURL: sourceURL)
            } else {
                folderName = packageURL.lastPathComponent
            }
            destinationURL = targetDir.appendingPathComponent(folderName)
            guard Constants.isPathSafe(destinationURL: destinationURL, baseDirectory: targetDir) else {
                throw NSError(domain: "ExtensionManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "Archive destination is unsafe."])
            }
            hadExistingPackageOnDisk = fm.fileExists(atPath: destinationURL.path)
            if hadExistingPackageOnDisk {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: packageURL, to: destinationURL)
        } else {
            if let expectedPackageID {
                let resolvedID: String
                if let action = await Self.loadStandaloneScriptExtension(scriptURL: sourceURL) {
                    resolvedID = ActionIdentity.extensionPackageID(of: action) ?? action.id
                } else {
                    resolvedID = "\(Constants.customIdentifierPrefix)\(sourceURL.lastPathComponent)"
                }
                guard resolvedID == expectedPackageID else {
                    throw NSError(
                        domain: "ExtensionManager",
                        code: 400,
                        userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension package does not match the requested identifier.")]
                    )
                }
            }
            let fileName = sourceURL.lastPathComponent
            destinationURL = targetDir.appendingPathComponent(fileName)
            hadExistingPackageOnDisk = fm.fileExists(atPath: destinationURL.path)
            if hadExistingPackageOnDisk {
                try fm.removeItem(at: destinationURL)
            }
            try fm.copyItem(at: sourceURL, to: destinationURL)
        }
        
        // Return only this package's actions.
        let installedPackageID: String?
        let installedActionIDs: Set<String>
        var isDestDir: ObjCBool = false
        if fm.fileExists(atPath: destinationURL.path, isDirectory: &isDestDir), isDestDir.boolValue {
            if let manifestURL = ExtensionManifestStore.manifestFileURL(in: destinationURL),
               let manifest = ExtensionManifestStore.readManifest(at: manifestURL) {
                installedPackageID = manifest.identifier
                installedActionIDs = Self.allActionIDs(in: manifest)
            } else {
                installedPackageID = nil
                installedActionIDs = []
            }
        } else {
            if let action = await Self.loadStandaloneScriptExtension(scriptURL: destinationURL) {
                let resolvedID = ActionIdentity.extensionPackageID(of: action) ?? action.id
                installedPackageID = resolvedID
                installedActionIDs = [resolvedID, action.id]
            } else {
                let synthesized = "\(Constants.customIdentifierPrefix)\(destinationURL.lastPathComponent)"
                installedPackageID = synthesized
                installedActionIDs = [synthesized]
            }
        }

        // File packages default to source "package" unless one was recorded.
        if let installedPackageID {
            if let source {
                prepareInstall(source: source, packageID: installedPackageID)
            } else if self.settingsStore?.get(.extensionSources)[installedPackageID] == nil {
                prepareInstall(source: ExtensionSource.package.rawValue, packageID: installedPackageID)
            }

            if let settings = self.settingsStore {
                let effectiveSource = settings.get(.extensionSources)[installedPackageID].flatMap(ExtensionSource.init)
                let currentTrust = settings.get(.extensionTrust)[installedPackageID]
                let isRevoked = currentTrust == ExtensionTrustState.revoked.rawValue
                if (effectiveSource == .store || effectiveSource == .package), !isRevoked {
                    if currentTrust != nil {
                        var trust = settings.get(.extensionTrust)
                        trust.removeValue(forKey: installedPackageID)
                        settings.set(.extensionTrust, value: trust)
                    }
                    var hashes = settings.get(.extensionTrustHashes)
                    if hashes.removeValue(forKey: installedPackageID) != nil {
                        settings.set(.extensionTrustHashes, value: hashes)
                    }
                    var schemes = settings.get(.extensionTrustHashSchemes)
                    if schemes.removeValue(forKey: installedPackageID) != nil {
                        settings.set(.extensionTrustHashSchemes, value: schemes)
                    }
                }
                let wasLoadedBeforeInstall = loadedActions.contains {
                    ActionIdentity.extensionPackageID(of: $0) == installedPackageID || $0.id == installedPackageID
                }
                if !isRevoked && !hadExistingPackageOnDisk && !wasLoadedBeforeInstall {
                    clearDisableSettings(for: installedPackageID, actionIDs: installedActionIDs)
                }
            }
        }

        await loadExtensions(from: targetDir)

        if let installedPackageID {
            let newlyInstalled = loadedActions.filter {
                ActionIdentity.extensionPackageID(of: $0) == installedPackageID || $0.id == installedPackageID
            }
            if !newlyInstalled.isEmpty {
                return newlyInstalled
            }
        }
        return loadedActions
    }

    private func validateIncomingPackage(
        at packageDir: URL,
        expectedPackageID: String?,
        requireCompatibleAppVersion: Bool
    ) throws {
        guard expectedPackageID != nil || requireCompatibleAppVersion else { return }

        guard let manifestURL = ExtensionManifestStore.manifestFileURL(in: packageDir),
              let data = try? Data(contentsOf: manifestURL) else {
            if requireCompatibleAppVersion {
                throw NSError(
                    domain: "ExtensionManager",
                    code: 422,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension update could not be read or is incompatible with this version of OpenClip.")]
                )
            }
            throw NSError(
                domain: "ExtensionManager",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension package does not match the requested identifier.")]
            )
        }

        // Check raw minOpenClipVersion before strict decoding so newer schema enums don't mask a version bump.
        if requireCompatibleAppVersion,
           let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rawMinVersion = rawObject["minOpenClipVersion"] as? String {
            try verifyCompatibility(required: rawMinVersion)
        }

        let manifest: ExtensionMetadata
        do {
            manifest = try ExtensionManifestStore.decodeManifest(from: data, in: packageDir)
        } catch {
            if requireCompatibleAppVersion {
                throw NSError(
                    domain: "ExtensionManager",
                    code: 422,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension update could not be read or is incompatible with this version of OpenClip.")]
                )
            }
            throw error
        }

        if let expectedPackageID, manifest.identifier != expectedPackageID {
            throw NSError(
                domain: "ExtensionManager",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension package does not match the requested identifier.")]
            )
        }

        if requireCompatibleAppVersion {
            try verifyCompatibility(required: manifest.minOpenClipVersion)
            var issues = ManifestValidator.shared.validate(manifest)
            issues.append(contentsOf: ManifestPackageValidation.validate(manifest, directory: packageDir))
            if !issues.isEmpty {
                throw NSError(
                    domain: "ExtensionManager",
                    code: 422,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension update could not be read or is incompatible with this version of OpenClip.")]
                )
            }
        }
    }

    private func verifyCompatibility(required: String?) throws {
        guard !ExtensionTrustGate.isCompatible(appVersion: appVersionProvider(), required: required) else {
            return
        }
        let versionText = required ?? ""
        throw NSError(
            domain: "ExtensionManager",
            code: 426,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "This extension requires OpenClip \(versionText) or newer.")]
        )
    }
    
    /// Seeds the source for `packageID` before a load, so store installs auto-trust during gating.
    public func prepareInstall(source: String, packageID: String) {
        guard let settings = self.settingsStore else { return }
        var sources = settings.get(.extensionSources)
        sources[packageID] = source
        settings.set(.extensionSources, value: sources)
    }

    public func setSource(_ source: String, for packageID: String) {
        guard let settings = self.settingsStore else { return }
        var sources = settings.get(.extensionSources)
        sources[packageID] = source
        settings.set(.extensionSources, value: sources)
    }
    
    /// Records the current content hash, marks the package trusted, and reloads. Fail-closed: persists
    /// nothing unless the fingerprint resolves.
    public func enablePackage(packageID: String, in directory: URL = Constants.extensionsDirectory) async {
        guard let settings = self.settingsStore else { return }
        guard let hash = ExtensionPackageHashResolver.packageHash(forPackageID: packageID, in: directory) else { return }
        var trust = settings.get(.extensionTrust)
        trust[packageID] = ExtensionTrustState.trusted.rawValue
        settings.set(.extensionTrust, value: trust)
        var hashes = settings.get(.extensionTrustHashes)
        hashes[packageID] = hash
        settings.set(.extensionTrustHashes, value: hashes)
        var schemes = settings.get(.extensionTrustHashSchemes)
        schemes[packageID] = ExtensionPackageHashResolver.currentSchemeVersion
        settings.set(.extensionTrustHashSchemes, value: schemes)
        await loadExtensions(from: directory)
    }
    
    /// Marks the package revoked (explicit user "no"); reload swaps its actions for the gated placeholder.
    public func disablePackage(packageID: String, in directory: URL = Constants.extensionsDirectory) async {
        guard let settings = self.settingsStore else { return }
        var trust = settings.get(.extensionTrust)
        trust[packageID] = ExtensionTrustState.revoked.rawValue
        settings.set(.extensionTrust, value: trust)
        await loadExtensions(from: directory)
    }

    /// Re-records the fingerprint after an authorized in-app edit. Only `trusted` packages are re-trusted;
    /// `revoked` and never-enabled (`seen`) packages keep their state, since a save is not consent.
    public func retrustAfterAuthorizedEdit(packageID: String, in directory: URL = Constants.extensionsDirectory) async {
        guard let settings = self.settingsStore else { return }
        guard settings.get(.extensionTrust)[packageID] == ExtensionTrustState.trusted.rawValue else {
            await loadExtensions(from: directory)
            return
        }
        await enablePackage(packageID: packageID, in: directory)
    }
    
    /// Removes the extension's directory or file, matched by manifest identifier (the prefix of action IDs).
    public func uninstallExtension(actionID: String, targetDir: URL = Constants.extensionsDirectory) async throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: targetDir, includingPropertiesForKeys: [.isDirectoryKey])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // Prefer an exact package identifier or exact action ID match over the prefix fallback, so
        // uninstalling a copy or a cross-namespaced action can't remove an unrelated package.
        let exactPackageURL = items.first { itemURL in
            let name = itemURL.lastPathComponent
            guard !name.hasPrefix("."), name != "__MACOSX" else { return false }
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return false
            }
            guard let manifestURL = ExtensionManifestStore.manifestFileURL(in: itemURL) else { return false }
            return ExtensionManifestStore.readManifest(at: manifestURL)?.identifier == actionID
        }
        let exactActionURL = exactPackageURL == nil ? items.first { itemURL in
            let name = itemURL.lastPathComponent
            guard !name.hasPrefix("."), name != "__MACOSX" else { return false }
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return false
            }
            guard let manifestURL = ExtensionManifestStore.manifestFileURL(in: itemURL),
                  let manifest = ExtensionManifestStore.readManifest(at: manifestURL) else {
                return false
            }
            return Self.allActionIDs(in: manifest).contains(actionID)
        } : nil
        let preferredURL = exactPackageURL ?? exactActionURL
        let searchItems = preferredURL.map { exactURL in
            [exactURL] + items.filter { $0 != exactURL }
        } ?? items
        var removed = false
        var removedPackageID: String?
        var removedActionIDs = Set<String>()

        for itemURL in searchItems {
            // Skip hidden/staging dirs
            guard !itemURL.lastPathComponent.hasPrefix("."), itemURL.lastPathComponent != "__MACOSX" else { continue }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDir) else { continue }

            var matched = false

            if isDir.boolValue {
                // Read manifest identifier directly — generated action IDs are "<identifier>.action.<n>"
                if let manifestURL = ExtensionManifestStore.manifestFileURL(in: itemURL),
                   let meta = ExtensionManifestStore.readManifest(at: manifestURL) {
                    // Match on a component boundary: com.foo must not match com.foobar.
                    let actionIDPrefix = meta.identifier + "."
                    let matchesIdentifier = actionID == meta.identifier || actionID.hasPrefix(actionIDPrefix)
                    // Also match any declared action id (including group children), so cross-namespaced or legacy actions stay removable.
                    let matchesAction = !matchesIdentifier && Self.allActionIDs(in: meta).contains(actionID)
                    if matchesIdentifier || matchesAction {
                        matched = true
                        removedPackageID = meta.identifier
                        removedActionIDs.formUnion(Self.allActionIDs(in: meta))
                        for (index, actionMeta) in meta.actions.enumerated() {
                            let id = ExtensionManager.uniformActionID(metadata: actionMeta, manifest: meta, index: index)
                            clearOptions(for: actionMeta, manifest: meta, actionID: id)
                        }
                    }
                }
            } else {
                // Match by the loader's exact id rules, never a filename substring: "a" is contained in "com.custom.alpha.sh".
                if ExtensionPackageHashResolver.matchesStandaloneFile(itemURL, packageID: actionID) {
                    matched = true
                    // The standalone script's chrome package id equals its action id.
                    removedPackageID = actionID
                    removedActionIDs.insert(actionID)
                }
            }

            if matched {
                try fm.removeItem(at: itemURL)
                removed = true
                break
            }
        }

        guard removed else {
            throw NSError(domain: "ExtensionManager", code: 404,
                          userInfo: [NSLocalizedDescriptionKey: "No extension found for action \(actionID)."])
        }
        if let packageID = removedPackageID, let settings = self.settingsStore {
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
            clearDisableSettings(for: packageID, actionIDs: removedActionIDs)
        }
        if let packageID = removedPackageID {
            let actionsToUnregister = loadedActions.filter {
                ActionIdentity.extensionPackageID(of: $0) == packageID || $0.id == packageID || $0.id.hasPrefix(packageID + ".")
            }
            for act in actionsToUnregister {
                onUnregister?(act.id)
            }
            loadedActions.removeAll {
                ActionIdentity.extensionPackageID(of: $0) == packageID || $0.id == packageID || $0.id.hasPrefix(packageID + ".")
            }
        } else {
            onUnregister?(actionID)
            loadedActions.removeAll(where: { $0.id == actionID })
        }
        await loadExtensions(from: targetDir)
    }

    private func clearDisableSettings(for packageID: String, actionIDs: Set<String>) {
        guard let settings = self.settingsStore else { return }
        var disabledPackages = settings.get(.disabledPackages)
        if disabledPackages.remove(packageID) != nil {
            settings.set(.disabledPackages, value: disabledPackages)
        }
        let matchesPackage: (String) -> Bool = { id in
            id == packageID || actionIDs.contains(id)
        }
        let disabledActionIDs = settings.get(.disabledActionIDs)
        let filteredDisabled = disabledActionIDs.filter { !matchesPackage($0) }
        if filteredDisabled.count != disabledActionIDs.count {
            settings.set(.disabledActionIDs, value: filteredDisabled)
        }
        let disabledContextualIDs = settings.get(.disabledContextualActionIDs)
        let filteredContextual = disabledContextualIDs.filter { !matchesPackage($0) }
        if filteredContextual.count != disabledContextualIDs.count {
            settings.set(.disabledContextualActionIDs, value: filteredContextual)
        }
    }

    nonisolated private static func allActionIDs(in manifest: ExtensionMetadata) -> Set<String> {
        var ids = Set<String>()
        func collectSubActions(_ subActions: [ExtensionActionMetadata], parentID: String) {
            for (subIndex, sub) in subActions.enumerated() where sub.kind != .group {
                let subID = "\(parentID).\(sub.id ?? String(subIndex))"
                ids.insert(subID)
            }
        }
        for (index, meta) in manifest.actions.enumerated() {
            let actionID = uniformActionID(metadata: meta, manifest: manifest, index: index)
            ids.insert(actionID)
            if let subActions = meta.subActions {
                collectSubActions(subActions, parentID: actionID)
            }
        }
        return ids
    }

    private func clearOptions(for metadata: ExtensionActionMetadata, manifest: ExtensionMetadata, actionID: String) {
        guard let optionWriter else { return }
        for option in (manifest.options ?? []) + (metadata.options ?? []) {
            optionWriter.clearValue(actionID: actionID, option: ExtensionOption(
                identifier: option.identifier,
                label: option.label,
                type: ExtensionOptionType(rawValue: option.type.lowercased()) ?? .string,
                defaultValue: option.defaultValue,
                options: option.values
            ))
        }
        guard metadata.kind == .group else { return }
        // Match the factory's group-relative IDs and its exclusion of nested groups.
        for (index, subAction) in (metadata.subActions ?? []).enumerated() where subAction.kind != .group {
            clearOptions(for: subAction, manifest: manifest, actionID: "\(actionID).\(subAction.id ?? String(index))")
        }
    }

    /// Clones an installed package under a unique copy id, copies its options, marks it trusted, and returns the new action ID.
    @discardableResult
    public func duplicateExtension(actionID: String, targetDir: URL = Constants.extensionsDirectory) async throws -> String {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: targetDir, includingPropertiesForKeys: [.isDirectoryKey])
        let suffix = UUID().uuidString.prefix(6).lowercased()

        for itemURL in items {
            // Skip hidden/staging dirs
            guard !itemURL.lastPathComponent.hasPrefix(".") else { continue }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                for fname in ExtensionManifestStore.candidateFileNames {
                    let manifestURL = itemURL.appendingPathComponent(fname)
                    guard let manifest = ExtensionManifestStore.readManifest(at: manifestURL) else { continue }

                    let actionIDPrefix = manifest.identifier + "."
                    let matchesPackage = actionID == manifest.identifier || actionID.hasPrefix(actionIDPrefix)

                    var targetActionIndex: Int?
                    for (index, actionMeta) in manifest.actions.enumerated() {
                        let id = ExtensionManager.uniformActionID(metadata: actionMeta, manifest: manifest, index: index)
                        if id == actionID {
                            targetActionIndex = index
                            break
                        }
                    }

                    if matchesPackage || targetActionIndex != nil {
                        let newPackageID = "\(manifest.identifier).copy.\(suffix)"
                        let newDirName = "\(itemURL.lastPathComponent)-copy-\(suffix)"
                        let destinationDirURL = targetDir.appendingPathComponent(newDirName)

                        try fm.copyItem(at: itemURL, to: destinationDirURL)

                        let destManifestURL = destinationDirURL.appendingPathComponent(fname)
                        let newPackageName = "\(manifest.name) Copy"

                        var newActions = manifest.actions
                        for i in 0..<newActions.count {
                            let oldMeta = newActions[i]
                            let updatedID: String?
                            if let oldID = oldMeta.id {
                                if oldID.contains(".") {
                                    let tail = oldID.split(separator: ".").last.map(String.init) ?? oldID
                                    updatedID = "\(newPackageID).\(tail)"
                                } else {
                                    // Namespace the bare id under the new package. A dotted id would escape the package,
                                    // so uninstallExtension could never match it.
                                    updatedID = "\(newPackageID).\(oldID)"
                                }
                            } else {
                                updatedID = nil
                            }
                            let title = oldMeta.title.map { "\($0) Copy" } ?? newPackageName
                            newActions[i] = ExtensionActionMetadata(
                                id: updatedID,
                                title: title,
                                icon: oldMeta.icon,
                                script: oldMeta.script,
                                url: oldMeta.url,
                                regex: oldMeta.regex,
                                type: oldMeta.type,
                                scriptCode: oldMeta.scriptCode,
                                requirements: oldMeta.requirements,
                                isAsync: oldMeta.isAsync,
                                options: oldMeta.options,
                                subActions: oldMeta.subActions,
                                keyPress: oldMeta.keyPress,
                                serviceName: oldMeta.serviceName,
                                shortcutName: oldMeta.shortcutName,
                                menuRelevance: oldMeta.menuRelevance,
                                loading: oldMeta.loading,
                                loadingMessage: oldMeta.loadingMessage,
                                secondary: oldMeta.secondary,
                                toast: oldMeta.toast,
                                secondaryToast: oldMeta.secondaryToast,
                                keywords: oldMeta.keywords,
                                inline: oldMeta.inline,
                                displayOnly: oldMeta.displayOnly,
                                localizedTitle: nil,
                                localizedLoadingMessage: oldMeta.localizedLoadingMessage,
                                output: oldMeta.output,
                                result: oldMeta.result,
                                presentation: oldMeta.presentation,
                                captureRtf: oldMeta.captureRtf,
                                captureHtml: oldMeta.captureHtml,
                                contextual: oldMeta.contextual,
                                display: oldMeta.display
                            )
                        }

                        let updatedManifest = ExtensionMetadata(
                            identifier: newPackageID,
                            name: newPackageName,
                            actions: newActions,
                            options: manifest.options,
                            version: manifest.version,
                            capabilities: manifest.capabilities,
                            minOpenClipVersion: manifest.minOpenClipVersion,
                            keywords: manifest.keywords,
                            localizedName: nil,
                            description: manifest.description,
                            localizedDescription: manifest.localizedDescription,
                            author: manifest.author,
                            output: manifest.output,
                            result: manifest.result,
                            presentation: manifest.presentation,
                            display: manifest.display
                        )

                        try ExtensionManifestStore.writeManifest(updatedManifest, to: destManifestURL)

                        if let optionReader, let optionWriter {
                            for (index, actionMeta) in manifest.actions.enumerated() {
                                let oldActionID = ExtensionManager.uniformActionID(metadata: actionMeta, manifest: manifest, index: index)
                                let newActionID = ExtensionManager.uniformActionID(metadata: newActions[index], manifest: updatedManifest, index: index)
                                let allOptions = (manifest.options ?? []) + (actionMeta.options ?? [])
                                for optMeta in allOptions {
                                    let opt = ExtensionOption(
                                        identifier: optMeta.identifier,
                                        label: optMeta.label,
                                        type: ExtensionOptionType(rawValue: optMeta.type) ?? .string,
                                        defaultValue: optMeta.defaultValue,
                                        options: optMeta.values
                                    )
                                    let val = optionReader.stringValue(actionID: oldActionID, option: opt)
                                    if !val.isEmpty && val != (opt.defaultValue ?? "") {
                                        optionWriter.setStringValue(val, actionID: newActionID, option: opt)
                                    }
                                }
                            }
                        }

                        let currentHash = ExtensionPackageHashResolver.packageHash(manifestURL: destManifestURL, manifest: updatedManifest)
                        if let settings = self.settingsStore {
                            var sources = settings.get(.extensionSources)
                            sources[newPackageID] = "developer"
                            settings.set(.extensionSources, value: sources)

                            var trust = settings.get(.extensionTrust)
                            trust[newPackageID] = "trusted"
                            settings.set(.extensionTrust, value: trust)

                            if let currentHash {
                                var hashes = settings.get(.extensionTrustHashes)
                                hashes[newPackageID] = currentHash
                                settings.set(.extensionTrustHashes, value: hashes)
                                var schemes = settings.get(.extensionTrustHashSchemes)
                                schemes[newPackageID] = ExtensionPackageHashResolver.currentSchemeVersion
                                settings.set(.extensionTrustHashSchemes, value: schemes)
                            }
                        }

                        await loadExtensions(from: targetDir)

                        let targetIndex = targetActionIndex ?? 0
                        let matchingActionID = ExtensionManager.uniformActionID(
                            metadata: newActions[targetIndex],
                            manifest: updatedManifest,
                            index: targetIndex
                        )
                        return matchingActionID
                    }
                    break
                }
            } else {
                let synthesized = "\(Constants.customIdentifierPrefix)\(itemURL.lastPathComponent)"
                let declaredID = ExtensionPackageHashResolver.declaredIdentifier(of: itemURL)
                if actionID == synthesized || actionID == declaredID {
                    let ext = itemURL.pathExtension
                    let base = itemURL.deletingPathExtension().lastPathComponent
                    let newFileName = ext.isEmpty ? "\(base) Copy \(suffix)" : "\(base) Copy \(suffix).\(ext)"
                    let destinationURL = targetDir.appendingPathComponent(newFileName)

                    try fm.copyItem(at: itemURL, to: destinationURL)

                    let newPackageID = "\(Constants.customIdentifierPrefix)\(newFileName)"
                    let currentHash = ExtensionPackageHashResolver.fileHash(destinationURL)

                    if let settings = self.settingsStore {
                        var sources = settings.get(.extensionSources)
                        sources[newPackageID] = "developer"
                        settings.set(.extensionSources, value: sources)

                        var trust = settings.get(.extensionTrust)
                        trust[newPackageID] = "trusted"
                        settings.set(.extensionTrust, value: trust)

                        if let currentHash {
                            var hashes = settings.get(.extensionTrustHashes)
                            hashes[newPackageID] = currentHash
                            settings.set(.extensionTrustHashes, value: hashes)
                            var schemes = settings.get(.extensionTrustHashSchemes)
                            schemes[newPackageID] = ExtensionPackageHashResolver.currentSchemeVersion
                            settings.set(.extensionTrustHashSchemes, value: schemes)
                        }
                    }

                    await loadExtensions(from: targetDir)
                    return newPackageID
                }
            }
        }

        throw NSError(domain: "ExtensionManager", code: 404, userInfo: [NSLocalizedDescriptionKey: "No extension found for action \(actionID)."])
    }
    
    /// Test-only: raw scan results, bypassing trust gating.
    nonisolated public static func scanActionsForTest(in url: URL, factory: (any ActionFactory)? = nil) async -> [any Action] {
        await scanDirectory(url, factory: factory).actions
    }

    nonisolated private static func scanDirectory(_ extensionsURL: URL, factory: (any ActionFactory)? = nil) async -> ExtensionScanResult {
        var newActions: [any Action] = []
        var packages: [String: ExtensionPrecomputedPackage] = [:]
        var seenPackageIDs = Set<String>()
        let fileManager = FileManager.default
        
        guard let items = try? fileManager.contentsOfDirectory(at: extensionsURL, includingPropertiesForKeys: [.isDirectoryKey])
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) else {
            return ExtensionScanResult(actions: [], packages: [:])
        }
        
        for itemURL in items {
            let itemName = itemURL.lastPathComponent
            guard !itemName.hasPrefix("."), itemName != "__MACOSX" else { continue }
            do {
                let resourceValues = try itemURL.resourceValues(forKeys: [.isDirectoryKey])
                let isDirectory = resourceValues.isDirectory ?? false
                
                if isDirectory {
                    // A manifest file marks a package; otherwise scan for standalone scripts.
                    let manifestFile = ExtensionManifestStore.manifestFileURL(in: itemURL)

                    if let manifestFile {
                        if let loaded = await loadManifestExtension(manifestURL: manifestFile, directoryURL: itemURL, factory: factory) {
                            guard seenPackageIDs.insert(loaded.packageID).inserted else {
                                Log.extensions.error("Skipping duplicate extension package identifier '\(loaded.packageID, privacy: .public)' at \(itemURL.path, privacy: .public)")
                                continue
                            }
                            packages[loaded.packageID] = loaded.package
                            newActions.append(contentsOf: loaded.actions)
                        }
                    } else {
                        if let dirItems = try? fileManager.contentsOfDirectory(at: itemURL, includingPropertiesForKeys: [.isDirectoryKey])
                            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                            for childURL in dirItems where !childURL.lastPathComponent.hasPrefix(".") {
                                let childResource = try? childURL.resourceValues(forKeys: [.isDirectoryKey])
                                if childResource?.isDirectory != true {
                                    if let action = await loadStandaloneScriptExtension(scriptURL: childURL) {
                                        let pkgID = ActionIdentity.extensionPackageID(of: action) ?? action.id
                                        guard seenPackageIDs.insert(pkgID).inserted else {
                                            Log.extensions.error("Skipping duplicate standalone extension identifier '\(pkgID, privacy: .public)' at \(childURL.path, privacy: .public)")
                                            continue
                                        }
                                        packages[pkgID] = ExtensionPrecomputedPackage(
                                            scriptURL: childURL,
                                            packageHash: ExtensionPackageHashResolver.fileHash(childURL)
                                        )
                                        newActions.append(action)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    if let action = await loadStandaloneScriptExtension(scriptURL: itemURL) {
                        let pkgID = ActionIdentity.extensionPackageID(of: action) ?? action.id
                        guard seenPackageIDs.insert(pkgID).inserted else {
                            Log.extensions.error("Skipping duplicate standalone extension identifier '\(pkgID, privacy: .public)' at \(itemURL.path, privacy: .public)")
                            continue
                        }
                        packages[pkgID] = ExtensionPrecomputedPackage(
                            scriptURL: itemURL,
                            packageHash: ExtensionPackageHashResolver.fileHash(itemURL)
                        )
                        newActions.append(action)
                    }
                }
            } catch {
                Log.extensions.error("Failed to load extension from \(itemURL.path, privacy: .public): \(error.localizedDescription)")
                continue
            }
        }
        
        return ExtensionScanResult(actions: newActions, packages: packages)
    }
    
    nonisolated private static func loadManifestExtension(manifestURL: URL, directoryURL: URL, factory: (any ActionFactory)? = nil) async -> (packageID: String, actions: [any Action], package: ExtensionPrecomputedPackage)? {
        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            Log.extensions.error("Failed to read extension manifest at \(manifestURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let manifest: ExtensionMetadata
        do {
            manifest = try ExtensionManifestStore.decodeManifest(from: data, in: directoryURL)
        } catch {
            Log.extensions.error("Failed to decode extension manifest at \(manifestURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }

        // Unknown kinds, missing required fields, unknown capabilities, or unsafe predicate files reject the whole package.
        let validator = ManifestValidator.shared
        var issues = validator.validate(manifest)
        issues.append(contentsOf: ManifestPackageValidation.validate(manifest, directory: directoryURL))
        guard issues.isEmpty else {
            let details = issues.map(\.description).joined(separator: "; ")
            Log.extensions.error("Extension manifest rejected at \(manifestURL.path, privacy: .public): \(details, privacy: .public)")
            return nil
        }
        let warnings = validator.validateWarnings(manifest)
        for warning in warnings {
            Log.extensions.warning("Extension manifest warning at \(manifestURL.path, privacy: .public): \(warning.description, privacy: .public)")
        }
        let fingerprint = ContentFingerprint.sha256Hex(data)
        Log.extensions.notice("Loaded extension manifest \(manifest.identifier, privacy: .public) (v\(manifest.version ?? "-", privacy: .public), schema \(validator.schemaVersion, privacy: .public), \(manifest.actions.count) action(s), sha256 \(fingerprint, privacy: .public))")

        var actions: [any Action] = []
        for (index, actionMeta) in manifest.actions.enumerated() {
            if let factory {
                // `.group` entries flatten into a GroupAction row plus sub-actions.
                actions.append(contentsOf: await factory.createActions(metadata: actionMeta, manifest: manifest, directoryURL: directoryURL, index: index))
            } else if actionMeta.kind != .group {
                let actionId = uniformActionID(metadata: actionMeta, manifest: manifest, index: index)
                let title = actionMeta.title ?? manifest.name
                let icon = parseIcon(actionMeta.icon, directoryURL: directoryURL)
                let regex = actionMeta.regex
                // Stamp the package id as chrome.source (not the action id) so the trust gate groups by package.
                let extensionChrome = ActionChrome(
                    badge: .extensionPkg(manifest.name),
                    rowStyle: .standard,
                    popupBehavior: .perform,
                    source: .extensionPkg(packageID: manifest.identifier)
                )
                
                if let urlTemplate = actionMeta.url {
                    let action = URLTemplateAction(id: actionId, title: title, icon: icon, urlTemplate: urlTemplate, regexPattern: regex, chrome: extensionChrome)
                    actions.append(action)
                } else {
                    let scriptName = actionMeta.script ?? Constants.defaultScriptName
                    let scriptURL = directoryURL.appendingPathComponent(scriptName)
                    guard !scriptName.hasPrefix("/"),
                          !scriptName.hasPrefix("~"),
                          !scriptName.contains(":"),
                          Constants.isPathSafe(destinationURL: scriptURL, baseDirectory: directoryURL),
                          scriptURL.standardized.path != directoryURL.standardized.path else {
                        Log.extensions.error("Script path escapes extension directory: \(scriptName, privacy: .public)")
                        continue
                    }
                    let action = ScriptAction(id: actionId, title: title, icon: icon, scriptURL: scriptURL, chrome: extensionChrome)
                    actions.append(action)
                }
            }
        }
        
        let packageHash = ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest)
        return (
            manifest.identifier,
            actions,
            ExtensionPrecomputedPackage(
                manifest: manifest,
                manifestURL: manifestURL,
                minOpenClipVersion: manifest.minOpenClipVersion,
                packageHash: packageHash
            )
        )
    }

    nonisolated private static func loadStandaloneScriptExtension(scriptURL: URL) async -> (any Action)? {
        let content = (try? String(contentsOf: scriptURL, encoding: .utf8)) ?? ""
        if let parsedAction = await OpenClipSnippetParser.parse(snippet: content) {
            return parsedAction
        }
        
        let lines = content.components(separatedBy: .newlines).prefix(Constants.maxHeaderLinesToScan)
        
        var title: String?
        var iconStr: String?
        var identifier: String?
        var urlTemplate: String?
        var regexPattern: String?
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(Constants.titlePrefixHash) || trimmed.hasPrefix(Constants.titlePrefixSlash) || trimmed.hasPrefix("// name:") {
                title = extractHeaderValue(trimmed)
            } else if trimmed.hasPrefix(Constants.iconPrefixHash) || trimmed.hasPrefix(Constants.iconPrefixSlash) || trimmed.hasPrefix("// icon:") {
                iconStr = extractHeaderValue(trimmed)
            } else if trimmed.hasPrefix(Constants.identifierPrefixHash) || trimmed.hasPrefix(Constants.identifierPrefixSlash) || trimmed.hasPrefix("// identifier:") {
                identifier = extractHeaderValue(trimmed)
            } else if trimmed.hasPrefix("// url:") || trimmed.hasPrefix("# url:") {
                urlTemplate = extractHeaderValue(trimmed)
            } else if trimmed.hasPrefix("// regex:") || trimmed.hasPrefix("# regex:") {
                regexPattern = extractHeaderValue(trimmed)
            }
        }
        
        guard let parsedTitle = title, !parsedTitle.isEmpty else { return nil }
        
        let actionId = identifier ?? "\(Constants.customIdentifierPrefix)\(scriptURL.lastPathComponent)"
        let icon = parseIcon(iconStr, directoryURL: scriptURL.deletingLastPathComponent())
        if let template = urlTemplate, !template.isEmpty {
            return URLTemplateAction(id: actionId, title: parsedTitle, icon: icon, urlTemplate: template, regexPattern: regexPattern)
        }
        
        if FileManager.default.isExecutableFile(atPath: scriptURL.path) || scriptURL.pathExtension == "sh" || scriptURL.pathExtension == "py" || scriptURL.pathExtension == "js" {
            return ScriptAction(id: actionId, title: parsedTitle, icon: icon, scriptURL: scriptURL)
        }
        
        return nil
    }



    
    nonisolated private static func extractHeaderValue(_ line: String) -> String {
        return String(line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).last ?? "").trimmingCharacters(in: .whitespaces)
    }
    
    nonisolated public static func parseIcon(_ iconStr: String?, directoryURL: URL) -> ActionIcon {
        ActionIcon.resolve(from: iconStr, relativeTo: directoryURL)
    }

    /// Explicit `metadata.id` wins (bare slugs get the package prefix); else `<identifier>.action.<index>`.
    nonisolated public static func uniformActionID(metadata: ExtensionActionMetadata, manifest: ExtensionMetadata, index: Int) -> String {
        if let id = metadata.id {
            return id.contains(".") ? id : "\(manifest.identifier).\(id)"
        }
        return "\(manifest.identifier).action.\(index)"
    }

    /// Validates zip entry paths (`unzip -Z1`) before extraction, against Zip-Slip.
    public static func validateZipEntries(at zipURL: URL, stagingDir: URL) async throws {
        let listOutput = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-Z1", zipURL.path],
            environment: [:]
        ))

        let lines = listOutput.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines) }
        for entry in lines {
            guard !entry.isEmpty else { continue }
            if entry.hasPrefix("/") || entry.contains("../") || entry.contains("/..") || entry == ".." {
                throw NSError(domain: "ExtensionManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "Archive contains an unsafe entry path: \(entry)"])
            }
            let candidateURL = stagingDir.appendingPathComponent(entry)
            guard Constants.isPathSafe(destinationURL: candidateURL, baseDirectory: stagingDir) else {
                throw NSError(domain: "ExtensionManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "Archive entry is outside staging directory: \(entry)"])
            }
        }

        // Reject symlink entries: a later entry could follow one to write outside stagingDir.
        let verboseOutput = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-Z", "-v", zipURL.path],
            environment: [:]
        ))
        if let symlinkName = firstSymlinkEntry(in: verboseOutput.stdout) {
            throw NSError(domain: "ExtensionManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "Archive contains a symbolic-link entry: \(symlinkName)"])
        }
    }

    /// Non-hidden folder name for a zip archive whose manifest sits at the archive root.
    private static func resolvedRootZipFolderName(stagingDir: URL, sourceURL: URL) -> String {
        if let manifestURL = ExtensionManifestStore.manifestFileURL(in: stagingDir),
           let manifest = ExtensionManifestStore.readManifest(at: manifestURL) {
            let trimmed = manifest.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !trimmed.hasPrefix("."),
               !trimmed.contains("/"),
               !trimmed.contains("\\"),
               !trimmed.contains("..") {
                return trimmed.hasSuffix(".openclipext") ? trimmed : "\(trimmed).openclipext"
            }
        }
        let stem = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = stem.isEmpty || stem.contains("/") || stem.contains("\\") || stem.contains("..")
            ? "extension-\(UUID().uuidString.prefix(8))"
            : stem
        return base.hasSuffix(".openclipext") ? base : "\(base).openclipext"
    }

    /// First symlink entry (S_IFLNK in the Unix mode bits) in `unzip -Z -v` output.
    nonisolated static func firstSymlinkEntry(in verboseOutput: String) -> String? {
        var inEntry = false
        var currentName: String?
        var expectingName = false
        for line in verboseOutput.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Consume expected filename before record-header matching so entry names starting with
            // "Central directory entry" cannot reset the parser and hide symlinks.
            if expectingName {
                currentName = trimmed
                expectingName = false
            } else if trimmed.hasPrefix("Central directory entry") {
                inEntry = true
                currentName = nil
                expectingName = false
            } else if currentName == nil && trimmed.hasPrefix("---") {
                expectingName = true
            } else if inEntry, trimmed.hasPrefix("Unix file attributes") {
                guard let octal = unixModeOctal(from: trimmed) else { continue }
                if octal & 0o170000 == 0o120000 {
                    return (currentName?.isEmpty == false ? currentName : nil) ?? "unknown"
                }
            }
        }
        return nil
    }

    /// Extracts the octal mode (e.g. `120777`) from a `Unix file attributes (120777 octal):` line.
    nonisolated private static func unixModeOctal(from attributeLine: String) -> Int? {
        guard let open = attributeLine.firstIndex(of: "("),
              let close = attributeLine[open...].firstIndex(of: ")") else { return nil }
        let content = attributeLine[attributeLine.index(after: open)..<close]
        let octal = content.split(separator: " ").first ?? content
        return Int(octal, radix: 8)
    }
}
