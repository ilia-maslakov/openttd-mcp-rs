//! Finds the game, installs the GameScript, and checks what an agent needs to connect.

use std::collections::hash_map::RandomState;
use std::collections::HashMap;
use std::fmt::Write as _;
use std::fs;
use std::hash::{BuildHasher, Hasher};
use std::io;
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::json;

use crate::client::Client;
use crate::config::Config;

include!(concat!(env!("OUT_DIR"), "/script.rs"));

const SCRIPT_FOLDER: &str = "openttd_directorate";
const DEFAULT_PORT: &str = "3977";

/// Where the game keeps its settings and its scripts. Often the same folder.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Folders {
    pub settings: PathBuf,
    pub data: PathBuf,
}

impl Folders {
    pub fn one(folder: impl Into<PathBuf>) -> Self {
        let folder = folder.into();
        Self { settings: folder.clone(), data: folder }
    }

    /// The first usual place that has the game's settings.
    pub fn find(var: impl Fn(&str) -> Option<String>) -> Option<Self> {
        let path = |key: &str| var(key).filter(|value| !value.is_empty()).map(PathBuf::from);
        let home = path("HOME").or_else(|| path("USERPROFILE"));
        let mut places = Vec::new();
        if let Some(settings) = path("XDG_CONFIG_HOME").or_else(|| Some(home.clone()?.join(".config"))) {
            if let Some(data) = path("XDG_DATA_HOME").or_else(|| Some(home.clone()?.join(".local/share"))) {
                places.push(Self { settings: settings.join("openttd"), data: data.join("openttd") });
            }
        }
        if let Some(home) = home {
            places.extend([home.join("Documents/OpenTTD"), home.join("OneDrive/Documents/OpenTTD"), home.join(".openttd")].map(Self::one));
        }
        places.into_iter().find(|place| place.settings.join("openttd.cfg").is_file())
    }

    /// The port and password from the game's own settings, under the names `Config` knows.
    pub fn connection(&self) -> HashMap<String, String> {
        let mut vars = HashMap::new();
        for file in ["openttd.cfg", "secrets.cfg"] {
            let text = fs::read_to_string(self.settings.join(file)).unwrap_or_default();
            for (key, name) in [("server_admin_port", "OPENTTD_ADMIN_PORT"), ("admin_password", "OPENTTD_ADMIN_PASSWORD")] {
                if let Some(value) = ini_get(&text, "network", key).filter(|value| !value.is_empty()) {
                    vars.insert(name.to_owned(), value);
                }
            }
        }
        vars
    }
}

fn ini_lines(text: &str) -> impl Iterator<Item = (usize, &str, &str)> {
    let mut section = "";
    text.lines().enumerate().map(move |(number, line)| {
        let line = line.trim();
        if let Some(name) = line.strip_prefix('[').and_then(|rest| rest.strip_suffix(']')) {
            section = name;
        }
        (number, section, line)
    })
}

fn ini_get(text: &str, section: &str, key: &str) -> Option<String> {
    ini_lines(text).filter(|(_, current, _)| *current == section).find_map(|(_, _, line)| {
        let (name, value) = line.split_once('=')?;
        let value = value.trim();
        (name.trim() == key).then(|| value.strip_prefix('"').and_then(|value| value.strip_suffix('"')).unwrap_or(value).to_owned())
    })
}

fn ini_set(text: &str, section: &str, key: &str, value: &str) -> String {
    let entry = format!("{key} = {value}");
    let mut lines: Vec<String> = text.lines().map(str::to_owned).collect();
    let found = ini_lines(text).find(|(_, current, line)| *current == section && line.split_once('=').is_some_and(|(name, _)| name.trim() == key)).map(|(number, _, _)| number);
    if let Some(number) = found {
        lines[number] = entry;
    } else if let Some(header) = lines.iter().position(|line| line.trim() == format!("[{section}]")) {
        lines.insert(header + 1, entry);
    } else {
        lines.extend([String::new(), format!("[{section}]"), entry]);
    }
    lines.join("\n") + "\n"
}

