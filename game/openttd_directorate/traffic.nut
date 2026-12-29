/* Trains that stand and what holds them. */
D4_TRAFFIC_MAX_TILES <- 80;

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
