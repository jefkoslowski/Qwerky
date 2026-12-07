#if PROOFS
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

    /// The darkest pixel whose centre lies `band` pixels above or below the straight top and bottom edges of `r` (pixels, top-left origin),
    /// clear of its rounded ends of `radius`: a line drawn around the shape shows there, a soft shadow only as a slight darkening. Glass darkens
    /// the far ends of its own shape, in a key window as well, so the ends are left out.
    func darkestBeside(_ r: CGRect, radius: CGFloat, band: ClosedRange<CGFloat>) -> (Int, Int, Int)? {
        var best: (l: Double, c: (Int, Int, Int))?
        let x0 = max(0, Int((r.minX + radius).rounded(.up))), x1 = min(width, Int((r.maxX - radius).rounded(.down)))
        let y0 = max(0, Int(r.minY - band.upperBound) - 1), y1 = min(height, Int(r.maxY + band.upperBound) + 1)
        guard x1 > x0, y1 > y0 else { return nil }
        for y in y0..<y1 {
            let cy = CGFloat(y) + 0.5
            guard band.contains(r.minY - cy) || band.contains(cy - r.maxY) else { continue }
            for x in x0..<x1 {
                let c = rgb(x, y), l = Self.luminance(c)
                if best == nil || l < best!.l { best = (l, c) }
            }
        }
        return best?.c
    }
}

