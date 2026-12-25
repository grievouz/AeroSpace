import AppKit
import Common
import Foundation
import HotKey

@MainActor private var hotkeys: [String: HotKey] = [:]
@MainActor private var shortcutHelpHotkey: HotKey? = nil

@MainActor func resetHotKeys() {
    // Explicitly unregister all hotkeys. We cannot always rely on destruction of the HotKey object to trigger
    // unregistration because we might be running inside a hotkey handler that is keeping its HotKey object alive.
    for (_, key) in hotkeys {
        key.isEnabled = false
    }
    hotkeys = [:]
    shortcutHelpHotkey?.isEnabled = false
    shortcutHelpHotkey = nil
    ShortcutHelpPanel.shared.close() // The key up event won't come
}

extension HotKey {
    var isEnabled: Bool {
        get { !isPaused }
        set {
            if isEnabled != newValue {
                isPaused = !newValue
            }
        }
    }
}

@MainActor private func enableHotkeysOfActiveMode() {
    let bindings = activeMode.flatMap { config.modes[$0] }?.bindings ?? [:]
    let isAllowed = { (key: HotKey) in !isRightAltHeld || !key.keyCombo.modifiers.contains(.option) }
    for (binding, key) in hotkeys {
        key.isEnabled = bindings.keys.contains(binding) && isAllowed(key)
    }
    if let shortcutHelpHotkey {
        shortcutHelpHotkey.isEnabled = activeMode != nil && isAllowed(shortcutHelpHotkey)
        if !shortcutHelpHotkey.isEnabled { ShortcutHelpPanel.shared.close() } // The key up event won't come
    }
}

@MainActor private var isRightAltHeld = false
@MainActor private var rightAltMonitors: [Any] = []

/// Global hotkeys can't tell left alt from right alt. That's why alt hotkeys are unregistered while right alt is held.
/// shortcut: the hotkey still triggers if the key is pressed within few milliseconds after right alt.
/// Migrate to CGEvent.tapCreate if it becomes a problem
@MainActor func syncIgnoreRightAlt(_ config: Config) {
    if config.ignoreRightAlt == !rightAltMonitors.isEmpty { return }
    if !config.ignoreRightAlt {
        rightAltMonitors.forEach(NSEvent.removeMonitor)
        rightAltMonitors = []
        isRightAltHeld = false // The caller re-enables hotkeys
        return
    }
    let onFlagsChanged = { @MainActor (event: NSEvent) in
        let isHeld = event.modifierFlags.containsRightAlt
        if isHeld == isRightAltHeld { return }
        isRightAltHeld = isHeld
        enableHotkeysOfActiveMode()
    }
    // The global monitor doesn't receive events that are sent to AeroSpace itself
    rightAltMonitors = [
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { onFlagsChanged($0) },
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { onFlagsChanged($0); return $0 },
    ].filterNotNil()
}

extension NSEvent.ModifierFlags {
    /// AppKit doesn't have API for it, but passes the device-dependent bits from IOLLEvent.h through
    var containsRightAlt: Bool { rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 }
}

@MainActor var activeMode: String? = mainModeId
@MainActor func activateMode_nonCancellable(_ targetMode: String?) async {
    let targetBindings = targetMode.flatMap { config.modes[$0] }?.bindings ?? [:]
    for binding in targetBindings.values where !hotkeys.keys.contains(binding.descriptionWithKeyCode) {
        hotkeys[binding.descriptionWithKeyCode] = HotKey(key: binding.keyCode, modifiers: binding.modifiers, keyDownHandler: {
            Task.startUnstructured {
                if let activeMode {
                    broadcastEvent(.bindingTriggered(
                        mode: activeMode,
                        binding: binding.descriptionWithKeyNotation,
                    ))
                    try await runLightSession(.hotkeyBinding, .checkServerIsEnabledOrDie()) { () throws in
                        _ = await config.modes[activeMode]?.bindings[binding.descriptionWithKeyCode]?.commands
                            .run(.defaultEnv, .emptyStdin)
                    }
                }
            }
        })
    }
    if targetMode != nil, shortcutHelpHotkey == nil, let key = config.shortcutHelpKey {
        shortcutHelpHotkey = HotKey(
            key: key.keyCode,
            modifiers: key.modifiers,
            keyDownHandler: { ShortcutHelpPanel.shared.show() },
            keyUpHandler: { ShortcutHelpPanel.shared.close() },
        )
    }
    let oldMode = activeMode
    activeMode = targetMode
    enableHotkeysOfActiveMode()
    if oldMode != targetMode {
        broadcastEvent(.modeChanged(mode: targetMode))
        _ = await config.onModeChanged.run(.defaultEnv, .emptyStdin)
    }
}

