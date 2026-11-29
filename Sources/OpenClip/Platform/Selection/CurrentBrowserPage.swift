// CurrentBrowserPage.swift
// OpenClip
//
// Remembers the last browser that was frontmost so the Rules tab can offer to block the page the
// user left. The URL is read on demand, because the settings window is frontmost while the user
// works there and the browser is no longer resolvable as the active app.
import AppKit
import Combine
import Core

@MainActor
final class CurrentBrowserPage: NSObject, ObservableObject {
    static let shared = CurrentBrowserPage()

    @Published private(set) var url: URL?

    private var lastBrowser: NSRunningApplication?
    private let documentURLProvider: @MainActor (NSRunningApplication) -> URL?

    init(
        documentURLProvider: @escaping @MainActor (NSRunningApplication) -> URL? = { app in
            BrowserDocumentURL.focusedDocumentURL(for: app)
        }
    ) {
        self.documentURLProvider = documentURLProvider
        super.init()
        if let front = NSWorkspace.shared.frontmostApplication,
           BrowserDetector.isBrowser(bundleIdentifier: front.bundleIdentifier) {
            lastBrowser = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleAppActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func refresh() {
        url = lastBrowser.flatMap(documentURLProvider)
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              BrowserDetector.isBrowser(bundleIdentifier: app.bundleIdentifier) else { return }
        lastBrowser = app
    }
}
