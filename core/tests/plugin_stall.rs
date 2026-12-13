// Intent: LAUN-231 item 11 - one slow call (a system stall) must not turn a plugin off; the limit counts CPU time.
// Its own test binary: the CPU hogs below would stretch the wall time of the other plugin tests if they ran alongside.
use launcher_core::plugins::PluginHost;
use std::fs;
use std::time::{Duration, Instant};

#[test]
fn a_stalled_system_does_not_turn_a_plugin_off_but_a_runaway_loop_still_does() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    let root = std::env::temp_dir().join(format!("launcher-plugin-stall-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    // Roughly 20 ms of CPU; the loop count is fixed so only the wall clock changes under load.
    let script = "return { query = function() local s = 0 for i = 1, 100000 do s = s + math.sqrt(i) end return { { title = 'done' } } end }";
    for (folder, name, body) in [("work", "Work", script), ("spin", "Spin", "return { query = function() while true do end end }")] {
        fs::create_dir_all(root.join(folder)).unwrap();
        fs::write(root.join(folder).join("plugin.toml"), format!("name = \"{name}\"\nversion = \"1\"\n")).unwrap();
        fs::write(root.join(folder).join("main.luau"), body).unwrap();
    }
    let mut h = PluginHost::with_limit(Some(&root), Duration::from_millis(50));
    let t = Instant::now();
    let idle = h.search("x");
    let idle_wall = t.elapsed();
    assert!(idle.hits.iter().any(|x| x.title == "done"), "{:?}", idle.warnings);
    assert!(idle.warnings.iter().any(|w| w.contains("Spin turned off")));

    // Starve the plugin's thread of CPU until its wall time passes the limit while its CPU time stays the same.
    let stop = Arc::new(AtomicBool::new(false));
    let cores = std::thread::available_parallelism().map_or(4, |n| n.get());
    let hogs: Vec<_> = (0..cores * 6)
        .map(|_| {
            let stop = stop.clone();
            std::thread::spawn(move || while !stop.load(Ordering::Relaxed) { std::hint::spin_loop() })
        })
        .collect();
    let mut slowed = false;
    for _ in 0..20 {
        let mut h = PluginHost::with_limit(Some(&root), Duration::from_millis(50));
        let t = Instant::now();
        let r = h.search("x");
        slowed |= t.elapsed() > Duration::from_millis(50) + idle_wall.min(Duration::from_millis(1));
        assert!(r.hits.iter().any(|x| x.title == "done"), "Work was turned off after {:?} of wall time: {:?}", t.elapsed(), r.warnings);
    }
    stop.store(true, Ordering::Relaxed);
    for j in hogs {
        j.join().unwrap();
    }
    assert!(slowed, "the load never stretched the call past the limit, so this run proved nothing");
}
