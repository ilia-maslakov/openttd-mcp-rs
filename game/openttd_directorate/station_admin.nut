/* Moving vehicles from one station to another, and removing a station nobody uses. */

function D4_StationTypes(station_id) {
	local out = [];
	foreach (type in [GSStation.STATION_TRAIN, GSStation.STATION_TRUCK_STOP, GSStation.STATION_BUS_STOP, GSStation.STATION_AIRPORT, GSStation.STATION_DOCK]) if (GSStation.HasStationType(station_id, type)) out.append(type);
	return out;
}

function D4_StationTilesOfType(station_id, type) {
	local out = [];
	local tiles = GSTileList_StationType(station_id, type);
	for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) out.append(t);
	return out;
}

/* Replaces one station by another in the orders of a vehicle and all that share them. */
function D4_ReplaceOrderStation(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", from_station_id = "integer", to_station_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["vehicle_id", "from_station_id", "to_station_id"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local v = params.vehicle_id;
	if (!GSVehicle.IsValidVehicle(v) || !GSVehicle.IsPrimaryVehicle(v) || GSVehicle.GetOwner(v) != company_id) return D4_TruckFail("vehicle_not_found", v.tostring());
	foreach (id in [params.from_station_id, params.to_station_id]) if (!GSStation.IsValidStation(id) || GSStation.GetOwner(id) != company_id) return D4_TruckFail("station_not_found", id.tostring());
	if (params.from_station_id == params.to_station_id) return D4_TruckFail("same_station", params.to_station_id.tostring());

	local kind = GSVehicle.GetVehicleType(v);
	local positions = [];
	local others = [];
	local old_type = null;
	for (local i = 0; i < GSOrder.GetOrderCount(v); i++) {
		if (!GSOrder.IsGotoStationOrder(v, i)) continue;
		local tile = GSOrder.GetOrderDestination(v, i);
		if (GSStation.GetStationID(tile) == params.from_station_id) positions.append(i);
		else others.append(GSStation.GetStationID(tile));
	}
	if (positions.len() == 0) return D4_TruckFail("station_not_in_orders", params.from_station_id.tostring());
	if (kind == GSVehicle.VT_RAIL) old_type = GSStation.STATION_TRAIN;
	else if (kind == GSVehicle.VT_AIR) old_type = GSStation.STATION_AIRPORT;
	else if (kind == GSVehicle.VT_ROAD) old_type = GSVehicle.GetCapacity(v, D4_CargoTypeByLabel("PASS")) > 0 ? GSStation.STATION_BUS_STOP : GSStation.STATION_TRUCK_STOP;
	else return D4_TruckFail("vehicle_type_not_supported", v.tostring());
	local target = D4_StationTilesOfType(params.to_station_id, old_type);
	if (target.len() == 0) return D4_TruckFail("wrong_station_type", params.to_station_id.tostring());

	/* The new station must be reachable from the rest of the route. */
	if (others.len() > 0 && kind != GSVehicle.VT_AIR) {
		local rest = D4_StationTilesOfType(others[0], old_type);
		local connected = false;
		if (kind == GSVehicle.VT_RAIL) {
			local reached = D4_RailReach(company_id, D4_StationStarts(rest));
			foreach (tile in target) if (tile in reached) connected = true;
		} else if (D4_SelectRoadType()) connected = D4_RoadReach(company_id, rest, [D4_TileSet(target)]).found[0] != null;
		if (!connected) return D4_TruckFail("stations_not_connected", others[0] + ":" + params.to_station_id);
	}
	local cargoes = GSCargoList();
	foreach (i in positions) {
		if ((GSOrder.GetOrderFlags(v, i) & GSOrder.OF_UNLOAD) == 0) continue;
		local accepted = false;
		for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) if (GSVehicle.GetCapacity(v, c) > 0 && D4_StationAcceptsCargo(params.to_station_id, c)) accepted = true;
		if (!accepted) return D4_TruckFail("station_does_not_accept_cargo", params.to_station_id.tostring());
	}
	local sharing = GSVehicleList_SharedOrders(v);
	local payload = { vehicle_id = v, vehicles = sharing.Count(), orders = positions.len(), from_station = GSBaseStation.GetName(params.from_station_id), to_station = GSBaseStation.GetName(params.to_station_id), changed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	foreach (i in positions) {
		local heading = [];
		for (local w = sharing.Begin(); !sharing.IsEnd(); w = sharing.Next()) if (GSOrder.ResolveOrderPosition(w, GSOrder.ORDER_CURRENT) == i) heading.append(w);
		if (!GSOrder.InsertOrder(v, i, target[0], GSOrder.GetOrderFlags(v, i))) return D4_TruckFail("order_insert_failed", GSError.GetLastErrorString());
		if (!GSOrder.RemoveOrder(v, i + 1)) return D4_TruckFail("order_remove_failed", GSError.GetLastErrorString());
		foreach (w in heading) GSOrder.SkipToOrder(w, i);
	}
	payload.changed = true;
	return { ok = true, payload = payload };
}

