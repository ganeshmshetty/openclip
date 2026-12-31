// ActionManifestEditor.swift
// OpenClip
//
// Nonisolated helpers for locating extension manifests, sniffing script output capability, and
// rebuilding/persisting action metadata edits.
import Foundation
import Core

enum ActionManifestEditor {
    /// Finds the directory-backed manifest entry for the action; standalone scripts return nil (read-only).
    nonisolated static func locateManifest(
        for action: any Action,
        in directory: URL = Constants.extensionsDirectory
    ) -> LocatedManifest? {
        ExtensionManifestStore.locateManifest(for: action, in: directory)
    }

    /// True when the located entry is `actionID` itself; group members resolve to the parent group's index,
    /// so writing there would rename the whole group.
    nonisolated static func locatedEntryBacks(actionID: String, in state: LocatedManifest) -> Bool {
        guard state.manifest.actions.indices.contains(state.targetIndex) else { return false }
        let meta = state.manifest.actions[state.targetIndex]
        return ExtensionManager.uniformActionID(
            metadata: meta,
            manifest: state.manifest,
            index: state.targetIndex
        ) == actionID
    }

    /// Resolves `ExtensionActionMetadata` for `actionID`, searching group `subActions` when needed.
    nonisolated static func targetMetadata(for actionID: String, in state: LocatedManifest) -> ExtensionActionMetadata? {
        guard state.manifest.actions.indices.contains(state.targetIndex) else { return nil }
        let topMeta = state.manifest.actions[state.targetIndex]
        let topID = ExtensionManager.uniformActionID(metadata: topMeta, manifest: state.manifest, index: state.targetIndex)
        if topID == actionID {
            return topMeta
        }
        func searchSubActions(_ subActions: [ExtensionActionMetadata], parentID: String) -> ExtensionActionMetadata? {
            for (subIndex, sub) in subActions.enumerated() {
                let subID = "\(parentID).\(sub.id ?? String(subIndex))"
                if subID == actionID {
                    return sub
                }
                if let nested = sub.subActions, let found = searchSubActions(nested, parentID: subID) {
                    return found
                }
            }
            return nil
        }
        if let subActions = topMeta.subActions {
            return searchSubActions(subActions, parentID: topID)
        }
        return topMeta
    }

    nonisolated static func scriptContent(for meta: ExtensionActionMetadata, in state: LocatedManifest) -> String? {
        if let code = meta.scriptCode, !code.isEmpty {
            return code
        }
        if let scriptName = meta.script, !scriptName.isEmpty {
            let fileURL = state.manifestURL.deletingLastPathComponent().appendingPathComponent(scriptName)
            return try? String(contentsOf: fileURL, encoding: .utf8)
        }
        return nil
    }

    /// Only GUI-authored custom actions (`com.custom.<id>`) allow logic editing; other packages stay read-only.
    nonisolated static func isLogicEditable(manifestIdentifier: String) -> Bool {
        manifestIdentifier.hasPrefix(Constants.customIdentifierPrefix)
    }

    nonisolated static func unwrapBase(_ action: any Action) -> any Action {
        var cur = action
        while true {
            if let decorated = cur as? DecoratedAction { cur = decorated.base; continue }
            if let rich = cur as? RichInputAction { cur = rich.base; continue }
            break
        }
        return cur
    }

    /// Pure/off-main output-capability calculation. Disk reads only happen when called from the
    /// detached manifest/script loader, never from `body`.
    nonisolated static func computeCanProduceTextOutput(
        for action: any Action,
        manifestState: LocatedManifest?,
        customIsOpenURL: Bool
    ) -> Bool {
        if action.chrome.displayOnly { return false }
        if ActionIdentity.isAIPreset(action) { return false }
        if action.chrome.outputKind == .text || action.chrome.outputKind == .dynamic {
            return true
        }
        if action.chrome.outputKind == .none || action.chrome.outputKind == .file || action.chrome.outputKind == .color {
            return false
        }
        if ActionIdentity.isBuiltin(action) { return false }
        if action.chrome.launchesAI { return true }
        if action is CustomAction {
            return !customIsOpenURL
        }
        if let state = manifestState,
           let meta = targetMetadata(for: action.id, in: state) {
            switch meta.kind {
            case .textSnippet:
                return true
            case .url, .webSearch, .keyPress, .service, .shortcut, .group:
                return false
            case .applescript:
                if let code = scriptContent(for: meta, in: state) {
                    return ScriptOutputSniffers.appleScriptProducesText(code: code)
                }
                return true
            case .shellInline, .scriptFile:
                if let code = scriptContent(for: meta, in: state) {
                    return ScriptOutputSniffers.shellProducesText(code: code)
                }
                return true
            case .js:
                if let code = scriptContent(for: meta, in: state) {
                    return ScriptOutputSniffers.jsProducesText(code: code)
                }
                return true
            }
        }
        let base = unwrapBase(action)
        if let jsAction = base as? JavaScriptAction {
            return ScriptOutputSniffers.jsProducesText(code: jsAction.scriptCode)
        }
        if let asAction = base as? AppleScriptAction {
            return ScriptOutputSniffers.appleScriptProducesText(code: asAction.appleScriptCode)
        }
        if let scriptAction = base as? ScriptAction {
            if let content = try? String(contentsOf: scriptAction.scriptURL, encoding: .utf8) {
                return ScriptOutputSniffers.shellProducesText(code: content)
            }
            return true
        }
        return false
    }

