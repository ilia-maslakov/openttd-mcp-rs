/* Small manual interventions on the company's own railway: one track tile, one train. */

D4_TRAIN_MAX_STOPS <- 32;

/* Removes the rail on one tile, or a single piece of it. Stations, depots, bridges,
 * tunnels and road crossings are refused. */
function D4_RemoveTrack(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { x = "integer", y = "integer", track = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["x", "y"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local point = D4_Point(params.x, params.y);
	if (!D4_IsPointOnMap(point)) return D4_TruckFail("out_of_map", "");
	local tile = D4_ToTile(point);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	if (!D4_IsOwnTrack(tile, company_id)) return D4_TruckFail("no_own_track_here", D4_PointKey(point));
	if (GSRail.IsRailStationTile(tile) || GSRail.IsRailWaypointTile(tile) || GSRoad.IsRoadTile(tile)) return D4_TruckFail("not_plain_track", D4_PointKey(point));
	local present = GSRail.GetRailTracks(tile);
	local pieces = [];
	foreach (piece in [1, 2, 4, 8, 16, 32]) if ((present & piece) != 0 && (!D4_Has(params, "track") || params.track == piece)) pieces.append(piece);
	if (pieces.len() == 0) return D4_TruckFail("track_piece_not_found", present.tostring());
	GSRail.SetCurrentRailType(GSRail.GetRailType(tile));
	if (request.dry_run) {
		local test = GSTestMode();
		foreach (piece in pieces) if (!GSRail.RemoveRailTrack(tile, piece)) return D4_TruckFail("track_not_removable", GSError.GetLastErrorString());
		return { ok = true, payload = { location = point, pieces = pieces, removed = false } };
	}
	local removed = [];
	foreach (piece in pieces) {
		if (!GSRail.RemoveRailTrack(tile, piece)) return D4_TruckFail("track_remove_failed", GSError.GetLastErrorString(), { location = point, removed_pieces = removed });
		removed.append(piece);
	}
	return { ok = true, payload = { location = point, pieces = removed, removed = true } };
}

function D4_OwnTrain(company_id, params) {
	if (!D4_Has(params, "vehicle_id") || typeof params.vehicle_id != "integer") return D4_TruckFail("missing_field", "vehicle_id");
	local v = params.vehicle_id;
	if (!GSVehicle.IsValidVehicle(v) || !GSVehicle.IsPrimaryVehicle(v) || GSVehicle.GetVehicleType(v) != GSVehicle.VT_RAIL || GSVehicle.GetOwner(v) != company_id) return D4_TruckFail("train_not_found", v.tostring());
	return { ok = true, vehicle_id = v };
}

function D4_ReverseTrain(company_id, params) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local train = D4_OwnTrain(company_id, params);
	if (!train.ok) return train;
	if (D4_Has(params, "dry_run") && params.dry_run) return { ok = true, payload = { vehicle_id = train.vehicle_id, name = GSVehicle.GetName(train.vehicle_id), reversed = false } };
	if (!GSVehicle.ReverseVehicle(train.vehicle_id)) return D4_TruckFail("reverse_failed", GSError.GetLastErrorString());
	return { ok = true, payload = { vehicle_id = train.vehicle_id, name = GSVehicle.GetName(train.vehicle_id), location = D4_FromTile(GSVehicle.GetLocation(train.vehicle_id)) } };
}

/* Sends a train on to its next order, for example away from a slow full load. */
function D4_SkipTrainOrder(company_id, params) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local train = D4_OwnTrain(company_id, params);
	if (!train.ok) return train;
	local v = train.vehicle_id;
	local count = GSOrder.GetOrderCount(v);
	if (count < 2) return D4_TruckFail("not_enough_orders", count.tostring());
	local next = (GSOrder.ResolveOrderPosition(v, GSOrder.ORDER_CURRENT) + 1) % count;
	if (!GSOrder.SkipToOrder(v, next)) return D4_TruckFail("skip_failed", GSError.GetLastErrorString());
	return { ok = true, payload = { vehicle_id = v, name = GSVehicle.GetName(v), order = next, destination = D4_FromTile(GSOrder.GetOrderDestination(v, next)) } };
}

