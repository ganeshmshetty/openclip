import XCTest
import AppKit
import OpenSelection
@testable import OpenClip
@testable import Core

final class CalculateActionTests: XCTestCase {
    @MainActor
    func testCalculateActionEnabledForMath() async throws {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        
        let validMathContext = ActionContext(
            selection: SelectionContext(text: "12 + 4.5", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        XCTAssertTrue(action.isEnabled(for: validMathContext), "CalculateAction should be enabled for math expressions")
        
        let plainTextContext = ActionContext(
            selection: SelectionContext(text: "Hello World", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        XCTAssertFalse(action.isEnabled(for: plainTextContext), "CalculateAction should be disabled for non-math text")
    }
    
    @MainActor
    func testCalculateActionExecution() async throws {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        let context = ActionContext(
            selection: SelectionContext(text: "100 * 2.5", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        
        let result = try await action.perform(context)
        if case .text(let newText) = result {
            XCTAssertEqual(newText, "250", "Math calculation 100 * 2.5 should equal 250")
        } else {
            XCTFail("Expected text result for CalculateAction")
        }
    }

    // MARK: - Malformed Input Regression (crash fix)

    /// A bare operator or malformed expression must be "not calculable", not a crash (NSExpression throws an ObjC exception).
    @MainActor
    func testMalformedExpressionsAreDisabledAndDoNotCrash() {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        for bad in ["+", "-", "*", "/", "%", "1+", "(1+", "1+2)", "2..5", "1 1", "(", "1+*2", "1 % 0", "5/0"] {
            let context = ActionContext(
                selection: SelectionContext(text: bad, sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
                modifiers: []
            )
            XCTAssertFalse(action.isEnabled(for: context),
                           "\(bad) must be treated as not calculable (and must not crash)")
        }
    }

    @MainActor
    func testModuloExpressionEvaluates() async throws {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        let context = ActionContext(
            selection: SelectionContext(text: "5 % 2", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        XCTAssertTrue(action.isEnabled(for: context), "5 % 2 should be calculable")
        let result = try await action.perform(context)
        if case .text(let newText) = result {
            XCTAssertEqual(newText, "1", "5 % 2 should equal 1")
        } else {
            XCTFail("Expected text result for modulo expression")
        }
    }

    @MainActor
    func testUnaryMinusAndParenthesesEvaluate() async throws {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        let cases: [(input: String, expected: String)] = [
            ("-5", "-5"),
            ("(-5)", "-5"),
            ("1-(-2)", "3"),
            ("(1+2)*3", "9")
        ]
        for testCase in cases {
            let context = ActionContext(
                selection: SelectionContext(text: testCase.input, sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
                modifiers: []
            )
            XCTAssertTrue(action.isEnabled(for: context), "\(testCase.input) should be calculable")
            let result = try await action.perform(context)
            if case .text(let newText) = result {
                XCTAssertEqual(newText, testCase.expected, "\(testCase.input) should equal \(testCase.expected)")
            } else {
                XCTFail("Expected text result for \(testCase.input)")
            }
        }
    }

    @MainActor
    func testExtendedMathExpressionsAndSanitization() async throws {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        let cases: [(input: String, expected: String)] = [
            ("10 × 5", "50"),
            ("100 ÷ 4", "25"),
            ("100 – 20", "80"), // En-dash (smart dash)
            ("100 — 20", "80"), // Em-dash
            ("100 − 20", "80"), // Unicode minus
            ("5 + 5 =", "10"),
            ("12 * 4 = ", "48"),
            ("25 + 15 = ?", "40"),
            ("$50 + $20", "70"),
            ("€100 - €20", "80"),
            ("£15 * 3", "45"),
            ("¥500 + ¥200", "700"),
            ("2^8", "256"),
            ("10^3", "1000"),
            ("5 x 10", "50"),
            ("100 * 20%", "20"),
            ("1,000 * 2.5", "2500"),
            ("2.5 * 1,000", "2500"),
            ("1,000 + 2,5", "1002.5"),
            ("1.250,50 + 50", "1300.5"),
            ("12,5 + 3,5", "16")
        ]
        for testCase in cases {
            let context = ActionContext(
                selection: SelectionContext(text: testCase.input, sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
                modifiers: []
            )
            XCTAssertTrue(action.isEnabled(for: context), "\(testCase.input) should be calculable")
            let result = try await action.perform(context)
            if case .text(let newText) = result {
                XCTAssertEqual(newText, testCase.expected, "\(testCase.input) should equal \(testCase.expected)")
            } else {
                XCTFail("Expected text result for \(testCase.input)")
            }
        }
    }

    func testNormalizeSeparatorsHandlesUSAndEuropeanForms() {
        let action = CalculateAction()
        XCTAssertEqual(action.normalizeSeparators("1,000 + 2,5"), "1000 + 2.5")
        XCTAssertEqual(action.normalizeSeparators("1.250,50 + 50"), "1250.50 + 50")
        XCTAssertEqual(action.normalizeSeparators("12,5 + 3,5"), "12.5 + 3.5")
        XCTAssertEqual(action.normalizeSeparators("2.5 + 3.25"), "2.5 + 3.25")
        XCTAssertEqual(action.normalizeSeparators("1,2,3"), "123")
    }

    // MARK: - MathEvaluator (deterministic parser, replaces crash-prone NSExpression)

    func testMathEvaluatorBasicArithmetic() {
        let cases: [(input: String, expected: Double)] = [
            ("12 + 4.5", 16.5),
            ("100 * 2.5", 250),
            ("1 + 2 - 3 * 4 / 2", -3),
            ("5 % 2", 1),
            ("100 * 20%", 20),
            ("2^8", 256),
            ("2**3", 8),
            (".5 + 0.5", 1)
        ]
        for testCase in cases {
            guard let value = MathEvaluator.evaluate(testCase.input) else {
                return XCTFail("\(testCase.input) should evaluate")
            }
            XCTAssertEqual(value, testCase.expected, accuracy: 0.0001)
        }
    }

    func testMathEvaluatorUnaryAndParens() {
        let cases: [(input: String, expected: Double)] = [
            ("-5", -5),
            ("(-5)", -5),
            ("1-(-2)", 3),
            ("(1+2)*3", 9),
            ("(-2)^3", -8)
        ]
        for testCase in cases {
            guard let value = MathEvaluator.evaluate(testCase.input) else {
                return XCTFail("\(testCase.input) should evaluate")
            }
            XCTAssertEqual(value, testCase.expected, accuracy: 0.0001)
        }
    }

    /// '^' is right-associative and unary minus binds looser than '^':
    /// 2^3^2 = 2^(3^2) = 512, and -2^2 = -(2^2) = -4.
    func testMathEvaluatorPowerPrecedenceAndAssociativity() {
        let cases: [(input: String, expected: Double)] = [
            ("2^3^2", 512),
            ("2**3**2", 512),
            ("-2^2", -4),
            ("-2**2", -4),
            ("(-2)^2", 4),
            ("2^-2", 0.25),
            ("-2^-2", -0.25),
            ("4^0.5", 2),
            ("2*3^2", 18),
            ("-3^2 + 1", -8)
        ]
        for testCase in cases {
            guard let value = MathEvaluator.evaluate(testCase.input) else {
                return XCTFail("\(testCase.input) should evaluate")
            }
            XCTAssertEqual(value, testCase.expected, accuracy: 0.0001, "\(testCase.input)")
        }
    }

    func testMathEvaluatorRejectsMalformed() {
        XCTAssertNil(MathEvaluator.evaluate("+"))
        XCTAssertNil(MathEvaluator.evaluate("-"))
        XCTAssertNil(MathEvaluator.evaluate("1+"))
        XCTAssertNil(MathEvaluator.evaluate("1+*2"))
        XCTAssertNil(MathEvaluator.evaluate("()"))
        XCTAssertNil(MathEvaluator.evaluate("("))
        XCTAssertNil(MathEvaluator.evaluate("1+2)"))
        XCTAssertNil(MathEvaluator.evaluate("2..5"))
        XCTAssertNil(MathEvaluator.evaluate("1 1"))
        XCTAssertNil(MathEvaluator.evaluate("1/0"))
        XCTAssertNil(MathEvaluator.evaluate("5 % 0"))
        XCTAssertNil(MathEvaluator.evaluate(""))
        XCTAssertNil(MathEvaluator.evaluate("hello"))
    }

    func testCalculateActionEvaluateSynchronously() {
        let calculate = CalculateAction()
        XCTAssertTrue(calculate.chrome.isInlineResult)
        XCTAssertEqual(calculate.evaluateSynchronously("25 * 4"), "100")
        XCTAssertEqual(calculate.evaluateSynchronously("not math"), nil)
    }

    // MARK: - Overflow & recursion hardening (issue #50)

    /// Overflow to ±infinity or NaN must be rejected, not returned; a non-finite result would paste nothing.
    /// The tokenizer has no exponent notation, so overflow comes from huge digit literals.
    func testMathEvaluatorRejectsNonFiniteResults() {
        let huge = String(repeating: "9", count: 400)          // > Double.greatestFiniteMagnitude
        let big = String(repeating: "9", count: 200)
        // Short expressions hit the operator guards; huge literals hit the final finiteness guard.
        XCTAssertNil(MathEvaluator.evaluate("10^200 * 10^200"))
        XCTAssertNil(MathEvaluator.evaluate("10^308 + 10^308"))
        XCTAssertNil(MathEvaluator.evaluate("10^308 * 10"))
        XCTAssertNil(MathEvaluator.evaluate(huge))
        XCTAssertNil(MathEvaluator.evaluate("\(huge) + 1"))
        XCTAssertNil(MathEvaluator.evaluate("\(big) * \(big)"))

        // A large-but-finite literal still evaluates.
        let finite = String(repeating: "9", count: 300)
        let value = MathEvaluator.evaluate(finite)
        XCTAssertNotNil(value)
        XCTAssertEqual(value?.isFinite, true)
    }

    /// Deeply nested parentheses or unary signs must return nil instead of exhausting the stack.
    func testMathEvaluatorRejectsExcessiveNesting() {
        let deepParens = String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500)
        XCTAssertNil(MathEvaluator.evaluate(deepParens))
        let deepUnary = String(repeating: "-", count: 500) + "1"
        XCTAssertNil(MathEvaluator.evaluate(deepUnary))
        let deepPower = "2" + String(repeating: "^2", count: 500)
        XCTAssertNil(MathEvaluator.evaluate(deepPower))
        // A modest depth still works.
        let okParens = String(repeating: "(", count: 20) + "1" + String(repeating: ")", count: 20)
        XCTAssertEqual(MathEvaluator.evaluate(okParens) ?? .nan, 1)
    }

    @MainActor
    func testCalculateActionRejectsOverflowInsteadOfReturningEmptyText() async throws {
        let action = CalculateAction()
        let app = TargetApp(NSRunningApplication.current)
        // Short enough to pass the 200-character gate, so the overflow path (not the length gate) disables it.
        for input in ["10^200 * 10^200", "10^308 + 10^308", "10^308 * 10"] {
            let context = ActionContext(
                selection: SelectionContext(text: input, sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
                modifiers: []
            )
            XCTAssertFalse(action.isEnabled(for: context), "\(input) must not be calculable")
            XCTAssertNil(action.evaluateSynchronously(input), "\(input) must not produce a value")
            let result = try await action.perform(context)
            if case .text(let text) = result {
                XCTFail("\(input) must not deliver text (got \(text)) — that deletes the selection")
            }
        }
    }
}

