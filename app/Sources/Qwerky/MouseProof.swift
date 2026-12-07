#if PROOFS
import AppKit

extension AppDelegate {
    /// Each line is one mouse gesture the panel already runs from a key, sent through the panel's own event dispatch over scratch folders. Open, paste and Finder are recorders, so nothing is opened.
    func runMouseProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.3) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) } }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.2) }
            @MainActor func fresh() async { panel.hide(); await pause(0.2); panel.toggle(); await pause(0.3) }
            @MainActor func mid(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
            @MainActor func click(_ p: NSPoint, clicks: Int = 1) {
                panel.debugPointer(.leftMouseDown, at: p, clicks: clicks)
                panel.debugPointer(.leftMouseUp, at: p, clicks: clicks)
            }
            @MainActor func doubleClick(_ p: NSPoint) {
                click(p, clicks: 1)
                click(p, clicks: 2)
            }
            @MainActor func row(_ title: String) -> NSRect? { panel.debugRowFrames.first { $0.title == title }?.rect }

            var opened: [String] = []
            var revealed: [String] = []
            panel.openPath = { opened.append($0) }
            panel.revealPath = { revealed.append($0) }
            panel.usesSyntheticDrag = true
            // Another window taking the keys (another app, or another proof on the same screen) would close the panel through
            // windowDidResignKey, which no gesture here sends, and the file-drag and Reset Position checks would find it hidden. Every
            // closing this proof checks, such as the click in the clear margin, calls hide() directly, which this does not stop.
            panel.staysOpen = true
            panel.debugDismissMenus = true
            panel.leaderOpen = { opened.append($0); return true }
            let pb = NSPasteboard(name: NSPasteboard.Name("launcher-mouse-proof"))
            panel.pasteboard = pb

            guard let root = core.indexRoots.first else {
                check("an index folder is set", false)
                print("MOUSE PROOF FAILED"); exit(1)
            }
            let folder = root + "/zzmouse"
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: root + "/mouse-a.txt", contents: Data("a".utf8))
            FileManager.default.createFile(atPath: root + "/mouse-b.txt", contents: Data("b".utf8))
            for n in 0..<12 { FileManager.default.createFile(atPath: folder + "/note-\(n).txt", contents: Data("x".utf8)) }
            _ = core.indexScan(root: root)
            for _ in 0..<40 where core.searchAll("mouse-").count < 2 { await pause(0.2) }
            await fresh(); await type("mouse-"); await pause(0.4)
            let names = panel.debugRowFrames.map(\.title)
            guard names.count >= 2, let first = panel.debugRowFrames.first, let second = panel.debugRowFrames.dropFirst().first else {
                check("Search lists two rows to click", false, "\(names) index=\(core.searchAll("mouse-").map(\.name))")
                print(failed == 0 ? "MOUSE PROOF PASSED" : "MOUSE PROOF FAILED"); exit(failed == 0 ? 0 : 1)
            }
            let before = panel.debugSelected
            panel.debugPointer(.mouseMoved, at: mid(second.rect))
            let live = panel.debugRowFrames.first { $0.title == second.title } ?? second
            check("hover tints a row and does not move the selection", panel.debugSelected == before, "\(before) -> \(panel.debugSelected)")
            click(mid(live.rect))
            check("a click selects that row", panel.debugSelected == live.title, "selected=\(panel.debugSelected) frame=\(live.rect) list=\(panel.debugListFrame as Any)")
            check("a click does not run the item", opened.isEmpty, "\(opened)")
            let height = panel.debugDrawn.height
            let again = panel.debugRowFrames.first { $0.title == live.title } ?? live
            doubleClick(mid(again.rect))
            check("a double-click runs the item", opened.count == 1, "\(opened)")
            opened.removeAll()

            await fresh()
            panel.debugPointer(.mouseMoved, at: mid(panel.debugTrayFrame ?? .zero))
            check("moving the pointer shows the mode buttons", panel.debugModeButtons)
            await pause(0.4); panel.captureScreen(to: dir + "/mode-buttons.png")
            if let text = panel.debugModeFrames.first(where: { $0.title == "Text" }) {
                click(mid(text.rect))
                check("a mode button switches the panel", panel.debugMode == .text, "\(panel.debugMode)")
            } else { check("the Text mode button is drawn", false, "\(panel.debugModeFrames)") }

            await fresh(); await type("mouse-a"); await pause(0.4)
            let hitRect = row(panel.debugSelected) ?? panel.debugRowFrames.first?.rect
            if let hitRect {
                panel.debugPointer(.rightMouseDown, at: mid(hitRect))
                check("a right-click opens the glass panel", panel.debugSideOpen, "side=\(panel.debugSideOpen)")
                await pause(0.5); panel.captureScreen(to: dir + "/right-click-panel.png")
                click(NSPoint(x: 2, y: 2))
                check("a click in the clear margin closes the panel and does not run the item", !panel.isVisible && opened.isEmpty, "visible=\(panel.isVisible) \(opened)")
            }

            do {
                for _ in 0..<40 where core.searchAll("zzmouse").isEmpty { await pause(0.2) }
                await fresh(); await type("zzmouse"); await pause(0.4)
                if let folderRow = row("zzmouse") {
                    let chevron = NSPoint(x: folderRow.maxX - 14, y: folderRow.midY)
                    click(chevron)
                    await pause(0.5)
                    let tall = panel.debugDrawn.height
                    let beforeOffset = panel.debugScrollOffset
                    if let list = panel.debugListFrame {
                        panel.debugScroll(at: mid(list), deltaY: -6)
                        await pause(0.2)
                    }
                    check("a long folder scrolls and the window keeps its height", panel.debugScrollOffset != beforeOffset && abs(panel.debugDrawn.height - tall) < 1, "offset \(beforeOffset) -> \(panel.debugScrollOffset) height \(tall) -> \(panel.debugDrawn.height)")
                    let visible = panel.debugListFrame ?? .zero
                    if let file = panel.debugRowFrames.first(where: { $0.title.hasPrefix("note-") && visible.intersects($0.rect) }) {
                        let start = mid(visible.intersection(file.rect))
                        panel.debugLastDrag = nil
                        panel.debugPointer(.leftMouseDown, at: start)
                        panel.debugPointer(.leftMouseDragged, at: NSPoint(x: start.x + 16, y: start.y - 8))
                        panel.debugPointer(.leftMouseUp, at: NSPoint(x: start.x + 16, y: start.y - 8))
                        check("dragging a file past 4 pt takes the file and leaves the panel open", panel.debugLastDrag == file.title && panel.isVisible && opened.isEmpty, "drag=\(panel.debugLastDrag ?? "nil") role=\(panel.debugPointerRole) visible=\(panel.isVisible) at=\(start)")
                    } else { check("the folder lists its files", false, "\(panel.debugRowFrames.map(\.title))") }
                } else { check("the folder is in the results", false, "\(panel.debugRowFrames.map(\.title))") }
                await fresh(); await type("note-0"); await pause(0.4)
                await key("\t", 48)
                if let trash = panel.debugRowFrames.first(where: { $0.title == "Move to Trash" }) {
                    click(mid(trash.rect))
                    check("a click on a destructive action opens the strip", panel.debugConfirmOpen, "\(panel.debugSummary)")
                    if let cancel = panel.debugStripButtons["Cancel"] {
                        click(mid(cancel))
                        check("Cancel closes the strip and does not run the action", !panel.debugConfirmOpen && opened.isEmpty)
                    } else { check("the strip has a Cancel button", false) }
                } else {
                    check("a file's Move to Trash row is listed", false, "\(panel.debugRowFrames.map(\.title))")
                }
                try? FileManager.default.removeItem(atPath: folder)
                try? FileManager.default.removeItem(atPath: root + "/mouse-a.txt")
                try? FileManager.default.removeItem(atPath: root + "/mouse-b.txt")
            }

            await fresh()
            let origin = panel.debugPlace.origin
            if let tray = panel.debugTrayFrame {
                let start = NSPoint(x: tray.minX + 8, y: tray.midY)
                panel.debugPointer(.leftMouseDown, at: start)
                panel.debugPointer(.leftMouseDragged, at: NSPoint(x: start.x + 24, y: start.y))
                panel.debugPointer(.leftMouseUp, at: NSPoint(x: start.x + 24, y: start.y))
                check("dragging the tray moves the panel", abs(panel.debugPlace.origin.x - origin.x) > 8, "\(origin) -> \(panel.debugPlace.origin)")
                panel.resetPosition()
                let centre = (panel.panel.screen ?? NSScreen.main)?.visibleFrame.midX ?? panel.debugPlace.midX
                check("Reset Position puts the panel back and forgets the place", abs(panel.debugPlace.midX - centre) < 2 && panel.panelPlaces.isEmpty, "\(panel.debugPlace)")
            }

            await fresh(); await key("5", 23, .command); await pause(0.3)
            if let grid = panel.debugEmojiCell {
                click(grid)
                let selected = panel.debugEmojiSelected
                doubleClick(grid)
                check("a click selects an emoji and a double-click copies it", pb.string(forType: .string) == selected && !selected.isEmpty, "copied \(pb.string(forType: .string) ?? "nothing") selected \(selected)")
            } else { check("the emoji grid has a cell to click", false) }

            await fresh(); await type("saf"); await pause(0.2)
            if let chip = panel.debugChipFrame {
                panel.debugPointer(.rightMouseDown, at: mid(chip))
                check("a right-click on the chip offers Settings", panel.debugChipMenuTitles == ["Settings…"], "\(panel.debugChipMenuTitles)")
            } else { check("the mode chip is drawn", false) }

            _ = first
            _ = height
            print(failed == 0 ? "MOUSE PROOF PASSED" : "MOUSE PROOF FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
