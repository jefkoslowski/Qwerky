//! Qwerky core: app index, ranking and local learning. No network code lives here.

pub mod ffi;
pub mod files;
pub mod localized;
pub mod operators;
pub mod places;
pub mod plugins;
pub mod store;
pub mod sync;
pub mod theme;

use files::{FolderStatus, RootIndex};
use serde::Serialize;
use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::fs;
use std::path::{Path, PathBuf};
use store::{Learned, Pair, Writer};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug, Default, Serialize)]
pub struct AppItem {
    pub name: String,
    pub path: String,
    /// The app's display names in other languages (from `InfoPlist.loctable`); they are matched, never shown.
    pub localized: Vec<String>,
}

//@wire
#[derive(Clone, Debug, Serialize)]
pub struct Hit {
    pub name: String,
    pub path: String,
    pub score: f64,
    /// "alias", "learned" or "match"
    pub reason: &'static str,
    /// "app", "file" or "folder"
    pub kind: &'static str,
    /// Positions (Unicode scalars) of `name` that the query matched, ascending; empty for alias and learned hits.
    pub indices: Vec<u32>,
}

/// An app with its lowercase name prepared once, so a keystroke does no allocation per app.
struct Prepared {
    item: AppItem,
    lower: String,
    /// Folded localized names; a query may match any of them.
    localized: Vec<String>,
}

/// What Settings > Learning shows.
#[derive(Debug, Serialize)]
pub struct LearningStats {
    /// Typed abbreviations that are remembered for an item.
    pub abbreviations: usize,
    /// Times an item was opened since learning began.
    pub launches: u64,
    /// The most used abbreviations, most used first: (abbreviation, item path, times).
    pub top: Vec<(String, String, u32)>,
}

pub struct Engine {
    apps: Vec<Prepared>,
    /// What a file search reads. They are shared, so a search can run after the engine's lock is released while a later change copies them.
    app_paths: Arc<HashSet<String>>,
    roots: Vec<Arc<RootIndex>>,
    /// File names (last path component) that learning mentions, so a search builds a full path only for those.
    learned_names: Arc<HashSet<String>>,
    learned: Arc<Learned>,
    narrow: Arc<Mutex<NarrowCache>>,
    writer: Option<Writer>,
    /// Where saved file indexes live: next to the learned-data file. None keeps nothing on disk.
    index_dir: Option<PathBuf>,
    warning: Option<String>,
    /// Where Home, Desktop and the other standard folders are looked for; the HOME of the process unless a test says otherwise.
    home: Option<PathBuf>,
    /// Finder's names for the standard folders in the person's language, keyed by file-system name.
    finder_names: HashMap<String, String>,
    /// Off: choosing an item records nothing.
    learning: bool,
}

/// Where macOS keeps Safari and other apps it updates separately from the system volume. Older releases link them from /Applications; newer ones may not.
const CRYPTEX_APPS: &str = "/System/Cryptexes/App/System/Applications";

pub fn default_roots() -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", CRYPTEX_APPS, "/System/Library/CoreServices/Applications", "/System/Library/CoreServices/Finder.app"]
        .iter()
        .map(PathBuf::from)
        .collect();
    if let Some(h) = std::env::var_os("HOME") {
        v.push(Path::new(&h).join("Applications"));
    }
    v
}

/// The folders that would be indexed right now.
pub fn index_roots_for_tests() -> Vec<PathBuf> {
    files::index_roots()
}

