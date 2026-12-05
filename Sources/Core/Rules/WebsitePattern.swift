// WebsitePattern.swift
// Core
//
// Matches a page URL against a user-entered website pattern. Patterns are intentionally globs,
// not regular expressions: they come from the settings UI and only need to describe a site.
import Foundation

public enum WebsitePattern {
    /// Case-insensitive match of `url` against `pattern`.
    ///
    /// A pattern without a slash matches the host and its subdomains. A pattern with a slash
    /// matches the host and path, where `*` matches any run of characters. Schemes, a leading
    /// `www.`, query strings, and fragments are ignored on both sides.
    public static func matches(_ url: URL, pattern: String) -> Bool {
        guard let rawHost = url.host, !rawHost.isEmpty else { return false }
        let host = stripWWW(rawHost.lowercased())
        guard let needle = normalize(pattern) else { return false }

        if !needle.contains("/") {
            if needle.contains("*") {
                return glob(host, needle) || glob(host, "*." + needle)
            }
            return host == needle || host.hasSuffix("." + needle)
        }

        let slash = needle.firstIndex(of: "/")!
        let needleHost = String(needle[..<slash])
        let needlePath = String(needle[slash...])
        return matchesHost(host, pattern: needleHost) && matchesPath(url.path.lowercased(), pattern: needlePath)
    }

    private static func matchesHost(_ host: String, pattern: String) -> Bool {
        if pattern.contains("*") {
            if glob(host, pattern) { return true }
            // `*.example.com/docs*` also covers the bare host, matching how a host-only
            // `*.example.com` is treated after normalization.
            if pattern.hasPrefix("*.") {
                return glob(host, String(pattern.dropFirst(2)))
            }
            return false
        }
        return host == pattern
    }

    private static func matchesPath(_ path: String, pattern: String) -> Bool {
        if pattern.contains("*") {
            return glob(path, pattern)
        }
        return path == pattern || path.hasPrefix(pattern + "/")
    }

    /// What a pattern covers: the host alone, or the host and a path prefix.
    public enum Scope: Sendable, Hashable {
        case site
        case section
    }

    /// The site-level pattern for `url`: the host without a leading `www.`.
    public static func site(for url: URL) -> String? {
        guard let rawHost = url.host, !rawHost.isEmpty else { return nil }
        return stripWWW(rawHost.lowercased())
    }

    /// A pattern that blocks the page's host and first path segment, such as `google.com/maps`.
    /// The path matcher already treats that as a prefix, so no wildcard is needed.
    public static func suggestion(for url: URL) -> String? {
        guard let host = site(for: url) else { return nil }
        let segments = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard let first = segments.first else { return host }
        return host + "/" + first.lowercased()
    }

    /// A pattern with a slash is a section pattern, even when a wildcard makes it cover every path.
    public static func scope(of pattern: String) -> Scope? {
        guard let normalized = normalize(pattern) else { return nil }
        return normalized.contains("/") ? .section : .site
    }

    /// The path part of a section pattern, with its leading slash, for the nested Rules list.
    public static func path(of pattern: String) -> String? {
        guard let normalized = normalize(pattern),
              let slash = normalized.firstIndex(of: "/") else { return nil }
        return String(normalized[slash...])
    }

    /// A site row with the section patterns that name it, so the Rules list shows one host instead
    /// of repeating it in every path. Sections whose host has no row of its own stay at the top.
    public static func groups(_ patterns: [String]) -> [Group] {
        var sites: [String] = []
        var sections: [String] = []
        for pattern in patterns {
            switch scope(of: pattern) {
            case .site: sites.append(pattern)
            case .section: sections.append(pattern)
            case nil: break
            }
        }

        let sortedSites = sites.sorted { host(of: $0) < host(of: $1) }
        var nested: [String: [String]] = [:]
        var orphans: [String] = []
        for section in sections {
            if let parent = sortedSites.first(where: { host(of: $0) == host(of: section) }) {
                nested[parent, default: []].append(section)
            } else {
                orphans.append(section)
            }
        }

        let siteGroups = sortedSites.map { site in
            Group(pattern: site, sections: (nested[site] ?? []).sorted { key(of: $0) < key(of: $1) })
        }
        let orphanGroups = orphans
            .sorted { key(of: $0) < key(of: $1) }
            .map { Group(pattern: $0, sections: []) }
        return siteGroups + orphanGroups
    }

    public struct Group: Equatable, Sendable, Identifiable {
        /// The pattern shown at the row's own level: a host, or a full section with no host row.
        public let pattern: String
        public let sections: [String]

