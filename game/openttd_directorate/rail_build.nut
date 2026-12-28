/* New rail on free land: a station with parallel platforms, and track along an explicit
 * list of moves. Everything is tried in test mode first; a failed build is taken back. */

D4_LAY_MAX_TILES <- 400;
D4_LAY_MAX_STEPS <- 64;
D4_STATION_MAX_PLATFORMS <- 4;

function D4_BuildFreeStation(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", axis = "string", platforms = "integer", platform_length = "integer", join_station_id = "integer", rail_type = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "axis", "platforms", "platform_length"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.axis != "x" && params.axis != "y") return D4_TruckFail("invalid_axis", "x or y");
	if (params.platforms < 1 || params.platforms > D4_STATION_MAX_PLATFORMS) return D4_TruckFail("invalid_platforms", "1.." + D4_STATION_MAX_PLATFORMS);
	if (params.platform_length < 1 || params.platform_length > D4_RAIL_MAX_PLATFORM) return D4_TruckFail("invalid_platform_length", "1.." + D4_RAIL_MAX_PLATFORM);
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectTrackType(params)) return D4_TruckFail("rail_type_unavailable", "");
	local tile = D4_ToTile(point);
	local axis = params.axis == "x" ? GSRail.RAILTRACK_NE_SW : GSRail.RAILTRACK_NW_SE;
	if (GSRail.IsRailStationTile(tile) && GSTile.GetOwner(tile) == company_id) {
		local id = GSStation.GetStationID(tile);
		return { ok = true, payload = { already_exists = true, station_id = id, name = GSBaseStation.GetName(id), location = point } };
	}
	local join = GSStation.STATION_NEW;
	if (D4_Has(params, "join_station_id")) {
		join = params.join_station_id;
		if (!GSStation.IsValidStation(join) || GSStation.GetOwner(join) != company_id) return D4_TruckFail("train_station_not_found", join.tostring());
	}
	local cost = 0;
	{
		local test = GSTestMode();
		local accounting = GSAccounting();
		if (!GSRail.BuildRailStation(tile, axis, params.platforms, params.platform_length, join)) return D4_TruckFail("station_not_buildable", GSError.GetLastErrorString());
		cost = accounting.GetCosts();
	}
	local w = params.axis == "x" ? params.platform_length : params.platforms;
	local h = params.axis == "x" ? params.platforms : params.platform_length;
	local radius = GSStation.GetCoverageRadius(GSStation.STATION_TRAIN);
	local supplies = [];
	local accepts = [];
	local cargoes = GSCargoList();
	for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) {
		if (D4_ServesCargo(tile, w, h, radius, c, "source")) supplies.append(D4_SafeCargoLabel(c));
		if (D4_ServesCargo(tile, w, h, radius, c, "destination")) accepts.append(D4_SafeCargoLabel(c));
	}
	local payload = { already_exists = false, built = false, location = point, cost = cost, supplies = supplies, accepts = accepts };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSRail.BuildRailStation(tile, axis, params.platforms, params.platform_length, join)) return D4_TruckFail("station_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	payload.station_id <- GSStation.GetStationID(tile);
	payload.name <- GSBaseStation.GetName(payload.station_id);
	return { ok = true, payload = payload };
}

/* Expands [["y+", 13], ["x-y+", 54]] into tiles. A two-part move alternates, which is
 * diagonal track. The first and last tile only give the direction; no rail is laid there. */
