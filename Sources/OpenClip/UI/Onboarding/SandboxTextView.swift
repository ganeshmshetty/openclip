// SandboxTextView.swift
// OpenClip
//
// NSViewRepresentable wrapping an NSTextView for the onboarding sandbox.
// Detects text selection, triggers live feedback callback, and posts
// SelectionContext so PopupWindowController presents the real popup bar.
import SwiftUI
import AppKit
import Core

@MainActor
struct SandboxTextView: NSViewRepresentable {
    let text: String
    var fontSize: CGFloat = 13
    var onSelection: (() -> Void)? = nil

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onSelection: (() -> Void)?
        weak var textView: NSTextView?
        private var mouseDownLocation: CGPoint?
        private var isTrackingSandboxDrag = false
        nonisolated(unsafe) private var monitors: [Any] = []

        init(onSelection: (() -> Void)?) {
            self.onSelection = onSelection
            super.init()
            let downMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                let location = NSEvent.mouseLocation
                let eventWindow = event.window
                let windowPoint = event.locationInWindow
                MainActor.assumeIsolated {
                    guard let self, let textView = self.textView, eventWindow === textView.window else {
                        self?.isTrackingSandboxDrag = false
                        return
                    }
                    let localPoint = textView.convert(windowPoint, from: nil)
                    if textView.bounds.contains(localPoint) {
                        self.mouseDownLocation = location
                        self.isTrackingSandboxDrag = true
                    } else {
                        self.isTrackingSandboxDrag = false
                    }
                }
                return event
            }
            let upMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.isTrackingSandboxDrag else { return }
                    self.isTrackingSandboxDrag = false
                    self.handleMouseUp()
                }
                return event
            }
            monitors = [downMonitor, upMonitor].compactMap { $0 }
        }

        deinit {
            for monitor in monitors {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func handleMouseUp() {
            guard let textView,
                  let window = textView.window,
                  window.firstResponder === textView else { return }
            emitSelectionIfNeeded(for: textView)
        }

        internal func emitSelectionIfNeeded(for textView: NSTextView) {
            let range = textView.selectedRange()
            guard range.length > 0, let string = textView.string as NSString? else { return }
            let selectedText = string.substring(with: range)
            onSelection?()

            var selectionBounds: CGRect? = nil
            if let layoutManager = textView.layoutManager, let textContainer = textView.textContainer {
                let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                let rectInWindow = textView.convert(rect, to: nil)
                if let window = textView.window {
                    selectionBounds = window.convertToScreen(rectInWindow)
                }
            }

            let appIdentity = AppIdentity(bundleIdentifier: Bundle.main.bundleIdentifier, localizedName: "OpenClip")
            let context = SelectionContext(
                text: selectedText,
                sourceApp: appIdentity,
                cursorPosition: NSEvent.mouseLocation,
                mouseDownLocation: mouseDownLocation,
                selectionBounds: selectionBounds,
                timestamp: Date(),
                appPolicy: .default,
                isEditable: textView.isEditable
            )

            NotificationCenter.default.post(name: .openClipShowSandboxPopup, object: context)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelection: onSelection)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }

        context.coordinator.textView = textView
        textView.delegate = context.coordinator
        textView.string = text
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .systemFont(ofSize: fontSize, weight: .regular)
        textView.textColor = .labelColor
        textView.backgroundColor = .clear
        textView.textContainerInset = NSSize(width: 12, height: 14)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 4

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.onSelection = onSelection
    }
}
