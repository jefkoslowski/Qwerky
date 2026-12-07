//! C interface used by the Swift app. Every returned string must be released with `lc_free`.
//!
//! A Rust panic must never unwind into Swift. Every function runs inside `guard`, which catches it, remembers the message for
//! `lc_take_panic` and returns a harmless fallback: null, zero, or an empty JSON value of the shape the caller decodes.
//! `scripts/gen-bindings.sh` generates `launcher_core.h` from the signatures below and `Wire.swift` from the `//@wire` types,
//! so the C and Swift sides cannot drift from this file. Keep each signature on one line.

use crate::sync::lock;
use crate::{default_roots, files, scan, Engine};
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

/// The engine, and a counter that `lc_cancel_search` raises: a file search that sees it change since it started was typed past and stops.
pub struct Handle(Mutex<Engine>, AtomicU64);

/// The newest unreported panic: the function it happened in and its message.
static LAST_PANIC: Mutex<Option<String>> = Mutex::new(None);

/// Runs `f`, turning a panic into `fallback()` and a message for `lc_take_panic`.
pub(crate) fn guard<T>(name: &str, fallback: impl FnOnce() -> T, f: impl FnOnce() -> T) -> T {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(v) => v,
        Err(payload) => {
            let why = payload.downcast_ref::<&str>().map(|m| m.to_string()).or_else(|| payload.downcast_ref::<String>().cloned()).unwrap_or_else(|| "unknown panic".into());
            *lock(&LAST_PANIC) = Some(format!("{name}: {why}"));
            fallback()
        }
    }
}

/// A C string for `text`; a NUL inside it would make `CString::new` fail, so those bytes are dropped.
fn cstr(text: String) -> *mut c_char {
    let clean = if text.contains('\0') { text.replace('\0', "") } else { text };
    CString::new(clean).unwrap_or_default().into_raw()
}

fn json_out<T: serde::Serialize + ?Sized>(v: &T, empty: &str) -> *mut c_char {
    cstr(serde_json::to_string(v).unwrap_or_else(|_| empty.into()))
}

fn s(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// The newest panic caught at this boundary, then cleared; an empty string when there was none.
#[no_mangle]
pub extern "C" fn lc_take_panic() -> *mut c_char {
    cstr(lock(&LAST_PANIC).take().unwrap_or_default())
}

/// `store_path` may be null for an engine that does not persist. Never returns null unless the engine cannot be built at all.
#[no_mangle]
pub extern "C" fn lc_new(store_path: *const c_char) -> *mut Handle {
    let build = |store: Option<PathBuf>| {
        let mut e = Engine::new(store);
        e.set_apps(scan(&default_roots()));
        Box::into_raw(Box::new(Handle(Mutex::new(e), AtomicU64::new(0))))
    };
    let store = if store_path.is_null() { None } else { Some(PathBuf::from(s(store_path))) };
    // A store that panics while loading must not leave the app without a search: fall back to an engine that does not persist.
    guard("lc_new", || guard("lc_new", std::ptr::null_mut, || build(None)), || build(store))
}

#[no_mangle]
pub extern "C" fn lc_free_handle(h: *mut Handle) {
    guard("lc_free_handle", || (), || {
        if !h.is_null() {
            drop(unsafe { Box::from_raw(h) });
        }
    })
}

/// Rescans the app folders; returns the number of apps found.
#[no_mangle]
pub extern "C" fn lc_rescan(h: *mut Handle) -> usize {
    guard("lc_rescan", || 0, || {
        let apps = scan(&default_roots());
        let n = apps.len();
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).set_apps(apps);
        }
        n
    })
}

/// JSON array of app hits (`Hit`). Instant: files are searched by `lc_search_all`.
#[no_mangle]
pub extern "C" fn lc_search(h: *mut Handle, query: *const c_char, limit: usize) -> *mut c_char {
    guard("lc_search", || cstr("[]".into()), || match unsafe { h.as_ref() } {
        Some(h) => json_out(&lock(&h.0).search_apps(&s(query), limit), "[]"),
        None => cstr("[]".into()),
    })
}

