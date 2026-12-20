import CoreGraphics
import Foundation

// Private but long-stable SkyLight SPI (yabai, Amethyst). There is no public
// way to tell which Space a display is showing.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSGetActiveSpace")
private func CGSGetActiveSpace(_ cid: Int32) -> UInt64
@_silgen_name("CGSManagedDisplayGetCurrentSpace")
private func CGSManagedDisplayGetCurrentSpace(_ cid: Int32, _ display: CFString) -> UInt64

public enum Spaces {
    /// The id of the Space the display is showing. With "Displays have
    /// separate Spaces" off, every display reports the one active Space.
    public static func current(on display: Display) -> UInt64 {
        let cid = CGSMainConnectionID()
        if let uuid = display.uuid {
            let id = CGSManagedDisplayGetCurrentSpace(cid, uuid as CFString)
            if id != 0 { return id }
        }
        return CGSGetActiveSpace(cid)
    }
}
