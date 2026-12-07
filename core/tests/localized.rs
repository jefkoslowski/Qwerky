// Intent: LAUN-107 RICE #12 - apps are found by their localized display names (InfoPlist.loctable) and
// the Cryptex app folder (where Safari lives) is scanned without listing an app twice. Values below are
// Apple's own Calculator names read from /System/Applications/Calculator.app; macOS-only, like the other tests.
use launcher_core::{default_roots, scan, Engine};
use std::path::{Path, PathBuf};
use std::process::Command;

const CRYPTEX: &str = "/System/Cryptexes/App/System/Applications";

fn dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-loc-{}-{}", tag, std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// An `.app` folder whose loctable is `json` converted to a binary property list, as Apple ships them.
fn app_with_loctable(root: &Path, name: &str, json: &str) -> PathBuf {
    let app = root.join(format!("{name}.app"));
    let res = app.join("Contents/Resources");
    std::fs::create_dir_all(&res).unwrap();
    let src = root.join(format!("{name}.json"));
    std::fs::write(&src, json).unwrap();
    let st = Command::new("plutil").args(["-convert", "binary1", "-o"]).arg(res.join("InfoPlist.loctable")).arg(&src).status().unwrap();
    assert!(st.success());
    app
}

const CALCULATOR: &str = r#"{
  "pt_BR": {"CFBundleDisplayName": "Calculadora", "CFBundleName": "Calculadora"},
  "ja": {"CFBundleDisplayName": "計算機"},
  "ru": {"CFBundleDisplayName": "Калькулятор"},
  "de": {"CFBundleName": "Rechner"},
  "en": {"CFBundleDisplayName": "Calculator"},
  "fr": {"MDItemKeywords": "calcul"}
}"#;

fn top(e: &Engine, q: &str) -> String {
    e.search(q, 5).first().map(|h| h.name.clone()).unwrap_or_default()
}

#[test]
fn localized_names_are_read_and_the_plain_name_is_left_out() {
    let d = dir("read");
    let app = app_with_loctable(&d, "Calculator", CALCULATOR);
    let mut names = launcher_core::localized::display_names(&app, "Calculator");
    names.sort();
    assert_eq!(names, ["Calculadora", "Rechner", "Калькулятор", "計算機"]);
}

#[test]
fn a_name_in_any_language_finds_the_app_and_shows_its_plain_name() {
    let d = dir("find");
    app_with_loctable(&d, "Calculator", CALCULATOR);
    let mut e = Engine::new(None);
    e.set_apps(scan(&[d]));
    for q in ["calculadora", "calcul", "rechner", "калькулятор", "計算機", "Calculator"] {
        let hits = e.search(q, 5);
        assert_eq!(hits.first().map(|h| h.name.as_str()), Some("Calculator"), "query {q}");
    }
    assert!(e.search("planilha", 5).is_empty());
}

/// Names as macOS 27 ships them in Screenshot.app's and Bluetooth File Exchange.app's loctables; the Dutch one carries Apple's soft hyphen.
const SCREENSHOT: &str = r#"{
  "nl": {"CFBundleDisplayName": "Scherm\u00ADafbeelding", "CFBundleName": "Scherm\u00ADafbeelding"},
  "de": {"CFBundleDisplayName": "Bildschirmfoto"},
  "pt_BR": {"CFBundleDisplayName": "Captura de Tela"},
  "en": {"CFBundleDisplayName": "Screenshot"}
}"#;
const BLUETOOTH_FILE_EXCHANGE: &str = r#"{
  "it": {"CFBundleName": "Scambio File Bluetooth"},
  "pt_BR": {"CFBundleName": "Intercâmbio de Arquivos Bluetooth"},
  "en": {"CFBundleName": "Bluetooth File Exchange"}
}"#;

// Intent: a defect fix. "safe" listed these two apps for the scattered s-a-f-e in "Schermafbeelding" and "Scambio File Bluetooth",
// with nothing on their rows to say why, and pushed a file named "Safari Bookmarks ..." out of the six rows the panel shows.
#[test]
fn a_name_in_another_language_does_not_match_by_scattered_letters() {
    let d = dir("scattered");
    app_with_loctable(&d, "Screenshot", SCREENSHOT);
    app_with_loctable(&d, "Bluetooth File Exchange", BLUETOOTH_FILE_EXCHANGE);
    let mut e = Engine::new(None);
    e.set_apps(scan(&[d]));
    let names = |q: &str| e.search(q, 5).into_iter().map(|h| h.name).collect::<Vec<_>>();
    assert_eq!(names("safe"), Vec::<String>::new());
    // The tiers just above scattered letters still read the same names: a run inside one, and the initials of its words.
    assert_eq!(names("afbeelding"), ["Screenshot"]);
    assert_eq!(names("cdt"), ["Screenshot"]);
}

#[test]
fn soft_hyphens_in_a_localized_name_do_not_hide_it() {
    let d = dir("shy");
    app_with_loctable(&d, "Calendar", "{\"de\": {\"CFBundleDisplayName\": \"Ka\\u00ADlender\"}}");
    let mut e = Engine::new(None);
    e.set_apps(scan(&[d]));
    assert_eq!(top(&e, "kalender"), "Calendar");
}

#[test]
fn an_unreadable_or_missing_loctable_leaves_the_app_listed_with_no_extra_names() {
    let d = dir("bad");
    let app = d.join("Broken.app");
    std::fs::create_dir_all(app.join("Contents/Resources")).unwrap();
    std::fs::write(app.join("Contents/Resources/InfoPlist.loctable"), b"bplist00\x00garbage that is not a plist at all, but long enough").unwrap();
    let plain = d.join("Plain.app");
    std::fs::create_dir_all(&plain).unwrap();
    let apps = scan(&[d]);
    assert_eq!(apps.iter().map(|a| a.name.as_str()).collect::<Vec<_>>(), ["Broken", "Plain"]);
    assert!(apps.iter().all(|a| a.localized.is_empty()));
}

#[test]
fn a_named_pipe_in_place_of_a_loctable_is_skipped_without_blocking() {
    let d = dir("fifo");
    let app = d.join("Pipe.app");
    std::fs::create_dir_all(app.join("Contents/Resources")).unwrap();
    assert!(Command::new("mkfifo").arg(app.join("Contents/Resources/InfoPlist.loctable")).status().unwrap().success());
    assert!(launcher_core::localized::display_names(&app, "Pipe").is_empty());
}

#[test]
fn the_real_calculator_is_found_by_its_portuguese_and_japanese_names() {
    let mut e = Engine::new(None);
    e.set_apps(scan(&default_roots()));
    assert_eq!(top(&e, "calculadora"), "Calculator");
    assert_eq!(top(&e, "計算機"), "Calculator");
}

#[test]
fn the_cryptex_folder_is_a_default_root_and_lists_safari_once() {
    assert!(default_roots().iter().any(|r| r == Path::new(CRYPTEX)));
    if !Path::new(CRYPTEX).join("Safari.app").is_dir() {
        return;
    }
    let direct = scan(&[PathBuf::from(CRYPTEX)]);
    assert!(direct.iter().any(|a| a.name == "Safari"));
    let all = scan(&default_roots());
    assert_eq!(all.iter().filter(|a| a.name == "Safari").count(), 1);
}
