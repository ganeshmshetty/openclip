// PopupModeStore.swift
// OpenClip
//
// Shared observable popup mode state: the screen mode and the result card payload. Toasts bypass
// this store. The static preview uses a throwaway store so it never affects the live popup.
import Foundation
import Combine
import Core

@MainActor
public final class PopupModeStore: ObservableObject {
    /// Current screen: action bar, search palette, or result card.
    @Published public var mode: PopupMode = .actions
    /// The current search scope, if the palette is opened into a group's sub-actions.
    @Published public var scope: SearchScope? = nil
    /// True when the popup sits low on screen and search results render above the field.
    @Published public var searchResultsAbove: Bool = false
    /// True when the group sub-bar opens above the main bar; false when below.
    @Published public var subBarAbove: Bool = true
    /// Result card shown while `mode == .content`; any text outcome renders here.
    @Published public var resultCard: ResultCardPayload? = nil
    /// Max result-card size: the remembered user size, updated live during resize. `nil` means default.
    @Published public var resultCardSize: CGSize? = nil
    /// True once the user drags a resize handle; the card then keeps that size for its session.
    @Published public var isSurfaceUserSized: Bool = false
    /// Whether the target app can Paste (probed via AX). `false` hides Paste and Cut; `nil` and `true` keep them.
    @Published public var canPaste: Bool? = nil
    /// True while an async AI action runs; suspends distance auto-dismiss.
    @Published public var isProcessingAI: Bool = false
    /// True once the user pins the result card; suppresses auto-dismiss. Cleared by `hide()` and `exitContent()`.
    @Published public var isCardPinned: Bool = false
    /// True while the group sub-bar is visible; `PopupWindowController` uses it to intercept Escape.
    @Published public var isSubBarActive: Bool = false
    /// Active group action whose sub-bar is visible.
    @Published public var activeSubGroupID: String? = nil
    /// Typed inline results for `chrome.isInlineResult` actions, keyed by action ID.
    @Published public var inlineResults: [String: InlineResultValue] = [:]
    /// Keyboard navigation state while the Action Bar has keyboard focus.
    @Published public var keyboardNavigation = PopupKeyboardNavigationState()
    /// Latest horizontal swipe/scroll page request for the main bar or sub-bar.
    @Published public var pageStepRequest: PopupPageStepRequest? = nil
    /// Latest keyboard request to expand or collapse the inline word-completion bar.
    @Published public var completionToggleRequest: PopupCompletionToggleRequest? = nil
    /// Active horizontal alignment for the main bar inside a pre-expanded panel during pagination.
    @Published public var paginationHorizontalAnchor: PopupPanel.HorizontalAnchor = .right
    /// Active horizontal alignment for the sub-bar inside a pre-expanded panel during pagination.
    @Published public var subBarPaginationHorizontalAnchor: PopupPanel.HorizontalAnchor = .right
    /// Main-bar slot layout kept in sync by `PopupView` (or computed by `PopupWindowController` fallback).
    public var mainBarNavigationLayout = PopupBarNavigationLayout()
    /// Open sub-bar slot layout kept in sync by `SubBarPanelController`.
    public var subBarNavigationLayout = PopupSubBarNavigationLayout()

    public init() {}

    public func requestPageStep(_ direction: PopupPageStepDirection, on surface: PopupPageSurface) {
        pageStepRequest = PopupPageStepRequest(surface: surface, delta: direction.rawValue)
    }

    public func requestCompletionToggle(show: Bool) {
        completionToggleRequest = PopupCompletionToggleRequest(show: show)
    }
}

public struct PopupCompletionToggleRequest: Equatable, Sendable {
    public let id: UUID
    public let show: Bool

    public init(show: Bool, id: UUID = UUID()) {
        self.id = id
        self.show = show
    }
}

public enum PopupPageSurface: Equatable, Sendable {
    case mainBar
    case subBar
}

public struct PopupPageStepRequest: Equatable, Sendable {
    public let id: UUID
    public let surface: PopupPageSurface
    /// +1 for the next page, -1 for the previous page.
    public let delta: Int

    public init(surface: PopupPageSurface, delta: Int, id: UUID = UUID()) {
        self.id = id
        self.surface = surface
        self.delta = delta == 0 ? 0 : (delta > 0 ? 1 : -1)
    }
}

/// Payload for the native result card. `original` is the input text, kept for the character diff;
/// nil when there is nothing to compare.
public struct ResultCardPayload: Sendable, Equatable {
    public let text: String
    public let isError: Bool
    public let title: String
    public let icon: ActionIcon?
    public let isStreaming: Bool
    public let original: String?
    /// Follow-up in flight with no chunk yet: `text` is the previous answer, shown dimmed.
    public let isRefining: Bool
    /// True for AI results that support follow-up refinement.
    public let canFollowUp: Bool
    /// Explicit card format for extension results; nil keeps the built-in AI detection.
    public let presentation: ResultPresentation?
    public let file: FileOutputPayload?
    /// A typed color result; the card renders a swatch and hex with no Copy/Paste controls.
    public let color: InlineColor?
    /// Position among the session's results (1-based) and how many exist, for the undo/redo switcher.
    public let versionIndex: Int
    public let versionCount: Int

    /// Builds the card content, including an optional native file.
    public init(text: String, isError: Bool, title: String = String(localized: "AI Tools"), icon: ActionIcon? = nil, isStreaming: Bool = false, original: String? = nil, isRefining: Bool = false, canFollowUp: Bool = true, presentation: ResultPresentation? = nil, file: FileOutputPayload? = nil, color: InlineColor? = nil, versionIndex: Int = 1, versionCount: Int = 1) {
        self.text = text
        self.isError = isError
        self.title = title
        self.icon = icon
        self.isStreaming = isStreaming
        self.original = original
        self.isRefining = isRefining
        self.canFollowUp = canFollowUp
        self.presentation = presentation
        self.file = file
        self.color = color
        self.versionIndex = versionIndex
        self.versionCount = versionCount
    }
}

/// Scoped palette: a parent action and its pre-resolved children.
public struct SearchScope {
    public let parent: any Action
    public let children: [any Action]

    public init(parent: any Action, children: [any Action]) {
        self.parent = parent
        self.children = children
    }
}
