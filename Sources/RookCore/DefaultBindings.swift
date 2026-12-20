/// Built-in shortcuts. Tiling uses the Globe key, the way Pop!_OS uses Super;
/// snapping (for floating windows) follows Rectangle's bindings so muscle
/// memory carries over. `Config.template` writes the same lists, tiling first.
public enum DefaultBindings {
    public static let all: [(shortcut: String, action: SnapAction)] = [
        ("ctrl+alt+left", .leftHalf),
        ("ctrl+alt+right", .rightHalf),
        ("ctrl+alt+up", .topHalf),
        ("ctrl+alt+down", .bottomHalf),

        ("ctrl+alt+u", .topLeft),
        ("ctrl+alt+i", .topRight),
        ("ctrl+alt+j", .bottomLeft),
        ("ctrl+alt+k", .bottomRight),

        ("ctrl+alt+d", .leftThird),
        ("ctrl+alt+f", .centerThird),
        ("ctrl+alt+g", .rightThird),
        ("ctrl+alt+e", .leftTwoThirds),
        ("ctrl+alt+t", .rightTwoThirds),

        ("ctrl+alt+return", .maximize),
        ("ctrl+alt+shift+return", .almostMaximize),
        ("ctrl+alt+c", .center),
        ("ctrl+alt+equal", .larger),
        ("ctrl+alt+minus", .smaller),
        ("ctrl+alt+delete", .restore),

        ("ctrl+alt+cmd+right", .nextDisplay),
        ("ctrl+alt+cmd+left", .previousDisplay),
    ]

    /// Avoids letters macOS already uses with 🌐 (A C D E F H M N Q).
    public static let tiling: [(shortcut: String, action: TileAction)] = [
        ("globe+left", .focusLeft),
        ("globe+right", .focusRight),
        ("globe+up", .focusUp),
        ("globe+down", .focusDown),

        ("globe+shift+left", .swapLeft),
        ("globe+shift+right", .swapRight),
        ("globe+shift+up", .swapUp),
        ("globe+shift+down", .swapDown),

        ("globe+alt+left", .resizeLeft),
        ("globe+alt+right", .resizeRight),
        ("globe+alt+up", .resizeUp),
        ("globe+alt+down", .resizeDown),

        ("globe+cmd+left", .stackLeft),
        ("globe+cmd+right", .stackRight),
        ("globe+cmd+up", .stackUp),
        ("globe+cmd+down", .stackDown),
        ("globe+u", .unstack),
        ("globe+]", .nextTab),
        ("globe+[", .previousTab),

        ("globe+o", .toggleOrientation),
        ("globe+g", .toggleFloat),
        ("globe+y", .toggleTiling),
    ]
}
