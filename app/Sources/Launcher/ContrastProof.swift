import AppKit

/// A capture of part of the screen, read back as sRGB pixels; row 0 is the top.
private struct Capture {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init?(path: String) {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let data = ctx.data else { return nil }
        width = img.width; height = img.height
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: img.width * img.height * 4))
    }

    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// WCAG relative luminance of an sRGB pixel.
    static func luminance(_ c: (Int, Int, Int)) -> Double {
        func lin(_ v: Int) -> Double { let s = Double(v) / 255; return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
    }

    /// Contrast of the glyphs in `r` (pixels, top-left origin) against what is behind them: the surface is the median pixel, since a label's
    /// box is mostly surface; the glyph is the pixel furthest from it, a stem's core, which antialiasing leaves nearest the label's colour.
    func contrast(in r: CGRect) -> (ratio: Double, glyph: (Int, Int, Int), surface: (Int, Int, Int))? {
        let x0 = max(0, Int(r.minX.rounded(.down))), x1 = min(width, Int(r.maxX.rounded(.up)))
        let y0 = max(0, Int(r.minY.rounded(.down))), y1 = min(height, Int(r.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        var px: [(l: Double, c: (Int, Int, Int))] = []
        for y in y0..<y1 { for x in x0..<x1 { let c = rgb(x, y); px.append((Self.luminance(c), c)) } }
        let sorted = px.sorted { $0.l < $1.l }
        let surface = sorted[sorted.count / 2]
        guard let glyph = px.max(by: { abs($0.l - surface.l) < abs($1.l - surface.l) }) else { return nil }
        let hi = max(glyph.l, surface.l), lo = min(glyph.l, surface.l)
        return ((hi + 0.05) / (lo + 0.05), glyph.c, surface.c)
    }
}

extension AppDelegate {
    /// Labels a glass theme draws in its secondary colour must read over a light window as they do over a dark one: over a white window
    /// Liquid Dark's glass shapes once turned mid-grey and those labels nearly vanished, and over a dark window Daylight's did. The real panel
    /// is shown in every mode over a solid backdrop window, its region is captured from the screen at full resolution, and every label drawn
    /// in the theme's secondary colour, and the letters of the preview's keycaps, is measured from the capture. 4.5:1 is the least contrast
    /// Apple's Human Interface Guidelines ask of text under 18 points; `strict` themes must reach it, the others are printed for comparison.
    /// Labels on the selection highlight are printed apart: the highlight is its own surface. The empty field's placeholder is measured too,
    /// against a lower bar of its own that `strictPlaceholder` themes must reach.
    func runContrastProof(dir: String, themeIds: [String], strict: Set<String>, strictPlaceholder: Set<String>) {
        // A placeholder is faint by design: glass draws a dark theme's system placeholder at 2.3 to 2.5:1 over dark and light windows. One the
        // glass or the blur has swallowed falls well under 2:1, as the macOS 15 blur's did once tinted (1.1:1 over a white window). A light
        // theme's system placeholder is fainter by design, about 1.7:1 on Daylight's own near-white, so it is printed rather than held to it.
        let placeholderLeast = 2.0
        Task { @MainActor in
            var failed = 0
            @MainActor func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.3) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); await pause(0.04) }; await pause(0.5) }
            @MainActor func open(_ m: Mode, history on: Bool = true) async {
                history.enabled = on
                panel.hide(); await pause(0.2)
                panel.show(mode: m); await pause(0.4)
            }

            panel.staysOpen = true
            // A private clipboard and macOS's answer stood in for, so nothing real is read; three entries as a person would have them.
            history.pasteboard = NSPasteboard(name: NSPasteboard.Name("launcher-contrast-proof"))
            history.behavior = { .alwaysAllow }
            let start = Date()
            for (text, app, ago) in [("delta", "Terminal", 4000.0), ("https://example.com/launcher", "Safari", 900), ("Meeting notes: ship the clipboard history on Friday", "Notes", 120)] {
                history.now = { start.addingTimeInterval(-ago) }
                history.add(text, app: app)
            }
            history.now = { Date() }
            history.togglePin("Meeting notes: ship the clipboard history on Friday")

            let states: [(name: String, setUp: @MainActor () async -> Void)] = [
                ("search", { await open(.search); await type("saf") }),
                ("search-actions", { await open(.search); await type("saf"); await key("\t", 48) }),
                ("search-menu", { await open(.search); await type("saf"); await key("k", 40, .command) }),
                ("search-nothing", { await open(.search); await type("zqxj") }),
                ("text", { await open(.text) }),
                ("text-answer", { await open(.text); await type("100 usd to eur") }),
                ("leader", { await open(.leader) }),
                ("clipboard", { await open(.clipboard) }),
                ("clipboard-off", { await open(.clipboard, history: false) }),
                ("emoji", { await open(.emoji) }),
            ]
            let backdrops: [(name: String, color: NSColor)] = [("dark", NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1)), ("light", .white)]
            let backdrop = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            backdrop.isReleasedWhenClosed = false
            backdrop.ignoresMouseEvents = true
            backdrop.level = NSWindow.Level(rawValue: panel.panel.level.rawValue - 1)
            backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            for id in themeIds {
                panel.apply(themes.load(id).theme)
                let theme = panel.theme
                for b in backdrops {
                    backdrop.backgroundColor = b.color
                    for s in states {
                        await s.setUp()
                        // The glass draws what is behind it, so the backdrop covers the panel and well past its edges before the capture.
                        backdrop.setFrame(panel.panel.frame.insetBy(dx: -240, dy: -240), display: true)
                        backdrop.orderFront(nil)
                        await pause(0.8)
                        let path = "\(dir)/\(id)-\(b.name)-\(s.name).png"
                        let keyBefore = panel.panel.isKeyWindow
                        let othersBefore = otherLaunchers()
                        let coverBefore = coveringWindows(panel.panel.frame)
                        let captured = captureRegion(panel.panel.frame, to: path)
                        // The panel is measured as a person sees it while typing in it; another app taking the keyboard spoils the capture,
                        // and another Launcher opens its panel at the same place on the screen.
                        let others = othersBefore + otherLaunchers()
                        guard others.isEmpty else {
                            failed += 1
                            print("FAIL \(id) \(b.name) \(s.name): another Launcher (process \(Set(others).sorted())) was running and can draw its panel over this one"); fflush(stdout)
                            continue
                        }
                        // A system alert or another app's window above the panel would be measured in its place.
                        let cover = Set(coverBefore + coveringWindows(panel.panel.frame))
                        guard cover.isEmpty else {
                            failed += 1
                            print("FAIL \(id) \(b.name) \(s.name): a window of \(cover.sorted().joined(separator: ", ")) covers the panel"); fflush(stdout)
                            continue
                        }
                        guard keyBefore && panel.panel.isKeyWindow else {
                            failed += 1
                            print("FAIL \(id) \(b.name) \(s.name): another app took the keyboard from the panel during the capture"); fflush(stdout)
                            continue
                        }
                        guard let (shot, frame) = captured else {
                            failed += 1
                            print("FAIL \(id) \(b.name) \(s.name): the screen could not be captured"); fflush(stdout)
                            continue
                        }
                        let pick = panel.debugSelectionFrame
                        @MainActor func measure(_ text: String, _ rect: NSRect, least: Double, kind: String, held: Set<String>) {
                            let sr = panel.panel.convertToScreen(rect)
                            let k = CGFloat(shot.width) / frame.width
                            let r = CGRect(x: (sr.minX - frame.minX) * k, y: (frame.maxY - sr.maxY) * k, width: sr.width * k, height: sr.height * k)
                            guard let m = shot.contrast(in: r) else { return }
                            let onPick = pick.map { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? false
                            let pass = m.ratio >= least
                            let counts = held.contains(id) && !onPick
                            if counts && !pass { failed += 1 }
                            let tag = counts ? (pass ? "ok  " : "FAIL") : "info"
                            func hex(_ c: (Int, Int, Int)) -> String { String(format: "#%02X%02X%02X", c.0, c.1, c.2) }
                            print("\(tag) \(id) \(b.name) \(s.name): \(kind)“\(text.prefix(40))”\(onPick ? " (on the selection)" : "") \(String(format: "%.2f", m.ratio)):1, glyph \(hex(m.glyph)) on \(hex(m.surface))")
                            fflush(stdout)
                        }
                        let labels = panel.debugSecondaryLabels(theme)
                        if labels.isEmpty { print("info \(id) \(b.name) \(s.name): no label in the secondary colour") }
                        for l in labels { measure(l.text, l.rect, least: 4.5, kind: "", held: strict) }
                        if let p = panel.debugPlaceholder { measure(p.text, p.rect, least: placeholderLeast, kind: "placeholder ", held: strictPlaceholder) }
                    }
                }
            }
            backdrop.orderOut(nil)
            panel.hide()
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }

    /// Process numbers of other running copies of this program.
    private func otherLaunchers() -> [pid_t] {
        let me = ProcessInfo.processInfo.processIdentifier
        let name = Bundle.main.executableURL?.lastPathComponent ?? "Launcher"
        return NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != me && $0.executableURL?.lastPathComponent == name }.map(\.processIdentifier)
    }

    /// The apps whose on-screen windows lie above the panel and over `frame` (screen points).
    private func coveringWindows(_ frame: NSRect) -> [String] {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(panel.panel.windowNumber)) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        // Window bounds count from the top left of the main display, like `screencapture -R`.
        let r = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        return list.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) != me, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let wr = CGRect(dictionaryRepresentation: b), wr.intersects(r) else { return nil }
            return w[kCGWindowOwnerName as String] as? String ?? "another app"
        }
    }

    /// Captures `frame` (screen points) as the screen shows it, every window behind included, at the display's own resolution.
    @MainActor private func captureRegion(_ frame: NSRect, to path: String) -> (Capture, NSRect)? {
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let f = NSRect(x: frame.minX.rounded(), y: frame.minY.rounded(), width: frame.width.rounded(), height: frame.height.rounded())
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // Global coordinates for -R start at the top left of the main display.
        p.arguments = ["-x", "-R", "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))", path]
        try? p.run(); p.waitUntilExit()
        return Capture(path: path).map { ($0, f) }
    }
}
