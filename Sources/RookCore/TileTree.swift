import CoreGraphics

public enum Direction: String, CaseIterable, Sendable {
    case left, right, up, down

    var isHorizontal: Bool { self == .left || self == .right }
    /// Right and down point towards larger coordinates.
    var isForward: Bool { self == .right || self == .down }
}

/// A binary split tree of windows filling one area, Pop!_OS style.
///
/// Each leaf is a tile holding a stack of one or more windows; only the
/// stack's active window is meant to be seen. Pure value type: the caller
/// owns window identity (`ID`) and the area. All rects are AX coordinates
/// (top-left origin).
public struct TileTree<ID: Hashable & Sendable>: Equatable, Sendable {
    public enum Axis: Equatable, Sendable {
        /// Children side by side (split with a vertical line).
        case horizontal
        /// Children stacked top and bottom.
        case vertical

        var flipped: Axis { self == .horizontal ? .vertical : .horizontal }
    }

    /// One tile: the windows stacked in it, in tab order, and the one on top.
    public struct Tile: Equatable, Sendable {
        public let ids: [ID]
        public let active: ID
        public let frame: CGRect

        public var isStack: Bool { ids.count > 1 }
    }

    indirect enum Node: Equatable, Sendable {
        /// Never empty; `active` indexes `ids`.
        case leaf([ID], active: Int)
        /// `ratio` is the first child's share of the space, after the gap.
        case split(Axis, ratio: CGFloat, Node, Node)
    }

    /// No tile gets thinner than this share of its split.
    static var ratioRange: ClosedRange<CGFloat> { 0.1...0.9 }

    private(set) var root: Node?

    public init() {}

    public var isEmpty: Bool { root == nil }

    /// Windows in tree order (left/top first), stacks in stack order.
    public var ids: [ID] {
        var out: [ID] = []
        walkLeaves { ids, _ in out += ids }
        return out
    }

    public func contains(_ id: ID) -> Bool { ids.contains(id) }

    // MARK: Editing

    /// Adds `id` as a new tile by splitting `target`'s tile along its longer
    /// side; the new window takes the right or bottom half. Without a target
    /// (or one that isn't in the tree) the last tile in tree order is split.
    /// `area` and `gap` are only used to measure the tile being split.
    public mutating func insert(_ id: ID, splitting target: ID?, in area: CGRect, gap: CGFloat = 0) {
        guard !contains(id) else { return }
        guard let root else {
            self.root = .leaf([id], active: 0)
            return
        }
        let victim = target.flatMap { contains($0) ? $0 : nil } ?? ids.last!
        let tile = tile(of: victim, in: area, gap: gap)?.frame ?? area
        let axis: Axis = tile.width >= tile.height ? .horizontal : .vertical
        self.root = Self.mapLeaf(containing: victim, in: root) { leaf in
            .split(axis, ratio: 0.5, leaf, .leaf([id], active: 0))
        }
    }

    /// Removes `id`. A tile left empty disappears and its sibling takes over
    /// the parent split's space; a stack just loses a member.
    public mutating func remove(_ id: ID) {
        guard let root else { return }
        self.root = Self.removing(id, from: root)
    }

    /// Exchanges two windows' places (tiles, or positions within stacks).
    public mutating func swap(_ a: ID, _ b: ID) {
        guard a != b, contains(a), contains(b), let root else { return }
        func walk(_ n: Node) -> Node {
            switch n {
            case .leaf(let ids, let active):
                return .leaf(ids.map { $0 == a ? b : $0 == b ? a : $0 }, active: active)
            case .split(let axis, let r, let x, let y):
                return .split(axis, ratio: r, walk(x), walk(y))
            }
        }
        self.root = walk(root)
    }

    /// Puts `new` where `old` is. For swapping windows between two trees.
    public mutating func replace(_ old: ID, with new: ID) {
        guard old != new, contains(old), !contains(new), let root else { return }
        func walk(_ n: Node) -> Node {
            switch n {
            case .leaf(let ids, let active): return .leaf(ids.map { $0 == old ? new : $0 }, active: active)
            case .split(let axis, let r, let x, let y): return .split(axis, ratio: r, walk(x), walk(y))
            }
        }
        self.root = walk(root)
    }

    /// Flips the axis of the split directly containing `id`'s tile. Returns
    /// false when the tile is alone (nothing to flip) or `id` is missing.
    @discardableResult
    public mutating func toggleOrientation(of id: ID) -> Bool {
        guard let root else { return false }
        var changed = false
        func holds(_ n: Node) -> Bool {
            if case .leaf(let ids, _) = n { return ids.contains(id) }
            return false
        }
        func walk(_ n: Node) -> Node {
            guard case .split(let axis, let r, let a, let b) = n else { return n }
            if holds(a) || holds(b) {
                changed = true
                return .split(axis.flipped, ratio: r, a, b)
            }
            return .split(axis, ratio: r, walk(a), walk(b))
        }
        self.root = walk(root)
        return changed
    }

