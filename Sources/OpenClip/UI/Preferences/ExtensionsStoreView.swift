// ExtensionsStoreView.swift
// OpenClip
//
// Extension store browsing view for the Actions preferences tab, plus the view model shared with onboarding.
import SwiftUI
import Core

/// Store list order. Replaced an All/Popular/New filter, which hid extensions instead of reordering them.
public enum StoreSort: String, CaseIterable, Identifiable, Sendable {
    /// The catalogue's own order, with the curated showcase on top. The default.
    case featured
    /// Kept for older callers; not offered in the Store menu.
    case name
    case downloads
    case recentlyAdded

    /// Store pages in the sort menu: All, Popular, New.
    public static let allCases: [StoreSort] = [.featured, .downloads, .recentlyAdded]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .featured: return String(localized: "All")
        case .name: return String(localized: "Name")
        case .downloads: return String(localized: "Popular")
        case .recentlyAdded: return String(localized: "New")
        }
    }

    public var symbol: String {
        switch self {
        case .featured: return "rosette"
        case .name: return "textformat"
        case .downloads: return "arrow.down.circle"
        case .recentlyAdded: return "clock"
        }
    }
}

@MainActor
public final class ExtensionsStoreViewModel: ObservableObject {
    @Published public var searchQuery: String = "" { didSet { invalidateDerivedCache() } }
    @Published public var extensions: [ExtensionItem] = [] { didSet { invalidateDerivedCache() } }
    @Published public var featuredItems: [ExtensionItem] = [] { didSet { invalidateDerivedCache() } }
    @Published public var newItems: [ExtensionItem] = [] { didSet { invalidateDerivedCache() } }
    @Published public var selectedSort: StoreSort = .featured { didSet { invalidateDerivedCache() } }
    @Published public var isLoading: Bool = false
    @Published public var currentPage: Int = 1
    @Published public var totalPages: Int = 1
    @Published public var networkError: String? = nil
    /// True when the visible catalogue came from a stale cache or an earlier load because the refresh failed.
    @Published public var isShowingStaleData: Bool = false

    /// Curated featured extensions in priority order (shared with onboarding).
    public static let curatedFeaturedIDs: [String] = [
        "com.openclip.quick-translate",   // Quick Translate
        "com.openclip.runcommand",        // Run in Terminal
        "com.openclip.copy-as-markdown",  // Copy as Markdown
        "com.openclip.shortenlink",       // Shorten Link
    ]

    /// Built-in fallbacks so the Featured showcase renders all 4 items offline or mid-pagination.
    public static let fallbackFeaturedItems: [ExtensionItem] = [
        ExtensionItem(
            id: "com.openclip.quick-translate",
            name: "Quick Translate",
            description: "Translate selected text instantly — result previewed in the popup or pasted in place.",
            author: "OpenClip Team",
            icon: "character.bubble",
            downloadCount: 307,
            downloadURL: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.openclip.quick-translate@1.0.0/QuickTranslate.openclipext.zip",
            version: "1.0.0",
            iconURL: "https://cdn.jsdelivr.net/gh/ganeshmshetty/openclip-extensions@main/published/icons/com.openclip.quick-translate.svg"
        ),
        ExtensionItem(
            id: "com.openclip.runcommand",
            name: "Run in Terminal",
            description: "Run selected text as a command in Terminal, iTerm, Warp, or Ghostty.",
            author: "OpenClip Team",
            icon: "icon.svg",
            downloadCount: 20,
            downloadURL: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.openclip.runcommand@1.0.0/RunCommand.openclipext.zip",
            version: "1.0.0",
            iconURL: "https://cdn.jsdelivr.net/gh/ganeshmshetty/openclip-extensions@main/published/icons/com.openclip.runcommand.svg"
        ),
        ExtensionItem(
            id: "com.openclip.copy-as-markdown",
            name: "Copy as Markdown",
            description: "Convert rich text, web selections, and tables into clean Markdown.",
            author: "OpenClip Team",
            icon: "icon.svg",
            downloadCount: 35,
            downloadURL: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.openclip.copy-as-markdown@1.0.0/CopyAsMarkdown.openclipext.zip",
            version: "1.0.0",
            iconURL: "https://cdn.jsdelivr.net/gh/ganeshmshetty/openclip-extensions@main/published/icons/com.openclip.copy-as-markdown.svg"
        ),
        ExtensionItem(
            id: "com.openclip.shortenlink",
            name: "Shorten Link",
            description: "Shorten the selected URL using TinyURL, is.gd, or v.gd.",
            author: "OpenClip Team",
            icon: "icon.svg",
            downloadCount: 25,
            downloadURL: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.openclip.shortenlink@1.0.0/ShortenLink.openclipext.zip",
            version: "1.0.0",
            iconURL: "https://cdn.jsdelivr.net/gh/ganeshmshetty/openclip-extensions@main/published/icons/com.openclip.shortenlink.svg"
        )
    ]

