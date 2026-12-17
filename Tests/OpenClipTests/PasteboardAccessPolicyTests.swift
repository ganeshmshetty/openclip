import AppKit
import OpenSelection
import os
import XCTest
@testable import Core
@testable import OpenClip

final class PasteboardAccessPolicyTests: XCTestCase {
    func testOnlyAlwaysDenyBlocksReads() {
        XCTAssertTrue(PasteboardAccessPolicy(read: { .denied }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .allowed }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .asks }).deniesReads)
        XCTAssertFalse(PasteboardAccessPolicy(read: { .unknown }).deniesReads)
    }
}

@MainActor
final class HotkeyPasteboardDenialTests: XCTestCase {
    private final class SelectionLogSink: LogSink, @unchecked Sendable {
        let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
        func record(date: Date, category: String, level: Core.LogLevel, message: String) {
            guard category == "selection" else { return }
            messages.withLock { $0.append(message) }
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            TestIsolation.reset()
            HotkeyManager.shared.selectionMonitor = nil
            HotkeyManager.shared.pasteboardAccess = PasteboardAccessPolicy()
            HotkeyManager.shared.didLogPasteboardDenied = false
            HotkeyManager.shared.didLogSlowPasteboard = false
            HotkeyManager.shared.clipboardPasteboard = NSPasteboard(
                name: NSPasteboard.Name("OpenClipTests-PasteboardAccess-\(UUID().uuidString)")
            )
        }
    }

    override func tearDown() async throws {
        HotkeyManager.shared.pasteboardAccess = PasteboardAccessPolicy()
        HotkeyManager.shared.didLogPasteboardDenied = false
        HotkeyManager.shared.didLogSlowPasteboard = false
        HotkeyManager.shared.clipboardPasteboard = .general
        try await super.tearDown()
    }

    func testDeniedPasteboardReadBehavesLikeEmptyClipboardAndLogsOnce() throws {
        let manager = HotkeyManager.shared
        manager.pasteboardAccess = PasteboardAccessPolicy(read: { .denied })
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { snapshot.restore(to: board) }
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

    func testDeniedPasteboardDoesNotInspectSlowTypesInCollectTriggerResponse() async {
        let manager = HotkeyManager.shared
        manager.pasteboardAccess = PasteboardAccessPolicy(read: { .denied })
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { snapshot.restore(to: board) }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data([0x00]), forType: NSPasteboard.PasteboardType("public.rtfd"))
        board.writeObjects([item])

        let sink = SelectionLogSink()
        let previous = Log.currentSinks()
        Log.addSink(sink)
        defer { Log.restoreSinks(previous) }

        let app = MockFrontmostApp(bundleID: "com.apple.TextEdit")
        manager.frontmostPIDProvider = { app.processIdentifier }
        defer { manager.frontmostPIDProvider = { NSWorkspace.shared.frontmostApplication?.processIdentifier } }

        _ = await manager.collectTriggerResponse(frontmostApp: app)

        let slowLogs = sink.messages.withLock { messages in
            messages.filter { $0.contains("slow or lazy") }
        }
        XCTAssertTrue(slowLogs.isEmpty, "must not inspect pasteboardItems when pasteboard reads are denied")
    }

    func testAllowedPasteboardStillReadsClipboardText() throws {
        let manager = HotkeyManager.shared
        manager.pasteboardAccess = PasteboardAccessPolicy(read: { .allowed })
        let board = HotkeyManager.shared.clipboardPasteboard
        let snapshot = PasteboardSnapshot.capture(board)
        defer { snapshot.restore(to: board) }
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
