// ActionSearchCatalog.swift
// OpenClip
//
// Search indexing, prewarm caching, row width measurement, and shortcut hint helpers for PopupSearchView.
import AppKit
import Core

@MainActor
enum ActionSearchCatalog {
    /// Rows past the ninth have no shortcut; ⌘0 is unhandled.
    static let maxShortcutRows = 9

    static var usesFixedPaletteWidth: Bool {
        PopupMetrics.searchPaletteMinWidth >= PopupMetrics.searchPanelContentWidth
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
    static func catalogFingerprint(for catalog: [any Action]) -> [String] {
        catalog.map { String(reflecting: $0) }
    }

    @discardableResult
    static func prewarmIndex(catalog: [any Action]) -> [ActionSearchIndex] {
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

    /// Returns the prewarmed index when the unscoped catalog content, recency, aliases and display titles still match.
    static func initialIndex(
        catalog: [any Action],
        scope: SearchScope?,
        usageRecency: [String: Int],
        presenter: any ActionPresenting,
        aliases: [String: String] = ActionBindingStore.shared.aliases
    ) -> [ActionSearchIndex] {
        let catalogIDs = catalog.map(\.id)
        if scope == nil,
           let prewarmed = prewarmedIndexCache,
           prewarmed.catalogIDs == catalogIDs,
           prewarmed.catalogFingerprint == catalogFingerprint(for: catalog),
           prewarmed.usageRecency == usageRecency,
           prewarmed.aliases == aliases,
           prewarmed.displayTitles == displayTitles(for: catalog, presenter: presenter) {
            return prewarmed.index
        }
        return buildIndex(
            catalog: catalog,
            scope: scope,
            usageRecency: usageRecency,
            presenter: presenter,
            aliases: aliases
        )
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
        let keywordsByChild = groupKeywordsByChildID(in: catalog, candidates: candidates)
        return candidates
            .filter { !containerIDs.contains($0.id) }
            .map { action in
                ActionSearchIndex(
                    id: action.id,
                    title: action.displayTitle(using: presenter),
                    keywords: searchKeywords(for: action, groupKeywords: keywordsByChild[action.id] ?? []),
                    action: action,
                    usageRecency: usageRecency[action.id] ?? 0,
                    alias: aliases[action.id] ?? ""
                )
            }
    }

    /// Resolves each container group once and fans its searchable terms out to its children.
    static func groupKeywordsByChildID(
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

    static func searchKeywords(for action: any Action, groupKeywords: [String]) -> String {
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

    static func suggestionsCount(in results: [ActionSearchIndex], enabled: Bool, disabledIDs: Set<String>) -> Int {
        guard enabled else { return 0 }
        return results.prefix { $0.action.isContextual && !disabledIDs.contains($0.id) }.count
    }

    static func contextualBoundary(in results: [ActionSearchIndex], enabled: Bool, disabledIDs: Set<String>) -> Int? {
        let count = suggestionsCount(in: results, enabled: enabled, disabledIDs: disabledIDs)
        guard count > 0, count < results.count else { return nil }
        return count
    }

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

    static func measuredRowWidth(for results: [ActionSearchIndex], scale: CGFloat) -> CGFloat {
        usesFixedPaletteWidth ? 0 : naturalRowWidth(for: results, scale: scale)
    }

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
}