/// The person's settings, changed so that a second game can run beside the first, unseen.
pub(crate) fn copy_settings(text: &str, admin_port: u16, port: u16, password: &str) -> String {
    let (admin_port, port) = (admin_port.to_string(), port.to_string());
    let changes = [
        ("server_admin_port", admin_port.as_str()),
        ("server_port", &port),
        ("server_game_type", "local"),
        ("allow_insecure_admin_login", "true"),
        ("admin_password", password),
        ("min_active_clients", "0"),
        ("pause_on_join", "false"),
        ("autoclean_companies", "false"),
    ];
    let text = changes.iter().fold(text.to_owned(), |text, (key, value)| ini_set(&text, "network", key, value));
    ini_set(&text, "gui", "autosave_interval", "0")
}

pub(crate) fn free_port() -> io::Result<u16> {
    Ok(TcpListener::bind("127.0.0.1:0")?.local_addr()?.port())
}

#[derive(Debug, PartialEq, Eq)]
pub enum Installed {
    New,
    Updated,
    Unchanged,
}

/// Puts the GameScript into the game's folder. A folder of someone else is left alone.
pub fn install_script(data: &Path) -> Result<Installed, String> {
    let folder = data.join("game").join(SCRIPT_FOLDER);
    let fail = |error: io::Error| format!("cannot write to {}: {error}", folder.display());
    let known = folder.exists();
    if SCRIPT.iter().all(|(name, code)| fs::read_to_string(folder.join(name)).is_ok_and(|there| there == *code)) {
        return Ok(Installed::Unchanged);
    }
    if fs::symlink_metadata(&folder).is_ok_and(|meta| meta.is_symlink()) {
        return Err(format!("{} is a link to another version of the script; change or remove it yourself", folder.display()));
    }
    if known && !fs::read_to_string(folder.join("info.nut")).is_ok_and(|info| info.contains("DRCT")) {
        return Err(format!("{} holds something else; move it away first", folder.display()));
    }
    fs::create_dir_all(&folder).map_err(fail)?;
    for (name, code) in SCRIPT {
        fs::write(folder.join(name), code).map_err(fail)?;
    }
    Ok(if known { Installed::Updated } else { Installed::New })
}

/// What keeps an agent out, as the settings stand.
fn missing(folders: &Folders) -> Vec<&'static str> {
    let text = fs::read_to_string(folders.settings.join("openttd.cfg")).unwrap_or_default();
    let mut missing = Vec::new();
    if !folders.connection().contains_key("OPENTTD_ADMIN_PASSWORD") {
        missing.push("there is no admin password, so the admin port is closed");
    }
    if ini_get(&text, "network", "allow_insecure_admin_login").as_deref() != Some("true") {
        missing.push("allow_insecure_admin_login is off, so the game refuses the login");
    }
    missing
}

/// Turns the admin port on. Every changed file keeps a copy beside it.
fn configure(folders: &Folders) -> Result<Vec<String>, String> {
    let mut done = Vec::new();
    let mut change = |file: &str, entries: &[(&str, &str)]| -> Result<(), String> {
        let path = folders.settings.join(file);
        let old = match fs::read_to_string(&path) {
            Ok(text) => text,
            Err(error) if error.kind() == io::ErrorKind::NotFound => String::new(),
            Err(error) => return Err(format!("cannot read {}: {error}", path.display())),
        };
        let new = entries.iter().fold(old.clone(), |text, (key, value)| ini_set(&text, "network", key, value));
        if !old.is_empty() {
            let copy = folders.settings.join(format!("{file}.before-openttd-mcp"));
            fs::copy(&path, &copy).map_err(|error| format!("cannot copy {}: {error}", path.display()))?;
        }
        fs::write(&path, new).map_err(|error| format!("cannot write {}: {error}", path.display()))?;
        done.push(path.display().to_string());
        Ok(())
    };
    let connection = folders.connection();
    let port = connection.get("OPENTTD_ADMIN_PORT").map_or(DEFAULT_PORT, String::as_str);
    change("openttd.cfg", &[("allow_insecure_admin_login", "true"), ("server_admin_port", port)])?;
    if !connection.contains_key("OPENTTD_ADMIN_PASSWORD") {
        change("secrets.cfg", &[("admin_password", &format!("\"{}\"", random_password()))])?;
    }
    Ok(done)
}

