/* What is where: an area of the map as text, one tile in full, and the company's stations.
 * Nothing here changes the game. */
D4_MAP_MAX_TILES <- 2048;
D4_MAP_MAX_WIDTH <- 128;
D4_STATION_MAX_ROWS <- 80;

function D4_IsRailSpan(tile) {
	return (GSBridge.IsBridgeTile(tile) || GSTunnel.IsTunnelTile(tile)) && GSTile.HasTransportType(tile, GSTile.TRANSPORT_RAIL);
}

function D4_TileKind(tile) {
	if (GSRail.IsRailDepotTile(tile)) return "rail_depot";
	if (GSRoad.IsRoadDepotTile(tile)) return "road_depot";
	if (GSMarine.IsWaterDepotTile(tile)) return "ship_depot";
	if (GSTile.IsStationTile(tile)) return "station";
	if (GSBridge.IsBridgeTile(tile)) return "bridge";
	if (GSTunnel.IsTunnelTile(tile)) return "tunnel";
	if (GSRail.IsLevelCrossingTile(tile)) return "crossing";
	if (GSRail.IsRailTile(tile)) return "rail";
	if (GSTile.HasTransportType(tile, GSTile.TRANSPORT_ROAD)) return "road";
	if (GSIndustry.IsValidIndustry(GSIndustry.GetIndustryID(tile))) return "industry";
	if (GSTile.IsWaterTile(tile)) return "water";
	if (D4_IsHouseTile(tile)) return "house";
	if (GSTile.HasTreeOnTile(tile)) return "trees";
	if (GSTile.IsFarmTile(tile)) return "field";
	return GSTile.IsBuildable(tile) ? "free" : "other";
}

function D4_KindSigns() {
	return { rail_depot = "D", road_depot = "d", ship_depot = "V", station = "S", bridge = "B", tunnel = "T", crossing = "+", rail = "#", road = "r", industry = "I", water = "~", house = "h", trees = "t", field = "f", free = ".", other = "x" };
}

/* n joins the sides x- and y-, s joins x+ and y+, w joins x+ and y-, e joins x- and y+. */
function D4_TrackNames(tile) {
	local tracks = GSRail.GetRailTracks(tile);
	local out = "";
	if (tracks == GSRail.RAILTRACK_INVALID) return out;
	foreach (pair in [[GSRail.RAILTRACK_NE_SW, "x"], [GSRail.RAILTRACK_NW_SE, "y"], [GSRail.RAILTRACK_NW_NE, "n"], [GSRail.RAILTRACK_SW_SE, "s"], [GSRail.RAILTRACK_NW_SW, "w"], [GSRail.RAILTRACK_NE_SE, "e"]]) if ((tracks & pair[0]) != 0) out += pair[1];
	return out;
}

function D4_SignalName(type) {
	if (type == GSRail.SIGNALTYPE_PBS) return "path";
	if (type == GSRail.SIGNALTYPE_PBS_ONEWAY) return "path_one_way";
	return "block";
}

/* Signals by the side that the trains obeying them come from, as place_signal takes it. */
function D4_TileSignals(tile) {
	local out = [];
	if (!GSRail.IsRailTile(tile) || GSTile.IsStationTile(tile) || GSRail.IsRailDepotTile(tile)) return out;
	local width = GSMap.GetMapSizeX();
	foreach (side in [["x-", -1], ["x+", 1], ["y-", -width], ["y+", width]]) {
		local front = tile + side[1];
		if (!GSMap.IsValidTile(front) || GSMap.DistanceManhattan(tile, front) != 1) continue;
		local type = GSRail.GetSignalType(tile, front);
		if (type != GSRail.SIGNALTYPE_NONE) out.append({ from = side[0], type = D4_SignalName(type) });
	}
	return out;
}

