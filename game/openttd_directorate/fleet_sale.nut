/* Selling many vehicles: a group, those that serve an area, one type, or the whole fleet. */
D4_SALE_MAX_ACTIONS <- 400;
D4_SALE_MAX_ROWS <- 40;

/* The group and all groups below it. */
function D4_GroupTree(group_id) {
	local out = {};
	out[group_id] <- true;
	local all = GSGroupList();
	for (local g = all.Begin(); !all.IsEnd(); g = all.Next()) {
		local path = [];
		for (local at = g; GSGroup.IsValidGroup(at) && path.len() < 64; at = GSGroup.GetParent(at)) {
			path.append(at);
			if (!(at in out)) continue;
			foreach (id in path) out[id] <- true;
			break;
		}
	}
	return out;
}

/* Vehicles with an order for a station that has a tile inside the area. */
function D4_AreaVehicles(params) {
	local left = min(params.x0, params.x1);
	local right = max(params.x0, params.x1);
	local top = min(params.y0, params.y1);
	local bottom = max(params.y0, params.y1);
	local out = {};
	local stations = GSStationList(GSStation.STATION_ANY);
	for (local s = stations.Begin(); !stations.IsEnd(); s = stations.Next()) {
		local inside = false;
		foreach (tile in D4_StationTilesOfType(s, GSStation.STATION_ANY)) {
			local p = D4_FromTile(tile);
			if (p.x >= left && p.x <= right && p.y >= top && p.y <= bottom) { inside = true; break; }
		}
		if (!inside) continue;
		local users = GSVehicleList_Station(s);
		for (local v = users.Begin(); !users.IsEnd(); v = users.Next()) out[v] <- true;
	}
	return out;
}

/* A vehicle can only be sold in a depot, so each call sells those that have arrived and sends
 * the rest. It is repeated until none are left. */
function D4_SellVehicles(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { group_id = "integer", vehicle_type = "string", x0 = "integer", y0 = "integer", x1 = "integer", y1 = "integer", all = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	local corners = 0;
	foreach (key in ["x0", "y0", "x1", "y1"]) if (D4_Has(params, key)) corners++;
	if (corners != 0 && corners != 4) return D4_TruckFail("missing_field", "x0, y0, x1, and y1 go together");
	if (corners == 4 && (!D4_IsPointOnMap(D4_Point(params.x0, params.y0)) || !D4_IsPointOnMap(D4_Point(params.x1, params.y1)))) return D4_TruckFail("out_of_map", "");
	local type = D4_Has(params, "vehicle_type") ? D4_ParseVehicleType(params) : null;
	if (D4_Has(params, "vehicle_type") && type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	/* A forgotten param must not cost the whole fleet. */
	if (!D4_Has(params, "group_id") && corners == 0 && !(D4_Has(params, "all") && params.all)) return D4_TruckFail("nothing_chosen", "group_id, an area, or all: true");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (D4_Has(params, "group_id") && !GSGroup.IsValidGroup(params.group_id)) return D4_TruckFail("group_not_found", params.group_id.tostring());
	local groups = D4_Has(params, "group_id") ? D4_GroupTree(params.group_id) : null;
	local serving = corners == 4 ? D4_AreaVehicles(params) : null;

	local chosen = [];
	local value = 0;
	local types = { train = 0, road = 0, aircraft = 0, ship = 0 };
	local list = GSVehicleList();
	for (local v = list.Begin(); !list.IsEnd(); v = list.Next()) {
		if (!GSVehicle.IsPrimaryVehicle(v)) continue;
		if (type != null && GSVehicle.GetVehicleType(v) != type) continue;
		if (groups != null && !(GSVehicle.GetGroupID(v) in groups)) continue;
		if (serving != null && !(v in serving)) continue;
		chosen.append(v);
		value += GSVehicle.GetCurrentValue(v);
		types[D4_VehicleTypeText(GSVehicle.GetVehicleType(v))]++;
	}
	local payload = { vehicles = chosen.len(), by_type = types, value = value, sold = 0, earned = 0, in_depot = 0, on_the_way = 0, stuck = [], stuck_count = 0, left = chosen.len() };
	if (request.dry_run) return { ok = true, payload = payload };

	local actions = 0;
	local waiting = [];
	foreach (v in chosen) {
		if (!GSVehicle.IsStoppedInDepot(v)) { waiting.append(v); continue; }
		if (actions >= D4_SALE_MAX_ACTIONS) { payload.in_depot++; continue; }
		actions++;
		local price = GSVehicle.GetCurrentValue(v);
		if (GSVehicle.GetVehicleType(v) == GSVehicle.VT_RAIL ? GSVehicle.SellWagonChain(v, 0) : GSVehicle.SellVehicle(v)) {
			payload.sold++;
			payload.earned += price;
		} else payload.in_depot++;
	}
	foreach (v in waiting) {
		if (!GSVehicle.IsValidVehicle(v)) continue;
		if (actions >= D4_SALE_MAX_ACTIONS) { payload.on_the_way++; continue; }
		if (GSVehicle.IsInDepot(v)) {
			actions++;
			GSVehicle.StartStopVehicle(v);
			payload.in_depot++;
			continue;
		}
		/* One that somebody stopped on the line has to drive again. */
		if (GSVehicle.GetState(v) == GSVehicle.VS_STOPPED) { actions++; GSVehicle.StartStopVehicle(v); }
		local heading = GSOrder.IsGotoDepotOrder(v, GSOrder.ORDER_CURRENT);
		if (!heading) actions++;
		if (D4_HeadForDepot(v, true)) { payload.on_the_way++; continue; }
		payload.stuck_count++;
		if (payload.stuck.len() < D4_SALE_MAX_ROWS) payload.stuck.append({ vehicle_id = v, name = GSVehicle.GetName(v), location = D4_FromTile(GSVehicle.GetLocation(v)), reason = GSError.GetLastErrorString() });
	}
	payload.left = chosen.len() - payload.sold;
	return { ok = true, payload = payload };
}
