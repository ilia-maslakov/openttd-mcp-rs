//! The Model Context Protocol over standard input and output: one JSON-RPC message a line.

use std::io::{self, BufRead, Read, Write};
use std::sync::{Arc, Mutex};
use std::thread;

use serde_json::{json, Value};

use crate::client::Client;
use crate::help;
use crate::tools;

const MAX_MESSAGE_BYTES: u64 = 1 << 20;
const PROTOCOL_VERSIONS: [&str; 4] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

const PARSE_ERROR: i64 = -32700;
const INVALID_REQUEST: i64 = -32600;
const METHOD_NOT_FOUND: i64 = -32601;
const INVALID_PARAMS: i64 = -32602;

/// Answers messages until the input ends, then waits for the calls still under way.
/// Tool calls run side by side, so that a slow one does not hold up the rest.
pub fn serve(client: &Client, mut input: impl BufRead, output: impl Write + Send + 'static) -> io::Result<()> {
    let output = Arc::new(Mutex::new(output));
    let mut calls: Vec<thread::JoinHandle<()>> = Vec::new();
    let mut line = Vec::new();
    loop {
        line.clear();
        if input.by_ref().take(MAX_MESSAGE_BYTES).read_until(b'\n', &mut line)? == 0 {
            break;
        }
        if line.len() as u64 == MAX_MESSAGE_BYTES && !line.ends_with(b"\n") {
            input.skip_until_newline()?;
            send(&output, &failure(Value::Null, INVALID_REQUEST, "The message is too long"));
            continue;
        }
        if line.iter().all(u8::is_ascii_whitespace) {
            continue;
        }
        let message: Value = match serde_json::from_slice(&line) {
            Ok(message) => message,
            Err(error) => {
                send(&output, &failure(Value::Null, PARSE_ERROR, &format!("Invalid JSON: {error}")));
                continue;
            }
        };
        let (Some(method), id) = (message["method"].as_str(), message.get("id").cloned()) else {
            /* An answer to a request of ours; this server never sends any. */
            if message.get("result").is_none() && message.get("error").is_none() {
                send(&output, &failure(message.get("id").cloned().unwrap_or(Value::Null), INVALID_REQUEST, "The message has no method"));
            }
            continue;
        };
        /* Messages without an id are notifications: nobody expects an answer. */
        let Some(id) = id else { continue };
        if method != "tools/call" {
            send(&output, &answer(id, method, &message["params"]));
            continue;
        }
        calls.retain(|call| !call.is_finished());
        let (client, output, mut params) = (client.clone(), Arc::clone(&output), message["params"].clone());
        calls.push(thread::spawn(move || {
            let arguments = params.get_mut("arguments").map_or_else(|| json!({}), Value::take);
            let reply = match params["name"].as_str() {
                Some(name) => success(id, call_tool(&client, name, arguments)),
                None => failure(id, INVALID_PARAMS, "tools/call needs the name of a tool"),
            };
            send(&output, &reply);
        }));
    }
    for call in calls {
        let _ = call.join();
    }
    Ok(())
}

fn answer(id: Value, method: &str, params: &Value) -> Value {
    match method {
        "initialize" => {
            let asked = params["protocolVersion"].as_str().unwrap_or_default();
            let version = PROTOCOL_VERSIONS.iter().find(|known| **known == asked).unwrap_or(&PROTOCOL_VERSIONS[0]);
            success(
                id,
                json!({
                    "protocolVersion": version,
                    "capabilities": { "tools": {} },
                    "instructions": help::INSTRUCTIONS,
                    "serverInfo": { "name": env!("CARGO_PKG_NAME"), "version": env!("CARGO_PKG_VERSION") },
                }),
            )
        }
        "ping" => success(id, json!({})),
        "tools/list" => success(id, json!({ "tools": tools::definitions() })),
        _ => failure(id, METHOD_NOT_FOUND, "Method not found"),
    }
}

fn call_tool(client: &Client, name: &str, arguments: Value) -> Value {
    let (text, is_error) = match tools::call(client, name, arguments) {
        Ok(outcome) => (outcome.text, outcome.is_error),
        Err(error) => (error.message, true),
    };
    json!({ "content": [{ "type": "text", "text": text }], "isError": is_error })
}

fn success(id: Value, result: Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "result": result })
}

fn failure(id: Value, code: i64, message: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

/// Writes one message. Nothing can be done when the client is gone; the input then ends too.
fn send(output: &Mutex<impl Write>, message: &Value) {
    let mut output = output.lock().unwrap_or_else(|poison| poison.into_inner());
    let _ = writeln!(output, "{message}").and_then(|()| output.flush());
}

trait SkipLine {
    fn skip_until_newline(&mut self) -> io::Result<()>;
}

impl<T: BufRead> SkipLine for T {
    fn skip_until_newline(&mut self) -> io::Result<()> {
        loop {
            let buffer = self.fill_buf()?;
            let (used, done) = match buffer.iter().position(|byte| *byte == b'\n') {
                Some(at) => (at + 1, true),
                None => (buffer.len(), buffer.is_empty()),
            };
            self.consume(used);
            if done {
                return Ok(());
            }
        }
    }
}