/// The keys of a `RandomState` come from the operating system's random numbers.
pub(crate) fn random_password() -> String {
    let mut password = String::new();
    for part in 0..2 {
        let mut hasher = RandomState::new().build_hasher();
        hasher.write_u8(part);
        let _ = write!(password, "{:016x}", hasher.finish());
    }
    password
}

/// `openttd-mcp setup`: tells what it did and what is left to do.
pub fn run(folders: Option<Folders>, change_settings: bool, program: &str) -> Result<String, String> {
    let folders = folders.ok_or("cannot find the game's settings. Start OpenTTD once, or name the folder that has openttd.cfg with --game-dir")?;
    let mut text = String::new();
    let mut say = |line: String| text.push_str(&(line + "\n"));
    say(match install_script(&folders.data)? {
        Installed::New => format!("[done] The GameScript is in {}", folders.data.join("game").display()),
        Installed::Updated => "[done] The GameScript is up to date now. Load your saved game again to use it.".to_owned(),
        Installed::Unchanged => "[ok]   The GameScript is up to date.".to_owned(),
    });
    let problems = missing(&folders);
    if problems.is_empty() {
        say("[ok]   The admin port is on.".to_owned());
    } else if change_settings {
        for file in configure(&folders)? {
            say(format!("[done] Changed {file}"));
        }
        say("       The old settings are beside them, ending in .before-openttd-mcp.".to_owned());
    } else {
        for problem in &problems {
            say(format!("[todo] {problem}"));
        }
        say("       Close OpenTTD and run `openttd-mcp setup --configure` to fix this. The game writes its settings when it closes, so it has to be closed first.".to_owned());
    }
    say(format!(
        "\nIn the game: choose OpenTTD Directorate under Game Script Settings before a new game, then\nMultiplayer > Start server > New game or Load game. A game on your own computer is fine.\n\n\
         Then tell your agent about the server. It takes the port and password from the game's settings.\n\n\
         Claude Code:  claude mcp add -s user openttd -- {program:?}\n\
         Codex:        codex mcp add openttd -- {program:?}\n\
         Others:       {}\n\n\
         `openttd-mcp check` tells whether the game can be reached.",
        json!({ "mcpServers": { "openttd": { "command": program } } })
    ));
    Ok(text)
}

