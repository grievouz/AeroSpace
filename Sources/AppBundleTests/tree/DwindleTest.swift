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

    /// TestWindow can't be laid out for real, so assign the rects that the drop looks at
    private func setRects(_ rects: [(TreeNode, Rect)]) {
        for (node, rect) in rects { node.lastAppliedLayoutVirtualRect = rect }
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
    func dropSplitsOnClosestSide(_ point: Point, _ expected: LayoutDescription) async throws {
        let first = try await open(1)
        let second = try await open(2)
        first.markAsMostRecentChild()
        let third = try await open(3) // h[v[1, 3], 2]
        setRects([
            (first.parent as! TilingContainer, Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 1080)),
            (first, Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 540)),
            (third, Rect(topLeftX: 0, topLeftY: 540, width: 960, height: 540)),
            (second, Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 1080)),
        ])
        dropTilingWindowForDwindle(third, at: point)
        workspace.normalizeContainers()
        assertEquals(layout, expected)
    }

    @Test func dropOnSibling_changesOrientation_dropOnItself_doesNothing() async throws {
        let first = try await open(1)
        let second = try await open(2)
        setRects([
            (first, Rect(topLeftX: 0, topLeftY: 0, width: 960, height: 1080)),
            (second, Rect(topLeftX: 960, topLeftY: 0, width: 960, height: 1080)),
        ])
        dropTilingWindowForDwindle(first, at: Point(x: 100, y: 540))
        assertEquals(layout, .h_tiles([.window(1), .window(2)]))
        dropTilingWindowForDwindle(first, at: Point(x: 1440, y: 1000))
        assertEquals(layout, .v_tiles([.window(2), .window(1)]))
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
