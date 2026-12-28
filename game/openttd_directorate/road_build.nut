/*
 * Building roads: a described road, a searched road, bridges, tunnels, and depots.
 * Every command only checks unless dry_run is false.
 */
D4_ROAD_MAX_SEARCH <- 6000;
D4_ROAD_MAX_TILES <- 400;
D4_ROAD_JOIN_TRIES <- 20;

/* Straight pieces are built whole, because half a road tile cannot lie on a slope. */
function D4_RoadSegments(points) {
	local segments = [];
	local from = 0;
	for (local i = 1; i < points.len(); i++) {
		local last = i == points.len() - 1;
		if (!last) {
			local straight = points[i].x - points[i - 1].x == points[i + 1].x - points[i].x && points[i].y - points[i - 1].y == points[i + 1].y - points[i].y;
			if (straight) continue;
		}
		segments.append([points[from], points[i]]);
		from = i;
	}
	return segments;
}

/* Checks or builds the road through the points and tells where it stops. */
function D4_BuildRoadThrough(company_id, points, dry_run) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	local segments = D4_RoadSegments(points);
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		foreach (segment in segments) {
			if (GSRoad.BuildRoad(D4_ToTile(segment[0]), D4_ToTile(segment[1]))) continue;
			if (GSError.GetLastError() == GSError.ERR_ALREADY_BUILT) continue;
			return D4_TruckFail("road_not_buildable", GSError.GetLastErrorString(), { from = segment[0], to = segment[1] });
		}
		cost = account.GetCosts();
	}
	local payload = { from = points[0], to = points[points.len() - 1], tiles = points.len(), cost = cost, built = false };
	if (dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost + cost / 10)) return D4_TruckFail("insufficient_funds", cost.tostring());
	foreach (i, segment in segments) {
		if (GSRoad.BuildRoad(D4_ToTile(segment[0]), D4_ToTile(segment[1]))) continue;
		if (GSError.GetLastError() == GSError.ERR_ALREADY_BUILT) continue;
		/* Building again is harmless, so the finished part stays for a second attempt. */
		return D4_TruckFail("road_build_failed", GSError.GetLastErrorString(), { from = segment[0], to = segment[1], segments_done = i });
	}
	payload.built = true;
	return { ok = true, payload = payload };
}

function D4_BuildRoad(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", steps = "array", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "steps"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.steps.len() < 1 || params.steps.len() > D4_LAY_MAX_STEPS) return D4_TruckFail("invalid_steps", "1.." + D4_LAY_MAX_STEPS);
	local moves = {};
	moves["x+"] <- [1, 0];
	moves["x-"] <- [-1, 0];
	moves["y+"] <- [0, 1];
	moves["y-"] <- [0, -1];
	local points = [D4_Point(params.x, params.y)];
	if (!D4_IsPointOnMap(points[0])) return D4_TruckFail("out_of_map", "");
	foreach (step in params.steps) {
		if (!D4_IsArray(step) || step.len() != 2 || !(step[0] in moves) || typeof step[1] != "integer" || step[1] < 1) return D4_TruckFail("invalid_step", "expected [x+|x-|y+|y-, count]");
		for (local i = 0; i < step[1]; i++) {
			local last = points[points.len() - 1];
			local next = D4_Point(last.x + moves[step[0]][0], last.y + moves[step[0]][1]);
			if (!D4_IsPointOnMap(next)) return D4_TruckFail("out_of_map", D4_PointKey(next));
			if (points.len() >= D4_ROAD_MAX_TILES) return D4_TruckFail("road_too_long", D4_ROAD_MAX_TILES.tostring());
			points.append(next);
		}
	}
	return D4_BuildRoadThrough(company_id, points, request.dry_run);
}

/* A queue that always gives the entry with the lowest key. Entries are [key, value]. */
class D4_RoadQueue {
	items = null;
	constructor() { this.items = []; }
	function Push(key, value) {
		local i = this.items.len();
		this.items.append([key, value]);
		while (i > 0) {
			local above = (i - 1) / 2;
			if (this.items[above][0] <= key) break;
			this.items[i] = this.items[above];
			i = above;
		}
		this.items[i] = [key, value];
	}
	function Pop() {
		local top = this.items[0];
		local last = this.items.pop();
		local size = this.items.len();
		if (size == 0) return top[1];
		local i = 0;
		for (local child = 1; child < size; child = 2 * i + 1) {
			if (child + 1 < size && this.items[child + 1][0] < this.items[child][0]) child++;
			if (this.items[child][0] >= last[0]) break;
			this.items[i] = this.items[child];
			i = child;
		}
		this.items[i] = last;
		return top[1];
	}
}

