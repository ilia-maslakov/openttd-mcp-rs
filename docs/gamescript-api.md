# GameScript API provenance

The stable `game/openttd_directorate` package was implemented from this repository and official OpenTTD documentation and declarations only.

Pinned OpenTTD revision used for API recording: `308e75d74d5a0c9df88a7e9c254006c767e8d700`.

## Official references consulted

- `GSAdmin` declaration: https://github.com/OpenTTD/OpenTTD/blob/308e75d74d5a0c9df88a7e9c254006c767e8d700/src/script/api/script_admin.hpp
  - `GSAdmin.Send(table)` sends JSON-convertible tables. Responses are chunked at 512 characters to remain under the documented GameScript/Admin payload threshold after envelope overhead.
- `GSEventController` and `GSEventAdminPort`: https://github.com/OpenTTD/OpenTTD/blob/308e75d74d5a0c9df88a7e9c254006c767e8d700/src/script/api/script_event.hpp and https://github.com/OpenTTD/OpenTTD/blob/308e75d74d5a0c9df88a7e9c254006c767e8d700/src/script/api/script_event_types.hpp
  - Admin messages arrive as `GSEvent.ET_ADMIN_PORT`; the bridge polls with a per-tick bound and converts through `GSEventAdminPort.Convert`.
- `GSRail`: https://docs.openttd.org/gs-api/classGSRail
  - Used for legality checks, construction, connectivity readback, vehicle infrastructure, and bounded rollback.
- `GSTestMode`: https://docs.openttd.org/gs-api/classGSTestMode
  - Preflight executes the full proposed build program in test mode without intentional mutation.
- `GSCompanyMode`: https://docs.openttd.org/gs-api/classGSCompanyMode
  - Mutating and company-scoped queries always use an explicit company.
- `GSMap`: https://docs.openttd.org/gs-api/classGSMap
  - Tile coordinate transforms and map-bound checks derive from the official API.
- `GSController`: https://docs.openttd.org/gs-api/classGSController
  - Defines lifecycle, bounded polling, save, and load behavior.
- `GSInfo`: https://docs.openttd.org/gs-api/classGSInfo
  - Defines the loadable package identity and version metadata.
- GameScript manual: https://wiki.openttd.org/en/Manual/Game%20script
- Script introduction: https://wiki.openttd.org/en/Development/Script/Introduction

## Stable package contract

- Public package directory: `game/openttd_directorate`
- Display name: `OpenTTD Directorate`
- Short name: `DRCT`
- Public version: `4`
- Controller: `OpenTTDDirectorate`
- Info class: `OpenTTDDirectorateInfo`
- Internal `D4_*` and `DIRECTORATE_M4_*` symbols are retained to preserve the independently accepted kernel and save envelope.

## Implemented assumptions

- Requests are JSON-converted tables containing `request_id`, `op`, and `payload`.
- Responses contain explicit boolean `ok` and are returned in correlated chunks.
- Planning is bounded and rejects caller-provided tile/path lists.
- `apply` supports mutation-free preflight, journalled commit, and created-assets-only rollback.
- Commissioning configures orders and vehicles only after topology and ownership checks.
- Verification supports plan, operation, and route targets; economic success requires observed positive revenue.
- Save/load preserves plans, operation journal entries, routes, and replay semantics within explicit bounds.

## Planning commands

Called through the `execute` tool. They belong to the `plan`, `apply`, and `commission` tools, which build a new railway from an intent.

- `list_industries` `{ cargo_label, role, limit? }`: industries that make (`role: "source"`) or take (`role: "destination"`) a cargo, with last month's production.
- `survey_sites` `{ industry_id, template, role?, policy? }`: places near an industry where a station template fits.
- `inspect_plan_curves` `{ plan_id }`: the curves of a compiled plan.
- `cancel_plan` `{ plan_id, revision }`: gives a plan up before anything is built.
- `commission_route` `{ plan_id, route_id, cargo_label? }`: what the `commission` tool calls.

## Truck commands

Called through the `execute` tool. They operate on roads, truck stops, and depots that already exist; they never build or remove infrastructure.

