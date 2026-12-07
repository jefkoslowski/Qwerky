//! In-memory index of file and folder names under the chosen folders. Only names are read, never file contents.

use serde::{Deserialize, Serialize};

mod snapshot;
pub use snapshot::{forget_snapshot, load_snapshot, save_snapshot, Loaded, INDEX_RULES};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

/// Names kept in all chosen folders together. A guard against a runaway folder, not a working limit: far above what a person keeps in them.
pub const TOTAL_NAMES: usize = 3_000_000;

/// Folders Finder shows as one file, the common ones (an in-progress Safari download, iWork documents, disk images, project and library bundles).
/// Their insides are not indexed. A package outside this list is indexed as a folder.
const PACKAGES: &[&str] = &[
    "app", "framework", "bundle", "plugin", "appex", "xpc", "kext", "photoslibrary", "rtfd", "xcodeproj", "xcworkspace", "download", "pages", "numbers", "key", "sparsebundle",
    "fcpbundle", "imovielibrary", "logicx", "band", "playground", "scptd", "dsym", "vmwarevm", "pvm", "utm", "vbox", "tvm",
];

/// Build and dependency folders that hold generated files nobody searches for, skipped wherever they appear.
const BUILD_DIRS: &[&str] = &["node_modules", "DerivedData", "Pods", ".venv"];

/// `st_flags` bit macOS sets on an iCloud (or other File Provider) item whose content is not on this Mac. Listing such a folder downloads it, so the walk never opens one.
const SF_DATALESS: u32 = 0x4000_0000;

/// Folder names a `.gitignore` lists, for the folders under the one holding it.
type Ignores = std::sync::Arc<Vec<String>>;
/// Ends every folded name in `RootIndex::lowers`. It is never a byte of valid UTF-8, so no name contains it and a scan can tell where one name stops.
pub(crate) const NAME_END: u8 = 0xFF;
/// How many blob bytes a scan covers between two looks at whether it was cancelled.
const CANCEL_STRIDE: usize = 1 << 20;
/// Longest name stored: lengths are 16-bit and lowercasing can lengthen a name.
const MAX_NAME_BYTES: usize = 20_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Kind {
    App,
    Folder,
    File,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::App => "app",
            Kind::Folder => "folder",
            Kind::File => "file",
        }
    }
}

//@wire
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Access {
    Ok,
    /// macOS (or file permissions) refused the folder: nothing from it is indexed.
    Denied,
    Missing,
}

/// A folder the walk entered. Entries keep only the folder's number, so a name costs bytes, not a whole path.
#[derive(Clone, Serialize, Deserialize)]
struct Dir {
    parent: u32,
    name: Box<str>,
}

#[derive(Clone, Copy, Serialize, Deserialize)]
pub struct Entry {
    dir: u32,
    name_off: u32,
    name_len: u16,
    lower_off: u32,
    lower_len: u16,
    pub kind: Kind,
}

/// The names under one chosen folder. Names live in two shared buffers so half a million of them stay small: as they are, and folded to lowercase.
/// The folded buffer is one flat blob, each name followed by `NAME_END` and in the same order as `entries`, so a search can run over it with SIMD byte scans
/// instead of visiting names one by one.
pub struct RootIndex {
    pub root: PathBuf,
    pub access: Access,
    dirs: Vec<Dir>,
    pub entries: Vec<Entry>,
    names: String,
    lowers: Vec<u8>,
    /// Unix seconds of the last walk of the whole folder. Reading a few folders again keeps it, so a saved index can tell how long ago it was last checked in full.
    pub scanned_at: u64,
}

impl RootIndex {
    fn new(root: &Path, access: Access) -> Self {
        RootIndex { root: root.to_path_buf(), access, dirs: vec![Dir { parent: u32::MAX, name: "".into() }], entries: Vec::new(), names: String::new(), lowers: Vec::new(), scanned_at: crate::now() }
    }

    /// The name as the file system has it (an app keeps `.app`).
    pub fn file_name(&self, e: &Entry) -> &str {
        self.raw(e)
    }

    fn raw(&self, e: &Entry) -> &str {
        &self.names[e.name_off as usize..e.name_off as usize + e.name_len as usize]
    }

    /// The shown name; an app's `.app` is cut off.
    pub fn name(&self, e: &Entry) -> &str {
        self.raw_shown(e)
    }

