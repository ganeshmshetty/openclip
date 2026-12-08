import XCTest
@testable import OpenClip

final class CLIOutputParsingTests: XCTestCase {
    private func parse(_ line: String, as output: CLIOutputKind) -> String? {
        CLIProvider.parseOutputLine(line, output: output)
    }

    func testPlainTextPreservesBlankLinesBetweenParagraphs() {
        let stdout = ["A", "", "B", "", "", "C"]
        let parsed = stdout.compactMap { parse($0, as: .plainText) }.joined()

        XCTAssertEqual(parsed, "A\n\nB\n\n\nC\n")
        XCTAssertEqual(AIRequestSupport.extractResultText(parsed), "A\n\nB\n\n\nC")
    }

    func testPlainTextPreservesWhitespaceOnlyAndIndentedLines() {
        XCTAssertEqual(parse("", as: .plainText), "\n")
        XCTAssertEqual(parse("   ", as: .plainText), "   \n")
        XCTAssertEqual(parse("\t", as: .plainText), "\t\n")
        XCTAssertEqual(parse("    code();", as: .plainText), "    code();\n")
    }

    func testCodexJSONLStillSkipsBlankAndNonJSONLines() {
        XCTAssertNil(parse("", as: .codexJSONL))
        XCTAssertNil(parse("   \t", as: .codexJSONL))
        XCTAssertNil(parse("Reading config...", as: .codexJSONL))
    }

    func testCodexJSONLExtractsTextAndDeltas() {
        XCTAssertEqual(parse(#"{"item":{"type":"message","text":"Hello"}}"#, as: .codexJSONL), "Hello")
        XCTAssertEqual(parse(#"{"delta":"wor"}"#, as: .codexJSONL), "wor")
    }

    func testCodexJSONLReportsTurnFailure() {
        XCTAssertEqual(
            parse(#"{"type":"turn.failed","error":{"message":"quota exceeded"}}"#, as: .codexJSONL),
            "\n[Error: quota exceeded]"
        )
    }
}