    nonisolated static func writeChanges(
        in state: LocatedManifest,
        title: String,
        iconSymbol: String,
        initialIconSymbol: String,
        draft: CustomActionDraft
    ) throws {
        let meta = state.manifest.actions[state.targetIndex]
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only rewrite the icon when changed, so local-file icons on extension actions aren't clobbered.
        let finalIcon = (iconSymbol != initialIconSymbol && !iconSymbol.isEmpty) ? iconSymbol : meta.icon

        let newURL: String?
        let newType: String
        let newScriptCode: String?
        switch draft.kind {
        case .openURL:
            newURL = draft.urlTemplate
            newType = "url"
            newScriptCode = nil
        case .textSnippet:
            newURL = nil
            newType = "textsnippet"
            newScriptCode = draft.snippetTemplate
        case .shellScript:
            newURL = nil
            newType = "shell"
            newScriptCode = draft.shellScript
        case .javaScript:
            newURL = nil
            newType = "javascript"
            newScriptCode = draft.javaScript
        }

        let updatedMeta = rebuiltActionMetadata(
            from: meta,
            title: finalTitle.isEmpty ? meta.title : finalTitle,
            icon: finalIcon,
            url: newURL,
            type: newType,
            scriptCode: newScriptCode,
            isAsync: draft.kind == .javaScript ? draft.jsIsAsync : meta.isAsync,
            keepLocalizedTitle: finalTitle.isEmpty || finalTitle == meta.title || finalTitle == meta.localizedTitle?.resolve()
        )
        let updatedManifest = replacingAction(in: state.manifest, at: state.targetIndex, with: updatedMeta)
        try ExtensionManifestStore.writeManifest(updatedManifest, to: state.manifestURL)
    }

    nonisolated static func rebuiltActionMetadata(
        from meta: ExtensionActionMetadata,
        title: String?,
        icon: String?,
        url: String?,
        type: String?,
        scriptCode: String?,
        isAsync: Bool?,
        keepLocalizedTitle: Bool
    ) -> ExtensionActionMetadata {
        ExtensionActionMetadata(
            id: meta.id,
            title: title,
            icon: icon,
            script: meta.script,
            url: url,
            regex: meta.regex,
            type: type,
            scriptCode: scriptCode,
            requirements: meta.requirements,
            isAsync: isAsync,
            options: meta.options,
            subActions: meta.subActions,
            keyPress: meta.keyPress,
            serviceName: meta.serviceName,
            shortcutName: meta.shortcutName,
            menuRelevance: meta.menuRelevance,
            loading: meta.loading,
            loadingMessage: meta.loadingMessage,
            secondary: meta.secondary,
            toast: meta.toast,
            secondaryToast: meta.secondaryToast,
            keywords: meta.keywords,
            inline: meta.inline,
            displayOnly: meta.displayOnly,
            localizedTitle: keepLocalizedTitle ? meta.localizedTitle : nil,
            localizedLoadingMessage: meta.localizedLoadingMessage,
            output: meta.output,
            result: meta.result,
            presentation: meta.presentation,
            captureRtf: meta.captureRtf,
            captureHtml: meta.captureHtml,
            contextual: meta.contextual,
            display: meta.display
        )
    }

    nonisolated static func replacingAction(
        in manifest: ExtensionMetadata,
        at index: Int,
        with updatedMeta: ExtensionActionMetadata
    ) -> ExtensionMetadata {
        var actions = manifest.actions
        actions[index] = updatedMeta
        return ExtensionMetadata(
            identifier: manifest.identifier,
            name: manifest.name,
            actions: actions,
            options: manifest.options,
            version: manifest.version,
            capabilities: manifest.capabilities,
            minOpenClipVersion: manifest.minOpenClipVersion,
            keywords: manifest.keywords,
            localizedName: manifest.localizedName,
            description: manifest.description,
            localizedDescription: manifest.localizedDescription,
            author: manifest.author,
            output: manifest.output,
            result: manifest.result,
            presentation: manifest.presentation,
            display: manifest.display
        )
    }
}
