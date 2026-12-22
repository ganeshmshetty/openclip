import SwiftUI
import PDFKit

struct PDFPreviewView: NSViewRepresentable {
    let url: URL
    let document: PDFDocument?

    init(url: URL, document: PDFDocument? = nil) {
        self.url = url
        self.document = document
    }

    static func documentToUse(
        url: URL,
        provided: PDFDocument?,
        current: PDFDocument?
    ) -> PDFDocument? {
        if let provided { return provided }
        if let current, current.documentURL == url { return current }
        return PDFDocument(url: url)
    }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        // Match the crop box the card sizes against, and separate stacked pages so a white page
        // doesn't blend into a light card surface.
        view.displayBox = .cropBox
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = true
        view.backgroundColor = .clear
        if let document {
            view.document = document
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        let target = Self.documentToUse(
            url: url,
            provided: document,
            current: nsView.document
        )
        if nsView.document !== target {
            nsView.document = target
        }
    }
}
