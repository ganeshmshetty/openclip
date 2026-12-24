import AppKit
import OpenSelectionCore
import XCTest
@testable import OpenSelection

private final class GuardStubRunningApp: NSRunningApplication, @unchecked Sendable {
    private let stubPID: pid_t
    private let stubBundleID: String
    private let stubPolicy: NSApplication.ActivationPolicy

    init(pid: pid_t, bundleID: String = "com.example.stub", policy: NSApplication.ActivationPolicy = .accessory) {
        self.stubPID = pid
        self.stubBundleID = bundleID
        self.stubPolicy = policy
        super.init()
    }

    override var processIdentifier: pid_t { stubPID }
    override var bundleIdentifier: String? { stubBundleID }
    override var activationPolicy: NSApplication.ActivationPolicy { stubPolicy }
}

@MainActor
private final class MutableBox<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

@MainActor
final class ActiveTargetGuardTests: XCTestCase {
    func testRegularFrontmostStatusAndPriorityOrdering() async {
        let frontmost = MutableBox<pid_t?>(100)
        let overlay = MutableBox(false)
        let stillCurrent = MutableBox(true)

        let targetGuard = ActiveTargetGuard(
            targetPID: 100,
            frontmostPID: { frontmost.value },
            isOverlayPresent: { overlay.value },
            isStillCurrent: { stillCurrent.value }
        )

        XCTAssertFalse(targetGuard.isNonActivating)
        XCTAssertTrue(targetGuard.isTargetActiveSync())
        XCTAssertTrue(targetGuard.isCurrent())
        XCTAssertTrue(targetGuard.isAuthorized())
        XCTAssertNil(targetGuard.authorizationFailure())
        XCTAssertEqual(targetGuard.authorizationFailure(fallback: .copyBlocked), .copyBlocked)
        let activeAsync = await targetGuard.verifyTargetActiveAsync()
        let authorizedAsync = await targetGuard.verifyAuthorizedAsync()
        XCTAssertTrue(activeAsync)
        XCTAssertTrue(authorizedAsync)

        // Overlay active alone reports .overlayActive.
        overlay.value = true
        XCTAssertTrue(targetGuard.isCurrent())
        XCTAssertFalse(targetGuard.isAuthorized())
        XCTAssertEqual(targetGuard.authorizationFailure(), .overlayActive)

        // Target switch takes precedence over overlay.
        frontmost.value = 200
        XCTAssertFalse(targetGuard.isTargetActiveSync())
        XCTAssertFalse(targetGuard.isCurrent())
        XCTAssertEqual(targetGuard.authorizationFailure(), .targetChanged)

        // Still-current becoming false triggers .targetChanged even when frontmost matches.
        frontmost.value = 100
        overlay.value = false
        stillCurrent.value = false
        XCTAssertTrue(targetGuard.isTargetActiveSync())
        XCTAssertFalse(targetGuard.isCurrent())
        XCTAssertFalse(targetGuard.isAuthorized())
        XCTAssertEqual(targetGuard.authorizationFailure(), .targetChanged)

        // Task cancellation takes precedence over targetChanged and overlayActive.
        frontmost.value = 200
        overlay.value = true
        let cancelledStatus: InternalReadStatus? = await withCheckedContinuation { continuation in
            let task = Task { @MainActor in
                await Task.yield()
                continuation.resume(returning: targetGuard.authorizationFailure())
            }
            task.cancel()
        }
        XCTAssertEqual(cancelledStatus, .cancelled)
    }

    func testNonActivatingTargetAuthorizationAndFocusLoss() async {
        let frontmost = MutableBox<pid_t?>(500)
        let focused = MutableBox(true)
        let overlay = MutableBox(false)
        let asyncChecks = MutableBox(0)

        let targetGuard = ActiveTargetGuard(
            targetPID: 700,
            frontmostPID: { frontmost.value },
            verifyNonActivatingFocus: { pid in
                asyncChecks.value += 1
                return pid == 700 && focused.value
            },
            isOverlayPresent: { overlay.value }
        )

        XCTAssertTrue(targetGuard.isNonActivating)
        XCTAssertTrue(targetGuard.isTargetActiveSync())
        XCTAssertTrue(targetGuard.isAuthorized())

        let authorized = await targetGuard.verifyAuthorizedAsync()
        XCTAssertTrue(authorized)
        XCTAssertEqual(asyncChecks.value, 1)

        // Lost async focus rejects verifyAuthorizedAsync and verifyTargetActiveAsync.
        focused.value = false
        let lostFocus = await targetGuard.verifyTargetActiveAsync()
        let lostAuthorized = await targetGuard.verifyAuthorizedAsync()
        XCTAssertFalse(lostFocus)
        XCTAssertFalse(lostAuthorized)
        XCTAssertEqual(asyncChecks.value, 3)

        // Frontmost changing away from initialFrontmostPID rejects synchronously without async probe.
        focused.value = true
        frontmost.value = 999
        XCTAssertFalse(targetGuard.isTargetActiveSync())
        XCTAssertEqual(targetGuard.authorizationFailure(), .targetChanged)
        let afterSwitch = await targetGuard.verifyAuthorizedAsync()
        XCTAssertFalse(afterSwitch)
        XCTAssertEqual(asyncChecks.value, 3)

        // Overlay appearing during async focus check rejects verifyAuthorizedAsync.
        frontmost.value = 500
        let overlayGuard = ActiveTargetGuard(
            targetPID: 700,
            frontmostPID: { frontmost.value },
            verifyNonActivatingFocus: { _ in
                overlay.value = true
                return true
            },
            isOverlayPresent: { overlay.value }
        )
        let blockedAfterFocus = await overlayGuard.verifyAuthorizedAsync()
        XCTAssertFalse(blockedAfterFocus)
    }