    // MARK: Stacks

    /// Moves `id` into `target`'s tile, on top. Its old tile closes up if it
    /// was alone there.
    @discardableResult
    public mutating func stack(_ id: ID, onto target: ID) -> Bool {
        guard id != target, contains(id), contains(target), !tileIDs(of: target).contains(id) else { return false }
        remove(id)
        guard let root else { return false }
        self.root = Self.mapLeaf(containing: target, in: root) { leaf in
            guard case .leaf(var ids, _) = leaf else { return leaf }
            ids.append(id)
            return .leaf(ids, active: ids.count - 1)
        }
        return true
    }

    /// Takes `id` out of its stack into a new tile beside it, split along the
    /// tile's longer side. False if it isn't in a stack.
    @discardableResult
    public mutating func unstack(_ id: ID, in area: CGRect, gap: CGFloat = 0) -> Bool {
        guard let tile = tile(of: id, in: area, gap: gap), tile.isStack, let root else { return false }
        let axis: Axis = tile.frame.width >= tile.frame.height ? .horizontal : .vertical
        self.root = Self.mapLeaf(containing: id, in: root) { leaf in
            guard case .leaf(var ids, let active) = leaf, let index = ids.firstIndex(of: id) else { return leaf }
            let wasActive = ids[active]
            ids.remove(at: index)
            let rest = Node.leaf(ids, active: ids.firstIndex(of: wasActive) ?? max(0, min(active, ids.count - 1)))
            return .split(axis, ratio: 0.5, rest, .leaf([id], active: 0))
        }
        return true
    }

    /// Brings `id` to the top of its stack.
    public mutating func activate(_ id: ID) {
        guard let root else { return }
        self.root = Self.mapLeaf(containing: id, in: root) { leaf in
            guard case .leaf(let ids, _) = leaf, let index = ids.firstIndex(of: id) else { return leaf }
            return .leaf(ids, active: index)
        }
    }

    /// The window `offset` places from `id` in its stack, wrapping around;
    /// nil when `id` isn't stacked.
    public func stackNeighbor(of id: ID, offset: Int) -> ID? {
        let ids = tileIDs(of: id)
        guard ids.count > 1, let index = ids.firstIndex(of: id) else { return nil }
        return ids[((index + offset) % ids.count + ids.count) % ids.count]
    }

    // MARK: Layout

    /// Every tile with its frame. `area` should already exclude outer gaps;
    /// `gap` is the space between neighbouring tiles.
    public func tiles(in area: CGRect, gap: CGFloat = 0) -> [Tile] {
        var out: [Tile] = []
        walkLeaves(in: area, gap: gap) { ids, active, rect in
            out.append(Tile(ids: ids, active: ids[active], frame: rect.pixelAligned))
        }
        return out
    }

    public func tile(of id: ID, in area: CGRect, gap: CGFloat = 0) -> Tile? {
        tiles(in: area, gap: gap).first { $0.ids.contains(id) }
    }

    /// Frame for every window. Windows in a stack share their tile, below a
    /// strip `tabBar` points tall that's left for the stack's tabs.
    public func frames(in area: CGRect, gap: CGFloat = 0, tabBar: CGFloat = 0) -> [ID: CGRect] {
        var out: [ID: CGRect] = [:]
        for tile in tiles(in: area, gap: gap) {
            let frame = Self.windowFrame(tile, tabBar: tabBar)
            for id in tile.ids { out[id] = frame }
        }
        return out
    }

    /// Where a tile's windows go, below its tab strip if it's a stack.
    public static func windowFrame(_ tile: Tile, tabBar: CGFloat) -> CGRect {
        guard tile.isStack, tabBar > 0 else { return tile.frame }
        var frame = tile.frame
        frame.origin.y += tabBar
        frame.size.height = max(frame.height - tabBar, 0)
        return frame
    }

    /// The active window of the tile next to `id`'s in `direction`.
    public func neighbor(of id: ID, _ direction: Direction, in area: CGRect, gap: CGFloat = 0) -> ID? {
        let all = tiles(in: area, gap: gap)
        guard let from = all.first(where: { $0.ids.contains(id) }) else { return nil }
        let others = all.filter { $0 != from }.map { ($0.active, $0.frame) }
        return Self.nearest(from: from.frame, direction, among: others)
    }

