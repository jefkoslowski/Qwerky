//! Generates app/Resources/ThirdPartyNotices.txt: the copyright notice and license text of every library built into
//! Qwerky, which their licenses ask to travel with each copy of the app. scripts/build.sh puts it in Qwerky.app, and
//! Settings > About > Licenses shows it.
//!   gen_notices                    writes it
//!   gen_notices --check            fails when it differs from what Cargo.lock and core/notices/rust-std.toml say
//!   gen_notices --covers <binary>  fails when the binary holds code from a crate the notices leave out
//! The libraries come from three places:
//!   - the crates cargo links into the core for macOS, each with the license text in its own package;
//!   - Luau, whose C++ source the luau0-src build dependency compiles into the core, with that package's LICENSE;
//!   - the Rust standard library and the crates it is built from, which no Cargo.lock names, from core/notices/rust-std.toml.
//! Every linked crate is offered under MIT, alone or as one of its choices, and is used under MIT. A crate offered
//! without MIT is refused instead of guessed at, so its license, and what that license asks of a copy, is read before it ships.

use serde::Deserialize;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

/// The targets scripts/build.sh builds the core for; a dependency limited to another platform is not in the app.
const MACOS: [&str; 2] = ["aarch64-apple-darwin", "x86_64-apple-darwin"];
const MIT_GRANT: &str = "Permission is hereby granted, free of charge";
const UNICODE_GRANT: &str = "UNICODE LICENSE V3";

/// Crates whose package leaves out the license file that covers them: (crate, package that carries it, file).
const BORROWED_LICENSE: &[(&str, &str, &str)] = &[
    // mlua-sys is published from the mlua repository, whose LICENSE covers it.
    ("mlua-sys", "mlua", "LICENSE"),
];

/// Build dependencies that compile source of their own into the core: (package, the library that source is).
/// cargo tree cannot see them, because no Rust code links them.
const COMPILED_IN: &[(&str, &str)] = &[("luau0-src", "Luau")];

#[derive(Debug, Clone, PartialEq)]
struct Library {
    /// What a reader looks for, with the version when there is one: "serde 1.0.229".
    title: String,
    /// The license the library's authors offer it under, as they wrote it.
    offered: String,
    /// The license Qwerky uses it under.
    used: String,
    source: String,
    note: Option<String>,
    text: String,
    /// The folder name its source paths carry inside a compiled binary (`luau0-src` for Luau).
    crate_name: Option<String>,
}

#[derive(Deserialize)]
struct Metadata {
    packages: Vec<Package>,
}

#[derive(Deserialize)]
struct Package {
    name: String,
    version: String,
    license: Option<String>,
    license_file: Option<String>,
    manifest_path: PathBuf,
    repository: Option<String>,
}

impl Package {
    fn dir(&self) -> &Path {
        self.manifest_path.parent().unwrap_or(Path::new("."))
    }
}

#[derive(Deserialize)]
struct StdNotices {
    library: Vec<StdLibrary>,
}

#[derive(Deserialize)]
struct StdLibrary {
    name: String,
    #[serde(rename = "crate")]
    crate_name: Option<String>,
    offered: String,
    used: String,
    source: String,
    note: Option<String>,
    text: String,
}

/// Line endings and trailing spaces differ between packages and say nothing; the words and line breaks stay as written.
fn tidy(text: &str) -> String {
    let lines: Vec<&str> = text.lines().map(str::trim_end).collect();
    let start = lines.iter().position(|l| !l.is_empty()).unwrap_or(lines.len());
    let end = lines.iter().rposition(|l| !l.is_empty()).map_or(start, |i| i + 1);
    lines[start..end].join("\n")
}

/// Accepts a license expression only when MIT is one of its choices.
fn mit_is_offered(expr: &str) -> Result<(), String> {
    if expr.contains(" AND ") || expr.contains(" WITH ") || expr.contains('(') {
        return Err(format!("`{expr}` combines licenses; read what each part asks of a copy and teach gen_notices"));
    }
    if expr.split(" OR ").flat_map(|p| p.split('/')).any(|p| p.trim() == "MIT") {
        Ok(())
    } else {
        Err(format!("`{expr}` does not offer MIT; read what it asks of a copy and teach gen_notices"))
    }
}

