// OnboardingWindowController.swift
// OpenClip
//
// Manages the NSWindow controller lifecycle for presenting the first-launch onboarding window.
// Uses native macOS window styling (.titled, .fullSizeContentView, traffic lights).
import AppKit
import SwiftUI

@MainActor
public final class OnboardingWindowController: SecondaryWindowController<OnboardingView> {
    public init(onComplete: @escaping @MainActor () -> Void) {
        super.init(
            contentSize: NSSize(width: 470, height: 435),
            title: String(localized: "Welcome to OpenClip"),
            onClose: onComplete
        )
        setContent(OnboardingView(onComplete: { [weak self] in
            self?.resolve()
        }))
    }
}
