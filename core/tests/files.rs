// Intent: LAUN-107 RICE #2 - generated build folders, .gitignore names and VM bundles are not indexed; cloud-only (SF_DATALESS) folders are never opened.
// Intent: LAUN-25 - a search for foto.png in ~/Downloads found nothing; names under chosen folders are indexed, hidden ones and node_modules are not,
// folders can be browsed, a refused folder is reported, and learning applies to files.
use launcher_core::files::{children, narrow, rescan_dir, rescan_dirs, scan_root as scan, Access};
use launcher_core::{AppItem, Engine};
use std::fs;
use std::path::{Path, PathBuf};

fn touch(p: &Path) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, b"x").unwrap();
}

/// A Downloads-like tree with realistic names.
fn downloads(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-files-{}-{}", tag, std::process::id())).join("Downloads");
    let _ = fs::remove_dir_all(d.parent().unwrap());
    touch(&d.join("foto.png"));
    touch(&d.join("Viagem/foto-praia.png"));
    touch(&d.join("Viagem/IMG_2041.HEIC"));
    touch(&d.join(".foto-oculta.png"));
    touch(&d.join("node_modules/pkg/foto.png"));
    touch(&d.join("Relatório 2026.pdf"));
    fs::create_dir_all(d.join("Safari Extra.app/Contents")).unwrap();
    d
}

fn engine_with(root: &Path) -> Engine {
    let mut e = Engine::new(None);
    e.set_root(scan(root, usize::MAX));
    e
}

#[test]
fn foto_png_in_downloads_is_found_with_its_path_and_kind() {
    let d = downloads("find");
    let hits = engine_with(&d).search("foto.png", 6);
    assert_eq!(hits[0].name, "foto.png");
    assert_eq!(hits[0].path, d.join("foto.png").to_string_lossy());
    assert_eq!(hits[0].kind, "file");
}

#[test]
fn hidden_names_and_node_modules_are_not_indexed() {
    let d = downloads("hidden");
    let names: Vec<String> = engine_with(&d).search("foto", 20).into_iter().map(|h| h.name).collect();
    assert_eq!(names.iter().filter(|n| n.as_str() == "foto.png").count(), 1, "{names:?}");
    assert!(!names.iter().any(|n| n.starts_with('.')), "{names:?}");
}

#[test]
fn folders_and_app_bundles_have_their_own_kinds() {
    let d = downloads("kinds");
    let e = engine_with(&d);
    assert_eq!(e.search("viagem", 1)[0].kind, "folder");
    let app = &e.search("safari extra", 1)[0];
    assert_eq!((app.name.as_str(), app.kind), ("Safari Extra", "app"));
}

#[test]
fn an_app_that_is_in_the_app_list_is_not_listed_twice() {
    let d = downloads("dedupe");
    let mut e = engine_with(&d);
    e.set_apps(vec![AppItem { name: "Safari Extra".into(), path: d.join("Safari Extra.app").to_string_lossy().into(), ..Default::default() }]);
    assert_eq!(e.search("safari extra", 5).len(), 1);
}

#[test]
fn on_a_tie_the_app_comes_before_the_file() {
    let d = downloads("tie");
    touch(&d.join("NOTES"));
    let mut e = engine_with(&d);
    e.set_apps(vec![AppItem { name: "Notes".into(), path: "/System/Applications/Notes.app".into(), ..Default::default() }]);
    let hits = e.search("notes", 5);
    assert_eq!((hits[0].kind, hits[1].kind), ("app", "file"));
}

#[test]
fn a_new_file_shows_after_the_folder_is_scanned_again() {
    let d = downloads("rescan");
    let mut e = engine_with(&d);
    assert!(e.search("contrato", 3).is_empty());
    touch(&d.join("contrato-assinado.pdf"));
    e.set_root(scan(&d, usize::MAX));
    assert_eq!(e.search("contrato", 3)[0].name, "contrato-assinado.pdf");
}

