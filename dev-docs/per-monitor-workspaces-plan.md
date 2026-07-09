# Fork plan: per-monitor workspace stacks (i3-outputs semantics)

Verified against this checkout @ 649301b2 (upstream main). Baseline: builds with
Xcode 26.4 / Swift 6.3 via ./build-debug.sh, 382/382 tests green.

## Target behavior
- Each monitor owns an independent set of workspaces + its own "current" pointer.
- Switching workspaces on monitor A NEVER affects monitor B.
- `workspace X` = focused monitor's X (lazy-created). Same name may exist on
  multiple monitors independently.
- Focus anchored to the monitor; workspace derived from it.
- workspace-back-and-forth is per-monitor.
- Tiling tree / layouts / floating / modes untouched.

## Corrections vs first investigation
1. screenPointToPrevVisibleWorkspace is [CGPoint: String] (Workspace.swift:6).
2. FrozenFocus already has monitorId_oneBased (focus.swift:33-38) but positional,
   events-only.
3. Monitor identity today = rect.topLeftCorner CGPoint; no CGDirectDisplayID/UUID
   anywhere. monitorId computed positionally (model/MonitorEx.swift:14-18).
4. No didChangeScreenParametersNotification observer; topology detected lazily via
   gcMonitors() in refresh (refresh.swift:43) + activeWorkspace cache-miss.
5. getNextPrevWorkspace = WorkspaceCommand.swift:42-71.
6. Hidden global-model consumers: tree/frozen/closedWindowsCache.swift (lock-screen
   freeze/restore of ENTIRE monitor->ws map, :61-64, :80-84), ui/MenuBar.swift:34,
   ui/TrayMenuModel.swift, GlobalObserver.swift:64-70 (desktop click),
   mouse/moveWithMouse.swift:42,54, mouse/focusFollowsMouse.swift:31,
   tree/MacWindow.swift:26, util/appBundleUtil.swift:33,
   layout/layoutRecursive.swift:76, command/format.swift:148-169, subscriptions.swift:31.
7. Tests fake ONE hardcoded monitor via isUnitTest (model/Monitor.swift:88-111);
   multi-monitor seam must be added.
8. config-version<=1 derives persistentWorkspaces from keybindings
   (parseConfig.swift:276-289).

## 1. New data model
### Stable monitor identity
Display UUID via CGDisplayCreateUUIDFromDisplayID(NSScreenNumber). New
MonitorStableId Hashable wrapper; "test:<n>" in unit tests. Add stableId to
Monitor protocol, MonitorImpl, LazyMonitor, toMonitor, testMonitor.
Survives unplug/replug/rearrange. Collision fallback: append screens-index.

### MonitorStack (new file Sources/AppBundle/tree/MonitorStack.swift)
Replaces all four globals in Workspace.swift:4-8:
- monitorStacks: [MonitorStableId: MonitorStack] (includes detached/parked stacks)
- attachedStackIds: Set<MonitorStableId>
- MonitorStack: stableId, name, workspaces [String: Workspace] (namespace-local),
  currentName (invariant: always valid), prevName/prevDate (per-monitor
  back-and-forth), lastKnownTopLeft.
- workspace(named:) lazy-creates in-stack. setCurrent records prev.
- anyNonCurrentOrNewWorkspace() replaces getStubWorkspace, needed ONLY on transfer
  (switching never evicts anymore).
- per-stack gc(keepAliveNames:) replaces garbageCollectUnusedWorkspaces.
- assignedMonitorPoint sticky is deleted (stack ownership replaces it).

### Workspace identity
- Workspace gains `let stack: MonitorStack`; init no longer via global get().
- Equality/hash by OBJECT IDENTITY (was name-only, Workspace.swift:96-101 - the
  invariant check there is the heart of the old model).
- Comparable: sort (monitorId, nameLogicalSegments) - pin explicitly (initial-focus
  and tray depend on order).
- Shims kept for diff containment:
  - Workspace.all -> flatMap over stacks (includes detached)
  - Workspace.get(byName:) -> resolves in FOCUSED stack (lazy-create); explicit
    rewrites where wrong (closedWindowsCache, MenuBar)
  - isVisible -> stack.isAttached && stack.currentName == name
  - workspaceMonitor -> resolve stack.stableId among live monitors, else
    lastKnownTopLeft.monitorApproximation, else mainMonitor (forceAssigned removed)
  - Monitor.activeWorkspace -> stack(of: self).current
  - Monitor.setActiveWorkspace -> stack.setCurrent (false only if ws belongs to
    another stack)

## 2. Focus inversion (focus.swift)
- FrozenFocus: + monitorStackId: MonitorStableId (primary); keep positional
  monitorId_oneBased for events.
- live resolution: stack -> workspaces[name] ?? current -> window-override rule
  kept (:46-48).
- setFocus (:63-76): replace line ~72 teleport
  (workspace.workspaceMonitor.setActiveWorkspace) with
  newFocus.workspace.stack.setCurrent(newFocus.workspace). Infallible; keep -> Bool.
