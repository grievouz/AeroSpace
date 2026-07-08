import AppKit

/// Stable identity of a physical display.
///
/// Upstream AeroSpace identifies monitors positionally (rect.topLeftCorner CGPoint or NSScreen.screens index),
/// which changes on rearrangement and unplug/replug. The display UUID (derived from EDID vendor/model/serial)
/// survives both, which is what the per-monitor workspace stacks need to park and restore workspaces
/// when a display is disconnected and later reattached.
struct MonitorStableId: Hashable, Sendable, CustomStringConvertible {
    let raw: String
    var description: String { raw }
}

extension NSScreen {
    /// CGDisplayCreateUUIDFromDisplayID-based identity. nil if the screen has no display ID
    /// (should not happen in practice) or the UUID can't be created.
    var displayUuidString: String? {
        guard let num = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(num.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// Fallback chain: display UUID, else name+index (degrades to today's positional behavior, never corrupts)
    func stableId(monitorAppKitNsScreenScreensId: Int) -> MonitorStableId {
        MonitorStableId(raw: displayUuidString ?? "fallback:\(monitorAppKitNsScreenScreensId):\(localizedName)")
    }
}
