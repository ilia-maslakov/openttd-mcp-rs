# For agents

There are two ways to work with this repository.

## Playing the game

Use the MCP server `openttd`. Call its tool `help` first: without a topic for the list of commands, with `guide` for how to play well. The same texts are in [docs/commands.md](docs/commands.md) and [docs/playing.md](docs/playing.md).

When the server is not there, run `openttd-mcp check` and tell the person what it says. `openttd-mcp setup` installs what is missing. Ask before `setup --configure`: it changes the settings of their game.

## Changing the code

- `src/` is the MCP server, `game/openttd_directorate/` the GameScript inside the game. The program carries a copy of the script, and `openttd-mcp setup` installs it.
- A new command needs a function in a `.nut` file, a line in `bridge.nut`, and a line in `docs/commands.md`. The help and its tests come from that line.
- Commands that build, buy, or remove check first and act only with `dry_run: false`. Purchases take a `launch_id` and never happen twice.
- Squirrel in OpenTTD is old: no `<=>`, no `parent` or `clone` as names, and `a = b in c ? d : e` needs parentheses. Loops need a limit.
- `cargo test` needs no game. Before you change the script, also run the test in a real one:

  ```sh
  OPENTTD_BIN=/path/to/openttd cargo test --test engine -- --ignored
  ```

- A running game keeps the old script until the saved game is loaded again.
