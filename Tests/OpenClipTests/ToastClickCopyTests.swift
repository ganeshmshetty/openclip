// ToastClickCopyTests.swift
// OpenClipTests
//
import XCTest
import AppKit
import SwiftUI
import Core
@testable import OpenClip

final class ToastClickCopyTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
    }

    @MainActor
    func testLoadingToastShowsStaticHourglassWithReduceMotion() throws {
        let expected = Image(systemName: "hourglass")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.black)
            .frame(width: 16, height: 16)
        let reduced = try renderPNG(ToastLoadingIndicator(color: .black, scale: 1, reduceMotion: true))

        XCTAssertEqual(reduced, try renderPNG(expected))
        XCTAssertNotEqual(reduced, try renderPNG(ToastLoadingIndicator(color: .black, scale: 1, reduceMotion: false)))
    }

    @MainActor
    func testAIProcessingGlowShowsStaticOutlineWithReduceMotion() throws {
        let expected = RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color.blue, lineWidth: 2)
            .frame(width: 72, height: 24)
        let reduced = try renderPNG(PopupProcessingGlowBorder(cornerRadius: 8, reduceMotion: true).frame(width: 72, height: 24))

        XCTAssertEqual(reduced, try renderPNG(expected))
        XCTAssertNotEqual(reduced, try renderPNG(PopupProcessingGlowBorder(cornerRadius: 8, reduceMotion: false).frame(width: 72, height: 24)))
    }

    @MainActor
    private func renderPNG(_ view: some View) throws -> Data {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    @MainActor
    func testClickCopiesFullMessageAndShowsCopiedConfirmation() async throws {
        var copied: [String] = []
        let toast = ToastPanelController(
            autoDismissNanoseconds: 60_000_000_000,
            cursorLocation: { CGPoint(x: 300, y: 300) },
            copyToPasteboard: { copied.append($0) }
        )
        defer { toast.hide() }

        let fullMessage = "Line one error detail\nLine two exceeds forty characters easily so the toast UI truncates it"
        toast.show(StatusFeedback(message: fullMessage, style: .error), placement: .nearCursor(CGPoint(x: 320, y: 340)))

        XCTAssertFalse(toast.panelIgnoresMouseEvents)
        XCTAssertTrue(toast.handleCopy())

        XCTAssertEqual(copied, [fullMessage], "must copy the raw untruncated multi-line message")
        XCTAssertEqual(toast.currentFeedback?.message, String(localized: "Copied"))
        XCTAssertEqual(toast.currentFeedback?.style, .success)
        XCTAssertEqual(toast.currentFeedback?.symbolName, "checkmark")
        XCTAssertEqual(toast.currentFeedback?.isCopyable, false)
        XCTAssertEqual(toast.currentPlacement, .nearCursor(CGPoint(x: 320, y: 340)))
        XCTAssertTrue(toast.hasPendingDismissal, "Copied confirmation must auto-dismiss")
    }

    @MainActor
    func testCopiedConfirmationCannotBeCopiedAgain() {
        var copied: [String] = []
        let toast = ToastPanelController(
            autoDismissNanoseconds: 60_000_000_000,
            copyToPasteboard: { copied.append($0) }
        )
        defer { toast.hide() }

        toast.show(StatusFeedback(message: "Original message", style: .info))
        XCTAssertTrue(toast.handleCopy())
        XCTAssertFalse(toast.handleCopy(), "clicking the Copied confirmation must be a no-op")
        XCTAssertEqual(copied, ["Original message"])
    }

    @MainActor
    func testResolvedCopyToastIsNotCopyable() throws {
        var copied: [String] = []
        let toast = ToastPanelController(
            autoDismissNanoseconds: 60_000_000_000,
            copyToPasteboard: { copied.append($0) }
        )
        defer { toast.hide() }

        let (_, resolvedToast) = ActionResultDelivery.resolve(
            raw: .copy("hello"),
            clickIntent: .primary,
            capabilities: .stub(),
            delivery: .none
        )
        let feedback = try XCTUnwrap(resolvedToast)
        XCTAssertFalse(feedback.isCopyable)

        toast.show(feedback)
        XCTAssertFalse(toast.handleCopy())
        XCTAssertTrue(copied.isEmpty)
    }

    @MainActor
    func testKeepVisibleToastAcceptsPointerAndCopiesToAutoDismissingCopied() async throws {
        var copied: [String] = []
        let toast = ToastPanelController(
            autoDismissNanoseconds: 50_000_000,
            copyToPasteboard: { copied.append($0) }
        )
        defer { toast.hide() }

        toast.show(StatusFeedback(message: "Pinned message", style: .info, keepVisible: true))
        XCTAssertFalse(toast.panelIgnoresMouseEvents, "keepVisible non-loading toasts must accept clicks to copy")
        XCTAssertFalse(toast.hasPendingDismissal)

        XCTAssertTrue(toast.handleCopy())
        XCTAssertEqual(copied, ["Pinned message"])
        XCTAssertEqual(toast.currentFeedback?.message, String(localized: "Copied"))
        XCTAssertEqual(toast.currentFeedback?.keepVisible, false)
        XCTAssertTrue(toast.hasPendingDismissal)

        let deadline = Date().addingTimeInterval(3.0)
        while toast.isShowing && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertFalse(toast.isShowing, "Copied confirmation should auto-dismiss even when original toast was keepVisible")
    }

    @MainActor
    func testLoadingAndEmptyToastsDoNotCopy() {
        var copied: [String] = []
        let toast = ToastPanelController(
            autoDismissNanoseconds: 60_000_000_000,
            copyToPasteboard: { copied.append($0) }
        )
        defer { toast.hide() }

        toast.showLoading(message: "Generating…")
        XCTAssertTrue(toast.panelIgnoresMouseEvents, "non-interactive loading toast stays pass-through")
        XCTAssertFalse(toast.handleCopy())

        toast.showLoading(message: "Generating…", onCancel: {})
        XCTAssertFalse(toast.panelIgnoresMouseEvents, "interactive loading toast accepts cancel clicks")
        XCTAssertFalse(toast.handleCopy(), "loading toast must not copy instead of cancelling")

        toast.show(StatusFeedback(message: "   \n ", style: .info))
        XCTAssertFalse(toast.handleCopy(), "whitespace-only toast must not overwrite clipboard")
        XCTAssertTrue(copied.isEmpty)
    }

    @MainActor
    func testToastHitTestingExcludesShadowRingAndIgnoredPanels() {
        let toast = ToastPanelController(autoDismissNanoseconds: 60_000_000_000)
        defer { toast.hide() }

        toast.show(StatusFeedback(message: "Copyable notice", style: .info))
        let frame = toast.panelFrame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let shadowRingPoint = CGPoint(x: frame.minX + 2, y: frame.minY + 2)

        XCTAssertTrue(toast.isOverContent(center))
        XCTAssertFalse(toast.isOverContent(shadowRingPoint), "transparent shadow inset must not count as toast content")

        toast.showLoading(message: "Working…")
        XCTAssertFalse(toast.isOverContent(center), "pass-through loading toast must not intercept hits")
    }
}
