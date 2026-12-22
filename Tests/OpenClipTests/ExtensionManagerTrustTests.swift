import XCTest
@testable import OpenClip
@testable import Core

final class ExtensionManagerTrustTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    @MainActor
    private func writePackage(packageID: String, name: String, script: String = "echo hi", version: String? = nil) throws {
        let pkg = tempDir.appendingPathComponent("\(name).openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let versionField = version.map { ",\"version\":\"\($0)\"" } ?? ""
        try """
        {"identifier":"\(packageID)","name":"\(name)"\(versionField),"actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: pkg.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try script.write(to: pkg.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)
    }

    @MainActor
    func testConfiguredManagerGatesNewLocalPackage() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.gate", name: "Gate")

        var events: [ExtensionTrustChange] = []
        manager.onTrustChange = { events.append($0) }

        // First load = migration: the package auto-trusts.
        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 1)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrustMigrated), true)
        XCTAssertTrue(events.isEmpty)

        // A second new package after migration is silently gated.
        try writePackage(packageID: "com.t.gate2", name: "Gate2")
        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 2)
        let gated = try XCTUnwrap(manager.loadedActions.first { $0 is GatedExtensionAction } as? GatedExtensionAction)
        XCTAssertEqual(gated.packageID, "com.t.gate2")
        XCTAssertEqual(gated.reason, .notEnabled)
        XCTAssertTrue(events.isEmpty)
    }

    @MainActor
    func testEnableThenTamperFlow() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.tf", name: "TF")
        manager.prepareInstall(source: "package", packageID: "com.t.tf")

        var events: [ExtensionTrustChange] = []
        manager.onTrustChange = { events.append($0) }

        await manager.loadExtensions(from: tempDir) // migration → trusted
        let hash = store.get(.extensionTrustHashes)["com.t.tf"]
        XCTAssertNotNil(hash)

        // Tamper: edit the script, reload → gated + trust seen (silent, no events).
        try writePackage(packageID: "com.t.tf", name: "TF", script: "echo edited")
        await manager.loadExtensions(from: tempDir)
        let gated = try XCTUnwrap(manager.loadedActions.first as? GatedExtensionAction)
        XCTAssertEqual(gated.reason, .filesChanged)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.tf"], "seen")
        XCTAssertTrue(events.isEmpty)

        // Re-enable through the trust-model API → trusted + hash recorded + real actions back.
        await manager.enablePackage(packageID: "com.t.tf", in: tempDir)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.tf"], "trusted")
        XCTAssertEqual(store.get(.extensionTrustHashes)["com.t.tf"]?.count, 64)

        await manager.disablePackage(packageID: "com.t.tf", in: tempDir)
        let revoked = try XCTUnwrap(manager.loadedActions.first as? GatedExtensionAction)
        XCTAssertEqual(revoked.reason, .revoked)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.tf"], "revoked")
    }

    @MainActor
    func testFingerprintSchemeUpgradeKeepsTrustedPackageEnabled() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.scheme", name: "Scheme")
        // Mirrors the reported store package: a hidden dotfile the v1.11 fingerprint started hashing.
        try "node_modules\n".write(
            to: tempDir.appendingPathComponent("Scheme.openclipext/.gitignore"),
            atomically: true,
            encoding: .utf8
        )

        // Pre-upgrade state: a trusted package and the baseline the retired scheme produced for
        // these bytes (hidden files excluded).
        let scanned = await ExtensionManager.scanActionsForTest(in: tempDir)
        let legacyHash = try XCTUnwrap(ExtensionPackageHashResolver.baselineHash(for: scanned[0], in: tempDir, scheme: 0))
        store.set(.extensionTrustMigrated, value: true)
        store.set(.extensionTrust, value: ["com.t.scheme": "trusted"])
        store.set(.extensionTrustHashes, value: ["com.t.scheme": legacyHash])

        await manager.loadExtensions(from: tempDir)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction, "a verified fingerprint-scheme upgrade must not disable a trusted package")
        XCTAssertEqual(store.get(.extensionTrust)["com.t.scheme"], "trusted")
        XCTAssertEqual(store.get(.extensionTrustHashes)["com.t.scheme"]?.count, 64)
        XCTAssertEqual(store.get(.extensionTrustHashSchemes)["com.t.scheme"], ExtensionPackageHashResolver.currentSchemeVersion)

        // Under the current scheme the tamper-watch still works.
        try writePackage(packageID: "com.t.scheme", name: "Scheme", script: "echo edited")
        await manager.loadExtensions(from: tempDir)
        let gated = try XCTUnwrap(manager.loadedActions.first as? GatedExtensionAction)
        XCTAssertEqual(gated.reason, .filesChanged)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.scheme"], "seen")
    }

    @MainActor
    func testFingerprintSchemeMigrationWaitsForMissingPackage() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        store.set(.extensionTrustMigrated, value: true)

        // Record a legacy baseline, then remove the package: the first upgraded launch sees nothing.
        try writePackage(packageID: "com.t.late", name: "Late")
        let scanned = await ExtensionManager.scanActionsForTest(in: tempDir)
        let legacyHash = try XCTUnwrap(ExtensionPackageHashResolver.baselineHash(for: scanned[0], in: tempDir, scheme: 0))
        store.set(.extensionTrust, value: ["com.t.late": "trusted"])
        store.set(.extensionTrustHashes, value: ["com.t.late": legacyHash])
        try FileManager.default.removeItem(at: tempDir.appendingPathComponent("Late.openclipext"))

        await manager.loadExtensions(from: tempDir)
        XCTAssertNil(store.get(.extensionTrustHashSchemes)["com.t.late"], "a package missing from the scan must not advance any global marker")

        // When it reappears, the per-package migration still runs and the package stays enabled.
        try writePackage(packageID: "com.t.late", name: "Late")
        await manager.loadExtensions(from: tempDir)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrustHashSchemes)["com.t.late"], ExtensionPackageHashResolver.currentSchemeVersion)
    }

    @MainActor
    func testDeveloperLiveHotReloadAutoRehashes() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.dev", name: "Dev")
        manager.prepareInstall(source: "developer", packageID: "com.t.dev")

        var events: [ExtensionTrustChange] = []
        manager.onTrustChange = { events.append($0) }

        await manager.loadExtensions(from: tempDir) // migration → trusted
        let initialHash = store.get(.extensionTrustHashes)["com.t.dev"]
        XCTAssertNotNil(initialHash)

        // Developer packages auto-rehash on edit and stay runnable.
        try writePackage(packageID: "com.t.dev", name: "Dev", script: "echo updated")
        await manager.loadExtensions(from: tempDir)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.dev"], "trusted")
        let updatedHash = store.get(.extensionTrustHashes)["com.t.dev"]
        XCTAssertNotEqual(initialHash, updatedHash)
        XCTAssertTrue(events.isEmpty)
    }

    @MainActor
    func testPrepareInstallMarksStoreSourceAndAutoTrusts() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.prep", name: "Prep")

        manager.prepareInstall(source: "store", packageID: "com.t.prep")
        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(store.get(.extensionSources)["com.t.prep"], "store")
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction, "store installs auto-trust")
        XCTAssertEqual(store.get(.extensionTrust)["com.t.prep"], "trusted")
    }

    @MainActor
    func testStandaloneScriptWithDeclaredIdentifierStaysEnabled() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        manager.actionFactory = DefaultActionFactory()
        defer { manager.actionFactory = nil }

        // Package id comes from the `// identifier:` header, not the filename; packageHash must resolve it.
        let scriptURL = tempDir.appendingPathComponent("myid.sh")
        try """
        // identifier: com.myid
        // Title: My ID Script
        #!/bin/sh
        echo hi
        """.write(to: scriptURL, atomically: true, encoding: .utf8)

        var events: [ExtensionTrustChange] = []
        manager.onTrustChange = { events.append($0) }

        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 1)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrust)["com.myid"], "trusted")

        // Enabling records the hash via packageHash(forPackageID:), which must resolve the declared id.
        await manager.enablePackage(packageID: "com.myid", in: tempDir)
        XCTAssertEqual(store.get(.extensionTrustHashes)["com.myid"]?.count, 64)

        // Reload after enable must not flip the package to tampered.
        await manager.loadExtensions(from: tempDir)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertTrue(events.isEmpty)
    }

    @MainActor
    func testEnablePackageFailsClosedWhenFingerprintUnresolvable() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.enil", name: "ENil")
        store.set(.extensionTrust, value: ["com.t.enil": "seen"])

        // Unreadable manifest: no fingerprint resolves, so enablePackage must persist nothing.
        try FileManager.default.removeItem(at: tempDir.appendingPathComponent("ENil.openclipext").appendingPathComponent("openclip.json"))
        await manager.enablePackage(packageID: "com.t.enil", in: tempDir)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.enil"], "seen", "trust must not be persisted without a fingerprint")
        XCTAssertNil(store.get(.extensionTrustHashes)["com.t.enil"], "no hash may be recorded")
    }

    @MainActor
    func testRetrustAfterAuthorizedEditPreservesRevokedAndSeenStates() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        try writePackage(packageID: "com.t.edit", name: "Edit")
        manager.prepareInstall(source: "package", packageID: "com.t.edit")
        await manager.loadExtensions(from: tempDir) // migration → trusted

        // Trusted + authorized edit → re-trusted with a fresh fingerprint (the normal flow).
        try writePackage(packageID: "com.t.edit", name: "Edit", script: "echo edited")
        await manager.retrustAfterAuthorizedEdit(packageID: "com.t.edit", in: tempDir)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.edit"], "trusted")
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)

        // Revoked + edit → stays revoked: a config-sheet save must not re-enable the package.
        await manager.disablePackage(packageID: "com.t.edit", in: tempDir)
        try writePackage(packageID: "com.t.edit", name: "Edit", script: "echo edited-again")
        await manager.retrustAfterAuthorizedEdit(packageID: "com.t.edit", in: tempDir)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.edit"], "revoked")
        let revoked = try XCTUnwrap(manager.loadedActions.first as? GatedExtensionAction)
        XCTAssertEqual(revoked.reason, .revoked)

        // Seen (never enabled) + edit → stays seen: an edit save is not consent.
        store.set(.extensionTrust, value: ["com.t.edit": "seen"])
        await manager.retrustAfterAuthorizedEdit(packageID: "com.t.edit", in: tempDir)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.edit"], "seen")
    }

    @MainActor
    func testUnconfiguredManagerSkipsGatingEntirely() async throws {
        // A nil settingsStore disables gating entirely.
        let manager = ExtensionManager.shared
        manager.settingsStore = nil
        try writePackage(packageID: "com.t.raw", name: "Raw")
        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 1)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
    }

    @MainActor
    func testStoreInstallClearsLeftoverSeenAndStaleHash() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store

        let sourceDir = tempDir.appendingPathComponent("src")
        let installDir = tempDir.appendingPathComponent("ext")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)

        let pkg = sourceDir.appendingPathComponent("Reinstall.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.reinstall","name":"Reinstall","actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: pkg.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo v2".write(to: pkg.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        // Simulate leftover state from a manually deleted folder: "seen" or stale "trusted" hash.
        store.set(.extensionTrustMigrated, value: true)
        store.set(.extensionTrust, value: ["com.t.reinstall": "seen"])
        store.set(.extensionTrustHashes, value: ["com.t.reinstall": "stale-old-hash"])

        let actions = try await manager.installExtension(from: pkg, targetDir: installDir, source: "store")
        XCTAssertEqual(actions.count, 1)
        XCTAssertFalse(actions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.reinstall"], "trusted")
        XCTAssertNotEqual(store.get(.extensionTrustHashes)["com.t.reinstall"], "stale-old-hash")
    }

    @MainActor
    func testUpdatePreservesRevokedAndRejectsIncompatibleMinOpenClipVersionBeforeOverwrite() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        manager.appVersionProvider = { "1.5.0" }

        let sourceDir = tempDir.appendingPathComponent("src")
        let installDir = tempDir.appendingPathComponent("ext")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)

        let v1Pkg = sourceDir.appendingPathComponent("Upd.openclipext")
        try FileManager.default.createDirectory(at: v1Pkg, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.upd","name":"Upd","version":"1.0.0","actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: v1Pkg.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo v1".write(to: v1Pkg.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        _ = try await manager.installExtension(from: v1Pkg, targetDir: installDir, source: "store")
        XCTAssertEqual(store.get(.extensionTrust)["com.t.upd"], "trusted")

        // Incompatible update (requires 2.0.0) must throw BEFORE touching the installed v1 folder.
        let v2Incompatible = sourceDir.appendingPathComponent("v2_bad/Upd.openclipext")
        try FileManager.default.createDirectory(at: v2Incompatible, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.upd","name":"Upd","version":"2.0.0","minOpenClipVersion":"2.0.0","actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: v2Incompatible.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo v2-bad".write(to: v2Incompatible.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        do {
            _ = try await manager.installExtension(
                from: v2Incompatible,
                targetDir: installDir,
                source: "store",
                expectedPackageID: "com.t.upd",
                requireCompatibleAppVersion: true
            )
            XCTFail("Expected incompatible update to throw")
        } catch {
            let existingScript = try String(contentsOf: installDir.appendingPathComponent("Upd.openclipext/main.sh"), encoding: .utf8)
            XCTAssertEqual(existingScript, "echo v1")
            XCTAssertEqual(store.get(.extensionTrust)["com.t.upd"], "trusted")
        }

        // Revoked package stays revoked across installs and updates (including decoy installs).
        await manager.disablePackage(packageID: "com.t.upd", in: installDir)
        let v2Compatible = sourceDir.appendingPathComponent("v2_ok/Upd.openclipext")
        try FileManager.default.createDirectory(at: v2Compatible, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.upd","name":"Upd","version":"1.1.0","minOpenClipVersion":"1.4.0","actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: v2Compatible.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo v2-ok".write(to: v2Compatible.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        let updatedActions = try await manager.installExtension(
            from: v2Compatible,
            targetDir: installDir,
            source: "store",
            expectedPackageID: "com.t.upd",
            requireCompatibleAppVersion: true
        )
        XCTAssertEqual(store.get(.extensionTrust)["com.t.upd"], "revoked")
        XCTAssertTrue(updatedActions.first is GatedExtensionAction)

        // Default install (without explicit enable) also preserves revoked, and rejects mismatched expectedPackageID.
        let decoy = sourceDir.appendingPathComponent("decoy/Decoy.openclipext")
        try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.upd","name":"Decoy","version":"1.2.0","actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: decoy.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo decoy".write(to: decoy.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        let postDecoy = try await manager.installExtension(from: decoy, targetDir: installDir, source: "store")
        XCTAssertEqual(store.get(.extensionTrust)["com.t.upd"], "revoked")
        XCTAssertTrue(postDecoy.first is GatedExtensionAction)

        do {
            _ = try await manager.installExtension(
                from: decoy,
                targetDir: installDir,
                source: "store",
                expectedPackageID: "com.t.emoji"
            )
            XCTFail("Expected mismatched expectedPackageID to throw")
        } catch {
            // Expected rejection before replacing files on disk.
        }

        // Unreadable / undecodable update manifest must also abort before overwriting v1.
        await manager.enablePackage(packageID: "com.t.upd", in: installDir)
        let unreadable = sourceDir.appendingPathComponent("bad_json/Upd.openclipext")
        try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.upd","name":"Upd","minOpenClipVersion":"99.0.0","actions":[{"title":"Run","type":"future_kind"}]}
        """.write(to: unreadable.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        do {
            _ = try await manager.installExtension(
                from: unreadable,
                targetDir: installDir,
                source: "store",
                expectedPackageID: "com.t.upd",
                requireCompatibleAppVersion: true
            )
            XCTFail("Expected unreadable/incompatible update to throw")
        } catch {
            let currentScript = try String(contentsOf: installDir.appendingPathComponent("Upd.openclipext/main.sh"), encoding: .utf8)
            XCTAssertEqual(currentScript, "echo v2-ok")
        }
    }

    @MainActor
    func testUninstallClearsDisabledPackagesAndActionIDs() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store

        let sourceDir = tempDir.appendingPathComponent("src")
        let installDir = tempDir.appendingPathComponent("ext")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)

        let pkg = sourceDir.appendingPathComponent("Clean.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.clean","name":"Clean","actions":[
            {"id":"run","title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: pkg.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo hi".write(to: pkg.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        _ = try await manager.installExtension(from: pkg, targetDir: installDir, source: "store")
        store.set(.disabledPackages, value: ["com.t.clean", "com.t.other", "com.t.clean.copy.123456"])
        store.set(.disabledActionIDs, value: ["com.t.clean.run", "com.t.clean.copy.123456.run", "com.t.clean.other.run", "builtin.copy"])
        store.set(.disabledContextualActionIDs, value: ["com.t.clean.run", "com.t.clean.copy.123456.run", "builtin.define"])

        try await manager.uninstallExtension(actionID: "com.t.clean", targetDir: installDir)
        XCTAssertEqual(store.get(.disabledPackages), ["com.t.other", "com.t.clean.copy.123456"])
        XCTAssertEqual(store.get(.disabledActionIDs), ["com.t.clean.copy.123456.run", "com.t.clean.other.run", "builtin.copy"])
        XCTAssertEqual(store.get(.disabledContextualActionIDs), ["com.t.clean.copy.123456.run", "builtin.define"])
    }

    @MainActor
    func testZipInstallSkipsMacOSXMetadataDirectory() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store

        let staging = tempDir.appendingPathComponent("zip_src")
        let macosxDir = staging.appendingPathComponent("__MACOSX/RealExt.openclipext")
        let realDir = staging.appendingPathComponent("RealExt.openclipext")
        let installDir = tempDir.appendingPathComponent("ext")
        try FileManager.default.createDirectory(at: macosxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)

        try Data("appledouble".utf8).write(to: macosxDir.appendingPathComponent("._openclip.json"))
        try """
        {"identifier":"com.t.zipclean","name":"ZipClean","actions":[
            {"title":"Run","type":"url","url":"https://example.com/{query}"}]}
        """.write(to: realDir.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)

        let zipURL = tempDir.appendingPathComponent("RealExt.openclipext.zip")
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "cd \"$1\" && /usr/bin/zip -qr \"$2\" __MACOSX RealExt.openclipext", "sh", staging.path, zipURL.path],
            environment: [:]
        ))

        let actions = try await manager.installExtension(from: zipURL, targetDir: installDir, source: "store")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installDir.appendingPathComponent("__MACOSX").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: installDir.appendingPathComponent("RealExt.openclipext").path))
        XCTAssertEqual(actions.count, 1)
        XCTAssertFalse(actions[0] is GatedExtensionAction)
    }

    @MainActor
    func testStandaloneSnippetAndURLScriptStayEnabledAcrossReloads() async throws {
        let store = MemorySettingsStore()
        let manager = ExtensionManager.shared
        manager.settingsStore = store
        manager.actionFactory = DefaultActionFactory()
        defer { manager.actionFactory = nil }

        let snippetURL = tempDir.appendingPathComponent("lookup.txt")
        try """
        #openclip
        # ID: lookup
        # Name: Quick Lookup
        # URL: https://example.com/?q={query}
        """.write(to: snippetURL, atomically: true, encoding: .utf8)

        let urlScriptURL = tempDir.appendingPathComponent("docs.sh")
        try """
        // identifier: com.t.urlscript
        // Title: Docs Search
        // url: https://docs.example.com/{query}
        """.write(to: urlScriptURL, atomically: true, encoding: .utf8)

        let nodeScriptURL = tempDir.appendingPathComponent("node_tool.js")
        try """
        #!/usr/bin/env node
        // identifier: com.t.nodetool
        // Title: Node Tool
        console.log("hi");
        """.write(to: nodeScriptURL, atomically: true, encoding: .utf8)

        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 3)
        XCTAssertTrue(manager.loadedActions.allSatisfy { !($0 is GatedExtensionAction) })
        XCTAssertTrue(manager.loadedActions.contains { $0.id == "lookup" })
        XCTAssertTrue(manager.loadedActions.first(where: { $0.id == "com.t.nodetool" }) is ScriptAction)
        XCTAssertEqual(store.get(.extensionTrust)["lookup"], "trusted")
        XCTAssertEqual(store.get(.extensionTrust)["com.t.urlscript"], "trusted")
        XCTAssertEqual(store.get(.extensionTrust)["com.t.nodetool"], "trusted")

        // Subsequent reload after migration must keep all three trusted.
        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 3)
        XCTAssertTrue(manager.loadedActions.allSatisfy { !($0 is GatedExtensionAction) })

        // Snippet must also be uninstallable by its exact package/action id.
        try await manager.uninstallExtension(actionID: "lookup", targetDir: tempDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snippetURL.path))
    }

    @MainActor
    func testDuplicatePackageIDFoldersStayTrustedAcrossEnableAndReload() async throws {
        let store = MemorySettingsStore()
        store.set(.extensionTrustMigrated, value: true)
        let manager = ExtensionManager.shared
        manager.settingsStore = store

        let first = tempDir.appendingPathComponent("a_first.openclipext")
        let second = tempDir.appendingPathComponent("b_second.openclipext")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        let manifest = #"{"identifier":"com.t.dup","name":"Dup","actions":[{"id":"run","title":"Run","type":"shell","script":"main.sh"}]}"#
        try manifest.write(to: first.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try manifest.write(to: second.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try "echo first".write(to: first.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)
        try "echo second".write(to: second.appendingPathComponent("main.sh"), atomically: true, encoding: .utf8)

        await manager.loadExtensions(from: tempDir)
        let initialGated = try XCTUnwrap(manager.loadedActions.first as? GatedExtensionAction)
        XCTAssertEqual(initialGated.reason, .notEnabled)

        await manager.enablePackage(packageID: "com.t.dup", in: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 1)
        XCTAssertFalse(manager.loadedActions[0] is GatedExtensionAction)
        XCTAssertEqual(store.get(.extensionTrust)["com.t.dup"], "trusted")

        let located = try XCTUnwrap(ExtensionManifestStore.locateManifest(for: manager.loadedActions[0], in: tempDir))
        XCTAssertEqual(located.manifestURL.deletingLastPathComponent().lastPathComponent, "a_first.openclipext")
    }

    @MainActor
    func testUpdateManagerReportsInstalledVersionsAndRefreshesOnceAfterUpdateAll() async throws {
        try writePackage(packageID: "com.t.one", name: "One", version: "1.0.0")
        try writePackage(packageID: "com.t.two", name: "Two", version: "1.2.0")
        let storeItems = [
            ExtensionItem(
                id: "com.t.one",
                name: "One",
                description: "",
                author: "",
                icon: "",
                downloadCount: 0,
                downloadURL: "https://getopenclip.app/packages/one.zip",
                version: "2.0.0"
            ),
            ExtensionItem(
                id: "com.t.two",
                name: "Two",
                description: "",
                author: "",
                icon: "",
                downloadCount: 0,
                downloadURL: "https://getopenclip.app/packages/two.zip",
                version: "2.1.0"
            )
        ]
        var fetchCalls = 0
        var fetchLimits: [Int] = []
        var installedPackages: [String] = []
        let manager = ExtensionUpdateManager(
            settings: MemorySettingsStore(),
            appVersionProvider: { "9.0.0" },
            extensionsDirectory: { self.tempDir },
            fetchPage: { page, limit in
                fetchCalls += 1
                fetchLimits.append(limit)
                guard page == 1 else { return nil }
                return ExtensionsPageResponse(
                    extensions: storeItems,
                    page: 1,
                    totalPages: 1,
                    totalCount: storeItems.count
                )
            },
            installRemote: { _, packageID in
                installedPackages.append(packageID)
                return []
            }
        )

        await manager.checkForUpdates()
        XCTAssertEqual(manager.updatablePackageIDs, ["com.t.one", "com.t.two"])
        XCTAssertEqual(manager.updatableExtensions.map(\.installedVersion), ["1.0.0", "1.2.0"])
        let afterInitialCheck = fetchCalls

        let result = await manager.updateAll()
        XCTAssertEqual(result.succeeded, ["com.t.one", "com.t.two"])
        XCTAssertEqual(installedPackages, ["com.t.one", "com.t.two"])
        // Two per-package store lookups plus one final checkForUpdates refresh — not one refresh per package.
        XCTAssertEqual(fetchCalls - afterInitialCheck, 3)
        XCTAssertEqual(fetchLimits, Array(repeating: Constants.storeFullCatalogLimit, count: fetchCalls))
    }

    @MainActor
    func testUpdateManagerIgnoresVersionsFromLegacyManifestFilenames() async throws {
        // A folder with only extension.json is not a manifest the loader recognizes; it must not
        // hide the loaded package's version.
        let legacyDir = tempDir.appendingPathComponent("a_legacy.openclipext")
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try """
        {"identifier":"com.t.legacyupd","name":"Legacy","version":"9.0.0","actions":[
            {"title":"Run","type":"shell","script":"main.sh"}]}
        """.write(to: legacyDir.appendingPathComponent("extension.json"), atomically: true, encoding: .utf8)

        try writePackage(packageID: "com.t.legacyupd", name: "z_loaded", version: "1.0.0")
        let item = ExtensionItem(
            id: "com.t.legacyupd",
            name: "Legacy",
            description: "",
            author: "",
            icon: "",
            downloadCount: 0,
            downloadURL: "https://getopenclip.app/packages/legacy.zip",
            version: "2.0.0"
        )
        let manager = ExtensionUpdateManager(
            settings: MemorySettingsStore(),
            appVersionProvider: { "9.0.0" },
            extensionsDirectory: { self.tempDir },
            fetchPage: { page, _ in
                guard page == 1 else { return nil }
                return ExtensionsPageResponse(extensions: [item], page: 1, totalPages: 1, totalCount: 1)
            },
            installRemote: { _, _ in [] }
        )

        await manager.checkForUpdates()
        XCTAssertEqual(manager.updatableExtensions.map(\.installedVersion), ["1.0.0"])
        XCTAssertEqual(manager.updatablePackageIDs, ["com.t.legacyupd"])
    }
}