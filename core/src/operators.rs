//! Scoped query operators for file search (`ext:pdf kind:folder modified:week !draft report`) and pasted file paths.
//!
//! Operators are whole words; anything else, including an operator with nothing after its colon, stays part of the name text.

use crate::files::Kind;
use crate::Hit;
use std::path::Path;

const DAY: i64 = 86_400;

/// Extensions of each `kind:` group that is not a plain file kind. Lowercase, no dot.
const GROUPS: &[(&str, &[&str])] = &[
    ("image", &["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg", "raw", "dng"]),
    ("video", &["mov", "mp4", "m4v", "avi", "mkv", "webm"]),
    ("audio", &["mp3", "m4a", "wav", "aac", "flac", "aiff", "ogg"]),
    ("document", &["pdf", "doc", "docx", "txt", "rtf", "md", "pages", "odt", "epub"]),
    ("spreadsheet", &["xls", "xlsx", "csv", "numbers", "ods"]),
    ("presentation", &["ppt", "pptx", "key", "odp"]),
    ("archive", &["zip", "tar", "gz", "tgz", "rar", "7z", "dmg", "xz", "bz2"]),
];

#[derive(Clone, Debug, PartialEq, Eq)]
enum KindTest {
    Kind(Kind),
    Group(&'static [&'static str]),
}

/// A modification-time window in seconds since the epoch; `until` is exclusive.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Window {
    pub since: i64,
    pub until: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Filter {
    /// Any of these extensions (lowercase, no dot).
    ext: Vec<String>,
    kinds: Vec<KindTest>,
    modified: Option<Window>,
    not_ext: Vec<String>,
    not_kinds: Vec<KindTest>,
    /// Lowercase words that must not occur in the name.
    not_words: Vec<String>,
}

impl Filter {
    /// Whether the query names something to list on its own (`ext:pdf` alone), as opposed to only taking things away.
    pub fn selects(&self) -> bool {
        !self.ext.is_empty() || !self.kinds.is_empty() || self.modified.is_some()
    }

    pub fn is_empty(&self) -> bool {
        !self.selects() && self.not_ext.is_empty() && self.not_kinds.is_empty() && self.not_words.is_empty()
    }

    pub fn needs_date(&self) -> bool {
        self.modified.is_some()
    }

    /// Everything but the date: `raw` is the name as the file system has it (an app keeps `.app`), `lower` the lowercase shown name.
    pub fn accepts(&self, raw: &str, lower: &str, kind: Kind) -> bool {
        let ext = match raw.rsplit_once('.') {
            Some((stem, e)) if !stem.is_empty() => e.to_lowercase(),
            _ => String::new(),
        };
        let kind_is = |t: &KindTest| match t {
            KindTest::Kind(k) => *k == kind,
            KindTest::Group(exts) => kind == Kind::File && exts.contains(&ext.as_str()),
        };
        (self.ext.is_empty() || self.ext.contains(&ext))
            && (self.kinds.is_empty() || self.kinds.iter().any(kind_is))
            && !self.not_ext.contains(&ext)
            && !self.not_kinds.iter().any(kind_is)
            && !self.not_words.iter().any(|w| lower.contains(w.as_str()))
    }

    /// The modification time of `path` in seconds when it is inside the window, or when no window is set (0).
    pub fn modified_ok(&self, path: &str) -> Option<i64> {
        let Some(w) = self.modified else { return Some(0) };
        let m = std::fs::symlink_metadata(path).ok()?.modified().ok()?;
        let t = m.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
        (t >= w.since && t < w.until).then_some(t)
    }
}

/// `query` split into the filter its operators make and the name text left over. `now` is seconds since the epoch.
pub fn parse(query: &str, now: i64) -> (String, Filter) {
    let mut f = Filter::default();
    let mut text: Vec<&str> = Vec::new();
    for word in query.split_whitespace() {
        if !apply(&mut f, word, now) {
            text.push(word);
        }
    }
    (text.join(" "), f)
}

fn apply(f: &mut Filter, word: &str, now: i64) -> bool {
    let (negated, body) = match word.strip_prefix('!') {
        Some(rest) => (true, rest),
        None => (false, word),
    };
    if body.is_empty() {
        return false;
    }
    let Some((key, value)) = body.split_once(':') else {
        if negated {
            f.not_words.push(crate::fold(body));
            return true;
        }
        return false;
    };
    let key = key.to_lowercase();
    let value = value.to_lowercase();
    if value.is_empty() {
        return false;
    }
    match key.as_str() {
        "ext" => {
            let list: Vec<String> = value.split(',').map(|e| e.trim_start_matches('.').to_string()).filter(|e| !e.is_empty()).collect();
            if list.is_empty() {
                return false;
            }
            if negated { f.not_ext.extend(list) } else { f.ext.extend(list) }
            true
        }
        "kind" => {
            let list: Option<Vec<KindTest>> = value.split(',').map(kind_test).collect();
            let Some(list) = list else { return false };
            if negated { f.not_kinds.extend(list) } else { f.kinds.extend(list) }
            true
        }
        "modified" | "date" if !negated => match window(&value, now) {
            Some(w) => {
                f.modified = Some(f.modified.map_or(w, |o| Window { since: o.since.max(w.since), until: o.until.min(w.until) }));
                true
            }
            None => false,
        },
        _ => false,
    }
}

