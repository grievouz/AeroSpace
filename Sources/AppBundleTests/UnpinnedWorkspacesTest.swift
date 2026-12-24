@testable import AppBundle
import Common
import Testing

/// Exact-i3 workspace switching (verified against i3 src/workspace.c):
/// - a workspace WITH windows is pinned to its monitor - switching to it jumps focus there
/// - an EMPTY workspace materializes on the focused monitor (i3 destroys empty workspaces
///   on leave and recreates them on the current output; our persistent workspaces mimic that)
@MainActor
@Suite(.serializedGlobally)
struct UnpinnedWorkspacesTest {
    init() {
        setUpWorkspacesForTests()
    }

    /// Mirrors the real target setup: landscape main + portrait secondary
    private func attachSecondMonitor() -> (main: MonitorInfo, portrait: MonitorInfo) {
        let main = unsafe testMonitors[0]
        let portrait = makeTestMonitor(id: 2, name: "Portrait", rect: Rect(topLeftX: -1440, topLeftY: -652, width: 1440, height: 2560), isMain: false)
        unsafe testMonitors = [main, portrait]
        gcMonitors()
        return (main, portrait)
    }

    @Test func testConnectedMonitorGetsFreeWorkspaceFromConfig() {
        config.persistentWorkspaces = ["1", "2", "3"]
        let main = unsafe testMonitors[0]
        assertTrue(Workspace.get(byName: "1").focusWorkspace())
        TestWindow.new(id: 1, parent: Workspace.get(byName: "2").rootTilingContainer)

        let (_, portrait) = attachSecondMonitor()
        assertEquals(portrait.visibleWorkspace.name, "3") // 1 is visible, 2 has windows
        assertEquals(main.visibleWorkspace.name, "1")
    }

    @Test func testConnectedMonitorGetsNewWorkspaceIfAllAreTaken() {
        config.persistentWorkspaces = ["1", "2"]
        assertTrue(Workspace.get(byName: "1").focusWorkspace())
        TestWindow.new(id: 1, parent: Workspace.get(byName: "2").rootTilingContainer)

        let (_, portrait) = attachSecondMonitor()
        assertEquals(portrait.visibleWorkspace.name, "3")
    }

    @Test func testSwitchToEmptyInvisibleWorkspaceSummonsItToFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.visibleWorkspace

        // Empty "5" was last seen on the portrait monitor, but is invisible now
        let five = Workspace.get(byName: "5")
        assertTrue(portrait.setVisibleWorkspace(five))
        assertTrue(portrait.setVisibleWorkspace(portraitWsBefore)) // hide 5 again
        assertFalse(five.isVisible)
        assertEquals(five.workspaceMonitorInfo.stableId, portrait.stableId) // sticky: still "lives" on portrait

