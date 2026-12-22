// WindowConfigurator.swift
// OpenClip
//
// Reaches the NSWindow hosting a SwiftUI view, for properties SwiftUI cannot set (e.g. a hard
// minimum size). A view can sit in more than one window, so the settings live with the view.
import AppKit
import ObjectiveC
import SwiftUI

private enum WindowConfiguratorState {
    nonisolated(unsafe) static var scrollBackgroundClearedKey: UInt8 = 0
}

private final class ConfiguratorHostingView: NSView {
    var configure: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        runConfigure()
    }

    func runConfigure() {
        guard let window = self.window else { return }
        configure?(window)
        DispatchQueue.main.async { [weak window, weak self] in
            guard let window else { return }
            self?.configure?(window)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak window, weak self] in
            guard let window else { return }
            self?.configure?(window)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak window, weak self] in
            guard let window else { return }
            self?.configure?(window)
        }
    }
}

struct WindowConfigurator: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguratorHostingView(frame: .zero)
        view.configure = configure
        view.runConfigure()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let configView = nsView as? ConfiguratorHostingView {
            configView.configure = configure
            configView.runConfigure()
        }
    }
}

extension View {
    /// Clears opaque backgrounds on scroll views so the behind-window liquid glass blurs through.
    func transparentScrollBackground() -> some View {
        background(
            WindowConfigurator { window in
                WindowConfigurator.clearScrollViews(in: window.contentView)
            }
        )
    }
}

extension WindowConfigurator {
    private static var scrollBackgroundClearedKeyPointer: UnsafeRawPointer {
        withUnsafePointer(to: &WindowConfiguratorState.scrollBackgroundClearedKey) {
            UnsafeRawPointer($0)
        }
    }

    static func clearScrollViews(in view: NSView?, depth: Int = 0) {
        guard let view else { return }
        let key = scrollBackgroundClearedKeyPointer
        if depth == 0, objc_getAssociatedObject(view, key) != nil {
            return
        }
        if let sv = view as? NSScrollView {
            sv.drawsBackground = false
            sv.backgroundColor = .clear
        }
        if let cv = view as? NSClipView {
            cv.drawsBackground = false
            cv.backgroundColor = .clear
        }
        if let tv = view as? NSTableView {
            tv.backgroundColor = .clear
            tv.headerView?.layer?.backgroundColor = .clear
        }
        for child in view.subviews {
            clearScrollViews(in: child, depth: depth + 1)
        }
        if depth == 0 {
            objc_setAssociatedObject(view, key, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }
}

