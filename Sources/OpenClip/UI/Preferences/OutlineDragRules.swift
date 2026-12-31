// OutlineDragRules.swift
// OpenClip
//
// Shared drag destination, dwell eligibility, and gap-insertion rules used by both
// ActionsOutlineCoordinator (AppKit drop delegate) and ActionDragSession (live drag overlay).

import AppKit
import Core

enum OutlineDropOntoOutcome: Equatable {
    /// Neither action is in a group: make one holding both, the target first.
    case makeGroup(withTargetID: String)
    /// The target is already in a custom group: put the dragged action in beside it.
    case joinGroup(id: String, afterMemberID: String)
}

enum OutlineExtensionScope: Equatable {
    case none
    case confined(String)
    case invalid
}

enum OutlineDragRules {
    static func extensionScope(
        for draggedIDs: [String],
        ownerOf: (String) -> String?
    ) -> OutlineExtensionScope {
        let owners = draggedIDs.map(ownerOf)
        guard !owners.isEmpty, owners.allSatisfy({ $0 != nil }) else { return .none }
        let unique = Set(owners.compactMap { $0 })
        return unique.count == 1 ? .confined(unique.first!) : .invalid
    }

    static func canDropIntoAIGroup(draggedIDs: [String], actions: [any Action]) -> Bool {
        guard !draggedIDs.isEmpty else { return false }
        return draggedIDs.allSatisfy { id in
            actions.contains { $0.id == id && ActionIdentity.isAIPreset($0) }
        }
    }

    static func customGroupJoinCandidates(
        draggedIDs: [String],
        def: ActionGroupDef,
        couldJoinGroup: (String, ActionGroupDef) -> Bool
    ) -> [String] {
        draggedIDs.filter { def.memberActionIDs.contains($0) || couldJoinGroup($0, def) }
    }

    static func childDropIndex(childFrames: [NSRect], pointY: CGFloat) -> Int {
        childFrames.filter { pointY > $0.midY }.count
    }

    static func childDropIndex(hoveringChild: Bool, childFrames: [NSRect], pointY: CGFloat) -> Int {
        if hoveringChild && !childFrames.isEmpty {
            return childDropIndex(childFrames: childFrames, pointY: pointY)
        }
        return NSOutlineViewDropOnItemIndex
    }

    /// Moves `id` to an outline gap index, which counts the dragged row while it is still on screen.
    static func reordered(_ members: [String], moving id: String, toChildIndex index: Int) -> [String] {
        guard members.contains(id) else { return members }
        return inserting(members, moving: [id], toChildIndex: index)
    }

    static func inserting(_ members: [String], moving ids: [String], toChildIndex index: Int) -> [String] {
        var seen = Set<String>()
        let moving = ids.filter { seen.insert($0).inserted }
        let gap = min(max(index, 0), members.count)
        let destination = gap - members.prefix(gap).filter { seen.contains($0) }.count
        var result = members.filter { !seen.contains($0) }
        result.insert(contentsOf: moving, at: destination)
        return result
    }

    static func isRootGapAfterGroup(point: NSPoint, lastRow: NSRect, childContentMinX: CGFloat) -> Bool {
        guard point.x >= lastRow.minX, point.x <= lastRow.maxX,
              point.y >= lastRow.maxY - 4, point.y <= lastRow.maxY + 8 else { return false }
        return point.x < childContentMinX || point.y > lastRow.maxY + 2
    }

    /// Name for a drop-created group: the plain name, then numbered once taken.
    static func uniqueGroupTitle(
        base: String,
        numbered: (Int) -> String,
        existing: [String]
    ) -> String {
        let taken = Set(existing)
        guard taken.contains(base) else { return base }
        var index = 2
        while taken.contains(numbered(index)) {
            index += 1
        }
        return numbered(index)
    }

    /// Whether a dragged id may join `def`: a groupable top-level action, not a group or extension group.
    @MainActor
    static func couldJoinGroup(_ id: String, def: ActionGroupDef, coordinator: ActionCoordinator) -> Bool {
        guard id != def.id else { return false }
        guard !coordinator.actionGroupDefs.contains(where: { $0.id == id }) else { return false }
        guard coordinator.isEligibleForGrouping(actionID: id) else { return false }
        guard !def.memberActionIDs.contains(id) else { return false }
        if let action = coordinator.actions.first(where: { $0.id == id }),
           action.chrome.popupBehavior == .showSubActions {
            return false
        }
        return true
    }

    @MainActor
    static func dropOntoOutcome(
        draggedID: String,
        target: OutlineNode,
        coordinator: ActionCoordinator
    ) -> OutlineDropOntoOutcome? {
        guard draggedID != target.id,
              coordinator.isEligibleForGrouping(actionID: draggedID) else { return nil }

        switch target.kind {
        case .standaloneAction(let action):
            guard coordinator.isEligibleForGrouping(actionID: action.id) else { return nil }
            return .makeGroup(withTargetID: action.id)

        case .groupMember(let action, let parentGroupID):
            // Already a sibling: this is a reorder, not a grouping.
            guard let def = coordinator.actionGroupDefs.first(where: { $0.id == parentGroupID }),
                  !def.memberActionIDs.contains(draggedID) else { return nil }
            return .joinGroup(id: parentGroupID, afterMemberID: action.id)

        case .customGroup, .extensionGroup, .extensionSubAction, .packageHeader:
            return nil
        }
    }
}
