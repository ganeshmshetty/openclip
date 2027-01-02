// PopupWindowController+GroupAim.swift
// OpenClip
//
// Sub-bar dwell, diagonal menu-aim triangle evaluation, and neighbor dismissal timers.
import AppKit
import Core

extension PopupWindowController {
    /// Pending aim toward an immediate neighbor. Committing switches to an adjacent group or,
    /// for a normal action, dismisses the open row.
    struct PendingGroupAim {
        let groupID: String
        let commit: @MainActor () -> Void
    }

    struct AimSegment {
        var previous: CGPoint?
        var current: CGPoint
        var isNewMovement: Bool
    }

    func handleCancelSubBarDwell() {
        clearPendingGroupAim()
        if let targetID = hoveredBarTargetID, let currentIndex = hoveredBarSlotIndex,
           subBarController.isImmediateNeighbor(actionIndex: currentIndex) {
            // Pointer is over an immediate neighbor: cancel dwell without starting grace. A normal
            // neighbor (including non-action bar controls like the search button) gets the same
            // 200 ms aim window as an adjacent group, but expires to dismissal.
            subBarController.cancelDwell(startGrace: false)
            subBarController.cancelGrace()
            if hoveredAction?.opensSubActions != true {
                beginNeighborDismissAim(for: targetID)
            }
            return
        }
        subBarController.cancelDwell()
    }

    func handleSubBarToggle(for action: any Action, index: Int, frame: CGRect) {
        if subBarController.isShowing, subBarController.activeState?.groupID == action.id {
            subBarController.hide()
            modeStore.isSubBarActive = false
            modeStore.activeSubGroupID = nil
            return
        }
        // Click and hover feel the same: both open transiently with immediate-neighbor tolerance
        showSubBar(for: action, index: index, frame: frame, isPinned: false)
    }

    func handleSubBarDwell(for action: any Action, index: Int, frame: CGRect) {
        // An adjacent group must not replace the open row while the pointer is only
        // crossing it on the way in (#194). The triangle decides; other groups still switch now.
        if subBarController.isShowing,
           subBarController.activeState?.groupID != action.id,
           subBarController.isImmediateNeighbor(actionIndex: index) {
            beginAdjacentGroupAim(for: action, index: index, frame: frame)
            return
        }
        clearPendingGroupAim()
        let remainingCooldown = max(0, suppressSubBarDwellUntil - ProcessInfo.processInfo.systemUptime)
        let delayNanos = max(150_000_000, UInt64((remainingCooldown * 1_000_000_000).rounded()))
        subBarController.startDwell(delayNanoseconds: delayNanos) { [weak self] in
            guard let self else { return }
            self.showSubBar(for: action, index: index, frame: frame, isPinned: false)
        }
    }

    private func beginAdjacentGroupAim(for action: any Action, index: Int, frame: CGRect) {
        clearPendingGroupAim()
        pendingGroupAim = PendingGroupAim(groupID: action.id) { [weak self] in
            self?.showSubBar(for: action, index: index, frame: frame, isPinned: false)
        }
        let location = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let segment = aimSegment(for: location)
        notePointer(at: location, now: now)
        lastPointerMoveTime = now
        evaluateGroupAim(segment: segment, at: location, now: now)
    }

    func beginNeighborDismissAimIfNeeded(for targetID: String) {
        guard pendingGroupAim?.groupID != targetID else { return }
        beginNeighborDismissAim(for: targetID)
    }

    /// A non-group neighbor shares the adjacent-group aim window; its commit is dismissal instead
    /// of switching to another row.
    private func beginNeighborDismissAim(for targetID: String) {
        clearPendingGroupAim()
        pendingGroupAim = PendingGroupAim(groupID: targetID) { [weak self] in
            self?.subBarController.hide()
        }
        let location = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let segment = aimSegment(for: location)
        notePointer(at: location, now: now)
        lastPointerMoveTime = now
        evaluateGroupAim(segment: segment, at: location, now: now)
    }

