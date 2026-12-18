import Core
import Foundation

internal enum WebsitePolicyGate {
    static func mayCheckDisabledWebsite(bundleID: String?, policy: AppPolicyContext) -> Bool {
        BrowserDetector.isBrowser(bundleIdentifier: bundleID)
            && policy.websiteRules.contains { $0.mode == .disabled }
    }

    static func isDisabled(url: URL?, policy: AppPolicyContext) -> Bool {
        guard let url else { return false }
        return policy.websiteMode(for: url) == .disabled
    }

    static func blocksPassiveCapture(url: URL?, policy: AppPolicyContext) -> Bool {
        guard let url else { return false }
        let mode = policy.websiteMode(for: url)
        return mode == .disabled || mode == .hotkeyOnly
    }
}
