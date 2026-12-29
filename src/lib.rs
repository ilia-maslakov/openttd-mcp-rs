//! An MCP server for OpenTTD.
//!
//! It talks to the game through the Admin Network port. The game side is the GameScript in
//! `game/openttd_directorate`, which does the planning, building, and checking.

pub mod client;
pub mod codec;
pub mod config;
pub mod copy;
pub mod error;
pub mod help;
pub mod mcp;
pub mod setup;
pub mod tools;
