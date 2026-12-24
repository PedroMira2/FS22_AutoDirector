-- =============================================================================
-- FS22_AutoDirector - AutopilotService.lua (v1.5)
-- Realistic "Caseiro Autônomo" (Autonomous Farm Caretaker):
--   - Always operates in REALISTIC mode (real FS22 NPCs visually driving real
--     farm tractors, combines, headers, and trailers — no invisible fake timers).
--   - Buys missing essential fleet items (including combine + matching cutter)
--     only when the player explicitly clicks "Comprar Máquinas Faltantes".
--   - Continuously assigns real NPC orders to idle fields (preferring in-season
--     crops or harvesting existing crops) and auto-resumes orders once a
--     busy/newly-spawned machine becomes free.
-- =============================================================================

ADAutopilotService = {}

-- Categories in FS22 StoreManager mapped to farm roles
local ROLE_STORE_CATEGORIES = {
    { role = "TRACTOR",   categories = { "TRACTORSM", "TRACTORSS", "TRACTORSL" } },
    { role = "SOIL_PREP", categories = { "CULTIVATORS", "PLOWS" } },
    { role = "PLANT",     categories = { "SEEDERS", "PLANTERS" } },
    { role = "FERTILIZE", categories = { "FERTILIZERSPREADERS", "SPRAYERS" } },
    { role = "HARVEST",   categories = { "HARVESTERS" } },
    { role = "CUTTER",    categories = { "CUTTERS" } },
    { role = "TRAILER",   categories = { "TRAILERS" } },
}

-- Map Caseiro strategy to harvest destination cleanly:
--   1 (BALANCED) -> Store in Farm Silo
--   2 (PROFIT)   -> Hold in Silo & Sell at Peak Price
--   3 (EXPAND)   -> Sell Immediately & Auto-Expand Land
function ADAutopilotService.getSellStrategyForGoal(goal)
    if goal == ADConstants.CASEIRO_GOAL.EXPAND then
        return ADConstants.SELL.SELL_NOW
    elseif goal == ADConstants.CASEIRO_GOAL.PROFIT then
        return ADConstants.SELL.SELL_BEST_MONTH
    end
    return ADConstants.SELL.STORE_ONLY
end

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

-- Check if farm already owns at least one cutter/header.
function ADAutopilotService.hasAnyCutter(farmId)
    if g_currentMission == nil or g_currentMission.vehicles == nil then
        return false
    end
    for _, v in pairs(g_currentMission.vehicles) do
        if v ~= nil and v.getOwnerFarmId ~= nil and v:getOwnerFarmId() == farmId
            and v.spec_cutter ~= nil
        then
            return true
        end
    end
    return false
end