- DELETE _prevFocusedWorkspaceName/prevFocusedWorkspaceDate globals (:104-113);
  shim prevFocusedWorkspace -> focused stack's prevName. Consumers:
  WorkspaceBackAndForthCommand.swift:9, MacWindow.swift:88, WorkspaceCommandTest.
- checkOnFocusChangedCallbacks (:121-155): workspace-change = (stackId, name) pair
  compare; monitor-change by stableId (emit positional in event).
- onWorkspaceChanged (:173-196): env vars keep bare names; ADD
  AEROSPACE_FOCUSED_MONITOR_ID. ServerEvent.workspaceChanged gains monitorId
  (additive).
- initAppBundle.swift:23 -> stack(of: mainMonitor).current.focusWorkspace().
- GlobalObserver/mouse/MacWindow:26/appBundleUtil:33 correct verbatim once
  activeWorkspace is stack-backed.

## 3. Command audit (all 44 impl files checked)
- workspace X (WorkspaceCommand.swift:37): target.workspace.stack.workspace(named:X)
  .focusWorkspace() (resolve via target so --workspace targeting works). SMALL.
- workspace next/prev (:42-71): iterate current.stack sorted. SMALL.
- workspace-back-and-forth: stack.prevName. SMALL.
- move-node-to-workspace (:25): resolve X in the SUBJECT WINDOW's stack (i3
  semantics; focused stack when no --window-id). next/prev in-stack. SMALL.
