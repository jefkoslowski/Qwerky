//! Sandboxed Luau plugins: one VM per plugin, no network, files or processes, a time limit per call.
//! A plugin that fails or runs too long is turned off for the session and reported as a warning.

use mlua::{Function, Lua, LuaOptions, StdLib, Table, Value, VmState};
use serde::{Deserialize, Serialize};
use std::cell::Cell;
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

/// CPU time the calling thread has used. The call limit is measured in this, not wall time, so a stalled system
/// (sleep, heavy load, a debugger) cannot turn a plugin off for time it did not spend running.
fn thread_cpu_time() -> Duration {
    #[repr(C)]
    struct Timespec {
        sec: i64,
        nsec: i64,
    }
    extern "C" {
        fn clock_gettime(clock: i32, ts: *mut Timespec) -> i32;
    }
    #[cfg(target_os = "macos")]
    const CLOCK_THREAD_CPUTIME_ID: i32 = 16;
    #[cfg(not(target_os = "macos"))]
    const CLOCK_THREAD_CPUTIME_ID: i32 = 3;
    let mut ts = Timespec { sec: 0, nsec: 0 };
    // SAFETY: `ts` is a valid, writable timespec for the duration of the call.
    if unsafe { clock_gettime(CLOCK_THREAD_CPUTIME_ID, &mut ts) } != 0 {
        return Duration::ZERO;
    }
    Duration::new(ts.sec as u64, ts.nsec as u32)
}

/// The CPU time at which a call must stop.
#[derive(Clone, Copy)]
struct Deadline {
    cpu: Duration,
    /// Reading the CPU clock is a system call, about 120 ns on Apple silicon, and Luau calls the interrupt at every loop
    /// iteration: reading it there costs a simple loop some 30 times the CPU of its own code, all charged to the plugin.
    /// A thread cannot use more CPU time than the wall time that passes, so the CPU clock is read only once the wall
    /// clock, which needs no system call, shows the deadline may have come.
    check_at: Instant,
}

impl Deadline {
    fn after(limit: Duration) -> Self {
        // The wall clock is read first so the CPU time used before `check_at` stays within the limit.
        let now = Instant::now();
        Deadline { cpu: thread_cpu_time() + limit, check_at: now + limit }
    }

    /// Whether the CPU time is used up; if not, the next reading waits for the earliest moment it could be. Once it
    /// is, every later check reads the clock and says so again.
    fn passed(&mut self) -> bool {
        let now = Instant::now();
        if now < self.check_at {
            return false;
        }
        let used = thread_cpu_time();
        if used > self.cpu {
            return true;
        }
        self.check_at = now + (self.cpu - used);
        false
    }
}

/// CPU time a plugin may use to load or answer one query.
pub const CALL_LIMIT: Duration = Duration::from_millis(50);
pub const MEMORY_LIMIT: usize = 16 * 1024 * 1024;
const MAX_HITS: usize = 9;
const MAX_TEXT: usize = 10_000;
const MAX_SCRIPT: u64 = 256 * 1024;

/// Plugins shipped inside the app: (origin, manifest, script).
const BUILTIN: [(&str, &str, &str); 3] = [
    ("built-in Calculator", include_str!("../plugins/calculator/plugin.toml"), include_str!("../plugins/calculator/main.luau")),
    ("built-in Emoji", include_str!("../plugins/emoji/plugin.toml"), include_str!("../plugins/emoji/main.luau")),
    ("built-in Unit converter", include_str!("../plugins/units/plugin.toml"), include_str!("../plugins/units/main.luau")),
];

#[derive(Deserialize)]
struct Manifest {
    name: String,
    version: String,
    #[serde(default)]
    permissions: Vec<String>,
    /// Queries the plugin answers; none declared means every query.
    #[serde(default)]
    triggers: Vec<String>,
}

/// A declared condition on the query text. Matching is case-insensitive; the text after the colon is used as written.
#[derive(Clone, Debug, PartialEq)]
enum Trigger {
    /// The query starts with the text.
    Prefix(String),
    /// The query contains the text.
    Contains(String),
    /// The query is not empty and every character of it is in the set.
    Chars(String),
}

