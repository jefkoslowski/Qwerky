//! Launcher core: app index, ranking and local learning. No network code lives here.

pub mod ffi;
pub mod theme;

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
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

#[derive(Default, Serialize, Deserialize)]
struct Usage {
    count: u32,
    last: u64,
}

#[derive(Default, Serialize, Deserialize)]
pub struct Learned {
    aliases: HashMap<String, String>,
    /// typed abbreviation -> app path -> times chosen
    abbrev: HashMap<String, HashMap<String, u32>>,
    usage: HashMap<String, Usage>,
}

pub struct Engine {
    apps: Vec<AppItem>,
    learned: Learned,
    store: Option<PathBuf>,
}

pub fn default_roots() -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"]
        .iter()
        .map(PathBuf::from)
        .collect();
    if let Some(h) = std::env::var_os("HOME") {
        v.push(Path::new(&h).join("Applications"));
    }
    v
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Lists `.app` bundles in each root, plus one level of plain subfolders (vendor folders).
pub fn scan(roots: &[PathBuf]) -> Vec<AppItem> {
    let mut out: Vec<AppItem> = Vec::new();
    for root in roots {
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
fn base_score(query: &str, name: &str) -> Option<f64> {
    let q = query.to_lowercase();
    let n = name.to_lowercase();
    if q.is_empty() {
        return None;
    }
    if n == q {
        return Some(1000.0);
    }
    if n.starts_with(&q) {
        return Some(900.0);
    }
    // Each query token is a prefix of a later word, in order ("act mon" -> Activity Monitor).
    let ws = words(name);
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
    if q.len() > 1 && n.contains(&q) {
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
    pub fn new(store: Option<PathBuf>) -> Self {
        let learned = store
            .as_ref()
            .and_then(|p| fs::read_to_string(p).ok())
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        Engine { apps: Vec::new(), learned, store }
    }

    pub fn set_apps(&mut self, apps: Vec<AppItem>) {
        self.apps = apps;
    }

    pub fn app_count(&self) -> usize {
        self.apps.len()
    }

    fn save(&self) {
        let Some(p) = &self.store else { return };
        if let Some(dir) = p.parent() {
            let _ = fs::create_dir_all(dir);
        }
        if let Ok(s) = serde_json::to_string(&self.learned) {
            let tmp = p.with_extension("tmp");
            if fs::write(&tmp, s).is_ok() {
                let _ = fs::rename(&tmp, p);
            }
        }
    }

    pub fn search(&self, query: &str, limit: usize) -> Vec<Hit> {
        let q = query.trim().to_lowercase();
        let t = now();
        let mut hits: Vec<Hit> = Vec::new();
        for a in &self.apps {
            let mut score;
            let mut reason = "match";
            if self.learned.aliases.get(&q).map_or(false, |p| *p == a.path) {
                score = 100_000.0;
                reason = "alias";
            } else if let Some(c) = self.learned.abbrev.get(&q).and_then(|m| m.get(&a.path)) {
                score = 10_000.0 + *c as f64;
                reason = "learned";
            } else if q.is_empty() {
                score = 0.0;
            } else if let Some(s) = base_score(&q, &a.name) {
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

    /// Records that `path` was chosen after typing `query`.
    pub fn learn(&mut self, query: &str, path: &str) {
        let q = query.trim().to_lowercase();
        if !q.is_empty() {
            *self.learned.abbrev.entry(q).or_default().entry(path.to_string()).or_insert(0) += 1;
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
        if let Some(p) = &self.store {
            let _ = fs::remove_file(p);
        }
    }
}
