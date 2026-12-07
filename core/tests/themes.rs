// Intent: LAUN-5 spec, piece 2 - TOML themes with colours, font, size, corners and transparency;
// an invalid theme falls back to the default with a warning. LAUN-91 piece 5 - Liquid Dark is renamed
// Liquid (old ids dark and liquid-dark still load), and built-ins appear in the canvas's order. LAUN-150 - the brand
// theme Qwerky is the fifth built-in, optional, with Liquid still the default.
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
fn five_builtins_are_listed_in_order() {
    let names: Vec<String> = list(None).into_iter().map(|t| t.name).collect();
    assert_eq!(names, ["Liquid", "Daylight", "Quicksilver Classic", "Retro Phosphor", "Qwerky"]);
}

#[test]
fn materials_are_glass_for_the_liquid_themes_and_solid_for_the_others() {
    let m = |id: &str| resolve(id, None).theme.material;
    assert_eq!((m("liquid"), m("daylight")), ("glass".to_string(), "glass".to_string()));
    assert_eq!((m("quicksilver-classic"), m("retro-phosphor")), ("solid".to_string(), "solid".to_string()));
}

#[test]
fn a_choice_saved_under_an_old_id_moves_to_the_new_theme() {
    for (old, new) in [("dark", "liquid"), ("liquid-dark", "liquid"), ("light", "daylight"), ("retro", "retro-phosphor")] {
        let r = resolve(old, None);
        assert_eq!(r.id, new);
        assert!(r.warning.is_none(), "{old}");
    }
}

#[test]
fn a_user_file_with_an_old_id_still_wins_over_the_move() {
    let d = dir("legacy");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/daylight.toml")).unwrap();
    fs::write(d.join("dark.toml"), src.replace("Daylight", "My dark")).unwrap();
    let r = resolve("dark", Some(&d));
    assert_eq!((r.id.as_str(), r.theme.name.as_str()), ("dark", "My dark"));
}

#[test]
fn a_theme_file_without_material_stays_solid_and_a_bad_material_is_rejected() {
    let d = dir("material");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/daylight.toml")).unwrap();
    fs::write(d.join("old.toml"), src.replace("material = \"glass\"\n", "")).unwrap();
    fs::write(d.join("odd.toml"), src.replace("\"glass\"", "\"jelly\"")).unwrap();
    assert_eq!(resolve("old", Some(&d)).theme.material, "solid");
    assert!(resolve("odd", Some(&d)).warning.unwrap().contains("material"));
}

#[test]
fn retro_theme_values_come_from_its_file() {
    let r = resolve("retro-phosphor", None);
    assert!(r.warning.is_none());
    assert_eq!(r.theme.font_family, "Menlo");
    assert_eq!(r.theme.corner_radius, 2.0);
    assert_eq!(r.theme.colors.text, "#33FF33");
}

#[test]
fn user_file_adds_a_theme_and_overrides_a_builtin() {
    let d = dir("user");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/daylight.toml")).unwrap();
    fs::write(d.join("mine.toml"), src.replace("Daylight", "Mine").replace("opacity = 0.9", "opacity = 0.5")).unwrap();
    let r = resolve("mine", Some(&d));
    assert_eq!((r.theme.name.as_str(), r.theme.opacity, r.warning.is_none()), ("Mine", 0.5, true));
    assert!(list(Some(&d)).iter().any(|t| t.id == "mine" && t.name == "Mine"));
}

#[test]
fn bad_colour_falls_back_to_default_with_warning() {
    let d = dir("badcolor");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/liquid-dark.toml")).unwrap();
    fs::write(d.join("broken.toml"), src.replace("#0A84FF", "blue")).unwrap();
    let r = resolve("broken", Some(&d));
    assert_eq!(r.id, "liquid");
    let w = r.warning.expect("warning");
    assert!(w.contains("colors.accent") && w.contains("broken"), "{w}");
}

#[test]
fn malformed_toml_missing_theme_and_path_escape_all_fall_back() {
    let d = dir("malformed");
    fs::write(d.join("junk.toml"), "name = [").unwrap();
    for id in ["junk", "nope", "../x"] {
        let r = resolve(id, Some(&d));
        assert_eq!(r.id, "liquid", "{id}");
        assert!(r.warning.is_some(), "{id}");
    }
}

#[test]
fn out_of_range_opacity_is_rejected() {
    let d = dir("opacity");
    let src = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/themes/liquid-dark.toml")).unwrap();
    fs::write(d.join("ghost.toml"), src.replace("opacity = 0.85", "opacity = 0.0")).unwrap();
    assert!(resolve("ghost", Some(&d)).warning.unwrap().contains("opacity"));
}
