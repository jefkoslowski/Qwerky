// Intent: LAUN-107 RICE #6 - the file index is saved to disk with the FSEvents event id it was current at, so launch loads it instead of rescanning; a saved copy that
// does not check out is ignored, and what changed while the app was closed is fixed by reading only the folders the event replay names.
use launcher_core::files::{load_snapshot, rescan_dir, save_snapshot, scan_root, set_skip_hidden, Access, RootIndex};
use launcher_core::Engine;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// `set_skip_hidden` is process-wide and a saved index records it, so tests that read or change it run one at a time.
static SERIAL: Mutex<()> = Mutex::new(());

const VOLUME: &str = "5E1A2B3C-0000-4D4D-9A9A-123456789ABC";

fn touch(p: &Path) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, b"x").unwrap();
}

/// A Downloads-like tree with realistic names, plus a scratch folder for the saved index.
fn tree(tag: &str) -> (PathBuf, PathBuf) {
    let base = std::env::temp_dir().join(format!("launcher-snapshot-{}-{}", tag, std::process::id()));
    let _ = fs::remove_dir_all(&base);
    let d = base.join("Downloads");
    touch(&d.join("foto.png"));
    touch(&d.join("Viagem/foto-praia.png"));
    touch(&d.join("Viagem/IMG_2041.HEIC"));
    touch(&d.join(".foto-oculta.png"));
    touch(&d.join("node_modules/pkg/foto.png"));
    touch(&d.join("Relatório 2026.pdf"));
    fs::create_dir_all(d.join("Safari Extra.app/Contents")).unwrap();
    (d, base.join("index"))
}

fn paths(idx: &RootIndex) -> Vec<String> {
    let mut v: Vec<String> = idx.entries.iter().map(|e| idx.path(e)).collect();
    v.sort();
    v
}

fn lowers(idx: &RootIndex) -> Vec<String> {
    let mut v: Vec<String> = idx.entries.iter().map(|e| idx.lower(e).to_string()).collect();
    v.sort();
    v
}

#[test]
fn a_saved_index_loads_with_the_same_names_paths_and_search_results() {
    let _g = SERIAL.lock().unwrap();
    set_skip_hidden(true);
    let (d, saves) = tree("roundtrip");
    let scanned = scan_root(&d, usize::MAX);
    save_snapshot(&saves, &scanned, VOLUME, 4_100_222).unwrap();

    let loaded = load_snapshot(&saves, &d, VOLUME).expect("a fresh save loads");
    assert_eq!(loaded.event_id, 4_100_222);
    assert!(!loaded.stale);
    assert_eq!(paths(&loaded.index), paths(&scanned));
    assert_eq!(lowers(&loaded.index), lowers(&scanned));

    let mut e = Engine::new(None);
    e.set_root(loaded.index);
    assert_eq!(e.search("relatorio", 3).len(), 0, "accents are not folded; same as a scan");
    assert_eq!(e.search("relatório", 1)[0].path, d.join("Relatório 2026.pdf").to_string_lossy());
    assert_eq!(e.search("safari extra", 1)[0].kind, "app");
    assert_eq!(e.search("foto-praia", 1)[0].path, d.join("Viagem/foto-praia.png").to_string_lossy());
}

#[test]
fn what_changed_while_closed_is_fixed_by_reading_only_the_folders_the_replay_names() {
    let _g = SERIAL.lock().unwrap();
    set_skip_hidden(true);
    let (d, saves) = tree("replay");
    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 77).unwrap();

    // While the app was closed: a file was deleted, one was added, and a whole folder went away.
    fs::remove_file(d.join("foto.png")).unwrap();
    touch(&d.join("Contrato assinado.pdf"));
    fs::remove_dir_all(d.join("Viagem")).unwrap();

    let loaded = load_snapshot(&saves, &d, VOLUME).unwrap();
    let fixed = rescan_dir(&loaded.index, &d, usize::MAX).expect("the downloads folder was named");
    let mut e = Engine::new(None);
    e.set_root(fixed);
    assert!(e.search("foto.png", 5).iter().all(|h| h.name != "foto.png"), "a deleted file is gone");
    assert!(e.search("foto-praia", 5).is_empty(), "everything under a deleted folder is gone");
    assert!(e.search("viagem", 5).is_empty());
    assert_eq!(e.search("contrato", 1)[0].name, "Contrato assinado.pdf");
}