/* Couples wagons to a train. The first call sends it to a depot; once it has stopped
 * there, the next call buys the wagons and starts the train again. */
function D4_AddWagons(company_id, params) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local train = D4_OwnTrain(company_id, params);
	if (!train.ok) return train;
	foreach (key, value in params) if (key != "vehicle_id" && key != "cargo_label" && key != "wagons") return D4_TruckFail("invalid_field", key);
	if (!D4_Has(params, "wagons") || typeof params.wagons != "integer" || params.wagons < 1 || params.wagons > D4_RAIL_MAX_WAGONS) return D4_TruckFail("invalid_wagons", "1.." + D4_RAIL_MAX_WAGONS);
	if (!D4_Has(params, "cargo_label") || typeof params.cargo_label != "string") return D4_TruckFail("invalid_cargo_label", "");
	local cargo = D4_CargoTypeByLabel(params.cargo_label);
	if (cargo == null) return D4_TruckFail("invalid_cargo_label", params.cargo_label);
	local v = train.vehicle_id;

	/* The route has to supply and accept the cargo, and its shortest platform caps the length. */
	local platform = 64;
	local supplied = false;
	local accepted = false;
	for (local i = 0; i < GSOrder.GetOrderCount(v); i++) {
		if (!GSOrder.IsGotoStationOrder(v, i)) continue;
		local id = GSStation.GetStationID(GSOrder.GetOrderDestination(v, i));
		local tiles = D4_StationRailTiles(id);
		if (tiles.len() == 0) continue;
		local length = D4_PlatformLength(tiles);
		if (length < platform) platform = length;
		if (D4_StationAcceptsCargo(id, cargo)) accepted = true;
		foreach (tile in tiles) if (D4_ServesCargo(tile, 1, 1, GSStation.GetCoverageRadius(GSStation.STATION_TRAIN), cargo, "source")) { supplied = true; break; }
	}
	if (!supplied || !accepted) return D4_TruckFail("route_does_not_carry_cargo", params.cargo_label);
	if (GSVehicle.GetLength(v) + 8 * params.wagons > platform * 16) return D4_TruckFail("platform_too_short", platform.tostring());

	if (!GSVehicle.IsStoppedInDepot(v)) {
		local heading = GSOrder.IsGotoDepotOrder(v, GSOrder.ORDER_CURRENT);
		if (!heading && !GSVehicle.SendVehicleToDepot(v)) return D4_TruckFail("depot_not_found", GSError.GetLastErrorString());
		return { ok = true, payload = { vehicle_id = v, state = "going_to_depot", added = 0 } };
	}
	local depot = GSVehicle.GetLocation(v);
	if (D4_HasFreeWagonStockAtDepot(depot)) return D4_TruckFail("depot_free_stock_present", depot.tostring());
	local wagon = D4_FindWagonEngine(cargo, GSRail.GetRailType(depot));
	if (wagon == null) return D4_TruckFail("no_suitable_wagon", params.cargo_label);
	local cost = GSEngine.GetPrice(wagon) * params.wagons;
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	local added = 0;
	local failure = null;
	while (added < params.wagons) {
		local car = GSVehicle.BuildVehicleWithRefit(depot, wagon, cargo);
		if (!GSVehicle.IsValidVehicle(car)) { failure = D4_Error("wagon_build_failed", GSError.GetLastErrorString()); break; }
		if (!GSVehicle.MoveWagon(car, 0, v, GSVehicle.GetNumWagons(v) - 1)) {
			failure = D4_Error("wagon_move_failed", GSError.GetLastErrorString());
			GSVehicle.SellWagonChain(car, 0);
			break;
		}
		added++;
	}
	/* The train goes back to work even if a wagon could not be added. */
	if (!GSVehicle.StartStopVehicle(v) && failure == null) failure = D4_Error("start_failed", GSError.GetLastErrorString());
	return { ok = failure == null, error = failure, payload = { vehicle_id = v, state = "started", added = added, cost = GSEngine.GetPrice(wagon) * added, wagon = GSEngine.GetName(wagon), capacity = GSVehicle.GetCapacity(v, cargo) } };
}

