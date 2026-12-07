import AppKit
import CCore

struct ThemeColors: Sendable {
    let background, pane, text, secondary, accent, border: String
}

struct Theme: Sendable {
    let name: String
    let font_family: String
    let font_size: Double
    let corner_radius: Double
    let opacity: Double
    let material: String
    let colors: ThemeColors
    /// Set by Appearance > Material = Solid on glass themes: renders opaque surfaces while preserving glass mode colors and radii.
    var opaque: Bool = false

    func font(_ delta: CGFloat = 0, weight: NSFont.Weight = .regular) -> NSFont {
        let size = CGFloat(font_size) + delta
        if font_family != "system", let f = NSFont(name: font_family, size: size) { return f }
        return .systemFont(ofSize: size, weight: weight)
    }

    var background: NSColor { Theme.color(colors.background).withAlphaComponent(CGFloat(opacity) * Theme.color(colors.background).alphaComponent) }
    var pane: NSColor { Theme.color(colors.pane) }
    var text: NSColor { Theme.color(colors.text) }
    var secondary: NSColor { Theme.color(colors.secondary) }
    var accent: NSColor { Theme.color(colors.accent) }
    var border: NSColor { Theme.color(colors.border) }
    var isDark: Bool { Theme.color(colors.background).usingColorSpace(.sRGB).map { 0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent < 0.5 } ?? true }

    /// Fill and foreground colours for a selected row, chosen from the theme's palette so both the title and secondary text stay readable (>= 4.5:1)
    /// against the highlight over dark and light windows. `inverts` is true when `text` blends into the unselected panel background (reverse video).
    struct SelectionStyle: Sendable {
        let fill: NSColor
        let text: NSColor
        let secondary: NSColor
        let inverts: Bool
    }

    var selection: SelectionStyle {
        typealias RGB = (r: Double, g: Double, b: Double)
        func rgb(_ c: NSColor) -> (RGB, Double) {
            let s = c.usingColorSpace(.sRGB) ?? c
            return ((Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent)), Double(s.alphaComponent))
        }
        func blend(_ fg: RGB, over bg: RGB, alpha a: Double) -> RGB {
            (fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a))
        }
        func luminance(_ c: RGB) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        func contrast(_ a: RGB, _ b: RGB) -> Double {
            let la = luminance(a), lb = luminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        func color(_ c: RGB, alpha: Double = 1) -> NSColor {
            NSColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: CGFloat(alpha))
        }

        let (bg, bgAlpha) = rgb(Theme.color(colors.background))
        let (textRGB, _) = rgb(Theme.color(colors.text))
        let (acc, _) = rgb(Theme.color(colors.accent))
        let darkBack: RGB = (0.118, 0.118, 0.118), lightBack: RGB = (1, 1, 1)

        // Approximate list surfaces over a dark and a white window. Dark glass brightens translucent fills slightly over white windows,
        // so its upper estimate leaves room for the glass compositing lift measured on Liquid Dark.
        let surfaces: [RGB]
        if material == "glass" {
            surfaces = isDark ? [blend(bg, over: darkBack, alpha: 0.80), blend(bg, over: lightBack, alpha: 0.85)]
                              : [blend(bg, over: darkBack, alpha: 0.94), blend(bg, over: lightBack, alpha: 0.94)]
        } else {
            let eff = opacity * bgAlpha
            surfaces = [blend(bg, over: darkBack, alpha: eff), blend(bg, over: lightBack, alpha: eff)]
        }

        func worst(_ ink: RGB, on hi: [RGB], alpha a: Double = 1) -> Double {
            hi.map { contrast(blend(ink, over: $0, alpha: a), $0) }.min() ?? 1
        }
        // Softest secondary alpha that clears 5.3:1 in sRGB, leaving margin for antialiased small glyphs and Display P3 compositing to stay >= 4.5:1.
        func make(fill: RGB, fillAlpha: Double, ink: RGB, hi: [RGB]) -> SelectionStyle {
            let secAlpha = [0.82, 0.88, 0.92, 0.96, 1.0].first { worst(ink, on: hi, alpha: $0) >= 5.3 } ?? 1.0
            let inverts = (surfaces.map { contrast(ink, $0) }.min() ?? 21) < 3.0
            return SelectionStyle(fill: color(fill, alpha: fillAlpha), text: color(ink), secondary: color(ink, alpha: secAlpha), inverts: inverts)
        }

        // 1. Default 0.55 accent tint with the theme's text ink (keeps Liquid Dark and Daylight's native selection fill).
        let hi55 = surfaces.map { blend(acc, over: $0, alpha: 0.55) }
        if worst(textRGB, on: hi55) >= 5.8 { return make(fill: acc, fillAlpha: 0.55, ink: textRGB, hi: hi55) }

        // 2. Reverse-video: opaque accent with the theme's background ink when bright or dark enough (e.g. dark phosphor text on Retro Phosphor amber).
        let hi100 = [acc]
        if worst(bg, on: hi100) >= 7.0 { return make(fill: acc, fillAlpha: 1, ink: bg, hi: hi100) }

        // 3. Softer accent tint keeping the theme's text ink (e.g. Quicksilver Classic's cool blue).
        for a in [0.45, 0.40, 0.35, 0.30, 0.25, 0.20] {
            let hi = surfaces.map { blend(acc, over: $0, alpha: a) }
            if worst(textRGB, on: hi) >= 5.8 { return make(fill: acc, fillAlpha: a, ink: textRGB, hi: hi) }
        }

        // 4. Fallback for extreme custom themes: opaque accent with white or black, pushing out of the mid-luminance dead zone if needed.
        let white: RGB = (1, 1, 1), black: RGB = (0, 0, 0)
        for ink in [white, black] where worst(ink, on: hi100) >= 5.5 {
            return make(fill: acc, fillAlpha: 1, ink: ink, hi: hi100)
        }
        let anchor = isDark ? black : white
        let ink = isDark ? white : black
        for step in 1...10 {
            let shifted = blend(anchor, over: acc, alpha: Double(step) * 0.1)
            if contrast(ink, shifted) >= 6.0 { return make(fill: shifted, fillAlpha: 1, ink: ink, hi: [shifted]) }
        }
        return make(fill: anchor, fillAlpha: 1, ink: ink, hi: [anchor])
    }

    /// The core has already validated the format ("#RRGGBB" or "#RRGGBBAA").
    static func color(_ hex: String) -> NSColor {
        let h = hex.dropFirst()
        let v = UInt64(h, radix: 16) ?? 0
        if h.count == 8 {
            return NSColor(srgbRed: CGFloat((v >> 24) & 255) / 255, green: CGFloat((v >> 16) & 255) / 255, blue: CGFloat((v >> 8) & 255) / 255, alpha: CGFloat(v & 255) / 255)
        }
        return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}

