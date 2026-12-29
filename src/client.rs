//! The connection to the game. One thread reads the socket; callers wait for their answers.
//!
//! The connection opens with the first request and opens again after a loss, both on the next
//! request and, for a few attempts, in the background.

use std::collections::{BTreeMap, HashMap};
use std::io::{ErrorKind, Read, Write};
use std::net::{Shutdown, TcpStream, ToSocketAddrs};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use crate::codec::{packet, Decoder, Packet, Reader, Writer};
use crate::config::Config;
use crate::error::{Error, Result};

const UPDATE_GAMESCRIPT: u16 = 9;
const FREQUENCY_AUTOMATIC: u16 = 1 << 6;
const ACTION_CHAT: u8 = 3;
const CHAT_BROADCAST: u8 = 0;

/// An answer of the GameScript, put together from its chunks.
#[derive(Debug)]
pub struct Reply {
    pub correlation_id: String,
    pub payload: Value,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    Closed,
    Connecting,
    Active,
    /// The server is going down: no new connection may start.
    Ended,
}

#[derive(Default)]
struct ScriptCall {
    chunks: BTreeMap<u64, String>,
    expected: Option<u64>,
    bytes: usize,
    done: Option<Result<Value>>,
}

struct RconCall {
    command: String,
    lines: Vec<String>,
    bytes: usize,
    done: Option<Result<Vec<String>>>,
}

struct State {
    phase: Phase,
    /// Counts connections, so that a thread can tell whether it still serves the current one.
    generation: u64,
    stream: Option<TcpStream>,
    failure: Option<Error>,
    reconnects: u32,
    sequence: u64,
    script_updates: u16,
    scripts: HashMap<String, ScriptCall>,
    rcon: Option<RconCall>,
}

struct Shared {
    config: Config,
    state: Mutex<State>,
    changed: Condvar,
}

#[derive(Clone)]
pub struct Client {
    shared: Arc<Shared>,
}

impl Client {
    pub fn new(config: Config) -> Self {
        let state = State {
            phase: Phase::Closed,
            generation: 0,
            stream: None,
            failure: None,
            reconnects: 0,
            sequence: 0,
            script_updates: 0,
            scripts: HashMap::new(),
            rcon: None,
        };
        Self { shared: Arc::new(Shared { config, state: Mutex::new(state), changed: Condvar::new() }) }
    }

    pub fn config(&self) -> &Config {
        &self.shared.config
    }

    /// Sends a request to the GameScript and waits for its answer.
    pub fn request(&self, op: &str, payload: Value) -> Result<Reply> {
        let config = &self.shared.config;
        let mut state = self.active()?;
        if state.scripts.len() >= config.max_pending {
            return Err(Error::new("too_many_requests", "Too many pending GameScript requests"));
        }
        state.sequence += 1;
        let millis = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |now| now.as_millis() as u64);
        let id = format!("{}-{}", base36(millis), base36(state.sequence));
        let message = json!({ "request_id": id, "op": op, "payload": payload });
        let bytes = Writer::new(packet::ADMIN_GAMESCRIPT, config.max_packet).string(&message.to_string()).build()?;
        state.write(&bytes)?;
        state.scripts.insert(id.clone(), ScriptCall::default());

