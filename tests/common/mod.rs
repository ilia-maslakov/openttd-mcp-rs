//! A stand-in for the game's admin port.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc::{channel, Receiver};
use std::thread;
use std::time::Duration;

use openttd_mcp::codec::{packet, Decoder, Packet, Reader, Writer};
use openttd_mcp::config::Config;
use serde_json::{json, Value};

pub const BIG: usize = 32_000;

pub struct Peer {
    stream: TcpStream,
}

impl Peer {
    pub fn send(&mut self, writer: Writer) {
        let _ = self.stream.write_all(&writer.build().unwrap());
    }

    pub fn script(&mut self, message: &Value) {
        self.send(Writer::new(packet::SERVER_GAMESCRIPT, BIG).string(&message.to_string()));
    }

    pub fn reply(&mut self, id: &str, payload: &Value) {
        self.script(&json!({ "request_id": id, "chunk_index": 0, "chunk_count": 1, "chunk": payload.to_string() }));
    }

    pub fn hang_up(&mut self) {
        let _ = self.stream.shutdown(std::net::Shutdown::Both);
    }
}

/// Starts the stand-in. It welcomes every agent and hands all other packets to `answer`.
/// The receiver tells the password of each login.
pub fn game(mut answer: impl FnMut(&mut Peer, Packet) + Send + 'static) -> (Config, Receiver<String>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let config = config(listener.local_addr().unwrap().port());
    let (logins, received) = channel();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut peer = Peer { stream: stream.try_clone().unwrap() };
            let mut decoder = Decoder::new(BIG);
            let mut buffer = [0; 4096];
            while let Ok(count) = stream.read(&mut buffer) {
                if count == 0 {
                    break;
                }
                for packet in decoder.feed(&buffer[..count]).unwrap() {
                    match packet.kind {
                        packet::ADMIN_JOIN => {
                            let _ = logins.send(Reader::new(&packet.payload).string().unwrap());
                            peer.send(Writer::new(packet::SERVER_PROTOCOL, BIG).u8(3).u8(1).u16(0).u16(0x7f).u8(1).u16(9).u16(1 << 6).u8(0));
                            peer.send(Writer::new(packet::SERVER_WELCOME, BIG).string("Test").string("16.0"));
                        }
                        packet::ADMIN_UPDATE_FREQUENCY | packet::ADMIN_PING => {}
                        _ => answer(&mut peer, packet),
                    }
                }
            }
        }
    });
    (config, received)
}

pub fn config(port: u16) -> Config {
    let vars = [("OPENTTD_ADMIN_PORT", port.to_string()), ("OPENTTD_ADMIN_PASSWORD", "secret".into()), ("OPENTTD_RECONNECT", "false".into())];
    let mut config = Config::from_vars(&vars.into_iter().map(|(key, value)| (key.to_owned(), value)).collect()).unwrap();
    config.request_timeout = Duration::from_secs(2);
    config.connect_timeout = Duration::from_secs(2);
    config
}

/// The request inside a GameScript packet.
pub fn request(packet: &Packet) -> (String, Value) {
    assert_eq!(packet.kind, packet::ADMIN_GAMESCRIPT);
    let message: Value = serde_json::from_str(&Reader::new(&packet.payload).string().unwrap()).unwrap();
    (message["request_id"].as_str().unwrap().to_owned(), message)
}
