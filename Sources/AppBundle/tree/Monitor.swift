import AppKit
import Common

@MainActor private var monitorsById: [MonitorStableId: Monitor] = [:]

final class Monitor: TreeNode, NonLeafTreeNodeObject {
    fileprivate(set) var isAttached = true
    fileprivate var _info: MonitorInfo
    var info: MonitorInfo { _info }

    @MainActor fileprivate init(_ info: MonitorInfo) {
        self._info = info
        isAttached = globalUnsortedMonitorInfos.contains { $0.stableId == info.stableId }
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        info.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Monitor")
    }

    @MainActor static var all: [Monitor] { Array(monitorsById.values) }
}

extension MonitorInfo {
    @MainActor var visibleWorkspace: Workspace { // todo revisit this API
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }

    @MainActor func toMonitorOrRearrangeMonitors() -> Monitor {
        if let existing = monitorsById[stableId] {
            return existing
        }
        let monitor = Monitor(self)
        monitorsById[stableId] = monitor
        return monitor
    }

    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool { // todo revisit this API (new name: setVisibleWorkspace)
        let container = toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        return container.setVisibleWorkspace(workspace)
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        return toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(workspace)
    }
}

@MainActor func gcMonitors() {
    // Keep disconnected monitor trees intact so their workspaces return with the display.
    let live = globalUnsortedMonitorInfos
    let ids = Set(live.map(\.stableId))
    for monitor in monitorsById.values {
        monitor.isAttached = ids.contains(monitor.info.stableId)
    }
    for info in live {
        info.toMonitorOrRearrangeMonitors()._info = info
    }
    if !live.isEmpty, (globalFocus.workspace.parent?.parent as? Monitor)?.isAttached == false {
        _ = mainMonitorInfo.visibleWorkspace.focusWorkspace()
    }
}
