import AppKit
import Darwin

/// Automatic meter: prints p95 of main-thread work to show the panel and to refresh the list per key,
/// in milliseconds and in 60 Hz frames, plus idle footprint and CPU.
@MainActor
func runMeasure(panel: PanelController) async {
    func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }
    func p95(_ a: [Double]) -> Double { a.sorted()[Int(Double(a.count - 1) * 0.95)] }
    func ms(_ block: () -> Void) -> Double {
        let t = DispatchTime.now().uptimeNanoseconds
        block()
        return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
    }
    var showT: [Double] = [], keyT: [Double] = []
    for _ in 0..<60 {
        showT.append(ms { panel.show(); panel.panel.displayIfNeeded() })
        for q in ["s", "sa", "saf", "safa"] { keyT.append(ms { panel.update(query: q); panel.panel.displayIfNeeded() }) }
        panel.hide()
        try? await Task.sleep(for: .milliseconds(250))
    }
    let frame = 1000.0 / 60
    print(String(format: "show_p95_ms=%.2f frames=%.2f (limit 2)", p95(showT), p95(showT) / frame))
    print(String(format: "key_p95_ms=%.2f frames=%.2f (limit 1)", p95(keyT), p95(keyT) / frame))
    let cpu0 = clock()
    try? await Task.sleep(for: .seconds(5))
    let cpu = Double(clock() - cpu0) / Double(CLOCKS_PER_SEC) / 5 * 100
    print(String(format: "idle_footprint_mb=%.1f (limit 50)", footprintMB()))
    print(String(format: "idle_cpu_pct=%.2f", cpu))
}
