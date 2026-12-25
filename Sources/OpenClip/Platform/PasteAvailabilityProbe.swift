// PasteAvailabilityProbe.swift
// OpenClip
//
// Applies OpenClip's denyPaste policy overrides on top of OpenSelection's live Edit -> Paste probe.
import AppKit
import Core
import OpenSelection

public protocol PasteAvailabilityProbing: Sendable {
    /// Determines whether the given application supports paste under the active app policy.
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool?
}

public struct PasteAvailabilityProbe: PasteAvailabilityProbing {
    public static let shared = PasteAvailabilityProbe()

    private let probe: @MainActor @Sendable (NSRunningApplication) async -> Bool?

    public init(selectionCenter: SelectionCenter? = nil) {
        self.probe = { app in
            let center = selectionCenter ?? AppSelectionCenter.shared
            return await center.canPaste(in: app, respectingPolicy: false)
        }
    }

    /// Determines whether the target application can paste, consulting policy overrides first.
    @MainActor
    public func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? {
        if !PasteAvailability.needsProbe(policy: policy) {
            return PasteAvailability.effective(policy: policy, probe: nil)
        }
        guard PermissionManager.shared.isAccessibilityGranted || AXIsProcessTrusted(),
              let app, !app.isTerminated, app.processIdentifier > 0 else { return nil }
        let probed = await probe(app)
        return PasteAvailability.effective(policy: policy, probe: probed)
    }
}
