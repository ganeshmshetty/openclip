// LocalIconCache.swift
// OpenClip
//
// Decode-once cache for local-file icons, so popup re-renders don't hit synchronous disk I/O.
import Foundation
import AppKit

@MainActor
final class LocalIconCache {
    private final class Entry {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    static let shared = LocalIconCache()

    private let cache = NSCache<NSString, Entry>()

    private init() {
        // Soft cap; NSCache also evicts under memory pressure.
        cache.countLimit = 128
    }

    /// SVGs are templates so they tint to the foreground; raster images keep their colors.
    func image(for url: URL) -> NSImage? {
        let key = Self.cacheKey(for: url)
        if let cached = cache.object(forKey: key) {
            return cached.image
        }
        guard let image = NSImage(contentsOf: url) else {
            cache.setObject(Entry(nil), forKey: key)
            return nil
        }
        let isSVG = url.pathExtension.lowercased() == "svg"
        image.isTemplate = isSVG
        cache.setObject(Entry(image), forKey: key)
        return image
    }

    /// Installs and extension reloads rewrite icon files in place, so the path alone is not an
    /// identity: including the file's date and size makes a replaced icon miss the cache.
    static func cacheKey(for url: URL) -> NSString {
        let path = url.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return "\(path)|missing" as NSString
        }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        return "\(path)|\(modified)|\(size)" as NSString
    }

    func invalidate(for url: URL) {
        cache.removeObject(forKey: Self.cacheKey(for: url))
    }

    func clear() {
        cache.removeAllObjects()
    }
}
