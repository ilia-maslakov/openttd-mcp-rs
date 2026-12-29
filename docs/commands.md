# Commands

Each one runs through the `execute` tool, as `{"command": "launch_buses", "company_id": 0, "params": { ... }}`. `?` marks an optional param. `x`, `y` are tile coordinates. The company you play is usually 0; station and vehicle ids come from the list and status commands.

## Planning commands

They belong to the `plan`, `apply`, and `commission` tools, which build a new railway from an intent.

- `list_industries` `{ cargo_label, role, limit? }`: industries that make (`role: "source"`) or take (`role: "destination"`) a cargo, with last month's production.
- `survey_sites` `{ industry_id, template, role?, policy? }`: places near an industry where a station template fits.
- `inspect_plan_curves` `{ plan_id }`: the curves of a compiled plan.
- `cancel_plan` `{ plan_id, revision }`: gives a plan up before anything is built.
- `commission_route` `{ plan_id, route_id, cargo_label? }`: what the `commission` tool calls.

## Buses and trucks

They use roads, stops, and depots that already exist, and act at once: there is no `dry_run`.

- `list_road_assets` (no params): the company's truck stations with supplied and accepted cargo, road depots, and a `road_network` number shared by assets that can reach one another.
- `launch_trucks` `{ launch_id, cargo_label, count, source_station_id?, destination_station_id?, depot_tile? }`: checks cargo and road connection, buys 1-20 trucks, sets full-load/unload orders, and starts them. Omitted stations are chosen only when exactly one fits; the depot defaults to the nearest connected one. Trucks go into the vehicle group `DRCT <launch_id>`, so repeating a `launch_id` returns the existing trucks instead of buying again. Use a new `launch_id` to add trucks. A company loan may be taken; `loan_added` reports it.
- `launch_buses` `{ launch_id, count, source_station_id, destination_station_id, depot_tile? }`: the same for passengers. Both bus stops must supply and accept passengers; buses run back and forth without waiting for a full load. `list_road_assets` marks each station `stop_type` as `truck` or `bus`.
- `truck_status` `{ launch_id? }`: state, position, load, and profit of that launch, or of all the company's road vehicles. Warnings: `stopped`, `stopped_in_depot`, `crashed`, `queued_near_station`, `jammed_at_station` (the same for over 6000 ticks), and `not_moving` (no movement seen for 740 ticks across repeated status calls).

The connection check does not look at one-way roads.

## Trains

Commands with `dry_run` only check and tell the cost unless it is `false`. `rail_type` is a rail type number for a separate network such as maglev, as `list_engines` shows it for each engine; the default is electric rail.

