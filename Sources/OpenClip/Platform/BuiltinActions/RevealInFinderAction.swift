// RevealInFinderAction.swift
// OpenClip
//
// Implements Finder file reveal actions for file paths found in selected text using NSWorkspace.
import Foundation
#if canImport(AppKit)
import AppKit
#endif
import Core

public struct RevealInFinderAction: ConfigurableAction {
    public let id = "builtin.reveal_in_finder"
    public var title: String { String(localized: "Reveal in Finder") }
    public let icon = ActionIcon.symbol("folder")
    
    private static let pathMemo = VisibilityMemo.Slot<String?>("builtin.reveal_in_finder.path")

    private let fileExists: @Sendable (String) -> Bool
    private let reveal: @MainActor (String) -> Void

    public init() {
        self.fileExists = { FileManager.default.fileExists(atPath: $0) }
        #if canImport(AppKit)
        self.reveal = { NSWorkspace.shared.selectFile($0, inFileViewerRootedAtPath: "") }
        #else
        self.reveal = { _ in }
        #endif
    }

    init(
        fileExists: @escaping @Sendable (String) -> Bool,
        reveal: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.fileExists = fileExists
        self.reveal = reveal
    }
    
    @MainActor
    public func isEnabled(for context: ActionContext) -> Bool {
        resolvedPath(for: context) != nil
    }
    
    @MainActor
    public func perform(_ context: ActionContext) async throws -> ActionResult {
        guard let path = resolvedPath(for: context) else {
            return .failure(NSError(
                domain: Constants.actionErrorDomain,
                code: Constants.actionErrorCode,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "No existing file path found in selection.")]
            ))
        }
        
        #if canImport(AppKit)
        reveal(path)
        return .success
        #else
        return .failure(NSError(domain: Constants.actionErrorDomain, code: Constants.actionErrorCode, userInfo: nil))
        #endif
    }
    
    public func resolvePath(from text: String) -> String? {
        resolvePath(from: text, detected: NativeContentDetector.detect(text, type: .path).pathCandidates)
    }

    @MainActor
    private func resolvedPath(for context: ActionContext) -> String? {
        if let cached = context.visibilityMemo.cached(Self.pathMemo) {
            return cached
        }
        let resolved = resolvePath(
            from: context.selection.text,
            detected: context.selection.detectedContent(for: [.path]).pathCandidates
        )
        context.visibilityMemo.store(resolved, in: Self.pathMemo)
        return resolved
    }

    private func resolvePath(from text: String, detected: [String]) -> String? {
        // Preserve direct selections containing unquoted spaces and literal punctuation.
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let direct = (raw as NSString).expandingTildeInPath
        if direct.hasPrefix("/"), fileExists(direct) { return direct }
        if let path = NativeContentDetector.normalizedPath(raw), fileExists(path) {
            return path
        }
        return firstExistingPath(detected)
    }

    private func firstExistingPath(_ paths: [String]) -> String? {
        // Filesystem probes remain bounded and outside the pure detection layer.
        paths.prefix(5).first { fileExists($0) }
    }
}
