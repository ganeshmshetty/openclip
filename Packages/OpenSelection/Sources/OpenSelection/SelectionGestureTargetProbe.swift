// SelectionGestureTargetProbe.swift
// OpenSelection
//
// Bounded AX hit-test used by automatic mouse selection to avoid treating window chrome
// as selected content. AX failures and unrecognized trees fail open.
internal import ApplicationServices
internal import CoreGraphics
internal import Foundation

internal struct SelectionGestureTargetProbe: Sendable {
    typealias Lookup = @Sendable (pid_t, CGPoint, ContinuousClock.Instant) -> Bool

    private static let runner = AXDeadlineRunner(label: "com.openselection.ax-gesture-target")

    private let lookup: Lookup
    private let timeout: TimeInterval
    private let maxConcurrent: Int

    static let `default` = SelectionGestureTargetProbe()

    init(
        timeout: TimeInterval = InternalConfiguration.default.axReadTimeout,
        maxConcurrent: Int = InternalConfiguration.default.axMaxConcurrentInspects,
        lookup: Lookup? = nil
    ) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.lookup = lookup ?? Self.lookupWindowChrome
    }

    func isWindowChrome(at point: CGPoint, pid: pid_t) async -> Bool {
        guard pid > 0, !Task.isCancelled else { return false }
        let lookup = self.lookup
        return await Self.runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: false,
            work: { deadline in lookup(pid, point, deadline) }
        )
    }

    static func isWindowChrome(ancestorRoles: [String], subroles: [String?] = []) -> Bool {
        for (index, role) in ancestorRoles.prefix(8).enumerated() {
            let subrole = index < subroles.count ? subroles[index] : nil
            if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea"].contains(role) {
                return false
            }
            if role == "AXToolbar" || role == "AXTitleBar" || subrole == "AXTitleBar" {
                return true
            }
            if role == "AXWindow" { return false }
        }
        return false
    }

    private static func lookupWindowChrome(pid: pid_t, point: CGPoint, deadline: ContinuousClock.Instant) -> Bool {
        guard let hit = AXDeadlineRunner.elementAt(point: point, deadline: deadline) else { return false }
        var hitPID: pid_t = 0
        guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID == pid else { return false }

        var roles: [String] = []
        var subroles: [String?] = []
        var current: AXUIElement? = hit
        while let element = current, roles.count < 8, ContinuousClock.now < deadline {
            guard let role = AXDeadlineRunner.attribute(kAXRoleAttribute, of: element, deadline: deadline) as? String else {
                return false
            }
            roles.append(role)
            subroles.append(AXDeadlineRunner.attribute(kAXSubroleAttribute, of: element, deadline: deadline) as? String)
            if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) { return false }
            if role == "AXWebArea" { return false }
            if role == "AXToolbar" || role == "AXTitleBar" || subroles.last == "AXTitleBar" { return true }
            if role == "AXWindow" { return false }
            current = AXDeadlineRunner.elementAttribute(kAXParentAttribute, of: element, deadline: deadline)
        }
        return isWindowChrome(ancestorRoles: roles, subroles: subroles)
    }
}
