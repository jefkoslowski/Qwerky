import CoreServices
import Foundation

private final class WatchBox: @unchecked Sendable {
    let onChange: @Sendable ([String], Bool) -> Void
    init(_ f: @escaping @Sendable ([String], Bool) -> Void) { onChange = f }
}

/// Calls `onChange` (debounced by FSEvents latency) when files change under the roots: apps installed or removed, or anything in a folder the file index reads.
final class AppWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let box: WatchBox

    convenience init(roots: [String], onChange: @escaping @Sendable () -> Void) {
        self.init(roots: roots, onPaths: { _, _ in onChange() })
    }

    /// `onPaths` gets the folders FSEvents says changed, and whether it lost track of some (events dropped, or "scan everything below"), so all of them must be read.
    init(roots: [String], onPaths: @escaping @Sendable ([String], Bool) -> Void) {
        box = WatchBox(onPaths)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        // Without the file-events flag each path is a folder that changed, handed over as C strings.
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let list = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let dirs = (0..<count).map { String(cString: list[$0]) }
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            let mustScan = (0..<count).contains { flags[$0] & lost != 0 }
            Unmanaged<WatchBox>.fromOpaque(info!).takeUnretainedValue().onChange(dirs, mustScan)
        }
        let existing = roots.filter { FileManager.default.fileExists(atPath: $0) }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, existing as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue(label: "launcher.watch"))
        FSEventStreamStart(s)
    }

    /// Stops the stream; `box` must outlive it, which is why this runs before the watcher goes away.
    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }
}
