// ExtensionCatalogQuery.swift
// OpenClip
//
// Pure local search and sort helpers over catalog items, matching the website's search rule.
// Independent of SwiftUI/app state.
import Foundation

public enum ExtensionCatalogSort: String, CaseIterable, Sendable {
    case popularity
    case recentlyAdded
    case name
}

public enum ExtensionCatalogQuery {
    /// Website rule: case-insensitive substring match on name, description, author, or any keyword.
    public static func filter(_ items: [ExtensionItem], query: String) -> [ExtensionItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return items }
        return items.filter { matches($0, lowercasedQuery: needle) }
    }

    public static func sorted(_ items: [ExtensionItem], by sort: ExtensionCatalogSort) -> [ExtensionItem] {
        switch sort {
        case .popularity:
            return items.sorted { left, right in
                if left.downloadCount != right.downloadCount {
                    return left.downloadCount > right.downloadCount
                }
                return compareNames(left.name, right.name, leftID: left.id, rightID: right.id)
            }

        case .recentlyAdded:
            return items.sorted { left, right in
                switch (left.addedDate, right.addedDate) {
                case let (leftDate?, rightDate?):
                    if leftDate != rightDate { return leftDate > rightDate }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                let versionOrder = compareVersions(left.version, right.version)
                if versionOrder != .orderedSame { return versionOrder == .orderedDescending }
                return compareNames(left.name, right.name, leftID: left.id, rightID: right.id)
            }

        case .name:
            return items.sorted { left, right in
                compareNames(left.name, right.name, leftID: left.id, rightID: right.id)
            }
        }
    }

    public static func search(
        _ items: [ExtensionItem],
        query: String,
        sort: ExtensionCatalogSort? = nil
    ) -> [ExtensionItem] {
        let filtered = filter(items, query: query)
        guard let sort else { return filtered }
        return sorted(filtered, by: sort)
    }

    public static func page(_ items: [ExtensionItem], page: Int, pageSize: Int) -> [ExtensionItem] {
        guard page > 0, pageSize > 0 else { return [] }
        let start = (page - 1) * pageSize
        guard start < items.count else { return [] }
        return Array(items[start..<min(start + pageSize, items.count)])
    }

    private static func matches(_ item: ExtensionItem, lowercasedQuery needle: String) -> Bool {
        if item.name.lowercased().contains(needle) { return true }
        if item.description.lowercased().contains(needle) { return true }
        if item.author.lowercased().contains(needle) { return true }
        if let keywords = item.keywords, keywords.contains(where: { $0.lowercased().contains(needle) }) {
            return true
        }
        return false
    }

    private static func compareNames(_ leftName: String, _ rightName: String, leftID: String, rightID: String) -> Bool {
        let order = leftName.localizedStandardCompare(rightName)
        if order != .orderedSame { return order == .orderedAscending }
        return leftID.localizedStandardCompare(rightID) == .orderedAscending
    }

    private static func compareVersions(_ left: String?, _ right: String?) -> ComparisonResult {
        let left = left ?? ""
        let right = right ?? ""
        return left.compare(
            right,
            options: [.numeric, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }
}
