// OpenSelection.swift
// OpenSelection
//
// Zero-config convenience entry point for macOS selection capture.
public import AppKit
public import OpenSelectionCore

public enum OpenSelection: Sendable {
    /// Quick one-liner using default `.builtIn` rules.
    @MainActor
    public static func selection(
        in app: NSRunningApplication? = nil,
        policy: CapturePolicy? = nil
    ) async -> Selection? {
        await SelectionCenter().current(in: app, policy: policy)
    }

    @MainActor
    public static func capture(
        in app: NSRunningApplication? = nil,
        formats: ContentFormats = .text,
        policy: CapturePolicy? = nil,
        passive: Bool = false
    ) async -> CaptureOutcome {
        await SelectionCenter().capture(in: app, formats: formats, policy: policy, passive: passive)
    }

    @MainActor
    public static func events(_ configuration: EventConfiguration = .default) -> AsyncStream<SelectionEvent> {
        SelectionCenter().events(configuration)
    }

    @MainActor
    public static func replace(
        with replacement: Replacement,
        in app: NSRunningApplication? = nil,
        options: ReplaceOptions = .default
    ) async throws {
        try await SelectionCenter().replace(with: replacement, in: app, options: options)
    }

    @MainActor
    public static func copy(
        in app: NSRunningApplication? = nil,
        options: CopyOptions = .default
    ) async throws {
        try await SelectionCenter().copy(in: app, options: options)
    }

    public static var permissions: Permissions {
        Permissions.current
    }
}