pub(crate) fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Lists `.app` bundles in each root, plus one level of plain subfolders (vendor folders).
/// A root that is itself an `.app` bundle is listed directly (Finder is the only app in CoreServices worth showing).
pub fn scan(roots: &[PathBuf]) -> Vec<AppItem> {
    let mut out: Vec<AppItem> = Vec::new();
    // The same bundle can be reached by two roots (a link in /Applications into the Cryptex); the first path seen is kept because learning is keyed by it.
    let mut seen: HashSet<PathBuf> = HashSet::new();
    let mut add = |out: &mut Vec<AppItem>, stem: &str, p: &Path| {
        if seen.insert(fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf())) {
            out.push(AppItem { name: stem.to_string(), path: p.to_string_lossy().to_string(), localized: localized::display_names(p, stem) });
        }
    };
    for root in roots {
        if let Some(stem) = root.file_name().and_then(|n| n.to_str()).and_then(|n| n.strip_suffix(".app")) {
            if root.is_dir() {
                add(&mut out, stem, root);
            }
            continue;
        }
        let Ok(rd) = fs::read_dir(root) else { continue };
        for e in rd.flatten() {
            let p = e.path();
            let name = e.file_name().to_string_lossy().to_string();
            if let Some(stem) = name.strip_suffix(".app") {
                add(&mut out, stem, &p);
            } else if p.is_dir() && !name.starts_with('.') && !roots.contains(&p) {
                if let Ok(sub) = fs::read_dir(&p) {
                    for s in sub.flatten() {
                        let sn = s.file_name().to_string_lossy().to_string();
                        if let Some(stem) = sn.strip_suffix(".app") {
                            add(&mut out, stem, &s.path());
                        }
                    }
                }
            }
        }
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

/// Lowercase form of one character for matching, or None for a combining mark, which is dropped.
/// Every other character maps to exactly one, so a folded name lines up with its raw characters one to one.
pub(crate) fn fold_char(c: char) -> Option<char> {
    if ('\u{300}'..='\u{36F}').contains(&c) {
        return None;
    }
    let l = c.to_lowercase().next().unwrap_or(c);
    if l.is_ascii() {
        return Some(l);
    }
    const GROUPS: &[(&str, char)] = &[
        ("àáâãäåāăą", 'a'), ("çćĉċč", 'c'), ("ďđ", 'd'), ("èéêëēĕėęě", 'e'), ("ĝğġģ", 'g'), ("ĥħ", 'h'), ("ìíîïĩīĭįı", 'i'),
        ("ĵ", 'j'), ("ķ", 'k'), ("ĺļľŀł", 'l'), ("ñńņň", 'n'), ("òóôõöøōŏő", 'o'), ("ŕŗř", 'r'), ("śŝşšß", 's'), ("ţťŧ", 't'),
        ("ùúûüũūŭůűų", 'u'), ("ŵ", 'w'), ("ýÿŷ", 'y'), ("źżž", 'z'),
    ];
    Some(GROUPS.iter().find(|(set, _)| set.contains(l)).map_or(l, |(_, base)| *base))
}

/// The lowercase, accent-free form every name and query is compared in ("Relatório" -> "relatorio").
pub(crate) fn fold(s: &str) -> String {
    s.chars().filter_map(fold_char).collect()
}

/// A trimmed folded query with the pieces every name is compared against, made once per search.
pub(crate) struct Query {
    pub(crate) q: String,
    toks: Vec<String>,
    /// The query's letters without spaces: any match needs them in this order inside the name.
    pub(crate) letters: Vec<char>,
}

impl Query {
    pub(crate) fn new(q: &str) -> Self {
        let q = fold(q.trim());
        Query { toks: q.split_whitespace().map(String::from).collect(), letters: q.chars().filter(|c| !c.is_whitespace()).collect(), q }
    }
}

/// One matchable character of a name: its folded form, where it sits in the raw name, and whether a word starts here.
struct Ch {
    c: char,
    /// Index in scalars of the raw name.
    at: u32,
    start: bool,
}

/// The name's matchable characters. A word starts after anything that is not a letter or digit, at a capital after a lowercase letter or
/// digit ("ActivityMonitor"), and at the last capital of a run before a lowercase letter ("HTTPServer" -> HTTP, Server).
fn chars_of(raw: &str) -> Vec<Ch> {
    let mut out: Vec<Ch> = Vec::with_capacity(raw.len());
    let mut prev: Option<char> = None;
    let next_is_lower = |it: &std::str::Chars| it.clone().find(|c| !('\u{300}'..='\u{36F}').contains(c)).map_or(false, |c| c.is_lowercase());
    let mut it = raw.chars();
    let mut at = 0u32;
    while let Some(c) = it.next() {
        if let Some(f) = fold_char(c) {
            let start = match prev {
                None => c.is_alphanumeric(),
                Some(p) => c.is_alphanumeric() && (!p.is_alphanumeric() || c.is_uppercase() && (p.is_lowercase() || p.is_ascii_digit() || (p.is_uppercase() && next_is_lower(&it)))),
            };
            out.push(Ch { c: f, at, start });
            prev = Some(c);
        }
        at += 1;
    }
    out
}

/// Raw positions of the scalar at `ch` plus the combining marks that follow it, so a highlighted letter keeps its accent.
fn push_span(out: &mut Vec<u32>, raw: &[char], ch: &Ch) {
    out.push(ch.at);
    let mut i = ch.at as usize + 1;
    while i < raw.len() && ('\u{300}'..='\u{36F}').contains(&raw[i]) {
        out.push(i as u32);
        i += 1;
    }
}

const FUZZY_BASE: f64 = 300.0;
/// Initials ("am" -> Activity Monitor) sit above plain fuzzy and below a substring.
const INITIALS_BASE: f64 = 700.0;

/// Best-scoring placement of `letters` as a subsequence of `ch`: letters at word starts and next to each other score,
/// skipped characters cost a little. Returns the score and the chosen positions.
fn fuzzy(letters: &[char], ch: &[Ch]) -> Option<(f64, Vec<usize>)> {
    let (m, n) = (letters.len(), ch.len());
    if m == 0 || m > n {
        return None;
    }
    const NONE: f64 = f64::NEG_INFINITY;
    let (word, run, gap, lead) = (20.0, 12.0, 1.5, 0.3);
    // best[i][j]: letters 0..=i placed with letter i at j; from[i][j]: where letter i-1 sat.
    let mut best = vec![NONE; m * n];
    let mut from = vec![usize::MAX; m * n];
    for i in 0..m {
        for j in i..n {
            if ch[j].c != letters[i] {
                continue;
            }
            let here = if ch[j].start { word } else { 0.0 };
            if i == 0 {
                best[j] = here - lead * j as f64;
                continue;
            }
            let mut top = (NONE, usize::MAX);
            for k in (i - 1)..j {
                let prev = best[(i - 1) * n + k];
                if prev == NONE {
                    continue;
                }
                let s = prev + if k + 1 == j { run } else { -gap * (j - k - 1) as f64 };
                if s > top.0 {
                    top = (s, k);
                }
            }
            if top.1 != usize::MAX {
                best[i * n + j] = here + top.0;
                from[i * n + j] = top.1;
            }
        }
    }
    let (mut j, mut s) = (usize::MAX, NONE);
    for k in 0..n {
        if best[(m - 1) * n + k] > s {
            s = best[(m - 1) * n + k];
            j = k;
        }
    }
    if j == usize::MAX {
        return None;
    }
    let mut at = vec![0; m];
    for i in (0..m).rev() {
        at[i] = j;
        j = from[i * n + j];
    }
    Some((s, at))
}

/// Match tier of the query against a name, and which of its characters matched.
/// `lower` is the folded name that the index stores; `raw` is the name as shown, which supplies the capitals.
/// `scattered` false leaves out the plain fuzzy tier: letters in order that are not all at word starts.
fn analyze(q: &Query, lower: &str, raw: &str, want: bool, scattered: bool) -> Option<(f64, Vec<u32>)> {
    if q.q.is_empty() {
        return None;
    }
    let qn = q.q.chars().count() as u32;
    let first = |n: u32| -> Vec<u32> { if want { (0..n).collect() } else { Vec::new() } };
    if lower == q.q {
        return Some((1000.0, first(qn)));
    }
    if lower.starts_with(&q.q) {
        return Some((900.0, first(qn)));
    }
    let ch = chars_of(raw);
    let spans = |ix: &[usize]| -> Vec<u32> {
        if !want {
            return Vec::new();
        }
        let rc: Vec<char> = raw.chars().collect();
        let mut out = Vec::new();
        for &i in ix {
            push_span(&mut out, &rc, &ch[i]);
        }
        out
    };
    // Each query token is a prefix of a later word, in order ("act mon" -> Activity Monitor, "act mon" -> ActivityMonitor).
    if !q.toks.is_empty() {
        let starts: Vec<usize> = (0..ch.len()).filter(|&i| ch[i].start).collect();
        let (mut w, mut picked, mut ok) = (0, Vec::new(), true);
        for t in &q.toks {
            let tc: Vec<char> = t.chars().collect();
            let found = (w..starts.len()).find(|&k| {
                let s = starts[k];
                s + tc.len() <= ch.len() && (0..tc.len()).all(|x| ch[s + x].c == tc[x])
            });
            match found {
                Some(k) => {
                    picked.extend(starts[k]..starts[k] + tc.len());
                    w = k + 1;
                }
                None => {
                    ok = false;
                    break;
                }
            }
        }
        if ok {
            return Some((800.0 - starts.len() as f64, spans(&picked)));
        }
    }
    if q.q.chars().count() > 1 {
        if let Some(b) = lower.find(&q.q) {
            let from = lower[..b].chars().count();
            return Some((600.0, spans(&(from..from + qn as usize).collect::<Vec<_>>())));
        }
    }
    let (s, at) = fuzzy(&q.letters, &ch)?;
    let len = ch.len() as f64;
    let initials = q.letters.len() > 1 && at.iter().all(|&i| ch[i].start);
    if !initials && !scattered {
        return None;
    }
    let tier = if initials { INITIALS_BASE } else { FUZZY_BASE };
    Some(((tier + s - len * 0.1).min(tier + 50.0), spans(&at)))
}

/// Base match tier of the query against the folded name `lower` (shown as `raw`); None when it does not match.
pub(crate) fn base_score(q: &Query, lower: &str, raw: &str) -> Option<f64> {
    analyze(q, lower, raw, false, true).map(|(s, _)| s)
}

/// Base match tier against a name the result never shows: an app's name in another language. Scattered letters do not match it:
/// nothing on the row would show why it is there, and with about 35 such names per app, letters in order turn up in one of them for
/// many words ("mail" listed ten other apps; "safe" listed Screenshot, for its Dutch name "Schermafbeelding", above a file named "Safari ...").
pub(crate) fn hidden_name_score(q: &Query, lower: &str, raw: &str) -> Option<f64> {
    analyze(q, lower, raw, false, false).map(|(s, _)| s)
}

/// The characters of `raw` that the query matched, as scalar positions.
pub(crate) fn match_indices(q: &Query, lower: &str, raw: &str) -> Vec<u32> {
    analyze(q, lower, raw, true, true).map(|(_, i)| i).unwrap_or_default()
}

/// Frequency (capped) plus recency (decays over ~a week); never outranks a better match tier.
fn boost(l: &Learned, path: &str, t: u64) -> f64 {
    match l.usage.get(path) {
        Some(u) => (u.count.min(20) as f64) * 0.5 + 10.0 / (1.0 + t.saturating_sub(u.last) as f64 / 86_400.0),
        None => 0.0,
    }
}

/// Above the gap between neighbouring match tiers but below a substring match over a fuzzy one, so a learned
/// longer abbreviation lifts its item among weak matches of a shorter prefix without overriding a clearly better name.
const PREFIX_BOOST: f64 = 150.0;

/// Items that a promoted longer abbreviation starting with the query was chosen for: path -> boost.
/// Computed once per search; scanning the learned abbreviations per candidate would cost an app count times a thousand.
fn prefix_boosts<'a>(l: &'a Learned, q: &Query) -> HashMap<&'a str, f64> {
    let mut out: HashMap<&str, f64> = HashMap::new();
    if q.q.is_empty() {
        return out;
    }
    for (abbr, m) in &l.abbrev {
        if abbr.len() > q.q.len() && abbr.starts_with(&q.q) {
            for (path, pair) in m {
                if pair.promoted() {
                    out.insert(path.as_str(), PREFIX_BOOST);
                }
            }
        }
    }
    out
}

