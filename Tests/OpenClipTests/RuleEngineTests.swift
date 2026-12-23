import XCTest
@testable import Core

final class RuleEngineTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
    }
    
    func testJSONDecodingWithKebabCase() throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.test.app"],
                    "use-menu-copy": true,
                    "deny-paste": true
                }
            ]
        }
        """.data(using: .utf8)!
        
        let decoder = JSONDecoder()
        let config = try decoder.decode(RuleEngineConfig.self, from: json)
        
        XCTAssertEqual(config.rules.count, 1)
        let rule = config.rules[0]
        XCTAssertEqual(rule.bundleIdentifiers, ["com.test.app"])
        XCTAssertEqual(rule.useMenuCopy, true)
        XCTAssertEqual(rule.denyPaste, true)
    }

    @MainActor
    func testWebsitesDecodeAndResolveGlobally() async throws {
        let json = """
        {
            "rules": [],
            "websites": ["google.com/maps*", "*.youtube.com"]
        }
        """.data(using: .utf8)!
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_website_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)

        await RuleEngine.shared.loadRules(from: tempURL)

        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["google.com/maps*", "*.youtube.com"])
        let context = RuleEngine.shared.resolvePolicies(for: "com.google.Chrome")
        XCTAssertEqual(context.blockedWebsitePatterns, ["google.com/maps*", "*.youtube.com"])
        let otherContext = RuleEngine.shared.resolvePolicies(for: "com.apple.TextEdit")
        XCTAssertEqual(otherContext.blockedWebsitePatterns, ["google.com/maps*", "*.youtube.com"])
    }

    @MainActor
    func testLoadingWebsitesDropsDuplicateEntries() async throws {
        let json = """
        {
            "rules": [],
            "websites": ["google.com", "Google.com", "youtube.com"]
        }
        """.data(using: .utf8)!
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_website_dupe_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)

        await RuleEngine.shared.loadRules(from: tempURL)

        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["google.com", "youtube.com"])
    }

    @MainActor
    func testInvalidateResolutionsRecomputesCachedRules() async {
        let engine = RuleEngine.shared
        _ = engine.resolvePolicies(for: "com.apple.Safari")
        let baseline = engine.resolutionComputationCount
        engine.invalidateResolutions()
        _ = engine.resolvePolicies(for: "com.apple.Safari")
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 1)
    }

    @MainActor
    func testInvalidateResolutionsPreservesUserRules() async {
        let engine = RuleEngine.shared
        let app = TargetApp(bundleID: "com.cache.invalidate")
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }
        engine.addOrUpdateRule(UserAppRule(bundleIdentifiers: ["com.cache.invalidate"], denyPaste: true), saveURL: url)
        XCTAssertTrue(engine.resolvePolicies(for: app).denyPaste)
        engine.invalidateResolutions()
        XCTAssertTrue(engine.resolvePolicies(for: app).denyPaste)
    }

    @MainActor
    func testWebsitesAreEmptyByDefaultAndPersist() throws {
        XCTAssertTrue(RuleEngine.shared.websitePatterns.isEmpty)

        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }
        RuleEngine.shared.addWebsite("google.com/maps", saveURL: url)
        RuleEngine.shared.addWebsite("google.com/maps", saveURL: url)   // duplicate ignored
        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["google.com/maps"])

        let data = try Data(contentsOf: url)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let savedRules = object?["websiteRules"] as? [[String: String]]
        XCTAssertEqual(savedRules, [["pattern": "google.com/maps", "mode": "disabled"]])
        XCTAssertNil(object?["websites"])

        RuleEngine.shared.removeWebsite("google.com/maps", saveURL: url)
        XCTAssertTrue(RuleEngine.shared.websitePatterns.isEmpty)
        XCTAssertTrue(RuleEngine.shared.websiteRules.isEmpty)
    }

    func testWebsiteRuleIdentityAndDefaultModeDecoding() throws {
        XCTAssertEqual(WebsiteRule(pattern: "Google.com").id, "google.com")
        XCTAssertEqual(WebsiteRule(pattern: "  https://www.Google.com/Maps/  ").id, "google.com/maps")
        XCTAssertEqual(WebsiteRule(pattern: "Google.com").id, WebsiteRule(pattern: "google.com").id)

        let json = #"{"pattern": "example.com"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WebsiteRule.self, from: json)
        XCTAssertEqual(decoded, WebsiteRule(pattern: "example.com", mode: .disabled))
    }

    @MainActor
    func testWebsiteRulesDecodeNewFormatAndPreferItOverLegacyWebsites() async throws {
        let json = """
        {
            "rules": [],
            "websiteRules": [
                {"pattern": "google.com", "mode": "hotkeyOnly"},
                {"pattern": "youtube.com", "mode": "disabled"}
            ],
            "websites": ["ignored.example.com"]
        }
        """.data(using: .utf8)!
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try json.write(to: url)

        await RuleEngine.shared.loadRules(from: url)

        XCTAssertEqual(
            RuleEngine.shared.websiteRules,
            [
                WebsiteRule(pattern: "google.com", mode: .hotkeyOnly),
                WebsiteRule(pattern: "youtube.com", mode: .disabled)
            ]
        )
        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["google.com", "youtube.com"])
    }

    @MainActor
    func testSetWebsiteAndAddWebsiteModesPersist() throws {
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }

        RuleEngine.shared.setWebsite("google.com", mode: .hotkeyOnly, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteRules, [WebsiteRule(pattern: "google.com", mode: .hotkeyOnly)])

        // addWebsite keeps existing rule/mode when the normalized pattern is already present.
        RuleEngine.shared.addWebsite("Google.com", mode: .disabled, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteRules, [WebsiteRule(pattern: "google.com", mode: .hotkeyOnly)])

        // setWebsite updates existing rule's mode in place.
        RuleEngine.shared.setWebsite("GOOGLE.COM", mode: .disabled, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteRules, [WebsiteRule(pattern: "google.com", mode: .disabled)])

        RuleEngine.shared.addWebsite("reddit.com", mode: .hotkeyOnly, saveURL: url)
        XCTAssertEqual(
            RuleEngine.shared.websiteRules,
            [
                WebsiteRule(pattern: "google.com", mode: .disabled),
                WebsiteRule(pattern: "reddit.com", mode: .hotkeyOnly)
            ]
        )
    }

    @MainActor
    func testWebsiteModePrecedenceAndQueries() throws {
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }

        // Section-level hotkeyOnly overrides site-level disabled.
        RuleEngine.shared.setWebsite("google.com", mode: .disabled, saveURL: url)
        RuleEngine.shared.setWebsite("google.com/maps", mode: .hotkeyOnly, saveURL: url)

        let mapsURL = URL(string: "https://www.google.com/maps/@1")!
        let searchURL = URL(string: "https://www.google.com/search?q=openclip")!
        let otherURL = URL(string: "https://unlisted.org")!

        XCTAssertEqual(RuleEngine.shared.websiteMode(for: mapsURL), .hotkeyOnly)
        XCTAssertTrue(RuleEngine.shared.isWebsiteBlocked(mapsURL))
        XCTAssertFalse(RuleEngine.shared.isWebsiteDisabled(mapsURL))
        XCTAssertTrue(RuleEngine.shared.isWebsiteHotkeyOnly(mapsURL))

        XCTAssertEqual(RuleEngine.shared.websiteMode(for: searchURL), .disabled)
        XCTAssertTrue(RuleEngine.shared.isWebsiteBlocked(searchURL))
        XCTAssertTrue(RuleEngine.shared.isWebsiteDisabled(searchURL))
        XCTAssertFalse(RuleEngine.shared.isWebsiteHotkeyOnly(searchURL))

        XCTAssertNil(RuleEngine.shared.websiteMode(for: otherURL))
        XCTAssertFalse(RuleEngine.shared.isWebsiteBlocked(otherURL))
        XCTAssertFalse(RuleEngine.shared.isWebsiteDisabled(otherURL))
        XCTAssertFalse(RuleEngine.shared.isWebsiteHotkeyOnly(otherURL))

        // Section-level disabled overrides site-level hotkeyOnly.
        RuleEngine.shared.setWebsite("github.com", mode: .hotkeyOnly, saveURL: url)
        RuleEngine.shared.setWebsite("github.com/issues", mode: .disabled, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteMode(for: URL(string: "https://github.com/issues/1")!), .disabled)
        XCTAssertEqual(RuleEngine.shared.websiteMode(for: URL(string: "https://github.com/pulls")!), .hotkeyOnly)

        // Specific subdomain overrides parent domain regardless of ordering; equal specificity favors .disabled.
        RuleEngine.shared.setWebsite("docs.example.com", mode: .hotkeyOnly, saveURL: url)
        RuleEngine.shared.setWebsite("example.com", mode: .disabled, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteMode(for: URL(string: "https://docs.example.com/guide")!), .hotkeyOnly)
        XCTAssertEqual(RuleEngine.shared.websiteMode(for: URL(string: "https://blog.example.com/guide")!), .disabled)

        RuleEngine.shared.setWebsite("*.same.org", mode: .hotkeyOnly, saveURL: url)
        RuleEngine.shared.setWebsite("same.org", mode: .disabled, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteMode(for: URL(string: "https://sub.same.org/page")!), .disabled)

        RuleEngine.shared.setWebsite("sub.test.org/app", mode: .disabled, saveURL: url)
        RuleEngine.shared.setWebsite("*.test.org/app*", mode: .hotkeyOnly, saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websiteMode(for: URL(string: "https://sub.test.org/app/1")!), .disabled)

        let policy = RuleEngine.shared.resolvePolicies(for: "com.google.Chrome")
        XCTAssertEqual(policy.websiteMode(for: mapsURL), .hotkeyOnly)
        XCTAssertEqual(policy.websiteMode(for: searchURL), .disabled)
        XCTAssertTrue(policy.isWebsiteHotkeyOnly(mapsURL))
        XCTAssertTrue(policy.isWebsiteDisabled(searchURL))
        XCTAssertTrue(policy.isWebsiteBlocked(mapsURL))
        XCTAssertFalse(policy.isWebsiteBlocked(otherURL))
    }

    @MainActor
    func testEnablingAPageRemovesEveryMatchingPattern() throws {
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }
        RuleEngine.shared.addWebsite("google.com", saveURL: url)
        RuleEngine.shared.addWebsite("google.com/maps", saveURL: url)
        RuleEngine.shared.addWebsite("youtube.com", saveURL: url)

        RuleEngine.shared.removeWebsites(matching: URL(string: "https://www.google.com/maps/@1")!, saveURL: url)

        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["youtube.com"])
    }

    @MainActor
    func testScopedRemovalLeavesTheOtherScopeAlone() throws {
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let page = URL(string: "https://www.google.com/maps/@1")!
        RuleEngine.shared.addWebsite("google.com", saveURL: url)
        RuleEngine.shared.addWebsite("google.com/maps", saveURL: url)

        RuleEngine.shared.removeWebsites(matching: page, scopes: [.section], saveURL: url)

        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["google.com"])
        XCTAssertTrue(RuleEngine.shared.isWebsiteBlocked(page, scope: .site))
        XCTAssertFalse(RuleEngine.shared.isWebsiteBlocked(page, scope: .section))
    }

    @MainActor
    func testScopedBlockingIgnoresTheOtherScope() throws {
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let page = URL(string: "https://www.google.com/maps/@1")!
        RuleEngine.shared.addWebsite("google.com/maps", saveURL: url)

        XCTAssertTrue(RuleEngine.shared.isWebsiteBlocked(page, scope: .section))
        XCTAssertFalse(RuleEngine.shared.isWebsiteBlocked(page, scope: .site))
        XCTAssertTrue(RuleEngine.shared.isWebsiteBlocked(page), "the unscoped check still gates the popup")
        XCTAssertFalse(RuleEngine.shared.isWebsiteBlocked(URL(string: "https://google.com/search")!))
    }

    @MainActor
    func testAddAndRemoveWebsiteDeduplicateCaseInsensitively() throws {
        let url = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: url) }

        RuleEngine.shared.addWebsite("Google.com", saveURL: url)
        RuleEngine.shared.addWebsite("google.com", saveURL: url)
        XCTAssertEqual(RuleEngine.shared.websitePatterns, ["Google.com"])

        RuleEngine.shared.removeWebsite("GOOGLE.COM", saveURL: url)
        XCTAssertTrue(RuleEngine.shared.websitePatterns.isEmpty)
    }

    private func tempRulesURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rules_website_\(UUID().uuidString).json")
    }

    @MainActor
    func testWildcardMatchingAndResolvePolicies() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.jetbrains.*"],
                    "deny-paste": true
                },
                {
                    "bundle-identifiers": ["*"],
                    "use-menu-copy": true
                },
                {
                    "bundle-identifiers": ["com.jetbrainsfoo"],
                    "deny-paste": false
                },
                {
                    "bundle-identifiers": [":menu-copy-apps:"],
                    "deny-paste": true
                }
            ]
        }
        """.data(using: .utf8)!
        
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)
        
        await RuleEngine.shared.loadRules(from: tempURL)
        
        // Test wildcard `.*`
        let jetbrainsContext = RuleEngine.shared.resolvePolicies(for: "com.jetbrains.idea")
        XCTAssertEqual(jetbrainsContext.denyPaste, true)
        XCTAssertEqual(jetbrainsContext.useMenuCopy, true) // inherits from `*`
        
        let jetbrainsFooContext = RuleEngine.shared.resolvePolicies(for: "com.jetbrainsfoo")
        XCTAssertEqual(jetbrainsFooContext.denyPaste, false)
        XCTAssertEqual(jetbrainsFooContext.useMenuCopy, true)
        
        // Test `*`
        let randomContext = RuleEngine.shared.resolvePolicies(for: "com.random.app")
        XCTAssertEqual(randomContext.useMenuCopy, true)
        XCTAssertEqual(randomContext.denyPaste, false)
        
        // Test macro
        let menuCopyContext = RuleEngine.shared.resolvePolicies(for: "com.apple.Terminal")
        XCTAssertEqual(menuCopyContext.denyPaste, true)
    }

    @MainActor
    func testMenuCopyAppsMacroResolvesUseMenuCopy() async throws {
        let vsCodeContext = RuleEngine.shared.resolvePolicies(for: "com.microsoft.VSCode")
        XCTAssertEqual(vsCodeContext.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))
        XCTAssertFalse(vsCodeContext.useMenuCopy, "VS Code should not use menu copy")
        
        let zedContext = RuleEngine.shared.resolvePolicies(for: "dev.zed.Zed")
        XCTAssertEqual(zedContext.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))
        
        let alacrittyContext = RuleEngine.shared.resolvePolicies(for: "org.alacritty")
        XCTAssertEqual(alacrittyContext.capture, CapturePolicy(allowed: [.menuCopy], preferCopy: true))
        
        let randomContext = RuleEngine.shared.resolvePolicies(for: "com.random.app")
        XCTAssertEqual(randomContext.capture, .automatic, "Random app should stay on the default capture policy")
        XCTAssertFalse(randomContext.useMenuCopy, "Random app should resolve useMenuCopy policy to false")
    }

    @MainActor
    func testLegacyUseMenuCopyResolvesToMenuCopyMode() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.legacy.app"],
                    "use-menu-copy": true
                }
            ]
        }
        """.data(using: .utf8)!
        
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_legacy_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)
        
        await RuleEngine.shared.loadRules(from: tempURL)
        
        let context = RuleEngine.shared.resolvePolicies(for: "com.legacy.app")
        XCTAssertTrue(context.useMenuCopy)
        XCTAssertEqual(context.capture, CapturePolicy(allowed: [.menuCopy], preferCopy: true), "Legacy use-menu-copy: true should alias to menu copy")
    }

    @MainActor
    func testExplicitRetrievalModeSuppressesLegacyMenuCopyAlias() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.legacy.explicit"],
                    "use-menu-copy": true,
                    "retrieval-mode": "ax-text-control"
                }
            ]
        }
        """.data(using: .utf8)!

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_legacy_explicit_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)

        await RuleEngine.shared.loadRules(from: tempURL)

        let context = RuleEngine.shared.resolvePolicies(for: "com.legacy.explicit")
        XCTAssertTrue(context.useMenuCopy)
        XCTAssertEqual(context.capture, .automatic, "explicit ax-text-control must opt out of the legacy menu-copy alias")
    }

    @MainActor
    func testRetrievalModeJSONDecodesAndResolves() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.test.browser"],
                    "retrieval-mode": "browser-script"
                }
            ]
        }
        """.data(using: .utf8)!
        
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_retrieval_mode_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)
        
        await RuleEngine.shared.loadRules(from: tempURL)
        
        let context = RuleEngine.shared.resolvePolicies(for: "com.test.browser")
        XCTAssertEqual(context.capture, AppRetrievalMode.browserScript.capturePolicy, "retrieval-mode: browser-script should resolve for a matching bundle")
    }

    @MainActor
    func testBrowserScriptModeResolvesForBrowserGroups() async throws {
        let safariContext = RuleEngine.shared.resolvePolicies(for: "com.apple.Safari")
        XCTAssertEqual(safariContext.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))
        
        let firefoxContext = RuleEngine.shared.resolvePolicies(for: "org.mozilla.firefox")
        XCTAssertEqual(firefoxContext.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))
        
        let arcContext = RuleEngine.shared.resolvePolicies(for: "company.thebrowser.Browser")
        XCTAssertEqual(arcContext.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))
    }

    @MainActor
    func testKeyboardCopyModeResolvesForCodeEditorApps() async throws {
        let vsCodeContext = RuleEngine.shared.resolvePolicies(for: "com.microsoft.VSCode")
        XCTAssertEqual(vsCodeContext.capture, CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false))
        XCTAssertFalse(vsCodeContext.denyPaste)
    }

    @MainActor
    func testDenyPasteModeResolvesForTerminalAndGhostty() async throws {
        let terminalContext = RuleEngine.shared.resolvePolicies(for: "com.apple.Terminal")
        XCTAssertTrue(terminalContext.denyPaste)
        XCTAssertEqual(terminalContext.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))

        let itermContext = RuleEngine.shared.resolvePolicies(for: "com.googlecode.iterm2")
        XCTAssertTrue(itermContext.denyPaste)
        XCTAssertEqual(itermContext.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))

        let ghosttyContext = RuleEngine.shared.resolvePolicies(for: "com.mitchellh.ghostty")
        XCTAssertTrue(ghosttyContext.denyPaste)
        XCTAssertEqual(ghosttyContext.capture, CapturePolicy(allowed: [.menuCopy], preferCopy: true))
    }

    @MainActor
    func testGateResolvesDefaultAndLenient() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.lenient.app"],
                    "gate": {
                        "skipRoles": [],
                        "allowedCursors": ["beam", "arrow", "pointingHand", "unknown"]
                    }
                }
            ]
        }
        """.data(using: .utf8)!
        
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_gate_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)
        
        await RuleEngine.shared.loadRules(from: tempURL)
        
        let lenientContext = RuleEngine.shared.resolvePolicies(for: "com.lenient.app")
        XCTAssertEqual(lenientContext.gate, .lenient, "Explicit lenient gate should resolve for a matching bundle")
        XCTAssertEqual(
            RuleEngine.shared.selectionRules.rule(for: TargetApp(bundleID: "com.lenient.app")).gate,
            .lenient,
            "selectionRules passed to SelectionCenter must propagate custom user gates"
        )
        
        let defaultContext = RuleEngine.shared.resolvePolicies(for: "com.random.app")
        XCTAssertEqual(defaultContext.gate, .default, "Apps with no gate rule keep the default gate")
    }

    @MainActor
    func testDisabledAndHotkeyOnlyJSONDecodingAndResolution() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": ["com.disabled.app"],
                    "disabled": true
                },
                {
                    "bundle-identifiers": ["com.hotkeyonly.app"],
                    "hotkey-only": true
                }
            ]
        }
        """.data(using: .utf8)!
        
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("rules_disabled_hotkey_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)
        
        await RuleEngine.shared.loadRules(from: tempURL)
        
        let disabledContext = RuleEngine.shared.resolvePolicies(for: "com.disabled.app")
        XCTAssertTrue(disabledContext.disabled)
        XCTAssertFalse(disabledContext.hotkeyOnly)
        
        let hotkeyContext = RuleEngine.shared.resolvePolicies(for: "com.hotkeyonly.app")
        XCTAssertFalse(hotkeyContext.disabled)
        XCTAssertTrue(hotkeyContext.hotkeyOnly)
        
        let randomContext = RuleEngine.shared.resolvePolicies(for: "com.random.app")
        XCTAssertFalse(randomContext.disabled)
        XCTAssertFalse(randomContext.hotkeyOnly)
    }

    @MainActor
    func testVMsRemotesAndCanvasAppsAreDisabledByDefault() {
        let blocked = [
            "com.utmapp.UTM",
            "com.parallels.desktop.console",
            "com.vmware.fusion",
            "org.virtualbox.app.VirtualBox",
            "com.microsoft.rdc.macos",
            "com.citrix.Workspace",
            "com.teamviewer.TeamViewer",
            "com.anydesk.AnyDesk",
            "com.jumpdesktop.JumpDesktop",
            "com.apple.iphonesimulator",
            "com.adobe.Photoshop"
        ]
        for bundleID in blocked {
            XCTAssertTrue(RuleEngine.shared.resolvePolicies(for: bundleID).disabled, bundleID)
        }
        XCTAssertFalse(RuleEngine.shared.resolvePolicies(for: "com.apple.TextEdit").disabled)
    }

    @MainActor
    func testUserRuleReEnablesADefaultBlockedApp() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rules_re_enable_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.utmapp.UTM"], disabled: false),
            saveURL: tempURL
        )

        XCTAssertFalse(RuleEngine.shared.resolvePolicies(for: "com.utmapp.UTM").disabled)
    }

    @MainActor
    func testPagesUsesKeyboardCopyForItsAXOpaqueTextEngine() {
        XCTAssertEqual(
            RuleEngine.shared.resolvePolicies(for: "com.apple.iWork.Pages").capture,
            CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
        )
    }

    func testAppFilterKeepsOnlyNeverTargetIdentities() {
        XCTAssertTrue(AppFilter.isExcluded(bundleID: "com.openclip.app"))
        XCTAssertFalse(AppFilter.isExcluded(bundleID: "com.utmapp.UTM"))
        XCTAssertFalse(AppFilter.isExcluded(bundleID: "com.parallels.desktop.console"))
        XCTAssertFalse(AppFilter.isExcluded(bundleID: "com.adobe.Photoshop"))
    }

    func testAXTextControlModePreservesCopyFallback() {
        XCTAssertEqual(AppRetrievalMode.axTextControl.capturePolicy, .automatic)
    }

    func testMenuCopyAppsTokenExcludesMixedModeEditors() async throws {
        let json = """
        {
            "rules": [
                {
                    "bundle-identifiers": [":menu-copy-apps:"],
                    "hotkey-only": true
                }
            ]
        }
        """.data(using: .utf8)!
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("menu_copy_token_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try json.write(to: tempURL)

        await RuleEngine.shared.loadRules(from: tempURL)

        let ghosttyPolicy = await RuleEngine.shared.resolvePolicies(for: "com.mitchellh.ghostty")
        let pagesPolicy = await RuleEngine.shared.resolvePolicies(for: "com.apple.iWork.Pages")
        let zedPolicy = await RuleEngine.shared.resolvePolicies(for: "dev.zed.Zed")
        let textEditPolicy = await RuleEngine.shared.resolvePolicies(for: "com.apple.TextEdit")
        XCTAssertTrue(ghosttyPolicy.hotkeyOnly)
        XCTAssertFalse(pagesPolicy.hotkeyOnly)
        XCTAssertFalse(zedPolicy.hotkeyOnly)
        XCTAssertFalse(textEditPolicy.hotkeyOnly)
    }

    @MainActor
    func testHotkeyOnlyRestrictsPassiveSelectionRulesWhilePreservingExplicitPolicy() throws {
        let tempURL = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(
                bundleIdentifiers: ["com.apple.Safari"],
                hotkeyOnly: true,
                retrievalMode: .browserScript
            ),
            saveURL: tempURL
        )
        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(
                bundleIdentifiers: ["dev.zed.Zed"],
                hotkeyOnly: true
            ),
            saveURL: tempURL
        )

        let safariPassive = RuleEngine.shared.selectionRules.rule(for: TargetApp(bundleID: "com.apple.Safari"))
        XCTAssertEqual(
            safariPassive.capture,
            CapturePolicy(allowed: [.accessibility, .script], preferCopy: false)
        )
        let safariExplicit = RuleEngine.shared.resolvePolicies(for: "com.apple.Safari")
        XCTAssertEqual(
            safariExplicit.capture,
            CapturePolicy(allowed: [.accessibility, .script, .keyboardCopy], preferCopy: false)
        )

        let zedPassive = RuleEngine.shared.selectionRules.rule(for: TargetApp(bundleID: "dev.zed.Zed"))
        XCTAssertEqual(zedPassive.capture, CapturePolicy(allowed: [], preferCopy: false))
        let zedExplicit = RuleEngine.shared.resolvePolicies(for: "dev.zed.Zed")
        XCTAssertEqual(zedExplicit.capture, CapturePolicy(allowed: [.keyboardCopy], preferCopy: true))
    }

    @MainActor
    func testResolvedPoliciesAndSelectionRulesUseCacheAndInvalidateOnMutations() {
        let engine = RuleEngine.shared
        let tempURL = tempRulesURL()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let app = TargetApp(bundleID: "com.cache.test")

        let baseline = engine.resolutionComputationCount
        let first = engine.resolvePolicies(for: app)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 1)
        let second = engine.resolvePolicies(for: app)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 1)
        XCTAssertEqual(first.capture, second.capture)

        let rules = engine.selectionRules
        XCTAssertEqual(rules.rule(for: app).capture, first.capture)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 1)

        engine.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.cache.test"], denyPaste: true),
            saveURL: tempURL
        )
        XCTAssertTrue(engine.resolvePolicies(for: app).denyPaste)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 2)
        _ = engine.resolvePolicies(for: app)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 2)

        engine.addWebsite("example.com", saveURL: tempURL)
        let afterWebsite = engine.resolvePolicies(for: app)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 3)
        XCTAssertEqual(afterWebsite.blockedWebsitePatterns, ["example.com"])
        XCTAssertEqual(engine.selectionRules.rule(for: app).capture, first.capture)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 3)

        engine.reset()
        XCTAssertFalse(engine.resolvePolicies(for: app).denyPaste)
        XCTAssertEqual(engine.resolutionComputationCount, baseline + 4)

        let cachedRules = engine.selectionRules
        let rulesApp = TargetApp(bundleID: "com.cache.rules")
        let beforeSelection = engine.resolutionComputationCount
        XCTAssertEqual(cachedRules.rule(for: rulesApp), AppRules.builtIn.rule(for: rulesApp))
        XCTAssertEqual(engine.resolutionComputationCount, beforeSelection + 1)
        _ = cachedRules.rule(for: rulesApp)
        XCTAssertEqual(engine.resolutionComputationCount, beforeSelection + 1)

        engine.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.cache.other"], denyPaste: true),
            saveURL: tempURL
        )
        let afterOtherRule = engine.resolutionComputationCount
        XCTAssertFalse(engine.resolvePolicies(for: app).denyPaste)
        XCTAssertEqual(engine.resolutionComputationCount, afterOtherRule + 1)
        _ = engine.resolvePolicies(for: app)
        XCTAssertEqual(engine.resolutionComputationCount, afterOtherRule + 1)
    }
}
