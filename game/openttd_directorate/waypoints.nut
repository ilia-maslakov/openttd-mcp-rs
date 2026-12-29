/* Waypoints: a place on a line that trains are told to pass through. */

function D4_ListWaypoints(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, {});
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local rows = [];
	local list = GSWaypointList(GSWaypoint.WAYPOINT_RAIL);
	for (local w = list.Begin(); !list.IsEnd() && rows.len() < 200; w = list.Next()) rows.append({ waypoint_id = w, name = GSBaseStation.GetName(w), location = D4_FromTile(GSBaseStation.GetLocation(w)) });
	return { ok = true, payload = { count = list.Count(), waypoints = rows } };
}

function D4_BuildWaypoint(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", name = "string", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_IsOwnTrack(place.tile, company_id)) return D4_TruckFail("no_own_track_here", D4_PointKey(place.point));
	if (!D4_ListHas(["x", "y"], D4_TrackNames(place.tile))) return D4_TruckFail("not_straight_track", D4_TrackNames(place.tile));
	if (D4_TileSignals(place.tile).len() > 0) return D4_TruckFail("signal_here", D4_PointKey(place.point));
	GSRail.SetCurrentRailType(GSRail.GetRailType(place.tile));
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSRail.BuildRailWaypoint(place.tile)) return D4_TruckFail("waypoint_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { location = place.point, cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSRail.BuildRailWaypoint(place.tile)) return D4_TruckFail("waypoint_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	payload.waypoint_id <- GSWaypoint.GetWaypointID(place.tile);
	if (D4_Has(params, "name")) payload.named <- GSBaseStation.SetName(payload.waypoint_id, params.name);
	payload.name <- GSBaseStation.GetName(payload.waypoint_id);
	return { ok = true, payload = payload };
}
