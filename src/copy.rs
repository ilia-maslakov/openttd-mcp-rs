//! Tries commands on a copy of the running game: saves it, loads the save in a second, hidden
//! game, runs the commands there, and tells how the trains get on.

use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};
use std::{env, fs, thread};

use serde_json::{json, Value};

use crate::client::Client;
use crate::config::Config;
use crate::error::{Error, Result};
use crate::setup::{self, Folders};

const START_LIMIT: Duration = Duration::from_secs(60);
const SAVE_LIMIT: Duration = Duration::from_secs(30);
const SAMPLE_EVERY: Duration = Duration::from_secs(4);

static COPIES: AtomicU32 = AtomicU32::new(0);

/// A file or folder of ours that goes away with the value.
struct Temporary(PathBuf);

impl Drop for Temporary {
    fn drop(&mut self) {
        let _ = if self.0.is_dir() { fs::remove_dir_all(&self.0) } else { fs::remove_file(&self.0) };
    }
}

/// Fields are dropped in this order: the program has to end before its folder goes.
struct Copy {
    process: Running,
    client: Client,
    folder: Temporary,
}

struct Running(Child);

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn fail(message: impl Into<String>) -> Error {
    Error::new("copy_failed", message)
}

/// The OpenTTD program: the one in the settings, or the one on the search path.
fn program(config: &Config) -> Result<PathBuf> {
    let name = if cfg!(windows) { "openttd.exe" } else { "openttd" };
    let found = match &config.program {
        Some(path) => Some(path.clone()),
        None => env::var_os("PATH").and_then(|path| env::split_paths(&path).map(|folder| folder.join(name)).find(|file| file.is_file())),
    };
    let found = found.ok_or_else(|| Error::new("program_unknown", "Set OPENTTD_BIN to the path of the OpenTTD program, so that a copy of the game can run"))?;
    found.canonicalize().map_err(|error| Error::new("program_unknown", format!("OPENTTD_BIN: cannot find {}: {error}", found.display())))
}

/// Has the game save itself and waits until the file is complete.
fn save(client: &Client, folders: &Folders, program: &Path) -> Result<Temporary> {
    let name = format!("openttd-mcp-copy-{}-{}", std::process::id(), COPIES.fetch_add(1, Ordering::Relaxed));
    let places: Vec<PathBuf> = [Some(folders.data.as_path()), Some(folders.settings.as_path()), program.parent()]
        .into_iter()
        .flatten()
        .map(|folder| folder.join("save").join(format!("{name}.sav")))
        .collect();
    let lines = client.rcon(&format!("save {name}"))?;
    let started = Instant::now();
    let mut last = 0;
    let mut steady = 0;
    while started.elapsed() < SAVE_LIMIT {
        if let Some(file) = places.iter().find(|file| file.is_file()) {
            let size = fs::metadata(file).map_or(0, |meta| meta.len());
            steady = if size > 0 && size == last { steady + 1 } else { 0 };
            last = size;
            if steady == 5 {
                return Ok(Temporary(file.clone()));
            }
        }
        thread::sleep(Duration::from_millis(200));
    }
    for file in &places {
        let _ = fs::remove_file(file);
    }
    Err(fail(format!("The game's save did not appear in {}; it answered {lines:?}. The game has to run on this computer", places[0].parent().unwrap_or(&places[0]).display())))
}

impl Copy {
    fn start(config: &Config, folders: &Folders, program: &Path, saved: &Path) -> Result<Self> {
        let number = COPIES.fetch_add(1, Ordering::Relaxed);
        let folder = Temporary(env::temp_dir().join(format!("openttd-mcp-copy-{}-{number}", std::process::id())));
        let failed = |error: std::io::Error| fail(format!("Cannot prepare {}: {error}", folder.0.display()));
        fs::create_dir_all(&folder.0).map_err(failed)?;
        let port = setup::free_port().map_err(failed)?;
        let password = setup::random_password();
        let settings = fs::read_to_string(folders.settings.join("openttd.cfg")).unwrap_or_default();
        fs::write(folder.0.join("openttd.cfg"), setup::copy_settings(&settings, port, setup::free_port().map_err(failed)?, &password)).map_err(failed)?;
        /* The game keeps passwords in a file of their own. The person's one is not needed. */
        fs::write(folder.0.join("secrets.cfg"), format!("[network]\nadmin_password = {password}\n")).map_err(failed)?;
        let game = folder.0.join("game.sav");
        fs::copy(saved, &game).map_err(failed)?;
        setup::install_script(&folder.0).map_err(fail)?;
        let log = fs::File::create(folder.0.join("log")).map_err(failed)?;
        let process = Command::new(program)
            .current_dir(program.parent().unwrap_or(Path::new(".")))
            .args(["-D", "-x", "-d", "script=4", "-c"])
            .arg(folder.0.join("openttd.cfg"))
            .arg("-g")
            .arg(&game)
            .stdin(Stdio::null())
            .stdout(log.try_clone().map_err(failed)?)
            .stderr(log)
            .spawn()
            .map_err(|error| fail(format!("Cannot start {}: {error}", program.display())))?;
        let client = Client::new(Config { host: "127.0.0.1".to_owned(), port, password, reconnect_attempts: 0, ..config.clone() });
        let mut copy = Self { process: Running(process), client, folder };
        copy.wait_until_ready()?;
        Ok(copy)
    }

