// Intent: LAUN-5 spec, piece 3 - sandboxed Luau plugins (one VM per plugin, manifest with permissions,
// no files/processes/network, time limit per call, failing plugin turned off with a warning),
// with Calculator and Emoji as the samples.
use launcher_core::plugins::PluginHost;
use std::fs;
use std::path::PathBuf;
use std::time::{Duration, Instant};

fn dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("launcher-plugins-{}-{}", name, std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

fn add(root: &PathBuf, folder: &str, manifest: &str, script: &str) {
    let d = root.join(folder);
    fs::create_dir_all(&d).unwrap();
    fs::write(d.join("plugin.toml"), manifest).unwrap();
    fs::write(d.join("main.luau"), script).unwrap();
}

fn titles(h: &mut PluginHost, q: &str) -> Vec<String> {
    h.search(q).hits.into_iter().map(|x| x.title).collect()
}

#[test]
fn calculator_answers_arithmetic_and_ignores_the_rest() {
    let mut h = PluginHost::new(None);
    assert_eq!(titles(&mut h, "12*3"), ["= 36"]);
    assert_eq!(titles(&mut h, "(2+3)*4/5"), ["= 4"]);
    assert_eq!(titles(&mut h, "2^3^2"), ["= 512"]);
    assert_eq!(titles(&mut h, "7 % 3 + 0.5"), ["= 1.5"]);
    assert_eq!(titles(&mut h, "10/4"), ["= 2.5"]);
    // Division by zero, bad syntax and plain words produce nothing and do not turn the plugin off.
    for q in ["1/0", "2+*", "(2+3", "safari", "12"] {
        assert!(titles(&mut h, q).is_empty(), "{q}");
    }
    assert_eq!(titles(&mut h, "6*7"), ["= 42"]);
    assert!(h.warnings().is_empty());
}

#[test]
fn calculator_result_copies_the_value() {
    let mut h = PluginHost::new(None);
    let hit = h.search("12*3").hits.remove(0);
    assert_eq!(hit.plugin, "Calculator");
    assert_eq!(hit.subtitle, "12*3");
    assert_eq!(hit.copy.as_deref(), Some("36"));
}

#[test]
fn emoji_finds_by_name_after_a_colon() {
    let mut h = PluginHost::new(None);
    let heart = h.search(":heart").hits;
    assert_eq!(heart[0].plugin, "Emoji");
    // An exact name outranks longer names that merely contain it (heart_eyes, broken_heart).
    assert_eq!(heart[0].copy.as_deref(), Some("❤️"));
    assert!(heart.iter().any(|x| x.copy.as_deref() == Some("💔")));
    assert!(titles(&mut h, "heart").is_empty());
    assert!(titles(&mut h, ":zzzz").is_empty());
}

#[test]
fn sandbox_hides_files_processes_and_loading_and_freezes_libraries_even_under_pcall() {
    let root = dir("sandbox");
    let victim = root.join("victim.txt");
    let script = format!(
        r#"
        local out = {{}}
        local function probe(label, f) local ok, r = pcall(f); table.insert(out, {{ title = label .. "=" .. (ok and tostring(r) or "blocked") }}) end
        probe("io", function() return type(io) end)
        probe("os", function() return type(os) end)
        probe("require", function() return type(require) end)
        probe("loadstring", function() return type(loadstring) end)
        probe("getfenv", function() return type(getfenv) end)
        probe("open", function() return io.open("{}", "w") ~= nil end)
        probe("exec", function() return os.execute("touch {}") end)
        probe("lib", function() string.evil = 1; return string.evil end)
        return {{ query = function() return out end }}
        "#,
        victim.display(),
        victim.display()
    );
    add(&root, "hostile", "name = \"Hostile\"\nversion = \"0.1\"\n", &script);
    let mut h = PluginHost::new(Some(&root));
    let got = titles(&mut h, "x");
    assert_eq!(
        got,
        ["io=nil", "os=nil", "require=nil", "loadstring=nil", "getfenv=nil", "open=blocked", "exec=blocked", "lib=blocked"]
            .map(String::from)
    );
    assert!(!victim.exists());
}

#[test]
fn infinite_loop_is_stopped_within_the_limit_and_turned_off_without_hurting_others() {
    let root = dir("loop");
    // table.move runs its whole range in C; it must not be available to outrun the limit.
    add(
        &root,
        "mover",
        "name = \"Mover\"\nversion = \"1\"\n",
        "return { query = function() table.move({}, 1, 0x7fffffff, -0x7fffffff) return {} end }",
    );
    add(&root, "spin", "name = \"Spin\"\nversion = \"1\"\n", "return { query = function() while true do end end }");
    add(
        &root,
        "spin2",
        "name = \"SpinPcall\"\nversion = \"1\"\n",
        "return { query = function() while true do pcall(function() while true do end end) end end }",
    );
    let mut h = PluginHost::with_limit(Some(&root), Duration::from_millis(50));
    let t = Instant::now();
    let r = h.search("1+1");
    assert!(t.elapsed() < Duration::from_millis(500), "{:?}", t.elapsed());
    assert_eq!(r.hits.iter().map(|x| x.title.as_str()).collect::<Vec<_>>(), ["= 2"]);
    assert_eq!(r.warnings.len(), 3, "{:?}", r.warnings);
    assert!(r.warnings.iter().any(|w| w.starts_with("Plugin Mover turned off")));
    assert!(r.warnings.iter().any(|w| w.starts_with("Plugin Spin turned off")));
    assert!(r.warnings.iter().any(|w| w.starts_with("Plugin SpinPcall turned off")));
    // Off for the session: no second warning, same cost as before.
    let r2 = h.search("1+1");
    assert!(r2.warnings.is_empty());
    assert!(!h.plugin_names().contains(&"Spin"));
}

#[test]
fn plugin_that_throws_or_returns_garbage_is_turned_off() {
    let root = dir("throw");
    add(&root, "boom", "name = \"Boom\"\nversion = \"1\"\n", "return { query = function() error('kaput') end }");
    add(&root, "junk", "name = \"Junk\"\nversion = \"1\"\n", "return { query = function() return 5 end }");
    add(&root, "bad", "name = \"BadLoad\"\nversion = \"1\"\n", "return 5 +");
    let mut h = PluginHost::new(Some(&root));
    assert!(h.warnings().iter().any(|w| w.contains("BadLoad") || w.contains("bad skipped")), "{:?}", h.warnings());
    let r = h.search("2*2");
    assert_eq!(r.hits.len(), 1);
    assert_eq!(r.warnings.len(), 2);
    assert!(r.warnings.iter().any(|w| w.contains("Boom") && w.contains("kaput")));
}

#[test]
fn infinite_loop_at_load_time_is_skipped() {
    let root = dir("loadloop");
    add(&root, "slow", "name = \"Slow\"\nversion = \"1\"\n", "while true do end");
    let t = Instant::now();
    let h = PluginHost::with_limit(Some(&root), Duration::from_millis(50));
    assert!(t.elapsed() < Duration::from_millis(500));
    assert!(h.warnings().iter().any(|w| w.contains("slow skipped")));
}

#[test]
fn manifest_is_validated_and_copy_needs_the_clipboard_permission() {
    let root = dir("manifest");
    let script = "return { query = function(q) return { { title = 'hello', action = { kind = 'copy', text = 'x' } } } end }";
    add(&root, "nocopy", "name = \"NoCopy\"\nversion = \"1\"\n", script);
    add(&root, "withcopy", "name = \"WithCopy\"\nversion = \"1\"\npermissions = [\"clipboard\"]\n", script);
    add(&root, "net", "name = \"Net\"\nversion = \"1\"\npermissions = [\"network\"]\n", script);
    add(&root, "noversion", "name = \"NoVersion\"\n", script);
    add(&root, "dup", "name = \"Calculator\"\nversion = \"9\"\n", script);
    let mut h = PluginHost::new(Some(&root));
    let w = h.warnings().join("\n");
    assert!(w.contains("net skipped: unknown permission \"network\""), "{w}");
    assert!(w.contains("noversion skipped: invalid manifest"), "{w}");
    assert!(w.contains("dup skipped: another plugin is already named Calculator"), "{w}");
    let hits = h.search("anything").hits;
    let copy_of = |p: &str| hits.iter().find(|x| x.plugin == p).map(|x| x.copy.clone());
    assert_eq!(copy_of("NoCopy"), Some(None));
    assert_eq!(copy_of("WithCopy"), Some(Some("x".to_string())));
    assert_eq!(copy_of("Net"), None);
}

#[test]
fn results_are_capped_at_nine() {
    let root = dir("cap");
    add(
        &root,
        "many",
        "name = \"Many\"\nversion = \"1\"\n",
        "return { query = function() local t = {} for i = 1, 50 do t[i] = { title = tostring(i) } end return t end }",
    );
    let mut h = PluginHost::new(Some(&root));
    assert_eq!(h.search("x").hits.len(), 9);
}

#[test]
fn disabled_plugin_returns_no_answers_and_re_enabling_restores_them() {
    // Intent: LAUN-91 piece 5 - per-plugin on/off switches; a plugin switched off gives no answers.
    let mut h = PluginHost::new(None);
    assert_eq!(titles(&mut h, "12*3"), ["= 36"]);
    h.set_disabled(std::collections::HashSet::from(["Calculator".to_string()]));
    assert!(titles(&mut h, "12*3").is_empty());
    assert!(!h.plugin_names().contains(&"Calculator"));
    // Reload keeps the user's disabled switches.
    h.reload();
    assert!(titles(&mut h, "12*3").is_empty());
    h.set_disabled(std::collections::HashSet::new());
    assert_eq!(titles(&mut h, "12*3"), ["= 36"]);
}

#[test]
fn plugin_is_only_called_for_queries_matching_its_triggers() {
    // Intent: LAUN-107 RICE #14 - run each plugin only for queries matching its declared triggers.
    let root = dir("triggers");
    // Counts its own calls, so a skipped call is visible as a count that did not move.
    let script = "local n = 0 return { query = function(q) n += 1 return { { title = 'calls=' .. n } } end }";
    add(&root, "pre", "name = \"Pre\"\nversion = \"1\"\ntriggers = [\"prefix:>\"]\n", script);
    add(&root, "has", "name = \"Has\"\nversion = \"1\"\ntriggers = [\"contains: TO \", \"prefix:xx\"]\n", script);
    add(&root, "set", "name = \"Set\"\nversion = \"1\"\ntriggers = [\"chars:01\"]\n", script);
    add(&root, "all", "name = \"All\"\nversion = \"1\"\n", script);
    let mut h = PluginHost::new(Some(&root));
    let by = |h: &mut PluginHost, q: &str| h.search(q).hits.into_iter().map(|x| format!("{}:{}", x.plugin, x.title)).collect::<Vec<_>>();
    assert_eq!(by(&mut h, "safari"), ["All:calls=1"]);
    assert_eq!(by(&mut h, ">run"), ["All:calls=2", "Pre:calls=1"]);
    assert_eq!(by(&mut h, "5 To 3"), ["All:calls=3", "Has:calls=1"]);
    assert_eq!(by(&mut h, "XXa"), ["All:calls=4", "Has:calls=2"]);
    assert_eq!(by(&mut h, "0110"), ["All:calls=5", "Set:calls=1"]);
    assert_eq!(by(&mut h, "012"), ["All:calls=6"]);
    assert!(h.warnings().is_empty());
}

#[test]
fn built_in_plugins_stay_quiet_outside_their_triggers() {
    // Intent: LAUN-107 RICE #14 - the shipped plugins declare triggers and still answer what they did before.
    let mut h = PluginHost::new(None);
    assert!(titles(&mut h, "safari").is_empty());
    assert_eq!(titles(&mut h, "12*3"), ["= 36"]);
    assert_eq!(h.search(":heart").hits[0].plugin, "Emoji");
    assert_eq!(h.search("10 km to m").hits[0].plugin, "Unit converter");
    assert_eq!(h.search("10 km in m").hits[0].plugin, "Unit converter");
    let list = h.list();
    assert!(list.plugins.iter().all(|p| !p.triggers.is_empty()));
}

#[test]
fn invalid_triggers_skip_the_plugin() {
    let root = dir("badtrigger");
    let script = "return { query = function() return {} end }";
    add(&root, "a", "name = \"A\"\nversion = \"1\"\ntriggers = [\"regex:.*\"]\n", script);
    add(&root, "b", "name = \"B\"\nversion = \"1\"\ntriggers = [\"prefix:\"]\n", script);
    let h = PluginHost::new(Some(&root));
    let w = h.warnings().join("\n");
    assert!(w.contains("a skipped: unknown trigger kind \"regex\""), "{w}");
    assert!(w.contains("b skipped: invalid trigger \"prefix:\""), "{w}");
}

#[test]
fn copy_without_the_clipboard_permission_is_ignored_with_one_warning() {
    // Intent: LAUN-107 RICE #14 - require declared permissions for actions a plugin performs.
    let root = dir("denied");
    let script = "return { query = function(q) return { { title = 'hello', action = { kind = 'copy', text = 'x' } } } end }";
    add(&root, "nocopy", "name = \"NoCopy\"\nversion = \"1\"\n", script);
    let mut h = PluginHost::new(Some(&root));
    let r = h.search("a");
    assert_eq!(r.hits.iter().find(|x| x.plugin == "NoCopy").unwrap().copy, None);
    assert_eq!(r.warnings.len(), 1);
    assert!(r.warnings[0].contains("NoCopy") && r.warnings[0].contains("clipboard"), "{:?}", r.warnings);
    assert!(h.search("b").warnings.is_empty());
    assert!(h.plugin_names().contains(&"NoCopy"));
}