    /// Of the `candidates` beyond `from`'s edge in `direction` that overlap
    /// it on the other axis, the closest; ties go to the one overlapping
    /// most, then to the one nearest `from`'s top/left. Works across
    /// displays too, since it only looks at rects.
    public static func nearest<T>(from: CGRect, _ direction: Direction, among candidates: [(T, CGRect)]) -> T? {
        let tol: CGFloat = 1
        var best: (item: T, distance: CGFloat, overlap: CGFloat, offset: CGFloat)?
        for (item, r) in candidates {
            let distance: CGFloat
            let overlap: CGFloat
            let offset: CGFloat
            switch direction {
            case .left, .right:
                distance = direction == .left ? from.minX - r.maxX : r.minX - from.maxX
                overlap = min(from.maxY, r.maxY) - max(from.minY, r.minY)
                offset = abs(r.minY - from.minY)
            case .up, .down:
                distance = direction == .up ? from.minY - r.maxY : r.minY - from.maxY
                overlap = min(from.maxX, r.maxX) - max(from.minX, r.minX)
                offset = abs(r.minX - from.minX)
            }
            guard distance >= -tol, overlap > tol else { continue }
            if let b = best {
                let closer = distance < b.distance - tol
                let tie = abs(distance - b.distance) <= tol
                let better = closer || (tie && (overlap > b.overlap + tol || (abs(overlap - b.overlap) <= tol && offset < b.offset)))
                if !better { continue }
            }
            best = (item, distance, overlap, offset)
        }
        return best?.item
    }

    // MARK: Resizing

    /// Moves the edge of `id`'s tile on the `direction` side by `points`
    /// in that direction (growing the tile). If that side touches the area's
    /// edge, the opposite edge moves instead (shrinking it). False if there
    /// is no edge to move along that axis, or it's already at its limit.
    @discardableResult
    public mutating func moveEdge(of id: ID, _ direction: Direction, by points: CGFloat, in area: CGRect, gap: CGFloat = 0) -> Bool {
        guard let path = path(to: id, in: area, gap: gap) else { return false }
        let axis: Axis = direction.isHorizontal ? .horizontal : .vertical
        // The near side is the boundary where the tile is the first child for
        // right/down, the second child for left/up.
        let wantFirst = direction.isForward
        let pick = path.indices.reversed().first { path[$0].axis == axis && path[$0].inFirst == wantFirst }
            ?? path.indices.reversed().first { path[$0].axis == axis }
        guard let depth = pick else { return false }
        let step = path[depth]
        let length = (axis == .horizontal ? step.rect.width : step.rect.height) - gap
        guard length > 0 else { return false }
        let delta = (direction.isForward ? points : -points) / length
        return setRatio(step.ratio + delta, atDepth: depth, along: path)
    }

    /// After the user resized `id`'s window by hand from `old` to `new`, moves
    /// the split boundaries under each edge that changed so the tile matches.
    /// Edges on the area's border can't move. `tabBar` as for `frames`.
    @discardableResult
    public mutating func fit(_ id: ID, from old: CGRect, to new: CGRect, in area: CGRect, gap: CGFloat = 0, tabBar: CGFloat = 0) -> Bool {
        let tol: CGFloat = 2
        var changed = false
        let stacked = (tile(of: id, in: area, gap: gap)?.isStack ?? false) && tabBar > 0
        // (axis, tile is the first child, new boundary position)
        var edges: [(Axis, Bool, CGFloat)] = []
        if abs(new.minX - old.minX) > tol { edges.append((.horizontal, false, new.minX - gap)) }
        if abs(new.maxX - old.maxX) > tol { edges.append((.horizontal, true, new.maxX)) }
        if abs(new.minY - old.minY) > tol { edges.append((.vertical, false, new.minY - gap - (stacked ? tabBar : 0))) }
        if abs(new.maxY - old.maxY) > tol { edges.append((.vertical, true, new.maxY)) }
        for (axis, inFirst, boundary) in edges {
            guard let path = path(to: id, in: area, gap: gap),
                  let depth = path.indices.reversed().first(where: { path[$0].axis == axis && path[$0].inFirst == inFirst })
            else { continue }
            let r = path[depth].rect
            let ratio = axis == .horizontal
                ? (boundary - r.minX) / (r.width - gap)
                : (boundary - r.minY) / (r.height - gap)
            if setRatio(ratio, atDepth: depth, along: path) { changed = true }
        }
        return changed
    }

    // MARK: Helpers

    /// One split on the way from the root to a tile.
    struct PathStep {
        let axis: Axis
        let ratio: CGFloat
        /// The split's whole area.
        let rect: CGRect
        /// Whether the tile is under the first (left/top) child.
        let inFirst: Bool
    }