- move-node-to-monitor: unchanged (lands on target monitor's current). NONE.
- move-workspace-to-monitor: REWRITE = stack transfer. Collision policy: target's
  same-named ws empty -> adopt; else rename incoming to first free "name.2..." +
  stderr warning. Source stack: setCurrent(anyNonCurrentOrNewWorkspace()).
- summon-workspace: REWRITE = THE cross-monitor grab by name (search all stacks,
  prefer non-focused) + recovery tool for detached stacks.
- list-workspaces: --all sorted (monitor, name), duplicates appear per-monitor;
  --monitor filter by stableId (replace Set<CGPoint> plumbing :40-55). Output
  format unchanged; disambiguate via existing %{monitor-id}:%{workspace}. No
  qualified name syntax in v1.
- list-windows --workspace name: union across stacks. SMALL.
- focus-monitor, focus (monitor edges), move (monitor edges), list-monitors:
  verbatim-correct. NONE.
- Everything tree-local (layout/resize/split/swap/fullscreen/modes/etc): NONE.
- Cross-cutting: resolveWorkspaceByBareName(_:) used by
  cmdResolveTargetOrReportError.swift:6,33 + list-windows:
  focused-stack-if-has-name > unique-owner-stack > force-assignment hint >
  create-on-focused.
- on-window-detected move-node-to-workspace: routes via window's monitor; the
  force-assignment hint gives designated-monitor routing for app rules.
- MenuBar.swift:34 / TrayMenuModel: WorkspaceViewModel carries stackId.

## 4. Config
- persistent-workspaces: keep-alive names per stack once created; lazy
  instantiation (no N-copies spam). config-version<=1 derivation unchanged.
  Later: table syntax { workspace, monitors } for pre-creation.
- workspace-to-monitor-force-assignment: REPURPOSE as placement hint for bare-name
  resolution/lazy creation. Remove from workspaceMonitor chain + delete
  isValidAssignment pinning (Workspace.swift:196-202). Config warning (not error).
- No config-version bump needed for v1.

## 5. Topology changes
reconcileMonitorStacks() replaces rearrangeWorkspacesOnMonitors (:165-194); called
from gcMonitors site (refresh.swift:43) + activeWorkspace miss + NEW
didChangeScreenParametersNotification observer in GlobalObserver.
- Detached display -> stack stays intact in monitorStacks ("parked"), windows hide
  on main monitor's corner; reattach by UUID -> exact restore. (Better than
  upstream's nearest-CGPoint scramble.)
- Focus repair: focused stack detached -> focus mainMonitor stack's current.
- closedWindowsCache: FrozenMonitor stores stableId instead of topLeftCorner;
  restore re-homes by stableId (fallback main).
- Stacks for detached displays kept forever (bounded); gc prunes empty ws inside
  but keeps parked current.

## 6. Parking/refresh
layoutWorkspaces (refresh.swift:155-202): hide loop iterates stacks; hide corner
keyed by stableId; detached stacks hide on main monitor. layoutRecursive.swift:76
verbatim-correct. Stub concept gone.

## 7. Tests
- Seam: testMonitors: [Monitor] settable global (model/Monitor.swift:97-111),
  distinct stableIds test:1/test:2, rects mirroring real setup (5K landscape +
  portrait). setUpWorkspacesForTests resets monitorStacks/attachedStackIds.
- Update: WorkspaceCommandTest (_prevFocusedWorkspaceName writes -> stack.prevName).
- New: (1) same-name independence across stacks; (2) per-monitor back-and-forth;
  (3) transfer + collision rename; (4) summon cross-stack; (5) detach/reattach
  identity-preserving + focus repair; (6) next/prev confined; (7) bare-name
  resolution precedence; (8) on-window-detected routing.

## 8. Build/run
Pure SPM debug loop: ./build-debug.sh -> .debug/{aerospace,AeroSpaceApp};
./run-debug.sh; ./run-cli.sh; ./swift-test.sh. Needs bash 5 ON PATH (homebrew).
Swift 6.3 system works (pin is 6.3.2 - swiftly optional). Debug build
auto-disables running release server. Accessibility: run from a Terminal with AX
permission; script/reset-accessibility-permission-for-debug.sh if TCC wedges.
Codesign cert only for install-from-sources.sh (release). DeskPad/BetterDisplay
for virtual-monitor testing.

LIVE-TEST PROTOCOL (learned 2026-07-08, the hard way): the debug build's
toggleReleaseServerIfDebug does NOT reliably disable an already-running release
AeroSpace - both WMs then fight over every window (heavy flicker, overlapping).
Before launching .debug/AeroSpaceApp: `aerospace enable off` on the RELEASE CLI
first, verify with `aerospace list-workspaces` failing/disabled, THEN launch.
Teardown: kill debug app, `aerospace enable on`. The release app keeps its own
workspace model while disabled, so the user's layout survives the session.
M2 CLI parity drill (switch/BAF/summon/move-workspace-to-monitor/GC) passed
2026-07-08 on the real 2-monitor setup; unplug/replug cable test still pending.

## 9. Milestones (REVISED 2026-07-08: Scope pivot)

PIVOT: after M3 (per-monitor namespaces) was built and green, the actual desired
model turned out to be Scope A, not Scope B: workspaces stay GLOBAL and UNPINNED.

SEMANTICS (final, verified 2026-07-08 against i3 userguide + src/workspace.c):
EXACT-i3. Real i3: workspaces are pinned to the output they were created on;
workspace_show only jumps focus (no re-assign path; even warps the pointer);
BUT empty workspaces are destroyed on leave (tree_close_internal) and recreated
on the CURRENT output. Upstream AeroSpace matched the pinning but not the
empty-workspace ephemerality - with persistent-workspaces, empty ones teleport
focus to their sticky monitor. The fork's summonOrFocus reproduces i3 exactly:
populated -> pinned, focus jumps; empty -> materializes on the focused monitor.
(An intermediate xmonad-view variant - summon even populated ones - was built
and then tightened to exact-i3 by gating the summon on isEffectivelyEmpty.)
`workspace X`: X visible on some monitor -> jump focus there (i3 visible-case);
X invisible -> summon it onto the focused monitor (fixes upstream's "empty
workspaces live on the main monitor" annoyance too). workspace-back-and-forth
follows the same rule. Force-assignment still pins (never summoned).
The M3 flag-day commit was dropped (reset, never pushed). M1+M2 retained.

M1 DONE: stable display-UUID monitor identity + multi-monitor test seam +
   didChangeScreenParametersNotification observer.
M2 DONE (live-verified incl. cable pull): MonitorStack registry keyed by
   stableId, global namespace kept; parking + exact restore on replug;
   closedWindowsCache by stableId.
M3 DONE (pivoted): Workspace.summonOrFocus(on:) + WorkspaceCommand +
   WorkspaceBackAndForthCommand routed through it. 388/388 tests green incl.
   UnpinnedWorkspacesTest (6 scenarios incl. force-assignment pin).
M4 NEXT: live test unpinned build -> install-from-sources for daily driving ->
   i3-style per-monitor sketchybar workspace bar (list-workspaces --monitor,
   exec-on-workspace-change; see AeroSpace goodies doc).

## 10. Risks
1. Display UUID stability (clones/no-EDID-serial): dedupe by screens-index,
   fallback name; degrades to old behavior, not corruption.
2. closedWindowsCache/lock-screen = most fragile hidden consumer; test every
   milestone (macOS detaches displays during lock).
3. Workspace sort order feeds initial focus + tray; pin explicitly.
4. focusFollowsMouse race: focused-monitor derives from window's stack by
   construction; watch _lastKnownFocus comparisons.
5. Per-stack gc must keep the focused name alive (upstream guard :92).
6. Swift 6 concurrency: new globals @MainActor; MonitorStableId Sendable.

## Rebase strategy
Hardest-forked: tree/Workspace.swift, focus.swift, layout/refresh.swift,
closedWindowsCache.swift, command/impl/{Workspace,SummonWorkspace,
MoveWorkspaceToMonitor,MoveNodeToWorkspace,ListWorkspaces}Command.swift,
ui/TrayMenuModel.swift, model/Monitor(Ex).swift.
Containment: new model code in NEW files; keep upstream symbol names as shims;
don't touch Sources/Common grammar except additive flags; rebase upstream onto
pre-M3 tags regularly; post-M3 conflicts in the 8 hard files are manual.
