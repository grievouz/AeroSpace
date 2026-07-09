import Common

struct MoveNodeToWorkspaceCommand: Command {
    let args: MoveNodeToWorkspaceCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache: Bool = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        let subjectWs = window.nodeWorkspace
        let targetWorkspace: Workspace
        switch args.target.val {
            case .relative(let nextPrev):
                guard let subjectWs else { return .fail(io.err("Window \(window.windowId) doesn't belong to any workspace")) }
                let ws = getNextPrevWorkspace(
                    current: subjectWs,
                    isNext: nextPrev == .next,
                    wrapAround: args.wrapAround,
                    stdin: args.useStdin ? io.readStdin() : nil,
                    target: target,
                )
                guard let ws = ws.getOrNil(appendErrorTo: &io.stderr) else { return .fail }
                targetWorkspace = ws
            case .direct(let name):
                targetWorkspace = Workspace.get(byName: name.raw)
                // i3-fork: an EMPTY invisible workspace behaves as if it doesn't exist (i3
                // destroys empty workspaces; our persistent ones emulate that). Re-home it to
                // the subject window's monitor instead of wherever it was last seen - otherwise
                // 'move-node-to-workspace 3' silently sends the window to the OTHER monitor.
                // Same rule as summonOrFocus, but without making the workspace visible
                if !targetWorkspace.isVisible && targetWorkspace.isEffectivelyEmpty {
                    // If the empty workspace is held by a PARKED stack (display off), its
                    // visibleOnStack still points there and would override assignedStackId in
                    // workspaceMonitor - vacate it first so the re-home actually takes effect
                    if let parkedStack = targetWorkspace.visibleOnStack {
                        parkedStack.visibleWorkspace = nil
                        parkedStack.prevVisibleWorkspaceName = targetWorkspace.name
                        targetWorkspace.visibleOnStack = nil
                    }
                    targetWorkspace.assignedStackId = target.workspace.workspaceMonitor.monitorStack.stableId
                }
        }
        return moveWindowToWorkspace(window, targetWorkspace, io, focusFollowsWindow: args.focusFollowsWindow, failIfNoop: args.failIfNoop)
    }
}

@MainActor
func moveWindowToWorkspace(_ window: Window, _ targetWorkspace: Workspace, _ io: CmdIo, focusFollowsWindow: Bool, failIfNoop: Bool, index: Int = INDEX_BIND_LAST) -> BinaryExitCode {
    if window.nodeWorkspace == targetWorkspace {
        return switch failIfNoop {
            case true: .fail
            case false:
                .succ(io.err("Window '\(window.windowId)' already belongs to workspace '\(targetWorkspace.name)'. Tip: use --fail-if-noop to exit with non-zero code"))
        }
    }
    let targetContainer: NonLeafTreeNodeObject = window.isFloating
        ? targetWorkspace.floatingWindowsContainer
        : targetWorkspace.rootTilingContainer
    window.bind(to: targetContainer, adaptiveWeight: WEIGHT_AUTO, index: index)
    return .from(bool: focusFollowsWindow ? window.focusWindow() : true)
}
