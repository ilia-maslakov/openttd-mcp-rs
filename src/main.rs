use std::collections::HashMap;
use std::process::ExitCode;
use std::{env, fs, io};

use openttd_mcp::client::Client;
use openttd_mcp::config::{parse_env_file, Config};
use openttd_mcp::mcp;
use openttd_mcp::setup::{self, Folders};

const USAGE: &str = "\
openttd-mcp: an MCP server that lets an AI agent play OpenTTD

Usage:
  openttd-mcp                        serve an agent over standard input and output
  openttd-mcp setup [--configure]    install the GameScript and check the game's settings;
                                     --configure also turns the admin port on
  openttd-mcp check                  tell whether the running game can be reached

Options:
  --game-dir DIR    the folder with openttd.cfg, when it is not in the usual place
  --env-file FILE   read settings from FILE; variables of the environment win
  --version         print the version
  --help            print this text

The port and the password come from the game's own settings unless you set them.";

#[derive(Default)]
struct Options {
    command: Option<String>,
    configure: bool,
    folders: Option<Folders>,
    file_vars: HashMap<String, String>,
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("openttd-mcp: {message}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<(), String> {
    let mut options = Options::default();
    let mut arguments = env::args().skip(1);
    while let Some(argument) = arguments.next() {
        let (name, mut value) = match argument.split_once('=') {
            Some((name, value)) if name.starts_with("--") => (name.to_owned(), Some(value.to_owned())),
            _ => (argument, None),
        };
        let mut value = || value.take().or_else(|| arguments.next()).ok_or_else(|| format!("{name} needs a value"));
        match name.as_str() {
            "--version" | "-V" => return print(&format!("openttd-mcp {}", env!("CARGO_PKG_VERSION"))),
            "--help" | "-h" | "help" => return print(USAGE),
            "--configure" => options.configure = true,
            "--game-dir" => options.folders = Some(Folders::one(value()?)),
            "--env-file" => {
                let file = value()?;
                let text = fs::read_to_string(&file).map_err(|error| format!("cannot read {file}: {error}"))?;
                options.file_vars.extend(parse_env_file(&text));
            }
            "setup" | "check" if options.command.is_none() => options.command = Some(name),
            _ => return Err(format!("unknown argument {name:?}\n\n{USAGE}")),
        }
    }
    let folders = options.folders.or_else(|| Folders::find(|key| env::var(key).ok()));
    if options.command.as_deref() == Some("setup") {
        let program = env::current_exe().map_or_else(|_| "openttd-mcp".to_owned(), |path| path.display().to_string());
        return print(&setup::run(folders, options.configure, &program)?);
    }

    /* Later sources win. */
    let mut vars = folders.as_ref().map(Folders::connection).unwrap_or_default();
    vars.extend(options.file_vars);
    vars.extend(env::vars_os().filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?))).filter(|(_, value)| !value.is_empty()));
    let mut config = Config::from_vars(&vars).map_err(|error| error.to_string())?;
    config.folders = folders;
    if options.command.is_some() {
        return print(&setup::check(config)?);
    }
    eprintln!("openttd-mcp {}: game at {config:?}", env!("CARGO_PKG_VERSION"));

    let client = Client::new(config);
    let served = mcp::serve(&client, io::stdin().lock(), io::stdout());
    client.shutdown();
    served.map_err(|error| format!("reading from the MCP client failed: {error}"))
}

fn print(text: &str) -> Result<(), String> {
    println!("{text}");
    Ok(())
}
