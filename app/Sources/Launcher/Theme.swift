import AppKit
import CCore

struct ThemeColors: Decodable, Sendable {
    let background, pane, text, secondary, accent, border: String
}

struct Theme: Decodable, Sendable {
    let name: String
    let font_family: String
    let font_size: Double
    let corner_radius: Double
    let opacity: Double
    let material: String
    let colors: ThemeColors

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

struct ThemeInfo: Decodable, Sendable {
    let id: String
    let name: String
}

private struct Resolved: Decodable {
    let id: String
    let theme: Theme
    let warning: String?
}

/// Chosen theme id lives in `theme.txt`; theme files live in `themes/` beside it.
final class ThemeStore: @unchecked Sendable {
    private let dir: String
    private var choiceFile: String { dir + "/theme.txt" }
    var themesDir: String { dir + "/themes" }

    init(dataDir: String) { dir = dataDir }

    var choice: String {
        (try? String(contentsOfFile: choiceFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "dark"
    }

    func setChoice(_ id: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? id.write(toFile: choiceFile, atomically: true, encoding: .utf8)
    }

    func list() -> [ThemeInfo] {
        guard let p = lc_theme_list(themesDir) else { return [] }
        defer { lc_free(p) }
        return (try? JSONDecoder().decode([ThemeInfo].self, from: Data(String(cString: p).utf8))) ?? []
    }

    /// An unusable theme comes back as the default with a warning to show.
    func load(_ id: String) -> (id: String, theme: Theme, warning: String?) {
        let p = lc_theme_resolve(id, themesDir)!
        defer { lc_free(p) }
        let r = try! JSONDecoder().decode(Resolved.self, from: Data(String(cString: p).utf8))
        return (r.id, r.theme, r.warning)
    }
}
