// EditabilityProbe.swift
// OpenSelection
//
// Answers whether the focused element or a pointer-targeted control accepts text edits,
// without reading a selection.
internal import ApplicationServices
internal import CoreGraphics
internal import Foundation

internal struct EditabilityProbe: Sendable {
    typealias Lookup = @Sendable (_ pid: pid_t?, _ deadline: ContinuousClock.Instant) -> Bool?
    typealias PointLookup = @Sendable (_ pid: pid_t, _ axPoint: CGPoint, _ deadline: ContinuousClock.Instant) -> Bool

    private static let editableTextRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    private let runner: AXDeadlineRunner
    private let lookup: Lookup
    private let pointLookup: PointLookup
    private let diagnostics: (any DiagnosticSink)?
    private let requiresAXTrustForFocused: Bool
    private let requiresAXTrustForPoint: Bool
    let timeout: TimeInterval
    let maxConcurrent: Int

    init(
        configuration: InternalConfiguration = .default,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.timeout = configuration.axReadTimeout
        self.maxConcurrent = configuration.axMaxConcurrentInspects
        self.runner = AXDeadlineRunner(label: "com.openselection.editability-probe", maxConcurrent: configuration.axMaxConcurrentInspects)
        self.lookup = Self.defaultFocusedLookup
        self.pointLookup = Self.lookupEditableText
        self.diagnostics = diagnostics
        self.requiresAXTrustForFocused = true
        self.requiresAXTrustForPoint = true
    }