/// Like `lc_search` with files and folders ranked in. The file search runs without the engine's lock, so it never holds up `lc_search`.
/// A call to `lc_cancel_search` while it runs makes it stop early and return `[]`; the caller drops that answer, since it already has a newer query.
#[no_mangle]
pub extern "C" fn lc_search_all(h: *mut Handle, query: *const c_char, limit: usize) -> *mut c_char {
    guard("lc_search_all", || cstr("[]".into()), || {
        let q = s(query);
        match unsafe { h.as_ref() } {
            Some(h) => {
                let started = h.1.load(Ordering::SeqCst);
                let (apps, view) = {
                    let e = lock(&h.0);
                    (e.search_apps(&q, limit), e.files_view())
                };
                match view.search_until(&q, limit, &|| h.1.load(Ordering::SeqCst) != started) {
                    Some(files) => json_out(&crate::merge(apps, files, limit), "[]"),
                    None => cstr("[]".into()),
                }
            }
            None => cstr("[]".into()),
        }
    })
}

/// Tells the file searches running now that the person typed past them: each stops at its next check and returns `[]`. Call it when the query changes, before starting the next search.
#[no_mangle]
pub extern "C" fn lc_cancel_search(h: *mut Handle) {
    guard("lc_cancel_search", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            h.1.fetch_add(1, Ordering::SeqCst);
        }
    })
}

/// JSON array of the chosen folders whose names are indexed (strings).
#[no_mangle]
pub extern "C" fn lc_index_roots() -> *mut c_char {
    guard("lc_index_roots", || cstr("[]".into()), || {
        let v: Vec<String> = files::index_roots().iter().map(|p| p.to_string_lossy().into_owned()).collect();
        json_out(&v, "[]")
    })
}

/// Reads the names under `root` (every chosen folder when null) and swaps them in; the walk holds no lock.
/// Returns the number of names now indexed.
#[no_mangle]
pub extern "C" fn lc_index_scan(h: *mut Handle, root: *const c_char) -> usize {
    guard("lc_index_scan", || 0, || {
        let roots = if root.is_null() { files::index_roots() } else { vec![PathBuf::from(s(root))] };
        let Some(h) = (unsafe { h.as_ref() }) else { return 0 };
        for r in roots {
            let budget = files::TOTAL_NAMES.saturating_sub(lock(&h.0).file_count_except(&r));
            let scanned = files::scan_root(&r, budget);
            lock(&h.0).set_root(scanned);
        }
        let n = lock(&h.0).file_count();
        n
    })
}

/// Reads again only the folders in `changed_json` (a JSON array of paths) under the chosen folder `root`, in one update, keeping every other name as it is. Returns the number of names now indexed.
#[no_mangle]
pub extern "C" fn lc_index_rescan(h: *mut Handle, root: *const c_char, changed_json: *const c_char) -> usize {
    guard("lc_index_rescan", || 0, || {
        let Some(h) = (unsafe { h.as_ref() }) else { return 0 };
        let root = PathBuf::from(s(root));
        let (old, others) = {
            let e = lock(&h.0);
            (e.root_index(&root), e.file_count_except(&root))
        };
        let budget = files::TOTAL_NAMES.saturating_sub(others);
        let next = match old {
            Some(old) => files::rescan_dirs(&old, &serde_json::from_str::<Vec<PathBuf>>(&s(changed_json)).unwrap_or_default(), budget),
            None => Some(files::scan_root(&root, budget)),
        };
        let mut e = lock(&h.0);
        if let Some(next) = next {
            e.set_root(next);
        }
        e.file_count()
    })
}

/// Swaps in the saved names of `root` when its saved copy is intact and was made on the volume `volume`. Returns JSON `{"event_id", "stale"}` (the change stream
/// resumes after that id; stale means the folder should be read in full again meanwhile), or null when nothing usable was saved.
#[no_mangle]
pub extern "C" fn lc_index_load(h: *mut Handle, root: *const c_char, volume: *const c_char) -> *mut c_char {
    guard("lc_index_load", std::ptr::null_mut, || {
        let Some(h) = (unsafe { h.as_ref() }) else { return std::ptr::null_mut() };
        let dir = lock(&h.0).index_dir().map(|d| d.to_path_buf());
        let Some(loaded) = dir.and_then(|d| files::load_snapshot(&d, std::path::Path::new(&s(root)), &s(volume))) else { return std::ptr::null_mut() };
        let out = format!("{{\"event_id\":{},\"stale\":{}}}", loaded.event_id, loaded.stale);
        lock(&h.0).set_root(loaded.index);
        cstr(out)
    })
}

