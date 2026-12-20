import CoreGraphics

public enum Direction: String, CaseIterable, Sendable {
    case left, right, up, down
}

/// A binary split tree of windows filling one area, Pop!_OS style.
///
/// Pure value type: the caller owns window identity (`ID`) and the area. All
/// rects are AX coordinates (top-left origin).
public struct TileTree<ID: Hashable & Sendable>: Equatable, Sendable {
    public enum Axis: Equatable, Sendable {
        /// Children side by side (split with a vertical line).
        case horizontal
        /// Children stacked top and bottom.
        case vertical

        var flipped: Axis { self == .horizontal ? .vertical : .horizontal }
    }

    indirect enum Node: Equatable, Sendable {
        case leaf(ID)
        /// `ratio` is the first child's share of the space, after the gap.
        case split(Axis, ratio: CGFloat, Node, Node)
    }

    private(set) var root: Node?

    public init() {}

    public var isEmpty: Bool { root == nil }

    /// Windows in tree order (left/top first).
    public var ids: [ID] {
        var out: [ID] = []
        func walk(_ n: Node) {
            switch n {
            case .leaf(let id): out.append(id)
            case .split(_, _, let a, let b): walk(a); walk(b)
            }
        }
        if let root { walk(root) }
        return out
    }

    public func contains(_ id: ID) -> Bool { ids.contains(id) }

    // MARK: Editing

    /// Adds `id` by splitting `target`'s tile along its longer side; the new
    /// window takes the right or bottom half. Without a target (or one that
    /// isn't in the tree) the last tile in tree order is split.
    /// `area` and `gap` are only used to measure the tile being split.
    public mutating func insert(_ id: ID, splitting target: ID?, in area: CGRect, gap: CGFloat = 0) {
        guard !contains(id) else { return }
        guard let root else {
            self.root = .leaf(id)
            return
        }
        let victim = target.flatMap { contains($0) ? $0 : nil } ?? ids.last!
        let tile = frames(in: area, gap: gap)[victim] ?? area
        let axis: Axis = tile.width >= tile.height ? .horizontal : .vertical
        self.root = Self.replacing(victim, in: root) { leaf in
            .split(axis, ratio: 0.5, leaf, .leaf(id))
        }
    }

    /// Removes `id`; its sibling takes over the parent split's space.
    public mutating func remove(_ id: ID) {
        guard let root else { return }
        self.root = Self.removing(id, from: root)
    }

    /// Exchanges two windows' tiles.
    public mutating func swap(_ a: ID, _ b: ID) {
        guard a != b, contains(a), contains(b), let root else { return }
        func walk(_ n: Node) -> Node {
            switch n {
            case .leaf(let id): return .leaf(id == a ? b : id == b ? a : id)
            case .split(let axis, let r, let x, let y): return .split(axis, ratio: r, walk(x), walk(y))
            }
        }
        self.root = walk(root)
    }

    /// Flips the axis of the split directly containing `id`. Returns false
    /// when `id` is alone (nothing to flip) or missing.
    @discardableResult
    public mutating func toggleOrientation(of id: ID) -> Bool {
        guard let root else { return false }
        var changed = false
        func walk(_ n: Node) -> Node {
            guard case .split(let axis, let r, let a, let b) = n else { return n }
            if a == .leaf(id) || b == .leaf(id) {
                changed = true
                return .split(axis.flipped, ratio: r, a, b)
            }
            return .split(axis, ratio: r, walk(a), walk(b))
        }
        self.root = walk(root)
        return changed
    }

    // MARK: Layout

    /// Frame for every window. `area` should already exclude outer gaps;
    /// `gap` is the space between neighbouring tiles.
    public func frames(in area: CGRect, gap: CGFloat = 0) -> [ID: CGRect] {
        var out: [ID: CGRect] = [:]
        func walk(_ n: Node, _ r: CGRect) {
            switch n {
            case .leaf(let id):
                out[id] = r.pixelAligned
            case .split(let axis, let ratio, let a, let b):
                switch axis {
                case .horizontal:
                    let w = max(r.width - gap, 0)
                    let first = (w * ratio).rounded()
                    walk(a, CGRect(x: r.minX, y: r.minY, width: first, height: r.height))
                    walk(b, CGRect(x: r.minX + first + gap, y: r.minY, width: w - first, height: r.height))
                case .vertical:
                    let h = max(r.height - gap, 0)
                    let first = (h * ratio).rounded()
                    walk(a, CGRect(x: r.minX, y: r.minY, width: r.width, height: first))
                    walk(b, CGRect(x: r.minX, y: r.minY + first + gap, width: r.width, height: h - first))
                }
            }
        }
        if let root { walk(root, area) }
        return out
    }

    /// The window next to `id` in `direction`: among tiles beyond `id`'s edge
    /// that overlap it on the other axis, the closest; ties go to the one
    /// overlapping most, then to the one nearest `id`'s top/left.
    public func neighbor(of id: ID, _ direction: Direction, in area: CGRect, gap: CGFloat = 0) -> ID? {
        let all = frames(in: area, gap: gap)
        guard let from = all[id] else { return nil }
        let tol: CGFloat = 1

        var best: (id: ID, distance: CGFloat, overlap: CGFloat, offset: CGFloat)?
        for (other, r) in all where other != id {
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
            best = (other, distance, overlap, offset)
        }
        return best?.id
    }

    // MARK: Helpers

    private static func replacing(_ id: ID, in n: Node, with make: (Node) -> Node) -> Node {
        switch n {
        case .leaf(let x): return x == id ? make(n) : n
        case .split(let axis, let r, let a, let b):
            return .split(axis, ratio: r, replacing(id, in: a, with: make), replacing(id, in: b, with: make))
        }
    }

    private static func removing(_ id: ID, from n: Node) -> Node? {
        switch n {
        case .leaf(let x): return x == id ? nil : n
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
