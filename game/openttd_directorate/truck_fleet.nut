/* Truck operation on infrastructure the player already built: discovery of truck
 * stops and depots, one-shot fleet launch, and status. Nothing here builds or
 * removes roads, stops, or depots. */

D4_TRUCK_MAX_COUNT <- 20;
D4_TRUCK_MAX_ASSETS <- 32;
D4_TRUCK_MAX_ROAD_TILES <- 20000;
D4_TRUCK_MAX_LAUNCH_ID_LEN <- 24;
D4_TRUCK_GROUP_PREFIX <- "DRCT ";
D4_TRUCK_STALL_TICKS <- 740;
D4_TRUCK_QUEUE_DISTANCE <- 8;
D4_TRUCK_JAM_TICKS <- 6000;

/* Last observed movement per vehicle. Session-only: a reload just restarts the clock. */
D4_truck_samples <- {};

function D4_TruckFail(code, detail, payload = null) {
	return { ok = false, payload = payload == null ? {} : payload, error = D4_Error(code, detail) };
}

function D4_SelectRoadType() {
	if (GSRoad.IsRoadTypeAvailable(GSRoad.ROADTYPE_ROAD)) { GSRoad.SetCurrentRoadType(GSRoad.ROADTYPE_ROAD); return true; }
	local types = GSRoadTypeList(GSRoad.ROADTRAMTYPES_ROAD);
	for (local t = types.Begin(); !types.IsEnd(); t = types.Next()) {
		if (GSRoad.IsRoadTypeAvailable(t)) { GSRoad.SetCurrentRoadType(t); return true; }
	}
	return false;
}

function D4_RoadTypeAt(tile) {
	local types = GSRoadTypeList(GSRoad.ROADTRAMTYPES_ROAD);
	for (local t = types.Begin(); !types.IsEnd(); t = types.Next()) if (GSRoad.HasRoadType(tile, t)) return t;
	return null;
}

function D4_TruckStopTiles(station_id, stop_type) {
	local out = [];
	local tiles = GSTileList_StationType(station_id, stop_type);
	for (local t = tiles.Begin(); !tiles.IsEnd() && out.len() < 64; t = tiles.Next()) out.append(t);
	return out;
}

function D4_StationSuppliesCargo(stop_tiles, cargo) {
	local radius = GSStation.GetCoverageRadius(D4_StopTypeAt(stop_tiles[0]));
	foreach (tile in stop_tiles) if (GSTile.GetCargoProduction(tile, cargo, 1, 1, radius) > 0) return true;
	return false;
}

function D4_StationAcceptsCargo(station_id, cargo) {
	return GSCargoList_StationAccepting(station_id).HasItem(cargo);
}

function D4_StopTypeAt(tile) {
	return GSStation.HasStationType(GSStation.GetStationID(tile), GSStation.STATION_TRUCK_STOP) ? GSStation.STATION_TRUCK_STOP : GSStation.STATION_BUS_STOP;
}

function D4_CompanyTruckStations(stop_type = GSStation.STATION_TRUCK_STOP) {
	local out = [];
	local stations = GSStationList(stop_type);
	for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next()) {
		local tiles = D4_TruckStopTiles(id, stop_type);
		if (tiles.len() > 0) out.append({ station_id = id, tiles = tiles, stop_type = stop_type });
	}
	return out;
}

function D4_CompanyRoadDepots() {
	local out = [];
	local depots = GSDepotList(GSTile.TRANSPORT_ROAD);
	for (local tile = depots.Begin(); !depots.IsEnd(); tile = depots.Next()) {
		if (GSRoad.IsRoadDepotTile(tile) && D4_RoadTypeAt(tile) != null) out.append(tile);
	}
	return out;
}

/* Breadth-first walk along connected road. `groups` is an array of tile sets; the
 * walk ends once every set has a reached tile, so the first tile found per set is
 * the nearest one. One-way roads are not considered. */