fn run(cargo: &str, core: &Path, args: &[&str]) -> Result<String, String> {
    let out = Command::new(cargo).args(args).current_dir(core).output().map_err(|e| format!("cargo {}: {e}", args[0]))?;
    if !out.status.success() {
        return Err(format!("cargo {} failed:\n{}", args[0], String::from_utf8_lossy(&out.stderr)));
    }
    String::from_utf8(out.stdout).map_err(|e| format!("cargo {}: {e}", args[0]))
}

/// (name, version) of every crate linked into the core for macOS: normal dependencies, without proc macros,
/// which run inside the compiler and leave nothing in the library.
fn linked_crates(cargo: &str, core: &Path) -> Result<BTreeSet<(String, String)>, String> {
    let mut args = vec!["tree", "--locked", "-e", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}"];
    for t in MACOS {
        args.extend(["--target", t]);
    }
    let mut out = BTreeSet::new();
    for line in run(cargo, core, &args)?.lines().filter(|l| !l.is_empty()) {
        let line = line.trim_end_matches(" (*)");
        let (name, rest) = line.split_once(" v").ok_or_else(|| format!("cargo tree line `{line}` is not `name vX.Y.Z`"))?;
        // The root package is printed with its path: `launcher-core v0.1.0 (/…/core)`.
        if rest.ends_with(')') {
            continue;
        }
        out.insert((name.to_string(), rest.to_string()));
    }
    Ok(out)
}

fn mit_text(p: &Package, packages: &[Package]) -> Result<String, String> {
    let read = |path: PathBuf| std::fs::read_to_string(&path).ok().map(|t| tidy(&t)).filter(|t| t.contains(MIT_GRANT));
    if let Some(f) = &p.license_file {
        return read(p.dir().join(f)).ok_or_else(|| format!("{} {}: its license_file {f} holds no MIT text", p.name, p.version));
    }
    for f in ["LICENSE-MIT", "LICENSE-MIT.md", "LICENSE-MIT.txt", "LICENSE", "LICENSE.md", "LICENSE.txt"] {
        if let Some(t) = read(p.dir().join(f)) {
            return Ok(t);
        }
    }
    if let Some((_, from, file)) = BORROWED_LICENSE.iter().find(|(c, _, _)| *c == p.name) {
        let owner = packages.iter().find(|q| q.name == *from).ok_or_else(|| format!("{}: package {from} is not in Cargo.lock", p.name))?;
        return read(owner.dir().join(file)).ok_or_else(|| format!("{}: {from}'s {file} holds no MIT text", p.name));
    }
    Err(format!("{} {}: no MIT license text in its package; find the file that covers it and add it to BORROWED_LICENSE", p.name, p.version))
}

