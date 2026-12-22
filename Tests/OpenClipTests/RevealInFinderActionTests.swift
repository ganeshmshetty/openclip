import XCTest
import OpenSelection
@testable import OpenClip
@testable import Core

@MainActor
final class RevealInFinderActionTests: XCTestCase {
    func testPathResolution() {
        let action = RevealInFinderAction()
        
        // Existing path (current working directory)
        let currentDir = FileManager.default.currentDirectoryPath
        let resolved = action.resolvePath(from: currentDir)
        XCTAssertEqual(resolved, currentDir)
        
        // Non-existent path
        let nonExistent = "/non/existent/path/for/unit/test/12345"
        XCTAssertNil(action.resolvePath(from: nonExistent))

        // Existing file (this test source file)
        let existingFile = #filePath
        XCTAssertEqual(action.resolvePath(from: existingFile), existingFile)

        // Compiler error format (:line:col)
        let withLineCol = "\(existingFile):42:15"
        XCTAssertEqual(action.resolvePath(from: withLineCol), existingFile)

        // Single colon line number
        let withLine = "\(existingFile):42"
        XCTAssertEqual(action.resolvePath(from: withLine), existingFile)

        // Quoted paths (ASCII and smart quotes)
        XCTAssertEqual(action.resolvePath(from: "\"\(existingFile)\""), existingFile)
        XCTAssertEqual(action.resolvePath(from: "'\(existingFile)'"), existingFile)
        XCTAssertEqual(action.resolvePath(from: "“\(existingFile)”"), existingFile)

        // Markdown / Bracket wrapped
        XCTAssertEqual(action.resolvePath(from: "<\(existingFile)>"), existingFile)
        XCTAssertEqual(action.resolvePath(from: "(\(existingFile))"), existingFile)

        // Embedded in log line
        let logLine = "Error in \(existingFile):80:15: syntax error"
        XCTAssertEqual(action.resolvePath(from: logLine), existingFile)

        // Trailing sentence punctuation
        XCTAssertEqual(action.resolvePath(from: "Check \(existingFile)."), existingFile)
        XCTAssertEqual(action.resolvePath(from: "See \(existingFile),"), existingFile)

        // file:// URI
        XCTAssertEqual(action.resolvePath(from: "file://\(existingFile)"), existingFile)
    }
    
    func testEmbeddedLiteralFilenamesTakePrecedenceOverCleanedPaths() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let action = RevealInFinderAction()
        for name in ["report", "report(1).pdf", "report.", "report,", "report)"] {
            try Data().write(to: directory.appendingPathComponent(name))
        }
        for name in ["report(1).pdf", "report.", "report,", "report)"] {
            let path = directory.appendingPathComponent(name).path
            XCTAssertEqual(action.resolvePath(from: "See \(path)"), path)
        }
        let path = directory.appendingPathComponent("report(1).pdf").path
        XCTAssertEqual(action.resolvePath(from: "See \(path)."), path)
        let selection = SelectionContext(text: "See \(path)", cursorPosition: .zero, timestamp: Date(), appPolicy: .default)
        XCTAssertTrue(action.isEnabled(for: ActionContext(selection: selection, modifiers: [])))
    }

    func testPathResolutionIsCachedAcrossIsEnabledAndPerform() async throws {
        final class ProbeState: @unchecked Sendable {
            var probes = 0
            var revealed: [String] = []
        }
        let state = ProbeState()
        let existing = "/tmp/openclip-reveal-cache-test"
        let action = RevealInFinderAction(
            fileExists: { path in
                state.probes += 1
                return path == existing
            },
            reveal: { state.revealed.append($0) }
        )
        let context = ActionContext(
            selection: SelectionContext(
                text: existing,
                sourceApp: TargetApp(bundleID: "com.test.app", name: "TestApp")
            ),
            modifiers: []
        )

        XCTAssertTrue(action.isEnabled(for: context))
        let result = try await action.perform(context)
        guard case .success = result else {
            return XCTFail("Expected success, got \(result)")
        }
        XCTAssertEqual(state.revealed, [existing])
        XCTAssertEqual(state.probes, 1)
    }

    func testIsEnabledOnlyForExistingPaths() {
        let action = RevealInFinderAction()
        let currentDir = FileManager.default.currentDirectoryPath
        
        let app = TargetApp(NSRunningApplication.current)
        let validContext = ActionContext(
            selection: SelectionContext(
                text: currentDir,
                sourceApp: app,
                cursorPosition: .zero,
                selectionBounds: nil,
                timestamp: Date(),
                appPolicy: .default
            ),
            modifiers: []
        )
        
        XCTAssertTrue(action.isEnabled(for: validContext))
        
        let invalidContext = ActionContext(
            selection: SelectionContext(
                text: "Just random text here",
                sourceApp: app,
                cursorPosition: .zero,
                selectionBounds: nil,
                timestamp: Date(),
                appPolicy: .default
            ),
            modifiers: []
        )
        
        XCTAssertFalse(action.isEnabled(for: invalidContext))

        let existingFile = #filePath
        let embeddedValidContext = ActionContext(
            selection: SelectionContext(
                text: "Found error in \(existingFile):10:5",
                sourceApp: app,
                cursorPosition: .zero,
                selectionBounds: nil,
                timestamp: Date(),
                appPolicy: .default
            ),
            modifiers: []
        )
        XCTAssertTrue(action.isEnabled(for: embeddedValidContext))
    }
}
