// AXElementInspector.swift
// OpenSelection
//
// Fresh, one-shot resolution of the focused application and its focused UI element via the
// macOS accessibility API. Nothing is cached — every `inspect()` call resolves against the
// live accessibility tree.
package import ApplicationServices
internal import CoreGraphics
internal import Foundation

package struct AXElementInspector {
    /// `@unchecked Sendable` because it is an immutable snapshot of AX attribute values: the
    /// CF-type members are never mutated and are safe to hand from the blocking inspect worker to
    /// the consuming strategy.
    package struct Target: @unchecked Sendable {
        package let focusedApp: AXUIElement?
        package let focusedElement: AXUIElement?
        package let role: String?
        package let subRole: String?
        package let parentRoles: Set<String>
        package let containedInRoles: Set<String>
        package let webArea: AXUIElement?
        package let selectedText: String?
        package let selectedTextMarkerRange: AnyObject?
        /// The element `selectedTextMarkerRange` was read from. Parameterized queries must be
        /// issued against this owner so Chromium does not collapse the page selection.
        package let selectedTextMarkerRangeOwner: AXUIElement?
        /// `AXStringForTextMarkerRange` for `selectedTextMarkerRange`, resolved at inspect time.
        package let selectedMarkerText: String?
        package let value: String?
        package let selectedTextRange: AnyObject?
        package let isValueSettable: Bool?
        package let isSelectedTextSettable: Bool?
        package let bounds: CGRect?

        package init(
            focusedApp: AXUIElement? = nil,
            focusedElement: AXUIElement? = nil,
            role: String? = nil,
            subRole: String? = nil,
            parentRoles: Set<String> = [],
            containedInRoles: Set<String> = [],
            webArea: AXUIElement? = nil,
            selectedText: String? = nil,
            selectedTextMarkerRange: AnyObject? = nil,
            selectedTextMarkerRangeOwner: AXUIElement? = nil,
            selectedMarkerText: String? = nil,
            value: String? = nil,
            selectedTextRange: AnyObject? = nil,
            isValueSettable: Bool? = nil,
            isSelectedTextSettable: Bool? = nil,
            bounds: CGRect? = nil
        ) {
            self.focusedApp = focusedApp
            self.focusedElement = focusedElement
            self.role = role
            self.subRole = subRole
            self.parentRoles = parentRoles
            self.containedInRoles = containedInRoles
            self.webArea = webArea
            self.selectedText = selectedText
            self.selectedTextMarkerRange = selectedTextMarkerRange
            self.selectedTextMarkerRangeOwner = selectedTextMarkerRangeOwner
            self.selectedMarkerText = selectedMarkerText
            self.value = value
            self.selectedTextRange = selectedTextRange
            self.isValueSettable = isValueSettable
            self.isSelectedTextSettable = isSelectedTextSettable
            self.bounds = bounds
        }
    }

    package static let ancestorWalkDepth = 25
    package static let webAreaRole = "AXWebArea"
    package static let selectedTextMarkerRangeAttribute = "AXSelectedTextMarkerRange"
    private static let stringForTextMarkerRangeAttribute = "AXStringForTextMarkerRange"

    /// Resolve the focused application FIRST, then its focused UI element — fresh every call.
    package static func inspect(
        ancestorDepth: Int = ancestorWalkDepth,
        deadline: ContinuousClock.Instant? = nil,
        trace: SelectionTrace? = nil
    ) -> Target {
        trace?.log(.debug, .ax, "ax inspect started")
        guard isLive(deadline: deadline) else { return Target() }
        let systemWide = AXUIElementCreateSystemWide()

        // Deliberately unbounded on the system-wide element: setting a messaging timeout on it
        // changes the process-global AX default for unrelated clients.
        let focusedApp = read(systemWide, kAXFocusedApplicationAttribute, trace: trace).flatMap { axElement($0) }
        let focusedElement = focusedApp.flatMap {
            axElement(boundedRead($0, kAXFocusedUIElementAttribute, deadline: deadline, trace: trace))
        }

        var role: String?
        var subRole: String?
        var parentRoles: Set<String> = []
        var containedInRoles: Set<String> = []
        var webArea: AXUIElement?

        if let focusedElement {
            role = boundedRead(focusedElement, kAXRoleAttribute, deadline: deadline, trace: trace) as? String
            subRole = boundedRead(focusedElement, kAXSubroleAttribute, deadline: deadline, trace: trace) as? String

            if role == webAreaRole {
                webArea = focusedElement
            }

            var current = focusedElement
            for _ in 0..<ancestorDepth {
                guard isLive(deadline: deadline) else { break }
                guard let parent = axElement(boundedRead(current, kAXParentAttribute, deadline: deadline, trace: trace)) else { break }
                if CFEqual(parent, current) { break }
                if let parentRole = boundedRead(parent, kAXRoleAttribute, deadline: deadline, trace: trace) as? String {
                    parentRoles.insert(parentRole)
                    containedInRoles.insert(parentRole)
                    if webArea == nil, parentRole == webAreaRole {
                        webArea = parent
                    }
                }
                current = parent
            }
        }

        if shouldSearchWindowForWebArea(focusedRole: role, webArea: webArea), let app = focusedApp,
           let window = boundedRead(app, kAXFocusedWindowAttribute, deadline: deadline, trace: trace).flatMap({ axElement($0) }) {
            webArea = findFirstChild(role: webAreaRole, in: window, maxDepth: 6, read: {
                boundedRead($0, $1, deadline: deadline, trace: trace)
            })
        }

        let selectedText = focusedElement.flatMap {
            boundedRead($0, kAXSelectedTextAttribute, deadline: deadline, trace: trace) as? String
        }
        let marker: (owner: AXUIElement, range: AnyObject)?
        if let focusedElement, let range = boundedRead(focusedElement, selectedTextMarkerRangeAttribute, deadline: deadline, trace: trace) {
            marker = (focusedElement, range)
        } else if let webArea, let range = boundedRead(webArea, selectedTextMarkerRangeAttribute, deadline: deadline, trace: trace) {
            marker = (webArea, range)
        } else {
            marker = nil
        }
        let selectedTextMarkerRange = marker?.range
        let selectedTextMarkerRangeOwner = marker?.owner
        let selectedMarkerText = marker.flatMap {
            markerText(for: $0.owner, markerRange: $0.range, deadline: deadline)
        }
        let value = focusedElement.flatMap {
            boundedRead($0, kAXValueAttribute, deadline: deadline, trace: trace) as? String
        }
        let selectedTextRange = focusedElement.flatMap {
            boundedRead($0, kAXSelectedTextRangeAttribute, deadline: deadline, trace: trace)
        }
        let isValueSettable = focusedElement.flatMap {
            boundedSettable($0, kAXValueAttribute, deadline: deadline)
        }
        let isSelectedTextSettable = focusedElement.flatMap {
            boundedSettable($0, kAXSelectedTextAttribute, deadline: deadline)
        }
        let bounds = bounds(for: focusedElement, range: selectedTextRange, deadline: deadline)

        return Target(
            focusedApp: focusedApp,
            focusedElement: focusedElement,
            role: role,
            subRole: subRole,
            parentRoles: parentRoles,
            containedInRoles: containedInRoles,
            webArea: webArea,
            selectedText: selectedText,
            selectedTextMarkerRange: selectedTextMarkerRange,
            selectedTextMarkerRangeOwner: selectedTextMarkerRangeOwner,
            selectedMarkerText: selectedMarkerText,
            value: value,
            selectedTextRange: selectedTextRange,
            isValueSettable: isValueSettable,
            isSelectedTextSettable: isSelectedTextSettable,
            bounds: bounds
        )
    }

    static func shouldSearchWindowForWebArea(focusedRole: String?, webArea: AXUIElement?) -> Bool {
        guard webArea == nil else { return false }
        guard let focusedRole else { return true }
        return !SelectionRetrievalCoordinator.textEvidenceRoles.contains(focusedRole)
    }

    package static func selectedTextMarkerRange(
        focusedElement: AXUIElement?,
        webArea: AXUIElement?,
        read: (AXUIElement, String) -> CFTypeRef? = { read($0, $1) }
    ) -> AnyObject? {
        focusedElement.flatMap { read($0, selectedTextMarkerRangeAttribute) } ?? webArea.flatMap { read($0, selectedTextMarkerRangeAttribute) }
    }

    package static func markerText(
        for element: AXUIElement?,
        markerRange: AnyObject?,
        deadline: ContinuousClock.Instant? = nil
    ) -> String? {
        guard let element, let markerRange, CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID() else { return nil }
        guard prepareParameterized(element, deadline: deadline) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, stringForTextMarkerRangeAttribute as CFString, markerRange as! AXTextMarkerRange, &value
        ) == .success else { return nil }
        return (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    package static func findFirstChild(
        role: String,
        in element: AXUIElement,
        maxDepth: Int,
        read: (AXUIElement, String) -> CFTypeRef? = { read($0, $1) }
    ) -> AXUIElement? {
        guard maxDepth >= 0 else { return nil }
        if (read(element, kAXRoleAttribute) as? String) == role {
            return element
        }
        guard maxDepth > 0 else { return nil }
        guard let childrenVal = read(element, kAXChildrenAttribute),
              CFGetTypeID(childrenVal) == CFArrayGetTypeID() else { return nil }
        guard let children = childrenVal as? [AXUIElement] else { return nil }
        for child in children {
            if let found = findFirstChild(role: role, in: child, maxDepth: maxDepth - 1, read: read) {
                return found
            }
        }
        return nil
    }

    package static func readResult(
        _ element: AXUIElement,
        _ attribute: String,
        trace: SelectionTrace? = nil
    ) -> AXReadResult<CFTypeRef> {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if err == .success, let value {
            return .value(value)
        }
        let code = AXErrorCode(axError: err)
        if let trace, code != .noValue, code != .attributeUnsupported {
            trace.log(.debug, .ax, "ax attribute read failed", fields: [
                "attribute": .privateToken(attribute),
                "error": .ax(code)
            ])
        }
        return .failure(code)
    }

    package static func read(_ element: AXUIElement, _ attribute: String, trace: SelectionTrace? = nil) -> CFTypeRef? {
        readResult(element, attribute, trace: trace).valueOrNil
    }

    private static let minPerCallTimeout: TimeInterval = 0.02

    private static func isLive(deadline: ContinuousClock.Instant?) -> Bool {
        guard let remaining = remainingBudget(deadline: deadline) else { return true }
        return remaining > 0
    }

    private static func remainingBudget(deadline: ContinuousClock.Instant?) -> TimeInterval? {
        guard let deadline else { return nil }
        return AXDeadlineRunner.remainingSeconds(until: deadline)
    }

    private static func boundedRead(
        _ element: AXUIElement,
        _ attribute: String,
        deadline: ContinuousClock.Instant?,
        trace: SelectionTrace?
    ) -> CFTypeRef? {
        guard let remaining = remainingBudget(deadline: deadline) else {
            return read(element, attribute, trace: trace)
        }
        guard remaining > 0 else { return nil }
        AXUIElementSetMessagingTimeout(element, Float(max(minPerCallTimeout, remaining)))
        return read(element, attribute, trace: trace)
    }

    private static func boundedSettable(
        _ element: AXUIElement,
        _ attribute: String,
        deadline: ContinuousClock.Instant?
    ) -> Bool? {
        if let remaining = remainingBudget(deadline: deadline) {
            guard remaining > 0 else { return nil }
            AXUIElementSetMessagingTimeout(element, Float(max(minPerCallTimeout, remaining)))
        }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return nil }
        return settable.boolValue
    }

    private static func prepareParameterized(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant?
    ) -> Bool {
        guard let remaining = remainingBudget(deadline: deadline) else { return true }
        guard remaining > 0 else { return false }
        AXUIElementSetMessagingTimeout(element, Float(max(minPerCallTimeout, remaining)))
        return true
    }

    private static func axElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func bounds(
        for element: AXUIElement?,
        range: CFTypeRef?,
        deadline: ContinuousClock.Instant? = nil
    ) -> CGRect? {
        guard let element, let range else { return nil }
        guard prepareParameterized(element, deadline: deadline) else { return nil }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &boundsRef
        ) == .success,
            let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }
}
