import AppKit

@MainActor private var focusFollowsMouseMonitor: Any? = nil
@MainActor private var focusFollowsTask: Task<(), any Error>? = nil

@MainActor func syncFocusFollowsMouse(_ config: Config) {
    if config.focusFollowsMouse.enabled == (focusFollowsMouseMonitor != nil) {
        return
    }

    if !config.focusFollowsMouse.enabled {
        NSEvent.removeMonitor(focusFollowsMouseMonitor.orDie())
        focusFollowsMouseMonitor = nil
        focusFollowsTask?.cancel()
        focusFollowsTask = nil
        return
    }

    // Interestingly, this callback seems to not fire when the mouse is down which is good,
    // because this is how I want it to work for windows/tabs/files dragging
    focusFollowsMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { @MainActor event in
        let location = event.locationInWindow.withYAxisFlipped
        focusFollowsTask?.cancel()
        focusFollowsTask = Task.startUnstructured { @MainActor in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            try checkCancellation()
            if config.focusFollowsMouse.mode == .monitor {
                // i3-fork monitor-level mode: only follow the cursor across monitors.
                // Never touches window focus within a monitor (no hover-raising -
                // macOS lacks an always-on-top layer, hover-raise buries floating windows)
                try await focusMonitorUnderMouse(location, token)
                return
            }
            // Ignores macOS menubar dropdown, but, unfortunately, it doesn't ignore non-native menu-like fake windows.
            // todo: It would be cool to somehow reuse isWindowHeuristic logic here
            if await isAxWindowUnderMouse(location) == false {
                // i3-fork: i3/sway move focus between outputs even over an empty desktop.
                // Without this, hotkeys keep acting on the previously focused monitor
                try await focusMonitorUnderMouse(location, token)
                return
            }
            try checkCancellation()
            let workspace = location.monitorApproximation.activeWorkspace
            var window: Window? = nil
            for child in workspace.floatingWindowsContainer.mruChildren {
                try checkCancellation()
                guard let child = child as? Window else { continue }
                guard let rect = try await child.getAxRect(.cancellable) else { continue }
                if rect.contains(location) {
                    window = child
                    break
                }
            }
            if window == nil {
                window = location.findWindowRecursively(in: workspace.rootTilingContainer, virtual: false, fullscreenCoversAll: true)
            }
            if let window {
                try await runLightSession(.focusFollowsMouse, token) {
                    _ = window.focusWindow()
                    window.nativeFocus()
                }
            } else {
                // i3-fork: cursor is over this monitor but not over any managed window
                // (desktop icons view, gaps of an empty workspace, ...) - still focus the monitor
                try await focusMonitorUnderMouse(location, token)
            }
        }
    }
}

/// i3-fork: monitor-level focus-follows-mouse. When the cursor sits on a monitor that isn't
/// the focused one (over an empty desktop or between windows), focus that monitor's active
/// workspace so hotkeys act where the cursor is - like crossing outputs does in i3/sway
@MainActor
private func focusMonitorUnderMouse(_ location: CGPoint, _ token: RunSessionGuard) async throws {
    try checkCancellation()
    let workspace = location.monitorApproximation.activeWorkspace
    if workspace != focus.workspace {
        try await runLightSession(.focusFollowsMouse, token) {
            _ = workspace.focusWorkspace()
        }
    }
}

@concurrent
private nonisolated func isAxWindowUnderMouse(_ location: CGPoint) async -> Bool? {
    let systemwide = AXUIElementCreateSystemWide()
    var element: AXUIElement?
    if unsafe AXUIElementCopyElementAtPosition(systemwide, Float(location.x), Float(location.y), &element) != .success {
        return nil
    }
    guard let element else { return nil }
    return element.get(Ax.parentWindowRecursive) != nil || element.get(Ax.roleAttr) == kAXWindowRole
}