    func trackPointerForGroupAim(at location: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let segment = aimSegment(for: location)
        notePointer(at: location, now: now)
        guard pendingGroupAim != nil else { return }
        evaluateGroupAim(segment: segment, at: location, now: now)
    }

    private func evaluateGroupAim(segment: AimSegment, at location: CGPoint, now: TimeInterval) {
        guard let pending = pendingGroupAim, subBarController.isShowing, !subBarController.isPinned else {
            clearPendingGroupAim()
            return
        }
        guard hoveredBarTargetID == pending.groupID else {
            clearPendingGroupAim()
            return
        }
        // The panel's shadow ring overlaps the main bar, so the triangle uses the visible row.
        let rect = subBarController.panelFrame.insetBy(
            dx: PopupMetrics.popupShadowInset,
            dy: PopupMetrics.popupShadowInset
        )
        let rested = segment.isNewMovement ? 0 : pointerRestDuration(at: location, now: now)
        let decision = SubBarAim.decision(
            previous: segment.previous,
            current: segment.current,
            subBarRect: rect,
            rested: rested
        )
        switch decision {
        case .switchToHovered:
            // Leaving the triangle lets the existing 200 ms countdown run without resetting on further away-movement.
            subBarController.cancelGrace()
            if groupAimRestTask == nil {
                armGroupAimRest(for: pending.groupID)
            }
        case .keepMovingToward:
            subBarController.cancelGrace()
            if segment.isNewMovement || groupAimRestTask == nil {
                armGroupAimRest(for: pending.groupID)
            }
        case .keepResting:
            subBarController.cancelGrace()
            if groupAimRestTask == nil {
                armGroupAimRest(for: pending.groupID)
            }
        }
    }

    private func aimSegment(for location: CGPoint) -> AimSegment {
        guard let latest = latestPointerLocation else {
            return AimSegment(previous: nil, current: location, isNewMovement: false)
        }
        if hypot(location.x - latest.x, location.y - latest.y) < SubBarAim.movementEpsilon {
            return AimSegment(previous: previousPointerLocation, current: latest, isNewMovement: false)
        }
        return AimSegment(previous: latest, current: location, isNewMovement: true)
    }

    private func notePointer(at location: CGPoint, now: TimeInterval) {
        guard let latest = latestPointerLocation else {
            latestPointerLocation = location
            lastPointerMoveTime = now
            return
        }
        guard hypot(location.x - latest.x, location.y - latest.y) >= SubBarAim.movementEpsilon else { return }
        previousPointerLocation = latest
        latestPointerLocation = location
        lastPointerMoveTime = now
    }

    private func pointerRestDuration(at location: CGPoint, now: TimeInterval) -> TimeInterval {
        guard let latest = latestPointerLocation,
              hypot(location.x - latest.x, location.y - latest.y) < SubBarAim.movementEpsilon,
              let lastPointerMoveTime else { return 0 }
        return max(0, now - lastPointerMoveTime)
    }

    private func armGroupAimRest(for groupID: String) {
        groupAimRestTask?.cancel()
        let nanos = UInt64((SubBarAim.switchDwell * 1_000_000_000).rounded())
        groupAimRestTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self.groupAimRestTask = nil
            guard let pending = self.pendingGroupAim, pending.groupID == groupID,
                  self.hoveredBarTargetID == groupID,
                  self.subBarController.isShowing,
                  self.subBarController.activeState?.groupID != groupID else { return }
            // No further mouse event arrives while the pointer is still, so the timer is the rest half of SubBarAim.
            self.commitPendingGroupAim()
        }
    }

    private func commitPendingGroupAim() {
        let pending = pendingGroupAim
        clearPendingGroupAim()
        pending?.commit()
    }

    func clearPendingGroupAim() {
        pendingGroupAim = nil
        groupAimRestTask?.cancel()
        groupAimRestTask = nil
    }
}
