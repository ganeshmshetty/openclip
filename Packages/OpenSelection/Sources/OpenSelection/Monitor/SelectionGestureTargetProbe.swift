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
        return walkWindowChrome(
            from: hit,
            deadline: deadline,
            attribute: { name, element in
                AXDeadlineRunner.attribute(name, of: element, deadline: deadline)
            },
            parent: { element in
                AXDeadlineRunner.elementAttribute(kAXParentAttribute, of: element, deadline: deadline)
            }
        )
    }

    static func walkWindowChrome<Element>(
        from start: Element,
        deadline: ContinuousClock.Instant,
        attribute: (String, Element) -> Any?,
        parent: (Element) -> Element?
    ) -> Bool {
        var current: Element? = start
        var depth = 0
        while let element = current, depth < 8, ContinuousClock.now < deadline {
            depth += 1
            guard let role = attribute(kAXRoleAttribute, element) as? String else { return false }
            switch role {
            case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea", "AXWindow":
                return false
            case "AXToolbar", "AXTitleBar":
                return true
            default:
                if (attribute(kAXSubroleAttribute, element) as? String) == "AXTitleBar" {
                    return true
                }
            }
            current = parent(element)
        }
        return false
    }
}
