/* Finds the way for a new track between two tiles or two stations, around what is in the way or
 * over it by a bridge, and lays it. */
D4_RAIL_ROUTE_MAX_SEARCH <- 9000;
D4_RAIL_ROUTE_MAX_BRIDGE <- 12;

function D4_RailRouteFree(tile) {
	return GSMap.IsValidTile(tile) && GSTile.IsBuildable(tile);
}

function D4_FastestBridge(length) {
	local best = null;
	local bridges = GSBridgeList_Length(length);
	for (local b = bridges.Begin(); !bridges.IsEnd(); b = bridges.Next()) if (best == null || GSBridge.GetMaxSpeed(b) > GSBridge.GetMaxSpeed(best)) best = b;
	return best;
}

/* The ways out of one end of the route: a move from each tile that stays as it is. A platform
 * is left along its axis, other track only by a side that it reaches. */
function D4_RailRouteEnds(company_id, params, x_key, y_key, station_key) {
	local width = GSMap.GetMapSizeX();
	local out = [];
	if (D4_Has(params, station_key)) {
		if (D4_Has(params, x_key) || D4_Has(params, y_key)) return D4_TruckFail("invalid_field", x_key + " and " + y_key + " do not go with " + station_key);
		local id = params[station_key];
		if (!GSStation.IsValidStation(id) || GSStation.GetOwner(id) != company_id) return D4_TruckFail("station_not_found", id.tostring());
		local tiles = D4_StationRailTiles(id);
		if (tiles.len() == 0) return D4_TruckFail("station_not_found", id + " has no platform");
		foreach (start in D4_StationStarts(tiles)) if (D4_RailRouteFree(start[0] + start[1])) out.append({ tile = start[0], move = start[1] });
		if (out.len() == 0) return D4_TruckFail("no_free_platform_end", id.tostring());
		return { ok = true, ends = out };
	}
	foreach (key in [x_key, y_key]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key + " or " + station_key);
	local point = D4_Point(params[x_key], params[y_key]);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local tile = D4_ToTile(point);
	foreach (move in [1, -1, width, -width]) {
		if (!D4_RailRouteFree(tile + move)) continue;
		if (!D4_RailRouteFree(tile) && !D4_CanEnterTrack(tile + move, tile, company_id)) continue;
		out.append({ tile = tile, move = move });
	}
	if (out.len() == 0) return D4_TruckFail("end_blocked", D4_PointKey(point));
	return { ok = true, ends = out };
}

