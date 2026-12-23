-- =============================================================================
-- FS22_AutoDirector - AutopilotService.lua (v1.4)
-- "Caseiro Autônomo" & One-Click Complete Farm Builder:
--   1. Buys an initial field if the farm owns none
--   2. Scans g_storeManager for missing tractors & implements and buys them
--      via VehicleLoadingUtil.loadVehicle (with safe auto-rent fallback)
--   3. Enables full-automation settings (2x fert, weed, lime, maintenance,
--      animals/greenhouses, factory auto-sell, crop rotation)
--   4. Launches FULL_CYCLE auto-repeat orders for every owned field
--   5. Continuously runs as the farm's autonomous caretaker ("Caseiro")
-- =============================================================================

ADAutopilotService = {}

-- Categories in FS22 StoreManager mapped to farm roles
local ROLE_STORE_CATEGORIES = {
    { role = "TRACTOR",   categories = { "TRACTORSM", "TRACTORSS", "TRACTORSL" } },
    { role = "SOIL_PREP", categories = { "CULTIVATORS", "PLOWS" } },
    { role = "PLANT",     categories = { "SEEDERS", "PLANTERS" } },
    { role = "FERTILIZE", categories = { "FERTILIZERSPREADERS", "SPRAYERS" } },
    { role = "HARVEST",   categories = { "HARVESTERS" } },
    { role = "TRAILER",   categories = { "TRAILERS" } },
}

-- Find cheapest compatible store item across candidate category names.
function ADAutopilotService.findCheapestStoreItem(categories)
    if g_storeManager == nil or g_storeManager.getItems == nil then
        return nil
    end
    local items = g_storeManager:getItems()
    if items == nil then
        return nil
    end
    local catLookup = {}
    for _, c in ipairs(categories) do
        catLookup[string.upper(c)] = true
    end

    local best = nil
    for _, item in pairs(items) do
        if item ~= nil
            and item.showInStore ~= false
            and item.categoryName ~= nil
            and catLookup[string.upper(item.categoryName)]
            and item.xmlFilename ~= nil
            and item.price ~= nil
            and item.price > 0
            and (item.species == "vehicle" or (StoreItemUtil ~= nil and StoreItemUtil.getIsVehicle ~= nil and StoreItemUtil.getIsVehicle(item)))
        then
            if best == nil or item.price < best.price then
                best = item
            end
        end
    end
    return best
end

-- Check if farm already owns at least one drivable tractor.
function ADAutopilotService.hasAnyTractor(farmId)
    if g_currentMission == nil or g_currentMission.vehicles == nil then
        return false
    end
    for _, v in pairs(g_currentMission.vehicles) do
        if v ~= nil and v.getOwnerFarmId ~= nil and v:getOwnerFarmId() == farmId
            and v.spec_drivable ~= nil and v.spec_aiJobVehicle ~= nil and v.spec_combine == nil
        then
            return true
        end
    end
    return false
end

-- Purchase & spawn a single store item at the map shop spawn area.
function ADAutopilotService.buyStoreItem(storeItem, farmId, spawnOffsetIndex)
    if g_server == nil or storeItem == nil or VehicleLoadingUtil == nil or VehicleLoadingUtil.loadVehicle == nil then
        return false, "api_unavailable"
    end
    local price = storeItem.price or 0
    if ADUtils.getFarmMoney(farmId) < price then
        return false, "no_money"
    end

    local sx, sz = ADFleetService.getShopPosition()
    local col = (spawnOffsetIndex or 0) % 4
    local row = math.floor((spawnOffsetIndex or 0) / 4)
    local px = sx + (col - 1.5) * 6.5
    local pz = sz + row * 12.0
    local py = 0
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        local okH, h = pcall(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, px, 0, pz)
        if okH and h ~= nil then
            py = h + 0.5
        end
    end

    local location = {
        x = px,
        y = py,
        z = pz,
        yRot = 0,
    }

    local propState = (Vehicle ~= nil and Vehicle.PROPERTY_STATE_OWNED) or 1
    local ok = pcall(function()
        VehicleLoadingUtil.loadVehicle(
            storeItem.xmlFilename,
            location,
            true,
            0,
            propState,
            farmId,
            nil,
            nil,
            function(_, loadingState)
                local okLoad = (VehicleLoadingUtil.VEHICLE_LOAD_OK == nil or loadingState == VehicleLoadingUtil.VEHICLE_LOAD_OK)
                if okLoad then
                    -- Deduct money ONLY after successful spawn so player never loses cash on failure
                    local mt = (MoneyType ~= nil and (MoneyType.NEW_VEHICLES_COST or MoneyType.SHOP_PROPERTY_BUY or MoneyType.OTHER)) or nil
                    pcall(function()
                        g_currentMission:addMoney(-price, farmId, mt, true, true)
                    end)
                    ADUtils.log("AutoPilot bought & spawned: %s (-%d) for farm %d", tostring(storeItem.name or storeItem.xmlFilename), math.floor(price), farmId)
                else
                    ADUtils.warn("AutoPilot spawn failed (state=%s) for %s; no money charged.", tostring(loadingState), tostring(storeItem.xmlFilename))
                end
            end,
            nil
        )
    end)

    if ok then
        return true, tostring(storeItem.name or "Vehicle")
    end
    return false, "spawn_failed"
end

