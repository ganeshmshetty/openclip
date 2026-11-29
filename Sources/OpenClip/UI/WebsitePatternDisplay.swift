// WebsitePatternDisplay.swift
// OpenClip
//
// Keeps a page pattern on one line in the menu bar and the Rules tab. Truncation is display-only;
// the stored pattern is never shortened.
import Foundation

enum WebsitePatternDisplay {
    static let maxLength = 24

    /// Middle truncation keeps the host start and the last path segment, which is what tells two
    /// patterns apart. Callers pair this with a tooltip that shows the full pattern.
    static func capped(_ pattern: String) -> String {
        guard pattern.count > maxLength else { return pattern }
        let kept = maxLength - 1
        let head = kept / 2
        let tail = kept - head
        return String(pattern.prefix(head)) + "…" + String(pattern.suffix(tail))
    }
}