/* Whether a road can run previous -> tile -> next. Track may only be crossed straight. */
function D4_RoadCanPass(previous, tile, next) {
	if (GSRoad.IsRoadTile(tile)) return GSRoad.CanBuildConnectedRoadPartsHere(tile, previous, next) >= 0;
	if (GSRail.IsRailTile(tile)) {
		if (next - tile != tile - previous || GSRail.IsRailStationTile(tile) || GSRail.IsRailDepotTile(tile) || GSBridge.IsBridgeTile(tile) || GSTunnel.IsTunnelTile(tile)) return false;
		return GSRoad.BuildRoad(previous, next);
	}
	return GSTile.IsBuildable(tile) && GSRoad.CanBuildConnectedRoadPartsHere(tile, previous, next) > 0;
}

/* Finds a road between two tiles, preferring roads that exist, and builds what is missing. */
function D4_BuildRoadRoute(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x0", "y0", "x1", "y1"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local first = D4_Point(params.x0, params.y0);
	local last = D4_Point(params.x1, params.y1);
	if (!D4_IsPointOnMap(first) || !D4_IsPointOnMap(last)) return D4_TruckFail("out_of_map", "");
	local start = D4_ToTile(first);
	local goal = D4_ToTile(last);
	if (start == goal) return D4_TruckFail("same_tile", D4_PointKey(first));
	local points = [];
	local searched = 0;
	{
		local mode = GSCompanyMode(company_id);
		if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
		if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
		local test = GSTestMode();
		foreach (tile in [start, goal]) if (!GSRoad.IsRoadTile(tile) && !GSTile.IsBuildable(tile)) return D4_TruckFail("end_not_usable", D4_PointKey(D4_FromTile(tile)));
		local offsets = [1, -1, GSMap.GetMapSizeX(), -GSMap.GetMapSizeX()];
		local queue = D4_RoadQueue();
		local cost = {};
		local came = {};
		local closed = {};
		cost[start] <- 0;
		queue.Push(0, start);
		local found = false;
		while (queue.items.len() > 0 && searched < D4_ROAD_MAX_SEARCH) {
			local tile = queue.Pop();
			if (tile in closed) continue;
			closed[tile] <- true;
			searched++;
			if (tile == goal) { found = true; break; }
			local previous = tile in came ? came[tile] : null;
			foreach (offset in offsets) {
				local next = tile + offset;
				if (next in closed || !GSMap.IsValidTile(next) || GSMap.DistanceManhattan(tile, next) != 1) continue;
				if (!GSRoad.IsRoadTile(next) && !GSTile.IsBuildable(next) && !GSRail.IsRailTile(next)) continue;
				if (previous != null && !D4_RoadCanPass(previous, tile, next)) continue;
				local step = GSRoad.AreRoadTilesConnected(tile, next) ? 1 : (GSRoad.IsRoadTile(next) ? 2 : 3);
				if (GSTile.GetSlope(next) != GSTile.SLOPE_FLAT) step += 1;
				if (GSRail.IsRailTile(next)) step += 6;
				if (previous != null && next - tile != tile - previous) step += 1;
				local total = cost[tile] + step;
				if (next in cost && cost[next] <= total) continue;
				cost[next] <- total;
				came[next] <- tile;
				/* Leaning towards the goal gives up the very best road for a much shorter search. */
				queue.Push(total + 2 * GSMap.DistanceManhattan(next, goal), next);
			}
		}
		if (!found) return D4_TruckFail(searched >= D4_ROAD_MAX_SEARCH ? "road_search_limit" : "no_road_route", searched.tostring());
		local tile = goal;
		points.append(D4_FromTile(tile));
		while (tile in came) {
			tile = came[tile];
			points.append(D4_FromTile(tile));
		}
		points.reverse();
	}
	if (points.len() > D4_ROAD_MAX_TILES) return D4_TruckFail("road_too_long", points.len().tostring());
	local result = D4_BuildRoadThrough(company_id, points, request.dry_run);
	result.payload.searched <- searched;
	local corners = [points[0]];
	foreach (segment in D4_RoadSegments(points)) corners.append(segment[1]);
	result.payload.corners <- corners.len() > 40 ? corners.slice(0, 40) : corners;
	return result;
}