-- Pick a crop that can be planted right now in the current season (fallback to first crop).
function ADAutopilotService.pickPlantableCrop(crops, offsetIdx)
    if crops == nil or #crops == 0 then
        return "WHEAT"
    end
    local plantable = {}
    for _, c in ipairs(crops) do
        if ADFieldJobService.canCropBePlantedNow(c.name) then
            table.insert(plantable, c.name)
        end
    end
    local pool = #plantable > 0 and plantable or {}
    if #pool == 0 then
        for _, c in ipairs(crops) do
            table.insert(pool, c.name)
        end
    end
    local idx = (((offsetIdx or 1) - 1) % #pool) + 1
    return pool[idx] or "WHEAT"
end

-- Purchase & spawn a single store item at the map shop spawn area.
function ADAutopilotService.buyStoreItem(storeItem, farmId, spawnOffsetIndex, availableBudget)
    if g_server == nil or storeItem == nil or VehicleLoadingUtil == nil or VehicleLoadingUtil.loadVehicle == nil then
        return false, "api_unavailable", 0
    end
    local price = storeItem.price or 0
    local budget = availableBudget ~= nil and availableBudget or ADUtils.getFarmMoney(farmId)
    if budget < price then
        return false, "no_money", 0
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
            function(_, vehicle, loadingState)
                local okLoad = (vehicle ~= nil) and (VehicleLoadingUtil.VEHICLE_LOAD_OK == nil or loadingState == VehicleLoadingUtil.VEHICLE_LOAD_OK)
                if okLoad then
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
        return true, tostring(storeItem.name or "Vehicle"), price
    end
    return false, "spawn_failed", 0
end

-- Buy missing essential machines (tractor, cultivator, sower, spreader, combine, cutter, trailer)
-- and starter land if needed, while keeping 100% REALISTIC NPC mode (no invisible fake timers).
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
    local goal = s.caseiroGoal or ADConstants.CASEIRO_GOAL.BALANCED
    s.caseiroEnabled = true
    s.logisticsMode = ADConstants.MODE.REALISTIC
    s.allowContractor = false
    s.autoRent = false
    s.doubleFertilize = true
    s.autoWeed = true
    s.autoLime = true
    s.autoMaintenance = true
    s.autoAnimals = true
    s.autoSellProductions = true
    s.cropRotation = true
    s.showHud = true
    s.autoExpand = (goal == ADConstants.CASEIRO_GOAL.EXPAND)

    -- 1. Buy a starter field if farm owns none
    local fields = ADFieldJobService.getFarmFields(farmId)
    if #fields == 0 then
        local okBuy, flId, flPrice = ADAutomationService.buyCheapestFieldIfAffordable(farmId, 0)
        if okBuy then
            summary.boughtField = true
            manager:addAudit(actorName, string.format("Caseiro: comprou terra #%d (-%d)", flId or 0, math.floor(flPrice or 0)))
            fields = ADFieldJobService.getFarmFields(farmId)
        end
    end

    -- 2. Buy missing essential fleet items (including cutter/header for combines!) within farm cash budget
    local fleet = ADFieldJobService.getFleetSummary(farmId, {})
    local hasTractor = ADAutopilotService.hasAnyTractor(farmId)
    local hasCutter = ADAutopilotService.hasAnyCutter(farmId)
    local remainingCash = ADUtils.getFarmMoney(farmId)
    local spawnIdx = 0

    for _, spec in ipairs(ROLE_STORE_CATEGORIES) do
        local needsItem = false
        if spec.role == "TRACTOR" then
            needsItem = not hasTractor
        elseif spec.role == "CUTTER" then
            needsItem = not hasCutter
        else
            local info = fleet[spec.role]
            needsItem = (info == nil or (info.total or 0) == 0)
        end
        if needsItem then
            local storeItem = ADAutopilotService.findCheapestStoreItem(spec.categories)
            if storeItem ~= nil then
                local ok, _, spent = ADAutopilotService.buyStoreItem(storeItem, farmId, spawnIdx, remainingCash)
                if ok then
                    remainingCash = math.max(0, remainingCash - (spent or 0))
                    summary.boughtMachines = summary.boughtMachines + 1
                    spawnIdx = spawnIdx + 1
                    if spec.role == "TRACTOR" then hasTractor = true end
                    if spec.role == "CUTTER" then hasCutter = true end
                end
            end
        end
    end

    -- 3. Immediately assign owned fields via realistic caretaker tick
    summary.createdOrders = ADAutopilotService.runCaretakerTick(manager, farmId) or 0

    local msg = string.format("Caseiro (Realista): +%d máq. | %d ordem(ns)%s",
        summary.boughtMachines,
        summary.createdOrders,
        summary.boughtField and " | +1 terra" or ""
    )
    manager:addAudit(actorName or "Player", msg)
    manager:addAlert(msg, 3)
    manager:broadcastFullSync()
    return summary
end

-- Periodic caretaker ("Caseiro") brain:
--   1. Auto-resumes orders waiting in ERROR when a compatible machine is now free
--   2. Assigns realistic FULL_CYCLE auto-repeat orders to every idle owned field
--      (harvesting existing crops first or planting in-season crops).
function ADAutopilotService.runCaretakerTick(manager, farmId)
    if g_server == nil or manager == nil then
        return 0
    end
    local s = manager:getFarmSettings(farmId)
    if not s.caseiroEnabled then
        return 0
    end

    local busy = manager:getBusyVehicleIds()
    local resumed = 0

    -- 1. Auto-resume orders that paused in ERROR waiting for a machine/trailer once one is free
    for _, order in pairs(manager.orders) do
        if order.farmId == farmId and order.state == ADConstants.STATE.ERROR then
            local noMoneyText = ADUtils.getText("ad_msg_no_money")
            if order.lastNote == noMoneyText and ADUtils.getFarmMoney(farmId) < 2000 then
                -- Don't spam-resume while farm is still broke
            else
                local resumeState = (order.prevState ~= nil and order.prevState ~= ADConstants.STATE.ERROR and order.prevState ~= ADConstants.STATE.PAUSED)
                    and order.prevState or ADConstants.STATE.QUEUED
                local role = manager:roleForState(resumeState)
                if resumeState == ADConstants.STATE.LOGISTICS_DELIVER then
                    role = "TRAILER"
                elseif resumeState == ADConstants.STATE.RESUPPLY_SEED then
                    role = "PLANT"
                elseif resumeState == ADConstants.STATE.RESUPPLY_FERT then
                    role = "FERTILIZE"
                end
                local canResume = (role == nil)
                if role ~= nil then
                    local field = ADFieldJobService.getFieldById(order.fieldId)
                    local fx, fz = nil, nil
                    if field ~= nil then
                        fx, fz = ADFieldJobService.getFieldCenter(field)
                    end
                    local match = ADFieldJobService.findBestEquipmentForRole(farmId, role, order.cropName, busy, fx, fz, false)
                    if match ~= nil and not match.missingHeader then
                        canResume = true
                    end
                end
                if canResume then
                    order.state = resumeState
                    order.lastNote = ""
                    order.retryCount = 0
                    order.stageTimerMs = 0
                    order.needsDispatch = (manager:roleForState(resumeState) ~= nil)
                    resumed = resumed + 1
                    manager.dirty = true
                end
            end
        end
    end

    -- 2. Assign every owned field without an active order
    local goal = s.caseiroGoal or ADConstants.CASEIRO_GOAL.BALANCED
    local sellMode = ADAutopilotService.getSellStrategyForGoal(goal)
    local fields = ADFieldJobService.getFarmFields(farmId)
    local crops = ADUtils.getAvailableCrops()

    local nonCombineCrops = {
        GRASS = true,
        MEADOW = true,
        POPLAR = true,
        OILSEEDRADISH = true,
        GRAPE = true,
        OLIVE = true,
    }

    local assigned = 0
    for i, f in ipairs(fields) do
        if not manager:hasActiveOrderOnField(farmId, f.fieldId) then
            local cropName = nil
            local skipField = false
            if f.status ~= nil and f.status.hasCrop and f.status.cropName ~= nil then
                cropName = string.upper(f.status.cropName)
                if nonCombineCrops[cropName] then
                    skipField = true
                end
            else
                cropName = ADAutopilotService.pickPlantableCrop(crops, i)
            end
            if not skipField then
                local order = manager:createOrder(farmId, f.fieldId, cropName, ADConstants.CYCLE.FULL_CYCLE, sellMode, "AUTO", true, "Caseiro")
                if order ~= nil then
                    assigned = assigned + 1
                end
            end
        end
    end

    if assigned > 0 then
        manager:addAlert(string.format("Caseiro assumiu %d campo(s)", assigned), 3)
    elseif resumed > 0 then
        manager:addAlert(string.format("Caseiro retomou %d ordem(ns)", resumed), 3)
    end
    return assigned
end
