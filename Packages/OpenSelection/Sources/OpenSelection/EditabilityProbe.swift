// EditabilityProbe.swift
// OpenSelection
//
// Answers whether the focused element or a pointer-targeted control accepts text edits,
// without reading a selection.
import ApplicationServices
import CoreGraphics
import Foundation

public struct EditabilityProbe: Sendable {
    public typealias Lookup = @Sendable (_ deadline: Date?) -> Bool?
    public typealias PointLookup = @Sendable (_ pid: pid_t, _ axPoint: CGPoint, _ deadline: Date) -> Bool

    private static let probeRunner = AXDeadlineRunner(label: "com.openselection.editability-probe")
    private static let pointRunner = AXDeadlineRunner(label: "com.openselection.ax-editability")
    private static let editableTextRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    public static let `default` = EditabilityProbe()

    private let lookup: Lookup
    private let pointLookup: PointLookup
    public let timeout: TimeInterval
    public let maxConcurrent: Int

    public init(configuration: SelectionConfiguration = .default) {
        self.timeout = configuration.axReadTimeout
        self.maxConcurrent = configuration.axMaxConcurrentInspects
        self.lookup = Self.defaultFocusedLookup
        self.pointLookup = Self.lookupEditableText
    }

    public init(
        timeout: TimeInterval,
        maxConcurrent: Int = SelectionConfiguration.default.axMaxConcurrentInspects,
        pointLookup: PointLookup? = nil
    ) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.lookup = Self.defaultFocusedLookup
        self.pointLookup = pointLookup ?? Self.lookupEditableText
    }

    init(
        lookup: @escaping Lookup,
        timeout: TimeInterval = 0.5,
        maxConcurrent: Int = SelectionConfiguration.default.axMaxConcurrentInspects
    ) {
        self.lookup = lookup
        self.pointLookup = Self.lookupEditableText
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
    }

    /// True when the focused element positively accepts text edits, false when it positively
    /// does not, nil when Accessibility could not answer before the deadline.
    public func probe() async -> Bool? {
        let timeoutSeconds = timeout
        let lookup = self.lookup
        return await Self.probeRunner.run(
            timeout: timeoutSeconds,
            maxConcurrent: maxConcurrent,
            fallback: nil,
            onTimeout: {
                DiagnosticsHub.shared.log(.warning, .ax, "editability probe deadline exceeded", fields: [
                    "timeoutMicros": .micros(UInt32(timeoutSeconds * 1_000_000))
                ])
            },
            work: { deadline in lookup(deadline) }
        )
    }

    /// Off-main-thread, deadline-bounded AX check for whether `axPoint` in `pid` sits over
    /// an editable text control (hit-test or bounded focused-frame correlation).
    public func isEditable(at axPoint: CGPoint, pid: pid_t) async -> Bool {
        guard pid > 0, !Task.isCancelled else { return false }
        let pointLookup = self.pointLookup
        return await Self.pointRunner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: false,
            work: { deadline in pointLookup(pid, axPoint, deadline) }
        )
    }

    /// Pure classification helper: editable if the hit-test found a text control, or if a
    /// focused editable text control's frame covers `pressAXPoint` within `tolerance`.
    public static func isEditable(
        hitIsEditableControl: Bool,
        focusedIsEditableControl: Bool,
        focusedFrame: CGRect?,
        pressAXPoint: CGPoint,
        tolerance: CGFloat = 12
    ) -> Bool {
        if hitIsEditableControl { return true }
        guard focusedIsEditableControl, let focusedFrame else { return false }
        return focusedFrame.insetBy(dx: -tolerance, dy: -tolerance).contains(pressAXPoint)
    }

    private static let defaultFocusedLookup: Lookup = { deadline in
        let trace = SelectionTrace.create(trigger: .programmatic)
        if let deadline { trace.refreshDeadline(deadline) }
        let target = AXElementInspector.inspect(trace: trace)
        guard target.focusedElement != nil else { return nil }
        return SelectionRetrievalCoordinator.isEditableContext(target)
    }

    private static func lookupEditableText(pid: pid_t, point: CGPoint, deadline: Date) -> Bool {
        if let hit = AXDeadlineRunner.elementAt(point: point, deadline: deadline) {
            var hitPID: pid_t = 0
            if AXUIElementGetPid(hit, &hitPID) == .success, hitPID == pid,
               isOrContainsEditableTextControl(hit, deadline: deadline) {
                return true
            }
        }
        guard let focused = focusedElement(pid: pid, deadline: deadline),
              isEditableTextControl(focused, deadline: deadline) else { return false }
        return isEditable(
            hitIsEditableControl: false,
            focusedIsEditableControl: true,
            focusedFrame: AXDeadlineRunner.frame(of: focused, deadline: deadline),
            pressAXPoint: point
        )
    }

    private static func focusedElement(pid: pid_t, deadline: Date) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        return AXDeadlineRunner.elementAttribute(kAXFocusedUIElementAttribute, of: appElement, deadline: deadline)
    }

    private static func isOrContainsEditableTextControl(_ start: AXUIElement, deadline: Date) -> Bool {
        var current: AXUIElement? = start
        var depth = 0
        while let element = current, depth < 6, Date() < deadline {
            if isEditableTextControl(element, deadline: deadline) { return true }
            current = AXDeadlineRunner.elementAttribute(kAXParentAttribute, of: element, deadline: deadline)
            depth += 1
        }
        return false
    }

    /// Keep the role-based gate: a settable selection range alone also admits read-only
    /// selectable text and must not authorize the clipboard fallback.
    private static func isEditableTextControl(_ element: AXUIElement, deadline: Date) -> Bool {
        guard let role = AXDeadlineRunner.attribute(kAXRoleAttribute, of: element, deadline: deadline) as? String else {
            return false
        }
        return editableTextRoles.contains(role)
    }
}
