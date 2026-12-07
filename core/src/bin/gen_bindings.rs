//! Generates the two files that describe the Rust core to the Swift app, so neither is kept by hand:
//!   app/Sources/CCore/include/launcher_core.h   the C declarations, read from the `extern "C"` signatures in `src/ffi.rs`
//!   app/Sources/Qwerky/Wire.swift               Codable types for the JSON the core returns, read from the types marked `//@wire`
//! `gen_bindings` writes them; `gen_bindings --check` fails when either file differs from what the source says.
//! The reader is deliberately small (one signature per line, plain fields), and rejects anything it does not understand
//! instead of guessing, so a new shape must be taught here before it can reach the app.

use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

#[derive(Debug, PartialEq)]
struct Field {
    docs: Vec<String>,
    name: String,
    ty: String,
}

#[derive(Debug, PartialEq)]
enum Shape {
    Struct(Vec<Field>),
    /// Variant names; the JSON value is the lowercase name (`#[serde(rename_all = "lowercase")]`).
    Enum(Vec<(Vec<String>, String)>),
}

#[derive(Debug, PartialEq)]
struct Wire {
    docs: Vec<String>,
    name: String,
    shape: Shape,
}

#[derive(Debug, PartialEq)]
struct Func {
    docs: Vec<String>,
    name: String,
    params: Vec<(String, String)>,
    ret: Option<String>,
}

fn doc(line: &str) -> Option<String> {
    line.trim().strip_prefix("///").map(|d| d.trim().to_string())
}

fn parse_wire_types(src: &str) -> Result<Vec<Wire>, String> {
    let lines: Vec<&str> = src.lines().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < lines.len() {
        if lines[i].trim() != "//@wire" {
            i += 1;
            continue;
        }
        let mut docs = Vec::new();
        let mut back = i;
        while back > 0 && doc(lines[back - 1]).is_some() {
            back -= 1;
            docs.insert(0, doc(lines[back]).unwrap_or_default());
        }
        i += 1;
        let mut lowercase = false;
        let header = loop {
            let t = lines.get(i).ok_or("//@wire at the end of a file")?.trim();
            i += 1;
            if let Some(d) = doc(t) {
                docs.push(d);
            } else if t.starts_with("#[serde(") {
                if t.contains("rename_all") && !t.contains("\"lowercase\"") {
                    return Err(format!("only rename_all = \"lowercase\" is understood: {t}"));
                }
                if t.contains("rename_all") {
                    lowercase = true;
                }
            } else if t.starts_with("#[") {
            } else {
                break t;
            }
        };
        let is_enum = header.starts_with("pub enum ");
        let name = header
            .strip_prefix("pub struct ")
            .or_else(|| header.strip_prefix("pub enum "))
            .and_then(|r| r.strip_suffix(" {"))
            .ok_or_else(|| format!("//@wire must precede `pub struct Name {{` or `pub enum Name {{`, found: {header}"))?
            .to_string();
        let mut fields = Vec::new();
        let mut variants = Vec::new();
        let mut pending = Vec::new();
        loop {
            let t = lines.get(i).ok_or_else(|| format!("{name} is not closed"))?.trim();
            i += 1;
            if t == "}" {
                break;
            }
            if let Some(d) = doc(t) {
                pending.push(d);
            } else if t.starts_with("#[") || t.is_empty() {
            } else if is_enum {
                let v = t.strip_suffix(',').ok_or_else(|| format!("{name}: variant without a trailing comma: {t}"))?;
                if !lowercase {
                    return Err(format!("{name}: enums need #[serde(rename_all = \"lowercase\")]"));
                }
                variants.push((std::mem::take(&mut pending), v.to_string()));
            } else {
                let f = t.strip_prefix("pub ").and_then(|r| r.strip_suffix(',')).ok_or_else(|| format!("{name}: field must read `pub name: Type,`: {t}"))?;
                let (n, ty) = f.split_once(": ").ok_or_else(|| format!("{name}: field must read `pub name: Type,`: {t}"))?;
                fields.push(Field { docs: std::mem::take(&mut pending), name: n.to_string(), ty: ty.to_string() });
            }
        }
        out.push(Wire { docs, name, shape: if is_enum { Shape::Enum(variants) } else { Shape::Struct(fields) } });
    }
    Ok(out)
}

