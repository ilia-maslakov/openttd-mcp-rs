/* Refitting a vehicle for another cargo. */

/* A refit needs the vehicle stopped in a depot. The first call sends it there, a later one
 * refits it and lets it go again. */
function D4_RefitVehicle(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", cargo_label = "string", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["vehicle_id", "cargo_label"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("unknown_cargo", params.cargo_label);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local own = D4_OwnVehicles(company_id, { vehicle_ids = [params.vehicle_id] });
	if (!own.ok) return own;
	local v = params.vehicle_id;
	local payload = { vehicle_id = v, name = GSVehicle.GetName(v), cargo_label = params.cargo_label, state = "on_the_way", refitted = false };
	if (GSVehicle.IsStoppedInDepot(v)) {
		local capacity = GSVehicle.GetRefitCapacity(v, cargo);
		if (capacity <= 0) return D4_TruckFail("cannot_carry_cargo", params.cargo_label);
		payload.capacity <- capacity;
		payload.state = "stopped_in_depot";
	} else {
		local possible = false;
		if (GSVehicle.GetVehicleType(v) == GSVehicle.VT_RAIL) for (local i = 0; i < GSVehicle.GetNumWagons(v) && !possible; i++) possible = GSEngine.CanRefitCargo(GSVehicle.GetWagonEngineType(v, i), cargo);
		else possible = GSEngine.CanRefitCargo(GSVehicle.GetEngineType(v), cargo);
		if (!possible) return D4_TruckFail("cannot_carry_cargo", params.cargo_label);
	}
	if (request.dry_run) return { ok = true, payload = payload };
	if (payload.state == "on_the_way") {
		if (GSVehicle.IsInDepot(v)) {
			if (!GSVehicle.StartStopVehicle(v)) return D4_TruckFail("stop_failed", GSError.GetLastErrorString());
			payload.state = "stopped_in_depot";
		} else if (!D4_HeadForDepot(v, true)) return D4_TruckFail("depot_not_found", GSError.GetLastErrorString());
		return { ok = true, payload = payload };
	}
	if (!GSVehicle.RefitVehicle(v, cargo)) return D4_TruckFail("refit_failed", GSError.GetLastErrorString());
	payload.refitted = true;
	payload.state = GSVehicle.StartStopVehicle(v) ? "started" : "stopped_in_depot";
	return { ok = true, payload = payload };
}
