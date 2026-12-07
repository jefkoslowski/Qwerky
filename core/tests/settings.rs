// Intent: LAUN-19 part 3 - the Settings tabs: Learning (counts, top abbreviations, forget one or all, keep history for, off switch),
// Shortcuts & aliases (list, remove), Plugins (list with versions and permissions, inspect before install, reload) and Index (hidden names, chosen folders).
use launcher_core::files::{scan_root, set_index_roots, set_skip_hidden};
use launcher_core::plugins::{inspect, PluginHost};
use launcher_core::{index_roots_for_tests, AppItem, Engine};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// The hidden-name switch and the chosen folders are process-wide, so the tests that change them run one at a time.
static GLOBAL: Mutex<()> = Mutex::new(());

fn dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-settings-{}-{}", name, std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

fn engine() -> Engine {
    let mut e = Engine::new(None);
    e.set_apps(vec![
        AppItem { name: "Safari".into(), path: "/Applications/Safari.app".into(), ..Default::default() },
        AppItem { name: "Calculator".into(), path: "/System/Applications/Calculator.app".into(), ..Default::default() },
    ]);
    e
}

#[test]
fn learning_counts_and_most_used_abbreviations_come_most_used_first() {
    let mut e = engine();
    for _ in 0..3 {
        e.learn("sfi", "/Applications/Safari.app");
    }
    e.learn("cal", "/System/Applications/Calculator.app");
    let s = e.learning_stats(8);
    assert_eq!(s.abbreviations, 2);
    assert_eq!(s.launches, 4);
    assert_eq!(s.top[0], ("sfi".to_string(), "/Applications/Safari.app".to_string(), 3));
    assert_eq!(s.top[1].0, "cal");
    assert_eq!(e.learning_stats(1).top.len(), 1);
}

#[test]
fn forgetting_one_abbreviation_keeps_the_others() {
    let mut e = engine();
    e.learn("sfi", "/Applications/Safari.app");
    e.learn("cal", "/System/Applications/Calculator.app");
    e.forget_abbreviation("SFI");
    assert_eq!(e.uses("sfi", "/Applications/Safari.app"), 0);
    assert_eq!(e.uses("cal", "/System/Applications/Calculator.app"), 1);
}

#[test]
fn forgetting_one_item_drops_its_abbreviations_and_count_and_keeps_the_rest() {
    // LAUN-19 part 4: ⌘K "Forget what was learned about this item".
    let mut e = engine();
    e.learn("sfi", "/Applications/Safari.app");
    e.learn("web", "/Applications/Safari.app");
    e.learn("cal", "/System/Applications/Calculator.app");
    e.set_alias("s", "/Applications/Safari.app");
    e.forget_item("/Applications/Safari.app");
    assert_eq!(e.uses("sfi", "/Applications/Safari.app"), 0);
    assert_eq!(e.uses("web", "/Applications/Safari.app"), 0);
    assert_eq!(e.uses("cal", "/System/Applications/Calculator.app"), 1);
    assert_eq!(e.learning_stats(8).launches, 1);
    assert_eq!(e.aliases(), vec![("s".to_string(), "/Applications/Safari.app".to_string())]);
}

#[test]
fn forgetting_what_was_learned_keeps_aliases_but_forget_erases_them_too() {
    let mut e = engine();
    e.learn("sfi", "/Applications/Safari.app");
    e.set_alias("web", "/Applications/Safari.app");
    e.forget_learning();
    assert_eq!(e.learning_stats(8).abbreviations, 0);
    assert_eq!(e.learning_stats(8).launches, 0);
    assert_eq!(e.aliases(), vec![("web".to_string(), "/Applications/Safari.app".to_string())]);
    e.forget();
    assert!(e.aliases().is_empty());
}

#[test]
fn removing_an_alias_removes_only_it() {
    let mut e = engine();
    e.set_alias("web", "/Applications/Safari.app");
    e.set_alias("calc", "/System/Applications/Calculator.app");
    e.remove_alias("web");
    assert_eq!(e.aliases(), vec![("calc".to_string(), "/System/Applications/Calculator.app".to_string())]);
}