extension AppDelegate {
    /// Labels a glass theme draws in its secondary colour must read over a light window as they do over a dark one: over a white window
    /// Liquid Dark's glass shapes once turned mid-grey and those labels nearly vanished, and over a dark window Daylight's did. Every theme's
    /// selected row (both its title and its secondary text: badges and Clipboard's type and age line) must also read against the selection
    /// highlight. The real panel is shown in every mode over a solid backdrop window, its region is captured from the screen at full resolution,
    /// and every secondary label, keycap letter and selected row title is measured from the capture. 4.5:1 is the least contrast Apple's Human
    /// Interface Guidelines ask of text under 18 points; `strict` themes must reach it off the highlight, and every theme must reach it on the
    /// highlight.
    /// After each theme's states over a window, the notice shown after Enter is captured over it the same way: its text, and the band just above
    /// and below it, where a dark outline would show.
    func runContrastProof(dir: String, themeIds: [String], strict: Set<String>, stateNames: [String]? = nil) {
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

            // The notice after Enter is a capsule of its own over the same window. Its text is held to 4.5:1 like the panel's labels. A window
            // shadow around its clear window once traced the glass's edge as a line a pixel above and below it: #212121 under Liquid Dark over a
            // white window (16:1), #A1A1A1 under Daylight (2.6:1) and #030303 over a dark window (1.24:1). The notice's own soft shadow darkens that
            // band only to 1.15:1 over the white window and 1.02:1 over the dark one, so `strict` themes must stay under 1.5:1 and 1.1:1.
            @MainActor func measureToast(theme id: String, backdrop b: (name: String, color: NSColor), window: NSWindow) async {
                panel.hide(); await pause(0.3)
                panel.notify("Opened Safari", typed: "", path: "")
                await pause(0.2)
                let face = panel.debugToastFace
                window.setFrame(face.capsule.insetBy(dx: -240, dy: -240), display: true)
                window.orderFront(nil)
                await pause(0.6)
                let region = face.capsule.insetBy(dx: -40, dy: -40)
                let othersBefore = otherLaunchers()
                let coverBefore = coveringWindows(region, above: face.window)
                let captured = captureRegion(region, to: "\(dir)/\(id)-\(b.name)-toast.png")
                let others = othersBefore + otherLaunchers()
                let cover = Set(coverBefore + coveringWindows(region, above: face.window))
                let shown = panel.debugToastFace.visible
                // The notice fades out by itself; the next theme's panel must not open under it.
                for _ in 0..<40 where panel.debugToastFace.visible { await pause(0.1) }
                guard others.isEmpty, cover.isEmpty, shown, let (shot, frame) = captured else {
                    failed += 1
                    print("FAIL \(id) \(b.name) toast: \(!shown ? "the notice was gone before the capture" : !others.isEmpty ? "another Qwerky was running" : !cover.isEmpty ? "a window of \(cover.sorted().joined(separator: ", ")) covers the notice" : "the screen could not be captured")")
                    fflush(stdout)
                    return
                }
                let k = CGFloat(shot.width) / frame.width
                func pixels(_ sr: NSRect) -> CGRect { CGRect(x: (sr.minX - frame.minX) * k, y: (frame.maxY - sr.maxY) * k, width: sr.width * k, height: sr.height * k) }
                func hex(_ c: (Int, Int, Int)) -> String { String(format: "#%02X%02X%02X", c.0, c.1, c.2) }
                let held = strict.contains(id)
                guard let m = shot.contrast(in: pixels(face.label)),
                      let rim = shot.darkestBeside(pixels(face.capsule), radius: face.radius * k, band: 0.25 * k...2.5 * k) else {
                    failed += 1
                    print("FAIL \(id) \(b.name) toast: the notice's text or edges lie outside the capture"); fflush(stdout)
                    return
                }
                let textPass = m.ratio >= 4.5
                if held && !textPass { failed += 1 }
                print("\(held ? (textPass ? "ok  " : "FAIL") : "info") \(id) \(b.name) toast: “\(face.text)” \(String(format: "%.2f", m.ratio)):1, glyph \(hex(m.glyph)) on \(hex(m.surface))")
                let windowColor = shot.rgb(0, 0)
                let ratio = (max(Capture.luminance(rim), Capture.luminance(windowColor)) + 0.05) / (min(Capture.luminance(rim), Capture.luminance(windowColor)) + 0.05)
                let edgePass = ratio < (b.name == "light" ? 1.5 : 1.1)
                if held && !edgePass { failed += 1 }
                print("\(held ? (edgePass ? "ok  " : "FAIL") : "info") \(id) \(b.name) toast: darkest pixel just above or below it \(hex(rim)) on \(hex(windowColor)), \(String(format: "%.2f", ratio)):1")
                fflush(stdout)
            }

            panel.staysOpen = true
            // A private clipboard and macOS's answer stood in for, so nothing real is read; four entries as a person would have them. The oldest
            // runs past the preview's ten lines, so `clipboard-long` shows the preview at its tallest, which makes the window taller too.
            history.pasteboard = NSPasteboard(name: NSPasteboard.Name("qwerky-contrast-proof"))
            history.behavior = { .alwaysAllow }
            let start = Date()
            let checklist = "Release checklist for the clipboard history: turn it on for everyone on Friday, then watch the crash reports over the weekend.\n"
                + ["Check the preview over light and dark windows", "Check the Clipboard page in Settings", "Update the README", "Record the demo",
                   "Write the release notes", "Tag the release", "Publish the disk image", "Post the announcement", "Answer the first questions"].map { "- " + $0 }.joined(separator: "\n")
            for (text, app, ago) in [(checklist, "Notes", 9000.0), ("delta", "Terminal", 4000), ("https://example.com/launcher", "Safari", 900), ("Meeting notes: ship the clipboard history on Friday", "Notes", 120)] {
                history.now = { start.addingTimeInterval(-ago) }
                history.add(text, app: app)
            }
            history.now = { Date() }
            history.togglePin("Meeting notes: ship the clipboard history on Friday")
            // A learned abbreviation matching Safari alone so Search also tests a selected row's badge ("“safa” used 2×"). An abbreviation
            // lists its item as learned only after two picks of it in a row.
            if let safari = core.search("saf").first { for _ in 0..<2 { core.learn("safa", path: safari.path) } }

            var allStates: [(name: String, setUp: @MainActor () async -> Void)] = [
                ("search", { await open(.search); await type("saf") }),
                ("search-learned", { await open(.search); await type("safa") }),
                ("search-actions", { await open(.search); await type("saf"); await key("\t", 48) }),
                ("search-menu", { await open(.search); await type("saf"); await key("k", 40, .command) }),
                ("search-alias", { await open(.search); await type("saf"); await key("l", 37, .command) }),
                ("search-menu-forget", { await open(.search); await type("saf"); await key("k", 40, .command); await key("\u{F700}", 126) }),
                ("search-forget-confirm", { await open(.search); await type("saf"); await key("k", 40, .command); await key("\u{F700}", 126); await key("\r", 36) }),
                ("search-nothing", { await open(.search); await type("zqxj") }),
                ("text", { await open(.text) }),
                ("text-answer", { await open(.text); await type("100 usd to eur") }),
                ("text-also-selected", { await open(.text); await type("19*2"); await key("\u{F701}", 125) }),
                ("leader", { await open(.leader) }),
                ("leader-group", { await open(.leader); await key("a", 0) }),
                ("clipboard", { await open(.clipboard) }),
                ("clipboard-long", { await open(.clipboard); for _ in 0..<3 { await key("\u{F701}", 125) } }),
                ("clipboard-off", { await open(.clipboard, history: false) }),
                ("emoji", { await open(.emoji) }),
            ]
            // A file in the scratch index shows the red group (Move to Trash), its selected row, the third tile and the strip; it needs QWERKY_INDEX_DIRS.
            if let root = core.indexRoots.first, AppEnv.indexDirs() != nil {
                FileManager.default.createFile(atPath: root + "/zzcontrast.txt", contents: Data("x".utf8))
                try? FileManager.default.createDirectory(atPath: root + "/zzfolder/sub", withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: root + "/zzfolder/readme.txt", contents: Data("x".utf8))
                for _ in 0..<50 where core.searchAll("zzcontrast").isEmpty || core.searchAll("zzfolder").isEmpty { await pause(0.2) }
                let fileStates: [(name: String, setUp: @MainActor () async -> Void)] = [
                    ("file-actions", { await open(.search); await type("zzcontrast"); await key("\t", 48) }),
                    ("file-trash-selected", { await open(.search); await type("zzcontrast"); await key("\t", 48); await key("\u{F700}", 126) }),
                    ("file-trash-confirm", { await open(.search); await type("zzcontrast"); await key("\u{7F}", 51, .command) }),
                    ("file-open-with", { await open(.search); await type("zzcontrast"); await key("\t", 48); await key("\u{F701}", 125) }),
                    ("folder-browse", { await open(.search); await type("zzfolder"); await key("\u{F703}", 124) }),
                ]
                allStates.append(contentsOf: fileStates)
            }
            // Search with every count of rows it can list, one to six. The window's size follows the count, and macOS draws all the glass
            // lighter in some window sizes: over a white window Liquid Dark's read #45464A instead of #38383D with two rows (340 pt high).
            // Learning cannot list n given apps: an abbreviation lists one item at most, the one picked for it twice in a row since any
            // other was. So each count types the first two letters, alphabetically, that the core answers with n names (six or more for
            // six, the most it lists), whatever apps the Mac has. This runs after the scratch files above are indexed, since Search lists
            // them too, and proxy objects join a query only from three letters.
            let letters = (UInt8(ascii: "a")...UInt8(ascii: "z")).map { String(UnicodeScalar($0)) }
            var rowQueries: [Int: String] = [:]
            for q in letters.flatMap({ a in letters.map { a + $0 } }) where rowQueries.count < 6 {
                let n = core.searchAll(q).count
                if n > 0, rowQueries[n] == nil { rowQueries[n] = q }
            }
            print("info Search row counts type " + (1...6).map { "\($0): “\(rowQueries[$0] ?? "none")”" }.joined(separator: ", ")); fflush(stdout)
            var rowCounts: [String: (n: Int, query: String?)] = [:]
            for n in 1...6 {
                let name = "search-\(n)-row" + (n == 1 ? "" : "s")
                let query = rowQueries[n]
                rowCounts[name] = (n, query)
                allStates.append((name, { await open(.search); await type(query ?? "") }))
            }
            let states: [(name: String, setUp: @MainActor () async -> Void)]
            let includeToast: Bool
            if let wanted = stateNames {
                let known = Set(allStates.map(\.name) + ["toast"])
                let unknown = wanted.filter { !known.contains($0) }
                guard unknown.isEmpty else { print("Unknown --states: \(unknown.joined(separator: ", "))"); exit(2) }
                let keep = Set(wanted)
                states = allStates.filter { keep.contains($0.name) }
                includeToast = keep.contains("toast")
            } else {
                states = allStates
                includeToast = true
            }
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
                        if let row = rowCounts[s.name], row.query == nil || panel.debugRows.count != row.n {
                            failed += 1
                            print("FAIL \(id) \(b.name) \(s.name): " + (row.query.map { "Search listed \(panel.debugRows.count) rows for “\($0)”, not \(row.n)" }
                                ?? "the core answers no two letters with \(row.n) names on this Mac")); fflush(stdout)
                            continue
                        }
                        // The glass draws what is behind it, so the backdrop covers the panel and well past its edges before the capture.
                        let hoverInk = panel.debugHoverInk()
                        backdrop.setFrame(panel.panel.frame.insetBy(dx: -240, dy: -240), display: true)
                        backdrop.orderFront(nil)
                        await pause(0.8)
                        let path = "\(dir)/\(id)-\(b.name)-\(s.name).png"
                        let keyBefore = panel.panel.isKeyWindow
                        let othersBefore = otherLaunchers()
                        let coverBefore = coveringWindows(panel.panel.frame)
                        let captured = captureRegion(panel.panel.frame, to: path)
                        // The panel is measured as a person sees it while typing in it; another app taking the keyboard spoils the capture,
                        // and another Qwerky opens its panel at the same place on the screen.
                        let others = othersBefore + otherLaunchers()
                        guard others.isEmpty else {
                            failed += 1
                            print("FAIL \(id) \(b.name) \(s.name): another Qwerky (process \(Set(others).sorted())) was running and can draw its panel over this one"); fflush(stdout)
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
                        @MainActor func measure(_ text: String, _ rect: NSRect, least: Double, kind: String, held: Set<String>, requireOnSelection: Bool = false) {
                            let sr = panel.panel.convertToScreen(rect)
                            let k = CGFloat(shot.width) / frame.width
                            let r = CGRect(x: (sr.minX - frame.minX) * k, y: (frame.maxY - sr.maxY) * k, width: sr.width * k, height: sr.height * k)
                            guard let m = shot.contrast(in: r) else { return }
                            let onPick = pick.map { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? false
                            let pass = m.ratio >= least
                            let counts = onPick ? requireOnSelection : held.contains(id)
                            if counts && !pass { failed += 1 }
                            let tag = counts ? (pass ? "ok  " : "FAIL") : "info"
                            func hex(_ c: (Int, Int, Int)) -> String { String(format: "#%02X%02X%02X", c.0, c.1, c.2) }
                            print("\(tag) \(id) \(b.name) \(s.name): \(kind)“\(text.prefix(40))”\(onPick ? " (on the selection)" : "") \(String(format: "%.2f", m.ratio)):1, glyph \(hex(m.glyph)) on \(hex(m.surface))")
                            fflush(stdout)
                        }
                        let labels = panel.debugSecondaryLabels(theme)
                        if labels.isEmpty { print("info \(id) \(b.name) \(s.name): no label in the secondary colour") }
                        for l in labels { measure(l.text, l.rect, least: 4.5, kind: "", held: strict, requireOnSelection: true) }
                        if let title = panel.debugSelectedTitle { measure(title.text, title.rect, least: 4.5, kind: "title ", held: [], requireOnSelection: true) }
                        if let hover = hoverInk {
                            measure(hover.text, hover.rect, least: 4.5, kind: "hover ", held: strict)
                            if let badge = hover.badge { measure(badge.text, badge.rect, least: 4.5, kind: "hover ", held: strict) }
                        }
                    }
                    if includeToast { await measureToast(theme: id, backdrop: b, window: backdrop) }
                }
            }
            backdrop.orderOut(nil)
            panel.hide()
            if let root = core.indexRoots.first {
                try? FileManager.default.removeItem(atPath: root + "/zzcontrast.txt")
                try? FileManager.default.removeItem(atPath: root + "/zzfolder")
            }
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }

    /// Process numbers of other running copies of this program that currently show an on-screen window.
    /// An idle copy sitting in the menu bar has no panel on screen and cannot cover or tint this capture.
    private func otherLaunchers() -> [pid_t] {
        let me = ProcessInfo.processInfo.processIdentifier
        let name = Bundle.main.executableURL?.lastPathComponent ?? "Qwerky"
        let pids = Set(NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != me && $0.executableURL?.lastPathComponent == name }.map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  // Layer 25 is the macOS menu bar (NSStatusItem); panels (101) and Settings (0) sit elsewhere.
                  (w[kCGWindowLayer as String] as? Int ?? 0) != 25 else { return nil }
            return pid
        }
    }

    /// The apps whose on-screen windows lie above the panel, or the window numbered `above`, and over `frame` (screen points).
    private func coveringWindows(_ frame: NSRect, above: Int? = nil) -> [String] {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(above ?? panel.panel.windowNumber)) as? [[String: Any]] else { return [] }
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
#endif
