import Darwin
import Foundation

/// Timings of the work the person waits for, kept for the last few hundred uses, and the app's memory; shown in Settings > Advanced & diagnostics.
final class Metrics: @unchecked Sendable {
    static let shared = Metrics()
    enum Kind { case show, key }
    private let lock = NSLock()
    private var samples: [Kind: [Double]] = [.show: [], .key: []]
    private static let keep = 300

    func record(_ kind: Kind, since start: UInt64) {
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        lock.lock(); defer { lock.unlock() }
        var a = samples[kind] ?? []
        a.append(ms)
        if a.count > Self.keep { a.removeFirst(a.count - Self.keep) }
        samples[kind] = a
    }

    /// Median and slowest 1% in milliseconds; nil before the first use.
    func stats(_ kind: Kind) -> (p50: Double, p99: Double)? {
        lock.lock(); defer { lock.unlock() }
        guard let a = samples[kind]?.sorted(), !a.isEmpty else { return nil }
        return (a[(a.count - 1) / 2], a[Int(Double(a.count - 1) * 0.99)])
    }

    /// Memory the app has in use, as Activity Monitor's Memory column counts it.
    static var footprintMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }
}