    func testNilTargetPIDFallbackAndOverlayCheckerOverride() {
        let frontmost = MutableBox<pid_t?>(300)
        let withInitial = ActiveTargetGuard(
            targetPID: nil,
            frontmostPID: { frontmost.value },
            isOverlayPresent: { false }
        )
        XCTAssertFalse(withInitial.isNonActivating)
        XCTAssertTrue(withInitial.isTargetActiveSync())
        frontmost.value = 301
        XCTAssertFalse(withInitial.isTargetActiveSync())

        let withoutInitial = ActiveTargetGuard(
            targetPID: nil,
            frontmostPID: { nil },
            isOverlayPresent: { false }
        )
        XCTAssertTrue(withoutInitial.isTargetActiveSync())

        let capturedIntent = MutableBox<CopyTriggerGate.Intent?>(nil)
        let checker = ActiveTargetGuard.overlayChecker(
            intent: .automaticCapture,
            override: { intent in
                capturedIntent.value = intent
                return true
            }
        )
        XCTAssertTrue(checker())
        XCTAssertEqual(capturedIntent.value, .automaticCapture)
    }

    func testSessionTokenScopingInvalidationAndAsyncVerification() async {
        let session = ActiveTargetGuard.Session()
        let baseApp = GuardStubRunningApp(pid: 100, policy: .regular)
        let panelApp = GuardStubRunningApp(pid: 200, policy: .accessory)
        let frontmost = MutableBox<NSRunningApplication?>(baseApp)
        let focused = MutableBox<NSRunningApplication?>(panelApp)
        session.frontmostAppProvider = { frontmost.value }
        session.focusedAppProvider = { focused.value }

        // Regular session ignores invalidateIfNonActivating and passes verifyTargetStillActive.
        let regularToken = session.begin(source: 100, frontmost: 100)
        XCTAssertFalse(session.isCurrentlyNonActivating)
        session.invalidateIfNonActivating()
        XCTAssertEqual(session.currentPID(), 100)
        let regularActive = await session.verifyTargetStillActive()
        XCTAssertTrue(regularActive)

        // Starting a new non-activating session supersedes the old token.
        let panelToken = session.begin(source: 200, frontmost: 100)
        XCTAssertTrue(session.isCurrentlyNonActivating)
        XCTAssertEqual(session.currentToken, panelToken)

        // Stale token mutations are no-ops.
        session.setFocusedValid(false, for: regularToken)
        session.end(regularToken)
        XCTAssertEqual(session.currentToken, panelToken)
        XCTAssertEqual(session.currentPID(), 200)

        let panelActive = await session.verifyTargetStillActive()
        XCTAssertTrue(panelActive)

        // invalidateIfNonActivating clears currentPID for non-activating sessions.
        session.invalidateIfNonActivating()
        XCTAssertNil(session.currentPID())
        let afterInvalidate = await session.verifyTargetStillActive()
        XCTAssertFalse(afterInvalidate)

        // Fresh non-activating session fails and latches invalid when async focus is lost.
        let token2 = session.begin(source: 200, frontmost: 100)
        focused.value = nil
        let lostFocus = await session.verifyTargetStillActive()
        XCTAssertFalse(lostFocus)
        XCTAssertNil(session.currentPID())

        // Changing frontmost also invalidates currentPID.
        session.end(token2)
        XCTAssertNil(session.currentToken)
        let token3 = session.begin(source: 200, frontmost: 100)
        frontmost.value = panelApp
        XCTAssertNil(session.currentPID())
        session.end(token3)
        XCTAssertEqual(session.currentPID(), 200)
    }

    func testSimpleTargetProviderInitializerForwardsTargetActiveChecker() async {
        let board = NSPasteboard(name: .init("com.openselection.tests.simple-init.\(UUID().uuidString)"))
        board.setString("old", forType: .string)
        defer { board.releaseGlobally() }

        let checkerCalledWith = MutableBox<[pid_t]>([])
        let posted = MutableBox(0)
        let coordinator = SelectionRetrievalCoordinator(
            configuration: InternalConfiguration(pasteboard: board),
            pasteboardCoordinator: PasteboardCoordinator(),
            inspect: { AXElementInspector.Target() },
            frontmostPID: { 49533 },
            targetActiveChecker: { pid in
                checkerCalledWith.value.append(pid)
                return pid == 70452
            },
            isOverlayPresent: { _ in false },
            mouseLocation: { .zero },
            waitForModifiers: {},
            postKey: { _, _ in
                posted.value += 1
                board.clearContents()
                board.setString("copied via simple init", forType: .string)
            }
        )

        let response = await coordinator.retrieveResponse(
            for: TargetApp(bundleID: "com.example.panel", name: "Panel", pid: 70452),
            rule: AppRule(capture: CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)),
            gate: SelectionGate(skipRoles: [], allowedCursors: [.beam]),
            cursor: .beam,
            options: InternalReadOptions(trigger: .explicit, isSelectAll: false, copyFallback: .explicit, requireCopyEvidence: false)
        )

        XCTAssertEqual(checkerCalledWith.value, [70452])
        XCTAssertEqual(posted.value, 1)
        XCTAssertEqual(response.result?.text, "copied via simple init")
    }
}
