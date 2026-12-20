import CoreGraphics
import RookCore

/// Shortcuts that use the Globe (🌐 / fn) key, via a keyboard event tap.
/// Carbon hotkeys can't take fn as a modifier.
///
/// - Globe is tracked from `flagsChanged` for its own key code, not from
///   `maskSecondaryFn`: macOS sets that flag on every arrow and F-key press,
///   with or without fn held.
/// - While Globe is down macOS turns arrows into Home / End / Page Up /
///   Page Down; those are mapped back to arrows before matching.
/// - A matched key-down and its key-up are swallowed so the app never sees
///   them. Auto-repeats are swallowed without firing again.
@MainActor
public final class GlobeKeyTap {
    private struct Trigger: Hashable {
        let keyCode: UInt32
        let modifiers: KeyCombo.Modifiers
    }

    private static let globeKeyCode: Int64 = 63 // kVK_Function
    private static let fnArrows: [Int64: UInt32] = [
        0x73: 0x7B, // home → left
        0x77: 0x7C, // end → right
        0x74: 0x7E, // page up → up
        0x79: 0x7D, // page down → down
    ]

    private var handlers: [Trigger: @MainActor () -> Void] = [:]
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var globeDown = false
    /// Key codes whose key-down we swallowed, so their key-up goes too.
    private var swallowed: Set<Int64> = []

    public init() {}

    public var isRunning: Bool { tap != nil }

    /// Replaces all bindings. Combos without `.globe` are ignored.
    public func setBindings(_ bindings: [(KeyCombo, @MainActor () -> Void)]) {
        handlers.removeAll()
        for (combo, handler) in bindings where combo.modifiers.contains(.globe) {
            handlers[Trigger(keyCode: combo.keyCode, modifiers: combo.modifiers)] = handler
        }
    }

    /// Returns false if the tap couldn't be created (missing permission).
    @discardableResult
    public func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<GlobeKeyTap>.fromOpaque(refcon).takeUnretainedValue()
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let flags = event.flags
                // The source is on the main run loop, so we're on the main thread.
                let consume = MainActor.assumeIsolated { me.handle(type, keyCode: keyCode, flags: flags, isRepeat: isRepeat) }
                return consume ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    public func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        globeDown = false
        swallowed.removeAll()
    }

    /// Returns whether to swallow the event. Must stay cheap: handlers run
    /// on the next run loop pass, outside the tap.
    private func handle(_ type: CGEventType, keyCode: Int64, flags: CGEventFlags, isRepeat: Bool) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false

        case .flagsChanged:
            if keyCode == Self.globeKeyCode { globeDown = flags.contains(.maskSecondaryFn) }
            return false

        case .keyDown:
            guard globeDown else { return false }
            let code = Self.fnArrows[keyCode] ?? UInt32(keyCode)
            var mods: KeyCombo.Modifiers = .globe
            if flags.contains(.maskControl) { mods.insert(.control) }
            if flags.contains(.maskAlternate) { mods.insert(.option) }
            if flags.contains(.maskShift) { mods.insert(.shift) }
            if flags.contains(.maskCommand) { mods.insert(.command) }
            guard let handler = handlers[Trigger(keyCode: code, modifiers: mods)] else { return false }
            swallowed.insert(keyCode)
            if !isRepeat {
                DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
            }
            return true

        case .keyUp:
            return swallowed.remove(keyCode) != nil

        default:
            return false
        }
    }
}
