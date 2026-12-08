// Intent: LAUN-5 spec, piece 1 - ordering and learning with real app names on this Mac.
use launcher_core::{default_roots, scan, AppItem, Engine};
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
    // The delete runs on the background writer; dropping the engine waits for it to finish.
    drop(e);
    assert!(!store.exists());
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

// Intent: LAUN-107 RICE #4 - an abbreviation promotes its top result only after two consecutive picks of the same item.
#[test]
fn one_pick_does_not_promote_but_two_consecutive_picks_do() {
    let mut e = engine(None);
    let safari = e.search("saf", 1)[0].path.clone();
    e.learn("act mon", &safari);
    assert_ne!(top(&e, "act mon"), "Safari", "one pick is not enough");
    e.learn("act mon", &safari);
    let hits = e.search("act mon", 3);
    assert_eq!((hits[0].name.as_str(), hits[0].reason), ("Safari", "learned"));
}

// Intent: LAUN-107 RICE #4 - a pick of a different item in between breaks the streak.
#[test]
fn a_different_pick_in_between_resets_the_streak() {
    let mut e = engine(None);
    let safari = e.search("saf", 1)[0].path.clone();
    let notes = e.search("notes", 1)[0].path.clone();
    e.learn("sfq", &safari);
    e.learn("sfq", &notes);
    e.learn("sfq", &safari);
    assert_ne!(e.search("sfq", 3).first().map(|h| h.reason), Some("learned"), "streak was broken");
    e.learn("sfq", &safari);
    assert_eq!(e.search("sfq", 3)[0].reason, "learned");
}

// Intent: LAUN-107 RICE #4 - a promoted longer abbreviation lifts its item for its shorter prefixes; one pick does not.
// The control engine learns an unrelated abbreviation the same number of times, so the plain use-count boost cancels out.
// The lift passes weak scattered-letter matches only, so the apps are a fixed list of real ones, not this Mac's: a Mac with no other
// scattered match near the item, such as a fresh CI runner, has nothing for it to pass. For "ac", Wireless Diagnostics is the weakest
// match, two scattered matches sit just above it, and FaceTime (letters together) and Activity Monitor (name start) sit well above.
#[test]
fn a_learned_longer_abbreviation_boosts_its_shorter_prefix() {
    let apps = [
        ("Activity Monitor", "/System/Applications/Utilities/Activity Monitor.app"),
        ("FaceTime", "/System/Applications/FaceTime.app"),
        ("Pages Creator Studio", "/Applications/Pages Creator Studio.app"),
        ("Visual Studio Code", "/Applications/Visual Studio Code.app"),
        ("Wireless Diagnostics", "/System/Library/CoreServices/Applications/Wireless Diagnostics.app"),
    ];
    let path = "/System/Library/CoreServices/Applications/Wireless Diagnostics.app";
    let learned = |abbr: &str, picks: usize| {
        let mut e = Engine::new(None);
        e.set_apps(apps.iter().map(|&(name, path)| AppItem { name: name.into(), path: path.into(), localized: Vec::new() }).collect());
        for _ in 0..picks {
            e.learn(abbr, path);
        }
        e.search("ac", 10).iter().filter(|h| h.kind == "app").position(|h| h.path == path).expect("listed for ac")
    };
    assert_eq!((learned("acxyz", 1), learned("zzxyz", 1)), (4, 4), "one pick promotes nothing");
    assert_eq!((learned("acxyz", 2), learned("zzxyz", 2)), (2, 4), "two picks of acxyz lift it over the scattered matches, not over FaceTime");
}

// Intent: LAUN-107 RICE #4 - learned data saved before streaks existed keeps its promoted pairs after the format change.
#[test]
fn learned_data_from_the_previous_format_stays_promoted() {
    let store = tmp("v1");
    std::fs::create_dir_all(store.parent().unwrap()).unwrap();
    #[derive(serde::Serialize)]
    struct P { count: u32, day: u32 }
    #[derive(serde::Serialize)]
    struct D { paths: Vec<String>, aliases: Vec<(String, u32)>, abbrev: Vec<(String, Vec<(u32, P)>)>, usage: Vec<(u32, launcher_core::store::Usage)> }
    let body = postcard::to_allocvec(&D { paths: vec!["/Applications/Safari.app".into()], aliases: vec![], abbrev: vec![("sfi".into(), vec![(0, P { count: 1, day: 20000 })])], usage: vec![] }).unwrap();
    let mut bytes = b"LRN".to_vec();
    bytes.push(1);
    bytes.extend_from_slice(&crc32fast::hash(&body).to_le_bytes());
    bytes.extend_from_slice(&body);
    std::fs::write(&store, bytes).unwrap();
    let e = engine(Some(store));
    let hits = e.search("sfi", 3);
    assert_eq!((hits[0].name.as_str(), hits[0].reason), ("Safari", "learned"));
}
