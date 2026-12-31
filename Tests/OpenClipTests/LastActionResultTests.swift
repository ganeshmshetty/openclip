import XCTest
import OpenSelectionCore
@testable import Core

final class LastActionResultTests: XCTestCase {
    func testExtractsPlainTextResults() {
        XCTAssertEqual(LastActionResult.extract(from: .paste("pasted")), .plain("pasted"))
        XCTAssertEqual(LastActionResult.extract(from: .copy("copied")), .plain("copied"))
        XCTAssertEqual(LastActionResult.extract(from: .text("plain")), .plain("plain"))
        XCTAssertEqual(LastActionResult.extract(from: .presentedText("markdown", .markdown)), .plain("markdown"))
    }

    func testIgnoresEmptyPlainText() {
        XCTAssertNil(LastActionResult.extract(from: .paste("")))
        XCTAssertNil(LastActionResult.extract(from: .copy("")))
        XCTAssertNil(LastActionResult.extract(from: .text("")))
        XCTAssertNil(LastActionResult.extract(from: .presentedText("", .code)))
    }

    func testExtractsRichPayloads() {
        let plainPayload = RichPasteboardPayload(plainText: "hello")
        XCTAssertEqual(LastActionResult.extract(from: .pasteContent(plainPayload)), .rich(plainPayload))
        XCTAssertEqual(LastActionResult.extract(from: .copyContent(plainPayload)), .rich(plainPayload))

        let htmlPayload = RichPasteboardPayload(html: "<b>hi</b>")
        XCTAssertEqual(LastActionResult.extract(from: .pasteContent(htmlPayload)), .rich(htmlPayload))

        let rtfPayload = RichPasteboardPayload(rtf: "{\\rtf1 hi}")
        XCTAssertEqual(LastActionResult.extract(from: .copyContent(rtfPayload)), .rich(rtfPayload))

        let flavorPayload = RichPasteboardPayload(flavors: [PasteboardFlavor(type: "public.utf8-plain-text", data: Data("hi".utf8))])
        XCTAssertEqual(LastActionResult.extract(from: .copyContent(flavorPayload)), .rich(flavorPayload))
    }

    func testIgnoresEmptyRichPayloads() {
        let empty = RichPasteboardPayload()
        XCTAssertNil(LastActionResult.extract(from: .pasteContent(empty)))
        XCTAssertNil(LastActionResult.extract(from: .copyContent(empty)))

        let emptyStrings = RichPasteboardPayload(plainText: "", rtf: "", html: "", flavors: [])
        XCTAssertNil(LastActionResult.extract(from: .pasteContent(emptyStrings)))
        XCTAssertNil(LastActionResult.extract(from: .copyContent(emptyStrings)))
    }

    func testExtractsColorAsCanonicalHex() throws {
        let color = try XCTUnwrap(InlineColor(hex: "#0f8"))
        XCTAssertEqual(LastActionResult.extract(from: .color(color)), .plain("#00FF88"))
    }

    func testSequenceExtractsLastNonNilItem() {
        let seq: ActionResult = .sequence([
            .paste("first"),
            .toast(StatusFeedback(message: "done", style: .success)),
            .copy("second"),
            .openURL(URL(string: "https://example.com")!),
            .none
        ])
        XCTAssertEqual(LastActionResult.extract(from: seq), .plain("second"))

        let nested: ActionResult = .sequence([
            .sequence([.copy("inner-first"), .paste("inner-last")]),
            .toast(StatusFeedback(message: "ok", style: .success))
        ])
        XCTAssertEqual(LastActionResult.extract(from: nested), .plain("inner-last"))

        let onlyExcluded: ActionResult = .sequence([
            .toast(StatusFeedback(message: "only toast", style: .info)),
            .none
        ])
        XCTAssertNil(LastActionResult.extract(from: onlyExcluded))
    }

    func testExcludesNonPasteableResults() {
        let url = URL(string: "https://example.com")!
        let fileURL = URL(fileURLWithPath: "/tmp/test.txt")
        let selection = SelectionContext(text: "sel", sourceApp: TargetApp(bundleID: "com.example.app", name: "App"))
        let error = NSError(domain: "test", code: 1)

        let excluded: [ActionResult] = [
            .copySelection(selection),
            .cut("cut text"),
            .simulatePaste,
            .file(FileOutputPayload(url: fileURL)),
            .copyFile(fileURL),
            .saveFile(fileURL),
            .openURL(url),
            .openURLInApp(url: url, appBundleIdentifier: "com.apple.Safari"),
            .toast(StatusFeedback(message: "msg", style: .info)),
            .notify(title: "t", body: "b"),
            .showServices("svc"),
            .shareService(identifier: "share", text: "txt"),
            .showDefinition("word"),
            .copyDefinition("word"),
            .openConfiguration(ConfigurationRequest(actionID: "a", reason: "missing API key")),
            .keyPress(KeyPressSpec(key: "a", modifiers: [])),
            .runShortcut(name: "Test", input: "in"),
            .inlineValue(.text("inline")),
            .success,
            .failure(error),
            .none
        ]

        for result in excluded {
            XCTAssertNil(LastActionResult.extract(from: result), "Expected \(result) to be excluded")
        }
    }

    func testPasteAndCopyActionResultHelpers() {
        if case .paste(let text) = LastActionResult.plain("hello").pasteActionResult {
            XCTAssertEqual(text, "hello")
        } else {
            XCTFail("Expected .paste")
        }

        if case .copy(let text) = LastActionResult.plain("hello").copyActionResult {
            XCTAssertEqual(text, "hello")
        } else {
            XCTFail("Expected .copy")
        }

        let payload = RichPasteboardPayload(plainText: "rich", html: "<i>rich</i>")
        if case .pasteContent(let actual) = LastActionResult.rich(payload).pasteActionResult {
            XCTAssertEqual(actual, payload)
        } else {
            XCTFail("Expected .pasteContent")
        }

        if case .copyContent(let actual) = LastActionResult.rich(payload).copyActionResult {
            XCTAssertEqual(actual, payload)
        } else {
            XCTFail("Expected .copyContent")
        }
    }
}
