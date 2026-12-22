import AppKit
import Common

/// Makes room for a new tiling node by giving it half of the `target` space, like Hyprland's dwindle layout does.
/// `direction` is the side of the `target` the new node goes to. nil means: split the longer side
///
/// The tree is mutated, so the caller must bind the new node right away
@MainActor
func splitForDwindle(_ target: Window, _ direction: CardinalDirection?) -> BindingData? {
    guard let (parent, index) = target.nearestAliveTilingParent() else { return nil }
    let insertionOffset = direction?.insertionOffset ?? 1
    if parent.layout == .accordion { // Accordion windows overlap, there is nothing to halve
        return BindingData(parent: parent, adaptiveWeight: WEIGHT_AUTO, index: index + insertionOffset)
    }
    let node = parent.children[index]
    let size = node.sizeInNextLayout
    let orientation = direction?.orientation ?? (size.width >= size.height ? .h : .v)
    if parent.inhabitedChildren.count <= 1 { // The parent already takes exactly the space of the node
        parent.changeOrientation(orientation)
        return BindingData(parent: parent, adaptiveWeight: WEIGHT_AUTO, index: index + insertionOffset)
    }
    let data = node.unbindFromParent()
    let container = TilingContainer(parent: parent, adaptiveWeight: data.adaptiveWeight, orientation, .tiles, index: data.index)
    node.bind(to: container, adaptiveWeight: WEIGHT_AUTO, index: 0)
    return BindingData(parent: container, adaptiveWeight: WEIGHT_AUTO, index: insertionOffset)
}

/// Tiles the dragged window next to the window under the cursor. The closest edge of that window determines the side.
/// It's called on every mouse move. It doesn't flicker, because nothing changes while the cursor is inside the
/// slot of the dragged window
@MainActor
func dragTilingWindowForDwindle(_ window: Window, to point: Point) {
    let workspace = point.monitorApproximation.visibleWorkspace
    // Virtual rects don't have holes in place of inner gaps
    let target = point.findWindowRecursively(in: workspace.rootTilingContainer, virtual: true, fullscreenCoversAll: false)
    if target == window { return }
    let data: BindingData
    if let target, let rect = target.lastAppliedLayoutVirtualRect {
        let x = (point.x - rect.center.x) / max(rect.width, 1)
        let y = (point.y - rect.center.y) / max(rect.height, 1)
        let direction: CardinalDirection = abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)
        let prev = window.unbindFromParent()
        data = splitForDwindle(target, direction) ?? prev
    } else if workspace != window.nodeWorkspace {
        data = unbindAndGetBindingDataForNewTilingWindow(workspace, window: window)
    } else {
        return
    }
    window.bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
}

extension TreeNode {
    /// lastAppliedLayoutVirtualRect can't be used, because it's outdated when several windows appear between two layouts
    @MainActor
    fileprivate var sizeInNextLayout: CGSize {
        guard let parent = parent as? TilingContainer else {
            return nodeWorkspace?.workspaceMonitorInfo.visibleRectPaddedByOuterGaps.size ?? .zero
        }
        var size = parent.sizeInNextLayout
        if parent.layout == .accordion { return size }
        // The same math as in layoutTiles
        let siblings = parent.inhabitedChildren
        let total = parent.orientation == .h ? size.width : size.height
        let delta = (total - CGFloat(siblings.sumOfDouble { $0.getWeight(parent.orientation) })).div(siblings.count) ?? 0
        let own = getWeight(parent.orientation) + delta
        switch parent.orientation {
            case .h: size.width = own
            case .v: size.height = own
        }
        return size
    }
}