#[test]
fn learning_off_records_nothing_and_on_records_again() {
    let mut e = engine();
    e.set_learning(false);
    e.learn("sfi", "/Applications/Safari.app");
    assert_eq!(e.learning_stats(8).launches, 0);
    e.set_learning(true);
    e.learn("sfi", "/Applications/Safari.app");
    assert_eq!(e.learning_stats(8).launches, 1);
}

#[test]
fn keep_history_drops_nothing_recent_and_everything_with_a_zero_window() {
    let mut e = engine();
    e.learn("sfi", "/Applications/Safari.app");
    e.prune(Some(30));
    assert_eq!(e.learning_stats(8).abbreviations, 1, "used today, inside 30 days");
    e.prune(None);
    assert_eq!(e.learning_stats(8).abbreviations, 1, "forever keeps everything");
}

#[test]
fn keep_history_drops_pairs_older_than_window_and_keeps_recent_ones() {
    // Intent: LAUN-91 piece 5 - Keep learned data (30 days, 1 year, Forever) drops older pairs.
    use launcher_core::store::{today, Learned, Pair};
    let d = dir("prune-age");
    let store_path = d.join("learned.bin");
    let mut l = Learned::default();
    let now_day = today();
    l.abbrev.entry("old".into()).or_default().insert("/Applications/Safari.app".into(), Pair { count: 5, day: now_day.saturating_sub(45), streak: 2 });
    l.abbrev.entry("new".into()).or_default().insert("/System/Applications/Calculator.app".into(), Pair { count: 2, day: now_day.saturating_sub(5), streak: 2 });
    fs::write(&store_path, l.encode()).unwrap();

    let mut e = Engine::new(Some(store_path));
    e.set_apps(vec![
        AppItem { name: "Safari".into(), path: "/Applications/Safari.app".into(), ..Default::default() },
        AppItem { name: "Calculator".into(), path: "/System/Applications/Calculator.app".into(), ..Default::default() },
    ]);
    assert_eq!(e.learning_stats(8).abbreviations, 2);
    e.prune(Some(30));
    assert_eq!(e.uses("old", "/Applications/Safari.app"), 0);
    assert_eq!(e.uses("new", "/System/Applications/Calculator.app"), 2);
    assert_eq!(e.learning_stats(8).abbreviations, 1);
}

#[test]
fn plugin_list_names_version_permissions_and_limits() {
    let h = PluginHost::new(None);
    let l = h.list();
    assert_eq!(l.call_ms, 50);
    assert_eq!(l.memory_mb, 16);
    let names: Vec<&str> = l.plugins.iter().map(|p| p.name.as_str()).collect();
    assert_eq!(names, ["Calculator", "Emoji", "Unit converter"]);
    assert!(l.plugins.iter().all(|p| p.version == "1.0.0" && p.permissions == ["clipboard"] && p.origin == "built-in"));
}

#[test]
fn unit_converter_converts_and_ignores_mismatched_kinds() {
    let mut h = PluginHost::new(None);
    let t = |h: &mut PluginHost, q: &str| h.search(q).hits.into_iter().filter(|x| x.plugin == "Unit converter").map(|x| x.title).collect::<Vec<_>>();
    assert_eq!(t(&mut h, "5 km to mi"), ["= 3.10686 mi"]);
    assert_eq!(t(&mut h, "70 kg in lb"), ["= 154.324 lb"]);
    assert_eq!(t(&mut h, "98.6 f to c"), ["= 37 c"]);
    assert!(t(&mut h, "5 km to kg").is_empty());
    assert!(t(&mut h, "safari").is_empty());
}

#[test]
fn inspect_reads_a_plugin_folder_and_refuses_one_that_cannot_load() {
    let d = dir("inspect");
    fs::write(d.join("plugin.toml"), "name = \"Shout\"\nversion = \"0.2.0\"\npermissions = [\"clipboard\"]\n").unwrap();
    fs::write(d.join("main.luau"), "return { query = function(q) return {} end }").unwrap();
    let v = inspect(&d);
    assert_eq!((v["name"].as_str(), v["version"].as_str(), v["permissions"][0].as_str()), (Some("Shout"), Some("0.2.0"), Some("clipboard")));
    fs::write(d.join("plugin.toml"), "name = \"Shout\"\nversion = \"0.2.0\"\npermissions = [\"network\"]\n").unwrap();
    assert!(inspect(&d)["error"].as_str().unwrap().contains("unknown permission"));
    assert!(inspect(&d.join("missing"))["error"].is_string());
}