function D4_ParseVehicleType(params) {
	if (!D4_Has(params, "vehicle_type") || params.vehicle_type == "train") return GSVehicle.VT_RAIL;
	if (params.vehicle_type == "road") return GSVehicle.VT_ROAD;
	if (params.vehicle_type == "aircraft") return GSVehicle.VT_AIR;
	if (params.vehicle_type == "ship") return GSVehicle.VT_WATER;
	return null;
}

function D4_DescribeEngine(e) {
	return { engine_id = e, name = GSEngine.GetName(e), cargo_label = D4_SafeCargoLabel(GSEngine.GetCargoType(e)), capacity = GSEngine.GetCapacity(e), max_speed = GSEngine.GetMaxSpeed(e), price = GSEngine.GetPrice(e) };
}

/* The company's engine models of one vehicle type, and the models it could buy. */
function D4_ListEngines(company_id, params) {
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local type = D4_ParseVehicleType(params);
	if (type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	local rail = type == GSVehicle.VT_RAIL;
	local describe = function(e) : (rail) {
		local row = D4_DescribeEngine(e);
		if (rail) { row.power <- GSEngine.GetPower(e); row.rail_type <- GSEngine.GetRailType(e); }
		return row;
	};
	local owned = {};
	local vehicles = GSVehicleList();
	for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) {
		if (GSVehicle.GetVehicleType(v) != type || !GSVehicle.IsPrimaryVehicle(v)) continue;
		local e = GSVehicle.GetEngineType(v);
		if (!(e in owned)) owned[e] <- [];
		owned[e].append(v);
	}
	local in_use = [];
	foreach (e, ids in owned) { local row = describe(e); row.vehicle_ids <- ids; row.buyable <- GSEngine.IsBuildable(e); in_use.append(row); }
	local buyable = [];
	local engines = GSEngineList(type);
	for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) if (GSEngine.IsBuildable(e) && !(rail && GSEngine.IsWagon(e))) buyable.append(describe(e));
	return { ok = true, payload = { company_id = company_id, in_use = in_use, buyable = buyable } };
}

/* Turns on the game's own autoreplace for one engine model. Each vehicle is swapped as it
 * passes through a depot and keeps its orders. Trains are not called in unless asked:
 * several turning round for a depot at once can block a single track. */