    fn raw_shown(&self, e: &Entry) -> &str {
        let n = self.raw(e);
        if e.kind == Kind::App { &n[..n.len() - 4] } else { n }
    }

    pub fn lower(&self, e: &Entry) -> &str {
        let b = &self.lowers[e.lower_off as usize..e.lower_off as usize + e.lower_len as usize];
        std::str::from_utf8(b).unwrap_or("")
    }

    pub fn path(&self, e: &Entry) -> String {
        let mut parts = vec![self.raw(e)];
        let mut d = e.dir;
        while d != 0 {
            parts.push(&self.dirs[d as usize].name);
            d = self.dirs[d as usize].parent;
        }
        let mut p = self.root.to_string_lossy().into_owned();
        for part in parts.iter().rev() {
            if !p.ends_with('/') {
                p.push('/');
            }
            p.push_str(part);
        }
        p
    }

    pub fn names(&self) -> impl Iterator<Item = &str> {
        self.entries.iter().map(|e| self.name(e))
    }

    fn push(&mut self, dir: u32, name: &str, kind: Kind) {
        let shown = if kind == Kind::App { &name[..name.len() - 4] } else { name };
        let lower = crate::fold(shown);
        self.entries.push(Entry { dir, name_off: self.names.len() as u32, name_len: name.len() as u16, lower_off: self.lowers.len() as u32, lower_len: lower.len() as u16, kind });
        self.names.push_str(name);
        self.lowers.extend_from_slice(lower.as_bytes());
        self.lowers.push(NAME_END);
    }

    /// Adds `e` of `from` under folder `dir`, copying its stored strings instead of folding the name again.
    fn copy_entry(&mut self, from: &RootIndex, e: &Entry, dir: u32) {
        self.entries.push(Entry { dir, name_off: self.names.len() as u32, name_len: e.name_len, lower_off: self.lowers.len() as u32, lower_len: e.lower_len, kind: e.kind });
        self.names.push_str(from.raw(e));
        self.lowers.extend_from_slice(&from.lowers[e.lower_off as usize..e.lower_off as usize + e.lower_len as usize + 1]);
    }

    /// The entries whose folded name holds `letters` in order, as entry numbers, best narrowed first: with `within` only those entries are looked at (a query that
    /// extends an earlier one can only match what the earlier one matched), otherwise the whole blob is scanned. None when `cancelled` said stop.
    pub(crate) fn in_order_matches(&self, letters: &[char], within: Option<&[u32]>, cancelled: &dyn Fn() -> bool) -> Option<Vec<u32>> {
        let mut out = Vec::new();
        if letters.is_empty() {
            return Some(out);
        }
        let ascii: Option<Vec<u8>> = letters.iter().map(|c| u8::try_from(*c).ok().filter(u8::is_ascii)).collect();
        let Some(ascii) = ascii else {
            // A letter outside ASCII is several bytes in the blob; those queries are rare enough to compare name by name.
            let step = |i: u32| letters_in_order(letters, self.lower(&self.entries[i as usize]));
            match within {
                Some(w) => {
                    for (n, &i) in w.iter().enumerate() {
                        if n % 8192 == 0 && cancelled() { return None; }
                        if step(i) { out.push(i); }
                    }
                }
                None => {
                    for i in 0..self.entries.len() as u32 {
                        if i % 8192 == 0 && cancelled() { return None; }
                        if step(i) { out.push(i); }
                    }
                }
            }
            return Some(out);
        };
        match within {
            Some(w) => {
                for (n, &i) in w.iter().enumerate() {
                    if n % 8192 == 0 && cancelled() { return None; }
                    let e = &self.entries[i as usize];
                    let name = &self.lowers[e.lower_off as usize..e.lower_off as usize + e.lower_len as usize];
                    if bytes_in_order(&ascii, name) { out.push(i); }
                }
            }
            None => {
                let blob = &self.lowers[..];
                let (mut pos, mut next_check, mut idx) = (0usize, CANCEL_STRIDE, 0usize);
                while pos < blob.len() {
                    if pos >= next_check {
                        if cancelled() { return None; }
                        next_check = pos + CANCEL_STRIDE;
                    }
                    // The first letter is looked for across many names at once; only a name that has it is looked at further.
                    let Some(rel) = memchr::memchr(ascii[0], &blob[pos..]) else { break };
                    let at = pos + rel;
                    let end = at + memchr::memchr(NAME_END, &blob[at..]).unwrap_or(blob.len() - at);
                    if bytes_in_order(&ascii[1..], &blob[at + 1..end]) {
                        // Entries and names are in the same order, so the entry stands at the nearest offset not after `at`.
                        idx += self.entries[idx..].partition_point(|e| (e.lower_off as usize) <= at) - 1;
                        out.push(idx as u32);
                    }
                    pos = end + 1;
                }
            }
        }
        Some(out)
    }