- `list_road_assets` (no params): the company's truck stations with supplied and accepted cargo, road depots, and a `road_network` number shared by assets that can reach one another.
- `launch_trucks` `{ launch_id, cargo_label, count, source_station_id?, destination_station_id?, depot_tile? }`: checks cargo and road connection, buys 1-20 trucks, sets full-load/unload orders, and starts them. Omitted stations are chosen only when exactly one fits; the depot defaults to the nearest connected one. Trucks go into the vehicle group `DRCT <launch_id>`, so repeating a `launch_id` returns the existing trucks instead of buying again. Use a new `launch_id` to add trucks. A company loan may be taken; `loan_added` reports it.
- `launch_buses` `{ launch_id, count, source_station_id, destination_station_id, depot_tile? }`: the same for passengers. Both bus stops must supply and accept passengers; buses run back and forth without waiting for a full load. `list_road_assets` marks each station `stop_type` as `truck` or `bus`.
- `truck_status` `{ launch_id? }`: state, position, load, and profit of that launch, or of all the company's road vehicles. Warnings: `stopped`, `stopped_in_depot`, `crashed`, `queued_near_station`, `jammed_at_station` (the same for over 6000 ticks), and `not_moving` (no movement seen for 740 ticks across repeated status calls).

One-way roads are not considered by the connection check. Engine check: `tests/integration/truck-fleet-engine-gate.mjs`.

## Rail commands for player-built track

Also called through `execute`. The player lays the track; these add stations, a depot, and a train. The three building commands only report the site and cost unless `dry_run` is `false`.

- `build_station_on_track` `{ industry_id, cargo_label, role, platform_length?, connected_station_id?, dry_run? }`: finds straight track near the industry that covers it and supplies (`role: "source"`) or accepts (`"destination"`) the cargo, prefers a dead end, and places a one-platform station there. An existing station that already serves the industry is returned instead. With `connected_station_id`, only track and stations on that station's line count, for industries served by several lines.
- `build_depot_on_track` `{ station_id, dry_run? }`: places a depot beside connected straight track, two tiles clear of curves and stations, so its exit is not a 90-degree turn. An existing connected depot is returned instead.
- `launch_train` `{ launch_id, cargo_label, source_station_id, destination_station_id, depot_tile, wagons?, dry_run? }`: checks that a train can get from depot to stations without a 90-degree turn, buys the strongest affordable engine and as many wagons as fit the platform, sets full-load/unload orders, and starts it. `launch_id` is idempotent, as for trucks.
- `train_status` `{ launch_id? }`: same report as `truck_status`.

- `remove_track` `{ x, y, track?, dry_run? }`: removes the company's plain rail on one tile, or only the piece given by its `GSRail.RailTrack` value. Stations, depots, bridges, tunnels, and road crossings are refused. Only checks unless `dry_run` is `false`.
- `reverse_train` `{ vehicle_id, dry_run? }` and `skip_train_order` `{ vehicle_id }`: turn a train around, or send it on to its next order.
- `build_station` `{ x, y, axis, platforms, platform_length, join_station_id?, rail_type?, dry_run? }`: a new rail station on free land, or more platforms for the station in `join_station_id`. `x`, `y` is its corner with the lowest coordinates; `axis` is `x` or `y`. Reports the cargo it would supply and accept.
- `lay_track` `{ x, y, steps, allow_junction?, rail_type?, dry_run? }`: lays track along moves such as `[["y+", 13], ["x-y+", 54]]`; a two-part move alternates and gives diagonal track. The first and last tile only set the direction. Moves that would make a 90-degree turn are refused, and so is touching existing track unless `allow_junction` is `true`. If a tile fails while building, the track laid by the call is removed again.
- `set_train_route` `{ vehicle_id, source_station_id, destination_station_id, dry_run? }`: replaces all orders of a train by a full load at the source and an unload at the destination, for example after a station was removed.
- `sell_train` `{ vehicle_id, dry_run? }`: call it until it answers `sold`. The first call sends the train to a depot (`going_to_depot`) or stops it there (`stopped_in_depot`).
- `service_old_vehicles` `{ vehicle_type?, dry_run? }`: calls in the vehicles past their maximum age, so that the company's autorenew replaces them in the depot.
- `set_train_stops` `{ vehicle_id, station_ids, dry_run? }`: replaces all orders of a train by a call at each of 2 to 32 stations in turn.
- `list_engines` `{ vehicle_type? }` and `replace_engine` `{ vehicle_type?, from_engine, to_engine, send_to_depot?, dry_run? }`: `vehicle_type` is `train` (default), `road`, `aircraft`, or `ship`. Turns on autoreplace for one model; each vehicle is swapped when it visits a depot. Vehicles other than trains are sent there at once unless `send_to_depot` is `false`; `not_sent` lists those that found none.
- `add_wagons` `{ vehicle_id, cargo_label, wagons }`: call it twice. The first call sends the train to a depot (`going_to_depot`); once it has stopped there, the second buys the wagons and starts it again. Refused if the route does not supply and accept the cargo or the platforms are too short.
- `place_signal` `{ x, y, from_x, from_y, one_way?, dry_run? }`: one path signal for trains arriving from the neighbouring tile, for example at the exits of a passing loop.
- `protect_line` `{ station_id, dry_run? }`: puts a two-way path signal outside every platform end of all stations on the connected network, so a train leaves only after its whole way to a free platform is reserved. Ends that open straight into a junction cannot hold a signal and are listed as `junction_at_platform`.

