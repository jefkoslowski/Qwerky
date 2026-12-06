//! C interface used by the Swift app. Every returned string must be released with `lc_free`.

use crate::{default_roots, files, scan, Engine};
use std::ffi::{c_char, CStr, CString};
use std::path::PathBuf;
use std::sync::Mutex;

pub struct Handle(Mutex<Engine>);

fn s(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// `store_path` may be null for an engine that does not persist.
#[no_mangle]
pub extern "C" fn lc_new(store_path: *const c_char) -> *mut Handle {
    let store = if store_path.is_null() { None } else { Some(PathBuf::from(s(store_path))) };
    let mut e = Engine::new(store);
    e.set_apps(scan(&default_roots()));
    Box::into_raw(Box::new(Handle(Mutex::new(e))))
}

#[no_mangle]
pub extern "C" fn lc_free_handle(h: *mut Handle) {
    if !h.is_null() {
        drop(unsafe { Box::from_raw(h) });
    }
}

/// Rescans the app folders; returns the number of apps found.
#[no_mangle]
pub extern "C" fn lc_rescan(h: *mut Handle) -> usize {
    let apps = scan(&default_roots());
    let n = apps.len();
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().set_apps(apps);
    }
    n
}

/// JSON array of app hits: [{name, path, score, reason, kind}]. Instant: files are searched by `lc_search_all`.
#[no_mangle]
pub extern "C" fn lc_search(h: *mut Handle, query: *const c_char, limit: usize) -> *mut c_char {
    let out = match unsafe { h.as_ref() } {
        Some(h) => serde_json::to_string(&h.0.lock().unwrap().search_apps(&s(query), limit)).unwrap_or_else(|_| "[]".into()),
        None => "[]".into(),
    };
    CString::new(out).unwrap().into_raw()
}

/// Like `lc_search` with files and folders ranked in. The file search runs without the engine's lock, so it never holds up `lc_search`.
#[no_mangle]
pub extern "C" fn lc_search_all(h: *mut Handle, query: *const c_char, limit: usize) -> *mut c_char {
    let q = s(query);
    let out = match unsafe { h.as_ref() } {
        Some(h) => {
            let (apps, view) = {
                let e = h.0.lock().unwrap();
                (e.search_apps(&q, limit), e.files_view())
            };
            serde_json::to_string(&crate::merge(apps, view.search(&q, limit), limit)).unwrap_or_else(|_| "[]".into())
        }
        None => "[]".into(),
    };
    CString::new(out).unwrap().into_raw()
}

/// JSON array of the chosen folders whose names are indexed.
#[no_mangle]
pub extern "C" fn lc_index_roots() -> *mut c_char {
    let v: Vec<String> = files::index_roots().iter().map(|p| p.to_string_lossy().into_owned()).collect();
    CString::new(serde_json::to_string(&v).unwrap_or_else(|_| "[]".into())).unwrap().into_raw()
}

/// Reads the names under `root` (every chosen folder when null) and swaps them in; the walk holds no lock.
/// Returns the number of names now indexed.
#[no_mangle]
pub extern "C" fn lc_index_scan(h: *mut Handle, root: *const c_char) -> usize {
    let roots = if root.is_null() { files::index_roots() } else { vec![PathBuf::from(s(root))] };
    let Some(h) = (unsafe { h.as_ref() }) else { return 0 };
    for r in roots {
        let budget = files::TOTAL_NAMES.saturating_sub(h.0.lock().unwrap().file_count_except(&r));
        let scanned = files::scan_root(&r, budget);
        h.0.lock().unwrap().set_root(scanned);
    }
    h.0.lock().unwrap().file_count()
}

/// Reads again only the folders in `changed_json` (a JSON array of paths) under the chosen folder `root`, in one update, keeping every other name as it is. Returns the number of names now indexed.
#[no_mangle]
pub extern "C" fn lc_index_rescan(h: *mut Handle, root: *const c_char, changed_json: *const c_char) -> usize {
    let Some(h) = (unsafe { h.as_ref() }) else { return 0 };
    let root = PathBuf::from(s(root));
    let (old, others) = {
        let e = h.0.lock().unwrap();
        (e.root_index(&root), e.file_count_except(&root))
    };
    let budget = files::TOTAL_NAMES.saturating_sub(others);
    let next = match old {
        Some(old) => files::rescan_dirs(&old, &serde_json::from_str::<Vec<PathBuf>>(&s(changed_json)).unwrap_or_default(), budget),
        None => Some(files::scan_root(&root, budget)),
    };
    let mut e = h.0.lock().unwrap();
    if let Some(next) = next {
        e.set_root(next);
    }
    e.file_count()
}

/// JSON array `[{path, files, access}]` with access `ok`, `denied` or `missing`.
#[no_mangle]
pub extern "C" fn lc_index_status(h: *mut Handle) -> *mut c_char {
    let out = match unsafe { h.as_ref() } {
        Some(h) => serde_json::to_string(&h.0.lock().unwrap().index_status()).unwrap_or_else(|_| "[]".into()),
        None => "[]".into(),
    };
    CString::new(out).unwrap().into_raw()
}