- `build_station_on_track` `{ industry_id, cargo_label, role, platform_length?, connected_station_id?, dry_run? }`: finds straight track near the industry that covers it and supplies (`role: "source"`) or accepts (`"destination"`) the cargo, prefers a dead end, and places a one-platform station there. An existing station that already serves the industry is returned instead. With `connected_station_id`, only track and stations on that station's line count, for industries served by several lines.
- `build_depot_on_track` `{ station_id, dry_run? }`: places a depot beside connected straight track, two tiles clear of curves and stations, so its exit is not a 90-degree turn. An existing connected depot is returned instead.
- `build_rail_depot` `{ x, y, front_x?, front_y?, dry_run? }`: a depot beside the line at a chosen place. With `front_x`, `front_y` it stands on `x`, `y` and opens onto that track; without them the nearest good place within 12 tiles is taken. Trains look for a service only close to where they pass, so a long line needs one every 30 to 40 tiles and on the track of each direction.
- `launch_train` `{ launch_id, cargo_label, source_station_id, destination_station_id, depot_tile, via_station_id?, wagons?, allow_shared_track?, dry_run? }`: checks that a train can get from depot to stations without a 90-degree turn, buys the strongest affordable engine and as many wagons as fit the platform, sets full-load/unload orders, and starts it. Repeating a `launch_id` never buys twice. With `via_station_id` the train also stops there on the way out and back. Passenger and mail trains load at every stop and never wait for a full load. Refused with `shared_track` when the line meets another line whose platforms have no signals; `allow_shared_track: true` overrides this. The connection check ignores signals.
- `train_status` `{ launch_id? }`: the same report as `truck_status`.
- `remove_track` `{ x, y, track?, dry_run? }`: removes the company's plain rail on one tile, or only the piece `track`: 1 runs along x, 2 along y, and the curves are 4 (north), 8 (south), 16 (west), and 32 (east). Stations, depots, bridges, tunnels, and road crossings are refused.
- `reverse_train` `{ vehicle_id, dry_run? }`: turns a train around at once, unless `dry_run` is `true`. It can clear a jam.
- `skip_train_order` `{ vehicle_id }`: sends a train on to its next order at once.
- `build_station` `{ x, y, axis, platforms, platform_length, join_station_id?, rail_type?, dry_run? }`: a new rail station on free land, or more platforms for the station in `join_station_id`. `x`, `y` is its corner with the lowest coordinates; `axis` is `x` or `y`. Reports the cargo it would supply and accept.
- `lay_track` `{ x, y, steps, allow_junction?, rail_type?, dry_run? }`: lays track along moves such as `[["y+", 13], ["x-y+", 54]]`; a two-part move alternates and gives diagonal track. The first and last tile only set the direction. Moves that would make a 90-degree turn are refused, and so is touching existing track unless `allow_junction` is `true`. If a tile fails while building, the track laid by the call is removed again.
- `build_rail_route` `{ x0?, y0?, x1?, y1?, from_station_id?, to_station_id?, rail_type?, dry_run? }`: finds a way for a new track between two tiles or stations and lays it, around obstacles or over them by bridges of up to 12 tiles. An end is a tile (`x0`, `y0`) that stays as it is, such as the end of a track, or a station (`from_station_id`), where a free platform end is chosen. It uses free land only and never joins other track on the way. Reports the `corners` and `bridges`, so check them for a detour. If a piece fails, all is taken back. One such track serves one train; add signals and a second track for more.
- `set_train_route` `{ vehicle_id, source_station_id, destination_station_id, dry_run? }`: replaces all orders of a train by a full load at the source and an unload at the destination, for example after a station was removed.
- `sell_train` `{ vehicle_id, dry_run? }`: call it until it answers `sold`. The first call sends the train to a depot (`going_to_depot`) or stops it there (`stopped_in_depot`).
- `set_train_stops` `{ vehicle_id, station_ids, dry_run? }`: replaces all orders of a train by a call at each of 2 to 32 stations in turn.
- `add_wagons` `{ vehicle_id, cargo_label, wagons }`: call it twice. The first call sends the train to a depot (`going_to_depot`); once it has stopped there, the second buys the wagons and starts it again. Refused if the route does not supply and accept the cargo or the platforms are too short.
- `place_signal` `{ x, y, from_x, from_y, one_way?, dry_run? }`: one path signal for trains arriving from the neighbouring tile `from_x`, `from_y`. With `one_way: true` trains can no longer run the other way. A tile where tracks join or cross cannot hold a signal. To take a signal away, remove the track piece and lay it again.
- `signal_track` `{ x, y, from_x, from_y, spacing?, max_tiles?, one_way?, dry_run? }`: path signals along a whole track, in the direction from `from_x`, `from_y` to `x`, `y`, until the next switch, station, or end. They are one-way unless `one_way` is `false`. `spacing` (default 8) must be at least the length of the longest train; behind a join the next signal keeps that distance too, and one goes right before a join. Existing signals stay. Look for trains running the other way first: they would be locked in.
- `check_signals` `{ x0, y0, x1, y1, train_tiles? }`: signals where a waiting train would reach back over a junction and lock others in, the tightest first: `blocks` is the junction, `room_tiles` the free track before it. Never changes the game. Without `train_tiles` the longest train of each rail type counts. At most 16384 tiles a call.
- `find_blocked_trains` (no params): the trains that stand on the line and who holds each of them (`held_by`). `caught` are those that hold each other in a ring and never get free by themselves; `reverse_train` on one of them can help. An empty `held_by` means that the reason is not clear. Never changes the game.
- `list_waypoints` (no params): the company's rail waypoints.
- `build_waypoint` `{ x, y, name?, dry_run? }`: a waypoint on a straight track without a signal. Trains pass it without a stop; put it into `set_orders` to lead them round a busy place.
- `build_rail_bridge` `{ x0, y0, x1, y1, rail_type?, dry_run? }`: the fastest rail bridge between two ramp tiles in one row or column, on electric rail where there is any. Connect it with `lay_track`, which takes a ramp as its first or last tile.
- `electrify_rail` `{ dry_run? }`: converts all of the company's ordinary rail, depots, and platforms to electric rail; other trains keep running on it. Only reports the cost unless `dry_run` is `false`.
- `protect_line` `{ station_id, dry_run? }`: puts a two-way path signal outside every platform end of all stations on the connected network, so a train leaves only after its whole way to a free platform is reserved. Ends that open straight into a junction cannot hold a signal and are listed as `junction_at_platform`.