    /// Extensions recognized as recent or highlighted catalog additions.
    public static let recentNewIDs: [String] = [
        "com.openclip.render-html",
        "com.openclip.caniuse",
        "com.openclip.devdocs",
        "com.openclip.waybackmachine",
        "com.openclip.logseqcapture",
        "com.openclip.craftdocs",
        "com.openclip.fantasticalevent",
        "com.openclip.wikipedia",
        "com.openclip.applemusic",
    ]

    public func isFeatured(_ item: ExtensionItem) -> Bool {
        if !featuredItems.isEmpty {
            return featuredItems.contains(where: { $0.id.caseInsensitiveCompare(item.id) == .orderedSame })
        }
        return Self.curatedFeaturedIDs.contains(where: { $0.caseInsensitiveCompare(item.id) == .orderedSame })
    }

    public static func isFeatured(_ item: ExtensionItem) -> Bool {
        curatedFeaturedIDs.contains(where: { $0.caseInsensitiveCompare(item.id) == .orderedSame })
    }

    /// How long an extension stays "New" after first added. Mirrored on the website; keep in sync.
    public static let newWindowDays = 14

    /// Floor for the New list so it is never empty: the newest `minimumNewCount` items. Mirrored on the website.
    public static let minimumNewCount = 12

    /// True within `newWindowDays` of first being **added** (`addedAt`, not version or `publishedAt`).
    /// Snapshots without `addedAt` fall back to a `1.0.0` first-release heuristic.
    public static func isNew(_ item: ExtensionItem, now: Date = Date()) -> Bool {
        if let added = item.addedDate {
            guard let cutoff = Calendar(identifier: .gregorian).date(byAdding: .day, value: -newWindowDays, to: now) else {
                return true
            }
            return added >= cutoff
        }
        guard let v = item.version, !v.isEmpty else { return true }
        return v == "1.0.0"
    }