/// Saves the names held for `root`, current as of `event_id` on `volume`. The write runs on the calling thread and holds no lock. Returns whether it was saved.
#[no_mangle]
pub extern "C" fn lc_index_save(h: *mut Handle, root: *const c_char, volume: *const c_char, event_id: u64) -> bool {
    guard("lc_index_save", || false, || {
        let Some(h) = (unsafe { h.as_ref() }) else { return false };
        let (dir, idx) = {
            let e = lock(&h.0);
            (e.index_dir().map(|d| d.to_path_buf()), e.root_index(std::path::Path::new(&s(root))))
        };
        match (dir, idx) {
            (Some(d), Some(i)) => files::save_snapshot(&d, &i, &s(volume), event_id).is_ok(),
            _ => false,
        }
    })
}

/// JSON array of `FolderStatus`.
#[no_mangle]
pub extern "C" fn lc_index_status(h: *mut Handle) -> *mut c_char {
    guard("lc_index_status", || cstr("[]".into()), || match unsafe { h.as_ref() } {
        Some(h) => json_out(&lock(&h.0).index_status(), "[]"),
        None => cstr("[]".into()),
    })
}

/// The folder being browsed, read once by `lc_browse_read` so a keystroke narrows a list in memory instead of reading the disk.
static LISTING: Mutex<Option<(String, Vec<files::Child>)>> = Mutex::new(None);

/// Reads the visible children of `dir`; call it off the main thread.
#[no_mangle]
pub extern "C" fn lc_browse_read(dir: *const c_char) {
    guard("lc_browse_read", || (), || {
        let d = s(dir);
        let kids = files::children(std::path::Path::new(&d));
        *lock(&LISTING) = Some((d, kids));
    })
}

/// JSON array of `Hit` for the children read by `lc_browse_read` for `dir`, narrowed by `query`; none when another folder is held.
#[no_mangle]
pub extern "C" fn lc_browse(dir: *const c_char, query: *const c_char, limit: usize) -> *mut c_char {
    guard("lc_browse", || cstr("[]".into()), || {
        let d = s(dir);
        let query = s(query);
        let q = crate::Query::new(&query);
        let hits: Vec<crate::Hit> = match &*lock(&LISTING) {
            Some((held, kids)) if *held == d => files::narrow(kids, &query, limit)
                .into_iter()
                .map(|(i, score)| crate::Hit { name: kids[i].name.clone(), path: kids[i].path.clone(), score, reason: "match", kind: kids[i].kind.as_str(), indices: crate::match_indices(&q, &kids[i].lower, &kids[i].name) })
                .collect(),
            _ => Vec::new(),
        };
        json_out(&hits, "[]")
    })
}

#[no_mangle]
pub extern "C" fn lc_learn(h: *mut Handle, query: *const c_char, path: *const c_char) {
    guard("lc_learn", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).learn(&s(query), &s(path));
        }
    })
}

/// How many times `path` was chosen after typing `query`.
#[no_mangle]
pub extern "C" fn lc_uses(h: *mut Handle, query: *const c_char, path: *const c_char) -> u32 {
    guard("lc_uses", || 0, || unsafe { h.as_ref() }.map_or(0, |h| lock(&h.0).uses(&s(query), &s(path))))
}

#[no_mangle]
pub extern "C" fn lc_set_alias(h: *mut Handle, alias: *const c_char, path: *const c_char) {
    guard("lc_set_alias", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).set_alias(&s(alias), &s(path));
        }
    })
}

#[no_mangle]
pub extern "C" fn lc_forget(h: *mut Handle) {
    guard("lc_forget", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).forget();
        }
    })
}

/// Warning text when the learned-data file could not be read at start, else an empty string.
#[no_mangle]
pub extern "C" fn lc_warning(h: *mut Handle) -> *mut c_char {
    guard("lc_warning", || cstr(String::new()), || {
        let w = unsafe { h.as_ref() }.and_then(|h| lock(&h.0).warning().map(String::from)).unwrap_or_default();
        cstr(w)
    })
}

#[no_mangle]
pub extern "C" fn lc_free(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) });
    }
}

