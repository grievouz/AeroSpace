@testable import AppBundle
import Common
import XCTest

/// The heart of the unpinned-workspaces fork: workspaces are global and do NOT belong to a
/// monitor. `workspace X` brings an invisible X to the focused monitor; a workspace visible
/// on another monitor gets focus jumped to it instead (i3 semantics for the visible case).
@MainActor
final class UnpinnedWorkspacesTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
    }

    /// Mirrors the real target setup: landscape main + portrait secondary
    private func attachSecondMonitor() -> (main: Monitor, portrait: Monitor) {
        let main = testMonitors[0]
        let portrait = makeTestMonitor(id: 2, name: "Portrait", rect: Rect(topLeftX: -1440, topLeftY: -652, width: 1440, height: 2560), isMain: false)
        testMonitors = [main, portrait]
        reconcileMonitorStacks()
        return (main, portrait)
    }

    func testSwitchToInvisibleWorkspaceSummonsItToFocusedMonitor() async {
        let (main, portrait) = attachSecondMonitor()
        let portraitWsBefore = portrait.activeWorkspace

        // "5" was last seen on the portrait monitor, but is invisible now
        let five = Workspace.get(byName: "5")
        assertTrue(portrait.setActiveWorkspace(five))
        assertTrue(portrait.setActiveWorkspace(portraitWsBefore)) // hide 5 again
        XCTAssertFalse(five.isVisible)
        assertEquals(five.workspaceMonitor.stableId, portrait.stableId) // sticky: still "lives" on portrait

        // Focus is on the main monitor; alt-5 must bring 5 HERE, not teleport focus to portrait
        assertTrue(main.activeWorkspace.focusWorkspace())
        let result = await parseCommand("workspace 5").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(focus.workspace.name, "5")
        assertEquals(focus.workspace.workspaceMonitor.stableId, main.stableId) // summoned to main
        XCTAssertTrue(portrait.activeWorkspace === portraitWsBefore) // portrait untouched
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
        let sorted = sortedMonitors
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