function D4_ExpandSteps(start, steps) {
	local moves = { };
	moves["x+"] <- [1, 0];
	moves["x-"] <- [-1, 0];
	moves["y+"] <- [0, 1];
	moves["y-"] <- [0, -1];
	local points = [start];
	local taken = [];
	foreach (step in steps) {
		if (!D4_IsArray(step) || step.len() != 2 || typeof step[0] != "string" || typeof step[1] != "integer" || step[1] < 1) return { ok = false, error = D4_Error("invalid_step", "expected [move, count]") };
		local parts = step[0].len() == 4 ? [step[0].slice(0, 2), step[0].slice(2, 4)] : [step[0]];
		foreach (part in parts) if (!(part in moves)) return { ok = false, error = D4_Error("invalid_step", step[0]) };
		for (local i = 0; i < step[1]; i++) {
			if (points.len() > D4_LAY_MAX_TILES) return { ok = false, error = D4_Error("path_too_long", D4_LAY_MAX_TILES.tostring()) };
			local move = moves[parts[i % parts.len()]];
			local last = points[points.len() - 1];
			local next = D4_Point(last.x + move[0], last.y + move[1]);
			if (!D4_IsPointOnMap(next)) return { ok = false, error = D4_Error("out_of_map", D4_PointKey(next)) };
			taken.append(move);
			local n = taken.len();
			foreach (back in [2, 3]) if (n >= back && taken[n - back][0] == -move[0] && taken[n - back][1] == -move[1]) return { ok = false, error = D4_Error("turn_too_sharp", D4_PointKey(last)) };
			points.append(next);
		}
	}
	if (points.len() < 3) return { ok = false, error = D4_Error("path_too_short", "") };
	return { ok = true, points = points };
}

function D4_LayTrack(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", steps = "array", allow_junction = "bool", rail_type = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "steps"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.steps.len() < 1 || params.steps.len() > D4_LAY_MAX_STEPS) return D4_TruckFail("invalid_steps", "1.." + D4_LAY_MAX_STEPS);
	local start = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(start)) return D4_TruckFail("out_of_map", "");
	local path = D4_ExpandSteps(start, params.steps);
	if (!path.ok) return D4_TruckFail(path.error.code, path.error.detail);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectTrackType(params)) return D4_TruckFail("rail_type_unavailable", "");
	local tiles = [];
	foreach (point in path.points) tiles.append(D4_ToTile(point));

	local cost = 0;
	local junctions = [];
	local blocked = [];
	local crossings = 0;
	{
		local test = GSTestMode();
		local accounting = GSAccounting();
		for (local i = 1; i < tiles.len() - 1; i++) {
			if (GSRail.IsRailTile(tiles[i])) {
				if (GSTile.GetOwner(tiles[i]) != company_id || GSRail.IsRailStationTile(tiles[i])) { blocked.append({ location = path.points[i], reason = "station_or_foreign_track" }); continue; }
				junctions.append(path.points[i]);
				if (GSRail.AreTilesConnected(tiles[i - 1], tiles[i], tiles[i + 1])) continue;
			}
			if (GSRoad.IsRoadTile(tiles[i])) crossings++;
			if (!GSRail.BuildRail(tiles[i - 1], tiles[i], tiles[i + 1])) blocked.append({ location = path.points[i], reason = GSError.GetLastErrorString() });
		}
		cost = accounting.GetCosts();
	}
	local payload = { built = false, tiles = tiles.len() - 2, end = path.points[path.points.len() - 1], cost = cost, road_crossings = crossings, junctions = junctions.len() > 16 ? junctions.slice(0, 16) : junctions };
	if (blocked.len() > 0) return D4_TruckFail("track_blocked", blocked.len().tostring(), { blocked = blocked.len() > 16 ? blocked.slice(0, 16) : blocked });
	if (junctions.len() > 0 && !(D4_Has(params, "allow_junction") && params.allow_junction)) return D4_TruckFail("meets_existing_track", junctions.len().tostring(), { junctions = payload.junctions });
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost + cost / 10)) return D4_TruckFail("insufficient_funds", cost.tostring());
	local laid = [];
	for (local i = 1; i < tiles.len() - 1; i++) {
		if (GSRail.IsRailTile(tiles[i]) && GSRail.AreTilesConnected(tiles[i - 1], tiles[i], tiles[i + 1])) continue;
		if (GSRail.BuildRail(tiles[i - 1], tiles[i], tiles[i + 1])) { laid.append(i); continue; }
		local reason = GSError.GetLastErrorString();
		foreach (j in laid) GSRail.RemoveRail(tiles[j - 1], tiles[j], tiles[j + 1]);
		return D4_TruckFail("track_build_failed", reason, { location = path.points[i], taken_back = laid.len() });
	}
	payload.built = true;
	return { ok = true, payload = payload };
}