/// JSON `Resolved` for theme `id`; `user_dir` may be null. Falls back to the default theme with a warning. Empty when even that failed.
#[no_mangle]
pub extern "C" fn lc_theme_resolve(id: *const c_char, user_dir: *const c_char) -> *mut c_char {
    guard("lc_theme_resolve", || cstr(String::new()), || {
        let dir = if user_dir.is_null() { None } else { Some(PathBuf::from(s(user_dir))) };
        json_out(&crate::theme::resolve(&s(id), dir.as_deref()), "")
    })
}

/// JSON array of `ThemeInfo`: built-in themes, then files in `user_dir`.
#[no_mangle]
pub extern "C" fn lc_theme_list(user_dir: *const c_char) -> *mut c_char {
    guard("lc_theme_list", || cstr("[]".into()), || {
        let dir = if user_dir.is_null() { None } else { Some(PathBuf::from(s(user_dir))) };
        json_out(&crate::theme::list(dir.as_deref()), "[]")
    })
}

pub struct PluginHandle(Mutex<crate::plugins::PluginHost>);

/// Plugin host with its own lock, so a slow plugin never holds up `lc_search`. `user_dir` may be null.
/// A host that cannot load its plugins is returned empty rather than null.
#[no_mangle]
pub extern "C" fn lp_new(user_dir: *const c_char) -> *mut PluginHandle {
    let dir = if user_dir.is_null() { None } else { Some(PathBuf::from(s(user_dir))) };
    let build = |d: Option<&std::path::Path>| Box::into_raw(Box::new(PluginHandle(Mutex::new(crate::plugins::PluginHost::new(d)))));
    guard("lp_new", || guard("lp_new", std::ptr::null_mut, || build(None)), || build(dir.as_deref()))
}

#[no_mangle]
pub extern "C" fn lp_free_handle(h: *mut PluginHandle) {
    guard("lp_free_handle", || (), || {
        if !h.is_null() {
            drop(unsafe { Box::from_raw(h) });
        }
    })
}

/// JSON `PluginResults`; warnings are those raised by this search.
#[no_mangle]
pub extern "C" fn lp_search(h: *mut PluginHandle, query: *const c_char) -> *mut c_char {
    const EMPTY: &str = "{\"hits\":[],\"warnings\":[]}";
    guard("lp_search", || cstr(EMPTY.into()), || match unsafe { h.as_ref() } {
        Some(h) => json_out(&lock(&h.0).search(&s(query)), EMPTY),
        None => cstr(EMPTY.into()),
    })
}

/// JSON array of warnings (strings) from loading plugins, then from any search so far.
#[no_mangle]
pub extern "C" fn lp_warnings(h: *mut PluginHandle) -> *mut c_char {
    guard("lp_warnings", || cstr("[]".into()), || match unsafe { h.as_ref() } {
        Some(h) => json_out(lock(&h.0).warnings(), "[]"),
        None => cstr("[]".into()),
    })
}

/// Replaces the folders whose names are indexed with the JSON array `roots_json`; `"null"` goes back to the defaults.
#[no_mangle]
pub extern "C" fn lc_set_index_roots(roots_json: *const c_char) {
    guard("lc_set_index_roots", || (), || files::set_index_roots(serde_json::from_str::<Option<Vec<PathBuf>>>(&s(roots_json)).unwrap_or(None)))
}

/// Stops indexing `root` and drops its names.
#[no_mangle]
pub extern "C" fn lc_index_drop(h: *mut Handle, root: *const c_char) {
    guard("lc_index_drop", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).drop_root(std::path::Path::new(&s(root)));
        }
    })
}

#[no_mangle]
pub extern "C" fn lc_set_skip_hidden(skip: bool) {
    guard("lc_set_skip_hidden", || (), || files::set_skip_hidden(skip))
}

/// One abbreviation the user typed for an item, and how many times it was chosen.
//@wire
#[derive(serde::Serialize)]
pub struct LearnedRow {
    pub abbreviation: String,
    pub path: String,
    pub times: u32,
}

/// What Settings > Learning shows.
//@wire
#[derive(serde::Serialize)]
pub struct Learning {
    /// Typed abbreviations that are remembered for an item.
    pub abbreviations: usize,
    /// Times an item was opened since learning began.
    pub launches: u64,
    /// The most used abbreviations, most used first.
    pub top: Vec<LearnedRow>,
}

