// ResultCardFilePreviewLoader.swift
// OpenClip
//
// Async off-main-actor loader for file, image, PDF, and text previews in ResultCardView.
import AppKit
import Core
import ImageIO
import PDFKit
import SDWebImageSVGCoder
import UniformTypeIdentifiers

struct FilePreviewState: @unchecked Sendable {
    var url: URL?
    var image: NSImage?
    var icon: NSImage?
    var sizeText = ""
    var typeText = ""
    var text: String?
    var textFailed = false
    var textTruncated = false
    var pageSize: CGSize?
    var pdfDocument: PDFDocument?
    var pdfFailed = false
    var hasAttemptedLoad = false

    static let initial = FilePreviewState()
}

enum ResultCardImagePreview {
    static let maxPixelSize = 1600

    static func isSVG(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "svg"
    }

    static func downsampledImage(at url: URL, maxPixelSize: Int = maxPixelSize) -> NSImage? {
        guard maxPixelSize > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let cappedSize = min(maxPixelSize, sourceMaxPixelDimension(source) ?? maxPixelSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: cappedSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        )
    }

    static func loadPreviewImage(at url: URL) -> NSImage? {
        if !isSVG(url), let image = downsampledImage(at: url) {
            return image
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let image = SDImageSVGCoder.shared.decodedImage(with: data, options: nil) {
            return image
        }
        return NSImage(data: data)
    }

    private static func sourceMaxPixelDimension(_ source: CGImageSource) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        return max(width, height)
    }
}

enum ResultCardFilePreviewLoader {
    static let textPreviewByteLimit = 100_000

    enum PDFFilePreviewState {
        case loading
        case failed
        case ready(PDFDocument)
    }

    static func pdfFilePreviewState(document: PDFDocument?, loadFailed: Bool) -> PDFFilePreviewState {
        if loadFailed { return .failed }
        guard let document else { return .loading }
        return .ready(document)
    }

    /// Loads file preview data and metadata off the main actor, returning nil if cancelled.
    static func load(for file: FileOutputPayload) async -> FilePreviewState? {
        let url = file.url
        let kind = file.kind
        let task = Task.detached(priority: .userInitiated) { () -> FilePreviewState? in
            if Task.isCancelled { return nil }
            var state = FilePreviewState(url: url)

            switch kind {
            case .image:
                state.image = ResultCardImagePreview.loadPreviewImage(at: url)
            case .pdf:
                if let document = PDFDocument(url: url), let page = document.page(at: 0) {
                    state.pdfDocument = document
                    state.pageSize = ResultCardSizingEngine.displayPageSize(
                        cropBox: page.bounds(for: .cropBox).size,
                        rotation: page.rotation
                    )
                } else {
                    state.pdfFailed = true
                }
            case .text:
                if let handle = try? FileHandle(forReadingFrom: url) {
                    var data = (try? handle.read(upToCount: textPreviewByteLimit + 1)) ?? Data()
                    try? handle.close()
                    if data.count > textPreviewByteLimit {
                        data = data.prefix(textPreviewByteLimit)
                        state.textTruncated = true
                    }
                    if let decoded = String(data: data, encoding: .utf8) {
                        state.text = decoded
                    } else {
                        state.textFailed = true
                    }
                } else {
                    state.textFailed = true
                }
            case .other:
                break
            }

            if Task.isCancelled { return nil }

            state.icon = NSWorkspace.shared.icon(forFile: url.path)

            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int64 {
                state.sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            }

            if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
                state.typeText = type.localizedDescription ?? type.preferredFilenameExtension?.uppercased() ?? "File"
            } else {
                let ext = url.pathExtension.uppercased()
                state.typeText = ext.isEmpty ? "File" : "\(ext) File"
            }

            if Task.isCancelled { return nil }
            state.hasAttemptedLoad = true
            return state
        }

        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