    func path(to id: ID, in area: CGRect, gap: CGFloat) -> [PathStep]? {
        var steps: [PathStep] = []
        func walk(_ n: Node, _ r: CGRect) -> Bool {
            switch n {
            case .leaf(let ids, _):
                return ids.contains(id)
            case .split(let axis, let ratio, let a, let b):
                let (ra, rb) = Self.divide(r, axis, ratio, gap)
                steps.append(PathStep(axis: axis, ratio: ratio, rect: r, inFirst: true))
                if walk(a, ra) { return true }
                steps.removeLast()
                steps.append(PathStep(axis: axis, ratio: ratio, rect: r, inFirst: false))
                if walk(b, rb) { return true }
                steps.removeLast()
                return false
            }
        }
        guard let root, walk(root, area) else { return nil }
        return steps
    }

    /// Sets the ratio of the split at `depth` along `path`, clamped. False if
    /// nothing changed.
    private mutating func setRatio(_ ratio: CGFloat, atDepth depth: Int, along path: [PathStep]) -> Bool {
        let clamped = min(max(ratio, Self.ratioRange.lowerBound), Self.ratioRange.upperBound)
        guard abs(clamped - path[depth].ratio) > 0.0001, let root else { return false }
        func walk(_ n: Node, _ level: Int) -> Node {
            guard case .split(let axis, let r, let a, let b) = n else { return n }
            if level == depth { return .split(axis, ratio: clamped, a, b) }
            return path[level].inFirst
                ? .split(axis, ratio: r, walk(a, level + 1), b)
                : .split(axis, ratio: r, a, walk(b, level + 1))
        }
        self.root = walk(root, 0)
        return true
    }

    private static func divide(_ r: CGRect, _ axis: Axis, _ ratio: CGFloat, _ gap: CGFloat) -> (CGRect, CGRect) {
        switch axis {
        case .horizontal:
            let w = max(r.width - gap, 0)
            let first = (w * ratio).rounded()
            return (CGRect(x: r.minX, y: r.minY, width: first, height: r.height),
                    CGRect(x: r.minX + first + gap, y: r.minY, width: w - first, height: r.height))
        case .vertical:
            let h = max(r.height - gap, 0)
            let first = (h * ratio).rounded()
            return (CGRect(x: r.minX, y: r.minY, width: r.width, height: first),
                    CGRect(x: r.minX, y: r.minY + first + gap, width: r.width, height: h - first))
        }
    }

    private func walkLeaves(_ body: ([ID], Int) -> Void) {
        func walk(_ n: Node) {
            switch n {
            case .leaf(let ids, let active): body(ids, active)
            case .split(_, _, let a, let b): walk(a); walk(b)
            }
        }
        if let root { walk(root) }
    }

    private func walkLeaves(in area: CGRect, gap: CGFloat, _ body: ([ID], Int, CGRect) -> Void) {
        func walk(_ n: Node, _ r: CGRect) {
            switch n {
            case .leaf(let ids, let active): body(ids, active, r)
            case .split(let axis, let ratio, let a, let b):
                let (ra, rb) = Self.divide(r, axis, ratio, gap)
                walk(a, ra)
                walk(b, rb)
            }
        }
        if let root { walk(root, area) }
    }

    private func tileIDs(of id: ID) -> [ID] {
        var out: [ID] = []
        walkLeaves { ids, _ in if ids.contains(id) { out = ids } }
        return out
    }

    private static func mapLeaf(containing id: ID, in n: Node, _ make: (Node) -> Node) -> Node {
        switch n {
        case .leaf(let ids, _): return ids.contains(id) ? make(n) : n
        case .split(let axis, let r, let a, let b):
            return .split(axis, ratio: r, mapLeaf(containing: id, in: a, make), mapLeaf(containing: id, in: b, make))
        }
    }

    private static func removing(_ id: ID, from n: Node) -> Node? {
        switch n {
        case .leaf(var ids, let active):
            guard let index = ids.firstIndex(of: id) else { return n }
            let wasActive = ids[active]
            ids.remove(at: index)
            guard !ids.isEmpty else { return nil }
            // The window under the removed one comes to the top.
            let next = wasActive == id ? max(0, min(index, ids.count) - 1) : ids.firstIndex(of: wasActive)!
            return .leaf(ids, active: next)
        case .split(let axis, let r, let a, let b):
            let na = removing(id, from: a)
            let nb = removing(id, from: b)
            switch (na, nb) {
            case (nil, nil): return nil
            case (let only?, nil), (nil, let only?): return only
            case (let x?, let y?): return .split(axis, ratio: r, x, y)
            }
        }
    }
}
