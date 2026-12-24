import AppKit
import Common

@MainActor
private var resizeWithMouseTask: Task<(), any Error>? = nil

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil()
    let pid = axTaskLocalAppThreadToken.orDie().pid
    Task.startUnstructured { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        guard let nativeWindowId,
              let window = Window.get(byNativeId: nativeWindowId, pid: pid),
              try await isManipulatedWithMouse(window)
        else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        if isLeftMouseButtonDown { isResizedWithMouse = true }
        resizeWithMouseTask?.cancel()
        resizeWithMouseTask = Task.startUnstructured {
            try checkCancellation(.cancellable)
            try await runLightSession(.ax(notif), token) {
                try await resizeWithMouse(window)
            }
        }
    }
}

@MainActor
func resetManipulatedWithMouseIfPossible() async throws {
    let wasResized = isResizedWithMouse
    isResizedWithMouse = false
    defer { dwindleDrag = nil }
    if let manipulatedWindowId = currentlyManipulatedWithMouseWindowId {
        currentlyManipulatedWithMouseWindowId = nil
        // i3-fork: a floating drag ends here - authoritatively rebind the window to the monitor
        // it was DROPPED on. The mid-drag rebinds in moveFloatingWindow race with task
        // cancellation; a stale binding would make the next layout pass teleport the window
        // to the other monitor (layoutFloatingWindow's proportional translate)
        if let window = Window.get(byId: manipulatedWindowId) {
            // Floating drop: authoritatively rebind to the monitor the window landed on
            // (mid-drag rebinds race with task cancellation)
            if case .floatingWindowsContainer = window.windowParentCases,
               let targetWorkspace = try await window.getCenter(.cancellable)?.monitorApproximation.visibleWorkspace,
               targetWorkspace != window.nodeWorkspace
            {
                _ = window.bindAsFloatingWindow(to: targetWorkspace)
            }
            if config.dwindle, !wasResized, case .tilingContainer = window.windowParentCases {
                dragTilingWindowForDwindle(window, to: mouseLocation) // The last 'moved' notification might be missed
            }
            // The user was literally holding this window: it stays MRU and focused.
            // (Native raises are suppressed during manipulation, so this is also what
            // re-establishes aerospace focus on the dropped window)
            window.markAsMostRecentChild()
            _ = window.focusWindow()
        }
        for workspace in Workspace.all {
            workspace.resetResizeWeightBeforeResizeRecursive()
        }
        scheduleCancellableCompleteRefreshSession(.resetManipulatedWithMouse, optimisticallyPreLayoutWorkspaces: true)
    }
}

private let adaptiveWeightBeforeResizeWithMouseKey = TreeNodeLocal<CGFloat>()

@MainActor
private func resizeWithMouse(_ window: Window) async throws { // todo cover with tests
    resetClosedWindowsCache()
    switch window.windowParentCases {
        case nil: return
        case .floatingWindowsContainer, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
             .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Nothing to do for floating, or unconventional windows
        case .tilingContainer:
            guard let rect = try await window.getAxRect(.cancellable) else { return }
            noAwait {
                guard isLeftMouseButtonDown else { return } // The mouse was released while we were awaiting. The drag is already finished
                guard let lastAppliedLayoutRect = window.lastAppliedLayoutPhysicalRect else { return }
                let (lParent, lOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .left, withLayout: .tiles) ?? (nil, nil, nil)
                let (dParent, dOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .down, withLayout: .tiles) ?? (nil, nil, nil)
                let (uParent, uOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .up, withLayout: .tiles) ?? (nil, nil, nil)
                let (rParent, rOwnIndex, _) = window.closestParent(hasInhabitedChildrenInDirection: .right, withLayout: .tiles) ?? (nil, nil, nil)
                let table: [(CGFloat, TilingContainer?, Int?, Int?)] = [
                    (lastAppliedLayoutRect.minX - rect.minX, lParent, 0,                        lOwnIndex),               // Horizontal, to the left of the window
                    (rect.maxY - lastAppliedLayoutRect.maxY, dParent, dOwnIndex.map { $0 + 1 }, dParent?.children.count), // Vertical, to the down of the window
                    (lastAppliedLayoutRect.minY - rect.minY, uParent, 0,                        uOwnIndex),               // Vertical, to the up of the window
                    (rect.maxX - lastAppliedLayoutRect.maxX, rParent, rOwnIndex.map { $0 + 1 }, rParent?.children.count), // Horizontal, to the right of the window
                ]
                for (diff, parent, startIndex, untilIndex) in table {
                    if let parent, let startIndex, let untilIndex, untilIndex - startIndex > 0 && abs(diff) > 5 { // 5 pixels should be enough to fight with accumulated floating precision error
                        let orientation = parent.orientation

                        window.parentsWithSelf.lazy
                            .prefix(while: { $0 != parent })
                            .filter {
                                let parent = $0.parent as? TilingContainer
                                return parent?.orientation == orientation && parent?.layout == .tiles
                            }
                            .forEach { $0.setWeight(orientation, $0.getWeightBeforeResize(orientation) + diff) }
                        let inhabitedSiblings = (parent.children.slice(startIndex ..< untilIndex) ?? [])
                            .filter { $0.tilingTreeNodeCasesOrDie().isInhabited }
                        guard let siblingDiff = diff.div(inhabitedSiblings.count) else { return }
                        for sibling in inhabitedSiblings {
                            sibling.setWeight(orientation, sibling.getWeightBeforeResize(orientation) - siblingDiff)
                        }
                    }
                }
                currentlyManipulatedWithMouseWindowId = window.windowId
            }
    }
}

extension TreeNode {
    @MainActor
    fileprivate func getWeightBeforeResize(_ orientation: Orientation) -> CGFloat {
        let currentWeight = getWeight(orientation) // Check assertions
        return getUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
            ?? (lastAppliedLayoutVirtualRect?.getDimension(orientation) ?? currentWeight)
            .also { putUserData(key: adaptiveWeightBeforeResizeWithMouseKey, data: $0) }
    }

    fileprivate func resetResizeWeightBeforeResizeRecursive() {
        cleanUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
        for child in children {
            child.resetResizeWeightBeforeResizeRecursive()
        }
    }
}
