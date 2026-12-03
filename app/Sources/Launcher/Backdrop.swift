import AppKit

/// The panel's background: Liquid Glass on macOS 26 and newer, a visual-effect view on macOS 15, or the plain theme colour.
/// Everything the panel draws lives in `content`, which is re-parented when the material changes.
@MainActor
final class Backdrop: NSView {
    /// `--no-glass` exercises the macOS 15 path on a newer system.
    static let glassAvailable: Bool = {
        if CommandLine.arguments.contains("--no-glass") { return false }
        if #available(macOS 26, *) { return true }
        return false
    }()

    /// The panel with Liquid Glass: each pane and the list are their own glass shapes over a clear panel, merged by one container.
    static func usesShapes(_ t: Theme) -> Bool { t.material == "glass" && glassAvailable }

    /// A glass shape for a pane or the list; nil before macOS 26.
    static func glassShape(radius: CGFloat) -> NSView? {
        if #available(macOS 26, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = radius
            return g
        }
        return nil
    }

    /// Puts `body` inside a glass shape so its text and icons draw on the glass, not behind it.
    static func fill(_ glass: NSView, with body: NSView) {
        if #available(macOS 26, *), let g = glass as? NSGlassEffectView { g.contentView = body }
    }

    let content = NSView()
    private var backing: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        content.autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `shapes`: the panel draws no glass of its own because its panes and list are glass shapes (see `usesShapes`).
    func configure(_ t: Theme, shapes: Bool = false) {
        backing?.removeFromSuperview()
        content.removeFromSuperview()
        let radius = CGFloat(t.corner_radius)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.backgroundColor = nil
        let view: NSView
        if shapes, Self.usesShapes(t), #available(macOS 26, *) {
            layer?.masksToBounds = false
            let c = NSGlassEffectContainerView()
            c.spacing = 8
            c.contentView = content
            view = c
        } else if t.material == "glass" {
            if #available(macOS 26, *), Self.glassAvailable {
                let g = NSGlassEffectView()
                g.cornerRadius = radius
                g.tintColor = Theme.color(t.colors.background).withAlphaComponent(0.25)
                g.contentView = content
                view = g
            } else {
                let v = NSVisualEffectView()
                v.material = .hudWindow
                v.blendingMode = .behindWindow
                v.state = .active
                v.addSubview(content)
                view = v
            }
        } else {
            view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = t.background.cgColor
            view.addSubview(content)
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        content.frame = view.bounds
        addSubview(view)
        backing = view
    }

    /// Scales the whole panel face from `start` to full size about its centre while the window keeps its full frame.
    func scaleIn(from start: CGFloat, duration: CFTimeInterval) {
        guard let layer else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let p = CGPoint(x: layer.anchorPoint.x * bounds.width, y: layer.anchorPoint.y * bounds.height)
        // A transform acts about the layer's anchor point, so the shift keeps the centre fixed wherever that is.
        var t = CATransform3DMakeTranslation((1 - start) * (c.x - p.x), (1 - start) * (c.y - p.y), 0)
        t = CATransform3DScale(t, start, start, 1)
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: t)
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "scaleIn")
    }
}
