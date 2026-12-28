/* Docks, ship depots, and cargo ships. An oil rig brings its own dock, so it can be a
 * source by industry id without any station of the company. */

function D4_CompanyDocks() {
	local out = [];
	local list = GSStationList(GSStation.STATION_DOCK);
	for (local id = list.Begin(); !list.IsEnd(); id = list.Next()) {
		local tiles = GSTileList_StationType(id, GSStation.STATION_DOCK);
		if (!tiles.IsEmpty()) out.append({ station_id = id, tile = tiles.Begin() });
	}
	return out;
}

function D4_CompanyShipDepots(company_id) {
	local out = [];
	local list = GSDepotList(GSTile.TRANSPORT_WATER);
	for (local tile = list.Begin(); !list.IsEnd(); tile = list.Next()) if (GSTile.GetOwner(tile) == company_id) out.append(tile);
	return out;
}

function D4_ListDocks(company_id) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local radius = GSStation.GetCoverageRadius(GSStation.STATION_DOCK);
	local cargoes = GSCargoList();
	local docks = [];
	foreach (dock in D4_CompanyDocks()) {
		if (docks.len() >= D4_TRUCK_MAX_ASSETS) break;
		local supplies = [];
		local accepts = [];
		for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) {
			if (D4_ServesCargo(dock.tile, 1, 1, radius, c, "source")) supplies.append(D4_SafeCargoLabel(c));
			if (D4_StationAcceptsCargo(dock.station_id, c)) accepts.append(D4_SafeCargoLabel(c));
		}
		docks.append({ station_id = dock.station_id, name = GSBaseStation.GetName(dock.station_id), location = D4_FromTile(dock.tile), supplies = supplies, accepts = accepts });
	}
	local depots = [];
	foreach (tile in D4_CompanyShipDepots(company_id)) if (depots.len() < D4_TRUCK_MAX_ASSETS) depots.append({ depot_tile = tile, location = D4_FromTile(tile) });
	local rigs = [];
	local industries = GSIndustryList();
	for (local id = industries.Begin(); !industries.IsEnd(); id = industries.Next()) if (GSIndustry.HasDock(id) && rigs.len() < D4_TRUCK_MAX_ASSETS) rigs.append({ industry_id = id, name = GSIndustry.GetName(id), location = D4_FromTile(GSIndustry.GetDockLocation(id)) });
	return { ok = true, payload = { docks = docks, ship_depots = depots, industry_docks = rigs } };
}

function D4_BuildDock(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local tile = D4_ToTile(point);
	local radius = GSStation.GetCoverageRadius(GSStation.STATION_DOCK);
	local cargoes = GSCargoList();
	local accepts = [];
	local supplies = [];
	for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) {
		if (D4_ServesCargo(tile, 1, 1, radius, c, "destination")) accepts.append(D4_SafeCargoLabel(c));
		if (D4_ServesCargo(tile, 1, 1, radius, c, "source")) supplies.append(D4_SafeCargoLabel(c));
	}
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSMarine.BuildDock(tile, GSStation.STATION_NEW)) return D4_TruckFail("dock_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { location = point, cost = cost, accepts = accepts, supplies = supplies, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSMarine.BuildDock(tile, GSStation.STATION_NEW)) return D4_TruckFail("dock_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	payload.station_id <- GSStation.GetStationID(tile);
	payload.name <- GSBaseStation.GetName(payload.station_id);
	return { ok = true, payload = payload };
}

/* The depot takes two water tiles; the axis says which way its second tile lies. */
function D4_BuildShipDepot(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", axis = "string", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "axis"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.axis != "x" && params.axis != "y") return D4_TruckFail("invalid_axis", "x or y");
	local point = D4_Point(params.x, params.y);
	local second = params.axis == "x" ? D4_Point(params.x + 1, params.y) : D4_Point(params.x, params.y + 1);
	if (!D4_IsPointOnMap(point) || !D4_IsPointOnMap(second)) return D4_TruckFail("out_of_map", "");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local tile = D4_ToTile(point);
	local front = D4_ToTile(second);
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSMarine.BuildWaterDepot(tile, front)) return D4_TruckFail("ship_depot_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { location = point, depot_tile = tile, cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSMarine.BuildWaterDepot(tile, front)) return D4_TruckFail("ship_depot_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	return { ok = true, payload = payload };
}

