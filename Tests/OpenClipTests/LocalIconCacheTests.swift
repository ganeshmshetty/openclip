import XCTest
import AppKit
@testable import OpenClip

final class LocalIconCacheTests: XCTestCase {
    private var tempDirectoryURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            TestIsolation.reset()
            LocalIconCache.shared.clear()
        }
        tempDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalIconCacheTests_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        await MainActor.run {
            LocalIconCache.shared.clear()
        }
        if let tempDirectoryURL {
            try? FileManager.default.removeItem(at: tempDirectoryURL)
        }
        try await super.tearDown()
    }

    /// Writes a square PNG and pins its modification date so key changes are deterministic.
    @MainActor
    private func writePNG(side: Int, modified: TimeInterval, to url: URL) throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()

        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: modified)],
            ofItemAtPath: url.path
        )
    }

    @MainActor
    func testValidImageIsCached() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("valid_icon.png")
        try writePNG(side: 16, modified: 1_000_000, to: fileURL)

        let loaded1 = LocalIconCache.shared.image(for: fileURL)
        let loaded2 = LocalIconCache.shared.image(for: fileURL)

        XCTAssertNotNil(loaded1)
        XCTAssertTrue(loaded1 === loaded2, "An unchanged file must be served from the cache")
    }

    @MainActor
    func testFileAppearingAfterMissingEntryIsLoaded() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("appearing_icon.png")

        XCTAssertNil(LocalIconCache.shared.image(for: fileURL))

        try writePNG(side: 16, modified: 1_000_000, to: fileURL)

        XCTAssertNotNil(LocalIconCache.shared.image(for: fileURL), "A file written after a failed load must not stay negatively cached")
    }

    @MainActor
    func testImageIsReloadedAfterFileIsRewritten() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("rewritten_icon.png")
        try writePNG(side: 16, modified: 1_000_000, to: fileURL)
        let first = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        try writePNG(side: 32, modified: 2_000_000, to: fileURL)
        let second = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        XCTAssertFalse(first === second, "A rewritten file must miss the cache")
        XCTAssertEqual(second.size.width, 32, accuracy: 0.001)
    }

    @MainActor
    func testInvalidateDropsTheCurrentEntry() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("invalidated_icon.png")
        try writePNG(side: 16, modified: 1_000_000, to: fileURL)

        let first = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))
        LocalIconCache.shared.invalidate(for: fileURL)
        let second = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        XCTAssertFalse(first === second)
    }

    @MainActor
    func testCacheKeyChangesWhenFileIsRewritten() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("keyed_icon.png")
        try writePNG(side: 16, modified: 1_000_000, to: fileURL)
        let before = LocalIconCache.cacheKey(for: fileURL)

        try writePNG(side: 32, modified: 2_000_000, to: fileURL)
        let after = LocalIconCache.cacheKey(for: fileURL)

        XCTAssertNotEqual(before, after)
    }

    @MainActor
    func testCacheKeyIsStableWithoutChanges() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("stable_icon.png")
        try writePNG(side: 16, modified: 1_000_000, to: fileURL)

        XCTAssertEqual(LocalIconCache.cacheKey(for: fileURL), LocalIconCache.cacheKey(for: fileURL))
    }

    @MainActor
    func testMissingFileKeyIsStable() {
        let missingFileURL = tempDirectoryURL.appendingPathComponent("missing_icon.png")

        XCTAssertEqual(LocalIconCache.cacheKey(for: missingFileURL), LocalIconCache.cacheKey(for: missingFileURL))
    }
}
