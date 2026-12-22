// LocalIconCache.swift
// OpenClip
//
// Decode-once cache for local-file icons, so popup re-renders don't hit synchronous disk I/O.
import Foundation
import AppKit
import Combine

@MainActor
final class LocalIconCache: ObservableObject {
    private final class Entry {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    static let shared = LocalIconCache()

    private let cache = NSCache<NSString, Entry>()
    /// Bumped on any invalidation so existing icon views reload replaced files.
    @Published private(set) var generation = 0

    private init() {
        // Soft cap; NSCache also evicts under memory pressure.
        cache.countLimit = 128
    }

    /// SVGs are templates so they tint to the foreground; raster images keep their colors.
    /// Hits are memory-only; extension reloads clear the cache before replaced files are read again.
    func image(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached.image
        }
        guard let image = NSImage(contentsOf: url) else {
            return nil
        }
        let isSVG = url.pathExtension.lowercased() == "svg"
        image.isTemplate = isSVG
        cache.setObject(Entry(image), forKey: key)
        return image
    }

    func imageAsync(for url: URL) async -> NSImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached.image
        }
        let version = generation
        let box = await Task.detached(priority: .userInitiated) { () -> IconImageBox? in
            guard let image = NSImage(contentsOf: url) else { return nil }
            image.isTemplate = url.pathExtension.lowercased() == "svg"
            return IconImageBox(image: image)
        }.value
        guard version == generation, let image = box?.image else { return nil }
        cache.setObject(Entry(image), forKey: key)
        return image
    }

    func invalidate(for url: URL) {
        cache.removeObject(forKey: url.path as NSString)
        generation += 1
    }

    func clear() {
        cache.removeAllObjects()
        generation += 1
    }
}
