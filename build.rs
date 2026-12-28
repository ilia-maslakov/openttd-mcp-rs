//! Packs the GameScript into the program, so that `openttd-mcp setup` can install it.

use std::fmt::Write;
use std::path::Path;
use std::{env, fs};

fn main() {
    let folder = Path::new(&env::var("CARGO_MANIFEST_DIR").unwrap()).join("game/openttd_directorate");
    println!("cargo:rerun-if-changed={}", folder.display());
    let mut files: Vec<_> = fs::read_dir(&folder).unwrap().map(|entry| entry.unwrap().path()).filter(|path| path.extension().is_some_and(|end| end == "nut")).collect();
    files.sort();
    let mut code = String::from("pub const SCRIPT: &[(&str, &str)] = &[\n");
    for path in files {
        println!("cargo:rerun-if-changed={}", path.display());
        writeln!(code, "    ({:?}, include_str!({:?})),", path.file_name().unwrap().to_str().unwrap(), path.to_str().unwrap()).unwrap();
    }
    code.push_str("];\n");
    fs::write(Path::new(&env::var("OUT_DIR").unwrap()).join("script.rs"), code).unwrap();
}
