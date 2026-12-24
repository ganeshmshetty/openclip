// CurrentBrowserPage.swift
// OpenClip
//
// Remembers the last browser that was frontmost so the Rules tab can offer to block the page the
// user left. The URL is read on demand, because the settings window is frontmost while the user
// works there and the browser is no longer resolvable as the active app.
import AppKit
import Combine
import Core
import OpenSelectionCore

@MainActor
final class CurrentBrowserPage: NSObject, ObservableObject {
    static let shared = CurrentBrowserPage()

    @Published private(set) var url: URL?

    private var lastBrowser: NSRunningApplication?
    private var refreshTask: Task<Void, Never>?
    private let documentURLProvider: @MainActor (NSRunningApplication) async -> URL?

    init(
        documentURLProvider: (@MainActor (NSRunningApplication) async -> URL?)? = nil
    ) {
        self.documentURLProvider = documentURLProvider ?? { app in
            await BrowserDocumentURL.shared.focusedDocumentURL(for: app)
        }
        super.init()
        if let front = NSWorkspace.shared.frontmostApplication,
           BrowserClassifier.isBrowser(bundleIdentifier: front.bundleIdentifier) {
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
        refreshTask?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func refresh() {
        refreshTask?.cancel()
        guard let browser = lastBrowser else {
            url = nil
            return
        }
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let resolved = await self.documentURLProvider(browser)
            guard !Task.isCancelled, self.lastBrowser === browser else { return }
            self.url = resolved
        }
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              BrowserClassifier.isBrowser(bundleIdentifier: app.bundleIdentifier) else { return }
        lastBrowser = app
    }
}
