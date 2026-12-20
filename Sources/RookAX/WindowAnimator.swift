import AppKit
import QuartzCore
import RookCore

/// Moves windows to a new frame over a short spring animation.
///
/// There is no API to animate another app's window, so this steps its AX
/// frame once per display refresh. Progress follows the clock, not the frame
/// count: an app that's slow to resize (Chrome, Electron) drops frames
/// instead of stretching the animation. The last step is a full `setFrame`,
/// so the end result matches an unanimated placement exactly.
///
/// Apps that redraw too slowly to resize smoothly (Chromium and Electron,
/// plus `moveOnlyApps`) only glide: dimensions that grow take their final
/// size at the start, shrinking ones at the end, so the page never reflows
/// mid-motion.
@MainActor
public final class WindowAnimator: NSObject {
    public static let shared = WindowAnimator()

    /// Seconds. 0 places windows instantly.
    public var duration: TimeInterval = 0.2
    /// Extra bundle ids to animate by position only.
    public var moveOnlyApps: Set<String> = []

    private struct Item {
        let window: AXWindow
        let from: CGRect
        let to: CGRect
        let start: CFTimeInterval
        let resizable: Bool
        let moveOnly: Bool
        var last: CGRect
        let completion: (CGRect?) -> Void
    }

    private var items: [CGWindowID: Item] = [:]
    /// Apps whose AXEnhancedUserInterface we turned off for the animation.
    private var enhanced: [pid_t: (window: AXWindow, wasOn: Bool)] = [:]
    private var link: CADisplayLink?

    public func isAnimating(_ id: CGWindowID) -> Bool { items[id] != nil }

    /// Where an animating window is headed.
    public func target(of id: CGWindowID) -> CGRect? { items[id]?.to }

    /// Animates `window` to `target`, then calls `completion` with the frame
    /// the app accepted. A newer animation of the same window replaces this
    /// one from wherever it got to, and this completion is never called.
    public func animate(_ window: AXWindow, to target: CGRect, completion: @escaping (CGRect?) -> Void = { _ in }) {
        guard duration > 0, let id = window.windowID else {
            return completion(window.setFrame(target))
        }
        let inFlight = items.removeValue(forKey: id)
        guard let from = inFlight?.last ?? window.frame,
              !from.isApproximately(target, tolerance: 1),
              !window.isMinimized, !window.isFullscreen
        else {
            let final = window.setFrame(target)
            finishApp(window.pid)
            return completion(final)
        }
        if enhanced[window.pid] == nil {
            enhanced[window.pid] = (window, window.suspendEnhancedUI())
        }
        let resizable = window.isResizable
        let moveOnly = resizable && isMoveOnly(window.pid)
        var last = from
        if moveOnly {
            // Grow now; shrink when the glide ends (the final setFrame).
            let size = CGSize(width: max(from.width, target.width), height: max(from.height, target.height))
            if size != from.size { window.setSize(size) }
            last.size = size
        }
        items[id] = Item(window: window, from: from, to: target, start: CACurrentMediaTime(),
                         resizable: resizable, moveOnly: moveOnly, last: last, completion: completion)
        startLink()
    }

    private func startLink() {
        guard link == nil else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let link = screen?.displayLink(target: self, selector: #selector(tick)) else { return }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        for (id, var item) in items {
            let t = CGFloat((now - item.start) / duration)
            if t >= 1 {
                items[id] = nil
                let final = item.window.setFrame(item.to)
                finishApp(item.window.pid)
                item.completion(final)
                continue
            }
            var frame = Easing.interpolate(item.from, item.to, Easing.spring(t)).pixelAligned
            if item.moveOnly { frame.size = item.last.size }
            if item.resizable, frame.size != item.last.size { item.window.setSize(frame.size) }
            if frame.origin != item.last.origin { item.window.setPosition(frame.origin) }
            item.last = frame
            items[id] = item
        }
        if items.isEmpty {
            link?.invalidate()
            link = nil
        }
    }

    private func isMoveOnly(_ pid: pid_t) -> Bool {
        if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, moveOnlyApps.contains(id) { return true }
        return AppTraits.isChromium(pid: pid)
    }

    /// Restores enhanced UI once the app has no windows left in flight.
    private func finishApp(_ pid: pid_t) {
        guard !items.values.contains(where: { $0.window.pid == pid }),
              let entry = enhanced.removeValue(forKey: pid) else { return }
        entry.window.resumeEnhancedUI(entry.wasOn)
    }
}
