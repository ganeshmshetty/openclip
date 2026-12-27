// PopupSearchView.swift
// OpenClip
//
// The action-search palette: a focused field filtering the full catalog as you type, with AI rows
// when nothing matches. Height is fixed from the initial result count so typing never shifts the card.
import SwiftUI
import AppKit
import Core

@MainActor
public struct PopupSearchView: View {
    public let catalog: [any Action]
    public let context: ActionContext
    public let resultsAbove: Bool
    public let onResult: @MainActor (ActionResult) -> Void
    public let onExit: @MainActor () -> Void
    /// Reports a drag from the search header so the popup owner can move the panel.
    public let onDrag: @MainActor (ResultCardDragPhase) -> Void
    /// Routes AI preset selections to the AI card flow; nil falls back to `perform`.
    public let onRunAI: @MainActor (String) -> Void
    /// Runs an AI instruction on the selection. The Bool pastes the answer over it (⇧⏎) rather than showing the card first.
    public let onRunAIPrompt: @MainActor (String, Bool, Bool) -> Void
    /// Saves the typed query as an AI tool and runs it (the "Save as AI tool" row).
    public let onSaveAIPrompt: @MainActor (String, Bool) -> Void
    /// Whether AI is switched on; off, the empty state keeps its plain "No matches" copy.
    private let isAIEnabled: Bool
    /// Scopes the palette to a parent's sub-actions, with the parent icon and a "Search within ..." placeholder.
    public let scope: SearchScope?
    public let scale: CGFloat
    /// Esc with an empty query drops the scope back to the full list.
    public let onExitScope: @MainActor () -> Void
    /// Recency counters captured at palette entry; only breaks ties below match quality.
    public let usageRecency: [String: Int]
    public let onActionPerformed: (@MainActor (String) -> Void)?
    /// Fires before `onResult`. The intent is passed explicitly: ⇧⏎ never reaches the mouse monitor's `pendingClickIntent`.
    public let onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)?
    /// Loading-flagged results run through the loading toast flow instead of `perform`; same explicit intent.
    public let onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)?
    /// Click intent captured at mouse-down, so a ⇧-click force-copy reaches the perform context.
    public let onClickIntent: @MainActor () -> ActionResultDelivery.ClickIntent
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var activeSelectionContext: SelectionContext
    @FocusState private var isFocused: Bool
    /// Keyboard selection moves set this so `.onChange` auto-scrolls; hover-driven changes must not shift the list.
    @State private var scrollSelectionOnKeyboard = false
    @State private var isCommandPressed: Bool = false
    @State private var localFlagsMonitor: Any?
    @State private var globalFlagsMonitor: Any?
    @ObservedObject private var modeStore: PopupModeStore

    @Environment(\.popupEffectiveTheme) private var environmentEffectiveTheme
    @Setting(SettingKey.popupTheme) private var selectedTheme
    @Setting(SettingKey.popupThemeColor) private var themeColor
    @Setting(SettingKey.contextualActionsEnabled) private var contextualActionsEnabled
    @Setting(SettingKey.disabledContextualActionIDs) private var disabledContextualIDs
    @Environment(\.colorScheme) private var colorScheme

    /// Hover uses the AX global-mouse location (instant), falling back to `.onHover`.
    /// Not `@ObservedObject`: `location` publishes per mouse move, so observing the whole object re-renders the palette each time.
    private let hoverState = PopupHoverState.shared
    /// Injected rather than a singleton reference inside the Action extension.
    private let presenter: any ActionPresenting
    @State private var hoverFrames: [SearchHoverTarget: CGRect] = [:]
    @State private var hoveredTarget: SearchHoverTarget?
    @State private var hoveredFooterButton: FooterButton?
    @State private var isDraggingSearch = false
    @State private var lastClickedRowIndex: Int?
    @State private var lastClickTimestamp: TimeInterval = 0

    private enum FooterButton: Hashable {
        case paste
        case run
    }

    private var effectiveTheme: String {
        if !environmentEffectiveTheme.isEmpty {
            return environmentEffectiveTheme
        }
        return PopupThemeModel.effectiveTheme(
            storedTheme: selectedTheme,
            appearance: themeColor,
            systemIsDark: colorScheme == .dark
        )
    }

    /// Built once in `init` (and on scope change): indexing walks the whole catalog, so it must not run per keystroke.
    @State private var searchIndex: [ActionSearchIndex] = []

    /// Stored, not computed: body reads `results` several times per pass, and a computed property would re-filter on each read.
    @State private var results: [ActionSearchIndex] = []

    /// Captured at entry so filtering never moves the card; the list scrolls past the default maximum height.
    @State private var resultsCardHeight: CGFloat = PopupMetrics.searchPaletteMinHeight - PopupSearchView.searchHeaderHeight

    /// Never wider than the default column; rows widen the card only when a title needs the room.
    private var windowScale: CGFloat { PopupMetrics.paletteWindowScale(for: scale) }
    private var textScale: CGFloat { PopupMetrics.paletteTextScale(for: scale) }

    private static var usesFixedPaletteWidth: Bool {
        PopupMetrics.searchPaletteMinWidth >= PopupMetrics.searchPanelContentWidth
    }

    private var cardWidth: CGFloat {
        if Self.usesFixedPaletteWidth {
            return PopupMetrics.searchPanelContentWidth * windowScale
        }
        let needed = max(PopupMetrics.searchPanelContentWidth * windowScale, naturalRowWidth)
        return Self.bounded(needed, min: PopupMetrics.searchPaletteMinWidth * windowScale, max: PopupMetrics.searchPanelContentWidth * windowScale)
    }

    static let searchHeaderHeight: CGFloat = 39.5
    private static let searchHeaderCornerRadius: CGFloat = 18.0
    static let footerHeight: CGFloat = 34.0
    private static let searchIslandGap: CGFloat = 6.0
    private static let rowSpacing: CGFloat = 2.0
    static let sectionHeaderHeight: CGFloat = 20.0
    private static let listTopPadding: CGFloat = 5.0
    private static let listBottomPadding: CGFloat = 5.0
    private static let dragHandleCrossFadeDuration: Double = 0.12

    private var headerHeight: CGFloat { Self.searchHeaderHeight * windowScale }
    private var headerCornerRadius: CGFloat { Self.searchHeaderCornerRadius * windowScale }
    private var footerHeight: CGFloat { Self.footerHeight * windowScale }
    private var islandGap: CGFloat { Self.searchIslandGap * windowScale }
    private var rowHeight: CGFloat { PopupMetrics.searchResultRowHeight * windowScale }
    private var sectionHeaderHeight: CGFloat { Self.sectionHeaderHeight * windowScale }
    private var topPadding: CGFloat { Self.listTopPadding * windowScale }
    private var cardCornerRadius: CGFloat { PopupMetrics.searchCornerRadius * windowScale }
    private var rowCornerRadius: CGFloat { PopupMetrics.searchRowCornerRadius * windowScale }

    /// The AI rows under the results for the current query: Ask + Save when nothing matched, none otherwise.
    private var promptRows: [PaletteAIPromptRow] {
        PaletteAIPrompt.rows(for: query, aiEnabled: isAIEnabled, results: results.isEmpty ? .none : .actions)
    }

    /// Selectable rows: results, then AI rows. Keyboard, hover and ⌘-digit paths all index against this.
    private var rowCount: Int {
        results.count + promptRows.count
    }

    static func resultsHeight(forRows rows: Int, scale: CGFloat = 1.0, sectionHeaders: Int = 0) -> CGFloat {
        let wScale = PopupMetrics.paletteWindowScale(for: scale)
        let itemCount = rows + sectionHeaders
        return listTopPadding * wScale
            + CGFloat(rows) * PopupMetrics.searchResultRowHeight * wScale
            + CGFloat(sectionHeaders) * sectionHeaderHeight * wScale
            + CGFloat(max(0, itemCount - 1)) * rowSpacing * wScale
            + footerHeight * wScale + listBottomPadding * wScale
    }

    static func suggestionsCount(in results: [ActionSearchIndex], enabled: Bool, disabledIDs: Set<String>) -> Int {
        guard enabled else { return 0 }
        return results.prefix { $0.action.isContextual && !disabledIDs.contains($0.id) }.count
    }

    static func contextualBoundary(in results: [ActionSearchIndex], enabled: Bool, disabledIDs: Set<String>) -> Int? {
        let count = suggestionsCount(in: results, enabled: enabled, disabledIDs: disabledIDs)
        guard count > 0, count < results.count else { return nil }
        return count
    }

    static func sectionHeaderCount(forRowCount rows: Int, suggestionsCount: Int) -> Int {
        guard rows > 0 else { return 0 }
        return suggestionsCount > 0 && suggestionsCount < rows ? 2 : 1
    }

    static func resultsCardHeight(forRows rows: Int, suggestionsCount: Int, scale: CGFloat = 1.0) -> CGFloat {
        let headers = sectionHeaderCount(forRowCount: rows, suggestionsCount: suggestionsCount)
        return bounded(
            resultsHeight(forRows: rows, scale: scale, sectionHeaders: headers),
            min: resultsMinHeight(scale: scale),
            // Section headers share the original six-row height budget instead of growing the palette.
            max: resultsHeight(forRows: PopupMetrics.searchMaxRows, scale: scale)
        )
    }

    private var visibleSuggestionsCount: Int {
        guard scope == nil, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
        return Self.suggestionsCount(in: results, enabled: contextualActionsEnabled, disabledIDs: disabledContextualIDs)
    }

    private static func resultsMinHeight(scale: CGFloat = 1.0) -> CGFloat {
        let wScale = PopupMetrics.paletteWindowScale(for: scale)
        return max(0, (PopupMetrics.searchPaletteMinHeight - searchHeaderHeight) * wScale)
    }

    /// `searchMaxRows` rows inside the detached results card.
    static var defaultResultsHeight: CGFloat {
        resultsHeight(forRows: PopupMetrics.searchMaxRows)
    }

    /// Widest row among the current results. Measured once per result set, never per body evaluation.
    @State private var naturalRowWidth: CGFloat = 0

    static func naturalRowWidth(for results: [ActionSearchIndex], scale: CGFloat = 1.0) -> CGFloat {
        let wScale = PopupMetrics.paletteWindowScale(for: scale)
        let tScale = PopupMetrics.paletteTextScale(for: scale)
        let titleFont = NSFont.systemFont(ofSize: 13 * tScale, weight: .regular)
        let shortcutFont = NSFont.monospacedDigitSystemFont(ofSize: 11 * tScale, weight: .medium)
        // Must match the row chrome: paddings, icon column, spacing and shortcut hint.
        let shortcutWidth = ceil(("⌘9" as NSString).size(withAttributes: [.font: shortcutFont]).width)
        var widest: CGFloat = 0
        for (index, item) in results.enumerated() {
            let title = ceil((item.title as NSString).size(withAttributes: [.font: titleFont]).width)
            var width = (16 + 20 + 18 + 10 + 8) * wScale + title
            if shortcutHint(forRow: index) != nil {
                width += 10 * wScale + shortcutWidth
            }
            widest = max(widest, width)
        }
        // A point of slack so SwiftUI's own layout never truncates the measured title.
        return widest + 1
    }

    private static func measuredRowWidth(for results: [ActionSearchIndex], scale: CGFloat) -> CGFloat {
        usesFixedPaletteWidth ? 0 : naturalRowWidth(for: results, scale: scale)
    }

    private static func bounded(_ value: CGFloat, min minimum: CGFloat, max maximum: CGFloat) -> CGFloat {
        min(max(value, minimum), max(maximum, minimum))
    }

    private struct PrewarmedIndexCache {
        let catalogIDs: [String]
        let catalogFingerprint: [String]
        let usageRecency: [String: Int]
        let aliases: [String: String]
        let displayTitles: [String]
        let index: [ActionSearchIndex]
    }

    private static var prewarmedIndexCache: PrewarmedIndexCache?

    private static func displayTitles(for catalog: [any Action], presenter: any ActionPresenting) -> [String] {
        catalog.map { $0.displayTitle(using: presenter) }
    }

    /// `Action` has no Equatable requirement, so reflect stored properties to catch same-ID edits
    /// to content such as a custom action's snippet, URL, or script.
    private static func catalogFingerprint(for catalog: [any Action]) -> [String] {
        catalog.map { String(reflecting: $0) }
    }

    @discardableResult
    public static func prewarmIndex(catalog: [any Action]) -> [ActionSearchIndex] {
        let recency = ActionUsageStore.shared.recency
        let aliases = ActionBindingStore.shared.aliases
        let catalogIDs = catalog.map(\.id)
        let fingerprint = catalogFingerprint(for: catalog)
        let presenter = ActionCustomizationManager.shared
        var currentTitles: [String]?
        if let cached = prewarmedIndexCache,
           cached.catalogIDs == catalogIDs,
           cached.catalogFingerprint == fingerprint,
           cached.usageRecency == recency,
           cached.aliases == aliases {
            let titles = displayTitles(for: catalog, presenter: presenter)
            if cached.displayTitles == titles {
                return cached.index
            }
            currentTitles = titles
        }
        let index = buildIndex(
            catalog: catalog,
            scope: nil,
            usageRecency: recency,
            presenter: presenter,
            aliases: aliases
        )
        let titles = currentTitles ?? displayTitles(for: catalog, presenter: presenter)
        prewarmedIndexCache = PrewarmedIndexCache(
            catalogIDs: catalogIDs,
            catalogFingerprint: fingerprint,
            usageRecency: recency,
            aliases: aliases,
            displayTitles: titles,
            index: index
        )
        return index
    }

    public init(
        catalog: [any Action],
        context: ActionContext,
        resultsAbove: Bool = false,
        presenter: any ActionPresenting = ActionCustomizationManager.shared,
        modeStore: PopupModeStore = PopupModeStore(),
        scope: SearchScope? = nil,
        scale: CGFloat = 1.0,
        usageRecency: [String: Int] = [:],
        onResult: @escaping @MainActor (ActionResult) -> Void,
        onExit: @escaping @MainActor () -> Void,
        onDrag: @escaping @MainActor (ResultCardDragPhase) -> Void = { _ in },
        onExitScope: @escaping @MainActor () -> Void = {},
        onRunAI: @escaping @MainActor (String) -> Void = { _ in },
        onRunAIPrompt: @escaping @MainActor (String, Bool, Bool) -> Void = { _, _, _ in },
        onSaveAIPrompt: @escaping @MainActor (String, Bool) -> Void = { _, _ in },
        aiEnabled: Bool = AIServiceManager.shared.isAIEnabled,
        onActionPerformed: (@MainActor (String) -> Void)? = nil,
        onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)? = nil,
        onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)? = nil,
        onClickIntent: @escaping @MainActor () -> ActionResultDelivery.ClickIntent = { .primary }
    ) {
        self.catalog = catalog
        self.context = context
        self.resultsAbove = resultsAbove
        self.presenter = presenter
        self._modeStore = ObservedObject(wrappedValue: modeStore)
        self.scope = scope
        self.scale = scale
        self.usageRecency = usageRecency
        self.onResult = onResult
        self.onExit = onExit
        self.onDrag = onDrag
        self.onExitScope = onExitScope
        self.onRunAI = onRunAI
        self.onRunAIPrompt = onRunAIPrompt
        self.onSaveAIPrompt = onSaveAIPrompt
        self.isAIEnabled = aiEnabled
        self.onActionPerformed = onActionPerformed
        self.onWillPerformAction = onWillPerformAction
        self.onRunLoadingAction = onRunLoadingAction
        self.onClickIntent = onClickIntent
        _activeSelectionContext = State(initialValue: context.selection)
        // Index once at entry; reuse a prewarmed index when the catalog content, recency, aliases and display titles still match.
        let initialIndex: [ActionSearchIndex]
        let aliases = ActionBindingStore.shared.aliases
        let catalogIDs = catalog.map(\.id)
        if scope == nil,
           let prewarmed = Self.prewarmedIndexCache,
           prewarmed.catalogIDs == catalogIDs,
           prewarmed.catalogFingerprint == Self.catalogFingerprint(for: catalog),
           prewarmed.usageRecency == usageRecency,
           prewarmed.aliases == aliases,
           prewarmed.displayTitles == Self.displayTitles(for: catalog, presenter: presenter) {
            initialIndex = prewarmed.index
        } else {
            initialIndex = Self.buildIndex(
                catalog: catalog,
                scope: scope,
                usageRecency: usageRecency,
                presenter: presenter,
                aliases: aliases
            )
        }
        _searchIndex = State(initialValue: initialIndex)
        _results = State(initialValue: initialIndex)
        _naturalRowWidth = State(initialValue: Self.measuredRowWidth(for: initialIndex, scale: scale))
        let initialSuggestions = scope == nil
            ? Self.suggestionsCount(
                in: initialIndex,
                enabled: DefaultSettingsStore.shared.get(.contextualActionsEnabled),
                disabledIDs: DefaultSettingsStore.shared.get(.disabledContextualActionIDs)
            )
            : 0
        _resultsCardHeight = State(initialValue: Self.resultsCardHeight(
            forRows: initialIndex.count,
            suggestionsCount: initialSuggestions,
            scale: scale
        ))
    }

    private var searchPaletteGlassTint: Color {
        colorScheme == .dark ? Color.black.opacity(0.18) : Color.white.opacity(0.24)
    }

    private var usesUnifiedSwiftUIGlass: Bool {
        if #available(macOS 26.0, *) {
            return effectiveTheme == "glass" && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        }
        return false
    }

    @ViewBuilder
    private func paletteCardChrome<Content: View>(_ card: Content, cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *), usesUnifiedSwiftUIGlass {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            card
                .clipShape(shape)
                .glassEffect(.regular.tint(searchPaletteGlassTint), in: shape)
                .overlay(
                    NativeGlassBorder(
                        cornerRadius: cornerRadius,
                        colorScheme: colorScheme,
                        sideHighlightOpacity: colorScheme == .dark ? 0.58 : 0.82
                    )
                )
        } else {
            card.popupCardChrome(cornerRadius: cornerRadius, effectiveTheme: effectiveTheme, colorScheme: colorScheme)
        }
    }

    @ViewBuilder
    private var paletteStack: some View {
        let cards = VStack(spacing: islandGap) {
            paletteCardChrome(
                searchFieldRow.frame(width: cardWidth, height: headerHeight),
                cornerRadius: headerCornerRadius
            )

            paletteCardChrome(
                resultsList.frame(width: cardWidth, height: resultsCardHeight),
                cornerRadius: cardCornerRadius
            )
        }

        if #available(macOS 26.0, *), usesUnifiedSwiftUIGlass {
            GlassEffectContainer(spacing: 0) {
                cards
            }
        } else {
            cards
        }
    }

    public var body: some View {
        paletteStack
        .background(CommandDigitCatcher { row in runRow(at: row - 1) })
        .onPreferenceChange(SearchHoverFramePreferenceKey.self) { frames in
            MainActor.assumeIsolated {
                hoverFrames = frames
                updateHoveredTarget(for: hoverState.location)
            }
        }
        .onReceive(hoverState.$location) { location in
            updateHoveredTarget(for: location)
        }
        .onChange(of: query) { _, newValue in
            results = ActionSearch.search(newValue, in: searchIndex)
            naturalRowWidth = Self.measuredRowWidth(for: results, scale: scale)
            selectedIndex = 0
        }
        .onChange(of: scope?.parent.id) { _, _ in
            rebuildSearchIndex()
        }
        .onAppear {
            isFocused = true
            isCommandPressed = NSEvent.modifierFlags.contains(.command)
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                let pressed = event.modifierFlags.contains(.command)
                if isCommandPressed != pressed { isCommandPressed = pressed }
                return event
            }
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
                let pressed = event.modifierFlags.contains(.command)
                if isCommandPressed != pressed { isCommandPressed = pressed }
            }
        }
        .onDisappear {
            if isDraggingSearch || hoveredTarget == .dragHandle {
                hoverState.hoverCursor = .arrow
                NSCursor.arrow.set()
            }
            if let local = localFlagsMonitor {
                NSEvent.removeMonitor(local)
                localFlagsMonitor = nil
            }
            if let global = globalFlagsMonitor {
                NSEvent.removeMonitor(global)
                globalFlagsMonitor = nil
            }
        }
    }



    private var selectionHighlightFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.11)
    }

    private var selectionHighlightBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
    }

    private var hoverHighlightFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
    }

    private var hoverHighlightBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03)
    }

    private func handleRowClick(at index: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let clickCount = NSApplication.shared.currentEvent?.clickCount ?? 1
        let isDoubleClick = clickCount >= 2
            || (lastClickedRowIndex == index && (now - lastClickTimestamp) < NSEvent.doubleClickInterval)

        selectedIndex = index
        lastClickedRowIndex = index
        lastClickTimestamp = now

        if isDoubleClick {
            runSelected(replace: NSEvent.modifierFlags.contains(.shift))
        }
    }

    private var activeActionContext: ActionContext {
        ActionContext(
            selection: activeSelectionContext,
            modifiers: context.modifiers,
            isSecondaryClick: context.isSecondaryClick,
            match: context.match,
            visibilityMemo: context.visibilityMemo
        )
    }

    private var activeContextTitle: String {
        if activeSelectionContext.source == .ocr {
            return String(localized: "OCR")
        } else if activeSelectionContext.isClipboardFallback {
            return String(localized: "Clipboard")
        } else {
            return String(localized: "Selection")
        }
    }

    @ViewBuilder
    private var activeSourceIcon: some View {
        if activeSelectionContext.source == .ocr {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 12 * textScale, weight: .medium))
        } else if activeSelectionContext.isClipboardFallback {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 11 * textScale, weight: .medium))
        } else {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 14 * textScale, height: 14 * textScale)
        }
    }

    private var sourceIndicator: some View {
        activeSourceIcon
            .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.82))
            .frame(width: 24 * windowScale, height: 24 * windowScale)
            .help(activeContextTitle)
            .accessibilityElement()
            .accessibilityLabel(activeContextTitle)
    }

    private var searchFieldRow: some View {
        let placeholderText = scope == nil
            ? String(localized: "Search all actions…")
            : String(localized: "Search within \(scope?.parent.displayTitle(using: presenter) ?? "")…")

        return HStack(spacing: 12 * windowScale) {
            searchIcon
                .frame(width: 20 * windowScale, height: headerHeight - 4 * windowScale, alignment: .center)
                .contentShape(Rectangle())
                .gesture(searchHeaderDragGesture)
                .searchHoverTarget(.dragHandle)
                .onHover { hovering in
                    useLocalHoverFallback(for: .dragHandle, isHovering: hovering)
                }
                .help(String(localized: "Drag to move"))

            TextField(
                "",
                text: $query,
                prompt: Text(placeholderText)
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.72))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14 * textScale, weight: .regular))
            .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
            .focused($isFocused)
            // Tab is reserved for a future palette action; consume it so it cannot move focus.
            .onKeyPress(.tab) { .handled }
            .onSubmit { runSelected(replace: NSEvent.modifierFlags.contains(.shift)) }
            .onKeyPress { press in
                if press.key == .escape {
                    exitSearch()
                    return .handled
                }
                if press.key == .return {
                    runSelected(replace: press.modifiers.contains(.shift))
                    return .handled
                }
                if press.key == .upArrow {
                    moveSelection(by: -1)
                    return .handled
                }
                if press.key == .downArrow {
                    moveSelection(by: 1)
                    return .handled
                }
                return .ignored
            }

            Spacer(minLength: 4)

            sourceIndicator
        }
        .padding(.horizontal, 15 * windowScale)
        .frame(height: headerHeight)
        .shadow(
            color: effectiveTheme == "glass"
                ? (colorScheme == .dark ? Color.black : Color.white).opacity(0.25)
                : .clear,
            radius: 1.5,
            x: 0,
            y: 0.5
        )
        .overlay {
            VStack(spacing: 0) {
                searchHeaderDragStrip
                Spacer(minLength: 0)
                searchHeaderDragStrip
            }
        }
        .searchHoverTarget(.searchBar)
        .onHover { hovering in
            useLocalHoverFallback(for: .searchBar, isHovering: hovering)
        }
    }

    private var searchHeaderDragStrip: some View {
        Color.clear
            .frame(height: 8)
            .contentShape(Rectangle())
            .gesture(searchHeaderDragGesture)
    }

    private var searchHeaderDragGesture: some SwiftUI.Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                if !isDraggingSearch {
                    isDraggingSearch = true
                    updateDragCursor()
                    onDrag(.began)
                }
                onDrag(.changed)
            }
            .onEnded { _ in
                guard isDraggingSearch else { return }
                isDraggingSearch = false
                onDrag(.ended)
                updateDragCursor()
            }
    }

    private func exitSearch() {
        if scope != nil { onExitScope() } else { onExit() }
    }

    /// True while the header reads as a grab handle: hovered, or actively being dragged.
    private var isDragHandleActive: Bool {
        isDraggingSearch || hoveredTarget == .dragHandle
    }

    /// The left icon doubles as the palette's drag handle: the magnifier (or scope icon) at rest,
    /// a grip on hover or during a drag, paired with the open/closed hand cursor.
    private var searchIcon: some View {
        ZStack {
            restSearchIcon
                .opacity(isDragHandleActive ? 0 : 1)
            DragGripGlyph(tint: PopupThemeModel.restForeground(for: effectiveTheme))
                .opacity(isDragHandleActive ? 1 : 0)
        }
        .animation(.easeInOut(duration: Self.dragHandleCrossFadeDuration), value: isDragHandleActive)
    }

    private var restSearchIcon: some View {
        if let parent = scope?.parent {
            return AnyView(actionIcon(parent).foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.82)))
        } else {
            return AnyView(
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14 * textScale, weight: .medium))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.82))
            )
        }
    }

    private func actionIcon(_ action: any Action) -> some View {
        ActionIconView(icon: rowIcon(for: action), size: 16 * textScale)
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    if results.isEmpty, promptRows.isEmpty {
                        VStack {
                            Spacer()
                            VStack(spacing: 4 * windowScale) {
                                Text(query.isEmpty ? String(localized: "No matching actions") : String(localized: "No matches for “\(query)”"))
                                    .font(.system(size: 13 * textScale))
                                    .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                                Text("Press esc to go back")
                                    .font(.system(size: 11 * textScale))
                                    .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme).opacity(0.7))
                            }
                            Spacer()
                        }
                        .accessibilityElement(children: .combine)
                        .frame(maxWidth: .infinity, minHeight: max(0, resultsCardHeight - footerHeight - 16 * windowScale))
                        .padding(.vertical, 4 * windowScale)
                    } else {
                        let suggestionsCount = visibleSuggestionsCount
                        LazyVStack(spacing: Self.rowSpacing * windowScale) {
                            if suggestionsCount > 0 {
                                sectionHeader("Suggestions")
                                ForEach(Array(results.prefix(suggestionsCount).enumerated()), id: \.element.id) { index, item in
                                    resultRow(item: item, index: index)
                                        .id(item.id)
                                }
                            }
                            if suggestionsCount < results.count {
                                sectionHeader("Actions")
                                ForEach(Array(results.dropFirst(suggestionsCount).enumerated()), id: \.element.id) { offset, item in
                                    resultRow(item: item, index: suggestionsCount + offset)
                                        .id(item.id)
                                }
                            }
                            // AI rows follow the results (Ask + Save, or Save after recent-prompt matches).
                            ForEach(Array(promptRows.enumerated()), id: \.element) { offset, row in
                                promptRow(row, index: results.count + offset)
                            }
                        }
                        .padding(.horizontal, 5 * windowScale)
                        .padding(.top, topPadding)
                        .padding(.bottom, 4 * windowScale)
                    }
                }
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, footerHeight, for: .scrollContent)
                .contentMargins(.bottom, footerHeight, for: .scrollIndicators)
                .popupVerticalDissolve(bottomHeight: footerHeight + 2 * windowScale)

                bottomBarRow
            }
            .frame(height: resultsCardHeight)
            .onChange(of: selectedIndex) { _, newValue in
                guard scrollSelectionOnKeyboard else { return }
                scrollSelectionOnKeyboard = false
                guard newValue < results.count else { return }
                proxy.scrollTo(results[newValue].id)
            }
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11 * textScale, weight: .semibold))
            .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme).opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10 * windowScale)
            .frame(height: sectionHeaderHeight, alignment: .bottomLeading)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func resultRow(item: ActionSearchIndex, index: Int) -> some View {
        let isSelected = index == selectedIndex
        let isHovered = hoveredTarget == .row(index)
        let rowShape = RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)

        Button {
            handleRowClick(at: index)
        } label: {
            HStack(spacing: 12 * windowScale) {
                iconView(for: rowIcon(for: item.action))
                    .font(.system(size: 13 * textScale, weight: .regular))
                    .frame(width: 20 * windowScale, alignment: .center)
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))

                Text(item.title)
                    .font(.system(size: 13 * textScale, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))

                Spacer(minLength: 8 * windowScale)

                if let badge = badgeText(for: item.action) {
                    Text(badge)
                        .font(.system(size: 10 * textScale, weight: .medium))
                        .foregroundColor(
                            (isSelected || isHovered)
                                ? PopupThemeModel.restForeground(for: effectiveTheme)
                                : PopupThemeModel.restSecondary(for: effectiveTheme)
                        )
                }

                if item.action.chrome.isInlineResult,
                   let result = modeStore.inlineResults[item.action.id],
                   (!isCommandPressed || item.action.chrome.displayOnly) {
                    InlineResultLabel(
                        value: result,
                        surface: .search,
                        scale: textScale,
                        foreground: (isSelected || isHovered)
                            ? PopupThemeModel.restForeground(for: effectiveTheme)
                            : PopupThemeModel.restSecondary(for: effectiveTheme)
                    )
                    .helpIfPresent(item.action.chrome.displayOnly ? result.rawValue : nil)
                    .transition(.opacity)
                } else if isCommandPressed,
                          let shortcut = Self.shortcutHint(forRow: index, action: item.action) {
                    Text(shortcut)
                        .font(.system(size: 11 * textScale, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(
                            (isSelected || isHovered)
                                ? PopupThemeModel.restForeground(for: effectiveTheme)
                                : PopupThemeModel.restSecondary(for: effectiveTheme)
                        )
                        .padding(.horizontal, 5 * windowScale)
                        .padding(.vertical, 2 * windowScale)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                            in: RoundedRectangle(cornerRadius: 4 * windowScale, style: .continuous)
                        )
                        .transition(.opacity)
                        .accessibilityLabel("Command \(index + 1)")
                }
            }
            .padding(.horizontal, 10 * windowScale)
            .frame(height: rowHeight)
            .animation(.easeInOut(duration: PopupMetrics.inlineCrossFadeDuration), value: isCommandPressed)
            .background(
                Group {
                    if isSelected {
                        rowShape
                            .fill(isSelected && isHovered
                                ? Color.primary.opacity(colorScheme == .dark ? 0.19 : 0.13)
                                : selectionHighlightFill)
                            .overlay(
                                rowShape.stroke(selectionHighlightBorder, lineWidth: 0.5)
                            )
                    } else if isHovered {
                        rowShape
                            .fill(hoverHighlightFill)
                            .overlay(
                                rowShape.stroke(hoverHighlightBorder, lineWidth: 0.5)
                            )
                    } else {
                        Color.clear
                    }
                }
            )
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .accessibilityValue(accessibilityValue(for: item.action))
        .searchHoverTarget(.row(index))
        .onHover { hovering in
            useLocalHoverFallback(for: .row(index), isHovering: hovering)
        }
    }

    /// One AI fallback row, drawn with the result-row chrome so it reads as one more runnable item.
    @ViewBuilder
    private func promptRow(_ row: PaletteAIPromptRow, index: Int) -> some View {
        let isSelected = index == selectedIndex
        let isHovered = hoveredTarget == .row(index)
        let rowShape = RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
        let foreground = PopupThemeModel.restForeground(for: effectiveTheme)
        let title = PaletteAIPrompt.rowTitle(row, query: query)

        Button {
            handleRowClick(at: index)
        } label: {
            HStack(spacing: 12 * windowScale) {
                Image(systemName: PaletteAIPrompt.rowSymbol(row))
                    .font(.system(size: 13 * textScale, weight: .regular))
                    .frame(width: 20 * windowScale, alignment: .center)
                    .foregroundColor(foreground)

                Text(title)
                    .font(.system(size: 13 * textScale, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundColor(foreground)

                Spacer(minLength: 8 * windowScale)

                if isCommandPressed, let shortcut = Self.shortcutHint(forRow: index) {
                    Text(shortcut)
                        .font(.system(size: 11 * textScale, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(
                            (isSelected || isHovered)
                                ? PopupThemeModel.restForeground(for: effectiveTheme)
                                : PopupThemeModel.restSecondary(for: effectiveTheme)
                        )
                        .padding(.horizontal, 5 * windowScale)
                        .padding(.vertical, 2 * windowScale)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                            in: RoundedRectangle(cornerRadius: 4 * windowScale, style: .continuous)
                        )
                        .transition(.opacity)
                        .accessibilityLabel("Command \(index + 1)")
                }
            }
            .padding(.horizontal, 10 * windowScale)
            .frame(height: rowHeight)
            .animation(.easeInOut(duration: PopupMetrics.inlineCrossFadeDuration), value: isCommandPressed)
            .background(
                Group {
                    if isSelected {
                        rowShape
                            .fill(isSelected && isHovered
                                ? Color.primary.opacity(colorScheme == .dark ? 0.19 : 0.13)
                                : selectionHighlightFill)
                            .overlay(rowShape.stroke(selectionHighlightBorder, lineWidth: 0.5))
                    } else if isHovered {
                        rowShape
                            .fill(hoverHighlightFill)
                            .overlay(rowShape.stroke(hoverHighlightBorder, lineWidth: 0.5))
                    } else {
                        Color.clear
                    }
                }
            )
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .searchHoverTarget(.row(index))
        .onHover { hovering in
            useLocalHoverFallback(for: .row(index), isHovering: hovering)
        }
    }

    private var isSelectedAI: Bool {
        if selectedIndex >= results.count {
            return true
        }
        guard results.indices.contains(selectedIndex) else { return false }
        return ActionIdentity.isAIPreset(results[selectedIndex].action)
    }

    private var selectedAction: (any Action)? {
        guard selectedIndex < results.count, results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex].action
    }

    private var selectedIsDisplayOnly: Bool {
        selectedAction?.chrome.displayOnly == true
    }

    private var selectedIsColor: Bool {
        guard let selectedAction else { return false }
        if case .color = modeStore.inlineResults[selectedAction.id] { return true }
        return selectedAction.chrome.outputKind == .color
    }

    private func accessibilityValue(for action: any Action) -> String {
        guard let value = modeStore.inlineResults[action.id] else { return "" }
        return InlineResultLayout.accessibilityValue(for: value)
    }

    /// The plain, borderless bottom bar matching the top search field.
    private var bottomBarRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 8)

            footerActionButtons
                .padding(.trailing, 8 * windowScale)
                .offset(y: -2 * windowScale)
        }
        .frame(height: footerHeight)
        .searchHoverTarget(.bottomDock)
        .onHover { hovering in
            useLocalHoverFallback(for: .bottomDock, isHovering: hovering)
        }
    }

    @ViewBuilder
    private var footerActionButtons: some View {
        if rowCount > 0 {
            if selectedIsDisplayOnly {
                informationalFooter
            } else {
                HStack(spacing: 4) {
                    footerButton(
                        title: isSelectedAI
                            ? PaletteAIPrompt.secondaryActionTitle(canPaste: modeStore.canPaste)
                            : "",
                        shortcut: "⇧⏎",
                        id: .paste,
                        isAccent: false
                    ) {
                        runSelected(replace: true)
                    }

                    footerButton(
                        title: isSelectedAI
                            ? PaletteAIPrompt.primaryActionTitle()
                            : (selectedIsColor ? String(localized: "Show") : String(localized: "Run")),
                        shortcut: "⏎",
                        id: .run,
                        isAccent: true
                    ) {
                        runSelected(replace: false)
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: isSelectedAI)
            }
        }
    }

    /// Display-only rows replace execution controls with noninteractive full-value detail.
    @ViewBuilder
    private var informationalFooter: some View {
        if let selectedAction, let value = modeStore.inlineResults[selectedAction.id] {
            ScrollView(.vertical) {
                Text(value.rawValue)
                    .font(.system(size: 11 * textScale, weight: .regular))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
                .frame(maxWidth: .infinity, maxHeight: footerHeight)
                .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                .help(value.rawValue)
                .accessibilityLabel(
                    InlineResultLayout.accessibilityLabel(
                        title: selectedAction.displayTitle(using: ActionCustomizationManager.shared),
                        value: value,
                        displayOnly: true
                    )
                )
        }
    }

    @ViewBuilder
    private func footerButton(
        title: String,
        shortcut: String,
        id: FooterButton,
        isAccent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4 * windowScale) {
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 11.5 * textScale, weight: isAccent ? .semibold : .medium))
                        .foregroundColor(isAccent ? .white : PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85))
                }
                Text(shortcut)
                    .font(.system(size: 11 * textScale, weight: .semibold, design: .rounded))
                    .foregroundColor(isAccent ? .white.opacity(0.95) : PopupThemeModel.restSecondary(for: effectiveTheme))
            }
            .padding(.horizontal, (title.isEmpty ? 8 : 12) * windowScale)
            .padding(.vertical, 5 * windowScale)
            .popupFooterButtonChrome(
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                isHovered: hoveredFooterButton == id,
                tint: isAccent ? .accentColor : nil
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            hoveredFooterButton = isHovering ? id : nil
        }
    }

    private func moveSelection(by delta: Int) {
        guard rowCount > 0 else { return }
        let newIndex = min(max(selectedIndex + delta, 0), rowCount - 1)
        guard newIndex != selectedIndex else { return }
        scrollSelectionOnKeyboard = true
        selectedIndex = newIndex
    }

    /// Rows past the ninth have no shortcut; ⌘0 is unhandled.
    static let maxShortcutRows = 9

    /// The 1-based row a ⌘-digit event points at, or nil. Only plain Command counts; ⌥/⇧/⌃ combos belong to others.
    static func commandDigitRow(for event: NSEvent, layout: KeyboardCommandLayout? = nil) -> Int? {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .function, .numericPad, .help])
        guard modifiers == .command else { return nil }
        guard let digit = PopupKeyboardDigitResolver.digit(for: event, layout: layout),
              (1...maxShortcutRows).contains(digit) else { return nil }
        return digit
    }

    /// The shortcut label for a row, or nil past the ninth.
    static func shortcutHint(forRow index: Int) -> String? {
        guard index >= 0, index < maxShortcutRows else { return nil }
        return "⌘\(index + 1)"
    }

    /// Display-only rows keep their position in the digit map but advertise no execution shortcut.
    static func shortcutHint(forRow index: Int, action: any Action) -> String? {
        guard !action.chrome.displayOnly else { return nil }
        return shortcutHint(forRow: index)
    }

    /// Returns false when there is no such row, so the keystroke falls through to the field instead of being swallowed.
    private func runRow(at index: Int) -> Bool {
        guard index >= 0, index < Self.maxShortcutRows, index < rowCount else { return false }
        selectedIndex = index
        runSelected(replace: false)
        return true
    }

    /// `replace` matters only for AI rows: false shows the result card first, true (⇧⏎) pastes over the selection.
    private func runSelected(replace: Bool) {
        if selectedIndex >= results.count {
            // The AI rows: the typed query is the instruction.
            let offset = selectedIndex - results.count
            guard promptRows.indices.contains(offset) else { return }
            let instruction = PaletteAIPrompt.instruction(from: query)
            switch promptRows[offset] {
            case .apply: onRunAIPrompt(instruction, replace, true)
            case .ask: onRunAIPrompt(instruction, replace, false)
            case .save: onSaveAIPrompt(instruction, replace)
            }
            return
        }
        guard results.indices.contains(selectedIndex) else { return }
        let action = results[selectedIndex].action
        let activeContext = activeActionContext
        // Display-only rows stay selectable for inspection, but activation does nothing at all.
        guard !action.chrome.displayOnly else { return }
        guard action.isEnabled(for: activeContext) else { return }
        // Resolve the intent once so the perform context and delivery snapshot agree; ⇧⏎ never reaches the mouse monitor.
        let clickIntent: ActionResultDelivery.ClickIntent = replace ? .secondary : onClickIntent()
        // AI presets render in the popup's AI card, so route them there instead of `perform`.
        if ActionIdentity.isAIPreset(action) {
            onRunAI(action.id)
            return
        }
        if action.chrome.showsLoading {
            if let onRunLoadingAction {
                onRunLoadingAction(action, clickIntent)
                return
            }
            // No loading callback wired up (e.g. a preview): fall through to the inline perform path.
        }
        guard onWillPerformAction?(action, clickIntent) ?? true else { return }
        onActionPerformed?(action.id)
        if action.chrome.isInlineResult {
            if let result = modeStore.inlineResults[action.id] {
                onResult(result.inlineActionResult)
                return
            }
            // Reuse/join the bounded evaluation, never the unrestricted perform path.
            Task { @MainActor in
                if let result = await InlineResultActivation.invoke(
                    action: action,
                    context: activeContext
                ) {
                    onResult(result)
                }
            }
            return
        }
        Task { @MainActor in
            do {
                // Thread the visibility match into the perform context so placeholders see the match that enabled the row.
                let match = action.matchInfo(for: activeContext)
                let performContext = ActionContext(
                    selection: activeContext.selection,
                    modifiers: activeContext.modifiers,
                    isSecondaryClick: clickIntent == .secondary,
                    match: match,
                    visibilityMemo: activeContext.visibilityMemo
                )
                let result = try await action.perform(performContext)
                onResult(result)
            } catch {
                onResult(.toast(StatusFeedback(error: error)))
            }
        }
    }

    /// Indexes the candidates once per palette entry; re-runs only when catalog or scope inputs change.
    static func buildIndex(
        catalog: [any Action],
        scope: SearchScope?,
        usageRecency: [String: Int],
        presenter: any ActionPresenting,
        aliases: [String: String] = ActionBindingStore.shared.aliases
    ) -> [ActionSearchIndex] {
        let candidates = scope?.children ?? catalog
        // Unscoped palettes list leaf actions only: group rows would perform `.none`. Their children are indexed
        // directly, with the group name folded into their keywords.
        let containerIDs = scope == nil
            ? Set(catalog.filter { $0.chrome.popupBehavior == .showSubActions }.map(\.id))
            : []
        let groupKeywordsByChildID = groupKeywordsByChildID(in: catalog, candidates: candidates)
        return candidates
            .filter { !containerIDs.contains($0.id) }
            .map { action in
                ActionSearchIndex(
                    id: action.id,
                    title: action.displayTitle(using: presenter),
                    keywords: Self.searchKeywords(for: action, groupKeywords: groupKeywordsByChildID[action.id] ?? []),
                    action: action,
                    usageRecency: usageRecency[action.id] ?? 0,
                    alias: aliases[action.id] ?? ""
                )
            }
    }

    /// Resolves each container group once and fans its searchable terms out to its children.
    private static func groupKeywordsByChildID(
        in catalog: [any Action],
        candidates: [any Action]
    ) -> [String: [String]] {
        var keywordsByChildID: [String: [String]] = [:]
        for group in catalog where group.chrome.popupBehavior == .showSubActions {
            var groupParts = [group.title]
            groupParts.append(contentsOf: group.keywords)
            groupParts.append(contentsOf: ActionSearchKeywords.keywords(for: group.id, actionTitle: group.title))
            if case .extensionPkg(let packageName) = group.chrome.badge {
                groupParts.append(packageName)
            }

            if let provider = group as? any SubActionProviding {
                var seenChildren: Set<String> = []
                for child in provider.subActions(in: catalog)
                where child.id != group.id && seenChildren.insert(child.id).inserted {
                    keywordsByChildID[child.id, default: []].append(contentsOf: groupParts)
                }
            } else {
                let prefix = group.id + "."
                for candidate in candidates
                where candidate.id != group.id && candidate.id.hasPrefix(prefix) {
                    keywordsByChildID[candidate.id, default: []].append(contentsOf: groupParts)
                }
            }
        }
        return keywordsByChildID
    }

    /// Defensive guard for scope changes while `.search` stays mounted; normally the view is recreated per entry.
    private func rebuildSearchIndex() {
        let index = Self.buildIndex(catalog: catalog, scope: scope, usageRecency: usageRecency, presenter: presenter)
        searchIndex = index
        results = ActionSearch.search(query, in: index)
        naturalRowWidth = Self.measuredRowWidth(for: results, scale: scale)
        selectedIndex = 0
    }

    private static func searchKeywords(for action: any Action, groupKeywords: [String]) -> String {
        var parts = [action.title]
        if let packageID = ActionIdentity.extensionPackageID(of: action) {
            parts.append(packageID)
        }
        if case .extensionPkg(let packageID) = action.chrome.badge {
            parts.append(packageID)
        }
        parts.append(contentsOf: action.keywords)
        // Multi-lingual search synonyms dictionary (EN, ZH-Hans, ZH-Hant, FR, JA)
        parts.append(contentsOf: ActionSearchKeywords.keywords(for: action.id, actionTitle: action.title))
        parts.append(contentsOf: groupKeywords)
        return parts.joined(separator: " ")
    }

    // Rows are [icon | text], so use the table presentation icon, even when the bar shows the title as text.
    private func rowIcon(for action: any Action) -> ActionIcon {
        presenter.tableIcon(for: action)
    }

    private func iconView(for icon: ActionIcon) -> some View {
        ActionIconView(icon: icon, size: 14)
    }

    private func badgeText(for action: any Action) -> String? {
        switch action.chrome.badge {
        case .script: return "script"
        case .url: return "url"
        case .custom: return nil
        case .extensionPkg: return nil
        case .none:
            if ActionIdentity.isExtension(action) { return "extension" }
            return nil
        }
    }

    // MARK: - Hover (same location-based mechanism as the bar)

    /// Hit-tests the shared mouse location against row frames. Hovering the search or bottom bar never changes selection.
    private func updateHoveredTarget(for location: CGPoint?) {
        let target: SearchHoverTarget?
        if let point = location {
            // The grip sits inside the header frame, so it must win the hit-test.
            if let handle = hoverFrames[.dragHandle], handle.contains(point) {
                target = .dragHandle
            } else if let header = hoverFrames[.searchBar], header.contains(point) {
                target = .searchBar
            } else if let dock = hoverFrames[.bottomDock], dock.contains(point) {
                target = .bottomDock
            } else {
                target = hoverFrames.first(where: { key, frame in
                    switch key {
                    case .row:
                        return frame.contains(point)
                    default:
                        return false
                    }
                })?.key
            }
        } else {
            target = nil
        }

        guard target != hoveredTarget else { return }
        let leftDragHandle = hoveredTarget == .dragHandle
        hoveredTarget = target
        // Only touch the cursor when the grip is involved: other surfaces (the resize grip) set their own.
        if leftDragHandle || target == .dragHandle || isDraggingSearch {
            updateDragCursor()
        }
    }

    /// Published to the hover state, which `PopupWindowController.updatePopupHover` applies once per move.
    /// Setting it directly too keeps the cursor correct on the transition event.
    private func updateDragCursor() {
        let cursor: NSCursor
        if isDraggingSearch {
            cursor = .closedHand
        } else if hoveredTarget == .dragHandle {
            cursor = .openHand
        } else {
            cursor = .arrow
        }
        hoverState.hoverCursor = cursor
        cursor.set()
    }

    /// `.onHover` fallback, used only when the AX global mouse monitor is unavailable.
    private func useLocalHoverFallback(for target: SearchHoverTarget, isHovering: Bool) {
        guard !hoverState.usesGlobalMouseMonitoring else { return }
        if isHovering {
            guard hoveredTarget != target else { return }
            hoveredTarget = target
        } else if hoveredTarget == target {
            hoveredTarget = nil
        }
        if target == .dragHandle {
            updateDragCursor()
        }
    }
}


