// SelectionGestureLocality+AppKit.swift
// OpenSelection
//
// Live NSScreen screen-layout lookup kept outside OpenSelectionCore to preserve purity.
internal import AppKit
package import OpenSelectionCore

extension SelectionGestureLocality.ScreenLayout {
    @MainActor
    package static var current: SelectionGestureLocality.ScreenLayout {
        let screens = NSScreen.screens
        let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
        return SelectionGestureLocality.ScreenLayout(
            primaryMaxY: primary?.frame.maxY ?? 0,
            frames: screens.map(\.frame)
        )
    }
}