/// The folder being browsed, read once by `lc_browse_read` so a keystroke narrows a list in memory instead of reading the disk.
static LISTING: Mutex<Option<(String, Vec<files::Child>)>> = Mutex::new(None);

/// Reads the visible children of `dir`; call it off the main thread.
#[no_mangle]
pub extern "C" fn lc_browse_read(dir: *const c_char) {
    let d = s(dir);
    let kids = files::children(std::path::Path::new(&d));
    *LISTING.lock().unwrap() = Some((d, kids));
}

/// Hits for the children read by `lc_browse_read` for `dir`, narrowed by `query`; none when another folder is held.
#[no_mangle]
pub extern "C" fn lc_browse(dir: *const c_char, query: *const c_char, limit: usize) -> *mut c_char {
    let d = s(dir);
    let hits: Vec<crate::Hit> = match &*LISTING.lock().unwrap() {
        Some((held, kids)) if *held == d => files::narrow(kids, &s(query), limit)
            .into_iter()
            .map(|(i, score)| crate::Hit { name: kids[i].name.clone(), path: kids[i].path.clone(), score, reason: "match", kind: kids[i].kind.as_str() })
            .collect(),
        _ => Vec::new(),
    };
    CString::new(serde_json::to_string(&hits).unwrap_or_else(|_| "[]".into())).unwrap().into_raw()
}

#[no_mangle]
pub extern "C" fn lc_learn(h: *mut Handle, query: *const c_char, path: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().learn(&s(query), &s(path));
    }
}

/// How many times `path` was chosen after typing `query`.
#[no_mangle]
pub extern "C" fn lc_uses(h: *mut Handle, query: *const c_char, path: *const c_char) -> u32 {
    unsafe { h.as_ref() }.map_or(0, |h| h.0.lock().unwrap().uses(&s(query), &s(path)))
}

#[no_mangle]
pub extern "C" fn lc_set_alias(h: *mut Handle, alias: *const c_char, path: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().set_alias(&s(alias), &s(path));
    }
}

#[no_mangle]
pub extern "C" fn lc_forget(h: *mut Handle) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().forget();
    }
}

/// Warning text when the learned-data file could not be read at start, else an empty string.
#[no_mangle]
pub extern "C" fn lc_warning(h: *mut Handle) -> *mut c_char {
    let w = unsafe { h.as_ref() }.and_then(|h| h.0.lock().unwrap().warning().map(String::from)).unwrap_or_default();
    CString::new(w.replace('\0', "")).unwrap().into_raw()
}

#[no_mangle]
pub extern "C" fn lc_free(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) });
    }
}

/// JSON `{id, theme, warning}` for theme `id`; `user_dir` may be null. Falls back to the default theme with a warning.
#[no_mangle]
pub extern "C" fn lc_theme_resolve(id: *const c_char, user_dir: *const c_char) -> *mut c_char {
    let dir = if user_dir.is_null() { None } else { Some(PathBuf::from(s(user_dir))) };
    let out = serde_json::to_string(&crate::theme::resolve(&s(id), dir.as_deref())).unwrap_or_default();
    CString::new(out).unwrap().into_raw()
}

/// JSON array of `{id, name}`: built-in themes, then files in `user_dir`.
#[no_mangle]
pub extern "C" fn lc_theme_list(user_dir: *const c_char) -> *mut c_char {
    let dir = if user_dir.is_null() { None } else { Some(PathBuf::from(s(user_dir))) };
    let out = serde_json::to_string(&crate::theme::list(dir.as_deref())).unwrap_or_else(|_| "[]".into());
    CString::new(out).unwrap().into_raw()
}

pub struct PluginHandle(Mutex<crate::plugins::PluginHost>);

/// Plugin host with its own lock, so a slow plugin never holds up `lc_search`. `user_dir` may be null.
#[no_mangle]
pub extern "C" fn lp_new(user_dir: *const c_char) -> *mut PluginHandle {
    let dir = if user_dir.is_null() { None } else { Some(PathBuf::from(s(user_dir))) };
    Box::into_raw(Box::new(PluginHandle(Mutex::new(crate::plugins::PluginHost::new(dir.as_deref())))))
}

#[no_mangle]
pub extern "C" fn lp_free_handle(h: *mut PluginHandle) {
    if !h.is_null() {
        drop(unsafe { Box::from_raw(h) });
    }
}

/// JSON `{hits: [{plugin, title, subtitle, copy}], warnings: []}`; warnings are those raised by this search.
#[no_mangle]
pub extern "C" fn lp_search(h: *mut PluginHandle, query: *const c_char) -> *mut c_char {
    let out = match unsafe { h.as_ref() } {
        Some(h) => serde_json::to_string(&h.0.lock().unwrap().search(&s(query))).unwrap_or_default(),
        None => String::new(),
    };
    CString::new(if out.is_empty() { "{\"hits\":[],\"warnings\":[]}".into() } else { out }).unwrap().into_raw()
}

