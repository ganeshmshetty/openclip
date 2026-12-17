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

    func testJSONLDecodesMultibyteTextAcrossEveryByteBoundary() {
        let stdout = Data((#"{"delta":"Résumé 中文 😀"}"# + "\r\n" + #"{"delta":"fin"}"#).utf8)

        for split in 1..<stdout.count {
            var buffer = CLIOutputLineBuffer()
            var lines = buffer.append(stdout.prefix(split))
            lines += buffer.append(stdout.suffix(from: split))
            if let tail = buffer.finish() {
                lines.append(tail)
            }

            XCTAssertEqual(lines.compactMap { parse($0, as: .codexJSONL) }, ["Résumé 中文 😀", "fin"], "Split at byte \(split)")
        }
    }

    func testLineBufferEmitsCompleteLinesAndFlushesTailOnce() {
        var buffer = CLIOutputLineBuffer()

        XCTAssertEqual(buffer.append(Data("first\r".utf8)), [])
        XCTAssertEqual(buffer.append(Data("\n\n  second\nthird".utf8)), ["first", "", "  second"])
        XCTAssertEqual(buffer.finish(), "third")
        XCTAssertNil(buffer.finish())
    }

    func testCodexJSONLReportsTurnFailure() {
        XCTAssertEqual(
            parse(#"{"type":"turn.failed","error":{"message":"quota exceeded"}}"#, as: .codexJSONL),
            "\n[Error: quota exceeded]"
        )
    }
}
