import XCTest
@testable import Core
@testable import OpenClip

/// In-memory option store; never touches UserDefaults.
private final class ExtensionLocaleMemoryOptionStore: ActionOptionReading, ActionOptionWriting, @unchecked Sendable {
    private var values: [String: String] = [:]

    func stringValue(actionID: String, option: ExtensionOption) -> String {
        values[SettingKey.actionOption(actionID: actionID, optionID: option.identifier).name]
            ?? (option.defaultValue ?? "")
    }

    func setStringValue(_ value: String, actionID: String, option: ExtensionOption) {
        values[SettingKey.actionOption(actionID: actionID, optionID: option.identifier).name] = value
    }

    func clearValue(actionID: String, option: ExtensionOption) {
        values[SettingKey.actionOption(actionID: actionID, optionID: option.identifier).name] = ""
    }
}

final class ExtensionLocalizationJSHostTests: XCTestCase {
    private var host: OpenClipJSHost!
    private var optionStore: ExtensionLocaleMemoryOptionStore!

    override func setUp() async throws {
        try await super.setUp()
        host = OpenClipJSHost()
        optionStore = ExtensionLocaleMemoryOptionStore()
    }

    private func makeContext() -> ActionContext {
        let selection = SelectionContext(
            text: "hello",
            sourceApp: AppIdentity(bundleIdentifier: "com.host.test", localizedName: "HostTestApp"),
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default
        )
        return ActionContext(selection: selection)
    }

    private func makeRequest(script: String, package: URL, preferredTags: [String]) -> OpenClipJSHost.Request {
        OpenClipJSHost.Request(
            actionID: "test.action",
            scriptCode: script,
            context: makeContext(),
            options: [],
            optionStore: optionStore,
            rules: ExtensionActionRules(),
            packageDirectory: package,
            pasteboardContent: OpenClipJSHost.PasteboardContent(),
            preferredLanguageTags: preferredTags
        )
    }

    private func makeTemporaryPackage() throws -> URL {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-js-locale-\(UUID().uuidString)", isDirectory: true)
        let locales = package.appendingPathComponent("locales", isDirectory: true)
        try FileManager.default.createDirectory(at: locales, withIntermediateDirectories: true)
        try """
        {
          "greeting": "Hello, {name}",
          "dict": "English dict"
        }
        """.data(using: .utf8)!.write(to: locales.appendingPathComponent("en.json"))
        try """
        {
          "greeting": "你好，{name}",
          "dict": "简体中文"
        }
        """.data(using: .utf8)!.write(to: locales.appendingPathComponent("zh-Hans.json"))
        try """
        {
          "greeting": "こんにちは、{name}",
          "dict": "日本語"
        }
        """.data(using: .utf8)!.write(to: locales.appendingPathComponent("ja.json"))
        addTeardownBlock { try? FileManager.default.removeItem(at: package) }
        return package
    }

    func testTAndI18nResolveAgainstPackageLocales() async throws {
        let package = try makeTemporaryPackage()
        let script = """
        function action() {
            return openclip.t("greeting", { name: "Ada" })
                + "|" + openclip.i18n({ en: "English dict", "zh-Hans": "简体中文" });
        }
        """

        let zhResult = try await host.run(makeRequest(script: script, package: package, preferredTags: ["zh-Hans"]))
        guard case .text(let zhText) = zhResult else {
            return XCTFail("Expected .text, got \(zhResult)")
        }
        XCTAssertEqual(zhText, "你好，Ada|简体中文")

        let enResult = try await host.run(makeRequest(script: script, package: package, preferredTags: ["en"]))
        guard case .text(let enText) = enResult else {
            return XCTFail("Expected .text, got \(enResult)")
        }
        XCTAssertEqual(enText, "Hello, Ada|English dict")
    }

    func testTranslationKeepsPreferredLanguageFallbacks() async throws {
        let package = try makeTemporaryPackage()
        let script = """
        function action() {
            return openclip.t("greeting", { name: "Ada" });
        }
        """

        let result = try await host.run(
            makeRequest(script: script, package: package, preferredTags: ["fr", "ja", "en"])
        )
        guard case .text(let text) = result else {
            return XCTFail("Expected .text, got \(result)")
        }
        XCTAssertEqual(text, "こんにちは、Ada")
    }

    func testLocaleDirectoryWorksWithoutPackageModuleMode() async throws {
        let package = try makeTemporaryPackage()
        let request = OpenClipJSHost.Request(
            actionID: "test.inline",
            scriptCode: #"function action() { return openclip.t("greeting", { name: "Ada" }); }"#,
            context: makeContext(),
            options: [],
            optionStore: optionStore,
            rules: ExtensionActionRules(),
            localeDirectory: package,
            pasteboardContent: OpenClipJSHost.PasteboardContent(),
            preferredLanguageTags: ["en"]
        )

        let result = try await host.run(request)
        guard case .text(let text) = result else {
            return XCTFail("Expected .text, got \(result)")
        }
        XCTAssertEqual(text, "Hello, Ada")
    }

    func testMissingTranslationKeyFallsBackToTheKey() async throws {
        let package = try makeTemporaryPackage()
        let script = """
        function action() {
            return openclip.t("missing.key", { name: "Ada" });
        }
        """

        let result = try await host.run(makeRequest(script: script, package: package, preferredTags: ["en"]))
        guard case .text(let text) = result else {
            return XCTFail("Expected .text, got \(result)")
        }
        XCTAssertEqual(text, "missing.key")
    }
}
