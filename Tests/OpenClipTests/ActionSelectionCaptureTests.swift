import AppKit
import OpenSelection
import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class ActionSelectionCaptureTests: XCTestCase {
    private final class MockSourceApp: NSRunningApplication {
        private let pidValue: pid_t
        private let bundleIDValue: String?

        init(bundleID: String?, pid: pid_t) {
            self.bundleIDValue = bundleID
            self.pidValue = pid
            super.init()
        }

        override var bundleIdentifier: String? { bundleIDValue }
        override var processIdentifier: pid_t { pidValue }
    }

    func testCaptureEnrichesSelectionWithHTMLAndRTF() async throws {
        let target = TargetApp(bundleID: "md.obsidian", pid: 99999)
        let selection = SelectionContext(
            text: "Styled text",
            sourceApp: target,
            selectionGeneration: 5,
            isEditable: false
        )
        let capture = ActionSelectionCapture(
            isSelectionCurrent: { $0.selectionGeneration == 5 },
            runningAppProvider: { pid in MockSourceApp(bundleID: "md.obsidian", pid: pid) },
            captureRich: { _ in
                .selected(Selection(
                    text: "Styled text",
                    app: target,
                    rich: RichText(
                        html: "<b>Styled text</b>",
                        rtf: Data("{\\rtf1 Styled text}".utf8),
                        flavors: [PasteboardFlavor(type: "public.html", data: Data("<b>Styled text</b>".utf8))]
                    ),
                    source: .copy,
                    isEditable: false
                ))
            }
        )
        let enriched = try await capture.capture(selection)
        XCTAssertEqual(enriched.text, selection.text)
        XCTAssertEqual(enriched.selectionGeneration, 5)
        XCTAssertEqual(enriched.isEditable, false)
        XCTAssertEqual(enriched.html, "<b>Styled text</b>")
        XCTAssertEqual(enriched.rtf, "{\\rtf1 Styled text}")
        XCTAssertEqual(enriched.flavors.count, 1)
    }

    func testQueuedCaptureRejectsChangedSelection() async throws {
        let board = NSPasteboard(name: .init("com.openclip.rich-input.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("User clipboard", forType: .string)

        let center = SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: board))
        var selectionCurrent = true
        let selection = SelectionContext(
            text: "Original selection",
            sourceApp: TargetApp(bundleID: "md.obsidian", pid: 99999)
        )
        let capture = ActionSelectionCapture(
            selectionCenter: center,
            isSelectionCurrent: { _ in selectionCurrent },
            runningAppProvider: { pid in MockSourceApp(bundleID: "md.obsidian", pid: pid) },
            captureRich: { _ in
                try? await center.withPasteboard(priority: .userAction) { _ in }
                return .selected(Selection(text: "Original selection", app: selection.sourceApp))
            }
        )

        let task = Task { try await capture.capture(selection) }
        try await center.withPasteboard(priority: .userAction) { _ in
            selectionCurrent = false
        }

        do {
            _ = try await task.value
            XCTFail("A changed selection must not reach the extension")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The source selection is no longer available.")
        }
        XCTAssertEqual(board.string(forType: .string), "User clipboard")
    }

    func testCaptureMapsOverlayAndTimeoutErrorsToLocalizedMessages() async {
        let selection = SelectionContext(
            text: "Styled text",
            sourceApp: TargetApp(bundleID: "md.obsidian", pid: 99999)
        )
        let overlayCapture = ActionSelectionCapture(
            runningAppProvider: { pid in MockSourceApp(bundleID: "md.obsidian", pid: pid) },
            captureRich: { _ in .blocked(.overlayActive) }
        )
        do {
            _ = try await overlayCapture.capture(selection)
            XCTFail("Expected overlay error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Finish the screen capture before copying.")
        }

        let timedOutCapture = ActionSelectionCapture(
            runningAppProvider: { pid in MockSourceApp(bundleID: "md.obsidian", pid: pid) },
            captureRich: { _ in .failed(.timedOut) }
        )
        do {
            _ = try await timedOutCapture.capture(selection)
            XCTFail("Expected timeout error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The application did not confirm Copy in time.")
        }
    }

    func testFactoryCapturesOnPerformAndExposesRTFToJavaScript() async throws {
        var captures = 0
        let factory = DefaultActionFactory(captureRichSelection: { selection in
            captures += 1
            return selection.withRichContent(html: nil, rtf: "{\\rtf1 Styled}", flavors: [])
        })
        let metadata = ExtensionActionMetadata(title: "Use RTF", type: "javascript", scriptCode: "return openclip.input.rtf;",
                                               captureRtf: true)
        let manifest = ExtensionMetadata(identifier: "test.rich-input", name: "Rich input", actions: [metadata])
        let optional = await factory.createAction(metadata: metadata, manifest: manifest,
                                                  directoryURL: FileManager.default.temporaryDirectory, index: 0)
        let action = try XCTUnwrap(optional)
        let context = ActionContext(selection: SelectionContext(text: "Styled"))
        XCTAssertTrue(action.isEnabled(for: context))
        XCTAssertEqual(captures, 0, "Discovery and visibility must not trigger clipboard operations")
        let result = try await action.perform(context)
        guard case .text(let text) = result else { return XCTFail("Expected the runtime's RTF input") }
        XCTAssertEqual(text, "{\\rtf1 Styled}")
        XCTAssertEqual(captures, 1)
    }

    func testExistingRTFAndOCRSkipCapture() async throws {
        let factory = DefaultActionFactory(captureRichSelection: { _ in
            XCTFail("No source Copy is needed")
            throw CancellationError()
        })
        let metadata = ExtensionActionMetadata(title: "Use RTF", type: "javascript", scriptCode: "return openclip.input.rtf;", captureRtf: true)
        let manifest = ExtensionMetadata(identifier: "test.rich-input", name: "Rich input", actions: [metadata])
        let optional = await factory.createAction(metadata: metadata, manifest: manifest,
                                                  directoryURL: FileManager.default.temporaryDirectory, index: 0)
        let action = try XCTUnwrap(optional)
        for selection in [SelectionContext(text: "Styled", rtf: "{\\rtf1 Styled}"), SelectionContext(text: "OCR", source: .ocr)] {
            _ = try await action.perform(ActionContext(selection: selection))
        }
    }

    func testHTMLCaptureAlsoReachesNonJavaScriptActions() async throws {
        let factory = DefaultActionFactory(captureRichSelection: { selection in
            selection.withRichContent(html: "<b>Styled</b>", rtf: nil, flavors: [])
        })
        let metadata = ExtensionActionMetadata(title: "HTML snippet", type: "textsnippet", scriptCode: "{html}", captureHtml: true)
        let manifest = ExtensionMetadata(identifier: "test.rich-html", actions: [metadata])
        let optional = await factory.createAction(metadata: metadata, manifest: manifest,
                                                  directoryURL: FileManager.default.temporaryDirectory, index: 0)
        let result = try await XCTUnwrap(optional).perform(ActionContext(selection: SelectionContext(text: "Styled")))
        guard case .text(let html) = result else { return XCTFail("Expected enriched HTML in the snippet") }
        XCTAssertEqual(html, "<b>Styled</b>")
    }

    func testCaptureFlagsRoundTripAndInlineCaptureIsRejected() throws {
        let metadata = ExtensionActionMetadata(title: "Use RTF", type: "javascript", scriptCode: "return openclip.input.rtf;",
                                               inline: true, captureRtf: true, captureHtml: true)
        let decoded = try JSONDecoder().decode(ExtensionActionMetadata.self, from: JSONEncoder().encode(metadata))
        XCTAssertEqual(decoded.captureRtf, true)
        XCTAssertEqual(decoded.captureHtml, true)
        let manifest = ExtensionMetadata(identifier: "test.rich", actions: [decoded])
        XCTAssertTrue(ManifestValidator.validate(manifest).contains { $0.kind == .invalidInlineAction })
    }
}
