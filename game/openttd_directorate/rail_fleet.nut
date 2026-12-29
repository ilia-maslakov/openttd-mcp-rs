/* Stations, a depot, and a train on track the player already laid. Track itself is
 * never planned or removed here; the only rail added is the two depot curves. */

D4_RAIL_MAX_STATES <- 20000;
D4_RAIL_MAX_PLATFORM <- 7;
D4_RAIL_MAX_WAGONS <- 20;
D4_RAIL_DEPOT_NEAR <- 40;
D4_RAIL_DEPOT_CLEARANCE <- 2;

function D4_RailAxis(offset) {
	return abs(offset) == 1 ? GSRail.RAILTRACK_NE_SW : GSRail.RAILTRACK_NW_SE;
}

function D4_IsOwnTrack(tile, company_id) {
	return GSMap.IsValidTile(tile) && GSRail.IsRailTile(tile) && GSTile.GetOwner(tile) == company_id;
}

/* The near end of a rail bridge or tunnel; IsRailTile does not cover these. */
function D4_IsOwnRailSpan(tile, company_id) {
	return GSMap.IsValidTile(tile) && (GSBridge.IsBridgeTile(tile) || GSTunnel.IsTunnelTile(tile)) && GSTile.HasTransportType(tile, GSTile.TRANSPORT_RAIL) && GSTile.GetOwner(tile) == company_id;
}

/* Neighbouring track only counts when one of its pieces starts at the shared edge. */
function D4_CanEnterTrack(from, tile, company_id) {
	if (!D4_IsOwnTrack(tile, company_id)) return false;
	local move = tile - from;
	local side = abs(move) == 1 ? GSMap.GetMapSizeX() : 1;
	foreach (turn in [move, side, -side]) if (GSRail.AreTilesConnected(from, tile, tile + turn)) return true;
	return false;
}

/* Plain own track with exactly one straight piece along the axis. */
function D4_IsStraightTrack(tile, axis, company_id) {
	return D4_IsOwnTrack(tile, company_id) && !GSRail.IsRailStationTile(tile) && !GSRail.IsRailWaypointTile(tile) && !GSBridge.IsBridgeTile(tile) && !GSTunnel.IsTunnelTile(tile) && GSRail.GetRailTracks(tile) == axis;
}

function D4_StationRailTiles(station_id) {
	local out = [];
	local tiles = GSTileList_StationType(station_id, GSStation.STATION_TRAIN);
	for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) out.append(t);
	return out;
}

/* Walk the way a train can: never reversing, and never through a 90-degree turn.
 * starts: [tile, move] pairs. Returns { tile -> distance } for reached tiles. Signals
 * are not considered. */
function D4_RailReach(company_id, starts, stop_tiles = null) {
	local reached = {};
	local seen = {};
	local queue = [];
	local width = GSMap.GetMapSizeX();
	foreach (start in starts) queue.append([start[0], start[1], start[1], 0]);
	for (local head = 0; head < queue.len() && head < D4_RAIL_MAX_STATES; head++) {
		local tile = queue[head][0];
		local move = queue[head][1];
		local before = queue[head][2];
		local distance = queue[head][3];
		local key = tile + ":" + move + ":" + before;
		if (key in seen) continue;
		seen[key] <- true;
		if (!(tile in reached)) reached[tile] <- distance;
		if (stop_tiles != null && tile in stop_tiles) return reached;
		if (GSRail.IsRailDepotTile(tile) && distance > 0) continue;
		if (GSBridge.IsBridgeTile(tile) || GSTunnel.IsTunnelTile(tile)) {
			local other = GSBridge.IsBridgeTile(tile) ? GSBridge.GetOtherBridgeEnd(tile) : GSTunnel.GetOtherTunnelEnd(tile);
			local span = other - tile;
			local along = abs(span) < width ? (span > 0 ? 1 : -1) : (span > 0 ? width : -width);
			local beyond = other + move;
			if (along == move && (D4_IsOwnTrack(beyond, company_id) || D4_IsOwnRailSpan(beyond, company_id))) queue.append([beyond, move, move, distance + GSMap.DistanceManhattan(tile, other) + 1]);
			continue;
		}
		local side = abs(move) == 1 ? width : 1;
		foreach (turn in [move, side, -side]) {
			if (turn == -before) continue;
			local next = tile + turn;
			if (!GSMap.IsValidTile(next) || !GSRail.AreTilesConnected(tile - move, tile, next)) continue;
			if (GSTile.GetOwner(next) != company_id) continue;
			if (GSRail.IsRailDepotTile(next)) {
				if (GSRail.GetRailDepotFrontTile(next) != tile) continue;
			} else if (!D4_IsOwnRailSpan(next, company_id) && !D4_CanEnterTrack(tile, next, company_id)) continue;
			queue.append([next, turn, move, distance + 1]);
		}
	}
	return reached;
}

