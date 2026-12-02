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

    let content = NSView()
    private var backing: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        content.autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ t: Theme) {
        backing?.removeFromSuperview()
        content.removeFromSuperview()
        let radius = CGFloat(t.corner_radius)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.backgroundColor = nil
        let view: NSView
        if t.material == "glass" {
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
}
