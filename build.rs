fn main() {
    println!("cargo:rerun-if-changed=src/mac.m");
    println!("cargo:rerun-if-changed=src/field.h");
    println!("cargo:rerun-if-env-changed=KEYLOOM_SPARKLE_DIR");
    let mut native = cc::Build::new();
    if let Ok(path) = std::env::var("KEYLOOM_SPARKLE_DIR") {
        native
            .define("KEYLOOM_SPARKLE", None)
            .flag(format!("-F{path}"));
        println!("cargo:rustc-link-search=framework={path}");
        println!("cargo:rustc-link-lib=framework=Sparkle");
        println!("cargo:rustc-link-arg=-Wl,-rpath,@executable_path/../Frameworks");
    }
    native
        .file("src/mac.m")
        .flag("-fobjc-arc")
        .flag("-fblocks")
        .compile("adapter");
    for f in ["Cocoa", "Carbon", "ApplicationServices"] {
        println!("cargo:rustc-link-lib=framework={f}");
    }
}
