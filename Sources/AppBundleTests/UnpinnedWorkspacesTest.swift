@testable import AppBundle
import Common
import XCTest

/// Exact-i3 workspace switching (verified against i3 src/workspace.c):
/// - a workspace WITH windows is pinned to its monitor - switching to it jumps focus there
/// - an EMPTY workspace materializes on the focused monitor (i3 destroys empty workspaces
///   on leave and recreates them on the current output; our persistent workspaces mimic that)
@MainActor
final class UnpinnedWorkspacesTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
    }

    /// Mirrors the real target setup: landscape main + portrait secondary
    private func attachSecondMonitor() -> (main: MonitorInfo, portrait: MonitorInfo) {
        let main = testMonitors[0]
        let portrait = makeTestMonitor(id: 2, name: "Portrait", rect: Rect(topLeftX: -1440, topLeftY: -652, width: 1440, height: 2560), isMain: false)
        testMonitors = [main, portrait]
        reconcileMonitorStacks()
        return (main, portrait)
    }

    func testSwitchToEmptyInvisibleWorkspaceSummonsItToFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.activeWorkspace

        // Empty "5" was last seen on the portrait monitor, but is invisible now
        let five = Workspace.get(byName: "5")
        assertTrue(portrait.setActiveWorkspace(five))
        assertTrue(portrait.setActiveWorkspace(portraitWsBefore)) // hide 5 again
        XCTAssertFalse(five.isVisible)
        assertEquals(five.workspaceMonitor.stableId, portrait.stableId) // sticky: still "lives" on portrait

        // Focus is on the main monitor; alt-5 must bring empty 5 HERE (i3 recreates empty
        // workspaces on the current output), not teleport focus to portrait
        assertTrue(main.activeWorkspace.focusWorkspace())
        let result = await parseCommand("workspace 5").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "5")
        assertEquals(focus.workspace.workspaceMonitor.stableId, main.stableId) // summoned to main
        XCTAssertTrue(portrait.activeWorkspace === portraitWsBefore) // portrait untouched
    }

    func testSwitchToPopulatedInvisibleWorkspaceJumpsToItsMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.activeWorkspace

        // Populated "5" lives on the portrait monitor, invisible behind portraitWsBefore
        let five = Workspace.get(byName: "5")
        TestWindow.new(id: 1, parent: five.rootTilingContainer)
        assertTrue(portrait.setActiveWorkspace(five))
        assertTrue(portrait.setActiveWorkspace(portraitWsBefore)) // hide 5 again
        XCTAssertFalse(five.isVisible)
        XCTAssertFalse(five.isEffectivelyEmpty)

        // i3 pinning: a workspace with windows stays on its monitor; focus JUMPS there
        assertTrue(main.activeWorkspace.focusWorkspace())
        let mainWsBefore = main.activeWorkspace
        let result = await parseCommand("workspace 5").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "5")
        assertEquals(focus.workspace.workspaceMonitor.stableId, portrait.stableId) // NOT summoned
        XCTAssertTrue(main.activeWorkspace === mainWsBefore) // main untouched
    }

    func testSwitchToWorkspaceVisibleOnOtherMonitorJumpsFocus() async {
        let (main, portrait) = attachSecondMonitor()

        let eleven = Workspace.get(byName: "11")
        assertTrue(portrait.setActiveWorkspace(eleven)) // 11 is VISIBLE on portrait
        let mainWs = main.activeWorkspace
        assertTrue(mainWs.focusWorkspace())

        let result = await parseCommand("workspace 11").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "11")
        // Focus JUMPED to the portrait; 11 wasn't yanked to main
        assertEquals(focus.workspace.workspaceMonitor.stableId, portrait.stableId)
        XCTAssertTrue(main.activeWorkspace === mainWs)
    }

    func testFreshEmptyWorkspaceIsCreatedOnFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()

        // Focus the PORTRAIT monitor, then switch to a brand-new workspace
        assertTrue(portrait.activeWorkspace.focusWorkspace())
        let result = await parseCommand("workspace fresh").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "fresh")
        // Upstream would have placed it on the MAIN monitor (empty ws default). Not anymore:
        assertEquals(focus.workspace.workspaceMonitor.stableId, portrait.stableId)
        XCTAssertTrue(main.activeWorkspace.workspaceMonitor.stableId == main.stableId)
    }

    func testBackAndForthSummonsInvisiblePrevToFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()

        // History: focus "a" (on main), then "b" (on main). prev = "a", invisible
        let a = Workspace.get(byName: "a")
        assertTrue(main.setActiveWorkspace(a))
        assertTrue(a.focusWorkspace())
        let b = Workspace.get(byName: "b")
        assertTrue(main.setActiveWorkspace(b))
        assertTrue(b.focusWorkspace())
        _prevFocusedWorkspaceName = "a"

        // Move focus (not workspaces) to the portrait, then back-and-forth:
        // "a" must appear on the PORTRAIT (where we are), not teleport us to main
        assertTrue(portrait.activeWorkspace.focusWorkspace())
        _prevFocusedWorkspaceName = "a"
        let result = await parseCommand("workspace-back-and-forth").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "a")
        assertEquals(focus.workspace.workspaceMonitor.stableId, portrait.stableId)
    }

    func testMoveNodeToEmptyWorkspaceRehomesItToSubjectMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.activeWorkspace

        // Empty "3" was last seen on the portrait monitor (persistent workspaces keep sticky homes)
        let three = Workspace.get(byName: "3")
        assertTrue(portrait.setActiveWorkspace(three))
        assertTrue(portrait.setActiveWorkspace(portraitWsBefore))
        XCTAssertFalse(three.isVisible)
        assertEquals(three.workspaceMonitor.stableId, portrait.stableId)

        // A window on the MAIN monitor is focused; alt-shift-3 must keep it on MY monitor
        let mainWs = main.activeWorkspace
        assertTrue(mainWs.focusWorkspace())
        let window = TestWindow.new(id: 42, parent: mainWs.rootTilingContainer)
        assertTrue(window.focusWindow())

        let result = await parseCommand("move-node-to-workspace 3").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        XCTAssertTrue(window.nodeWorkspace === three)
        // The empty workspace was re-homed to the subject's monitor, i3-ephemerality style
        assertEquals(three.workspaceMonitor.stableId, main.stableId)
        XCTAssertTrue(portrait.activeWorkspace === portraitWsBefore) // portrait untouched

        // And the follow-up `workspace 3` (the user's alt-shift-3 binding) shows it HERE
        let result2 = await parseCommand("workspace 3").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result2.exitCode.rawValue, 0)
        XCTAssertTrue(focus.workspace === three)
        assertEquals(focus.workspace.workspaceMonitor.stableId, main.stableId)
    }

    func testUnpluggingFocusedMonitorRepairsFocusToLiveMonitor() {
        let (main, portrait) = attachSecondMonitor()
        // Focus a workspace on the portrait monitor
        let portraitWs = portrait.activeWorkspace
        assertTrue(portraitWs.focusWorkspace())
        assertEquals(focus.workspace.workspaceMonitor.stableId, portrait.stableId)

        // Unplug the portrait (the focused monitor)
        testMonitors = [main]
        reconcileMonitorStacks()

        // Focus must NOT be stranded on the now-parked, invisible portrait workspace
        XCTAssertTrue(focus.workspace.isVisible)
        assertEquals(focus.workspace.workspaceMonitor.stableId, main.stableId)
    }

    func testStaleMonitorDoesNotResurrectParkedStack() {
        let (main, portrait) = attachSecondMonitor()
        let portraitWs = portrait.activeWorkspace
        assertTrue(portrait.setActiveWorkspace(portraitWs))

        // Unplug the portrait, then touch its stack via the STALE Monitor object
        testMonitors = [main]
        reconcileMonitorStacks()
        XCTAssertFalse(portrait.monitorStack.isAttached)
        _ = portrait.monitorStack // getter access must not re-attach it
        XCTAssertFalse(portrait.monitorStack.isAttached)
        XCTAssertFalse(portraitWs.isVisible)
    }

    func testDetachParksAndReattachRestoresExactly() {
        let (main, portrait) = attachSecondMonitor()
        let eleven = Workspace.get(byName: "11")
        assertTrue(portrait.setActiveWorkspace(eleven))

        // Unplug the portrait
        testMonitors = [main]
        reconcileMonitorStacks()
        XCTAssertFalse(eleven.isVisible)

        // Replug: the same workspace object is visible on it again
        testMonitors = [main, portrait]
        reconcileMonitorStacks()
        XCTAssertTrue(portrait.activeWorkspace === eleven)
        XCTAssertTrue(eleven.isVisible)
    }

    func testForceAssignedWorkspaceIsNotSummoned() async {
        let (main, portrait) = attachSecondMonitor()

        // Pin "P" to the portrait (monitor 1 in sortedMonitors order: portrait is leftmost)
        let sorted = sortedMonitorInfos
        let portraitSortedId = (sorted.firstIndex { $0.stableId == portrait.stableId }).orDie() + 1
        config.workspaceToMonitorForceAssignment = ["P": [.sequenceNumber(portraitSortedId)]]
        defer { config.workspaceToMonitorForceAssignment = [:] }

        let p = Workspace.get(byName: "P")
        XCTAssertFalse(p.isVisible)
        assertTrue(main.activeWorkspace.focusWorkspace())

        let result = await parseCommand("workspace P").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "P")
        // Force-assignment wins over summoning: P appears on ITS monitor, focus teleports (upstream behavior)
        assertEquals(focus.workspace.workspaceMonitor.stableId, portrait.stableId)
    }
}
