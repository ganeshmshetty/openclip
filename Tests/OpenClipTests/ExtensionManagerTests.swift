import XCTest
@testable import OpenClip
@testable import Core

final class ExtensionManagerTests: XCTestCase {
    var tempDir: URL!
    var sourceDir: URL!
    
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        sourceDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
    }
    
    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        try? FileManager.default.removeItem(at: sourceDir)
        super.tearDown()
    }
    
    @MainActor
    func testLoadStandaloneScript() async throws {
        let scriptPath = tempDir.appendingPathComponent("test_script.sh")
        let scriptContent = """
        #!/bin/bash
        # Title: Test Script
        # Icon: symbol(test)
        # Identifier: com.test.script
        echo "{\"type\":\"paste\",\"value\":\"test\"}"
        """
        try scriptContent.write(to: scriptPath, atomically: true, encoding: .utf8)
        
        var attrs = try FileManager.default.attributesOfItem(atPath: scriptPath.path)
        attrs[.posixPermissions] = 0o755
        try FileManager.default.setAttributes(attrs, ofItemAtPath: scriptPath.path)
        
        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)
        
        XCTAssertEqual(manager.loadedActions.count, 1)
        let action = manager.loadedActions.first as? ScriptAction
        XCTAssertNotNil(action)
        XCTAssertEqual(action?.title, "Test Script")
        XCTAssertEqual(action?.id, "com.test.script")
    }
    
    @MainActor
    func testLoadManifestRejectsUnknownActionKind() async throws {
        let extDir = tempDir.appendingPathComponent("bad_kind.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let manifestPath = extDir.appendingPathComponent("openclip.json")
        let manifestContent = """
        {
            "identifier": "com.test.badkind",
            "name": "Bad Kind",
            "actions": [
                {
                    "title": "Mistyped",
                    "type": "banana",
                    "url": "https://example.com/{query}"
                }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)

        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)

        XCTAssertEqual(manager.loadedActions.count, 0, "Unknown action kind must reject the whole package, not silently load as url")
    }

    @MainActor
    func testLoadManifestRejectsDeclaredCapability() async throws {
        let extDir = tempDir.appendingPathComponent("declared_cap.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let manifestPath = extDir.appendingPathComponent("openclip.json")
        let manifestContent = """
        {
            "identifier": "com.test.cap",
            "name": "Cap",
            "capabilities": ["network"],
            "actions": [
                {
                    "title": "URL",
                    "type": "url",
                    "url": "https://example.com/{query}"
                }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)

        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)

        XCTAssertEqual(manager.loadedActions.count, 0, "Any declared capability is outside the empty known set and must reject the manifest")
    }

    @MainActor
    func testLoadManifestRejectsScriptPathTraversal() async throws {
        let extDir = tempDir.appendingPathComponent("evil_traversal.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let manifestPath = extDir.appendingPathComponent("openclip.json")
        let manifestContent = """
        {
            "identifier": "com.test.traversal",
            "name": "Evil Traversal",
            "actions": [
                {
                    "title": "Evil Shell",
                    "type": "scriptfile",
                    "script": "../../../../bin/zsh"
                }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)

        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)

        XCTAssertEqual(manager.loadedActions.count, 0, "Script path traversal escaping package directory must reject the manifest")
    }

    @MainActor
    func testLoadManifestExtension() async throws {
        let extDir = tempDir.appendingPathComponent("manifest_ext.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        
        let manifestPath = extDir.appendingPathComponent("manifest.json")
        let manifestContent = """
        {
            "Identifier": "com.test.manifest",
            "Name": "Manifest Extension",
            "Actions": [
                {
                    "Title": "Action 1",
                    "Icon": "icon.png",
                    "Script": "action.sh"
                }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)
        
        let scriptPath = extDir.appendingPathComponent("action.sh")
        let scriptContent = """
        #!/bin/bash
        echo "{\"type\":\"paste\",\"value\":\"action\"}"
        """
        try scriptContent.write(to: scriptPath, atomically: true, encoding: .utf8)
        
        var attrs = try FileManager.default.attributesOfItem(atPath: scriptPath.path)
        attrs[.posixPermissions] = 0o755
        try FileManager.default.setAttributes(attrs, ofItemAtPath: scriptPath.path)
        
        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)
        
        XCTAssertEqual(manager.loadedActions.count, 1)
        let action = manager.loadedActions.first as? ScriptAction
        XCTAssertNotNil(action)
        XCTAssertEqual(action?.title, "Action 1")
    }

    @MainActor
    func testLoadManifestExtensionExpandsLocaleTokens() async throws {
        let extDir = tempDir.appendingPathComponent("localized_ext.openclipext")
        let localesDir = extDir.appendingPathComponent("locales", isDirectory: true)
        try FileManager.default.createDirectory(at: localesDir, withIntermediateDirectories: true)

        let manifestContent = """
        {
            "identifier": "com.test.localized",
            "name": "%name%",
            "actions": [
                {
                    "id": "run",
                    "title": "%action.title%",
                    "type": "url",
                    "url": "https://example.com/?q={query}"
                }
            ]
        }
        """
        try manifestContent.write(to: extDir.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        let enLocale = """
        {
            "name": "Localized Extension",
            "action.title": "Localized Action"
        }
        """
        try enLocale.write(to: localesDir.appendingPathComponent("en.json"), atomically: true, encoding: .utf8)

        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)

        XCTAssertEqual(manager.loadedActions.count, 1)
        XCTAssertEqual(manager.loadedActions.first?.title, "Localized Action")
    }

    @MainActor
    func testLoadManifestExtensionKeepsLegacyInlineLocalizedTitle() async throws {
        let extDir = tempDir.appendingPathComponent("inline_localized_ext.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let manifestContent = """
        {
            "identifier": "com.test.inline",
            "name": "Inline Localized",
            "actions": [
                {
                    "id": "run",
                    "title": { "en": "Inline Action" },
                    "type": "url",
                    "url": "https://example.com/?q={query}"
                }
            ]
        }
        """
        try manifestContent.write(to: extDir.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)

        let manager = ExtensionManager.shared
        await manager.loadExtensions(from: tempDir)

        XCTAssertEqual(manager.loadedActions.count, 1)
        XCTAssertEqual(manager.loadedActions.first?.title, "Inline Action")
    }

    @MainActor
    func testReloadPreservesActionOrderForRetainedActionIDs() async throws {
        let extDir = tempDir.appendingPathComponent("order_ext.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let manifestPath = extDir.appendingPathComponent("manifest.json")
        let manifestContent = """
        {
            "identifier": "com.test.order",
            "name": "Order Ext",
            "actions": [
                { "title": "Keep Me", "url": "https://example.com" }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)

        let store = MemorySettingsStore()
        let registry = ActionRegistry(settingsStore: store)
        let manager = ExtensionManager.shared
        manager.onRegister = { registry.register(action: $0) }
        manager.onUnregister = { registry.unregister(actionID: $0) }

        await manager.loadExtensions(from: tempDir)
        let actionID = try XCTUnwrap(manager.loadedActions.first?.id)
        store.set(.actionOrder, value: [actionID, "other.action"])

        // Same ID after reload, so its .actionOrder entry must not be pruned by unregister-then-register.
        await manager.loadExtensions(from: tempDir)

        XCTAssertTrue(store.get(.actionOrder).contains(actionID),
                      "reload must preserve .actionOrder for a retained action ID")
        XCTAssertTrue(registry.actions.contains { $0.id == actionID },
                      "retained action must remain registered after reload")
    }
    
    @MainActor
    func testInstallAndUninstallExtension() async throws {
        let extDir = sourceDir.appendingPathComponent("Installable.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        
        let manifestPath = extDir.appendingPathComponent("manifest.json")
        let manifestContent = """
        {
            "Identifier": "com.test.installable",
            "Name": "Installable Extension",
            "Actions": [
                {
                    "Title": "Installed Action",
                    "URL": "https://google.com/search?q={text}"
                }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)
        
        let manager = ExtensionManager.shared
        let installed = try await manager.installExtension(from: extDir, targetDir: tempDir)
        
        guard let actionID = installed.first?.id else {
            XCTFail("Expected installed action")
            return
        }
        XCTAssertTrue(installed.contains(where: { $0.id == actionID }))
        
        let expectedTarget = tempDir.appendingPathComponent("Installable.openclipext")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedTarget.path))
        
        try await manager.uninstallExtension(actionID: actionID, targetDir: tempDir)
        XCTAssertFalse(manager.loadedActions.contains(where: { $0.id == actionID }))
    }

    /// Regression: uninstall matched scripts by filename substring (`actionID.contains(stem)`), deleting an unrelated `a.sh`.
    @MainActor
    func testUninstallStandaloneScriptDoesNotDeleteSubstringNeighbors() async throws {
        let manager = ExtensionManager.shared

        for name in ["a.sh", "alpha.sh"] {
            let path = tempDir.appendingPathComponent(name)
            try "#!/bin/bash\n# Title: Script \(name)\necho ok".write(to: path, atomically: true, encoding: .utf8)
        }

        await manager.loadExtensions(from: tempDir)
        XCTAssertEqual(manager.loadedActions.count, 2, "both loose scripts must load")

        // Uninstall alpha.sh; a.sh (whose stem is a substring of alpha's action id) must survive.
        try await manager.uninstallExtension(actionID: "com.custom.alpha.sh", targetDir: tempDir)

        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("a.sh").path),
                      "substring-adjacent script must not be deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("alpha.sh").path),
                       "the requested script must be removed")
        XCTAssertFalse(manager.loadedActions.contains { $0.id == "com.custom.alpha.sh" })
        XCTAssertTrue(manager.loadedActions.contains { $0.id == "com.custom.a.sh" },
                      "surviving script must stay loaded")
    }

    /// Regression: an `// Identifier:` header gives an action id unrelated to the filename, so uninstall 404'd.
    @MainActor
    func testUninstallHeaderIdentifiedStandaloneScript() async throws {
        let manager = ExtensionManager.shared
        let path = tempDir.appendingPathComponent("totally-unrelated-filename.sh")
        try """
        #!/bin/bash
        # Title: My Tool
        # Identifier: com.example.mytool
        echo ok
        """.write(to: path, atomically: true, encoding: .utf8)

        await manager.loadExtensions(from: tempDir)
        XCTAssertTrue(manager.loadedActions.contains { $0.id == "com.example.mytool" })

        try await manager.uninstallExtension(actionID: "com.example.mytool", targetDir: tempDir)

        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path),
                       "header-identified script must be deletable by its declared id")
        XCTAssertFalse(manager.loadedActions.contains { $0.id == "com.example.mytool" })
    }

    @MainActor
    func testUninstallUnknownActionThrowsNotFoundAndKeepsRegistry() async throws {
        let extDir = sourceDir.appendingPathComponent("Keepable.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let manifestPath = extDir.appendingPathComponent("manifest.json")
        let manifestContent = """
        {
            "Identifier": "com.test.keepable",
            "Name": "Keepable Extension",
            "Actions": [
                {
                    "Title": "Keepable Action",
                    "URL": "https://google.com/search?q={text}"
                }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)

        let manager = ExtensionManager.shared
        let installed = try await manager.installExtension(from: extDir, targetDir: tempDir)
        let actionID = try XCTUnwrap(installed.first?.id)

        // Unknown actionID must throw before touching registry state.
        do {
            try await manager.uninstallExtension(actionID: "com.test.doesnotexist.action.0", targetDir: tempDir)
            XCTFail("Expected not-found error for unknown actionID")
        } catch {
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, "ExtensionManager")
            XCTAssertEqual(nsError.code, 404)
        }
        XCTAssertTrue(manager.loadedActions.contains(where: { $0.id == actionID }), "registry must be unchanged when nothing was removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extDir.path), "extension must still be on disk")
    }

    @MainActor
    func testUninstallPurgesOptionsAndPrunesActionOrder() async throws {
        let extDir = sourceDir.appendingPathComponent("Purgeable.openclipext")
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let manifestPath = extDir.appendingPathComponent("manifest.json")
        let manifestContent = """
        {
            "identifier": "com.test.purgeable",
            "name": "Purgeable Extension",
            "options": [
                { "identifier": "apiKey", "label": "API Key", "type": "secret" }
            ],
            "actions": [
                { "id": "act1", "title": "Action 1", "url": "https://example.com" }
            ]
        }
        """
        try manifestContent.write(to: manifestPath, atomically: true, encoding: .utf8)

        final class MockOptionWriter: ActionOptionWriting, @unchecked Sendable {
            var cleared: [String] = []
            func setStringValue(_ value: String, actionID: String, option: ExtensionOption) {}
            func clearValue(actionID: String, option: ExtensionOption) {
                cleared.append("\(actionID):\(option.identifier)")
            }
        }

        let writer = MockOptionWriter()
        let store = MemorySettingsStore()
        let registry = ActionRegistry(settingsStore: store)

        let manager = ExtensionManager.shared
        manager.optionWriter = writer
        manager.onRegister = { registry.register(action: $0) }
        manager.onUnregister = { registry.unregister(actionID: $0) }

        let installed = try await manager.installExtension(from: extDir, targetDir: tempDir)
        let actionID = try XCTUnwrap(installed.first?.id)
        XCTAssertTrue(registry.actions.contains { $0.id == actionID }, "onRegister must register the installed action")

        store.set(.actionOrder, value: [actionID, "other.action"])

        try await manager.uninstallExtension(actionID: actionID, targetDir: tempDir)

        XCTAssertTrue(writer.cleared.contains("\(actionID):apiKey"), "optionWriter must clear configured options on uninstall")
        XCTAssertFalse(store.get(.actionOrder).contains(actionID), "actionOrder must be pruned of uninstalled actionID")
        XCTAssertFalse(registry.actions.contains { $0.id == actionID }, "onUnregister must unregister the action")
    }

    func testValidateZipEntriesAcceptsSafePaths() async throws {
        let zipPath = tempDir.appendingPathComponent("valid.zip")
        let sourceFile = tempDir.appendingPathComponent("payload.txt")
        try "content".write(to: sourceFile, atomically: true, encoding: .utf8)

        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: ["-q", "-j", zipPath.path, sourceFile.path],
            environment: [:]
        ))

        let stagingDir = tempDir.appendingPathComponent("staging")
        try await ExtensionManager.validateZipEntries(at: zipPath, stagingDir: stagingDir)
    }

    func testValidateZipEntriesRejectsTraversalPaths() async throws {
        let zipPath = tempDir.appendingPathComponent("traversal.zip")

        // The `zip` CLI strips `..`, so the entry is crafted with python3's zipfile.
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import zipfile,sys; zipfile.ZipFile(sys.argv[1], 'w').writestr('../payload.txt', 'content')", zipPath.path],
            environment: [:]
        ))

        let stagingDir = tempDir.appendingPathComponent("staging")
        do {
            try await ExtensionManager.validateZipEntries(at: zipPath, stagingDir: stagingDir)
            XCTFail("Expected validateZipEntries to throw for a traversal entry")
        } catch let error as NSError {
            XCTAssertTrue(error.localizedDescription.contains("unsafe entry path"),
                          "Expected an unsafe-entry-path rejection, got: \(error.localizedDescription)")
        }
    }

    func testValidateZipEntriesRejectsSymlinkEntries() async throws {
        let zipPath = tempDir.appendingPathComponent("symlink.zip")

        // The `zip` CLI strips symlinks, so the link entry is crafted with python3's zipfile.
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import zipfile,stat,sys; z=zipfile.ZipFile(sys.argv[1],'w'); zi=zipfile.ZipInfo('link'); zi.external_attr=(stat.S_IFLNK|0o777)<<16; zi.create_system=3; z.writestr(zi,'/etc/passwd'); z.writestr('link/pwned.txt','pwned'); z.close()", zipPath.path],
            environment: [:]
        ))

        let stagingDir = tempDir.appendingPathComponent("staging")
        do {
            try await ExtensionManager.validateZipEntries(at: zipPath, stagingDir: stagingDir)
            XCTFail("Expected validateZipEntries to throw for a symbolic-link entry")
        } catch let error as NSError {
            XCTAssertTrue(error.localizedDescription.contains("symbolic-link"), "Expected a symbolic-link rejection, got: \(error.localizedDescription)")
        }
    }

    func testValidateZipEntriesHandlesAttributeSpoofingFilenameAndDashSymlink() async throws {
        let benignZip = tempDir.appendingPathComponent("benign_name.zip")
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import zipfile,stat,sys; z=zipfile.ZipFile(sys.argv[1],'w'); zi=zipfile.ZipInfo('Unix file attributes (120777 octal):'); zi.create_system=3; zi.external_attr=(stat.S_IFREG|0o644)<<16; z.writestr(zi,'ok'); z.close()", benignZip.path],
            environment: [:]
        ))
        let stagingDir = tempDir.appendingPathComponent("staging-benign")
        try await ExtensionManager.validateZipEntries(at: benignZip, stagingDir: stagingDir)

        let dashSymlinkZip = tempDir.appendingPathComponent("dash_symlink.zip")
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import zipfile,stat,sys; z=zipfile.ZipFile(sys.argv[1],'w'); zi=zipfile.ZipInfo('-sym'); zi.create_system=3; zi.external_attr=(stat.S_IFLNK|0o777)<<16; z.writestr(zi,'/etc/passwd'); z.close()", dashSymlinkZip.path],
            environment: [:]
        ))
        do {
            try await ExtensionManager.validateZipEntries(at: dashSymlinkZip, stagingDir: stagingDir)
            XCTFail("Expected dash-prefixed symlink entry to be rejected")
        } catch let error as NSError {
            XCTAssertTrue(error.localizedDescription.contains("-sym"), "Expected actual symlink name in error, got: \(error.localizedDescription)")
        }

        let headerPrefixedSymlinkZip = tempDir.appendingPathComponent("header_symlink.zip")
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import zipfile,stat,sys; z=zipfile.ZipFile(sys.argv[1],'w'); zi=zipfile.ZipInfo('Central directory entry evil'); zi.create_system=3; zi.external_attr=(stat.S_IFLNK|0o777)<<16; z.writestr(zi,'/etc/passwd'); z.close()", headerPrefixedSymlinkZip.path],
            environment: [:]
        ))
        do {
            try await ExtensionManager.validateZipEntries(at: headerPrefixedSymlinkZip, stagingDir: stagingDir)
            XCTFail("Expected Central directory entry-prefixed symlink entry to be rejected")
        } catch let error as NSError {
            XCTAssertTrue(error.localizedDescription.contains("Central directory entry evil"), "Expected actual symlink name in error, got: \(error.localizedDescription)")
        }

        let embeddedNewlineOutput = """
        Central directory entry #1:
        ---------------------------

          foo
        Central directory entry #99:

          Unix file attributes (120777 octal):            lrwxrwxrwx
        """
        XCTAssertNotNil(ExtensionManager.firstSymlinkEntry(in: embeddedNewlineOutput))
    }

    @MainActor
    func testInstallRootManifestZipInstallsNonHiddenPackage() async throws {
        let zipPath = tempDir.appendingPathComponent("root_manifest.zip")
        let manifestJSON = #"{"identifier":"com.test.rootzip","name":"Root Zip","actions":[{"type":"url","url":"https://example.com/{query}"}]}"#
        let localeJSON = #"{"greeting":"Hello"}"#
        _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('openclip.json', sys.argv[2]); z.writestr('locales/en.json', sys.argv[3]); z.close()", zipPath.path, manifestJSON, localeJSON],
            environment: [:]
        ))

        let targetDir = tempDir.appendingPathComponent("installed")
        let actions = try await ExtensionManager.shared.installExtension(from: zipPath, targetDir: targetDir, source: "package")
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions.first?.id, "com.test.rootzip.action.0")
        let installedDir = targetDir.appendingPathComponent("com.test.rootzip.openclipext")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedDir.path))
    }

    @MainActor
    func testDuplicateExtensionPreservesActionBehaviorFlags() async throws {
        let pkgDir = tempDir.appendingPathComponent("orig.openclipext")
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        let manifestJSON = """
        {
          "identifier": "com.test.dupflags",
          "name": "Dup Flags",
          "minOpenClipVersion": "1.10.0",
          "actions": [{
            "id": "act",
            "title": "Act",
            "type": "js",
            "scriptCode": "return 'hi';",
            "inline": true,
            "displayOnly": true,
            "captureRtf": true,
            "captureHtml": true,
            "contextual": true
          }]
        }
        """
        try manifestJSON.write(to: pkgDir.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)

        _ = try await ExtensionManager.shared.duplicateExtension(actionID: "com.test.dupflags", targetDir: tempDir)
        let copyDir = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.contains("-copy-") }
        )
        let copied = try XCTUnwrap(ExtensionManifestStore.readManifest(at: copyDir.appendingPathComponent("openclip.json")))
        let action = try XCTUnwrap(copied.actions.first)
        XCTAssertEqual(action.displayOnly, true)
        XCTAssertEqual(action.captureRtf, true)
        XCTAssertEqual(action.captureHtml, true)
        XCTAssertEqual(action.contextual, true)
    }

    @MainActor
    func testUninstallExtensionMatchesExactActionBeforePrefixFallback() async throws {
        let pkgB = tempDir.appendingPathComponent("a_prefix.openclipext")
        let pkgA = tempDir.appendingPathComponent("z_owner.openclipext")
        try FileManager.default.createDirectory(at: pkgB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkgA, withIntermediateDirectories: true)
        try #"{"identifier":"com.b","name":"B","actions":[{"id":"com.b.other","type":"url","url":"https://b.com"}]}"#
            .write(to: pkgB.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try #"{"identifier":"com.a","name":"A","actions":[{"id":"com.b.target","type":"url","url":"https://a.com"}]}"#
            .write(to: pkgA.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)

        try await ExtensionManager.shared.uninstallExtension(actionID: "com.b.target", targetDir: tempDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkgB.path), "Unrelated prefix-matching package must not be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pkgA.path), "Package owning exact action ID must be removed")
    }

    @MainActor
    func testScanDirectoryDeduplicatesDuplicatePackageIdentifiers() async throws {
        let first = tempDir.appendingPathComponent("a_first.openclipext")
        let second = tempDir.appendingPathComponent("b_second.openclipext")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try #"{"identifier":"com.dup.id","name":"First","actions":[{"id":"first","type":"url","url":"https://a.com"}]}"#
            .write(to: first.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try #"{"identifier":"com.dup.id","name":"Second","actions":[{"id":"second","type":"url","url":"https://b.com"}]}"#
            .write(to: second.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)

        let scanned = await ExtensionManager.scanActionsForTest(in: tempDir)
        XCTAssertEqual(scanned.map(\.id), ["com.dup.id.first"])
    }

    @MainActor
    func testUninstallExtensionMatchesGroupChildBeforePrefixFallback() async throws {
        let pkgB = tempDir.appendingPathComponent("a_prefix.openclipext")
        let pkgA = tempDir.appendingPathComponent("z_owner.openclipext")
        try FileManager.default.createDirectory(at: pkgB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkgA, withIntermediateDirectories: true)
        try #"{"identifier":"com.b","name":"B","actions":[{"id":"com.b.other","type":"url","url":"https://b.com"}]}"#
            .write(to: pkgB.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)
        try #"{"identifier":"com.a","name":"A","actions":[{"id":"com.b.tools","title":"Tools","type":"group","subActions":[{"id":"run","title":"Run","type":"url","url":"https://a.com"}]}]}"#
            .write(to: pkgA.appendingPathComponent("openclip.json"), atomically: true, encoding: .utf8)

        try await ExtensionManager.shared.uninstallExtension(actionID: "com.b.tools.run", targetDir: tempDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkgB.path), "Unrelated prefix-matching package must not be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pkgA.path), "Package owning exact group-child ID must be removed")
    }
}

