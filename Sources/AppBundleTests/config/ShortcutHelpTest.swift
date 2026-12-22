@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct ShortcutHelpTest {
    init() { setUpWorkspacesForTests() }

    @Test func sections_collapseWorkspaces() {
        let result = parseConfig(
            """
            [mode.service.binding]
            esc = 'mode main'
            r = ['flatten-workspace-tree', 'mode main']
            [mode.main.binding]
            shift-alt-slash = 'layout tiles'
            alt-2 = 'workspace 2'
            alt-1 = 'workspace 1'
            alt-w = 'workspace web'
            alt-b = 'workspace B'
            alt-shift-1 = ['move-node-to-workspace 1', 'workspace 1']
            alt-shift-2 = 'move-node-to-workspace --focus-follows-window 2'
            ctrl-1 = 'move-node-to-workspace 1'
            """,
        )
        assertEquals(result.errors.count, 0)
        assertEquals(shortcutHelpSections(result.config.modes), [
            ShortcutHelpSection(mode: "main", rows: [
                ShortcutHelpRow(keys: "⌥⇧/", action: "layout tiles"),
                ShortcutHelpRow(keys: "⌥W", action: "workspace web"),
                ShortcutHelpRow(keys: "⌥ 1-2 B", action: "Go to workspace"),
                ShortcutHelpRow(keys: "⌃ 1", action: "Send window to workspace"),
                ShortcutHelpRow(keys: "⌥⇧ 1-2", action: "Send window to workspace and follow"),
            ]),
            ShortcutHelpSection(mode: "service", rows: [
                ShortcutHelpRow(keys: "R", action: "flatten-workspace-tree"),
                ShortcutHelpRow(keys: "esc", action: "mode main"),
            ]),
        ])
    }

    @Test func parseKey() {
        assertEquals(parseConfig("shortcut-help-key = 'alt-shift-slash'").config.shortcutHelpKey?.descriptionWithKeyNotation, "alt-shift-slash")
        assertEquals(parseConfig("shortcut-help-key = 'alt-foo'").errors.count, 1)
        let conflict = parseConfig(
            """
            shortcut-help-key = 'alt-h'
            mode.main.binding.alt-h = 'focus left'
            """,
        )
        assertEquals(conflict.errors.count, 1)
        assertEquals(conflict.config.shortcutHelpKey, nil)
    }

    @Test func defaultConfigHasForkDefaults() {
        assertEquals(defaultConfig.dwindle, true)
        assertEquals(defaultConfig.shortcutHelpKey?.descriptionWithKeyNotation, "alt-shift-slash")
        assertEquals(defaultConfig.persistentWorkspaces.contains("V"), false)
    }
}
