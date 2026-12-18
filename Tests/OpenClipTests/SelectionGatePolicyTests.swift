import XCTest
@testable import Core

final class SelectionGatePolicyTests: XCTestCase {
    func testDefaultGateSkipsAXButtonAndAllowsUnknown() {
        XCTAssertTrue(SelectionGatePolicy.default.skipRoles.contains("AXButton"))
        XCTAssertTrue(SelectionGatePolicy.default.allowedCursors.contains(.unknown))
    }

    func testLenientGateHasNoSkippedRoles() {
        XCTAssertTrue(SelectionGatePolicy.lenient.skipRoles.isEmpty)
        XCTAssertEqual(SelectionGatePolicy.lenient.allowedCursors, [.beam, .arrow, .pointingHand, .unknown])
    }

    func testAppRetrievalModeCodableRoundTripsAllCases() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in AppRetrievalMode.allCases {
            let decoded = try decoder.decode(AppRetrievalMode.self, from: encoder.encode(mode))
            XCTAssertEqual(mode, decoded)
        }
    }

    func testAppRetrievalModeDecodesKebabCaseRawValues() throws {
        let json = #"["ax-text-control","ax-web-area","browser-script","menu-copy","keyboard-copy","office-script"]"#
        let modes = try JSONDecoder().decode([AppRetrievalMode].self, from: Data(json.utf8))
        XCTAssertEqual(modes, AppRetrievalMode.allCases)
    }

    func testCursorCodableRoundTrips() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for cursor in SelectionGatePolicy.Cursor.allCases {
            let decoded = try decoder.decode(SelectionGatePolicy.Cursor.self, from: encoder.encode(cursor))
            XCTAssertEqual(cursor, decoded)
        }
    }
}