/// JSON `Learning` with at most `top` rows.
#[no_mangle]
pub extern "C" fn lc_learning_stats(h: *mut Handle, top: usize) -> *mut c_char {
    const EMPTY: &str = "{\"abbreviations\":0,\"launches\":0,\"top\":[]}";
    guard("lc_learning_stats", || cstr(EMPTY.into()), || match unsafe { h.as_ref() } {
        Some(h) => {
            let st = lock(&h.0).learning_stats(top);
            let top = st.top.into_iter().map(|(abbreviation, path, times)| LearnedRow { abbreviation, path, times }).collect();
            json_out(&Learning { abbreviations: st.abbreviations, launches: st.launches, top }, EMPTY)
        }
        None => cstr(EMPTY.into()),
    })
}

#[no_mangle]
pub extern "C" fn lc_set_learning(h: *mut Handle, on: bool) {
    guard("lc_set_learning", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).set_learning(on);
        }
    })
}

/// Drops what is older than `days`; 0 keeps everything.
#[no_mangle]
pub extern "C" fn lc_prune(h: *mut Handle, days: u32) {
    guard("lc_prune", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).prune(if days == 0 { None } else { Some(days) });
        }
    })
}

#[no_mangle]
pub extern "C" fn lc_forget_abbreviation(h: *mut Handle, abbrev: *const c_char) {
    guard("lc_forget_abbreviation", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).forget_abbreviation(&s(abbrev));
        }
    })
}

/// Forgets what was learned about one item; aliases stay.
#[no_mangle]
pub extern "C" fn lc_forget_item(h: *mut Handle, path: *const c_char) {
    guard("lc_forget_item", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).forget_item(&s(path));
        }
    })
}

/// Forgets abbreviations and counts; aliases stay.
#[no_mangle]
pub extern "C" fn lc_forget_learning(h: *mut Handle) {
    guard("lc_forget_learning", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).forget_learning();
        }
    })
}

/// A shortcut word and the path it opens.
//@wire
#[derive(serde::Serialize)]
pub struct AliasRow {
    pub alias: String,
    pub path: String,
}

/// JSON array of `AliasRow`, sorted by alias.
#[no_mangle]
pub extern "C" fn lc_aliases(h: *mut Handle) -> *mut c_char {
    guard("lc_aliases", || cstr("[]".into()), || match unsafe { h.as_ref() } {
        Some(h) => {
            let rows: Vec<AliasRow> = lock(&h.0).aliases().into_iter().map(|(alias, path)| AliasRow { alias, path }).collect();
            json_out(&rows, "[]")
        }
        None => cstr("[]".into()),
    })
}

#[no_mangle]
pub extern "C" fn lc_remove_alias(h: *mut Handle, alias: *const c_char) {
    guard("lc_remove_alias", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).remove_alias(&s(alias));
        }
    })
}

/// JSON `PluginList`.
#[no_mangle]
pub extern "C" fn lp_list(h: *mut PluginHandle) -> *mut c_char {
    const EMPTY: &str = "{\"call_ms\":0,\"memory_mb\":0,\"plugins\":[]}";
    guard("lp_list", || cstr(EMPTY.into()), || match unsafe { h.as_ref() } {
        Some(h) => json_out(&lock(&h.0).list(), EMPTY),
        None => cstr(EMPTY.into()),
    })
}

/// What `lp_inspect` found in a plugin folder: its manifest, or `error` saying why it cannot be used.
//@wire
#[derive(serde::Serialize)]
pub struct PluginInspection {
    pub name: String,
    pub version: String,
    pub permissions: Vec<String>,
    /// Set when the folder cannot be used; the other fields are then empty.
    pub error: Option<String>,
}

fn inspection(v: &serde_json::Value) -> PluginInspection {
    let text = |k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or_default().to_string();
    let permissions = v.get("permissions").and_then(|x| x.as_array()).map(|a| a.iter().filter_map(|p| p.as_str().map(String::from)).collect()).unwrap_or_default();
    PluginInspection { name: text("name"), version: text("version"), permissions, error: v.get("error").and_then(|x| x.as_str()).map(String::from) }
}

