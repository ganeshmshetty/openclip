import ApplicationServices
import OpenSelectionCore
import os
import XCTest
@testable import OpenSelection

final class FocusedAppIdentityLoggingTests: XCTestCase {
    func testUnavailableFocusedPIDIsLoggedWithRequestedIdentity() async {
        final class EventSink: DiagnosticSink, Sendable {
            let lock = OSAllocatedUnfairLock<[DiagnosticEvent]>(initialState: [])

            func record(_ event: DiagnosticEvent) {
                lock.withLock { $0.append(event) }
            }

            var events: [DiagnosticEvent] {
                lock.withLock { $0 }
            }
        }

        let sink = EventSink()

        let coordinator = SelectionRetrievalCoordinator(
            inspect: { _, _ in
                AXElementInspector.Target(
                    focusedApp: AXUIElementCreateApplication(-1),
                    role: "AXTextField",
                    selectedText: "selected text"
                )
            },
            copyCapture: { _ in nil }
        )

        _ = await coordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.test.app", pid: 1234),
            rule: AppRule(),
            cursor: .beam,
            diagnostics: sink
        )

        let event = sink.events.first {
            $0.message == "focused app accepted"
                && $0.fields["focusedPID"] == .sentinel(.unavailable)
        }
        XCTAssertNotNil(event)
        XCTAssertEqual(event?.fields["requestedPID"], .int(1234))
        XCTAssertEqual(event?.fields["focusedBundle"], .sentinel(.unknown))
    }
}