function D4_StationStarts(tiles) {
	local starts = [];
	local width = GSMap.GetMapSizeX();
	foreach (tile in tiles) {
		local step = GSRail.GetRailTracks(tile) == GSRail.RAILTRACK_NE_SW ? 1 : width;
		starts.append([tile, step]);
		starts.append([tile, -step]);
	}
	return starts;
}

function D4_IndustryTilesInCatchment(origin, w, h, radius, industry_id) {
	local p = D4_FromTile(origin);
	local count = 0;
	for (local x = p.x - radius; x < p.x + w + radius; x++) for (local y = p.y - radius; y < p.y + h + radius; y++) {
		local q = D4_Point(x, y);
		if (D4_IsPointOnMap(q) && GSIndustry.GetIndustryID(D4_ToTile(q)) == industry_id) count++;
	}
	return count;
}

function D4_ServesCargo(origin, w, h, radius, cargo, role) {
	return role == "source" ? GSTile.GetCargoProduction(origin, cargo, w, h, radius) > 0 : GSTile.GetCargoAcceptance(origin, cargo, w, h, radius) >= 8;
}

function D4_CompanyTrainStations() {
	local out = [];
	local list = GSStationList(GSStation.STATION_TRAIN);
	for (local id = list.Begin(); !list.IsEnd(); id = list.Next()) {
		local tiles = D4_StationRailTiles(id);
		if (tiles.len() > 0) out.append({ station_id = id, tiles = tiles });
	}
	return out;
}

function D4_ParseRailRequest(company_id, params, allowed) {
	foreach (key, value in params) if (!(key in allowed)) return D4_TruckFail("invalid_field", key);
	foreach (key, kind in allowed) if (D4_Has(params, key) && typeof params[key] != kind) return D4_TruckFail("invalid_" + key, kind + " required");
	return { ok = true, dry_run = !D4_Has(params, "dry_run") || params.dry_run };
}

/* Straight runs of existing track that can become a station for this industry. */
function D4_FindStationRuns(company_id, industry_id, cargo, role, length) {
	local radius = GSStation.GetCoverageRadius(GSStation.STATION_TRAIN);
	local center = D4_FromTile(GSIndustry.GetLocation(industry_id));
	local width = GSMap.GetMapSizeX();
	local reach = radius + length;
	local runs = [];
	for (local x = center.x - reach; x <= center.x + radius + 4; x++) for (local y = center.y - reach; y <= center.y + radius + 4; y++) {
		local point = D4_Point(x, y);
		if (!D4_IsPointOnMap(point)) continue;
		local origin = D4_ToTile(point);
		if (!D4_IsOwnTrack(origin, company_id)) continue;
		foreach (step in [1, width]) {
			local axis = D4_RailAxis(step);
			local fits = true;
			for (local i = 0; i < length && fits; i++) fits = D4_IsStraightTrack(origin + step * i, axis, company_id);
			if (!fits) continue;
			local w = step == 1 ? length : 1;
			local h = step == 1 ? 1 : length;
			local covered = D4_IndustryTilesInCatchment(origin, w, h, radius, industry_id);
			if (covered == 0 || !D4_ServesCargo(origin, w, h, radius, cargo, role)) continue;
			local last = origin + step * (length - 1);
			/* Is there usable track beyond each end? */
			local back = D4_IsOwnTrack(origin - step, company_id) && D4_RailReach(company_id, [[origin, -step]]).len() > 1;
			local front = D4_IsOwnTrack(last + step, company_id) && D4_RailReach(company_id, [[last, step]]).len() > 1;
			if (!back && !front) continue;
			local score = covered * 2 - GSMap.DistanceManhattan(origin + step * (length / 2), GSIndustry.GetLocation(industry_id));
			if (back != front) score += 50;
			runs.append({ origin = origin, step = step, axis = axis, length = length, terminus = back != front, covered = covered, score = score });
		}
	}
	runs.sort(function(a, b) { return b.score - a.score; });
	return runs;
}