/* One path signal. from_x/from_y is the neighbouring tile trains arrive from; a one-way
 * signal also closes the track to trains from the other side. */
function D4_PlaceSignal(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", from_x = "integer", from_y = "integer", one_way = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "from_x", "from_y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local point = D4_Point(params.x, params.y);
	local from = D4_Point(params.from_x, params.from_y);
	if (!D4_IsPointOnMap(point) || !D4_IsPointOnMap(from) || abs(point.x - from.x) + abs(point.y - from.y) != 1) return D4_TruckFail("invalid_signal_side", "from must be a neighbouring tile");
	local tile = D4_ToTile(point);
	local front = D4_ToTile(from);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_IsOwnTrack(tile, company_id) || GSRail.IsRailStationTile(tile)) return D4_TruckFail("no_own_track_here", D4_PointKey(point));
	local type = D4_Has(params, "one_way") && params.one_way ? GSRail.SIGNALTYPE_PBS_ONEWAY : GSRail.SIGNALTYPE_PBS;
	if (GSRail.GetSignalType(tile, front) == type) return { ok = true, payload = { location = point, already_exists = true } };
	GSRail.SetCurrentRailType(GSRail.GetRailType(tile));
	if (request.dry_run) {
		local test = GSTestMode();
		if (!GSRail.BuildSignal(tile, front, type)) return D4_TruckFail("signal_not_buildable", GSError.GetLastErrorString());
		return { ok = true, payload = { location = point, built = false } };
	}
	if (!GSRail.BuildSignal(tile, front, type)) return D4_TruckFail("signal_build_failed", GSError.GetLastErrorString());
	return { ok = true, payload = { location = point, built = true } };
}

/* Electric rail suits every train of an ordinary network. Without this choice the newest type
 * wins, and once monorail appears its track would not join anything already built. A separate
 * network names its rail_type, a number that list_engines shows for each train engine. */
function D4_SelectTrackType(params) {
	if (D4_Has(params, "rail_type")) {
		if (!GSRail.IsRailTypeAvailable(params.rail_type)) return false;
		GSRail.SetCurrentRailType(params.rail_type);
		return GSRail.GetCurrentRailType() == params.rail_type;
	}
	local electric = D4_ElectricRailType();
	if (electric == null) return D4_SelectRailType();
	GSRail.SetCurrentRailType(electric);
	return GSRail.GetCurrentRailType() == electric;
}

/* The fastest bridge of this length; both ends are the ramp tiles, in one row or column. */
function D4_BuildRailBridge(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", rail_type = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x0", "y0", "x1", "y1"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local first = D4_Point(params.x0, params.y0);
	local last = D4_Point(params.x1, params.y1);
	if (!D4_IsPointOnMap(first) || !D4_IsPointOnMap(last)) return D4_TruckFail("out_of_map", "");
	if ((first.x == last.x) == (first.y == last.y)) return D4_TruckFail("invalid_bridge", "both ends must be in one row or column");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectTrackType(params)) return D4_TruckFail("rail_type_unavailable", "");
	local length = abs(first.x - last.x) + abs(first.y - last.y) + 1;
	local bridges = GSBridgeList_Length(length);
	local best = null;
	for (local b = bridges.Begin(); !bridges.IsEnd(); b = bridges.Next()) if (best == null || GSBridge.GetMaxSpeed(b) > GSBridge.GetMaxSpeed(best)) best = b;
	if (best == null) return D4_TruckFail("no_bridge_of_length", length.tostring());
	local start = D4_ToTile(first);
	local end = D4_ToTile(last);
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSBridge.BuildBridge(GSVehicle.VT_RAIL, best, start, end)) return D4_TruckFail("bridge_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { length = length, max_speed = GSBridge.GetMaxSpeed(best), cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSBridge.BuildBridge(GSVehicle.VT_RAIL, best, start, end)) return D4_TruckFail("bridge_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	return { ok = true, payload = payload };
}