#[test]
fn a_saved_index_that_does_not_check_out_is_ignored() {
    let _g = SERIAL.lock().unwrap();
    set_skip_hidden(true);
    let (d, saves) = tree("reject");
    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 9).unwrap();
    let file = fs::read_dir(&saves).unwrap().next().unwrap().unwrap().path();
    let good = fs::read(&file).unwrap();

    assert!(load_snapshot(&saves, &d, "A-DIFFERENT-VOLUME").is_none(), "event ids from another volume mean nothing");
    assert!(load_snapshot(&saves, &d.join("Viagem"), VOLUME).is_none(), "another folder has its own file");

    set_skip_hidden(false);
    assert!(load_snapshot(&saves, &d, VOLUME).is_none(), "saved with hidden names skipped, now they are wanted");
    set_skip_hidden(true);
    assert!(load_snapshot(&saves, &d, VOLUME).is_some());

    let mut flipped = good.clone();
    let mid = flipped.len() / 2;
    flipped[mid] ^= 0xFF;
    fs::write(&file, &flipped).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_none(), "a damaged byte fails the checksum");

    fs::write(&file, &good[..good.len() - 10]).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_none(), "a cut-off file");

    fs::write(&file, b"").unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_none(), "an empty file");

    fs::remove_file(&file).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_none(), "no file");
}

#[test]
fn an_index_last_read_in_full_over_a_week_ago_loads_but_is_marked_stale() {
    let _g = SERIAL.lock().unwrap();
    set_skip_hidden(true);
    let (d, saves) = tree("stale");
    let mut idx = scan_root(&d, usize::MAX);
    idx.scanned_at -= 8 * 86_400;
    save_snapshot(&saves, &idx, VOLUME, 5).unwrap();
    let loaded = load_snapshot(&saves, &d, VOLUME).unwrap();
    assert!(loaded.stale);

    // Reading one folder again is not a full read, so it must not make the index look fresh.
    let again = rescan_dir(&loaded.index, &d, usize::MAX).unwrap();
    save_snapshot(&saves, &again, VOLUME, 6).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).unwrap().stale);

    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 7).unwrap();
    assert!(!load_snapshot(&saves, &d, VOLUME).unwrap().stale, "a full walk resets it");
}

#[test]
fn a_folder_that_cannot_be_read_leaves_no_saved_index() {
    let _g = SERIAL.lock().unwrap();
    let (d, saves) = tree("missing");
    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 3).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_some());
    let gone = scan_root(&d.join("nope"), usize::MAX);
    assert_eq!(gone.access, Access::Missing);
    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 3).unwrap();
    // Same file name for the same root: saving the missing state of `d` itself removes it.
    fs::remove_dir_all(&d).unwrap();
    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 4).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_none());
}

#[test]
fn choosing_a_folder_away_deletes_its_saved_index() {
    let _g = SERIAL.lock().unwrap();
    set_skip_hidden(true);
    let (d, _) = tree("drop");
    let data = d.parent().unwrap().join("data");
    let mut e = Engine::new(Some(data.join("learned.bin")));
    let saves = e.index_dir().unwrap().to_path_buf();
    assert_eq!(saves, data.join("index"));
    save_snapshot(&saves, &scan_root(&d, usize::MAX), VOLUME, 8).unwrap();
    assert!(load_snapshot(&saves, &d, VOLUME).is_some());
    e.drop_root(&d);
    assert!(load_snapshot(&saves, &d, VOLUME).is_none());
}
