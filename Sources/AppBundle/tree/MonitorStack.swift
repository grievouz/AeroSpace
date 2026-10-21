import AppKit
import Common

/// Per-monitor workspace bookkeeping, keyed by stable display identity.
///
/// M2 of the per-monitor workspace-stacks fork (dev-docs/per-monitor-workspaces-plan.md):
/// workspace names are still one global namespace and a workspace is visible on at most one
/// monitor (upstream parity), but the "which workspace does this monitor show" state lives
/// here (keyed by display UUID) instead of upstream's CGPoint-keyed dicts.
///
/// A disconnected display's stack is kept ("parked") with its visibleWorkspace intact, so the
/// workspace is restored exactly when the display returns. Upstream instead remapped by nearest
/// coordinate, which scrambles workspaces across the remaining monitors.
@MainActor final class MonitorStack {
    let stableId: MonitorStableId
    var name: String
    var lastKnownTopLeft: CGPoint
    /// false while the display is disconnected (the stack is "parked")
    var isAttached: Bool = true
    /// The workspace this monitor currently shows (or last showed, while parked)
    var visibleWorkspace: Workspace? = nil
    /// The workspace that was previously visible on this monitor. Used by getStubWorkspace
    var prevVisibleWorkspaceName: String? = nil

    init(stableId: MonitorStableId, name: String, lastKnownTopLeft: CGPoint) {
        self.stableId = stableId
        self.name = name
        self.lastKnownTopLeft = lastKnownTopLeft
    }

    /// The live monitor currently backing this stack. nil while parked
    var liveMonitor: MonitorInfo? { monitorInfos.first { $0.stableId == stableId } }

    /// Best live representation of this stack's position: its own monitor, or (while parked)
    /// the live monitor closest to where the display used to be
    var liveMonitorApproximation: MonitorInfo { liveMonitor ?? lastKnownTopLeft.monitorApproximation }
}

@MainActor var monitorStacks: [MonitorStableId: MonitorStack] = [:]

extension MonitorInfo {
    /// The monitor's stack. Lazily created. Does NOT touch attachment/position:
    /// a STALE Monitor object (a display no longer in the live topology, reached mid-
    /// reconfiguration) must not resurrect its parked stack. reconcileMonitorStacks is the
    /// sole authority for isAttached + lastKnownTopLeft. A brand-new stack defaults to
    /// isAttached=true (correct: it's only created for a monitor we're actively laying out)
    @MainActor var monitorStack: MonitorStack {
        if let existing = monitorStacks[stableId] {
            existing.name = name // harmless refresh
            return existing
        }
        let stack = MonitorStack(stableId: stableId, name: name, lastKnownTopLeft: rect.topLeftCorner)
        monitorStacks[stableId] = stack
        return stack
    }
}

@MainActor private var reconcileReentrancyGuard = false

/// Reconcile stacks with the current display topology. Replaces upstream's
/// rearrangeWorkspacesOnMonitors (nearest-CGPoint remap) with stable-identity semantics:
/// - a display that disappeared -> its stack is parked, visibleWorkspace kept for exact restore
/// - a display that (re)appeared -> its stack is re-attached (restoring the parked workspace)
///   or freshly created with a stub workspace
@MainActor func reconcileMonitorStacks() {
    let live = monitorInfos
    let liveIds = live.map(\.stableId).toSet()
    var anyDetached = false
    // Park first, so parked workspaces read as invisible when stubs are picked below
    for stack in monitorStacks.values where !liveIds.contains(stack.stableId) {
        if stack.isAttached { anyDetached = true }
        stack.isAttached = false
    }
    for monitor in live {
        // reconcile is the sole authority for attachment + position (the getter no longer is)
        let stack = monitor.monitorStack
        stack.isAttached = true
        stack.lastKnownTopLeft = monitor.rect.topLeftCorner
        stack.name = monitor.name
        if stack.visibleWorkspace == nil {
            let stub = getStubWorkspace(for: monitor)
            check(monitor.setActiveWorkspace(stub),
                  "getStubWorkspace generated incompatible stub workspace (\(stub)) for the monitor (\(monitor.name))")
        }
    }
    // #4: if the focused workspace's display was just unplugged, its workspace is now parked
    // (invisible) yet still focused - keystrokes and new windows would vanish into the corner.
    // Move focus to a live monitor's workspace, like upstream (and macOS) do on disconnect
    if anyDetached && !reconcileReentrancyGuard {
        let focusedStack = focus.workspace.visibleOnStack
            ?? focus.workspace.assignedStackId.flatMap { monitorStacks[$0] }
        if focusedStack?.isAttached != true, let live = mainMonitorInfo.monitorStack.visibleWorkspace {
            reconcileReentrancyGuard = true
            defer { reconcileReentrancyGuard = false }
            _ = live.focusWorkspace()
        }
    }
}