    /// Whether every entry has its folded name in `lowers`, at the offset the entries imply, ended by `NAME_END`.
    pub(crate) fn blob_is_consistent(&self) -> bool {
        let mut off = 0usize;
        self.entries.iter().all(|e| {
            let end = off + e.lower_len as usize;
            let ok = e.lower_off as usize == off && self.lowers.get(end) == Some(&NAME_END) && std::str::from_utf8(&self.lowers[off..end]).is_ok();
            off = end + 1;
            ok
        }) && off == self.lowers.len()
    }

    fn shrink(&mut self) {
        self.dirs.shrink_to_fit();
        self.entries.shrink_to_fit();
        self.names.shrink_to_fit();
        self.lowers.shrink_to_fit();
    }
}

/// Whether `letters` appear in `name` in this order, not necessarily next to each other.
fn bytes_in_order(letters: &[u8], name: &[u8]) -> bool {
    let mut from = 0;
    for &c in letters {
        match memchr::memchr(c, &name[from..]) {
            Some(i) => from += i + 1,
            None => return false,
        }
    }
    true
}

fn letters_in_order(letters: &[char], name: &str) -> bool {
    let mut i = 0;
    for c in name.chars() {
        if i < letters.len() && c == letters[i] {
            i += 1;
        }
    }
    i == letters.len()
}

//@wire
#[derive(Serialize)]
pub struct FolderStatus {
    pub path: String,
    pub files: usize,
    pub access: Access,
}

/// The chosen folders. `QWERKY_INDEX_DIRS` (or legacy `LAUNCHER_INDEX_DIRS`, colon-separated) replaces the defaults, for tests and proofs.
pub fn index_roots() -> Vec<PathBuf> {
    if let Some(v) = crate::sync::lock(&CHOSEN).clone() {
        return v;
    }
    if let Some(v) = std::env::var_os("QWERKY_INDEX_DIRS").or_else(|| std::env::var_os("LAUNCHER_INDEX_DIRS")) {
        return std::env::split_paths(&v).filter(|p| !p.as_os_str().is_empty()).collect();
    }
    let mut v = vec![PathBuf::from("/Applications")];
    if let Some(h) = std::env::var_os("HOME") {
        let h = Path::new(&h);
        v.extend(["Desktop", "Documents", "Downloads", "Pictures"].iter().map(|d| h.join(d)));
    }
    v
}

/// Folders the person chose in Settings; replaces the defaults and `QWERKY_INDEX_DIRS`. None means "use those".
static CHOSEN: Mutex<Option<Vec<PathBuf>>> = Mutex::new(None);

pub fn set_index_roots(roots: Option<Vec<PathBuf>>) {
    *crate::sync::lock(&CHOSEN) = roots;
}

static SKIP_HIDDEN: AtomicBool = AtomicBool::new(true);

/// Whether names starting with a dot are left out of the index (the default). Takes effect at the next read of a folder.
pub fn set_skip_hidden(skip: bool) {
    SKIP_HIDDEN.store(skip, Ordering::Relaxed);
}

fn skip_hidden() -> bool {
    SKIP_HIDDEN.load(Ordering::Relaxed)
}

fn skipped(name: &str) -> bool {
    (name.starts_with('.') && SKIP_HIDDEN.load(Ordering::Relaxed)) || BUILD_DIRS.contains(&name)
}

/// Cargo's and Maven's `target` folder: only a folder named so next to the manifest is output, since `target` alone is also an ordinary name.
fn is_target_output(parent: &Path, name: &str) -> bool {
    name == "target" && (parent.join("Cargo.toml").exists() || parent.join("pom.xml").exists())
}

pub fn is_dataless(md: &fs::Metadata) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::os::macos::fs::MetadataExt;
        md.st_flags() & SF_DATALESS != 0
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = md;
        false
    }
}

