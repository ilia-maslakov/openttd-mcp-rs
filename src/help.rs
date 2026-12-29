//! What an agent can look up without leaving the conversation. The texts are the ones in docs/.

const COMMANDS: &str = include_str!("../docs/commands.md");
const GUIDE: &str = include_str!("../docs/playing.md");

/// Sent when an agent connects.
pub const INSTRUCTIONS: &str = "\
This server runs a transport company in a live OpenTTD game, often one that a person is playing too.

Nearly everything goes through the tool `execute`, which takes one of 93 commands. Call `help` for the list, `help` with a command name for its params, and `help` with \"guide\" for how to play well. Read the guide before you build track or signals.

Rules that matter most:
- Look first: the status, list, and rank commands never change the game.
- Where a command takes dry_run, try it with true, then act with false. Without it most commands only check.
- Before you change busy track, run the commands with `try_on_copy` and see whether the trains still get through.
- Give each purchase a new launch_id. Repeating one never buys twice.
- Do not remove or sell what you did not build unless the person asks.
- `ok: false` comes with an error code and detail. Read them before you try again.";

struct Section<'a> {
    title: &'a str,
    /// Paragraphs that hold for all commands of the section.
    notes: Vec<&'a str>,
    commands: Vec<Command<'a>>,
}

struct Command<'a> {
    name: &'a str,
    params: &'a str,
    text: &'a str,
}

fn sections() -> Vec<Section<'static>> {
    let mut sections = Vec::new();
    for part in COMMANDS.split("\n## ").skip(1) {
        let (title, body) = part.split_once('\n').unwrap_or((part, ""));
        let mut section = Section { title, notes: Vec::new(), commands: Vec::new() };
        for line in body.lines().filter(|line| !line.trim().is_empty()) {
            match line.strip_prefix("- `").and_then(|rest| rest.split_once('`')) {
                Some((name, rest)) => {
                    let (params, text) = rest.split_once(": ").unwrap_or((rest, ""));
                    section.commands.push(Command { name, params: params.trim().trim_matches('`'), text });
                }
                None => section.notes.push(line),
            }
        }
        sections.push(section);
    }
    sections
}

pub fn command_names() -> Vec<&'static str> {
    sections().into_iter().flat_map(|section| section.commands).map(|command| command.name).collect()
}

/// The answer to `help`: the list, one command, or the guide. None for an unknown topic.
pub fn answer(topic: Option<&str>) -> Option<String> {
    let Some(topic) = topic.map(str::trim).filter(|topic| !topic.is_empty()) else {
        return Some(list());
    };
    if topic == "guide" {
        return Some(GUIDE.to_owned());
    }
    for section in sections() {
        if let Some(command) = section.commands.iter().find(|command| command.name == topic) {
            let mut text = format!("{} {}\n\n{}", command.name, command.params, capital(command.text));
            for note in &section.notes {
                text.push_str("\n\n");
                text.push_str(note);
            }
            return Some(text);
        }
    }
    None
}

fn list() -> String {
    let mut text = String::from("Commands for the tool `execute`. `?` marks an optional param. `help` with a command name tells the rest; `help` with \"guide\" tells how to play well.\n");
    for section in sections() {
        text.push_str(&format!("\n{}\n", section.title));
        for command in &section.commands {
            text.push_str(&format!("  {} {}: {}\n", command.name, command.params, first_sentence(command.text)));
        }
    }
    text
}

/// Names that look like the wrong one, best first. A rare word such as "signal" says more
/// about what was meant than a common one such as "build".
pub fn similar(wrong: &str) -> Vec<&'static str> {
    let wrong = wrong.to_lowercase();
    let names = command_names();
    let score = |name: &str| -> usize {
        let shared = name.split('_').filter(|word| wrong.split('_').any(|asked| asked == *word));
        shared.map(|word| 1000 / names.iter().filter(|other| other.split('_').any(|part| part == word)).count()).sum()
    };
    let mut found: Vec<_> = names.iter().map(|name| (score(name), *name)).filter(|(score, _)| *score > 0).collect();
    found.sort_by_key(|(score, _)| std::cmp::Reverse(*score));
    found.into_iter().take(5).map(|(_, name)| name).collect()
}

fn first_sentence(text: &str) -> &str {
    text.find(". ").map_or(text, |end| &text[..end]).trim_end_matches('.')
}

fn capital(text: &str) -> String {
    let mut chars = text.chars();
    chars.next().map_or_else(String::new, |first| first.to_uppercase().chain(chars).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_list_names_every_command_once() {
        let names = command_names();
        let text = answer(None).unwrap();
        assert!(names.len() >= 93);
        for name in &names {
            assert_eq!(text.matches(&format!("\n  {name} ")).count(), 1, "{name}");
        }
        assert!(text.len() < 16_000, "{} bytes are a lot to read at once", text.len());
    }

    #[test]
    fn one_command_comes_with_the_notes_of_its_section() {
        let text = answer(Some("lay_track")).unwrap();
        assert!(text.starts_with("lay_track { x, y, steps,") && text.contains("dry_run") && text.contains("maglev"), "{text}");
        assert!(answer(Some("list_airports")).unwrap().starts_with("list_airports (no params)"));
        assert!(answer(Some("guide")).unwrap().contains("one-way"));
        assert!(answer(Some("nope")).is_none());
        assert_eq!(answer(Some(" ")), answer(None));
    }

    #[test]
    fn a_near_miss_gets_suggestions() {
        assert!(similar("launch_bus_trucks").contains(&"launch_trucks"));
        assert_eq!(similar("build_signal")[0], "place_signal");
        assert!(similar("xyz").is_empty());
    }
}
