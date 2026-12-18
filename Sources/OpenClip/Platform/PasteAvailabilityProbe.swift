// PasteAvailabilityProbe.swift
// OpenClip
//
// Determines whether an application supports paste via OpenSelection's SelectionCenter.target(for:),
// applying OpenClip's denyPaste policy overrides first.
import AppKit
import Core
import OpenSelection

public protocol PasteAvailabilityProbing: Sendable {
    /// Determines whether the given application supports paste under the active app policy.
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool?
}

public struct PasteAvailabilityProbe: PasteAvailabilityProbing {
    private let targetProvider: @MainActor @Sendable (NSRunningApplication) async -> Target

    /// Creates a probe delegating live target probing to `selectionCenter`.
    public init(selectionCenter: SelectionCenter? = nil) {
        self.targetProvider = { app in
            let center = selectionCenter ?? AppSelectionCenter.shared
            return await center.target(for: app)
        }
    }

    /// Determines whether the target application can paste, consulting policy overrides first.
    @MainActor
    public func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? {
        if !PasteAvailability.needsProbe(policy: policy) {
            return PasteAvailability.effective(policy: policy, probe: nil)
        }
        guard PermissionManager.shared.isAccessibilityGranted,
              let app, app.isTerminated == false else { return nil }
        let target = await targetProvider(app)
        return PasteAvailability.effective(policy: policy, probe: target.canPaste)
    }
}