fn kind_test(v: &str) -> Option<KindTest> {
    match v {
        "app" | "application" => Some(KindTest::Kind(Kind::App)),
        "folder" | "dir" | "directory" => Some(KindTest::Kind(Kind::Folder)),
        "file" => Some(KindTest::Kind(Kind::File)),
        _ => GROUPS.iter().find(|(g, _)| *g == v || format!("{g}s") == v).map(|(_, e)| KindTest::Group(e)),
    }
}

/// `today`, `yesterday`, `week`, `month`, `year`, `7d`, `2026-03-14`, `>2026-03-14` (after that day) or `<2026-03-14` (before it).
fn window(v: &str, now: i64) -> Option<Window> {
    let offset = local_offset(now);
    let midnight = (now + offset).div_euclid(DAY) * DAY - offset;
    let tomorrow = midnight + DAY;
    let last = |days: i64| Some(Window { since: midnight - (days - 1) * DAY, until: tomorrow });
    match v {
        "today" => return last(1),
        "yesterday" => return Some(Window { since: midnight - DAY, until: midnight }),
        "week" => return last(7),
        "month" => return last(30),
        "year" => return last(365),
        _ => {}
    }
    if let Some(n) = v.strip_suffix('d').and_then(|n| n.parse::<i64>().ok()).filter(|n| *n > 0) {
        return last(n);
    }
    let (op, date) = match v.as_bytes().first() {
        Some(b'>') => ('>', &v[1..]),
        Some(b'<') => ('<', &v[1..]),
        _ => ('=', v),
    };
    let start = day_start(date, offset)?;
    Some(match op {
        '>' => Window { since: start + DAY, until: i64::MAX },
        '<' => Window { since: i64::MIN, until: start },
        _ => Window { since: start, until: start + DAY },
    })
}

/// Local midnight of `YYYY-MM-DD` as seconds since the epoch.
fn day_start(date: &str, offset: i64) -> Option<i64> {
    let mut p = date.split('-');
    let (y, m, d): (i64, i64, i64) = (p.next()?.parse().ok()?, p.next()?.parse().ok()?, p.next()?.parse().ok()?);
    if p.next().is_some() || !(1..=12).contains(&m) || !(1..=31).contains(&d) || !(1970..=9999).contains(&y) {
        return None;
    }
    // Days since 1970-01-01 from the civil date (Howard Hinnant's algorithm).
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some((era * 146_097 + doe - 719_468) * DAY - offset)
}

#[repr(C)]
struct Tm {
    sec: i32,
    min: i32,
    hour: i32,
    mday: i32,
    mon: i32,
    year: i32,
    wday: i32,
    yday: i32,
    isdst: i32,
    gmtoff: i64,
    zone: *const std::os::raw::c_char,
}

extern "C" {
    fn localtime_r(t: *const i64, out: *mut Tm) -> *mut Tm;
}

/// The local time zone's offset from UTC in seconds at `t`.
fn local_offset(t: i64) -> i64 {
    let mut tm = Tm { sec: 0, min: 0, hour: 0, mday: 0, mon: 0, year: 0, wday: 0, yday: 0, isdst: 0, gmtoff: 0, zone: std::ptr::null() };
    // SAFETY: `tm` matches macOS's `struct tm` and outlives the call.
    unsafe { if localtime_r(&t, &mut tm).is_null() { 0 } else { tm.gmtoff } }
}

/// The path a pasted or typed query names: a leading `~` is the home folder, matching quotes are removed, a backslash before a character (as Terminal
/// pastes a space) is dropped, and a `file://` address is decoded. None unless the result is an absolute path.
pub fn normalize_path(query: &str) -> Option<String> {
    let mut s = query.trim();
    for (open, close) in [('"', '"'), ('\'', '\''), ('“', '”'), ('‘', '’')] {
        if let Some(inner) = s.strip_prefix(open).and_then(|r| r.strip_suffix(close)) {
            s = inner.trim();
            break;
        }
    }
    let decoded;
    if let Some(rest) = s.strip_prefix("file://") {
        decoded = percent_decode(rest.strip_prefix("localhost").unwrap_or(rest))?;
        s = &decoded;
    }
    let unescaped: String = {
        let mut out = String::with_capacity(s.len());
        let mut it = s.chars();
        while let Some(c) = it.next() {
            if c == '\\' {
                match it.next() {
                    Some(n) => out.push(n),
                    None => out.push(c),
                }
            } else {
                out.push(c);
            }
        }
        out
    };
    let mut p = if unescaped == "~" || unescaped.starts_with("~/") {
        let home = std::env::var("HOME").ok().filter(|h| h.starts_with('/'))?;
        format!("{}{}", home.trim_end_matches('/'), &unescaped[1..])
    } else {
        unescaped
    };
    if !p.starts_with('/') {
        return None;
    }
    while p.len() > 1 && p.ends_with('/') {
        p.pop();
    }
    Some(p)
}

fn percent_decode(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let hex = std::str::from_utf8(b.get(i + 1..i + 3)?).ok()?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// A hit for an existing file, folder or app that `query` names as a path, ranked above everything else.
pub fn path_hit(query: &str) -> Option<Hit> {
    let p = normalize_path(query)?;
    let meta = std::fs::metadata(&p).ok()?;
    let path = Path::new(&p);
    let file_name = path.file_name()?.to_str()?;
    let kind = crate::files::kind_of(file_name, meta.is_dir());
    let name = if kind == Kind::App { &file_name[..file_name.len() - 4] } else { file_name };
    Some(Hit { name: name.to_string(), path: p.clone(), score: 1_000_000.0, reason: "path", kind: kind.as_str(), indices: Vec::new() })
}
