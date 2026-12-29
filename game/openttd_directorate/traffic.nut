/* Trains that stand and what holds them, and signals that make trains stand in the way. */
D4_TRAFFIC_MAX_TILES <- 80;
D4_SIGNAL_CHECK_MAX_AREA <- 16384;

/* Lengths are in sixteenths of a tile, as the game counts them. A corner piece is half as long
 * as a straight one. The steps lead to the next tile on, over a bridge or through a tunnel if
 * there is one; there are none at an end. */
function D4_TrackSteps(company_id, tile, move, before) {
	if (D4_IsOwnRailSpan(tile, company_id)) {
		local other = GSBridge.IsBridgeTile(tile) ? GSBridge.GetOtherBridgeEnd(tile) : GSTunnel.GetOtherTunnelEnd(tile);
		local width = GSMap.GetMapSizeX();
		local span = other - tile;
		local along = abs(span) < width ? (span > 0 ? 1 : -1) : (span > 0 ? width : -width);
		if (along != move) return [];
		return [{ tile = other + move, move = move, before = move, length = 16 * (GSMap.DistanceManhattan(tile, other) + 1), far_end = other }];
	}
	local out = [];
	if (GSRail.IsRailDepotTile(tile)) return out;
	foreach (turn in D4_TrackExits(company_id, tile, move, before)) out.append({ tile = tile + turn, move = turn, before = move, length = turn == move ? 16 : 8, far_end = tile });
	return out;
}

/* A train waits on the tile before a signal, so the signal next to it tells which way it faces.
 * Null when that is unclear. */
function D4_FacingOf(company_id, tile) {
	local width = GSMap.GetMapSizeX();
	local found = null;
	foreach (move in [1, -1, width, -width]) {
		local next = tile + move;
		if (!GSMap.IsValidTile(next) || !D4_IsOwnTrack(next, company_id) || GSRail.IsRailStationTile(next)) continue;
		if (GSRail.GetSignalType(next, tile) == GSRail.SIGNALTYPE_NONE || !D4_CanEnterTrack(tile, next, company_id)) continue;
		if (found != null) return null;
		found = move;
	}
	return found;
}

/* The tiles under a waiting train, front first. */
function D4_TilesUnder(company_id, tile, facing, length) {
	local out = [];
	local at = { tile = tile, move = -facing, before = -facing };
	for (local steps = 0; length > 0 && steps < 64; steps++) {
		if (!D4_IsOwnTrack(at.tile, company_id) && !D4_IsOwnRailSpan(at.tile, company_id)) break;
		out.append(at.tile);
		local next = D4_TrackSteps(company_id, at.tile, at.move, at.before);
		if (next.len() != 1) break;
		if (next[0].far_end != at.tile) out.append(next[0].far_end);
		length -= next[0].length;
		at = next[0];
	}
	return out;
}

/* Whose way is taken by whom. A standing train holds the tiles under it, and so holds back all
 * that must cross them. A ring of trains that hold each other never dissolves by itself. */
function D4_FindBlockedTrains(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, {});
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local trains = [];
	local taken = {};
	local moving = 0;
	local list = GSVehicleList();
	for (local v = list.Begin(); !list.IsEnd(); v = list.Next()) {
		if (GSVehicle.GetVehicleType(v) != GSVehicle.VT_RAIL || !GSVehicle.IsPrimaryVehicle(v) || GSVehicle.IsInDepot(v)) continue;
		local tile = GSVehicle.GetLocation(v);
		local waits = GSVehicle.GetCurrentSpeed(v) == 0 && GSVehicle.GetState(v) == GSVehicle.VS_RUNNING;
		if (GSVehicle.GetCurrentSpeed(v) > 0) moving++;
		local facing = waits ? D4_FacingOf(company_id, tile) : null;
		local under = facing == null ? [tile] : D4_TilesUnder(company_id, tile, facing, GSVehicle.GetLength(v));
		local i = trains.len();
		trains.append({ v = v, tile = tile, waits = waits, facing = facing, held_by = [] });
		foreach (t in under) { if (!(t in taken)) taken[t] <- []; taken[t].append(i); }
	}
	/* From its signal a train looks ahead as far as the next one that faces it. */
	foreach (i, train in trains) {
		if (train.facing == null) continue;
		local queue = [{ tile = train.tile + train.facing, move = train.facing, before = train.facing }];
		local seen = {};
		for (local head = 0; head < queue.len() && head < D4_TRAFFIC_MAX_TILES; head++) {
			local at = queue[head];
			local key = at.tile + ":" + at.move;
			if (key in seen) continue;
			seen[key] <- true;
			if (at.tile in taken) {
				local other = false;
				foreach (j in taken[at.tile]) if (j != i) { other = true; if (!D4_ListHas(train.held_by, j)) train.held_by.append(j); }
				if (other) continue;
			}
			if (head > 0 && D4_IsOwnTrack(at.tile, company_id) && !GSRail.IsRailStationTile(at.tile)) {
				local ahead = GSRail.GetSignalType(at.tile, at.tile - at.move);
				if (ahead != GSRail.SIGNALTYPE_NONE) continue;
				/* A one-way signal seen from behind is a wall. */
				local wall = false;
				foreach (signal in D4_TileSignals(at.tile)) if (signal.type == "path_one_way") wall = true;
				if (wall) continue;
			}
			foreach (step in D4_TrackSteps(company_id, at.tile, at.move, at.before)) queue.append(step);
		}
	}
	/* A train is caught when all that hold it are caught as well: take away, again and again,
	 * those that something still moving holds. */
	local caught = {};
	foreach (i, train in trains) if (train.facing != null && train.held_by.len() > 0) caught[i] <- true;
	for (local round = 0; round < 64; round++) {
		local freed = [];
		foreach (i, yes in caught) foreach (j in trains[i].held_by) if (!(j in caught)) { freed.append(i); break; }
		if (freed.len() == 0) break;
		foreach (i in freed) delete caught[i];
	}
	local name = function(i) : (trains) { return { vehicle_id = trains[i].v, name = GSVehicle.GetName(trains[i].v), location = D4_FromTile(trains[i].tile) }; };
	local rows = [];
	local waiting = 0;
	foreach (i, train in trains) {
		if (!train.waits) continue;
		waiting++;
		if (rows.len() >= 60) continue;
		local row = name(i);
		row.held_by <- [];
		foreach (j in train.held_by) if (row.held_by.len() < 6) row.held_by.append(GSVehicle.GetName(trains[j].v));
		row.caught <- i in caught;
		rows.append(row);
	}
	local ring = [];
	foreach (i, yes in caught) ring.append(name(i));
	return { ok = true, payload = { trains = trains.len(), moving = moving, waiting = waiting, deadlock = ring.len() > 0, caught = ring, waiting_trains = rows } };
}

