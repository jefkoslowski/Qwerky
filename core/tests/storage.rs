// Intent: LAUN-10 spec - learned.bin is compact and capped, a bad file is set aside and reported
// (never replaced by an empty one), and the old learned.json is migrated.
use launcher_core::store::{Learned, MAX_PAIRS};
use launcher_core::{AppItem, Engine};
use std::fs;
use std::path::PathBuf;

fn dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-storage-{}-{}", name, std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

fn engine(store: PathBuf) -> Engine {
    let mut e = Engine::new(Some(store));
    e.set_apps(vec![
        AppItem { name: "Safari".into(), path: "/Applications/Safari.app".into(), ..Default::default() },
        AppItem { name: "Calculator".into(), path: "/System/Applications/Calculator.app".into(), ..Default::default() },
    ]);
    e
}

#[test]
fn unreadable_file_is_set_aside_and_reported_not_overwritten() {
    let d = dir("bad");
    let bin = d.join("learned.bin");
    let mut e = engine(bin.clone());
    e.learn("sfi", "/Applications/Safari.app");
    drop(e);
    let good = fs::read(&bin).unwrap();
    fs::write(&bin, &good[..good.len() - 3]).unwrap(); // cut 3 bytes, as LAUN-13 reproduced

    let mut e = engine(bin.clone());
    assert!(e.warning().is_some_and(|w| w.contains("could not be read")), "{:?}", e.warning());
    let aside: Vec<_> = fs::read_dir(&d).unwrap().flatten().filter(|f| f.file_name().to_string_lossy().contains(".bad-")).collect();
    assert_eq!(aside.len(), 1);
    assert_eq!(fs::read(aside[0].path()).unwrap(), good[..good.len() - 3]);
    e.learn("cal", "/System/Applications/Calculator.app"); // next choice must not touch the set-aside copy
    drop(e);
    assert_eq!(fs::read(aside[0].path()).unwrap(), good[..good.len() - 3]);
}

#[test]
fn learned_json_is_migrated_to_bin_and_removed() {
    let d = dir("migrate");
    fs::write(
        d.join("learned.json"),
        r#"{"aliases":{"calc":"/System/Applications/Calculator.app"},"abbrev":{"sfi":{"/Applications/Safari.app":3}},"usage":{"/Applications/Safari.app":{"count":3,"last":1760000000}}}"#,
    )
    .unwrap();
    let e = engine(d.join("learned.bin"));
    assert!(e.warning().is_none());
    let hits = e.search("sfi", 2);
    assert_eq!((hits[0].name.as_str(), hits[0].reason), ("Safari", "learned"));
    assert_eq!(e.search("calc", 1)[0].reason, "alias");
    assert!(d.join("learned.bin").exists());
    assert!(!d.join("learned.json").exists());
}

#[test]
fn unreadable_json_is_kept_and_reported() {
    let d = dir("badjson");
    fs::write(d.join("learned.json"), "{not json").unwrap();
    let e = engine(d.join("learned.bin"));
    assert!(e.warning().is_some());
    assert!(!d.join("learned.json").exists());
    assert_eq!(fs::read_dir(&d).unwrap().flatten().filter(|f| f.file_name().to_string_lossy().starts_with("learned.json.bad-")).count(), 1);
}

#[test]
fn pairs_are_capped_and_file_stays_small() {
    let d = dir("cap");
    let bin = d.join("learned.bin");
    let mut e = engine(bin.clone());
    for i in 0..1500 {
        let path = if i % 2 == 0 { "/Applications/Safari.app" } else { "/System/Applications/Calculator.app" };
        e.learn(&format!("q{i}"), path);
    }
    drop(e);
    let bytes = fs::read(&bin).unwrap();
    let l = Learned::decode(&bytes).unwrap();
    assert!(l.pair_count() <= MAX_PAIRS, "{}", l.pair_count());
    assert!(l.pair_count() > MAX_PAIRS - MAX_PAIRS / 10);
    assert!(bytes.len() < 20_000, "{}", bytes.len());
}

#[test]
fn eviction_drops_the_weakest_pairs_first() {
    let d = dir("evict");
    let mut e = engine(d.join("learned.bin"));
    for _ in 0..5 {
        e.learn("keep", "/Applications/Safari.app");
    }
    for i in 0..MAX_PAIRS {
        e.learn(&format!("once{i}"), "/System/Applications/Calculator.app");
    }
    assert_eq!(e.search("keep", 1)[0].reason, "learned");
}

#[test]
fn forget_removes_the_file() {
    let d = dir("forget");
    let bin = d.join("learned.bin");
    let mut e = engine(bin.clone());
    e.learn("sfi", "/Applications/Safari.app");
    e.forget();
    drop(e);
    assert!(!bin.exists());
}
