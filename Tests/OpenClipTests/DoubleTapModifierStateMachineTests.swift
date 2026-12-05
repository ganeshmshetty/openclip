import XCTest
@testable import Core

final class DoubleTapModifierStateMachineTests: XCTestCase {
    func testDoubleTapModifierEnumAndSettingDefaults() {
        XCTAssertEqual(DoubleTapModifier.allCases, [.none, .option, .command, .control, .shift])
        XCTAssertNil(DoubleTapModifier.none.modifierFlag)
        XCTAssertEqual(DoubleTapModifier.option.modifierFlag, .option)
        XCTAssertEqual(DoubleTapModifier.command.modifierFlag, .command)
        XCTAssertEqual(DoubleTapModifier.control.modifierFlag, .control)
        XCTAssertEqual(DoubleTapModifier.shift.modifierFlag, .shift)

        let store = MemorySettingsStore()
        XCTAssertEqual(store.get(.doubleTapModifier), DoubleTapModifier.none.rawValue)

        let keyNames = Set(SettingsCatalog.coreKeys.map(\.name))
        XCTAssertTrue(keyNames.contains(SettingKey.doubleTapModifier.name))
    }

    func testCleanDoubleTapFiresOnlyOnSecondReleaseForEveryModifier() {
        let cases: [(DoubleTapModifier, ModifierFlags)] = [
            (.option, .option),
            (.command, .command),
            (.control, .control),
            (.shift, .shift)
        ]

        for (target, flag) in cases {
            var machine = DoubleTapModifierStateMachine(target: target, maxTapHold: 0.30, maxTapGap: 0.30)
            XCTAssertEqual(machine.state, .idle)

            XCTAssertFalse(machine.handleFlagsChanged([flag], at: 1.00))
            XCTAssertEqual(machine.state, .firstDown(at: 1.00))

            XCTAssertFalse(machine.handleFlagsChanged([], at: 1.08))
            XCTAssertEqual(machine.state, .firstUp(at: 1.08))

            XCTAssertFalse(machine.handleFlagsChanged([flag], at: 1.20))
            XCTAssertEqual(machine.state, .secondDown(at: 1.20))

            XCTAssertTrue(machine.handleFlagsChanged([], at: 1.28), "Expected double-tap to fire for \(target)")
            XCTAssertEqual(machine.state, .idle)
        }
    }