fn dir_is_dataless(dir: &Path) -> bool {
    fs::symlink_metadata(dir).map_or(false, |m| is_dataless(&m))
}

/// The plain folder names in `.gitignore` text (`build/`, `/out`, `dist`). Patterns with wildcards, a negation or an inner slash are not understood and are left out,
/// so a folder is only ever skipped when the file names it outright.
fn ignored_names(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#') && !l.starts_with('!'))
        .map(|l| l.trim_start_matches('/').trim_end_matches('/'))
        .filter(|l| !l.is_empty() && !l.contains(['/', '*', '?', '[', '\\']))
        .map(String::from)
        .collect()
}

/// `inherited` plus the names in the `.gitignore` of `dir`, if it has one.
fn with_gitignore(dir: &Path, inherited: &Ignores) -> Ignores {
    match fs::read_to_string(dir.join(".gitignore")) {
        Ok(t) => {
            let mut v = (**inherited).clone();
            v.extend(ignored_names(&t));
            Ignores::new(v)
        }
        Err(_) => inherited.clone(),
    }
}

/// The ignored names that apply inside `dir`, from the `.gitignore` of every folder between `root` and it.
fn ignores_at(root: &Path, dir: &Path) -> Ignores {
    let mut ign = with_gitignore(root, &Ignores::default());
    let mut p = root.to_path_buf();
    for c in dir.strip_prefix(root).unwrap_or(Path::new("")).components() {
        p.push(c);
        ign = with_gitignore(&p, &ign);
    }
    ign
}

fn extension_is_package(name: &str) -> bool {
    name.rsplit_once('.').map_or(false, |(_, e)| PACKAGES.iter().any(|p| e.eq_ignore_ascii_case(p)))
}

pub(crate) fn kind_of(name: &str, is_dir: bool) -> Kind {
    if is_dir && extension_is_package(name) {
        if name.len() > 4 && name[name.len() - 4..].eq_ignore_ascii_case(".app") {
            return Kind::App;
        }
        return Kind::File;
    }
    if is_dir { Kind::Folder } else { Kind::File }
}

/// Walks `root` without following symbolic links, skipping hidden names, build and dependency folders and folders a `.gitignore` names, and never opening a folder
/// whose content is only in the cloud. Stops after `budget` names.
pub fn scan_root(root: &Path, budget: usize) -> RootIndex {
    let mut out = RootIndex::new(root, Access::Ok);
    if let Err(e) = fs::read_dir(root) {
        out.access = if e.kind() == std::io::ErrorKind::NotFound { Access::Missing } else { Access::Denied };
        return out;
    }
    walk(&mut out, root, 0, budget, Ignores::default());
    out.shrink();
    out
}

/// The indexable names directly in `dir` with their kind, and whether the walk enters them (a real folder, never a link or a cloud-only folder). `ignores` is what
/// the `.gitignore` files above `dir` name; the second result is what applies inside `dir`'s own folders.
fn read_dir_names(dir: &Path, ignores: &Ignores) -> (Vec<(String, Kind, bool)>, Ignores) {
    if dir_is_dataless(dir) {
        return (Vec::new(), ignores.clone());
    }
    let Ok(rd) = fs::read_dir(dir) else { return (Vec::new(), ignores.clone()) };
    let inner = with_gitignore(dir, ignores);
    let mut v = Vec::new();
    for e in rd.flatten() {
        let Ok(name) = e.file_name().into_string() else { continue };
        if skipped(&name) || name.len() > MAX_NAME_BYTES {
            continue;
        }
        let Ok(ft) = e.file_type() else { continue };
        if ft.is_dir() && (inner.contains(&name) || is_target_output(dir, &name)) {
            continue;
        }
        // A link to a folder is listed as a folder but never entered, so a loop cannot trap the walk.
        let is_dir = ft.is_dir() || (ft.is_symlink() && fs::metadata(e.path()).map_or(false, |m| m.is_dir()));
        let kind = kind_of(&name, is_dir);
        let cloud_only = ft.is_dir() && e.metadata().map_or(false, |m| is_dataless(&m));
        v.push((name, kind, ft.is_dir() && kind == Kind::Folder && !cloud_only));
    }
    (v, inner)
}