-- Build a complete autonomous farm in one click!
-- Returns summary table: { boughtField, boughtMachines, createdOrders, fallbackEnabled }
function ADAutopilotService.buildCompleteFarm(manager, farmId, actorName)
    local summary = {
        boughtField = false,
        boughtMachines = 0,
        createdOrders = 0,
        fallbackEnabled = false,
    }
    if g_server == nil or manager == nil then
        return summary
    end

    local s = manager:getFarmSettings(farmId)
    -- 1. Enable smart full-automation profile
    local goal = s.caseiroGoal or ADConstants.CASEIRO_GOAL.BALANCED
    s.caseiroEnabled = true
    s.doubleFertilize = true
    s.autoWeed = true
    s.autoLime = true
    s.autoMaintenance = true
    s.autoAnimals = true
    s.autoSellProductions = true
    s.cropRotation = true
    s.autoRent = true
    s.allowContractor = true
    s.showHud = true
    if goal == ADConstants.CASEIRO_GOAL.EXPAND then
        s.autoExpand = true
    end
    summary.fallbackEnabled = true

    -- 2. Buy a starter field if farm owns none
    local fields = ADFieldJobService.getFarmFields(farmId)
    if #fields == 0 then
        local okBuy, flId, flPrice = ADAutomationService.buyCheapestFieldIfAffordable(farmId, 0)
        if okBuy then
            summary.boughtField = true
            manager:addAudit(actorName, string.format("Auto: comprou terra #%d (-%d)", flId or 0, math.floor(flPrice or 0)))
            fields = ADFieldJobService.getFarmFields(farmId)
        end
    end

    -- 3. Buy missing essential fleet items (cheapest compatible in store)
    local fleet = ADFieldJobService.getFleetSummary(farmId, {})
    local hasTractor = ADAutopilotService.hasAnyTractor(farmId)
    local spawnIdx = 0

    for _, spec in ipairs(ROLE_STORE_CATEGORIES) do
        local needsItem = false
        if spec.role == "TRACTOR" then
            needsItem = not hasTractor
        else
            local info = fleet[spec.role]
            needsItem = (info == nil or (info.total or 0) == 0)
        end
        if needsItem then
            local storeItem = ADAutopilotService.findCheapestStoreItem(spec.categories)
            if storeItem ~= nil then
                local ok = ADAutopilotService.buyStoreItem(storeItem, farmId, spawnIdx)
                if ok then
                    summary.boughtMachines = summary.boughtMachines + 1
                    spawnIdx = spawnIdx + 1
                    if spec.role == "TRACTOR" then
                        hasTractor = true
                    end
                end
            end
        end
    end

    -- 4. Launch FULL_CYCLE auto-repeat orders for every owned field without an order
    local sellMode = (goal == ADConstants.CASEIRO_GOAL.EXPAND) and ADConstants.SELL.SELL_NOW or ADConstants.SELL.SELL_BEST_MONTH
    local crops = ADUtils.getAvailableCrops()
    for i, f in ipairs(fields) do
        if not manager:hasActiveOrderOnField(farmId, f.fieldId) then
            local crop = crops[((i - 1) % #crops) + 1]
            local cropName = (crop ~= nil and crop.name) or "WHEAT"
            local order = manager:createOrder(farmId, f.fieldId, cropName, ADConstants.CYCLE.FULL_CYCLE, sellMode, "AUTO", true, "Caseiro")
            if order ~= nil then
                summary.createdOrders = summary.createdOrders + 1
            end
        end
    end

    local msg = string.format("Caseiro: %d máq. | %d ordem(ns)%s",
        summary.boughtMachines,
        summary.createdOrders,
        summary.boughtField and " | +1 terra" or ""
    )
    manager:addAudit(actorName or "Player", msg)
    manager:addAlert(msg, 3)
    manager:broadcastFullSync()
    return summary
end

-- Periodic caretaker ("Caseiro") brain: keeps every owned field busy,
-- rotates crops, cares for animals/factories, and expands when configured.
function ADAutopilotService.runCaretakerTick(manager, farmId)
    if g_server == nil or manager == nil then
        return
    end
    local s = manager:getFarmSettings(farmId)
    if not s.caseiroEnabled then
        return
    end

    local goal = s.caseiroGoal or ADConstants.CASEIRO_GOAL.BALANCED
    local sellMode = (goal == ADConstants.CASEIRO_GOAL.EXPAND) and ADConstants.SELL.SELL_NOW or ADConstants.SELL.SELL_BEST_MONTH
    local fields = ADFieldJobService.getFarmFields(farmId)
    local crops = ADUtils.getAvailableCrops()

    local assigned = 0
    for i, f in ipairs(fields) do
        if not manager:hasActiveOrderOnField(farmId, f.fieldId) then
            local crop = crops[((i - 1) % #crops) + 1]
            local cropName = (crop ~= nil and crop.name) or "WHEAT"
            if f.status ~= nil and f.status.hasCrop and f.status.cropName ~= nil then
                cropName = string.upper(f.status.cropName)
            end
            local order = manager:createOrder(farmId, f.fieldId, cropName, ADConstants.CYCLE.FULL_CYCLE, sellMode, "AUTO", true, "Caseiro")
            if order ~= nil then
                assigned = assigned + 1
            end
        end
    end

    if assigned > 0 then
        manager:addAlert(string.format("Caseiro assumiu %d campo(s)", assigned), 3)
    end
end