## Aircraft and ships

Commands with `dry_run` only check and tell the cost unless it is `false`.

- `list_airports` (no params): the company's airports, whether they supply and accept passengers, and whether the runway is too short for large aircraft.
- `launch_aircraft` `{ launch_id, count, source_station_id, destination_station_id, dry_run? }`: buys the best passenger plane both airports can take and flies them between the two. Repeating a `launch_id` never buys twice.
- `aircraft_status` `{ launch_id? }`: the same report as `truck_status`.
- `list_docks` (no params): company docks and ship depots, and industries with a dock of their own such as oil rigs.
- `build_airport` `{ x, y, airport_type?, dry_run? }`: builds the named type (as for `upgrade_airport`), or by default the large airport, or the small one if that is all there is, with its northern corner on this tile.
- `upgrade_airport` `{ station_id, airport_type, x?, y?, dry_run? }`: replaces the airport with a `metropolitan` (6×6), `international` (7×7) or `intercontinental` (9×11) one. The station and the orders of its planes stay; the old airport returns if the new one cannot be built.

- `build_dock` `{ x, y, dry_run? }`: a dock on a coast slope.
- `build_ship_depot` `{ x, y, axis, dry_run? }`: a ship depot on two water tiles; `axis` is `x` or `y`.
- `build_canal` `{ x0, y0, x1, y1, dry_run? }`: canals on the flat, free tiles of an area. Water that is there already stays.
- `build_lock` `{ x, y, dry_run? }`: a lock on the middle tile of a slope, with a flat tile before and behind it.
- `launch_ships` `{ launch_id, cargo_label, count, source_industry_id | source_station_id, destination_station_id, depot_tile?, dry_run? }`: full load at the source, unload at the destination. The water route itself is not checked.
- `ship_status` `{ launch_id? }`: the same report as `truck_status`.

## Towns and land

All only check unless `dry_run` is `false`.

- `list_towns` `{ name?, limit?, offset? }`: towns by population, with the opinion they have of the company, what they made last month and how much of it was carried, and the company's stations nearby. At most 60 a call.
- `town_action` `{ town_id, action, dry_run? }`: pays the town for `small_campaign`, `medium_campaign`, or `large_campaign` (better station ratings), `fund_buildings` (three months of growth), `build_statue`, `rebuild_roads` (blocks its roads for months), or `buy_rights`.
- `plant_trees` `{ x0, y0, x1, y1, dry_run? }`: one tree on each bare tile of the area, which is what improves a town's opinion. At most 1200 tiles and 250 trees a call.
- `demolish_houses` `{ x0, y0, x1, y1, dry_run? }`: takes down the houses inside the area; refused for more than two house tiles.
- `level_land` `{ x0, y0, x1, y1, dry_run? }`: brings the area to the height of the first corner, as dragging the level tool does. At most 400 tiles.
- `change_height` `{ x, y, direction, corner?, dry_run? }`: one tile a step `up` or `down`, or only its `corner`: `n`, `e`, `s`, or `w`. The land around follows where a slope would get too steep.
- `town_coverage` `{ town_id, min_houses?, limit? }`: how many house tiles of a town the company's bus stops and train stations reach, and the `sites` where new bus stops would reach the most others, ready for `build_road_stop`. A site must add `min_houses` (default 8). Never changes the game. At most 20 sites a call.
- `list_industry_types` `{ cargo_label? }`: the kinds of industry, what each takes and makes, and the price to fund one.
- `fund_industry` `{ industry_type, x?, y?, dry_run? }`: builds an industry with its northern corner at `x`, `y`. Without a place the game looks for one itself where `can_prospect` is true, which costs the money even if it finds none.

## Stations and orders

All only check unless `dry_run` is `false`.