/* Whether the tile has track that does not lead to the side a train leaves it by. A train that
 * stands there keeps others from going a different way. */
function D4_HasOtherWay(tile, leave) {
	local width = GSMap.GetMapSizeX();
	/* The sides that each piece joins. */
	local pieces = { x = [1, -1], y = [width, -width], n = [-1, -width], s = [1, width], w = [1, -width], e = [-1, width] };
	foreach (name, sides in pieces) if (D4_TrackNames(tile).find(name) != null && sides[0] != leave && sides[1] != leave) return true;
	return false;
}

/* Signals where a waiting train reaches back over a place where others go another way. */
function D4_CheckSignals(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", train_tiles = "integer" });
	if (!request.ok) return request;
	foreach (key in ["x0", "y0", "x1", "y1"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (!D4_IsPointOnMap(D4_Point(params.x0, params.y0)) || !D4_IsPointOnMap(D4_Point(params.x1, params.y1))) return D4_TruckFail("out_of_map", "");
	if (params.x1 < params.x0 || params.y1 < params.y0) return D4_TruckFail("invalid_area", "x0 <= x1 and y0 <= y1 required");
	if ((params.x1 - params.x0 + 1) * (params.y1 - params.y0 + 1) > D4_SIGNAL_CHECK_MAX_AREA) return D4_TruckFail("area_too_large", D4_SIGNAL_CHECK_MAX_AREA.tostring());
	if (D4_Has(params, "train_tiles") && (params.train_tiles < 1 || params.train_tiles > 64)) return D4_TruckFail("invalid_train_tiles", "1..64");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	/* Each network has trains of its own length. */
	local longest = {};
	local list = GSVehicleList();
	for (local v = list.Begin(); !list.IsEnd(); v = list.Next()) {
		if (GSVehicle.GetVehicleType(v) != GSVehicle.VT_RAIL || !GSVehicle.IsPrimaryVehicle(v)) continue;
		local type = GSEngine.GetRailType(GSVehicle.GetEngineType(v));
		local length = GSVehicle.GetLength(v);
		if (!(type in longest) || longest[type] < length) longest[type] <- length;
	}
	local width = GSMap.GetMapSizeX();
	local behind = {};
	behind["x-"] <- -1;
	behind["x+"] <- 1;
	behind["y-"] <- -width;
	behind["y+"] <- width;
	local checked = 0;
	local rows = [];
	for (local y = params.y0; y <= params.y1; y++) for (local x = params.x0; x <= params.x1; x++) {
		local tile = GSMap.GetTileIndex(x, y);
		if (!D4_IsOwnTrack(tile, company_id)) continue;
		local signals = D4_TileSignals(tile);
		if (signals.len() == 0) continue;
		local type = GSRail.GetRailType(tile);
		local length = D4_Has(params, "train_tiles") ? params.train_tiles * 16 : ((type in longest) ? longest[type] : 0);
		foreach (signal in signals) {
			checked++;
			local move = behind[signal.from];
			local queue = [{ tile = tile + move, move = move, before = move, used = 0 }];
			local nearest = null;
			local seen = {};
			for (local head = 0; head < queue.len() && head < 64; head++) {
				local at = queue[head];
				if (at.used >= length || (at.tile + ":" + at.move) in seen) continue;
				seen[at.tile + ":" + at.move] <- true;
				local plain = D4_IsOwnTrack(at.tile, company_id);
				if (!plain && !D4_IsOwnRailSpan(at.tile, company_id)) continue;
				/* A platform or another signal that faces the same way ends the search. */
				if (plain && GSRail.IsRailStationTile(at.tile)) continue;
				if (plain && !D4_HasLoneTrack(at.tile) && D4_HasOtherWay(at.tile, -at.move)) {
					if (nearest == null || at.used < nearest.used) nearest = at;
					continue;
				}
				foreach (step in D4_TrackSteps(company_id, at.tile, at.move, at.before)) queue.append({ tile = step.tile, move = step.move, before = step.before, used = at.used + step.length });
			}
			if (nearest != null) rows.append({ signal = D4_Point(x, y), from = signal.from, blocks = D4_FromTile(nearest.tile), room_tiles = nearest.used / 16, train_tiles = (length + 15) / 16 });
		}
	}
	rows.sort(function(a, b) { return b.room_tiles - a.room_tiles; });
	return { ok = true, payload = { signals = checked, too_close = rows.len(), rows = rows.len() > 100 ? rows.slice(0, 100) : rows } };
}
