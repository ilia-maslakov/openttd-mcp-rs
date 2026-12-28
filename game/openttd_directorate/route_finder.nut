/*
 * Estimates what a route would earn before anything is built. The numbers are for comparing
 * routes: roads and rails are taken as D4_ESTIMATE_DETOUR percent of the straight distance.
 */
D4_ESTIMATE_DETOUR <- 125;
D4_ESTIMATE_STOP_DAYS <- 6;
D4_ESTIMATE_TRAIN_WAGONS <- 9;
/* Share of what a place makes that a new station with an average rating can carry off. */
D4_ESTIMATE_INDUSTRY_SHARE <- 60;
D4_ESTIMATE_TOWN_SHARE <- 10;
D4_FIND_MAX_ROWS <- 32;
D4_FIND_MAX_VEHICLES <- 100;

/* Tiles a day, times 100. Measured in the game: 100 km/h is about 3.6 tiles a day on the
 * ground, and about 5 in the air, where a plane flies straight across. */
function D4_TilesPerDay100(type, speed) {
	local tiles = type == GSVehicle.VT_AIR ? speed * 20 / GSGameSettings.GetValue("vehicle.plane_speed") : speed * 36 / 10;
	return tiles < 1 ? 1 : tiles;
}

/* What would carry the cargo: the model the launch commands would buy. */
function D4_EstimateVehicle(cargo, type) {
	if (type == GSVehicle.VT_ROAD) {
		if (!D4_SelectRoadType()) return null;
		local e = D4_FindTruckEngine(cargo, GSRoad.GetCurrentRoadType(), false);
		return e == null ? null : { name = GSEngine.GetName(e), capacity = GSEngine.GetCapacity(e), speed = GSEngine.GetMaxSpeed(e), price = GSEngine.GetPrice(e), running = GSEngine.GetRunningCost(e) };
	}
	if (type == GSVehicle.VT_RAIL) {
		local rail_type = D4_ElectricRailType();
		if (rail_type == null) { if (!D4_SelectRailType()) return null; rail_type = GSRail.GetCurrentRailType(); }
		local e = D4_FindTrainEngine(cargo, [rail_type], 0x7FFFFFFF);
		local wagon = D4_FindWagonEngine(cargo, rail_type);
		if (e == null || wagon == null) return null;
		local n = D4_ESTIMATE_TRAIN_WAGONS;
		local speed = GSEngine.GetMaxSpeed(e);
		local limit = GSEngine.GetMaxSpeed(wagon);
		if (limit > 0 && limit < speed) speed = limit;
		return { name = GSEngine.GetName(e) + " + " + n + " x " + GSEngine.GetName(wagon), capacity = GSEngine.GetCapacity(wagon) * n, speed = speed, price = GSEngine.GetPrice(e) + GSEngine.GetPrice(wagon) * n, running = GSEngine.GetRunningCost(e) };
	}
	local best = null;
	local score = 0;
	local list = GSEngineList(type);
	for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
		if (!GSEngine.IsBuildable(e) || (GSEngine.GetCargoType(e) != cargo && !GSEngine.CanRefitCargo(e, cargo))) continue;
		if (type == GSVehicle.VT_AIR && GSEngine.GetPlaneType(e) == GSAirport.PT_HELICOPTER) continue;
		local value = GSEngine.GetCapacity(e) * GSEngine.GetMaxSpeed(e);
		if (value > score) { score = value; best = e; }
	}
	return best == null ? null : { name = GSEngine.GetName(best), capacity = GSEngine.GetCapacity(best), speed = GSEngine.GetMaxSpeed(best), price = GSEngine.GetPrice(best), running = GSEngine.GetRunningCost(best) };
}

/* monthly is the cargo to carry out, monthly_back what waits for the way home. */
function D4_EstimateRoute(cargo, type, vehicle, distance, monthly, monthly_back) {
	local way = type == GSVehicle.VT_AIR ? distance : distance * D4_ESTIMATE_DETOUR / 100;
	local days = way * 100 / D4_TilesPerDay100(type, vehicle.speed) + 1;
	local round_trip = 2 * (days + D4_ESTIMATE_STOP_DAYS);
	/* Each vehicle can carry this much a month in one direction. */
	local each = vehicle.capacity * 30 / round_trip;
	if (each < 1) each = 1;
	local vehicles = monthly / each;
	if (vehicles < 1) vehicles = 1;
	if (vehicles > D4_FIND_MAX_VEHICLES) vehicles = D4_FIND_MAX_VEHICLES;
	local out = vehicles * each < monthly ? vehicles * each : monthly;
	local back = vehicles * each < monthly_back ? vehicles * each : monthly_back;
	/* The income function answers for one unit. */
	local income = (out + back) * 12 * GSCargo.GetCargoIncome(cargo, distance, days);
	local profit = income - vehicles * vehicle.running;
	local investment = vehicles * vehicle.price;
	return { days = days, vehicles = vehicles, monthly_cargo = out + back, yearly_income = income, yearly_running_cost = vehicles * vehicle.running, yearly_profit = profit, vehicle_cost = investment, payback_months = profit > 0 ? investment * 12 / profit + 1 : null };
}