        // Focus is on the main monitor; alt-5 must bring empty 5 HERE (i3 recreates empty
        // workspaces on the current output), not teleport focus to portrait
        assertTrue(main.visibleWorkspace.focusWorkspace())
        let result = await parseCommand("workspace 5").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "5")
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, main.stableId) // summoned to main
        assertTrue(portrait.visibleWorkspace === portraitWsBefore) // portrait untouched
    }

    @Test func testSwitchToPopulatedInvisibleWorkspaceJumpsToItsMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.visibleWorkspace

        // Populated "5" lives on the portrait monitor, invisible behind portraitWsBefore
        let five = Workspace.get(byName: "5")
        TestWindow.new(id: 1, parent: five.rootTilingContainer)
        assertTrue(portrait.setVisibleWorkspace(five))
        assertTrue(portrait.setVisibleWorkspace(portraitWsBefore)) // hide 5 again
        assertFalse(five.isVisible)
        assertFalse(five.isEffectivelyEmpty)

        // i3 pinning: a workspace with windows stays on its monitor; focus JUMPS there
        assertTrue(main.visibleWorkspace.focusWorkspace())
        let mainWsBefore = main.visibleWorkspace
        let result = await parseCommand("workspace 5").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "5")
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, portrait.stableId) // NOT summoned
        assertTrue(main.visibleWorkspace === mainWsBefore) // main untouched
    }

    @Test func testSwitchToWorkspaceVisibleOnOtherMonitorJumpsFocus() async {
        let (main, portrait) = attachSecondMonitor()

        let eleven = Workspace.get(byName: "11")
        assertTrue(portrait.setVisibleWorkspace(eleven)) // 11 is VISIBLE on portrait
        let mainWs = main.visibleWorkspace
        assertTrue(mainWs.focusWorkspace())

        let result = await parseCommand("workspace 11").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "11")
        // Focus JUMPED to the portrait; 11 wasn't yanked to main
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, portrait.stableId)
        assertTrue(main.visibleWorkspace === mainWs)
    }

    @Test func testFreshEmptyWorkspaceIsCreatedOnFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()

        // Focus the PORTRAIT monitor, then switch to a brand-new workspace
        assertTrue(portrait.visibleWorkspace.focusWorkspace())
        let result = await parseCommand("workspace fresh").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "fresh")
        // Upstream would have placed it on the MAIN monitor (empty ws default). Not anymore:
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, portrait.stableId)
        assertTrue(main.visibleWorkspace.workspaceMonitorInfo.stableId == main.stableId)
    }

    @Test func testBackAndForthSummonsInvisiblePrevToFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()

        // History: focus "a" (on main), then "b" (on main). prev = "a", invisible
        let a = Workspace.get(byName: "a")
        assertTrue(main.setVisibleWorkspace(a))
        assertTrue(a.focusWorkspace())
        let b = Workspace.get(byName: "b")
        assertTrue(main.setVisibleWorkspace(b))
        assertTrue(b.focusWorkspace())
        _prevFocusedWorkspaceName = "a"

        // Move focus (not workspaces) to the portrait, then back-and-forth:
        // "a" must appear on the PORTRAIT (where we are), not teleport us to main
        assertTrue(portrait.visibleWorkspace.focusWorkspace())
        _prevFocusedWorkspaceName = "a"
        let result = await parseCommand("workspace-back-and-forth").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "a")
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, portrait.stableId)
    }

    @Test func testMoveNodeToEmptyWorkspaceRehomesItToSubjectMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.visibleWorkspace

        // Empty "3" was last seen on the portrait monitor (persistent workspaces keep sticky homes)
        let three = Workspace.get(byName: "3")
        assertTrue(portrait.setVisibleWorkspace(three))
        assertTrue(portrait.setVisibleWorkspace(portraitWsBefore))
        assertFalse(three.isVisible)
        assertEquals(three.workspaceMonitorInfo.stableId, portrait.stableId)

        // A window on the MAIN monitor is focused; alt-shift-3 must keep it on MY monitor
        let mainWs = main.visibleWorkspace
        assertTrue(mainWs.focusWorkspace())
        let window = TestWindow.new(id: 42, parent: mainWs.rootTilingContainer)
        assertTrue(window.focusWindow())

        let result = await parseCommand("move-node-to-workspace 3").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertTrue(window.nodeWorkspace === three)
        // The empty workspace was re-homed to the subject's monitor, i3-ephemerality style
        assertEquals(three.workspaceMonitorInfo.stableId, main.stableId)
        assertTrue(portrait.visibleWorkspace === portraitWsBefore) // portrait untouched

        // And the follow-up `workspace 3` (the user's alt-shift-3 binding) shows it HERE
        let result2 = await parseCommand("workspace 3").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result2.exitCode.rawValue, 0)
        assertTrue(globalFocus.workspace === three)
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, main.stableId)
    }

    @Test func testUnpluggingFocusedMonitorRepairsFocusToLiveMonitor() {
        let (main, portrait) = attachSecondMonitor()
        // Focus a workspace on the portrait monitor
        let portraitWs = portrait.visibleWorkspace
        assertTrue(portraitWs.focusWorkspace())
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, portrait.stableId)

        // Unplug the portrait (the focused monitor)
        unsafe testMonitors = [main]
        gcMonitors()

        // Focus must NOT be stranded on the now-parked, invisible portrait workspace
        assertTrue(globalFocus.workspace.isVisible)
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, main.stableId)
    }

    @Test func testStaleMonitorDoesNotResurrectParkedStack() {
        let (main, portrait) = attachSecondMonitor()
        let portraitWs = portrait.visibleWorkspace
        assertTrue(portrait.setVisibleWorkspace(portraitWs))

        // Unplug the portrait, then touch its stack via the STALE Monitor object
        unsafe testMonitors = [main]
        gcMonitors()
        assertFalse(portrait.toMonitorOrRearrangeMonitors().isAttached)
        _ = portrait.toMonitorOrRearrangeMonitors() // getter access must not re-attach it
        assertFalse(portrait.toMonitorOrRearrangeMonitors().isAttached)
        assertFalse(portraitWs.isVisible)
    }

    @Test func testDetachParksAndReattachRestoresExactly() {
        let (main, portrait) = attachSecondMonitor()
        let eleven = Workspace.get(byName: "11")
        assertTrue(portrait.setVisibleWorkspace(eleven))

        // Unplug the portrait
        unsafe testMonitors = [main]
        gcMonitors()
        Workspace.garbageCollectUnusedWorkspaces()
        assertFalse(eleven.isVisible)

        // Replug: the same workspace object is visible on it again
        unsafe testMonitors = [main, portrait]
        gcMonitors()
        assertTrue(portrait.visibleWorkspace === eleven)
        assertTrue(eleven.isVisible)
    }

    @Test func testForceAssignedWorkspaceIsNotSummoned() async {
        let (main, portrait) = attachSecondMonitor()

        // Pin "P" to the portrait (monitor 1 in sortedMonitors order: portrait is leftmost)
        let sorted = globalSortedMonitorInfos
        let portraitSortedId = (sorted.firstIndex { $0.stableId == portrait.stableId }).orDie() + 1
        config.workspaceToMonitorForceAssignment = ["P": [.sequenceNumber(portraitSortedId)]]
        defer { config.workspaceToMonitorForceAssignment = [:] }

        let p = Workspace.get(byName: "P")
        assertFalse(p.isVisible)
        assertTrue(main.visibleWorkspace.focusWorkspace())

        let result = await parseCommand("workspace P").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "P")
        // Force-assignment wins over summoning: P appears on ITS monitor, focus teleports (upstream behavior)
        assertEquals(globalFocus.workspace.workspaceMonitorInfo.stableId, portrait.stableId)
    }
}