        let (mut state, _) = self.wait(state, config.request_timeout, |state| state.scripts.get(&id).map_or(true, |call| call.done.is_some()));
        match state.scripts.remove(&id).and_then(|call| call.done) {
            Some(result) => result.map(|payload| Reply { correlation_id: id, payload }),
            None => Err(Error::new("request_timeout", format!("The GameScript did not answer request {id} in time; the game may be paused or busy"))),
        }
    }

    /// Runs a console command. The protocol has no request id, so commands take turns.
    pub fn rcon(&self, command: &str) -> Result<Vec<String>> {
        let config = &self.shared.config;
        let bytes = Writer::new(packet::ADMIN_RCON, config.max_packet).string(command).build()?;
        let state = self.active()?;
        let (mut state, free) = self.wait(state, config.request_timeout, |state| state.rcon.is_none());
        if !free {
            return Err(Error::new("rcon_busy", "Another console command is still running"));
        }
        if state.phase != Phase::Active {
            return Err(state.failure());
        }
        state.write(&bytes)?;
        state.rcon = Some(RconCall { command: command.to_owned(), lines: Vec::new(), bytes: 0, done: None });

        let (mut state, _) = self.wait(state, config.request_timeout, |state| state.rcon.as_ref().map_or(true, |call| call.done.is_some()));
        let done = state.rcon.take().and_then(|call| call.done);
        self.shared.changed.notify_all();
        done.unwrap_or_else(|| Err(Error::new("rcon_timeout", format!("The game did not finish the console command {command:?} in time"))))
    }

    /// Sends a chat message to everyone. The protocol never confirms it.
    pub fn chat(&self, message: &str) -> Result<()> {
        let bytes = Writer::new(packet::ADMIN_CHAT, self.shared.config.max_packet)
            .u8(ACTION_CHAT)
            .u8(CHAT_BROADCAST)
            .u32(0)
            .string(message)
            .build()?;
        self.active()?.write(&bytes)
    }

    /// Says goodbye and lets go of everyone who still waits.
    pub fn shutdown(&self) {
        let mut state = self.lock();
        if let Ok(bytes) = Writer::new(packet::ADMIN_QUIT, self.shared.config.max_packet).build() {
            let _ = state.write(&bytes);
        }
        state.close(Error::new("shutdown", "The MCP server is shutting down"));
        state.phase = Phase::Ended;
        self.shared.changed.notify_all();
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.shared.lock()
    }

    /// Waits until `ready` holds; tells whether it did before the time was up.
    fn wait<'a>(&'a self, state: MutexGuard<'a, State>, limit: Duration, ready: impl Fn(&State) -> bool) -> (MutexGuard<'a, State>, bool) {
        let (state, _) = self.shared.changed.wait_timeout_while(state, limit, |state| !ready(state)).unwrap_or_else(|poison| poison.into_inner());
        let held = ready(&state);
        (state, held)
    }

    /// Gives the state of a working connection, connecting first when there is none.
    fn active(&self) -> Result<MutexGuard<'_, State>> {
        let mut state = self.lock();
        if matches!(state.phase, Phase::Closed) {
            Shared::connect(&self.shared, &mut state);
        }
        /* The reading thread gives up first, with a better explanation. */
        let limit = self.shared.config.connect_timeout + Duration::from_millis(500);
        let (state, settled) = self.wait(state, limit, |state| state.phase != Phase::Connecting);
        match state.phase {
            Phase::Active => Ok(state),
            _ if settled => Err(state.failure()),
            _ => Err(Error::new("connect_timeout", "Timed out while connecting to OpenTTD")),
        }
    }
}

impl State {
    fn write(&mut self, bytes: &[u8]) -> Result<()> {
        let stream = self.stream.as_mut().ok_or_else(|| Error::new("disconnected", "There is no connection to OpenTTD"))?;
        stream.write_all(bytes).map_err(|error| Error::new("disconnected", format!("Sending to OpenTTD failed: {error}")))
    }

    fn failure(&self) -> Error {
        self.failure.clone().unwrap_or_else(|| Error::new("disconnected", "OpenTTD closed the connection"))
    }

    fn close(&mut self, reason: Error) {
        for call in self.scripts.values_mut().filter(|call| call.done.is_none()) {
            call.done = Some(Err(reason.clone()));
        }
        if let Some(call) = self.rcon.as_mut().filter(|call| call.done.is_none()) {
            call.done = Some(Err(reason.clone()));
        }
        if let Some(stream) = self.stream.take() {
            let _ = stream.shutdown(Shutdown::Both);
        }
        self.failure = Some(reason);
        self.phase = Phase::Closed;
    }
}