function D4_BuildRailRoute(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", from_station_id = "integer", to_station_id = "integer", rail_type = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_SelectTrackType(params)) return D4_TruckFail("rail_type_unavailable", "");
	local from = D4_RailRouteEnds(company_id, params, "x0", "y0", "from_station_id");
	if (!from.ok) return from;
	local to = D4_RailRouteEnds(company_id, params, "x1", "y1", "to_station_id");
	if (!to.ok) return to;
	/* The goal is reached by the opposite of a move that leaves it. */
	local goals = {};
	local goal_tiles = [];
	foreach (end in to.ends) {
		goals[end.tile + ":" + (-end.move)] <- true;
		if (!D4_ListHas(goal_tiles, end.tile)) goal_tiles.append(end.tile);
	}
	foreach (end in from.ends) foreach (tile in goal_tiles) if (GSMap.DistanceManhattan(end.tile, tile) < 2) return D4_TruckFail("path_too_short", "");
	local away = function(tile) : (goal_tiles) {
		local least = 1 << 30;
		foreach (goal in goal_tiles) least = min(least, GSMap.DistanceManhattan(tile, goal));
		return least;
	};
	local width = GSMap.GetMapSizeX();
	local nodes = [];
	local found = null;
	local searched = 0;
	{
		local test = GSTestMode();
		local queue = D4_RoadQueue();
		local cost = {};
		local closed = {};
		/* A node is a tile entered by a move; before is the move that led to the tile behind. */
		foreach (end in from.ends) {
			local next = end.tile + end.move;
			nodes.append({ tile = next, move = end.move, before = end.move, from = -1, bridge = false });
			queue.Push(10 + 10 * away(next), nodes.len() - 1);
			cost[next + ":" + end.move + ":" + end.move] <- 10;
		}
		while (queue.items.len() > 0 && searched < D4_RAIL_ROUTE_MAX_SEARCH) {
			local index = queue.Pop();
			local node = nodes[index];
			local key = node.tile + ":" + node.move + ":" + node.before;
			if (key in closed) continue;
			closed[key] <- true;
			searched++;
			if ((node.tile + ":" + node.move) in goals) { found = index; break; }
			local so_far = cost[key];
			local side = abs(node.move) == 1 ? width : 1;
			foreach (turn in node.bridge ? [node.move] : [node.move, side, -side]) {
				if (turn == -node.before) continue;
				local next = node.tile + turn;
				if (!GSMap.IsValidTile(next) || GSMap.DistanceManhattan(node.tile, next) != 1) continue;
				if (!node.bridge && !GSRail.BuildRail(node.tile - node.move, node.tile, next)) continue;
				if (!((next + ":" + turn) in goals) && !D4_RailRouteFree(next)) continue;
				local total = so_far + 10 + (turn == node.move ? 0 : 4) + (GSTile.GetSlope(next) == GSTile.SLOPE_FLAT ? 0 : 3);
				local state = next + ":" + turn + ":" + node.move;
				if (state in cost && cost[state] <= total) continue;
				cost[state] <- total;
				nodes.append({ tile = next, move = turn, before = node.move, from = index, bridge = false });
				queue.Push(total + 10 * away(next), nodes.len() - 1);
			}
			/* When something is ahead, a bridge from this very tile may get over it. */
			if (node.bridge || node.from < 0) continue;
			local blocked = node.tile + node.move;
			if (!GSMap.IsValidTile(blocked) || D4_RailRouteFree(blocked)) continue;
			for (local length = 3; length <= D4_RAIL_ROUTE_MAX_BRIDGE; length++) {
				local far = node.tile + node.move * (length - 1);
				if (!GSMap.IsValidTile(far) || GSMap.DistanceManhattan(node.tile, far) != length - 1) break;
				if (!D4_RailRouteFree(far)) continue;
				local kind = D4_FastestBridge(length);
				if (kind == null || !GSBridge.BuildBridge(GSVehicle.VT_RAIL, kind, node.tile, far)) continue;
				local total = so_far + 15 * length;
				local state = far + ":" + node.move + ":" + node.move;
				if (state in cost && cost[state] <= total) break;
				cost[state] <- total;
				nodes.append({ tile = far, move = node.move, before = node.move, from = index, bridge = true });
				queue.Push(total + 10 * away(far), nodes.len() - 1);
				break;
			}
		}
	}
	if (found == null) return D4_TruckFail(searched >= D4_RAIL_ROUTE_MAX_SEARCH ? "rail_search_limit" : "no_rail_route", searched.tostring());
	local way = [];
	for (local i = found; i >= 0; i = nodes[i].from) way.append(nodes[i]);
	way.reverse();
	/* pieces: a bridge from one node to the next, or the track on a tile between two others. */
	local pieces = [];
	local corners = [D4_FromTile(way[0].tile - way[0].move)];
	local bridges = [];
	for (local i = 0; i < way.len(); i++) {
		local node = way[i];
		local next = i + 1 < way.len() ? way[i + 1] : null;
		if (next != null && next.bridge) {
			pieces.append({ bridge = true, a = node.tile, b = next.tile });
			bridges.append({ from = D4_FromTile(node.tile), to = D4_FromTile(next.tile) });
		} else if (next != null && !node.bridge) pieces.append({ bridge = false, a = node.tile - node.move, b = node.tile, c = next.tile });
		if (next != null && next.move != node.move) corners.append(D4_FromTile(node.tile));
	}
	corners.append(D4_FromTile(way[way.len() - 1].tile));
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		foreach (piece in pieces) if (piece.bridge) GSBridge.BuildBridge(GSVehicle.VT_RAIL, D4_FastestBridge(GSMap.DistanceManhattan(piece.a, piece.b) + 1), piece.a, piece.b); else GSRail.BuildRail(piece.a, piece.b, piece.c);
		cost = account.GetCosts();
	}
	local payload = { tiles = pieces.len(), searched = searched, cost = cost, corners = corners.len() > 60 ? corners.slice(0, 60) : corners, bridges = bridges, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost + cost / 10)) return D4_TruckFail("insufficient_funds", cost.tostring());
	local laid = [];
	foreach (piece in pieces) {
		local done = piece.bridge ? GSBridge.BuildBridge(GSVehicle.VT_RAIL, D4_FastestBridge(GSMap.DistanceManhattan(piece.a, piece.b) + 1), piece.a, piece.b) : GSRail.BuildRail(piece.a, piece.b, piece.c);
		if (done) { laid.append(piece); continue; }
		local reason = GSError.GetLastErrorString();
		foreach (old in laid) if (old.bridge) GSBridge.RemoveBridge(old.a); else GSRail.RemoveRail(old.a, old.b, old.c);
		return D4_TruckFail("track_build_failed", reason, { location = D4_FromTile(piece.bridge ? piece.a : piece.b), taken_back = laid.len() });
	}
	payload.built = true;
	return { ok = true, payload = payload };
}