function D4_LaunchShips(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { launch_id = "string", cargo_label = "string", count = "integer", source_station_id = "integer", source_industry_id = "integer", destination_station_id = "integer", depot_tile = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["launch_id", "cargo_label", "count", "destination_station_id"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (D4_Has(params, "source_station_id") == D4_Has(params, "source_industry_id")) return D4_TruckFail("invalid_source", "give source_station_id or source_industry_id");
	if (!D4_IsSafeIdentifier(params.launch_id, D4_TRUCK_MAX_LAUNCH_ID_LEN)) return D4_TruckFail("invalid_launch_id", "1-24 safe characters required");
	if (params.count < 1 || params.count > D4_TRUCK_MAX_COUNT) return D4_TruckFail("invalid_count", "1.." + D4_TRUCK_MAX_COUNT);
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local existing = D4_FindTruckGroup(params.launch_id, GSVehicle.VT_WATER);
	if (existing != null) return { ok = true, payload = { launch_id = params.launch_id, replayed = true, vehicle_ids = D4_GroupVehicleIds(existing) } };

	local docks = D4_CompanyDocks();
	local source = null;
	if (D4_Has(params, "source_industry_id")) {
		local id = params.source_industry_id;
		if (!GSIndustry.IsValidIndustry(id) || !GSIndustry.HasDock(id)) return D4_TruckFail("industry_without_dock", id.tostring());
		if (GSIndustry.GetLastMonthProduction(id, cargo) < 1) return D4_TruckFail("industry_does_not_produce_cargo", id.tostring());
		source = GSIndustry.GetDockLocation(id);
	} else {
		foreach (dock in docks) if (dock.station_id == params.source_station_id) source = dock.tile;
		if (source == null) return D4_TruckFail("dock_not_found", params.source_station_id.tostring());
		if (!D4_ServesCargo(source, 1, 1, GSStation.GetCoverageRadius(GSStation.STATION_DOCK), cargo, "source")) return D4_TruckFail("station_does_not_supply_cargo", params.source_station_id.tostring());
	}
	local destination = null;
	foreach (dock in docks) if (dock.station_id == params.destination_station_id) destination = dock.tile;
	if (destination == null) return D4_TruckFail("dock_not_found", params.destination_station_id.tostring());
	if (source == destination) return D4_TruckFail("same_station", params.destination_station_id.tostring());
	if (!D4_StationAcceptsCargo(params.destination_station_id, cargo)) return D4_TruckFail("station_does_not_accept_cargo", params.destination_station_id.tostring());

	/* Without a depot in the request, take the one nearest to either end. */
	local depot = null;
	local nearest = null;
	foreach (tile in D4_CompanyShipDepots(company_id)) {
		if (D4_Has(params, "depot_tile")) { if (tile == params.depot_tile) depot = tile; continue; }
		local a = GSMap.DistanceManhattan(tile, source);
		local b = GSMap.DistanceManhattan(tile, destination);
		local away = a < b ? a : b;
		if (nearest == null || away < nearest) { nearest = away; depot = tile; }
	}
	if (depot == null) return D4_TruckFail("ship_depot_not_found", D4_Has(params, "depot_tile") ? params.depot_tile.tostring() : "");

	local engine = null;
	local best = 0;
	local list = GSEngineList(GSVehicle.VT_WATER);
	for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
		if (!GSEngine.IsBuildable(e) || (GSEngine.GetCargoType(e) != cargo && !GSEngine.CanRefitCargo(e, cargo))) continue;
		local capacity = GSVehicle.GetBuildWithRefitCapacity(depot, e, cargo);
		if (capacity < 1) continue;
		local score = capacity * GSEngine.GetMaxSpeed(e);
		if (score > best) { best = score; engine = e; }
	}
	if (engine == null) return D4_TruckFail("no_suitable_ship", params.cargo_label);
	local price = GSEngine.GetPrice(engine);
	local payload = { launch_id = params.launch_id, replayed = false, engine = GSEngine.GetName(engine), capacity = GSVehicle.GetBuildWithRefitCapacity(depot, engine, cargo), max_speed = GSEngine.GetMaxSpeed(engine), price_each = price, distance = GSMap.DistanceManhattan(source, destination), depot = D4_FromTile(depot), bought = 0, started = 0 };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, price * params.count)) return D4_TruckFail("insufficient_funds", (price * params.count).tostring());

	local leader = GSVehicle.BuildVehicleWithRefit(depot, engine, cargo);
	if (!GSVehicle.IsValidVehicle(leader)) return D4_TruckFail("vehicle_build_failed", GSError.GetLastErrorString());
	local group = GSGroup.CreateGroup(GSVehicle.VT_WATER, GSGroup.GROUP_INVALID);
	if (!GSOrder.AppendOrder(leader, source, GSOrder.OF_FULL_LOAD_ANY) || !GSOrder.AppendOrder(leader, destination, GSOrder.OF_UNLOAD | GSOrder.OF_NO_LOAD) || !GSGroup.IsValidGroup(group) || !GSGroup.SetName(group, D4_TRUCK_GROUP_PREFIX + params.launch_id) || !GSGroup.MoveVehicle(group, leader)) {
		local reason = GSError.GetLastErrorString();
		GSVehicle.SellVehicle(leader);
		if (GSGroup.IsValidGroup(group)) GSGroup.DeleteGroup(group);
		return D4_TruckFail("launch_setup_failed", reason);
	}
	local vehicles = [leader];
	local failure = null;
	while (vehicles.len() < params.count) {
		local copy = GSVehicle.CloneVehicle(depot, leader, true);
		if (!GSVehicle.IsValidVehicle(copy)) { failure = D4_Error("vehicle_clone_failed", GSError.GetLastErrorString()); break; }
		GSGroup.MoveVehicle(group, copy);
		vehicles.append(copy);
	}
	foreach (v in vehicles) {
		if (GSVehicle.StartStopVehicle(v)) payload.started++;
		else failure = D4_Error("vehicle_start_failed", GSError.GetLastErrorString());
	}
	payload.bought = vehicles.len();
	payload.vehicle_ids <- vehicles;
	return { ok = failure == null, payload = payload, error = failure };
}
