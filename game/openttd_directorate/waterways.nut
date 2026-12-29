/* Canals and locks. */

/* A canal over a rectangle of flat tiles. */
function D4_BuildCanal(company_id, params) {
	local request = D4_ParseArea(company_id, params, D4_LEVEL_MAX_TILES);
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local tiles = [];
	local blocked = [];
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		for (local y = min(params.y0, params.y1); y <= max(params.y0, params.y1); y++) for (local x = min(params.x0, params.x1); x <= max(params.x0, params.x1); x++) {
			local tile = GSMap.GetTileIndex(x, y);
			if (GSTile.IsWaterTile(tile)) continue;
			if (GSMarine.BuildCanal(tile)) tiles.append(tile);
			else blocked.append({ location = D4_Point(x, y), reason = GSError.GetLastErrorString() });
		}
		cost = account.GetCosts();
	}
	if (blocked.len() > 0) return D4_TruckFail("canal_blocked", blocked.len().tostring(), { blocked = blocked.len() > 16 ? blocked.slice(0, 16) : blocked });
	local payload = { tiles = tiles.len(), cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	foreach (tile in tiles) if (!GSTile.IsWaterTile(tile) && !GSMarine.BuildCanal(tile)) return D4_TruckFail("canal_build_failed", GSError.GetLastErrorString(), { location = D4_FromTile(tile) });
	payload.built = true;
	return { ok = true, payload = payload };
}

/* A lock on the middle of a slope. */
function D4_BuildLock(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local place = D4_RemovalTile(company_id, params);
	if (!place.ok) return place;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSMarine.BuildLock(place.tile)) return D4_TruckFail("lock_not_buildable", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { location = place.point, cost = cost, built = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSMarine.BuildLock(place.tile)) return D4_TruckFail("lock_build_failed", GSError.GetLastErrorString());
	payload.built = true;
	return { ok = true, payload = payload };
}
