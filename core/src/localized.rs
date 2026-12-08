//! Localized app display names, read from an app's `InfoPlist.loctable`.
//!
//! A loctable is a binary property list: language -> { key -> text }. Only `CFBundleDisplayName`
//! and `CFBundleName` are used. The reader is hand-written so the core takes no plist dependency;
//! every offset is bounds-checked because the files come from other vendors.

use std::fs::{self, File};
use std::io::Read;
use std::path::Path;

/// A loctable is a few hundred KB at most (Apple's keyword lists dominate); anything larger is not read.
const MAX_BYTES: u64 = 4 * 1024 * 1024;

pub(crate) enum Value {
    Str(String),
    Dict(Vec<(String, Value)>),
    List(Vec<Value>),
    Other,
}

struct Plist<'a> {
    data: &'a [u8],
    offset_size: usize,
    ref_size: usize,
    count: usize,
    table: usize,
}

impl<'a> Plist<'a> {
    fn open(data: &'a [u8]) -> Option<Self> {
        if data.len() < 40 || &data[..8] != b"bplist00" {
            return None;
        }
        let t = &data[data.len() - 32..];
        let be = |b: &[u8]| b.iter().fold(0usize, |a, &x| a.wrapping_shl(8) | x as usize);
        let p = Plist { data, offset_size: t[6] as usize, ref_size: t[7] as usize, count: be(&t[8..16]), table: be(&t[24..32]) };
        let ok = (1..=8).contains(&p.offset_size) && (1..=8).contains(&p.ref_size);
        let table_end = p.count.checked_mul(p.offset_size).and_then(|n| n.checked_add(p.table));
        (ok && table_end.map_or(false, |e| e <= data.len() - 32)).then_some(p)
    }

    fn uint(&self, at: usize, size: usize) -> Option<usize> {
        let b = self.data.get(at..at.checked_add(size)?)?;
        Some(b.iter().fold(0usize, |a, &x| a.wrapping_shl(8) | x as usize))
    }

    fn object_at(&self, index: usize) -> Option<usize> {
        if index >= self.count {
            return None;
        }
        self.uint(self.table + index * self.offset_size, self.offset_size)
    }

    /// The element count of the object whose marker sits at `pos`, and where its payload starts.
    fn length(&self, pos: usize) -> Option<(usize, usize)> {
        let low = (*self.data.get(pos)? & 0x0F) as usize;
        if low != 0x0F {
            return Some((low, pos + 1));
        }
        let int = *self.data.get(pos + 1)?;
        if int >> 4 != 0x1 {
            return None;
        }
        let size = 1usize << (int & 0x0F);
        (size <= 8).then_some(())?;
        Some((self.uint(pos + 2, size)?, pos + 2 + size))
    }

    fn value(&self, index: usize, depth: u8) -> Option<Value> {
        let pos = self.object_at(index)?;
        let marker = *self.data.get(pos)?;
        match marker >> 4 {
            0x5 => {
                let (n, start) = self.length(pos)?;
                let b = self.data.get(start..start.checked_add(n)?)?;
                Some(Value::Str(String::from_utf8_lossy(b).into_owned()))
            }
            0x6 => {
                let (n, start) = self.length(pos)?;
                let b = self.data.get(start..start.checked_add(n.checked_mul(2)?)?)?;
                let units: Vec<u16> = b.chunks_exact(2).map(|c| u16::from_be_bytes([c[0], c[1]])).collect();
                Some(Value::Str(String::from_utf16_lossy(&units)))
            }
            0xD if depth > 0 => {
                let (n, start) = self.length(pos)?;
                let refs = start.checked_add(n.checked_mul(self.ref_size)?.checked_mul(2)?)?;
                (refs <= self.data.len()).then_some(())?;
                let mut out = Vec::with_capacity(n.min(256));
                for i in 0..n {
                    let k = self.uint(start + i * self.ref_size, self.ref_size)?;
                    let v = self.uint(start + (n + i) * self.ref_size, self.ref_size)?;
                    if let Some(Value::Str(key)) = self.value(k, 0) {
                        out.push((key, self.value(v, depth - 1).unwrap_or(Value::Other)));
                    }
                }
                Some(Value::Dict(out))
            }
            0xA if depth > 0 => {
                let (n, start) = self.length(pos)?;
                let end = start.checked_add(n.checked_mul(self.ref_size)?)?;
                (end <= self.data.len()).then_some(())?;
                let items = (0..n).filter_map(|i| self.value(self.uint(start + i * self.ref_size, self.ref_size)?, depth - 1)).collect();
                Some(Value::List(items))
            }
            _ => Some(Value::Other),
        }
    }

    fn root(&self) -> Option<Value> {
        let top = self.uint(self.data.len() - 32 + 16, 8)?;
        self.value(top, 2)
    }
}

/// The top-level value of a binary property list, or None when the bytes are not one.
pub(crate) fn root_of(data: &[u8]) -> Option<Value> {
    Plist::open(data)?.root()
}

/// Display names found in a loctable's bytes, one per language, in file order.
pub fn names_in(data: &[u8]) -> Vec<String> {
    let Some(Value::Dict(langs)) = Plist::open(data).and_then(|p| p.root()) else { return Vec::new() };
    let mut out = Vec::new();
    for (_, v) in langs {
        let Value::Dict(keys) = v else { continue };
        let pick = |k: &str| keys.iter().find(|(n, _)| n == k).and_then(|(_, v)| if let Value::Str(s) = v { Some(s.as_str()) } else { None });
        if let Some(s) = pick("CFBundleDisplayName").or_else(|| pick("CFBundleName")) {
            out.push(s.to_string());
        }
    }
    out
}

/// Soft hyphens are invisible hints that vendors put inside long names; a person never types them.
fn clean(s: &str) -> String {
    s.chars().filter(|&c| c != '\u{00AD}').collect::<String>().trim().to_string()
}

/// The distinct localized display names of the app at `app`, leaving out any that equal `stem`
/// (case-insensitively). Empty when the app has no loctable or it cannot be read.
pub fn display_names(app: &Path, stem: &str) -> Vec<String> {
    let path = app.join("Contents/Resources/InfoPlist.loctable");
    // A named pipe or device at this path would block a read, so only a plain file is opened.
    let Ok(meta) = fs::metadata(&path) else { return Vec::new() };
    if !meta.is_file() || meta.len() > MAX_BYTES {
        return Vec::new();
    }
    let mut data = Vec::with_capacity(meta.len() as usize);
    if File::open(&path).and_then(|f| f.take(MAX_BYTES).read_to_end(&mut data)).is_err() {
        return Vec::new();
    }
    let stem = stem.to_lowercase();
    let mut seen = std::collections::HashSet::new();
    names_in(&data)
        .iter()
        .map(|n| clean(n))
        .filter(|n| !n.is_empty() && n.to_lowercase() != stem && seen.insert(n.to_lowercase()))
        .collect()
}
