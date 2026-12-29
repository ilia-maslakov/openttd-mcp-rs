# Playing well

What an agent should know before it builds. Most of it was learned the hard way.

## The map

- A tile is `x`, `y`. On the screen x grows to the lower left and y to the lower right.
- A station has an id, and so has a vehicle. A vehicle that is renewed or replaced gets a new id: look it up again by its `launch_id` before you use it.
- The person may be playing in the same game. `map_area`, `tile_info`, and `list_stations` show what is there now: look before you act on what you saw earlier.

## Before you act

- Say `"dry_run": true` first where a command takes it, read the cost and the refusal reasons, then repeat with `"dry_run": false`. An answer with `"built": false` or `"removed": false` changed nothing.
- `launch_*` and `clone_vehicle` need a new `launch_id` for each purchase. The same one again returns the vehicles already bought.
- Do not remove or sell what you did not build unless the person asks for it.
- `rcon` with `save NAME` makes a copy to go back to. Take one before large changes.
- `try_on_copy` runs commands on a hidden copy of the game and tells whether the trains still get through; with `compare: true` also how they do without the change. Use it before you touch busy track.
- When a command times out, look at the result before you repeat it. The game may be paused: `rcon` `getdate` twice tells.

## Making money

- `find_routes` proposes routes, `rank_routes` and `rank_vehicles` show what earns and what does not.
- Distance pays. Buses do best at about 70 to 120 tiles, planes at 200 and more. Look at `road_distance` in the answer: a detour of many times the straight line loses money.
- Vehicles bought together share their orders. `set_orders` with `only_this: true` moves one of them to a better route and leaves the others alone.
- A train that waits for a full load blocks its platform. Turn that off with `set_full_load` where trains queue.
- `town_coverage` shows which part of a town no stop reaches, and where new bus stops pay most.
- A place served often gives more cargo. Many people waiting at a stop means that it needs more vehicles, or longer routes.

## Track

- Give each direction its own track and make it one-way with signals. One track for both directions works for a train or two and then jams.
- `signal_track` puts one-way signals along a whole track, `place_signal` a single one: every 6 to 10 tiles. A long stretch without signals is reserved whole by one train, and everyone else waits.
- Trains should wait before a junction, not on it. Put the last signal before a junction or crossing, and the next one behind it at least a train length further on.
- Never place a signal so that a waiting train blocks the exit of a station.
- No links between tracks of opposite directions, except where trains turn round on purpose.
- A platform must be as long as the train: a longer train loads very slowly.
- After you place signals, run `check_signals` over the area: it finds those where a waiting train would stand across a junction.
- Signals do not fit on tiles where tracks join or cross.

## When trains stand still

- `find_blocked_trains` tells who waits for whom, and `caught` names a ring that never dissolves. To look yourself, compare `train_status` twice, a few seconds apart. The first in the queue is the one that matters.
- A train at a red signal is normal for a while. Two trains that block each other are not: `reverse_train` on one of them can free both.
- Then change the track or the signals, so that it does not happen again.

## Vehicles

- Without a depot on the way, reliability falls to zero and vehicles break down all the time. Every road route needs a depot (`build_road_depot`), every rail line needs one for each direction (`build_depot_on_track`).
- `service_old_vehicles` renews vehicles past their age, `replace_engine` moves to a newer model.
- Buses need stops on both ends that supply and accept passengers. A stop covers 3 tiles around it. Stops joined to an airport or a train station share what those collect.
- Town authorities refuse to deal with a company they dislike. `plant_trees` in the town helps.