#[test]
fn reload_picks_up_a_plugin_added_to_the_folder() {
    let d = dir("reload");
    let mut h = PluginHost::new(Some(&d));
    assert_eq!(h.list().plugins.len(), 3);
    let p = d.join("shout");
    fs::create_dir_all(&p).unwrap();
    fs::write(p.join("plugin.toml"), "name = \"Shout\"\nversion = \"0.2.0\"\n").unwrap();
    fs::write(p.join("main.luau"), "return { query = function(q) if q == \"hi\" then return { { title = \"HI\" } } end return {} end }").unwrap();
    h.reload();
    let l = h.list();
    assert_eq!(l.plugins.last().map(|p| (p.name.as_str(), p.origin.as_str())), Some(("Shout", "shout")));
    assert_eq!(h.search("hi").hits[0].title, "HI");
}

#[test]
fn hidden_names_are_indexed_only_when_the_person_allows_it() {
    let _g = GLOBAL.lock().unwrap();
    let d = dir("hidden");
    fs::write(d.join(".env"), b"x").unwrap();
    fs::write(d.join("notes.txt"), b"x").unwrap();
    assert_eq!(scan_root(&d, usize::MAX).entries.len(), 1);
    set_skip_hidden(false);
    let with = scan_root(&d, usize::MAX).entries.len();
    set_skip_hidden(true);
    assert_eq!(with, 2);
}

#[test]
fn chosen_folders_replace_the_defaults_and_null_restores_them() {
    let _g = GLOBAL.lock().unwrap();
    let before = index_roots_for_tests();
    set_index_roots(Some(vec![PathBuf::from("/tmp/a"), PathBuf::from("/tmp/b")]));
    assert_eq!(index_roots_for_tests(), [Path::new("/tmp/a"), Path::new("/tmp/b")]);
    set_index_roots(None);
    assert_eq!(index_roots_for_tests(), before);
}

#[test]
fn qwerky_index_dirs_overrides_defaults_and_legacy_launcher_index_dirs() {
    // Intent: LAUN-130 - QWERKY_INDEX_DIRS replaces defaults and takes precedence over legacy LAUNCHER_INDEX_DIRS.
    let _g = GLOBAL.lock().unwrap();
    let prev_q = std::env::var_os("QWERKY_INDEX_DIRS");
    let prev_l = std::env::var_os("LAUNCHER_INDEX_DIRS");
    set_index_roots(None);

    std::env::remove_var("QWERKY_INDEX_DIRS");
    std::env::set_var("LAUNCHER_INDEX_DIRS", "/tmp/legacy-one:/tmp/legacy-two");
    assert_eq!(index_roots_for_tests(), [Path::new("/tmp/legacy-one"), Path::new("/tmp/legacy-two")]);

    std::env::set_var("QWERKY_INDEX_DIRS", "/tmp/qwerky-one:/tmp/qwerky-two");
    assert_eq!(index_roots_for_tests(), [Path::new("/tmp/qwerky-one"), Path::new("/tmp/qwerky-two")]);

    match prev_q {
        Some(v) => std::env::set_var("QWERKY_INDEX_DIRS", v),
        None => std::env::remove_var("QWERKY_INDEX_DIRS"),
    }
    match prev_l {
        Some(v) => std::env::set_var("LAUNCHER_INDEX_DIRS", v),
        None => std::env::remove_var("LAUNCHER_INDEX_DIRS"),
    }
}

#[test]
fn dropping_a_folder_removes_its_names() {
    let d = dir("drop");
    fs::write(d.join("a.txt"), b"x").unwrap();
    let mut e = engine();
    e.set_root(scan_root(&d, usize::MAX));
    assert_eq!(e.file_count(), 1);
    e.drop_root(&d);
    assert_eq!(e.file_count(), 0);
}
