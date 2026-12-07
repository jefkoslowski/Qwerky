import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

final class LatestGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func set(_ v: Int) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}

final class LauncherPanel: NSPanel {
    /// Sees every key press first; true means the panel's controller used it.
    var keyHandler: ((NSEvent) -> Bool)?
    /// Sees modifier changes, which are not key presses: holding ⌘ shows the shortcut sheet.
    var flagsHandler: ((NSEvent) -> Void)?
    /// Every pointer event the panel answers. True means it was used, so the view under it does not see a click.
    var pointerHandler: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { MainActor.assumeIsolated { flagsHandler?(event) } }
        if event.type == .keyDown, MainActor.assumeIsolated({ keyHandler?(event) }) == true { return }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .mouseMoved, .mouseEntered, .mouseExited:
            if MainActor.assumeIsolated({ pointerHandler?(event) }) == true { return }
        default:
            break
        }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws but never takes clicks.
class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