/// Splits `a, b<c, d>` at the commas outside angle brackets.
fn split_top(s: &str) -> Vec<&str> {
    let (mut depth, mut start, mut out) = (0, 0, Vec::new());
    for (i, c) in s.char_indices() {
        match c {
            '<' | '(' => depth += 1,
            '>' | ')' => depth -= 1,
            ',' if depth == 0 => {
                out.push(s[start..i].trim());
                start = i + 1;
            }
            _ => {}
        }
    }
    if !s[start..].trim().is_empty() {
        out.push(s[start..].trim());
    }
    out
}

fn parse_funcs(src: &str) -> Result<Vec<Func>, String> {
    let mut out = Vec::new();
    let mut docs = Vec::new();
    for line in src.lines() {
        let t = line.trim();
        if let Some(d) = doc(t) {
            docs.push(d);
            continue;
        }
        if let Some(rest) = t.strip_prefix("pub extern \"C\" fn ") {
            let (name, rest) = rest.split_once('(').ok_or_else(|| format!("unreadable signature: {t}"))?;
            let (params, rest) = rest.split_once(')').ok_or_else(|| format!("signature must fit on one line: {t}"))?;
            let ret = rest.trim().strip_prefix("-> ").map(|r| r.trim_end_matches('{').trim().to_string());
            let params = split_top(params)
                .into_iter()
                .map(|p| p.split_once(": ").map(|(n, ty)| (n.to_string(), ty.to_string())).ok_or_else(|| format!("unreadable parameter `{p}` in {name}")))
                .collect::<Result<Vec<_>, _>>()?;
            out.push(Func { docs: std::mem::take(&mut docs), name: name.to_string(), params, ret });
        }
        if !t.starts_with("#[") && !t.is_empty() {
            docs.clear();
        }
    }
    Ok(out)
}

fn c_type(ty: &str, pointees: &mut BTreeSet<String>) -> Result<String, String> {
    Ok(match ty {
        "*const c_char" => "const char *".into(),
        "*mut c_char" => "char *".into(),
        "usize" => "size_t".into(),
        "u32" => "uint32_t".into(),
        "u64" => "uint64_t".into(),
        "bool" => "bool".into(),
        t if t.starts_with("*mut ") => {
            let n = t.trim_start_matches("*mut ").to_string();
            pointees.insert(n.clone());
            format!("{n} *")
        }
        other => return Err(format!("no C type for `{other}`")),
    })
}

fn header(funcs: &[Func]) -> Result<String, String> {
    let mut pointees = BTreeSet::new();
    let mut body = String::new();
    for f in funcs {
        for d in &f.docs {
            writeln!(body, "// {d}").unwrap();
        }
        let ret = match &f.ret {
            Some(r) => c_type(r, &mut pointees)?,
            None => "void".into(),
        };
        let params = if f.params.is_empty() {
            "void".to_string()
        } else {
            f.params.iter().map(|(n, t)| c_type(t, &mut pointees).map(|c| format!("{c}{}{n}", if c.ends_with('*') { "" } else { " " }))).collect::<Result<Vec<_>, _>>()?.join(", ")
        };
        writeln!(body, "{ret}{}{}({params});", if ret.ends_with('*') { "" } else { " " }, f.name).unwrap();
    }
    let mut out = String::from("// Generated by `scripts/gen-bindings.sh` from core/src/ffi.rs. Do not edit.\n#pragma once\n#include <stddef.h>\n#include <stdint.h>\n#include <stdbool.h>\n\n");
    for p in &pointees {
        writeln!(out, "typedef struct {p} {p};").unwrap();
    }
    out.push('\n');
    out.push_str(&body);
    Ok(out)
}

