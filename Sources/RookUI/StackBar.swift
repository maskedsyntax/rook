import AppKit
import RookCore

/// The tab strip above a stack of tiled windows. rook can't draw inside
/// other apps' windows, so this is its own borderless panel in the strip the
/// tiling leaves free above the stack. Clicking a tab never activates rook.
///
/// The panel stays on the Space it was first shown on, like the stack it
/// belongs to; callers keep one bar per stack per Space.
@MainActor
public final class StackBar {
    public struct Tab: Equatable {
        public var title: String
        public var icon: NSImage?
        public var isActive: Bool

        public init(title: String, icon: NSImage?, isActive: Bool) {
            self.title = title
            self.icon = icon
            self.isActive = isActive
        }
    }

    public var onSelect: (Int) -> Void = { _ in }

    private let panel: NSPanel
    private let strip = TabStripView()

    public init() {
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .normal
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.ignoresCycle, .fullScreenNone]

        let material = NSVisualEffectView()
        material.material = .headerView
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 8
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        material.autoresizingMask = [.width, .height]

        strip.frame = material.bounds
        strip.autoresizingMask = [.width, .height]
        strip.onSelect = { [weak self] index in self?.onSelect(index) }
        material.addSubview(strip)
        panel.contentView = material
    }

    /// - Parameter frame: in AX coordinates.
    public func show(_ frame: CGRect, tabs: [Tab]) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitFrame = Coordinates.flip(frame, primaryHeight: primaryHeight)
        if panel.frame != appKitFrame { panel.setFrame(appKitFrame, display: false) }
        if strip.tabs != tabs {
            strip.tabs = tabs
            strip.needsDisplay = true
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    public func close() {
        panel.orderOut(nil)
    }
}

private final class TabStripView: NSView {
    var tabs: [StackBar.Tab] = []
    var onSelect: (Int) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func segment(_ index: Int) -> CGRect {
        let width = bounds.width / CGFloat(max(tabs.count, 1))
        return CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = tabs.indices.first(where: { segment($0).contains(point) }) { onSelect(index) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        for (index, tab) in tabs.enumerated() {
            let rect = segment(index)
            if tab.isActive {
                let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), xRadius: 5, yRadius: 5)
                NSColor.labelColor.withAlphaComponent(0.12).setFill()
                pill.fill()
            } else if index > 0, !tabs[index - 1].isActive {
                NSColor.separatorColor.setFill()
                CGRect(x: rect.minX, y: rect.minY + 7, width: 1, height: rect.height - 14).fill()
            }

            let iconSize: CGFloat = 14
            var textX = rect.minX + 10
            if let icon = tab.icon {
                let iconRect = CGRect(x: textX, y: rect.midY - iconSize / 2, width: iconSize, height: iconSize)
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: tab.isActive ? 1 : 0.7,
                          respectFlipped: true, hints: nil)
                textX += iconSize + 6
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: tab.isActive ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
            let height = font.boundingRectForFont.height
            let textRect = CGRect(x: textX, y: rect.midY - height / 2 + 1, width: max(rect.maxX - 8 - textX, 0), height: height)
            (tab.title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                         attributes: attributes)
        }
    }
}
