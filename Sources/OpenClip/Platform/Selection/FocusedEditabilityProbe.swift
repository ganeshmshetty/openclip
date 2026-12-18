// FocusedEditabilityProbe.swift
// OpenClip
//
// Answers whether the focused element or a pointer-targeted control accepts text edits,
// without reading a selection.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct FocusedEditabilityProbe: Sendable {
    public static let shared = FocusedEditabilityProbe()

    private static let editableTextRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox"
    ]

    private let runner: BoundedAXRunner
    private let timeout: TimeInterval
    private let maxConcurrent: Int

    public init(timeout: TimeInterval = 0.5, maxConcurrent: Int = 4) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = BoundedAXRunner(label: "com.openclip.editability-probe", maxConcurrent: maxConcurrent)
    }

    /// True when the focused element in `pid` accepts text edits, false when it does not,
    /// or `nil` when Accessibility could not answer before the deadline.
    public func probe(pid: pid_t) async -> Bool? {
        guard pid > 0, !Task.isCancelled, AXIsProcessTrusted() else { return nil }
        return await runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: nil,
            work: { deadline in
                guard let focused = Self.focusedElement(pid: pid, deadline: deadline) else { return nil }
                return Self.isEditableContext(focused, deadline: deadline)
            }
        )
    }

    /// Off-main-thread, deadline-bounded AX check for whether `screenPoint` (Cocoa coordinates)
    /// in `pid` sits over an editable text control.
    public func isEditable(at screenPoint: CGPoint, pid: pid_t) async -> Bool {
        guard pid > 0, !Task.isCancelled, AXIsProcessTrusted() else { return false }
        let axPoint = await MainActor.run { Self.axPoint(fromCocoa: screenPoint) }
        guard !Task.isCancelled else { return false }
        return await runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: false,
            work: { deadline in
                Self.lookupEditableText(pid: pid, point: axPoint, deadline: deadline)
            }
        )
    }

    @MainActor
    private static func axPoint(fromCocoa point: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    private static func isEditableContext(_ element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        let role = BoundedAXRunner.attribute(kAXRoleAttribute, of: element, deadline: deadline) as? String
        let isValueSettable = BoundedAXRunner.isAttributeSettable(kAXValueAttribute, on: element, deadline: deadline)
        let isSelectedTextSettable = BoundedAXRunner.isAttributeSettable(kAXSelectedTextAttribute, on: element, deadline: deadline)
        if isValueSettable == true || isSelectedTextSettable == true {
            return true
        }
        guard let role, editableTextRoles.contains(role) else { return false }
        if isValueSettable == false && isSelectedTextSettable == false {
            return false
        }
        return true
    }

    private static func lookupEditableText(pid: pid_t, point: CGPoint, deadline: ContinuousClock.Instant) -> Bool {
        if let hit = BoundedAXRunner.elementAt(point: point, deadline: deadline) {
            var hitPID: pid_t = 0
            if AXUIElementGetPid(hit, &hitPID) == .success, hitPID == pid,
               isOrContainsEditableTextControl(hit, deadline: deadline) {
                return true
            }
        }
        guard let focused = focusedElement(pid: pid, deadline: deadline),
              isEditableTextControl(focused, deadline: deadline),
              let focusedFrame = BoundedAXRunner.frame(of: focused, deadline: deadline) else {
            return false
        }
        return focusedFrame.insetBy(dx: -12, dy: -12).contains(point)
    }

    private static func focusedElement(pid: pid_t, deadline: ContinuousClock.Instant) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        return BoundedAXRunner.elementAttribute(kAXFocusedUIElementAttribute, of: appElement, deadline: deadline)
    }

    private static func isOrContainsEditableTextControl(_ start: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        var current: AXUIElement? = start
        var depth = 0
        while let element = current, depth < 6, ContinuousClock.now < deadline {
            if isEditableTextControl(element, deadline: deadline) { return true }
            current = BoundedAXRunner.elementAttribute(kAXParentAttribute, of: element, deadline: deadline)
            depth += 1
        }
        return false
    }

    private static func isEditableTextControl(_ element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        if let role = BoundedAXRunner.attribute(kAXRoleAttribute, of: element, deadline: deadline) as? String,
           editableTextRoles.contains(role) {
            let isValueSettable = BoundedAXRunner.isAttributeSettable(kAXValueAttribute, on: element, deadline: deadline)
            let isSelectedTextSettable = BoundedAXRunner.isAttributeSettable(kAXSelectedTextAttribute, on: element, deadline: deadline)
            if isValueSettable == false && isSelectedTextSettable == false {
                return false
            }
            return true
        }
        return BoundedAXRunner.isAttributeSettable(kAXSelectedTextAttribute, on: element, deadline: deadline) == true
    }
}
