/* Vehicle groups. A group named "DRCT <launch_id>" records a purchase: a repeated launch finds
 * it by name and buys nothing. So such a group can be put under another one, but it keeps its
 * name and is not deleted while it has vehicles. */
D4_GROUP_MAX_ROWS <- 100;
D4_GROUP_MAX_NAME <- 31;

function D4_IsLaunchGroup(name) {
	return name != null && name.find(D4_TRUCK_GROUP_PREFIX) == 0;
}

function D4_VehicleTypeText(type) {
	if (type == GSVehicle.VT_RAIL) return "train";
	if (type == GSVehicle.VT_ROAD) return "road";
	if (type == GSVehicle.VT_AIR) return "aircraft";
	return "ship";
}

function D4_GroupChildren(group_id) {
	local out = [];
	local groups = GSGroupList();
	for (local g = groups.Begin(); !groups.IsEnd(); g = groups.Next()) if (GSGroup.GetParent(g) == group_id) out.append(g);
	return out;
}

/* A parent of -1 is the top level. */
function D4_CheckParent(parent_id, type) {
	if (parent_id == -1) return { ok = true, group = GSGroup.GROUP_INVALID };
	if (!GSGroup.IsValidGroup(parent_id)) return D4_TruckFail("group_not_found", parent_id.tostring());
	if (GSGroup.GetVehicleType(parent_id) != type) return D4_TruckFail("wrong_vehicle_type", parent_id.tostring());
	return { ok = true, group = parent_id };
}

function D4_CheckGroupName(name) {
	if (name.len() < 1 || name.len() > D4_GROUP_MAX_NAME * 2) return D4_TruckFail("invalid_name", "1.." + D4_GROUP_MAX_NAME + " characters");
	if (D4_IsLaunchGroup(name)) return D4_TruckFail("reserved_name", D4_TRUCK_GROUP_PREFIX);
	return { ok = true };
}

function D4_ListGroups(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_type = "string", name = "string", parent_id = "integer", limit = "integer", offset = "integer" });
	if (!request.ok) return request;
	local type = D4_Has(params, "vehicle_type") ? D4_ParseVehicleType(params) : null;
	if (D4_Has(params, "vehicle_type") && type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local limit = D4_ClampInt(D4_Has(params, "limit") ? params.limit : null, 50, 1, D4_GROUP_MAX_ROWS);
	local offset = D4_ClampInt(D4_Has(params, "offset") ? params.offset : null, 0, 0, 100000);
	local picked = [];
	local children = {};
	local groups = GSGroupList();
	for (local g = groups.Begin(); !groups.IsEnd(); g = groups.Next()) {
		local above = GSGroup.IsValidGroup(GSGroup.GetParent(g)) ? GSGroup.GetParent(g) : -1;
		if (!(above in children)) children[above] <- 0;
		children[above]++;
		if (type != null && GSGroup.GetVehicleType(g) != type) continue;
		if (D4_Has(params, "parent_id") && above != params.parent_id) continue;
		local name = GSGroup.GetName(g);
		if (D4_Has(params, "name") && (name == null || name.find(params.name) == null)) continue;
		picked.append({ group_id = g, name = name, parent_id = above });
	}
	picked.sort(function(a, b) { return D4_Compare(a.group_id, b.group_id); });
	local rows = [];
	for (local i = offset; i < picked.len() && rows.len() < limit; i++) {
		local row = picked[i];
		local last_year = 0;
		local this_year = 0;
		local ids = D4_GroupVehicleIds(row.group_id);
		foreach (v in ids) { last_year += GSVehicle.GetProfitLastYear(v); this_year += GSVehicle.GetProfitThisYear(v); }
		row.vehicle_type <- D4_VehicleTypeText(GSGroup.GetVehicleType(row.group_id));
		row.vehicles <- ids.len();
		row.subgroups <- (row.group_id in children) ? children[row.group_id] : 0;
		row.profit_last_year <- last_year;
		row.profit_this_year <- this_year;
		row.launch_group <- D4_IsLaunchGroup(row.name);
		rows.append(row);
	}
	return { ok = true, payload = { count = picked.len(), offset = offset, truncated = offset + rows.len() < picked.len(), groups = rows } };
}