impl Trigger {
    fn parse(spec: &str) -> Result<Trigger, String> {
        let (kind, text) = spec.split_once(':').unwrap_or((spec, ""));
        if text.is_empty() {
            return Err(format!("invalid trigger \"{spec}\" (use prefix:, contains: or chars: followed by text)"));
        }
        let text = text.to_lowercase();
        match kind {
            "prefix" => Ok(Trigger::Prefix(text)),
            "contains" => Ok(Trigger::Contains(text)),
            "chars" => Ok(Trigger::Chars(text)),
            _ => Err(format!("unknown trigger kind \"{kind}\" (use prefix, contains or chars)")),
        }
    }

    fn matches(&self, lowered_query: &str) -> bool {
        match self {
            Trigger::Prefix(t) => lowered_query.starts_with(t.as_str()),
            Trigger::Contains(t) => lowered_query.contains(t.as_str()),
            Trigger::Chars(set) => !lowered_query.is_empty() && lowered_query.chars().all(|c| set.contains(c)),
        }
    }
}

//@wire
#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct PluginHit {
    pub plugin: String,
    pub title: String,
    pub subtitle: String,
    /// Text to put on the clipboard when the result is chosen; only set when the plugin holds the "clipboard" permission.
    pub copy: Option<String>,
}

//@wire
#[derive(Default, Debug, Serialize)]
pub struct PluginResults {
    pub hits: Vec<PluginHit>,
    /// Warnings raised by this search only.
    pub warnings: Vec<String>,
}

struct Plugin {
    name: String,
    version: String,
    permissions: Vec<String>,
    triggers: Vec<String>,
    parsed_triggers: Vec<Trigger>,
    /// "built-in" or the folder name under the user's plugins folder.
    origin: String,
    clipboard: bool,
    /// Set once the plugin has been warned about an action it holds no permission for.
    warned_permission: bool,
    /// Owns the VM; `query` and the interrupt closure are only valid while it lives.
    _lua: Lua,
    query: Function,
    deadline: Rc<Cell<Option<Deadline>>>,
    off: bool,
}

pub struct PluginHost {
    plugins: Vec<Plugin>,
    limit: Duration,
    warnings: Vec<String>,
    user_dir: Option<PathBuf>,
    disabled: HashSet<String>,
}

//@wire
#[derive(Serialize)]
pub struct PluginInfo {
    pub name: String,
    pub version: String,
    pub permissions: Vec<String>,
    pub triggers: Vec<String>,
    /// "built-in" or the plugin's folder name.
    pub origin: String,
    /// Turned off for this session after an error or a slow answer.
    pub off: bool,
}

//@wire
#[derive(Serialize)]
pub struct PluginList {
    pub call_ms: u64,
    pub memory_mb: usize,
    pub plugins: Vec<PluginInfo>,
}

/// Reads a plugin folder the way loading would, without keeping it: its manifest, or why it cannot be used.
pub fn inspect(dir: &Path) -> serde_json::Value {
    let (Ok(manifest), Ok(script)) = (fs::read_to_string(dir.join("plugin.toml")), fs::read_to_string(dir.join("main.luau"))) else {
        return serde_json::json!({ "error": "The folder needs a plugin.toml and a main.luau." });
    };
    if fs::metadata(dir.join("main.luau")).map(|m| m.len() > MAX_SCRIPT).unwrap_or(true) {
        return serde_json::json!({ "error": "main.luau must be under 256 KB." });
    }
    match PluginHost::with_limit(None, CALL_LIMIT).load("", &manifest, &script) {
        Ok(p) => serde_json::json!({ "name": p.name, "version": p.version, "permissions": p.permissions, "triggers": p.triggers }),
        Err(e) => serde_json::json!({ "error": e }),
    }
}

impl PluginHost {
    /// Built-in plugins plus every `<user_dir>/<plugin>/{plugin.toml,main.luau}`.
    pub fn new(user_dir: Option<&Path>) -> Self {
        Self::with_limit(user_dir, CALL_LIMIT)
    }

