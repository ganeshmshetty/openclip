// AXWebAreaStrategy.swift
// OpenSelection
//
// Reads selected text and bounds for WebKit web areas from an
// AXElementInspector.Target snapshot or directly from an AXUIElement.
internal import ApplicationServices
internal import CoreGraphics
internal import Foundation
internal import OpenSelectionCore

internal enum AXWebAreaStrategy {
    static let selectedTextMarkerRangeAttribute = "AXSelectedTextMarkerRange"
    private static let stringForTextMarkerRangeAttribute = "AXStringForTextMarkerRange"
    private static let boundsForTextMarkerRangeAttribute = "AXBoundsForTextMarkerRange"

    /// Messaging timeout for the fresh reads below, matching the default AX watchdog.
    private static let freshReadTimeout: TimeInterval = 0.5

    /// kAXSelectedTextMarkerRange -> AXStringForTextMarkerRange; bounds via AXBoundsForTextMarkerRange.
    static func read(from target: AXElementInspector.Target) -> CapturedSelection? {
        if let markerText = target.selectedMarkerText, TextSanitizer.isSubstantial(markerText) {
            let bounds: CGRect?
            if let element = target.selectedTextMarkerRangeOwner ?? target.webArea ?? target.focusedElement,
               let markerRange = target.selectedTextMarkerRange,
               CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID() {
                bounds = Self.bounds(for: element, markerRange: markerRange as! AXTextMarkerRange)
            } else {
                bounds = target.bounds
            }
            return CapturedSelection(
                text: markerText,
                bounds: bounds,
                strategy: .axWebArea,
                isEditable: false
            )
        }

        if let element = target.selectedTextMarkerRangeOwner ?? target.webArea ?? target.focusedElement,
           let markerRange = target.selectedTextMarkerRange,
           CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID() {
            let range = markerRange as! AXTextMarkerRange
            if let text = string(for: element, markerRange: range), TextSanitizer.isSubstantial(text) {
                return CapturedSelection(
                    text: text,
                    bounds: bounds(for: element, markerRange: range),
                    strategy: .axWebArea,
                    isEditable: false
                )
            }
        }

        guard let text = target.selectedText, TextSanitizer.isSubstantial(text) else { return nil }
        return CapturedSelection(
            text: text,
            bounds: target.bounds,
            strategy: .axWebArea,
            isEditable: false
        )
    }

    static func pollFresh(from element: AXUIElement) -> CapturedSelection? {
        AXUIElementSetMessagingTimeout(element, Float(freshReadTimeout))
        var markerValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, selectedTextMarkerRangeAttribute as CFString, &markerValue) == .success,
           let markerRange = markerValue,
           CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID() {
            let range = markerRange as! AXTextMarkerRange
            if let text = string(for: element, markerRange: range), TextSanitizer.isSubstantial(text) {
                return CapturedSelection(
                    text: text,
                    bounds: bounds(for: element, markerRange: range),
                    strategy: .axWebArea,
                    isEditable: false
                )
            }
        }

        var textValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &textValue) == .success,
           let text = textValue as? String, TextSanitizer.isSubstantial(text) {
            return CapturedSelection(
                text: text,
                bounds: nil,
                strategy: .axWebArea,
                isEditable: false
            )
        }

        return nil
    }

    private static func string(for element: AXUIElement, markerRange: AXTextMarkerRange) -> String? {
        AXUIElementSetMessagingTimeout(element, Float(freshReadTimeout))
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, stringForTextMarkerRangeAttribute as CFString, markerRange, &value
        ) == .success else { return nil }
        return value as? String
    }

    private static func bounds(for element: AXUIElement, markerRange: AXTextMarkerRange) -> CGRect? {
        AXUIElementSetMessagingTimeout(element, Float(freshReadTimeout))
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, boundsForTextMarkerRangeAttribute as CFString, markerRange, &value
        ) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }
}
