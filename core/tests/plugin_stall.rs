// The plugin time limit counts CPU time; these tests own how it is measured.
use launcher_core::plugins::PluginHost;
use std::fs;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

const LIMIT: Duration = Duration::from_millis(50);

extern "C" {
    fn pthread_self() -> usize;
    fn pthread_mach_thread_np(thread: usize) -> u32;
    fn thread_suspend(thread: u32) -> i32;
    fn thread_resume(thread: u32) -> i32;
    static mach_task_self_: u32;
    fn task_info(task: u32, flavor: i32, info: *mut i32, count: *mut u32) -> i32;
}

/// A plugin folder per (folder, name, script) under a fresh folder of its own.
fn plugins(tag: &str, list: &[(&str, &str, &str)]) -> std::path::PathBuf {
    let root = std::env::temp_dir().join(format!("launcher-plugin-{tag}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    for (folder, name, body) in list {
        fs::create_dir_all(root.join(folder)).unwrap();
        fs::write(root.join(folder).join("plugin.toml"), format!("name = \"{name}\"\nversion = \"1\"\n")).unwrap();
        fs::write(root.join(folder).join("main.luau"), body).unwrap();
    }
    root
}

/// System calls this process has made so far, Mach and BSD together.
fn system_calls() -> i64 {
    const TASK_EVENTS_INFO: i32 = 2;
    // task_events_info: faults, pageins, cow_faults, messages_sent, messages_received, syscalls_mach, syscalls_unix, csw.
    let mut info = [0i32; 8];
    let mut count = info.len() as u32;
    // SAFETY: `info` holds `count` integers, the size of task_events_info.
    assert_eq!(unsafe { task_info(mach_task_self_, TASK_EVENTS_INFO, info.as_mut_ptr(), &mut count) }, 0);
    info[5] as i64 + info[6] as i64
}

// Intent: one slow call (a system stall) must not turn a plugin off, while a runaway loop still is.
// The stall stops the plugin's thread from another thread, as a debugger or a busy system does: wall time passes while
// the thread uses no CPU. Competing for the CPU instead makes the result depend on how the machine counts CPU time it
// shares, which differs on a virtual machine such as a CI runner.
#[test]
fn a_stalled_system_does_not_turn_a_plugin_off_but_a_runaway_loop_still_does() {
    // Under 2 ms of CPU on Apple silicon, up to 4 ms when stopped repeatedly, far under the limit; the loop count is
    // fixed so only the wall clock changes.
    let work = "return { query = function() local s = 0 for i = 1, 100000 do s = s + math.sqrt(i) end return { { title = 'done' } } end }";
    let root = plugins("stall", &[("work", "Work", work), ("spin", "Spin", "return { query = function() while true do end end }")]);
    let mut h = PluginHost::with_limit(Some(&root), LIMIT);
    let first = h.search("x");
    assert!(first.hits.iter().any(|x| x.title == "done"), "{:?}", first.warnings);
    assert!(first.warnings.iter().any(|w| w.contains("Spin turned off")), "{:?}", first.warnings);

    // Spin is off now, so a search runs Work alone and its wall time is Work's.
    // SAFETY: both calls only name the calling thread.
    let me = unsafe { pthread_mach_thread_np(pthread_self()) };
    let done = Arc::new(AtomicBool::new(false));
    let staller = {
        let done = done.clone();
        // Stops this thread for twice the limit, then lets it run about 1 ms, less than Work's CPU time, so a stop lands
        // inside Work; a search a late wake-up let finish unstopped is run again below.
        // The staller takes no lock and allocates nothing, so it cannot wait on something the stopped thread holds.
        std::thread::spawn(move || {
            while !done.load(Ordering::Relaxed) {
                // SAFETY: `me` names a live thread of this process; every suspension is matched by a resume.
                assert_eq!(unsafe { thread_suspend(me) }, 0);
                std::thread::sleep(LIMIT * 2);
                assert_eq!(unsafe { thread_resume(me) }, 0);
                std::thread::sleep(Duration::from_millis(1));
            }
        })
    };
    let mut calls = Vec::new();
    for _ in 0..20 {
        let t = Instant::now();
        let r = h.search("x");
        let wall = t.elapsed();
        let stalled = wall > LIMIT;
        calls.push((wall, r));
        if stalled {
            break;
        }
    }
    done.store(true, Ordering::Relaxed);
    staller.join().unwrap();
    for (wall, r) in &calls {
        assert!(r.hits.iter().any(|x| x.title == "done"), "Work was turned off after {wall:?} of wall time: {:?}", r.warnings);
    }
    assert!(calls.iter().any(|(wall, _)| *wall > LIMIT), "no stop landed inside Work, so this run proved nothing: {:?}", calls.iter().map(|c| c.0).collect::<Vec<_>>());
    let _ = fs::remove_dir_all(&root);
}

// Intent: a plugin is charged for its own code, not for the limit's checks. Reading the CPU clock at every loop
// iteration made one system call per iteration and cost a simple loop about 30 times its own CPU.
#[test]
fn checking_the_time_limit_makes_no_system_call_per_loop_iteration() {
    let root = plugins("checks", &[("work", "Work", "return { query = function() local s = 0 for i = 1, 100000 do s = s + i end return { { title = 'done' } } end }")]);
    let mut h = PluginHost::with_limit(Some(&root), LIMIT);
    let before = system_calls();
    let r = h.search("x");
    let made = system_calls() - before;
    assert!(r.hits.iter().any(|x| x.title == "done"), "{:?}", r.warnings);
    // Far below one per iteration; the other test in this file may make a few of its own meanwhile.
    assert!(made < 1_000, "100,000 loop iterations made {made} system calls");
    let _ = fs::remove_dir_all(&root);
}
