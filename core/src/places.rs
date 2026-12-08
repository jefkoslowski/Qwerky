//! The standard places a person types by name (Home, Desktop, Downloads, ...) and the chosen folders themselves.
//!
//! The file index holds the names *inside* each chosen folder, so none of these could ever be a result. They are
//! few, so they are checked on every search instead of being indexed, which also covers Music, Movies, Home and
//! iCloud Drive that are not chosen folders.

use crate::localized::{self, Value};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

const SYSTEM_LOCALIZATIONS: &str = "/System/Library/CoreServices/SystemFolderLocalizations";
const MAX_BYTES: u64 = 1024 * 1024;

#[derive(Clone, Debug, PartialEq)]
pub struct Place {
    pub name: String,
    pub path: PathBuf,
    /// The name Finder shows when it differs from the file-system name; matched, never shown.
    pub finder_name: Option<String>,
}

/// File-system folder names that Finder shows translated, as macOS keys them.
const STANDARD: [&str; 7] = ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies", "Applications"];

fn read_plist(path: &Path) -> Option<Value> {
    let meta = fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() > MAX_BYTES {
        return None;
    }
    localized::root_of(&fs::read(path).ok()?)
}

/// The person's language list, most preferred first, from the global preferences.
fn preferred_languages(home: &Path) -> Vec<String> {
    let Some(Value::Dict(d)) = read_plist(&home.join("Library/Preferences/.GlobalPreferences.plist")) else { return Vec::new() };
    match d.into_iter().find(|(k, _)| k == "AppleLanguages") {
        Some((_, Value::List(l))) => l.into_iter().filter_map(|v| if let Value::Str(s) = v { Some(s) } else { None }).collect(),
        _ => Vec::new(),
    }
}

/// Finder's names for the standard folders in the first of `languages` that macOS ships a translation for
/// (`pt-BR` falls back to `pt`). Empty when none is found, which leaves only the file-system names.
pub fn finder_names(localizations: &Path, languages: &[String]) -> HashMap<String, String> {
    for lang in languages {
        let mut tags = vec![lang.replace('-', "_")];
        if let Some((base, _)) = lang.split_once('-') {
            tags.push(base.to_string());
        }
        for tag in tags {
            let Some(Value::Dict(d)) = read_plist(&localizations.join(format!("{tag}.lproj/SystemFolderLocalizations.strings"))) else { continue };
            return d.into_iter().filter_map(|(k, v)| if let Value::Str(s) = v { Some((k, s)) } else { None }).collect();
        }
    }
    HashMap::new()
}

/// Finder's names in the person's language, read once: the language does not change while the app runs.
pub fn system_finder_names(home: &Path) -> &'static HashMap<String, String> {
    static NAMES: OnceLock<HashMap<String, String>> = OnceLock::new();
    NAMES.get_or_init(|| finder_names(Path::new(SYSTEM_LOCALIZATIONS), &preferred_languages(home)))
}

/// Home, the standard folders under it, Applications, iCloud Drive and every chosen folder, each only when it exists.
pub fn places(home: Option<&Path>, chosen: &[PathBuf], finder: &HashMap<String, String>) -> Vec<Place> {
    let mut out: Vec<Place> = Vec::new();
    let mut add = |name: String, path: PathBuf, key: Option<&str>| {
        if out.iter().any(|p| p.path == path) || !path.is_dir() {
            return;
        }
        let finder_name = key.and_then(|k| finder.get(k)).filter(|f| **f != name).cloned();
        out.push(Place { name, path, finder_name });
    };
    if let Some(h) = home {
        if let Some(n) = h.file_name().and_then(|n| n.to_str()) {
            add(n.to_string(), h.to_path_buf(), None);
        }
        for d in STANDARD.iter().filter(|d| **d != "Applications") {
            add(d.to_string(), h.join(d), Some(d));
        }
        add("iCloud Drive".into(), h.join("Library/Mobile Documents/com~apple~CloudDocs"), None);
    }
    add("Applications".into(), PathBuf::from("/Applications"), Some("Applications"));
    for c in chosen {
        if let Some(n) = c.file_name().and_then(|n| n.to_str()) {
            let key = STANDARD.iter().find(|d| **d == n).copied();
            add(n.to_string(), c.clone(), key);
        }
    }
    out
}