/// Adds the names under `start` (folder `dir_id` of `out`) until `out` holds `budget` names. Links are never entered, so no depth limit is needed.
fn walk(out: &mut RootIndex, start: &Path, dir_id: u32, budget: usize, ignores: Ignores) {
    let mut stack = vec![(start.to_path_buf(), dir_id, ignores)];
    while let Some((dir, dir_id, ignores)) = stack.pop() {
        let (names, inner) = read_dir_names(&dir, &ignores);
        for (name, kind, enter) in names {
            if enter {
                out.dirs.push(Dir { parent: dir_id, name: name.as_str().into() });
                stack.push((dir.join(&name), (out.dirs.len() - 1) as u32, inner.clone()));
            }
            out.push(dir_id, &name, kind);
            if out.entries.len() >= budget {
                return;
            }
        }
    }
}

/// `rescan_dirs` for one folder.
pub fn rescan_dir(old: &RootIndex, changed: &Path, budget: usize) -> Option<RootIndex> {
    rescan_dirs(old, &[changed.to_path_buf()], budget)
}

/// The index of `old`'s root after the folders in `changed` were read again, all in one update: each folder's own names are replaced and the folders inside it
/// that still exist keep what the index holds, so a folder that changes often costs one directory listing. A folder the index does not know yet, or one that is
/// gone, stands for the nearest folder above it that exists and is known. Paths inside a hidden, build, `.gitignore`d or package folder are not read, and None means
/// nothing was left to read.
pub fn rescan_dirs(old: &RootIndex, changed: &[PathBuf], budget: usize) -> Option<RootIndex> {
    let root = old.root.as_path();
    if old.access != Access::Ok {
        return Some(scan_root(root, budget));
    }
    let unindexed = |c: std::path::Component| {
        let n = c.as_os_str().to_string_lossy();
        skipped(&n) || extension_is_package(&n)
    };
    // Whether a folder on the way to `c` is left out of the index by a `.gitignore` or as Cargo/Maven output.
    let in_ignored_folder = |c: &Path| {
        let rel = c.strip_prefix(root).unwrap_or(c);
        let (mut p, mut ign) = (root.to_path_buf(), with_gitignore(root, &Ignores::default()));
        for comp in rel.components() {
            let name = comp.as_os_str().to_string_lossy();
            if ign.iter().any(|n| n == &*name) || is_target_output(&p, &name) {
                return true;
            }
            p.push(comp);
            ign = with_gitignore(&p, &ign);
        }
        false
    };
    // One pass over the known folders, so finding a changed path's folder costs its depth, not the number of folders.
    let by_name: std::collections::HashMap<(u32, &str), u32> = old.dirs.iter().enumerate().skip(1).map(|(i, d)| ((d.parent, &*d.name), i as u32)).collect();
    let mut targets: std::collections::BTreeMap<u32, PathBuf> = Default::default();
    for c in changed {
        let Ok(rel) = c.strip_prefix(root) else { return Some(scan_root(root, budget)) };
        if rel.components().any(unindexed) || in_ignored_folder(c) {
            continue;
        }
        let mut start = c.to_path_buf();
        while start != root && !start.is_dir() {
            start.pop();
        }
        let (mut target, mut walked) = (0u32, root.to_path_buf());
        for comp in start.strip_prefix(root).unwrap_or(Path::new("")).components() {
            let name = comp.as_os_str().to_string_lossy();
            match by_name.get(&(target, &*name)) {
                Some(&i) => { target = i; walked.push(comp); }
                None => break,
            }
        }
        targets.insert(target, walked);
    }
    if targets.is_empty() {
        return None;
    }
    let listings: std::collections::HashMap<u32, (Vec<(String, Kind, bool)>, Ignores)> =
        targets.iter().map(|(id, path)| (*id, read_dir_names(path, &ignores_at(root, path)))).collect();
    let entered: std::collections::HashMap<u32, std::collections::HashSet<&str>> =
        listings.iter().map(|(id, (l, _))| (*id, l.iter().filter(|(_, _, enter)| *enter).map(|(n, _, _)| n.as_str()).collect())).collect();
    // Folders are numbered after their parents, so one pass finds everything below a folder that went away.
    let mut gone = vec![false; old.dirs.len()];
    let mut new_id = vec![u32::MAX; old.dirs.len()];
    let mut kept: std::collections::HashMap<u32, std::collections::HashSet<&str>> = Default::default();
    let mut out = RootIndex::new(root, Access::Ok);
    out.scanned_at = old.scanned_at;
    new_id[0] = 0;
    for (i, d) in old.dirs.iter().enumerate().skip(1) {
        let removed = entered.get(&d.parent).map_or(false, |names| !names.contains(&*d.name));
        gone[i] = gone[d.parent as usize] || removed;
        if !gone[i] {
            out.dirs.push(Dir { parent: new_id[d.parent as usize], name: d.name.clone() });
            new_id[i] = (out.dirs.len() - 1) as u32;
            if listings.contains_key(&d.parent) {
                kept.entry(d.parent).or_default().insert(&d.name);
            }
        }
    }
    for e in &old.entries {
        if !gone[e.dir as usize] && !listings.contains_key(&e.dir) {
            out.copy_entry(old, e, new_id[e.dir as usize]);
        }
    }
    for (tid, (listing, inner)) in listings {
        let target_new = new_id[tid as usize];
        if gone[tid as usize] {
            continue;
        }
        let had = kept.get(&tid);
        for (name, kind, enter) in listing {
            if enter && !had.map_or(false, |k| k.contains(name.as_str())) {
                out.dirs.push(Dir { parent: target_new, name: name.as_str().into() });
                let id = (out.dirs.len() - 1) as u32;
                walk(&mut out, &targets[&tid].join(&name), id, budget, inner.clone());
            }
            out.push(target_new, &name, kind);
        }
    }
    out.shrink();
    Some(out)
}

