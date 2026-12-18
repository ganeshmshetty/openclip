// PasteAvailabilityProbe.swift
// OpenClip
//
// Determines whether an application supports paste by inspecting Edit -> Paste through Accessibility,
// applying OpenClip's denyPaste policy overrides first.
import AppKit
import ApplicationServices
import Core

public protocol PasteAvailabilityProbing: Sendable {
    /// Determines whether the given application supports paste under the active app policy.
    func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool?
}

public struct PasteAvailabilityProbe: PasteAvailabilityProbing {
    public static let shared = PasteAvailabilityProbe()

    private static let runner = BoundedAXRunner(label: "com.openclip.ax-paste-probe", maxConcurrent: 4)
    private static let maxTraversalDepth = 8
    private static let pasteTitles: Set<String> = [
        "paste", "paste and match style",
        "粘贴", "贴上",
        "貼上", "粘貼",
        "ペースト", "貼り付け",
        "붙여넣기",
        "coller", "coller et assortir le style",
        "pegar", "pegar y combinar estilo",
        "incolla",
        "einfügen", "einfügen und stil anpassen",
        "вставить",
        "plakken", "plakken en stijl aanpassen",
        "indsæt",
        "klistra", "klistra in",
        "liitä",
        "επικόλληση",
        "yapıştır",
        "tempel",
        "dán",
        "วาง",
        "вставити",
        "wklej",
        "beillesztés",
        "vložit",
        "vložiť",
        "umetni",
        "уметни",
        "поставяне",
        "ielīmēt",
        "įklijuoti",
        "lipește",
        "colar", "colar e combinar estilo",
        "lim inn",
        "הדבק",
        "لصق",
        "چسباندن"
    ]

    private let timeout: TimeInterval
    private let maxConcurrent: Int
    private let lookup: @Sendable (pid_t, ContinuousClock.Instant) -> Bool?

    public init(timeout: TimeInterval = 0.4, maxConcurrent: Int = 4) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.lookup = { pid, deadline in
            Self.editPasteEnabled(pid: pid, deadline: deadline)
        }
    }

    init(
        timeout: TimeInterval = 0.4,
        maxConcurrent: Int = 4,
        lookup: @escaping @Sendable (pid_t, ContinuousClock.Instant) -> Bool?
    ) {
        self.timeout = timeout
        self.maxConcurrent = maxConcurrent
        self.lookup = lookup
    }

    /// Determines whether the target application can paste, consulting policy overrides first.
    @MainActor
    public func canPaste(in app: NSRunningApplication?, policy: AppPolicyContext) async -> Bool? {
        if !PasteAvailability.needsProbe(policy: policy) {
            return PasteAvailability.effective(policy: policy, probe: nil)
        }
        guard PermissionManager.shared.isAccessibilityGranted || AXIsProcessTrusted(),
              let app, !app.isTerminated, app.processIdentifier > 0 else { return nil }
        let probed = await probePaste(pid: app.processIdentifier)
        return PasteAvailability.effective(policy: policy, probe: probed)
    }

    /// Probes live AX Edit -> Paste availability without consulting `AppPolicyContext`.
    @MainActor
    public static func liveCanPaste(in app: NSRunningApplication?) async -> Bool? {
        guard PermissionManager.shared.isAccessibilityGranted || AXIsProcessTrusted(),
              let app, !app.isTerminated, app.processIdentifier > 0 else { return nil }
        return await shared.probePaste(pid: app.processIdentifier)
    }

    nonisolated func probePaste(pid: pid_t) async -> Bool? {
        guard pid > 0, !Task.isCancelled else { return nil }
        let lookup = self.lookup
        return await Self.runner.run(
            timeout: timeout,
            maxConcurrent: maxConcurrent,
            fallback: nil,
            work: { deadline in
                lookup(pid, deadline)
            }
        )
    }

    private nonisolated static func editPasteEnabled(
        pid: pid_t,
        deadline: ContinuousClock.Instant
    ) -> Bool? {
        let appElement = AXUIElementCreateApplication(pid)
        guard let menuBar = BoundedAXRunner.elementAttribute(kAXMenuBarAttribute, of: appElement, deadline: deadline),
              let topMenus = BoundedAXRunner.attribute(kAXChildrenAttribute, of: menuBar, deadline: deadline) as? [AXUIElement] else {
            return nil
        }

        // Edit menu is standardly at index 3 (4th item); check it first.
        let editMenuIndex = 3
        let orderedIndices = topMenus.indices.filter { $0 == editMenuIndex } + topMenus.indices.filter { $0 != editMenuIndex }
        for index in orderedIndices {
            guard ContinuousClock.now < deadline else { return nil }
            if let pasteItem = findPasteItem(in: topMenus[index], depth: 0, deadline: deadline) {
                return enabledState(of: pasteItem, deadline: deadline)
            }
        }
        return nil
    }

    private nonisolated static func findPasteItem(
        in element: AXUIElement,
        depth: Int,
        deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        guard ContinuousClock.now < deadline, depth <= maxTraversalDepth else { return nil }

        let title = BoundedAXRunner.attribute(kAXTitleAttribute, of: element, deadline: deadline) as? String
        let identifier = BoundedAXRunner.attribute(kAXIdentifierAttribute, of: element, deadline: deadline) as? String
        let cmdChar = BoundedAXRunner.attribute(kAXMenuItemCmdCharAttribute, of: element, deadline: deadline) as? String
        let cmdModifiers = (BoundedAXRunner.attribute(kAXMenuItemCmdModifiersAttribute, of: element, deadline: deadline) as? NSNumber)?.uintValue

        if isPasteMenuItem(title: title, identifier: identifier, cmdChar: cmdChar, cmdModifiers: cmdModifiers) {
            return element
        }

        guard let children = BoundedAXRunner.attribute(kAXChildrenAttribute, of: element, deadline: deadline) as? [AXUIElement] else {
            return nil
        }
        for child in children {
            guard ContinuousClock.now < deadline else { return nil }
            if let hit = findPasteItem(in: child, depth: depth + 1, deadline: deadline) {
                return hit
            }
        }
        return nil
    }

    nonisolated static func isPasteMenuItem(
        title: String?,
        identifier: String?,
        cmdChar: String?,
        cmdModifiers: UInt?
    ) -> Bool {
        if identifier == "paste:" { return true }
        if let cmdChar, cmdChar.caseInsensitiveCompare("V") == .orderedSame,
           let cmdModifiers {
            return cmdModifiers == 0
        }
        guard let title else { return false }
        return pasteTitles.contains(title.localizedLowercase)
    }

    private nonisolated static func enabledState(of element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool? {
        guard let value = BoundedAXRunner.attribute(kAXEnabledAttribute, of: element, deadline: deadline) else {
            return nil
        }
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let numberValue = value as? NSNumber {
            return numberValue.boolValue
        }
        return nil
    }
}
