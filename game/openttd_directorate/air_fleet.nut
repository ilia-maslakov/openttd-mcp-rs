/* Passenger aircraft between two airports the player already built. */

function D4_CompanyAirports() {
	local out = [];
	local list = GSStationList(GSStation.STATION_AIRPORT);
	for (local id = list.Begin(); !list.IsEnd(); id = list.Next()) {
		local tiles = GSTileList_StationType(id, GSStation.STATION_AIRPORT);
		if (tiles.IsEmpty()) continue;
		local tile = tiles.Begin();
		out.append({ station_id = id, tile = tile, type = GSAirport.GetAirportType(tile), hangar = GSAirport.GetHangarOfAirport(tile) });
	}
	return out;
}

function D4_AirportServes(airport, cargo, role) {
	local w = GSAirport.GetAirportWidth(airport.type);
	local h = GSAirport.GetAirportHeight(airport.type);
	local origin = airport.tile;
	local tiles = GSTileList_StationType(airport.station_id, GSStation.STATION_AIRPORT);
	for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) if (t < origin) origin = t;
	return D4_ServesCargo(origin, w, h, GSAirport.GetAirportCoverageRadius(airport.type), cargo, role);
}

/* Large aircraft may crash on short runways. */
function D4_HasShortRunway(airport) {
	return airport.type == GSAirport.AT_SMALL || airport.type == GSAirport.AT_COMMUTER;
}

function D4_ListAirports(company_id) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local cargo = D4_CargoTypeByLabel("PASS");
	local rows = [];
	foreach (airport in D4_CompanyAirports()) {
		if (rows.len() >= D4_TRUCK_MAX_ASSETS) break;
		rows.append({ station_id = airport.station_id, name = GSBaseStation.GetName(airport.station_id), location = D4_FromTile(airport.tile), airport_type = airport.type, short_runway = D4_HasShortRunway(airport), hangar = GSMap.IsValidTile(airport.hangar), supplies_passengers = D4_AirportServes(airport, cargo, "source"), accepts_passengers = D4_AirportServes(airport, cargo, "destination") });
	}
	return { ok = true, payload = { airports = rows } };
}

function D4_LaunchAircraft(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { launch_id = "string", count = "integer", source_station_id = "integer", destination_station_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["launch_id", "count", "source_station_id", "destination_station_id"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (!D4_IsSafeIdentifier(params.launch_id, D4_TRUCK_MAX_LAUNCH_ID_LEN)) return D4_TruckFail("invalid_launch_id", "1-24 safe characters required");
	if (params.count < 1 || params.count > D4_TRUCK_MAX_COUNT) return D4_TruckFail("invalid_count", "1.." + D4_TRUCK_MAX_COUNT);
	if (params.source_station_id == params.destination_station_id) return D4_TruckFail("same_station", params.source_station_id.tostring());
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local existing = D4_FindTruckGroup(params.launch_id, GSVehicle.VT_AIR);
	if (existing != null) return { ok = true, payload = { launch_id = params.launch_id, replayed = true, vehicle_ids = D4_GroupVehicleIds(existing) } };

	local cargo = D4_CargoTypeByLabel("PASS");
	local ends = [];
	foreach (id in [params.source_station_id, params.destination_station_id]) {
		local found = null;
		foreach (airport in D4_CompanyAirports()) if (airport.station_id == id) found = airport;
		if (found == null) return D4_TruckFail("airport_not_found", id.tostring());
		if (!D4_AirportServes(found, cargo, "source") || !D4_AirportServes(found, cargo, "destination")) return D4_TruckFail("airport_without_passengers", id.tostring());
		ends.append(found);
	}
	local hangar = ends[0].hangar;
	if (!GSMap.IsValidTile(hangar)) return D4_TruckFail("no_hangar", ends[0].station_id.tostring());
	local small_only = D4_HasShortRunway(ends[0]) || D4_HasShortRunway(ends[1]);
	local distance = GSOrder.GetOrderDistance(GSVehicle.VT_AIR, ends[0].tile, ends[1].tile);
	local engine = null;
	local best = 0;
	local list = GSEngineList(GSVehicle.VT_AIR);
	for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
		if (!GSEngine.IsBuildable(e) || GSEngine.GetCargoType(e) != cargo) continue;
		if (small_only && GSEngine.GetPlaneType(e) == GSAirport.PT_BIG_PLANE) continue;
		if (GSEngine.GetPlaneType(e) == GSAirport.PT_HELICOPTER) continue;
		local range = GSEngine.GetMaximumOrderDistance(e);
		if (range != 0 && range < distance) continue;
		local score = GSEngine.GetCapacity(e) * GSEngine.GetMaxSpeed(e);
		if (score > best) { best = score; engine = e; }
	}
	if (engine == null) return D4_TruckFail("no_suitable_aircraft", small_only ? "short runway" : "");
	local price = GSEngine.GetPrice(engine);
	local payload = { launch_id = params.launch_id, replayed = false, engine = GSEngine.GetName(engine), capacity = GSEngine.GetCapacity(engine), max_speed = GSEngine.GetMaxSpeed(engine), price_each = price, distance = GSMap.DistanceManhattan(ends[0].tile, ends[1].tile), bought = 0, started = 0 };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, price * params.count)) return D4_TruckFail("insufficient_funds", (price * params.count).tostring());

	local leader = GSVehicle.BuildVehicle(hangar, engine);
	if (!GSVehicle.IsValidVehicle(leader)) return D4_TruckFail("vehicle_build_failed", GSError.GetLastErrorString());
	local flags = GSOrder.OF_NONE;
	local group = GSGroup.CreateGroup(GSVehicle.VT_AIR, GSGroup.GROUP_INVALID);
	if (!GSOrder.AppendOrder(leader, ends[0].tile, flags) || !GSOrder.AppendOrder(leader, ends[1].tile, flags) || !GSGroup.IsValidGroup(group) || !GSGroup.SetName(group, D4_TRUCK_GROUP_PREFIX + params.launch_id) || !GSGroup.MoveVehicle(group, leader)) {
		local reason = GSError.GetLastErrorString();
		GSVehicle.SellVehicle(leader);
		if (GSGroup.IsValidGroup(group)) GSGroup.DeleteGroup(group);
		return D4_TruckFail("launch_setup_failed", reason);
	}
	local vehicles = [leader];
	local failure = null;
	while (vehicles.len() < params.count) {
		local copy = GSVehicle.CloneVehicle(hangar, leader, true);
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
