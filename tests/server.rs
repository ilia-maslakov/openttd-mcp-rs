//! The whole server against a stand-in for the game.

mod common;

use std::io::Write;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use common::{config, game, request};
use openttd_mcp::client::Client;
use openttd_mcp::codec::{packet, Reader, Writer};
use openttd_mcp::{mcp, tools};
use serde_json::{json, Value};

#[test]
fn a_request_reaches_the_game_and_its_chunks_come_back_in_any_order() {
    let (config, logins) = game(|peer, packet| {
        let (id, message) = request(&packet);
        assert_eq!((message["op"].as_str(), &message["payload"]["n"]), (Some("execute"), &json!(1)));
        let text = json!({ "ok": true, "payload": { "town": "Осло" } }).to_string();
        let cut = text.char_indices().nth(30).unwrap().0;
        peer.script(&json!({ "request_id": "someone-else", "chunk": "x" }));
        peer.script(&json!({ "request_id": id, "chunk_index": 1, "chunk_count": 2, "chunk": &text[cut..] }));
        peer.script(&json!({ "request_id": id, "chunk_index": 0.0, "chunk_count": 2, "chunk": &text[..cut] }));
    });
    let reply = Client::new(config).request("execute", json!({ "n": 1 })).unwrap();
    assert_eq!(reply.payload["payload"]["town"], "Осло");
    assert_eq!(logins.recv().unwrap(), "secret");
}

#[test]
fn answers_find_their_callers_when_requests_overlap() {
    let mut waiting = Vec::new();
    let (config, _) = game(move |peer, packet| {
        waiting.push(request(&packet));
        if waiting.len() == 5 {
            for (id, message) in waiting.drain(..).rev() {
                peer.reply(&id, &message["payload"]);
            }
        }
    });
    let client = Client::new(config);
    let calls: Vec<_> = (0..5)
        .map(|n| {
            let client = client.clone();
            thread::spawn(move || (n, client.request("execute", json!({ "n": n })).unwrap()))
        })
        .collect();
    for call in calls {
        let (n, reply) = call.join().unwrap();
        assert_eq!(reply.payload["n"], n);
    }
}

#[test]
fn a_bad_answer_fails_its_request_only() {
    let mut round = 0;
    let (config, logins) = game(move |peer, packet| {
        let (id, _) = request(&packet);
        round += 1;
        match round {
            1 => peer.script(&json!({ "request_id": id, "chunk_index": 2, "chunk_count": 2, "chunk": "" })),
            2 => peer.script(&json!({ "request_id": id, "chunk_index": 0, "chunk_count": 5000, "chunk": "" })),
            3 => {}
            _ => peer.reply(&id, &json!({ "ok": true })),
        }
    });
    let mut config = config;
    config.request_timeout = Duration::from_millis(300);
    let client = Client::new(config);
    let code = || client.request("execute", json!({})).map_or_else(|error| error.code, |_| "fine");
    assert_eq!([code(), code(), code(), code()], ["invalid_chunk", "gamescript_response_too_large", "request_timeout", "fine"]);
    assert_eq!(logins.try_iter().count(), 1, "the connection stays up");
}

#[test]
fn a_lost_connection_fails_the_request_and_the_next_one_connects_again() {
    let mut round = 0;
    let (config, logins) = game(move |peer, packet| {
        round += 1;
        if round == 1 {
            peer.hang_up();
        } else {
            peer.reply(&request(&packet).0, &json!({ "ok": true }));
        }
    });
    let client = Client::new(config);
    let started = Instant::now();
    assert_eq!(client.request("observe", json!({})).unwrap_err().code, "disconnected");
    assert!(started.elapsed() < Duration::from_secs(1), "nobody waits for the timeout");
    assert!(client.request("observe", json!({})).is_ok());
    assert_eq!(logins.try_iter().count(), 2);
}

#[test]
fn a_game_that_is_not_there_is_explained() {
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let error = Client::new(config(port)).request("observe", json!({})).unwrap_err();
    assert!(error.code == "disconnected" && error.message.contains(&port.to_string()) && error.message.contains("running"), "{error}");
}

#[test]
fn the_connection_comes_back_by_itself() {
    let (mut config, logins) = game(|peer, _| peer.hang_up());
    config.reconnect_attempts = 3;
    config.reconnect_initial = Duration::from_millis(20);
    let client = Client::new(config);
    assert!(client.request("observe", json!({})).is_err());
    assert!(logins.recv_timeout(Duration::from_secs(2)).is_ok());
    assert!(logins.recv_timeout(Duration::from_secs(2)).is_ok(), "a second login without a second request");
}

#[test]
fn console_commands_take_turns() {
    let (config, _) = game(|peer, packet| {
        assert_eq!(packet.kind, packet::ADMIN_RCON);
        let command = Reader::new(&packet.payload).string().unwrap();
        for line in 0..100 {
            peer.send(Writer::new(packet::SERVER_RCON, common::BIG).u16(1).string(&format!("{command} {line}")));
        }
        peer.send(Writer::new(packet::SERVER_RCON_END, common::BIG).string(&command));
    });
    let client = Client::new(config);
    let calls: Vec<_> = ["getdate", "companies", "getdate"]
        .into_iter()
        .map(|command| {
            let client = client.clone();
            thread::spawn(move || (command, client.rcon(command).unwrap()))
        })
        .collect();
    for call in calls {
        let (command, lines) = call.join().unwrap();
        assert_eq!((lines.len(), lines[99].clone()), (100, format!("{command} 99")));
    }
}