- `get_orders` `{ vehicle_id }`: the orders of a vehicle, how it loads and unloads at each stop, and the vehicles that share them. A stop without a `station_id` leads to a station that is gone.
- `set_orders` `{ vehicle_id, stops?, only_this?, dry_run? }`: replaces all orders, for the vehicle and every vehicle sharing them. `stops` has 2-16 entries such as `{"station_id": 5, "load": "full", "unload": "none"}`; `load` is `default`, `full` (any cargo), `full_all`, or `none`, and `unload` is `default`, `unload`, `transfer`, or `none`. A train entry may also be `{"waypoint_id": 7}`. For any vehicle an entry may be a jump, `{"if": "load_percentage", "compare": "less_than", "value": 50, "jump_to": 0}`: `if` is `always`, `load_percentage`, `reliability`, `max_speed`, `age`, `remaining_lifetime`, or `requires_service`, `compare` is `equals`, `not_equals`, `less_than`, `less_equals`, `more_than`, `more_equals`, `is_true`, or `is_false`, and `jump_to` counts the entries from 0. With `only_this: true` the vehicle leaves the group and the others keep their orders; without `stops` it then only gets a copy of its own. Depot orders in the old list are dropped.
- `replace_order_station` `{ vehicle_id, from_station_id, to_station_id, dry_run? }`: swaps a station in the orders of a vehicle and every vehicle sharing them. The new station must be of the right kind, connected to the rest of the route, and accept the cargo where the order unloads.
- `remove_station` `{ station_id, airport_only?, dry_run? }`: removes a station of a single kind. Refused with `station_in_use` while any vehicle has it in its orders, and for stations that combine several kinds. With `airport_only: true` only the airport goes, once no plane has the station in its orders.
- `set_full_load` `{ vehicle_id, station_id, full_load, load_at_destination? }`: whether the vehicle and all sharing its orders wait for a full load there. Turn it off where waiting vehicles block a stop that others need for unloading. `load_at_destination: true` also lets a vehicle load at a station where it so far only unloads.

## Roads

All only check unless `dry_run` is `false`. A finished stretch stays when a later one fails, so the same call can be repeated.

- `build_road` `{ x, y, steps, dry_run? }`: a road along moves such as `[["x+", 5], ["y-", 3]]`. `ERR_LAND_SLOPED_WRONG` usually means a turn, or an end, on a slope.
- `build_road_route` `{ x0, y0, x1, y1, dry_run? }`: finds a road between two tiles and builds what is missing. It prefers existing roads, crosses track only straight, and does not build bridges or tunnels. Reports the `corners`, so check them for a detour before building.
- `build_road_bridge` `{ x0, y0, x1, y1, dry_run? }`: the fastest road bridge between two ramp tiles in one row or column.
- `build_road_stop` `{ x, y, axis, stop_type, join_station_id?, dry_run? }`: a drive-through `bus` or `truck` stop on a straight road tile; `axis` is the direction of the road, `x` or `y`.
- `build_road_depot` `{ x, y, front_x, front_y, dry_run? }`: a depot that opens onto the neighbouring road tile.
- `build_tunnel` `{ x, y, transport, rail_type?, dry_run? }`: a `road` or `rail` tunnel from a tile that slopes straight up into a hill. The game decides where it comes out.

## Vehicles of any kind

All only check unless `dry_run` is `false`.

- `clone_vehicle` `{ launch_id, vehicle_id, count, share_orders?, depot_tile?, dry_run? }`: buys 1-20 copies and starts them. The copies form the group `DRCT <launch_id>`, so repeating a `launch_id` returns them instead of buying again. Without `depot_tile` the nearest depot that reaches the first stop is used; a given one is not checked for a connection.
- `send_to_depot` `{ vehicle_ids, stop?, dry_run? }`: calls up to 64 vehicles in for a service, or with `stop: true` to wait there.
- `start_vehicles` `{ vehicle_ids, dry_run? }`: starts vehicles that stand still.
- `list_engines` `{ vehicle_type? }`: the models the company uses, with their vehicles, and all models on sale. `vehicle_type` is `train` (default), `road`, `aircraft`, or `ship`.
- `replace_engine` `{ vehicle_type?, from_engine, to_engine, group_id?, send_to_depot?, dry_run? }`: turns on autoreplace for one model, in the whole company or only in the group `group_id`; each vehicle is swapped when it visits a depot. Vehicles other than trains are sent there at once unless `send_to_depot` is `false`; `not_sent` lists those that found none.
- `service_old_vehicles` `{ vehicle_type?, dry_run? }`: calls in the vehicles past their maximum age, so that the company's autorenew replaces them in the depot.
- `sell_vehicle` `{ vehicle_id, dry_run? }`: the first call sends it to a depot, a later one sells it there.
- `sell_vehicles` `{ group_id?, vehicle_type?, x0?, y0?, x1?, y1?, all?, dry_run? }`: sells many at once: a group with its subgroups, the vehicles whose orders call at a station inside an area, or with `all: true` the whole fleet; `vehicle_type` leaves only one type, and all that is given must hold. Vehicles can only be sold in a depot, so repeat the call until `left` is 0: each one sells those that have arrived and sends the rest. `stuck` names those that find no depot.
- `refit_vehicle` `{ vehicle_id, cargo_label, dry_run? }`: call it twice. The first call sends the vehicle to a depot; once it has stopped there, the second refits it for the other cargo and starts it again. Its orders stay, so check that the stations handle the new cargo.

