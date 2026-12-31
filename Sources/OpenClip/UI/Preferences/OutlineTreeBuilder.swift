// OutlineTreeBuilder.swift
// OpenClip
//
// Tree node model, signature computation, and pure tree construction for ActionsOutlineView.

import AppKit
import Core

@MainActor
final class OutlineNode: NSObject {
    enum Kind {
        case customGroup(ActionGroupDef, any Action)
        case extensionGroup(any Action)
        case standaloneAction(any Action)
        case packageHeader(packageID: String, title: String, gatedReason: ExtensionGateReason?)
        case groupMember(action: any Action, parentGroupID: String)
        case extensionSubAction(action: any Action, parentGroupID: String)
    }

    let id: String
    let kind: Kind
    let children: [OutlineNode]
    let signature: String

    init(
        id: String,
        kind: Kind,
        children: [OutlineNode] = [],
        customization: ActionCustomizationManager,
        disabledActionIDs: Set<String> = [],
        disabledPackages: Set<String> = []
    ) {
        self.id = id
        self.kind = kind
        self.children = children
        self.signature = Self.computeSignature(
            id: id,
            kind: kind,
            children: children,
            using: customization,
            disabledActionIDs: disabledActionIDs,
            disabledPackages: disabledPackages
        )
        super.init()
    }

    /// For tests and synthetic nodes with an explicit signature.
    init(id: String, kind: Kind, children: [OutlineNode] = [], signature: String = "") {
        self.id = id
        self.kind = kind
        self.children = children
        self.signature = signature.isEmpty ? id : signature
        super.init()
    }

    var isGroup: Bool {
        switch kind {
        case .customGroup, .extensionGroup: return true
        default: return false
        }
    }

    var isCustomGroup: Bool {
        switch kind {
        case .customGroup: return true
        default: return false
        }
    }

    var action: (any Action)? {
        switch kind {
        case .customGroup(_, let action): return action
        case .extensionGroup(let action): return action
        case .standaloneAction(let action): return action
        case .groupMember(let action, _): return action
        case .extensionSubAction(let action, _): return action
        case .packageHeader: return nil
        }
    }

    var groupDef: ActionGroupDef? {
        switch kind {
        case .customGroup(let def, _): return def
        default: return nil
        }
    }

    override var hash: Int { id.hashValue }
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? OutlineNode else { return false }
        return id == other.id
    }

    private static func computeSignature(
        id: String,
        kind: Kind,
        children: [OutlineNode],
        using customization: ActionCustomizationManager,
        disabledActionIDs: Set<String> = [],
        disabledPackages: Set<String> = []
    ) -> String {
        var sig = id + ":"
        switch kind {
        case .customGroup(let def, let action):
            let p = customization.presented(action, surface: .table)
            let dis = disabledActionIDs.contains(def.id)
            sig += "cg:\(def.title):\(def.iconName):\(def.memberActionIDs.joined(separator: ",")):\(p.title):\(String(describing: p.icon)):dis=\(dis)"
        case .extensionGroup(let action):
            let p = customization.presented(action, surface: .table)
            let dis = disabledActionIDs.contains(action.id) || (ActionIdentity.extensionPackageID(of: action).map { disabledPackages.contains($0) } ?? false)
            sig += "eg:\(p.title):\(String(describing: p.icon)):dis=\(dis)"
        case .standaloneAction(let action):
            let p = customization.presented(action, surface: .table)
            let dis = disabledActionIDs.contains(action.id) || (ActionIdentity.extensionPackageID(of: action).map { disabledPackages.contains($0) } ?? false)
            sig += "sa:\(p.title):\(String(describing: p.icon)):dis=\(dis)"
        case .packageHeader(let pkgID, let title, let gatedReason):
            let dis = disabledPackages.contains(pkgID)
            sig += "ph:\(pkgID):\(title):\(String(describing: gatedReason)):dis=\(dis)"
        case .groupMember(let action, let parentGroupID):
            let p = customization.presented(action, surface: .table)
            let dis = disabledActionIDs.contains(action.id) || disabledActionIDs.contains(parentGroupID)
                || (ActionIdentity.extensionPackageID(of: action).map { disabledPackages.contains($0) } ?? false)
            sig += "gm:\(parentGroupID):\(p.title):\(String(describing: p.icon)):dis=\(dis)"
        case .extensionSubAction(let action, let parentGroupID):
            let p = customization.presented(action, surface: .table)
            let dis = disabledActionIDs.contains(action.id) || disabledActionIDs.contains(parentGroupID)
                || (ActionIdentity.extensionPackageID(of: action).map { disabledPackages.contains($0) } ?? false)
            // Options are part of the signature so a hot-reloaded manifest re-renders the settings cog.
            let optionsSig = action.actionOptions.map { opt in
                "\(opt.identifier):\(opt.type.rawValue):\(opt.label):\(opt.defaultValue ?? ""):\(opt.options?.joined(separator: "|") ?? "")"
            }.joined(separator: ",")
            sig += "es:\(parentGroupID):\(p.title):\(String(describing: p.icon)):\(optionsSig):dis=\(dis)"
        }
        if !children.isEmpty {
            sig += "[" + children.map(\.signature).joined(separator: ";") + "]"
        }
        return sig
    }

    static func treesEqual(_ a: [OutlineNode], _ b: [OutlineNode]) -> Bool {
        guard a.count == b.count else { return false }
        for i in 0..<a.count {
            if a[i].signature != b[i].signature {
                return false
            }
        }
        return true
    }

    static func treesEqual(_ a: [OutlineNode], _ b: [OutlineNode], using customization: ActionCustomizationManager) -> Bool {
        treesEqual(a, b)
    }
}