/* Removes a whole station of one kind. Refused while any vehicle still has it in its orders. */
function D4_RemoveStation(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { station_id = "integer", airport_only = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "station_id")) return D4_TruckFail("missing_field", "station_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local id = params.station_id;
	if (!GSStation.IsValidStation(id) || GSStation.GetOwner(id) != company_id) return D4_TruckFail("station_not_found", id.tostring());
	local airport_only = D4_Has(params, "airport_only") && params.airport_only;
	local types = D4_StationTypes(id);
	if (airport_only) {
		if (D4_StationTilesOfType(id, GSStation.STATION_AIRPORT).len() == 0) return D4_TruckFail("no_airport_here", id.tostring());
		types = [GSStation.STATION_AIRPORT];
	}
	if (types.len() != 1) return D4_TruckFail("mixed_station", types.len().tostring());
	local users = GSVehicleList_Station(id);
	if (airport_only) {
		users.Valuate(GSVehicle.GetVehicleType);
		users.KeepValue(GSVehicle.VT_AIR);
	}
	if (!users.IsEmpty()) {
		local names = [];
		for (local v = users.Begin(); !users.IsEnd() && names.len() < 16; v = users.Next()) names.append({ vehicle_id = v, name = GSVehicle.GetName(v) });
		return D4_TruckFail("station_in_use", users.Count().tostring(), { used_by = names });
	}
	local type = types[0];
	local tiles = D4_StationTilesOfType(id, type);
	local payload = { station_id = id, name = GSBaseStation.GetName(id), location = D4_FromTile(tiles[0]), tiles = tiles.len(), removed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	local left = 0;
	local reason = "";
	foreach (tile in tiles) {
		if (!GSTile.IsStationTile(tile)) continue;
		local done = false;
		if (type == GSStation.STATION_TRAIN) done = GSRail.RemoveRailStationTileRectangle(tile, tile, false);
		else if (type == GSStation.STATION_AIRPORT) done = GSAirport.RemoveAirport(tile);
		else if (type == GSStation.STATION_DOCK) done = GSMarine.RemoveDock(tile);
		else done = GSRoad.RemoveRoadStation(tile);
		if (!done && GSTile.IsStationTile(tile)) { left++; reason = GSError.GetLastErrorString(); }
	}
	if (left > 0) return D4_TruckFail("station_partly_removed", reason, { tiles_left = left });
	payload.removed = true;
	return { ok = true, payload = payload };
}

/* Whether a vehicle, and all that share its orders, waits for a full load at a station. */
function D4_SetFullLoad(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", station_id = "integer", full_load = "bool", load_at_destination = "bool" });
	local both_ways = request.ok && D4_Has(params, "load_at_destination") && params.load_at_destination;
	if (!request.ok) return request;
	foreach (key in ["vehicle_id", "station_id", "full_load"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local v = params.vehicle_id;
	if (!GSVehicle.IsValidVehicle(v) || !GSVehicle.IsPrimaryVehicle(v) || GSVehicle.GetOwner(v) != company_id) return D4_TruckFail("vehicle_not_found", v.tostring());
	local changed = 0;
	for (local i = 0; i < GSOrder.GetOrderCount(v); i++) {
		if (!GSOrder.IsGotoStationOrder(v, i) || GSStation.GetStationID(GSOrder.GetOrderDestination(v, i)) != params.station_id) continue;
		local flags = GSOrder.GetOrderFlags(v, i);
		if ((flags & GSOrder.OF_NO_LOAD) == GSOrder.OF_NO_LOAD) {
			if (!both_ways) continue;
			flags = flags & ~(GSOrder.OF_NO_LOAD | GSOrder.OF_UNLOAD);
		}
		flags = (flags & ~GSOrder.OF_FULL_LOAD_ANY) | (params.full_load ? GSOrder.OF_FULL_LOAD_ANY : 0);
		if (GSOrder.GetOrderFlags(v, i) != flags && !GSOrder.SetOrderFlags(v, i, flags)) return D4_TruckFail("order_change_failed", GSError.GetLastErrorString());
		changed++;
	}
	if (changed == 0) return D4_TruckFail("no_loading_order_there", params.station_id.tostring());
	return { ok = true, payload = { vehicle_id = v, vehicles = GSVehicleList_SharedOrders(v).Count(), full_load = params.full_load } };
}
