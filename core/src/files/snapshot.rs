//! The file index of one chosen folder saved to disk, so the next launch reads it back instead of walking the folder.
//!
//! The file also holds the FSEvents event id the names were current at and the volume it belongs to. The app starts its change stream from that id, so what changed
//! while Qwerky was not running comes back as ordinary changed-folder events; a deleted name leaves the index when its folder is read again, so no separate record
//! of deletions is kept. The file is only ever replaced whole (temporary file, full sync, rename), and anything that does not check out is ignored, never trusted.

use super::{Access, Dir, Entry, Kind, RootIndex};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

const MAGIC: &[u8; 3] = b"QIX";
const VERSION: u8 = 2;

/// Bump when the rules for what is indexed change (what is skipped, what counts as a package, how names are folded for matching), so an index saved under the old rules is read again.
pub const INDEX_RULES: u32 = 3;

/// A saved index older than this since its last full walk is used at once but read in full again in the background: the change journal that would replay what
/// happened in between is not kept forever.
const MAX_AGE_SECS: u64 = 7 * 86_400;

#[derive(Serialize, Deserialize)]
struct Disk {
    root: String,
    rules: u32,
    skip_hidden: bool,
    /// Identifies the volume the event id belongs to; ids from another volume (or a rebuilt one) mean nothing.
    volume: String,
    event_id: u64,
    scanned_at: u64,
    dirs: Vec<Dir>,
    entries: Vec<Entry>,
    names: String,
    lowers: Vec<u8>,
}

/// A saved index that passed every check.
pub struct Loaded {
    pub index: RootIndex,
    /// The change stream resumes after this id.
    pub event_id: u64,
    /// Last walked in full more than a week ago.
    pub stale: bool,
}

fn file_for(dir: &Path, root: &Path) -> PathBuf {
    dir.join(format!("index-{:08x}.bin", crc32fast::hash(root.to_string_lossy().as_bytes())))
}

/// Saves `idx`, current as of `event_id` on `volume`. A folder that was refused or is missing has nothing worth keeping.
pub fn save_snapshot(dir: &Path, idx: &RootIndex, volume: &str, event_id: u64) -> std::io::Result<()> {
    if idx.access != Access::Ok {
        return forget_snapshot(dir, &idx.root);
    }
    let disk = Disk {
        root: idx.root.to_string_lossy().into_owned(),
        rules: INDEX_RULES,
        skip_hidden: super::skip_hidden(),
        volume: volume.to_string(),
        event_id,
        scanned_at: idx.scanned_at,
        dirs: idx.dirs.clone(),
        entries: idx.entries.clone(),
        names: idx.names.clone(),
        lowers: idx.lowers.clone(),
    };
    let body = postcard::to_allocvec(&disk).map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e.to_string()))?;
    let mut out = Vec::with_capacity(8 + body.len());
    out.extend_from_slice(MAGIC);
    out.push(VERSION);
    out.extend_from_slice(&crc32fast::hash(&body).to_le_bytes());
    out.extend_from_slice(&body);
    crate::store::write_atomic(&file_for(dir, &idx.root), &out)
}

/// Deletes the saved index of `root`, if any.
pub fn forget_snapshot(dir: &Path, root: &Path) -> std::io::Result<()> {
    match fs::remove_file(file_for(dir, root)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// The saved index of `root` when it is intact, was made for this `volume` under the same rules, and every offset in it lands inside its strings.
pub fn load_snapshot(dir: &Path, root: &Path, volume: &str) -> Option<Loaded> {
    let bytes = fs::read(file_for(dir, root)).ok()?;
    if bytes.len() < 8 || &bytes[..3] != MAGIC || bytes[3] != VERSION || crc32fast::hash(&bytes[8..]).to_le_bytes() != bytes[4..8] {
        return None;
    }
    let d: Disk = postcard::from_bytes(&bytes[8..]).ok()?;
    if Path::new(&d.root) != root || d.rules != INDEX_RULES || d.skip_hidden != super::skip_hidden() || d.volume != volume || d.event_id == 0 {
        return None;
    }
    let index = RootIndex { root: root.to_path_buf(), access: Access::Ok, dirs: d.dirs, entries: d.entries, names: d.names, lowers: d.lowers, scanned_at: d.scanned_at };
    if !consistent(&index) {
        return None;
    }
    let stale = crate::now().saturating_sub(index.scanned_at) > MAX_AGE_SECS;
    Some(Loaded { index, event_id: d.event_id, stale })
}

/// Whether every number in `idx` can be used to slice its strings and walk its folders without panicking. The checksum catches damage; this catches a file
/// that is intact but was written by something else.
fn consistent(idx: &RootIndex) -> bool {
    if idx.dirs.first().map_or(true, |d| d.parent != u32::MAX) {
        return false;
    }
    // Folders are numbered after their parents; `path` and the rescan rely on it.
    if !idx.dirs.iter().enumerate().skip(1).all(|(i, d)| (d.parent as usize) < i) {
        return false;
    }
    let ok_span = |s: &str, off: u32, len: usize| {
        let (a, b) = (off as usize, off as usize + len);
        b <= s.len() && s.is_char_boundary(a) && s.is_char_boundary(b)
    };
    let names_ok = idx.entries.iter().all(|e| {
        let raw_ok = ok_span(&idx.names, e.name_off, e.name_len as usize);
        // An app's shown name cuts four bytes (`.app`) off the end.
        let app_ok = e.kind != Kind::App || (e.name_len as usize > 4 && idx.names.is_char_boundary(e.name_off as usize + e.name_len as usize - 4));
        (e.dir as usize) < idx.dirs.len() && raw_ok && app_ok
    });
    // The scan reads the folded names as one blob and counts on the entries standing in its order.
    names_ok && idx.blob_is_consistent()
}

#[cfg(test)]
mod tests {
    use super::*;

    // Intent: LAUN-107 RICE #6 - a saved index whose checksum is right but whose offsets point outside its strings must be ignored, not sliced (a panic on launch).
    #[test]
    fn an_intact_file_with_offsets_outside_its_strings_is_ignored() {
        let dir = std::env::temp_dir().join(format!("launcher-snapshot-offsets-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let root = Path::new("/Users/someone/Downloads");
        let mut idx = RootIndex::new(root, Access::Ok);
        idx.push(0, "Relatório 2026.pdf", Kind::File);
        save_snapshot(&dir, &idx, "VOL", 10).unwrap();
        assert!(load_snapshot(&dir, root, "VOL").is_some());

        // `é` is two bytes: an offset into the middle of it is not a boundary.
        for bad in [|e: &mut Entry| e.name_off = 9_999, |e: &mut Entry| e.name_len = 9_999, |e: &mut Entry| e.dir = 5, |e: &mut Entry| e.name_len = 6, |e: &mut Entry| e.lower_off = 3, |e: &mut Entry| e.lower_len = 2] {
            let mut broken = RootIndex::new(root, Access::Ok);
            broken.push(0, "Relatório 2026.pdf", Kind::File);
            bad(&mut broken.entries[0]);
            save_snapshot(&dir, &broken, "VOL", 10).unwrap();
            assert!(load_snapshot(&dir, root, "VOL").is_none());
        }
        let _ = fs::remove_dir_all(&dir);
    }
}
