/* Read-only reports: which vehicles and which launches earn, and what is wrong with the rest. */
D4_REPORT_MAX_ROWS <- 64;
D4_REPORT_LOW_RELIABILITY <- 30;
D4_REPORT_GROWN_UP_DAYS <- 731;

/* A vehicle younger than two years has no full year behind it, so its last year says little. */
function D4_VehicleProblems(v) {
	local problems = [];
	local state = D4_TruckStateName(v);
	if (state == "crashed" || state == "stopped" || state == "stopped_in_depot") problems.append(state);
	if (GSVehicle.GetAgeLeft(v) < 0) problems.append("over_age");
	if (GSVehicle.GetReliability(v) < D4_REPORT_LOW_RELIABILITY) problems.append("low_reliability");
	if (GSVehicle.GetAge(v) >= D4_REPORT_GROWN_UP_DAYS && GSVehicle.GetProfitLastYear(v) < 0) problems.append("loss_last_year");
	local stops = 0;
	local broken = false;
	for (local i = 0; i < GSOrder.GetOrderCount(v); i++) {
		if (GSOrder.IsVoidOrder(v, i)) broken = true;
		else if (GSOrder.IsGotoStationOrder(v, i)) stops++;
	}
	if (broken) problems.append("lost_station");
	if (stops < 2) problems.append("too_few_stops");
	return problems;
}

function D4_ReportVehicles(params) {
	local type = D4_Has(params, "vehicle_type") ? D4_ParseVehicleType(params) : null;
	if (D4_Has(params, "vehicle_type") && type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	local ids = [];
	local list = GSVehicleList();
	for (local v = list.Begin(); !list.IsEnd(); v = list.Next()) if (GSVehicle.IsPrimaryVehicle(v) && (type == null || GSVehicle.GetVehicleType(v) == type)) ids.append(v);
	return { ok = true, ids = ids };
}

function D4_VehicleTypeName(v) {
	local type = GSVehicle.GetVehicleType(v);
	if (type == GSVehicle.VT_RAIL) return "train";
	if (type == GSVehicle.VT_ROAD) return "road";
	return type == GSVehicle.VT_AIR ? "aircraft" : "ship";
}

/* Vehicles by last year's profit, worst first unless order says best. */
function D4_RankVehicles(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_type = "string", order = "string", problems_only = "bool", limit = "integer" });
	if (!request.ok) return request;
	local best = D4_Has(params, "order") && params.order == "best";
	if (D4_Has(params, "order") && !best && params.order != "worst") return D4_TruckFail("invalid_order", "worst or best");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local fleet = D4_ReportVehicles(params);
	if (!fleet.ok) return fleet;
	local only = D4_Has(params, "problems_only") && params.problems_only;
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 20, 1, D4_REPORT_MAX_ROWS);
	local counts = {};
	local picked = [];
	foreach (v in fleet.ids) {
		local problems = D4_VehicleProblems(v);
		foreach (problem in problems) counts[problem] <- (problem in counts ? counts[problem] : 0) + 1;
		if (only ? problems.len() == 0 : GSVehicle.GetAge(v) < D4_REPORT_GROWN_UP_DAYS) continue;
		picked.append({ id = v, profit = GSVehicle.GetProfitLastYear(v), problems = problems });
	}
	local sign = best ? -1 : 1;
	picked.sort(function(a, b) : (sign) { return a.profit == b.profit ? D4_Compare(a.id, b.id) : sign * (D4_Compare(a.profit, b.profit)); });
	local rows = [];
	foreach (entry in picked) {
		if (rows.len() >= limit) break;
		local v = entry.id;
		rows.append({
			vehicle_id = v,
			name = GSVehicle.GetName(v),
			vehicle_type = D4_VehicleTypeName(v),
			model = GSEngine.GetName(GSVehicle.GetEngineType(v)),
			location = D4_FromTile(GSVehicle.GetLocation(v)),
			profit_last_year = entry.profit,
			profit_this_year = GSVehicle.GetProfitThisYear(v),
			age_years = GSVehicle.GetAge(v) / 366,
			max_age_years = GSVehicle.GetMaxAge(v) / 366,
			reliability = GSVehicle.GetReliability(v),
			problems = entry.problems,
		});
	}
	return { ok = true, payload = { vehicles = fleet.ids.len(), matching = picked.len(), problem_counts = counts, rows = rows } };
}

/* The same by route: vehicles that share orders, or stand in one launch group, run one route. */
function D4_RankRoutes(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_type = "string", order = "string", limit = "integer" });
	if (!request.ok) return request;
	local best = D4_Has(params, "order") && params.order == "best";
	if (D4_Has(params, "order") && !best && params.order != "worst") return D4_TruckFail("invalid_order", "worst or best");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local fleet = D4_ReportVehicles(params);
	if (!fleet.ok) return fleet;
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 20, 1, D4_REPORT_MAX_ROWS);
	local routes = {};
	foreach (v in fleet.ids) {
		local stations = [];
		for (local i = 0; i < GSOrder.GetOrderCount(v); i++) {
			if (!GSOrder.IsGotoStationOrder(v, i)) continue;
			local id = GSStation.GetStationID(GSOrder.GetOrderDestination(v, i));
			if (!D4_ListHas(stations, id)) stations.append(id);
		}
		stations.sort();
		local key = GSVehicle.GetVehicleType(v).tostring();
		foreach (id in stations) key += ":" + id;
		if (!(key in routes)) routes[key] <- { stations = stations, vehicle_type = D4_VehicleTypeName(v), ids = [], last_year = 0, this_year = 0, grown_up = 0, with_problems = 0 };
		local route = routes[key];
		route.ids.append(v);
		route.last_year += GSVehicle.GetProfitLastYear(v);
		route.this_year += GSVehicle.GetProfitThisYear(v);
		if (GSVehicle.GetAge(v) >= D4_REPORT_GROWN_UP_DAYS) route.grown_up++;
		if (D4_VehicleProblems(v).len() > 0) route.with_problems++;
	}
	local picked = [];
	/* A route whose vehicles are all new has not had the time to show what it earns. */
	foreach (route in routes) if (route.grown_up > 0) { route.each <- route.last_year / route.ids.len(); picked.append(route); }
	local sign = best ? -1 : 1;
	picked.sort(function(a, b) : (sign) { return a.each == b.each ? D4_Compare(a.ids[0], b.ids[0]) : sign * (D4_Compare(a.each, b.each)); });
	local rows = [];
	foreach (route in picked) {
		if (rows.len() >= limit) break;
		local stops = [];
		foreach (id in route.stations) if (stops.len() < 8) stops.append({ station_id = id, name = GSStation.IsValidStation(id) ? GSBaseStation.GetName(id) : "" });
		rows.append({
			vehicle_type = route.vehicle_type,
			example = GSVehicle.GetName(route.ids[0]),
			stations = stops,
			vehicles = route.ids.len(),
			vehicle_ids = route.ids.len() > 16 ? route.ids.slice(0, 16) : route.ids,
			profit_last_year = route.last_year,
			profit_last_year_each = route.each,
			profit_this_year = route.this_year,
			vehicles_with_problems = route.with_problems,
		});
	}
	return { ok = true, payload = { routes = routes.len(), too_new = routes.len() - picked.len(), rows = rows } };
}
