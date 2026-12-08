// Intent: LAUN-5 spec, piece 1 - an app in the person's own ~/Applications folder is listed.
// This test points HOME at a scratch home folder, so it lives alone in its own test binary: tests in one binary share the environment
// and run in parallel. The app is placed there rather than read from this Mac, because a fresh CI runner's ~/Applications is empty.
use launcher_core::{default_roots, scan};

#[test]
fn scan_finds_app_in_user_applications() {
    let home = std::env::temp_dir().join(format!("launcher-test-home-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&home);
    let bundle = home.join("Applications").join("Claude Code URL Handler.app");
    std::fs::create_dir_all(bundle.join("Contents")).unwrap();
    std::env::set_var("HOME", &home);
    let apps = scan(&default_roots());
    let _ = std::fs::remove_dir_all(&home);
    let found: Vec<&str> = apps.iter().filter(|a| a.name == "Claude Code URL Handler").map(|a| a.path.as_str()).collect();
    assert_eq!(found, vec![bundle.to_str().unwrap()]);
}