## Vehicle groups

All but `list_groups` only check unless `dry_run` is `false`. Each purchase has a group `DRCT <launch_id>`, which keeps a repeated launch from buying twice and tells the status commands which vehicles to show. Such a group cannot be renamed, so put it under a group of your own to tidy up.

- `list_groups` `{ vehicle_type?, name?, parent_id?, limit?, offset? }`: groups with the number of vehicles, subgroups, and profit. `name` is a part of the name; a `parent_id` of -1 leaves only the groups at the top. At most 100 a call.
- `create_group` `{ name, vehicle_type, parent_id?, dry_run? }`: a new group, at the top or under another one. An existing one of that name is returned instead. `vehicle_type` is `train`, `road`, `aircraft`, or `ship`.
- `rename_group` `{ group_id, name, dry_run? }`: refused with `launch_group` for the groups of purchases.
- `nest_groups` `{ group_ids, parent_id, dry_run? }`: puts up to 64 groups under another, or with a `parent_id` of -1 back at the top.
- `move_to_group` `{ vehicle_ids, group_id, dry_run? }`: moves up to 64 vehicles; a `group_id` of -1 takes them out of any group. Vehicles moved out of the group of their purchase no longer appear under its `launch_id`.
- `delete_group` `{ group_id, dry_run? }`: only an empty group without subgroups.

## Taking things down

All only check unless `dry_run` is `false`, and all are refused for what the company does not own. Whether a road, depot, or bridge is still needed by a route is not checked.

- `remove_signal` `{ x, y, from_x?, from_y?, dry_run? }`: the signals of one tile, or only the one for trains that come from the neighbouring tile `from_x`, `from_y`.
- `remove_road` `{ x, y, steps?, dry_run? }`: whole road tiles, one or along moves such as `[["x+", 5]]`. Town roads, crossings, stops, and bridges stay.
- `remove_road_stop` `{ x, y, dry_run? }`: one bus or truck stop of a station. The last one is refused with `station_in_use` while vehicles have the station in their orders.
- `remove_depot` `{ x, y, dry_run? }`: a rail, road, or ship depot without vehicles inside.
- `remove_bridge` `{ x, y, dry_run? }`: a bridge or tunnel, named by either end.

## Reports and estimates

These never change the game.

- `list_stations` `{ name?, station_type?, cargo_label?, unserved_only?, limit?, offset? }`: the company's stations with waiting cargo, ratings, and the number of vehicles that call there, the most cargo waiting first. `name` is a part of the name, `cargo_label` leaves only stations that handle that cargo, `station_type` is `train`, `bus`, `truck`, `airport`, or `dock`. At most 80 a call.
- `map_area` `{ x0, y0, x1, y1, rails? }`: a part of the map as text, one sign for each tile and one row for each y, with a legend. With `rails: true` also every piece of track: `x`, `y`, or a corner piece `n` (joins the sides x- and y-), `s` (x+ and y+), `w` (x+ and y-), `e` (x- and y+). A signal follows as `[y+]`, the side its trains come from, with `!` when it is one-way and `b` when it is a block signal. At most 2048 tiles, 128 wide.
- `tile_info` `{ x, y }`: one tile in full: what it is, owner, height, slope, closest town, station or industry, track, signals, and the other end of a bridge or tunnel.
- `rank_vehicles` `{ vehicle_type?, order?, problems_only?, limit? }`: vehicles by last year's profit, `worst` (default) or `best` first, at least two years old. `problems_only` lists every vehicle with a problem instead: `over_age`, `low_reliability`, `loss_last_year`, `lost_station`, `too_few_stops`, `stopped`, `stopped_in_depot`, `crashed`. `problem_counts` covers the whole fleet.
- `rank_routes` `{ vehicle_type?, order?, limit? }`: the same for vehicles that serve the same stations, by profit per vehicle.
- `list_subsidies` (no params): offered and awarded subsidies with cargo, both ends, distance, last month's production, and expiry date.
- `find_routes` `{ cargo_label?, vehicle_type?, min_distance?, max_distance?, limit? }`: pairs of towns and industries by estimated yearly profit. It does not look at roads, rails, or the stations already there. `vehicle_type` is `road` by default.
- `estimate_route` `{ cargo_label, distance, monthly_cargo, monthly_back?, vehicle_type? }`: the same estimate for one route.

The estimates are for comparing routes. They assume the best model on sale, trains of 9 wagons, full vehicles, no queues, and a detour of 25 percent on the ground; a new station gets 60 percent of what an industry has left over, or 10 percent of a town.