    /// Newest-first by first-added date (falling back to last-release), name as a stable tiebreak.
    private static func addedNewestFirst(_ a: ExtensionItem, _ b: ExtensionItem) -> Bool {
        let da = a.addedDate ?? a.publishedDate ?? .distantPast
        let db = b.addedDate ?? b.publishedDate ?? .distantPast
        if da != db { return da > db }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    /// Items added within `newWindowDays`, topped up to `minimum` with the next most recent. Pure.
    public static func newSelection(_ items: [ExtensionItem], now: Date = Date(), minimum: Int = minimumNewCount) -> [ExtensionItem] {
        let sorted = items.sorted(by: addedNewestFirst)
        let windowed = sorted.filter { isNew($0, now: now) }
        guard windowed.count < minimum else { return windowed }
        let remaining = sorted.filter { !isNew($0, now: now) }
        return windowed + remaining.prefix(minimum - windowed.count)
    }

    /// The website's New showcase: the four most recently added non-featured extensions.
    public static func newShowcase(in items: [ExtensionItem], featuredIDs: Set<String>) -> [ExtensionItem] {
        let nonFeatured = items.enumerated().filter { !featuredIDs.contains($0.element.id.lowercased()) }
        let sorted = nonFeatured.sorted { left, right in
            let leftTime = left.element.addedDate?.timeIntervalSince1970 ?? 0
            let rightTime = right.element.addedDate?.timeIntervalSince1970 ?? 0
            if leftTime != rightTime { return leftTime > rightTime }
            let versionOrder = (left.element.version ?? "").compare(
                right.element.version ?? "",
                options: [.numeric, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            if versionOrder != .orderedSame { return versionOrder == .orderedDescending }
            return left.offset < right.offset
        }
        return Array(sorted.prefix(4).map(\.element))
    }

    private struct DerivedCache {
        var featuredSection: [ExtensionItem]?
        var newDisplay: [ExtensionItem]?
        var newSection: [ExtensionItem]?
        var remainingAll: [ExtensionItem]?
        var lastRenderedID: String?
        var lastRenderedComputed = false
        var displayed: [ExtensionItem]?
        var flatDisplayed: [ExtensionItem]?
    }

    private var derived = DerivedCache()

    private func invalidateDerivedCache() {
        derived = DerivedCache()
    }

    /// Curated picks for the Featured section.
    public var featuredSectionItems: [ExtensionItem] {
        if let cached = derived.featuredSection { return cached }
        let value: [ExtensionItem]
        if !featuredItems.isEmpty {
            value = Array(featuredItems.prefix(4))
        } else {
            let byID = Dictionary(extensions.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
            let curated = Self.curatedFeaturedIDs.compactMap { byID[$0.lowercased()] }
            value = Array(curated.prefix(4))
        }
        derived.featuredSection = value
        return value
    }

    /// Full New list (with the `minimumNewCount` floor). Never empty while the catalogue has items.
    public var newDisplayItems: [ExtensionItem] {
        if let cached = derived.newDisplay { return cached }
        var seen = Set<String>()
        let pool = (newItems + extensions).filter { seen.insert($0.id.lowercased()).inserted }
        let value = Self.newSelection(pool)
        derived.newDisplay = value
        return value
    }

    /// Four showcase items: the website's four newest non-featured additions.
    public var newSectionItems: [ExtensionItem] {
        if let cached = derived.newSection { return cached }
        let value: [ExtensionItem]
        if !newItems.isEmpty {
            value = Array(newItems.prefix(4))
        } else {
            let featured = featuredItems.isEmpty
                ? extensions.filter { Self.isFeatured($0) }
                : featuredItems
            value = Self.newShowcase(in: extensions, featuredIDs: Set(featured.map { $0.id.lowercased() }))
        }
        derived.newSection = value
        return value
    }

    /// Remaining items for "All Extensions", minus those showcased above.
    public var remainingAllSectionItems: [ExtensionItem] {
        if let cached = derived.remainingAll { return cached }
        let showcased = Set(featuredSectionItems.map { $0.id.lowercased() } + newSectionItems.map { $0.id.lowercased() })
        let value = extensions.filter { !showcased.contains($0.id.lowercased()) }
        derived.remainingAll = value
        return value
    }

    /// ID of the last rendered item; triggers pagination. Falls back through empty sections.
    public var lastRenderedSectionedItemID: String? {
        if derived.lastRenderedComputed { return derived.lastRenderedID }
        let value = remainingAllSectionItems.last?.id
            ?? newSectionItems.last?.id
            ?? featuredSectionItems.last?.id
        derived.lastRenderedID = value
        derived.lastRenderedComputed = true
        return value
    }

    /// True when the given item is the final rendered item in the sectioned storefront.
    public func shouldTriggerSectionedPagination(for itemID: String) -> Bool {
        itemID == lastRenderedSectionedItemID
    }

    /// True when the given item is the final rendered item in the flat store list.
    public func shouldTriggerFlatPagination(for itemID: String) -> Bool {
        itemID == flatDisplayedExtensions.last?.id
    }

    /// Orders `items` without dropping any. Pure. `newest` is a rank: the API's "new" list, then
    /// curated recent ids, then items past their first release. Ties keep catalogue order.
    public static func sorted(
        _ items: [ExtensionItem],
        by sort: StoreSort,
        apiNewItems: [ExtensionItem] = []
    ) -> [ExtensionItem] {
        switch sort {
        case .featured:
            return items

        case .name:
            return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        case .downloads:
            return items.sorted {
                if $0.downloadCount != $1.downloadCount {
                    return $0.downloadCount > $1.downloadCount
                }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }

        case .recentlyAdded:
            var apiRank: [String: Int] = [:]
            for (index, item) in apiNewItems.enumerated() {
                apiRank[item.id.lowercased()] = index
            }
            let curated = Set(recentNewIDs.map { $0.lowercased() })

            /// Newest first by date; ranks are the fallback for snapshots without `publishedAt`.
            func rank(_ item: ExtensionItem) -> (Int, Int) {
                let id = item.id.lowercased()
                if let position = apiRank[id] { return (0, position) }
                if curated.contains(id) { return (1, 0) }
                return (isNew(item) ? 2 : 3, 0)
            }

            let dated = items.enumerated().filter { $0.element.publishedDate != nil }
            let undated = items.enumerated().filter { $0.element.publishedDate == nil }

            let newestFirst = dated.sorted { left, right in
                let leftDate = left.element.publishedDate ?? .distantPast
                let rightDate = right.element.publishedDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return left.offset < right.offset
            }
            let ranked = undated.sorted { left, right in
                let leftRank = rank(left.element)
                let rightRank = rank(right.element)
                if leftRank != rightRank { return leftRank < rightRank }
                return left.offset < right.offset
            }

            let recent = (newestFirst + ranked).map(\.element)
            return recent.filter { isNew($0) } + recent.filter { !isNew($0) }
        }
    }

    /// Requests carry a generation; results from a superseded load are discarded.
    private var generation = 0
    private let catalog: any ExtensionCatalogFetching

    public init(catalog: any ExtensionCatalogFetching = ExtensionCatalogClient.shared) {
        self.catalog = catalog
    }

    public var displayedExtensions: [ExtensionItem] {
        if let cached = derived.displayed { return cached }
        let sort: ExtensionCatalogSort?
        switch selectedSort {
        case .featured: sort = nil
        case .name: sort = .name
        case .downloads: sort = .popularity
        case .recentlyAdded: sort = .recentlyAdded
        }
        let value = ExtensionCatalogQuery.search(extensions, query: searchQuery, sort: sort)
        derived.displayed = value
        return value
    }

    /// Rows for the flat store list. New uses the New selection to match the website; searches filter locally.
    public var flatDisplayedExtensions: [ExtensionItem] {
        if let cached = derived.flatDisplayed { return cached }
        let value: [ExtensionItem]
        if selectedSort == .recentlyAdded,
           searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            value = newDisplayItems
        } else {
            value = displayedExtensions
        }
        derived.flatDisplayed = value
        return value
    }

    /// Local search only; typing never performs network work.
    public func queryDidChange() {}

    /// The whole catalogue is fetched at once, so pagination is a no-op kept for call sites.
    public func fetchNextPage(isReset: Bool = false, ignoreCache: Bool = false) async {
        guard isReset else { return }
        await loadCatalog(keepPrevious: true)
    }

    public func resetAndFetch(limit: Int = Constants.storePageLimit, keepPrevious: Bool = false, ignoreCache: Bool = false) async {
        await loadCatalog(keepPrevious: keepPrevious)
    }

    /// Loads the full catalogue from the catalog client (cached copy first, then conditional GET).
    public func loadAll(limit: Int = Constants.storeFullCatalogLimit, keepPrevious: Bool = false, ignoreCache: Bool = false) async {
        await loadCatalog(keepPrevious: keepPrevious)
    }

    /// Manual refresh: bypasses the in-memory shortcut and performs a conditional GET.
    public func refreshCatalog() async {
        await loadCatalog(keepPrevious: true)
    }

    private func loadCatalog(keepPrevious: Bool) async {
        guard !isLoading else { return }
        generation += 1
        let gen = generation
        currentPage = 1
        totalPages = 1
        isLoading = true
        if extensions.isEmpty, let cached = await catalog.cachedCatalog() {
            guard gen == generation else { return }
            apply(cached)
        }
        do {
            let result = try await catalog.fetchCatalog()
            guard gen == generation else { return }
            apply(result.value)
            networkError = nil
            isShowingStaleData = result.source == .staleCache
            isLoading = false
        } catch is CancellationError {
            guard gen == generation else { return }
            isLoading = false
        } catch {
            guard gen == generation else { return }
            Log.extensions.warning("Failed to load extension catalog: \(error.localizedDescription, privacy: .public)")
            networkError = error.localizedDescription
            if !extensions.isEmpty {
                isShowingStaleData = true
            }
            isLoading = false
        }
    }

    private func apply(_ catalog: StoreCatalog) {
        let byID = Dictionary(catalog.extensions.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let featured = catalog.featured.compactMap { id -> ExtensionItem? in
            let key = id.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return byID[key]
        }
        let featuredIDs = Set(catalog.featured.map { $0.lowercased() })
        featuredItems = featured
        newItems = Self.newShowcase(in: catalog.extensions, featuredIDs: featuredIDs)
        extensions = catalog.extensions
    }
}

private struct StoreSectionRow: Identifiable {
    let id: String
    let item: ExtensionItem

    init(section: String, item: ExtensionItem) {
        self.id = "\(section):\(item.id.lowercased())"
        self.item = item
    }
}

public struct ExtensionStoreView: View {
    @ObservedObject var viewModel: ExtensionsStoreViewModel
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var updateManager = ExtensionUpdateManager.shared
    @ObservedObject private var router = SettingsRouter.shared

    public init(viewModel: ExtensionsStoreViewModel) {
        self.viewModel = viewModel
    }

    /// Lowercased package/action IDs and their dotted prefixes, computed once per list render.
    private var installedPackageIDs: Set<String> {
        var ids = Set<String>()
        for action in coordinator.actions {
            let actionID = action.id.lowercased()
            ids.insert(actionID)
            if let packageID = ActionIdentity.extensionPackageID(of: action) {
                ids.insert(packageID.lowercased())
            }
            var prefix = ""
            for component in actionID.split(separator: ".") {
                prefix = prefix.isEmpty ? String(component) : "\(prefix).\(component)"
                ids.insert(prefix)
            }
        }
        return ids
    }

    private var updatablePackageIDs: Set<String> {
        Set(updateManager.updatablePackageIDs.map { $0.lowercased() })
    }

    private func isInstalled(_ item: ExtensionItem, in installedIDs: Set<String>) -> Bool {
        installedIDs.contains(item.id.lowercased())
    }

    private func hasUpdate(_ item: ExtensionItem, installedIDs: Set<String>, updatableIDs: Set<String>) -> Bool {
        isInstalled(item, in: installedIDs) && updatableIDs.contains(item.id.lowercased())
    }

    private var isSearching: Bool {
        !viewModel.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var body: some View {
        // No padding here: the list must reach the top edge so the system fades it under the toolbar.
        storeContent
        .task {
            if viewModel.extensions.isEmpty {
                await viewModel.loadAll(limit: Constants.storeFullCatalogLimit)
            }
        }
    }

    private var storeContent: some View {
        VStack(spacing: 0) {
            if !viewModel.extensions.isEmpty && (viewModel.isShowingStaleData || viewModel.networkError != nil) {
                staleBanner
            }
            if viewModel.extensions.isEmpty && viewModel.isLoading {
                skeletonList
            } else if viewModel.extensions.isEmpty && viewModel.networkError != nil {
                offlineStateView
            } else if viewModel.flatDisplayedExtensions.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "sparkles")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary)
                    Text(isSearching ? String(localized: "No extensions found") : String(localized: "No clips found"))
                        .font(.headline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !isSearching && viewModel.selectedSort == .featured {
                sectionedAllStoreContent
            } else {
                flatStoreContent
            }
        }
    }

    private var staleBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            Text(String(localized: "Unable to Connect to Store"))
                .font(.caption)
                .foregroundStyle(SettingsDesignTokens.secondaryText)
            Spacer(minLength: 8)
            Button(String(localized: "Try Again")) {
                Task { await viewModel.refreshCatalog() }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(viewModel.isLoading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.10))
    }

    private var offlineStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "wifi.slash")
                .font(.system(size: 40))
                .foregroundColor(.secondary.opacity(0.8))
            Text(String(localized: "Unable to Connect to Store"))
                .font(.headline)
                .foregroundColor(.primary)
            Text(String(localized: "Check your internet connection or network settings. If you are behind a corporate proxy or firewall, access to the extension store may be blocked."))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button {
                Task {
                    await viewModel.refreshCatalog()
                }
            } label: {
                Label(String(localized: "Try Again"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private var storeHeroHeader: some View {
        VStack(spacing: 10) {
            Image("StoreIcon")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .shadow(color: Color.black.opacity(0.14), radius: 5, x: 0, y: 2.5)

            VStack(spacing: 3) {
                Text(String(localized: "The Clip Store"))
                    .font(.title2.weight(.bold))
                    .foregroundStyle(SettingsDesignTokens.primaryText)
                    .multilineTextAlignment(.center)

                Text(String(localized: "Discover and install extensions for OpenClip"))
                    .font(.subheadline)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .multilineTextAlignment(.center)

                if viewModel.extensions.count > 0 {
                    Text("\(viewModel.extensions.count) extensions")
                        .font(.caption)
                        .foregroundStyle(SettingsDesignTokens.secondaryText.opacity(0.75))
                        .multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 10)
    }

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.headline)
            if let count {
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private var sectionedAllStoreContent: some View {
        let installedIDs = installedPackageIDs
        let updatableIDs = updatablePackageIDs
        return ScrollView {
            LazyVStack(spacing: 0) {
                storeHeroHeader

                if !viewModel.featuredSectionItems.isEmpty {
                    sectionHeader(String(localized: "Featured"))
                    ForEach(Array(viewModel.featuredSectionItems.enumerated()), id: \.element.id) { index, ext in
                        if index > 0 {
                            rowDivider
                        }
                        storeRow(ext, installedIDs: installedIDs, updatableIDs: updatableIDs)
                    }
                }

                if !viewModel.newSectionItems.isEmpty {
                    sectionHeader(String(localized: "New"))
                    // New may repeat a Featured item; namespace row IDs so SwiftUI doesn't drop the duplicate.
                    let newItems = viewModel.newSectionItems
                    ForEach(newItems.map { StoreSectionRow(section: "new", item: $0) }) { row in
                        let ext = row.item
                        let index = newItems.firstIndex { $0.id == ext.id } ?? 0
                        if index > 0 {
                            rowDivider
                        }
                        storeRow(ext, installedIDs: installedIDs, updatableIDs: updatableIDs)
                    }
                }

                if !viewModel.remainingAllSectionItems.isEmpty {
                    let remaining = viewModel.remainingAllSectionItems
                    sectionHeader(
                        String(localized: "All Extensions"),
                        count: remaining.count
                    )
                    ForEach(Array(remaining.enumerated()), id: \.element.id) { index, ext in
                        if index > 0 {
                            rowDivider
                        }
                        storeRow(ext, installedIDs: installedIDs, updatableIDs: updatableIDs)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .opacity(viewModel.isLoading && !viewModel.extensions.isEmpty ? 0.65 : 1.0)
        .animation(.easeInOut(duration: 0.15), value: viewModel.isLoading)
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, 60)
            .padding(.trailing, 14)
    }

    private func storeRow(
        _ ext: ExtensionItem,
        installedIDs: Set<String>,
        updatableIDs: Set<String>
    ) -> some View {
        ExtensionCardView(
            item: ext,
            isFeatured: viewModel.isFeatured(ext),
            isInstalled: isInstalled(ext, in: installedIDs),
            hasUpdate: hasUpdate(ext, installedIDs: installedIDs, updatableIDs: updatableIDs),
            onOpenDetails: { router.push(.storeExtension(id: ext.id)) }
        )
        .onAppear {
            if viewModel.shouldTriggerSectionedPagination(for: ext.id) {
                Task { await viewModel.fetchNextPage() }
            }
        }
    }

    private var flatSectionTitle: String {
        if isSearching {
            return String(localized: "Search Results")
        }
        switch viewModel.selectedSort {
        case .featured, .name:
            return String(localized: "All Extensions")
        case .downloads:
            return String(localized: "Popular")
        case .recentlyAdded:
            return String(localized: "New")
        }
    }

    private var flatStoreContent: some View {
        let installedIDs = installedPackageIDs
        let updatableIDs = updatablePackageIDs
        return ScrollView {
            LazyVStack(spacing: 0) {
                if !isSearching {
                    storeHeroHeader
                }

                let shown = viewModel.flatDisplayedExtensions
                sectionHeader(flatSectionTitle, count: shown.count)

                ForEach(Array(shown.enumerated()), id: \.element.id) { index, ext in
                    if index > 0 {
                        rowDivider
                    }
                    ExtensionCardView(
                        item: ext,
                        isFeatured: viewModel.isFeatured(ext),
                        isInstalled: isInstalled(ext, in: installedIDs),
                        hasUpdate: hasUpdate(ext, installedIDs: installedIDs, updatableIDs: updatableIDs),
                        onOpenDetails: { router.push(.storeExtension(id: ext.id)) }
                    )
                    .onAppear {
                        if viewModel.shouldTriggerFlatPagination(for: ext.id) {
                            Task { await viewModel.fetchNextPage() }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .opacity(viewModel.isLoading && !viewModel.extensions.isEmpty ? 0.65 : 1.0)
        .animation(.easeInOut(duration: 0.15), value: viewModel.isLoading)
    }

    private var skeletonList: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<6, id: \.self) { index in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 60)
                            .padding(.trailing, 14)
                    }
                    ExtensionCardSkeletonRow()
                }
            }
            .padding(.horizontal, 12)
        }
    }
}

// MARK: - Extension Card Skeleton Row

private struct ExtensionCardSkeletonRow: View {
    @State private var isPulsing = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.07))
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 110, height: 12)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                        .frame(width: 60, height: 10)
                }
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 220, height: 11)
            }

            Spacer()

            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(Color.primary.opacity(0.07))
                .frame(width: 26, height: 26)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .opacity(isPulsing ? 0.35 : 0.85)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }
}