The connection check ignores signals. `launch_train` refuses with `shared_track` when the line meets or crosses another line whose platforms have no such signals; `allow_shared_track: true` overrides this.

`list_subsidies` (no params) lists offered and awarded subsidies with cargo, both ends, distance, last month's production, and expiry date.

## Aircraft commands

- `list_airports` (no params): the company's airports, whether they supply and accept passengers, and whether the runway is too short for large aircraft.
- `launch_aircraft` `{ launch_id, count, source_station_id, destination_station_id, dry_run? }`: buys the best passenger plane both airports can take and flies it between them. Only checks unless `dry_run` is `false`; `launch_id` is idempotent.
- `aircraft_status` `{ launch_id? }`: same report as `truck_status`.
- `list_docks`: company docks and ship depots, and industries with a dock of their own such as oil rigs.
- `build_airport` `{ x, y, airport_type?, dry_run? }`: builds the named type (as for `upgrade_airport`), or by default the large airport, or the small one if that is all there is, with its northern corner on this tile.
- `build_road_stop` `{ x, y, axis, stop_type, join_station_id?, dry_run? }`: a drive-through `bus` or `truck` stop on a straight road tile; `axis` is the direction of the road, `x` or `y`.
- `plant_trees` `{ x0, y0, x1, y1, dry_run? }`: one tree on each bare tile of the area, which is what improves a town's opinion. At most 1200 tiles and 250 trees a call.
- `upgrade_airport` `{ station_id, airport_type, x?, y?, dry_run? }`: replaces the airport with a `metropolitan` (6×6), `international` (7×7) or `intercontinental` (9×11) one. The station and the orders of its planes stay; the old airport returns if the new one cannot be built.
- `demolish_houses` `{ x0, y0, x1, y1, dry_run? }`: takes down the houses inside the area; refused for more than two house tiles.
- `level_land` `{ x0, y0, x1, y1, dry_run? }`: brings the area to the height of the first corner, as dragging the level tool does. At most 400 tiles.

These four only check unless `dry_run` is `false`, and the first three report the nearest town's rating.

- `build_dock` `{ x, y, dry_run? }` on a coast slope and `build_ship_depot` `{ x, y, axis, dry_run? }` on two water tiles (`axis` is `x` or `y`). Both only check unless `dry_run` is `false`.
- `launch_ships` `{ launch_id, cargo_label, count, source_industry_id | source_station_id, destination_station_id, depot_tile?, dry_run? }`: full load at the source, unload at the destination. The water route itself is not checked. `ship_status` reports like `truck_status`.

## Station changes

Both only check unless `dry_run` is `false`.