    fn wait_until_ready(&mut self) -> Result<()> {
        let started = Instant::now();
        loop {
            let error = match self.client.rcon("unpause").and_then(|_| self.client.request("observe", json!({ "scope": "map", "limit": 1 }))) {
                Ok(_) => return Ok(()),
                Err(error) => error,
            };
            let ended = self.process.0.try_wait().ok().flatten();
            if ended.is_some() || started.elapsed() > START_LIMIT {
                let log = String::from_utf8_lossy(&fs::read(self.folder.0.join("log")).unwrap_or_default()).into_owned();
                let lines: Vec<&str> = log.lines().collect();
                return Err(fail(format!("The copy did not start: {error}. Its last words: {}", lines[lines.len().saturating_sub(5)..].join(" | "))));
            }
            thread::sleep(Duration::from_millis(300));
        }
    }

    /// Runs commands until one is refused, since the later ones often build on it.
    fn run(&self, company: &Value, commands: &Value) -> (Vec<Value>, bool) {
        let mut results = Vec::new();
        for entry in commands.as_array().into_iter().flatten() {
            let request = json!({ "command": entry["command"], "company_id": company, "params": entry["params"] });
            let mut result = match self.client.request("execute", request) {
                Ok(reply) => reply.payload,
                Err(error) => json!({ "ok": false, "error": { "code": error.code, "detail": error.message } }),
            };
            if let Some(fields) = result.as_object_mut() {
                fields.retain(|key, value| key != "protocol" && key != "request_id" && !value.is_null());
                fields.insert("command".to_owned(), entry["command"].clone());
            }
            let ok = result["ok"] == true;
            results.push(result);
            if !ok {
                return (results, false);
            }
        }
        (results, true)
    }

    fn date(&self) -> Value {
        self.client.rcon("getdate").ok().and_then(|lines| Some(lines.first()?.trim_start_matches("Date:").trim().to_owned())).map_or(Value::Null, Value::from)
    }

    /// Lets the game run and counts, every few seconds, the trains that move.
    fn watch(&self, company: &Value, time: Duration) -> Value {
        let started = Instant::now();
        let from = self.date();
        let (mut trains, mut moving, mut waiting) = (0, 0, 0);
        let mut last = Value::Null;
        loop {
            let request = json!({ "command": "find_blocked_trains", "company_id": company, "params": {} });
            if let Ok(reply) = self.client.request("execute", request) {
                last = reply.payload["payload"].clone();
                trains += last["trains"].as_u64().unwrap_or(0);
                moving += last["moving"].as_u64().unwrap_or(0);
                waiting += last["waiting"].as_u64().unwrap_or(0);
            }
            let left = time.saturating_sub(started.elapsed());
            if left.is_zero() {
                break;
            }
            thread::sleep(left.min(SAMPLE_EVERY));
        }
        let percent = |part: u64| if trains == 0 { Value::Null } else { Value::from(part * 100 / trains) };
        json!({
            "from": from,
            "to": self.date(),
            "trains": last["trains"],
            "moving_percent": percent(moving),
            "waiting_percent": percent(waiting),
            "deadlock_at_the_end": last["deadlock"],
            "caught": last["caught"],
        })
    }
}

/// The answer of the tool `try_on_copy`, and whether every command went through.
pub fn try_on_copy(client: &Client, input: &Value) -> Result<(bool, Value)> {
    let config = client.config();
    let program = program(config)?;
    let folders = config.folders.as_ref().ok_or_else(|| fail("The game's settings are not in a usual place; start this server with --game-dir"))?;
    let saved = save(client, folders, &program)?;
    let company = &input["company_id"];
    let time = Duration::from_secs(input["seconds"].as_u64().unwrap_or(0));

    let tried = || -> Result<(bool, Value)> {
        let copy = Copy::start(config, folders, &program, &saved.0)?;
        let (results, done) = copy.run(company, &input["commands"]);
        let mut answer = json!({ "results": results, "all_done": done });
        if !done {
            return Ok((false, answer));
        }
        answer["traffic"] = copy.watch(company, time);
        let (after, fine) = copy.run(company, &input["after"]);
        if !after.is_empty() {
            answer["after"] = Value::from(after);
        }
        Ok((fine, answer))
    };
    let untouched = || -> Result<Value> { Ok(Copy::start(config, folders, &program, &saved.0)?.watch(company, time)) };

    if input["compare"] != true {
        return tried();
    }
    /* Both run at the same time, so that neither gets more of the computer. */
    thread::scope(|scope| {
        let other = scope.spawn(untouched);
        let outcome = tried();
        let other = other.join().map_err(|_| fail("The second copy broke down"))?;
        let (fine, mut answer) = outcome?;
        answer["traffic_without"] = other?;
        Ok((fine, answer))
    })
}