/// Final score and reason for one candidate whose name scored `base`.
fn score(l: &Learned, pre: &HashMap<&str, f64>, q: &Query, t: u64, path: &str, base: Option<f64>) -> Option<(f64, &'static str)> {
    let (s, reason) = if l.aliases.get(&q.q).map_or(false, |p| p == path) {
        (100_000.0, "alias")
    } else if let Some(c) = l.abbrev.get(&q.q).and_then(|m| m.get(path)).filter(|c| c.promoted()) {
        (10_000.0 + c.count as f64, "learned")
    } else if q.q.is_empty() {
        (0.0, "match")
    } else {
        (base? + pre.get(path).copied().unwrap_or(0.0), "match")
    };
    Some((s + boost(l, path, t), reason))
}

/// Best score first; on a tie an app comes before a file, then the shorter name, then alphabetical.
fn hit_order(a: &Hit, b: &Hit) -> Ordering {
    b.score
        .partial_cmp(&a.score)
        .unwrap_or(Ordering::Equal)
        .then((a.kind != "app").cmp(&(b.kind != "app")))
        .then(a.name.len().cmp(&b.name.len()))
        .then(a.name.cmp(&b.name))
}

/// Joins app hits and file hits into one ranked list.
pub fn merge(mut apps: Vec<Hit>, files: Vec<Hit>, limit: usize) -> Vec<Hit> {
    apps.extend(files);
    apps.sort_by(hit_order);
    // A chosen folder inside another chosen folder is both a place and a name in the index.
    let mut seen = HashSet::new();
    apps.retain(|h| seen.insert(h.path.clone()));
    apps.truncate(limit);
    apps
}

