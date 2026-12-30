// StoreCatalogModelsTests.swift
// OpenClipTests
//
// Covers static store artifact decoding, schema validation, and backwards compatibility.
import XCTest
@testable import Core

final class StoreCatalogModelsTests: XCTestCase {
    func testDecodesCatalogFixtureWithLiveShape() throws {
        let catalog = try StoreCatalogFixtures.catalog()

        XCTAssertEqual(catalog.schemaVersion, 1)
        XCTAssertEqual(catalog.generatedAt, "2026-12-30T06:06:23Z")
        XCTAssertNotNil(catalog.generatedDate)
        XCTAssertEqual(catalog.featured, [
            "com.openclip.render-mermaid",
            "com.openclip.qrcode",
            "com.openclip.shortenlink"
        ])
        XCTAssertEqual(catalog.extensions.count, 5)

        let qr = try XCTUnwrap(catalog.extensions.first { $0.id == "com.openclip.qrcode" })
        XCTAssertEqual(qr.name, "QR Code")
        XCTAssertEqual(qr.author, "OpenClip Team")
        XCTAssertEqual(qr.version, "1.0.1")
        XCTAssertEqual(qr.minOpenClipVersion, "1.13.0")
        XCTAssertEqual(qr.downloadCount, 872)
        XCTAssertEqual(qr.sha256, "c3b9997798371bae4c5cbb7e5d39b0b10b7b169c7005ffd4f1aa1b71542d49c1")
        XCTAssertEqual(qr.sizeBytes, 15362)
        XCTAssertEqual(qr.details, "details/com.openclip.qrcode.json")
        XCTAssertEqual(qr.keywords?.count, 11)
        XCTAssertTrue(qr.keywords?.contains("qr") == true)
        XCTAssertTrue(qr.keywords?.contains("二维码") == true)
        XCTAssertEqual(qr.publishedDate, ExtensionItem.parsePublishedAt("2026-12-23T19:36:24+05:30"))
        XCTAssertEqual(qr.addedDate, ExtensionItem.parsePublishedAt("2026-09-27T10:45:34+05:30"))

        let appwrite = try XCTUnwrap(catalog.extensions.first { $0.id == "io.appwrite.openclip" })
        XCTAssertEqual(appwrite.keywords?.contains("serverless"), true)
        XCTAssertEqual(appwrite.author, "Matej \"Meldiron\" Bačo")
        XCTAssertEqual(appwrite.details, "details/io.appwrite.openclip.json")

        let shortenLink = try XCTUnwrap(catalog.extensions.first { $0.id == "com.openclip.shortenlink" })
        XCTAssertEqual(shortenLink.keywords, [])
    }

    func testDecodesDetailsFixtureWithOptionsAndRequirements() throws {
        let details = try StoreCatalogFixtures.details(id: "com.openclip.qrcode")

        XCTAssertEqual(details.schemaVersion, 1)
        XCTAssertEqual(details.id, "com.openclip.qrcode")
        XCTAssertEqual(details.name, "QR Code")
        XCTAssertEqual(details.version, "1.0.1")
        XCTAssertEqual(details.minOpenClipVersion, "1.13.0")
        XCTAssertEqual(details.actionType, "JavaScript")
        XCTAssertEqual(details.sourceURL, "https://github.com/ganeshmshetty/openclip-extensions/tree/main/raw/QRCode.openclipext")
        XCTAssertTrue(details.hasAuthoredReadme)
        XCTAssertTrue(details.readmeMarkdown.contains("# QR Code"))
        XCTAssertTrue(details.subActions.isEmpty)
        XCTAssertEqual(details.files.count, 15)
        XCTAssertTrue(details.files.contains("main.js"))

        XCTAssertEqual(details.options.count, 2)
        let format = details.options[0]
        XCTAssertEqual(format.identifier, "format")
        XCTAssertEqual(format.label, "Format")
        XCTAssertEqual(format.type, "multiple")
        XCTAssertEqual(format.defaultValue, .string("png"))
        XCTAssertEqual(format.values, ["png", "svg"])
        XCTAssertEqual(format.description, "")

        let errorCorrection = details.options[1]
        XCTAssertEqual(errorCorrection.identifier, "errorCorrection")
        XCTAssertEqual(errorCorrection.defaultValue, .string("M"))
        XCTAssertEqual(errorCorrection.values, ["M", "L", "Q", "H"])

        let requirements = try XCTUnwrap(details.requirements)
        XCTAssertEqual(requirements.requiresSelection, true)
        XCTAssertNil(requirements.requiresPasteTarget)
        XCTAssertNil(requirements.input)
        XCTAssertNil(requirements.regex)
        XCTAssertNil(requirements.apps)
        XCTAssertNil(requirements.appsMode)
        XCTAssertNil(requirements.requiredOptions)
    }

