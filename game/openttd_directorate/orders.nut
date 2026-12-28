/* Reading and writing the orders of any vehicle, and taking one vehicle out of a group that
 * shares its orders. */
D4_ORDER_MAX_STOPS <- 16;

function D4_LoadModes() {
	return { full = GSOrder.OF_FULL_LOAD_ANY, full_all = GSOrder.OF_FULL_LOAD, none = GSOrder.OF_NO_LOAD };
}

function D4_UnloadModes() {
	return { unload = GSOrder.OF_UNLOAD, transfer = GSOrder.OF_TRANSFER, none = GSOrder.OF_NO_UNLOAD };
}

function D4_ModeName(modes, mask, flags) {
	foreach (name, value in modes) if ((flags & mask) == value) return name;
	return "default";
}

function D4_SharingIds(v) {
	local out = [];
	local list = GSVehicleList_SharedOrders(v);
	for (local w = list.Begin(); !list.IsEnd(); w = list.Next()) out.append(w);
	if (out.len() == 0) out.append(v);
	return out;
}

/* The kind of station a vehicle calls at. Null for ships and planes means any of their kind. */
function D4_VehicleStationType(v) {
	local kind = GSVehicle.GetVehicleType(v);
	if (kind == GSVehicle.VT_RAIL) return GSStation.STATION_TRAIN;
	if (kind == GSVehicle.VT_AIR) return GSStation.STATION_AIRPORT;
	if (kind == GSVehicle.VT_WATER) return GSStation.STATION_DOCK;
	return GSVehicle.GetCapacity(v, D4_CargoTypeByLabel("PASS")) > 0 ? GSStation.STATION_BUS_STOP : GSStation.STATION_TRUCK_STOP;
}

function D4_DescribeOrders(v) {
	local rows = [];
	local current = GSOrder.ResolveOrderPosition(v, GSOrder.ORDER_CURRENT);
	for (local i = 0; i < GSOrder.GetOrderCount(v) && i < 64; i++) {
		local row = { position = i, current = i == current };
		if (GSOrder.IsGotoStationOrder(v, i)) {
			local flags = GSOrder.GetOrderFlags(v, i);
			local tile = GSOrder.GetOrderDestination(v, i);
			local id = GSMap.IsValidTile(tile) ? GSStation.GetStationID(tile) : -1;
			local known = GSStation.IsValidStation(id);
			row.kind <- "station";
			row.station_id <- known ? id : null;
			row.station <- known ? GSBaseStation.GetName(id) : "gone";
			row.load <- D4_ModeName(D4_LoadModes(), GSOrder.OF_FULL_LOAD_ANY | GSOrder.OF_NO_LOAD, flags);
			row.unload <- D4_ModeName(D4_UnloadModes(), GSOrder.OF_UNLOAD | GSOrder.OF_TRANSFER | GSOrder.OF_NO_UNLOAD, flags);
		} else if (GSOrder.IsGotoDepotOrder(v, i)) row.kind <- "depot";
		else row.kind <- GSOrder.IsConditionalOrder(v, i) ? "conditional" : "other";
		rows.append(row);
	}
	return rows;
}

