import AppKit
import RookAX
import RookCore
import RookUI

/// Auto-tiling: one `TileTree` per display and Space, kept in step with the
/// real windows through `WindowTracker`.
///
/// Only the Spaces on screen are ever reconciled or laid out. Trees for
/// Spaces you've switched away from are kept as they are, so an arrangement
/// survives a round trip.
///
/// Every structural event just marks an app dirty; a short debounce later its
/// window list is re-read and diffed against the trees (`reconcile`). Frames
/// are only sent when they differ from the target, and what the app accepted
/// is remembered so a window that refuses its tile size isn't fought forever.
@MainActor
final class TilingController {
    struct TreeKey: Hashable {
        let display: CGDirectDisplayID
        let space: UInt64
    }

    /// Room left above a stack for its tabs, and the bar's own height.
    static let tabStrip: CGFloat = 30
    static let tabBarHeight: CGFloat = 26

    var engine = SnapEngine()
    /// Apps that never tile: emulators, `[tiling] float`, and apps with rules.
    var floatRules = FloatRules()
    var onChange: () -> Void = {}

    private(set) var isActive = false

    private let tracker = WindowTracker()
    private let animator = WindowAnimator.shared
    private var trees: [TreeKey: TileTree<CGWindowID>] = [:]
    private var windows: [CGWindowID: AXWindow] = [:]
    /// Floated by hand (toggle-float, or a snap on a tiled window), with owner.
    private var floated: [CGWindowID: pid_t] = [:]
    /// The frame each window ended up with after rook last placed it.
    private var applied: [CGWindowID: CGRect] = [:]
    /// The tiled window that last had focus: new windows split it.
    private var lastFocused: CGWindowID?
    /// Tab bars of the stacks in each tree, in tile order.
    private var bars: [TreeKey: [StackBar]] = [:]

    private var dirtyPIDs: Set<pid_t> = []
    private var reconcileScheduled = false
    private var frameChecks: Set<CGWindowID> = []
    /// Windows that moved while a mouse button was down: the user's doing.
    private var mouseDriven: Set<CGWindowID> = []
    /// Re-placements per window in the current burst, so an app that keeps
    /// resizing itself is left alone after a few tries.
    private var fights: [CGWindowID: (count: Int, since: Date)] = [:]
    private var appTokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []

    private var gap: CGFloat { engine.gaps.inner }

    init() {
        tracker.onEvent = { [unowned self] event in handle(event) }
    }