#[test]
fn the_reason_of_a_refusal_stays_visible() {
    let (config, _) = game(|peer, packet| {
        let (id, message) = request(&packet);
        let answer = match message["payload"]["command"].as_str().unwrap() {
            "refused" => json!({ "ok": false, "payload": { "at": 5 }, "error": { "code": "no_road" } }),
            "launch_bus" => json!({ "ok": false, "payload": {}, "error": { "code": "unknown_command" } }),
            "commission_route" => json!({ "ok": true, "payload": { "vehicle": 7 } }),
            _ => json!({ "surprise": 1 }),
        };
        peer.reply(&id, &answer);
    });
    let client = Client::new(config);
    let call = |name: &str, input: Value| {
        let outcome = tools::call(&client, name, input).unwrap();
        (outcome.is_error, serde_json::from_str::<Value>(&outcome.text).unwrap())
    };
    let (is_error, answer) = call("execute", json!({ "command": "refused", "company_id": 0 }));
    assert!(is_error && answer["ok"] == false);
    assert_eq!(answer["payload"], json!({ "at": 5, "error": { "code": "no_road" } }));
    let (is_error, answer) = call("execute", json!({ "command": "odd", "company_id": 0 }));
    assert!(is_error && answer["payload"]["error"] == "invalid_gamescript_response");
    let (_, answer) = call("execute", json!({ "command": "launch_bus", "company_id": 0 }));
    assert!(answer["payload"]["hint"].as_str().unwrap().contains("launch_buses"), "{answer}");
    let (is_error, answer) = call("commission", json!({ "company_id": 0, "plan_id": "p", "route_id": "r" }));
    assert!(!is_error);
    assert_eq!(answer["payload"], json!({ "commissioned": true, "request": { "company_id": 0, "plan_id": "p", "route_id": "r" }, "response": { "vehicle": 7 } }));
}

#[derive(Clone, Default)]
struct Output(Arc<Mutex<Vec<u8>>>);

impl Write for Output {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// Sends the lines to the server and gives its answers by id.
fn talk(client: &Client, lines: &[String]) -> Vec<Value> {
    let output = Output::default();
    mcp::serve(client, (lines.join("\n") + "\n").as_bytes(), output.clone()).unwrap();
    let text = String::from_utf8(output.0.lock().unwrap().clone()).unwrap();
    text.lines().map(|line| serde_json::from_str(line).unwrap()).collect()
}

#[test]
fn an_mcp_session() {
    let (config, _) = game(|peer, packet| peer.reply(&request(&packet).0, &json!({ "ok": true, "payload": { "n": 1 } })));
    let message = |id: i32, method: &str, params: Value| json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params }).to_string();
    let answers = talk(
        &Client::new(config),
        &[
            message(1, "initialize", json!({ "protocolVersion": "2025-06-18" })),
            json!({ "jsonrpc": "2.0", "method": "notifications/initialized" }).to_string(),
            String::new(),
            message(2, "tools/list", json!({})),
            message(3, "tools/call", json!({ "name": "execute", "arguments": { "command": "x", "company_id": 0 } })),
            message(4, "tools/call", json!({ "name": "observe", "arguments": { "scope": "zzz" } })),
            message(5, "resources/list", json!({})),
            message(6, "ping", json!({})),
            "{broken".to_owned(),
            message(7, "initialize", json!({ "protocolVersion": "1999-01-01" })),
        ],
    );
    assert_eq!(answers.len(), 8, "a notification gets no answer: {answers:?}");
    let by_id = |id: i32| answers.iter().find(|answer| answer["id"] == id).unwrap();
    assert_eq!(by_id(1)["result"]["protocolVersion"], "2025-06-18");
    assert!(by_id(1)["result"]["instructions"].as_str().unwrap().contains("help"));
    assert_eq!(by_id(7)["result"]["protocolVersion"], "2025-11-25");
    let names: Vec<_> = by_id(2)["result"]["tools"].as_array().unwrap().iter().map(|tool| tool["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["help", "observe", "plan", "apply", "commission", "verify", "execute", "try_on_copy", "chat", "rcon"]);
    assert_eq!(by_id(3)["result"]["isError"], false);
    assert_eq!(by_id(4)["result"]["isError"], true);
    assert_eq!(by_id(5)["error"]["code"], -32601);
    assert_eq!(by_id(6)["result"], json!({}));
    assert!(answers.iter().any(|answer| answer["error"]["code"] == -32700));
}

#[test]
fn an_overlong_message_is_refused_and_the_next_one_works() {
    let (config, _) = game(|_, _| {});
    let answers = talk(&Client::new(config), &["x".repeat(3 << 20), json!({ "jsonrpc": "2.0", "id": 1, "method": "ping" }).to_string()]);
    assert_eq!((answers.len(), &answers[0]["error"]["code"], &answers[1]["id"]), (2, &json!(-32600), &json!(1)));
}