function D4_RoadReach(company_id, start_tiles, groups) {
	local result = { found = array(groups.len(), null), limit_hit = false };
	local visited = {};
	local queue = [];
	foreach (tile in start_tiles) { visited[tile] <- true; queue.append([tile, 0]); }
	local missing = groups.len();
	local offsets = [1, -1, GSMap.GetMapSizeX(), -GSMap.GetMapSizeX()];
	for (local head = 0; head < queue.len(); head++) {
		if (head >= D4_TRUCK_MAX_ROAD_TILES) { result.limit_hit = true; break; }
		local tile = queue[head][0];
		local distance = queue[head][1];
		foreach (i, group in groups) {
			if (result.found[i] == null && tile in group) {
				result.found[i] = { tile = tile, distance = distance };
				missing--;
			}
		}
		if (missing == 0) break;
		foreach (offset in offsets) {
			local next = tile + offset;
			if (next in visited || !GSMap.IsValidTile(next) || !GSRoad.AreRoadTilesConnected(tile, next)) continue;
			if (GSTile.IsStationTile(next) && GSTile.GetOwner(next) != company_id) continue;
			visited[next] <- true;
			queue.append([next, distance + 1]);
		}
		local other = null;
		if (GSBridge.IsBridgeTile(tile)) other = GSBridge.GetOtherBridgeEnd(tile);
		else if (GSTunnel.IsTunnelTile(tile)) other = GSTunnel.GetOtherTunnelEnd(tile);
		if (other != null && !(other in visited)) {
			visited[other] <- true;
			queue.append([other, distance + GSMap.DistanceManhattan(tile, other)]);
		}
	}
	return result;
}

function D4_TileSet(tiles) {
	local out = {};
	foreach (tile in tiles) out[tile] <- true;
	return out;
}

function D4_NearbyIndustries(stop_tiles) {
	local radius = GSStation.GetCoverageRadius(D4_StopTypeAt(stop_tiles[0]));
	local seen = {};
	local out = [];
	foreach (tile in stop_tiles) {
		local p = D4_FromTile(tile);
		for (local dx = -radius; dx <= radius; dx++) for (local dy = -radius; dy <= radius; dy++) {
			local q = D4_Point(p.x + dx, p.y + dy);
			if (!D4_IsPointOnMap(q)) continue;
			local id = GSIndustry.GetIndustryID(D4_ToTile(q));
			if (!GSIndustry.IsValidIndustry(id) || id in seen) continue;
			seen[id] <- true;
			if (out.len() < 8) out.append({ industry_id = id, name = GSIndustry.GetName(id) });
		}
	}
	return out;
}

function D4_ListRoadAssets(company_id) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	local all_stations = D4_CompanyTruckStations();
	foreach (station in D4_CompanyTruckStations(GSStation.STATION_BUS_STOP)) all_stations.append(station);
	local all_depots = D4_CompanyRoadDepots();
	local truncated = all_stations.len() > D4_TRUCK_MAX_ASSETS || all_depots.len() > D4_TRUCK_MAX_ASSETS;
	local assets = [];
	local stations = [];
	local depots = [];
	local cargoes = GSCargoList();
	foreach (station in all_stations) {
		if (stations.len() >= D4_TRUCK_MAX_ASSETS) break;
		local supplies = [];
		local accepts = [];
		for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) {
			if (D4_StationSuppliesCargo(station.tiles, c)) supplies.append(D4_SafeCargoLabel(c));
			if (D4_StationAcceptsCargo(station.station_id, c)) accepts.append(D4_SafeCargoLabel(c));
		}
		local row = { station_id = station.station_id, name = GSBaseStation.GetName(station.station_id), location = D4_FromTile(station.tiles[0]), stop_type = station.stop_type == GSStation.STATION_BUS_STOP ? "bus" : "truck", truck_stops = station.tiles.len(), supplies = supplies, accepts = accepts, industries = D4_NearbyIndustries(station.tiles), road_network = null };
		stations.append(row);
		assets.append({ row = row, tiles = station.tiles });
	}
	foreach (tile in all_depots) {
		if (depots.len() >= D4_TRUCK_MAX_ASSETS) break;
		local row = { depot_tile = tile, location = D4_FromTile(tile), road_network = null };
		depots.append(row);
		assets.append({ row = row, tiles = [tile] });
	}
	/* Assets that share a road_network number can reach one another. */
	local network = 0;
	local limit_hit = false;
	foreach (asset in assets) {
		if (asset.row.road_network != null) continue;
		network++;
		asset.row.road_network = network;
		local open = [];
		local groups = [];
		foreach (other in assets) if (other.row.road_network == null) { open.append(other); groups.append(D4_TileSet(other.tiles)); }
		if (open.len() == 0) break;
		local reach = D4_RoadReach(company_id, asset.tiles, groups);
		if (reach.limit_hit) limit_hit = true;
		foreach (i, hit in reach.found) if (hit != null) open[i].row.road_network = network;
	}
	return { ok = true, payload = { company_id = company_id, stations = stations, depots = depots, truncated = truncated, road_search_limit_hit = limit_hit } };
}