fn generate(core: &Path) -> Result<(PathBuf, String, Vec<Library>), String> {
    let cargo = std::env::var("CARGO").unwrap_or_else(|_| "cargo".into());
    let linked = linked_crates(&cargo, core)?;
    let mut args = vec!["metadata", "--locked", "--format-version", "1"];
    for t in MACOS {
        args.extend(["--filter-platform", t]);
    }
    let meta: Metadata = serde_json::from_str(&run(&cargo, core, &args)?).map_err(|e| format!("cargo metadata: {e}"))?;
    let find = |name: &str, version: &str| meta.packages.iter().find(|p| p.name == name && p.version == version);

    let mut crates = Vec::new();
    for (name, version) in &linked {
        let p = find(name, version).ok_or_else(|| format!("{name} {version} is in cargo tree but not in cargo metadata"))?;
        let offered = p.license.clone().ok_or_else(|| format!("{name} {version} names no license"))?;
        mit_is_offered(&offered).map_err(|e| format!("{name} {version}: {e}"))?;
        crates.push(Library {
            title: format!("{name} {version}"),
            used: "MIT".into(),
            source: p.repository.clone().unwrap_or_else(|| format!("https://crates.io/crates/{name}")),
            note: None,
            text: mit_text(p, &meta.packages)?,
            crate_name: Some(name.clone()),
            offered,
        });
    }
    for (package, library) in COMPILED_IN {
        let p = meta.packages.iter().find(|p| p.name == *package).ok_or_else(|| format!("{package} is not in Cargo.lock"))?;
        let offered = p.license.clone().ok_or_else(|| format!("{package} names no license"))?;
        mit_is_offered(&offered).map_err(|e| format!("{package}: {e}"))?;
        crates.push(Library {
            title: format!("{library} ({package} {})", p.version),
            used: "MIT".into(),
            source: p.repository.clone().unwrap_or_else(|| format!("https://crates.io/crates/{package}")),
            note: Some(format!("{library}'s C++ source, which the {package} package compiles into Qwerky's core.")),
            text: mit_text(p, &meta.packages)?,
            crate_name: Some(package.to_string()),
            offered,
        });
    }

    let std_path = core.join("notices/rust-std.toml");
    let std_toml = std::fs::read_to_string(&std_path).map_err(|e| format!("{}: {e}", std_path.display()))?;
    let std_notices: StdNotices = toml::from_str(&std_toml).map_err(|e| format!("{}: {e}", std_path.display()))?;
    let mut std_libs = Vec::new();
    for l in std_notices.library {
        let text = tidy(&l.text);
        let grant = if l.used.split(" AND ").any(|p| p == "MIT") { MIT_GRANT } else if l.used == "Unicode-3.0" { UNICODE_GRANT } else {
            return Err(format!("{}: gen_notices knows no way to check a `{}` text", l.name, l.used));
        };
        if !text.contains(grant) {
            return Err(format!("{}: its text in {} is not the {} license", l.name, std_path.display(), l.used));
        }
        std_libs.push(Library { title: l.name, offered: l.offered, used: l.used, source: l.source, note: l.note, text, crate_name: l.crate_name });
    }

    crates.sort_by_key(|l| l.title.to_lowercase());
    let mut all = crates.clone();
    all.extend(std_libs.clone());
    let out = core.parent().ok_or("core has no parent folder")?.join("app/Resources/ThirdPartyNotices.txt");
    Ok((out, render(&[("Libraries in Qwerky's core", &crates), ("The Rust standard library and what it is built from", &std_libs)]), all))
}

fn render(sections: &[(&str, &[Library])]) -> String {
    let rule = "─".repeat(80);
    let mut s = String::from(
        "Third-party software in Qwerky\n\n\
         Qwerky is built with the open source software listed below. For each one, this\n\
         file names the license Qwerky uses it under and repeats the copyright notices\n\
         and license text that come with it.\n",
    );
    for (heading, libs) in sections {
        s += &format!("\n{heading}\n");
        for l in *libs {
            s += &format!("  {:<34}{}\n", l.title, l.used);
        }
    }
    for l in sections.iter().flat_map(|(_, libs)| libs.iter()) {
        s += &format!("\n\n{rule}\n{}\n", l.title);
        if l.offered == l.used {
            s += &format!("License: {}\n", l.used);
        } else {
            s += &format!("License: {}, chosen from {}\n", l.used, l.offered);
        }
        if let Some(n) = &l.note {
            s += &wrap(n);
        }
        s += &format!("{}\n\n{}\n", l.source, l.text);
    }
    s
}

/// License texts come hard-wrapped at about 80 columns; notes are wrapped to match, so the file reads evenly in a
/// fixed-width view.
fn wrap(text: &str) -> String {
    let mut out = String::new();
    let mut line = String::new();
    for word in text.split_whitespace() {
        if !line.is_empty() && line.chars().count() + 1 + word.chars().count() > 80 {
            out += &line;
            out.push('\n');
            line.clear();
        }
        if !line.is_empty() {
            line.push(' ');
        }
        line += word;
    }
    out + &line + "\n"
}

/// Crate folder names in the source paths a compiled binary carries for panic messages and assertions, such as
/// `/.cargo/registry/src/index.crates.io-…/serde_json-1.0.154/src/de.rs` or `/cargo/registry/…/gimli-0.34.0/src/read/line.rs`.
fn crates_in(binary: &[u8]) -> BTreeSet<String> {
    let mut found = BTreeSet::new();
    let marker = b"registry/";
    let mut i = 0;
    while let Some(at) = binary[i..].windows(marker.len()).position(|w| w == marker) {
        let start = i + at + marker.len();
        let end = binary[start..].iter().position(|b| !b.is_ascii_graphic() || *b == b'"').map_or(binary.len(), |n| start + n);
        let path = String::from_utf8_lossy(&binary[start..end]);
        // The registry's own folders (`src`, `index.crates.io-1949cf8c6b5b557f`) carry no version, so the first
        // `name-1.2.3` folder is the crate's.
        if let Some(name) = path.split('/').find_map(crate_folder) {
            found.insert(name.to_string());
        }
        i = start;
    }
    found
}

