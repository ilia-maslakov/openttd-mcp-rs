# openttd-mcp-rs

Let an AI agent run a transport company in [OpenTTD](https://www.openttd.org/), in the same game you play.

It is an [MCP](https://modelcontextprotocol.io/) server, so Claude, Codex, and other agents can use it. It is one small program without a runtime. The other half is a GameScript that works inside the game; the program brings it along.

```text
AI agent  <-- MCP, stdio -->  openttd-mcp  <-- admin port -->  OpenTTD + GameScript
```

## What an agent can do

- **Trains:** lay track, stations, signals, depots, and bridges, also for maglev; launch trains, change their routes, turn them around.
- **Buses and trucks:** build or search for roads, build stops, depots, bridges, and tunnels; launch vehicles.
- **Aircraft and ships:** build airports and docks, swap an airport for a larger one without losing its flights, launch planes and ships.
- **The whole fleet:** copy, sell, service, and replace vehicles of any kind.
- **Advice:** the worst and best vehicles and routes, and new routes by estimated profit.
- **Towns and land:** which houses no stop reaches and where to put one, trees, level land, canals, new industries, subsidies.
- **Planning from an intent:** describe a railway, and the planner chooses the sites, builds it, and checks that it earns money.

Commands that build, buy, or remove take `dry_run`, and most only check and tell the price unless it is `false`. Launches have an id, so a repeated call never buys twice. All 93 commands are in [docs/commands.md](docs/commands.md).

Before it touches a busy line, the agent can try the change on a hidden copy of your game with the tool `try_on_copy`, and see whether the trains still get through. For this the server has to find the OpenTTD program: when `openttd` is not on the search path, set the variable `OPENTTD_BIN` to its full path.

An agent needs no prior knowledge: the tool `help` lists the commands, explains each one, and has [a guide to playing well](docs/playing.md).

## Install

You need OpenTTD; it is tested with 16.0. Start the game once, so that it has its settings.

**1. Get the program.** Take the one for your system from [the releases](https://github.com/ilia-maslakov/openttd-mcp-rs/releases) and unpack it, or build it with Rust 1.75 or newer:

```sh
cargo install --git https://github.com/ilia-maslakov/openttd-mcp-rs
```

**2. Set the game up.** Close OpenTTD, then run:

```sh
openttd-mcp setup --configure
```

This installs the GameScript and turns the admin port on with a random password. Your old settings stay beside the new ones. Without `--configure` it only installs the script and tells what is missing.

**3. Start the game.** Choose **OpenTTD Directorate** under **Game Script Settings**, then start or load a game with **Multiplayer**, **Start server**. A game on your own computer is fine. Now `openttd-mcp check` should say that the agent can play.

**4. Tell your agent.** Use the full path of the program. The port and the password come from the game's settings.

```sh
claude mcp add -s user openttd -- /path/to/openttd-mcp    # Claude Code
codex mcp add openttd -- /path/to/openttd-mcp             # Codex
```

Most other agents take this in their settings:

```json
{ "mcpServers": { "openttd": { "command": "/path/to/openttd-mcp" } } }
```

Then ask for something: "Look at my company and tell me which routes lose money", or "Connect the two largest towns by plane".

After an update, run `openttd-mcp setup` again and load your saved game again: a running game keeps the script it started with.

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

This is a rewrite of the server of [OpenTTD Directorate MCP](https://github.com/OVER99K/openttd-directorate-mcp) by Nicolette. The GameScript comes from there as well, with many more commands; it keeps its name, so that saved games go on working. Its eight tools and their input are still here, so this server can take the place of the original.

Both are under the [MIT licence](LICENSE). OpenTTD is not included and is under the GPL-2.0.