function D4_FindTruckGroup(launch_id, vehicle_type = GSVehicle.VT_ROAD) {
	local wanted = D4_TRUCK_GROUP_PREFIX + launch_id;
	local groups = GSGroupList();
	for (local g = groups.Begin(); !groups.IsEnd(); g = groups.Next()) {
		if (GSGroup.GetVehicleType(g) == vehicle_type && GSGroup.GetName(g) == wanted) return g;
	}
	return null;
}

function D4_GroupVehicleIds(group_id) {
	local out = [];
	local list = GSVehicleList_Group(group_id);
	list.Sort(GSList.SORT_BY_ITEM, true);
	for (local v = list.Begin(); !list.IsEnd(); v = list.Next()) out.append(v);
	return out;
}

/* A stop joined to a train station or an airport also hands out what those collect. */
function D4_JoinedPartSuppliesCargo(station_id, cargo) {
	foreach (type in [GSStation.STATION_TRAIN, GSStation.STATION_AIRPORT]) {
		if (!GSStation.HasStationType(station_id, type)) continue;
		local tiles = GSTileList_StationType(station_id, type);
		if (tiles.IsEmpty()) continue;
		local radius = type == GSStation.STATION_AIRPORT ? GSAirport.GetAirportCoverageRadius(GSAirport.GetAirportType(tiles.Begin())) : GSStation.GetCoverageRadius(type);
		for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) if (GSTile.GetCargoProduction(t, cargo, 1, 1, radius) > 0) return true;
	}
	return false;
}

/* Pick the one station that fits, honouring an explicit id; never guess between several. */
function D4_PickTruckStation(stations, requested_id, role, cargo, excluded_id) {
	local matches = [];
	local ids = [];
	foreach (station in stations) {
		if (requested_id != null && station.station_id != requested_id) continue;
		if (requested_id == null && station.station_id == excluded_id) continue;
		local fits = role == "source" ? (D4_StationSuppliesCargo(station.tiles, cargo) || (requested_id != null && D4_JoinedPartSuppliesCargo(requested_id, cargo))) : D4_StationAcceptsCargo(station.station_id, cargo);
		if (requested_id != null && !fits) return D4_TruckFail(role == "source" ? "station_does_not_supply_cargo" : "station_does_not_accept_cargo", requested_id.tostring());
		if (!fits) continue;
		matches.append(station);
		ids.append(station.station_id);
	}
	if (matches.len() == 0) return requested_id != null ? D4_TruckFail("truck_station_not_found", requested_id.tostring()) : D4_TruckFail("no_" + role + "_station_for_cargo", D4_SafeCargoLabel(cargo));
	if (matches.len() > 1) return D4_TruckFail("ambiguous_" + role + "_station", "pass " + role + "_station_id", { candidates = ids });
	return { ok = true, station = matches[0] };
}

function D4_FindTruckEngine(cargo, road_type, needs_rigid) {
	local best = null;
	local best_score = 0;
	local engines = GSEngineList(GSVehicle.VT_ROAD);
	for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
		if (!GSEngine.IsBuildable(e) || !GSEngine.CanRunOnRoad(e, road_type) || !GSEngine.HasPowerOnRoad(e, road_type)) continue;
		if (GSEngine.GetCargoType(e) != cargo && !GSEngine.CanRefitCargo(e, cargo)) continue;
		if (needs_rigid && GSEngine.IsArticulated(e)) continue;
		local score = GSEngine.GetCapacity(e) * GSEngine.GetMaxSpeed(e);
		if (score > best_score) { best = e; best_score = score; }
	}
	return best;
}

