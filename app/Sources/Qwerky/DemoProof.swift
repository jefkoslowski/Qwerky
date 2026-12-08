#if PROOFS
import AppKit

/// Drives the real panel through its own key dispatch for the README's demo GIF (scripts/demo-gif.sh), over scratch data and index folders.
/// Only the backdrop window (a gradient, so the glass shows nothing personal) and the strip of pressed keys are drawn by the demo.
extension AppDelegate {
    func runDemoProof(dir: String, record: Bool) {
        Task { @MainActor in
            let fm = FileManager.default
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            let shotsDir = ProcessInfo.processInfo.environment["QWERKY_DEMO_SHOTS"]
            @MainActor func shoot(_ name: String) {
                guard let d = shotsDir else { return }
                try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                let w = backdropFrame
                p.arguments = ["-x", "-R\(Int(w.minX)),\(Int(NSScreen.screens.first!.frame.height - w.maxY)),800,600", "\(d)/\(name).png"]
                try? p.run(); p.waitUntilExit()
            }
            @MainActor func say(_ what: String) { print("\(what): \(panel.debugSummary) rows=\(panel.debugRows.prefix(3)) list=\(panel.debugList.prefix(4)) sel=\(panel.debugSelected)"); fflush(stdout) }

            panel.animates = true
            panel.staysOpen = false
            panel.apply(themes.load("liquid").theme)
            // A private pasteboard keeps the emoji pick away from the real clipboard.
            panel.pasteboard = NSPasteboard(name: NSPasteboard.Name("io.github.jefkoslowski.qwerky.demo"))

            var backdropFrame = NSRect.zero
            // Where the panel opens decides where the 800 x 600 backdrop and the recording go.
            panel.toggle(); await wait(0.6)
            let drawn = panel.drawnFrame
            panel.hide(); await wait(0.6)
            let screen = NSScreen.screens.first!
            let win = NSRect(x: (drawn.midX - 400).rounded(), y: (drawn.midY - 300).rounded(), width: 800, height: 600)
            backdropFrame = win
            let backdrop = DemoBackdrop(frame: win)
            backdrop.orderFront(nil)
            let strip = DemoKeyStrip(in: win)

            @MainActor func press(_ keys: [String], hold: Double = 0.75) { strip.show(keys, hold: hold) }
            @MainActor func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], label: [String]) { press(label, hold: 0.55); panel.debugKey(chars, code: code, modifiers: mods) }
            @MainActor func type(_ s: String, gap: Double = 0.22) async { for c in s { key(String(c), 0, label: [String(c).uppercased()]); await wait(gap) } }

            // Preview opens the demo PDF; one this run launched is quit at the end, one that was already open is left alone.
            let previewWasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Preview").isEmpty
            var recorder: Process?
            if record {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                let top = screen.frame.height - win.maxY
                p.arguments = ["-v", "-V", "23", "-x", "-R\(Int(win.minX)),\(Int(top)),800,600", "\(dir)/raw.mov"]
                try? p.run(); recorder = p
                await wait(1.5)
            }
            let t0 = Date()
            @MainActor func at(_ t: Double) async { let d = t - Date().timeIntervalSince(t0); if d > 0 { await wait(d) } }
            print("PANEL \(panel.drawnFrame) WIN \(win)"); print("DEMO_START \(t0.timeIntervalSince1970)"); fflush(stdout)

            // 0-3 s: the global shortcut opens the panel.
            press(["⇧", "⌘", "Space"], hold: 1.4)
            await wait(0.35)
            panel.toggle()
            await at(3.0)
            // 3-8 s: three letters find Safari (the query is "saf", so no other installed app shows in the list).
            await type("saf", gap: 0.3); say("saf"); shoot("saf")
            await at(6.2)
            key("\t", 48, label: ["⇥"])
            await at(8.0)
            // 8-14 s: "q3" finds the report; open it with Preview.
            key("\u{19}", 48, .shift, label: ["⇧", "⇥"]); await wait(0.25)
            for _ in 0..<3 { key("\u{7f}", 51, label: ["⌫"]); await wait(0.1) }
            await at(8.8)
            await type("q3", gap: 0.3); say("q3"); shoot("q3")
            await at(10.6)
            key("\t", 48, label: ["⇥"]); await wait(0.5)
            say("action")
            key("\u{F701}", 125, label: ["↓"]); await wait(0.4)
            say("down")
            key("\t", 48, label: ["⇥"]); await wait(0.5)
            say("target"); shoot("target")
            await at(13.0)
            key("\r", 36, label: ["↵"])
            await at(14.0)
            // 14-18 s: Emoji mode and a party popper (the emoji named "popper"; "tada" is only the Search plugin's shortcode).
            await at(14.3)
            press(["⇧", "⌘", "Space"], hold: 0.9)
            await wait(0.3)
            panel.toggle(); await wait(0.7)
            key("5", 23, .command, label: ["⌘", "5"]); await wait(0.6)
            say("emoji mode \(panel.debugMode) \(panel.debugEmoji)")
            await type("popper", gap: 0.17); say("popper"); shoot("popper")
            await at(16.9)
            key("\r", 36, label: ["↵"])
            await at(17.7)
            // 18-20 s: the shortcut brings the panel back and Esc closes it.
            press(["⇧", "⌘", "Space"], hold: 0.8)
            await wait(0.3)
            if !panel.isVisible { panel.toggle() }
            await at(18.8)
            if panel.isVisible { key("\u{1b}", 53, label: ["esc"]) }
            await at(20.2)

