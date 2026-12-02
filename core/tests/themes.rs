// Intent: LAUN-5 spec, piece 2 - TOML themes with colours, font, size, corners and transparency;
// three built-ins (Escuro, Claro, Retrô); an invalid theme falls back to the default with a warning.
use launcher_core::theme::{list, resolve};
use std::fs;
use std::path::PathBuf;

fn dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-theme-{}-{}", name, std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

#[test]
fn three_builtins_are_listed_in_order() {
    let names: Vec<String> = list(None).into_iter().map(|t| t.name).collect();
    assert_eq!(names, ["Escuro", "Claro", "Retrô"]);
}

#[test]
fn retro_theme_values_come_from_its_file() {
    let r = resolve("retro", None);
    assert!(r.warning.is_none());
    assert_eq!(r.theme.font_family, "Menlo");
    assert_eq!(r.theme.corner_radius, 2.0);
    assert_eq!(r.theme.colors.text, "#33FF33");
}

#[test]
fn user_file_adds_a_theme_and_overrides_a_builtin() {
    let d = dir("user");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/light.toml")).unwrap();
    fs::write(d.join("mine.toml"), src.replace("Claro", "Meu").replace("opacity = 0.9", "opacity = 0.5")).unwrap();
    let r = resolve("mine", Some(&d));
    assert_eq!((r.theme.name.as_str(), r.theme.opacity, r.warning.is_none()), ("Meu", 0.5, true));
    assert!(list(Some(&d)).iter().any(|t| t.id == "mine" && t.name == "Meu"));
}

#[test]
fn bad_colour_falls_back_to_default_with_warning() {
    let d = dir("badcolor");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/dark.toml")).unwrap();
    fs::write(d.join("broken.toml"), src.replace("#0A84FF", "blue")).unwrap();
    let r = resolve("broken", Some(&d));
    assert_eq!(r.id, "dark");
    let w = r.warning.expect("warning");
    assert!(w.contains("colors.accent") && w.contains("broken"), "{w}");
}

#[test]
fn malformed_toml_missing_theme_and_path_escape_all_fall_back() {
    let d = dir("malformed");
    fs::write(d.join("junk.toml"), "name = [").unwrap();
    for id in ["junk", "nope", "../x"] {
        let r = resolve(id, Some(&d));
        assert_eq!(r.id, "dark", "{id}");
        assert!(r.warning.is_some(), "{id}");
    }
}

#[test]
fn out_of_range_opacity_is_rejected() {
    let d = dir("opacity");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/dark.toml")).unwrap();
    fs::write(d.join("ghost.toml"), src.replace("opacity = 0.85", "opacity = 0.0")).unwrap();
    assert!(resolve("ghost", Some(&d)).warning.unwrap().contains("opacity"));
}
