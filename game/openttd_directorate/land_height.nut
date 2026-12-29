/* Raising or lowering the land by one step. */

function D4_CornerSlopes() {
	return { n = GSTile.SLOPE_N, e = GSTile.SLOPE_E, s = GSTile.SLOPE_S, w = GSTile.SLOPE_W, all = GSTile.SLOPE_N | GSTile.SLOPE_E | GSTile.SLOPE_S | GSTile.SLOPE_W };
}

/* One step up or down, of the whole tile or of one corner. The game moves the land around it
 * along where a slope would get too steep. */
function D4_ChangeHeight(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", direction = "string", corner = "string", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y", "direction"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.direction != "up" && params.direction != "down") return D4_TruckFail("invalid_direction", "up or down");
	local corners = D4_CornerSlopes();
	local corner = D4_Has(params, "corner") ? params.corner : "all";
	if (!(corner in corners)) return D4_TruckFail("invalid_corner", "n, e, s, w, or all");
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local tile = D4_ToTile(point);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local slope = corners[corner];
	local up = params.direction == "up";
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!(up ? GSTile.RaiseTile(tile, slope) : GSTile.LowerTile(tile, slope))) return D4_TruckFail("land_not_changeable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { location = point, direction = params.direction, corner = corner, height_before = GSTile.GetMaxHeight(tile), cost = cost, changed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!(up ? GSTile.RaiseTile(tile, slope) : GSTile.LowerTile(tile, slope))) return D4_TruckFail("land_change_failed", GSError.GetLastErrorString());
	payload.changed = true;
	payload.height <- GSTile.GetMaxHeight(tile);
	return { ok = true, payload = payload };
}