function D4_EstimateRequest(company_id, params, allowed) {
	local request = D4_ParseRailRequest(company_id, params, allowed);
	if (!request.ok) return request;
	local type = D4_Has(params, "vehicle_type") ? D4_ParseVehicleType(params) : GSVehicle.VT_ROAD;
	if (type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	return { ok = true, vehicle_type = type };
}

function D4_EstimateRouteCommand(company_id, params) {
	local request = D4_EstimateRequest(company_id, params, { cargo_label = "string", vehicle_type = "string", distance = "integer", monthly_cargo = "integer", monthly_back = "integer" });
	if (!request.ok) return request;
	foreach (key in ["cargo_label", "distance", "monthly_cargo"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.distance < 1 || params.distance > 4096 || params.monthly_cargo < 0 || params.monthly_cargo > 100000) return D4_TruckFail("invalid_estimate", "");
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local vehicle = D4_EstimateVehicle(cargo, request.vehicle_type);
	if (vehicle == null) return D4_TruckFail("no_suitable_vehicle", params.cargo_label);
	return { ok = true, payload = { cargo_label = D4_SafeCargoLabel(cargo), vehicle = vehicle, estimate = D4_EstimateRoute(cargo, request.vehicle_type, vehicle, params.distance, params.monthly_cargo, D4_Has(params, "monthly_back") ? params.monthly_back : 0) } };
}

/* Places that make a cargo, with what nobody carries off yet, and places that take it. */
function D4_CargoEnds(cargo) {
	local sources = [];
	local targets = [];
	local list = GSIndustryList_CargoProducing(cargo);
	for (local id = list.Begin(); !list.IsEnd(); id = list.Next()) {
		local made = GSIndustry.GetLastMonthProduction(id, cargo);
		local carried = GSIndustry.GetLastMonthTransportedPercentage(id, cargo);
		if (made > 0) sources.append({ kind = "industry", id = id, name = GSIndustry.GetName(id), tile = GSIndustry.GetLocation(id), monthly_production = made, transported_percent = carried, free = made * (100 - carried) / 100 * D4_ESTIMATE_INDUSTRY_SHARE / 100 });
	}
	list = GSIndustryList_CargoAccepting(cargo);
	for (local id = list.Begin(); !list.IsEnd(); id = list.Next()) targets.append({ kind = "industry", id = id, name = GSIndustry.GetName(id), tile = GSIndustry.GetLocation(id), free = 0 });
	local town_effect = GSCargo.GetTownEffect(cargo);
	if (town_effect == GSCargo.TE_PASSENGERS || town_effect == GSCargo.TE_MAIL || town_effect == GSCargo.TE_GOODS) {
		local towns = GSTownList();
		for (local id = towns.Begin(); !towns.IsEnd(); id = towns.Next()) {
			local made = GSTown.GetLastMonthProduction(id, cargo);
			local row = { kind = "town", id = id, name = GSTown.GetName(id), tile = GSTown.GetLocation(id), monthly_production = made, transported_percent = GSTown.GetLastMonthTransportedPercentage(id, cargo), free = made * D4_ESTIMATE_TOWN_SHARE / 100 };
			if (made > 0) sources.append(row);
			targets.append(row);
		}
	}
	return { sources = sources, targets = targets };
}

function D4_FindRoutes(company_id, params) {
	local request = D4_EstimateRequest(company_id, params, { cargo_label = "string", vehicle_type = "string", min_distance = "integer", max_distance = "integer", limit = "integer" });
	if (!request.ok) return request;
	local type = request.vehicle_type;
	local near = D4_ClampInt(D4_Has(params, "min_distance") ? params.min_distance : null, 20, 1, 4096);
	local far = D4_ClampInt(D4_Has(params, "max_distance") ? params.max_distance : null, type == GSVehicle.VT_ROAD ? 120 : 400, near, 4096);
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 15, 1, D4_FIND_MAX_ROWS);
	local cargoes = [];
	if (D4_Has(params, "cargo_label")) {
		local cargo = D4_CargoTypeByLabel(params.cargo_label);
		if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);
		cargoes.append(cargo);
	} else {
		local list = GSCargoList();
		for (local c = list.Begin(); !list.IsEnd(); c = list.Next()) cargoes.append(c);
	}
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local found = [];
	local checked = 0;
	foreach (cargo in cargoes) {
		local vehicle = D4_EstimateVehicle(cargo, type);
		if (vehicle == null) continue;
		local ends = D4_CargoEnds(cargo);
		foreach (source in ends.sources) {
			if (source.free < 1) continue;
			foreach (target in ends.targets) {
				/* Two towns are one route, whichever of them is named first. */
				if (source.kind == target.kind && (source.id == target.id || (source.kind == "town" && source.id > target.id && target.free > 0))) continue;
				local distance = GSMap.DistanceManhattan(source.tile, target.tile);
				if (distance < near || distance > far) continue;
				checked++;
				local estimate = D4_EstimateRoute(cargo, type, vehicle, distance, source.free, target.free);
				if (estimate.yearly_profit <= 0) continue;
				/* Only the best rows are kept, so that a large map does not fill the memory. */
				if (found.len() >= limit * 4) {
					found.sort(function(a, b) { return D4_Compare(b.estimate.yearly_profit, a.estimate.yearly_profit); });
					found = found.slice(0, limit);
					if (estimate.yearly_profit <= found[limit - 1].estimate.yearly_profit) continue;
				}
				found.append({ cargo = cargo, source = source, target = target, distance = distance, vehicle = vehicle.name, estimate = estimate });
			}
		}
	}
	found.sort(function(a, b) { return D4_Compare(b.estimate.yearly_profit, a.estimate.yearly_profit); });
	local rows = [];
	foreach (route in found) {
		if (rows.len() >= limit) break;
		local place = function(end) { return { kind = end.kind, id = end.id, name = end.name, location = D4_FromTile(end.tile) }; };
		rows.append({ cargo_label = D4_SafeCargoLabel(route.cargo), source = place(route.source), destination = place(route.target), distance = route.distance, monthly_production = route.source.monthly_production, transported_percent = route.source.transported_percent, vehicle = route.vehicle, estimate = route.estimate });
	}
	return { ok = true, payload = { pairs_checked = checked, routes = rows } };
}