function D4_BuildStationOnTrack(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { industry_id = "integer", cargo_label = "string", role = "string", platform_length = "integer", connected_station_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["industry_id", "cargo_label", "role"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.role != "source" && params.role != "destination") return D4_TruckFail("invalid_role", params.role);
	local length = D4_Has(params, "platform_length") ? params.platform_length : 4;
	if (length < 1 || length > D4_RAIL_MAX_PLATFORM) return D4_TruckFail("invalid_platform_length", "1.." + D4_RAIL_MAX_PLATFORM);
	if (!GSIndustry.IsValidIndustry(params.industry_id)) return D4_TruckFail("invalid_industry", params.industry_id.tostring());
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());

	local radius = GSStation.GetCoverageRadius(GSStation.STATION_TRAIN);
	/* An industry may be served by several separate lines; stay on the requested one. */
	local line = null;
	if (D4_Has(params, "connected_station_id")) {
		foreach (station in D4_CompanyTrainStations()) if (station.station_id == params.connected_station_id) line = D4_RailReach(company_id, D4_StationStarts(station.tiles));
		if (line == null) return D4_TruckFail("train_station_not_found", params.connected_station_id.tostring());
	}
	foreach (station in D4_CompanyTrainStations()) foreach (tile in station.tiles) {
		if (line != null && (station.station_id == params.connected_station_id || !(tile in line))) continue;
		if (D4_IndustryTilesInCatchment(tile, 1, 1, radius, params.industry_id) > 0 && D4_ServesCargo(tile, 1, 1, radius, cargo, params.role)) {
			return { ok = true, payload = { already_exists = true, station_id = station.station_id, name = GSBaseStation.GetName(station.station_id), location = D4_FromTile(tile) } };
		}
	}
	local runs = D4_FindStationRuns(company_id, params.industry_id, cargo, params.role, length);
	if (line != null) {
		local connected = [];
		foreach (run in runs) if (run.origin in line) connected.append(run);
		if (connected.len() == 0) {
			local far = null;
			foreach (tile, distance in line) if (far == null || distance > line[far]) far = tile;
			return D4_TruckFail("no_straight_track_on_line", "the connected line gives no site near the industry", { line_farthest_point = D4_FromTile(far), line_length = line[far], unconnected_sites = runs.len(), unconnected_site = runs.len() > 0 ? D4_FromTile(runs[0].origin) : null });
		}
		runs = connected;
	}
	if (runs.len() == 0) return D4_TruckFail("no_straight_track_in_range", "need " + length + " straight tiles near the industry");
	local chosen = null;
	local cost = 0;
	local last_error = "";
	for (local i = 0; i < runs.len() && i < 12 && chosen == null; i++) {
		local run = runs[i];
		GSRail.SetCurrentRailType(GSRail.GetRailType(run.origin));
		local test = GSTestMode();
		local accounting = GSAccounting();
		if (GSRail.BuildRailStation(run.origin, run.axis, 1, length, GSStation.STATION_NEW)) { chosen = run; cost = accounting.GetCosts(); }
		else last_error = GSError.GetLastErrorString();
	}
	if (chosen == null) return D4_TruckFail("station_not_buildable", last_error);
	local payload = { already_exists = false, built = false, location = D4_FromTile(chosen.origin), end = D4_FromTile(chosen.origin + chosen.step * (length - 1)), platform_length = length, terminus = chosen.terminus, industry_tiles_covered = chosen.covered, cost = cost, options = runs.len() };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSRail.BuildRailStation(chosen.origin, chosen.axis, 1, length, GSStation.STATION_NEW)) return D4_TruckFail("station_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	payload.station_id <- GSStation.GetStationID(chosen.origin);
	payload.name <- GSBaseStation.GetName(payload.station_id);
	return { ok = true, payload = payload };
}

function D4_BuildDepotPieces(depot, front, step) {
	return GSRail.BuildRailDepot(depot, front) && GSRail.BuildRail(depot, front, front + step) && GSRail.BuildRail(depot, front, front - step);
}