/// The names the last file search matched by letters alone, per folder. A query that extends it (the letters typed so far are still in it, in order) can
/// only match names the last one matched, so it looks at those instead of every name. Folders are held weakly: a changed index is a different folder
/// and the cache is dropped, never read against names it was not made from.
#[derive(Default)]
pub(crate) struct NarrowCache {
    letters: Vec<char>,
    roots: Vec<(std::sync::Weak<RootIndex>, Vec<u32>)>,
    /// How many searches in a row started from this cache rather than from every name, for tests.
    #[cfg(test)]
    narrowed: u32,
}

/// Beyond this many names a cache costs more memory than the scan it saves.
const NARROW_CACHE_MAX: usize = 400_000;

fn is_subsequence(short: &[char], long: &[char]) -> bool {
    let mut it = long.iter();
    short.iter().all(|c| it.any(|x| x == c))
}

impl NarrowCache {
    fn usable_for(&self, letters: &[char], roots: &[Arc<RootIndex>]) -> bool {
        !self.letters.is_empty()
            && self.roots.len() == roots.len()
            && is_subsequence(&self.letters, letters)
            && self.roots.iter().zip(roots).all(|((w, _), r)| std::ptr::eq(w.as_ptr(), Arc::as_ptr(r)))
    }
}

/// A snapshot of the file index and of what learning knows, searchable without the engine's lock.
pub struct FilesView {
    narrow: Arc<Mutex<NarrowCache>>,
    roots: Vec<Arc<RootIndex>>,
    learned: Arc<Learned>,
    names: Arc<HashSet<String>>,
    app_paths: Arc<HashSet<String>>,
}

impl FilesView {
    pub fn search(&self, query: &str, limit: usize) -> Vec<Hit> {
        self.search_until(query, limit, &|| false).unwrap_or_default()
    }