/// JSON array of warnings from loading plugins, then from any search so far.
#[no_mangle]
pub extern "C" fn lp_warnings(h: *mut PluginHandle) -> *mut c_char {
    let out = match unsafe { h.as_ref() } {
        Some(h) => serde_json::to_string(h.0.lock().unwrap().warnings()).unwrap_or_else(|_| "[]".into()),
        None => "[]".into(),
    };
    CString::new(out).unwrap().into_raw()
}

/// Replaces the folders whose names are indexed with the JSON array `roots_json`; `"null"` goes back to the defaults.
#[no_mangle]
pub extern "C" fn lc_set_index_roots(roots_json: *const c_char) {
    files::set_index_roots(serde_json::from_str::<Option<Vec<PathBuf>>>(&s(roots_json)).unwrap_or(None));
}

/// Stops indexing `root` and drops its names.
#[no_mangle]
pub extern "C" fn lc_index_drop(h: *mut Handle, root: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().drop_root(std::path::Path::new(&s(root)));
    }
}

#[no_mangle]
pub extern "C" fn lc_set_skip_hidden(skip: bool) {
    files::set_skip_hidden(skip);
}

fn json_out<T: serde::Serialize>(v: &T, empty: &str) -> *mut c_char {
    CString::new(serde_json::to_string(v).unwrap_or_else(|_| empty.into())).unwrap().into_raw()
}

/// JSON `{abbreviations, launches, top: [[abbreviation, path, times], ...]}` with at most `top` rows.
#[no_mangle]
pub extern "C" fn lc_learning_stats(h: *mut Handle, top: usize) -> *mut c_char {
    match unsafe { h.as_ref() } {
        Some(h) => json_out(&h.0.lock().unwrap().learning_stats(top), "{}"),
        None => json_out(&crate::LearningStats { abbreviations: 0, launches: 0, top: Vec::new() }, "{}"),
    }
}

#[no_mangle]
pub extern "C" fn lc_set_learning(h: *mut Handle, on: bool) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().set_learning(on);
    }
}

/// Drops what is older than `days`; 0 keeps everything.
#[no_mangle]
pub extern "C" fn lc_prune(h: *mut Handle, days: u32) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().prune(if days == 0 { None } else { Some(days) });
    }
}

#[no_mangle]
pub extern "C" fn lc_forget_abbreviation(h: *mut Handle, abbrev: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().forget_abbreviation(&s(abbrev));
    }
}

/// Forgets what was learned about one item; aliases stay.
#[no_mangle]
pub extern "C" fn lc_forget_item(h: *mut Handle, path: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().forget_item(&s(path));
    }
}

/// Forgets abbreviations and counts; aliases stay.
#[no_mangle]
pub extern "C" fn lc_forget_learning(h: *mut Handle) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().forget_learning();
    }
}

/// JSON array of `[alias, path]`.
#[no_mangle]
pub extern "C" fn lc_aliases(h: *mut Handle) -> *mut c_char {
    match unsafe { h.as_ref() } {
        Some(h) => json_out(&h.0.lock().unwrap().aliases(), "[]"),
        None => json_out(&Vec::<(String, String)>::new(), "[]"),
    }
}

#[no_mangle]
pub extern "C" fn lc_remove_alias(h: *mut Handle, alias: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().remove_alias(&s(alias));
    }
}

/// JSON `{call_ms, memory_mb, plugins: [{name, version, permissions, origin, off}]}`.
#[no_mangle]
pub extern "C" fn lp_list(h: *mut PluginHandle) -> *mut c_char {
    match unsafe { h.as_ref() } {
        Some(h) => json_out(&h.0.lock().unwrap().list(), "{}"),
        None => CString::new("{}").unwrap().into_raw(),
    }
}

/// Reads the plugin folder `dir` without installing it: JSON `{name, version, permissions}` or `{error}`.
#[no_mangle]
pub extern "C" fn lp_inspect(dir: *const c_char) -> *mut c_char {
    json_out(&crate::plugins::inspect(std::path::Path::new(&s(dir))), "{}")
}

/// Loads the plugins again from their folder, so one just installed or removed takes effect.
#[no_mangle]
pub extern "C" fn lp_reload(h: *mut PluginHandle) {
    if let Some(h) = unsafe { h.as_ref() } {
        h.0.lock().unwrap().reload();
    }
}

/// Sets the plugin names switched off by the user in Settings (JSON array of strings).
#[no_mangle]
pub extern "C" fn lp_set_disabled(h: *mut PluginHandle, names_json: *const c_char) {
    if let Some(h) = unsafe { h.as_ref() } {
        let names: std::collections::HashSet<String> = serde_json::from_str(&s(names_json)).unwrap_or_default();
        h.0.lock().unwrap().set_disabled(names);
    }
}
