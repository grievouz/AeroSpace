@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct DwindleTest {
    let workspace: Workspace

    init() {
        setUpWorkspacesForTests()
        config.dwindle = true
        // The default normalizations, which most of the users have
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        workspace = globalFocus.workspace
    }

    private func open(_ id: OpaqueWindowId) async throws -> TestWindow {
        let window = TestWindow.new(id: id, parent: workspace.floatingWindowsContainer)
        _ = try await window.relayoutWindow(on: workspace, .nonCancellable, forceTile: true)
        return window
    }

    private var layout: LayoutDescription { workspace.rootTilingContainer.layoutDescription }

    /// Same steps as in a light session that is caused by mouse move
    private func drag(_ window: Window, _ x: CGFloat, _ y: CGFloat) async throws {
        currentlyManipulatedWithMouseWindowId = window.windowId
        defer { currentlyManipulatedWithMouseWindowId = nil }
        dragTilingWindowForDwindle(window, to: Point(x: x, y: y))
        workspace.normalizeContainers()
        try await workspace.layoutWorkspace()
    }

    @Test func newWindowsSpiral_evenWithoutLayoutInBetween() async throws {
        for id in 1 ... 4 { _ = try await open(OpaqueWindowId(UInt64(id))) }
        workspace.normalizeContainers()
        assertEquals(layout, .h_tiles([
            .window(1),
            .v_tiles([.window(2), .h_tiles([.window(3), .window(4)])]),
        ]))
    }

    @Test func newWindowSplitsFocusedWindow() async throws {
        let first = try await open(1)
        _ = try await open(2)
        first.markAsMostRecentChild()
        _ = try await open(3)
        assertEquals(layout, .h_tiles([.v_tiles([.window(1), .window(3)]), .window(2)]))
    }

    @Test func splitFollowsShape_notNesting() async throws {
        let first = try await open(1)
        let second = try await open(2)
        first.setWeight(.h, 300)
        second.setWeight(.h, 1620) // Still wider than high
        _ = try await open(3)
        workspace.normalizeContainers()
        assertEquals(layout, .h_tiles([.window(1), .h_tiles([.window(2), .window(3)])]))
    }

    @Test func closedWindowGivesSpaceBack() async throws {
        for id in 1 ... 3 { _ = try await open(OpaqueWindowId(UInt64(id))) }
        workspace.rootTilingContainer.allLeafWindowsRecursive.last?.unbindFromParent()
        workspace.normalizeContainers()
        assertEquals(layout, .h_tiles([.window(1), .window(2)]))
    }

    @Test func newWindowJoinsAccordion() async throws {
        _ = try await open(1)
        _ = try await open(2)
        workspace.rootTilingContainer.layout = .accordion
        _ = try await open(3)
        assertEquals(layout, .h_accordion([.window(1), .window(2), .window(3)]))
    }

    @Test func moveNodeToWorkspaceSplits() async throws {
        _ = try await open(1)
        _ = try await open(2)
        let other = Workspace.get(byName: "other")
        let moved = TestWindow.new(id: 3, parent: other.rootTilingContainer)
        assertEquals(moved.focusWindow(), true)
        await parseCommand("move-node-to-workspace \(workspace.name)").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(layout, .h_tiles([.window(1), .v_tiles([.window(2), .window(3)])]))
    }

    @Test(arguments: [
        (Point(x: 1000, y: 540), LayoutDescription.h_tiles([.window(1), .h_tiles([.window(3), .window(2)])])),
        (Point(x: 1900, y: 540), LayoutDescription.h_tiles([.window(1), .h_tiles([.window(2), .window(3)])])),
        (Point(x: 1440, y: 20), LayoutDescription.h_tiles([.window(1), .v_tiles([.window(3), .window(2)])])),
        (Point(x: 1440, y: 1000), LayoutDescription.h_tiles([.window(1), .v_tiles([.window(2), .window(3)])])),
    ])
    func dragSplitsOnClosestSide(_ point: Point, _ expected: LayoutDescription) async throws {
        let first = try await open(1)
        _ = try await open(2)
        first.markAsMostRecentChild()
        let third = try await open(3)
        assertEquals(layout, .h_tiles([.v_tiles([.window(1), .window(3)]), .window(2)]))
        try await workspace.layoutWorkspace()
        for _ in 1 ... 3 { // Further moves around the same point must not change anything
            try await drag(third, point.x, point.y)
            assertEquals(layout, expected)
        }
    }

    @Test func dragRearrangesLive_andSlotFollowsCursor() async throws {
        let first = try await open(1)
        _ = try await open(2)
        try await workspace.layoutWorkspace()
        try await drag(first, 100, 500) // Own slot
        assertEquals(layout, .h_tiles([.window(1), .window(2)]))
        try await drag(first, 1440, 1000)
        assertEquals(layout, .v_tiles([.window(2), .window(1)]))
        try await drag(first, 100, 700) // The new slot, though it's far from the previous point
        assertEquals(layout, .v_tiles([.window(2), .window(1)]))
        try await drag(first, 960, 50)
        assertEquals(layout, .v_tiles([.window(1), .window(2)]))
    }

    @Test func disabledByDefault() async throws {
        assertEquals(defaultConfig.dwindle, false)
        config.dwindle = false
        for id in 1 ... 3 { _ = try await open(OpaqueWindowId(UInt64(id))) }
        assertEquals(layout, .h_tiles([.window(1), .window(2), .window(3)]))
        let (parsed, errors) = { ($0.config, $0.errors) }(parseConfig("dwindle = true"))
        assertEquals(errors.count, 0)
        assertEquals(parsed.dwindle, true)
    }
}
