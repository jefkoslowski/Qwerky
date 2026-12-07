import AppKit

/// Icons drawn off the main thread into a cache that holds at most `limit` of them, so a keystroke never waits on NSWorkspace
/// and a long session cannot grow the cache without bound.
/// A key names what is drawn: an app's or folder's path, "ext:pdf" for a file type, "folder" for any folder.
@MainActor
final class IconCache {
    typealias Render = @Sendable () -> CGImage?

    /// Rows draw this until the real icon arrives: it has the icon's size and nothing in it, so the title never shifts.
    static let placeholder = NSImage(size: NSSize(width: 64, height: 64))
    static let defaultLimit = 500

    private let cache = NSCache<NSString, NSImage>()
    private let queue = OperationQueue()
    private var inFlight = Set<String>()
    private var arrived = Set<String>()
    private var flushing = false
    /// Renders finished since launch; a proof reads it to show a repeated query asks the system for nothing.
    private(set) var renders = 0
    /// Called on the main queue with the keys whose icons just arrived, once per burst.
    var onLoaded: (Set<String>) -> Void = { _ in }

    init(limit: Int = IconCache.defaultLimit) {
        cache.countLimit = limit
        // Three at a time keeps the cores free for typing; results are requested top row first, so the visible ones come first.
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
    }

    func image(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    /// The cached icon, or the placeholder while `render` runs on a background queue.
    func icon(_ key: String, render: @escaping Render) -> NSImage {
        if let hit = image(key) { return hit }
        request(key, render: render)
        return Self.placeholder
    }

    private func request(_ key: String, render: @escaping Render) {
        guard inFlight.insert(key).inserted else { return }
        queue.addOperation { [weak self] in
            let image = render()
            Task { @MainActor in self?.finish(key, image) }
        }
    }

    private func finish(_ key: String, _ image: CGImage?) {
        inFlight.remove(key)
        renders += 1
        // A failed render stays uncached, so the next draw asks again instead of keeping a blank for good.
        if let image { cache.setObject(NSImage(cgImage: image, size: NSSize(width: 64, height: 64)), forKey: key as NSString) }
        arrived.insert(key)
        guard !flushing else { return }
        flushing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(15))
            flushing = false
            let keys = arrived
            arrived.removeAll()
            onLoaded(keys)
        }
    }

    /// One 128-pixel picture of an icon instead of every size the system can draw it at; a cache of full icons grew by tens of megabytes.
    nonisolated static func small(_ icon: NSImage) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: 128, height: 128)
        return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
