//! Launcher core: app index, ranking and local learning. No network code lives here.

pub mod ffi;
pub mod plugins;
pub mod store;
pub mod theme;

use serde::Serialize;
use std::fs;
use std::path::{Path, PathBuf};
use store::{Learned, Pair, Writer};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug, Serialize)]
pub struct AppItem {
    pub name: String,
    pub path: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct Hit {
    pub name: String,
    pub path: String,
    pub score: f64,
    /// "alias", "learned" or "match"
    pub reason: &'static str,
}

/// An app with its lowercase name and words prepared once, so a keystroke does no allocation per app.
struct Prepared {
    item: AppItem,
    lower: String,
    words: Vec<String>,
}

pub struct Engine {
    apps: Vec<Prepared>,
    learned: Learned,
    writer: Option<Writer>,
    warning: Option<String>,
}

pub fn default_roots() -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "/System/Library/CoreServices/Applications", "/System/Library/CoreServices/Finder.app"]
        .iter()
        .map(PathBuf::from)
        .collect();
    if let Some(h) = std::env::var_os("HOME") {
        v.push(Path::new(&h).join("Applications"));
    }
    v
}

pub(crate) fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Lists `.app` bundles in each root, plus one level of plain subfolders (vendor folders).
/// A root that is itself an `.app` bundle is listed directly (Finder is the only app in CoreServices worth showing).
pub fn scan(roots: &[PathBuf]) -> Vec<AppItem> {
    let mut out: Vec<AppItem> = Vec::new();
    for root in roots {
        if let Some(stem) = root.file_name().and_then(|n| n.to_str()).and_then(|n| n.strip_suffix(".app")) {
            if root.is_dir() {
                out.push(AppItem { name: stem.to_string(), path: root.to_string_lossy().to_string() });
            }
            continue;
        }
        let Ok(rd) = fs::read_dir(root) else { continue };
        for e in rd.flatten() {
            let p = e.path();
            let name = e.file_name().to_string_lossy().to_string();
            if let Some(stem) = name.strip_suffix(".app") {
                out.push(AppItem { name: stem.to_string(), path: p.to_string_lossy().to_string() });
            } else if p.is_dir() && !name.starts_with('.') && !roots.contains(&p) {
                if let Ok(sub) = fs::read_dir(&p) {
                    for s in sub.flatten() {
                        let sn = s.file_name().to_string_lossy().to_string();
                        if let Some(stem) = sn.strip_suffix(".app") {
                            out.push(AppItem { name: stem.to_string(), path: s.path().to_string_lossy().to_string() });
                        }
                    }
                }
            }
        }
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out.dedup_by(|a, b| a.path == b.path);
    out
}

fn words(name: &str) -> Vec<String> {
    name.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(|w| w.to_lowercase()).collect()
}

/// Base match tier of `query` against `name`; None when it does not match.
/// `q` is already lowercase; `n` and `ws` are the app's prepared lowercase name and words.
fn base_score(q: &str, n: &str, ws: &[String]) -> Option<f64> {
    if q.is_empty() {
        return None;
    }
    if n == q {
        return Some(1000.0);
    }
    if n.starts_with(q) {
        return Some(900.0);
    }
    // Each query token is a prefix of a later word, in order ("act mon" -> Activity Monitor).
    let toks: Vec<&str> = q.split_whitespace().collect();
    let mut wi = 0;
    let mut all = !toks.is_empty();
    for t in &toks {
        match ws[wi..].iter().position(|w| w.starts_with(t)) {
            Some(p) => wi += p + 1,
            None => {
                all = false;
                break;
            }
        }
    }
    if all {
        return Some(800.0 - ws.len() as f64);
    }
    if q.len() > 1 && n.contains(q) {
        return Some(600.0);
    }
    // Plain subsequence, rewarding matches at word starts.
    let qc: Vec<char> = q.chars().filter(|c| !c.is_whitespace()).collect();
    let nc: Vec<char> = n.chars().collect();
    let mut qi = 0;
    let mut bonus = 0.0;
    for (i, c) in nc.iter().enumerate() {
        if qi < qc.len() && *c == qc[qi] {
            if i == 0 || !nc[i - 1].is_alphanumeric() {
                bonus += 20.0;
            }
            qi += 1;
        }
    }
    if qi == qc.len() && !qc.is_empty() {
        return Some(300.0 + bonus - (nc.len() as f64) * 0.1);
    }
    None
}

impl Engine {
    /// `store` is the learned.bin path. A sibling learned.json is migrated once; an unreadable
    /// file is set aside and described by `warning()`.
    pub fn new(store: Option<PathBuf>) -> Self {
        let (learned, warning) = match &store {
            Some(p) => store::load(p),
            None => (Learned::default(), None),
        };
        Engine { apps: Vec::new(), learned, writer: store.map(Writer::new), warning }
    }

    pub fn warning(&self) -> Option<&str> {
        self.warning.as_deref()
    }

    pub fn set_apps(&mut self, apps: Vec<AppItem>) {
        self.apps = apps
            .into_iter()
            .map(|item| Prepared { lower: item.name.to_lowercase(), words: words(&item.name), item })
            .collect();
    }

    pub fn app_count(&self) -> usize {
        self.apps.len()
    }

    fn save(&mut self) {
        self.learned.evict();
        if let Some(w) = &self.writer {
            w.submit(Some(self.learned.encode()));
        }
    }

    pub fn search(&self, query: &str, limit: usize) -> Vec<Hit> {
        let q = query.trim().to_lowercase();
        let t = now();
        let mut hits: Vec<Hit> = Vec::new();
        for p in &self.apps {
            let a = &p.item;
            let mut score;
            let mut reason = "match";
            if self.learned.aliases.get(&q).map_or(false, |p| *p == a.path) {
                score = 100_000.0;
                reason = "alias";
            } else if let Some(c) = self.learned.abbrev.get(&q).and_then(|m| m.get(&a.path)) {
                score = 10_000.0 + c.count as f64;
                reason = "learned";
            } else if q.is_empty() {
                score = 0.0;
            } else if let Some(s) = base_score(&q, &p.lower, &p.words) {
                score = s;
            } else {
                continue;
            }
            if let Some(u) = self.learned.usage.get(&a.path) {
                // Frequency (capped) plus recency (decays over ~a week); never outranks a better match tier.
                let age_days = t.saturating_sub(u.last) as f64 / 86_400.0;
                score += (u.count.min(20) as f64) * 0.5 + 10.0 / (1.0 + age_days);
            }
            hits.push(Hit { name: a.name.clone(), path: a.path.clone(), score, reason });
        }
        hits.sort_by(|a, b| {
            b.score
                .partial_cmp(&a.score)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then(a.name.len().cmp(&b.name.len()))
                .then(a.name.cmp(&b.name))
        });
        hits.truncate(limit);
        hits
    }

    /// How many times `path` was chosen after typing `query`.
    pub fn uses(&self, query: &str, path: &str) -> u32 {
        self.learned.abbrev.get(&query.trim().to_lowercase()).and_then(|m| m.get(path)).map_or(0, |p| p.count)
    }

    /// Records that `path` was chosen after typing `query`.
    pub fn learn(&mut self, query: &str, path: &str) {
        let q = query.trim().to_lowercase();
        if !q.is_empty() {
            let pair: &mut Pair = self.learned.abbrev.entry(q).or_default().entry(path.to_string()).or_default();
            pair.count += 1;
            pair.day = store::today();
        }
        let u = self.learned.usage.entry(path.to_string()).or_default();
        u.count += 1;
        u.last = now();
        self.save();
    }

    pub fn set_alias(&mut self, alias: &str, path: &str) {
        let a = alias.trim().to_lowercase();
        if !a.is_empty() {
            self.learned.aliases.insert(a, path.to_string());
            self.save();
        }
    }

    pub fn forget(&mut self) {
        self.learned = Learned::default();
        if let Some(w) = &self.writer {
            w.submit(None);
        }
    }
}
