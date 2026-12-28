/* Handling single vehicles of any kind: more of the same, off to the depot, sold, started. */
D4_FLEET_MAX_IDS <- 64;

function D4_OwnVehicles(company_id, params) {
	if (!D4_Has(params, "vehicle_ids")) return D4_TruckFail("missing_field", "vehicle_ids");
	if (params.vehicle_ids.len() < 1 || params.vehicle_ids.len() > D4_FLEET_MAX_IDS) return D4_TruckFail("invalid_vehicle_ids", "1.." + D4_FLEET_MAX_IDS);
	foreach (v in params.vehicle_ids) {
		if (typeof v != "integer" || !GSVehicle.IsValidVehicle(v) || !GSVehicle.IsPrimaryVehicle(v) || GSVehicle.GetOwner(v) != company_id) return D4_TruckFail("vehicle_not_found", v == null ? "" : v.tostring());
	}
	return { ok = true, ids = params.vehicle_ids };
}

/* Sends a vehicle to a depot, to wait there or only for a service. Asking the game twice for
 * the same visit would call it off, while asking for the other kind changes the visit. */
function D4_HeadForDepot(v, stop) {
	if (GSOrder.IsGotoDepotOrder(v, GSOrder.ORDER_CURRENT) && !GSOrder.IsCurrentOrderPartOfOrderList(v)) {
		local waits = (GSOrder.GetOrderFlags(v, GSOrder.ORDER_CURRENT) & GSOrder.OF_STOP_IN_DEPOT) != 0;
		if (waits == stop) return true;
	}
	return stop ? GSVehicle.SendVehicleToDepot(v) : GSVehicle.SendVehicleToDepotForServicing(v);
}

/* For a service the vehicle carries on by itself; with stop it waits in the depot. */
function D4_SendToDepot(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_ids = "array", stop = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, params);
	if (!own.ok) return own;
	local stop = D4_Has(params, "stop") && params.stop;
	local result = { stop = stop, sent = [], in_depot = [], not_sent = [] };
	if (request.dry_run) { result.vehicle_ids <- own.ids; return { ok = true, payload = result }; }
	foreach (v in own.ids) {
		if (GSVehicle.IsInDepot(v)) {
			if (stop && !GSVehicle.IsStoppedInDepot(v)) GSVehicle.StartStopVehicle(v);
			result.in_depot.append(v);
			continue;
		}
		if (D4_HeadForDepot(v, stop)) result.sent.append(v);
		else result.not_sent.append({ vehicle_id = v, reason = GSError.GetLastErrorString() });
	}
	return { ok = true, payload = result };
}

function D4_StartVehicles(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_ids = "array", dry_run = "bool" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, params);
	if (!own.ok) return own;
	local result = { started = [], already_running = [], not_started = [] };
	foreach (v in own.ids) {
		if (GSVehicle.GetState(v) != GSVehicle.VS_STOPPED && !GSVehicle.IsStoppedInDepot(v)) result.already_running.append(v);
		else if (request.dry_run || GSVehicle.StartStopVehicle(v)) result.started.append(v);
		else result.not_started.append({ vehicle_id = v, reason = GSError.GetLastErrorString() });
	}
	result.dry_run <- request.dry_run;
	return { ok = true, payload = result };
}

/* The first call sends the vehicle to a depot; call again once it has stopped there. */
function D4_SellVehicle(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "vehicle_id")) return D4_TruckFail("missing_field", "vehicle_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, { vehicle_ids = [params.vehicle_id] });
	if (!own.ok) return own;
	local v = params.vehicle_id;
	local payload = { vehicle_id = v, name = GSVehicle.GetName(v), value = GSVehicle.GetCurrentValue(v), state = "on_the_way", sold = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!GSVehicle.IsStoppedInDepot(v)) {
		if (GSVehicle.IsInDepot(v)) {
			if (!GSVehicle.StartStopVehicle(v)) return D4_TruckFail("stop_failed", GSError.GetLastErrorString());
			payload.state = "stopped_in_depot";
		} else if (!D4_HeadForDepot(v, true)) return D4_TruckFail("depot_not_found", GSError.GetLastErrorString());
		return { ok = true, payload = payload };
	}
	local sold = GSVehicle.GetVehicleType(v) == GSVehicle.VT_RAIL ? GSVehicle.SellWagonChain(v, 0) : GSVehicle.SellVehicle(v);
	if (!sold) return D4_TruckFail("sell_failed", GSError.GetLastErrorString());
	payload.state = "sold";
	payload.sold = true;
	return { ok = true, payload = payload };
}

