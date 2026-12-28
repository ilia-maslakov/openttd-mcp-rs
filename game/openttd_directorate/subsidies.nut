/* Read-only list of offered and awarded subsidies. */

function D4_DateText(date) {
	local month = GSDate.GetMonth(date);
	local day = GSDate.GetDayOfMonth(date);
	return GSDate.GetYear(date) + "-" + (month < 10 ? "0" : "") + month + "-" + (day < 10 ? "0" : "") + day;
}

function D4_SubsidyEnd(type, index) {
	if (type == GSSubsidy.SPT_INDUSTRY) return { kind = "industry", id = index, name = GSIndustry.GetName(index), location = D4_FromTile(GSIndustry.GetLocation(index)) };
	return { kind = "town", id = index, name = GSTown.GetName(index), location = D4_FromTile(GSTown.GetLocation(index)) };
}

function D4_ListSubsidies() {
	local rows = [];
	local list = GSSubsidyList();
	for (local id = list.Begin(); !list.IsEnd() && rows.len() < 64; id = list.Next()) {
		local awarded = GSSubsidy.IsAwarded(id);
		local source = D4_SubsidyEnd(GSSubsidy.GetSourceType(id), GSSubsidy.GetSourceIndex(id));
		local destination = D4_SubsidyEnd(GSSubsidy.GetDestinationType(id), GSSubsidy.GetDestinationIndex(id));
		local cargo = GSSubsidy.GetCargoType(id);
		rows.append({
			subsidy_id = id,
			cargo_label = D4_SafeCargoLabel(cargo),
			source = source,
			destination = destination,
			distance = abs(source.location.x - destination.location.x) + abs(source.location.y - destination.location.y),
			monthly_production = source.kind == "industry" ? GSIndustry.GetLastMonthProduction(source.id, cargo) : GSTown.GetLastMonthProduction(source.id, cargo),
			awarded_company_id = awarded ? GSSubsidy.GetAwardedTo(id) : null,
			expires = D4_DateText(GSSubsidy.GetExpireDate(id)),
		});
	}
	return { ok = true, payload = { date = D4_DateText(GSDate.GetCurrentDate()), subsidies = rows } };
}
