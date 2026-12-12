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

    // Writes a square PNG; distinct sides produce distinct images.
    @MainActor
    private func writePNG(side: Int, to url: URL) throws {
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
    }

    @MainActor
    func testValidImageIsCached() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("valid_icon.png")
        try writePNG(side: 16, to: fileURL)

        let loaded1 = LocalIconCache.shared.image(for: fileURL)
        let loaded2 = LocalIconCache.shared.image(for: fileURL)

        XCTAssertNotNil(loaded1)
        XCTAssertTrue(loaded1 === loaded2, "An unchanged file must be served from the cache")
    }

    @MainActor
    func testCacheHitDoesNotReadTheFile() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("memory_icon.png")
        try writePNG(side: 16, to: fileURL)
        let first = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        try FileManager.default.removeItem(at: fileURL)
        let second = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        XCTAssertTrue(first === second, "A cache hit must not depend on the file still being readable")
    }

    @MainActor
    func testFileAppearingAfterMissingEntryIsLoaded() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("appearing_icon.png")

        XCTAssertNil(LocalIconCache.shared.image(for: fileURL))

        try writePNG(side: 16, to: fileURL)

        XCTAssertNotNil(LocalIconCache.shared.image(for: fileURL), "A file written after a failed load must not stay negatively cached")
    }

    @MainActor
    func testImageIsReloadedAfterCacheIsCleared() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("rewritten_icon.png")
        try writePNG(side: 16, to: fileURL)
        let first = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        try writePNG(side: 32, to: fileURL)
        LocalIconCache.shared.clear()
        let second = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        XCTAssertFalse(first === second, "A rewritten file must reload after the extension reload hook clears the cache")
        XCTAssertEqual(second.size.width, 32, accuracy: 0.001)
    }

    @MainActor
    func testInvalidateDropsTheCurrentEntry() throws {
        let fileURL = tempDirectoryURL.appendingPathComponent("invalidated_icon.png")
        try writePNG(side: 16, to: fileURL)
        let first = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        try writePNG(side: 32, to: fileURL)
        LocalIconCache.shared.invalidate(for: fileURL)
        let second = try XCTUnwrap(LocalIconCache.shared.image(for: fileURL))

        XCTAssertFalse(first === second)
        XCTAssertEqual(second.size.width, 32, accuracy: 0.001)
    }
}