@MainActor
enum OutlineTreeBuilder {
    static func build(
        actions: [any Action],
        groupDefs: [ActionGroupDef],
        standaloneAIActionIDs: Set<String>,
        searchQuery: String,
        customization: ActionCustomizationManager,
        bindingStore: ActionBindingStore = .shared,
        disabledActionIDs: Set<String>,
        disabledPackages: Set<String>
    ) -> [OutlineNode] {
        let needle = ActionSearchMatcher.normalizedNeedle(searchQuery)

        func matchesAction(_ action: any Action) -> Bool {
            ActionSearchMatcher.matches(action, needle: needle, customization: customization, bindingStore: bindingStore)
        }

        func makeNode(id: String, kind: OutlineNode.Kind, children: [OutlineNode] = []) -> OutlineNode {
            OutlineNode(
                id: id,
                kind: kind,
                children: children,
                customization: customization,
                disabledActionIDs: disabledActionIDs,
                disabledPackages: disabledPackages
            )
        }

        func makeCustomGroupNode(def: ActionGroupDef, action: any Action) -> OutlineNode? {
            let groupMatches = ActionSearchMatcher.matchesGroupTitle(def.title, needle: needle)
            let memberNodes: [OutlineNode] = def.memberActionIDs.compactMap { memberID in
                guard let memberAction = actions.first(where: { $0.id == memberID }) else { return nil }
                if !needle.isEmpty && !groupMatches && !matchesAction(memberAction) { return nil }
                return makeNode(id: memberID, kind: .groupMember(action: memberAction, parentGroupID: def.id))
            }
            guard needle.isEmpty || groupMatches || !memberNodes.isEmpty else { return nil }
            return makeNode(id: def.id, kind: .customGroup(def, action), children: memberNodes)
        }

        let groupPackageIDs = Set(
            actions
                .filter { $0.chrome.popupBehavior == .showSubActions }
                .compactMap { ActionIdentity.extensionPackageID(of: $0) }
        )

        var memberToCustomGroup: [String: ActionGroupDef] = [:]
        for def in groupDefs {
            for memberID in def.memberActionIDs {
                memberToCustomGroup[memberID] = def
            }
        }

        var newRoots: [OutlineNode] = []
        var seenCustomGroups = Set<String>()
        var seenPackages = Set<String>()

        for action in actions {
            if ActionIdentity.isAIPreset(action), !standaloneAIActionIDs.contains(action.id) { continue }

            if let def = groupDefs.first(where: { $0.id == action.id }) {
                seenCustomGroups.insert(def.id)
                if let groupNode = makeCustomGroupNode(def: def, action: action) {
                    newRoots.append(groupNode)
                }
                continue
            }

            if memberToCustomGroup[action.id] != nil {
                continue
            }

            if action.chrome.popupBehavior == .showSubActions {
                let groupMatches = matchesAction(action)
                let subActionNodes: [OutlineNode] = actions.compactMap { sub in
                    guard sub.id != action.id && sub.id.hasPrefix(action.id + ".") else { return nil }
                    if !needle.isEmpty && !groupMatches && !matchesAction(sub) { return nil }
                    return makeNode(id: sub.id, kind: .extensionSubAction(action: sub, parentGroupID: action.id))
                }
                if needle.isEmpty || groupMatches || !subActionNodes.isEmpty {
                    newRoots.append(makeNode(id: action.id, kind: .extensionGroup(action), children: subActionNodes))
                }
                continue
            }

            if let pkgID = ActionIdentity.extensionPackageID(of: action), groupPackageIDs.contains(pkgID) {
                continue
            }

            if let pkgID = ActionIdentity.extensionPackageID(of: action) {
                let pkgActions = actions.filter { ActionIdentity.extensionPackageID(of: $0) == pkgID }
                if pkgActions.count >= 2 && !seenPackages.contains(pkgID) {
                    let anyMatches = needle.isEmpty || pkgActions.contains { matchesAction($0) }
                    if anyMatches {
                        seenPackages.insert(pkgID)
                        let title: String
                        if case .extensionPkg(let name) = action.chrome.badge {
                            title = name
                        } else {
                            title = pkgID
                        }
                        let gatedReason = (action as? GatedExtensionAction)?.reason
                        newRoots.append(makeNode(
                            id: "pkg.\(pkgID)",
                            kind: .packageHeader(packageID: pkgID, title: title, gatedReason: gatedReason)
                        ))
                    }
                }
            }

            if action.chrome.launchesAI {
                let aiPresets = SubActionResolver().subActions(of: action, in: actions)
                guard !aiPresets.isEmpty else { continue }
                let groupMatches = matchesAction(action)
                let subActionNodes: [OutlineNode] = aiPresets.compactMap { preset in
                    if !needle.isEmpty && !groupMatches && !matchesAction(preset) { return nil }
                    return makeNode(id: preset.id, kind: .groupMember(action: preset, parentGroupID: action.id))
                }
                if needle.isEmpty || groupMatches || !subActionNodes.isEmpty {
                    newRoots.append(makeNode(id: action.id, kind: .extensionGroup(action), children: subActionNodes))
                }
                continue
            }

            if matchesAction(action) {
                newRoots.append(makeNode(id: action.id, kind: .standaloneAction(action)))
            }
        }

        // Groups whose parent action appears only after lookup fallback.
        for def in groupDefs where !seenCustomGroups.contains(def.id) {
            if let dummyAction = actions.first(where: { $0.id == def.id }),
               let groupNode = makeCustomGroupNode(def: def, action: dummyAction) {
                newRoots.append(groupNode)
            }
        }

        return newRoots
    }
}