    /// Like `search`, but stops as soon as `cancelled` answers true (the person typed past this query) and returns None then.
    pub fn search_until(&self, query: &str, limit: usize, cancelled: &dyn Fn() -> bool) -> Option<Vec<Hit>> {
        let t = now();
        let (text, filter) = operators::parse(query, t as i64);
        let q = Query::new(&text);
        if q.q.is_empty() && !filter.selects() {
            return Some(Vec::new());
        }
        // Only a date asks for the file system's answer, so it is read last, and for a list without name text it also orders the list, newest first.
        let by_date = q.q.is_empty() && filter.needs_date();
        let limit = limit.max(1);
        let l = &*self.learned;
        // Names that learning mentions get a full path and their boost; they are few.
        let mut learned: Vec<Hit> = Vec::new();
        let pre = prefix_boosts(l, &q);
        // Every other name scores exactly its base, so only the `limit` best are kept, best first: (score, root, index).
        let mut top: Vec<(f64, usize, usize)> = Vec::new();
        // An alias or learned abbreviation finds its file whatever the name looks like.
        let forced: Vec<&str> = l
            .aliases
            .get(&q.q)
            .into_iter()
            .chain(l.abbrev.get(&q.q).into_iter().flat_map(|m| m.iter().filter(|(_, p)| p.promoted()).map(|(k, _)| k)))
            .filter_map(|p| Path::new(p).file_name().and_then(|n| n.to_str()))
            .collect();
        let order = |a: &(f64, usize, usize), b: &(f64, usize, usize)| {
            let (ra, rb) = (&self.roots[a.1], &self.roots[b.1]);
            let (na, nb) = (ra.name(&ra.entries[a.2]), rb.name(&rb.entries[b.2]));
            b.0.partial_cmp(&a.0).unwrap_or(Ordering::Equal).then(na.len().cmp(&nb.len())).then(na.cmp(nb))
        };
        // Names whose letters hold the query's in order: from the last search's matches when the query only grew, otherwise from all names.
        let prior = if q.q.is_empty() {
            None
        } else {
            let mut c = crate::sync::lock(&self.narrow);
            if c.usable_for(&q.letters, &self.roots) { Some(std::mem::take(&mut *c)) } else { None }
        };
        let mut matched: Vec<(std::sync::Weak<RootIndex>, Vec<u32>)> = Vec::new();
        for (ri, r) in self.roots.iter().enumerate() {
            if cancelled() {
                return None;
            }
            let by_letters: Vec<u32> = if q.q.is_empty() {
                (0..r.entries.len() as u32).collect()
            } else {
                r.in_order_matches(&q.letters, prior.as_ref().map(|p| p.roots[ri].1.as_slice()), cancelled)?
            };
            // A name that learning chose for this query is found whatever its letters look like.
            let extra: Vec<u32> = if forced.is_empty() {
                Vec::new()
            } else {
                (0..r.entries.len() as u32).filter(|&i| forced.contains(&r.file_name(&r.entries[i as usize])) && by_letters.binary_search(&i).is_err()).collect()
            };
            for (n, (ei, in_order)) in by_letters.iter().map(|&i| (i as usize, true)).chain(extra.iter().map(|&i| (i as usize, false))).enumerate() {
                if n % 4096 == 0 && cancelled() {
                    return None;
                }
                let e = &r.entries[ei];
                let lower = r.lower(e);
                if !filter.accepts(r.file_name(e), lower, e.kind) {
                    continue;
                }
                let chosen = !forced.is_empty() && forced.contains(&r.file_name(e));
                let base = if q.q.is_empty() { Some(0.0) } else if in_order { base_score(&q, lower, r.name(e)) } else { None };
                if chosen || self.names.contains(r.file_name(e)) {
                    let path = r.path(e);
                    if e.kind == files::Kind::App && self.app_paths.contains(&path) {
                        continue;
                    }
                    let Some(mtime) = filter.modified_ok(&path) else { continue };
                    if let Some((score, reason)) = score(l, &pre, &q, t, &path, base) {
                        let score = if by_date { score + mtime as f64 } else { score };
                        learned.push(Hit { name: r.name(e).to_string(), path, score, reason, kind: e.kind.as_str(), indices: Vec::new() });
                    }
                    continue;
                }
                let Some(mut b) = base else { continue };
                if by_date {
                    let Some(mtime) = filter.modified_ok(&r.path(e)) else { continue };
                    b = mtime as f64;
                }
                let cand = (b, ri, ei);
                if top.len() == limit && b < top[limit - 1].0 {
                    continue;
                }
                let at = top.partition_point(|x| order(x, &cand) == Ordering::Less);
                if at >= limit {
                    continue;
                }
                if e.kind == files::Kind::App && self.app_paths.contains(&r.path(e)) {
                    continue;
                }
                if !by_date && filter.needs_date() && filter.modified_ok(&r.path(e)).is_none() {
                    continue;
                }
                top.insert(at, cand);
                top.truncate(limit);
            }
            if !q.q.is_empty() {
                matched.push((Arc::downgrade(r), by_letters));
            }
        }
        if !matched.is_empty() && matched.iter().map(|m| m.1.len()).sum::<usize>() <= NARROW_CACHE_MAX {
            let mut c = crate::sync::lock(&self.narrow);
            #[cfg(test)]
            let narrowed = prior.as_ref().map_or(0, |p| p.narrowed + 1);
            *c = NarrowCache { letters: q.letters.clone(), roots: matched, #[cfg(test)] narrowed };
        }
        let mut hits = learned;
        hits.extend(top.iter().map(|c| {
            let r = &self.roots[c.1];
            let e = &r.entries[c.2];
            let lower = r.lower(e);
            let name = r.name(e);
            Hit { name: name.to_string(), path: r.path(e), score: c.0, reason: "match", kind: e.kind.as_str(), indices: match_indices(&q, lower, name) }
        }));
        hits.sort_by(hit_order);
        hits.truncate(limit);
        Some(hits)
    }
}

impl Engine {
    /// `store` is the learned.bin path. A sibling learned.json is migrated once; an unreadable
    /// file is set aside and described by `warning()`.
    pub fn new(store: Option<PathBuf>) -> Self {
        let (learned, warning) = match &store {
            Some(p) => store::load(p),
            None => (Learned::default(), None),
        };
        let mut e = Engine { apps: Vec::new(), app_paths: Arc::default(), roots: Vec::new(), learned_names: Arc::default(), learned: Arc::new(learned), narrow: Arc::default(), index_dir: store.as_ref().and_then(|p| p.parent()).map(|d| d.join("index")), writer: store.map(Writer::new), warning, learning: true, home: None, finder_names: HashMap::new() };
        e.rebuild_names();
        e.home = std::env::var_os("HOME").map(PathBuf::from);
        if let Some(h) = &e.home {
            e.finder_names = places::system_finder_names(h).clone();
        }
        e
    }

