import AppKit
import Common
import SwiftUI

/// i3-fork: the panel is visible while shortcut-help-key is held
final class ShortcutHelpPanel: NSPanelHud {
    @MainActor static let shared = ShortcutHelpPanel()

    override private init() {
        super.init()
        self.ignoresMouseEvents = true
    }

    @MainActor
    func show() {
        let hostingView = NSHostingView(rootView: ShortcutHelpView(sections: shortcutHelpSections(config.modes)))
        self.contentView = hostingView
        let size = hostingView.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let origin = NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2)
        self.setFrame(NSRect(origin: origin, size: size), display: true)
        self.orderFrontRegardless()
    }
}

struct ShortcutHelpSection: Equatable {
    let mode: String
    let rows: [ShortcutHelpRow]
}

struct ShortcutHelpRow: Hashable {
    let keys: String
    let action: String
}

func shortcutHelpSections(_ modes: [String: Mode]) -> [ShortcutHelpSection] {
    modes.filter { !$0.value.bindings.isEmpty }
        .sorted { ($0.key == mainModeId ? 0 : 1, $0.key) < ($1.key == mainModeId ? 0 : 1, $1.key) }
        .map { mode, value in
            var rows: [ShortcutHelpRow] = []
            var workspaceKeys: [ShortcutHelpRow: [String]] = [:] // Dozens of workspace bindings are collapsed into one row
            for binding in value.bindings.values {
                let notation = binding.descriptionWithKeyNotation.split(separator: "-").map(String.init)
                let modifiers = notation.dropLast().map { modifierSymbols[$0] ?? $0 }.sorted { modifierOrder($0) < modifierOrder($1) }.joined()
                let key = notation.last.map { keySymbols[$0] ?? ($0.count == 1 ? $0.uppercased() : $0) } ?? ""
                if let action = workspaceAction(binding.commands, key: key) {
                    workspaceKeys[ShortcutHelpRow(keys: modifiers, action: action), default: []].append(key)
                } else {
                    rows.append(ShortcutHelpRow(keys: modifiers + key, action: actionDescription(binding.commands)))
                }
            }
            rows.sort { ($0.action, $0.keys) < ($1.action, $1.keys) }
            let workspaceRows = workspaceKeys
                .map { ShortcutHelpRow(keys: $0.key.keys + " " + collapseRanges($0.value.sorted()), action: $0.key.action) }
                .sorted { $0.action < $1.action }
            return ShortcutHelpSection(mode: mode, rows: rows + workspaceRows)
        }
}

private func actionDescription(_ commands: Shell<any Command>) -> String {
    // Returning to the main mode is not interesting, unless it's the only thing that the binding does
    if case .seq(let seq) = commands, seq.count > 1,
       case .cmd(let last) = seq.last, (last as? ModeCommand)?.args.targetMode.val == mainModeId
    {
        return Shell.newCompound(seq.dropLast(), Shell.seq).shellOfCommandsDescription
    }
    return commands.shellOfCommandsDescription
}

/// ["1", "2", "3", "A", "C"] -> "1-3 A C"
private func collapseRanges(_ sortedKeys: [String]) -> String {
    var ranges: [(first: String, last: String)] = []
    for key in sortedKeys {
        if let last = ranges.last?.last.unicodeScalars.singleOrNil(), let cur = key.unicodeScalars.singleOrNil(), last.value + 1 == cur.value {
            ranges[ranges.count - 1].last = key
        } else {
            ranges.append((key, key))
        }
    }
    return ranges.lazy.map { $0.first == $0.last ? $0.first : "\($0.first)-\($0.last)" }.joined(separator: " ")
}

/// Not nil only if the key is the name of the workspace. Otherwise, the user needs to see the name
private func workspaceAction(_ commands: Shell<any Command>, key: String) -> String? {
    let commands = commands.flatten()
    let isWorkspace = { (command: (any Command)?) in
        (command as? WorkspaceCommand)?.args.target.val.workspaceNameOrNil()?.raw.uppercased() == key
    }
    if commands.count == 1 && isWorkspace(commands.first) { return "Go to workspace" }
    guard let move = commands.first as? MoveNodeToWorkspaceCommand,
          move.args.target.val.workspaceNameOrNil()?.raw.uppercased() == key else { return nil }
    return switch true {
        case commands.count == 1 && !move.args.focusFollowsWindow: "Send window to workspace"
        case commands.count == 1, commands.count == 2 && isWorkspace(commands.last): "Send window to workspace and follow"
        default: nil
    }
}

private let modifierSymbols = ["ctrl": "⌃", "alt": "⌥", "shift": "⇧", "cmd": "⌘"]
private func modifierOrder(_ symbol: String) -> Int { ["⌃", "⌥", "⇧", "⌘"].firstIndex(of: symbol) ?? 0 }
private let keySymbols = [
    "slash": "/", "comma": ",", "period": ".", "minus": "-", "equal": "=", "semicolon": ";", "quote": "'",
    "backslash": "\\", "backtick": "`", "leftSquareBracket": "[", "rightSquareBracket": "]",
    "tab": "⇥", "enter": "↩", "backspace": "⌫", "left": "←", "right": "→", "up": "↑", "down": "↓",
]

struct ShortcutHelpView: View {
    let sections: [ShortcutHelpSection]

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            ForEach(sections, id: \.mode) { section in
                VStack(alignment: .leading, spacing: 10) {
                    Text(section.mode == mainModeId ? "Shortcuts" : "Mode: \(section.mode)").font(.headline)
                    Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 5) {
                        ForEach(section.rows, id: \.self) { row in
                            GridRow {
                                Text(row.keys).font(.system(.body, design: .monospaced))
                                Text(row.action).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .fixedSize()
    }
}