impl Shared {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poison| poison.into_inner())
    }

    fn connect(shared: &Arc<Self>, state: &mut State) {
        state.generation += 1;
        state.phase = Phase::Connecting;
        state.failure = None;
        state.script_updates = 0;
        let generation = state.generation;
        let shared = Arc::clone(shared);
        thread::spawn(move || {
            let reason = shared.serve(generation).err().unwrap_or_else(|| Error::new("disconnected", "OpenTTD closed the connection"));
            Self::lost(&shared, generation, reason);
        });
    }

    /// Opens the connection and handles what the game sends, until the connection ends.
    fn serve(self: &Arc<Self>, generation: u64) -> Result<()> {
        let config = &self.config;
        let mut stream = open(config)?;
        {
            let mut state = self.lock();
            if state.generation != generation || state.phase != Phase::Connecting {
                return Ok(());
            }
            state.stream = Some(stream.try_clone().map_err(|error| Error::new("disconnected", error.to_string()))?);
            let join = Writer::new(packet::ADMIN_JOIN, config.max_packet).string(&config.password).string(&config.name).string(&config.version).build()?;
            state.write(&join)?;
        }
        let mut decoder = Decoder::new(config.max_packet);
        let mut chunk = [0; 16 * 1024];
        loop {
            let count = match stream.read(&mut chunk) {
                /* The game does not tell why: a wrong password looks just like this. */
                Ok(0) if self.lock().phase == Phase::Connecting => {
                    return Err(Error::new("login_refused", "OpenTTD closed the connection during the login; check the admin password"));
                }
                Ok(0) => return Ok(()),
                Ok(count) => count,
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) if matches!(error.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {
                    return Err(Error::new("connect_timeout", "OpenTTD accepted the connection but did not welcome the agent; check the admin password"));
                }
                Err(error) => return Err(Error::new("disconnected", format!("The connection to OpenTTD broke: {error}"))),
            };
            for packet in decoder.feed(&chunk[..count])? {
                let mut state = self.lock();
                if state.generation != generation || state.phase == Phase::Ended {
                    return Ok(());
                }
                let was_active = state.phase == Phase::Active;
                self.handle(&mut state, &packet)?;
                if !was_active && state.phase == Phase::Active {
                    let _ = stream.set_read_timeout(None);
                    self.start_pings(generation);
                }
                drop(state);
                self.changed.notify_all();
            }
        }
    }

    fn handle(&self, state: &mut State, packet: &Packet) -> Result<()> {
        let mut reader = Reader::new(&packet.payload);
        match packet.kind {
            packet::SERVER_PROTOCOL => {
                reader.u8()?;
                while !reader.is_empty() && reader.bool()? {
                    let (kind, frequencies) = (reader.u16()?, reader.u16()?);
                    if kind == UPDATE_GAMESCRIPT {
                        state.script_updates = frequencies;
                    }
                }
            }
            packet::SERVER_WELCOME => {
                if state.script_updates & FREQUENCY_AUTOMATIC == 0 {
                    return Err(Error::new("gamescript_updates_unsupported", "The game does not pass on GameScript messages"));
                }
                let subscribe = Writer::new(packet::ADMIN_UPDATE_FREQUENCY, self.config.max_packet).u16(UPDATE_GAMESCRIPT).u16(FREQUENCY_AUTOMATIC).build()?;
                state.write(&subscribe)?;
                state.phase = Phase::Active;
                state.reconnects = 0;
            }
            packet::SERVER_GAMESCRIPT => self.handle_script(state, &reader.string()?)?,
            packet::SERVER_RCON => {
                reader.u16()?;
                let line = reader.string()?;
                if let Some(call) = state.rcon.as_mut() {
                    call.bytes += line.len();
                    if call.bytes <= self.config.max_response_bytes {
                        call.lines.push(line);
                    }
                }
            }
            packet::SERVER_RCON_END => {
                let command = reader.string()?;
                if let Some(call) = state.rcon.as_mut().filter(|call| call.command == command) {
                    let fits = call.bytes <= self.config.max_response_bytes;
                    call.done = Some(if fits { Ok(std::mem::take(&mut call.lines)) } else { Err(Error::new("rcon_response_too_large", "The console answer is too long")) });
                }
            }
            packet::SERVER_ERROR | packet::SERVER_FULL | packet::SERVER_BANNED => {
                let why = match (packet.kind, reader.u8()) {
                    (packet::SERVER_FULL, _) => "it is full".to_owned(),
                    (packet::SERVER_BANNED, _) => "this address is banned".to_owned(),
                    (_, Ok(10)) => "the admin password is wrong".to_owned(),
                    (_, Ok(code)) => format!("network error {code}"),
                    _ => "unknown network error".to_owned(),
                };
                return Err(Error::new("server_rejected", format!("OpenTTD refused the connection: {why}")));
            }
            packet::SERVER_AUTH_REQUEST | packet::SERVER_ENABLE_ENCRYPTION => {
                return Err(Error::new("server_rejected", "OpenTTD asks for an encrypted login; set allow_insecure_admin_login = true and keep the admin port on this machine"));
            }
            _ => {}
        }
        Ok(())
    }

    fn handle_script(&self, state: &mut State, text: &str) -> Result<()> {
        let message: Value = serde_json::from_str(text).map_err(|error| Error::new("invalid_json", format!("The GameScript sent invalid JSON: {error}")))?;
        let id = ["request_id", "id", "correlation_id"].iter().find_map(|key| message[*key].as_str());
        let Some(call) = id.and_then(|id| state.scripts.get_mut(id)).filter(|call| call.done.is_none()) else {
            /* An answer that nobody waits for any longer. */
            return Ok(());
        };
        let failed = |code, detail: String| Err(Error::new(code, detail));
        let index = message.get("chunk_index").map_or(Some(0), whole);
        let count = message.get("chunk_count").or_else(|| message.get("total_chunks")).map_or(Some(1), whole);
        let (Some(index), Some(count)) = (index, count) else {
            call.done = Some(failed("invalid_chunk", "The GameScript answer has invalid chunk numbers".to_owned()));
            return Ok(());
        };
        let text = message["chunk"].as_str().map_or_else(|| message["payload"].to_string(), str::to_owned);
        call.bytes += text.len();
        if index >= count || call.expected.is_some_and(|expected| expected != count) || call.chunks.contains_key(&index) {
            call.done = Some(failed("invalid_chunk", "The GameScript answer has inconsistent chunks".to_owned()));
        } else if count > self.config.max_response_chunks as u64 || call.bytes > self.config.max_response_bytes {
            call.done = Some(failed("gamescript_response_too_large", format!("The GameScript answer is too long ({count} chunks); ask for less, for example with a smaller limit")));
        } else {
            call.expected = Some(count);
            call.chunks.insert(index, text);
            if call.chunks.len() as u64 == count {
                let whole: String = std::mem::take(&mut call.chunks).into_values().collect();
                call.done = Some(Ok(serde_json::from_str(&whole).unwrap_or(Value::String(whole))));
            }
        }
        Ok(())
    }

    /// Notes the end of a connection and plans the next attempt.
    fn lost(shared: &Arc<Self>, generation: u64, reason: Error) {
        let mut state = shared.lock();
        if state.generation != generation || matches!(state.phase, Phase::Closed | Phase::Ended) {
            return;
        }
        state.close(reason);
        shared.changed.notify_all();
        if state.reconnects >= shared.config.reconnect_attempts {
            return;
        }
        let delay = shared.config.reconnect_initial.saturating_mul(1 << state.reconnects.min(16)).min(shared.config.reconnect_max);
        state.reconnects += 1;
        drop(state);
        let shared = Arc::clone(shared);
        thread::spawn(move || {
            thread::sleep(delay);
            let mut state = shared.lock();
            if state.generation == generation && state.phase == Phase::Closed {
                Self::connect(&shared, &mut state);
            }
        });
    }

    /// Regular traffic lets the operating system notice a connection that died silently.
    fn start_pings(self: &Arc<Self>, generation: u64) {
        let interval = self.config.ping_interval;
        if interval.is_zero() {
            return;
        }
        let shared = Arc::clone(self);
        thread::spawn(move || {
            let mut number = 0;
            loop {
                thread::sleep(interval);
                let mut state = shared.lock();
                if state.generation != generation || state.phase != Phase::Active {
                    return;
                }
                number += 1;
                let sent = Writer::new(packet::ADMIN_PING, shared.config.max_packet).u32(number).build().and_then(|bytes| state.write(&bytes));
                if sent.is_err() {
                    return;
                }
            }
        });
    }
}