function D4_ReplaceEngine(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_type = "string", from_engine = "integer", to_engine = "integer", group_id = "integer", send_to_depot = "bool", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["from_engine", "to_engine"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local type = D4_ParseVehicleType(params);
	if (type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local rail = type == GSVehicle.VT_RAIL;
	local from = params.from_engine;
	local to = params.to_engine;
	if (from == to) return D4_TruckFail("same_engine", from.tostring());
	if (!GSEngine.IsBuildable(to) || GSEngine.GetVehicleType(to) != type || (rail && GSEngine.IsWagon(to))) return D4_TruckFail("engine_not_buildable", to.tostring());
	local group = GSGroup.GROUP_ALL;
	if (D4_Has(params, "group_id")) {
		group = params.group_id;
		if (!GSGroup.IsValidGroup(group) || GSGroup.GetVehicleType(group) != type) return D4_TruckFail("group_not_found", group.tostring());
	}
	local ids = [];
	local vehicles = GSVehicleList();
	for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) if (GSVehicle.GetVehicleType(v) == type && GSVehicle.IsPrimaryVehicle(v) && GSVehicle.GetEngineType(v) == from && (group == GSGroup.GROUP_ALL || GSVehicle.GetGroupID(v) == group)) ids.append(v);
	if (ids.len() == 0) return D4_TruckFail("no_vehicles_with_engine", from.tostring());
	if (rail) {
		foreach (v in ids) if (!GSEngine.HasPowerOnRail(to, GSRail.GetRailType(GSVehicle.GetLocation(v)))) return D4_TruckFail("engine_wrong_rail_type", v.tostring());
	} else {
		if (type == GSVehicle.VT_ROAD && GSEngine.GetRoadType(from) != GSEngine.GetRoadType(to)) return D4_TruckFail("engine_wrong_road_type", to.tostring());
		local cargoes = GSCargoList();
		foreach (v in ids) for (local c = cargoes.Begin(); !cargoes.IsEnd(); c = cargoes.Next()) if (GSVehicle.GetCapacity(v, c) > 0 && type != GSVehicle.VT_AIR && GSEngine.GetCargoType(to) != c && !GSEngine.CanRefitCargo(to, c)) return D4_TruckFail("engine_cannot_carry_cargo", v.tostring());
	}
	local cost = GSEngine.GetPrice(to) * ids.len();
	local result = { from_name = GSEngine.GetName(from), to_name = GSEngine.GetName(to), vehicle_ids = ids, cost = cost, sent = [], not_sent = [], replacing = false };
	if (request.dry_run) return { ok = true, payload = result };
	if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring());
	if (!GSGroup.SetAutoReplace(group, from, to)) return D4_TruckFail("autoreplace_refused", GSError.GetLastErrorString());
	result.replacing = true;
	if (!(D4_Has(params, "send_to_depot") ? params.send_to_depot : !rail)) return { ok = true, payload = result };
	foreach (v in ids) {
		if (GSOrder.IsGotoDepotOrder(v, GSOrder.ORDER_CURRENT) || GSVehicle.SendVehicleToDepotForServicing(v)) result.sent.append(v);
		else result.not_sent.append({ vehicle_id = v, reason = GSError.GetLastErrorString() });
	}
	return { ok = true, payload = result };
}

/* Calls in vehicles that are past their maximum age. In the depot the company's autorenew
 * replaces them with a new one of the same model; without autorenew they are only serviced. */
function D4_ServiceOldVehicles(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_type = "string", dry_run = "bool" });
	if (!request.ok) return request;
	local type = D4_ParseVehicleType(params);
	if (type == null) return D4_TruckFail("invalid_vehicle_type", "train, road, aircraft, or ship");
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local ids = [];
	local vehicles = GSVehicleList();
	for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) if (GSVehicle.GetVehicleType(v) == type && GSVehicle.IsPrimaryVehicle(v) && GSVehicle.GetAgeLeft(v) < 0) ids.append(v);
	local result = { vehicle_ids = ids, autorenew = GSCompany.GetAutoRenewStatus(company_id), sent = [], not_sent = [] };
	if (request.dry_run) return { ok = true, payload = result };
	foreach (v in ids) {
		if (GSVehicle.IsInDepot(v) || GSOrder.IsGotoDepotOrder(v, GSOrder.ORDER_CURRENT) || GSVehicle.SendVehicleToDepotForServicing(v)) result.sent.append(v);
		else result.not_sent.append({ vehicle_id = v, reason = GSError.GetLastErrorString() });
	}
	return { ok = true, payload = result };
}

/* Gives a train a fresh pair of orders, for example after its station was removed: full
 * load at the source, unload at the destination. Vehicles sharing the orders follow. */
