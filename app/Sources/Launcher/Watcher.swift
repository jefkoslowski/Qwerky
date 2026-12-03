import CoreServices
import Foundation

private final class WatchBox: @unchecked Sendable {
    let onChange: @Sendable () -> Void
    init(_ f: @escaping @Sendable () -> Void) { onChange = f }
}

/// Calls `onChange` (debounced by FSEvents latency) when files change under the roots: apps installed or removed, or anything in a folder the file index reads.
final class AppWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let box: WatchBox

    init(roots: [String], onChange: @escaping @Sendable () -> Void) {
        box = WatchBox(onChange)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            Unmanaged<WatchBox>.fromOpaque(info!).takeUnretainedValue().onChange()
        }
        let existing = roots.filter { FileManager.default.fileExists(atPath: $0) }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, existing as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        stream = s
        FSEventStreamSetDispatchQueue(s, DispatchQueue(label: "launcher.watch"))
        FSEventStreamStart(s)
    }
}