    pub fn with_limit(user_dir: Option<&Path>, limit: Duration) -> Self {
        let mut host = PluginHost { plugins: Vec::new(), limit, warnings: Vec::new(), user_dir: user_dir.map(Path::to_path_buf), disabled: HashSet::new() };
        for (origin, manifest, script) in BUILTIN {
            host.add(origin, manifest, script);
        }
        if let Some(dir) = user_dir {
            let mut dirs: Vec<_> = fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_dir()).collect();
            dirs.sort();
            for d in dirs {
                let origin = d.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                let script_path = d.join("main.luau");
                let too_big = fs::metadata(&script_path).map(|m| m.len() > MAX_SCRIPT).unwrap_or(false);
                match (fs::read_to_string(d.join("plugin.toml")), fs::read_to_string(&script_path)) {
                    (Ok(m), Ok(s)) if !too_big => host.add(&origin, &m, &s),
                    _ => host.warnings.push(format!("Plugin folder {origin} skipped: needs plugin.toml and a main.luau under 256 KB")),
                }
            }
        }
        host
    }

    pub fn warnings(&self) -> &[String] {
        &self.warnings
    }

    pub fn list(&self) -> PluginList {
        PluginList {
            call_ms: self.limit.as_millis() as u64,
            memory_mb: MEMORY_LIMIT / (1024 * 1024),
            plugins: self.plugins.iter().map(|p| PluginInfo { name: p.name.clone(), version: p.version.clone(), permissions: p.permissions.clone(), triggers: p.triggers.clone(), origin: p.origin.clone(), off: p.off }).collect(),
        }
    }

    /// Loads every plugin again from the same folder; plugins that were turned off start fresh, while user-disabled switches stay.
    pub fn reload(&mut self) {
        let disabled = std::mem::take(&mut self.disabled);
        *self = PluginHost::with_limit(self.user_dir.clone().as_deref(), self.limit);
        self.disabled = disabled;
    }

    /// Sets the plugin names switched off by the user in Settings.
    pub fn set_disabled(&mut self, names: HashSet<String>) {
        self.disabled = names;
    }

    pub fn plugin_names(&self) -> Vec<&str> {
        self.plugins.iter().filter(|p| !p.off && !self.disabled.contains(&p.name)).map(|p| p.name.as_str()).collect()
    }

    fn add(&mut self, origin: &str, manifest: &str, script: &str) {
        match self.load(origin, manifest, script) {
            Ok(p) => self.plugins.push(p),
            Err(e) => self.warnings.push(format!("Plugin {origin} skipped: {e}")),
        }
    }

    fn load(&self, origin: &str, manifest: &str, script: &str) -> Result<Plugin, String> {
        let m: Manifest = toml::from_str(manifest).map_err(|e| format!("invalid manifest ({})", e.message()))?;
        if m.name.trim().is_empty() || m.version.trim().is_empty() {
            return Err("manifest needs a name and a version".into());
        }
        if let Some(p) = m.permissions.iter().find(|p| p.as_str() != "clipboard") {
            return Err(format!("unknown permission \"{p}\""));
        }
        let parsed_triggers = m.triggers.iter().map(|t| Trigger::parse(t)).collect::<Result<Vec<_>, _>>()?;
        if self.plugins.iter().any(|p| p.name == m.name) {
            return Err(format!("another plugin is already named {}", m.name));
        }
        // Only the pure-computation libraries; Luau has no io or network library to begin with.
        let lua = Lua::new_with(StdLib::MATH | StdLib::STRING | StdLib::TABLE | StdLib::UTF8 | StdLib::BIT, LuaOptions::default()).map_err(|e| e.to_string())?;
        lua.set_memory_limit(MEMORY_LIMIT).map_err(|e| e.to_string())?;
        let deadline: Rc<Cell<Option<Deadline>>> = Rc::new(Cell::new(None));
        let d = deadline.clone();
        // Errors on every check once the CPU-time deadline has passed, so a pcall inside the plugin cannot swallow the stop.
        lua.set_interrupt(move |_| {
            let Some(mut t) = d.get() else { return Ok(VmState::Continue) };
            if t.passed() {
                return Err(mlua::Error::runtime("time limit exceeded"));
            }
            d.set(Some(t));
            Ok(VmState::Continue)
        });
        let g = lua.globals();
        // table.move loops over its whole range in C without checking the time limit, so a huge range would outrun it.
        let table_lib: Table = g.get("table").map_err(|e| e.to_string())?;
        table_lib.set("move", Value::Nil).map_err(|e| e.to_string())?;
        for k in ["require", "loadstring", "load", "dofile", "loadfile", "getfenv", "setfenv", "collectgarbage", "newproxy"] {
            g.set(k, Value::Nil).map_err(|e| e.to_string())?;
        }
        lua.sandbox(true).map_err(|e| e.to_string())?;

        deadline.set(Some(Deadline::after(self.limit)));
        let loaded = lua.load(script).set_name(&m.name).eval::<Table>();
        deadline.set(None);
        let table = loaded.map_err(|e| format!("could not load ({})", first_line(&e)))?;
        let query: Function = table.get("query").map_err(|_| "main.luau must return a table with a query function".to_string())?;
        let origin = origin.strip_prefix("built-in ").map_or(origin, |_| "built-in").to_string();
        Ok(Plugin { name: m.name, version: m.version, clipboard: m.permissions.iter().any(|p| p == "clipboard"), permissions: m.permissions, triggers: m.triggers, parsed_triggers, warned_permission: false, origin, _lua: lua, query, deadline, off: false })
    }

    /// Asks every active plugin; a plugin that errors or exceeds the time limit is turned off.
    pub fn search(&mut self, query: &str) -> PluginResults {
        let mut out = PluginResults::default();
        let limit = self.limit;
        let lowered = query.to_lowercase();
        for p in self.plugins.iter_mut().filter(|p| !p.off && !self.disabled.contains(&p.name)) {
            // A plugin is not called at all for a query outside its triggers, so it costs nothing and sees nothing.
            if !p.parsed_triggers.is_empty() && !p.parsed_triggers.iter().any(|t| t.matches(&lowered)) {
                continue;
            }
            p.deadline.set(Some(Deadline::after(limit)));
            let answer = p.query.call::<Value>(query);
            let parsed = answer.and_then(|v| collect(&p.name, p.clipboard, v));
            p.deadline.set(None);
            match parsed {
                Ok((mut hits, denied)) => {
                    out.hits.append(&mut hits);
                    if denied && !p.warned_permission {
                        p.warned_permission = true;
                        out.warnings.push(format!("Plugin {} asked to copy to the clipboard without declaring the \"clipboard\" permission; the action was ignored", p.name));
                    }
                }
                Err(e) => {
                    p.off = true;
                    out.warnings.push(format!("Plugin {} turned off: {}", p.name, first_line(&e)));
                }
            }
        }
        self.warnings.extend(out.warnings.iter().cloned());
        out
    }
}

fn first_line(e: &mlua::Error) -> String {
    e.to_string().lines().next().unwrap_or("").to_string()
}

fn clip(s: String) -> String {
    s.chars().take(MAX_TEXT).collect()
}

/// The hits, and whether any result asked for an action the plugin holds no permission for.
fn collect(plugin: &str, clipboard: bool, v: Value) -> mlua::Result<(Vec<PluginHit>, bool)> {
    let Value::Table(list) = v else {
        return Err(mlua::Error::runtime("query must return a list of results"));
    };
    let mut hits = Vec::new();
    let mut denied = false;
    for item in list.sequence_values::<Table>().take(MAX_HITS) {
        let item = item?;
        let title: String = item.get("title")?;
        let subtitle: Option<String> = item.get("subtitle")?;
        let mut copy = None;
        if let Some(action) = item.get::<Option<Table>>("action")? {
            let kind: String = action.get("kind")?;
            if kind == "copy" {
                if clipboard {
                    copy = Some(clip(action.get::<String>("text")?));
                } else {
                    denied = true;
                }
            }
        }
        hits.push(PluginHit { plugin: plugin.to_string(), title: clip(title), subtitle: clip(subtitle.unwrap_or_default()), copy });
    }
    Ok((hits, denied))
}
