//! Checks of the GameScript that need no game. `tests/engine.rs` runs it for real.

use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

fn scripts() -> Vec<(String, String)> {
    let mut files: Vec<_> = fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("game/openttd_directorate"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|extension| extension == "nut"))
        .map(|path| (path.file_name().unwrap().to_str().unwrap().to_owned(), fs::read_to_string(&path).unwrap()))
        .collect();
    files.sort();
    files
}

fn script(name: &str) -> String {
    scripts().into_iter().find(|(file, _)| file == name).unwrap().1
}

/// The code without comments and without the insides of strings.
fn bare(source: &str) -> String {
    let mut out = String::new();
    let mut rest = source;
    while let Some(c) = rest.chars().next() {
        if rest.starts_with("/*") {
            rest = &rest[rest.find("*/").map_or(rest.len(), |end| end + 2)..];
        } else if rest.starts_with("//") {
            rest = &rest[rest.find('\n').unwrap_or(rest.len())..];
        } else if c == '"' {
            let bytes = rest.as_bytes();
            let mut end = 1;
            while end < bytes.len() && bytes[end] != b'"' {
                end += if bytes[end] == b'\\' { 2 } else { 1 };
            }
            out.push_str("\"\"");
            rest = &rest[(end + 1).min(rest.len())..];
        } else {
            out.push(c);
            rest = &rest[c.len_utf8()..];
        }
    }
    out
}

fn words(text: &str) -> impl Iterator<Item = &str> {
    text.split(|c: char| !c.is_ascii_alphanumeric() && c != '_').filter(|word| !word.is_empty())
}

/// All command names the bridge knows.
pub fn commands() -> BTreeSet<String> {
    let bridge = script("bridge.nut");
    let mut names: BTreeSet<_> = bridge.split("payload.command == \"").skip(1).map(|rest| rest.split('"').next().unwrap().to_owned()).collect();
    let table = bridge.split("local fleet_commands = {").nth(1).unwrap().split('}').next().unwrap();
    names.extend(table.lines().filter_map(|line| line.split_once('=')).map(|(name, _)| name.trim().to_owned()));
    names
}

#[test]
fn main_loads_every_file_once() {
    let main = script("main.nut");
    for (file, _) in scripts() {
        let expected = usize::from(file != "main.nut" && file != "info.nut");
        assert!(main.matches(&format!("require(\"{file}\")")).count() >= expected, "{file}");
    }
}

#[test]
fn every_function_that_is_called_exists_once() {
    let all: String = scripts().iter().map(|(_, source)| bare(source)).collect();
    let mut defined = BTreeSet::new();
    for rest in all.split("function D4_").skip(1) {
        let name = format!("D4_{}", words(rest).next().unwrap());
        assert!(defined.insert(name.clone()), "{name} is defined twice");
    }
    for rest in all.split("D4_").skip(1) {
        let name = words(rest).next().unwrap();
        if rest[name.len()..].starts_with('(') && !name.chars().all(|c| c.is_ascii_uppercase() || c == '_') {
            let name = format!("D4_{name}");
            assert!(defined.contains(&name) || all.contains(&format!("class {name}")), "{name} is called but not defined");
        }
    }
}

#[test]
fn help_knows_exactly_the_commands_of_the_script() {
    let helped: BTreeSet<String> = openttd_mcp::help::command_names().into_iter().map(str::to_owned).collect();
    assert_eq!(helped, commands());
}

/// A param that no script mentions is a mistake in docs/commands.md.
#[test]
fn documented_params_exist() {
    let code: String = scripts().into_iter().map(|(_, source)| source).collect();
    for name in commands() {
        let text = openttd_mcp::help::answer(Some(&name)).unwrap();
        let params = text.lines().next().unwrap().split_once('{').map_or("", |(_, rest)| rest.split('}').next().unwrap());
        for param in words(params) {
            assert!(code.contains(&format!("\"{param}\"")) || code.contains(&format!("params.{param}")) || code.contains(&format!("{param} = \"")), "{name}: {param}");
        }
    }
}

/// Each of these once kept the script from loading, or made it run for ever.
#[test]
fn the_scripts_keep_clear_of_traps_in_the_language() {
    for (file, source) in scripts() {
        let code = bare(&source);
        assert!(!code.contains("<=>"), "{file}: this Squirrel has no three-way comparison");
        for reserved in ["parent", "clone", "delete", "delegate", "resume", "yield"] {
            assert!(!code.contains(&format!("local {reserved} ")), "{file}: {reserved} is a reserved word");
        }
        for line in code.lines().filter(|line| line.contains(" in ") && line.contains(" ? ")) {
            /* "a = b in c ? d : e" assigns first and tests afterwards. */
            let step = line.rsplit(';').next().unwrap().trim();
            let trap = step.split_once(" = ").is_some_and(|(name, value)| value.starts_with(&format!("{name} in ")));
            assert!(!trap, "{file}: put the condition in parentheses: {step}");
        }
        assert!(file == "main.nut" || !code.contains("while (true)"), "{file}: loops need a limit");
    }
}

#[test]
fn reports_never_change_the_game() {
    for file in ["fleet_report.nut", "route_finder.nut", "subsidies.nut", "map_report.nut"] {
        let code = bare(&script(file));
        for change in ["Build", "Remove", "Sell", "Clone", "StartStop", "Send", "Demolish", "SetLoan", "Append", "SkipTo"] {
            assert!(!code.contains(&format!(".{change}")), "{file}: {change}");
        }
    }
}
