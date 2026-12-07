import AppKit
import QuartzCore

/// Qwerky's brand marks drawn as vectors: the menu bar glyph and the q-w-e-r-k-y keycap logotype shown in Settings > About.
/// The letters are Space Grotesk Bold outlines (1000 units per em, centred on each letter), so the app ships no font file.
enum Brand {
    /// Glyph outlines: M, L, Q and C commands with absolute points, separated by "|", centred on (0, 0), y up.
    static let outlines: [Character: String] = [
        "q": "M135,-355|L135,-98|L117,-98|Q101,-124,66,-146|Q31,-169,-37,-169|Q-97,-169,-148,-140|Q-199,-110,-230,-53|Q-261,4,-261,85|L-261,101|Q-261,182,-230,239|Q-199,296,-148,326|Q-96,355,-37,355|Q31,355,66,332|Q102,310,119,281|L137,281|L137,341|L261,341|L261,-355|Z|M1,-59|Q60,-59,98,-22|Q137,16,137,88|L137,98|Q137,170,98,208|Q59,245,1,245|Q-57,245,-96,208|Q-135,170,-135,98|L-135,88|Q-135,16,-96,-22|Q-57,-59,1,-59|Z",
        "w": "M-282,-248|L-352,248|L-227,248|L-183,-163|L-165,-163|L-101,248|L101,248|L165,-163|L183,-163|L227,248|L352,248|L282,-248|L73,-248|L9,163|L-9,163|L-73,-248|Z",
        "e": "M6,-262|Q-68,-262,-125,-230|Q-182,-199,-213,-142|Q-244,-84,-244,-6|L-244,6|Q-244,84,-214,142|Q-182,199,-126,230|Q-70,262,4,262|Q76,262,130,230|Q184,197,214,140|Q244,82,244,6|L244,-37|L-116,-37|Q-114,-88,-78,-120|Q-42,-152,10,-152|Q62,-152,88,-129|Q112,-106,126,-78|L228,-132|Q214,-158,188,-188|Q162,-219,118,-240|Q74,-262,6,-262|Z|M-116,57|L116,57|Q112,100,82,126|Q52,152,2,152|Q-48,152,-78,126|Q-108,100,-116,57|Z",
        "r": "M-149,-249|L-149,247|L-25,247|L-25,191|L-7,191|Q4,221,30,235|Q55,249,89,249|L149,249|L149,137|L87,137|Q39,137,8,112|Q-23,86,-23,33|L-23,-249|Z",
        "k": "M-240,-350|L-240,350|L-114,350|L-114,-37|L-96,-37|L68,146|L232,146|L3,-94|L240,-350|L78,-350|L-96,-153|L-114,-153|L-114,-350|Z",
        "y": "M-182,-348|L-182,-238|L88,-238|Q116,-238,116,-208|L116,-83|L98,-83|Q86,-108,53,-132|Q20,-156,-47,-156|Q-105,-156,-148,-130|Q-192,-103,-216,-56|Q-240,-9,-240,52|L-240,348|L-114,348|L-114,62|Q-114,6,-86,-22|Q-59,-50,-8,-50|Q50,-50,82,-12|Q114,27,114,96|L114,348|L240,348|L240,-236|Q240,-287,210,-318|Q180,-348,130,-348|Z",
    ]

    static func path(for letter: Character) -> CGPath {
        let out = CGMutablePath()
        for part in (outlines[letter] ?? "").split(separator: "|") {
            let cmd = part.first!
            let n = part.dropFirst().split(separator: ",").compactMap { Double($0) }
            let p = stride(from: 0, to: n.count - 1, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
            switch cmd {
            case "M": out.move(to: p[0])
            case "L": out.addLine(to: p[0])
            case "Q": out.addQuadCurve(to: p[1], control: p[0])
            case "C": out.addCurve(to: p[2], control1: p[0], control2: p[1])
            default: out.closeSubpath()
            }
        }
        return out
    }

    /// The menu bar glyph: a keycap turned 8 degrees with a magnifier inside. A template image, so the system tints it for light, dark and highlighted bars.
    static func menuBarImage(size: CGFloat = 16) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let s = rect.width / 16
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: 8 * .pi / 180)
            ctx.scaleBy(x: s, y: s)
            NSColor.black.setStroke()
            let key = NSBezierPath(roundedRect: NSRect(x: -6.4, y: -6.4, width: 12.8, height: 12.8), xRadius: 3.4, yRadius: 3.4)
            key.lineWidth = 1.4
            key.stroke()
            let lens = NSBezierPath(ovalIn: NSRect(x: -3.6, y: -2.6, width: 5.6, height: 5.6))
            lens.lineWidth = 1.3
            lens.stroke()
            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: 1.6, y: -2.2))
            handle.line(to: NSPoint(x: 3.8, y: -4.4))
            handle.lineWidth = 1.4
            handle.lineCapStyle = .round
            handle.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Qwerky"
        return image
    }
}

