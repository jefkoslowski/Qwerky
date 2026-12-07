// Intent: LAUN-107 RICE #13 - file queries take scoped operators (ext:, kind:, modified:, !exclude) and a pasted path opens that item directly,
// with ~, quotes and Terminal's backslash-escaped spaces normalized.
use launcher_core::files::scan_root as scan;
use launcher_core::operators::{normalize_path, parse};
use launcher_core::{AppItem, Engine};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

fn touch_aged(p: &Path, days_ago: u64) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    let f = fs::File::create(p).unwrap();
    f.set_modified(SystemTime::now() - Duration::from_secs(days_ago * 86_400 + 600)).unwrap();
}

/// A Downloads folder with realistic names and ages.
fn tree(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-ops-{}-{}", tag, std::process::id())).join("Downloads");
    let _ = fs::remove_dir_all(d.parent().unwrap());
    touch_aged(&d.join("Relatório 2026.pdf"), 0);
    touch_aged(&d.join("Relatório antigo.pdf"), 90);
    touch_aged(&d.join("relatorio-draft.pdf"), 1);
    touch_aged(&d.join("Relatório.docx"), 2);
    touch_aged(&d.join("foto-praia.png"), 3);
    touch_aged(&d.join("Relatório fotos/capa.jpg"), 40);
    fs::create_dir_all(d.join("Safari Extra.app/Contents")).unwrap();
    d
}

fn engine_with(d: &Path) -> Engine {
    let mut e = Engine::new(None);
    e.set_root(scan(d, usize::MAX));
    e
}

fn names(e: &Engine, q: &str) -> Vec<String> {
    let mut n: Vec<String> = e.search(q, 20).into_iter().map(|h| h.name).collect();
    n.sort();
    n
}

#[test]
fn ext_limits_the_matches_to_those_extensions() {
    let e = engine_with(&tree("ext"));
    assert_eq!(names(&e, "relat ext:pdf"), ["Relatório 2026.pdf", "Relatório antigo.pdf", "relatorio-draft.pdf"]);
    assert_eq!(names(&e, "relat ext:.pdf,docx"), ["Relatório 2026.pdf", "Relatório antigo.pdf", "Relatório.docx", "relatorio-draft.pdf"]);
}

#[test]
fn kind_folder_and_kind_app_pick_those_kinds() {
    let e = engine_with(&tree("kind"));
    assert_eq!(names(&e, "relat kind:folder"), ["Relatório fotos"]);
    assert_eq!(names(&e, "kind:app"), ["Safari Extra"]);
    assert_eq!(names(&e, "kind:images ext:png"), ["foto-praia.png"]);
    assert_eq!(names(&e, "kind:image"), ["capa.jpg", "foto-praia.png"]);
}

#[test]
fn an_exclusion_drops_names_extensions_and_kinds() {
    let e = engine_with(&tree("not"));
    assert_eq!(names(&e, "relat ext:pdf !antigo"), ["Relatório 2026.pdf", "relatorio-draft.pdf"]);
    assert_eq!(names(&e, "relat !ext:pdf !kind:folder"), ["Relatório.docx"]);
}

#[test]
fn modified_keeps_files_inside_the_window() {
    let e = engine_with(&tree("date"));
    assert_eq!(names(&e, "relat modified:week ext:pdf"), ["Relatório 2026.pdf", "relatorio-draft.pdf"]);
    assert_eq!(names(&e, "relat ext:pdf modified:30d"), ["Relatório 2026.pdf", "relatorio-draft.pdf"]);
    assert_eq!(names(&e, "relat ext:pdf modified:year"), ["Relatório 2026.pdf", "Relatório antigo.pdf", "relatorio-draft.pdf"]);
    assert_eq!(names(&e, "relat ext:pdf modified:<2000-01-01"), Vec::<String>::new());
}

#[test]
fn an_operator_alone_lists_newest_first() {
    let e = engine_with(&tree("alone"));
    let order: Vec<String> = e.search("ext:pdf modified:year", 5).into_iter().map(|h| h.name).collect();
    assert_eq!(order, ["Relatório 2026.pdf", "relatorio-draft.pdf", "Relatório antigo.pdf"]);
}

#[test]
fn operators_also_filter_apps() {
    let d = tree("apps");
    let mut e = engine_with(&d);
    e.set_apps(vec![AppItem { name: "Safari".into(), path: d.join("Safari Extra.app").to_string_lossy().into(), ..Default::default() }]);
    assert_eq!(names(&e, "saf kind:app"), ["Safari"]);
    assert!(names(&e, "saf ext:pdf").is_empty());
    assert!(names(&e, "saf kind:folder").is_empty());
}

#[test]
fn words_that_are_not_operators_stay_in_the_name_text() {
    let (text, f) = parse("ext: kind:banana modified:someday ! !: relat", 1_800_000_000);
    assert_eq!(text, "ext: kind:banana modified:someday ! !: relat");
    assert!(f.is_empty());
}

#[test]
fn a_calendar_date_is_an_operator_and_a_malformed_one_is_text() {
    let (text, f) = parse("modified:2026-03-14 relat", 1_800_000_000);
    assert!((text.as_str(), f.needs_date()) == ("relat", true));
    let (text, g) = parse("modified:2026-02-30x", 1_800_000_000);
    assert!((text.as_str(), g.needs_date()) == ("modified:2026-02-30x", false));
}

#[test]
fn a_pasted_path_opens_that_item_first() {
    let d = tree("path");
    let file = d.join("Relatório 2026.pdf");
    let mut e = engine_with(&d);
    e.set_apps(vec![AppItem { name: "Safari".into(), path: "/Applications/Safari.app".into(), ..Default::default() }]);
    let want = file.to_string_lossy().into_owned();
    for typed in [want.clone(), format!("\"{want}\""), format!("'{want}'"), want.replace(' ', "\\ "), format!("file://{}", want.replace(' ', "%20").replace('ó', "%C3%B3"))] {
        let top = &e.search(&typed, 5)[0];
        assert_eq!((top.path.as_str(), top.name.as_str(), top.kind), (want.as_str(), "Relatório 2026.pdf", "file"), "typed {typed}");
    }
    assert_eq!(e.search(&d.to_string_lossy(), 5)[0].kind, "folder");
    assert_eq!(e.search(&d.join("Safari Extra.app").to_string_lossy(), 5)[0].name, "Safari Extra");
}

#[test]
fn a_path_that_does_not_exist_opens_nothing() {
    let d = tree("missing");
    let e = engine_with(&d);
    assert!(e.search(&d.join("nao-existe.pdf").to_string_lossy(), 5).is_empty());
}

#[test]
fn tilde_is_the_home_folder() {
    // The only test that changes HOME.
    std::env::set_var("HOME", "/Users/ana");
    assert_eq!(normalize_path("~/Downloads/Relatório 2026.pdf").as_deref(), Some("/Users/ana/Downloads/Relatório 2026.pdf"));
    assert_eq!(normalize_path("  “~/Desktop/”  ").as_deref(), Some("/Users/ana/Desktop"));
    assert_eq!(normalize_path("~").as_deref(), Some("/Users/ana"));
    assert_eq!(normalize_path("~ana/x"), None);
    assert_eq!(normalize_path("relatorio.pdf"), None);
}
