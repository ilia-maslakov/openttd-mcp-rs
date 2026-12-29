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

function D4_ModeOf(modes, value) {
	foreach (name, known in modes) if (known == value) return name;
	return "other";
}

function D4_OrderConditions() {
	return { always = GSOrder.OC_UNCONDITIONALLY, load_percentage = GSOrder.OC_LOAD_PERCENTAGE, reliability = GSOrder.OC_RELIABILITY, max_speed = GSOrder.OC_MAX_SPEED, age = GSOrder.OC_AGE, remaining_lifetime = GSOrder.OC_REMAINING_LIFETIME, requires_service = GSOrder.OC_REQUIRES_SERVICE };
}

function D4_OrderCompares() {
	return { equals = GSOrder.CF_EQUALS, not_equals = GSOrder.CF_NOT_EQUALS, less_than = GSOrder.CF_LESS_THAN, less_equals = GSOrder.CF_LESS_EQUALS, more_than = GSOrder.CF_MORE_THAN, more_equals = GSOrder.CF_MORE_EQUALS, is_true = GSOrder.CF_IS_TRUE, is_false = GSOrder.CF_IS_FALSE };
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
		} else if (GSOrder.IsGotoWaypointOrder(v, i)) {
			local id = GSWaypoint.GetWaypointID(GSOrder.GetOrderDestination(v, i));
			row.kind <- "waypoint";
			row.waypoint_id <- GSWaypoint.IsValidWaypoint(id) ? id : null;
			row.waypoint <- GSWaypoint.IsValidWaypoint(id) ? GSBaseStation.GetName(id) : "gone";
		} else if (GSOrder.IsGotoDepotOrder(v, i)) row.kind <- "depot";
		else if (GSOrder.IsConditionalOrder(v, i)) {
			row.kind <- "condition";
			row["if"] <- D4_ModeOf(D4_OrderConditions(), GSOrder.GetOrderCondition(v, i));
			row.compare <- D4_ModeOf(D4_OrderCompares(), GSOrder.GetOrderCompareFunction(v, i));
			row.value <- GSOrder.GetOrderCompareValue(v, i);
			row.jump_to <- GSOrder.GetOrderJumpTo(v, i);
		} else row.kind <- "other";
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

/* Trains pass a waypoint without stopping. */
function D4_ParseWaypointStop(company_id, v, stop) {
	foreach (key, value in stop) if (key != "waypoint_id") return D4_TruckFail("invalid_field", key);
	local id = stop.waypoint_id;
	if (GSVehicle.GetVehicleType(v) != GSVehicle.VT_RAIL) return D4_TruckFail("vehicle_type_not_supported", "waypoints are for trains");
	if (typeof id != "integer" || !GSWaypoint.IsValidWaypoint(id) || !GSWaypoint.HasWaypointType(id, GSWaypoint.WAYPOINT_RAIL)) return D4_TruckFail("waypoint_not_found", id == null ? "" : id.tostring());
	local tile = GSBaseStation.GetLocation(id);
	if (GSTile.GetOwner(tile) != company_id) return D4_TruckFail("waypoint_not_found", id.tostring());
	return { ok = true, stop = { waypoint_id = id, tiles = [tile], flags = GSOrder.OF_NON_STOP_INTERMEDIATE | GSOrder.OF_NON_STOP_DESTINATION } };
}

/* A jump to another entry of the same list, taken when the comparison holds. */
function D4_ParseCondition(stop, count) {
	foreach (key, value in stop) if (key != "if" && key != "compare" && key != "value" && key != "jump_to") return D4_TruckFail("invalid_field", key);
	local conditions = D4_OrderConditions();
	local compares = D4_OrderCompares();
	if (typeof stop["if"] != "string" || !(stop["if"] in conditions)) return D4_TruckFail("invalid_condition", "always, load_percentage, reliability, max_speed, age, remaining_lifetime, or requires_service");
	if (!D4_Has(stop, "jump_to") || typeof stop.jump_to != "integer" || stop.jump_to < 0 || stop.jump_to >= count) return D4_TruckFail("invalid_jump", "0.." + (count - 1));
	local out = { condition = conditions[stop["if"]], compare = null, value = 0, jump_to = stop.jump_to };
	if (stop["if"] != "always") {
		if (!D4_Has(stop, "compare") || typeof stop.compare != "string" || !(stop.compare in compares)) return D4_TruckFail("invalid_compare", "equals, not_equals, less_than, less_equals, more_than, more_equals, is_true, or is_false");
		out.compare = compares[stop.compare];
		if (D4_Has(stop, "value")) {
			if (typeof stop.value != "integer") return D4_TruckFail("invalid_value", "integer required");
			out.value = stop.value;
		}
	}
	return { ok = true, stop = out };
}

function D4_AppendStop(v, stop, first) {
	if (!D4_Has(stop, "condition")) return GSOrder.AppendOrder(v, stop.tiles[0], stop.flags);
	/* The jump goes to an entry of the new list, which stands behind the old one for now. A
	 * later entry does not exist yet, so D4_AimJumps sets the target at the end. */
	if (!GSOrder.AppendConditionalOrder(v, first)) return false;
	local at = GSOrder.GetOrderCount(v) - 1;
	if (!GSOrder.SetOrderCondition(v, at, stop.condition)) return false;
	if (stop.compare == null) return true;
	return GSOrder.SetOrderCompareFunction(v, at, stop.compare) && GSOrder.SetOrderCompareValue(v, at, stop.value);
}

function D4_AimJumps(v, stops, first) {
	foreach (i, stop in stops) if (D4_Has(stop, "condition") && !GSOrder.SetOrderJumpTo(v, first + i, first + stop.jump_to)) return false;
	return true;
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
		if (D4_Has(stop, "waypoint_id") || D4_Has(stop, "if")) {
			local special = D4_Has(stop, "if") ? D4_ParseCondition(stop, stops.len()) : D4_ParseWaypointStop(company_id, v, stop);
			if (!special.ok) return special;
			out.append(special.stop);
			continue;
		}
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
	local calls = [];
	foreach (stop in out) if (D4_Has(stop, "station_id")) calls.append(stop);
	if (calls.len() < 2) return D4_TruckFail("invalid_stops", "two stations required");
	for (local i = 1; i < out.len(); i++) if (D4_Has(out[i], "station_id") && D4_Has(out[i - 1], "station_id") && out[i].station_id == out[i - 1].station_id) return D4_TruckFail("same_station", out[i].station_id.tostring());
	if (kind == GSVehicle.VT_RAIL) {
		local reached = D4_RailReach(company_id, D4_StationStarts(calls[0].tiles));
		foreach (stop in out) {
			if (D4_Has(stop, "condition")) continue;
			local id = D4_Has(stop, "station_id") ? stop.station_id : stop.waypoint_id;
			local connected = id == calls[0].station_id;
			foreach (tile in stop.tiles) if (tile in reached) connected = true;
			if (!connected) return D4_TruckFail("stations_not_connected", calls[0].station_id + ":" + id);
		}
	} else if (kind == GSVehicle.VT_ROAD) {
		if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
		local groups = [];
		foreach (stop in calls) groups.append(D4_TileSet(stop.tiles));
		local found = D4_RoadReach(company_id, calls[0].tiles, groups).found;
		foreach (i, hit in found) if (hit == null) return D4_TruckFail("stations_not_connected", calls[0].station_id + ":" + calls[i].station_id);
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
		local complete = true;
		foreach (stop in wanted.stops) if (complete) complete = D4_AppendStop(v, stop, old);
		if (complete) complete = D4_AimJumps(v, wanted.stops, old);
		if (!complete) {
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
