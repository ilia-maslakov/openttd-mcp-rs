//! Loads the GameScript into a real game. Run it with the path of the OpenTTD program:
//!
//!     OPENTTD_BIN=/path/to/openttd cargo test --test engine -- --ignored

use std::fs;
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use openttd_mcp::client::Client;
use openttd_mcp::config::Config;
use openttd_mcp::setup::Folders;
use openttd_mcp::tools;
use serde_json::json;

const PASSWORD: &str = "engine-test";

struct Game {
    process: Child,
    folder: PathBuf,
    port: u16,
}

impl Drop for Game {
    fn drop(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
        let _ = fs::remove_dir_all(&self.folder);
    }
}

fn free_port() -> u16 {
    TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
}

fn start() -> Game {
    let program = PathBuf::from(std::env::var("OPENTTD_BIN").expect("OPENTTD_BIN names the OpenTTD program")).canonicalize().unwrap();
    let port = free_port();
    let folder = std::env::temp_dir().join(format!("openttd-mcp-engine-{}-{port}", std::process::id()));
    let target = folder.join("game/openttd_directorate");
    fs::create_dir_all(&target).unwrap();
    for entry in fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("game/openttd_directorate")).unwrap() {
        let path = entry.unwrap().path();
        fs::copy(&path, target.join(path.file_name().unwrap())).unwrap();
    }
    let settings = format!(
        "[misc]\nautosave_on_exit = false\n\n[network]\nserver_port = {}\nserver_admin_port = {port}\nserver_game_type = local\nmin_active_clients = 0\nallow_insecure_admin_login = true\nadmin_password = {PASSWORD}\n\n\
         [game_creation]\nmap_x = 7\nmap_y = 7\ngeneration_seed = 42\nstarting_year = 1990\n\n[difficulty]\nmax_no_competitors = 0\n\n[game_scripts]\n\"OpenTTD Directorate\" = 4\n",
        free_port()
    );
    fs::write(folder.join("openttd.cfg"), settings).unwrap();
    let log = fs::File::create(folder.join("log")).unwrap();
    let process = Command::new(&program)
        .current_dir(program.parent().unwrap())
        .args(["-D", "-x", "-g", "-G", "42", "-d", "script=4", "-c"])
        .arg(folder.join("openttd.cfg"))
        .stdin(Stdio::null())
        .stdout(log.try_clone().unwrap())
        .stderr(log)
        .spawn()
        .unwrap();
    Game { process, folder, port }
}

impl Game {
    fn client(&self, password: &str) -> Client {
        let vars = [
            ("OPENTTD_ADMIN_PORT", self.port.to_string()),
            ("OPENTTD_ADMIN_PASSWORD", password.to_owned()),
            ("OPENTTD_RECONNECT", "false".to_owned()),
            ("OPENTTD_REQUEST_TIMEOUT_MS", "10000".to_owned()),
        ];
        let mut config = Config::from_vars(&vars.into_iter().map(|(key, value)| (key.to_owned(), value)).collect()).unwrap();
        config.program = std::env::var_os("OPENTTD_BIN").map(PathBuf::from);
        config.folders = Some(Folders::one(&self.folder));
        Client::new(config)
    }

    fn log(&self) -> String {
        String::from_utf8_lossy(&fs::read(self.folder.join("log")).unwrap_or_default()).into_owned()
    }

    fn wait_until_ready(&self, client: &Client) {
        let started = Instant::now();
        while let Err(error) = client.request("observe", json!({ "scope": "map", "limit": 1 })) {
            let log = self.log();
            assert!(!log.contains("Your script made an error"), "{log}");
            assert!(started.elapsed() < Duration::from_secs(40), "{error}\n{log}");
            thread::sleep(Duration::from_millis(300));
        }
    }
}

fn commands() -> Vec<String> {
    let bridge = fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("game/openttd_directorate/bridge.nut")).unwrap();
    let mut names: Vec<_> = bridge.split("payload.command == \"").skip(1).map(|rest| rest.split('"').next().unwrap().to_owned()).collect();
    let table = bridge.split("local fleet_commands = {").nth(1).unwrap().split('}').next().unwrap();
    names.extend(table.lines().filter_map(|line| line.split_once('=')).map(|(name, _)| name.trim().to_owned()));
    names.sort();
    names.dedup();
    names
}

#[test]
#[ignore = "needs OPENTTD_BIN"]
fn the_game_loads_the_script_and_every_command_answers() {
    let game = start();
    let client = game.client(PASSWORD);
    game.wait_until_ready(&client);

    let error = game.client("wrong").rcon("getdate").unwrap_err();
    assert!(error.message.contains("password"), "{error}");
    assert!(client.rcon("getdate").unwrap()[0].contains("Date"));
    /* The game hangs up on a chat packet it does not understand. */
    client.chat("Hello from Осло").unwrap();
    assert!(client.rcon("getdate").is_ok());
    thread::sleep(Duration::from_millis(500));
    assert!(game.log().contains("Hello from Осло"), "{}", game.log());

    let names = commands();
    assert!(names.len() >= 93, "{}", names.len());
    for name in &names {
        let reply = client.request("execute", json!({ "command": name, "company_id": 0, "params": {} })).unwrap_or_else(|error| panic!("{name}: {error}\n{}", game.log()));
        assert!(reply.payload["ok"].is_boolean(), "{name}: {}", reply.payload);
        assert_ne!(reply.payload["error"]["code"], "unknown_command", "{name}");
    }
    let reply = client.request("execute", json!({ "command": "find_no_such_thing", "company_id": 0, "params": {} })).unwrap();
    assert_eq!(reply.payload["error"]["code"], "unknown_command");
    let log = game.log();
    assert!(!log.contains("Your script made an error"), "{log}");

    let call = |commands: serde_json::Value| tools::call(&client, "try_on_copy", json!({ "company_id": 0, "commands": commands, "seconds": 0 }));
    let outcome = call(json!([])).unwrap();
    assert!(!outcome.is_error && outcome.text.contains("\"all_done\":true") && outcome.text.contains("moving_percent"), "{}", outcome.text);
    let outcome = call(json!([{ "command": "find_no_such_thing" }, { "command": "list_docks" }])).unwrap();
    assert!(outcome.is_error && outcome.text.contains("unknown_command") && !outcome.text.contains("list_docks"), "{}", outcome.text);
    let left = fs::read_dir(game.folder.join("save")).unwrap().filter(|entry| entry.as_ref().unwrap().file_name().to_string_lossy().starts_with("openttd-mcp-copy")).count();
    assert_eq!(left, 0);
}