// MARK: - Drag Handle Glyph

/// Six-dot grip drawn by hand: SF Symbols has no grip glyph, and `line.3.horizontal` reads as a menu.
private struct DragGripGlyph: View {
    let tint: Color

    private static let dotDiameter: CGFloat = 2
    private static let columnSpacing: CGFloat = 5
    private static let rowSpacing: CGFloat = 5
    private static let columns = 2
    private static let rows = 3

    var body: some View {
        Canvas { context, _ in
            for row in 0..<Self.rows {
                for column in 0..<Self.columns {
                    let rect = CGRect(
                        x: CGFloat(column) * Self.columnSpacing,
                        y: CGFloat(row) * Self.rowSpacing,
                        width: Self.dotDiameter,
                        height: Self.dotDiameter
                    )
                    context.fill(Path(ellipseIn: rect), with: .color(tint))
                }
            }
        }
        .frame(
            width: Self.dotDiameter + CGFloat(Self.columns - 1) * Self.columnSpacing,
            height: Self.dotDiameter + CGFloat(Self.rows - 1) * Self.rowSpacing
        )
        .accessibilityHidden(true)
    }
}

// MARK: - ⌘-digit Key Equivalents

/// Runs ⌘1…⌘9 rows from AppKit so the handler always sees current results (SwiftUI closures would hold stale `@State`).
/// Also answers `performKeyEquivalent` when OpenClip is active; the non-activating panel uses `PaletteRowShortcuts`.
struct CommandDigitCatcher: NSViewRepresentable {
    /// Runs the 1-based row, returning false when there is none (the event then falls through).
    let onRow: @MainActor (Int) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onRow = onRow
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onRow = onRow
    }

    final class CatcherView: NSView {
        var onRow: (@MainActor (Int) -> Bool)?

        /// Runs a 1-based row directly for the global ⌘-digit hot keys, which never arrive as key equivalents.
        @MainActor
        func run(row: Int) -> Bool {
            onRow?(row) ?? false
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard let row = PopupSearchView.commandDigitRow(for: event) else {
                return super.performKeyEquivalent(with: event)
            }
            // Claimed even with no such row: while the palette is open, ⌘1…⌘9 never reach the app underneath.
            MainActor.assumeIsolated { _ = onRow?(row) }
            return true
        }
    }
}