/* The nearest depot from which a copy can reach the vehicle's first station. */
function D4_CloneDepot(company_id, v) {
	local type = GSVehicle.GetVehicleType(v);
	local target = null;
	for (local i = 0; i < GSOrder.GetOrderCount(v) && target == null; i++) if (GSOrder.IsGotoStationOrder(v, i)) target = GSOrder.GetOrderDestination(v, i);
	if (target == null || !GSMap.IsValidTile(target)) return null;
	local id = GSStation.GetStationID(target);
	if (type == GSVehicle.VT_AIR) {
		foreach (airport in D4_CompanyAirports()) if (airport.station_id == id && GSMap.IsValidTile(airport.hangar)) return airport.hangar;
		return null;
	}
	if (type == GSVehicle.VT_ROAD) {
		if (!D4_SelectRoadType()) return null;
		local found = D4_RoadReach(company_id, [target], [D4_TileSet(D4_CompanyRoadDepots())]).found[0];
		return found == null ? null : found.tile;
	}
	local best = null;
	local away = null;
	if (type == GSVehicle.VT_WATER) {
		foreach (depot in D4_CompanyShipDepots(company_id)) {
			local distance = GSMap.DistanceManhattan(depot, target);
			if (away == null || distance < away) { away = distance; best = depot; }
		}
		return best;
	}
	local rail_type = GSRail.GetRailType(target);
	local tiles = [];
	foreach (tile in D4_StationRailTiles(id)) if (GSRail.GetRailType(tile) == rail_type) tiles.append(tile);
	foreach (tile, distance in D4_RailReach(company_id, D4_StationStarts(tiles))) {
		if (!GSRail.IsRailDepotTile(tile) || (away != null && distance >= away) || !D4_DepotReaches(company_id, tile, tiles)) continue;
		away = distance;
		best = tile;
	}
	return best;
}

/* Buys copies of a vehicle and starts them. The launch_id names their group, so that a
 * repeated call never buys twice. */
function D4_CloneVehicles(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { launch_id = "string", vehicle_id = "integer", count = "integer", share_orders = "bool", depot_tile = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["launch_id", "vehicle_id", "count"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (!D4_IsSafeIdentifier(params.launch_id, D4_TRUCK_MAX_LAUNCH_ID_LEN)) return D4_TruckFail("invalid_launch_id", "1-24 safe characters required");
	if (params.count < 1 || params.count > D4_TRUCK_MAX_COUNT) return D4_TruckFail("invalid_count", "1.." + D4_TRUCK_MAX_COUNT);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, { vehicle_ids = [params.vehicle_id] });
	if (!own.ok) return own;
	local v = params.vehicle_id;
	local type = GSVehicle.GetVehicleType(v);
	local existing = D4_FindTruckGroup(params.launch_id, type);
	if (existing != null) return { ok = true, payload = { launch_id = params.launch_id, replayed = true, vehicle_ids = D4_GroupVehicleIds(existing) } };
	local depot = D4_Has(params, "depot_tile") ? params.depot_tile : D4_CloneDepot(company_id, v);
	if (depot == null || !GSMap.IsValidTile(depot)) return D4_TruckFail("depot_not_found", v.tostring());
	local share = !D4_Has(params, "share_orders") || params.share_orders;
	local price = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		GSVehicle.CloneVehicle(depot, v, share);
		price = account.GetCosts();
		if (price <= 0) return D4_TruckFail("clone_refused", GSError.GetLastErrorString(), { depot = D4_FromTile(depot) });
	}
	local payload = { launch_id = params.launch_id, replayed = false, original = GSVehicle.GetName(v), depot = D4_FromTile(depot), price_each = price, cost = price * params.count, bought = 0, started = 0 };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, payload.cost)) return D4_TruckFail("insufficient_funds", payload.cost.tostring());
	local group = GSGroup.CreateGroup(type, GSGroup.GROUP_INVALID);
	if (!GSGroup.IsValidGroup(group)) return D4_TruckFail("group_create_failed", GSError.GetLastErrorString());
	if (!GSGroup.SetName(group, D4_TRUCK_GROUP_PREFIX + params.launch_id)) {
		local reason = GSError.GetLastErrorString();
		GSGroup.DeleteGroup(group);
		return D4_TruckFail("group_name_failed", reason);
	}
	local vehicles = [];
	local failure = null;
	while (vehicles.len() < params.count) {
		local copy = GSVehicle.CloneVehicle(depot, v, share);
		if (!GSVehicle.IsValidVehicle(copy)) { failure = D4_Error("vehicle_clone_failed", GSError.GetLastErrorString()); break; }
		GSGroup.MoveVehicle(group, copy);
		vehicles.append(copy);
	}
	if (vehicles.len() == 0) {
		GSGroup.DeleteGroup(group);
		return { ok = false, payload = payload, error = failure };
	}
	foreach (copy in vehicles) {
		if (GSVehicle.StartStopVehicle(copy)) payload.started++;
		else failure = D4_Error("vehicle_start_failed", GSError.GetLastErrorString());
	}
	payload.bought = vehicles.len();
	payload.vehicle_ids <- vehicles;
	return { ok = failure == null, payload = payload, error = failure };
}
