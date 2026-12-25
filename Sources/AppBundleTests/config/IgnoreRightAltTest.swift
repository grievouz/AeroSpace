@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct IgnoreRightAltTest {
    @Test func parse() {
        assertEquals(parseConfig("").config.ignoreRightAlt, false)
        let result = parseConfig("ignore-right-alt = true")
        assertEquals(result.errors.count, 0)
        assertEquals(result.config.ignoreRightAlt, true)
    }

    @Test func containsRightAlt() {
        let option = NSEvent.ModifierFlags.option.rawValue
        let left = UInt(NX_DEVICELALTKEYMASK)
        let right = UInt(NX_DEVICERALTKEYMASK)
        assertEquals(NSEvent.ModifierFlags(rawValue: option | left).containsRightAlt, false)
        assertEquals(NSEvent.ModifierFlags(rawValue: option | right).containsRightAlt, true)
        assertEquals(NSEvent.ModifierFlags(rawValue: option | left | right).containsRightAlt, true)
        assertEquals(NSEvent.ModifierFlags(rawValue: 0).containsRightAlt, false)
    }
}