function D4_BuildDepotOnTrack(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { station_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "station_id")) return D4_TruckFail("missing_field", "station_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local station = null;
	foreach (candidate in D4_CompanyTrainStations()) if (candidate.station_id == params.station_id) station = candidate;
	if (station == null) return D4_TruckFail("train_station_not_found", params.station_id.tostring());
	local reached = D4_RailReach(company_id, D4_StationStarts(station.tiles));
	local width = GSMap.GetMapSizeX();
	local sites = [];
	foreach (tile, distance in reached) {
		/* On a large network the only depot may be far down another line, so it does not count. */
		if (GSRail.IsRailDepotTile(tile) && distance <= D4_RAIL_DEPOT_NEAR && D4_DepotReaches(company_id, tile, station.tiles)) return { ok = true, payload = { already_exists = true, depot_tile = tile, location = D4_FromTile(tile) } };
		if (GSTile.GetSlope(tile) != GSTile.SLOPE_FLAT) continue;
		foreach (step in [1, width]) {
			local axis = D4_RailAxis(step);
			local clear = true;
			/* Straight track on both sides keeps the depot curves out of a 90-degree turn. */
			for (local i = -D4_RAIL_DEPOT_CLEARANCE; i <= D4_RAIL_DEPOT_CLEARANCE && clear; i++) clear = D4_IsStraightTrack(tile + step * i, axis, company_id);
			if (!clear) continue;
			local side = step == 1 ? width : 1;
			foreach (offset in [side, -side]) if (GSMap.IsValidTile(tile + offset) && GSTile.IsBuildable(tile + offset)) sites.append({ depot = tile + offset, front = tile, step = step, distance = distance });
		}
	}
	if (sites.len() == 0) return D4_TruckFail("no_depot_site", "need 5 straight flat tiles with free land beside them");
	sites.sort(function(a, b) { return a.distance - b.distance; });
	local chosen = null;
	local last_error = "";
	for (local i = 0; i < sites.len() && i < 24 && chosen == null; i++) {
		local site = sites[i];
		GSRail.SetCurrentRailType(GSRail.GetRailType(site.front));
		local test = GSTestMode();
		if (GSRail.BuildRailDepot(site.depot, site.front)) chosen = site;
		else last_error = GSError.GetLastErrorString();
	}
	if (chosen == null) return D4_TruckFail("depot_not_buildable", last_error);
	local cost = GSRail.GetBuildCost(GSRail.GetCurrentRailType(), GSRail.BT_DEPOT) + 2 * GSRail.GetBuildCost(GSRail.GetCurrentRailType(), GSRail.BT_TRACK);
	local payload = { already_exists = false, built = false, depot_tile = chosen.depot, location = D4_FromTile(chosen.depot), distance_from_station = chosen.distance, cost = cost };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost * 2)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!D4_BuildDepotPieces(chosen.depot, chosen.front, chosen.step)) {
		local reason = GSError.GetLastErrorString();
		/* Take back only what this call may have added. */
		GSRail.RemoveRail(chosen.depot, chosen.front, chosen.front + chosen.step);
		GSRail.RemoveRail(chosen.depot, chosen.front, chosen.front - chosen.step);
		if (GSRail.IsRailDepotTile(chosen.depot)) GSTile.DemolishTile(chosen.depot);
		return D4_TruckFail("depot_build_failed", reason);
	}
	payload.built = true;
	if (!D4_DepotReaches(company_id, chosen.depot, station.tiles)) return D4_TruckFail("depot_not_connected", chosen.depot.tostring(), payload);
	return { ok = true, payload = payload };
}

function D4_DepotReaches(company_id, depot, tiles) {
	local front = GSRail.GetRailDepotFrontTile(depot);
	local stop = D4_TileSet(tiles);
	local reached = D4_RailReach(company_id, [[front, front - depot]], stop);
	foreach (tile in tiles) if (tile in reached) return true;
	return false;
}

function D4_ListHas(list, value) {
	foreach (item in list) if (item == value) return true;
	return false;
}