fn camel(s: &str) -> String {
    let mut out = String::new();
    let mut up = false;
    for c in s.chars() {
        if c == '_' {
            up = true;
        } else if up {
            out.extend(c.to_uppercase());
            up = false;
        } else {
            out.push(c);
        }
    }
    out
}

fn swift_type(ty: &str, known: &BTreeSet<String>) -> Result<String, String> {
    if let Some(inner) = ty.strip_prefix("Vec<").and_then(|r| r.strip_suffix('>')) {
        return Ok(format!("[{}]", swift_type(inner, known)?));
    }
    if let Some(inner) = ty.strip_prefix("Option<").and_then(|r| r.strip_suffix('>')) {
        return Ok(format!("{}?", swift_type(inner, known)?));
    }
    Ok(match ty {
        "String" | "&'static str" => "String".into(),
        "f64" => "Double".into(),
        "bool" => "Bool".into(),
        "usize" | "u32" | "u64" | "i32" | "i64" => "Int".into(),
        t if known.contains(t) => t.into(),
        other => return Err(format!("no Swift type for `{other}`; mark it //@wire or teach gen_bindings")),
    })
}

fn swift(wires: &[Wire]) -> Result<String, String> {
    let known: BTreeSet<String> = wires.iter().map(|w| w.name.clone()).collect();
    let mut out = String::from("// Generated by `scripts/gen-bindings.sh` from the `//@wire` types in core/src. Do not edit.\nimport Foundation\n\n/// The JSON the Rust core returns, as Codable types. Property names are the Rust field names in camelCase.\nenum Wire {\n");
    for w in wires {
        for d in &w.docs {
            writeln!(out, "    /// {d}").unwrap();
        }
        match &w.shape {
            Shape::Struct(fields) => {
                writeln!(out, "    struct {}: Codable, Sendable, Equatable {{", w.name).unwrap();
                for f in fields {
                    for d in &f.docs {
                        writeln!(out, "        /// {d}").unwrap();
                    }
                    writeln!(out, "        let {}: {}", camel(&f.name), swift_type(&f.ty, &known)?).unwrap();
                }
                if fields.iter().any(|f| camel(&f.name) != f.name) {
                    out.push_str("        private enum CodingKeys: String, CodingKey {\n");
                    for f in fields {
                        if camel(&f.name) == f.name {
                            writeln!(out, "            case {}", f.name).unwrap();
                        } else {
                            writeln!(out, "            case {} = \"{}\"", camel(&f.name), f.name).unwrap();
                        }
                    }
                    out.push_str("        }\n");
                }
                out.push_str("    }\n");
            }
            Shape::Enum(variants) => {
                writeln!(out, "    enum {}: String, Codable, Sendable {{", w.name).unwrap();
                for (docs, v) in variants {
                    for d in docs {
                        writeln!(out, "        /// {d}").unwrap();
                    }
                    let lower = v.to_lowercase();
                    let case = if lower == "ok" { "ok" } else { lower.as_str() };
                    writeln!(out, "        case {case}").unwrap();
                }
                out.push_str("    }\n");
            }
        }
        out.push('\n');
    }
    out.truncate(out.trim_end().len());
    out.push_str("\n}\n");
    Ok(out)
}

fn generate(core: &Path) -> Result<Vec<(PathBuf, String)>, String> {
    let read = |name: &str| std::fs::read_to_string(core.join("src").join(name)).map_err(|e| format!("{name}: {e}"));
    let mut wires = Vec::new();
    // Fixed order so the output never depends on directory listing order.
    for f in ["lib.rs", "files.rs", "plugins.rs", "theme.rs", "ffi.rs"] {
        wires.extend(parse_wire_types(&read(f)?).map_err(|e| format!("{f}: {e}"))?);
    }
    let root = core.parent().ok_or("core has no parent folder")?;
    Ok(vec![
        (root.join("app/Sources/CCore/include/launcher_core.h"), header(&parse_funcs(&read("ffi.rs")?)?)?),
        (root.join("app/Sources/Qwerky/Wire.swift"), swift(&wires)?),
    ])
}