/// Reads the plugin folder `dir` without installing it: JSON `PluginInspection`.
#[no_mangle]
pub extern "C" fn lp_inspect(dir: *const c_char) -> *mut c_char {
    const FAILED: &str = "{\"name\":\"\",\"version\":\"\",\"permissions\":[],\"error\":\"The folder could not be read.\"}";
    guard("lp_inspect", || cstr(FAILED.into()), || json_out(&inspection(&crate::plugins::inspect(std::path::Path::new(&s(dir)))), FAILED))
}

/// Loads the plugins again from their folder, so one just installed or removed takes effect.
#[no_mangle]
pub extern "C" fn lp_reload(h: *mut PluginHandle) {
    guard("lp_reload", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            lock(&h.0).reload();
        }
    })
}

/// Sets the plugin names switched off by the user in Settings (JSON array of strings).
#[no_mangle]
pub extern "C" fn lp_set_disabled(h: *mut PluginHandle, names_json: *const c_char) {
    guard("lp_set_disabled", || (), || {
        if let Some(h) = unsafe { h.as_ref() } {
            let names: std::collections::HashSet<String> = serde_json::from_str(&s(names_json)).unwrap_or_default();
            lock(&h.0).set_disabled(names);
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `LAST_PANIC` is process-wide, so the tests that read it take turns.
    static TURN: Mutex<()> = Mutex::new(());

    fn take() -> String {
        let p = lc_take_panic();
        let out = s(p);
        lc_free(p);
        out
    }

    fn text(p: *mut c_char) -> String {
        let out = s(p);
        lc_free(p);
        out
    }

    // Intent: a panic inside the core must not cross into Swift; the caller gets the fallback and the cause is kept for the log.
    #[test]
    fn a_panic_returns_the_fallback_and_is_reported_once() {
        let _turn = lock(&TURN);
        take();
        let got: usize = guard("lc_demo", || 7, || -> usize { panic!("index out of range") });
        assert_eq!(got, 7);
        assert_eq!(take(), "lc_demo: index out of range");
        assert_eq!(take(), "", "a report is cleared once read");
    }

    // Intent: a panic while the engine lock is held poisons it; every later call must still work instead of panicking again.
    #[test]
    fn a_poisoned_engine_lock_does_not_stop_later_calls() {
        let _turn = lock(&TURN);
        take();
        let h = lc_new(std::ptr::null());
        let hr = unsafe { h.as_ref() }.unwrap();
        let _ = catch_unwind(AssertUnwindSafe(|| {
            let _held = hr.0.lock().unwrap();
            panic!("a bug while the lock is held");
        }));
        assert!(hr.0.is_poisoned());
        let q = CString::new("zzzz-no-such-app").unwrap();
        assert_eq!(text(lc_search(h, q.as_ptr(), 5)), "[]");
        let abbr = CString::new("sfi").unwrap();
        let path = CString::new("/Applications/Safari.app").unwrap();
        lc_learn(h, abbr.as_ptr(), path.as_ptr());
        assert_eq!(lc_uses(h, abbr.as_ptr(), path.as_ptr()), 1);
        assert_eq!(take(), "");
        lc_free_handle(h);
    }

    // Intent: a NUL inside returned text made `CString::new(..).unwrap()` panic; it must come back with the NUL removed.
    #[test]
    fn text_with_a_nul_is_returned_without_it() {
        assert_eq!(text(cstr("Safa\0ri".into())), "Safari");
    }

    // Intent: Swift decodes these shapes with the generated `Wire` types, so the JSON keys are part of the contract.
    #[test]
    fn learning_and_inspection_json_use_the_wire_keys() {
        let h = lc_new(std::ptr::null());
        let abbr = CString::new("sfi").unwrap();
        let path = CString::new("/Applications/Safari.app").unwrap();
        lc_learn(h, abbr.as_ptr(), path.as_ptr());
        let v: serde_json::Value = serde_json::from_str(&text(lc_learning_stats(h, 8))).unwrap();
        assert_eq!(v["top"][0], serde_json::json!({ "abbreviation": "sfi", "path": "/Applications/Safari.app", "times": 1 }));
        let missing = CString::new("/no/such/plugin/folder").unwrap();
        let v: serde_json::Value = serde_json::from_str(&text(lp_inspect(missing.as_ptr()))).unwrap();
        assert_eq!(v["error"], "The folder needs a plugin.toml and a main.luau.");
        assert_eq!(v["permissions"], serde_json::json!([]));
        lc_free_handle(h);
    }
}