function D4_FindTrainEngine(cargo, rail_types, budget) {
	local best = null;
	local best_score = 0;
	local list = GSEngineList(GSVehicle.VT_RAIL);
	for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
		if (!GSEngine.IsBuildable(e) || GSEngine.IsWagon(e)) continue;
		local powered = true;
		foreach (rail_type in rail_types) if (!GSEngine.CanRunOnRail(e, rail_type) || !GSEngine.HasPowerOnRail(e, rail_type)) powered = false;
		if (!powered) continue;
		if (!GSEngine.CanPullCargo(e, cargo) || GSEngine.GetPrice(e) > budget) continue;
		local score = GSEngine.GetMaxSpeed(e) * GSEngine.GetPower(e);
		if (score > best_score) { best = e; best_score = score; }
	}
	return best;
}

function D4_FindWagonEngine(cargo, rail_type) {
	local best = null;
	local best_score = 0;
	local list = GSEngineList(GSVehicle.VT_RAIL);
	for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
		if (!GSEngine.IsBuildable(e) || !GSEngine.IsWagon(e) || !GSEngine.CanRunOnRail(e, rail_type)) continue;
		local native = GSEngine.GetCargoType(e) == cargo;
		if (!native && !GSEngine.CanRefitCargo(e, cargo)) continue;
		local score = GSEngine.GetCapacity(e) * 2 + (native ? 1000 : 0);
		if (score > best_score) { best = e; best_score = score; }
	}
	return best;
}

function D4_PickTrainStation(stations, id, role, cargo) {
	local radius = GSStation.GetCoverageRadius(GSStation.STATION_TRAIN);
	foreach (station in stations) {
		if (station.station_id != id) continue;
		foreach (tile in station.tiles) if (role == "destination" ? D4_StationAcceptsCargo(id, cargo) : D4_ServesCargo(tile, 1, 1, radius, cargo, role)) return { ok = true, station = station };
		return D4_TruckFail(role == "source" ? "station_does_not_supply_cargo" : "station_does_not_accept_cargo", id.tostring());
	}
	return D4_TruckFail("train_station_not_found", id.tostring());
}

function D4_PlatformLength(tiles) {
	local min = tiles[0];
	local max = tiles[0];
	foreach (tile in tiles) { if (tile < min) min = tile; if (tile > max) max = tile; }
	return GSRail.GetRailTracks(min) == GSRail.RAILTRACK_NE_SW ? D4_FromTile(max).x - D4_FromTile(min).x + 1 : D4_FromTile(max).y - D4_FromTile(min).y + 1;
}

/* All own tiles that track joins to the given ones, whichever way trains may run there. */
function D4_RailComponent(company_id, tiles) {
	local width = GSMap.GetMapSizeX();
	local out = {};
	local queue = [];
	foreach (tile in tiles) queue.append(tile);
	for (local head = 0; head < queue.len(); head++) {
		local tile = queue[head];
		if (tile in out) continue;
		out[tile] <- true;
		local ahead = [1, -1, width, -width];
		if (D4_IsOwnRailSpan(tile, company_id)) {
			local other = GSBridge.IsBridgeTile(tile) ? GSBridge.GetOtherBridgeEnd(tile) : GSTunnel.GetOtherTunnelEnd(tile);
			queue.append(other);
			local span = tile - other;
			ahead = [abs(span) < width ? (span > 0 ? 1 : -1) : (span > 0 ? width : -width)];
		} else if (GSRail.IsRailDepotTile(tile)) ahead = [GSRail.GetRailDepotFrontTile(tile) - tile];
		foreach (move in ahead) {
			local next = tile + move;
			if (next in out || !GSMap.IsValidTile(next)) continue;
			/* Both have to reach the edge between them. */
			if (D4_IsOwnTrack(tile, company_id) && !D4_IsOwnRailSpan(tile, company_id) && !GSRail.IsRailDepotTile(tile) && !D4_CanEnterTrack(next, tile, company_id)) continue;
			if (D4_IsOwnRailSpan(next, company_id)) {
				local other = GSBridge.IsBridgeTile(next) ? GSBridge.GetOtherBridgeEnd(next) : GSTunnel.GetOtherTunnelEnd(next);
				local span = other - next;
				if ((abs(span) < width ? (span > 0 ? 1 : -1) : (span > 0 ? width : -width)) == move) queue.append(next);
			} else if (GSRail.IsRailDepotTile(next)) {
				if (GSTile.GetOwner(next) == company_id && GSRail.GetRailDepotFrontTile(next) == tile) queue.append(next);
			} else if (D4_CanEnterTrack(tile, next, company_id)) queue.append(next);
		}
	}
	return out;
}