    pub fn set_home(&mut self, home: Option<PathBuf>) {
        self.home = home;
    }

    pub fn set_finder_names(&mut self, names: HashMap<String, String>) {
        self.finder_names = names;
    }

    pub fn warning(&self) -> Option<&str> {
        self.warning.as_deref()
    }

    pub fn set_apps(&mut self, apps: Vec<AppItem>) {
        self.app_paths = Arc::new(apps.iter().map(|a| a.path.clone()).collect());
        self.apps = apps
            .into_iter()
            .map(|item| Prepared { lower: fold(&item.name), localized: item.localized.iter().map(|n| fold(n)).collect(), item })
            .collect();
    }

    pub fn app_count(&self) -> usize {
        self.apps.len()
    }

    fn rebuild_names(&mut self) {
        let l = &self.learned;
        let paths = l.usage.keys().chain(l.aliases.values()).chain(l.abbrev.values().flat_map(|m| m.keys()));
        self.learned_names = Arc::new(paths.filter_map(|p| Path::new(p).file_name().and_then(|n| n.to_str()).map(String::from)).collect());
    }

    fn save(&mut self) {
        Arc::make_mut(&mut self.learned).evict();
        self.rebuild_names();
        if let Some(w) = &self.writer {
            w.submit(Some(self.learned.encode()));
        }
    }

    /// Replaces the names of one chosen folder (the scan ran outside the lock).
    pub fn set_root(&mut self, r: RootIndex) {
        match self.roots.iter_mut().find(|x| x.root == r.root) {
            Some(x) => *x = Arc::new(r),
            None => self.roots.push(Arc::new(r)),
        }
    }

    /// The names held for one chosen folder.
    pub fn root_index(&self, root: &Path) -> Option<Arc<files::RootIndex>> {
        self.roots.iter().find(|r| r.root == root).cloned()
    }

    /// Names held for every chosen folder except `root`.
    pub fn file_count_except(&self, root: &Path) -> usize {
        self.roots.iter().filter(|r| r.root != root).map(|r| r.entries.len()).sum()
    }

    pub fn file_count(&self) -> usize {
        self.roots.iter().map(|r| r.entries.len()).sum()
    }

    pub fn index_status(&self) -> Vec<FolderStatus> {
        self.roots.iter().map(|r| FolderStatus { path: r.root.to_string_lossy().into_owned(), files: r.entries.len(), access: r.access }).collect()
    }

    /// Matches among apps only; instant. Files come from `files_view().search`.
    pub fn search_apps(&self, query: &str, limit: usize) -> Vec<Hit> {
        let t = now();
        let (text, filter) = operators::parse(query, t as i64);
        let q = Query::new(&text);
        let mut hits: Vec<Hit> = operators::path_hit(query).into_iter().collect();
        let by_date = q.q.is_empty() && filter.needs_date();
        let pre = prefix_boosts(&self.learned, &q);
        for p in &self.apps {
            if !filter.accepts(&format!("{}.app", p.item.name), &p.lower, files::Kind::App) {
                continue;
            }
            let own = base_score(&q, &p.lower, &p.item.name);
            let base = own.into_iter().chain(p.localized.iter().zip(&p.item.localized).filter_map(|(l, raw)| hidden_name_score(&q, l, raw))).fold(None, |a: Option<f64>, b| Some(a.map_or(b, |a| a.max(b))));
            let Some((score, reason)) = score(&self.learned, &pre, &q, t, &p.item.path, base) else { continue };
            let Some(mtime) = filter.modified_ok(&p.item.path) else { continue };
            let score = if by_date { score + mtime as f64 } else { score };
            let indices = if reason == "match" { match_indices(&q, &p.lower, &p.item.name) } else { Vec::new() };
            hits.push(Hit { name: p.item.name.clone(), path: p.item.path.clone(), score, reason, kind: "app", indices });
        }
        // Folders the file index cannot hold: the chosen folders themselves, Home and the standard places.
        let chosen: Vec<PathBuf> = self.roots.iter().map(|r| r.root.clone()).collect();
        for place in places::places(self.home.as_deref(), &chosen, &self.finder_names) {
            if !filter.accepts(&place.name, &fold(&place.name), files::Kind::Folder) {
                continue;
            }
            let path = place.path.to_string_lossy().into_owned();
            let own = base_score(&q, &fold(&place.name), &place.name);
            let base = own.into_iter().chain(place.finder_name.iter().filter_map(|f| hidden_name_score(&q, &fold(f), f))).fold(None, |a: Option<f64>, b| Some(a.map_or(b, |a| a.max(b))));
            let Some((score, reason)) = score(&self.learned, &pre, &q, t, &path, base) else { continue };
            let Some(mtime) = filter.modified_ok(&path) else { continue };
            let score = if by_date { score + mtime as f64 } else { score };
            let indices = if reason == "match" { match_indices(&q, &fold(&place.name), &place.name) } else { Vec::new() };
            hits.push(Hit { name: place.name, path, score, reason, kind: "folder", indices });
        }
        hits.sort_by(hit_order);
        hits.truncate(limit);
        hits
    }