function D4_SetTrainRoute(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", source_station_id = "integer", destination_station_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	foreach (key in ["source_station_id", "destination_station_id"]) if (!D4_Has(params, key)) return D4_TruckFail("missing_field", key);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local train = D4_OwnTrain(company_id, params);
	if (!train.ok) return train;
	local v = train.vehicle_id;
	if (params.source_station_id == params.destination_station_id) return D4_TruckFail("same_station", params.source_station_id.tostring());
	local stations = D4_CompanyTrainStations();
	local source = null;
	local destination = null;
	local cargo = null;
	local cargoes = GSCargoList();
	for (local c = cargoes.Begin(); !cargoes.IsEnd() && cargo == null; c = cargoes.Next()) {
		if (GSVehicle.GetCapacity(v, c) < 1) continue;
		local from = D4_PickTrainStation(stations, params.source_station_id, "source", c);
		if (!from.ok) continue;
		local to = D4_PickTrainStation(stations, params.destination_station_id, "destination", c);
		if (!to.ok) continue;
		cargo = c;
		source = from.station;
		destination = to.station;
	}
	if (cargo == null) return D4_TruckFail("route_does_not_carry_cargo", v.tostring());
	local reached = D4_RailReach(company_id, D4_StationStarts(source.tiles), D4_TileSet(destination.tiles));
	local connected = false;
	foreach (tile in destination.tiles) if (tile in reached) connected = true;
	if (!connected) return D4_TruckFail("stations_not_connected", "no route without a gap or a 90-degree turn");
	local load = GSVehicle.GetCargoLoad(v, cargo);
	local payload = { vehicle_id = v, name = GSVehicle.GetName(v), cargo_label = GSCargo.GetCargoLabel(cargo), source_station = GSBaseStation.GetName(source.station_id), destination_station = GSBaseStation.GetName(destination.station_id), vehicles = GSVehicleList_SharedOrders(v).Count(), changed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	local old = GSOrder.GetOrderCount(v);
	local non_stop = GSOrder.OF_NON_STOP_INTERMEDIATE;
	/* The new orders go in first, so a refusal leaves the old ones as they were. */
	if (!GSOrder.AppendOrder(v, source.tiles[0], GSOrder.OF_FULL_LOAD_ANY | non_stop)) return D4_TruckFail("append_order_failed", GSError.GetLastErrorString());
	if (!GSOrder.AppendOrder(v, destination.tiles[0], GSOrder.OF_UNLOAD | GSOrder.OF_NO_LOAD | non_stop)) {
		local reason = GSError.GetLastErrorString();
		GSOrder.RemoveOrder(v, old);
		return D4_TruckFail("append_order_failed", reason);
	}
	for (local i = 0; i < old; i++) if (!GSOrder.RemoveOrder(v, 0)) return D4_TruckFail("order_remove_failed", GSError.GetLastErrorString());
	GSOrder.SkipToOrder(v, load > 0 ? 1 : 0);
	payload.changed = true;
	return { ok = true, payload = payload };
}

/* Orders to call at each listed station in turn, both loading and unloading there. It suits a
 * loop line, where trains run on round the ring and do not turn back. */
function D4_SetTrainStops(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", station_ids = "array", dry_run = "bool" });
	if (!request.ok) return request;
	if (!D4_Has(params, "station_ids")) return D4_TruckFail("missing_field", "station_ids");
	if (params.station_ids.len() < 2 || params.station_ids.len() > D4_TRAIN_MAX_STOPS) return D4_TruckFail("invalid_station_ids", "2.." + D4_TRAIN_MAX_STOPS);
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local train = D4_OwnTrain(company_id, params);
	if (!train.ok) return train;
	local v = train.vehicle_id;
	local rail_type = GSRail.GetRailType(GSVehicle.GetLocation(v));
	local tiles = [];
	foreach (id in params.station_ids) {
		if (typeof id != "integer" || !GSStation.IsValidStation(id) || GSStation.GetOwner(id) != company_id) return D4_TruckFail("station_not_found", id == null ? "" : id.tostring());
		local stop = null;
		foreach (tile in D4_StationTilesOfType(id, GSStation.STATION_TRAIN)) if (stop == null && GSRail.TrainCanRunOnRail(rail_type, GSRail.GetRailType(tile))) stop = tile;
		if (stop == null) return D4_TruckFail("wrong_station_type", id.tostring());
		tiles.append(stop);
	}
	local payload = { vehicle_id = v, name = GSVehicle.GetName(v), stops = tiles.len(), changed = false };
	if (request.dry_run) return { ok = true, payload = payload };
	local old = GSOrder.GetOrderCount(v);
	/* The new orders go in first, so a refusal leaves the old ones as they were. */
	foreach (tile in tiles) if (!GSOrder.AppendOrder(v, tile, GSOrder.OF_NON_STOP_INTERMEDIATE)) {
		local reason = GSError.GetLastErrorString();
		while (GSOrder.GetOrderCount(v) > old) if (!GSOrder.RemoveOrder(v, old)) break;
		return D4_TruckFail("append_order_failed", reason);
	}
	for (local i = 0; i < old; i++) if (!GSOrder.RemoveOrder(v, 0)) return D4_TruckFail("order_remove_failed", GSError.GetLastErrorString());
	payload.changed = true;
	return { ok = true, payload = payload };
}

/* Sells a whole train. The first call sends it to a depot; once it has stopped there,
 * the next call sells it. */
function D4_SellTrain(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { vehicle_id = "integer", dry_run = "bool" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local train = D4_OwnTrain(company_id, params);
	if (!train.ok) return train;
	local v = train.vehicle_id;
	local payload = { vehicle_id = v, name = GSVehicle.GetName(v), value = GSVehicle.GetCurrentValue(v), state = "on_the_way", sold = false };
	if (request.dry_run) return { ok = true, payload = payload };
	if (!GSVehicle.IsStoppedInDepot(v)) {
		payload.state = "going_to_depot";
		if (GSVehicle.IsInDepot(v)) {
			if (!GSVehicle.StartStopVehicle(v)) return D4_TruckFail("stop_failed", GSError.GetLastErrorString());
			payload.state = "stopped_in_depot";
		} else if (!D4_HeadForDepot(v, true)) return D4_TruckFail("depot_not_found", GSError.GetLastErrorString());
		return { ok = true, payload = payload };
	}
	if (!GSVehicle.SellWagonChain(v, 0)) return D4_TruckFail("sell_failed", GSError.GetLastErrorString());
	payload.state = "sold";
	payload.sold = true;
	return { ok = true, payload = payload };
}

/* The rail type that ordinary trains can still use and that electric engines need. */
function D4_ElectricRailType() {
	local types = GSRailTypeList();
	local all = [];
	for (local t = types.Begin(); !types.IsEnd(); t = types.Next()) all.append(t);
	foreach (electric in all) foreach (plain in all) {
		if (electric != plain && GSRail.IsRailTypeAvailable(electric) && GSRail.TrainHasPowerOnRail(plain, electric) && !GSRail.TrainHasPowerOnRail(electric, plain)) return electric;
	}
	return null;
}

/* Puts wires over all of the company's rail, strip by strip. Trains may keep running meanwhile. */
function D4_ElectrifyRail(company_id, params) {
	local request = D4_ParseRailRequest(company_id, params, { dry_run = "bool" });
	if (!request.ok) return request;
	local mode = GSCompanyMode(company_id);
	if (!GSCompanyMode.IsValid()) return D4_TruckFail("invalid_company", company_id.tostring());
	local target = D4_ElectricRailType();
	if (target == null) return D4_TruckFail("electric_rail_unavailable", "");
	local last_x = GSMap.GetMapSizeX() - 2;
	local last_y = GSMap.GetMapSizeY() - 2;
	local payload = { rail_type = GSRail.GetName(target), cost = 0, strips = 0, failed = [], converted = !request.dry_run };
	for (local y = 1; y <= last_y; y += 16) {
		local start = GSMap.GetTileIndex(1, y);
		local end = GSMap.GetTileIndex(last_x, y + 15 > last_y ? last_y : y + 15);
		local cost = 0;
		{
			local test = GSTestMode();
			local account = GSAccounting();
			/* A strip with nothing left to convert is refused, which is not a failure. */
			if (!GSRail.ConvertRailType(start, end, target)) continue;
			cost = account.GetCosts();
		}
		payload.strips++;
		if (!request.dry_run) {
			if (!D4_EnsureCompanyFunds(company_id, cost)) return D4_TruckFail("insufficient_funds", cost.tostring(), payload);
			local account = GSAccounting();
			if (!GSRail.ConvertRailType(start, end, target)) { payload.failed.append({ y = y, reason = GSError.GetLastErrorString() }); continue; }
			cost = account.GetCosts();
		}
		payload.cost += cost;
	}
	return { ok = true, payload = payload };
}
