import AppKit
import Common

@MainActor private var workspaceNameToWorkspace: [String: Workspace] = [:]

// Visibility bookkeeping lives in MonitorStack (keyed by stable display id). See MonitorStack.swift

// The returned workspace must be invisible and it must belong to the requested monitor
@MainActor func getStubWorkspace(for monitor: MonitorInfo) -> Workspace {
    let stack = monitor.monitorStack
    if let prev = stack.prevVisibleWorkspaceName.map({ Workspace.get(byName: $0) }),
       !prev.isVisible && prev.workspaceMonitor.stableId == stack.stableId && prev.forceAssignedMonitor == nil
    {
        return prev
    }
    if let candidate = Workspace.all
        .first(where: { !$0.isVisible && $0.workspaceMonitor.stableId == stack.stableId })
    {
        return candidate
    }
    return (1 ... Int.max).lazy
        .map { Workspace.get(byName: String($0)) }
        .first { $0.isEffectivelyEmpty && !$0.isVisible && !config.persistentWorkspaces.contains($0.name) && $0.forceAssignedMonitor == nil }
        .orDie("Can't create empty workspace")
}

final class Workspace: TreeNode, NonLeafTreeNodeObject, Hashable, Comparable {
    let name: String
    nonisolated private let nameLogicalSegments: StringLogicalSegments
    /// The stack currently displaying this workspace (bidirectional with MonitorStack.visibleWorkspace).
    /// Non-nil while the workspace is shown on an attached monitor OR held by a parked (disconnected) stack
    var visibleOnStack: MonitorStack? = nil
    /// The stack this workspace last belonged to. Interpreted only when the workspace is invisible
    var assignedStackId: MonitorStableId? = nil

    @MainActor
    private init(_ name: String) {
        self.name = name
        self.nameLogicalSegments = name.toLogicalSegments()
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    @MainActor static var all: [Workspace] {
        workspaceNameToWorkspace.values.sorted()
    }

    @MainActor static func get(byName name: String) -> Workspace {
        if let existing = workspaceNameToWorkspace[name] {
            return existing
        } else {
            let workspace = Workspace(name)
            workspaceNameToWorkspace[name] = workspace
            return workspace
        }
    }

    nonisolated static func < (lhs: Workspace, rhs: Workspace) -> Bool {
        lhs.nameLogicalSegments < rhs.nameLogicalSegments
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        workspaceMonitor.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Workspace")
    }

    @MainActor
    var description: String {
        let description = [
            ("name", name),
            ("isVisible", String(isVisible)),
            ("isEffectivelyEmpty", String(isEffectivelyEmpty)),
            ("doKeepAlive", String(config.persistentWorkspaces.contains(name))),
        ].map { "\($0.0): \(String(describing: $0.1).singleQuoted)" }.joined(separator: ", ")
        return "Workspace(\(description))"
    }

    @MainActor
    static func garbageCollectUnusedWorkspaces() {
        for name in config.persistentWorkspaces {
            _ = get(byName: name) // Make sure that all persistent workspaces are "cached"
        }
        workspaceNameToWorkspace = workspaceNameToWorkspace.filter { (_, workspace: Workspace) in
            config.persistentWorkspaces.contains(workspace.name) ||
                !workspace.isEffectivelyEmpty ||
                // visibleOnStack (not isVisible): a parked stack's workspace must survive GC,
                // or reattaching the display would resurrect a ghost object absent from this registry
                workspace.visibleOnStack != nil ||
                workspace.name == focus.workspace.name
        }
    }

    nonisolated static func == (lhs: Workspace, rhs: Workspace) -> Bool {
        check((lhs === rhs) == (lhs.name == rhs.name), "lhs: \(lhs) rhs: \(rhs)")
        return lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

extension Workspace {
    /// Exact-i3 workspace switching (verified against i3 src/workspace.c):
    /// - workspace WITH windows -> pinned to its monitor: focus jumps there (i3 workspace_show)
    /// - EMPTY workspace -> materializes on the given (focused) monitor, mimicking i3's
    ///   destroy-empty-on-leave + recreate-on-current-output behavior. Fixes upstream
    ///   AeroSpace teleporting focus to empty persistent workspaces' sticky monitors.
    /// workspace-to-monitor-force-assignment still wins: a force-pinned workspace never moves
    /// (setActiveWorkspace refuses, and focusWorkspace falls back to focusing it in place).
    @MainActor
    func summonOrFocus(on monitor: MonitorInfo) -> Bool {
        if !isVisible && isEffectivelyEmpty {
            _ = monitor.setActiveWorkspace(self)
        }
        return focusWorkspace()
    }

    @MainActor
    var isVisible: Bool { visibleOnStack?.isAttached == true }
    @MainActor
    var workspaceMonitor: MonitorInfo {
        forceAssignedMonitor
            ?? visibleOnStack?.liveMonitorApproximation
            ?? assignedStackId.flatMap { monitorStacks[$0] }?.liveMonitorApproximation
            ?? mainMonitorInfo
    }
}

extension MonitorInfo {
    @MainActor
    var activeWorkspace: Workspace {
        if let existing = monitorStack.visibleWorkspace {
            return existing
        }
        // What if monitor configuration changed? (display added/removed)
        reconcileMonitorStacks()
        if let existing = monitorStack.visibleWorkspace {
            return existing
        }
        // This Monitor isn't part of the current topology (stale object mid-reconfiguration).
        // Assign a stub directly instead of recursing forever
        let stub = getStubWorkspace(for: self)
        check(setActiveWorkspace(stub),
              "getStubWorkspace generated incompatible stub workspace (\(stub)) for the monitor (\(name))")
        return stub
    }

    @MainActor
    func setActiveWorkspace(_ workspace: Workspace) -> Bool {
        if !isValidAssignment(workspace: workspace, monitor: self) {
            return false
        }
        let stack = monitorStack
        if let oldStack = workspace.visibleOnStack, oldStack !== stack {
            // The workspace is moving here from another monitor: vacate it there
            oldStack.prevVisibleWorkspaceName = workspace.name
            oldStack.visibleWorkspace = nil
        }
        if let oldWorkspace = stack.visibleWorkspace, oldWorkspace !== workspace {
            stack.prevVisibleWorkspaceName = oldWorkspace.name
            oldWorkspace.visibleOnStack = nil
        }
        stack.visibleWorkspace = workspace
        workspace.visibleOnStack = stack
        workspace.assignedStackId = stack.stableId
        return true
    }
}

@MainActor
func gcMonitors() {
    let live = monitorInfos
    let needsReconcile = live.contains { monitorStacks[$0.stableId]?.visibleWorkspace == nil }
        || monitorStacks.values.contains { stack in stack.isAttached != live.contains { $0.stableId == stack.stableId } }
    if needsReconcile {
        reconcileMonitorStacks()
    }
}

@MainActor
private func isValidAssignment(workspace: Workspace, monitor: MonitorInfo) -> Bool {
    switch workspace.forceAssignedMonitor {
        case let forceAssigned? where forceAssigned.stableId != monitor.stableId: false
        default: true
    }
}