function D4_GetOrders(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer" });
	if (!request.ok) return request;
	if (!D4_Has(params, "vehicle_id")) return D4_TruckFail("missing_field", "vehicle_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, { vehicle_ids = [params.vehicle_id] });
	if (!own.ok) return own;
	local v = params.vehicle_id;
	local sharing = D4_SharingIds(v);
	return { ok = true, payload = { vehicle_id = v, name = GSVehicle.GetName(v), orders = D4_DescribeOrders(v), shared_by = sharing.len(), shared_with = sharing.len() > 64 ? sharing.slice(0, 64) : sharing } };
}

/* Checks the wanted stops and turns them into tiles and flags. */
function D4_ParseStops(company_id, v, stops) {
	if (stops.len() < 2 || stops.len() > D4_ORDER_MAX_STOPS) return D4_TruckFail("invalid_stops", "2.." + D4_ORDER_MAX_STOPS);
	local kind = GSVehicle.GetVehicleType(v);
	local type = D4_VehicleStationType(v);
	local loads = D4_LoadModes();
	local unloads = D4_UnloadModes();
	local out = [];
	foreach (stop in stops) {
		if (!D4_IsTable(stop)) return D4_TruckFail("invalid_stops", "expected { station_id, load?, unload? }");
		foreach (key, value in stop) if (key != "station_id" && key != "load" && key != "unload") return D4_TruckFail("invalid_field", key);
		if (!D4_Has(stop, "station_id") || typeof stop.station_id != "integer") return D4_TruckFail("missing_field", "station_id");
		local id = stop.station_id;
		if (!GSStation.IsValidStation(id) || GSStation.GetOwner(id) != company_id) return D4_TruckFail("station_not_found", id.tostring());
		local flags = kind == GSVehicle.VT_RAIL || kind == GSVehicle.VT_ROAD ? GSOrder.OF_NON_STOP_INTERMEDIATE : GSOrder.OF_NONE;
		local load = D4_Has(stop, "load") ? stop.load : "default";
		local unload = D4_Has(stop, "unload") ? stop.unload : "default";
		if (load != "default") {
			if (!(load in loads)) return D4_TruckFail("invalid_load", "default, full, full_all, or none");
			flags = flags | loads[load];
		}
		if (unload != "default") {
			if (!(unload in unloads)) return D4_TruckFail("invalid_unload", "default, unload, transfer, or none");
			flags = flags | unloads[unload];
		}
		local tiles = [];
		foreach (tile in D4_StationTilesOfType(id, type)) if (kind != GSVehicle.VT_RAIL || GSRail.TrainCanRunOnRail(GSRail.GetRailType(GSVehicle.GetLocation(v)), GSRail.GetRailType(tile))) tiles.append(tile);
		if (tiles.len() == 0) return D4_TruckFail("wrong_station_type", id.tostring());
		if (unload == "unload") {
			local accepted = false;
			local cargoes = GSCargoList();
			for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) if (GSVehicle.GetCapacity(v, c) > 0 && D4_StationAcceptsCargo(id, c)) accepted = true;
			if (!accepted) return D4_TruckFail("station_does_not_accept_cargo", id.tostring());
		}
		out.append({ station_id = id, tiles = tiles, flags = flags });
	}
	for (local i = 1; i < out.len(); i++) if (out[i].station_id == out[i - 1].station_id) return D4_TruckFail("same_station", out[i].station_id.tostring());
	if (kind == GSVehicle.VT_RAIL) {
		local reached = D4_RailReach(company_id, D4_StationStarts(out[0].tiles));
		foreach (stop in out) {
			local connected = stop.station_id == out[0].station_id;
			foreach (tile in stop.tiles) if (tile in reached) connected = true;
			if (!connected) return D4_TruckFail("stations_not_connected", out[0].station_id + ":" + stop.station_id);
		}
	} else if (kind == GSVehicle.VT_ROAD) {
		if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
		local groups = [];
		foreach (stop in out) groups.append(D4_TileSet(stop.tiles));
		local found = D4_RoadReach(company_id, out[0].tiles, groups).found;
		foreach (i, hit in found) if (hit == null) return D4_TruckFail("stations_not_connected", out[0].station_id + ":" + out[i].station_id);
	}
	return { ok = true, stops = out };
}

/* New stops for a vehicle and all that share its orders, or with only_this for the vehicle
 * alone. only_this without stops just gives it a copy of its own. */
function D4_SetOrders(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", stops = "array", only_this = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "vehicle_id")) return D4_TruckFail("missing_field", "vehicle_id");
	local alone = D4_Has(params, "only_this") && params.only_this;
	local has_stops = D4_Has(params, "stops");
	if (!has_stops && !alone) return D4_TruckFail("missing_field", "stops");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, { vehicle_ids = [params.vehicle_id] });
	if (!own.ok) return own;
	local v = params.vehicle_id;
	local wanted = null;
	if (has_stops) {
		wanted = D4_ParseStops(company_id, v, params.stops);
		if (!wanted.ok) return wanted;
	}
	local sharing = D4_SharingIds(v);
	local changed = alone ? [v] : sharing;
	local payload = { vehicle_id = v, name = GSVehicle.GetName(v), vehicles = changed.len(), left_sharing = alone ? sharing.len() - 1 : 0, orders_before = D4_DescribeOrders(v), changed = false };
	if (request.dry_run) return { ok = true, payload = payload };

	local mate = null;
	if (alone && sharing.len() > 1) {
		foreach (w in sharing) if (w != v) mate = w;
		if (!GSOrder.UnshareOrders(v)) return D4_TruckFail("unshare_failed", GSError.GetLastErrorString());
		/* Unsharing leaves the vehicle without orders. */
		if (!GSOrder.CopyOrders(v, mate)) {
			local reason = GSError.GetLastErrorString();
			GSOrder.ShareOrders(v, mate);
			return D4_TruckFail("copy_orders_failed", reason);
		}
	}
	if (has_stops) {
		local old = GSOrder.GetOrderCount(v);
		/* The new orders go in first, so a refusal leaves the old ones as they were. */
		foreach (stop in wanted.stops) if (!GSOrder.AppendOrder(v, stop.tiles[0], stop.flags)) {
			local reason = GSError.GetLastErrorString();
			while (GSOrder.GetOrderCount(v) > old) if (!GSOrder.RemoveOrder(v, old)) break;
			return D4_TruckFail("append_order_failed", reason);
		}
		foreach (w in changed) GSOrder.SkipToOrder(w, old);
		for (local i = 0; i < old; i++) if (!GSOrder.RemoveOrder(v, 0)) return D4_TruckFail("order_remove_failed", GSError.GetLastErrorString());
	}
	payload.changed = true;
	payload.orders <- D4_DescribeOrders(v);
	return { ok = true, payload = payload };
}