/* Every station whose line touches the given one, directly or through a third. */
function D4_NetworkStations(company_id, stations, station_id) {
	local component = null;
	foreach (station in stations) if (station.station_id == station_id) component = D4_RailComponent(company_id, station.tiles);
	if (component == null) return null;
	local out = [];
	foreach (station in stations) foreach (tile in station.tiles) if (tile in component) { out.append(station); break; }
	return out;
}

/* A path signal just outside each platform end, facing the platform, makes every train
 * wait in its station until the whole way to a free platform is reserved. */
function D4_PlatformSignals(company_id, stations) {
	local result = { missing = [], present = 0, junction_at_platform = [] };
	local width = GSMap.GetMapSizeX();
	foreach (station in stations) {
		local own = D4_TileSet(station.tiles);
		foreach (tile in station.tiles) {
			local step = GSRail.GetRailTracks(tile) == GSRail.RAILTRACK_NE_SW ? 1 : width;
			foreach (move in [step, -step]) {
				local outside = tile + move;
				if (outside in own || !D4_CanEnterTrack(tile, outside, company_id)) continue;
				local tracks = GSRail.GetRailTracks(outside);
				local single = (tracks & (tracks - 1)) == 0;
				if (!single || GSRail.IsRailStationTile(outside) || GSRoad.IsRoadTile(outside)) { result.junction_at_platform.append(D4_FromTile(outside)); continue; }
				local type = GSRail.GetSignalType(outside, tile);
				if (type == GSRail.SIGNALTYPE_PBS || type == GSRail.SIGNALTYPE_PBS_ONEWAY) result.present++;
				else result.missing.append({ tile = outside, front = tile });
			}
		}
	}
	return result;
}

function D4_ProtectLine(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { station_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "station_id")) return D4_TruckFail("missing_field", "station_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local network = D4_NetworkStations(company_id, D4_CompanyTrainStations(), params.station_id);
	if (network == null) return D4_TruckFail("train_station_not_found", params.station_id.tostring());
	local names = [];
	foreach (station in network) names.append({ station_id = station.station_id, name = GSBaseStation.GetName(station.station_id), location = D4_FromTile(station.tiles[0]) });
	local signals = D4_PlatformSignals(company_id, network);
	local payload = { stations = names, signals_missing = signals.missing.len(), signals_present = signals.present, junction_at_platform = signals.junction_at_platform, built = 0 };
	if (request.dry_run) return { ok = true, payload = payload };
	local failed = [];
	foreach (site in signals.missing) {
		GSRail.SetCurrentRailType(GSRail.GetRailType(site.tile));
		if (GSRail.BuildSignal(site.tile, site.front, GSRail.SIGNALTYPE_PBS)) payload.built++;
		else failed.append({ location = D4_FromTile(site.tile), reason = GSError.GetLastErrorString() });
	}
	if (failed.len() > 0) return D4_TruckFail("signal_build_failed", failed.len().tostring(), { stations = names, built = payload.built, failed = failed });
	return { ok = true, payload = payload };
}

/* Tiles this line shares with other stations' lines, level crossings of track included.
 * Without signals two trains there can collide. */
function D4_SharedTrack(company_id, stations, source, destination) {
	local own = D4_RailReach(company_id, D4_StationStarts(source.tiles));
	local shared = [];
	foreach (station in D4_NetworkStations(company_id, stations, source.station_id)) {
		if (station.station_id == source.station_id || station.station_id == destination.station_id) continue;
		local met = null;
		foreach (tile in station.tiles) if (tile in own) { met = tile; break; }
		if (met != null) {
			shared.append({ station_id = station.station_id, name = GSBaseStation.GetName(station.station_id), location = D4_FromTile(met) });
			continue;
		}
		foreach (tile, distance in D4_RailReach(company_id, D4_StationStarts(station.tiles))) {
			if (!(tile in own)) continue;
			shared.append({ station_id = station.station_id, name = GSBaseStation.GetName(station.station_id), location = D4_FromTile(tile) });
			break;
		}
	}
	return shared;
}

