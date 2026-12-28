//! Packets of the Admin Network protocol: a 16-bit length, a type byte, and little-endian fields.

use crate::error::{Error, Result};

pub const HEADER_BYTES: usize = 3;

/// Packet types this server sends or understands.
pub mod packet {
    pub const ADMIN_JOIN: u8 = 0;
    pub const ADMIN_QUIT: u8 = 1;
    pub const ADMIN_UPDATE_FREQUENCY: u8 = 2;
    pub const ADMIN_CHAT: u8 = 4;
    pub const ADMIN_RCON: u8 = 5;
    pub const ADMIN_GAMESCRIPT: u8 = 6;
    pub const ADMIN_PING: u8 = 7;
    pub const SERVER_FULL: u8 = 100;
    pub const SERVER_BANNED: u8 = 101;
    pub const SERVER_ERROR: u8 = 102;
    pub const SERVER_PROTOCOL: u8 = 103;
    pub const SERVER_WELCOME: u8 = 104;
    pub const SERVER_RCON: u8 = 120;
    pub const SERVER_GAMESCRIPT: u8 = 124;
    pub const SERVER_RCON_END: u8 = 125;
    pub const SERVER_PONG: u8 = 126;
    pub const SERVER_AUTH_REQUEST: u8 = 128;
    pub const SERVER_ENABLE_ENCRYPTION: u8 = 129;
}

#[derive(Debug, PartialEq, Eq)]
pub struct Packet {
    pub kind: u8,
    pub payload: Vec<u8>,
}

/// Builds one packet. The first failure is kept and reported by `build`.
pub struct Writer {
    bytes: Vec<u8>,
    max: usize,
    failure: Option<Error>,
}

impl Writer {
    pub fn new(kind: u8, max: usize) -> Self {
        Self { bytes: vec![0, 0, kind], max, failure: None }
    }

    pub fn u8(self, value: u8) -> Self {
        self.push(&[value])
    }

    pub fn u16(self, value: u16) -> Self {
        self.push(&value.to_le_bytes())
    }

    pub fn u32(self, value: u32) -> Self {
        self.push(&value.to_le_bytes())
    }

    pub fn string(mut self, value: &str) -> Self {
        if value.contains('\0') {
            self.failure.get_or_insert(Error::new("string_nul", "Admin strings cannot contain NUL bytes"));
            return self;
        }
        self.push(value.as_bytes()).push(&[0])
    }

    pub fn build(mut self) -> Result<Vec<u8>> {
        if let Some(failure) = self.failure {
            return Err(failure);
        }
        let length = u16::try_from(self.bytes.len()).map_err(|_| Error::new("packet_too_large", "Packet exceeds the 16-bit length"))?;
        self.bytes[..2].copy_from_slice(&length.to_le_bytes());
        Ok(self.bytes)
    }

    fn push(mut self, part: &[u8]) -> Self {
        if self.bytes.len() + part.len() > self.max {
            self.failure.get_or_insert(Error::new("packet_too_large", format!("Packet would exceed {} bytes", self.max)));
        } else {
            self.bytes.extend_from_slice(part);
        }
        self
    }
}

pub struct Reader<'a> {
    rest: &'a [u8],
}

impl<'a> Reader<'a> {
    pub fn new(payload: &'a [u8]) -> Self {
        Self { rest: payload }
    }

    pub fn is_empty(&self) -> bool {
        self.rest.is_empty()
    }

    pub fn u8(&mut self) -> Result<u8> {
        Ok(self.take(1)?[0])
    }

    pub fn bool(&mut self) -> Result<bool> {
        Ok(self.u8()? != 0)
    }

    pub fn u16(&mut self) -> Result<u16> {
        let bytes = self.take(2)?;
        Ok(u16::from_le_bytes([bytes[0], bytes[1]]))
    }

