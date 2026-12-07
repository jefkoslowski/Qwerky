import AppKit

/// A short notice shown after Enter, such as "Opened Safari · “sfi” learned (3 uses)". It never takes focus or clicks.
@MainActor
final class Toast {
    private static let height: CGFloat = 34
    private let panel: NSPanel
    private let backdrop = Backdrop()
    private let label = NSTextField(labelWithString: "")
    /// The capsule: a glass shape with Liquid Glass, otherwise a solid or blurred surface.
    private var glass: NSView?
    /// The glass capsule's soft shadow, drawn in the window's clear margin and never under the capsule, where the glass would show it: glass in a
    /// window that is never key draws no shadow of its own. The view hosts its own layer: AppKit resets a backing layer's shadow to the view's
    /// (none) when the appearance changes, as it does for Daylight.
    private let shadow = NSView()
    private let shadowLayer = CALayer()
    private var radius: CGFloat = 0
    private var token = 0
    var debugState: String { "visible=\(panel.isVisible) alpha=\(String(format: "%.2f", panel.alphaValue)) key=\(panel.isKeyWindow) text=\(label.stringValue)" }
    /// For the contrast proof: the text, its label and the capsule in screen points, the capsule's corner radius and the notice's window.
    var debugFace: (text: String, label: NSRect, capsule: NSRect, radius: CGFloat, window: Int, visible: Bool) {
        (label.stringValue, panel.convertToScreen(label.convert(label.bounds, to: nil)), panel.frame.insetBy(dx: backdrop.margin, dy: backdrop.margin),
         radius, panel.windowNumber, panel.isVisible)
    }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: Self.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = backdrop
        shadow.layer = shadowLayer
        shadow.wantsLayer = true
        backdrop.addSubview(shadow)
        label.translatesAutoresizingMaskIntoConstraints = false
    }

    /// Appears with its top centre at `anchor` and fades out by itself after about 1.8 s.
    func show(_ text: String, theme: Theme, topCenter anchor: NSPoint) {
        token += 1
        let mine = token
        label.stringValue = text
        label.font = theme.font(-1, weight: .medium)
        label.textColor = theme.text
        panel.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        let h = Self.height
        // A capsule: a theme radius over half the height (Liquid Dark's and Daylight's 22) pinches the ends into points.
        radius = min(CGFloat(theme.corner_radius), h / 2)
        let w = label.intrinsicContentSize.width + 36
        let m = Backdrop.margin(for: theme)
        // The window takes its size first: the backdrop lays its face out inside the window's current bounds, less the margin, and the
        // last notice's window, without a margin, is too small for that.
        panel.setFrame(NSRect(x: anchor.x - w / 2, y: anchor.y - h, width: w, height: h).insetBy(dx: -m, dy: -m), display: false)
        label.removeFromSuperview()
        Backdrop.release(glass)
        glass = nil
        backdrop.configure(theme)
        // With Liquid Glass the capsule is a clear glass shape that reads like the panel's panes (see `Backdrop.clearTint`), with its shadow in
        // the window's clear margin. A window shadow around a clear window traces the glass's translucent edge as a dark line, so the window
        // draws none then.
        panel.hasShadow = false
        var face = backdrop.content
        if Backdrop.usesShapes(theme), let g = Backdrop.glassShape(radius: radius, theme: theme, key: false) {
            backdrop.content.addSubview(g)
            _ = Backdrop.pin(g, to: backdrop.content)
            let body = NSView()
            Backdrop.fill(g, with: body)
            glass = g
            face = body
        } else {
            // A solid or blurred capsule casts its own shadow, a faint one: a stronger one reads as a dark line under the notice over a white window.
            let s = Backdrop.surface(radius: radius, theme: theme, shadow: 0.1)
            backdrop.content.addSubview(s.host)
            _ = Backdrop.pin(s.host, to: backdrop.content)
            glass = s.host
            face = s.body
        }
        shadow.isHidden = !Backdrop.usesShapes(theme)
        if Backdrop.usesShapes(theme) { drawShadow(around: NSRect(x: m, y: m, width: w, height: h)) }
        face.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: face.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: face.centerYAnchor),
        ])
        if Motion.off {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.reduced ? 0.12 : 0.15; panel.animator().alphaValue = 1 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.token == mine else { return }
                if Motion.off {
                    self.panel.orderOut(nil)
                } else {
                    NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.panel.animator().alphaValue = 0 }, completionHandler: {
                        MainActor.assumeIsolated { if self.token == mine { self.panel.orderOut(nil) } }
                    })
                }
            }
        }
    }
}

extension Toast {
    /// A soft shadow around `capsule` (backdrop coordinates), masked off inside it.
    private func drawShadow(around capsule: NSRect) {
        shadow.frame = backdrop.bounds
        let layer = shadowLayer
        // A layer the view hosts animates each change by default; the last notice's shadow would slide to this one's.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.frame = shadow.bounds
        let shape = CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: nil)
        layer.shadowPath = shape
        // Matched to the panes' own glass shadow over a light window: about 13 levels darker just below the capsule, gone within about 24 points.
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: -2)
        let outside = CGMutablePath()
        outside.addRect(shadow.bounds)
        outside.addPath(shape)
        let mask = CAShapeLayer()
        mask.frame = layer.bounds
        mask.path = outside
        mask.fillRule = .evenOdd
        layer.mask = mask
    }
}

enum Motion {
    /// Settings > Appearance > Animations (Full, Reduced, Off).
    nonisolated(unsafe) static var preference: AnimationsChoice = .full
    /// Animations switched completely off (unless --reduce-motion forces Reduced for a proof).
    static var off: Bool { !forced && preference == .off }
    /// System "Reduce motion" or Settings > Appearance > Animations = Reduced: only short fades, never scale or slide.
    static var reduced: Bool { forced || preference == .reduced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Set by the --reduce-motion proof flag, because the system setting cannot be switched from a script.
    nonisolated(unsafe) static var forced = false
}
