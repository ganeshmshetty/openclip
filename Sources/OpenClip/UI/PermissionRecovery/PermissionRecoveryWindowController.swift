// PermissionRecoveryWindowController.swift
// OpenClip
//
// Manages the NSWindow controller lifecycle for presenting the compact permission recovery window.
import AppKit
import SwiftUI

@MainActor
public final class PermissionRecoveryWindowController: SecondaryWindowController<PermissionRecoveryView> {
    private var onCompleteHandler: (@MainActor () -> Void)?

    public init(
        isUpdate: Bool,
        onComplete: @escaping @MainActor () -> Void,
        onDismiss: @escaping @MainActor () -> Void = {}
    ) {
        self.onCompleteHandler = onComplete
        super.init(
            contentSize: NSSize(width: 470, height: 350),
            title: isUpdate ? String(localized: "OpenClip Updated") : String(localized: "OpenClip Permissions"),
            onClose: onDismiss
        )
        setContent(PermissionRecoveryView(
            isUpdate: isUpdate,
            onComplete: { [weak self] in self?.handleComplete() },
            onDismiss: { [weak self] in self?.handleDismiss() }
        ))
    }

    public func handleComplete() {
        let handler = onCompleteHandler
        onCompleteHandler = nil
        resolve(with: handler)
    }

    public func handleDismiss() {
        onCompleteHandler = nil
        resolve()
    }

    // MARK: - NSWindowDelegate

    public override func windowWillClose(_ notification: Notification) {
        onCompleteHandler = nil
        super.windowWillClose(notification)
    }
}