fn open(config: &Config) -> Result<TcpStream> {
    let place = format!("{}:{}", config.host, config.port);
    let refused = |why: String| Error::new("disconnected", format!("OpenTTD does not answer at {place} ({why}); is the game running as a server?"));
    let addresses = (config.host.as_str(), config.port).to_socket_addrs().map_err(|error| refused(error.to_string()))?;
    let deadline = Instant::now() + config.connect_timeout;
    let mut last = "no address".to_owned();
    for address in addresses {
        let left = deadline.saturating_duration_since(Instant::now()).max(Duration::from_millis(1));
        match TcpStream::connect_timeout(&address, left) {
            Ok(stream) => {
                let _ = stream.set_nodelay(true);
                let _ = stream.set_read_timeout(Some(config.connect_timeout));
                let _ = stream.set_write_timeout(Some(config.connect_timeout));
                return Ok(stream);
            }
            Err(error) => last = error.to_string(),
        }
    }
    Err(refused(last))
}

/// A whole number that is not negative. Some JSON writers print it with a fraction of zero.
fn whole(value: &Value) -> Option<u64> {
    value.as_u64().or_else(|| value.as_f64().filter(|number| *number >= 0.0 && number.fract() == 0.0 && *number < 1e15).map(|number| number as u64))
}

fn base36(mut value: u64) -> String {
    let mut digits = Vec::new();
    loop {
        digits.push(char::from_digit((value % 36) as u32, 36).unwrap_or('0'));
        value /= 36;
        if value == 0 {
            return digits.iter().rev().collect();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_in_base_36() {
        assert_eq!((base36(0), base36(35), base36(36), base36(1_700_000_000_000)), ("0".into(), "z".into(), "10".into(), "loyw3v28".into()));
    }
}
