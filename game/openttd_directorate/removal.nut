/* Taking single things away: a signal, a road, a road stop, a depot, a bridge or tunnel.
 * Only what the company owns, and never a stop that vehicles still need. */

function D4_RemovalTile(company_id, params) {
	foreach (key in ["x", "y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	return { ok = true, point = point, tile = D4_ToTile(point) };
}

function D4_RemoveSignal(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", from_x = "integer", from_y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	if (D4_Has(params, "from_x") != D4_Has(params, "from_y")) return D4_TruckFail("missing_field", "from_x and from_y go together");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_IsOwnTrack(place.tile, company_id)) return D4_TruckFail("no_own_track_here", D4_PointKey(place.point));
	local width = GSMap.GetMapSizeX();
	local offsets = {};
	offsets["x-"] <- -1;
	offsets["x+"] <- 1;
	offsets["y-"] <- -width;
	offsets["y+"] <- width;
	local wanted = null;
	if (D4_Has(params, "from_x")) {
		local from = D4_Point(params.from_x, params.from_y);
		if (!D4_IsPointOnMap(from) || !D4_IsAdjacent(place.point, from)) return D4_TruckFail("invalid_signal_side", "from must be a neighbouring tile");
		wanted = D4_ToTile(from);
	}
	local sides = [];
	foreach (signal in D4_TileSignals(place.tile)) if (wanted == null || place.tile + offsets[signal.from] == wanted) sides.append(signal);
	if (sides.len() == 0) return D4_TruckFail("no_signal_here", D4_PointKey(place.point));
	local payload = { location = place.point, signals = sides, removed = false };
	if (request.dry_run) {
		local test = GSTestMode();
		foreach (signal in sides) if (!GSRail.RemoveSignal(place.tile, place.tile + offsets[signal.from])) return D4_TruckFail("signal_not_removable", GSError.GetLastErrorString());
		return { ok = true, payload = payload };
	}
	foreach (signal in sides) {
		local front = place.tile + offsets[signal.from];
		/* A two-way signal can go with the first of its sides. */
		if (GSRail.GetSignalType(place.tile, front) == GSRail.SIGNALTYPE_NONE) continue;
		if (!GSRail.RemoveSignal(place.tile, front)) return D4_TruckFail("signal_remove_failed", GSError.GetLastErrorString());
	}
	payload.removed = true;
	return { ok = true, payload = payload };
}

/* Whole road tiles along the described path. Town roads, crossings, stops, and bridges stay. */
function D4_RemoveRoad(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", steps = "array", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	local points = [place.point];
	if (D4_Has(params, "steps") && params.steps.len() > 0) {
		local moves = {};
		moves["x+"] <- [1, 0];
		moves["x-"] <- [-1, 0];
		moves["y+"] <- [0, 1];
		moves["y-"] <- [0, -1];
		foreach (step in params.steps) {
			if (!D4_IsArray(step) || step.len() != 2 || typeof step[0] != "string" || typeof step[1] != "integer" || step[1] < 1 || !(step[0] in moves)) return D4_TruckFail("invalid_step", "expected [\"x+\", count]");
			for (local i = 0; i < step[1]; i++) {
				if (points.len() >= D4_ROAD_MAX_TILES) return D4_TruckFail("path_too_long", D4_ROAD_MAX_TILES.tostring());
				local last = points[points.len() - 1];
				local next = D4_Point(last.x + moves[step[0]][0], last.y + moves[step[0]][1]);
				if (!D4_IsPointOnMap(next)) return D4_TruckFail("out_of_map", D4_PointKey(next));
				points.append(next);
			}
		}
	}
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	local blocked = [];
	foreach (point in points) {
		local tile = D4_ToTile(point);
		local kind = D4_TileKind(tile);
		if (kind != "road") blocked.append({ location = point, reason = kind });
		else if (GSTile.GetOwner(tile) != company_id) blocked.append({ location = point, reason = "not_own_road" });
	}
	if (blocked.len() > 0) return D4_TruckFail("road_not_removable", blocked.len().tostring(), { blocked = blocked.len() > 16 ? blocked.slice(0, 16) : blocked });
	local payload = { tiles = points.len(), removed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	local gone = 0;
	foreach (point in points) {
		local tile = D4_ToTile(point);
		if (D4_TileKind(tile) == "road" && !GSTile.DemolishTile(tile)) return D4_TruckFail("road_remove_failed", GSError.GetLastErrorString(), { location = point, tiles_removed = gone });
		gone++;
	}
	payload.removed = true;
	return { ok = true, payload = payload };
}

function D4_RemoveRoadStop(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	if (!GSRoad.IsRoadStationTile(place.tile) || GSTile.GetOwner(place.tile) != company_id) return D4_TruckFail("no_own_stop_here", D4_PointKey(place.point));
	local id = GSStation.GetStationID(place.tile);
	local type = null;
	foreach (kind in [GSStation.STATION_BUS_STOP, GSStation.STATION_TRUCK_STOP]) foreach (tile in D4_StationTilesOfType(id, kind)) if (tile == place.tile) type = kind;
	if (type == null) return D4_TruckFail("no_own_stop_here", D4_PointKey(place.point));
	local left = D4_StationTilesOfType(id, type).len() - 1;
	local users = [];
	local vehicles = GSVehicleList_Station(id);
	for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) if (GSVehicle.GetVehicleType(v) == GSVehicle.VT_ROAD && D4_VehicleStationType(v) == type) users.append({ vehicle_id = v, name = GSVehicle.GetName(v) });
	if (left == 0 && users.len() > 0) return D4_TruckFail("station_in_use", users.len().tostring(), { used_by = users.len() > 16 ? users.slice(0, 16) : users });
	local payload = { location = place.point, station_id = id, station = GSBaseStation.GetName(id), stop_type = type == GSStation.STATION_BUS_STOP ? "bus" : "truck", stops_left = left, removed = false };
	if (request.dry_run) {
		local test = GSTestMode();
		if (!GSRoad.RemoveRoadStation(place.tile)) return D4_TruckFail("stop_not_removable", GSError.GetLastErrorString());
		return { ok = true, payload = payload };
	}
	if (!GSRoad.RemoveRoadStation(place.tile)) return D4_TruckFail("stop_remove_failed", GSError.GetLastErrorString());
	payload.removed = true;
	return { ok = true, payload = payload };
}

function D4_TakeDownDepot(tile, kind) {
	if (kind == "road_depot") return GSRoad.RemoveRoadDepot(tile);
	if (kind == "ship_depot") return GSMarine.RemoveWaterDepot(tile);
	return GSTile.DemolishTile(tile);
}

/* The game refuses while a vehicle is inside. The track or road in front stays. */
function D4_RemoveDepot(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	D4_SelectRoadType();
	local kind = D4_TileKind(place.tile);
	if (!D4_ListHas(["rail_depot", "road_depot", "ship_depot"], kind) || GSTile.GetOwner(place.tile) != company_id) return D4_TruckFail("no_own_depot_here", D4_PointKey(place.point));
	local payload = { location = place.point, kind = kind, removed = false };
	{
		local test = GSTestMode();
		if (!D4_TakeDownDepot(place.tile, kind)) return D4_TruckFail("depot_not_removable", GSError.GetLastErrorString());
	}
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_TakeDownDepot(place.tile, kind)) return D4_TruckFail("depot_remove_failed", GSError.GetLastErrorString());
	payload.removed = true;
	return { ok = true, payload = payload };
}

function D4_RemoveBridge(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local bridge = GSBridge.IsBridgeTile(place.tile);
	if ((!bridge && !GSTunnel.IsTunnelTile(place.tile)) || GSTile.GetOwner(place.tile) != company_id) return D4_TruckFail("no_own_bridge_here", D4_PointKey(place.point));
	local other = bridge ? GSBridge.GetOtherBridgeEnd(place.tile) : GSTunnel.GetOtherTunnelEnd(place.tile);
	local payload = { location = place.point, other_end = D4_FromTile(other), kind = bridge ? "bridge" : "tunnel", removed = false };
	{
		local test = GSTestMode();
		if (!(bridge ? GSBridge.RemoveBridge(place.tile) : GSTunnel.RemoveTunnel(place.tile))) return D4_TruckFail("bridge_not_removable", GSError.GetLastErrorString());
	}
	if (request.dry_run) return { ok = true, payload = payload };
	if (!(bridge ? GSBridge.RemoveBridge(place.tile) : GSTunnel.RemoveTunnel(place.tile))) return D4_TruckFail("bridge_remove_failed", GSError.GetLastErrorString());
	payload.removed = true;
	return { ok = true, payload = payload };
}