typealias ThemeInfo = Wire.ThemeInfo

extension ThemeColors {
    init(_ w: Wire.Colors) {
        self.init(background: w.background, pane: w.pane, text: w.text, secondary: w.secondary, accent: w.accent, border: w.border)
    }
}

extension Theme {
    init(_ w: Wire.Theme) {
        self.init(name: w.name, font_family: w.fontFamily, font_size: w.fontSize, corner_radius: w.cornerRadius, opacity: w.opacity, material: w.material, colors: ThemeColors(w.colors))
    }

    /// Used only when the core returns no theme at all (it panicked and was caught), so the panel still draws. Matches the built-in Liquid dark colours.
    static let fallback = Theme(
        name: "Liquid", font_family: "system", font_size: 13, corner_radius: 22, opacity: 0.85, material: "glass",
        colors: ThemeColors(background: "#1E1E22", pane: "#FFFFFF0D", text: "#FFFFFF", secondary: "#AEAEB6", accent: "#0A84FF", border: "#FFFFFF1F")
    )
}

/// Chosen theme id lives in `theme.txt`; theme files live in `themes/` beside it.
final class ThemeStore: @unchecked Sendable {
    private let dir: String
    private var choiceFile: String { dir + "/theme.txt" }
    var themesDir: String { dir + "/themes" }

    init(dataDir: String) { dir = dataDir }

    var choice: String {
        (try? String(contentsOfFile: choiceFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "liquid"
    }

    func setChoice(_ id: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? id.write(toFile: choiceFile, atomically: true, encoding: .utf8)
    }

    func list() -> [ThemeInfo] {
        CoreBoundary.decode(CoreBoundary.run { lc_theme_list(themesDir) }, as: [ThemeInfo].self) ?? []
    }

    /// An unusable theme comes back as the default with a warning to show.
    func load(_ id: String) -> (id: String, theme: Theme, warning: String?) {
        guard let r = CoreBoundary.decode(CoreBoundary.run { lc_theme_resolve(id, themesDir) }, as: Wire.Resolved.self) else {
            return ("liquid", .fallback, "Theme \"\(id)\" could not be loaded. Using the default.")
        }
        return (r.id, Theme(r.theme), r.warning)
    }

    /// Resolves `id` with the Appearance (Auto/Light/Dark for Liquid) and Material (Glass/Solid for glass themes) settings applied.
    @MainActor
    func effective(_ id: String, appearance: AppearanceChoice, material: MaterialChoice) -> (id: String, theme: Theme, warning: String?) {
        let r = load(id)
        var t = r.theme
        if r.id == "liquid" {
            let useLight: Bool
            switch appearance {
            case .light: useLight = true
            case .dark: useLight = false
            case .auto: useLight = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua
            }
            if useLight {
                let day = load("daylight").theme
                t = Theme(name: t.name, font_family: t.font_family, font_size: t.font_size, corner_radius: t.corner_radius, opacity: day.opacity, material: t.material, colors: day.colors)
            }
        }
        if material == .solid && t.material == "glass" {
            t.opaque = true
        }
        return (r.id, t, r.warning)
    }
}