    pub fn u32(&mut self) -> Result<u32> {
        let bytes = self.take(4)?;
        Ok(u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]))
    }

    pub fn string(&mut self) -> Result<String> {
        let end = self.rest.iter().position(|byte| *byte == 0).ok_or_else(|| Error::new("unterminated_string", "Admin string is not NUL terminated"))?;
        let text = String::from_utf8_lossy(&self.rest[..end]).into_owned();
        self.rest = &self.rest[end + 1..];
        Ok(text)
    }

    fn take(&mut self, count: usize) -> Result<&'a [u8]> {
        if count > self.rest.len() {
            return Err(Error::new("truncated_packet", "Packet ended before the requested field"));
        }
        let (taken, rest) = self.rest.split_at(count);
        self.rest = rest;
        Ok(taken)
    }
}

/// Cuts the byte stream into packets.
pub struct Decoder {
    buffer: Vec<u8>,
    max_packet: usize,
}

impl Decoder {
    pub fn new(max_packet: usize) -> Self {
        Self { buffer: Vec::new(), max_packet }
    }

    pub fn feed(&mut self, chunk: &[u8]) -> Result<Vec<Packet>> {
        self.buffer.extend_from_slice(chunk);
        let mut packets = Vec::new();
        let mut start = 0;
        while self.buffer.len() - start >= 2 {
            let length = usize::from(u16::from_le_bytes([self.buffer[start], self.buffer[start + 1]]));
            if length < HEADER_BYTES {
                return Err(Error::new("invalid_packet_size", format!("Packet length {length} is below {HEADER_BYTES}")));
            }
            if length > self.max_packet {
                return Err(Error::new("packet_too_large", format!("Packet length {length} exceeds {}", self.max_packet)));
            }
            if self.buffer.len() - start < length {
                break;
            }
            packets.push(Packet { kind: self.buffer[start + 2], payload: self.buffer[start + HEADER_BYTES..start + length].to_vec() });
            start += length;
        }
        self.buffer.drain(..start);
        Ok(packets)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fields_survive_a_round_trip() {
        let bytes = Writer::new(6, 100).u8(7).u16(0x1234).u32(0xdead_beef).string("Осло").build().unwrap();
        let packets = Decoder::new(100).feed(&bytes).unwrap();
        assert_eq!(packets.len(), 1);
        assert_eq!(packets[0].kind, 6);
        let mut reader = Reader::new(&packets[0].payload);
        assert_eq!(reader.u8().unwrap(), 7);
        assert_eq!(reader.u16().unwrap(), 0x1234);
        assert_eq!(reader.u32().unwrap(), 0xdead_beef);
        assert_eq!(reader.string().unwrap(), "Осло");
        assert!(reader.is_empty());
    }

    #[test]
    fn packets_may_arrive_in_pieces_or_together() {
        let mut stream = Writer::new(1, 100).string("a").build().unwrap();
        stream.extend(Writer::new(2, 100).build().unwrap());
        let mut decoder = Decoder::new(100);
        let mut kinds = Vec::new();
        for byte in &stream {
            kinds.extend(decoder.feed(&[*byte]).unwrap().iter().map(|packet| packet.kind));
        }
        assert_eq!(kinds, [1, 2]);
        assert_eq!(decoder.feed(&stream).unwrap().len(), 2);
    }

    #[test]
    fn bad_input_is_refused() {
        assert_eq!(Decoder::new(100).feed(&[2, 0]).unwrap_err().code, "invalid_packet_size");
        assert_eq!(Decoder::new(100).feed(&[101, 0]).unwrap_err().code, "packet_too_large");
        assert_eq!(Reader::new(b"abc").string().unwrap_err().code, "unterminated_string");
        assert_eq!(Reader::new(b"a").u16().unwrap_err().code, "truncated_packet");
        assert_eq!(Writer::new(1, 5).string("abc").build().unwrap_err().code, "packet_too_large");
        assert_eq!(Writer::new(1, 50).string("a\0b").build().unwrap_err().code, "string_nul");
    }
}