    init(
        timeout: TimeInterval,
        maxConcurrent: Int = InternalConfiguration.default.axMaxConcurrentInspects,
        diagnostics: (any DiagnosticSink)? = nil,
        pointLookup: PointLookup? = nil
    ) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = AXDeadlineRunner(label: "com.openselection.editability-probe", maxConcurrent: maxConcurrent)
        self.lookup = Self.defaultFocusedLookup
        self.pointLookup = pointLookup ?? Self.lookupEditableText
        self.diagnostics = diagnostics
        self.requiresAXTrustForFocused = true
        self.requiresAXTrustForPoint = pointLookup == nil
    }

    init(
        lookup: @escaping Lookup,
        timeout: TimeInterval = 0.5,
        maxConcurrent: Int = InternalConfiguration.default.axMaxConcurrentInspects,
        diagnostics: (any DiagnosticSink)? = nil
    ) {
        self.lookup = lookup
        self.pointLookup = Self.lookupEditableText
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.runner = AXDeadlineRunner(label: "com.openselection.editability-probe", maxConcurrent: maxConcurrent)
        self.diagnostics = diagnostics
        self.requiresAXTrustForFocused = false
        self.requiresAXTrustForPoint = true
    }

    /// True when the focused element positively accepts text edits, false when it positively
    /// does not, nil when Accessibility could not answer before the deadline.
    func probe(pid: pid_t? = nil) async -> Bool? {
        if requiresAXTrustForFocused && !AXIsProcessTrusted() { return nil }
        let timeoutSeconds = timeout
        let lookup = self.lookup
        let diagnostics = self.diagnostics
        return await runner.run(
            timeout: timeoutSeconds,
            maxConcurrent: maxConcurrent,
            fallback: nil,
            onTimeout: {
                SelectionTrace.emit(
                    to: diagnostics,
                    .warning,
                    .ax,
                    "editability probe deadline exceeded",
                    fields: ["timeoutMicros": .micros(UInt32(timeoutSeconds * 1_000_000))]
                )
            },
            work: { deadline in lookup(pid, deadline) }
        )
    }

    /// Off-main-thread, deadline-bounded AX check for whether `axPoint` in `pid` sits over
    /// an editable text control.
    func isEditable(at axPoint: CGPoint, pid: pid_t) async -> Bool {
        guard pid > 0, !Task.isCancelled else { return false }
        if requiresAXTrustForPoint && !AXIsProcessTrusted() { return false }
        let pointLookup = self.pointLookup
        return await runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: false,
            work: { deadline in pointLookup(pid, axPoint, deadline) }
        )
    }

    /// Optional variant distinguishing AX unavailability (`nil`) from a definite non-editable result (`false`).
    func isEditableResult(at axPoint: CGPoint, pid: pid_t) async -> Bool? {
        guard pid > 0, !Task.isCancelled else { return nil }
        if requiresAXTrustForPoint && !AXIsProcessTrusted() { return nil }
        let pointLookup = self.pointLookup
        return await runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: nil,
            work: { deadline in Optional(pointLookup(pid, axPoint, deadline)) }
        )
    }

    static func isEditable(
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

    private static let defaultFocusedLookup: Lookup = { pid, deadline in
        if let pid, pid > 0 {
            guard let focused = focusedElement(pid: pid, deadline: deadline) else { return nil }
            let role = AXDeadlineRunner.attribute(kAXRoleAttribute, of: focused, deadline: deadline) as? String
            let isValueSettable = isAttributeSettable(kAXValueAttribute, on: focused, deadline: deadline)
            let isSelectedTextSettable = isAttributeSettable(kAXSelectedTextAttribute, on: focused, deadline: deadline)
            let target = AXElementInspector.Target(
                focusedElement: focused,
                role: role,
                isValueSettable: isValueSettable,
                isSelectedTextSettable: isSelectedTextSettable
            )
            return SelectionRetrievalCoordinator.isEditableContext(target)
        }
        let target = AXElementInspector.inspect(deadline: deadline)
        guard target.focusedElement != nil else { return nil }
        return SelectionRetrievalCoordinator.isEditableContext(target)
    }

    private static func isAttributeSettable(
        _ name: String,
        on element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> Bool? {
        guard AXDeadlineRunner.applyTimeout(to: element, deadline: deadline) else { return nil }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success else { return nil }
        return settable.boolValue
    }

    private static func lookupEditableText(pid: pid_t, point: CGPoint, deadline: ContinuousClock.Instant) -> Bool {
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

    private static func focusedElement(pid: pid_t, deadline: ContinuousClock.Instant) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        return AXDeadlineRunner.elementAttribute(kAXFocusedUIElementAttribute, of: appElement, deadline: deadline)
    }

    private static func isOrContainsEditableTextControl(_ start: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        var current: AXUIElement? = start
        var depth = 0
        while let element = current, depth < 6, ContinuousClock.now < deadline {
            if isEditableTextControl(element, deadline: deadline) { return true }
            current = AXDeadlineRunner.elementAttribute(kAXParentAttribute, of: element, deadline: deadline)
            depth += 1
        }
        return false
    }

    static func isEditableControl(
        role: String?,
        isValueSettable: Bool?,
        isSelectedTextSettable: Bool?
    ) -> Bool {
        if let role, editableTextRoles.contains(role) {
            if isValueSettable == false && isSelectedTextSettable == false {
                return false
            }
            return true
        }
        return isSelectedTextSettable == true
    }

    private static func isEditableTextControl(_ element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        let role = AXDeadlineRunner.attribute(kAXRoleAttribute, of: element, deadline: deadline) as? String
        if let role, editableTextRoles.contains(role) {
            let isValueSettable = isAttributeSettable(kAXValueAttribute, on: element, deadline: deadline)
            let isSelectedTextSettable = isAttributeSettable(kAXSelectedTextAttribute, on: element, deadline: deadline)
            return isEditableControl(role: role, isValueSettable: isValueSettable, isSelectedTextSettable: isSelectedTextSettable)
        }
        let isSelectedTextSettable = isAttributeSettable(kAXSelectedTextAttribute, on: element, deadline: deadline)
        return isEditableControl(role: role, isValueSettable: nil, isSelectedTextSettable: isSelectedTextSettable)
    }
}
