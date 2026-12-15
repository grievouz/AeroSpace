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
    /// The CGDirectDisplayID (NSScreenNumber). Stable for a given physical connection within a
    /// boot session, and crucially does NOT shift when another display is unplugged (unlike the
    /// NSScreen.screens index)
    var directDisplayId: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// CGDisplayCreateUUIDFromDisplayID-based identity. nil if the screen has no display ID
    /// (should not happen in practice) or the UUID can't be created.
    var displayUuidString: String? {
        guard let id = directDisplayId else { return nil }
        guard let uuid = unsafe CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// Preferred: display UUID (survives unplug/replug -> enables parking). Fallback keys off the
    /// CGDirectDisplayID, NOT the NSScreen.screens index: with two identically-named panels the
    /// old "fallback:<index>:<name>" scheme collided after an unplug shifted the index, letting a
    /// surviving monitor adopt the unplugged one's stack. The display id doesn't shift on unplug
    func stableId(monitorAppKitNsScreenScreensId: Int) -> MonitorStableId {
        if let uuid = displayUuidString {
            return MonitorStableId(raw: uuid)
        }
        if let id = directDisplayId {
            return MonitorStableId(raw: "displayId:\(id)")
        }
        return MonitorStableId(raw: "fallback:\(monitorAppKitNsScreenScreensId):\(localizedName)")
    }
}
