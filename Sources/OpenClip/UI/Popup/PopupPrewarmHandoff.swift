// PopupPrewarmHandoff.swift
// OpenClip
//
// Presentation-scoped work shared from selection prewarm into the popup controller.
import Core

struct PopupPrewarmHandoff {
    let selectionText: String
    let sourceBundleID: String?
    let pasteTargetAvailable: Bool?
    let visibilityMemo: VisibilityMemo
    let searchCatalog: [any Action]

    func matches(_ selection: SelectionContext) -> Bool {
        selection.text == selectionText
            && selection.sourceApp.bundleID == sourceBundleID
            && selection.pasteTargetAvailable == pasteTargetAvailable
    }
}