        public var id: String { pattern }

        public init(pattern: String, sections: [String]) {
            self.pattern = pattern
            self.sections = sections
        }
    }

    private static func host(of pattern: String) -> String {
        let host = key(of: pattern).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        return host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
    }

    public struct Specificity: Comparable, Sendable {
        public let scopeRank: Int
        public let hostExact: Int
        public let hostLabelCount: Int
        public let hostLiteralLength: Int
        public let pathExact: Int
        public let pathLiteralLength: Int

        public static func < (lhs: Specificity, rhs: Specificity) -> Bool {
            (lhs.scopeRank, lhs.hostExact, lhs.hostLabelCount, lhs.hostLiteralLength, lhs.pathExact, lhs.pathLiteralLength)
                < (rhs.scopeRank, rhs.hostExact, rhs.hostLabelCount, rhs.hostLiteralLength, rhs.pathExact, rhs.pathLiteralLength)
        }
    }

    /// Specificity rank for choosing the narrowest matching pattern when rules overlap.
    public static func specificity(of pattern: String) -> Specificity? {
        guard let normalized = normalize(pattern) else { return nil }
        let hostPart: String
        let pathPart: String
        let scopeRank: Int
        if let slash = normalized.firstIndex(of: "/") {
            hostPart = String(normalized[..<slash])
            pathPart = String(normalized[slash...])
            scopeRank = 1
        } else {
            hostPart = normalized
            pathPart = ""
            scopeRank = 0
        }
        let hostExact = hostPart.contains("*") ? 0 : 1
        let hostLabelCount = hostPart.split(separator: ".").filter { !$0.isEmpty && $0 != "*" }.count
        let hostLiteralLength = hostPart.filter { $0 != "*" }.count
        let pathExact = pathPart.contains("*") ? 0 : 1
        let pathLiteralLength = pathPart.filter { $0 != "*" }.count
        return Specificity(
            scopeRank: scopeRank,
            hostExact: hostExact,
            hostLabelCount: hostLabelCount,
            hostLiteralLength: hostLiteralLength,
            pathExact: pathExact,
            pathLiteralLength: pathLiteralLength
        )
    }

    /// Canonical lowercase key used for rule identity and case-insensitive deduplication.
    public static func normalizedKey(_ pattern: String) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalize(trimmed) ?? trimmed.lowercased()
    }

    private static func key(of pattern: String) -> String {
        normalizedKey(pattern)
    }

    private static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func normalize(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = value.range(of: "://") {
            value = String(value[scheme.upperBound...])
        }
        if let cut = value.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            value = String(value[..<cut])
        }
        value = stripWWW(value)
        if let slash = value.firstIndex(of: "/") {
            let host = stripPort(String(value[..<slash]))
            value = host + value[slash...]
        } else {
            value = stripPort(value)
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // A host-only `*.example.com` keeps the host-and-subdomains meaning after the prefix is
        // dropped. A path pattern must keep the prefix, or `*.example.com/docs*` can never match a
        // subdomain.
        if value.hasPrefix("*."), !value.contains("/") {
            value = String(value.dropFirst(2))
        }
        return value.isEmpty ? nil : value
    }

    private static func stripPort(_ host: String) -> String {
        guard let colon = host.lastIndex(of: ":") else { return host }
        if host.contains("]"), let bracket = host.lastIndex(of: "]"), colon < bracket {
            return host
        }
        if !host.contains("]"), host.firstIndex(of: ":") != colon {
            return host
        }
        let afterColon = host[host.index(after: colon)...]
        guard !afterColon.isEmpty, afterColon.allSatisfy(\.isNumber) else { return host }
        return String(host[..<colon])
    }

    /// Linear-time wildcard match. Building `.*` regexes makes `*` backtrack exponentially over a
    /// long path, and paths come from arbitrary websites, so a URL could freeze the main actor.
    private static func glob(_ value: String, _ pattern: String) -> Bool {
        let text = Array(value)
        let glob = Array(pattern)
        var t = 0
        var p = 0
        var star = -1
        var resume = 0

        while t < text.count {
            if p < glob.count, glob[p] == "*" {
                star = p
                resume = t
                p += 1
            } else if p < glob.count, glob[p] == text[t] {
                p += 1
                t += 1
            } else if star >= 0 {
                p = star + 1
                resume += 1
                t = resume
            } else {
                return false
            }
        }
        while p < glob.count, glob[p] == "*" {
            p += 1
        }
        return p == glob.count
    }
}
