import os
import XCTest
import OpenSelection
import OpenSelectionDiagnostics
@testable import Core
@testable import OpenClip

@MainActor
final class SelectionRetrievalCoordinatorTests: XCTestCase {

    func testRuleEngineSelectionRulesLayerUserOverridesOntoBuiltInCatalog() {
        TestIsolation.reset()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rules_layer_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let rules = RuleEngine.shared.selectionRules
        XCTAssertTrue(rules.rule(for: TargetApp(bundleID: "com.utmapp.UTM")).isDisabled)
        XCTAssertEqual(rules.rule(for: TargetApp(bundleID: "com.apple.Terminal")).allowsPaste, false)

        RuleEngine.shared.addOrUpdateRule(
            UserAppRule(bundleIdentifiers: ["com.utmapp.UTM"], disabled: false),
            saveURL: url
        )

        let updated = RuleEngine.shared.selectionRules
        XCTAssertFalse(updated.rule(for: TargetApp(bundleID: "com.utmapp.UTM")).isDisabled)
    }

    @MainActor
    func testOpenClipDiagnosticsSinkRoutesSelectionCenterEventsToLogAndRingBuffer() async throws {
        final class TestLogSink: LogSink, @unchecked Sendable {
            let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
            func record(date: Date, category: String, level: Core.LogLevel, message: String) {
                if category == "selection" {
                    messages.withLock { $0.append(message) }
                }
            }
        }

        let previousSinks = Log.currentSinks()
        let testSink = TestLogSink()
        Log.addSink(testSink)
        defer { Log.restoreSinks(previousSinks) }

        let ringBuffer = RingBufferSink(capacity: 32, minimumLevel: .debug)
        let diagnosticsSink = OpenClipDiagnosticsSink(minimumLevel: .debug, ringBuffer: ringBuffer)
        let board = NSPasteboard(name: .init("OpenClipDiagTest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        let center = SelectionCenter(
            configuration: SelectionCenter.Configuration(pasteboard: board),
            rules: .none,
            diagnostics: diagnosticsSink
        )

        _ = await center.capture(in: NSRunningApplication.current, mode: .accessibilityOnly)

        XCTAssertFalse(ringBuffer.snapshot().isEmpty)
        let msgs = testSink.messages.withLock { $0 }
        XCTAssertFalse(msgs.isEmpty)
    }
}
