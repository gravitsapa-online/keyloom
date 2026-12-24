fn main() {
    println!("cargo:rerun-if-changed=src/mac.m");
    println!("cargo:rerun-if-changed=src/field.h");
    cc::Build::new()
        .file("src/mac.m")
        .flag("-fobjc-arc")
        .flag("-fblocks")
        .compile("adapter");
    for f in ["Cocoa", "Carbon", "ApplicationServices"] {
        println!("cargo:rustc-link-lib=framework={f}");
    }
}