    func testDecodesSubActionsAndRegexRequirementsFromFixtures() throws {
        let base64 = try StoreCatalogFixtures.details(id: "com.openclip.base64")
        XCTAssertEqual(base64.actionType, "Action Group")
        XCTAssertNil(base64.requirements)
        XCTAssertEqual(base64.subActions.count, 2)
        XCTAssertEqual(base64.subActions[0], ExtensionSubAction(
            id: "encode",
            title: "Base64 Encode",
            type: "javascript",
            icon: "icon.svg"
        ))
        XCTAssertEqual(base64.subActions[1].id, "decode")
        XCTAssertEqual(base64.subActions[1].title, "Base64 Decode")

        let shortenLink = try StoreCatalogFixtures.details(id: "com.openclip.shortenlink")
        XCTAssertEqual(shortenLink.options.count, 2)
        XCTAssertEqual(shortenLink.options[1].identifier, "automaticFallback")
        XCTAssertEqual(shortenLink.options[1].type, "boolean")
        XCTAssertEqual(shortenLink.options[1].defaultValue, .string("true"))
        XCTAssertNil(shortenLink.options[1].values)
        XCTAssertNotNil(shortenLink.requirements?.regex)
        XCTAssertNil(shortenLink.requirements?.requiresSelection)
    }

    func testDecodesArbitraryJSONDefaultsAndAllRequirementFields() throws {
        let json = """
        {
          "schemaVersion": 1,
          "id": "com.example.flexible",
          "name": "Flexible",
          "description": "Flexible defaults",
          "author": "Example",
          "version": "1.0.0",
          "minOpenClipVersion": "1.13.0",
          "actionType": "JavaScript",
          "sourceURL": "https://example.com/source",
          "hasAuthoredReadme": false,
          "readmeMarkdown": "",
          "options": [
            { "identifier": "nested", "default": { "nested": [1, true, null, "x"] } },
            { "identifier": "count", "default": 3 },
            { "identifier": "enabled", "default": false },
            { "identifier": "tags", "default": ["a", "b"] }
          ],
          "requirements": {
            "requiresSelection": true,
            "requiresPasteTarget": false,
            "input": "text",
            "regex": ".*",
            "apps": ["com.example.app"],
            "appsMode": "allow",
            "requiredOptions": ["nested", "count"]
          },
          "subActions": [
            { "title": "Run", "type": "javascript" }
          ],
          "files": ["main.js"]
        }
        """

        let details = try JSONDecoder().decode(ExtensionDetails.self, from: Data(json.utf8))

        XCTAssertEqual(details.options[0].defaultValue, .object([
            "nested": .array([.integer(1), .bool(true), .null, .string("x")])
        ]))
        XCTAssertEqual(details.options[1].defaultValue, .integer(3))
        XCTAssertEqual(details.options[2].defaultValue, .bool(false))
        XCTAssertEqual(details.options[3].defaultValue, .array([.string("a"), .string("b")]))
        XCTAssertEqual(details.requirements, ExtensionRequirements(
            requiresSelection: true,
            requiresPasteTarget: false,
            input: "text",
            regex: ".*",
            apps: ["com.example.app"],
            appsMode: "allow",
            requiredOptions: ["nested", "count"]
        ))
        XCTAssertNil(details.subActions[0].id)
        XCTAssertNil(details.subActions[0].icon)

        let encoded = try JSONEncoder().encode(details.options[0])
        let decoded = try JSONDecoder().decode(ExtensionDetailOption.self, from: encoded)
        XCTAssertEqual(decoded, details.options[0])
    }

    func testRejectsUnsupportedSchemaVersions() {
        let catalogJSON = Data("""
        {
          "schemaVersion": 2,
          "generatedAt": "2026-12-30T06:06:23Z",
          "featured": [],
          "extensions": []
        }
        """.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(StoreCatalog.self, from: catalogJSON)) { error in
            XCTAssertEqual(error as? ExtensionCatalogError, .unsupportedSchemaVersion(found: 2, supported: 1))
            XCTAssertTrue(error.localizedDescription.contains("schema version 2"))
        }

        let detailsJSON = Data("""
        {
          "schemaVersion": 0,
          "id": "x",
          "name": "X",
          "description": "",
          "author": "",
          "version": "1.0.0",
          "actionType": "JavaScript",
          "hasAuthoredReadme": false,
          "readmeMarkdown": "",
          "options": [],
          "subActions": [],
          "files": []
        }
        """.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(ExtensionDetails.self, from: detailsJSON)) { error in
            XCTAssertEqual(error as? ExtensionCatalogError, .unsupportedSchemaVersion(found: 0, supported: 1))
        }
    }

    func testExtensionItemDecodesLegacyEntriesWithoutNewFields() throws {
        let legacyJSON = Data("""
        {
          "id": "com.example.legacy",
          "name": "Legacy",
          "description": "Old snapshot shape",
          "author": "Example",
          "icon": "icon.svg",
          "downloadCount": 5,
          "downloadURL": "https://example.com/legacy.zip"
        }
        """.utf8)

        let item = try JSONDecoder().decode(ExtensionItem.self, from: legacyJSON)
        XCTAssertEqual(item.id, "com.example.legacy")
        XCTAssertEqual(item.downloadCount, 5)
        XCTAssertNil(item.version)
        XCTAssertNil(item.iconURL)
        XCTAssertNil(item.publishedAt)
        XCTAssertNil(item.addedAt)
        XCTAssertNil(item.minOpenClipVersion)
        XCTAssertNil(item.keywords)
        XCTAssertNil(item.sha256)
        XCTAssertNil(item.sizeBytes)
        XCTAssertNil(item.details)

        let constructed = ExtensionItem(
            id: "com.example.constructed",
            name: "Constructed",
            description: "",
            author: "",
            icon: "",
            downloadCount: 0,
            downloadURL: ""
        )
        XCTAssertNil(constructed.keywords)
        XCTAssertNil(constructed.sha256)
        XCTAssertNil(constructed.sizeBytes)
        XCTAssertNil(constructed.details)
    }
}
