// FileOutputTests.swift
// OpenClipTests

import XCTest
import AppKit
import Darwin
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import Core
@testable import OpenClip

final class FileOutputTests: XCTestCase {
    private var tempDir: URL!
    private var isolatedSettings: MemorySettingsStore!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenClipFileOutputTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        isolatedSettings = MemorySettingsStore()
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    // MARK: - FileOutputPayload Tests

    func testFileOutputPayloadDisplayNameAndExtension() {
        let fileURL = tempDir.appendingPathComponent("document.pdf")
        let payload = FileOutputPayload(url: fileURL)

        XCTAssertEqual(payload.displayName, "document.pdf")
        XCTAssertEqual(payload.fileExtension, "pdf")
        XCTAssertFalse(payload.isImage)
    }

    func testFileOutputPayloadExplicitFilename() {
        let fileURL = tempDir.appendingPathComponent("random-temp-1234")
        let payload = FileOutputPayload(url: fileURL, filename: "my-photo.PNG")

        XCTAssertEqual(payload.displayName, "my-photo.PNG")
        XCTAssertEqual(payload.fileExtension, "png")
        XCTAssertTrue(payload.isImage)
    }

    func testFileOutputPayloadImageExtensions() {
        let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp", "svg", "icns", "bmp", "tiff", "heic"]
        for ext in imageExtensions {
            let payload = FileOutputPayload(url: tempDir.appendingPathComponent("img.\(ext)"))
            XCTAssertTrue(payload.isImage, "Extension .\(ext) should be recognized as an image")
        }

        let nonImageExtensions = ["txt", "pdf", "zip", "mp3", "mov", "json", "swift"]
        for ext in nonImageExtensions {
            let payload = FileOutputPayload(url: tempDir.appendingPathComponent("doc.\(ext)"))
            XCTAssertFalse(payload.isImage, "Extension .\(ext) should not be recognized as an image")
        }
    }

    // MARK: - ActionResult Properties

    func testActionResultFileDismissAndToastProperties() {
        let fileURL = tempDir.appendingPathComponent("sample.txt")
        let fileResult = ActionResult.file(FileOutputPayload(url: fileURL))
        let copyFileResult = ActionResult.copyFile(fileURL)
        let saveFileResult = ActionResult.saveFile(fileURL)

        XCTAssertFalse(fileResult.dismissesPopup, "File result should keep popup open for preview")
        XCTAssertFalse(fileResult.containsToast, "File result does not contain inline toast")

        XCTAssertTrue(copyFileResult.dismissesPopup, "Copy file result should dismiss popup")
        XCTAssertTrue(saveFileResult.dismissesPopup, "Save file result should dismiss popup")
    }

    // MARK: - ActionResultDelivery Resolution

    func testActionResultDeliveryFileResolvesToCopyOnSecondaryClick() {
        let fileURL = tempDir.appendingPathComponent("sample.txt")
        let payload = FileOutputPayload(url: fileURL)

        let (primaryResolved, primaryToast) = ActionResultDelivery.resolve(
            raw: .file(payload),
            clickIntent: .primary,
            capabilities: .stub(),
            delivery: .none
        )
        if case .file(let resPayload) = primaryResolved {
            XCTAssertEqual(resPayload.url, fileURL)
        } else {
            XCTFail("Expected .file on primary click")
        }
        XCTAssertNil(primaryToast)

        let (secondaryResolved, secondaryToast) = ActionResultDelivery.resolve(
            raw: .file(payload),
            clickIntent: .secondary,
            capabilities: .stub(),
            delivery: .none
        )
        if case .copyFile(let copyURL) = secondaryResolved {
            XCTAssertEqual(copyURL, fileURL)
        } else {
            XCTFail("Expected .copyFile on secondary click")
        }
        XCTAssertEqual(secondaryToast?.message, "Copied File")
    }

