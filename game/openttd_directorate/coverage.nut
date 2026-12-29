/* Which houses of a town no stop reaches, and where new stops would reach the most of them. */
D4_COVERAGE_REACH <- 40;
D4_COVERAGE_MAX_SITES <- 20;

function D4_TownCoverage(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { town_id = "integer", min_houses = "integer", limit = "integer" });
	if (!request.ok) return request;
	if (!D4_Has(params, "town_id")) return D4_TruckFail("missing_field", "town_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local town = params.town_id;
	if (!GSTown.IsValidTown(town)) return D4_TruckFail("town_not_found", town.tostring());
	if (!D4_SelectRoadType()) return D4_TruckFail("road_type_unavailable", "");
	local least = D4_ClampInt(D4_Has(params, "min_houses") ? params.min_houses : null, 8, 1, 49);
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 10, 0, D4_COVERAGE_MAX_SITES);
	local centre = D4_FromTile(GSTown.GetLocation(town));
	local x0 = max(1, centre.x - D4_COVERAGE_REACH);
	local y0 = max(1, centre.y - D4_COVERAGE_REACH);
	local x1 = min(GSMap.GetMapSizeX() - 2, centre.x + D4_COVERAGE_REACH);
	local y1 = min(GSMap.GetMapSizeY() - 2, centre.y + D4_COVERAGE_REACH);
	local width = x1 - x0 + 1;
	local height = y1 - y0 + 1;

	/* 1 for a house of this town, 2 for one that a stop reaches already. */
	local cells = array(width * height, 0);
	local houses = 0;
	for (local y = y0; y <= y1; y++) for (local x = x0; x <= x1; x++) {
		local tile = GSMap.GetTileIndex(x, y);
		if (!D4_IsHouseTile(tile) || GSTile.GetClosestTown(tile) != town) continue;
		cells[(y - y0) * width + x - x0] = 1;
		houses++;
	}
	local covered = 0;
	local stops = 0;
	foreach (type in [GSStation.STATION_BUS_STOP, GSStation.STATION_TRAIN]) {
		local reach = GSStation.GetCoverageRadius(type);
		local stations = GSStationList(type);
		for (local s = stations.Begin(); !stations.IsEnd(); s = stations.Next()) foreach (tile in D4_StationTilesOfType(s, type)) {
			local p = D4_FromTile(tile);
			if (p.x + reach < x0 || p.x - reach > x1 || p.y + reach < y0 || p.y - reach > y1) continue;
			if (type == GSStation.STATION_BUS_STOP && GSTile.GetClosestTown(tile) == town) stops++;
			for (local y = max(y0, p.y - reach); y <= min(y1, p.y + reach); y++) for (local x = max(x0, p.x - reach); x <= min(x1, p.x + reach); x++) {
				local i = (y - y0) * width + x - x0;
				if (cells[i] == 1) { cells[i] = 2; covered++; }
			}
		}
	}

	local reach = GSStation.GetCoverageRadius(GSStation.STATION_BUS_STOP);
	local roads = [];
	if (limit > 0 && covered < houses) {
		local test = GSTestMode();
		local map = GSMap.GetMapSizeX();
		for (local y = y0 + reach; y <= y1 - reach; y++) for (local x = x0 + reach; x <= x1 - reach; x++) {
			local tile = GSMap.GetTileIndex(x, y);
			if (!GSRoad.IsRoadTile(tile) || GSRoad.IsRoadStationTile(tile) || GSTile.GetSlope(tile) != GSTile.SLOPE_FLAT) continue;
			local along_x = GSRoad.AreRoadTilesConnected(tile, tile + 1) && GSRoad.AreRoadTilesConnected(tile, tile - 1);
			local along_y = GSRoad.AreRoadTilesConnected(tile, tile + map) && GSRoad.AreRoadTilesConnected(tile, tile - map);
			if (along_x != along_y) roads.append({ x = x, y = y, axis = along_x ? "x" : "y" });
		}
	}
	local sites = [];
	local refused = {};
	while (sites.len() < limit) {
		/* sums[i] counts the houses still without a stop above and left of a cell. */
		local sums = array((width + 1) * (height + 1), 0);
		for (local y = 0; y < height; y++) {
			local row = 0;
			for (local x = 0; x < width; x++) {
				if (cells[y * width + x] == 1) row++;
				sums[(y + 1) * (width + 1) + x + 1] = sums[y * (width + 1) + x + 1] + row;
			}
		}
		local best = null;
		local most = least - 1;
		foreach (i, road in roads) {
			if (i in refused) continue;
			local left = road.x - x0 - reach;
			local top = road.y - y0 - reach;
			local right = left + 2 * reach + 1;
			local bottom = top + 2 * reach + 1;
			local gain = sums[bottom * (width + 1) + right] - sums[top * (width + 1) + right] - sums[bottom * (width + 1) + left] + sums[top * (width + 1) + left];
			if (gain > most) { most = gain; best = i; }
		}
		if (best == null) break;
		refused[best] <- true;
		local road = roads[best];
		local tile = GSMap.GetTileIndex(road.x, road.y);
		{
			local test = GSTestMode();
			if (!GSRoad.BuildDriveThroughRoadStation(tile, road.axis == "x" ? tile + 1 : tile + GSMap.GetMapSizeX(), GSRoad.ROADVEHTYPE_BUS, GSStation.STATION_NEW)) continue;
		}
		for (local y = road.y - y0 - reach; y <= road.y - y0 + reach; y++) for (local x = road.x - x0 - reach; x <= road.x - x0 + reach; x++) if (cells[y * width + x] == 1) cells[y * width + x] = 2;
		sites.append({ x = road.x, y = road.y, axis = road.axis, new_houses = most });
	}
	return { ok = true, payload = { town_id = town, name = GSTown.GetName(town), houses = houses, covered = covered, covered_percent = houses == 0 ? 100 : covered * 100 / houses, bus_stops = stops, sites = sites } };
}
