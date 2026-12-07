import CoreServices
import Foundation

private final class WatchBox: @unchecked Sendable {
    let onChange: @Sendable ([String], Bool, UInt64) -> Void
    init(_ f: @escaping @Sendable ([String], Bool, UInt64) -> Void) { onChange = f }
}

/// What a saved file index needs from FSEvents: which volume a root is on, and where its event numbering stands now.
enum EventCursor {
    /// Identifies the volume under `path`; an event id only means something on the volume it came from. Nil for a volume FSEvents keeps no journal for.
    static func volume(of path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    static var now: UInt64 { FSEventsGetCurrentEventId() }
}

/// Calls `onChange` (debounced by FSEvents latency) when files change under the roots: apps installed or removed, or anything in a folder the file index reads.
final class AppWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let box: WatchBox

    convenience init(roots: [String], onChange: @escaping @Sendable () -> Void) {
        self.init(roots: roots, onPaths: { _, _, _ in onChange() })
    }

    /// `onPaths` gets the folders FSEvents says changed, whether it lost track of some (events dropped, or "scan everything below"), so all of them must be read, and
    /// the newest event id in the batch. With `since`, the events after that id that happened while nobody was watching are delivered first, then the live ones.
    init(roots: [String], since: UInt64? = nil, onPaths: @escaping @Sendable ([String], Bool, UInt64) -> Void) {
        box = WatchBox(onPaths)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        // Without the file-events flag each path is a folder that changed, handed over as C strings.
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            let list = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            // The marker that ends a replay of past events carries no folder (an empty path), and an id wrap means the numbering restarted: read everything.
            let marker = FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)
            let real = (0..<count).filter { flags[$0] & marker == 0 }
            let dirs = real.map { String(cString: list[$0]) }
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)
            let mustScan = (0..<count).contains { flags[$0] & lost != 0 }
            let newest = (0..<count).map { ids[$0] }.max() ?? 0
            if dirs.isEmpty && !mustScan { return }
            Unmanaged<WatchBox>.fromOpaque(info!).takeUnretainedValue().onChange(dirs, mustScan, newest)
        }
        let existing = roots.filter { FileManager.default.fileExists(atPath: $0) }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, existing as CFArray, since ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue(label: "qwerky.watch"))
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