    func testActionResultDeliveryToastsForCopyFileAndSaveFile() {
        let fileURL = tempDir.appendingPathComponent("sample.txt")

        let (_, copyToast) = ActionResultDelivery.resolve(
            raw: .copyFile(fileURL),
            clickIntent: .primary,
            capabilities: .stub(),
            delivery: .none
        )
        XCTAssertEqual(copyToast?.message, "Copied File")

        let (_, saveToast) = ActionResultDelivery.resolve(
            raw: .saveFile(fileURL),
            clickIntent: .primary,
            capabilities: .stub(),
            delivery: .none
        )
        XCTAssertEqual(saveToast?.message, "File Saved")
    }

    // MARK: - ShellResultMapper File Detection & JSON Parsing

    func testDetectFileResultExistingFile() throws {
        let testFile = tempDir.appendingPathComponent("test_output.txt")
        try "Hello File".write(to: testFile, atomically: true, encoding: .utf8)

        let detected = ShellResultMapper.detectFileResult(from: testFile.path)
        XCTAssertNotNil(detected)
        if case .file(let payload) = detected {
            XCTAssertEqual(payload.url.path, testFile.path)
            XCTAssertEqual(payload.displayName, "test_output.txt")
        } else {
            XCTFail("Expected .file result")
        }

        let detectedURL = ShellResultMapper.detectFileResult(from: "file://" + testFile.path)
        XCTAssertNotNil(detectedURL)

        let nonExistent = ShellResultMapper.detectFileResult(from: "/tmp/non_existent_openclip_\(UUID().uuidString).txt")
        XCTAssertNil(nonExistent)

        let arbitraryText = ShellResultMapper.detectFileResult(from: "This is just ordinary output text")
        XCTAssertNil(arbitraryText)
    }

    func testShellResultMapperFileJSON() throws {
        let testFile = tempDir.appendingPathComponent("report.pdf")
        try "dummy pdf".write(to: testFile, atomically: true, encoding: .utf8)

        let jsonPreview = """
        {"type": "file", "path": "\(testFile.path)"}
        """
        let resultPreview = ShellResultMapper.actionResult(from: jsonPreview, actionID: "test")
        if case .file(let payload) = resultPreview {
            XCTAssertEqual(payload.url.path, testFile.path)
        } else {
            XCTFail("Expected .file result from JSON")
        }

        let jsonCopy = """
        {"type": "copyFile", "path": "\(testFile.path)"}
        """
        let resultCopy = ShellResultMapper.actionResult(from: jsonCopy, actionID: "test")
        if case .copyFile(let url) = resultCopy {
            XCTAssertEqual(url.path, testFile.path)
        } else {
            XCTFail("Expected .copyFile result from JSON")
        }

        let jsonSave = """
        {"type": "saveFile", "path": "\(testFile.path)"}
        """
        let resultSave = ShellResultMapper.actionResult(from: jsonSave, actionID: "test")
        if case .saveFile(let url) = resultSave {
            XCTAssertEqual(url.path, testFile.path)
        } else {
            XCTFail("Expected .saveFile result from JSON")
        }
    }

    func testShellResultMapperBase64FileData() throws {
        let rawContent = "Base64 encoded file content"
        let base64 = rawContent.data(using: .utf8)!.base64EncodedString()

        let json = """
        {"type": "file", "data": "\(base64)", "filename": "generated.txt", "action": "save"}
        """
        let result = ShellResultMapper.actionResult(from: json, actionID: "test")
        if case .saveFile(let url) = result {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            let readBack = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(readBack, rawContent)
            try? FileManager.default.removeItem(at: url)
        } else {
            XCTFail("Expected .saveFile result for base64 file data with action save")
        }
    }

    // MARK: - ActionResultHandler Tests

    @MainActor
    func testActionResultHandlerCopyFileWritesToPasteboard() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-File-\(UUID().uuidString)"))
        let handler = DefaultActionResultHandler(settingsStore: isolatedSettings, pasteboard: isolatedPasteboard)

        let testFile = tempDir.appendingPathComponent("copy_test.png")
        try "image bytes".write(to: testFile, atomically: true, encoding: .utf8)

        try await handler.handle(ActionResult.copyFile(testFile), in: nil)

        guard let items = isolatedPasteboard.pasteboardItems, let first = items.first else {
            XCTFail("Pasteboard items must not be empty")
            return
        }

