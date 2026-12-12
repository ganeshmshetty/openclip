// ExtensionLocalizationTests.swift
// OpenClipTests
//
// Unit tests for AppLocale, ExtensionLocaleBundle (%key% manifest tokens + openclip.t interpolation),
// localized option choices, localized secondary.message, and backward compatibility with inline dicts.
import XCTest
@testable import Core

final class ExtensionLocalizationTests: XCTestCase {

    func testAppLocaleScriptAndRegionResolution() {
        let values = [
            "en": "Word Count",
            "zh-Hans": "字数统计",
            "zh-Hant": "字數統計",
            "fr": "Compteur de mots",
            "ja": "文字数カウント"
        ]

        XCTAssertEqual(AppLocale.bestMatch(in: values, preferredTags: ["zh-Hans-CN"]), "字数统计")
        XCTAssertEqual(AppLocale.bestMatch(in: values, preferredTags: ["zh_CN"]), "字数统计")
        XCTAssertEqual(AppLocale.bestMatch(in: values, preferredTags: ["zh-Hant-TW"]), "字數統計")
        XCTAssertEqual(AppLocale.bestMatch(in: values, preferredTags: ["zh_HK"]), "字數統計")
        XCTAssertEqual(AppLocale.bestMatch(in: values, preferredTags: ["fr-CA"]), "Compteur de mots")
        XCTAssertEqual(AppLocale.bestMatch(in: values, preferredTags: ["de-DE"]), "Word Count")
    }

    func testLocaleBundleExpandsManifestTokensAndChoices() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-locale-test-\(UUID().uuidString)", isDirectory: true)
        let localesDir = tmpDir.appendingPathComponent("locales", isDirectory: true)
        try FileManager.default.createDirectory(at: localesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let enJSON = """
        {
          "name": "Things 3",
          "description": "Add a to-do to Things 3.",
          "action.title": "Add to Things",
          "option.when.label": "Schedule for",
          "option.when.today": "Today",
          "secondary.msg": "Opened Quick Entry",
          "msg.created": "Created {id}"
        }
        """
        let zhJSON = """
        {
          "name": "Things 3",
          "description": "快速添加待办事项至 Things 3。",
          "action.title": "添加到 Things",
          "option.when.label": "计划时间",
          "option.when.today": "今天",
          "secondary.msg": "已打开快捷输入",
          "msg.created": "已创建 {id}"
        }
        """
        try enJSON.data(using: .utf8)!.write(to: localesDir.appendingPathComponent("en.json"))
        try zhJSON.data(using: .utf8)!.write(to: localesDir.appendingPathComponent("zh-Hans.json"))

        let manifestJSON = """
        {
          "identifier": "com.example.things",
          "name": "%name%",
          "description": "%description%",
          "options": [
            {
              "identifier": "when",
              "label": "%option.when.label%",
              "type": "multiple",
              "default": "today",
              "choices": [
                { "value": "today", "label": "%option.when.today%" }
              ]
            }
          ],
          "actions": [
            {
              "id": "add",
              "title": "%action.title%",
              "type": "url",
              "url": "things:///add?title={query}",
              "secondary": {
                "type": "toast",
                "message": "%secondary.msg%"
              }
            }
          ]
        }
        """

        let manifestData = manifestJSON.data(using: .utf8)!
        let manifest = try ExtensionManifestStore.decodeManifest(from: manifestData, in: tmpDir)

        XCTAssertEqual(manifest.localizedDescription?.resolve(preferredTags: ["en"]), "Add a to-do to Things 3.")
        XCTAssertEqual(manifest.localizedDescription?.resolve(preferredTags: ["zh-Hans"]), "快速添加待办事项至 Things 3。")
        XCTAssertEqual(manifest.actions.first?.localizedTitle?.resolve(preferredTags: ["zh-Hans"]), "添加到 Things")
        XCTAssertEqual(manifest.actions.first?.secondary?.localizedMessage?.resolve(preferredTags: ["zh-Hans"]), "已打开快捷输入")
        XCTAssertEqual(manifest.options?.first?.localizedLabel?.resolve(preferredTags: ["zh-Hans"]), "计划时间")
        XCTAssertEqual(manifest.options?.first?.choices?.first?.value, "today")
        XCTAssertEqual(manifest.options?.first?.choices?.first?.localizedLabel?.resolve(preferredTags: ["zh-Hans"]), "今天")

        let bundle = try XCTUnwrap(ExtensionLocaleBundle.load(from: tmpDir))
        XCTAssertEqual(bundle.string(forKey: "msg.created", vars: ["id": "LIN-42"], preferredTags: ["en"]), "Created LIN-42")
        XCTAssertEqual(bundle.string(forKey: "msg.created", vars: ["id": "LIN-42"], preferredTags: ["zh-Hans"]), "已创建 LIN-42")
    }

