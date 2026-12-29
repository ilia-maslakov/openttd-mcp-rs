/* New industries: what can be funded, and funding one. */

function D4_LabelsOf(list) {
	local out = [];
	for (local c = list.Begin(); !list.IsEnd(); c = list.Next()) out.append(D4_SafeCargoLabel(c));
	return out;
}

function D4_ListIndustryTypes(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { cargo_label = "string" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local rows = [];
	local types = GSIndustryTypeList();
	for (local t = types.Begin(); !types.IsEnd(); t = types.Next()) {
		local makes = D4_LabelsOf(GSIndustryType.GetProducedCargo(t));
		local takes = D4_LabelsOf(GSIndustryType.GetAcceptedCargo(t));
		if (D4_Has(params, "cargo_label") && !D4_ListHas(makes, params.cargo_label) && !D4_ListHas(takes, params.cargo_label)) continue;
		rows.append({ industry_type = t, name = GSIndustryType.GetName(t), makes = makes, takes = takes, cost = GSIndustryType.GetConstructionCost(t), can_place = GSIndustryType.CanBuildIndustry(t), can_prospect = GSIndustryType.CanProspectIndustry(t) });
	}
	return { ok = true, payload = { industry_types = rows } };
}

/* With x and y the industry is built there; without them the game looks for a place by itself,
 * which can fail although the money is spent. */
function D4_FundIndustry(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { industry_type = "integer", x = "integer", y = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "industry_type")) return D4_TruckFail("missing_field", "industry_type");
	if (D4_Has(params, "x") != D4_Has(params, "y")) return D4_TruckFail("missing_field", "x and y go together");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local type = params.industry_type;
	if (!GSIndustryType.IsValidIndustryType(type)) return D4_TruckFail("industry_type_not_found", type.tostring());
	local payload = { industry_type = type, name = GSIndustryType.GetName(type), cost = GSIndustryType.GetConstructionCost(type), built = false };
	if (D4_Has(params, "x")) {
		local point = D4_Point(params.x, params.y);
		if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
		local tile = D4_ToTile(point);
		{
			local test = GSTestMode();
			if (!GSIndustryType.BuildIndustry(type, tile)) return D4_TruckFail("industry_not_buildable", GSError.GetLastErrorString());
		}
		payload.location <- point;
		if (request.dry_run) return { ok = true, payload = payload };
		if (!D4_EnsureCompanyFunds(company_id, payload.cost)) return D4_TruckFail("insufficient_funds", payload.cost.tostring());
		if (!GSIndustryType.BuildIndustry(type, tile)) return D4_TruckFail("industry_build_failed", GSError.GetLastErrorString());
		payload.industry_id <- GSIndustry.GetIndustryID(tile);
	} else {
		if (!GSIndustryType.CanProspectIndustry(type)) return D4_TruckFail("cannot_prospect", type.tostring());
		if (request.dry_run) return { ok = true, payload = payload };
		if (!D4_EnsureCompanyFunds(company_id, payload.cost)) return D4_TruckFail("insufficient_funds", payload.cost.tostring());
		local before = GSIndustryList().Count();
		if (!GSIndustryType.ProspectIndustry(type)) return D4_TruckFail("prospect_failed", GSError.GetLastErrorString());
		if (GSIndustryList().Count() <= before) return D4_TruckFail("nothing_found", "the money is spent", payload);
	}
	payload.built = true;
	return { ok = true, payload = payload };
}