    // MARK: On / off

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            tracker.start()
            observeSystem()
            tileAll()
        } else {
            tracker.stop()
            for token in appTokens { NotificationCenter.default.removeObserver(token) }
            for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
            appTokens.removeAll()
            workspaceTokens.removeAll()
            for bar in bars.values.flatMap({ $0 }) { bar.close() }
            bars.removeAll()
            trees.removeAll()
            windows.removeAll()
            floated.removeAll()
            applied.removeAll()
            fights.removeAll()
            mouseDriven.removeAll()
            lastFocused = nil
        }
        Log.tiling.notice("tiling \(active ? "on" : "off", privacy: .public)")
        onChange()
    }

    /// Rebuilds the trees of the Spaces on screen from their windows, in
    /// front-to-back order so the frontmost window gets the largest tile.
    /// `everywhere` also drops the trees of other Spaces (displays changed).
    func tileAll(everywhere: Bool = false) {
        guard isActive else { return }
        let showing = visibleKeys()
        for key in Set(trees.keys).union(bars.keys) where everywhere || showing[key] != nil {
            for id in trees[key]?.ids ?? [] {
                windows[id] = nil
                applied[id] = nil
            }
            trees[key] = nil
            for bar in bars.removeValue(forKey: key) ?? [] { bar.close() }
        }
        let order = WindowTracker.onScreenWindowIDs()
        let onScreen = Set(order)
        var found: [CGWindowID: AXWindow] = [:]
        for pid in tracker.watchedPIDs {
            for window in candidates(of: pid, onScreen: onScreen) ?? [] {
                if let id = window.windowID { found[id] = window }
            }
        }
        for id in order {
            if let window = found[id] { add(window, id: id) }
        }
        lastFocused = AXWindow.focused()?.windowID.flatMap { windows[$0] != nil ? $0 : nil }
        relayout(Set(showing.keys))
        Log.tiling.notice("tiled \(self.windows.count) windows in \(self.trees.count) spaces")
    }

    /// After a config reload: drops windows of apps that now float, picks up
    /// ones that no longer do, and re-applies gaps. Arrangements are kept.
    func configChanged() {
        guard isActive else { return }
        for (id, window) in windows {
            if floats(window.pid) { remove(id) }
        }
        reconcile(Set(tracker.watchedPIDs))
        relayout(Set(visibleKeys().keys))
    }

    // MARK: Queries for the rest of rook

    func isTiled(_ window: AXWindow) -> Bool {
        window.windowID.map { windows[$0] != nil } ?? false
    }

    /// Takes a window out of its tile and leaves it where it is.
    func float(_ window: AXWindow) {
        guard let id = window.windowID, windows[id] != nil else { return }
        floated[id] = window.pid
        let key = remove(id)
        relayout(Set([key].compactMap { $0 }))
    }

    /// Moves a tiled window into the tiling of another display.
    func move(_ window: AXWindow, to display: Display) {
        guard let id = window.windowID, let from = key(of: id) else { return NSSound.beep() }
        let to = TreeKey(display: display.id, space: Spaces.current(on: display))
        guard to != from else { return }
        remove(id)
        add(window, id: id, to: (to, display), splitting: lastFocused(in: to))
        relayout([from, to])
        focus(id)
    }

    // MARK: Commands

    func perform(_ action: TileAction) {
        guard isActive else { return NSSound.beep() }
        let focused = AXWindow.focused()

        if action == .toggleFloat {
            guard let focused, let id = focused.windowID else { return NSSound.beep() }
            if windows[id] != nil {
                float(focused)
                return
            }
            let wasFloated = floated.removeValue(forKey: id)
            guard eligible(focused, onScreen: Set(WindowTracker.onScreenWindowIDs())) else {
                floated[id] = wasFloated
                return NSSound.beep()
            }
            add(focused, id: id)
            relayout(key(of: id).map { [$0] } ?? [])
            return
        }

        // Act on the focused window if it's tiled, else the last tiled one.
        let showing = visibleKeys()
        guard let id = focused?.windowID.flatMap({ windows[$0] != nil ? $0 : nil }) ?? lastFocused,
              let key = key(of: id),
              let display = showing[key],
              var tree = trees[key]
        else { return NSSound.beep() }
        let area = area(display)

        func commit() {
            trees[key] = tree
            relayout([key])
        }

        switch action {
        case .toggleOrientation:
            guard tree.toggleOrientation(of: id) else { return NSSound.beep() }
            commit()

        case .unstack:
            guard tree.unstack(id, in: area, gap: gap) else { return NSSound.beep() }
            commit()

        case .nextTab, .previousTab:
            guard let other = tree.stackNeighbor(of: id, offset: action == .nextTab ? 1 : -1) else { return NSSound.beep() }
            tree.activate(other)
            commit()
            focus(other)

        default:
            guard let (kind, direction) = action.directional else { return }
            let neighbor = tree.neighbor(of: id, direction, in: area, gap: gap)
            switch kind {
            case .focus:
                if let neighbor {
                    focus(neighbor)
                } else if let other = acrossDisplays(from: id, key: key, direction, showing: showing) {
                    focus(other.id)
                } else {
                    NSSound.beep()
                }

            case .swap:
                if let neighbor {
                    tree.swap(id, neighbor)
                    commit()
                    focus(id)
                } else if let window = windows[id], let next = nextDisplay(from: key, direction, showing: showing) {
                    // Past the edge: carry the window over to the next display.
                    let target = acrossDisplays(from: id, key: key, direction, showing: showing)?.id
                    remove(id)
                    add(window, id: id, to: next, splitting: target)
                    relayout([key, next.key])
                    focus(id)
                } else {
                    NSSound.beep()
                }

            case .resize:
                guard tree.moveEdge(of: id, direction, by: engine.resizeStep, in: area, gap: gap) else { return NSSound.beep() }
                commit()

            case .stack:
                guard let neighbor, tree.stack(id, onto: neighbor) else { return NSSound.beep() }
                commit()
                focus(id)
            }
        }
    }

    private func focus(_ id: CGWindowID) {
        guard let window = windows[id] else { return }
        window.raise()
        lastFocused = id
    }

    // MARK: Across displays

    private func nextDisplay(from key: TreeKey, _ direction: Direction, showing: [TreeKey: Display]) -> (key: TreeKey, display: Display)? {
        guard let display = showing[key] else { return nil }
        let others = showing.filter { $0.key.display != key.display }.map { ($0.key, $0.value.frame) }
        guard let next = TileTree<CGWindowID>.nearest(from: display.frame, direction, among: others),
              let nextDisplay = showing[next] else { return nil }
        return (next, nextDisplay)
    }

    /// The window on the next display in `direction` closest to `id`'s tile.
    private func acrossDisplays(from id: CGWindowID, key: TreeKey, _ direction: Direction, showing: [TreeKey: Display]) -> (key: TreeKey, id: CGWindowID)? {
        guard let display = showing[key],
              let from = trees[key]?.tile(of: id, in: area(display), gap: gap),
              let next = nextDisplay(from: key, direction, showing: showing)
        else { return nil }
        let candidates = tiles(of: next.key, on: next.display).map { ($0.active, $0.frame) }
        func distance(_ r: CGRect) -> CGFloat { hypot(r.midX - from.frame.midX, r.midY - from.frame.midY) }
        let target = TileTree<CGWindowID>.nearest(from: from.frame, direction, among: candidates)
            ?? candidates.min { distance($0.1) < distance($1.1) }?.0
        return target.map { (next.key, $0) }
    }

    private func tiles(of key: TreeKey, on display: Display) -> [TileTree<CGWindowID>.Tile] {
        trees[key]?.tiles(in: area(display), gap: gap) ?? []
    }

    private func lastFocused(in key: TreeKey) -> CGWindowID? {
        lastFocused.flatMap { trees[key]?.contains($0) == true ? $0 : nil }
    }

    // MARK: Events

    private func handle(_ event: WindowTracker.Event) {
        switch event {
        case .windowsChanged(let pid):
            dirtyPIDs.insert(pid)
            scheduleReconcile()
        case .focusChanged:
            guard let id = AXWindow.focused()?.windowID, windows[id] != nil, let key = key(of: id) else { return }
            lastFocused = id
            // Focusing a window behind others in a stack (Cmd-`, the Dock)
            // brings it to the top of its stack.
            if let tile = trees[key]?.tile(of: id, in: .zero), tile.isStack, tile.active != id {
                trees[key]?.activate(id)
                updateBars(key)
            }
        case .frameChanged(_, let window):
            guard let id = window.windowID, windows[id] != nil else { return }
            if NSEvent.pressedMouseButtons != 0 { mouseDriven.insert(id) }
            scheduleFrameCheck(id)
        case .titleChanged(let pid):
            let keys = Set(windows.filter { $0.value.pid == pid }.keys.compactMap { key(of: $0) })
            for key in keys where bars[key] != nil { updateBars(key) }
        }
    }

    private func observeSystem() {
        appTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Displays settle over a moment after a plug or arrangement change.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                    MainActor.assumeIsolated { self?.tileAll(everywhere: true) }
                }
            }
        })
        workspaceTokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Include owners of tracked windows: an app that quit while
                // its Space was hidden is no longer watched.
                self.dirtyPIDs.formUnion(self.tracker.watchedPIDs)
                self.dirtyPIDs.formUnion(self.windows.values.map(\.pid))
                // Let the switch animation finish so the on-screen list is
                // the new Space's, not a mix of both.
                self.scheduleReconcile(after: 300)
            }
        })
    }

    private func scheduleReconcile(after ms: Int = 100) {
        guard !reconcileScheduled else { return }
        reconcileScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reconcileScheduled = false
                guard self.isActive else { return }
                let pids = self.dirtyPIDs
                self.dirtyPIDs.removeAll()
                self.reconcile(pids)
            }
        }
    }

    /// Diffs the given apps' current windows against the trees.
    private func reconcile(_ pids: Set<pid_t>) {
        let order = WindowTracker.onScreenWindowIDs()
        let onScreen = Set(order)
        let showing = visibleKeys()
        var dirty = Set<TreeKey>()
        var added: [CGWindowID: AXWindow] = [:]

        for pid in pids {
            // nil: the app didn't answer. Keep its windows rather than drop them.
            guard let all = AXWindow.windowsIfResponding(of: pid) else { continue }
            let current = candidates(of: pid, onScreen: onScreen, all: all)
            let ids = Set(current.compactMap(\.windowID))
            let existing = Set(all.filter { !$0.isMinimized }.compactMap(\.windowID))
            for (id, window) in windows where window.pid == pid && !ids.contains(id) {
                // Windows on hidden Spaces aren't on screen; leave them be.
                guard let key = key(of: id), showing[key] != nil else { continue }
                // A stack's covered members can count as off screen too, but
                // they're still there.
                if existing.contains(id), isCoveredInStack(id, key: key) { continue }
                Log.tiling.info("untile \(id) (pid \(pid))")
                remove(id)
                dirty.insert(key)
            }
            for window in current {
                if let id = window.windowID, windows[id] == nil { added[id] = window }
            }
        }
        for id in order {
            guard let window = added[id] else { continue }
            // A window moved here from another Space leaves its old tree.
            if let old = remove(id) { dirty.insert(old) }
            Log.tiling.info("tile \(id) (pid \(window.pid))")
            add(window, id: id)
            if let key = key(of: id) { dirty.insert(key) }
        }
        relayout(dirty)
    }

    private func isCoveredInStack(_ id: CGWindowID, key: TreeKey) -> Bool {
        guard let tile = trees[key]?.tile(of: id, in: .zero) else { return false }
        return tile.isStack && tile.active != id
    }

    /// Waits for the mouse to be released, then acts on how the window
    /// changed: a hand resize moves the splits, a drag onto another tile
    /// swaps, anything else (or the app's own doing) goes back to its tile.
    private func scheduleFrameCheck(_ id: CGWindowID) {
        guard frameChecks.insert(id).inserted else { return }
        func check() {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
                    if NSEvent.pressedMouseButtons != 0 {
                        self.mouseDriven.insert(id)
                        return check()
                    }
                    self.frameChecks.remove(id)
                    let byHand = self.mouseDriven.remove(id) != nil
                    // Its own animation moves it; the end of that records `applied`.
                    guard let window = self.windows[id], !self.animator.isAnimating(id) else { return }
                    if window.isFullscreen || window.isMinimized {
                        self.dirtyPIDs.insert(window.pid)
                        self.scheduleReconcile()
                        return
                    }
                    guard let frame = window.frame, let placed = self.applied[id],
                          !frame.isApproximately(placed, tolerance: 2),
                          let key = self.key(of: id)
                    else { return }
                    if byHand {
                        self.handMoved(id, key: key, from: placed, to: frame)
                    } else if self.allowFight(id) {
                        self.relayout([key])
                    }
                }
            }
        }
        check()
    }

    private func handMoved(_ id: CGWindowID, key: TreeKey, from placed: CGRect, to frame: CGRect) {
        let showing = visibleKeys()
        guard let display = showing[key], var tree = trees[key] else { return }
        let resized = abs(frame.width - placed.width) > 2 || abs(frame.height - placed.height) > 2

        if resized {
            tree.fit(id, from: placed, to: frame, in: area(display), gap: gap, tabBar: Self.tabStrip)
            trees[key] = tree
            Log.tiling.info("resized \(id) by hand")
            return relayout([key])
        }

        // Dropped somewhere: onto another tile swaps; onto an empty display moves.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let mouse = NSEvent.mouseLocation
        let cursor = CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
        for (otherKey, otherDisplay) in showing {
            if let target = tiles(of: otherKey, on: otherDisplay).first(where: { $0.frame.contains(cursor) && !$0.ids.contains(id) }) {
                if otherKey == key {
                    tree.swap(id, target.active)
                    trees[key] = tree
                } else {
                    trees[key]?.replace(id, with: target.active)
                    trees[otherKey]?.replace(target.active, with: id)
                }
                Log.tiling.info("dropped \(id) on \(target.active)")
                relayout([key, otherKey])
                return focus(id)
            }
            if otherKey != key, trees[otherKey] == nil, otherDisplay.frame.contains(cursor), let window = windows[id] {
                remove(id)
                add(window, id: id, to: (otherKey, otherDisplay))
                relayout([key, otherKey])
                return focus(id)
            }
        }
        relayout([key])
    }

    private func allowFight(_ id: CGWindowID) -> Bool {
        let now = Date()
        var entry = fights[id] ?? (0, now)
        if now.timeIntervalSince(entry.since) > 3 { entry = (0, now) }
        entry.count += 1
        fights[id] = entry
        if entry.count > 3 {
            Log.tiling.notice("window \(id) keeps moving itself; leaving it where it is")
            applied[id] = windows[id]?.frame
            return false
        }
        return true
    }

    // MARK: Model

    /// Windows of an app that should be tiled, or nil if the app didn't answer.
    private func candidates(of pid: pid_t, onScreen: Set<CGWindowID>) -> [AXWindow]? {
        guard let all = AXWindow.windowsIfResponding(of: pid) else { return nil }
        return candidates(of: pid, onScreen: onScreen, all: all)
    }

    private func candidates(of pid: pid_t, onScreen: Set<CGWindowID>, all: [AXWindow]) -> [AXWindow] {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular, !app.isHidden
        else { return [] }
        if floats(pid) { return [] }
        tracker.watchWindows(of: pid, all)
        let ids = Set(all.compactMap(\.windowID))
        for (id, owner) in floated where owner == pid && !ids.contains(id) { floated[id] = nil }
        return all.filter { eligible($0, onScreen: onScreen) }
    }

    private func eligible(_ window: AXWindow, onScreen: Set<CGWindowID>) -> Bool {
        guard let id = window.windowID, onScreen.contains(id), floated[id] == nil,
              window.subrole == kAXStandardWindowSubrole,
              !window.isMinimized, !window.isFullscreen, window.isResizable
        else { return false }
        return !floats(window.pid)
    }

    private func floats(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return floatRules.floats(bundleID: app.bundleIdentifier, name: app.localizedName,
                                 executable: app.executableURL?.lastPathComponent)
    }

    /// Adds a window to the tree of `destination`, or else of the display
    /// it's on, splitting `target` or else the last focused tile there.
    private func add(_ window: AXWindow, id: CGWindowID, to destination: (key: TreeKey, display: Display)? = nil, splitting target: CGWindowID? = nil) {
        let place: (key: TreeKey, display: Display)
        if let destination {
            place = destination
        } else {
            guard let frame = window.frame, let display = DisplayManager.display(for: frame) else { return }
            place = (TreeKey(display: display.id, space: Spaces.current(on: display)), display)
        }
        var tree = trees[place.key] ?? TileTree()
        tree.insert(id, splitting: target ?? lastFocused(in: place.key), in: area(place.display), gap: gap)
        trees[place.key] = tree
        windows[id] = window
    }

    /// Returns the tree the window was in.
    @discardableResult
    private func remove(_ id: CGWindowID) -> TreeKey? {
        let key = key(of: id)
        if let key {
            trees[key]?.remove(id)
            if trees[key]?.isEmpty == true { trees[key] = nil }
        }
        windows[id] = nil
        applied[id] = nil
        fights[id] = nil
        if lastFocused == id { lastFocused = nil }
        return key
    }

    private func key(of id: CGWindowID) -> TreeKey? {
        trees.first { $0.value.contains(id) }?.key
    }

    private func area(_ display: Display) -> CGRect {
        engine.usableArea(display.visibleFrame)
    }

    /// The tree key of each display's current Space.
    private func visibleKeys() -> [TreeKey: Display] {
        var out: [TreeKey: Display] = [:]
        for display in DisplayManager.displays {
            out[TreeKey(display: display.id, space: Spaces.current(on: display))] = display
        }
        return out
    }

    // MARK: Layout

    /// Sends every window in these trees to its tile. Trees of hidden Spaces
    /// are skipped: their windows can't be seen and will be laid out on return.
    private func relayout(_ keys: Set<TreeKey>) {
        guard !keys.isEmpty else { return }
        let showing = visibleKeys()
        for key in keys {
            guard let display = showing[key] else { continue }
            defer { updateBars(key) }
            guard let tree = trees[key] else { continue }
            let area = area(display)
            for (id, target) in tree.frames(in: area, gap: gap, tabBar: Self.tabStrip) {
                guard let window = windows[id] else { continue }
                if animator.target(of: id) == target { continue }
                if !animator.isAnimating(id), let current = window.frame, current.isApproximately(target, tolerance: 1) {
                    applied[id] = current
                    continue
                }
                animator.animate(window, to: target) { [weak self] accepted in
                    guard let self, self.windows[id] != nil else { return }
                    var final = accepted ?? target
                    // Minimum sizes and size increments: keep it flush with the
                    // screen edges its tile touches, else centred in the tile.
                    if !final.isApproximately(target, tolerance: 1) {
                        let fixed = SnapEngine.reanchor(actual: final, target: target, area: area)
                        if !fixed.isApproximately(final, tolerance: 1) {
                            window.setPosition(fixed.origin)
                            final = window.frame ?? fixed
                        }
                    }
                    self.applied[id] = final
                }
            }
            // Keep each stack's active window in front of the others.
            for tile in tree.tiles(in: area, gap: gap) where tile.isStack {
                windows[tile.active]?.raiseOnly()
            }
        }
    }

    /// Shows a tab bar over every stack in the tree, and closes spare ones.
    private func updateBars(_ key: TreeKey) {
        guard let display = visibleKeys()[key] else { return }
        let stacks = tiles(of: key, on: display).filter(\.isStack)
        var current = bars[key] ?? []
        while current.count > stacks.count { current.removeLast().close() }
        while current.count < stacks.count { current.append(StackBar()) }
        bars[key] = current.isEmpty ? nil : current

        for (bar, tile) in zip(current, stacks) {
            let frame = CGRect(x: tile.frame.minX, y: tile.frame.minY, width: tile.frame.width, height: Self.tabBarHeight)
            let tabs = tile.ids.map { id -> StackBar.Tab in
                let window = windows[id]
                let app = window.flatMap { NSRunningApplication(processIdentifier: $0.pid) }
                let title = window?.title.flatMap { $0.isEmpty ? nil : $0 } ?? app?.localizedName ?? "Window"
                return StackBar.Tab(title: title, icon: app?.icon, isActive: id == tile.active)
            }
            let ids = tile.ids
            bar.onSelect = { [weak self] index in
                guard let self, ids.indices.contains(index), let key = self.key(of: ids[index]) else { return }
                self.trees[key]?.activate(ids[index])
                self.updateBars(key)
                self.focus(ids[index])
            }
            bar.show(frame, tabs: tabs)
        }
    }
}