/// `openttd-mcp check`: tries the whole way to the GameScript.
pub fn check(mut config: Config) -> Result<String, String> {
    config.reconnect_attempts = 0;
    config.request_timeout = Duration::from_secs(8);
    let client = Client::new(config);
    let date = client.rcon("getdate").map_err(|error| error.to_string())?;
    let mut text = format!("[ok]   The game answers. {}\n", date.join(" "));
    let probe = client.request("execute", json!({ "command": "estimate_route", "company_id": 0, "params": {} }));
    let done = match probe {
        Ok(reply) if reply.payload["error"]["code"] == "unknown_command" => Err("the game runs an old version of the GameScript. Run `openttd-mcp setup`, then load your saved game again".to_owned()),
        Ok(_) => {
            text.push_str("[ok]   The GameScript answers. The agent can play.");
            Ok(())
        }
        Err(error) if error.code == "request_timeout" => {
            Err("the game answers, but the GameScript does not. Either the game is paused, or it was started without OpenTTD Directorate as its game script".to_owned())
        }
        Err(error) => Err(error.to_string()),
    };
    client.shutdown();
    done.map(|()| text.clone()).map_err(|problem| format!("{text}{problem}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Temp(PathBuf);

    impl Temp {
        fn new(name: &str) -> Self {
            let folder = std::env::temp_dir().join(format!("openttd-mcp-{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&folder);
            fs::create_dir_all(&folder).unwrap();
            Self(folder)
        }
    }

    impl Drop for Temp {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn settings_are_read_and_changed_in_their_section() {
        let text = "[misc]\nadmin_password = no\n[network]\nport = 1\nadmin_password = \"12 34\"\n[gui]\nx = 1\n";
        assert_eq!(ini_get(text, "network", "admin_password").unwrap(), "12 34");
        assert_eq!(ini_get(text, "gui", "port"), None);
        assert_eq!(ini_set(text, "network", "port", "2"), text.replace("port = 1", "port = 2"));
        assert_eq!(ini_set(text, "gui", "y", "3"), text.replace("[gui]\n", "[gui]\ny = 3\n"));
        assert_eq!(ini_get(&ini_set("", "network", "a", "b"), "network", "a").unwrap(), "b");
    }

    #[test]
    fn a_copy_gets_its_own_ports_and_keeps_the_rest() {
        let text = copy_settings("[network]\nserver_port = 3979\nserver_name = Mine\n[gui]\nautosave_interval = 10\n", 5000, 5001, "abc");
        let get = |section: &str, key: &str| ini_get(&text, section, key).unwrap_or_default();
        assert_eq!(["server_port", "server_admin_port", "server_name", "admin_password", "server_game_type"].map(|key| get("network", key)), ["5001", "5000", "Mine", "abc", "local"]);
        assert_eq!(get("gui", "autosave_interval"), "0");
    }

    #[test]
    fn the_script_is_installed_updated_and_left_alone() {
        let temp = Temp::new("install");
        assert_eq!(install_script(&temp.0), Ok(Installed::New));
        assert_eq!(install_script(&temp.0), Ok(Installed::Unchanged));
        let main = temp.0.join("game").join(SCRIPT_FOLDER).join("main.nut");
        fs::write(&main, "old").unwrap();
        assert_eq!(install_script(&temp.0), Ok(Installed::Updated));
        assert_ne!(fs::read_to_string(&main).unwrap(), "old");
        fs::write(main.with_file_name("info.nut"), "another script").unwrap();
        assert!(install_script(&temp.0).unwrap_err().contains("something else"));
    }

    #[test]
    fn setup_turns_the_admin_port_on_only_when_asked() {
        let temp = Temp::new("configure");
        let folders = Folders::one(&temp.0);
        let original = "[network]\nserver_admin_port = 4000\nallow_insecure_admin_login = false\n";
        fs::write(temp.0.join("openttd.cfg"), original).unwrap();
        fs::write(temp.0.join("secrets.cfg"), "[network]\nadmin_password = \n").unwrap();
        let text = run(Some(folders.clone()), false, "/x/openttd-mcp").unwrap();
        assert!(text.contains("no admin password") && text.contains("allow_insecure") && text.contains("codex mcp add"), "{text}");
        assert_eq!(fs::read_to_string(temp.0.join("openttd.cfg")).unwrap(), original);
        run(Some(folders.clone()), true, "x").unwrap();
        assert!(missing(&folders).is_empty());
        let connection = folders.connection();
        assert_eq!(connection["OPENTTD_ADMIN_PORT"], "4000");
        assert_eq!(connection["OPENTTD_ADMIN_PASSWORD"].len(), 32);
        assert_eq!(fs::read_to_string(temp.0.join("openttd.cfg.before-openttd-mcp")).unwrap(), original);
        run(Some(folders.clone()), true, "x").unwrap();
        assert_eq!(folders.connection(), connection, "the password stays");
    }

    #[test]
    fn the_game_is_found_in_the_usual_places() {
        let temp = Temp::new("find");
        let home = temp.0.to_str().unwrap().to_owned();
        let find = || Folders::find(|key| (key == "HOME").then(|| home.clone()));
        assert_eq!(find(), None);
        fs::create_dir_all(temp.0.join("Documents/OpenTTD")).unwrap();
        fs::write(temp.0.join("Documents/OpenTTD/openttd.cfg"), "").unwrap();
        assert_eq!(find(), Some(Folders::one(temp.0.join("Documents/OpenTTD"))));
        fs::create_dir_all(temp.0.join(".config/openttd")).unwrap();
        fs::write(temp.0.join(".config/openttd/openttd.cfg"), "").unwrap();
        assert_eq!(find().unwrap().data, temp.0.join(".local/share/openttd"));
    }
}
