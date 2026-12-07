//! Themes: TOML data files (colours, font, size, corners, transparency). No code runs from a theme.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;

pub const DEFAULT_ID: &str = "liquid";

const BUILTIN: [(&str, &str); 5] = [
    ("liquid", include_str!("../themes/liquid-dark.toml")),
    ("daylight", include_str!("../themes/daylight.toml")),
    ("quicksilver-classic", include_str!("../themes/quicksilver-classic.toml")),
    ("retro-phosphor", include_str!("../themes/retro-phosphor.toml")),
    ("qwerky", include_str!("../themes/qwerky.toml")),
];

/// Ids saved before the prototype themes and Liquid rename replaced earlier names.
const LEGACY: [(&str, &str); 4] = [("dark", "liquid"), ("liquid-dark", "liquid"), ("light", "daylight"), ("retro", "retro-phosphor")];

/// Colours are "#RRGGBB" or "#RRGGBBAA".
//@wire
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Colors {
    pub background: String,
    pub pane: String,
    pub text: String,
    pub secondary: String,
    pub accent: String,
    pub border: String,
}

//@wire
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Theme {
    pub name: String,
    /// "glass" (Liquid Glass) or "solid" (the colour with `opacity`). Files written before this key existed stay solid.
    #[serde(default = "default_material")]
    pub material: String,
    /// "system" or an installed font family.
    pub font_family: String,
    pub font_size: f64,
    pub corner_radius: f64,
    /// Solid themes only: how see-through the background colour is, 0.3 to 1.0. Glass themes ignore it and use a fixed tint.
    pub opacity: f64,
    pub colors: Colors,
}

//@wire
#[derive(Serialize)]
pub struct Resolved {
    pub id: String,
    pub theme: Theme,
    /// Set when the requested theme could not be used and the default was returned.
    pub warning: Option<String>,
}

//@wire
#[derive(Serialize)]
pub struct ThemeInfo {
    pub id: String,
    pub name: String,
}

fn default_material() -> String {
    "solid".into()
}

fn valid_color(c: &str) -> bool {
    let Some(h) = c.strip_prefix('#') else { return false };
    (h.len() == 6 || h.len() == 8) && h.chars().all(|c| c.is_ascii_hexdigit())
}

pub fn parse(src: &str) -> Result<Theme, String> {
    let t: Theme = toml::from_str(src).map_err(|e| e.message().to_string())?;
    let c = &t.colors;
    for (k, v) in [("background", &c.background), ("pane", &c.pane), ("text", &c.text), ("secondary", &c.secondary), ("accent", &c.accent), ("border", &c.border)] {
        if !valid_color(v) {
            return Err(format!("colors.{k}: \"{v}\" is not #RRGGBB or #RRGGBBAA"));
        }
    }
    if !(8.0..=32.0).contains(&t.font_size) {
        return Err(format!("font_size {} is outside 8 to 32", t.font_size));
    }
    if !(0.0..=40.0).contains(&t.corner_radius) {
        return Err(format!("corner_radius {} is outside 0 to 40", t.corner_radius));
    }
    if !(0.3..=1.0).contains(&t.opacity) {
        return Err(format!("opacity {} is outside 0.3 to 1.0", t.opacity));
    }
    if t.material != "glass" && t.material != "solid" {
        return Err(format!("material \"{}\" is not glass or solid", t.material));
    }
    if t.font_family.trim().is_empty() || t.name.trim().is_empty() {
        return Err("name and font_family must not be empty".into());
    }
    Ok(t)
}

fn builtin(id: &str) -> Option<Theme> {
    BUILTIN.iter().find(|(i, _)| *i == id).map(|(_, s)| parse(s).expect("built-in theme is valid"))
}

/// Theme ids are file names without `.toml`; anything else is rejected so an id cannot escape `user_dir`.
fn safe_id(id: &str) -> bool {
    !id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// A file in `user_dir` wins over a built-in of the same id. Any failure returns the default theme plus a warning.
pub fn resolve(id: &str, user_dir: Option<&Path>) -> Resolved {
    let fallback = |why: String| Resolved { id: DEFAULT_ID.into(), theme: builtin(DEFAULT_ID).unwrap(), warning: Some(format!("Theme \"{id}\": {why}. Using the default.")) };
    if !safe_id(id) {
        return fallback("invalid name".into());
    }
    if let Some(dir) = user_dir {
        let p = dir.join(format!("{id}.toml"));
        if p.exists() {
            return match fs::read_to_string(&p).map_err(|e| e.to_string()).and_then(|s| parse(&s)) {
                Ok(theme) => Resolved { id: id.into(), theme, warning: None },
                Err(e) => fallback(e),
            };
        }
    }
    let id = LEGACY.iter().find(|(old, _)| *old == id).map_or(id, |(_, new)| new);
    match builtin(id) {
        Some(theme) => Resolved { id: id.into(), theme, warning: None },
        None => fallback("not found".into()),
    }
}

/// Built-ins first, then user files that parse; a broken file still appears so it can be picked and warned about.
pub fn list(user_dir: Option<&Path>) -> Vec<ThemeInfo> {
    let mut out: Vec<ThemeInfo> = BUILTIN.iter().map(|(i, _)| ThemeInfo { id: (*i).into(), name: builtin(i).unwrap().name }).collect();
    let Some(dir) = user_dir else { return out };
    let Ok(rd) = fs::read_dir(dir) else { return out };
    let mut files: Vec<String> = rd.flatten().filter_map(|e| e.file_name().to_string_lossy().strip_suffix(".toml").map(String::from)).filter(|i| safe_id(i)).collect();
    files.sort();
    for id in files {
        let name = fs::read_to_string(dir.join(format!("{id}.toml"))).ok().and_then(|s| parse(&s).ok()).map(|t| t.name).unwrap_or_else(|| format!("{id} (invalid)"));
        match out.iter_mut().find(|t| t.id == id) {
            Some(t) => t.name = name,
            None => out.push(ThemeInfo { id, name }),
        }
    }
    out
}