struct HotkeyBinding: Equatable, Sendable {
    let modifiers: NSEvent.ModifierFlags
    let keyCode: Key
    let commands: Shell<any Command>
    let descriptionWithKeyCode: String
    let descriptionWithKeyNotation: String

    init(_ modifiers: NSEvent.ModifierFlags, _ keyCode: Key, _ commands: Shell<any Command>, descriptionWithKeyNotation: String) {
        self.modifiers = modifiers
        self.keyCode = keyCode
        self.commands = commands
        self.descriptionWithKeyCode = modifiers.isEmpty
            ? keyCode.toString()
            : modifiers.toString() + "-" + keyCode.toString()
        self.descriptionWithKeyNotation = descriptionWithKeyNotation
    }

    static func == (lhs: HotkeyBinding, rhs: HotkeyBinding) -> Bool {
        lhs.modifiers == rhs.modifiers &&
            lhs.keyCode == rhs.keyCode &&
            lhs.descriptionWithKeyCode == rhs.descriptionWithKeyCode &&
            lhs.commands.strictEquals(rhs.commands)
    }
}

func parseBindings(_ raw: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext, _ mapping: [String: Key]) -> [String: HotkeyBinding] {
    guard let rawTable = raw.asDictOrNil else {
        c.errors += [expectedActualTypeDiagnostic(expected: .table, actual: raw.tomlType, backtrace)]
        return [:]
    }
    var result: [String: HotkeyBinding] = [:]
    for (binding, rawCommand): (String, OrderedJson) in rawTable {
        let backtrace = backtrace + .key(binding)
        let binding = parseBinding(binding, backtrace, mapping)
            .map { modifiers, key -> HotkeyBinding in
                let commands = parseShellOfCommandsForConfig(rawCommand, backtrace, &c)
                return HotkeyBinding(modifiers, key, commands, descriptionWithKeyNotation: binding)
            }
            .getOrNil(appendErrorTo: &c.errors)
        if let binding {
            if result.keys.contains(binding.descriptionWithKeyCode) {
                c.errors.append(.init(backtrace, "'\(binding.descriptionWithKeyCode)' Binding redeclaration"))
            }
            result[binding.descriptionWithKeyCode] = binding
        }
    }
    return result
}

func parseBinding(_ raw: String, _ backtrace: ConfigBacktrace, _ mapping: [String: Key]) -> ResOrConfigParseDiagnostic<(NSEvent.ModifierFlags, Key)> {
    let rawKeys = raw.split(separator: "-")
    let modifiers: ResOrConfigParseDiagnostic<NSEvent.ModifierFlags> = rawKeys.dropLast()
        .mapAllOrFailure {
            modifiersMap[String($0)].toResult(.init(backtrace, "Can't parse modifiers in '\(raw)' binding"))
        }
        .map { NSEvent.ModifierFlags($0) }
    let key: ResOrConfigParseDiagnostic<Key> = rawKeys.last.flatMap { mapping[String($0)] }
        .toResult(.init(backtrace, "Can't parse the key in '\(raw)' binding"))
    return modifiers.flatMap { modifiers -> ResOrConfigParseDiagnostic<(NSEvent.ModifierFlags, Key)> in
        key.flatMap { key -> ResOrConfigParseDiagnostic<(NSEvent.ModifierFlags, Key)> in
            .success((modifiers, key))
        }
    }
}
