use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=src/iterm_bridge.m");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }

    let output = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo output directory"));
    let object = output.join("iterm_bridge.o");
    let archive = output.join("libfleet_iterm.a");
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").as_deref() {
        Ok("aarch64") => "arm64",
        Ok("x86_64") => "x86_64",
        _ => panic!("Unsupported macOS architecture"),
    };
    run(Command::new("xcrun")
        .args([
            "--sdk",
            "macosx",
            "clang",
            "-arch",
            arch,
            "-fobjc-arc",
            "-O2",
            "-c",
            "src/iterm_bridge.m",
            "-o",
        ])
        .arg(&object));
    run(Command::new("xcrun")
        .args(["ar", "crs"])
        .arg(&archive)
        .arg(&object));

    println!("cargo:rustc-link-search=native={}", output.display());
    println!("cargo:rustc-link-lib=static=fleet_iterm");
    for framework in ["AppKit", "Foundation", "ScriptingBridge"] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}

fn run(command: &mut Command) {
    assert!(
        command.status().expect("Run the macOS toolchain").success(),
        "The macOS toolchain could not build the native iTerm bridge"
    );
}
