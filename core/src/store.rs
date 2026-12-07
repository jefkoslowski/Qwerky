//! Learned-data file: 8-byte header (magic, version, CRC32 of body) plus a postcard body.
//! Written off the calling thread, coalesced, as temp file + full sync + rename.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::JoinHandle;

const MAGIC: &[u8; 3] = b"LRN";
const VERSION: u8 = 2;
/// Consecutive picks of one item for one abbreviation before that item is promoted to the top.
pub const PROMOTE_AT: u32 = 2;
/// Keeps the learned top app for every query typed in a month of heavy use (measured in LAUN-10).
pub const MAX_PAIRS: usize = 1000;

#[derive(Clone, Copy, Default, Serialize, Deserialize)]
pub struct Usage {
    pub count: u32,
    /// Unix seconds of the last choice.
    pub last: u64,
}

/// One typed abbreviation chosen for one app.
#[derive(Clone, Copy, Default, Serialize, Deserialize)]
pub struct Pair {
    pub count: u32,
    /// Days since the Unix epoch of the last choice.
    pub day: u32,
    /// Picks of this item for the abbreviation since the abbreviation last led to a different item.
    pub streak: u32,
}

impl Pair {
    pub fn promoted(&self) -> bool {
        self.streak >= PROMOTE_AT
    }
}

/// Version 1 pair, before streaks existed.
#[derive(Clone, Copy, Deserialize)]
struct PairV1 {
    count: u32,
    day: u32,
}

#[derive(Default, Clone)]
pub struct Learned {
    pub aliases: HashMap<String, String>,
    /// typed abbreviation -> app path -> pair
    pub abbrev: HashMap<String, HashMap<String, Pair>>,
    pub usage: HashMap<String, Usage>,
}

/// On-disk shape: every app path is stored once and referenced by index.
#[derive(Serialize, Deserialize)]
struct Disk {
    paths: Vec<String>,
    aliases: Vec<(String, u32)>,
    abbrev: Vec<(String, Vec<(u32, Pair)>)>,
    usage: Vec<(u32, Usage)>,
}

#[derive(Deserialize)]
struct DiskV1 {
    paths: Vec<String>,
    aliases: Vec<(String, u32)>,
    abbrev: Vec<(String, Vec<(u32, PairV1)>)>,
    usage: Vec<(u32, Usage)>,
}

pub fn today() -> u32 {
    (crate::now() / 86_400) as u32
}

impl Learned {
    pub fn pair_count(&self) -> usize {
        self.abbrev.values().map(|m| m.len()).sum()
    }

    /// When over the cap, drops the weakest tenth of pairs by count / (1 + days / 30).
    pub fn evict(&mut self) {
        if self.pair_count() <= MAX_PAIRS {
            return;
        }
        let t = today();
        let weight = |p: &Pair| p.count as f64 / (1.0 + t.saturating_sub(p.day) as f64 / 30.0);
        let mut all: Vec<(f64, String, String)> = self
            .abbrev
            .iter()
            .flat_map(|(q, m)| m.iter().map(move |(p, v)| (weight(v), q.clone(), p.clone())))
            .collect();
        all.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal).then_with(|| (&a.1, &a.2).cmp(&(&b.1, &b.2))));
        for (_, q, p) in all.into_iter().take(MAX_PAIRS / 10) {
            if let Some(m) = self.abbrev.get_mut(&q) {
                m.remove(&p);
                if m.is_empty() {
                    self.abbrev.remove(&q);
                }
            }
        }
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut index: HashMap<String, u32> = HashMap::new();
        let mut paths: Vec<String> = Vec::new();
        let mut id = |p: &String| -> u32 {
            *index.entry(p.clone()).or_insert_with(|| {
                paths.push(p.clone());
                (paths.len() - 1) as u32
            })
        };
        let mut aliases: Vec<_> = self.aliases.iter().map(|(a, p)| (a.clone(), id(p))).collect();
        aliases.sort();
        let mut abbrev: Vec<_> = self
            .abbrev
            .iter()
            .map(|(q, m)| {
                let mut v: Vec<_> = m.iter().map(|(p, x)| (id(p), *x)).collect();
                v.sort_by_key(|e| e.0);
                (q.clone(), v)
            })
            .collect();
        abbrev.sort_by(|a, b| a.0.cmp(&b.0));
        let mut usage: Vec<_> = self.usage.iter().map(|(p, u)| (id(p), *u)).collect();
        usage.sort_by_key(|e| e.0);
        let body = postcard::to_allocvec(&Disk { paths, aliases, abbrev, usage }).unwrap_or_default();
        let mut out = Vec::with_capacity(8 + body.len());
        out.extend_from_slice(MAGIC);
        out.push(VERSION);
        out.extend_from_slice(&crc32fast::hash(&body).to_le_bytes());
        out.extend_from_slice(&body);
        out
    }

    pub fn decode(bytes: &[u8]) -> Result<Learned, String> {
        if bytes.len() < 8 || &bytes[..3] != MAGIC {
            return Err("not a learned-data file".into());
        }
        let version = bytes[3];
        if version != VERSION && version != 1 {
            return Err(format!("unsupported version {version}"));
        }
        let body = &bytes[8..];
        if crc32fast::hash(body).to_le_bytes() != bytes[4..8] {
            return Err("checksum does not match".into());
        }
        let d: Disk = if version == 1 {
            // Pairs saved before streaks were already promoted by one pick; they stay promoted.
            let o: DiskV1 = postcard::from_bytes(body).map_err(|e| e.to_string())?;
            Disk {
                paths: o.paths,
                aliases: o.aliases,
                abbrev: o.abbrev.into_iter().map(|(q, v)| (q, v.into_iter().map(|(i, p)| (i, Pair { count: p.count, day: p.day, streak: PROMOTE_AT })).collect())).collect(),
                usage: o.usage,
            }
        } else {
            postcard::from_bytes(body).map_err(|e| e.to_string())?
        };
        let path = |i: u32| d.paths.get(i as usize).cloned().ok_or_else(|| "path index out of range".to_string());
        let mut l = Learned::default();
        for (a, i) in &d.aliases {
            l.aliases.insert(a.clone(), path(*i)?);
        }
        for (q, v) in &d.abbrev {
            let m = l.abbrev.entry(q.clone()).or_default();
            for (i, p) in v {
                m.insert(path(*i)?, *p);
            }
        }
        for (i, u) in &d.usage {
            l.usage.insert(path(*i)?, *u);
        }
        Ok(l)
    }

    /// Reads the pre-binary `learned.json` shape (counts only, no per-pair day).
    fn from_legacy_json(s: &str) -> Result<Learned, String> {
        #[derive(Deserialize)]
        struct Old {
            #[serde(default)]
            aliases: HashMap<String, String>,
            #[serde(default)]
            abbrev: HashMap<String, HashMap<String, u32>>,
            #[serde(default)]
            usage: HashMap<String, Usage>,
        }
        let o: Old = serde_json::from_str(s).map_err(|e| e.to_string())?;
        let t = today();
        let abbrev = o
            .abbrev
            .into_iter()
            .map(|(q, m)| (q, m.into_iter().map(|(p, count)| (p, Pair { count, day: t, streak: PROMOTE_AT })).collect()))
            .collect();
        let mut l = Learned { aliases: o.aliases, abbrev, usage: o.usage };
        while l.pair_count() > MAX_PAIRS {
            l.evict();
        }
        Ok(l)
    }
}

