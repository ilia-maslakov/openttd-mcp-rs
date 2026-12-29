/* Towns: what they are like, and the things a company can pay for there. */
D4_TOWN_MAX_ROWS <- 60;

function D4_RatingName(rating) {
	if (rating == GSTown.TOWN_RATING_NONE) return "none";
	if (rating == GSTown.TOWN_RATING_APPALLING) return "appalling";
	if (rating == GSTown.TOWN_RATING_VERY_POOR) return "very_poor";
	if (rating == GSTown.TOWN_RATING_POOR) return "poor";
	if (rating == GSTown.TOWN_RATING_MEDIOCRE) return "mediocre";
	if (rating == GSTown.TOWN_RATING_GOOD) return "good";
	if (rating == GSTown.TOWN_RATING_VERY_GOOD) return "very_good";
	if (rating == GSTown.TOWN_RATING_EXCELLENT) return "excellent";
	if (rating == GSTown.TOWN_RATING_OUTSTANDING) return "outstanding";
	return "invalid";
}

/* Bribing is left out: when it goes wrong, the town deals with nobody for a long time. */
function D4_TownActions() {
	return {
		small_campaign = GSTown.TOWN_ACTION_ADVERTISE_SMALL,
		medium_campaign = GSTown.TOWN_ACTION_ADVERTISE_MEDIUM,
		large_campaign = GSTown.TOWN_ACTION_ADVERTISE_LARGE,
		rebuild_roads = GSTown.TOWN_ACTION_ROAD_REBUILD,
		build_statue = GSTown.TOWN_ACTION_BUILD_STATUE,
		fund_buildings = GSTown.TOWN_ACTION_FUND_BUILDINGS,
		buy_rights = GSTown.TOWN_ACTION_BUY_RIGHTS,
	};
}

function D4_ListTowns(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { name = "string", limit = "integer", offset = "integer" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 30, 1, D4_TOWN_MAX_ROWS);
	local offset = D4_ClampInt(D4_Has(params, "offset") ? params.offset : null, 0, 0, 100000);
	local picked = [];
	local towns = GSTownList();
	for (local t = towns.Begin(); !towns.IsEnd(); t = towns.Next()) {
		if (D4_Has(params, "name") && GSTown.GetName(t).find(params.name) == null) continue;
		picked.append({ id = t, population = GSTown.GetPopulation(t) });
	}
	picked.sort(function(a, b) { return a.population == b.population ? D4_Compare(a.id, b.id) : D4_Compare(b.population, a.population); });
	local own = {};
	local stations = GSStationList(GSStation.STATION_ANY);
	for (local s = stations.Begin(); !stations.IsEnd(); s = stations.Next()) {
		local t = GSStation.GetNearestTown(s);
		if (!(t in own)) own[t] <- {};
		foreach (kind in D4_StationKindNames(s)) {
			if (!(kind in own[t])) own[t][kind] <- 0;
			own[t][kind]++;
		}
	}
	local cargoes = [];
	foreach (label in ["PASS", "MAIL"]) if (D4_CargoTypeByLabel(label) != null) cargoes.append(D4_CargoTypeByLabel(label));
	local rows = [];
	for (local i = offset; i < picked.len() && rows.len() < limit; i++) {
		local t = picked[i].id;
		local cargo = [];
		foreach (c in cargoes) cargo.append({ label = D4_SafeCargoLabel(c), last_month = GSTown.GetLastMonthProduction(t, c), transported_percent = GSTown.GetLastMonthTransportedPercentage(t, c) });
		rows.append({
			town_id = t,
			name = GSTown.GetName(t),
			location = D4_FromTile(GSTown.GetLocation(t)),
			population = picked[i].population,
			houses = GSTown.GetHouseCount(t),
			city = GSTown.IsCity(t),
			rating = D4_RatingName(GSTown.GetRating(t, company_id)),
			statue = GSTown.HasStatue(t),
			funding_months_left = GSTown.GetFundBuildingsDuration(t),
			cargo = cargo,
			own_stations = (t in own) ? own[t] : {},
		});
	}
	return { ok = true, payload = { count = picked.len(), offset = offset, truncated = offset + rows.len() < picked.len(), towns = rows } };
}

function D4_TownAction(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { town_id = "integer", action = "string", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["town_id", "action"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local actions = D4_TownActions();
	if (!(params.action in actions)) return D4_TruckFail("invalid_action", "small/medium/large_campaign, rebuild_roads, build_statue, fund_buildings, buy_rights");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local town = params.town_id;
	if (!GSTown.IsValidTown(town)) return D4_TruckFail("town_not_found", town.tostring());
	local action = actions[params.action];
	if (!GSTown.IsActionAvailable(town, action)) return D4_TruckFail("action_not_available", params.action);
	local cost = 0;
	{
		local test = GSTestMode();
		local account = GSAccounting();
		if (!GSTown.PerformTownAction(town, action)) return D4_TruckFail("action_refused", GSError.GetLastErrorString());
		cost = account.GetCosts();
	}
	local payload = { town_id = town, name = GSTown.GetName(town), action = params.action, cost = cost, done = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSTown.PerformTownAction(town, action)) return D4_TruckFail("action_failed", GSError.GetLastErrorString());
	payload.done = true;
	return { ok = true, payload = payload };
}
