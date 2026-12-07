// Intent: the C header and the Swift Wire types are generated from the Rust source; a signature or wire type changed
// without regenerating them must fail here, not at runtime in the app.
use std::process::Command;

#[test]
fn generated_bindings_match_the_rust_source() {
    let out = Command::new(env!("CARGO_BIN_EXE_gen_bindings")).arg("--check").output().unwrap();
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
}
