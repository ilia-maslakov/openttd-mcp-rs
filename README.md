# openttd-mcp-rs

Let an AI agent run a transport company in [OpenTTD](https://www.openttd.org/), in the same game you play.

It is an [MCP](https://modelcontextprotocol.io/) server in Rust: one program of about 640 KB that needs no runtime. The other half is a GameScript that works inside the game.

```text
AI agent  <-- MCP, stdio -->  openttd-mcp  <-- admin port -->  OpenTTD + GameScript
```

## What an agent can do

- **Trains:** lay track, stations, signals, depots, and bridges, also for maglev; launch trains, change their routes, turn them around.
- **Buses and trucks:** build or search for roads, build stops, depots, bridges, and tunnels; launch vehicles.
- **Aircraft and ships:** build airports and docks, swap an airport for a larger one without losing its flights, launch planes and ships.
- **The whole fleet:** copy, sell, service, and replace vehicles of any kind.
- **Advice:** the worst and best vehicles and routes, and new routes by estimated profit.
- **Towns:** trees, level land, subsidies.
- **Planning from an intent:** describe a railway, and the planner chooses the sites, builds it, and checks that it earns money.

Commands that build, buy, or remove take `dry_run`, and most only check and tell the price unless it is `false`. Launches have an id, so a repeated call never buys twice. All 60 commands are in [docs/gamescript-api.md](docs/gamescript-api.md).

## Install

You need OpenTTD (tested with 16.0) and Rust 1.75 or newer.

```sh
git clone https://github.com/ilia-maslakov/openttd-mcp-rs
cd openttd-mcp-rs
cargo build --release
cp -r game/openttd_directorate ~/.local/share/openttd/game/
cp .env.example .env
```

1. In the game's settings, turn the admin port on. `admin_password` is in `secrets.cfg`, the rest is in `openttd.cfg`, both under `[network]`:

   ```ini
   admin_password = choose-a-password
   server_admin_port = 3977
   allow_insecure_admin_login = true
   ```

2. Put the same password into `.env`.
3. In the game, choose **OpenTTD Directorate** as the game script, then start or load the game as a server: **Multiplayer**, **Start server**. A game on your own computer is fine.
4. Add the server to your agent. For Claude Code:

   ```sh
   claude mcp add openttd -- "$PWD/target/release/openttd-mcp" --env-file "$PWD/.env"
   ```

A saved game keeps the version of the script it was running. Load the save again after an update.

## Safety

- The password crosses the admin port unencrypted. Keep the port on your own computer: do not open it to the internet.
- Whoever has the admin password can run any console command, and so can the agent through the `rcon` tool.
- The agent acts for real. Save the game before you let it build.

## Tests

```sh
cargo test                                                         # no game needed
OPENTTD_BIN=/path/to/openttd cargo test --test engine -- --ignored # in a real, temporary game
```

## Where it comes from

This is a rewrite of the server of [OpenTTD Directorate MCP](https://github.com/OVER99K/openttd-directorate-mcp) by Nicolette. The GameScript comes from there as well, with many more commands; it keeps its name, so that saved games go on working. The eight tools and their input are the same, so this server can take the place of the original.

Both are under the [MIT licence](LICENSE). OpenTTD is not included and is under the GPL-2.0.