function D4_BuildRoadBridge(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x0", "y0", "x1", "y1"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local first = D4_Point(params.x0, params.y0);
	local last = D4_Point(params.x1, params.y1);
	if (!D4_IsPointOnMap(first) || !D4_IsPointOnMap(last)) return D4_TruckFail("out_of_map", "");
	if ((first.x == last.x) == (first.y == last.y)) return D4_TruckFail("invalid_bridge", "both ends must be in one row or column");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	local length = GSMap.DistanceManhattan(D4_ToTile(first), D4_ToTile(last)) + 1;
	local best = null;
	local bridges = GSBridgeList_Length(length);
	for (local b = bridges.Begin(); !bridges.IsEnd(); b = bridges.Next()) if (best == null || GSBridge.GetMaxSpeed(b) > GSBridge.GetMaxSpeed(best)) best = b;
	if (best == null) return D4_TruckFail("no_bridge_of_length", length.tostring());
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSBridge.BuildBridge(GSVehicle.VT_ROAD, best, D4_ToTile(first), D4_ToTile(last))) return D4_TruckFail("bridge_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { length = length, max_speed = GSBridge.GetMaxSpeed(best), cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSBridge.BuildBridge(GSVehicle.VT_ROAD, best, D4_ToTile(first), D4_ToTile(last))) return D4_TruckFail("bridge_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	return { ok = true, payload = payload };
}

/* The game itself decides where a tunnel comes out: straight ahead at the same height. */
function D4_BuildTunnel(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", transport = "string", rail_type = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "transport"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.transport != "road" && params.transport != "rail") return D4_TruckFail("invalid_transport", "road or rail");
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local rail = params.transport == "rail";
	local type = rail ? GSVehicle.VT_RAIL : GSVehicle.VT_ROAD;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (rail ? !D4_SelectTrackType(params) : !D4_SelectRoadType()) return D4_TruckFail(rail ? "rail_type_unavailable" : "road_type_unavailable", "");
	local tile = D4_ToTile(point);
	local other = GSTunnel.GetOtherTunnelEnd(tile);
	if (!GSMap.IsValidTile(other) || other == tile) return D4_TruckFail("no_tunnel_here", "the tile must slope straight up into a hill");
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSTunnel.BuildTunnel(type, tile)) return D4_TruckFail("tunnel_not_buildable", GSError.GetLastErrorString(), { exit = D4_FromTile(other) });
		cost = account.GetCosts();
	}
	local payload = { entrance = point, exit = D4_FromTile(other), length = GSMap.DistanceManhattan(tile, other) + 1, cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSTunnel.BuildTunnel(type, tile)) return D4_TruckFail("tunnel_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	return { ok = true, payload = payload };
}

/* The depot opens onto the road tile next to it, and is joined to that road. */
function D4_BuildRoadDepot(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", front_x = "integer", front_y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "front_x", "front_y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local point = D4_Point(params.x, params.y);
	local face = D4_Point(params.front_x, params.front_y);
	if (!D4_IsPointOnMap(point) || !D4_IsPointOnMap(face) || !D4_IsAdjacent(point, face)) return D4_TruckFail("invalid_depot_side", "front must be a neighbouring tile");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	local tile = D4_ToTile(point);
	local front = D4_ToTile(face);
	if (!GSRoad.IsRoadTile(front)) return D4_TruckFail("no_road_in_front", D4_PointKey(face));
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSRoad.BuildRoadDepot(tile, front)) return D4_TruckFail("depot_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { location = point, depot_tile = tile, cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost * 3)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSRoad.BuildRoadDepot(tile, front)) return D4_TruckFail("depot_build_failed", GSError.GetLastErrorString());
	/* On a busy road a vehicle is often in the way, but not for long. */
	local joined = false;
	local reason = "";
	for (local tries = 0; tries < D4_ROAD_JOIN_TRIES && !joined; tries++) {
		if (tries > 0) GSController.Sleep(10);
		joined = GSRoad.BuildRoad(tile, front) || GSError.GetLastError() == GSError.ERR_ALREADY_BUILT;
		if (!joined) reason = GSError.GetLastErrorString();
		if (!joined && GSError.GetLastError() != GSError.ERR_VEHICLE_IN_THE_WAY) break;
	}
	if (!joined) {
		GSRoad.RemoveRoadDepot(tile);
		return D4_TruckFail("depot_not_connected", reason);
	}
	payload.built = true;
	return { ok = true, payload = payload };
}
