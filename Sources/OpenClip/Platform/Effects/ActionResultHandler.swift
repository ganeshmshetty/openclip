// ActionResultHandler.swift
// OpenClip
//
// Serves as the Effect Door, executing macOS platform side-effects such as pasteboard mutations, URL
// opening, key event simulations, and user notifications (via UNUserNotificationCenter).
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import UserNotifications
import CoreServices
import Core
import OpenSelectionCore
import OpenSelection
import SDWebImageSVGCoder

public protocol ActionResultHandler: Sendable {
    @MainActor
    func handle(_ result: ActionResult, in view: NSView?) async throws
    @MainActor
    func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async

    @MainActor
    func handle(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?) async throws
    @MainActor
    func handleWithoutDismissal(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?) async

    @MainActor
    func handle(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?,
                isSelectionCurrent: @escaping @MainActor (SelectionContext) -> Bool) async throws
}

extension ActionResultHandler {
    @MainActor
    public func handle(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?,
                       isSelectionCurrent: @escaping @MainActor (SelectionContext) -> Bool) async throws {
        try await handle(result, in: view, targetApp: targetApp)
    }
    @MainActor
    public func handle(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?) async throws {
        try await handle(result, in: view)
    }

    @MainActor
    public func handleWithoutDismissal(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?) async {
        await handleWithoutDismissal(result, in: view)
    }
}

struct CopyImageEncoding: Sendable {
    let tiff: Data?
    let png: Data?
}

private enum CopyImageEncodingResult: Sendable {
    case encoded(CopyImageEncoding)
    case fallback(Data)
    case none
}

struct SmartPasteAXSnapshot: Sendable {
    let value: String
    let selection: NSRange
}

struct SmartCutAXPlan: @unchecked Sendable {
    let targetPID: pid_t
    let element: AXUIElement
    let targetRange: NSRange
    let deadline: ContinuousClock.Instant
}

struct SmartEditAXProbe: Sendable {
    let readPasteState: @Sendable (_ pid: pid_t, _ deadline: ContinuousClock.Instant) -> SmartPasteAXSnapshot?
    let readCutPlan: @Sendable (_ pid: pid_t, _ deadline: ContinuousClock.Instant) -> SmartCutAXPlan?
    let applyCutPlan: @Sendable (_ plan: SmartCutAXPlan) -> Bool

    static let live = SmartEditAXProbe(
        readPasteState: { pid, deadline in
            guard let state = DefaultActionResultHandler.focusedTextState(for: pid, deadline: deadline) else {
                return nil
            }
            return SmartPasteAXSnapshot(value: state.value, selection: state.selection)
        },
        readCutPlan: { pid, deadline in
            DefaultActionResultHandler.smartCutWidenPlan(targetPID: pid, deadline: deadline)
        },
        applyCutPlan: { plan in
            DefaultActionResultHandler.applySmartCutWidenPlan(plan)
        }
    )
}

@MainActor
public final class DefaultActionResultHandler: ActionResultHandler, Sendable {
    /// Injectable so tests can stub the dictionary lookup.
    public typealias DictionaryLookup = @Sendable (String) -> String?

    public typealias AppActivator = @MainActor @Sendable (NSRunningApplication) -> Void
    public typealias TargetActiveChecker = @MainActor @Sendable (NSRunningApplication) async -> Bool

    public typealias ReplaceExecutor = @MainActor @Sendable (
        _ replacement: Replacement,
        _ targetApp: NSRunningApplication?,
        _ options: ReplaceOptions
    ) async throws -> Void

