/// Tiling commands. Raw values are the names used in the config file
/// (`"globe+left" = "focus-left"`).
public enum TileAction: String, CaseIterable, Sendable {
    case focusLeft = "focus-left"
    case focusRight = "focus-right"
    case focusUp = "focus-up"
    case focusDown = "focus-down"

    /// Past the display's edge, the window moves to the next display.
    case swapLeft = "swap-left"
    case swapRight = "swap-right"
    case swapUp = "swap-up"
    case swapDown = "swap-down"

    /// Moves the edge of the focused tile on that side.
    case resizeLeft = "resize-left"
    case resizeRight = "resize-right"
    case resizeUp = "resize-up"
    case resizeDown = "resize-down"

    /// Puts the focused window into the neighbouring tile's stack.
    case stackLeft = "stack-left"
    case stackRight = "stack-right"
    case stackUp = "stack-up"
    case stackDown = "stack-down"
    case unstack
    case nextTab = "next-tab"
    case previousTab = "previous-tab"

    case toggleOrientation = "toggle-orientation"
    case toggleFloat = "toggle-float"
    case toggleTiling = "toggle-tiling"

    public enum Kind: Sendable { case focus, swap, resize, stack }

    /// The directional commands, by kind and direction.
    public var directional: (kind: Kind, direction: Direction)? {
        switch self {
        case .focusLeft: return (.focus, .left)
        case .focusRight: return (.focus, .right)
        case .focusUp: return (.focus, .up)
        case .focusDown: return (.focus, .down)
        case .swapLeft: return (.swap, .left)
        case .swapRight: return (.swap, .right)
        case .swapUp: return (.swap, .up)
        case .swapDown: return (.swap, .down)
        case .resizeLeft: return (.resize, .left)
        case .resizeRight: return (.resize, .right)
        case .resizeUp: return (.resize, .up)
        case .resizeDown: return (.resize, .down)
        case .stackLeft: return (.stack, .left)
        case .stackRight: return (.stack, .right)
        case .stackUp: return (.stack, .up)
        case .stackDown: return (.stack, .down)
        default: return nil
        }
    }
}
