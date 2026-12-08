#if PROOFS
import AppKit

extension AppDelegate {
    /// Captures the branded surfaces for review: About, its Licenses sheet (on the GPL, on the library notices, and scrolled to Luau's notice) and Appearance in a dark and a light window, the menu bar glyph on dark and light bars,
    /// and the panel in the Qwerky theme. Over a scratch data folder; writes only into `dir`.
    func runBrandProof(dir: String) {
        Task { @MainActor in
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                settings.show(.about); await wait(1.0)
                settings.captureScreen(to: "\(dir)/about-\(name).png")
                settings.debugClick("Licenses"); await wait(0.8)
                settings.captureScreen(to: "\(dir)/licenses-\(name).png")
                settings.debugPickSheetSegment("Libraries"); await wait(0.4)
                settings.captureScreen(to: "\(dir)/licenses-libraries-\(name).png")
                // From the rule above Luau's entry: the rule is a full 80 columns, the widest line, to show beside the scroller.
                settings.debugScrollSheet(to: String(repeating: "─", count: 80) + "\nLuau ("); await wait(0.4)
                settings.captureScreen(to: "\(dir)/licenses-luau-\(name).png")
                settings.debugClick("OK"); await wait(0.4)
                settings.show(.appearance); await wait(0.8)
                settings.captureScreen(to: "\(dir)/appearance-\(name).png")
                settings.debugPick("qwerky"); await wait(0.8)
                settings.captureScreen(to: "\(dir)/appearance-qwerky-\(name).png")
                settings.debugPick("liquid"); await wait(0.5)

                let glyph = Brand.menuBarImage(size: 16)
                let scale: CGFloat = 8
                let size = NSSize(width: 40 * scale, height: 24 * scale)
                let bar = NSImage(size: size, flipped: false) { rect in
                    (name == "dark" ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill(); rect.fill()
                    let tint = name == "dark" ? NSColor.white : NSColor.black
                    let tinted = NSImage(size: glyph.size, flipped: false) { r in
                        glyph.draw(in: r); tint.set(); r.fill(using: .sourceAtop); return true
                    }
                    tinted.draw(in: NSRect(x: 12 * scale, y: 4 * scale, width: 16 * scale, height: 16 * scale))
                    return true
                }
                if let tiff = bar.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(dir)/menubar-\(name).png"))
                }
            }
            NSApp.appearance = nil
            settings.debugClose()
            panel.apply(themes.load("qwerky").theme)
            panel.staysOpen = true
            panel.toggle(); await wait(0.5)
            for c in "saf" { panel.debugKey(String(c), code: 0); await wait(0.06) }
            await wait(1.2)
            panel.captureScreen(to: "\(dir)/panel-qwerky.png")
            exit(0)
        }
    }
}
#endif
