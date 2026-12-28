// ActionDragReorder.swift
// OpenClip
//
// Drag-reordering for the Actions outline. The list stays static while a row is dragged: a
// floating snapshot follows the pointer, an insertion line marks the gap, a dwell on a group or
// action switches the drop to "into", and trackpad haptics tick on gap/dwell/commit transitions.
// Drop semantics stay in ActionsOutlineCoordinator.

import AppKit
import Core

// MARK: - Haptics

enum HapticFeedbackPattern {
    case alignment
    case levelChange
    case generic
}

@MainActor
protocol HapticFeedbackPerforming: AnyObject {
    func perform(_ pattern: HapticFeedbackPattern)
}

@MainActor
final class SystemHapticFeedback: HapticFeedbackPerforming {
    static let shared = SystemHapticFeedback()

    func perform(_ pattern: HapticFeedbackPattern) {
        let nsPattern: NSHapticFeedbackManager.FeedbackPattern
        switch pattern {
        case .alignment: nsPattern = .alignment
        case .levelChange: nsPattern = .levelChange
        case .generic: nsPattern = .generic
        }
        NSHapticFeedbackManager.defaultPerformer.perform(nsPattern, performanceTime: .now)
    }
}

// MARK: - Targets and payload

struct ActionDragPayload: Equatable {
    /// IDs must follow the outline's row order.
    let ids: [String]
}

enum ActionDragTarget: Equatable {
    /// Root-level gap index in the pre-removal outline convention.
    case rootGap(Int)
    /// Gap inside an expanded group's children, pre-removal convention.
    case childGap(parentID: String, index: Int)
    /// Drop into a group after the dwell; `childIndex` is a gap or -1 to append.
    case intoGroup(groupID: String, childIndex: Int)
    /// Drop onto a standalone action to pair the two into a new group.
    case makeGroup(targetID: String)

    var isDwellTarget: Bool {
        switch self {
        case .intoGroup, .makeGroup: return true
        default: return false
        }
    }

    var dwellKey: String? {
        switch self {
        case .intoGroup(let groupID, _): return "into:\(groupID)"
        case .makeGroup(let targetID): return "make:\(targetID)"
        default: return nil
        }
    }
}

// MARK: - Overlay views

@MainActor
final class InsertionIndicatorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        let centerY = bounds.midY
        let ringRadius: CGFloat = 2.6
        let ring = NSBezierPath(ovalIn: NSRect(
            x: 4.5 - ringRadius,
            y: centerY - ringRadius,
            width: ringRadius * 2,
            height: ringRadius * 2
        ))
        ring.lineWidth = 1.5
        NSColor.controlAccentColor.setStroke()
        ring.stroke()
        let lineRect = NSRect(x: 11.5, y: centerY - 1, width: max(0, bounds.width - 11.5), height: 2)
        NSBezierPath(roundedRect: lineRect, xRadius: 1, yRadius: 1).fill()
    }
}

@MainActor
final class DragSnapshotView: NSView {
    private let images: [NSImage]

    init(images: [NSImage], width: CGFloat) {
        self.images = images
        let height = images.reduce(0) { $0 + $1.size.height }
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        alphaValue = 0.94
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let clipPath = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        var fill = NSColor.windowBackgroundColor
        if let resolved = fill.usingColorSpace(.sRGB) {
            fill = NSColor(srgbRed: resolved.redComponent, green: resolved.greenComponent, blue: resolved.blueComponent, alpha: 0.68)
        }
        fill.setFill()
        clipPath.fill()
        var y: CGFloat = 0
        for image in images {
            let height = image.size.height
            image.draw(
                in: NSRect(x: 0, y: y, width: bounds.width, height: height),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )
            y += height
        }
        NSGraphicsContext.restoreGraphicsState()
        let outlinePath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        outlinePath.lineWidth = 1
        outlinePath.stroke()
    }
}

// MARK: - Drag session

@MainActor
final class ActionDragSession: NSObject {
    private struct SessionRow {
        let nodeID: String
        let parentID: String?
        let rootID: String
        let level: Int
        let frame: NSRect
        let node: OutlineNode
    }

    private enum ExtensionScope {
        case none
        case confined(String)
        case invalid
    }