/// Moves an unreadable file next to itself so it is never overwritten.
fn set_aside(path: &Path) -> PathBuf {
    let mut name = path.file_name().map(|n| n.to_os_string()).unwrap_or_default();
    name.push(format!(".bad-{}", crate::now()));
    let dest = path.with_file_name(name);
    let _ = fs::rename(path, &dest);
    dest
}

/// Loads `path`; migrates the sibling `.json` once when no binary file exists.
/// An unreadable file is set aside and described in the returned warning.
pub fn load(path: &Path) -> (Learned, Option<String>) {
    let json = path.with_extension("json");
    match fs::read(path) {
        Ok(bytes) => match Learned::decode(&bytes) {
            Ok(l) => (l, None),
            Err(e) => {
                let dest = set_aside(path);
                (Learned::default(), Some(format!("Learned data could not be read ({e}); kept as {} and started fresh.", dest.display())))
            }
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => match fs::read_to_string(&json) {
            Ok(s) => match Learned::from_legacy_json(&s) {
                Ok(l) => {
                    // The JSON goes away only once the binary file is safely on disk.
                    if write_atomic(path, &l.encode()).is_ok() {
                        let _ = fs::remove_file(&json);
                    }
                    (l, None)
                }
                Err(e) => {
                    let dest = set_aside(&json);
                    (Learned::default(), Some(format!("Old learned.json could not be read ({e}); kept as {}.", dest.display())))
                }
            },
            Err(_) => (Learned::default(), None),
        },
        Err(e) => (Learned::default(), Some(format!("Learned data could not be opened ({e}); starting without it."))),
    }
}

pub(crate) fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    let mut f = fs::File::create(&tmp)?;
    f.write_all(bytes)?;
    // std's sync_all is F_FULLFSYNC on macOS; plain fsync would not reach the drive.
    f.sync_all()?;
    fs::rename(&tmp, path)
}

struct Slot {
    /// Latest unwritten request: Some(bytes) writes, None deletes the file.
    pending: Option<Option<Vec<u8>>>,
    quit: bool,
}

/// Background writer; only the newest request is written when several pile up.
pub struct Writer {
    shared: Arc<(Mutex<Slot>, Condvar)>,
    thread: Option<JoinHandle<()>>,
}

impl Writer {
    pub fn new(path: PathBuf) -> Writer {
        let shared = Arc::new((Mutex::new(Slot { pending: None, quit: false }), Condvar::new()));
        let s = shared.clone();
        let thread = std::thread::spawn(move || loop {
            let job = {
                let (m, cv) = &*s;
                let mut g = crate::sync::lock(m);
                while g.pending.is_none() && !g.quit {
                    g = cv.wait(g).unwrap_or_else(std::sync::PoisonError::into_inner);
                }
                match g.pending.take() {
                    Some(j) => j,
                    None => return,
                }
            };
            match job {
                Some(b) => {
                    let _ = write_atomic(&path, &b);
                }
                None => {
                    let _ = fs::remove_file(&path);
                }
            }
        });
        Writer { shared, thread: Some(thread) }
    }

    pub fn submit(&self, job: Option<Vec<u8>>) {
        let (m, cv) = &*self.shared;
        crate::sync::lock(m).pending = Some(job);
        cv.notify_one();
    }
}

impl Drop for Writer {
    /// Finishes the pending write before the engine goes away.
    fn drop(&mut self) {
        {
            let (m, cv) = &*self.shared;
            crate::sync::lock(m).quit = true;
            cv.notify_one();
        }
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}
