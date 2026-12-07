import AppKit
import Quartz

/// The system Quick Look panel for the one item the launcher has selected. The launcher panel is not in the responder chain Quick Look
/// walks, so this object sets itself as the data source directly.
@MainActor
final class QuickLookPreview: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Up or down arrow while Quick Look has the keys: the launcher moves its selection and answers with the new item, or nil to keep this one.
    var step: ((Int) -> URL?)?
    /// Quick Look closed by itself (Space, Esc, its close button), not through `close()`.
    var closed: (() -> Void)?
    /// Quick Look stopped being the key window while still open (not because it closed); the new key window is not known yet at this moment.
    var lostKeys: (() -> Void)?
    private var url: URL? {
        didSet { if url == nil { endedAt = Date() } }
    }
    private var endedAt = Date.distantPast
    var endedRecently: Bool { Date().timeIntervalSince(endedAt) < 1 }
    private var observers: [NSObjectProtocol] = []

    /// True from the moment `show` runs, before the panel is on screen: the launcher loses the keys at that moment and must not read it as a click away.
    var isActive: Bool { url != nil }
    var isShown: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
    var shownURL: URL? { isShown ? url : nil }

    func show(_ target: URL) {
        url = target
        let p = QLPreviewPanel.shared()!
        p.dataSource = self
        p.delegate = self
        p.reloadData()
        if observers.isEmpty {
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.didClose() }
                },
                center.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.isActive == true { self?.lostKeys?() } }
                },
            ]
        }
        p.makeKeyAndOrderFront(nil)
    }

    func update(_ target: URL) {
        guard isShown else { return }
        url = target
        QLPreviewPanel.shared().reloadData()
    }

    func close() {
        guard isActive else { return }
        url = nil
        guard isShown else { return }
        // Not `closed`: a close the launcher asked for needs no answer from the launcher.
        let was = closed
        closed = nil
        QLPreviewPanel.shared().orderOut(nil)
        closed = was
    }

    private func didClose() {
        url = nil
        closed?()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { MainActor.assumeIsolated { url == nil ? 0 : 1 } }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { MainActor.assumeIsolated { url as NSURL? } }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        let plain = event.type == .keyDown && event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]).isEmpty
        let code = event.keyCode
        guard plain, code == 125 || code == 126 else { return false }
        return MainActor.assumeIsolated {
            if let next = step?(code == 125 ? 1 : -1) { update(next) }
            return true
        }
    }
}