#[test]
fn choosing_a_file_after_typing_an_abbreviation_makes_it_first_next_time() {
    let d = downloads("learn");
    let mut e = engine_with(&d);
    let path = d.join("Viagem/foto-praia.png").to_string_lossy().into_owned();
    e.learn("fp", &path);
    e.learn("fp", &path);
    let hit = &e.search("fp", 3)[0];
    assert_eq!((hit.path.as_str(), hit.reason), (path.as_str(), "learned"));
}

#[test]
fn a_symbolic_link_loop_does_not_trap_the_scan() {
    let d = downloads("loop");
    std::os::unix::fs::symlink(&d, d.join("Viagem/volta")).unwrap();
    let idx = scan(&d, usize::MAX);
    assert_eq!(idx.access, Access::Ok);
    assert!(idx.names().any(|n| n == "volta"));
    assert_eq!(idx.names().filter(|n| *n == "foto.png").count(), 1, "the link's target must not be walked");
}

#[test]
fn a_refused_folder_is_denied_and_a_missing_one_is_missing() {
    let d = downloads("denied");
    let locked = d.join("Viagem");
    fs::set_permissions(&locked, std::os::unix::fs::PermissionsExt::from_mode(0o000)).unwrap();
    let denied = scan(&locked, usize::MAX);
    fs::set_permissions(&locked, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    assert_eq!((denied.access, denied.entries.len()), (Access::Denied, 0));
    assert_eq!(scan(&d.join("nao-existe"), usize::MAX).access, Access::Missing);
}

#[test]
fn browsing_lists_folders_first_and_a_query_narrows_the_list() {
    let d = downloads("browse");
    let kids = children(&d);
    let all: Vec<(String, &str)> = narrow(&kids, "", 50).into_iter().map(|(i, _)| (kids[i].name.clone(), kids[i].kind.as_str())).collect();
    assert_eq!(all[0], ("Viagem".to_string(), "folder"), "{all:?}");
    assert_eq!(all.iter().filter(|(_, k)| *k == "folder").count(), 1, "{all:?}");
    assert!(!all.iter().any(|(n, _)| n.starts_with('.') || n == "node_modules"), "{all:?}");
    let narrowed = narrow(&kids, "foto", 50);
    assert_eq!(narrowed.len(), 1);
    assert_eq!(kids[narrowed[0].0].name, "foto.png");
}

#[test]
fn an_alias_finds_a_file_whose_name_does_not_look_like_it() {
    let d = downloads("alias");
    let mut e = engine_with(&d);
    let path = d.join("Relatório 2026.pdf").to_string_lossy().into_owned();
    e.set_alias("qzx", &path);
    let hit = &e.search("qzx", 3)[0];
    assert_eq!((hit.path.as_str(), hit.reason), (path.as_str(), "alias"));
}

#[test]
fn the_scan_stops_at_its_budget() {
    let d = downloads("budget");
    assert_eq!(scan(&d, 3).entries.len(), 3);
}

#[test]
fn among_many_matches_the_best_few_are_kept_in_rank_order() {
    let d = downloads("many");
    for n in 1..=30 {
        touch(&d.join(format!("report-{n:02}.txt")));
    }
    touch(&d.join("report.txt"));
    touch(&d.join("xreport.txt"));
    let names: Vec<String> = engine_with(&d).search("report", 4).into_iter().map(|h| h.name).collect();
    assert_eq!(names, ["report.txt", "report-01.txt", "report-02.txt", "report-03.txt"]);
}

#[test]
fn a_name_longer_than_255_bytes_is_still_found() {
    let d = downloads("long");
    let name = format!("{}.txt", "写".repeat(100));
    touch(&d.join(&name));
    assert_eq!(engine_with(&d).search("写写写", 3)[0].name, name);
}

#[test]
fn a_download_in_progress_is_one_file_and_its_insides_are_not_listed() {
    let d = downloads("download");
    touch(&d.join("video.mp4.download/video.mp4"));
    let e = engine_with(&d);
    assert_eq!(e.search("video", 5).len(), 1);
    assert_eq!(e.search("video", 1)[0].kind, "file");
}

#[test]
fn a_changed_folder_is_read_again_and_the_rest_stays() {
    let d = downloads("subdir");
    touch(&d.join("Viagem/Praia/areia.png"));
    touch(&d.join("Viagem/Velho/antigo.png"));
    let old = scan(&d, usize::MAX);
    touch(&d.join("Viagem/praia-nova.png"));
    fs::remove_file(d.join("Viagem/IMG_2041.HEIC")).unwrap();
    touch(&d.join("Novo/dentro/contrato.pdf"));
    // Deleted on disk but outside the folder read again: the index keeps what it was not asked to read.
    fs::remove_file(d.join("foto.png")).unwrap();
    fs::remove_file(d.join("Viagem/Praia/areia.png")).unwrap();
    fs::remove_dir_all(d.join("Viagem/Velho")).unwrap();
    let next = rescan_dir(&old, &d.join("Viagem"), usize::MAX).unwrap();
    let names: Vec<&str> = next.names().collect();
    assert!(names.contains(&"praia-nova.png"));
    assert!(!names.contains(&"IMG_2041.HEIC"));
    assert!(names.contains(&"foto.png"), "a folder that was not named is not read again");
    assert!(!names.contains(&"contrato.pdf"));
    assert!(!names.contains(&"antigo.png") && !names.contains(&"Velho"), "a folder that was deleted takes its names with it");
    assert_eq!(names.iter().filter(|n| **n == "areia.png").count(), 1, "a folder inside the one read again keeps what the index holds, once");
    // A name kept from before is still found by its lowercase form, which is copied rather than made again.
    let mut kept = Engine::new(None);
    kept.set_root(rescan_dir(&old, &d.join("Viagem"), usize::MAX).unwrap());
    assert_eq!(kept.search("viagem", 3)[0].name, "Viagem");
    // A folder the index did not know is found through the nearest known folder above it.
    let after = rescan_dir(&next, &d.join("Novo/dentro"), usize::MAX).unwrap();
    assert!(after.names().any(|n| n == "contrato.pdf"));
    let hit = after.entries.iter().find(|e| after.name(e) == "contrato.pdf").map(|e| after.path(e)).unwrap();
    assert_eq!(hit, d.join("Novo/dentro/contrato.pdf").to_string_lossy());
}

#[test]
fn a_name_twenty_folders_deep_is_found_with_its_whole_path() {
    let d = downloads("deep");
    let deep = (1..=20).fold(d.clone(), |p, i| p.join(format!("n{i}")));
    touch(&deep.join("relatorio-fundo.pdf"));
    let hit = &engine_with(&d).search("relatorio-fundo", 3)[0];
    assert_eq!(hit.path, deep.join("relatorio-fundo.pdf").to_string_lossy());
}

#[test]
fn a_change_inside_a_hidden_node_modules_or_package_folder_is_not_read() {
    let d = downloads("ignored");
    let old = scan(&d, usize::MAX);
    for inside in ["node_modules/pkg", ".cache/x", "Safari Extra.app/Contents"] {
        assert!(rescan_dir(&old, &d.join(inside), usize::MAX).is_none(), "{inside}");
    }
    assert!(rescan_dir(&old, &d.join("Viagem"), usize::MAX).is_some());
}

#[test]
fn several_changed_folders_are_read_in_one_update_even_when_one_is_inside_another() {
    let d = downloads("batch");
    touch(&d.join("Viagem/Praia/areia.png"));
    let old = scan(&d, usize::MAX);
    touch(&d.join("Viagem/Praia/mar.png")); // inside Viagem, which is also named
    touch(&d.join("Viagem/novo-na-viagem.png"));
    touch(&d.join("novo-no-topo.png"));
    let next = rescan_dirs(&old, &[d.join("Viagem"), d.join("Viagem/Praia"), d.clone()], usize::MAX).unwrap();
    let names: Vec<&str> = next.names().collect();
    for n in ["mar.png", "areia.png", "novo-na-viagem.png", "novo-no-topo.png", "foto-praia.png"] {
        assert_eq!(names.iter().filter(|x| **x == n).count(), 1, "{n}");
    }
}

fn names_in(d: &Path) -> Vec<String> {
    scan(d, usize::MAX).names().map(String::from).collect()
}

#[test]
fn build_and_dependency_folders_are_not_indexed() {
    let d = downloads("build");
    touch(&d.join("App/DerivedData/Build/foto-derived.o"));
    touch(&d.join("App/Pods/Alamofire/foto-pod.swift"));
    touch(&d.join("py/.venv/lib/foto-venv.py"));
    touch(&d.join("rs/Cargo.toml"));
    touch(&d.join("rs/target/debug/foto-rs.d"));
    touch(&d.join("rs/src/foto-src.rs"));
    let names = names_in(&d);
    for n in ["foto-derived.o", "foto-pod.swift", "foto-venv.py", "foto-rs.d"] {
        assert!(!names.iter().any(|x| x == n), "{n} {names:?}");
    }
    assert!(names.iter().any(|x| x == "foto-src.rs"), "{names:?}");
}

#[test]
fn a_target_folder_is_indexed_unless_it_is_next_to_a_cargo_or_maven_manifest() {
    let d = downloads("target");
    touch(&d.join("Marketing/target/foto-publico.pdf"));
    touch(&d.join("jvm/pom.xml"));
    touch(&d.join("jvm/target/foto-jar.txt"));
    let names = names_in(&d);
    assert!(names.iter().any(|x| x == "foto-publico.pdf"), "{names:?}");
    assert!(!names.iter().any(|x| x == "foto-jar.txt"), "{names:?}");
}

#[test]
fn folders_a_gitignore_names_are_not_indexed_below_it_only() {
    let d = downloads("gitignore");
    touch(&d.join("site/x"));
    fs::write(d.join("site/.gitignore"), "# build output\n/dist/\nout\n*.log\n!keep\nsrc/gen\n").unwrap();
    touch(&d.join("site/dist/foto-dist.js"));
    touch(&d.join("site/pages/out/foto-out.html"));
    touch(&d.join("site/src/gen/foto-gen.rs"));
    touch(&d.join("other/dist/foto-other.js"));
    let names = names_in(&d);
    for n in ["foto-dist.js", "foto-out.html"] {
        assert!(!names.iter().any(|x| x == n), "{n} {names:?}");
    }
    // An inner slash is a pattern this index does not understand, so it never hides anything.
    for n in ["foto-gen.rs", "foto-other.js"] {
        assert!(names.iter().any(|x| x == n), "{n} {names:?}");
    }
}

#[test]
fn a_change_inside_a_gitignored_or_cargo_target_folder_is_not_read() {
    let d = downloads("ignored-rescan");
    fs::create_dir_all(d.join("rs/target/debug")).unwrap();
    touch(&d.join("rs/Cargo.toml"));
    fs::create_dir_all(d.join("site/dist/a")).unwrap();
    fs::write(d.join("site/.gitignore"), "dist\n").unwrap();
    let old = scan(&d, usize::MAX);
    assert!(rescan_dir(&old, &d.join("rs/target/debug"), usize::MAX).is_none());
    assert!(rescan_dir(&old, &d.join("site/dist/a"), usize::MAX).is_none());
    assert!(rescan_dir(&old, &d.join("site"), usize::MAX).is_some());
}

#[test]
fn virtual_machine_bundles_are_one_file_and_their_insides_are_not_listed() {
    let d = downloads("vm");
    touch(&d.join("Windows 11.pvm/foto-disk.hdd"));
    touch(&d.join("Ubuntu.utm/Data/foto-img.qcow2"));
    touch(&d.join("Mac.vmwarevm/foto-vmdk.vmdk"));
    let hits = engine_with(&d).search("windows 11", 5);
    assert_eq!((hits[0].name.as_str(), hits[0].kind), ("Windows 11.pvm", "file"));
    let names = names_in(&d);
    assert!(!names.iter().any(|x| x.starts_with("foto-disk") || x.starts_with("foto-img") || x.starts_with("foto-vmdk")), "{names:?}");
}

/// A home with the standard folders and realistic contents, plus the default chosen folders scanned into an engine.
fn home_with_places(tag: &str) -> (PathBuf, Engine) {
    let h = std::env::temp_dir().join(format!("launcher-places-{}-{}", tag, std::process::id())).join("jeferson");
    let _ = fs::remove_dir_all(h.parent().unwrap());
    for d in ["Desktop", "Documents/Projetos", "Downloads/Viagem", "Pictures", "Music", "Movies", "Library/Mobile Documents/com~apple~CloudDocs"] {
        fs::create_dir_all(h.join(d)).unwrap();
    }
    touch(&h.join("Downloads/foto.png"));
    let mut e = Engine::new(None);
    for d in ["Desktop", "Documents", "Downloads", "Pictures"] {
        e.set_root(scan(&h.join(d), usize::MAX));
    }
    e.set_home(Some(h.clone()));
    (h, e)
}

// Intent: LAUN-192 / the captain's report "se busco pela pasta downloads não encontra nada" - typing a folder name finds the folder itself.
#[test]
fn typing_downloads_finds_the_downloads_folder_itself() {
    let (h, e) = home_with_places("find");
    for (query, folder) in [
        ("downloads", "Downloads"),
        ("Downloads", "Downloads"),
        ("documents", "Documents"),
        ("desktop", "Desktop"),
        ("pictures", "Pictures"),
        ("music", "Music"),
        ("movies", "Movies"),
        ("jeferson", "jeferson"),
        ("icloud drive", "iCloud Drive"),
    ] {
        let hits = e.search(query, 6);
        let hit = hits.iter().find(|x| x.name == folder).unwrap_or_else(|| panic!("{query}: {hits:?}"));
        assert_eq!(hit.kind, "folder", "{query}");
        let want = if folder == "iCloud Drive" { h.join("Library/Mobile Documents/com~apple~CloudDocs") } else if folder == "jeferson" { h.clone() } else { h.join(folder) };
        assert_eq!(hit.path, want.to_string_lossy(), "{query}");
    }
}

#[test]
fn a_folder_inside_a_chosen_folder_is_listed_once() {
    let (h, e) = home_with_places("once");
    let hits = e.search("viagem", 6);
    assert_eq!(hits.iter().filter(|x| x.path == h.join("Downloads/Viagem").to_string_lossy()).count(), 1, "{hits:?}");
}

#[test]
fn a_chosen_folder_outside_home_is_found_by_name() {
    let d = downloads("chosen");
    let mut e = engine_with(&d);
    e.set_home(None);
    let hits = e.search("downloads", 6);
    assert_eq!((hits[0].name.as_str(), hits[0].kind, hits[0].path.as_str()), ("Downloads", "folder", d.to_string_lossy().as_ref()));
}

// Intent: the folder is also found by the name Finder shows (Brazilian Portuguese shows Desktop as Mesa).
#[test]
fn finder_display_names_find_the_standard_folders() {
    use launcher_core::places::finder_names;
    let names = finder_names(Path::new("/System/Library/CoreServices/SystemFolderLocalizations"), &["pt-BR".to_string()]);
    assert_eq!(names.get("Desktop").map(String::as_str), Some("Mesa"));
    assert_eq!(names.get("Pictures").map(String::as_str), Some("Imagens"));
    let (h, mut e) = home_with_places("finder");
    e.set_finder_names(names);
    for (query, folder) in [("mesa", "Desktop"), ("imagens", "Pictures"), ("música", "Music"), ("filmes", "Movies")] {
        let hits = e.search(query, 6);
        let hit = hits.iter().find(|x| x.path == h.join(folder).to_string_lossy()).unwrap_or_else(|| panic!("{query}: {hits:?}"));
        assert_eq!(hit.name, folder, "the shown name stays the file-system one");
    }
}
