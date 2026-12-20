import AppKit
import ApplicationServices

/// Watches the windows of every regular app, for tiling.
///
/// Reports coarse events per app and leaves it to the caller to re-read that
/// app's windows: AX notifications arrive out of order and destroyed
/// elements can't be asked anything, so reconciling against the app's
/// current window list is the reliable approach.
///
/// Notifications follow yabai's split: created, focus, moved and resized are
/// registered on the app; destroyed and (de)miniaturized must be registered
/// on each window.
@MainActor
public final class WindowTracker {
    public enum Event {
        /// Windows may have appeared or gone (created, closed, minimized,
        /// restored, app launched or quit). Re-read the app's windows.
        case windowsChanged(pid_t)
        /// The app's focused window changed, or the app was activated.
        case focusChanged(pid_t)
        /// A window moved or resized (by the app, the user, or rook).
        case frameChanged(pid_t, AXWindow)
        /// One of the app's windows changed its title.
        case titleChanged(pid_t)
    }

    public var onEvent: (Event) -> Void = { _ in }

    private var observers: [pid_t: AXObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public init() {}

    public var isRunning: Bool { !workspaceTokens.isEmpty }

    public func start() {
        guard !isRunning else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            let regular = app?.activationPolicy == .regular
            MainActor.assumeIsolated {
                guard let self, let pid, regular else { return }
                self.observe(pid)
                // The first window often exists before the observer does.
                self.windowsChangedLater(pid, after: 500)
            }
        })
        workspaceTokens.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let pid else { return }
                self.stopObserving(pid)
                self.onEvent(.windowsChanged(pid))
            }
        })
        workspaceTokens.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let pid else { return }
                self.onEvent(.focusChanged(pid))
            }
        })
        // Hiding an app (Cmd-H) sends no AX window notification.
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    guard let self, let pid else { return }
                    self.onEvent(.windowsChanged(pid))
                }
            })
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            observe(app.processIdentifier)
        }
    }

    public func stop() {
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens.removeAll()
        for pid in Array(observers.keys) { stopObserving(pid) }
    }

    /// Pids of the apps being watched.
    public var watchedPIDs: [pid_t] { Array(observers.keys) }

    /// Registers per-window notifications for the app's current windows.
    /// Safe to call repeatedly: AX ignores duplicate registrations.
    public func watchWindows(of pid: pid_t, _ windows: [AXWindow]) {
        guard let observer = observers[pid] else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for window in windows {
            for name in Self.windowNotifications {
                AXObserverAddNotification(observer, window.element, name as CFString, refcon)
            }
        }
    }

    private static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXTitleChangedNotification,
    ]
    private static let windowNotifications = [
        kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    private func observe(_ pid: pid_t) {
        guard pid != ownPID, observers[pid] == nil else { return }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let me = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let name = notification as String
            nonisolated(unsafe) let element = element
            MainActor.assumeIsolated { me.received(name, element: element, pid: pid) }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.appNotifications {
            AXObserverAddNotification(observer, app, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func stopObserving(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func received(_ name: String, element: AXUIElement, pid: pid_t) {
        switch name {
        case kAXWindowCreatedNotification:
            onEvent(.windowsChanged(pid))
            // New windows often aren't on screen yet when created is sent.
            windowsChangedLater(pid, after: 400)
        case kAXUIElementDestroyedNotification:
            onEvent(.windowsChanged(pid))
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            // The genie animation takes about half a second. Until it ends, a
            // minimizing window is still on screen (and may not say it's
            // minimized yet), and a restoring one isn't on screen yet.
            onEvent(.windowsChanged(pid))
            windowsChangedLater(pid, after: 700)
        case kAXFocusedWindowChangedNotification:
            onEvent(.focusChanged(pid))
        case kAXTitleChangedNotification:
            onEvent(.titleChanged(pid))
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            onEvent(.frameChanged(pid, AXWindow(element: element, app: AXUIElementCreateApplication(pid), pid: pid)))
        default:
            break
        }
    }

    private func windowsChangedLater(_ pid: pid_t, after ms: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.onEvent(.windowsChanged(pid))
            }
        }
    }

    /// Normal-layer windows visible on the current Space, front to back.
    public static func onScreenWindowIDs() -> [CGWindowID] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return info.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return (entry[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) }
        }
    }
}
