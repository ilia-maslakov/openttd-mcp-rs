//! Settings come from the environment, from a file given with `--env-file`, or, for the port
//! and the password, from the settings of the game itself.

use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Duration;

use crate::error::{Error, Result};
use crate::setup::Folders;

#[derive(Clone)]
pub struct Config {
    pub host: String,
    pub port: u16,
    pub password: String,
    pub name: String,
    pub version: String,
    pub request_timeout: Duration,
    pub connect_timeout: Duration,
    /// Zero turns the health pings off.
    pub ping_interval: Duration,
    pub max_packet: usize,
    pub max_response_bytes: usize,
    pub max_response_chunks: usize,
    pub max_pending: usize,
    /// Zero turns reconnecting in the background off. A request always tries to connect.
    pub reconnect_attempts: u32,
    pub reconnect_initial: Duration,
    pub reconnect_max: Duration,
    /// The OpenTTD program and the folders of the running game, for trying things on a copy.
    pub program: Option<PathBuf>,
    pub folders: Option<Folders>,
}

/// The password never shows up in logs.
impl std::fmt::Debug for Config {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}:{} as {:?}, password {}", self.host, self.port, self.name, if self.password.is_empty() { "not set" } else { "set" })
    }
}

impl Config {
    pub fn from_vars(vars: &HashMap<String, String>) -> Result<Self> {
        let text = |key: &str, fallback: &str| match vars.get(key) {
            Some(value) if !value.is_empty() => value.clone(),
            _ => fallback.to_owned(),
        };
        let number = |key: &str, fallback: u64, min: u64, max: u64| -> Result<u64> {
            let value = text(key, &fallback.to_string());
            match value.parse::<u64>() {
                Ok(parsed) if (min..=max).contains(&parsed) => Ok(parsed),
                _ => Err(Error::new("invalid_setting", format!("{key} must be a whole number from {min} to {max}, not {value:?}"))),
            }
        };
        let millis = |key: &str, fallback, min, max| number(key, fallback, min, max).map(Duration::from_millis);

        let transport = text("MCP_TRANSPORT", "stdio");
        if transport != "stdio" {
            return Err(Error::new("invalid_setting", format!("MCP_TRANSPORT {transport:?} is not supported, only \"stdio\" is")));
        }
        let reconnect = match text("OPENTTD_RECONNECT", "true").as_str() {
            "true" => true,
            "false" => false,
            other => return Err(Error::new("invalid_setting", format!("OPENTTD_RECONNECT must be true or false, not {other:?}"))),
        };
        let ping = number("OPENTTD_PING_INTERVAL_MS", 30_000, 0, 300_000)?;
        if (1..1000).contains(&ping) {
            return Err(Error::new("invalid_setting", "OPENTTD_PING_INTERVAL_MS must be 0 or at least 1000"));
        }
        let attempts = number("OPENTTD_RECONNECT_MAX_ATTEMPTS", 5, 0, 100)? as u32;
        Ok(Self {
            host: text("OPENTTD_ADMIN_HOST", "127.0.0.1"),
            port: number("OPENTTD_ADMIN_PORT", 3977, 1, 65535)? as u16,
            password: text("OPENTTD_ADMIN_PASSWORD", ""),
            name: text("OPENTTD_ADMIN_NAME", "openttd-mcp-rs"),
            version: text("OPENTTD_ADMIN_VERSION", env!("CARGO_PKG_VERSION")),
            request_timeout: millis("OPENTTD_REQUEST_TIMEOUT_MS", 50_000, 100, 600_000)?,
            connect_timeout: millis("OPENTTD_CONNECT_TIMEOUT_MS", 10_000, 100, 120_000)?,
            ping_interval: Duration::from_millis(ping),
            max_packet: number("OPENTTD_MAX_PACKET_BYTES", 1460, 128, 32_767)? as usize,
            max_response_bytes: number("OPENTTD_MAX_RESPONSE_BYTES", 1 << 20, 128, 16 << 20)? as usize,
            max_response_chunks: number("OPENTTD_MAX_RESPONSE_CHUNKS", 256, 1, 1024)? as usize,
            max_pending: number("OPENTTD_MAX_PENDING_REQUESTS", 32, 1, 256)? as usize,
            reconnect_attempts: if reconnect { attempts } else { 0 },
            reconnect_initial: millis("OPENTTD_RECONNECT_INITIAL_DELAY_MS", 500, 10, 60_000)?,
            reconnect_max: millis("OPENTTD_RECONNECT_MAX_DELAY_MS", 10_000, 10, 300_000)?,
            program: vars.get("OPENTTD_BIN").filter(|value| !value.is_empty()).map(PathBuf::from),
            folders: None,
        })
    }
}

/// Reads `KEY=value` lines. Quotes around a value are taken off, `#` starts a comment line.
pub fn parse_env_file(text: &str) -> HashMap<String, String> {
    let mut vars = HashMap::new();
    for line in text.lines() {
        let line = line.trim();
        let line = line.strip_prefix("export ").unwrap_or(line);
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some((key, value)) = line.split_once('=') {
            let value = value.trim();
            let quoted = value.len() >= 2 && (value.starts_with('"') && value.ends_with('"') || value.starts_with('\'') && value.ends_with('\''));
            let value = if quoted { &value[1..value.len() - 1] } else { value };
            vars.insert(key.trim().to_owned(), value.to_owned());
        }
    }
    vars
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(text: &str) -> Result<Config> {
        Config::from_vars(&parse_env_file(text))
    }

    #[test]
    fn defaults_and_overrides() {
        let config = config("# game\nOPENTTD_ADMIN_PORT=4000\nexport OPENTTD_ADMIN_NAME=\"My agent\"\nOPENTTD_ADMIN_HOST=\n").unwrap();
        assert_eq!((config.host.as_str(), config.port, config.name.as_str()), ("127.0.0.1", 4000, "My agent"));
        assert_eq!(config.request_timeout, Duration::from_secs(50));
    }

    #[test]
    fn wrong_values_name_the_setting() {
        for bad in ["OPENTTD_ADMIN_PORT=0", "OPENTTD_ADMIN_PORT=x", "OPENTTD_PING_INTERVAL_MS=5", "OPENTTD_RECONNECT=maybe", "MCP_TRANSPORT=http"] {
            let key = bad.split('=').next().unwrap();
            assert!(config(bad).unwrap_err().message.contains(key), "{bad}");
        }
    }

    #[test]
    fn the_password_is_not_printed() {
        let shown = format!("{:?}", config("OPENTTD_ADMIN_PASSWORD=hunter2").unwrap());
        assert!(!shown.contains("hunter2") && shown.contains("password set"));
    }
}