    private struct DwellResolution {
        let liveTarget: ActionDragTarget?
        let dwellCandidate: ActionDragTarget?
    }

    private struct RootBlock {
        let id: String
        let originalIndex: Int
        let minY: CGFloat
        let maxY: CGFloat
        var midY: CGFloat { (minY + maxY) / 2 }
    }

    private weak var outlineView: ActionsOutlineTableView?
    private let coordinator: ActionsOutlineCoordinator
    private let payload: ActionDragPayload
    private let haptics: HapticFeedbackPerforming
    private let rows: [SessionRow]
    private let rowByID: [String: SessionRow]
    private let rootNodes: [OutlineNode]
    private let movableIDs: Set<String>
    private let uniformChildParentID: String?
    private let extensionScope: ExtensionScope
    private let grabOffset: NSPoint
    private let snapshotView: DragSnapshotView
    private let indicatorView = InsertionIndicatorView()
    private let sourceRect: NSRect
    private let sourceRowIndexes: Set<Int>

    private var lastWindowPoint: NSPoint
    private var currentTarget: ActionDragTarget?
    private var hasResolvedOnce = false
    private var isFinished = false

    private var pendingDwellKey: String?
    private var pendingDwellTarget: ActionDragTarget?
    private var pendingDwellPoint: NSPoint?
    private var dwellTask: Task<Void, Never>?
    private var activeDwellKey: String?
    private var activeDwellTarget: ActionDragTarget?

    private var scrollTimer: Timer?

    init?(
        outlineView: ActionsOutlineTableView,
        coordinator: ActionsOutlineCoordinator,
        payload: ActionDragPayload,
        initialPoint: NSPoint,
        haptics: HapticFeedbackPerforming
    ) {
        let rowCount = outlineView.numberOfRows
        guard rowCount > 0 else { return nil }
        var builtRows: [SessionRow] = []
        for row in 0..<rowCount {
            guard let node = outlineView.item(atRow: row) as? OutlineNode else { continue }
            let parentNode = outlineView.parent(forItem: node) as? OutlineNode
            let frame = outlineView.rect(ofRow: row)
            builtRows.append(SessionRow(
                nodeID: node.id,
                parentID: parentNode?.id,
                rootID: parentNode?.id ?? node.id,
                level: outlineView.level(forRow: row),
                frame: frame,
                node: node
            ))
        }
        guard !builtRows.isEmpty else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: builtRows.map { ($0.nodeID, $0) })
        let roots = coordinator.rootNodes

        let owners = payload.ids.map { coordinator.extensionGroupID(ofSubActionWithID: $0) }
        let scope: ExtensionScope
        if !owners.isEmpty, owners.allSatisfy({ $0 != nil }) {
            let unique = Set(owners.compactMap { $0 })
            scope = unique.count == 1 ? .confined(unique.first!) : .invalid
        } else {
            scope = .none
        }
        let movable: Set<String>
        if case .none = scope {
            movable = Set(payload.ids.filter { id in
                byID[id] != nil && coordinator.extensionGroupID(ofSubActionWithID: id) == nil
            })
        } else {
            movable = []
        }
        var uniformParent: String?
        let movableRows = movable.compactMap { byID[$0] }
        if !movableRows.isEmpty, movableRows.allSatisfy({ $0.parentID != nil }) {
            let parents = Set(movableRows.map { $0.parentID! })
            if parents.count == 1 { uniformParent = parents.first }
        }
        let sourceRows = builtRows.filter { payload.ids.contains($0.nodeID) }
        guard !sourceRows.isEmpty else { return nil }
        let firstFrame = sourceRows[0].frame
        let images = sourceRows.compactMap { row -> NSImage? in
            guard let index = builtRows.firstIndex(where: { $0.nodeID == row.nodeID }) else { return nil }
            return Self.renderRowImage(outlineView: outlineView, row: index)
        }
        guard !images.isEmpty else { return nil }
        let snapshotWidth = images.map(\.size.width).max() ?? max(outlineView.bounds.width, 200)
        let snapshotHeight = images.reduce(0) { $0 + $1.size.height }