    func testNoneTargetNeverFires() {
        var machine = DoubleTapModifierStateMachine(target: .none)
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.00))
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.05))
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.10))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.15))
        XCTAssertEqual(machine.state, .idle)
    }

    func testNonTrackedBitsAreIgnored() {
        let nonTracked = ModifierFlags(rawValue: (1 << 16) | (1 << 23))
        var machine = DoubleTapModifierStateMachine(target: .option)

        XCTAssertFalse(machine.handleFlagsChanged([.option, nonTracked], at: 1.00))
        XCTAssertEqual(machine.state, .firstDown(at: 1.00))

        XCTAssertFalse(machine.handleFlagsChanged(nonTracked, at: 1.05))
        XCTAssertEqual(machine.state, .firstUp(at: 1.05))

        XCTAssertFalse(machine.handleFlagsChanged([.option, nonTracked], at: 1.15))
        XCTAssertEqual(machine.state, .secondDown(at: 1.15))

        XCTAssertTrue(machine.handleFlagsChanged(nonTracked, at: 1.20))
        XCTAssertEqual(machine.state, .idle)
    }

    func testFirstTapExceedingMaxHoldTreatsNextTapAsFreshFirstTap() {
        var machine = DoubleTapModifierStateMachine(target: .option, maxTapHold: 0.30, maxTapGap: 0.30)

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.35))
        XCTAssertEqual(machine.state, .idle)

        // Single clean tap right after an over-held tap must not fire prematurely.
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.40))
        XCTAssertEqual(machine.state, .firstDown(at: 1.40))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.45))
        XCTAssertEqual(machine.state, .firstUp(at: 1.45))

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.55))
        XCTAssertEqual(machine.state, .secondDown(at: 1.55))
        XCTAssertTrue(machine.handleFlagsChanged([], at: 1.60))
        XCTAssertEqual(machine.state, .idle)
    }

    func testGapExceedingMaxGapTreatsSecondPressAsFreshFirstDown() {
        var machine = DoubleTapModifierStateMachine(target: .command, maxTapHold: 0.30, maxTapGap: 0.30)

        XCTAssertFalse(machine.handleFlagsChanged([.command], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.05))
        XCTAssertEqual(machine.state, .firstUp(at: 1.05))

        // Gap is 0.40s (> 0.30s): treat as fresh firstDown rather than secondDown.
        XCTAssertFalse(machine.handleFlagsChanged([.command], at: 1.45))
        XCTAssertEqual(machine.state, .firstDown(at: 1.45))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.50))
        XCTAssertEqual(machine.state, .firstUp(at: 1.50))

        // Follow-up tap within gap completes the new pair.
        XCTAssertFalse(machine.handleFlagsChanged([.command], at: 1.60))
        XCTAssertEqual(machine.state, .secondDown(at: 1.60))
        XCTAssertTrue(machine.handleFlagsChanged([], at: 1.65))
        XCTAssertEqual(machine.state, .idle)
    }

    func testSecondTapExceedingMaxHoldDoesNotFire() {
        var machine = DoubleTapModifierStateMachine(target: .shift, maxTapHold: 0.25, maxTapGap: 0.25)

        XCTAssertFalse(machine.handleFlagsChanged([.shift], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.05))
        XCTAssertFalse(machine.handleFlagsChanged([.shift], at: 1.15))
        XCTAssertEqual(machine.state, .secondDown(at: 1.15))

        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.45))
        XCTAssertEqual(machine.state, .idle)
    }

    func testUnexpectedModifierAndChordUnwindResetWithoutFalseTrigger() {
        var machine = DoubleTapModifierStateMachine(target: .option, maxTapHold: 0.30, maxTapGap: 0.30)

        // Pressing an unexpected modifier alongside target cancels firstDown.
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([.option, .command], at: 1.05))
        XCTAssertEqual(machine.state, .idle)

        // Lifting Command while Option stays held must not count as a fresh firstDown.
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.08))
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.12))
        XCTAssertEqual(machine.state, .idle)

        // Subsequent single tap after chord unwind must not fire.
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.20))
        XCTAssertEqual(machine.state, .firstDown(at: 1.20))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.25))
        XCTAssertEqual(machine.state, .firstUp(at: 1.25))

        // Unexpected modifier during secondDown also resets cleanly.
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.35))
        XCTAssertFalse(machine.handleFlagsChanged([.option, .shift], at: 1.38))
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.42))
        XCTAssertEqual(machine.state, .idle)
    }

    func testInterruptCancelsAnyActiveState() {
        var machine = DoubleTapModifierStateMachine(target: .control, maxTapHold: 0.30, maxTapGap: 0.30)

        machine.handleFlagsChanged([.control], at: 1.00)
        machine.interrupt()
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.05))

        machine.handleFlagsChanged([.control], at: 2.00)
        machine.handleFlagsChanged([], at: 2.05)
        XCTAssertEqual(machine.state, .firstUp(at: 2.05))
        machine.interrupt()
        XCTAssertEqual(machine.state, .idle)

        // Next tap after interrupt is a fresh first tap.
        machine.handleFlagsChanged([.control], at: 2.15)
        XCTAssertEqual(machine.state, .firstDown(at: 2.15))
        machine.handleFlagsChanged([], at: 2.20)
        XCTAssertEqual(machine.state, .firstUp(at: 2.20))

        machine.handleFlagsChanged([.control], at: 2.30)
        XCTAssertEqual(machine.state, .secondDown(at: 2.30))
        machine.interrupt()
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.handleFlagsChanged([], at: 2.35))
    }

    func testRepeatedDownEventsPreserveInitialPressTimestamp() {
        var machine = DoubleTapModifierStateMachine(target: .option, maxTapHold: 0.30, maxTapGap: 0.30)

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.25))
        XCTAssertEqual(machine.state, .firstDown(at: 1.00))

        // Release at 1.35 is 0.35s after original 1.00 press (> 0.30s), so it expires.
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.35))
        XCTAssertEqual(machine.state, .idle)
    }

    func testTargetChangeMidSequenceResetsState() {
        var machine = DoubleTapModifierStateMachine(target: .option, maxTapHold: 0.30, maxTapGap: 0.30)

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.05))
        XCTAssertEqual(machine.state, .firstUp(at: 1.05))

        XCTAssertFalse(machine.handleFlagsChanged([.command], target: .command, at: 1.10))
        XCTAssertEqual(machine.state, .firstDown(at: 1.10))
        XCTAssertFalse(machine.handleFlagsChanged([], target: .command, at: 1.15))
        XCTAssertEqual(machine.state, .firstUp(at: 1.15))
    }

    func testNonMonotonicTimestampsDoNotFire() {
        var machine = DoubleTapModifierStateMachine(target: .option, maxTapHold: 0.30, maxTapGap: 0.30)

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 5.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 4.90))
        XCTAssertEqual(machine.state, .idle)

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 5.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 5.05))
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 5.10))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 5.08))
        XCTAssertEqual(machine.state, .idle)
    }

    func testCustomTimingConstantsAreRespected() {
        var machine = DoubleTapModifierStateMachine(target: .option, maxTapHold: 0.10, maxTapGap: 0.15)

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 1.08))
        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 1.20))
        XCTAssertTrue(machine.handleFlagsChanged([], at: 1.28))

        XCTAssertFalse(machine.handleFlagsChanged([.option], at: 2.00))
        XCTAssertFalse(machine.handleFlagsChanged([], at: 2.12)) // > 0.10 hold
        XCTAssertEqual(machine.state, .idle)
    }
}
