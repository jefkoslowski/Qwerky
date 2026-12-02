// Intent: LAUN-5 spec, piece 1 - ordering and learning with real app names on this Mac.
use launcher_core::{default_roots, scan, Engine};
use std::path::PathBuf;

fn engine(store: Option<PathBuf>) -> Engine {
    let mut e = Engine::new(store);
    e.set_apps(scan(&default_roots()));
    e
}

fn top(e: &Engine, q: &str) -> String {
    e.search(q, 5).first().map(|h| h.name.clone()).unwrap_or_default()
}

fn tmp(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-test-{}-{}", name, std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    d.join("learned.bin")
}

#[test]
fn saf_puts_safari_first() {
    assert_eq!(top(&engine(None), "saf"), "Safari");
}

#[test]
fn act_mon_puts_activity_monitor_first() {
    assert_eq!(top(&engine(None), "act mon"), "Activity Monitor");
}

#[test]
fn chr_puts_chrome_before_claude_code_url_handler() {
    let e = engine(None);
    let names: Vec<String> = e.search("chr", 20).into_iter().map(|h| h.name).collect();
    let chrome = names.iter().position(|n| n == "Google Chrome").expect("chrome listed");
    if let Some(h) = names.iter().position(|n| n == "Claude Code URL Handler") {
        assert!(chrome < h, "{names:?}");
    }
    assert_eq!(names[0], "Google Chrome");
}

#[test]
fn choosing_safari_for_sfi_makes_sfi_return_safari_first_after_restart() {
    let store = tmp("learn");
    let mut e = engine(Some(store.clone()));
    let safari = e.search("saf", 1)[0].path.clone();
    e.learn("sfi", &safari);
    drop(e);
    let e2 = engine(Some(store));
    let hits = e2.search("sfi", 3);
    assert_eq!(hits[0].name, "Safari");
    assert_eq!(hits[0].reason, "learned");
}

#[test]
fn alias_ranks_above_everything_and_forget_clears_it() {
    let store = tmp("alias");
    let mut e = engine(Some(store.clone()));
    let calc = e.search("calculator", 1)[0].path.clone();
    e.set_alias("saf", &calc);
    assert_eq!(top(&e, "saf"), "Calculator");
    e.forget();
    assert_eq!(top(&e, "saf"), "Safari");
    assert!(!store.exists());
}

#[test]
fn scan_finds_app_in_user_applications() {
    let names: Vec<String> = scan(&default_roots()).into_iter().map(|a| a.name).collect();
    assert!(names.contains(&"Claude Code URL Handler".to_string()));
}

// Intent: LAUN-21 - typing "finder" finds Finder, which lives only in /System/Library/CoreServices.
#[test]
fn finder_puts_finder_first() {
    assert_eq!(top(&engine(None), "finder"), "Finder");
}

// Intent: LAUN-21 - the CoreServices/Applications utilities (Keychain Access, Archive Utility) are launchable.
#[test]
fn keychain_puts_keychain_access_first() {
    assert_eq!(top(&engine(None), "keychain"), "Keychain Access");
}

// Intent: LAUN-19 part 1 - the "opened ... learned (N uses)" notice reads how often an abbreviation chose an app.
#[test]
fn uses_counts_choices_of_one_abbreviation_for_one_app() {
    let mut e = Engine::new(None);
    e.learn("sfi", "/Applications/Safari.app");
    e.learn("SFI ", "/Applications/Safari.app");
    e.learn("saf", "/Applications/Safari.app");
    e.learn("sfi", "/Applications/Notes.app");
    assert_eq!(e.uses("sfi", "/Applications/Safari.app"), 2);
    assert_eq!(e.uses("SFI ", "/Applications/Safari.app"), 2);
    assert_eq!(e.uses("saf", "/Applications/Safari.app"), 1);
    assert_eq!(e.uses("sfi", "/Applications/Mail.app"), 0);
}