    func testManifestStoreReadsLocalePackageFromDisk() throws {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-store-locale-\(UUID().uuidString)", isDirectory: true)
        let locales = package.appendingPathComponent("locales", isDirectory: true)
        try FileManager.default.createDirectory(at: locales, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: package) }

        try """
        {
          "identifier": "com.example.disk",
          "name": "%name%",
          "actions": [
            { "id": "run", "title": "%action.title%", "type": "url", "url": "https://example.com/?q={query}" }
          ]
        }
        """.data(using: .utf8)!.write(to: package.appendingPathComponent("openclip.json"))
        try """
        { "name": "Disk Extension", "action.title": "Disk Action" }
        """.data(using: .utf8)!.write(to: locales.appendingPathComponent("en.json"))

        let manifest = try XCTUnwrap(
            ExtensionManifestStore.readManifest(at: package.appendingPathComponent("openclip.json"))
        )
        XCTAssertEqual(manifest.name, "Disk Extension")
        XCTAssertEqual(manifest.actions.first?.title, "Disk Action")
    }

    func testManifestStoreReadsLegacyInlineDictionaryFromDisk() throws {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-store-inline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: package) }

        try """
        {
          "identifier": "com.example.inline",
          "name": { "en": "Inline Extension" },
          "actions": [
            { "id": "run", "title": { "en": "Inline Action" }, "type": "url", "url": "https://example.com/?q={query}" }
          ]
        }
        """.data(using: .utf8)!.write(to: package.appendingPathComponent("openclip.json"))

        let manifest = try XCTUnwrap(
            ExtensionManifestStore.readManifest(at: package.appendingPathComponent("openclip.json"))
        )
        XCTAssertEqual(manifest.name, "Inline Extension")
        XCTAssertEqual(manifest.actions.first?.title, "Inline Action")
    }

    func testLocaleBundleRejectsSymlinksOutsideThePackage() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-locale-symlink-\(UUID().uuidString)", isDirectory: true)
        let package = root.appendingPathComponent("package", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try #"{"aiCloudAPIKey": "secret"}"#.data(using: .utf8)!
            .write(to: outside.appendingPathComponent("secrets.json"))

        // A symlinked locales directory must not become a catalog rooted anywhere else.
        try FileManager.default.createSymbolicLink(
            at: package.appendingPathComponent("locales"),
            withDestinationURL: outside
        )
        XCTAssertNil(ExtensionLocaleBundle.load(from: package))

        // A real locales directory with a symlinked file is also rejected.
        try FileManager.default.removeItem(at: package.appendingPathComponent("locales"))
        let locales = package.appendingPathComponent("locales", isDirectory: true)
        try FileManager.default.createDirectory(at: locales, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: locales.appendingPathComponent("en.json"),
            withDestinationURL: outside.appendingPathComponent("secrets.json")
        )
        XCTAssertNil(ExtensionLocaleBundle.load(from: package))
    }

    func testBackwardCompatibilityWithInlineDictionariesAndPlainStrings() throws {
        let manifestJSON = """
        {
          "identifier": "com.example.legacy",
          "name": { "en": "Legacy Tool", "ja": "レガシーツール" },
          "actions": [
            {
              "id": "run",
              "title": "Run",
              "type": "url",
              "url": "https://example.com/?q={query}"
            }
          ]
        }
        """
        let manifest = try ExtensionManifestStore.decodeManifest(from: manifestJSON.data(using: .utf8)!)
        XCTAssertEqual(manifest.localizedName?.resolve(preferredTags: ["ja"]), "レガシーツール")
        XCTAssertEqual(manifest.localizedName?.resolve(preferredTags: ["en"]), "Legacy Tool")
        XCTAssertEqual(manifest.actions.first?.title, "Run")
    }
}