    public static let defaultTargetActiveChecker: TargetActiveChecker = { targetApp in
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        while ContinuousClock.now < deadline, !Task.isCancelled, !targetApp.isTerminated {
            if await SelectionCenter.isApplicationActive(targetApp) {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await SelectionCenter.isApplicationActive(targetApp)
    }

    internal struct ScreenOverlayWindow: Sendable {
        let ownerPID: pid_t
        let ownerBundleID: String?
        let layer: Int
        let frame: CGRect
        let alpha: Double

        init(ownerPID: pid_t, ownerBundleID: String?, layer: Int, frame: CGRect, alpha: Double = 1.0) {
            self.ownerPID = ownerPID
            self.ownerBundleID = ownerBundleID
            self.layer = layer
            self.frame = frame
            self.alpha = alpha
        }
    }

    private static let systemCaptureBundleIDs: Set<String> = [
        "com.apple.screencapture",
        "com.apple.screencaptureui"
    ]

    private static let screenshotOverlayBundleIDs: Set<String> = systemCaptureBundleIDs.union([
        "com.cleanshot.app",
        "pl.maketheweb.cleanshotx",
        "cc.ffitch.shottr",
        "com.macshot.app",
        "com.Snipaste",
        "com.ch3.snipaste",
        "com.TechSmith.Snagit",
        "net.telestream.screenflow",
        "com.wulkano.kap",
        "com.x-art.Xnip",
        "com.monosnap.monosnap",
        "org.flameshot.flameshot",
        "com.skillbrains.lightshot"
    ])

    public static func isScreenshotOverlayPresent(at cocoaPoint: CGPoint) -> Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        guard let display = NSScreen.screens.first(where: { $0.frame.contains(cocoaPoint) })?.frame,
              let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0
        let windows: [ScreenOverlayWindow] = raw.compactMap { info in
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
            return ScreenOverlayWindow(
                ownerPID: ownerPID,
                ownerBundleID: NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier,
                layer: layerNumber.intValue,
                frame: cocoaFrame,
                alpha: alpha
            )
        }
        return isScreenshotOverlayPresent(windows: windows, at: cocoaPoint, displayBounds: display)
    }

    internal static func isScreenshotOverlayPresent(
        windows: [ScreenOverlayWindow],
        at cocoaPoint: CGPoint,
        displayBounds: CGRect?
    ) -> Bool {
        guard let displayBounds else { return false }
        guard let top = windows.first(where: { window in
            guard window.layer >= 0, window.layer < 1000, window.alpha > 0, window.frame.contains(cocoaPoint),
                  let bundleID = window.ownerBundleID else { return false }
            return bundleID != "com.apple.dock" && bundleID != "com.apple.wallpaper"
        }) else {
            return false
        }
        guard let bundleID = top.ownerBundleID, screenshotOverlayBundleIDs.contains(bundleID) else {
            return false
        }
        if systemCaptureBundleIDs.contains(bundleID) {
            let hasLiveCompanion = windows.contains { candidate in
                guard candidate.layer >= 1000, candidate.layer < 10_000,
                      candidate.alpha > 0,
                      candidate.frame.width > 1, candidate.frame.height > 1 else { return false }
                if candidate.ownerPID == top.ownerPID { return true }
                return candidate.ownerBundleID.map(systemCaptureBundleIDs.contains) == true
            }
            guard hasLiveCompanion else { return false }
        }
        let coversDisplay = top.frame.width >= displayBounds.width - 1
            && top.frame.height >= displayBounds.height - 1
        return top.layer > 0 && coversDisplay
    }

    private enum CopyFailure: Error {
        case targetChanged
        case commandUnavailable
        case timedOut
        case copyBlocked
    }

    private let settingsStore: SettingsStore
    private let selectionCenter: SelectionCenter
    private let keyboardPoster: KeyboardEventPosting
    private let pasteboard: NSPasteboard
    private let pasteboardRestoreDelay: TimeInterval
    private let dictionaryLookup: DictionaryLookup
    private let icsCleanupDelay: TimeInterval
    private let openURL: @MainActor @Sendable (URL) -> Void
    private let openURLInApp: @MainActor @Sendable (URL, String) async -> Void
    private let appActivator: AppActivator
    private let targetActiveChecker: TargetActiveChecker
    private let frontmostPID: @MainActor () -> pid_t?
    private let copyOverlayPresent: @MainActor () -> Bool
    private let replaceExecutor: ReplaceExecutor?
    var smartAXTimeout: TimeInterval = 0.15
    var smartEditProbe = SmartEditAXProbe.live

    public init(settingsStore: SettingsStore = DefaultSettingsStore.shared,
                selectionCenter: SelectionCenter? = nil,
                keyboardPoster: KeyboardEventPosting = KeyboardEventPoster.shared,
                pasteboard: NSPasteboard = .general,
                dictionaryLookup: @escaping DictionaryLookup = DictionaryLookupFactory.systemLookup,
                appActivator: @escaping AppActivator = { $0.activate() },
                targetActiveChecker: @escaping TargetActiveChecker = DefaultActionResultHandler.defaultTargetActiveChecker) {
        self.settingsStore = settingsStore
        self.selectionCenter = selectionCenter ?? (pasteboard == .general
            ? AppSelectionCenter.shared
            : SelectionCenter(configuration: SelectionCenter.Configuration(pasteboard: pasteboard)))
        self.keyboardPoster = keyboardPoster
        self.pasteboard = pasteboard
        self.dictionaryLookup = dictionaryLookup
        self.pasteboardRestoreDelay = Constants.pasteboardRestoreDelay
        self.icsCleanupDelay = Constants.icsCleanupDelay
        self.openURL = { NSWorkspace.shared.open($0) }
        self.openURLInApp = { url, bundleID in
            await BrowserTabOpener().open(url, inApp: bundleID)
        }
        self.appActivator = appActivator
        self.targetActiveChecker = targetActiveChecker
        self.frontmostPID = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        self.copyOverlayPresent = {
            Self.isScreenshotOverlayPresent(at: NSEvent.mouseLocation)
        }
        self.replaceExecutor = nil
    }

    public init(settingsStore: SettingsStore = DefaultSettingsStore.shared,
                selectionCenter: SelectionCenter? = nil,
                keyboardPoster: KeyboardEventPosting = KeyboardEventPoster.shared,
                pasteboard: NSPasteboard = .general,
                dictionaryLookup: @escaping DictionaryLookup = DictionaryLookupFactory.systemLookup,
                pasteboardRestoreDelay: TimeInterval = Constants.pasteboardRestoreDelay,
                icsCleanupDelay: TimeInterval = Constants.icsCleanupDelay,
                openURL: @escaping @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) },
                openURLInApp: @escaping @MainActor @Sendable (URL, String) async -> Void = { url, bundleID in
                    await BrowserTabOpener().open(url, inApp: bundleID)
                },
                appActivator: @escaping AppActivator = { $0.activate() },
                targetActiveChecker: @escaping TargetActiveChecker = DefaultActionResultHandler.defaultTargetActiveChecker,
                frontmostPID: @escaping @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                copyOverlayPresent: @escaping @MainActor () -> Bool = {
                    DefaultActionResultHandler.isScreenshotOverlayPresent(at: NSEvent.mouseLocation)
                },
                replaceExecutor: ReplaceExecutor? = nil) {
        self.settingsStore = settingsStore
        if let selectionCenter {
            self.selectionCenter = selectionCenter
        } else if pasteboard == .general && pasteboardRestoreDelay == Constants.pasteboardRestoreDelay {
            self.selectionCenter = AppSelectionCenter.shared
        } else {
            self.selectionCenter = SelectionCenter(
                configuration: SelectionCenter.Configuration(pasteboard: pasteboard)
            )
        }
        self.keyboardPoster = keyboardPoster
        self.pasteboard = pasteboard
        self.dictionaryLookup = dictionaryLookup
        self.pasteboardRestoreDelay = pasteboardRestoreDelay
        self.icsCleanupDelay = icsCleanupDelay
        self.openURL = openURL
        self.openURLInApp = openURLInApp
        self.appActivator = appActivator
        self.targetActiveChecker = targetActiveChecker
        self.frontmostPID = frontmostPID
        self.copyOverlayPresent = copyOverlayPresent
        self.replaceExecutor = replaceExecutor
    }


    public func handle(_ result: ActionResult, in view: NSView?) async throws {
        try await execute(result, in: view, targetApp: nil)
    }

    public func handleWithoutDismissal(_ result: ActionResult, in view: NSView?) async {
        do {
            try await execute(result, in: view, targetApp: nil)
        } catch {
            Log.resultHandler.error("effect failed: \(error.localizedDescription)")
        }
    }

    public func handle(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?) async throws {
        try await execute(result, in: view, targetApp: targetApp)
    }

    public func handle(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?,
                       isSelectionCurrent: @escaping @MainActor (SelectionContext) -> Bool) async throws {
        try await execute(result, in: view, targetApp: targetApp, isSelectionCurrent: isSelectionCurrent)
    }

    public func handleWithoutDismissal(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication?) async {
        do {
            try await execute(result, in: view, targetApp: targetApp)
        } catch {
            Log.resultHandler.error("effect failed: \(error.localizedDescription)")
        }
    }

    /// Capture can be superseded while waiting for the clipboard lease. Recheck before writing.
    @discardableResult
    func copyText(_ text: String, isCurrent: @MainActor () -> Bool = { true }) async throws -> Bool {
        try await selectionCenter.withPasteboard { pasteboard in
            try Task.checkCancellation()
            guard isCurrent() else { return false }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return true
        }
    }

    /// Shared by `handle` and `handleWithoutDismissal`. Never dismisses; the presenter decides.
    private func execute(_ result: ActionResult, in view: NSView?, targetApp: NSRunningApplication? = nil,
                         isSelectionCurrent: @escaping @MainActor (SelectionContext) -> Bool = { _ in true }) async throws {
        switch result {
        case .copySelection(let selection):
            do {
                try await copySelection(selection, targetApp: targetApp, isSelectionCurrent: isSelectionCurrent)
            } catch let failure as CopyFailure {
                let message: String
                switch failure {
                case .targetChanged: message = String(localized: "The source selection is no longer available.")
                case .commandUnavailable: message = String(localized: "The application's Copy command is unavailable.")
                case .timedOut: message = String(localized: "The application did not confirm Copy in time.")
                case .copyBlocked: message = String(localized: "Finish the screen capture before copying.")
                }
                throw NSError(domain: Constants.actionErrorDomain, code: Int(Constants.actionErrorCode),
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            case .copy(let text):
            try await copyText(text)

        case .copyContent(let payload):
            try await selectionCenter.withPasteboard { pasteboard in
                pasteboard.clearContents()
                writePayload(payload, to: pasteboard)
            }

        case .copyDefinition(let word):
            guard let definition = dictionaryLookup(word), !definition.isEmpty else {
                throw NSError(
                    domain: Constants.actionErrorDomain,
                    code: Int(Constants.actionErrorCode),
                    userInfo: [NSLocalizedDescriptionKey: "No dictionary definition found for “\(word)”."]
                )
            }
            try await selectionCenter.withPasteboard { pasteboard in
                pasteboard.clearContents()
                pasteboard.setString(definition, forType: .string)
            }

        case .cut(let text):
            try await selectionCenter.withPasteboard { _ in
                if let targetApp {
                    let needsActivate: Bool
                    if targetApp.activationPolicy == .regular {
                        needsActivate = true
                    } else {
                        needsActivate = !(await SelectionCenter.isApplicationActive(targetApp))
                    }
                    if needsActivate {
                        appActivator(targetApp)
                    }
                    let isActive = await targetActiveChecker(targetApp)
                    guard isActive else {
                        throw NSError(
                            domain: Constants.actionErrorDomain,
                            code: Int(Constants.actionErrorCode),
                            userInfo: [NSLocalizedDescriptionKey: "Target application unavailable for cut."]
                        )
                    }
                }
                if let targetApp {
                    let targetPID = targetApp.processIdentifier
                    let readPlan = smartEditProbe.readCutPlan
                    let timeout = smartAXTimeout
                    let plan: SmartCutAXPlan? = await Self.smartAXRunner.run(
                        timeout: timeout,
                        fallback: nil,
                        work: { deadline in readPlan(targetPID, deadline) }
                    )
                    try Task.checkCancellation()
                    if let plan {
                        let applyPlan = smartEditProbe.applyCutPlan
                        _ = await Self.applySmartCutPlan(plan, using: applyPlan)
                    }
                }
                try Task.checkCancellation()
                if let targetApp {
                    guard await targetActiveChecker(targetApp), !Task.isCancelled else {
                        throw NSError(
                            domain: Constants.actionErrorDomain,
                            code: Constants.actionErrorCode,
                            userInfo: [NSLocalizedDescriptionKey: "Target application unavailable for cut."]
                        )
                    }
                }
                writeSmartClipboard(text, marker: true)
                postKey(keyCode: Constants.deleteVirtualKey, flags: [])
            }

        case .paste(let text):
            try await replaceSelection(text: text, targetApp: targetApp)

        case .pasteContent(let payload):
            try await replaceSelection(
                text: payload.plainText ?? "",
                html: payload.html,
                rtf: payload.rtf,
                flavors: payload.flavors,
                targetApp: targetApp
            )

        case .openURL(let url):
            await openResolvedURL(url, requestedAppBundleIdentifier: nil)
            scheduleICSFileCleanupIfNeeded(for: url)

        case .openURLInApp(let url, let appBundleIdentifier):
            await openResolvedURL(url, requestedAppBundleIdentifier: appBundleIdentifier)
            scheduleICSFileCleanupIfNeeded(for: url)

        case .showServices(let text):
            let picker = NSSharingServicePicker(items: [text])
            if let view {
                picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            }

        case .showDefinition(let word):
            // Standard Look Up popover, anchored to the panel content view.
            if let view {
                view.showDefinition(
                    for: NSAttributedString(string: word),
                    at: NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                )
            }

        case .shareService(let identifier, let text):
            guard let service = NSSharingService(named: NSSharingService.Name(identifier)) else {
                Log.resultHandler.error("Sharing service not found: \(identifier, privacy: .public)")
                throw NSError(
                    domain: Constants.actionErrorDomain,
                    code: Int(Constants.actionErrorCode),
                    userInfo: [NSLocalizedDescriptionKey: "Sharing service '\(identifier)' is not available on this system."]
                )
            }
            service.perform(withItems: [text])

        case .notify(let title, let body):
            try await postNotification(title: title, body: body)

        case .copyFile(let url):
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw NSError(domain: Constants.actionErrorDomain,
                              code: Constants.actionErrorCode,
                              userInfo: [NSLocalizedDescriptionKey: "File does not exist: \(url.lastPathComponent)"])
            }
            var imageEncoding: CopyImageEncoding?
            if FileOutputPayload(url: url).isImage {
                let encodingResult = await Task.detached(priority: .userInitiated) { () -> CopyImageEncodingResult in
                    guard let data = try? Data(contentsOf: url), !data.isEmpty else { return .none }
                    if let encoded = DefaultActionResultHandler.encodeRasterImageForCopy(data) {
                        return .encoded(encoded)
                    }
                    return .fallback(data)
                }.value
                switch encodingResult {
                case .encoded(let encoded):
                    imageEncoding = encoded
                case .fallback(let data):
                    imageEncoding = Self.encodeFallbackImageForCopy(data)
                case .none:
                    imageEncoding = nil
                }
            }
            try await selectionCenter.withPasteboard { pasteboard in
                pasteboard.clearContents()
                var objects: [NSPasteboardWriting] = [url as NSURL]
                if let encoding = imageEncoding, encoding.tiff != nil || encoding.png != nil {
                    let item = NSPasteboardItem()
                    if let tiff = encoding.tiff { item.setData(tiff, forType: .tiff) }
                    if let png = encoding.png { item.setData(png, forType: .png) }
                    objects.append(item)
                }
                pasteboard.writeObjects(objects)
            }

        case .saveFile(let url):
            defer { InlineColorExport.removeStagedFile(url) }
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw NSError(domain: Constants.actionErrorDomain,
                              code: Constants.actionErrorCode,
                              userInfo: [NSLocalizedDescriptionKey: "File does not exist: \(url.lastPathComponent)"])
            }
            let destinationDirectory = resolveSaveLocation()
            let finalURL = try await Task.detached {
                try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
                let targetURL = Self.uniqueFileURL(for: url.lastPathComponent, in: destinationDirectory)
                if url.resolvingSymlinksInPath().path != targetURL.resolvingSymlinksInPath().path {
                    try FileManager.default.copyItem(at: url, to: targetURL)
                }
                return targetURL
            }.value
            Log.resultHandler.info("Saved file \(url.lastPathComponent, privacy: .public) to \(finalURL.path, privacy: .public)")

        case .simulatePaste:
            try await selectionCenter.withPasteboard { _ in
                try await activateTarget(targetApp)
                // HTML inputs ignore the smart-paste marker, so pad a smart-cut word with spaces ourselves,
                // then put the original word (and marker) back.
                let padding: (padded: String, original: String)?
                if let targetApp {
                    padding = await smartPastePadding(targetPID: targetApp.processIdentifier)
                } else {
                    padding = nil
                }
                try Task.checkCancellation()
                if let targetApp {
                    guard await targetActiveChecker(targetApp), !Task.isCancelled else {
                        throw OpenSelectionError.targetUnavailable
                    }
                }
                if let padding { writeSmartClipboard(padding.padded, marker: false) }
                postKey(keyCode: KeyboardEventPoster.pasteVirtualKey, flags: .maskCommand)
                let deliveryWindow = Task { try? await Task.sleep(nanoseconds: UInt64(self.pasteboardRestoreDelay * 1_000_000_000)) }
                _ = await deliveryWindow.value
                if let padding { writeSmartClipboard(padding.original, marker: true) }
            }

        // Presenter-owned results: no-ops here, which keeps the switch exhaustive.
        case .toast, .openConfiguration, .sequence, .text, .presentedText, .file, .color, .inlineValue:
            break

        // keyPress posts a synthetic keystroke; runShortcut runs under the subprocess watchdog.
        case .keyPress(let spec):
            try await activateTarget(targetApp)
            postKeyPress(spec)
        case .runShortcut(let name, let input):
            try await runShortcut(name: name, input: input)

        case .success, .none:
            break

        case .failure(let error):
            throw error
        }
    }

    private func openResolvedURL(_ url: URL, requestedAppBundleIdentifier: String?) async {
        let preference = LinkBrowserPreference(stored: settingsStore.get(.linkBrowser))
        if let targetBundleID = BrowserDetector.targetBundleIdentifier(
            for: url,
            requestedAppBundleIdentifier: requestedAppBundleIdentifier,
            preference: preference
        ) {
            await openURLInApp(url, targetBundleID)
        } else {
            openURL(url)
        }
    }

    // MARK: - Temporary .ics cleanup

    /// Deletes temp `.ics` files handed to Calendar after a delay. Only regular files matching
    /// `Constants.icsFilenamePrefix` inside the temp directory are touched.
    private func scheduleICSFileCleanupIfNeeded(for url: URL) {
        guard Self.isCleanableTemporaryICSFile(url) else { return }

        let fileURL = url
        let delay = icsCleanupDelay
        Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard Self.isCleanableTemporaryICSFile(fileURL) else { return }
            do {
                try FileManager.default.removeItem(at: fileURL)
                Log.resultHandler.info("Removed temporary calendar event file \(fileURL.lastPathComponent, privacy: .public)")
            } catch {
                Log.resultHandler.error("Failed to remove temporary calendar event file: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    /// Removes `.ics` files left by a session that quit before the deferred cleanup ran.
    public nonisolated static func purgeStaleCalendarTempFiles(olderThan cutoff: Date? = nil) {
        let tempDir = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: tempDir, includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey]
        ) else { return }
        for item in items where isCleanableTemporaryICSFile(item) {
            if let cutoff {
                guard let createdAt = (try? item.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                      createdAt < cutoff else { continue }
            }
            do {
                try FileManager.default.removeItem(at: item)
                Log.resultHandler.info("Purged stale temporary calendar event file \(item.lastPathComponent, privacy: .public)")
            } catch {
                Log.resultHandler.error("Failed to purge temporary calendar event file: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private nonisolated static func isCleanableTemporaryICSFile(_ url: URL) -> Bool {
        guard url.isFileURL,
              url.pathExtension.lowercased() == "ics",
              url.lastPathComponent.hasPrefix(Constants.icsFilenamePrefix),
              isInTemporaryDirectory(url),
              isRegularFile(url) else { return false }
        return true
    }

    private nonisolated static func isRegularFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private nonisolated static func isInTemporaryDirectory(_ url: URL) -> Bool {
        let tempPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let filePath = url.resolvingSymlinksInPath().path
        return filePath == tempPath || filePath.hasPrefix(tempPath + "/")
    }

    /// Requests authorization on first use; throws when denied so the presenter shows the error.
    private func postNotification(title: String, body: String) async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()

        var isAuthorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional

        if settings.authorizationStatus == .notDetermined {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            isAuthorized = granted
        }

        guard isAuthorized else {
            throw NSError(
                domain: Constants.actionErrorDomain,
                code: Int(Constants.actionErrorCode),
                userInfo: [NSLocalizedDescriptionKey: "Notification permission was denied. Enable notifications in System Settings."]
            )
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try await center.add(request)
    }

    private func copySelection(_ selection: SelectionContext, targetApp: NSRunningApplication?,
                               isSelectionCurrent: @escaping @MainActor (SelectionContext) -> Bool) async throws {
        guard selection.source == .selection,
              let pid = selection.sourceApp.pid, pid > 0,
              let sourceApp = targetApp ?? NSRunningApplication(processIdentifier: pid),
              sourceApp.processIdentifier == pid else {
            throw CopyFailure.targetChanged
        }
        let isNonActivating = sourceApp.activationPolicy != .regular
        let initialFrontmostPID = self.frontmostPID()
        let sourceIsCurrent: @MainActor () -> Bool = {
            let generationMatches = isSelectionCurrent(selection)
            let frontmost = self.frontmostPID()
            let matches = generationMatches && (
                frontmost == pid
                || frontmost == ProcessInfo.processInfo.processIdentifier
                || (isNonActivating && frontmost == initialFrontmostPID)
            )
            if !matches {
                Log.selection.debug("[Trace#\(selection.traceID ?? 0, privacy: .public)] native Copy refused: generationCurrent=\(generationMatches, privacy: .public) sourcePID=\(pid, privacy: .public) frontmostPID=\(frontmost ?? -1, privacy: .public)")
            }
            return matches
        }
        guard sourceIsCurrent() else { throw CopyFailure.targetChanged }
        if isNonActivating, self.frontmostPID() != pid, !(await SelectionCenter.isApplicationActive(sourceApp)) {
            throw CopyFailure.targetChanged
        }
        let useMenuCopy = selection.appPolicy.useMenuCopy || selection.appPolicy.capture.allowed == [.menuCopy]
        let timeout: TimeInterval = BrowserClassifier.isBrowser(bundleIdentifier: selection.sourceApp.bundleID) ? 0.4 : 0.25

        let postCopyFailure: CopyFailure? = try await selectionCenter.withPasteboard { board in
            try Task.checkCancellation()
            guard sourceIsCurrent() else { throw CopyFailure.targetChanged }
            let initialCount = board.changeCount

            let needsActivate: Bool
            if !isNonActivating {
                needsActivate = true
            } else {
                needsActivate = !(await SelectionCenter.isApplicationActive(sourceApp))
            }
            if needsActivate {
                self.appActivator(sourceApp)
            }
            let active = await self.targetActiveChecker(sourceApp)
            let frontMatches = self.frontmostPID() == pid
            let nonActivatingStillStable = isNonActivating && self.frontmostPID() == initialFrontmostPID
            guard active, isSelectionCurrent(selection), (frontMatches || nonActivatingStillStable) else {
                throw CopyFailure.targetChanged
            }
            let canPost: @MainActor () -> Bool = {
                isSelectionCurrent(selection)
                    && (self.frontmostPID() == pid || (isNonActivating && self.frontmostPID() == initialFrontmostPID))
                    && !Task.isCancelled
            }
            guard canPost() else { throw CopyFailure.targetChanged }
            guard !self.copyOverlayPresent() else {
                throw CopyFailure.copyBlocked
            }
            if useMenuCopy {
                let pressed = await Self.pressMenuCopy(pid: pid, timeout: 0.5, isAuthorized: canPost)
                guard pressed else { throw CopyFailure.commandUnavailable }
            } else {
                self.postKey(keyCode: KeyboardEventPoster.copyVirtualKey, flags: .maskCommand)
            }

            let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
            while board.changeCount == initialCount, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(2))
            }
            if Task.isCancelled { return nil }
            guard sourceIsCurrent() else { return .targetChanged }
            guard board.changeCount != initialCount else { return .timedOut }
            return nil
        }
        try Task.checkCancellation()
        if let postCopyFailure {
            throw postCopyFailure
        }
    }

    private struct MenuElementBox: @unchecked Sendable {
        let element: AXUIElement
    }

    private actor MenuCopyWorkerGate {
        private var inFlight = 0
        func tryAcquire(limit: Int = 4) -> Bool {
            guard inFlight < limit else { return false }
            inFlight += 1
            return true
        }
        func release() { inFlight -= 1 }
    }

    private nonisolated static let menuCopyQueue = DispatchQueue(
        label: "com.openclip.ax-menu-copy",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let menuCopyGate = MenuCopyWorkerGate()
    private nonisolated static let smartAXRunner = BoundedAXRunner(
        label: "com.openclip.ax-smart-edit",
        qos: .utility,
        maxConcurrent: 1
    )

    private static func runBoundedMenuAX<T: Sendable>(
        timeout: TimeInterval,
        fallback: T,
        work: @escaping @Sendable (ContinuousClock.Instant) -> T
    ) async -> T {
        guard timeout > 0, await menuCopyGate.tryAcquire() else { return fallback }
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        return await withTaskGroup(of: T?.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    menuCopyQueue.async {
                        let result = work(deadline)
                        Task { await menuCopyGate.release() }
                        continuation.resume(returning: result)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? fallback
        }
    }

    private static func pressMenuCopy(
        pid: pid_t,
        timeout: TimeInterval,
        isAuthorized: @MainActor () -> Bool
    ) async -> Bool {
        guard AXIsProcessTrusted(), timeout > 0 else { return false }
        let start = ContinuousClock.now
        let itemBox: MenuElementBox? = await runBoundedMenuAX(timeout: timeout, fallback: nil) { deadline in
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, Float(timeout))
            var menuBarRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
                  let menuBarRef, CFGetTypeID(menuBarRef) == AXUIElementGetTypeID() else { return nil }
            let menuBar = menuBarRef as! AXUIElement
            return findEnabledCopyItem(in: menuBar, depth: 0, deadline: deadline).map(MenuElementBox.init)
        }
        guard !Task.isCancelled, isAuthorized(), let itemBox else { return false }
        let elapsed = ContinuousClock.now - start
        let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let remaining = timeout - elapsedSeconds
        guard remaining > 0.001 else { return false }
        return await runBoundedMenuAX(timeout: remaining, fallback: false) { deadline in
            guard ContinuousClock.now < deadline else { return false }
            AXUIElementSetMessagingTimeout(itemBox.element, Float(max(0.05, remaining)))
            return AXUIElementPerformAction(itemBox.element, kAXPressAction as CFString) == .success
        }
    }

    private nonisolated static func findEnabledCopyItem(
        in element: AXUIElement,
        depth: Int,
        deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        guard depth < 4, ContinuousClock.now < deadline else { return nil }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            var cmdCharRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(child, kAXMenuItemCmdCharAttribute as CFString, &cmdCharRef) == .success,
               let cmdChar = cmdCharRef as? String, cmdChar.lowercased() == "c" {
                var modRef: CFTypeRef?
                let mods = (AXUIElementCopyAttributeValue(child, kAXMenuItemCmdModifiersAttribute as CFString, &modRef) == .success)
                    ? (modRef as? NSNumber)?.uintValue ?? 0 : 0
                if mods == 0 {
                    var enabledRef: CFTypeRef?
                    let enabled = (AXUIElementCopyAttributeValue(child, kAXEnabledAttribute as CFString, &enabledRef) == .success)
                        ? (enabledRef as? Bool ?? false) : false
                    if enabled { return child }
                }
            }
            if let found = findEnabledCopyItem(in: child, depth: depth + 1, deadline: deadline) {
                return found
            }
        }
        return nil
    }

    private func replaceSelection(
        text: String,
        html: String? = nil,
        rtf: String? = nil,
        flavors: [PasteboardFlavor] = [],
        targetApp: NSRunningApplication?
    ) async throws {
        let copyToClipboard = settingsStore.get(.completionCopyToClipboard)
        let destinationApp = targetApp ?? NSWorkspace.shared.frontmostApplication
        let hasRich = html != nil || rtf != nil || !flavors.isEmpty
        let replacement: Replacement = if hasRich {
            .rich(
                plainText: text,
                content: RichText(
                    html: html,
                    rtf: rtf.flatMap(RichTextCoding.data(from:)),
                    flavors: flavors
                )
            )
        } else {
            .plain(text)
        }
        let options = ReplaceOptions(
            restorePasteboard: !copyToClipboard,
            restoreDelay: pasteboardRestoreDelay,
            allowsDirectAX: false
        )
        if let replaceExecutor {
            try await replaceExecutor(replacement, destinationApp, options)
        } else {
            try await selectionCenter.replace(with: replacement, in: destinationApp, options: options)
        }
    }

    private func activateTarget(_ targetApp: NSRunningApplication?) async throws {
        guard let targetApp else { try Task.checkCancellation(); return }
        if targetApp.activationPolicy != .regular, await targetActiveChecker(targetApp) {
            try Task.checkCancellation()
            return
        }
        appActivator(targetApp)
        guard await targetActiveChecker(targetApp), !Task.isCancelled else {
            throw OpenSelectionError.targetUnavailable
        }
    }

    private func writePayload(_ payload: RichPasteboardPayload, to pasteboard: NSPasteboard) {
        if !payload.flavors.isEmpty {
            // Write flavors verbatim, as clipboard managers do; `setData` avoids duplicate rich items.
            for flavor in payload.flavors {
                pasteboard.setData(flavor.data, forType: NSPasteboard.PasteboardType(flavor.type))
            }
        } else {
            let item = NSPasteboardItem()
            if let rtf = payload.rtf, let rtfData = rtf.data(using: .utf8) {
                item.setData(rtfData, forType: .rtf)
            }
            if let html = payload.html {
                item.setString(html, forType: .html)
            }
            if let text = payload.plainText {
                item.setString(text, forType: .string)
            }
            pasteboard.writeObjects([item])
        }
    }

    /// Unknown key names are a silent no-op.
    private func postKeyPress(_ spec: KeyPressSpec) {
        guard let keyCode = Self.keyCode(for: spec.key) else { return }
        var flags: CGEventFlags = []
        for modifier in spec.modifiers {
            switch modifier {
            case .command: flags.insert(.maskCommand)
            case .shift: flags.insert(.maskShift)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            }
        }
        postKey(keyCode: keyCode, flags: flags)
    }

    /// Focused text element with its value and selected range, or nil if AX can't read them.
    fileprivate nonisolated static func focusedTextState(
        for targetPID: pid_t,
        deadline: ContinuousClock.Instant
    ) -> (element: AXUIElement, value: String, selection: NSRange)? {
        guard targetPID > 0, AXIsProcessTrusted(), ContinuousClock.now < deadline else { return nil }
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else { return nil }
        let focused = focusedRef as! AXUIElement
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID == targetPID,
              ContinuousClock.now < deadline,
              let value = BoundedAXRunner.attribute(kAXValueAttribute, of: focused, deadline: deadline) as? String,
              let rangeRef = BoundedAXRunner.attribute(kAXSelectedTextRangeAttribute, of: focused, deadline: deadline),
              CFGetTypeID(rangeRef) == AXValueGetTypeID() else { return nil }
        var cfRange = CFRange()
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange),
              ContinuousClock.now < deadline else { return nil }
        return (focused, value, NSRange(location: cfRange.location, length: cfRange.length))
    }

    /// Read-only plan for widening the focused selection to include the adjacent space a smart cut
    /// removes (NSTextView style). Mutation runs later, sequentially, after this bounded probe returns.
    fileprivate nonisolated static func smartCutWidenPlan(
        targetPID: pid_t,
        deadline: ContinuousClock.Instant
    ) -> SmartCutAXPlan? {
        guard ContinuousClock.now < deadline,
              let state = focusedTextState(for: targetPID, deadline: deadline),
              let target = SmartCopyPaste.smartDeleteRange(in: state.value, selection: state.selection),
              target != state.selection,
              ContinuousClock.now < deadline else { return nil }
        return SmartCutAXPlan(
            targetPID: targetPID,
            element: state.element,
            targetRange: target,
            deadline: deadline
        )
    }

    /// Applies a previously prepared smart-cut selection change off-main and awaited to completion,
    /// so no abandoned worker can mutate the selection after Delete is posted.
    fileprivate nonisolated static func applySmartCutWidenPlan(_ plan: SmartCutAXPlan) -> Bool {
        guard ContinuousClock.now < plan.deadline else { return false }
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID(),
              CFEqual(focusedRef, plan.element),
              ContinuousClock.now < plan.deadline else { return false }
        let currentFocused = focusedRef as! AXUIElement
        var currentPID: pid_t = 0
        guard AXUIElementGetPid(currentFocused, &currentPID) == .success,
              currentPID == plan.targetPID,
              ContinuousClock.now < plan.deadline,
              BoundedAXRunner.applyTimeout(to: plan.element, deadline: plan.deadline) else { return false }

        var newRange = CFRange(location: plan.targetRange.location, length: plan.targetRange.length)
        guard let axRange = AXValueCreate(.cfRange, &newRange),
              ContinuousClock.now < plan.deadline else { return false }
        return AXUIElementSetAttributeValue(plan.element, kAXSelectedTextRangeAttribute as CFString, axRange) == .success
    }

    private nonisolated static let smartCutApplyQueue = DispatchQueue(
        label: "com.openclip.ax-smart-cut-apply",
        qos: .utility
    )

    private nonisolated static func applySmartCutPlan(
        _ plan: SmartCutAXPlan,
        using apply: @escaping @Sendable (SmartCutAXPlan) -> Bool
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            smartCutApplyQueue.async {
                continuation.resume(returning: apply(plan))
            }
        }
    }

    /// For a clipboard written by smart cut/copy (plain text + smart-paste marker), the padded text
    /// to paste at the focused caret, or nil when no padding is needed or AX can't tell.
    private func smartPastePadding(targetPID: pid_t) async -> (padded: String, original: String)? {
        let smartType = NSPasteboard.PasteboardType(SmartCopyPaste.pasteboardTypeName)
        guard let types = pasteboard.types, types.contains(smartType),
              let text = pasteboard.string(forType: .string) else { return nil }
        let readState = smartEditProbe.readPasteState
        let timeout = smartAXTimeout
        let padded: String? = await Self.smartAXRunner.run(
            timeout: timeout,
            fallback: nil,
            work: { deadline -> String? in
                guard let state = readState(targetPID, deadline),
                      let padded = SmartCopyPaste.smartInsertText(text, into: state.value, selection: state.selection),
                      padded != text else { return nil }
                return padded
            }
        )
        guard let padded else { return nil }
        return (padded, text)
    }

    private func writeSmartClipboard(_ text: String, marker: Bool) {
        // declareTypes (not NSPasteboardItem) so the empty marker survives, as AppKit/WebKit write it.
        let smartType = NSPasteboard.PasteboardType(SmartCopyPaste.pasteboardTypeName)
        pasteboard.declareTypes(marker ? [.string, smartType] : [.string], owner: nil)
        pasteboard.setString(text, forType: .string)
        if marker { pasteboard.setData(Data(), forType: smartType) }
    }

    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        keyboardPoster.postKey(keyCode: keyCode, flags: flags)
    }

    nonisolated static func encodeRasterImageForCopy(_ data: Data) -> CopyImageEncoding? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let maxDimension = max(width, height)
        guard maxDimension > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let tiff = encodeCGImage(image, as: .tiff),
              let png = encodeCGImage(image, as: .png) else { return nil }
        return CopyImageEncoding(tiff: tiff, png: png)
    }

    private nonisolated static func encodeCGImage(_ image: CGImage, as type: UTType) -> Data? {
        guard let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private static func encodeFallbackImageForCopy(_ data: Data) -> CopyImageEncoding? {
        let image = NSImage(data: data) ?? SDImageSVGCoder.shared.decodedImage(with: data, options: nil)
        guard let image, image.isValid, image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil,
              let tiff = image.tiffRepresentation else { return nil }
        let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        return CopyImageEncoding(tiff: tiff, png: png)
    }

    /// Runs via `ShellProcessRunner` (watchdog, throw on non-zero exit). Input goes through a temp file.
    private func runShortcut(name: String, input: String?) async throws {
        let binary = URL(fileURLWithPath: Constants.shortcutsBinaryPath)
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw NSError(domain: Constants.actionErrorDomain, code: Int(Constants.actionErrorCode),
                          userInfo: [NSLocalizedDescriptionKey: "Shortcuts CLI is not available on this system."])
        }

        var arguments = ["run", name]
        var tempURL: URL?
        if let input, !input.isEmpty {
            let url = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("openclip-shortcut-input-\(UUID().uuidString).txt")
                try input.write(to: url, atomically: true, encoding: .utf8)
                return url
            }.value
            tempURL = url
            arguments += ["-i", url.path]
        }

        do {
            _ = try await ShellProcessRunner.run(ShellProcessRunner.Invocation(
                executableURL: binary,
                arguments: arguments,
                environment: ProcessInfo.processInfo.environment
            ))
        } catch {
            if let tempURL {
                await Self.removeTemporaryShortcutInput(tempURL)
            }
            throw error
        }
        if let tempURL {
            await Self.removeTemporaryShortcutInput(tempURL)
        }
    }

    private nonisolated static func removeTemporaryShortcutInput(_ url: URL) async {
        await Task.detached(priority: .userInitiated) {
            try? FileManager.default.removeItem(at: url)
        }.value
    }

    /// QWERTY ANSI virtual key codes; other layouts may remap letters, digits and punctuation.
    static func keyCode(for keyName: String) -> CGKeyCode? {
        let lower = keyName.lowercased()
        let named: [String: CGKeyCode] = [
            "return": 0x24, "enter": 0x24,
            "escape": 0x35, "esc": 0x35,
            "tab": 0x30,
            "space": 0x31,
            "delete": 0x33, "backspace": 0x33,
            "forwarddelete": 0x75,
            "up": 0x7E, "down": 0x7D, "left": 0x7B, "right": 0x7C,
            "home": 0x73, "end": 0x77,
            "pageup": 0x74, "pagedown": 0x79,
            "minus": 0x1B, "equal": 0x18
        ]
        if let code = named[lower] { return code }

        if lower.count == 1, let scalar = lower.unicodeScalars.first {
            let value = Int(scalar.value)
            if value >= 0x61 && value <= 0x7A { // a-z in QWERTY kVK_ANSI_* order
                let layout: [CGKeyCode] = [
                    0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
                    0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06
                ]
                return layout[value - 0x61]
            }
            if value >= 0x30 && value <= 0x39 { // 0-9
                let digits: [CGKeyCode] = [0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
                return digits[value - 0x30]
            }
            let punctuation: [Character: CGKeyCode] = [ // kVK_ANSI_* punctuation
                "-": 0x1B, "=": 0x18, "[": 0x21, "]": 0x1E, ";": 0x29, "'": 0x27,
                ",": 0x2B, ".": 0x2F, "/": 0x2C, "\\": 0x2A, "`": 0x32
            ]
            if let code = punctuation[Character(lower)] { return code }
        }
        return nil
    }

    /// Resolves the configured file-output directory, falling back to Downloads.
    public func resolveSaveLocation() -> URL {
        let savedPath = settingsStore.get(.fileSaveLocation).trimmingCharacters(in: .whitespacesAndNewlines)
        if !savedPath.isEmpty {
            let expanded = (savedPath as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public nonisolated static func uniqueFileURL(for filename: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        var targetURL = directory.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: targetURL.path) else {
            return targetURL
        }

        let ext = (filename as NSString).pathExtension
        let baseName = (filename as NSString).deletingPathExtension
        var counter = 1

        while true {
            let newName = ext.isEmpty ? "\(baseName) (\(counter))" : "\(baseName) (\(counter)).\(ext)"
            targetURL = directory.appendingPathComponent(newName)
            if !fileManager.fileExists(atPath: targetURL.path) {
                return targetURL
            }
            counter += 1
        }
    }
}

/// Headless `DCSCopyTextDefinition` lookup; never launches Dictionary.app.
public enum DictionaryLookupFactory {
    /// Returns nil when the word has no definition.
    public static let systemLookup: @Sendable (String) -> String? = { word in
        let cfWord = word as CFString
        let range = CFRange(location: 0, length: CFStringGetLength(cfWord))
        guard let definition = DCSCopyTextDefinition(nil, cfWord, range)?.takeRetainedValue() as String? else {
            return nil
        }
        let trimmed = definition.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
