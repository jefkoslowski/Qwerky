#if PROOFS
import AppKit

extension AppDelegate {
    /// Support Qwerky in the menu and About, the window, the Brazil-only Pix QR, and the one reminder. Over a scratch data folder; writes captures only into `dir`.
    func runSupportProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.35) async { try? await Task.sleep(for: .seconds(s)) }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

            let menu = item.menu!
            let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
            let settingsAt = titles.firstIndex(of: "Settings…")
            let supportAt = titles.firstIndex(of: "Support Qwerky…")
            check("Support Qwerky… follows Settings…", settingsAt != nil && supportAt == (settingsAt ?? 0) + 1, "\(titles)")
            let supportItem = menu.items.first { $0.title == "Support Qwerky…" }
            let heart = NSImage(systemSymbolName: "heart", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            heart?.isTemplate = true
            let star = NSImage(systemSymbolName: "star", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            star?.isTemplate = true
            check("the menu item is the heart symbol and the title has no emoji",
                  supportItem?.image?.tiffRepresentation == heart?.tiffRepresentation
                  && supportItem?.image?.tiffRepresentation != star?.tiffRepresentation
                  && supportItem?.title.contains("❤") == false
                  && supportItem?.title.contains("♥") == false,
                  "\(supportItem?.title ?? "missing")")

            var opened: [URL] = []
            SupportOffer.open = { opened.append($0) }
            let board = NSPasteboard(name: NSPasteboard.Name("qwerky.support.proof"))
            supportWindow.pasteboard = board

            menu.performActionForItem(at: supportAt ?? 0)
            await pause(0.4)
            check("the menu item opens Support Qwerky", supportWindow.isVisible && supportWindow.title == "Support Qwerky")
            check("the window offers GitHub Sponsors and Ko-fi in English",
                  supportWindow.debugText.contains("GitHub Sponsors")
                  && supportWindow.debugText.contains("Ko-fi")
                  && supportWindow.debugText.contains("Qwerky sends nothing.")
                  && !supportWindow.debugText.contains("❤"))

            let payload = PixCode.payload(key: SupportOffer.pixKey, name: SupportOffer.pixName, city: SupportOffer.pixCity)
            presentSupport(region: "US")
            await pause(0.2)
            check("a Mac whose region is not Brazil has no Pix section", !supportWindow.debugText.contains("Pix") && !supportWindow.debugHasQR, supportWindow.debugText)
            check("GitHub Sponsors and Ko-fi share one grouped list (the design's layout)", supportWindow.debugGroupCount == 1, "\(supportWindow.debugGroupCount) groups")
            presentSupport(region: "BR")
            await pause(0.3)
            check("a Mac whose region is Brazil shows the Pix QR", supportWindow.debugHasQR && supportWindow.debugText.contains(SupportOffer.pixKey), supportWindow.debugText)
            let order = ["GitHub Sponsors", "Ko-fi", "Pix", "BRAZIL"].map { supportWindow.debugText.range(of: $0)?.lowerBound }
            check("Pix is the third row of the same list, marked BRAZIL",
                  supportWindow.debugGroupCount == 1 && order.allSatisfy { $0 != nil } && order.compactMap { $0 } == order.compactMap { $0 }.sorted(),
                  supportWindow.debugText)
            board.clearContents()
            check("Copy Pix code is on the page", supportWindow.debugClick("Copy Pix code"))
            check("Copy Pix code writes the static payload and nothing is requested",
                  board.string(forType: .string) == payload && opened.isEmpty,
                  board.string(forType: .string) ?? "empty")
            check("the button reads Copied after the click", supportWindow.debugText.contains("[Copied]") && !supportWindow.debugText.contains("[Copy Pix code]"), supportWindow.debugText)
            await pause(SupportWindow.copiedFor + 0.3)
            check("the button reads Copy Pix code again after a moment", supportWindow.debugText.contains("[Copy Pix code]") && !supportWindow.debugText.contains("[Copied]"), supportWindow.debugText)

            check("Sponsor on GitHub opens the sponsors page", supportWindow.debugClick("Sponsor on GitHub") && opened.last?.absoluteString == "https://github.com/sponsors/jefkoslowski", "\(opened)")
            check("Give on Ko-fi opens the given page", supportWindow.debugClick("Give on Ko-fi") && opened.last?.absoluteString == "https://ko-fi.com/jefkoslowski", "\(opened)")

            settings.show(.about)
            await pause(0.4)
            check("About has Support Qwerky…", settings.debugPageText.contains("Support Qwerky…"), settings.debugPageText)
            check("the About button opens the same window", settings.debugClick("Support Qwerky…") && supportWindow.isVisible)

            panel.show()
            await pause(0.3)
            let reminder = SupportReminder(dir: dataDir)
            reminder.openSupport = { self.presentSupport(region: "BR") }
            reminder.avoid = { self.panel.isVisible ? self.panel.panel.frame : nil }
            reminder.anchor = { self.item.button?.window?.frame }
            let start = Date(timeIntervalSince1970: 1_700_000_000)
            let early = SupportReminderRecord(firstUsed: start, shown: false)
            check("the early record is saved", SupportReminderStore.save(early, dir: dataDir))
            reminder.start(now: start.addingTimeInterval(SupportReminderClock.wait - 1))
            check("thirteen days and a second does not show the notice", !reminder.isShowing && reminder.scheduled)
            reminder.close()
            try? FileManager.default.removeItem(at: SupportReminderStore.url(in: dataDir))
            check("the due record is saved", SupportReminderStore.save(early, dir: dataDir))
            reminder.start(now: start.addingTimeInterval(SupportReminderClock.wait))
            await pause(0.3)
            check("after 14 days the notice offers Support Qwerky… and Not Now",
                  reminder.isShowing && reminder.buttonTitles.contains("Support Qwerky…") && reminder.buttonTitles.contains("Not Now"),
                  "\(reminder.buttonTitles)")
            check("the notice is not modal and does not take the panel's keyboard",
                  NSApp.modalWindow == nil && panel.isVisible && panel.panel.isKeyWindow && !reminder.isKey,
                  "modal=\(NSApp.modalWindow != nil) panel=\(panel.isVisible) key=\(panel.panel.isKeyWindow) noticeKey=\(reminder.isKey)")
            check("the notice does not cover the panel", !reminder.frame.intersects(panel.panel.frame), "notice=\(reminder.frame) panel=\(panel.panel.frame)")
            panel.debugKey("a", code: 0)
            check("a key still reaches the panel", panel.debugSubject == "a", panel.debugSubject)
            let again = SupportReminder(dir: dataDir)
            again.start(now: start.addingTimeInterval(SupportReminderClock.wait + 86_400))
            check("the notice does not return", !again.isShowing)
            again.close()

            // Captures of the running windows on a dark and a light background.
            panel.hide()
            reminder.close()
            for (name, appearance, bg) in [
                ("dark", NSAppearance.Name.darkAqua, NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)),
                ("light", NSAppearance.Name.aqua, NSColor.white),
            ] {
                NSApp.appearance = NSAppearance(named: appearance)
                let back = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 860), styleMask: .borderless, backing: .buffered, defer: false)
                back.appearance = NSAppearance(named: appearance)
                back.backgroundColor = bg
                back.isOpaque = true
                back.hasShadow = false
                back.level = .normal
                let screen = NSScreen.screens[0].frame
                back.setFrameTopLeftPoint(NSPoint(x: 32, y: screen.maxY - 28))
                back.orderFrontRegardless()
                presentSupport(region: "BR")
                supportWindow.window?.appearance = NSAppearance(named: appearance)
                supportWindow.window?.level = .floating
                if let f = back.contentView?.frame, let host = back.contentView {
                    let local = NSPoint(x: (f.width - supportWindow.frame.width) / 2, y: (f.height - supportWindow.frame.height) / 2 + 20)
                    let origin = host.window?.convertToScreen(NSRect(origin: local, size: .zero)).origin ?? .zero
                    supportWindow.window?.setFrameOrigin(origin)
                }
                await pause(0.45)
                captureRegion(supportWindow.frame.insetBy(dx: -20, dy: -20), to: "\(dir)/support-\(name).png")
                supportWindow.captureScreen(to: "\(dir)/support-window-\(name).png")
                supportWindow.debugClick("Copy Pix code")
                await pause(0.2)
                captureRegion(supportWindow.frame.insetBy(dx: -20, dy: -20), to: "\(dir)/support-copied-\(name).png")
                presentSupport(region: "US")
                await pause(0.3)
                captureRegion(supportWindow.frame.insetBy(dx: -20, dy: -20), to: "\(dir)/support-nopix-\(name).png")

                settings.show(.about)
                settings.window?.appearance = NSAppearance(named: appearance)
                await pause(0.45)
                settings.captureScreen(to: "\(dir)/about-\(name).png")
                settings.debugClose()

                try? FileManager.default.removeItem(at: SupportReminderStore.url(in: dataDir))
                check("the capture record is saved", SupportReminderStore.save(early, dir: dataDir))
                reminder.start(now: start.addingTimeInterval(SupportReminderClock.wait))
                await pause(0.3)
                if let w = NSApp.windows.first(where: { $0.title == "Qwerky" && $0.isVisible }) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", "\(dir)/notice-window-\(name).png"]
                    try? p.run()
                    p.waitUntilExit()
                }
                reminder.close()
                back.orderOut(nil)
            }
            NSApp.appearance = nil
            supportWindow.close()
            print(failed == 0 ? "SUPPORT PROOF PASSED" : "SUPPORT PROOF FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }

    private func reminderFrame() -> NSRect? {
        // The proof's reminder is local; the capture uses the floating notice still on screen.
        NSApp.windows.first { $0.title == "Qwerky" && $0.isVisible }?.frame
    }

    private func captureRegion(_ rect: NSRect, to path: String) {
        guard let screen = NSScreen.screens.first else { return }
        let top = screen.frame.maxY
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(top - rect.maxY)),\(Int(rect.width)),\(Int(rect.height))", path]
        try? p.run()
        p.waitUntilExit()
    }
}
#endif
