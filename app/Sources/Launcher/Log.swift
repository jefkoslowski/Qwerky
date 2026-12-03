import Foundation

enum LogLevel: String, CaseIterable, Sendable {
    case off = "Off", errors = "Errors", debug = "Debug"
}

/// A plain text log in `~/Library/Logs/Launcher` (`LAUNCHER_LOG_DIR` replaces the folder, for tests). Nothing leaves the Mac.
final class Log: @unchecked Sendable {
    static let shared = Log()
    private let lock = NSLock()
    private var level: LogLevel = .errors
    /// Larger than this, the file moves to `launcher.log.1` and a new one starts, so logs never grow without bound.
    private static let maxBytes = 1_000_000

    static var directory: String {
        ProcessInfo.processInfo.environment["LAUNCHER_LOG_DIR"] ?? NSHomeDirectory() + "/Library/Logs/Launcher"
    }
    static var file: String { directory + "/launcher.log" }

    func setLevel(_ l: LogLevel) { lock.lock(); level = l; lock.unlock() }

    func error(_ text: String) { write(text, "ERROR", needs: .errors) }
    func debug(_ text: String) { write(text, "DEBUG", needs: .debug) }

    private func write(_ text: String, _ tag: String, needs: LogLevel) {
        lock.lock(); defer { lock.unlock() }
        // Debug includes errors; Errors includes only errors; Off writes nothing.
        guard level != .off, needs == .errors || level == .debug else { return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Self.directory, withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: Self.file))?[.size] as? Int, size > Self.maxBytes {
            try? fm.removeItem(atPath: Self.file + ".1")
            try? fm.moveItem(atPath: Self.file, toPath: Self.file + ".1")
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(tag) \(text)\n"
        if let h = FileHandle(forWritingAtPath: Self.file) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
        } else {
            fm.createFile(atPath: Self.file, contents: Data(line.utf8))
        }
    }
}
