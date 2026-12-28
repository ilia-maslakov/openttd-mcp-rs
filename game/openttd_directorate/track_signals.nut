/* Signals along a whole track, up to the next place where a train has a choice. */
D4_SIGNAL_MAX_TILES <- 256;

/* Where a train that entered tile by move can go on to, never through a 90-degree turn. */
function D4_TrackExits(company_id, tile, move, before) {
	local out = [];
	local side = abs(move) == 1 ? GSMap.GetMapSizeX() : 1;
	foreach (turn in [move, side, -side]) {
		if (turn == -before) continue;
		local next = tile + turn;
		if (!GSMap.IsValidTile(next) || GSTile.GetOwner(next) != company_id || !GSRail.AreTilesConnected(tile - move, tile, next)) continue;
		if (GSRail.IsRailDepotTile(next)) {
			if (GSRail.GetRailDepotFrontTile(next) != tile) continue;
		} else if (!D4_IsOwnRailSpan(next, company_id) && !D4_CanEnterTrack(tile, next, company_id)) continue;
		out.append(turn);
	}
	return out;
}

/* One piece of track, or two that never touch: only there can a signal stand. */
function D4_HasLoneTrack(tile) {
	return D4_ListHas(["x", "y", "n", "s", "w", "e", "ns", "we"], D4_TrackNames(tile));
}

function D4_SignalTrack(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", from_x = "integer", from_y = "integer", spacing = "integer", max_tiles = "integer", one_way = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "from_x", "from_y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (D4_Has(params, "spacing") && (params.spacing < 2 || params.spacing > 64)) return D4_TruckFail("invalid_spacing", "2..64");
	if (D4_Has(params, "max_tiles") && (params.max_tiles < 1 || params.max_tiles > D4_SIGNAL_MAX_TILES)) return D4_TruckFail("invalid_max_tiles", "1.." + D4_SIGNAL_MAX_TILES);
	local point = D4_Point(params.x, params.y);
	local from = D4_Point(params.from_x, params.from_y);
	if (!D4_IsPointOnMap(point) || !D4_IsPointOnMap(from) || abs(point.x - from.x) + abs(point.y - from.y) != 1) return D4_TruckFail("invalid_signal_side", "from must be a neighbouring tile");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local tile = D4_ToTile(point);
	if (!D4_IsOwnTrack(tile, company_id) || GSRail.IsRailStationTile(tile)) return D4_TruckFail("no_own_track_here", D4_PointKey(point));
	local spacing = D4_Has(params, "spacing") ? params.spacing : 8;
	local limit = D4_Has(params, "max_tiles") ? params.max_tiles : 128;
	local type = D4_Has(params, "one_way") && !params.one_way ? GSRail.SIGNALTYPE_PBS : GSRail.SIGNALTYPE_PBS_ONEWAY;
	local move = tile - D4_ToTile(from);
	local before = move;
	local width = GSMap.GetMapSizeX();

	/* The walk only notes where signals go; since is the distance from the last signal, clear
	 * the distance from the last join, which a waiting train must not reach back to. */
	local places = [];
	local kept = 0;
	local seen = {};
	local since = spacing;
	local clear = spacing;
	local spot = null;
	local walked = 0;
	local stopped = "max_tiles";
	while (walked < limit) {
		if (D4_IsOwnRailSpan(tile, company_id)) {
			local other = GSBridge.IsBridgeTile(tile) ? GSBridge.GetOtherBridgeEnd(tile) : GSTunnel.GetOtherTunnelEnd(tile);
			local span = other - tile;
			local along = abs(span) < width ? (span > 0 ? 1 : -1) : (span > 0 ? width : -width);
			if (along != move) { stopped = "end_of_track"; break; }
			local length = GSMap.DistanceManhattan(tile, other) + 1;
			walked += length;
			since += length;
			clear += length;
			tile = other + move;
			before = move;
			if (!D4_IsOwnTrack(tile, company_id) && !D4_IsOwnRailSpan(tile, company_id)) { stopped = "end_of_track"; break; }
			continue;
		}
		if (GSRail.IsRailDepotTile(tile)) { stopped = "depot"; break; }
		if (GSRail.IsRailStationTile(tile)) { stopped = "station"; break; }
		local key = tile + ":" + move;
		if (key in seen) { stopped = "loop_closed"; break; }
		seen[key] <- true;
		local exits = D4_TrackExits(company_id, tile, move, before);
		if (exits.len() == 0) { stopped = "end_of_track"; break; }
		local front = tile - move;
		if (!D4_HasLoneTrack(tile)) {
			/* Trains wait before the join, unless they would stand on the one behind them. */
			if (spot != null && spot.clear >= spacing && spot.since > 0) places.append(spot);
			if (exits.len() > 1) { stopped = "junction"; break; }
			spot = null;
			since = 0;
			clear = 0;
		} else {
			local here = GSRail.GetSignalType(tile, front);
			local against = GSRail.GetSignalType(tile, tile + exits[0]);
			if (here != GSRail.SIGNALTYPE_NONE) {
				kept++;
				since = 0;
				spot = null;
			} else if (against == GSRail.SIGNALTYPE_PBS_ONEWAY || against == GSRail.SIGNALTYPE_NORMAL) {
				return D4_TruckFail("one_way_the_other_way", D4_PointKey(D4_FromTile(tile)));
			} else {
				local test = GSTestMode();
				GSRail.SetCurrentRailType(GSRail.GetRailType(tile));
				if (GSRail.BuildSignal(tile, front, type)) {
					spot = { tile = tile, front = front, since = since, clear = clear };
					if (since >= spacing && clear >= spacing) {
						places.append(spot);
						since = 0;
						spot = null;
					}
				}
			}
		}
		walked++;
		since++;
		clear++;
		before = move;
		move = exits[0];
		tile += move;
	}
	local points = [];
	foreach (place in places) points.append(D4_FromTile(place.tile));
	local payload = { signals = points, already_there = kept, tiles = walked, stopped_by = stopped, end = D4_FromTile(tile), built = false };
	if (request.dry_run || places.len() == 0) return { ok = true, payload = payload };
	foreach (i, place in places) {
		GSRail.SetCurrentRailType(GSRail.GetRailType(place.tile));
		if (GSRail.BuildSignal(place.tile, place.front, type)) continue;
		local reason = GSError.GetLastErrorString();
		payload.signals = points.slice(0, i);
		return D4_TruckFail("signal_build_failed", D4_PointKey(points[i]) + " " + reason, payload);
	}
	payload.built = true;
	return { ok = true, payload = payload };
}