            if let r = recorder { r.waitUntilExit() }
            backdrop.orderOut(nil); strip.close()
            if !previewWasRunning { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Preview").forEach { $0.terminate() } }
            exit(0)
        }
    }
}

/// A borderless window behind the panel: the board's blue-to-violet gradient, so Liquid's glass has something to show.
@MainActor
final class DemoBackdrop: NSWindow {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = true
        hasShadow = false
        ignoresMouseEvents = true
        level = .normal
        collectionBehavior = [.stationary, .ignoresCycle]
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        let g = CAGradientLayer()
        g.frame = v.bounds
        g.colors = [NSColor(srgbRed: 0x3B / 255, green: 0x4A / 255, blue: 0x6B / 255, alpha: 1).cgColor,
                    NSColor(srgbRed: 0x1B / 255, green: 0x22 / 255, blue: 0x33 / 255, alpha: 1).cgColor,
                    NSColor(srgbRed: 0x2A / 255, green: 0x1F / 255, blue: 0x3D / 255, alpha: 1).cgColor]
        g.startPoint = CGPoint(x: 0, y: 1)
        g.endPoint = CGPoint(x: 1, y: 0)
        v.layer?.addSublayer(g)
        contentView = v
    }
}

/// The keys the demo presses, as keycaps at the foot of the picture. Drawn only by the demo; the app itself never shows them.
@MainActor
final class DemoKeyStrip: NSWindow {
    private let row = NSStackView()
    private var token = 0

    init(in win: NSRect) {
        let size = NSSize(width: 360, height: 56)
        super.init(contentRect: NSRect(x: win.midX - size.width / 2, y: win.minY + 28, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.addSubview(row)
        NSLayoutConstraint.activate([row.centerXAnchor.constraint(equalTo: host.centerXAnchor), row.centerYAnchor.constraint(equalTo: host.centerYAnchor)])
        contentView = host
        alphaValue = 0
        orderFront(nil)
    }

    func show(_ keys: [String], hold: Double) {
        token += 1
        let mine = token
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for k in keys { row.addArrangedSubview(Self.cap(k)) }
        alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
            MainActor.assumeIsolated { guard let self, self.token == mine else { return }; self.alphaValue = 0 }
        }
    }

    private static func cap(_ text: String) -> NSView {
        let width: CGFloat = text.count > 1 && text != "⇧" ? 64 : 40
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 9
        v.layer?.cornerCurve = .continuous
        v.layer?.backgroundColor = NSColor(srgbRed: 0.925, green: 0.898, blue: 0.835, alpha: 1).cgColor
        v.layer?.borderWidth = 0
        v.layer?.shadowColor = NSColor(srgbRed: 0.784, green: 0.745, blue: 0.659, alpha: 1).cgColor
        v.layer?.shadowOffset = CGSize(width: 0, height: -3)
        v.layer?.shadowRadius = 0
        v.layer?.shadowOpacity = 1
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedSystemFont(ofSize: 17, weight: .semibold)
        l.textColor = NSColor(srgbRed: 0.102, green: 0.102, blue: 0.102, alpha: 1)
        l.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(l)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([v.widthAnchor.constraint(equalToConstant: width), v.heightAnchor.constraint(equalToConstant: 38),
                                     l.centerXAnchor.constraint(equalTo: v.centerXAnchor), l.centerYAnchor.constraint(equalTo: v.centerYAnchor)])
        return v
    }
}
#endif
