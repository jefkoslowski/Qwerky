//! In-memory index of file and folder names under the chosen folders. Only names are read, never file contents.

use serde::Serialize;
use std::fs;
use std::path::{Path, PathBuf};

/// A walk stops here per folder: bounds memory and guards against pathological trees.
const MAX_DEPTH: usize = 12;
/// Names kept in all chosen folders together; about 70 bytes each in memory, so the index stays near 30 MB however large the folders are.
/// A guard against a runaway folder, not a working limit: it is far above what a person keeps in the chosen folders.
pub const TOTAL_NAMES: usize = 3_000_000;

/// Folders Finder shows as one file, the common ones (an in-progress Safari download, iWork documents, disk images, project and library bundles).
/// Their insides are not indexed. A package outside this list is indexed as a folder.
const PACKAGES: &[&str] = &[
    "app", "framework", "bundle", "plugin", "appex", "xpc", "kext", "photoslibrary", "rtfd", "xcodeproj", "xcworkspace", "download", "pages", "numbers", "key", "sparsebundle",
    "fcpbundle", "imovielibrary", "logicx", "band", "playground", "scptd", "dsym",
];
/// Longest name stored: lengths are 16-bit and lowercasing can lengthen a name.
const MAX_NAME_BYTES: usize = 20_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Access {
    Ok,
    /// macOS (or file permissions) refused the folder: nothing from it is indexed.
    Denied,
    Missing,
}

/// A folder the walk entered. Entries keep only the folder's number, so a name costs bytes, not a whole path.
#[derive(Clone)]
struct Dir {
    parent: u32,
    name: Box<str>,
}

#[derive(Clone, Copy)]
pub struct Entry {
    dir: u32,
    name_off: u32,
    name_len: u16,
    /// 0 when the lowercase form is the name itself, which is stored once.
    lower_off: u32,
    lower_len: u16,
    pub kind: Kind,
}

/// The names under one chosen folder. Names live in two shared strings (as they are, and lowercase) so half a million of them stay small.
pub struct RootIndex {
    pub root: PathBuf,
    pub access: Access,
    dirs: Vec<Dir>,
    pub entries: Vec<Entry>,
    names: String,
    lowers: String,
}

impl RootIndex {
    fn new(root: &Path, access: Access) -> Self {
        RootIndex { root: root.to_path_buf(), access, dirs: vec![Dir { parent: u32::MAX, name: "".into() }], entries: Vec::new(), names: String::new(), lowers: String::new() }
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
        if e.lower_len == 0 { return self.raw_shown(e); }
        &self.lowers[e.lower_off as usize..e.lower_off as usize + e.lower_len as usize]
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
        let lower = if kind == Kind::App { name[..name.len() - 4].to_lowercase() } else { name.to_lowercase() };
        let shown = if kind == Kind::App { &name[..name.len() - 4] } else { name };
        let same = lower == shown;
        self.entries.push(Entry {
            dir,
            name_off: self.names.len() as u32,
            name_len: name.len() as u16,
            lower_off: self.lowers.len() as u32,
            lower_len: if same { 0 } else { lower.len() as u16 },
            kind,
        });
        self.names.push_str(name);
        if !same {
            self.lowers.push_str(&lower);
        }
    }

    fn shrink(&mut self) {
        self.dirs.shrink_to_fit();
        self.entries.shrink_to_fit();
        self.names.shrink_to_fit();
        self.lowers.shrink_to_fit();
    }
}

#[derive(Serialize)]
pub struct FolderStatus {
    pub path: String,
    pub files: usize,
    pub access: Access,
}

/// The chosen folders. `LAUNCHER_INDEX_DIRS` (colon-separated) replaces the defaults, for tests and proofs.
pub fn index_roots() -> Vec<PathBuf> {
    if let Some(v) = std::env::var_os("LAUNCHER_INDEX_DIRS") {
        return std::env::split_paths(&v).filter(|p| !p.as_os_str().is_empty()).collect();
    }
    let mut v = vec![PathBuf::from("/Applications")];
    if let Some(h) = std::env::var_os("HOME") {
        let h = Path::new(&h);
        v.extend(["Desktop", "Documents", "Downloads", "Pictures"].iter().map(|d| h.join(d)));
    }
    v
}

fn skipped(name: &str) -> bool {
    name.starts_with('.') || name == "node_modules"
}

fn extension_is_package(name: &str) -> bool {
    name.rsplit_once('.').map_or(false, |(_, e)| PACKAGES.iter().any(|p| e.eq_ignore_ascii_case(p)))
}

fn kind_of(name: &str, is_dir: bool) -> Kind {
    if is_dir && extension_is_package(name) {
        if name.len() > 4 && name[name.len() - 4..].eq_ignore_ascii_case(".app") {
            return Kind::App;
        }
        return Kind::File;
    }
    if is_dir { Kind::Folder } else { Kind::File }
}

/// Walks `root` without following symbolic links, skipping hidden names and `node_modules`.
/// Stops after `budget` names.
pub fn scan_root(root: &Path, budget: usize) -> RootIndex {
    let mut out = RootIndex::new(root, Access::Ok);
    if let Err(e) = fs::read_dir(root) {
        out.access = if e.kind() == std::io::ErrorKind::NotFound { Access::Missing } else { Access::Denied };
        return out;
    }
    walk(&mut out, root, 0, 0, budget);
    out.shrink();
    out
}