    /// Everything a file search needs, cheap to take; the search itself holds no lock.
    pub fn files_view(&self) -> FilesView {
        FilesView { narrow: self.narrow.clone(), roots: self.roots.clone(), learned: self.learned.clone(), names: self.learned_names.clone(), app_paths: self.app_paths.clone() }
    }

    /// Apps and files together.
    pub fn search(&self, query: &str, limit: usize) -> Vec<Hit> {
        merge(self.search_apps(query, limit), self.files_view().search(query, limit), limit)
    }

    /// How many times `path` was chosen after typing `query`.
    pub fn uses(&self, query: &str, path: &str) -> u32 {
        self.learned.abbrev.get(&fold(query.trim())).and_then(|m| m.get(path)).map_or(0, |p| p.count)
    }

    /// Records that `path` was chosen after typing `query`.
    pub fn learn(&mut self, query: &str, path: &str) {
        if !self.learning {
            return;
        }
        let q = fold(query.trim());
        if !q.is_empty() {
            let m = Arc::make_mut(&mut self.learned).abbrev.entry(q).or_default();
            // A pick of another item ends every other item's streak: promotion needs consecutive picks.
            for (p, other) in m.iter_mut() {
                if p != path {
                    other.streak = 0;
                }
            }
            let pair: &mut Pair = m.entry(path.to_string()).or_default();
            pair.count += 1;
            pair.streak += 1;
            pair.day = store::today();
        }
        let u = Arc::make_mut(&mut self.learned).usage.entry(path.to_string()).or_default();
        u.count += 1;
        u.last = now();
        self.save();
    }

    pub fn set_alias(&mut self, alias: &str, path: &str) {
        let a = fold(alias.trim());
        if !a.is_empty() {
            Arc::make_mut(&mut self.learned).aliases.insert(a, path.to_string());
            self.save();
        }
    }

    pub fn set_learning(&mut self, on: bool) {
        self.learning = on;
    }

    /// Drops abbreviations and counts older than `days` (by their last use); None keeps everything. Aliases stay.
    pub fn prune(&mut self, days: Option<u32>) {
        let Some(days) = days else { return };
        let t = store::today().saturating_sub(days);
        let l = Arc::make_mut(&mut self.learned);
        let before = l.pair_count() + l.usage.len();
        for m in l.abbrev.values_mut() {
            m.retain(|_, p| p.day >= t);
        }
        l.abbrev.retain(|_, m| !m.is_empty());
        l.usage.retain(|_, u| u.last / 86_400 >= t as u64);
        if l.pair_count() + l.usage.len() != before {
            self.save();
        }
    }

    pub fn learning_stats(&self, top: usize) -> LearningStats {
        let l = &self.learned;
        let mut all: Vec<(String, String, u32)> = l.abbrev.iter().flat_map(|(q, m)| m.iter().map(move |(p, v)| (q.clone(), p.clone(), v.count))).collect();
        all.sort_by(|a, b| b.2.cmp(&a.2).then_with(|| a.0.cmp(&b.0)).then_with(|| a.1.cmp(&b.1)));
        all.truncate(top);
        LearningStats { abbreviations: l.pair_count(), launches: l.usage.values().map(|u| u.count as u64).sum(), top: all }
    }

    /// Forgets what one typed abbreviation learned.
    pub fn forget_abbreviation(&mut self, abbrev: &str) {
        if Arc::make_mut(&mut self.learned).abbrev.remove(&fold(abbrev.trim())).is_some() {
            self.save();
        }
    }

    /// Forgets what was learned about one item: the abbreviations that led to it and its use count. Aliases stay.
    pub fn forget_item(&mut self, path: &str) {
        let l = Arc::make_mut(&mut self.learned);
        let before = l.pair_count() + l.usage.len();
        for m in l.abbrev.values_mut() {
            m.remove(path);
        }
        l.abbrev.retain(|_, m| !m.is_empty());
        l.usage.remove(path);
        if l.pair_count() + l.usage.len() != before {
            self.save();
        }
    }

