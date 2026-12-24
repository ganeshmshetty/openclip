// PlatformBrowserProbe.swift
// OpenClip
//
// Single Launch Services adapter and cache shared by BrowserClassifier and BrowserCatalog.
import AppKit
import Foundation
import OpenSelectionCore
import UniformTypeIdentifiers
import os

struct BrowserLaunchServicesSnapshot: Sendable, Equatable {
    let capabilities: BrowserCapabilities
    let httpsHandlerURLs: [URL]
    let defaultHTTPSHandlerURL: URL?
}

struct BrowserLaunchServicesAdapter: Sendable {
    var htmlViewerBundleIDs: @Sendable () -> Set<String>
    var httpsApplicationURLs: @Sendable () -> [URL]
    var defaultHTTPSApplicationURL: @Sendable () -> URL?
    var applicationURL: @Sendable (String) -> URL?
    var bundleIdentifier: @Sendable (URL) -> String?
    var displayName: @Sendable (URL) -> String

    static let live = BrowserLaunchServicesAdapter(
        htmlViewerBundleIDs: {
            let handlers = LSCopyAllRoleHandlersForContentType(
                UTType.html.identifier as CFString,
                .viewer
            )?.takeRetainedValue() as? [String] ?? []
            return Set(handlers)
        },
        httpsApplicationURLs: {
            guard let httpsURL = URL(string: "https://example.com") else { return [] }
            return NSWorkspace.shared.urlsForApplications(toOpen: httpsURL)
        },
        defaultHTTPSApplicationURL: {
            guard let httpsURL = URL(string: "https://example.com") else { return nil }
            return NSWorkspace.shared.urlForApplication(toOpen: httpsURL)
        },
        applicationURL: { bundleID in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        },
        bundleIdentifier: { url in
            Bundle(url: url)?.bundleIdentifier
        },
        displayName: { appURL in
            if let bundle = Bundle(url: appURL) {
                if let displayName = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                    return displayName
                }
                if let displayName = bundle.infoDictionary?["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                    return displayName
                }
                if let name = bundle.infoDictionary?["CFBundleName"] as? String, !name.isEmpty {
                    return name
                }
            }
            return appURL.deletingPathExtension().lastPathComponent
        }
    )
}

enum PlatformBrowserProbe {
    private final class ObserverToken: @unchecked Sendable {
        let value: NSObjectProtocol

        init(_ value: NSObjectProtocol) {
            self.value = value
        }
    }

    private struct State: Sendable {
        var adapter: BrowserLaunchServicesAdapter = .live
        var snapshot: BrowserLaunchServicesSnapshot?
    }

    private static let state = OSAllocatedUnfairLock<State>(initialState: State())
    private static let observer = OSAllocatedUnfairLock<ObserverToken?>(initialState: nil)

    static func install(adapter: BrowserLaunchServicesAdapter = .live, observeWorkspace: Bool = true) {
        state.withLock {
            $0.adapter = adapter
            $0.snapshot = nil
        }
        BrowserClassifier.installProbe(probe(bundleIdentifier:))
        if observeWorkspace {
            installObserverIfNeeded()
        }
    }

    /// Invalidates both the Launch Services snapshot and BrowserClassifier's derived caches together.
    static func invalidate() {
        state.withLock { $0.snapshot = nil }
        BrowserClassifier.invalidateCache()
    }

    static func snapshot(refresh: Bool = false) -> BrowserLaunchServicesSnapshot {
        if refresh {
            invalidate()
        }
        if let cached = state.withLock({ $0.snapshot }) {
            return cached
        }
        let adapter = state.withLock { $0.adapter }
        let htmlViewers = adapter.htmlViewerBundleIDs()
        let httpsURLs = adapter.httpsApplicationURLs()
        let defaultURL = adapter.defaultHTTPSApplicationURL()
        let httpsHandlers = Set(httpsURLs.compactMap { adapter.bundleIdentifier($0) })
        let snapshot = BrowserLaunchServicesSnapshot(
            capabilities: BrowserCapabilities(
                htmlViewerBundleIDs: htmlViewers,
                httpsHandlerBundleIDs: httpsHandlers
            ),
            httpsHandlerURLs: httpsURLs,
            defaultHTTPSHandlerURL: defaultURL
        )
        state.withLock { $0.snapshot = snapshot }
        return snapshot
    }

    static func applicationURL(forBundleIdentifier bundleIdentifier: String) -> URL? {
        state.withLock { $0.adapter }.applicationURL(bundleIdentifier)
    }

    static func bundleIdentifier(for appURL: URL) -> String? {
        state.withLock { $0.adapter }.bundleIdentifier(appURL)
    }

    static func displayName(for appURL: URL) -> String {
        state.withLock { $0.adapter }.displayName(appURL)
    }

    private static func installObserverIfNeeded() {
        let needsObserver = observer.withLock { token -> Bool in
            guard token == nil else { return false }
            return true
        }
        guard needsObserver else { return }
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { _ in
            invalidate()
        }
        let wrapped = ObserverToken(token)
        observer.withLock { $0 = wrapped }
    }

    private static func probe(bundleIdentifier: String) -> BrowserProbeResult? {
        guard let appURL = applicationURL(forBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        return BrowserProbeResult(bundleURL: appURL, capabilities: snapshot(refresh: false).capabilities)
    }
}
