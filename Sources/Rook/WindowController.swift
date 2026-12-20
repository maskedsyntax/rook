import AppKit
import RookAX
import RookCore

/// Executes a `SnapAction` against a window. Every trigger (hotkey, drag,
/// menu, later the CLI) funnels through here, and it owns the per-window
/// memory that makes restore, cycling and unsnap work across all of them.
@MainActor
final class WindowController {
    var engine = SnapEngine()
    private var memory = WindowMemory()
    private var placementRevisions: [CGWindowID: UUID] = [:]
    /// Where each window ended up after rook last placed it.
    private var placed: [CGWindowID: CGRect] = [:]
    private let animator = WindowAnimator.shared

    /// Keyboard entry point: acts on the focused window.
    func perform(_ action: SnapAction) {
        guard let window = AXWindow.focused() else {
            NSSound.beep()
            return
        }
        perform(action, on: window, cycle: true)
    }

    /// - Parameters:
    ///   - display: target display; defaults to the one holding most of the window.
    ///   - before: frame to remember as the restore point; defaults to the current frame.
    ///   - cycle: whether repeated presses walk the action's size cycle.
    func perform(_ action: SnapAction, on window: AXWindow, display: Display? = nil, before: CGRect? = nil, cycle: Bool = false) {
        let id = window.windowID
        // Mid-animation, act on where the window is going, not where it is.
        guard !window.isFullscreen,
              !window.isMinimized,
              let current = id.flatMap({ animator.target(of: $0) }) ?? window.frame,
              let display = display ?? DisplayManager.display(for: current)
        else {
            NSSound.beep()
            return
        }
        if let id { placementRevisions[id] = UUID() }
        let before = before ?? current

        switch action {
        case .restore:
            guard let id, let original = memory.takeRestoreFrame(window: id) else {
                NSSound.beep()
                return
            }
            animator.animate(window, to: original)

        case .nextDisplay, .previousDisplay:
            guard let target = DisplayManager.neighbor(of: display, offset: action == .nextDisplay ? 1 : -1) else {
                NSSound.beep()
                return
            }
            let from = engine.usableArea(display.visibleFrame)
            let to = engine.usableArea(target.visibleFrame)
            let frame = SnapEngine.translate(current, from: from, to: to)
            apply(frame, to: window, area: to, action: action, id: id, before: before)

        default:
            let resolved = cycle ? id.map { memory.resolve(action, window: $0, current: current) } ?? action : action
            guard let frame = engine.frame(for: resolved, in: display.visibleFrame, current: current) else { return }
            apply(frame, to: window, area: engine.usableArea(display.visibleFrame), action: resolved, id: id, before: before)
        }
    }

    /// Places a window for a layout or rule.
    ///
    /// - Parameter verify: check again shortly after and re-place once if the
    ///   window moved itself. New windows do this: opening animations (Finder)
    ///   and restored positions can land after our placement.
    func place(_ rect: LayoutRect, on window: AXWindow, display: Display, verify: Bool = false) {
        defer {
            if verify, let id = window.windowID, let revision = placementRevisions[id] {
                let wait = 500 + Int(animator.duration * 1000)
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(wait)) { [weak self] in
                    MainActor.assumeIsolated {
                        // A newer snap or layout takes precedence over this retry.
                        guard let self, self.placementRevisions[id] == revision,
                              !self.animator.isAnimating(id), let placed = self.placed[id] else { return }
                        guard let now = window.frame, !now.isApproximately(placed, tolerance: 2) else { return }
                        Log.layout.notice("  window moved itself to \(String(describing: now), privacy: .public); placing again")
                        self.place(rect, on: window, display: display)
                    }
                }
            }
        }
        window.unminimize()
        switch rect {
        case .action(let action):
            perform(action, on: window, display: display)
        case .unit(let unit):
            guard !window.isFullscreen, let current = window.frame else { return }
            if let id = window.windowID { placementRevisions[id] = UUID() }
            let frame = engine.frame(forRaw: unit, in: display.visibleFrame)
            apply(frame, to: window, area: engine.usableArea(display.visibleFrame), action: nil, id: window.windowID, before: current)
        }
    }

    /// Where `action` would put a window on `display`, for the drag preview.
    func preview(_ action: SnapAction, display: Display, current: CGRect) -> CGRect? {
        engine.frame(for: action, in: display.visibleFrame, current: current)
    }

    /// If the window is still where rook snapped it, returns its pre-snap size
    /// and forgets the snap (dragging it away "unsnaps" it).
    func takeUnsnapSize(window: AXWindow, current: CGRect) -> CGSize? {
        if let id = window.windowID { placementRevisions[id] = UUID() }
        guard let id = window.windowID, let original = memory.snappedOriginal(window: id, current: current) else { return nil }
        memory.forget(window: id)
        return original.size
    }

    private func apply(_ target: CGRect, to window: AXWindow, area: CGRect, action: SnapAction?, id: CGWindowID?, before: CGRect, retry: Bool = true) {
        let start = window.frame
        // Recorded up front so a second press during the animation cycles.
        if let id { memory.record(window: id, action: action, before: before, after: target) }
        animator.animate(window, to: target) { [weak self] accepted in
            self?.finish(target, accepted: accepted ?? target, window: window, area: area, action: action,
                         id: id, before: before, start: start, retry: retry)
        }
    }

    /// After the window reached (or was refused) its target.
    private func finish(_ target: CGRect, accepted: CGRect, window: AXWindow, area: CGRect, action: SnapAction?,
                        id: CGWindowID?, before: CGRect, start: CGRect?, retry: Bool) {
        var final = accepted

        // Some apps (Java ones like IntelliJ) cap the size to the display the
        // window was on and only catch up once the move has landed. If it came
        // from another display and ended up short, try once more shortly after.
        if retry, final.width < target.width - 1 || final.height < target.height - 1,
           let start, DisplayManager.display(for: start)?.id != DisplayManager.display(for: target)?.id {
            let revision = id.flatMap { placementRevisions[$0] }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let id, self.placementRevisions[id] == revision else { return }
                    self.apply(target, to: window, area: area, action: action, id: id, before: before, retry: false)
                }
            }
        }

        // The app may have refused the exact size (minimum size, size increments).
        // Keep it flush with the edge it was meant to be on.
        if !final.isApproximately(target, tolerance: 1) {
            let fixed = SnapEngine.reanchor(actual: final, target: target, area: area)
            if !fixed.isApproximately(final, tolerance: 1) {
                window.setPosition(fixed.origin)
                final = window.frame ?? fixed
            }
        }

        if let id {
            placed[id] = final
            memory.settle(window: id, at: final)
        }
    }
}
