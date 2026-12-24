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

/// The drag that is in progress. Must be reset on drop
@MainActor var dwindleDrag: DwindleDrag? = nil

struct DwindleDrag {
    let window: Window
    let grabSlot: Rect?
    let grabTarget: Window
    let grabDirection: CardinalDirection
    /// Windows are grabbed by the title bar, so the cursor is almost always close to some edge from the very beginning.
    /// That edge doesn't count until the cursor goes elsewhere
    var isArmed: Bool = false
}

/// Tiles the dragged window next to the window under the cursor. The closest edge of that window determines the side.
/// It's called on every mouse move.
///
/// Like in Hyprland, the cursor is compared with the layout without the dragged window. The slot that the dragged window
/// currently takes doesn't matter, otherwise it'd be impossible to e.g. go from the right side straight to the bottom
@MainActor
func dragTilingWindowForDwindle(_ window: Window, to cursor: Point) {
    let workspace = cursor.monitorApproximation.visibleWorkspace
    let rootRect = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    let point = Point( // Outer gaps and menu bar belong to the closest window
        x: min(max(cursor.x, rootRect.minX), rootRect.maxX - 1),
        y: min(max(cursor.y, rootRect.minY), rootRect.maxY - 1),
    )
    let slot = workspace.rootTilingContainer.slots(without: window, rootRect).first { $0.rect.contains(point) }
    guard let (target, rect) = slot else {
        if workspace != window.nodeWorkspace {
            let data = unbindAndGetBindingDataForNewTilingWindow(workspace, window: window)
            window.bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        }
        return
    }
    let x = (point.x - rect.center.x) / max(rect.width, 1)
    let y = (point.y - rect.center.y) / max(rect.height, 1)
    let direction: CardinalDirection = abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)

    var drag = dwindleDrag.flatMap { $0.window == window ? $0 : nil }
        ?? DwindleDrag(window: window, grabSlot: window.lastAppliedLayoutVirtualRect, grabTarget: target, grabDirection: direction)
    if target != drag.grabTarget || direction != drag.grabDirection || drag.grabSlot?.contains(point) != true { drag.isArmed = true }
    dwindleDrag = drag
    if !drag.isArmed { return }

    if let parent = window.parent as? TilingContainer, parent.layout == .accordion, parent == target.parent { return }
    if let current = window.sideInPair(with: target) {
        let isAmbiguous = max(abs(x), abs(y)) < 0.1 || abs(abs(x) - abs(y)) < 0.02 // Don't jump back and forth
        if current == direction || isAmbiguous { return }
    }
    let prev = window.unbindFromParent()
    let data = splitForDwindle(target, direction) ?? prev
    window.bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
}

extension Window {
    /// Not nil if the two windows split a container between each other
    fileprivate func sideInPair(with other: Window) -> CardinalDirection? {
        guard let parent = parent as? TilingContainer, parent.layout == .tiles,
              parent == other.parent, parent.inhabitedChildren.count == 2,
              let ownIndex = ownIndex(in: .all), let otherIndex = other.ownIndex(in: .all) else { return nil }
        return switch parent.orientation {
            case .h: ownIndex < otherIndex ? .left : .right
            case .v: ownIndex < otherIndex ? .up : .down
        }
    }
}

extension TreeNode {
    /// Where the visible windows would be if the `excluded` window was closed
    @MainActor
    fileprivate func slots(without excluded: Window, _ rect: Rect) -> [(window: Window, rect: Rect)] {
        if let window = self as? Window { return [(window, rect)] }
        guard let container = self as? TilingContainer else { return [] }
        let children = container.inhabitedChildren
            .filter { $0.allInhabitedLeafWindowsRecursive.contains { $0 != excluded } }
        switch container.layout {
            case .accordion:
                let visible = container._mruChildren.first { children.contains($0) } ?? children.last
                return visible?.slots(without: excluded, rect) ?? []
            case .tiles:
                // The same math as in layoutTiles
                let orientation = container.orientation
                let sum = CGFloat(children.sumOfDouble { $0.getWeight(orientation) })
                guard let delta = (rect.getDimension(orientation) - sum).div(children.count) else { return [] }
                var rest = rect
                return children.flatMap { child in
                    let size = child.getWeight(orientation) + delta
                    var childRect = rest
                    switch orientation {
                        case .h:
                            childRect.width = size
                            rest.topLeftX += size
                        case .v:
                            childRect.height = size
                            rest.topLeftY += size
                    }
                    return child.slots(without: excluded, childRect)
                }
        }
    }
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
