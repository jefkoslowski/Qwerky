import AppKit

/// A short notice shown after Enter, such as "Opened Safari · “sfi” learned (3 uses)". It never takes focus or clicks.
@MainActor
final class Toast {
    private let panel: NSPanel
    private let backdrop = Backdrop()
    private let label = NSTextField(labelWithString: "")
    private var token = 0
    var debugState: String { "visible=\(panel.isVisible) alpha=\(String(format: "%.2f", panel.alphaValue)) key=\(panel.isKeyWindow) text=\(label.stringValue)" }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 34), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = backdrop
        label.translatesAutoresizingMaskIntoConstraints = false
        backdrop.content.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: backdrop.content.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: backdrop.content.centerYAnchor),
        ])
    }

    /// Appears with its top centre at `anchor` and fades out by itself after about 1.8 s.
    func show(_ text: String, theme: Theme, topCenter anchor: NSPoint) {
        token += 1
        let mine = token
        label.stringValue = text
        label.font = theme.font(-1, weight: .medium)
        label.textColor = theme.text
        backdrop.configure(theme)
        panel.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        let w = label.intrinsicContentSize.width + 36
        panel.setFrame(NSRect(x: anchor.x - w / 2, y: anchor.y - 34, width: w, height: 34), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.reduced ? 0.12 : 0.15; panel.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.token == mine else { return }
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.panel.animator().alphaValue = 0 }, completionHandler: {
                    MainActor.assumeIsolated { if self.token == mine { self.panel.orderOut(nil) } }
                })
            }
        }
    }
}

enum Motion {
    /// System "Reduce motion": then only fades are used, never scale or slide.
    static var reduced: Bool { forced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Set by the --reduce-motion proof flag, because the system setting cannot be switched from a script.
    nonisolated(unsafe) static var forced = false
}
