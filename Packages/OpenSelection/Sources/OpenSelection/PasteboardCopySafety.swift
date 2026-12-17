// PasteboardCopySafety.swift
// OpenSelection
//
// Guards automatic copy capture when the current clipboard declares compound or promised types
// a source can fulfill lazily (RTFD packages, PDFs, promised files). Raster images and Finder
// file lists are allowed because they are normally materialized; explicit user triggers bypass
// the slow-type gate while still honoring denied pasteboard access.
import AppKit
import Foundation

public enum PasteboardCopySafety: Sendable {
    public enum CaptureMode: Sendable, Equatable {
        case automatic
        case explicit
    }

    public enum CaptureDecision: Sendable, Equatable {
        case allowed
        case deniedByAccessPolicy
        case blockedBySlowTypes([NSPasteboard.PasteboardType])
        case allowedWithSlowTypes([NSPasteboard.PasteboardType])

        public var allowsCapture: Bool {
            switch self {
            case .allowed, .allowedWithSlowTypes:
                return true
            case .deniedByAccessPolicy, .blockedBySlowTypes:
                return false
            }
        }
    }

    public static let slowTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("public.rtfd"),
        NSPasteboard.PasteboardType("com.adobe.pdf"),
        NSPasteboard.PasteboardType("public.pdf"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content")
    ]

    public static func matchedSlowTypes(_ types: [NSPasteboard.PasteboardType]) -> [NSPasteboard.PasteboardType] {
        types.filter { slowTypes.contains($0) }
    }

    public static func matchedSlowTypes(in pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        let types = pasteboard.pasteboardItems?.flatMap(\.types) ?? []
        return matchedSlowTypes(types)
    }

    public static func containsSlowType(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        !matchedSlowTypes(types).isEmpty
    }

    /// Reads only the declared types. `pasteboardItems` itself is cheap; no item data is fetched.
    public static func canSnapshot(_ pasteboard: NSPasteboard) -> Bool {
        matchedSlowTypes(in: pasteboard).isEmpty
    }

    /// Evaluates pasteboard access consent before inspecting `pasteboardItems` for slow types.
    @MainActor
    public static func evaluateCaptureSafety(
        mode: CaptureMode,
        access: PasteboardAccessPolicy = PasteboardAccessPolicy(),
        pasteboard: NSPasteboard = .general
    ) -> CaptureDecision {
        if access.deniesReads {
            return .deniedByAccessPolicy
        }
        let matched = matchedSlowTypes(in: pasteboard)
        guard !matched.isEmpty else {
            return .allowed
        }
        switch mode {
        case .automatic:
            return .blockedBySlowTypes(matched)
        case .explicit:
            return .allowedWithSlowTypes(matched)
        }
    }
}