        self.outlineView = outlineView
        self.coordinator = coordinator
        self.payload = payload
        self.haptics = haptics
        self.rows = builtRows
        self.rowByID = byID
        self.rootNodes = roots
        self.movableIDs = movable
        self.uniformChildParentID = uniformParent
        self.extensionScope = scope
        let rawGrabY = initialPoint.y - firstFrame.minY
        self.grabOffset = NSPoint(
            x: initialPoint.x - firstFrame.minX,
            y: min(max(0, rawGrabY), snapshotHeight > 0 ? snapshotHeight : firstFrame.height)
        )
        self.snapshotView = DragSnapshotView(images: images, width: snapshotWidth)
        self.sourceRect = NSRect(x: firstFrame.minX, y: firstFrame.minY, width: snapshotWidth, height: snapshotHeight)
        self.sourceRowIndexes = Set(sourceRows.compactMap { row in
            builtRows.firstIndex { $0.nodeID == row.nodeID }
        })
        self.lastWindowPoint = .zero
        super.init()
    }

    private static func renderRowImage(outlineView: ActionsOutlineTableView, row: Int) -> NSImage? {
        let view = outlineView.rowView(atRow: row, makeIfNecessary: false)
            ?? outlineView.rowView(atRow: row, makeIfNecessary: true)
        guard let view else { return nil }
        let rect = view.bounds
        guard rect.width > 1, rect.height > 1, let rep = view.bitmapImageRepForCachingDisplay(in: rect) else {
            return nil
        }
        let rowView = view as? OutlineTableRowView
        let wasSnapshotRendering = rowView?.isSnapshotRendering ?? false
        rowView?.isSnapshotRendering = true
        view.cacheDisplay(in: rect, to: rep)
        rowView?.isSnapshotRendering = wasSnapshotRendering
        rep.size = rect.size
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: Lifecycle

    func begin(windowPoint: NSPoint) {
        guard let outlineView, !isFinished else { return }
        outlineView.enumerateAvailableRowViews { rowView, _ in
            rowView.wantsLayer = true
        }
        outlineView.beginSuppressingRowHighlights(sourceRowIndexes)
        outlineView.addSubview(snapshotView, positioned: .above, relativeTo: nil)

        let timer = Timer(timeInterval: 1.0 / 60.0, target: self, selector: #selector(scrollTick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer

        update(windowPoint: windowPoint, fromScroll: false)
    }

    func update(windowPoint: NSPoint, fromScroll: Bool = false) {
        guard !isFinished, let outlineView else { return }
        lastWindowPoint = windowPoint
        updateSnapshotFrame()
        let point = outlineView.convert(windowPoint, from: nil)
        let resolution = resolve(at: point)
        var suppressHaptic = !hasResolvedOnce
        let candidate = resolution.dwellCandidate
        let candidateKey = candidate?.dwellKey

        if let activeKey = activeDwellKey {
            if candidateKey == activeKey, let candidate {
                activeDwellTarget = candidate
            } else {
                activeDwellKey = nil
                activeDwellTarget = nil
                haptics.perform(.levelChange)
                suppressHaptic = true
                resetPendingDwell()
                if let candidate {
                    pendingDwellKey = candidateKey
                    pendingDwellTarget = candidate
                    pendingDwellPoint = point
                    scheduleDwellActivation(key: candidateKey ?? "")
                }
            }
        } else if candidateKey != pendingDwellKey {
            resetPendingDwell()
            pendingDwellKey = candidateKey
            pendingDwellTarget = candidate
            pendingDwellPoint = candidate == nil ? nil : point
            if let candidateKey {
                scheduleDwellActivation(key: candidateKey)
            }
        } else {
            pendingDwellTarget = candidate
            if let candidateKey {
                if let anchor = pendingDwellPoint, hypot(point.x - anchor.x, point.y - anchor.y) > 4 {
                    pendingDwellPoint = point
                    scheduleDwellActivation(key: candidateKey)
                } else if pendingDwellPoint == nil {
                    pendingDwellPoint = point
                }
            }
        }

        let finalTarget: ActionDragTarget?
        if let activeDwellTarget {
            finalTarget = activeDwellTarget
        } else {
            finalTarget = resolution.liveTarget
        }
        hasResolvedOnce = true
        setTarget(finalTarget, forceRefresh: fromScroll, suppressHaptic: suppressHaptic)
    }

    private func setTarget(_ newTarget: ActionDragTarget?, forceRefresh: Bool, suppressHaptic: Bool) {
        let oldTarget = currentTarget
        guard forceRefresh || newTarget != oldTarget else { return }
        currentTarget = newTarget

        if !suppressHaptic, hasResolvedOnce, newTarget != oldTarget {
            if newTarget?.isDwellTarget != (oldTarget?.isDwellTarget ?? false) {
                if newTarget?.isDwellTarget == true {
                    haptics.perform(.levelChange)
                }
            } else if newTarget != nil {
                haptics.perform(.alignment)
            }
        }
        applyVisuals(for: newTarget)
    }

    private func scheduleDwellActivation(key: String) {
        dwellTask?.cancel()
        dwellTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            self?.activatePendingDwell(key: key)
        }
    }

    private func activatePendingDwell(key: String) {
        guard !isFinished, pendingDwellKey == key, let candidate = pendingDwellTarget else { return }
        dwellTask = nil
        pendingDwellKey = nil
        pendingDwellTarget = nil
        pendingDwellPoint = nil
        activeDwellKey = key
        activeDwellTarget = candidate
        setTarget(candidate, forceRefresh: false, suppressHaptic: false)
    }

    private func resetPendingDwell() {
        dwellTask?.cancel()
        dwellTask = nil
        pendingDwellKey = nil
        pendingDwellTarget = nil
        pendingDwellPoint = nil
    }

    func finish() {
        guard !isFinished else { return }
        isFinished = true
        stopSessionInfrastructure()
        let target = currentTarget
        let snapshot = snapshotView
        let outline = outlineView
        let coordinator = coordinator
        let haptics = haptics
        let ids = payload.ids
        let source = sourceRect
        let firstID = payload.ids.first

        clearOverlays(keepSnapshot: true)

        if let target {
            DispatchQueue.main.async {
                let committed = coordinator.commitDragTarget(target, draggedIDs: ids)
                if committed {
                    haptics.perform(.generic)
                }
                coordinator.syncWithParent()
                Self.animateSnapshotToDestination(
                    snapshot,
                    outline: outline,
                    landingID: committed ? firstID : nil,
                    sourceRect: source
                )
            }
        } else {
            animateSnapshotBack(snapshot, sourceRect: source)
        }
    }

    func cancel() {
        guard !isFinished else { return }
        isFinished = true
        stopSessionInfrastructure()
        clearOverlays(keepSnapshot: true)
        animateSnapshotBack(snapshotView, sourceRect: sourceRect)
    }

    private func stopSessionInfrastructure() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        outlineView?.endSuppressingRowHighlights()
        resetPendingDwell()
        activeDwellKey = nil
        activeDwellTarget = nil
        coordinator.syncWithParent()
    }

    private func clearOverlays(keepSnapshot: Bool) {
        indicatorView.removeFromSuperview()
        outlineView?.showGroupDropHighlight(nil)
        outlineView?.showDwellRowHighlight(nil)
        if !keepSnapshot {
            snapshotView.removeFromSuperview()
        }
    }

    private func animateSnapshotBack(_ snapshot: DragSnapshotView, sourceRect: NSRect) {
        guard snapshot.superview != nil else { return }
        let destination = NSRect(x: sourceRect.minX, y: sourceRect.minY, width: snapshot.bounds.width, height: snapshot.bounds.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            snapshot.animator().frame = destination
            snapshot.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                snapshot.removeFromSuperview()
            }
        }
    }

    private static func animateSnapshotToDestination(
        _ snapshot: DragSnapshotView,
        outline: ActionsOutlineTableView?,
        landingID: String?,
        sourceRect: NSRect
    ) {
        guard let outline, snapshot.superview != nil else {
            snapshot.removeFromSuperview()
            return
        }
        var destination: NSRect?
        if let landingID {
            for row in 0..<outline.numberOfRows {
                guard let node = outline.item(atRow: row) as? OutlineNode, node.id == landingID else { continue }
                let rect = outline.rect(ofRow: row)
                destination = NSRect(x: snapshot.frame.minX, y: rect.minY, width: snapshot.frame.width, height: snapshot.frame.height)
                break
            }
        }
        if destination == nil {
            destination = NSRect(x: sourceRect.minX, y: sourceRect.minY, width: snapshot.frame.width, height: snapshot.frame.height)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            if let destination {
                snapshot.animator().frame = destination
            }
            snapshot.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                snapshot.removeFromSuperview()
            }
        }
    }

    // MARK: Target resolution

    private func rowIndex(at point: NSPoint) -> Int? {
        guard let outlineView else { return nil }
        let hit = outlineView.row(at: point)
        if hit >= 0, hit < rows.count { return hit }
        return rows.firstIndex { point.y >= $0.frame.minY && point.y <= $0.frame.maxY }
    }

    private func rootBlocks() -> [RootBlock] {
        var blocks: [RootBlock] = []
        for (index, root) in rootNodes.enumerated() {
            guard let header = rows.first(where: { $0.nodeID == root.id }) else { continue }
            let last = rows.last(where: { $0.rootID == root.id }) ?? header
            blocks.append(RootBlock(id: root.id, originalIndex: index, minY: header.frame.minY, maxY: last.frame.maxY))
        }
        return blocks
    }

    private func rootGap(atY y: CGFloat) -> Int {
        let blocks = rootBlocks()
        let passed = blocks.filter { $0.midY < y }.count
        if passed < blocks.count {
            return blocks[passed].originalIndex
        }
        return rootNodes.count
    }

    private func isPointInVisibleDropArea(_ point: NSPoint) -> Bool {
        guard let outlineView else { return false }
        guard let scrollView = outlineView.enclosingScrollView else {
            return outlineView.visibleRect.contains(point)
        }
        let clipView = scrollView.contentView
        let visibleRect = outlineView.convert(clipView.bounds, from: clipView)
        let minX = max(visibleRect.minX, outlineView.bounds.minX)
        let maxX = min(visibleRect.maxX, outlineView.bounds.maxX)
        return point.x >= minX && point.x <= maxX
            && point.y >= visibleRect.minY && point.y <= visibleRect.maxY
    }

    private func resolve(at point: NSPoint) -> DwellResolution {
        let empty = DwellResolution(liveTarget: nil, dwellCandidate: nil)
        guard let outlineView, isPointInVisibleDropArea(point) else { return empty }
        switch extensionScope {
        case .invalid:
            return empty
        case .confined(let owner):
            guard let header = rowByID[owner], let last = rows.last(where: { $0.rootID == owner }) else {
                return empty
            }
            guard point.y >= header.frame.minY, point.y <= last.frame.maxY else {
                return empty
            }
            let childRows = rows.filter { $0.parentID == owner }
            guard !childRows.isEmpty else { return empty }
            let gap = childRows.filter { point.y > $0.frame.midY }.count
            return DwellResolution(liveTarget: .childGap(parentID: owner, index: gap), dwellCandidate: nil)
        case .none:
            break
        }

        guard !movableIDs.isEmpty else { return empty }

        if let parentID = uniformChildParentID, let header = rowByID[parentID] {
            let blockRows = rows.filter { $0.rootID == parentID }
            let childRows = rows.filter { $0.parentID == parentID }
            if let hoveredIndex = rowIndex(at: point), rows[hoveredIndex].nodeID == parentID {
                let dwell = dwellCandidate(for: rows[hoveredIndex], point: point)
                return DwellResolution(
                    liveTarget: .childGap(parentID: parentID, index: childRows.count),
                    dwellCandidate: dwell
                )
            }
            if let last = blockRows.last, point.y >= header.frame.minY, point.y <= last.frame.maxY {
                guard !childRows.isEmpty else { return empty }
                if let lastChild = childRows.last,
                   let rootIndex = rootNodes.firstIndex(where: { $0.id == parentID }),
                   point.y >= lastChild.frame.maxY - 4, point.y <= lastChild.frame.maxY + 8 {
                    let lastRowIndex = rows.firstIndex { $0.nodeID == lastChild.nodeID }
                    let childContentMinX = lastRowIndex.map {
                        outlineView.frameOfCell(atColumn: 0, row: $0).minX + 30
                    } ?? lastChild.frame.minX
                    if ActionsOutlineCoordinator.isRootGapAfterGroup(
                        point: point,
                        lastRow: lastChild.frame,
                        childContentMinX: childContentMinX
                    ) {
                        return DwellResolution(liveTarget: .rootGap(rootIndex + 1), dwellCandidate: nil)
                    }
                }
                let gap = childRows.filter { point.y > $0.frame.midY }.count
                return DwellResolution(liveTarget: .childGap(parentID: parentID, index: gap), dwellCandidate: nil)
            }
        }

        let live: ActionDragTarget = .rootGap(rootGap(atY: point.y))
        var dwell: ActionDragTarget?
        if let index = rowIndex(at: point) {
            dwell = dwellCandidate(for: rows[index], point: point)
        }
        return DwellResolution(liveTarget: live, dwellCandidate: dwell)
    }

    private func dwellCandidate(for hovered: SessionRow, point: NSPoint) -> ActionDragTarget? {
        let ids = payload.ids
        guard let rootNode = rootNodes.first(where: { $0.id == hovered.rootID }) else { return nil }

        if rootNode.action?.chrome.launchesAI == true {
            let allPresets = ids.allSatisfy { id in
                coordinator.parent.coordinator.actions.contains { $0.id == id && ActionIdentity.isAIPreset($0) }
            }
            if allPresets {
                let childRows = rows.filter { $0.parentID == rootNode.id }
                let index: Int
                if hovered.parentID == rootNode.id, !childRows.isEmpty {
                    index = childRows.filter { point.y > $0.frame.midY }.count
                } else {
                    index = -1
                }
                return .intoGroup(groupID: rootNode.id, childIndex: index)
            }
        }

        if rootNode.isCustomGroup {
            let def = rootNode.groupDef ?? coordinator.parent.coordinator.actionGroupDefs.first { $0.id == rootNode.id }
            if let def {
                let candidates = ids.filter { def.memberActionIDs.contains($0) || coordinator.couldJoinGroup($0, def: def) }
                if !candidates.isEmpty {
                    let childRows = rows.filter { $0.parentID == rootNode.id }
                    let index: Int
                    if hovered.parentID == rootNode.id, !childRows.isEmpty {
                        index = childRows.filter { point.y > $0.frame.midY }.count
                    } else {
                        index = -1
                    }
                    return .intoGroup(groupID: rootNode.id, childIndex: index)
                }
            }
        }

        if case .standaloneAction = hovered.node.kind, ids.count == 1, let draggedID = ids.first,
           let outcome = coordinator.dropOntoOutcome(draggedID: draggedID, target: hovered.node),
           case .makeGroup(let targetID) = outcome {
            return .makeGroup(targetID: targetID)
        }
        return nil
    }

    // MARK: Visuals

    private func applyVisuals(for target: ActionDragTarget?) {
        guard let target else {
            indicatorView.removeFromSuperview()
            outlineView?.showGroupDropHighlight(nil)
            outlineView?.showDwellRowHighlight(nil)
            return
        }
        switch target {
        case .rootGap, .childGap:
            outlineView?.showGroupDropHighlight(nil)
            outlineView?.showDwellRowHighlight(nil)
            showLiveIndicator(for: target)
        case .intoGroup, .makeGroup:
            showDwellVisuals(for: target)
        }
    }

    private func showLiveIndicator(for target: ActionDragTarget) {
        guard let outlineView else { return }
        let boundary: (y: CGFloat, indentLevel: Int)?
        switch target {
        case .rootGap(let gap):
            if gap >= 0, gap < rootNodes.count, let header = rowByID[rootNodes[gap].id] {
                boundary = (header.frame.minY, 0)
            } else if let last = rows.last {
                boundary = (last.frame.maxY, 0)
            } else {
                boundary = nil
            }
        case .childGap(let parentID, let index):
            let childRows = rows.filter { $0.parentID == parentID }
            if index >= 0, index < childRows.count {
                boundary = (childRows[index].frame.minY, 1)
            } else if let last = childRows.last {
                boundary = (last.frame.maxY, 1)
            } else {
                boundary = nil
            }
        default:
            boundary = nil
        }
        guard let boundary else {
            indicatorView.removeFromSuperview()
            return
        }
        let inset: CGFloat = 10
        let x = inset + CGFloat(boundary.indentLevel) * outlineView.indentationPerLevel
        let width = max(10, outlineView.bounds.width - x - 14)
        indicatorView.frame = NSRect(x: x, y: boundary.y - 4.5, width: width, height: 9)
        indicatorView.needsDisplay = true
        installIndicatorBelowSnapshot()
    }

    private func showDwellVisuals(for target: ActionDragTarget) {
        guard let outlineView else { return }
        switch target {
        case .intoGroup(let groupID, let childIndex):
            let groupNode = coordinator.rootNode(withID: groupID)
            outlineView.showGroupDropHighlight(groupNode)
            outlineView.showDwellRowHighlight(nil)
            showDwellGapIndicator(groupID: groupID, childIndex: childIndex)
        case .makeGroup(let targetID):
            outlineView.showGroupDropHighlight(nil)
            let row = rows.firstIndex { $0.nodeID == targetID }
            outlineView.showDwellRowHighlight(row)
            indicatorView.removeFromSuperview()
        default:
            indicatorView.removeFromSuperview()
        }
    }

    private func showDwellGapIndicator(groupID: String, childIndex: Int) {
        guard let outlineView, childIndex >= 0 else {
            indicatorView.removeFromSuperview()
            return
        }
        let childRows = rows.filter { $0.parentID == groupID }
        guard !childRows.isEmpty else {
            indicatorView.removeFromSuperview()
            return
        }
        let boundaryY: CGFloat
        if childIndex < childRows.count {
            boundaryY = childRows[childIndex].frame.minY
        } else {
            boundaryY = childRows[childRows.count - 1].frame.maxY
        }
        let inset: CGFloat = 10
        let x = inset + outlineView.indentationPerLevel
        let width = max(10, outlineView.bounds.width - x - 14)
        indicatorView.frame = NSRect(x: x, y: boundaryY - 4.5, width: width, height: 9)
        indicatorView.needsDisplay = true
        installIndicatorBelowSnapshot()
    }

    private func installIndicatorBelowSnapshot() {
        guard let outlineView, indicatorView.superview !== outlineView else { return }
        if snapshotView.superview === outlineView {
            outlineView.addSubview(indicatorView, positioned: .below, relativeTo: snapshotView)
        } else {
            outlineView.addSubview(indicatorView, positioned: .above, relativeTo: nil)
        }
    }

    private func updateSnapshotFrame() {
        guard let outlineView else { return }
        let point = outlineView.convert(lastWindowPoint, from: nil)
        snapshotView.frame = NSRect(
            x: point.x - grabOffset.x,
            y: point.y - grabOffset.y,
            width: snapshotView.bounds.width,
            height: snapshotView.bounds.height
        )
    }

    // MARK: Autoscroll

    @objc private func scrollTick() {
        guard !isFinished, let outlineView, let scrollView = outlineView.enclosingScrollView else { return }
        let clipView = scrollView.contentView
        let pointInClip = clipView.convert(lastWindowPoint, from: nil)
        let visible = clipView.bounds
        let margin: CGFloat = 34
        var delta: CGFloat = 0
        if pointInClip.y < visible.minY + margin {
            let factor = min(max((visible.minY + margin - pointInClip.y) / margin, 0), 1)
            delta = -max(2, 10 * factor)
        } else if pointInClip.y > visible.maxY - margin {
            let factor = min(max((pointInClip.y - (visible.maxY - margin)) / margin, 0), 1)
            delta = max(2, 10 * factor)
        }
        guard delta != 0 else { return }
        let proposed = NSRect(x: visible.minX, y: visible.minY + delta, width: visible.width, height: visible.height)
        let constrained = clipView.constrainBoundsRect(proposed)
        guard abs(constrained.origin.y - visible.minY) > 0.001 else { return }
        clipView.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clipView)
        update(windowPoint: lastWindowPoint, fromScroll: true)
    }
}
