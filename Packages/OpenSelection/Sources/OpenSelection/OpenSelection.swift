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
}