/// The indexable names directly in `dir` with their kind, and whether the walk enters them (a real folder, never a link).
fn read_dir_names(dir: &Path) -> Vec<(String, Kind, bool)> {
    let Ok(rd) = fs::read_dir(dir) else { return Vec::new() };
    let mut v = Vec::new();
    for e in rd.flatten() {
        let Ok(name) = e.file_name().into_string() else { continue };
        if skipped(&name) || name.len() > MAX_NAME_BYTES {
            continue;
        }
        let Ok(ft) = e.file_type() else { continue };
        // A link to a folder is listed as a folder but never entered, so a loop cannot trap the walk.
        let is_dir = ft.is_dir() || (ft.is_symlink() && fs::metadata(e.path()).map_or(false, |m| m.is_dir()));
        let kind = kind_of(&name, is_dir);
        v.push((name, kind, ft.is_dir() && kind == Kind::Folder));
    }
    v
}

/// Adds the names under `start` (folder `dir_id` of `out`, `depth` levels below the root) until `out` holds `budget` names.
fn walk(out: &mut RootIndex, start: &Path, dir_id: u32, depth: usize, budget: usize) {
    let mut stack = vec![(start.to_path_buf(), dir_id, depth)];
    while let Some((dir, dir_id, depth)) = stack.pop() {
        for (name, kind, enter) in read_dir_names(&dir) {
            if enter && depth + 1 < MAX_DEPTH {
                out.dirs.push(Dir { parent: dir_id, name: name.as_str().into() });
                stack.push((dir.join(&name), (out.dirs.len() - 1) as u32, depth + 1));
            }
            out.push(dir_id, &name, kind);
            if out.entries.len() >= budget {
                return;
            }
        }
    }
}

/// The index of `old`'s root after one folder, `changed`, was read again: its own names are replaced and the folders inside it that still exist keep what the index
/// holds, so a folder that changes often costs one directory listing. A folder the index does not know yet, or one that is gone, falls back to the nearest
/// folder above it that exists and is known.
pub fn rescan_dir(old: &RootIndex, changed: &Path, budget: usize) -> RootIndex {
    let root = old.root.as_path();
    if old.access != Access::Ok || !changed.starts_with(root) {
        return scan_root(root, budget);
    }
    let mut start = changed.to_path_buf();
    while start != root && !start.is_dir() {
        start.pop();
    }
    let mut target = 0u32;
    let mut depth = 0usize;
    let mut walked = root.to_path_buf();
    for comp in start.strip_prefix(root).unwrap_or(Path::new("")).components() {
        let name = comp.as_os_str().to_string_lossy();
        match old.dirs.iter().position(|d| d.parent == target && *d.name == *name) {
            Some(i) => { target = i as u32; depth += 1; walked.push(comp); }
            None => break,
        }
    }
    let now = read_dir_names(&walked);
    let still: std::collections::HashSet<&str> = now.iter().filter(|(_, _, enter)| *enter).map(|(n, _, _)| n.as_str()).collect();
    // Folders are numbered after their parents, so one pass finds everything below a folder that went away.
    let mut gone = vec![false; old.dirs.len()];
    let mut new_id = vec![u32::MAX; old.dirs.len()];
    let mut out = RootIndex::new(root, Access::Ok);
    new_id[0] = 0;
    for (i, d) in old.dirs.iter().enumerate().skip(1) {
        gone[i] = gone[d.parent as usize] || (d.parent == target && !still.contains(&*d.name));
        if !gone[i] {
            out.dirs.push(Dir { parent: new_id[d.parent as usize], name: d.name.clone() });
            new_id[i] = (out.dirs.len() - 1) as u32;
        }
    }
    for e in &old.entries {
        if e.dir != target && !gone[e.dir as usize] {
            out.push(new_id[e.dir as usize], old.raw(e), e.kind);
        }
    }
    let target_new = new_id[target as usize];
    let kept: std::collections::HashSet<&str> = old.dirs.iter().enumerate().skip(1).filter(|(i, d)| d.parent == target && !gone[*i]).map(|(_, d)| &*d.name).collect();
    for (name, kind, enter) in now {
        if enter && depth + 1 < MAX_DEPTH && !kept.contains(name.as_str()) {
            out.dirs.push(Dir { parent: target_new, name: name.as_str().into() });
            let id = (out.dirs.len() - 1) as u32;
            walk(&mut out, &walked.join(&name), id, depth + 1, budget);
        }
        out.push(target_new, &name, kind);
    }
    out.shrink();
    out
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
            Some(Child { lower: shown.to_lowercase(), name: shown, path: p.to_string_lossy().into_owned(), kind })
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
        .filter_map(|(i, c)| if q.q.is_empty() { Some((i, 0.0)) } else { crate::base_score(&q, &c.lower).map(|s| (i, s)) })
        .collect();
    // Stable: equal scores keep the folders-first, by-name order of `children`.
    v.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
    v.truncate(limit);
    v
}