fn main() -> ExitCode {
    let check = std::env::args().any(|a| a == "--check");
    let core = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let files = match generate(&core) {
        Ok(f) => f,
        Err(e) => {
            eprintln!("gen_bindings: {e}");
            return ExitCode::FAILURE;
        }
    };
    let mut stale = false;
    for (path, text) in files {
        if check {
            if std::fs::read_to_string(&path).map_or(true, |on_disk| on_disk != text) {
                eprintln!("gen_bindings: {} is out of date; run scripts/gen-bindings.sh and commit the result", path.display());
                stale = true;
            }
        } else if let Err(e) = std::fs::write(&path, text) {
            eprintln!("gen_bindings: {}: {e}", path.display());
            return ExitCode::FAILURE;
        }
    }
    if stale { ExitCode::FAILURE } else { ExitCode::SUCCESS }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FFI: &str = "/// Counts apps.\n#[no_mangle]\npub extern \"C\" fn lc_rescan(h: *mut Handle) -> usize {\n}\npub extern \"C\" fn lc_set_alias(h: *mut Handle, alias: *const c_char, on: bool) {\n}\npub extern \"C\" fn lc_index_roots() -> *mut c_char {\n";

    // Intent: the C header is read from the Rust signatures, so a signature change cannot leave the header behind.
    #[test]
    fn header_follows_the_signatures() {
        let h = header(&parse_funcs(FFI).unwrap()).unwrap();
        assert!(h.contains("typedef struct Handle Handle;"));
        assert!(h.contains("// Counts apps.\nsize_t lc_rescan(Handle *h);"));
        assert!(h.contains("void lc_set_alias(Handle *h, const char *alias, bool on);"));
        assert!(h.contains("char *lc_index_roots(void);"));
    }

    // Intent: an unknown type is refused rather than guessed, so the Swift side never decodes a shape nobody described.
    #[test]
    fn unknown_types_are_refused() {
        assert!(c_type("*mut Wat", &mut BTreeSet::new()).is_ok());
        assert!(c_type("f32", &mut BTreeSet::new()).is_err());
        let src = "//@wire\npub struct A {\n    pub x: Mystery,\n}\n";
        assert!(swift(&parse_wire_types(src).unwrap()).unwrap_err().contains("Mystery"));
    }

    // Intent: Rust snake_case fields reach Swift as camelCase properties that still decode the same JSON keys.
    #[test]
    fn swift_types_keep_the_json_keys() {
        let src = "/// A row.\n//@wire\n#[derive(Serialize)]\npub struct Row {\n    /// Total.\n    pub call_ms: u64,\n    pub tags: Vec<String>,\n    pub note: Option<String>,\n}\n";
        let s = swift(&parse_wire_types(src).unwrap()).unwrap();
        assert!(s.contains("/// A row.\n    struct Row: Codable, Sendable, Equatable {"));
        assert!(s.contains("let callMs: Int"));
        assert!(s.contains("let tags: [String]"));
        assert!(s.contains("let note: String?"));
        assert!(s.contains("case callMs = \"call_ms\""));
        assert!(s.contains("case tags\n"));
    }

    #[test]
    fn lowercase_enums_become_string_enums() {
        let src = "//@wire\n#[serde(rename_all = \"lowercase\")]\npub enum Access {\n    Ok,\n    /// Refused.\n    Denied,\n}\n";
        let s = swift(&parse_wire_types(src).unwrap()).unwrap();
        assert!(s.contains("enum Access: String, Codable, Sendable {\n        case ok\n        /// Refused.\n        case denied\n"));
    }
}