- `replace_order_station` `{ vehicle_id, from_station_id, to_station_id, dry_run? }`: swaps a station in the orders of a vehicle and every vehicle sharing them. The new station must be of the right kind, connected to the rest of the route, and accept the cargo where the order unloads.
- `remove_station` `{ station_id, airport_only?, dry_run? }`: removes a station of a single kind. Refused with `station_in_use` while any vehicle has it in its orders, and for stations that combine several kinds. With `airport_only: true` only the airport goes, once no plane has the station in its orders.
- `rail_type` in `lay_track`, `build_station`, and `build_rail_bridge` is a rail type number and is meant for a separate network such as maglev. The default is electric rail.
- `build_rail_bridge` `{ x0, y0, x1, y1, rail_type?, dry_run? }`: the fastest rail bridge between two ramp tiles in one row or column, on electric rail where there is any. Connect it with `lay_track`, which takes a ramp as its first or last tile.
- `launch_train` also takes `via_station_id`: the train then stops there on the way out and back. Passenger and mail trains load at every stop and never wait for a full load.
- `electrify_rail` `{ dry_run? }`: converts all of the company's ordinary rail, depots, and platforms to electric rail; other trains keep running on it. Only reports the cost unless `dry_run` is `false`.
- `set_full_load` `{ vehicle_id, station_id, full_load, load_at_destination? }`: whether the vehicle and all sharing its orders wait for a full load there. Turn it off where waiting vehicles block a stop that others need for unloading. `load_at_destination: true` also lets a vehicle load at a station where it so far only unloads.

## Roads

All only check unless `dry_run` is `false`. A finished stretch stays when a later one fails, so the same call can be repeated.

- `build_road` `{ x, y, steps, dry_run? }`: a road along moves such as `[["x+", 5], ["y-", 3]]`. `ERR_LAND_SLOPED_WRONG` usually means a turn, or an end, on a slope.
- `build_road_route` `{ x0, y0, x1, y1, dry_run? }`: finds a road between two tiles and builds what is missing. It prefers existing roads, crosses track only straight, and does not build bridges or tunnels. Reports the `corners`, so check them for a detour before building.
- `build_road_bridge` `{ x0, y0, x1, y1, dry_run? }`: the fastest road bridge between two ramp tiles in one row or column.
- `build_road_depot` `{ x, y, front_x, front_y, dry_run? }`: a depot that opens onto the neighbouring road tile.
- `build_tunnel` `{ x, y, transport, rail_type?, dry_run? }`: a `road` or `rail` tunnel from a tile that slopes straight up into a hill. The game decides where it comes out.

## Vehicles of any kind

All only check unless `dry_run` is `false`.

- `clone_vehicle` `{ launch_id, vehicle_id, count, share_orders?, depot_tile?, dry_run? }`: buys 1-20 copies and starts them. The copies form the group `DRCT <launch_id>`, so repeating a `launch_id` returns them instead of buying again. Without `depot_tile` the nearest depot that reaches the first stop is used; a given one is not checked for a connection.
- `send_to_depot` `{ vehicle_ids, stop?, dry_run? }`: calls up to 64 vehicles in for a service, or with `stop: true` to wait there.
- `start_vehicles` `{ vehicle_ids, dry_run? }`: starts vehicles that stand still.
- `sell_vehicle` `{ vehicle_id, dry_run? }`: the first call sends it to a depot, a later one sells it there.

## Reports and estimates

These never change the game.

- `rank_vehicles` `{ vehicle_type?, order?, problems_only?, limit? }`: vehicles by last year's profit, `worst` (default) or `best` first, at least two years old. `problems_only` lists every vehicle with a problem instead: `over_age`, `low_reliability`, `loss_last_year`, `lost_station`, `too_few_stops`, `stopped`, `stopped_in_depot`, `crashed`. `problem_counts` covers the whole fleet.
- `rank_routes` `{ vehicle_type?, order?, limit? }`: the same for vehicles that serve the same stations, by profit per vehicle.
- `find_routes` `{ cargo_label?, vehicle_type?, min_distance?, max_distance?, limit? }`: pairs of towns and industries by estimated yearly profit. It does not look at roads, rails, or the stations already there. `vehicle_type` is `road` by default.
- `estimate_route` `{ cargo_label, distance, monthly_cargo, monthly_back?, vehicle_type? }`: the same estimate for one route.

The estimates are for comparing routes. They assume the best model on sale, trains of 9 wagons, full vehicles, no queues, and a detour of 25 percent on the ground; a new station gets 60 percent of what an industry has left over, or 10 percent of a town.
