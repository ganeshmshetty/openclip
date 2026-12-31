// ResultCardDiffModel.swift
// OpenClip
//
// Diff state, default-view policy, and attributed rendering for result cards.
import Core
import SwiftUI

struct ResultCardDiffModel: Equatable {
    private(set) var segments: [TextDiffSegment] = []
    private(set) var measuredText = ""
    private(set) var showsDiff = false
    private var didChooseDiffMode = false

    var hasDiff: Bool { !segments.isEmpty }

    /// Picks the default view: light edits open on the diff, wholesale rewrites on the plain result.
    /// A streaming response is never diffed.
    mutating func refresh(for payload: ResultCardPayload, isTypedVisualResult: Bool) {
        guard !isTypedVisualResult, !payload.isError, !payload.isStreaming,
              let original = payload.original else {
            clear()
            return
        }
        let source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TextDiff.isMeaningfulEdit(from: source, to: result) else {
            clear()
            return
        }
        let nextSegments = TextDiff.segments(from: source, to: result)
        segments = nextSegments
        measuredText = nextSegments.map(\.text).joined()
        if !didChooseDiffMode {
            // AI keeps its existing default; an explicit format owns the initial view.
            showsDiff = payload.presentation == nil || payload.presentation == .diff
        }
    }

    mutating func toggle() {
        didChooseDiffMode = true
        showsDiff.toggle()
    }

    private mutating func clear() {
        segments = []
        measuredText = ""
        showsDiff = false
    }

    /// Removed text is red with strikethrough, added text green; both are tinted so changed whitespace shows.
    func attributedText(colorScheme: ColorScheme) -> AttributedString {
        let insertionColor = Self.insertionColor(for: colorScheme)
        let deletionColor = Self.deletionColor(for: colorScheme)
        var output = AttributedString()
        for segment in segments {
            var run = AttributedString(segment.text)
            switch segment.kind {
            case .equal:
                run.foregroundColor = Color.primary.opacity(0.85)
            case .insert:
                run.foregroundColor = insertionColor
                run.backgroundColor = insertionColor.opacity(colorScheme == .dark ? 0.20 : 0.14)
            case .delete:
                run.foregroundColor = deletionColor
                run.backgroundColor = deletionColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                run.strikethroughStyle = Text.LineStyle.single
            }
            output.append(run)
        }
        return output
    }

    private static func insertionColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.35, green: 0.82, blue: 0.50)
            : Color(red: 0.11, green: 0.53, blue: 0.24)
    }

    private static func deletionColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.98, green: 0.47, blue: 0.47)
            : Color(red: 0.74, green: 0.15, blue: 0.15)
    }
}