/// One child of a folder, read now.
pub struct Child {
    pub name: String,
    pub lower: String,
    pub path: String,
    pub kind: Kind,
}

/// The visible children of one folder, read now rather than from the index: folders first, then by name.
pub fn children(dir: &Path) -> Vec<Child> {
    if dir_is_dataless(dir) {
        return Vec::new();
    }
    let Ok(rd) = fs::read_dir(dir) else { return Vec::new() };
    let mut v: Vec<Child> = rd
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().into_string().ok()?;
            if skipped(&name) {
                return None;
            }
            let p = e.path();
            // Only a link needs a look at its target.
            let ft = e.file_type().ok()?;
            let is_dir = ft.is_dir() || (ft.is_symlink() && fs::metadata(&p).map_or(false, |m| m.is_dir()));
            let kind = kind_of(&name, is_dir);
            let shown = if kind == Kind::App { name[..name.len() - 4].to_string() } else { name };
            Some(Child { lower: crate::fold(&shown), name: shown, path: p.to_string_lossy().into_owned(), kind })
        })
        .collect();
    v.sort_by(|a, b| (a.kind != Kind::Folder).cmp(&(b.kind != Kind::Folder)).then(a.lower.cmp(&b.lower)));
    v
}

/// The best `limit` of `children` for `query` (folders first when it is empty).
pub fn narrow(children: &[Child], query: &str, limit: usize) -> Vec<(usize, f64)> {
    let q = crate::Query::new(query);
    let mut v: Vec<(usize, f64)> = children
        .iter()
        .enumerate()
        .filter_map(|(i, c)| if q.q.is_empty() { Some((i, 0.0)) } else { crate::base_score(&q, &c.lower, &c.name).map(|s| (i, s)) })
        .collect();
    // Stable: equal scores keep the folders-first, by-name order of `children`.
    v.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
    v.truncate(limit);
    v
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Real-looking names, accents and apps included; many share letters so a scan has to tell neighbours apart.
    const NAMES: &[(&str, Kind)] = &[
        ("Relatório 2026.pdf", Kind::File), ("foto-praia.png", Kind::File), ("IMG_2041.HEIC", Kind::File), ("Activity Monitor.app", Kind::App),
        ("ActivityMonitor.swift", Kind::File), ("readme.md", Kind::File), ("README", Kind::File), ("Safari.app", Kind::App), ("Documentos", Kind::Folder),
        ("a", Kind::File), ("日本語のメモ.txt", Kind::File), ("Œuvres complètes.epub", Kind::File), ("resumo.txt", Kind::File), ("resume.txt", Kind::File),
    ];

    fn index_of(names: &[(&str, Kind)]) -> RootIndex {
        let mut idx = RootIndex::new(Path::new("/Users/someone/Documents"), Access::Ok);
        for (n, k) in names {
            idx.push(0, n, *k);
        }
        idx
    }

    fn letters(q: &str) -> Vec<char> {
        crate::Query::new(q).letters
    }

    fn oracle(idx: &RootIndex, q: &[char]) -> Vec<u32> {
        (0..idx.entries.len() as u32).filter(|&i| letters_in_order(q, idx.lower(&idx.entries[i as usize]))).collect()
    }

    // Intent: LAUN-107 RICE #5 - scanning the flat blob with SIMD finds exactly the names a name-by-name check finds, with the right entry numbers.
    #[test]
    fn the_blob_scan_finds_the_same_entries_as_checking_each_name() {
        let idx = index_of(NAMES);
        assert!(idx.blob_is_consistent());
        for q in ["r", "re", "rea", "read", "relat", "act", "amon", "a", "ac", "pdf", "oe", "oeuvre", "relatorio", "x", "zz", "txt", "メモ", "resum", "esumo", "sf"] {
            let l = letters(q);
            assert_eq!(idx.in_order_matches(&l, None, &|| false).unwrap(), oracle(&idx, &l), "query {q:?}");
        }
        // Spot check by name: "act" holds in order in both the app and the Swift file, not in Safari.
        let hit: Vec<&str> = idx.in_order_matches(&letters("act"), None, &|| false).unwrap().iter().map(|&i| idx.name(&idx.entries[i as usize])).collect();
        assert_eq!(hit, ["Activity Monitor", "ActivityMonitor.swift"]);
    }

    // Intent: LAUN-107 RICE #5 - a query that extends an earlier one only needs the earlier one's matches, and finds the same entries as a full scan.
    #[test]
    fn narrowing_from_the_previous_matches_equals_a_full_scan() {
        let idx = index_of(NAMES);
        let mut prior = idx.in_order_matches(&letters("r"), None, &|| false).unwrap();
        for q in ["re", "rea", "read", "readm"] {
            let l = letters(q);
            let narrowed = idx.in_order_matches(&l, Some(&prior), &|| false).unwrap();
            assert_eq!(narrowed, idx.in_order_matches(&l, None, &|| false).unwrap(), "query {q:?}");
            assert!(narrowed.len() <= prior.len());
            prior = narrowed;
        }
    }

    // Intent: LAUN-107 RICE #5 - a search the person typed past stops instead of walking the rest of the names.
    #[test]
    fn a_cancelled_scan_stops_before_the_end_of_the_blob() {
        let names: Vec<String> = (0..100_000).map(|i| format!("holiday-photo-{i:06}.jpeg")).collect();
        let mut idx = RootIndex::new(Path::new("/Users/someone/Pictures"), Access::Ok);
        for n in &names {
            idx.push(0, n, Kind::File);
        }
        assert!(idx.lowers.len() > 2 * CANCEL_STRIDE);
        let looks = std::cell::Cell::new(0);
        let stop_at_second_look = || {
            looks.set(looks.get() + 1);
            looks.get() >= 2
        };
        // Every name matches "jpeg", so a finished scan would return 100,000 entries.
        assert_eq!(idx.in_order_matches(&letters("jpeg"), None, &stop_at_second_look), None);
        assert_eq!(looks.get(), 2);
        assert_eq!(idx.in_order_matches(&letters("jpeg"), None, &|| false).unwrap().len(), 100_000);
    }

    // Intent: LAUN-107 RICE #5 - an index rebuilt from another's names (a rescan of one folder) keeps the blob in step with its entries.
    #[test]
    fn a_rescanned_index_keeps_its_blob_in_step_with_its_entries() {
        let a = index_of(NAMES);
        let mut b = RootIndex::new(a.root.as_path(), Access::Ok);
        for e in a.entries.iter().rev() {
            b.copy_entry(&a, e, 0);
        }
        assert!(b.blob_is_consistent());
        let l = letters("re");
        let found: Vec<&str> = b.in_order_matches(&l, None, &|| false).unwrap().iter().map(|&i| b.file_name(&b.entries[i as usize])).collect();
        let mut want: Vec<&str> = a.in_order_matches(&l, None, &|| false).unwrap().iter().map(|&i| a.file_name(&a.entries[i as usize])).collect();
        want.reverse();
        assert_eq!(found, want);
    }
}
