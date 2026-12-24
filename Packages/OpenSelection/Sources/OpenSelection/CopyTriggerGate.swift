// CopyTriggerGate.swift
// OpenSelection
//
// Guards synthetic copy / menu-press retrieval when a foreign screenshot picker or
// floating system UI panel owns the key window.
internal import AppKit
internal import CoreGraphics

internal struct OnScreenWindowInfo: Equatable, Sendable {
    let ownerPID: pid_t
    let ownerBundleID: String?
    let layer: Int
    let frame: CGRect
    let alpha: Double

    init(ownerPID: pid_t, ownerBundleID: String? = nil, layer: Int, frame: CGRect, alpha: Double = 1.0) {
        self.ownerPID = ownerPID
        self.ownerBundleID = ownerBundleID
        self.layer = layer
        self.frame = frame
        self.alpha = alpha
    }
}

internal enum CopyTriggerGate {
    enum Intent: Sendable { case automaticCapture, explicitUserCopy }

    static let systemChromeBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.wallpaper"
    ]

    static let systemUIBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.WindowManager",
        "com.apple.Spotlight"
    ]

    static let systemCaptureBundleIDs: Set<String> = [
        "com.apple.screencapture",
        "com.apple.screencaptureui"
    ]

    private static let thirdPartyScreenCaptureBundleIDs: Set<String> = [
        "com.cleanshot.app",
        "pl.maketheweb.cleanshotx",
        "cc.ffitch.shottr",
        "com.macshot.app",
        "com.Snipaste",
        "com.TechSmith.Snagit",
        "net.telestream.screenflow",
        "com.wulkano.kap",
        "com.x-art.Xnip",
        "com.monosnap.monosnap",
        "org.flameshot.flameshot",
        "com.skillbrains.lightshot"
    ]

    static let screenCaptureBundleIDs: Set<String> =
        thirdPartyScreenCaptureBundleIDs.union(systemCaptureBundleIDs)

    static func canOwnKeyWindow(_ window: OnScreenWindowInfo) -> Bool {
        guard let bundleID = window.ownerBundleID else { return false }
        if systemChromeBundleIDs.contains(bundleID) { return false }
        if window.layer >= 1000 { return false }
        return true
    }

    private static func hasLiveSystemCaptureCompanion(
        of window: OnScreenWindowInfo,
        in windows: [OnScreenWindowInfo]
    ) -> Bool {
        windows.contains { candidate in
            guard candidate.layer >= 1000, candidate.layer < 10_000,
                  candidate.alpha > 0,
                  candidate.frame.width > 1, candidate.frame.height > 1 else { return false }
            if candidate.ownerPID == window.ownerPID { return true }
            return candidate.ownerBundleID.map(systemCaptureBundleIDs.contains) == true
        }
    }

    static func isForeignOverlay(
        windows: [OnScreenWindowInfo],
        at point: CGPoint,
        frontmostPID: pid_t?,
        selfPID: pid_t,
        displayBounds: CGRect? = nil,
        intent: Intent = .automaticCapture
    ) -> Bool {
        guard let frontmostPID, let displayBounds else { return false }
        guard let top = windows.first(where: {
            $0.layer >= 0 && $0.alpha > 0 && $0.frame.contains(point) && Self.canOwnKeyWindow($0)
        }) else { return false }
        if top.ownerPID == selfPID { return false }

        let coversDisplay = top.frame.width >= displayBounds.width - 1
            && top.frame.height >= displayBounds.height - 1

        if let bundleID = top.ownerBundleID, systemCaptureBundleIDs.contains(bundleID),
           !hasLiveSystemCaptureCompanion(of: top, in: windows) {
            return false
        }

        if top.ownerPID == frontmostPID {
            if let bundleID = top.ownerBundleID, screenCaptureBundleIDs.contains(bundleID) {
                return top.layer > 0 && coversDisplay
            }
            return false
        }

        if let bundleID = top.ownerBundleID, systemUIBundleIDs.contains(bundleID) && top.layer > 0 {
            if intent == .explicitUserCopy { return false }
            return !coversDisplay
        }

        guard let bundleID = top.ownerBundleID, screenCaptureBundleIDs.contains(bundleID) else {
            return false
        }
        return top.layer > 0 && coversDisplay
    }

    static func isForeignOverlayPresent(
        at point: CGPoint,
        intent: Intent = .automaticCapture,
        diagnostics: (any DiagnosticSink)? = nil
    ) -> Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        let display = NSScreen.screens.first(where: { $0.frame.contains(point) })?.frame
        let windows = systemWindows()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let suppressed = isForeignOverlay(
            windows: windows,
            at: point,
            frontmostPID: frontmostPID,
            selfPID: ProcessInfo.processInfo.processIdentifier,
            displayBounds: display,
            intent: intent
        )
        let top = windows.first { $0.layer >= 0 && $0.alpha > 0 && $0.frame.contains(point) && canOwnKeyWindow($0) }
        logOverlayDecision(
            suppressed: suppressed,
            top: top,
            windows: windows,
            frontmostPID: frontmostPID,
            selfPID: ProcessInfo.processInfo.processIdentifier,
            diagnostics: diagnostics
        )
        return suppressed
    }

    static func logOverlayDecision(
        suppressed: Bool,
        top: OnScreenWindowInfo?,
        windows: [OnScreenWindowInfo],
        frontmostPID: pid_t?,
        selfPID: pid_t,
        diagnostics: (any DiagnosticSink)?
    ) {
        if suppressed {
            SelectionTrace.emit(
                to: diagnostics,
                .info,
                .gate,
                "copy gate suppressed by foreign overlay",
                fields: [
                    "frontmostPID": .int(Int64(frontmostPID ?? -1)),
                    "selfPID": .int(Int64(selfPID)),
                    "topPID": .int(Int64(top?.ownerPID ?? -1)),
                    "topLayer": .int(Int64(top?.layer ?? -1)),
                    "ownerBundleID": top?.ownerBundleID.map(FieldValue.privateToken) ?? .sentinel(.unknown)
                ]
            )
        } else if let top, let bundleID = top.ownerBundleID, systemCaptureBundleIDs.contains(bundleID),
                  !hasLiveSystemCaptureCompanion(of: top, in: windows) {
            SelectionTrace.emit(
                to: diagnostics,
                .debug,
                .gate,
                "copy gate ignored stale system capture backdrop",
                fields: [
                    "topPID": .int(Int64(top.ownerPID)),
                    "topLayer": .int(Int64(top.layer)),
                    "ownerBundleID": .privateToken(bundleID)
                ]
            )
        }
    }

    static func systemWindows() -> [OnScreenWindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
        return raw.compactMap { info in
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  let ownerNumber = info[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNumber = info[kCGWindowLayer as String] as? NSNumber else { return nil }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let cocoaFrame = CGRect(
                x: cgBounds.minX,
                y: primaryHeight - cgBounds.maxY,
                width: cgBounds.width,
                height: cgBounds.height
            )
            let ownerPID = ownerNumber.int32Value
            let ownerBundleID = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier
            return OnScreenWindowInfo(
                ownerPID: ownerPID,
                ownerBundleID: ownerBundleID,
                layer: layerNumber.intValue,
                frame: cocoaFrame,
                alpha: alpha
            )
        }
    }
}