function D4_LaunchTrain(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { launch_id = "string", cargo_label = "string", source_station_id = "integer", destination_station_id = "integer", depot_tile = "integer", via_station_id = "integer", wagons = "integer", allow_shared_track = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["launch_id", "cargo_label", "source_station_id", "destination_station_id", "depot_tile"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (!D4_IsSafeIdentifier(params.launch_id, D4_TRUCK_MAX_LAUNCH_ID_LEN)) return D4_TruckFail("invalid_launch_id", "1-24 safe characters required");
	local wanted = D4_Has(params, "wagons") ? params.wagons : D4_RAIL_MAX_WAGONS;
	if (wanted < 1 || wanted > D4_RAIL_MAX_WAGONS) return D4_TruckFail("invalid_wagons", "1.." + D4_RAIL_MAX_WAGONS);
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local existing = D4_FindTruckGroup(params.launch_id, GSVehicle.VT_RAIL);
	if (existing != null) return { ok = true, payload = { launch_id = params.launch_id, replayed = true, vehicle_ids = D4_GroupVehicleIds(existing) } };

	local stations = D4_CompanyTrainStations();
	local source = D4_PickTrainStation(stations, params.source_station_id, "source", cargo);
	if (!source.ok) return source;
	local destination = D4_PickTrainStation(stations, params.destination_station_id, "destination", cargo);
	if (!destination.ok) return destination;
	source = source.station;
	destination = destination.station;
	if (source.station_id == destination.station_id) return D4_TruckFail("same_station", source.station_id.tostring());
	local via = null;
	if (D4_Has(params, "via_station_id")) {
		local middle = D4_PickTrainStation(stations, params.via_station_id, "destination", cargo);
		if (!middle.ok) return middle;
		via = middle.station;
	}
	local depot = params.depot_tile;
	if (!GSMap.IsValidTile(depot) || !GSRail.IsRailDepotTile(depot) || GSTile.GetOwner(depot) != company_id) return D4_TruckFail("rail_depot_not_found", depot.tostring());
	if (!D4_DepotReaches(company_id, depot, source.tiles)) return D4_TruckFail("depot_not_connected", depot.tostring());
	local reached = D4_RailReach(company_id, D4_StationStarts(source.tiles), D4_TileSet(destination.tiles));
	local distance = null;
	foreach (tile in destination.tiles) if (tile in reached) distance = reached[tile];
	if (distance == null) return D4_TruckFail("stations_not_connected", "no route without a gap or a 90-degree turn");

	/* Comparing every line is slow on a large network, so it is skipped when sharing is allowed anyway. */
	local shared = D4_Has(params, "allow_shared_track") && params.allow_shared_track ? [] : D4_SharedTrack(company_id, stations, source, destination);
	if (shared.len() > 0) {
		local signals = D4_PlatformSignals(company_id, D4_NetworkStations(company_id, stations, source.station_id));
		if (signals.missing.len() > 0 || signals.present == 0) return D4_TruckFail("shared_track", "line meets another line; run protect_line first", { shared_with = shared });
	}

	local rail_type = GSRail.GetRailType(depot);
	local wagon = D4_FindWagonEngine(cargo, rail_type);
	if (wagon == null) return D4_TruckFail("no_suitable_wagon", params.cargo_label);
	local platform = D4_PlatformLength(source.tiles);
	local other_platform = D4_PlatformLength(destination.tiles);
	if (other_platform < platform) platform = other_platform;
	/* Two half-length wagons fit per tile; the exact count is settled while coupling. */
	local estimate = platform * 2 - 1;
	if (estimate > wanted) estimate = wanted;
	local funds = GSCompany.GetBankBalance(company_id) + GSCompany.GetMaxLoanAmount() - GSCompany.GetLoanAmount();
	local wagon_cost = GSEngine.GetPrice(wagon) * estimate;
	/* An electric engine must have power at both stations, not only in the depot. */
	local route_types = [rail_type];
	foreach (tiles in [source.tiles, destination.tiles]) {
		/* A station may also hold platforms of another network, such as maglev beside electric rail. */
		local own = false;
		foreach (tile in tiles) if (GSRail.GetRailType(tile) == rail_type) own = true;
		foreach (tile in tiles) {
			local type = GSRail.GetRailType(tile);
			if (own && !GSRail.TrainCanRunOnRail(rail_type, type)) continue;
			if (!D4_ListHas(route_types, type)) route_types.append(type);
		}
	}
	local engine = D4_FindTrainEngine(cargo, route_types, funds - wagon_cost);
	if (engine == null) return D4_TruckFail("no_affordable_engine", (funds - wagon_cost).tostring());
	local cost = GSEngine.GetPrice(engine) + wagon_cost;
	local payload = { launch_id = params.launch_id, replayed = false, started = false, engine = GSEngine.GetName(engine), wagon = GSEngine.GetName(wagon), wagons = estimate, cost = cost, rail_distance = distance, max_speed = GSEngine.GetMaxSpeed(engine), balance = GSCompany.GetBankBalance(company_id) };
	if (request.dry_run) return { ok = true, payload = payload };
	if (D4_HasFreeWagonStockAtDepot(depot)) return D4_TruckFail("depot_free_stock_present", depot.tostring());
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());

	local train = GSVehicle.BuildVehicle(depot, engine);
	if (!GSVehicle.IsValidVehicle(train)) return D4_TruckFail("engine_build_failed", GSError.GetLastErrorString());
	local coupled = 0;
	local failure = null;
	while (coupled < estimate) {
		local car = GSVehicle.BuildVehicle(depot, wagon);
		if (!GSVehicle.IsValidVehicle(car)) { failure = D4_Error("wagon_build_failed", GSError.GetLastErrorString()); break; }
		if (!GSVehicle.MoveWagon(car, 0, train, GSVehicle.GetNumWagons(train) - 1)) {
			failure = D4_Error("wagon_move_failed", GSError.GetLastErrorString());
			GSVehicle.SellWagonChain(car, 0);
			break;
		}
		if (GSVehicle.GetLength(train) > platform * 16) { GSVehicle.SellWagon(train, GSVehicle.GetNumWagons(train) - 1); break; }
		coupled++;
	}
	if (failure == null && coupled < 1) failure = D4_Error("platform_too_short", platform.tostring());
	if (failure == null && GSEngine.GetCargoType(wagon) != cargo && !GSVehicle.RefitVehicle(train, cargo)) failure = D4_Error("refit_failed", GSError.GetLastErrorString());
	if (failure == null && GSVehicle.GetCapacity(train, cargo) < 1) failure = D4_Error("no_capacity", params.cargo_label);
	local non_stop = GSOrder.OF_NON_STOP_INTERMEDIATE;
	/* Passengers and mail travel both ways, and waiting for a full load would only hold the platform. */
	local both_ways = params.cargo_label == "PASS" || params.cargo_label == "MAIL";
	local load = both_ways ? non_stop : GSOrder.OF_FULL_LOAD_ANY | non_stop;
	local unload = both_ways ? non_stop : GSOrder.OF_UNLOAD | GSOrder.OF_NO_LOAD | non_stop;
	local stops = [[source.tiles[0], load]];
	if (via != null) stops.append([via.tiles[0], non_stop]);
	stops.append([destination.tiles[0], unload]);
	if (via != null) stops.append([via.tiles[0], non_stop]);
	foreach (stop in stops) if (failure == null && !GSOrder.AppendOrder(train, stop[0], stop[1])) failure = D4_Error("append_order_failed", GSError.GetLastErrorString());
	local group = null;
	if (failure == null) {
		group = GSGroup.CreateGroup(GSVehicle.VT_RAIL, GSGroup.GROUP_INVALID);
		if (!GSGroup.IsValidGroup(group) || !GSGroup.SetName(group, D4_TRUCK_GROUP_PREFIX + params.launch_id) || !GSGroup.MoveVehicle(group, train)) failure = D4_Error("group_failed", GSError.GetLastErrorString());
	}
	if (failure == null && !GSVehicle.StartStopVehicle(train)) failure = D4_Error("start_failed", GSError.GetLastErrorString());
	if (failure != null) {
		GSVehicle.SellWagonChain(train, 0);
		if (group != null && GSGroup.IsValidGroup(group)) GSGroup.DeleteGroup(group);
		return { ok = false, payload = {}, error = failure };
	}
	payload.started = true;
	payload.wagons = coupled;
	payload.cost = GSEngine.GetPrice(engine) + GSEngine.GetPrice(wagon) * coupled;
	payload.vehicle_ids <- [train];
	payload.capacity <- GSVehicle.GetCapacity(train, cargo);
	payload.source_station <- GSBaseStation.GetName(source.station_id);
	payload.destination_station <- GSBaseStation.GetName(destination.station_id);
	return { ok = true, payload = payload };
}
