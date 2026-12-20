import AppKit
import RookAX
import RookCore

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

    var engine = SnapEngine()
    /// Bundle ids that never tile: `[tiling] float` plus apps with rules.
    var floatApps: Set<String> = []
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

    private var dirtyPIDs: Set<pid_t> = []
    private var reconcileScheduled = false
    private var frameChecks: Set<CGWindowID> = []
    /// Re-placements per window in the current burst, so an app that keeps
    /// resizing itself is left alone after a few tries.
    private var fights: [CGWindowID: (count: Int, since: Date)] = [:]
    private var appTokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []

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
            trees.removeAll()
            windows.removeAll()
            floated.removeAll()
            applied.removeAll()
            fights.removeAll()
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
        for key in Array(trees.keys) where everywhere || showing[key] != nil {
            for id in trees[key]?.ids ?? [] {
                windows[id] = nil
                applied[id] = nil
            }
            trees[key] = nil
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
            if let bundleID = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier,
               floatApps.contains(bundleID) { remove(id) }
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
        guard let id = focused?.windowID.flatMap({ windows[$0] != nil ? $0 : nil }) ?? lastFocused,
              let key = key(of: id),
              let display = visibleKeys()[key],
              var tree = trees[key]
        else { return NSSound.beep() }
        let area = engine.usableArea(display.visibleFrame)

        switch action {
        case .toggleOrientation:
            guard tree.toggleOrientation(of: id) else { return NSSound.beep() }
            trees[key] = tree
            relayout([key])

        default:
            guard let direction = action.direction,
                  let other = tree.neighbor(of: id, direction, in: area, gap: engine.gaps.inner)
            else { return NSSound.beep() }
            if action.isSwap {
                tree.swap(id, other)
                trees[key] = tree
                relayout([key])
                windows[id]?.raise()
                lastFocused = id
            } else {
                windows[other]?.raise()
                lastFocused = other
            }
        }
    }

    // MARK: Events

    private func handle(_ event: WindowTracker.Event) {
        switch event {
        case .windowsChanged(let pid):
            dirtyPIDs.insert(pid)
            scheduleReconcile()
        case .focusChanged:
            if let id = AXWindow.focused()?.windowID, windows[id] != nil { lastFocused = id }
        case .frameChanged(_, let window):
            guard let id = window.windowID, windows[id] != nil else { return }
            scheduleFrameCheck(id)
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
            guard let current = candidates(of: pid, onScreen: onScreen) else { continue }
            let ids = Set(current.compactMap(\.windowID))
            // Windows on hidden Spaces aren't on screen; leave them be.
            for (id, window) in windows where window.pid == pid && !ids.contains(id) {
                guard let key = key(of: id), showing[key] != nil else { continue }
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

    /// Waits for the mouse to be released (the user may be mid-drag), then
    /// puts a window that left its tile back, or drops it if it went
    /// fullscreen or minimized.
    private func scheduleFrameCheck(_ id: CGWindowID) {
        guard frameChecks.insert(id).inserted else { return }
        func check() {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
                    if NSEvent.pressedMouseButtons != 0 { return check() }
                    self.frameChecks.remove(id)
                    // Its own animation moves it; the end of that records `applied`.
                    guard let window = self.windows[id], !self.animator.isAnimating(id) else { return }
                    if window.isFullscreen || window.isMinimized {
                        self.dirtyPIDs.insert(window.pid)
                        self.scheduleReconcile()
                        return
                    }
                    guard let frame = window.frame, let placed = self.applied[id],
                          !frame.isApproximately(placed, tolerance: 2),
                          self.allowFight(id),
                          let key = self.key(of: id)
                    else { return }
                    self.relayout([key])
                }
            }
        }
        check()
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
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular, !app.isHidden
        else { return [] }
        if let bundleID = app.bundleIdentifier, floatApps.contains(bundleID) { return [] }
        guard let all = AXWindow.windowsIfResponding(of: pid) else { return nil }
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
        if let bundleID = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier,
           floatApps.contains(bundleID) { return false }
        return true
    }

    private func add(_ window: AXWindow, id: CGWindowID) {
        guard let frame = window.frame, let display = DisplayManager.display(for: frame) else { return }
        let key = TreeKey(display: display.id, space: Spaces.current(on: display))
        var tree = trees[key] ?? TileTree()
        let target = lastFocused.flatMap { tree.contains($0) ? $0 : nil }
        tree.insert(id, splitting: target, in: engine.usableArea(display.visibleFrame), gap: engine.gaps.inner)
        trees[key] = tree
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

    /// The tree key of each display's current Space.
    private func visibleKeys() -> [TreeKey: Display] {
        var out: [TreeKey: Display] = [:]
        for display in DisplayManager.displays {
            out[TreeKey(display: display.id, space: Spaces.current(on: display))] = display
        }
        return out
    }

    /// Sends every window in these trees to its tile. Trees of hidden Spaces
    /// are skipped: their windows can't be seen and will be laid out on return.
    private func relayout(_ keys: Set<TreeKey>) {
        guard !keys.isEmpty else { return }
        let showing = visibleKeys()
        for key in keys {
            guard let tree = trees[key], let display = showing[key] else { continue }
            let area = engine.usableArea(display.visibleFrame)
            for (id, target) in tree.frames(in: area, gap: engine.gaps.inner) {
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
        }
    }
}