/* Buses shuttle between two stops that both supply and accept passengers. */
function D4_LaunchBuses(company_id, params) {
	foreach (key in ["source_station_id", "destination_station_id"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (D4_Has(params, "cargo_label")) return D4_TruckFail("invalid_launch_field", "cargo_label");
	local request = { cargo_label = "PASS" };
	foreach (key, value in params) request[key] <- value;
	return D4_LaunchTrucks(company_id, request, GSStation.STATION_BUS_STOP);
}

function D4_LaunchTrucks(company_id, params, stop_type = GSStation.STATION_TRUCK_STOP) {
	foreach (key, value in params) {
		if (key != "launch_id" && key != "cargo_label" && key != "count" && key != "source_station_id" && key != "destination_station_id" && key != "depot_tile") return D4_TruckFail("invalid_launch_field", key);
	}
	if (!D4_Has(params, "launch_id") || typeof params.launch_id != "string" || !D4_IsSafeIdentifier(params.launch_id, D4_TRUCK_MAX_LAUNCH_ID_LEN)) return D4_TruckFail("invalid_launch_id", "1-24 safe characters required");
	if (!D4_Has(params, "count") || typeof params.count != "integer" || params.count < 1 || params.count > D4_TRUCK_MAX_COUNT) return D4_TruckFail("invalid_count", "1.." + D4_TRUCK_MAX_COUNT);
	foreach (key in ["source_station_id", "destination_station_id", "depot_tile"]) if (D4_Has(params, key) && typeof params[key] != "integer") return D4_TruckFail("invalid_" + key, "");
	if (!D4_Has(params, "cargo_label") || typeof params.cargo_label != "string") return D4_TruckFail("invalid_cargo_label", "");
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);

	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");

	/* The group is stored in the savegame, so a retried launch never buys twice. */
	local existing = D4_FindTruckGroup(params.launch_id);
	if (existing != null) return { ok = true, payload = { launch_id = params.launch_id, replayed = true, vehicle_ids = D4_GroupVehicleIds(existing) } };

	local source_id = D4_Has(params, "source_station_id") ? params.source_station_id : null;
	local destination_id = D4_Has(params, "destination_station_id") ? params.destination_station_id : null;
	local stations = D4_CompanyTruckStations(stop_type);
	local source_pick = D4_PickTruckStation(stations, source_id, "source", cargo, destination_id);
	if (!source_pick.ok) return source_pick;
	local source = source_pick.station;
	local destination_pick = D4_PickTruckStation(stations, destination_id, "destination", cargo, source.station_id);
	if (!destination_pick.ok) return destination_pick;
	local destination = destination_pick.station;
	if (stop_type == GSStation.STATION_BUS_STOP) {
		local back = D4_PickTruckStation(stations, destination.station_id, "source", cargo, null);
		if (!back.ok) return back;
		back = D4_PickTruckStation(stations, source.station_id, "destination", cargo, null);
		if (!back.ok) return back;
	}
	if (source.station_id == destination.station_id) return D4_TruckFail("same_station", source.station_id.tostring());

	local depots = D4_CompanyRoadDepots();
	if (D4_Has(params, "depot_tile")) {
		if (!(params.depot_tile in D4_TileSet(depots))) return D4_TruckFail("road_depot_not_found", params.depot_tile.tostring());
		depots = [params.depot_tile];
	}
	if (depots.len() == 0) return D4_TruckFail("no_road_depot", "");
	local reach = D4_RoadReach(company_id, source.tiles, [D4_TileSet(destination.tiles), D4_TileSet(depots)]);
	if (reach.found[0] == null) return D4_TruckFail(reach.limit_hit ? "road_search_limit" : "stations_not_connected", source.station_id + ":" + destination.station_id);
	if (reach.found[1] == null) return D4_TruckFail(reach.limit_hit ? "road_search_limit" : "depot_not_connected", source.station_id.tostring());
	local depot = reach.found[1].tile;

	local needs_rigid = false;
	foreach (tiles in [source.tiles, destination.tiles]) foreach (tile in tiles) if (!GSRoad.IsDriveThroughRoadStationTile(tile)) needs_rigid = true;
	local road_type = D4_RoadTypeAt(depot);
	local engine = D4_FindTruckEngine(cargo, road_type, needs_rigid);
	if (engine == null) return D4_TruckFail("no_suitable_truck", params.cargo_label);
	local price = GSEngine.GetPrice(engine);
	local loan_before = GSCompany.GetLoanAmount();
	if (!D4_EnsureCompanyFunds(company_id, price * params.count)) return D4_TruckFail("insufficient_funds", (price * params.count).tostring(), { price_each = price, balance = GSCompany.GetBankBalance(company_id) });

	local group = GSGroup.CreateGroup(GSVehicle.VT_ROAD, GSGroup.GROUP_INVALID);
	if (!GSGroup.IsValidGroup(group)) return D4_TruckFail("group_create_failed", GSError.GetLastErrorString());
	if (!GSGroup.SetName(group, D4_TRUCK_GROUP_PREFIX + params.launch_id)) {
		GSGroup.DeleteGroup(group);
		return D4_TruckFail("group_name_failed", GSError.GetLastErrorString());
	}

	local vehicles = [];
	local failure = null;
	local leader = GSVehicle.BuildVehicleWithRefit(depot, engine, cargo);
	if (!GSVehicle.IsValidVehicle(leader)) failure = D4_Error("vehicle_build_failed", GSError.GetLastErrorString());
	else {
		local non_stop = GSOrder.OF_NON_STOP_INTERMEDIATE;
		local load = stop_type == GSStation.STATION_BUS_STOP ? non_stop : GSOrder.OF_FULL_LOAD_ANY | non_stop;
		local unload = stop_type == GSStation.STATION_BUS_STOP ? non_stop : GSOrder.OF_UNLOAD | GSOrder.OF_NO_LOAD | non_stop;
		if (GSVehicle.GetCapacity(leader, cargo) < 1) failure = D4_Error("vehicle_refit_failed", params.cargo_label);
		else if (!GSOrder.AppendOrder(leader, source.tiles[0], load) || !GSOrder.AppendOrder(leader, destination.tiles[0], unload)) failure = D4_Error("append_order_failed", GSError.GetLastErrorString());
		else if (!GSGroup.MoveVehicle(group, leader)) failure = D4_Error("group_move_failed", GSError.GetLastErrorString());
		if (failure != null) GSVehicle.SellVehicle(leader);
		else vehicles.append(leader);
	}
	if (vehicles.len() == 0) {
		GSGroup.DeleteGroup(group);
		return { ok = false, payload = {}, error = failure };
	}
	while (vehicles.len() < params.count) {
		local copy = GSVehicle.CloneVehicle(depot, leader, true);
		if (!GSVehicle.IsValidVehicle(copy)) { failure = D4_Error("vehicle_clone_failed", GSError.GetLastErrorString()); break; }
		GSGroup.MoveVehicle(group, copy);
		vehicles.append(copy);
	}
	local started = 0;
	foreach (v in vehicles) {
		if (GSVehicle.StartStopVehicle(v)) started++;
		else failure = D4_Error("vehicle_start_failed", GSError.GetLastErrorString());
	}
	/* A partial fleet is reported as a failure, but the bought trucks stay in service. */
	return {
		ok = failure == null,
		error = failure,
		payload = {
			launch_id = params.launch_id,
			replayed = false,
			requested = params.count,
			bought = vehicles.len(),
			started = started,
			vehicle_ids = vehicles,
			engine = GSEngine.GetName(engine),
			capacity = GSVehicle.GetCapacity(leader, cargo),
			cost = price * vehicles.len(),
			loan_added = GSCompany.GetLoanAmount() - loan_before,
			source_station = GSBaseStation.GetName(source.station_id),
			destination_station = GSBaseStation.GetName(destination.station_id),
			depot = D4_FromTile(depot),
			road_distance = reach.found[0].distance,
		},
	};
}

function D4_TruckStateName(v) {
	if (GSVehicle.IsStoppedInDepot(v)) return "stopped_in_depot";
	if (GSVehicle.IsInDepot(v)) return "in_depot";
	local state = GSVehicle.GetState(v);
	if (state == GSVehicle.VS_RUNNING) return "running";
	if (state == GSVehicle.VS_STOPPED) return "stopped";
	if (state == GSVehicle.VS_AT_STATION) return "at_station";
	if (state == GSVehicle.VS_BROKEN) return "broken_down";
	if (state == GSVehicle.VS_CRASHED) return "crashed";
	return "unknown";
}

function D4_TruckStatus(company_id, params, vehicle_type = GSVehicle.VT_ROAD) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local ids = [];
	if (D4_Has(params, "launch_id")) {
		local group = typeof params.launch_id == "string" ? D4_FindTruckGroup(params.launch_id, vehicle_type) : null;
		if (group == null) return D4_TruckFail("launch_not_found", params.launch_id == null ? "" : params.launch_id.tostring());
		ids = D4_GroupVehicleIds(group);
	} else {
		local list = GSVehicleList();
		list.Sort(GSList.SORT_BY_ITEM, true);
		for (local v = list.Begin(); !list.IsEnd(); v = list.Next()) if (GSVehicle.GetVehicleType(v) == vehicle_type && GSVehicle.IsPrimaryVehicle(v)) ids.append(v);
	}
	local sold = [];
	foreach (v, sample in D4_truck_samples) if (!GSVehicle.IsValidVehicle(v)) sold.append(v);
	foreach (v in sold) delete D4_truck_samples[v];
	local cargoes = GSCargoList();
	local rows = [];
	local profit_this_year = 0;
	local profit_last_year = 0;
	local now = D4_Tick();
	foreach (v in ids) {
		profit_this_year += GSVehicle.GetProfitThisYear(v);
		profit_last_year += GSVehicle.GetProfitLastYear(v);
		if (rows.len() >= D4_TRUCK_MAX_ASSETS) continue;
		local cargo = [];
		for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) {
			local capacity = GSVehicle.GetCapacity(v, c);
			if (capacity > 0) cargo.append({ label = D4_SafeCargoLabel(c), load = GSVehicle.GetCargoLoad(v, c), capacity = capacity });
		}
		local tile = GSVehicle.GetLocation(v);
		local state = D4_TruckStateName(v);
		if (!(v in D4_truck_samples) || D4_truck_samples[v].tile != tile || D4_truck_samples[v].state != state) D4_truck_samples[v] <- { tile = tile, state = state, tick = now };
		local still = now - D4_truck_samples[v].tick;
		local warning = null;
		if (state == "crashed" || state == "stopped" || state == "stopped_in_depot") warning = state;
		else if ((state == "running" || state == "in_depot") && still >= D4_TRUCK_STALL_TICKS) {
			/* Standing next to the stop it is heading for is an ordinary loading queue. */
			local target = GSOrder.GetOrderDestination(v, GSOrder.ORDER_CURRENT);
			warning = GSMap.IsValidTile(target) && GSMap.DistanceManhattan(tile, target) <= D4_TRUCK_QUEUE_DISTANCE ? (still >= D4_TRUCK_JAM_TICKS ? "jammed_at_station" : "queued_near_station") : "not_moving";
		}
		rows.append({ vehicle_id = v, name = GSVehicle.GetName(v), state = state, location = D4_FromTile(tile), speed = GSVehicle.GetCurrentSpeed(v), cargo = cargo, profit_this_year = GSVehicle.GetProfitThisYear(v), profit_last_year = GSVehicle.GetProfitLastYear(v), ticks_at_location = still, warning = warning });
	}
	return { ok = true, payload = { company_id = company_id, count = ids.len(), truncated = ids.len() > rows.len(), trucks = rows, profit_this_year = profit_this_year, profit_last_year = profit_last_year, tick = now } };
}