function D4_MapArea(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", rails = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x0", "y0", "x1", "y1"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (!D4_IsPointOnMap(D4_Point(params.x0, params.y0)) || !D4_IsPointOnMap(D4_Point(params.x1, params.y1))) return D4_TruckFail("out_of_map", "");
	if (params.x1 < params.x0 || params.y1 < params.y0) return D4_TruckFail("invalid_area", "x0 <= x1 and y0 <= y1 required");
	local width = params.x1 - params.x0 + 1;
	if (width > D4_MAP_MAX_WIDTH || width * (params.y1 - params.y0 + 1) > D4_MAP_MAX_TILES) return D4_TruckFail("area_too_large", D4_MAP_MAX_TILES + " tiles, " + D4_MAP_MAX_WIDTH + " wide");
	local with_rails = D4_Has(params, "rails") && params.rails;
	local signs = D4_KindSigns();
	local seen = {};
	local rows = [];
	local rails = [];
	local stations = {};
	for (local y = params.y0; y <= params.y1; y++) {
		local row = "";
		local track = "";
		for (local x = params.x0; x <= params.x1; x++) {
			local tile = GSMap.GetTileIndex(x, y);
			local kind = D4_TileKind(tile);
			row += signs[kind];
			seen[kind] <- signs[kind];
			if (kind == "station") {
				local id = GSStation.GetStationID(tile);
				if (GSStation.IsValidStation(id) && !(id in stations) && stations.len() < 64) stations[id] <- GSBaseStation.GetName(id);
			}
			if (!with_rails || (kind != "rail" && kind != "crossing")) continue;
			track += (track == "" ? "" : " ") + x + ":" + D4_TrackNames(tile);
			foreach (signal in D4_TileSignals(tile)) track += "[" + signal.from + (signal.type == "path_one_way" ? "!" : (signal.type == "block" ? "b" : "")) + "]";
		}
		rows.append(y + " " + row);
		if (track != "") rails.append(y + " " + track);
	}
	local names = [];
	foreach (id, name in stations) names.append({ station_id = id, name = name });
	local payload = { x0 = params.x0, y0 = params.y0, legend = seen, rows = rows, stations = names };
	if (with_rails) payload.rails <- rails;
	return { ok = true, payload = payload };
}