/// The six keycaps q-w-e-r-k-y with the k in Esc red and turned -8 degrees. One accessibility element labelled "Qwerky".
final class QwerkyLogotypeView: NSView {
    static let keySize: CGFloat = 40
    static let gap: CGFloat = 6
    private let pad: CGFloat = 6
    private var keys: [KeyView] = []

    override var intrinsicContentSize: NSSize {
        NSSize(width: 6 * Self.keySize + 5 * Self.gap + 2 * pad, height: Self.keySize + 2 * pad + 4)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (i, ch) in "qwerky".enumerated() {
            let k = KeyView(letter: ch)
            k.frame = NSRect(x: pad + CGFloat(i) * (Self.keySize + Self.gap) - 3, y: 0, width: Self.keySize + 6, height: intrinsicContentSize.height)
            addSubview(k)
            keys.append(k)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Qwerky")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func isAccessibilityElement() -> Bool { true }

    /// The keys sink in turn, q first, 30 ms apart, as if the name were being typed. Nothing moves with Reduce Motion or Animations Off.
    func typeIn() {
        if Motion.off || Motion.reduced { return }
        for (i, k) in keys.enumerated() {
            guard let layer = k.layer else { continue }
            let a = CABasicAnimation(keyPath: "transform.translation.y")
            a.fromValue = 0
            a.toValue = -3
            a.duration = 0.09
            a.autoreverses = true
            a.beginTime = CACurrentMediaTime() + 0.03 * Double(i)
            a.fillMode = .backwards
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(a, forKey: "press")
        }
    }

    private final class KeyView: NSView {
        let letter: Character
        init(letter: Character) { self.letter = letter; super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let red = letter == "k"
            let top = red ? NSColor(srgbRed: 0.941, green: 0.353, blue: 0.294, alpha: 1) : dark ? NSColor(srgbRed: 0.227, green: 0.235, blue: 0.259, alpha: 1) : NSColor(srgbRed: 0.925, green: 0.898, blue: 0.835, alpha: 1)
            let base = red ? NSColor(srgbRed: 0.702, green: 0.180, blue: 0.145, alpha: 1) : dark ? NSColor(srgbRed: 0.125, green: 0.133, blue: 0.149, alpha: 1) : NSColor(srgbRed: 0.784, green: 0.745, blue: 0.659, alpha: 1)
            let ink = red ? NSColor.white : dark ? NSColor(srgbRed: 0.949, green: 0.933, blue: 0.902, alpha: 1) : NSColor(srgbRed: 0.102, green: 0.102, blue: 0.102, alpha: 1)
            let ctx = NSGraphicsContext.current!.cgContext
            let s = QwerkyLogotypeView.keySize
            let c = CGPoint(x: bounds.midX, y: bounds.midY + 2)
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            if red { ctx.rotate(by: 8 * .pi / 180) }
            let r = s * 0.22
            let face = CGRect(x: -s / 2, y: -s / 2 + 2, width: s, height: s)
            base.setFill()
            NSBezierPath(roundedRect: face.offsetBy(dx: 0, dy: -3), xRadius: r, yRadius: r).fill()
            top.setFill()
            NSBezierPath(roundedRect: face, xRadius: r, yRadius: r).fill()
            let g = Brand.path(for: letter)
            let scale = s * 0.62 / 1000
            var t = CGAffineTransform(translationX: face.midX, y: face.midY).scaledBy(x: scale, y: scale)
            if let placed = g.copy(using: &t) {
                ctx.addPath(placed)
                ctx.setFillColor(ink.cgColor)
                ctx.fillPath()
            }
            ctx.restoreGState()
        }
    }
}
