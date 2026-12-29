/* A rail depot at a chosen place on a line, for stretches that have none on the way. */
D4_DEPOT_SEARCH_RADIUS <- 12;

/* Straight flat track around the front keeps the depot curves out of a 90-degree turn. Signals
 * on the front tile would be in the way of the curves. */
function D4_DepotSites(company_id, front) {
	local out = [];
	if (!D4_IsOwnTrack(front, company_id) || GSTile.GetSlope(front) != GSTile.SLOPE_FLAT || D4_TileSignals(front).len() > 0) return out;
	local width = GSMap.GetMapSizeX();
	foreach (step in [1, width]) {
		local axis = D4_RailAxis(step);
		local clear = true;
		for (local i = -D4_RAIL_DEPOT_CLEARANCE; i <= D4_RAIL_DEPOT_CLEARANCE && clear; i++) clear = D4_IsStraightTrack(front + step * i, axis, company_id);
		if (!clear) continue;
		local side = step == 1 ? width : 1;
		foreach (offset in [side, -side]) if (GSMap.IsValidTile(front + offset) && GSTile.IsBuildable(front + offset)) out.append({ depot = front + offset, front = front, step = step });
	}
	return out;
}

function D4_BuildRailDepot(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", front_x = "integer", front_y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (D4_Has(params, "front_x") != D4_Has(params, "front_y")) return D4_TruckFail("missing_field", "front_x and front_y go together");
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local sites = [];
	if (D4_Has(params, "front_x")) {
		local face = D4_Point(params.front_x, params.front_y);
		if (!D4_IsPointOnMap(face) || !D4_IsAdjacent(point, face)) return D4_TruckFail("invalid_depot_side", "front must be a neighbouring tile");
		foreach (site in D4_DepotSites(company_id, D4_ToTile(face))) if (site.depot == D4_ToTile(point)) sites.append(site);
	} else {
		for (local reach = 0; reach <= D4_DEPOT_SEARCH_RADIUS && sites.len() < 24; reach++) {
			for (local dx = -reach; dx <= reach; dx++) {
				local rest = reach - abs(dx);
				foreach (dy in rest == 0 ? [0] : [rest, -rest]) {
					local near = D4_Point(point.x + dx, point.y + dy);
					if (D4_IsPointOnMap(near)) sites.extend(D4_DepotSites(company_id, D4_ToTile(near)));
				}
			}
		}
	}
	if (sites.len() == 0) return D4_TruckFail("no_depot_site", "need 5 straight flat tiles without a signal and free land beside them");
	local chosen = null;
	local last_error = "";
	for (local i = 0; i < sites.len() && i < 24 && chosen == null; i++) {
		GSRail.SetCurrentRailType(GSRail.GetRailType(sites[i].front));
		local test = GSTestMode();
		if (GSRail.BuildRailDepot(sites[i].depot, sites[i].front)) chosen = sites[i];
		else last_error = GSError.GetLastErrorString();
	}
	if (chosen == null) return D4_TruckFail("depot_not_buildable", last_error);
	local type = GSRail.GetCurrentRailType();
	local cost = GSRail.GetBuildCost(type, GSRail.BT_DEPOT) + 2 * GSRail.GetBuildCost(type, GSRail.BT_TRACK);
	local payload = { location = D4_FromTile(chosen.depot), opens_onto = D4_FromTile(chosen.front), depot_tile = chosen.depot, rail_type = type, cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost * 2)) return D4_TruckFail("insufficient_funds", cost.tostring());
	/* On a busy line a train is often on the tile, but not for long. */
	local built = false;
	local reason = "";
	for (local tries = 0; tries < 20 && !built; tries++) {
		if (tries > 0) GSController.Sleep(10);
		built = D4_BuildDepotPieces(chosen.depot, chosen.front, chosen.step);
		if (built) break;
		local busy = GSError.GetLastError() == GSError.ERR_VEHICLE_IN_THE_WAY;
		reason = GSError.GetLastErrorString();
		GSRail.RemoveRail(chosen.depot, chosen.front, chosen.front + chosen.step);
		GSRail.RemoveRail(chosen.depot, chosen.front, chosen.front - chosen.step);
		if (GSRail.IsRailDepotTile(chosen.depot)) GSTile.DemolishTile(chosen.depot);
		if (!busy) break;
	}
	if (!built) return D4_TruckFail("depot_build_failed", reason);
	payload.built = true;
	return { ok = true, payload = payload };
}
