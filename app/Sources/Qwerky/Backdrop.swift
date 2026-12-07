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

    /// The panel with Liquid Glass: the tray, the list, the preview and the shortcut sheet are their own glass shapes over a clear panel, merged by one container.
    static func usesShapes(_ t: Theme) -> Bool { t.material == "glass" && !t.opaque && glassAvailable }

    /// How strongly a glass shape is tinted with the theme's background colour. Untinted glass takes its brightness from the window behind
    /// it: over a white window Liquid Dark's glass turned mid-grey (#848484) and its grey labels fell to 1.3:1, and even over a dark window
    /// they reached only 3.8:1, under the 4.5:1 Apple asks of small text. This tint keeps the glass near the theme's own colour over any
    /// window while its edges, highlights and a trace of what is behind still show; `--contrast-proof` measures the labels it carries.
    static let glassTint: CGFloat = 0.8
    /// A light theme's glass shapes also carry the theme's background colour as a fill under their content. Tint lifts a dark theme's glass to
    /// its own colour over a white window, but over a dark window a light theme's glass darkens however strongly it is tinted: Daylight's
    /// read #BEBECA at the 0.8 tint and #C5C6D4 at full tint, its grey labels 2.7 to 3.0:1. The fill brings it to #EDEDF0 there and changes
    /// nothing over a light window, where the glass already reads that colour; the glass's edges still show.
    static let lightFill: CGFloat = 0.85
    /// A dark theme's glass shapes carry a thinner fill of the same kind. macOS draws the same glass lighter in some window sizes and layouts:
    /// over a white window Liquid Dark's read #38383D in most, but #45464A with two result rows (a window 340 pt high), #47474B in a window
    /// 336 pt high or as a lone shape, and its grey labels fell to 4.2:1 there. The fill keeps that lighter glass at #3C3D41 (4.9:1) and
    /// brings the usual one to #323236; over a dark window the glass reads #242429 instead of #27272B. `--contrast-proof` shows Search with
    /// every count of rows to catch it.
    static let darkFill: CGFloat = 0.25
    /// The same for the macOS 15 blur, which over a white window turns lighter than glass (#B0ADAD under Liquid Dark, its labels at 1.0:1):
    /// at the glass's 0.8 they reached only 4.0:1. `--contrast-proof --no-glass` measures it.
    static let blurTint: CGFloat = 0.9
    /// Clear glass, which a window that never becomes key needs (see `glassShape`), lets more of the window behind it show than regular glass.
    /// At the 0.8 tint Liquid Dark's notice read #48484B over a white window and #19191C over a dark one, darker than the window itself,
    /// where regular glass at that tint read #38383D and #27272B. For a dark theme the clear glass takes this stronger tint and a faint white
    /// fill, which bring the notice to #434346 and #27272B; a light theme's clear glass is already near its panes with `lightFill`.
    static let clearTint: CGFloat = 0.9
    static let clearLift: CGFloat = 0.06

    /// A glass shape for the tray, the list or the notice, tinted with `t`'s background and filled with it (thinly for a dark theme, and for a dark
    /// theme's notice with a faint white instead); nil before macOS 26.
    /// `key` is false in a window that never becomes key, such as the notice after Enter. Regular glass there draws its inactive look whatever
    /// its tint: pale grey over a light window (Liquid Dark's white text on it at 1.6:1), with no shadow, and rimmed by a dark line over a dark
    /// window. Clear glass keeps the tint and draws there much as regular glass does in a key window, without that rim.
    static func glassShape(radius: CGFloat, theme t: Theme, key: Bool = true) -> NSView? {
        if #available(macOS 26, *) {
            let g = ShapeGlass()
            g.style = key ? .regular : .clear
            g.cornerRadius = radius
            g.tintColor = Theme.color(t.colors.background).withAlphaComponent(key || !t.isDark ? glassTint : clearTint)
            if !t.isDark { g.fill = Theme.color(t.colors.background).withAlphaComponent(lightFill) }
            else if !key { g.fill = NSColor.white.withAlphaComponent(clearLift) }
            else { g.fill = Theme.color(t.colors.background).withAlphaComponent(darkFill) }
            return g
        }
        return nil
    }

    /// Lets go of a glass shape's content before the shape is dropped; otherwise the content stays tied to the dropped shape and never shows again.
    /// The content is often reused by the next theme's shape or drawn without glass, so it gives back the fill its shape painted on it.
    static func release(_ glass: NSView?) {
        if #available(macOS 26, *) {
            if let g = glass as? ShapeGlass, g.fill != nil, let body = g.contentView {
                body.layer?.backgroundColor = nil
                body.layer?.cornerRadius = 0
            }
            (glass as? NSGlassEffectView)?.contentView = nil
            (glass as? NSGlassEffectContainerView)?.contentView = nil
        }
        glass?.removeFromSuperview()
    }

    /// Puts `body` inside a glass shape so its text and icons draw on the glass, not behind it, over the shape's fill when it has one.
    static func fill(_ glass: NSView, with body: NSView) {
        if #available(macOS 26, *), let g = glass as? NSGlassEffectView {
            g.contentView = body
            if let c = (g as? ShapeGlass)?.fill {
                body.wantsLayer = true
                body.layer?.backgroundColor = c.cgColor
                body.layer?.cornerRadius = g.cornerRadius
            }
        }
    }

    /// Clear space kept around the surfaces inside the window: a surface draws a soft shadow of its own, and a window
    /// edge closer than that shadow cuts it off in a straight line. Every theme has it: separate surfaces on a clear window under a window
    /// shadow would be traced by a dark outline, so no window draws a shadow and each solid or blur surface casts its own.
    static let glassMargin: CGFloat = 28
    private(set) var margin: CGFloat = 0
    let content = NSView()
    private var backing: NSView?
    var glassFrame: NSRect { backing?.frame ?? bounds }
    private var pins: [NSLayoutConstraint] = []

    /// Fills `host` with `inner` by constraints, which stay right when the host was never laid out; a frame copied from a view that has not been laid out is zero.
    static func pin(_ inner: NSView, to host: NSView) -> [NSLayoutConstraint] {
        inner.translatesAutoresizingMaskIntoConstraints = false
        let c = [inner.topAnchor.constraint(equalTo: host.topAnchor), inner.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                 inner.leadingAnchor.constraint(equalTo: host.leadingAnchor), inner.trailingAnchor.constraint(equalTo: host.trailingAnchor)]
        NSLayoutConstraint.activate(c)
        return c
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        content.autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The clear margin around the drawn panel, inside which each surface casts its own shadow.
    static func margin(for t: Theme) -> CGFloat { glassMargin }

    /// The face draws no surface of its own: its owner puts a tray and a list into `content`, each a surface made by `surface(radius:theme:)`.
    /// A glass theme's container merges surfaces closer than 12 pt, which is how the list joins the tray; the canvas's GlassEffectContainer uses 12.
    func configure(_ t: Theme) {
        Self.release(backing)
        content.removeFromSuperview()
        NSLayoutConstraint.deactivate(pins)
        pins = []
        content.translatesAutoresizingMaskIntoConstraints = true
        margin = Self.margin(for: t)
        wantsLayer = true
        layer?.cornerRadius = 0
        layer?.masksToBounds = false
        layer?.backgroundColor = nil
        let view: NSView
        if Self.usesShapes(t), #available(macOS 26, *) {
            let c = NSGlassEffectContainerView()
            c.spacing = 12
            c.contentView = content
            view = c
        } else {
            view = NSView()
            view.addSubview(content)
        }
        view.frame = bounds.insetBy(dx: margin, dy: margin)
        view.autoresizingMask = [.width, .height]
        content.frame = view.bounds
        addSubview(view)
        if content.superview === view { pins = Self.pin(content, to: view) }
        backing = view
    }

    /// A surface for the tray, the list, the preview or the shortcut sheet: Liquid Glass shape, the macOS 15 blur under the theme's tint, or the
    /// theme's own colour. Put what it shows in `body`; give `host` to `release` to take it away.
    static func surface(radius: CGFloat, theme t: Theme, shadow: Float = 0.35) -> (host: NSView, body: NSView) {
        let body = NSView()
        if usesShapes(t), let g = glassShape(radius: radius, theme: t) {
            g.translatesAutoresizingMaskIntoConstraints = false
            fill(g, with: body)
            return (g, body)
        }
        let host = SurfaceView(radius: radius, shadow: shadow)
        if t.material == "glass" && !t.opaque {
            let v = NSVisualEffectView()
            v.material = .hudWindow
            v.blendingMode = .behindWindow
            v.state = .active
            v.maskImage = roundedMask(radius)
            let tint = NSView()
            tint.wantsLayer = true
            tint.layer?.cornerRadius = radius
            tint.layer?.cornerCurve = .continuous
            tint.layer?.backgroundColor = Theme.color(t.colors.background).withAlphaComponent(blurTint).cgColor
            v.addSubview(tint)
            _ = pin(tint, to: v)
            host.addSubview(v)
            _ = pin(v, to: host)
        } else if t.opaque {
            host.layer?.backgroundColor = Theme.color(t.colors.background).withAlphaComponent(0.96).cgColor
        } else {
            host.layer?.backgroundColor = t.background.cgColor
        }
        host.translatesAutoresizingMaskIntoConstraints = false
        // The corners are cut on the content too: the surface itself does not clip, because it casts a shadow.
        body.wantsLayer = true
        body.layer?.cornerRadius = radius
        body.layer?.cornerCurve = .continuous
        body.layer?.masksToBounds = true
        host.addSubview(body)
        _ = pin(body, to: host)
        return (host, body)
    }

    /// A stretchable rounded rectangle for an effect view's `maskImage`: the system blur takes its shape from it.
    private static func roundedMask(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    /// Where the open and close scales pivot, in this view's coordinates: the tray's centre, so the tray grows where it will rest while the
    /// window keeps its full frame. Nil pivots about the face's centre.
    var pivot: CGPoint?

    /// The transform that scales the panel face to `s` about the pivot; a transform acts about the layer's anchor point, so the shift keeps the pivot fixed wherever that is.
    private func pivotScale(_ s: CGFloat) -> CATransform3D {
        let c = pivot ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let p = layer.map { CGPoint(x: $0.anchorPoint.x * bounds.width, y: $0.anchorPoint.y * bounds.height) } ?? c
        let t = CATransform3DMakeTranslation((1 - s) * (c.x - p.x), (1 - s) * (c.y - p.y), 0)
        return CATransform3DScale(t, s, s, 1)
    }

    /// Scales the whole panel face from `start` to full size with the canvas's spring (one overshoot, 340 ms) while the window keeps its full frame.
    func scaleIn(from start: CGFloat, duration: CFTimeInterval, curve: CAMediaTimingFunction = Shell.springCurve) {
        guard let layer else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: pivotScale(start))
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = duration
        a.timingFunction = curve
        layer.add(a, forKey: "scaleIn")
    }

    /// Shrinks the panel face from full size to `end`. The model value moves too, so the face stays shrunk until `resetScale`.
    func scaleOut(to end: CGFloat, duration: CFTimeInterval) {
        guard let layer else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.toValue = NSValue(caTransform3D: pivotScale(end))
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.transform = pivotScale(end)
        layer.add(a, forKey: "scaleOut")
    }

    /// A light blur that grows over the close. The face's layer takes a Core Image blur; it is dropped again by `clearBlur`.
    func blurOut(radius: Double, duration: CFTimeInterval) {
        guard let layer, let f = CIFilter(name: "CIGaussianBlur") else { return }
        layerUsesCoreImageFilters = true
        f.name = "closeBlur"
        f.setValue(0, forKey: kCIInputRadiusKey)
        layer.filters = [f]
        let a = CABasicAnimation(keyPath: "filters.closeBlur.inputRadius")
        a.fromValue = 0
        a.toValue = radius
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        layer.add(a, forKey: "closeBlur")
    }

    func clearBlur() {
        layer?.removeAnimation(forKey: "closeBlur")
        layer?.filters = nil
        layerUsesCoreImageFilters = false
    }

    /// Puts the face back to full size and drops a running shrink; a panel shown again, or one just hidden, must not stay small.
    func resetScale() {
        guard let layer else { return }
        layer.removeAnimation(forKey: "scaleOut")
        layer.removeAnimation(forKey: "scaleIn")
        layer.transform = CATransform3DIdentity
    }
}

/// A tray's, list's or notice's glass shape, with the fill a light theme draws under its content (see `Backdrop.lightFill`).
@available(macOS 26, *)
private final class ShapeGlass: NSGlassEffectView {
    var fill: NSColor?
}


/// A solid or blurred surface with its rounded corners and its own soft shadow. The shadow is a path, not the layer's picture, because the
/// blur's corners come from a mask image the layer does not know.
final class SurfaceView: NSView {
    private let radius: CGFloat
    init(radius: CGFloat, shadow: Float) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = shadow
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -4)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        // CoreGraphics rejects a rounded rectangle smaller than its corners, as a list is while it grows from nothing.
        guard bounds.width > 0, bounds.height > 0 else { layer?.shadowPath = nil; return }
        let r = min(radius, bounds.width / 2, bounds.height / 2)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
    }
}
