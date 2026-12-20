/// Tiling commands. Raw values are the names used in the config file
/// (`"globe+left" = "focus-left"`).
public enum TileAction: String, CaseIterable, Sendable {
    case focusLeft = "focus-left"
    case focusRight = "focus-right"
    case focusUp = "focus-up"
    case focusDown = "focus-down"

    case swapLeft = "swap-left"
    case swapRight = "swap-right"
    case swapUp = "swap-up"
    case swapDown = "swap-down"

    case toggleOrientation = "toggle-orientation"
    case toggleFloat = "toggle-float"
    case toggleTiling = "toggle-tiling"

    public var direction: Direction? {
        switch self {
        case .focusLeft, .swapLeft: return .left
        case .focusRight, .swapRight: return .right
        case .focusUp, .swapUp: return .up
        case .focusDown, .swapDown: return .down
        default: return nil
        }
    }

    public var isSwap: Bool {
        switch self {
        case .swapLeft, .swapRight, .swapUp, .swapDown: return true
        default: return false
        }
    }
}
