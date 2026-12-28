use std::collections::HashMap;
use std::process::ExitCode;
use std::{env, fs, io};

use openttd_mcp::client::Client;
use openttd_mcp::config::{parse_env_file, Config};
use openttd_mcp::mcp;

const USAGE: &str = "\
openttd-mcp: an MCP server for OpenTTD, spoken over standard input and output

Usage: openttd-mcp [--env-file FILE]

  --env-file FILE   read settings from FILE; variables of the environment win
  --version         print the version
  --help            print this text";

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
    let mut vars = HashMap::new();
    let mut arguments = env::args().skip(1);
    while let Some(argument) = arguments.next() {
        let file = match argument.as_str() {
            "--version" => {
                println!("openttd-mcp {}", env!("CARGO_PKG_VERSION"));
                return Ok(());
            }
            "--help" | "-h" => {
                println!("{USAGE}");
                return Ok(());
            }
            "--env-file" => arguments.next().ok_or("--env-file needs a file name")?,
            other => other.strip_prefix("--env-file=").ok_or_else(|| format!("unknown argument {other:?}\n\n{USAGE}"))?.to_owned(),
        };
        let text = fs::read_to_string(&file).map_err(|error| format!("cannot read {file}: {error}"))?;
        vars.extend(parse_env_file(&text));
    }
    vars.extend(env::vars_os().filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?))));
    let config = Config::from_vars(&vars).map_err(|error| error.to_string())?;
    eprintln!("openttd-mcp {}: game at {config:?}", env!("CARGO_PKG_VERSION"));

    let client = Client::new(config);
    let served = mcp::serve(&client, io::stdin().lock(), io::stdout());
    client.shutdown();
    served.map_err(|error| format!("reading from the MCP client failed: {error}"))
}
