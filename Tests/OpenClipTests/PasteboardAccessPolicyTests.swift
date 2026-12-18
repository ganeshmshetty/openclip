import AppKit
import OpenSelection
import os
import XCTest
@testable import Core
@testable import OpenClip

@MainActor
final class PasteboardAccessPolicyTests: XCTestCase {
    private final class SelectionLogSink: LogSink, @unchecked Sendable {
        let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
        func record(date: Date, category: String, level: Core.LogLevel, message: String) {
            guard category == "selection" else { return }
            messages.withLock { $0.append(message) }
        }
    }

    private var testBoard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            TestIsolation.reset()
            let board = NSPasteboard(
                name: NSPasteboard.Name("OpenClipTests-PasteboardAccess-\(UUID().uuidString)")
            )
            testBoard = board
            HotkeyManager.shared.selectionMonitor = nil
            HotkeyManager.shared.captureSelection = nil
            HotkeyManager.shared.pasteboardAccessProvider = { .allowed }
            HotkeyManager.shared.didLogPasteboardDenied = false
            HotkeyManager.shared.clipboardPasteboard = board
        }
    }

    override func tearDown() async throws {
        HotkeyManager.shared.pasteboardAccessProvider = { Permissions.current.pasteboard }
        HotkeyManager.shared.captureSelection = nil
        HotkeyManager.shared.didLogPasteboardDenied = false
        HotkeyManager.shared.clipboardPasteboard = .general
        testBoard?.releaseGlobally()
        testBoard = nil
        try await super.tearDown()
    }

    func testDeniedPasteboardReadBehavesLikeEmptyClipboardAndLogsOnce() throws {
        let manager = HotkeyManager.shared
        manager.pasteboardAccessProvider = { .denied }
        let board = testBoard!
        board.clearContents()
        board.setString("clipboard text that must stay unread", forType: .string)

        let sink = SelectionLogSink()
        let previous = Log.currentSinks()
        Log.addSink(sink)
        defer { Log.restoreSinks(previous) }

        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        let settings = MemorySettingsStore()
        let first = try XCTUnwrap(manager.resolveSynchronousTrigger(frontmostApp: app, settingsStore: settings))
        let second = try XCTUnwrap(manager.resolveSynchronousTrigger(frontmostApp: app, settingsStore: settings))

        XCTAssertEqual(first.context.text, "")
        XCTAssertFalse(first.context.isClipboardFallback)
        XCTAssertEqual(second.context.text, "")

        let denialLogs = sink.messages.withLock { messages in
            messages.filter { $0.contains("system pasteboard access policy") }
        }
        XCTAssertEqual(denialLogs.count, 1, "A denied read must be reported once, not on every hotkey press")
    }

    func testDeniedPasteboardDoesNotReadClipboardInCollectTriggerResponse() async {
        let manager = HotkeyManager.shared
        manager.pasteboardAccessProvider = { .denied }
        manager.captureSelection = { _ in .blocked(.pasteboardDenied) }
        let board = testBoard!
        board.clearContents()
        board.setString("must stay unread", forType: .string)

        let sink = SelectionLogSink()
        let previous = Log.currentSinks()
        Log.addSink(sink)
        defer { Log.restoreSinks(previous) }

        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        manager.frontmostPIDProvider = { app.processIdentifier }
        defer { manager.frontmostPIDProvider = { NSWorkspace.shared.frontmostApplication?.processIdentifier } }

        let response = await manager.collectTriggerResponse(frontmostApp: app)

        XCTAssertNil(response.context)
        XCTAssertEqual(response.status, .copyBlocked)
        let denialLogs = sink.messages.withLock { messages in
            messages.filter { $0.contains("system pasteboard access policy") }
        }
        XCTAssertEqual(denialLogs.count, 1)
    }

    func testAllowedPasteboardStillReadsClipboardText() throws {
        let manager = HotkeyManager.shared
        manager.pasteboardAccessProvider = { .allowed }
        let board = testBoard!
        board.clearContents()
        board.setString("allowed clipboard text", forType: .string)

        let trigger = try XCTUnwrap(
            manager.resolveSynchronousTrigger(
                frontmostApp: MockFrontmostApp(bundleID: "com.apple.TextEdit"),
                settingsStore: MemorySettingsStore()
            )
        )
        XCTAssertEqual(trigger.context.text, "allowed clipboard text")
        XCTAssertTrue(trigger.context.isClipboardFallback)
    }
}

private final class MockFrontmostApp: NSRunningApplication {
    private let bundleID: String?

    init(bundleID: String?) {
        self.bundleID = bundleID
        super.init()
    }

    override var bundleIdentifier: String? { bundleID }
    override var processIdentifier: pid_t { 1001 }
}