function D4_CreateGroup(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { name = "string", vehicle_type = "string", parent_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["name", "vehicle_type"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local type = D4_ParseVehicleType(params);
	if (type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	local named = D4_CheckGroupName(params.name);
	if (!named.ok) return named;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local above = D4_CheckParent(D4_Has(params, "parent_id") ? params.parent_id : -1, type);
	if (!above.ok) return above;
	/* The same name for the same kind of vehicle is the same group, so a repeated call is safe. */
	local groups = GSGroupList();
	for (local g = groups.Begin(); !groups.IsEnd(); g = groups.Next()) if (GSGroup.GetVehicleType(g) == type && GSGroup.GetName(g) == params.name) return { ok = true, payload = { group_id = g, name = params.name, already_exists = true, created = false } };
	if (request.dry_run) return { ok = true, payload = { name = params.name, already_exists = false, created = false } };
	local group = GSGroup.CreateGroup(type, above.group);
	if (!GSGroup.IsValidGroup(group)) return D4_TruckFail("group_create_failed", GSError.GetLastErrorString());
	if (!GSGroup.SetName(group, params.name)) {
		local reason = GSError.GetLastErrorString();
		GSGroup.DeleteGroup(group);
		return D4_TruckFail("group_name_failed", reason);
	}
	return { ok = true, payload = { group_id = group, name = params.name, already_exists = false, created = true } };
}

function D4_RenameGroup(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { group_id = "integer", name = "string", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["group_id", "name"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local named = D4_CheckGroupName(params.name);
	if (!named.ok) return named;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local group = params.group_id;
	if (!GSGroup.IsValidGroup(group)) return D4_TruckFail("group_not_found", group.tostring());
	local old = GSGroup.GetName(group);
	if (D4_IsLaunchGroup(old)) return D4_TruckFail("launch_group", old);
	local payload = { group_id = group, old_name = old, name = params.name, renamed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (old != params.name && !GSGroup.SetName(group, params.name)) return D4_TruckFail("group_name_failed", GSError.GetLastErrorString());
	payload.renamed = true;
	return { ok = true, payload = payload };
}

/* Puts groups under another group, or with a parent_id of -1 back to the top. */
function D4_NestGroups(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { group_ids = "array", parent_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["group_ids", "parent_id"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	if (params.group_ids.len() < 1 || params.group_ids.len() > D4_FLEET_MAX_IDS) return D4_TruckFail("invalid_group_ids", "1.." + D4_FLEET_MAX_IDS);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local target = GSGroup.GROUP_INVALID;
	foreach (group in params.group_ids) {
		if (typeof group != "integer" || !GSGroup.IsValidGroup(group)) return D4_TruckFail("group_not_found", group == null ? "" : group.tostring());
		local above = D4_CheckParent(params.parent_id, GSGroup.GetVehicleType(group));
		if (!above.ok) return above;
		target = above.group;
		/* A group cannot end up inside itself. */
		for (local up = target, steps = 0; GSGroup.IsValidGroup(up) && steps < 64; up = GSGroup.GetParent(up), steps++) if (up == group) return D4_TruckFail("group_inside_itself", group.tostring());
	}
	local payload = { parent_id = params.parent_id, groups = params.group_ids.len(), moved = 0, not_moved = [] };
	if (request.dry_run) return { ok = true, payload = payload };
	foreach (group in params.group_ids) {
		if (GSGroup.GetParent(group) == target || GSGroup.SetParent(group, target)) payload.moved++;
		else payload.not_moved.append({ group_id = group, reason = GSError.GetLastErrorString() });
	}
	return { ok = true, payload = payload };
}

function D4_MoveToGroup(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_ids = "array", group_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "group_id")) return D4_TruckFail("missing_field", "group_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, params);
	if (!own.ok) return own;
	local group = params.group_id == -1 ? GSGroup.GROUP_DEFAULT : params.group_id;
	if (params.group_id != -1) {
		if (!GSGroup.IsValidGroup(group)) return D4_TruckFail("group_not_found", group.tostring());
		foreach (v in own.ids) if (GSVehicle.GetVehicleType(v) != GSGroup.GetVehicleType(group)) return D4_TruckFail("wrong_vehicle_type", v.tostring());
	}
	local payload = { group_id = params.group_id, vehicles = own.ids.len(), moved = 0, not_moved = [] };
	if (request.dry_run) return { ok = true, payload = payload };
	foreach (v in own.ids) {
		if (GSVehicle.GetGroupID(v) == group || GSGroup.MoveVehicle(group, v)) payload.moved++;
		else payload.not_moved.append({ vehicle_id = v, reason = GSError.GetLastErrorString() });
	}
	return { ok = true, payload = payload };
}

/* The game would take the subgroups along, so only an empty group without any goes. */
function D4_DeleteGroup(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { group_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "group_id")) return D4_TruckFail("missing_field", "group_id");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local group = params.group_id;
	if (!GSGroup.IsValidGroup(group)) return D4_TruckFail("group_not_found", group.tostring());
	local vehicles = D4_GroupVehicleIds(group).len();
	if (vehicles > 0) return D4_TruckFail("group_has_vehicles", vehicles.tostring());
	local children = D4_GroupChildren(group).len();
	if (children > 0) return D4_TruckFail("group_has_subgroups", children.tostring());
	local payload = { group_id = group, name = GSGroup.GetName(group), deleted = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!GSGroup.DeleteGroup(group)) return D4_TruckFail("group_delete_failed", GSError.GetLastErrorString());
	payload.deleted = true;
	return { ok = true, payload = payload };
}