    /// Forgets every abbreviation and use count; aliases stay.
    pub fn forget_learning(&mut self) {
        let l = Arc::make_mut(&mut self.learned);
        l.abbrev.clear();
        l.usage.clear();
        self.save();
    }

    /// Aliases with the item each opens, sorted by alias.
    pub fn aliases(&self) -> Vec<(String, String)> {
        let mut v: Vec<_> = self.learned.aliases.iter().map(|(a, p)| (a.clone(), p.clone())).collect();
        v.sort();
        v
    }

    pub fn remove_alias(&mut self, alias: &str) {
        if Arc::make_mut(&mut self.learned).aliases.remove(&fold(alias.trim())).is_some() {
            self.save();
        }
    }

    /// Stops indexing a folder and drops its names and its saved copy.
    pub fn drop_root(&mut self, root: &Path) {
        self.roots.retain(|r| r.root != root);
        if let Some(d) = &self.index_dir {
            let _ = files::forget_snapshot(d, root);
        }
    }

    pub fn index_dir(&self) -> Option<&Path> {
        self.index_dir.as_deref()
    }

    /// Erases everything learned, aliases included, and deletes the learned-data file.
    pub fn forget(&mut self) {
        self.learned = Arc::default();
        self.learned_names = Arc::default();
        if let Some(w) = &self.writer {
            w.submit(None);
        }
    }
}

#[cfg(test)]
mod narrowing_tests {
    use super::*;

    fn tree(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("launcher-narrow-{}-{}", tag, std::process::id())).join("Documents");
        let _ = fs::remove_dir_all(d.parent().unwrap());
        fs::create_dir_all(&d).unwrap();
        for n in ["Relatório 2026.pdf", "readme.md", "README", "resumo.txt", "report-final.docx", "foto-praia.png", "Activity Monitor notes.txt", "rascunho.txt", "arquivo.zip"] {
            fs::write(d.join(n), b"x").unwrap();
        }
        d
    }

    fn names(hits: &[Hit]) -> Vec<String> {
        hits.iter().map(|h| h.name.clone()).collect()
    }

    // Intent: LAUN-107 RICE #5 - typing "r", "re", "rep", "repo" gives the same results as searching each text from scratch, and the later keys start from the cache.
    #[test]
    fn typing_one_more_letter_gives_the_results_of_a_fresh_search_and_starts_from_the_cache() {
        let d = tree("typing");
        let mut e = Engine::new(None);
        e.set_root(files::scan_root(&d, usize::MAX));
        let typed = e.files_view();
        for (n, q) in ["r", "re", "rep", "repo", "repor"].iter().enumerate() {
            let fresh = Engine { narrow: Arc::default(), ..Engine::new(None) };
            let mut fresh = fresh;
            fresh.set_root(files::scan_root(&d, usize::MAX));
            assert_eq!(names(&typed.search(q, 9)), names(&fresh.files_view().search(q, 9)), "query {q:?}");
            assert_eq!(crate::sync::lock(&typed.narrow).narrowed, n as u32, "key {n}");
        }
        assert_eq!(names(&typed.search("report", 9)), ["report-final.docx"]);
    }

    // Intent: LAUN-107 RICE #5 - backspacing or a different word must not reuse matches that belong to another query.
    #[test]
    fn a_shorter_or_different_query_scans_everything_again() {
        let d = tree("different");
        let mut e = Engine::new(None);
        e.set_root(files::scan_root(&d, usize::MAX));
        let v = e.files_view();
        assert_eq!(names(&v.search("report", 9)), ["report-final.docx"]);
        let rep = names(&v.search("rep", 9));
        assert!(rep.contains(&"report-final.docx".to_string()) && rep.contains(&"Relatório 2026.pdf".to_string()));
        assert_eq!(names(&v.search("foto", 9)), ["foto-praia.png"]);
        assert_eq!(crate::sync::lock(&v.narrow).narrowed, 0);
    }

    // Intent: LAUN-107 RICE #5 - after the names change (a new file in the folder), a longer query must find it rather than read an out-of-date cache.
    #[test]
    fn a_changed_index_drops_the_cache() {
        let d = tree("changed");
        let mut e = Engine::new(None);
        e.set_root(files::scan_root(&d, usize::MAX));
        assert!(!names(&e.files_view().search("re", 9)).is_empty());
        fs::write(d.join("recibo-novo.pdf"), b"x").unwrap();
        e.set_root(files::scan_root(&d, usize::MAX));
        assert!(names(&e.files_view().search("recibo", 9)).contains(&"recibo-novo.pdf".to_string()));
    }

    // Intent: LAUN-107 RICE #5 - a search the person typed past returns nothing and leaves no cache behind for the next one.
    #[test]
    fn a_cancelled_search_returns_none_and_the_next_search_is_unharmed() {
        let d = tree("cancel");
        let mut e = Engine::new(None);
        e.set_root(files::scan_root(&d, usize::MAX));
        let v = e.files_view();
        assert!(v.search_until("re", 9, &|| true).is_none());
        assert_eq!(names(&v.search_until("readme", 9, &|| false).unwrap()), ["README", "readme.md"]);
    }
}