/// `rustc-demangle-0.1.28` is crate `rustc-demangle`; names may hold dashes, versions start with a digit.
fn crate_folder(folder: &str) -> Option<&str> {
    folder.match_indices('-').map(|(i, _)| i).find_map(|i| {
        let mut parts = folder[i + 1..].splitn(3, '.');
        let numeric = |p: Option<&str>| p.is_some_and(|p| p.chars().next().is_some_and(|c| c.is_ascii_digit()));
        (numeric(parts.next()) && numeric(parts.next()) && numeric(parts.next())).then(|| &folder[..i])
    })
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().collect();
    let check = args.iter().any(|a| a == "--check");
    let covers = args.iter().position(|a| a == "--covers").map(|i| args.get(i + 1).cloned());
    let core = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let (path, text, libraries) = match generate(&core) {
        Ok(g) => g,
        Err(e) => {
            eprintln!("gen_notices: {e}");
            return ExitCode::FAILURE;
        }
    };
    if let Some(binary) = covers {
        let Some(binary) = binary else {
            eprintln!("gen_notices: --covers needs the path of a binary");
            return ExitCode::FAILURE;
        };
        let bytes = match std::fs::read(&binary) {
            Ok(b) => b,
            Err(e) => {
                eprintln!("gen_notices: {binary}: {e}");
                return ExitCode::FAILURE;
            }
        };
        let listed: BTreeSet<&str> = libraries.iter().filter_map(|l| l.crate_name.as_deref()).collect();
        let missing: Vec<String> = crates_in(&bytes).into_iter().filter(|c| !listed.contains(c.as_str())).collect();
        if !missing.is_empty() {
            eprintln!(
                "gen_notices: {binary} holds code from {}, which ThirdPartyNotices.txt does not list; add the crate's notice \
                 (a standard library crate goes in core/notices/rust-std.toml) and run scripts/gen-notices.sh",
                missing.join(", ")
            );
            return ExitCode::FAILURE;
        }
        return ExitCode::SUCCESS;
    }
    if check {
        if std::fs::read_to_string(&path).map_or(true, |on_disk| on_disk != text) {
            eprintln!("gen_notices: {} is out of date; run scripts/gen-notices.sh and commit the result", path.display());
            return ExitCode::FAILURE;
        }
    } else if let Err(e) = std::fs::write(&path, text) {
        eprintln!("gen_notices: {}: {e}", path.display());
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    // Intent: every library ships with its full license text, so a crate whose license gen_notices cannot satisfy
    // with an MIT text stops the build instead of shipping with the wrong notice.
    #[test]
    fn only_licenses_offering_mit_are_accepted() {
        for offered in ["MIT", "MIT OR Apache-2.0", "Apache-2.0 OR MIT", "Unlicense OR MIT", "MIT/Apache-2.0", "MIT OR Zlib OR Apache-2.0"] {
            assert_eq!(mit_is_offered(offered), Ok(()), "{offered}");
        }
        for offered in ["Apache-2.0", "MPL-2.0", "(MIT OR Apache-2.0) AND Unicode-3.0", "Apache-2.0 WITH LLVM-exception", "MIT-0"] {
            assert!(mit_is_offered(offered).is_err(), "{offered}");
        }
    }

    // Intent: the release check names a crate whose code reached the app without a notice. These paths are read from
    // a release build of Qwerky: a crates.io crate, a standard library crate and the Luau source.
    #[test]
    fn crates_are_read_from_the_source_paths_a_binary_carries() {
        let binary = b"\0\0/Users/someone/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/parking_lot_core-0.9.12/src/parking_lot.rs\0\
            /cargo/registry/25cdd57fae9f0462/rustc-demangle-0.1.28/src/v0.rs\0\
            (Luau::assertCallHandler(\"(((o)->tt) == LUA_TTABLE)\", \"/Users/someone/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/luau0-src-0.18.3+luau709/luau/VM/src/lapi.cpp\", 412\0\
            /rustc/20ddd01716a87c0fcf06ae4752d85a4abc15bcdf/library/std/src/thread/mod.rs\0";
        let found: Vec<String> = crates_in(binary).into_iter().collect();
        assert_eq!(found, ["luau0-src", "parking_lot_core", "rustc-demangle"]);
    }
}
