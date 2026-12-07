// Intent: LAUN-107 RICE #1 - "relatorio" must find "Relatório 2026.pdf"; CamelCase word starts count as word starts;
// fuzzy matches are scored by where the letters land and report which letters matched, so the panel can underline them.
use launcher_core::files::scan_root as scan;
use launcher_core::{AppItem, Engine, Hit};
use std::fs;

fn apps(names: &[&str]) -> Engine {
    let mut e = Engine::new(None);
    e.set_apps(names.iter().map(|n| AppItem { name: n.to_string(), path: format!("/Applications/{n}.app"), localized: Vec::new() }).collect());
    e
}

fn names(hits: &[Hit]) -> Vec<&str> {
    hits.iter().map(|h| h.name.as_str()).collect()
}

/// The matched characters of a hit's name, as the panel underlines them.
fn shown(h: &Hit) -> String {
    let chars: Vec<char> = h.name.chars().collect();
    h.indices.iter().map(|&i| chars[i as usize]).collect()
}

fn downloads(tag: &str, files: &[&str]) -> (Engine, std::path::PathBuf) {
    let d = std::env::temp_dir().join(format!("launcher-matching-{}-{}", tag, std::process::id())).join("Downloads");
    let _ = fs::remove_dir_all(d.parent().unwrap());
    for f in files {
        fs::create_dir_all(d.join(f).parent().unwrap()).unwrap();
        fs::write(d.join(f), b"x").unwrap();
    }
    let mut e = Engine::new(None);
    e.set_root(scan(&d, usize::MAX));
    (e, d)
}

#[test]
fn relatorio_finds_relatorio_with_its_accent() {
    let (e, _) = downloads("acc", &["Relatório 2026.pdf", "foto.png"]);
    let hits = e.search("relatorio", 5);
    assert_eq!(names(&hits), ["Relatório 2026.pdf"]);
    assert_eq!(hits[0].score, 900.0, "a prefix once accents are folded");
}

#[test]
fn an_accent_typed_finds_the_plain_name_too() {
    let e = apps(&["Cafe Notes", "Safari"]);
    assert_eq!(names(&e.search("café", 5)), ["Cafe Notes"]);
}

#[test]
fn a_name_stored_decomposed_as_the_file_system_does_is_found_and_keeps_its_accent_highlighted() {
    // "Relatório" with o + U+0301, as HFS+ and many apps write it.
    let (e, _) = downloads("nfd", &["Relato\u{301}rio.pdf"]);
    let hits = e.search("rto", 5);
    assert_eq!(hits.len(), 1);
    // The accent that follows a highlighted letter is highlighted with it.
    assert_eq!(shown(&hits[0]), "Rto\u{301}");
}

#[test]
fn camel_case_words_match_like_spaced_words() {
    let e = apps(&["ActivityMonitor", "Activity Log", "Monitor Tools"]);
    let hits = e.search("act mon", 5);
    assert_eq!(hits[0].name, "ActivityMonitor");
    assert_eq!(shown(&hits[0]), "ActMon");
    assert_eq!(hits[0].score, 800.0 - 2.0, "the word-prefix tier, with Activity and Monitor as the two words");
    assert!(!names(&hits).contains(&"Activity Log"), "{:?}", names(&hits));
}

#[test]
fn an_acronym_run_splits_before_its_last_capital() {
    let (e, _) = downloads("http", &["HTTPServer.swift", "Hotspot.swift"]);
    let hits = e.search("serv", 5);
    assert_eq!(hits[0].name, "HTTPServer.swift");
    assert_eq!(shown(&hits[0]), "Serv");
    assert_eq!(hits[0].score, 800.0 - 3.0, "words: HTTP, Server, swift");
}

#[test]
fn initials_of_words_outrank_scattered_letters() {
    let e = apps(&["Camera", "Banana Mixer", "Activity Monitor"]);
    let hits = e.search("am", 5);
    assert_eq!(hits[0].name, "Activity Monitor", "{:?}", names(&hits));
    assert_eq!(shown(&hits[0]), "AM");
}

#[test]
fn fuzzy_prefers_letters_together_and_at_word_starts_over_scattered_ones() {
    let e = apps(&["Xcode Instruments Helper", "Keynote Instruction Master", "Xylophone Icon Chooser"]);
    // "xinst": Xcode Instruments has X + the run "Inst" at a word start.
    let hits = e.search("xinst", 5);
    assert_eq!(hits[0].name, "Xcode Instruments Helper", "{:?}", names(&hits));
    assert_eq!(shown(&hits[0]), "XInst");
}

#[test]
fn highlighted_indices_follow_the_tier_that_matched() {
    let e = apps(&["Google Chrome", "Calculator"]);
    let prefix = e.search("goo", 5);
    assert_eq!(shown(&prefix[0]), "Goo");
    let contains = e.search("rome", 5);
    assert_eq!(prefix[0].indices, [0, 1, 2]);
    assert_eq!(contains[0].indices, [9, 10, 11, 12]);
    let tokens = e.search("g chr", 5);
    assert_eq!(tokens[0].indices, [0, 7, 8, 9]);
}

#[test]
fn learned_and_alias_hits_carry_no_indices() {
    let mut e = apps(&["Safari"]);
    e.set_alias("web", "/Applications/Safari.app");
    let h = e.search("web", 3);
    assert_eq!(h[0].reason, "alias");
    assert!(h[0].indices.is_empty());
}