        let fileURLType = NSPasteboard.PasteboardType("public.file-url")
        let urlString = first.string(forType: fileURLType)
        XCTAssertNotNil(urlString)
        XCTAssertTrue(urlString?.contains("copy_test.png") == true)
    }

    @MainActor
    func testActionResultHandlerSaveFileSavesToConfiguredDirectory() async throws {
        let customSaveDir = tempDir.appendingPathComponent("CustomSaves")
        try FileManager.default.createDirectory(at: customSaveDir, withIntermediateDirectories: true)
        isolatedSettings.set(.fileSaveLocation, value: customSaveDir.path)

        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-File-\(UUID().uuidString)"))
        let handler = DefaultActionResultHandler(settingsStore: isolatedSettings, pasteboard: isolatedPasteboard)

        let sourceFile = tempDir.appendingPathComponent("downloaded_doc.txt")
        try "important data".write(to: sourceFile, atomically: true, encoding: .utf8)

        try await handler.handle(ActionResult.saveFile(sourceFile), in: nil)

        let destinationFile = customSaveDir.appendingPathComponent("downloaded_doc.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationFile.path))
        let content = try String(contentsOf: destinationFile, encoding: .utf8)
        XCTAssertEqual(content, "important data")
    }

    @MainActor
    func testActionResultHandlerSaveFileHandlesNameCollisions() async throws {
        let customSaveDir = tempDir.appendingPathComponent("CollisionSaves")
        try FileManager.default.createDirectory(at: customSaveDir, withIntermediateDirectories: true)
        isolatedSettings.set(.fileSaveLocation, value: customSaveDir.path)

        let existingFile = customSaveDir.appendingPathComponent("report.txt")
        try "version 1".write(to: existingFile, atomically: true, encoding: .utf8)

        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-File-\(UUID().uuidString)"))
        let handler = DefaultActionResultHandler(settingsStore: isolatedSettings, pasteboard: isolatedPasteboard)

        let sourceFile = tempDir.appendingPathComponent("report.txt")
        try "version 2".write(to: sourceFile, atomically: true, encoding: .utf8)

        try await handler.handle(ActionResult.saveFile(sourceFile), in: nil)

        let origContent = try String(contentsOf: existingFile, encoding: .utf8)
        XCTAssertEqual(origContent, "version 1")

        let collisionFile = customSaveDir.appendingPathComponent("report (1).txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: collisionFile.path), "Collision file should be renamed to 'report (1).txt'")
        let newContent = try String(contentsOf: collisionFile, encoding: .utf8)
        XCTAssertEqual(newContent, "version 2")
    }

    func testFileOutputPayloadMimeTypeImageDetection() {
        let pdfFile = tempDir.appendingPathComponent("image.bin")
        let pngMimePayload = FileOutputPayload(url: pdfFile, mimeType: "image/png")
        XCTAssertTrue(pngMimePayload.isImage, "MIME image/png should be recognized as image")

        let svgMimePayload = FileOutputPayload(url: pdfFile, mimeType: "image/svg+xml")
        XCTAssertTrue(svgMimePayload.isImage, "MIME image/svg+xml should be recognized as image")

        let upperMimePayload = FileOutputPayload(url: pdfFile, mimeType: "IMAGE/JPEG")
        XCTAssertTrue(upperMimePayload.isImage, "Case-insensitive MIME should be recognized as image")

        let octetStreamImg = FileOutputPayload(url: tempDir.appendingPathComponent("photo.PNG"), mimeType: "application/octet-stream")
        XCTAssertTrue(octetStreamImg.isImage, "Fallback to valid image extension when MIME is generic")

        let pdfPayload = FileOutputPayload(url: tempDir.appendingPathComponent("doc.pdf"), mimeType: "application/pdf")
        XCTAssertFalse(pdfPayload.isImage, "application/pdf should not be recognized as image")
    }

    func testShellResultMapperRejectsPathTraversalInFilename() throws {
        let b64 = Data("hello content".utf8).base64EncodedString()
        let jsonTraversal = """
        {"type": "file", "data": "\(b64)", "filename": "../../traversal.txt"}
        """
        let result = ShellResultMapper.actionResult(from: jsonTraversal, actionID: "test")
        guard case .file(let payload) = result else {
            return XCTFail("Expected .file result")
        }
        XCTAssertEqual(payload.displayName, "traversal.txt")
        XCTAssertEqual(payload.url.deletingLastPathComponent().standardizedFileURL.path, Constants.outputsDirectory.standardizedFileURL.path)
        XCTAssertFalse(payload.url.path.contains(".."))
    }

    func testShellResultMapperRejectsNonExistentFiles() {
        let missingPath = "/tmp/does_not_exist_\(UUID().uuidString).pdf"

        let fileJson = """
        {"type": "file", "path": "\(missingPath)"}
        """
        let result1 = ShellResultMapper.actionResult(from: fileJson, actionID: "test")
        guard case .toast(let feedback1) = result1 else {
            return XCTFail("Expected .toast error for non-existent file path")
        }
        XCTAssertEqual(feedback1.message, "File not found")
        XCTAssertEqual(feedback1.style, .error)

        let copyJson = """
        {"type": "copyFile", "path": "\(missingPath)"}
        """
        let result2 = ShellResultMapper.actionResult(from: copyJson, actionID: "test")
        guard case .toast(let feedback2) = result2 else {
            return XCTFail("Expected .toast error for non-existent copy file path")
        }
        XCTAssertEqual(feedback2.message, "File not found")
        XCTAssertEqual(feedback2.style, .error)
    }

    func testCustomActionDoesNotInterceptFilePathWhenReplaceSelectionIsTrue() async throws {
        let testFile = tempDir.appendingPathComponent("output_path.txt")
        try "file content".write(to: testFile, atomically: true, encoding: .utf8)

        let actionReplace = CustomAction(
            id: "com.test.replace",
            title: "Replace with Path",
            iconName: "terminal",
            type: .shellScript(script: "echo '\(testFile.path)'", replaceSelection: true)
        )

        let selection = SelectionContext(
            text: "input",
            sourceApp: TargetApp(bundleID: "com.test", name: "TestApp"),
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default
        )
        let context = ActionContext(selection: selection)

        let result = try await actionReplace.perform(context)
        // A replaceSelection result must not be hijacked into a .file card.
        guard case .paste(let pastedText) = result else {
            return XCTFail("Expected .paste when replaceSelection is true, got \(result)")
        }
        XCTAssertEqual(pastedText.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines), testFile.path)
    }

    func testJSHostFileReturnActions() async throws {
        let testFile = tempDir.appendingPathComponent("js_output.txt")
        try "JS file content".write(to: testFile, atomically: true, encoding: .utf8)

        let host = OpenClipJSHost()
        let selection = SelectionContext(
            text: "input",
            sourceApp: TargetApp(bundleID: "com.test", name: "TestApp"),
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default
        )
        let context = ActionContext(selection: selection)
        let optionStore = SecretActionOptionStore()

        let script1 = "function action(text) { return { type: 'file', path: '\(testFile.path)' }; }"
        let req1 = OpenClipJSHost.Request(
            actionID: "test.js.file",
            scriptCode: script1,
            context: context,
            options: [],
            optionStore: optionStore,
            rules: ExtensionActionRules()
        )
        let res1 = try await host.run(req1)
        guard case .file(let payload) = res1 else {
            return XCTFail("Expected .file, got \(res1)")
        }
        XCTAssertEqual(payload.url.path, testFile.path)

        let script2 = "function action(text) { return { type: 'file', action: 'save', path: '\(testFile.path)' }; }"
        let req2 = OpenClipJSHost.Request(
            actionID: "test.js.save",
            scriptCode: script2,
            context: context,
            options: [],
            optionStore: optionStore,
            rules: ExtensionActionRules()
        )
        let res2 = try await host.run(req2)
        guard case .saveFile(let savedURL) = res2 else {
            return XCTFail("Expected .saveFile, got \(res2)")
        }
        XCTAssertEqual(savedURL.path, testFile.path)

        let script3 = "function action(text) { return { type: 'file', path: '/tmp/non_existent_\(UUID().uuidString).txt' }; }"
        let req3 = OpenClipJSHost.Request(
            actionID: "test.js.missing",
            scriptCode: script3,
            context: context,
            options: [],
            optionStore: optionStore,
            rules: ExtensionActionRules()
        )
        let res3 = try await host.run(req3)
        guard case .toast(let feedback) = res3 else {
            return XCTFail("Expected .toast error, got \(res3)")
        }
        XCTAssertEqual(feedback.message, "File not found")
        XCTAssertEqual(feedback.style.rawValue, "error")
    }

    // MARK: - Image Output UX & Sizing Tests

    @MainActor
    func testActionResultHandlerCopyImageFileWritesDualFormatPasteboard() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-DualImage-\(UUID().uuidString)"))
        let handler = DefaultActionResultHandler(settingsStore: isolatedSettings, pasteboard: isolatedPasteboard)

        let testFile = tempDir.appendingPathComponent("image_copy_test.png")
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let pngData = rep.representation(using: .png, properties: [:])!
        try pngData.write(to: testFile)

        try await handler.handle(ActionResult.copyFile(testFile), in: nil)

        let fileURLType = NSPasteboard.PasteboardType("public.file-url")
        let urlString = isolatedPasteboard.string(forType: fileURLType)
        XCTAssertNotNil(urlString)
        XCTAssertTrue(urlString?.contains("image_copy_test.png") == true)

        // Web and rich-text paste destinations read PNG/TIFF, not just the file URL.
        let pasteboardPNG = isolatedPasteboard.data(forType: .png)
        let pasteboardTIFF = isolatedPasteboard.data(forType: .tiff)
        XCTAssertNotNil(pasteboardPNG, "Pasteboard should have PNG data for image file copy")
        XCTAssertNotNil(pasteboardTIFF, "Pasteboard should have TIFF data for image file copy")
    }

    func testRasterImageCopyEncodingProducesValidTIFFAndPNGOffMain() async throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let sourcePNG = try XCTUnwrap(rep.representation(using: .png, properties: [:]))

        let encoded = await Task.detached {
            () -> (offMain: Bool, encoding: CopyImageEncoding?) in
            let encoding = DefaultActionResultHandler.encodeRasterImageForCopy(sourcePNG)
            return (pthread_main_np() == 0, encoding)
        }.value

        XCTAssertTrue(encoded.offMain, "raster decoding and encoding must run off the main actor")
        let encoding = try XCTUnwrap(encoded.encoding)
        let tiff = try XCTUnwrap(encoding.tiff)
        let png = try XCTUnwrap(encoding.png)
        XCTAssertNotNil(try Self.decodeImage(tiff, expectedType: .tiff))
        XCTAssertNotNil(try Self.decodeImage(png, expectedType: .png))
    }

    func testRasterImageCopyEncodingAppliesSourceOrientation() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let sourceImage = try XCTUnwrap(rep.cgImage)
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(
            destination,
            sourceImage,
            [kCGImagePropertyOrientation: 6] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let encoding = try XCTUnwrap(DefaultActionResultHandler.encodeRasterImageForCopy(output as Data))
        let tiffImage = try XCTUnwrap(try Self.decodeImage(try XCTUnwrap(encoding.tiff), expectedType: .tiff))
        let pngImage = try XCTUnwrap(try Self.decodeImage(try XCTUnwrap(encoding.png), expectedType: .png))
        XCTAssertEqual(tiffImage.width, 2)
        XCTAssertEqual(tiffImage.height, 4)
        XCTAssertEqual(pngImage.width, 2)
        XCTAssertEqual(pngImage.height, 4)
    }

    private static func decodeImage(_ data: Data, expectedType: UTType) throws -> CGImage? {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, expectedType.identifier)
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    @MainActor
    func testActionResultHandlerCopySVGFileUsesFallbackAndWritesImageData() async throws {
        let isolatedPasteboard = NSPasteboard(name: NSPasteboard.Name("OpenClipTest-SVGImage-\(UUID().uuidString)"))
        defer { isolatedPasteboard.releaseGlobally() }
        let handler = DefaultActionResultHandler(settingsStore: isolatedSettings, pasteboard: isolatedPasteboard)
        let testFile = tempDir.appendingPathComponent("image_copy_test.svg")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="red"/></svg>"#
        try Data(svg.utf8).write(to: testFile)

        try await handler.handle(ActionResult.copyFile(testFile), in: nil)

        XCTAssertNotNil(isolatedPasteboard.data(forType: .tiff), "SVG fallback should write TIFF image data")
        XCTAssertNotNil(isolatedPasteboard.data(forType: .png), "SVG fallback should write PNG image data")
    }

    func testResultCardImageCardSizeAspectRatios() {
        // Fallback for nil image
        let fallback = ResultCardView.imageCardSize(imageSize: nil, userSize: nil, isUserSized: false)
        XCTAssertEqual(fallback, CGSize(width: 370.0, height: 290.0))

        // Small icon (48x48) -> compact card
        let smallIcon = ResultCardView.imageCardSize(imageSize: CGSize(width: 48, height: 48), userSize: nil, isUserSized: false)
        XCTAssertEqual(smallIcon, CGSize(width: 320.0, height: 240.0))

        // Portrait image (9:16 ratio, e.g. 1080x1920) -> tall card
        let portrait = ResultCardView.imageCardSize(imageSize: CGSize(width: 1080, height: 1920), userSize: nil, isUserSized: false)
        XCTAssertEqual(portrait.height, 380.0)
        XCTAssertEqual(portrait.width, 320.0)

        // Landscape image (16:9 ratio, e.g. 1920x1080) -> wider card
        let landscape = ResultCardView.imageCardSize(imageSize: CGSize(width: 1920, height: 1080), userSize: nil, isUserSized: false)
        XCTAssertEqual(landscape.height, 275.0)
        XCTAssertEqual(landscape.width, 370.0)

        // Square image (1:1 ratio, e.g. 1024x1024) -> balanced card
        let square = ResultCardView.imageCardSize(imageSize: CGSize(width: 1024, height: 1024), userSize: nil, isUserSized: false)
        XCTAssertEqual(square.width, 350.0)
        XCTAssertEqual(square.height, 330.0)

        // Manually resized by user -> preserves verbatim size
        let customUser = CGSize(width: 500, height: 450)
        let userSized = ResultCardView.imageCardSize(imageSize: CGSize(width: 1080, height: 1920), userSize: customUser, isUserSized: true)
        XCTAssertEqual(userSized, customUser)
    }

    /// Uses the crop box and swaps width/height for rotated pages.
    func testPDFDisplayPageSizeHonorsRotation() {
        let portrait = CGSize(width: 612, height: 792)
        XCTAssertEqual(ResultCardView.displayPageSize(cropBox: portrait, rotation: 0), portrait)
        XCTAssertEqual(ResultCardView.displayPageSize(cropBox: portrait, rotation: 180), portrait)

        let rotated = CGSize(width: 792, height: 612)
        XCTAssertEqual(ResultCardView.displayPageSize(cropBox: portrait, rotation: 90), rotated)
        XCTAssertEqual(ResultCardView.displayPageSize(cropBox: portrait, rotation: 270), rotated)
    }

    private func writePNG(named name: String, width: Int, height: Int) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
        return url
    }

    private func baseSizingInput() -> ResultCardSizingInput {
        ResultCardSizingInput(
            measuredText: "Hello",
            title: "AI Tools",
            presentation: nil,
            showsDiff: false,
            hasDiff: false,
            showsFollowUp: false,
            rendersMarkdown: false,
            isTypedVisualResult: false,
            hasFile: false,
            fileKind: nil,
            previewFileText: nil,
            previewFileTextFailed: false,
            previewImageSize: nil,
            previewPDFPageSize: nil,
            scale: 1.0,
            maxSize: nil,
            isUserSized: false,
            renderedBodyHeight: nil
        )
    }

    @MainActor
    func testSizingMemoComputesOncePerInputUntilInputChanges() {
        let memo = ResultCardSizingMemo()
        let input = baseSizingInput()
        var computeCount = 0
        let compute: (ResultCardSizingInput) -> ResultCardSizingMetrics = { input in
            computeCount += 1
            return ResultCardView.sizingMetrics(for: input)
        }

        let first = memo.metrics(for: input, compute: compute)
        let second = memo.metrics(for: input, compute: compute)
        let third = memo.metrics(for: input, compute: compute)
        XCTAssertEqual(first, second)
        XCTAssertEqual(second, third)
        XCTAssertEqual(computeCount, 1)
        XCTAssertEqual(memo.calculationCount, 1)

        var changed = input
        changed.measuredText = String(repeating: "Longer wrapped line ", count: 8)
        let changedMetrics = memo.metrics(for: changed, compute: compute)
        XCTAssertNotEqual(changedMetrics, first)
        XCTAssertEqual(computeCount, 2)
        XCTAssertEqual(memo.metrics(for: changed, compute: compute), changedMetrics)
        XCTAssertEqual(computeCount, 2)
        XCTAssertEqual(memo.calculationCount, 2)
    }

    @MainActor
    func testUserSizedFixedMetricsSkipTextMeasurement() {
        var input = baseSizingInput()
        input.measuredText = (1...40).map { "Very long wrapped body line \($0)" }.joined(separator: "\n")
        input.title = String(repeating: "A very long header title ", count: 4)
        input.maxSize = CGSize(width: 500, height: 450)
        input.isUserSized = true

        let fixed = ResultCardView.sizingMetrics(for: input)
        XCTAssertEqual(fixed.width, 500)
        XCTAssertEqual(fixed.height, 450)
        XCTAssertEqual(fixed.naturalTextWidth, 0)
        XCTAssertEqual(fixed.naturalHeaderWidth, 0)
        XCTAssertEqual(fixed.fileTextNaturalWidth, 0)
        XCTAssertEqual(fixed.fileTextMeasuredHeight, 0)
        XCTAssertEqual(fixed.naturalContentHeight, 0)

        var narrow = input
        narrow.maxSize = CGSize(width: 200, height: 300)
        let narrowFixed = ResultCardView.sizingMetrics(for: narrow)
        XCTAssertEqual(narrowFixed.width, PopupMetrics.aiCardMinWidth)
        XCTAssertEqual(narrowFixed.height, 300)

        var fileInput = input
        fileInput.fileKind = .text
        fileInput.previewFileText = String(repeating: "File preview text ", count: 20)
        let fixedFile = ResultCardView.sizingMetrics(for: fileInput)
        XCTAssertEqual(fixedFile.width, 500)
        XCTAssertEqual(fixedFile.height, 450)
        XCTAssertEqual(fixedFile.fileTextNaturalWidth, 0)
        XCTAssertEqual(fixedFile.fileTextMeasuredHeight, 0)

        var otherFileInput = input
        otherFileInput.fileKind = .other
        otherFileInput.maxSize = CGSize(width: 200, height: 320)
        let fixedOther = ResultCardView.sizingMetrics(for: otherFileInput)
        XCTAssertEqual(fixedOther.width, 340)
        XCTAssertEqual(fixedOther.height, 320)
    }

    @MainActor
    func testMemoizedSizingMetricsMatchAcrossTextCodeHeaderAndFileCards() {
        let baseInput = baseSizingInput()
        let base = ResultCardView.sizingMetrics(for: baseInput)
        XCTAssertEqual(base, ResultCardView.sizingMetrics(for: baseInput))
        XCTAssertEqual(base.width, PopupMetrics.aiCardMinWidth)
        XCTAssertEqual(base.height, PopupMetrics.aiCardMinHeight)

        var codeInput = baseInput
        codeInput.presentation = .code
        codeInput.measuredText = "let value = " + String(repeating: "longIdentifier", count: 12)
        let code = ResultCardView.sizingMetrics(for: codeInput)
        XCTAssertGreaterThan(code.naturalTextWidth, base.naturalTextWidth)
        XCTAssertGreaterThan(code.width, base.width)
        XCTAssertEqual(code.width, PopupMetrics.aiCardIdealWidth)

        var headerInput = baseInput
        headerInput.title = String(repeating: "Very long header title ", count: 5)
        let header = ResultCardView.sizingMetrics(for: headerInput)
        XCTAssertGreaterThan(header.naturalHeaderWidth, base.naturalHeaderWidth)
        XCTAssertGreaterThan(header.width, base.width)

        var fileInput = baseInput
        fileInput.fileKind = .text
        fileInput.previewFileText = String(repeating: "wide ", count: 30) + "\n" + (1...30).map { "Line \($0)" }.joined(separator: "\n")
        let file = ResultCardView.sizingMetrics(for: fileInput)
        XCTAssertGreaterThan(file.fileTextNaturalWidth, 0)
        XCTAssertGreaterThan(file.height, base.height)
        XCTAssertEqual(file.width, PopupMetrics.aiCardIdealWidth)

        var changedText = baseInput
        changedText.measuredText = (1...20).map { "Wrapped line \($0)" }.joined(separator: "\n")
        let changed = ResultCardView.sizingMetrics(for: changedText)
        XCTAssertGreaterThan(changed.height, base.height)
        XCTAssertNotEqual(changed, base)

        var sized = baseInput
        sized.maxSize = CGSize(width: 500, height: 450)
        sized.isUserSized = true
        let userSized = ResultCardView.sizingMetrics(for: sized)
        XCTAssertEqual(userSized.width, 500)
        XCTAssertEqual(userSized.height, 450)
    }

    @MainActor
    func testImagePreviewDownsamplesLargeRasterAndDoesNotUpscaleSmallImages() throws {
        let largeURL = try writePNG(named: "large.png", width: 2_000, height: 1_000)
        let large = try XCTUnwrap(ResultCardImagePreview.downsampledImage(at: largeURL))
        XCTAssertEqual(large.size.width, 1_600)
        XCTAssertEqual(large.size.height, 800)
        XCTAssertEqual(large.size.width / large.size.height, 2.0, accuracy: 0.01)

        let smallURL = try writePNG(named: "small.png", width: 120, height: 80)
        let small = try XCTUnwrap(ResultCardImagePreview.downsampledImage(at: smallURL))
        XCTAssertLessThanOrEqual(small.size.width, 120)
        XCTAssertLessThanOrEqual(small.size.height, 80)
        XCTAssertEqual(small.size.width / small.size.height, 1.5, accuracy: 0.01)
    }

    @MainActor
    func testImagePreviewStillDecodesSVG() throws {
        let svgURL = tempDir.appendingPathComponent("vector.svg")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="red"/></svg>"#
        try Data(svg.utf8).write(to: svgURL)

        XCTAssertTrue(ResultCardImagePreview.isSVG(svgURL))
        let image = try XCTUnwrap(ResultCardImagePreview.loadPreviewImage(at: svgURL))
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
        XCTAssertEqual(image.size.width / image.size.height, 2.0, accuracy: 0.05)
    }

    @MainActor
    func testFirstDisplayWaitsForBackgroundPDFDocumentBeforeMountingPreview() {
        if case .loading = ResultCardView.pdfFilePreviewState(document: nil, loadFailed: false) {
            // Expected: the placeholder shows instead of mounting PDFPreviewView.
        } else {
            XCTFail("Expected loading state while background metadata has not delivered a document")
        }

        if case .failed = ResultCardView.pdfFilePreviewState(document: nil, loadFailed: true) {
            // Expected fallback to the generic file body.
        } else {
            XCTFail("Expected failed state to fall back to the generic file body")
        }

        let document = PDFDocument()
        if case .ready(let resolved) = ResultCardView.pdfFilePreviewState(document: document, loadFailed: false) {
            XCTAssertTrue(resolved === document)
        } else {
            XCTFail("Expected ready state once the background document is available")
        }
    }

    @MainActor
    func testPDFPreviewUsesProvidedDocumentWithoutReparsingFromDisk() {
        let missingURL = tempDir.appendingPathComponent("missing.pdf")
        let provided = PDFDocument()
        XCTAssertTrue(
            PDFPreviewView.documentToUse(url: missingURL, provided: provided, current: nil) === provided
        )

        let other = PDFDocument()
        XCTAssertTrue(
            PDFPreviewView.documentToUse(url: missingURL, provided: provided, current: other) === provided
        )
        XCTAssertNil(PDFPreviewView.documentToUse(url: missingURL, provided: nil, current: nil))
    }
}
