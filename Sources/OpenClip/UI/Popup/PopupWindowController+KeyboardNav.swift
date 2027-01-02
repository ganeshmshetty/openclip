// PopupWindowController+KeyboardNav.swift
// OpenClip
//
// Bar and sub-bar keyboard navigation orchestration, command-digit hints, and pointer freeze synchronization.
import AppKit
import Core

extension PopupWindowController {
    // MARK: - Bar Keyboard Navigation

    /// Gives the Action Bar key focus on the first navigable action (typically from a double-tap).
    @discardableResult
    public func enterBarKeyboardNavigation() -> Bool {
        guard isVisible, modeStore.mode == .actions else { return false }
        let layout = ensureMainBarNavigationLayout()
        guard !layout.isEmpty else { return false }

        freezePointerHoverForKeyboardNavigation()
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)
        subBarController.cancelGrace()

        guard modeStore.keyboardNavigation.focusFirst(in: layout, currentPage: lastVisibleMainBarPage) else {
            return false
        }
        enterKeyMode()
        syncKeyboardPresentation()
        return true
    }

    func updateBarNavigationContext(
        layout: PopupBarNavigationLayout,
        frames: [PopupHoverTarget: CGRect],
        visiblePage: Int
    ) {
        let modeChanged = modeStore.mainBarNavigationLayout.inCompletionMode != layout.inCompletionMode
        modeStore.mainBarNavigationLayout = layout
        setBarNavigationContext(frames: frames, visiblePage: visiblePage)
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        if modeStore.keyboardNavigation.zone == .mainBar && (modeChanged || visiblePage != modeStore.keyboardNavigation.mainBarPage) {
            modeStore.keyboardNavigation.selectMainBarPage(visiblePage, in: layout)
            syncKeyboardPresentation()
            return
        }
        syncKeyboardSubBarIfNeeded()
    }

    func syncKeyboardSelectionFromPointer(target: PopupHoverTarget, currentPage: Int) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        let layout = modeStore.mainBarNavigationLayout
        guard let index = layout.linearIndex(for: target, currentPage: currentPage) else { return }
        if modeStore.keyboardNavigation.zone == .mainBar && modeStore.keyboardNavigation.mainBarLinearIndex == index {
            return
        }
        modeStore.keyboardNavigation.zone = .mainBar
        modeStore.keyboardNavigation.suppressAutoSubBarForGroupID = nil
        modeStore.keyboardNavigation.subBarLinearIndex = 0
        modeStore.keyboardNavigation.subBarPage = 0
        modeStore.keyboardNavigation.subBarTarget = nil
        modeStore.keyboardNavigation.focusedSubActionID = nil
        modeStore.keyboardNavigation.mainBarLinearIndex = index
        let resolved = layout.resolvedTarget(at: index, currentPage: currentPage)
        modeStore.keyboardNavigation.mainBarTarget = resolved.target
        modeStore.keyboardNavigation.mainBarPage = resolved.effectivePage
        modeStore.keyboardNavigation.focusedMainSlotIndex = resolved.barSlotIndex
        modeStore.keyboardNavigation.focusedMainActionID = layout.inCompletionMode ? nil : layout.slots[index].actionID
    }

    func syncKeyboardSubSelectionFromPointer(target: PopupHoverTarget, page: Int) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        guard case .subAction(let localIndex) = target else { return }
        let subLayout = modeStore.subBarNavigationLayout
        guard let linear = subLayout.slots.firstIndex(where: { $0.page == page && $0.localIndex == localIndex }) else { return }
        if modeStore.keyboardNavigation.zone == .subBar && modeStore.keyboardNavigation.subBarLinearIndex == linear {
            return
        }
        modeStore.keyboardNavigation.zone = .subBar
        modeStore.keyboardNavigation.subBarLinearIndex = linear
        modeStore.keyboardNavigation.subBarPage = page
        modeStore.keyboardNavigation.subBarTarget = target
        modeStore.keyboardNavigation.focusedSubActionID = subLayout.slots[linear].actionID
    }

    func syncKeyboardSubPageFromCursor(_ page: Int) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        let subLayout = modeStore.subBarNavigationLayout
        guard modeStore.keyboardNavigation.zone != .subBar || modeStore.keyboardNavigation.subBarPage != page else {
            return
        }
        modeStore.keyboardNavigation.selectSubBarPage(page, in: subLayout)
    }

    func freezePointerHoverForKeyboardNavigation() {
        keyboardPointerFreezeOrigin = NSEvent.mouseLocation
        PopupHoverState.shared.location = nil
        SubBarHoverState.shared.location = nil
    }

    func shouldIgnoreStationaryPointerDuringKeyboardNav(_ cursorLoc: CGPoint) -> Bool {
        guard modeStore.keyboardNavigation.isActive, let origin = keyboardPointerFreezeOrigin else {
            return false
        }
        if hypot(cursorLoc.x - origin.x, cursorLoc.y - origin.y) < 2.0 {
            return true
        }
        keyboardPointerFreezeOrigin = nil
        return false
    }

    private func ensureMainBarNavigationLayout() -> PopupBarNavigationLayout {
        if !modeStore.mainBarNavigationLayout.isEmpty {
            return modeStore.mainBarNavigationLayout
        }
        guard let context = currentActionContext else { return PopupBarNavigationLayout() }
        let catalog = currentActions ?? ActionCoordinator.shared.resolveActions(for: context)
        currentActions = catalog
        let resolver = SubActionResolver()
        let subActionIDs = Set(catalog.flatMap { resolver.subActions(of: $0, in: catalog).map(\.id) })
        let displayActions = catalog.filter { action in
            guard !ActionIdentity.isCompletionPseudoAction(action) else { return false }
            if action.opensSubActions {
                return !resolver.subActions(of: action, in: catalog).isEmpty
            }
            return !subActionIDs.contains(action.id)
        }
        let contextualEnabled = settingsStore.get(SettingKey.contextualActionsEnabled)
        let disabledContextualIDs = Set(settingsStore.get(SettingKey.disabledContextualActionIDs))
        let contextual = contextualEnabled
            ? displayActions.filter { !disabledContextualIDs.contains($0.id) && $0.isContextual }
            : []
        let standard = contextual.isEmpty
            ? displayActions
            : displayActions.filter { disabledContextualIDs.contains($0.id) || !$0.isContextual }

        let scale = PopupMetrics.scaleMultiplier(for: settingsStore.get(SettingKey.popupScale))
        let screenWidth = (panel?.screen ?? NSScreen.main)?.visibleFrame.width ?? 1440.0
        let maxBudget = PopupMetrics.maxBarWidth(for: screenWidth)
        let showSearch = settingsStore.get(SettingKey.showSearchAllActions)
        let pageSize = max(2, min(24, settingsStore.get(SettingKey.popupPageSize)))
        let pages = PopupPageLayout.computePages(
            actions: standard,
            inlineResults: modeStore.inlineResults,
            leadingWidth: 0,
            trailingWidth: showSearch ? PopupMetrics.actionButtonWidth * scale : 0,
            trailingDividerWidth: PopupPageLayout.trailingControlsDividerWidth(scale: scale),
            maxBudget: maxBudget,
            maxItemsPerPage: pageSize,
            scale: scale,
            presenter: ActionCustomizationManager.shared
        )
        let contextualPosition = ContextualPillPosition(rawValue: settingsStore.get(SettingKey.contextualPillPosition)) ?? .auto
        let alignment = PopupBarAlignment(rawValue: settingsStore.get(SettingKey.popupAlignment)) ?? .left
        let built = PopupBarNavigationLayout.build(
            contextualActions: contextual,
            standardPages: pages,
            contextualIslandTrailing: contextualPosition.isTrailing(for: alignment),
            showsInlineCompletionChevron: false,
            showSearchAllActions: showSearch
        )
        modeStore.mainBarNavigationLayout = built
        return built
    }

    func updateCommandHints(show: Bool) {
        guard show else {
            commandHintsDelayTask?.cancel()
            commandHintsDelayTask = nil
            setCommandHintsActive(false)
            return
        }
        guard !modeStore.keyboardNavigation.isCommandHintsActive, commandHintsDelayTask == nil else { return }
        let delay = commandHintsDelayNanoseconds
        guard delay > 0 else {
            setCommandHintsActive(true)
            return
        }
        commandHintsDelayTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            self.commandHintsDelayTask = nil
            guard self.modeStore.mode == .actions, self.modeStore.keyboardNavigation.isActive else { return }
            self.setCommandHintsActive(true)
        }
    }

    private func setCommandHintsActive(_ active: Bool) {
        if modeStore.keyboardNavigation.isCommandHintsActive != active {
            modeStore.keyboardNavigation.isCommandHintsActive = active
        }
        if modeStore.mode == .actions {
            PaletteRowShortcuts.setActive(active)
        }
    }

    func handleKeyboardNavigationKeyDown(_ event: NSEvent) -> Bool {
        if modeStore.keyboardNavigation.isCommandHintsActive,
           let digit = PopupKeyboardDigitResolver.digit(for: event) {
            return activateKeyboardDigit(digit, isSecondaryClick: event.modifierFlags.contains(.shift))
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
            return false
        }

        switch event.keyCode {
        case 53: // Escape
            if modeStore.keyboardNavigation.zone == .subBar {
                modeStore.keyboardNavigation.exitSubBar(suppressAutoOpen: true)
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
                syncKeyboardPresentation()
                return true
            }
            if modeStore.mainBarNavigationLayout.inCompletionMode {
                modeStore.requestCompletionToggle(show: false)
                return true
            }
            hide(reason: "escape")
            return true
        case 123: // Left Arrow
            stepKeyboardFocus(delta: -1)
            return true
        case 124: // Right Arrow
            stepKeyboardFocus(delta: 1)
            return true
        case 48: // Tab / Shift+Tab
            stepKeyboardFocus(delta: flags.contains(.shift) ? -1 : 1)
            return true
        case 125, 126: // Down Arrow / Up Arrow
            handleKeyboardVerticalNavigation(keyCode: event.keyCode)
            return true
        case 36, 76: // Return / Keypad Enter
            activateFocusedKeyboardItem(isSecondaryClick: flags.contains(.shift))
            return true
        default:
            return false
        }
    }

    func activateKeyboardDigit(_ digit: Int, isSecondaryClick: Bool) -> Bool {
        freezePointerHoverForKeyboardNavigation()
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)

        if modeStore.keyboardNavigation.zone == .subBar {
            guard let subIndex = modeStore.subBarNavigationLayout.slotIndex(
                forVisibleDigit: digit,
                page: modeStore.keyboardNavigation.subBarPage
            ) else {
                return true
            }
            activateSubBarSlot(at: subIndex, isSecondaryClick: isSecondaryClick)
            return true
        }

        let layout = ensureMainBarNavigationLayout()
        guard let mainIndex = layout.linearIndex(
            forVisibleDigit: digit,
            currentPage: modeStore.keyboardNavigation.mainBarPage
        ) else {
            return true
        }
        guard modeStore.keyboardNavigation.selectMainBar(linearIndex: mainIndex, in: layout) else { return true }
        syncKeyboardPresentation()
        activateMainBarSlot(at: mainIndex, in: layout, isSecondaryClick: isSecondaryClick)
        return true
    }

    private func stepKeyboardFocus(delta: Int) {
        let layout = ensureMainBarNavigationLayout()
        freezePointerHoverForKeyboardNavigation()
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)

        if modeStore.keyboardNavigation.zone == .subBar {
            let subLayout = modeStore.subBarNavigationLayout
            if modeStore.keyboardNavigation.stepSubBar(delta: delta, in: subLayout) {
                return
            }
            modeStore.keyboardNavigation.exitSubBar(suppressAutoOpen: false)
        }

        guard modeStore.keyboardNavigation.stepMainBar(delta: delta, in: layout) else { return }
        syncKeyboardPresentation()
    }

    private func handleKeyboardVerticalNavigation(keyCode: UInt16) {
        freezePointerHoverForKeyboardNavigation()

        if modeStore.keyboardNavigation.zone == .subBar {
            let returnsToMainBar = modeStore.subBarAbove ? (keyCode == 125) : (keyCode == 126)
            if returnsToMainBar {
                modeStore.keyboardNavigation.exitSubBar(suppressAutoOpen: false)
                syncKeyboardPresentation()
            }
            return
        }

        let layout = ensureMainBarNavigationLayout()
        if layout.inCompletionMode {
            // Up Arrow matches the completion bar's chevron.up ("Back to actions") control.
            if keyCode == 126 {
                modeStore.requestCompletionToggle(show: false)
            }
            return
        }

        // In main bar: pressing either Up or Down on a group opens (if closed) and enters its sub-bar.
        if enterFocusedGroupSubBar() { return }

        // On a non-group row, Down Arrow matches the inline completion chevron.down control.
        if keyCode == 125 && layout.showsInlineCompletionChevron {
            modeStore.requestCompletionToggle(show: true)
        }
    }

    @discardableResult
    private func enterFocusedGroupSubBar() -> Bool {
        let layout = ensureMainBarNavigationLayout()
        guard !layout.inCompletionMode else { return false }
        let index = modeStore.keyboardNavigation.mainBarLinearIndex
        guard layout.slots.indices.contains(index) else { return false }
        let slot = layout.slots[index]
        guard slot.isGroup else { return false }

        modeStore.keyboardNavigation.suppressAutoSubBarForGroupID = nil
        syncKeyboardSubBarIfNeeded(forceOpen: true)
        guard !modeStore.subBarNavigationLayout.isEmpty else { return false }
        guard modeStore.keyboardNavigation.enterSubBar(in: modeStore.subBarNavigationLayout) else { return false }
        setHoveredBarState(action: slot.action, targetID: slot.actionID, slotIndex: modeStore.keyboardNavigation.focusedMainSlotIndex)
        return true
    }

    private func activateFocusedKeyboardItem(isSecondaryClick: Bool) {
        if modeStore.keyboardNavigation.zone == .subBar {
            activateSubBarSlot(at: modeStore.keyboardNavigation.subBarLinearIndex, isSecondaryClick: isSecondaryClick)
            return
        }
        let layout = ensureMainBarNavigationLayout()
        activateMainBarSlot(at: modeStore.keyboardNavigation.mainBarLinearIndex, in: layout, isSecondaryClick: isSecondaryClick)
    }

    private func activateSubBarSlot(at subIndex: Int, isSecondaryClick: Bool) {
        let subLayout = modeStore.subBarNavigationLayout
        guard subLayout.slots.indices.contains(subIndex), let context = currentActionContext else { return }
        let action = subLayout.slots[subIndex].action
        guard canPerformAction(action, in: context) else { return }
        subBarController.hide()
        modeStore.isSubBarActive = false
        modeStore.activeSubGroupID = nil
        executeKeyboardLeafAction(action, context: context, isSecondaryClick: isSecondaryClick)
    }

    private func activateMainBarSlot(at mainIndex: Int, in layout: PopupBarNavigationLayout, isSecondaryClick: Bool) {
        if layout.inCompletionMode {
            guard layout.completions.indices.contains(mainIndex) else { return }
            let word = layout.completions[mainIndex]
            deliverResult(isSecondaryClick ? .copy(word) : .paste(word))
            return
        }

        guard layout.slots.indices.contains(mainIndex) else { return }
        let slot = layout.slots[mainIndex]
        if slot.isGroup {
            enterFocusedGroupSubBar()
            return
        }
        guard let context = currentActionContext else { return }
        executeKeyboardLeafAction(slot.action, context: context, isSecondaryClick: isSecondaryClick)
    }

    private func executeKeyboardLeafAction(_ action: any Action, context: ActionContext, isSecondaryClick: Bool) {
        guard canPerformAction(action, in: context) else { return }
        if ActionIdentity.isAIPreset(action) {
            recordActionPerformed(action.id)
            guard let preset = AIServiceManager.shared.preset(forActionID: action.id) else { return }
            runAIPreset(prompt: AIServiceManager.shared.promptForPreset(preset), title: preset.title, presetID: preset.id)
            return
        }
        runAction(action, with: context, isSecondaryClick: isSecondaryClick)
    }

    private func syncKeyboardPresentation() {
        let layout = modeStore.mainBarNavigationLayout
        if layout.inCompletionMode {
            if subBarController.isShowing || modeStore.isSubBarActive {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
            }
            setHoveredBarState(action: nil, targetID: nil, slotIndex: nil)
            return
        }

        let index = modeStore.keyboardNavigation.mainBarLinearIndex
        guard layout.slots.indices.contains(index) else { return }
        let slot = layout.slots[index]
        setHoveredBarState(action: slot.action, targetID: slot.actionID, slotIndex: modeStore.keyboardNavigation.focusedMainSlotIndex)
        syncKeyboardSubBarIfNeeded()
    }

    func syncKeyboardSubBarIfNeeded(forceOpen: Bool = false) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        let layout = modeStore.mainBarNavigationLayout
        guard !layout.inCompletionMode else {
            if subBarController.isShowing || modeStore.isSubBarActive {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
            }
            return
        }

        let index = modeStore.keyboardNavigation.mainBarLinearIndex
        guard layout.slots.indices.contains(index) else { return }
        let slot = layout.slots[index]

        guard slot.isGroup else {
            if subBarController.isShowing || modeStore.isSubBarActive {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
            }
            return
        }

        if !forceOpen && modeStore.keyboardNavigation.suppressAutoSubBarForGroupID == slot.actionID {
            return
        }

        let target = modeStore.keyboardNavigation.mainBarTarget ?? .action(slot.localIndex)
        let frame = barHoverFrames[target] ?? fallbackKeyboardSlotFrame(slotIndex: modeStore.keyboardNavigation.focusedMainSlotIndex ?? 0)
        let slotIndex = modeStore.keyboardNavigation.focusedMainSlotIndex ?? slot.localIndex

        if subBarController.isShowing && modeStore.activeSubGroupID == slot.actionID {
            // Re-anchor if SwiftUI delivered an updated post-pagination frame and the user hasn't moved inside yet.
            guard barHoverFrames[target] != nil else { return }
            let expectedScreenFrame = PopupTooltipCoordinator.screenFrame(for: frame, in: panel)
            if subBarController.activeState?.parentButtonFrame != expectedScreenFrame {
                showSubBar(for: slot.action, index: slotIndex, frame: frame, isPinned: true)
            }
            return
        }

        showSubBar(for: slot.action, index: slotIndex, frame: frame, isPinned: true)
    }

    private func fallbackKeyboardSlotFrame(slotIndex: Int) -> CGRect {
        let scale = PopupMetrics.scaleMultiplier(for: settingsStore.get(SettingKey.popupScale))
        let width = PopupMetrics.actionButtonWidth * scale
        let height = PopupMetrics.barButtonHeight * scale
        let inset = PopupMetrics.popupShadowInset
        return CGRect(x: inset + CGFloat(slotIndex) * width, y: inset, width: width, height: height)
    }
}