function D4_TileInfo(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer" });
	if (!request.ok) return request;
	foreach (key in ["x", "y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local tile = D4_ToTile(point);
	local owner = GSTile.GetOwner(tile);
	local town = GSTile.GetClosestTown(tile);
	local payload = {
		location = point,
		kind = D4_TileKind(tile),
		owner_company_id = owner == GSCompany.COMPANY_INVALID ? null : owner,
		height = GSTile.GetMaxHeight(tile),
		flat = GSTile.GetSlope(tile) == GSTile.SLOPE_FLAT,
		slope = GSTile.GetSlope(tile),
		buildable = GSTile.IsBuildable(tile),
		closest_town = GSTown.IsValidTown(town) ? GSTown.GetName(town) : null,
	};
	if (payload.kind == "station") {
		local id = GSStation.GetStationID(tile);
		if (GSStation.IsValidStation(id)) { payload.station_id <- id; payload.station <- GSBaseStation.GetName(id); }
	}
	local industry = GSIndustry.GetIndustryID(tile);
	if (GSIndustry.IsValidIndustry(industry)) { payload.industry_id <- industry; payload.industry <- GSIndustry.GetName(industry); }
	if (GSRail.IsRailTile(tile) || GSRail.IsRailDepotTile(tile) || D4_IsRailSpan(tile)) payload.rail_type <- GSRail.GetRailType(tile);
	if (GSRail.IsRailTile(tile)) {
		payload.track <- D4_TrackNames(tile);
		payload.signals <- D4_TileSignals(tile);
	}
	if (GSBridge.IsBridgeTile(tile)) payload.other_end <- D4_FromTile(GSBridge.GetOtherBridgeEnd(tile));
	if (GSTunnel.IsTunnelTile(tile)) payload.other_end <- D4_FromTile(GSTunnel.GetOtherTunnelEnd(tile));
	if (GSRail.IsRailDepotTile(tile)) payload.opens_onto <- D4_FromTile(GSRail.GetRailDepotFrontTile(tile));
	if (GSRoad.IsRoadDepotTile(tile)) payload.opens_onto <- D4_FromTile(GSRoad.GetRoadDepotFrontTile(tile));
	return { ok = true, payload = payload };
}

function D4_StationKindNames(id) {
	local out = [];
	foreach (pair in [[GSStation.STATION_TRAIN, "train"], [GSStation.STATION_BUS_STOP, "bus"], [GSStation.STATION_TRUCK_STOP, "truck"], [GSStation.STATION_AIRPORT, "airport"], [GSStation.STATION_DOCK, "dock"]]) if (GSStation.HasStationType(id, pair[0])) out.append(pair[1]);
	return out;
}

function D4_ListStations(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { name = "string", station_type = "string", cargo_label = "string", unserved_only = "bool", limit = "integer", offset = "integer" });
	if (!request.ok) return request;
	local only = null;
	if (D4_Has(params, "cargo_label")) {
		only = D4_CargoTypeByLabel(params.cargo_label);
		if (only == null) return D4_TruckFail("unknown_cargo", params.cargo_label);
	}
	if (D4_Has(params, "station_type") && !D4_ListHas(["train", "bus", "truck", "airport", "dock"], params.station_type)) return D4_TruckFail("invalid_station_type", "train, bus, truck, airport, or dock");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 40, 1, D4_STATION_MAX_ROWS);
	local offset = D4_ClampInt(D4_Has(params, "offset") ? params.offset : null, 0, 0, 100000);
	local cargoes = [];
	local list = GSCargoList();
	for (local c = list.Begin(); !list.IsEnd(); c = list.Next()) if (only == null || c == only) cargoes.append(c);
	local picked = [];
	local stations = GSStationList(GSStation.STATION_ANY);
	for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next()) {
		if (D4_Has(params, "name") && GSBaseStation.GetName(id).find(params.name) == null) continue;
		local kinds = D4_StationKindNames(id);
		if (D4_Has(params, "station_type") && !D4_ListHas(kinds, params.station_type)) continue;
		local vehicles = GSVehicleList_Station(id).Count();
		if (D4_Has(params, "unserved_only") && params.unserved_only && vehicles > 0) continue;
		if (only != null && !GSStation.HasCargoRating(id, only) && GSStation.GetCargoWaiting(id, only) == 0) continue;
		local waiting = 0;
		foreach (c in cargoes) waiting += GSStation.GetCargoWaiting(id, c);
		picked.append({ id = id, kinds = kinds, vehicles = vehicles, waiting = waiting });
	}
	picked.sort(function(a, b) { return a.waiting == b.waiting ? D4_Compare(a.id, b.id) : D4_Compare(b.waiting, a.waiting); });
	local rows = [];
	for (local i = offset; i < picked.len() && rows.len() < limit; i++) {
		local id = picked[i].id;
		local cargo = [];
		foreach (c in cargoes) if (GSStation.HasCargoRating(id, c) || GSStation.GetCargoWaiting(id, c) > 0) cargo.append({ label = D4_SafeCargoLabel(c), waiting = GSStation.GetCargoWaiting(id, c), rating = GSStation.HasCargoRating(id, c) ? GSStation.GetCargoRating(id, c) : null });
		rows.append({ station_id = id, name = GSBaseStation.GetName(id), location = D4_FromTile(GSBaseStation.GetLocation(id)), types = picked[i].kinds, vehicles = picked[i].vehicles, cargo = cargo });
	}
	return { ok = true, payload = { count = picked.len(), offset = offset, truncated = offset + rows.len() < picked.len(), stations = rows } };
}
