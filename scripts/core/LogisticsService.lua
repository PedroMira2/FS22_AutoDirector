-- =============================================================================
-- FS22_AutoDirector - LogisticsService.lua
-- Silo-first supply sourcing, zero-waste tank-matched shop auto-purchase,
-- solid/liquid fertilizer auto-detection, best-price selling station scanner,
-- and native AIJobDeliver / AIJobLoadAndDeliver launcher.
-- =============================================================================

ADLogisticsService = {}

-- Returns total fill level available across all farm-owned storages for fillType.
function ADLogisticsService.getFarmStorageAmount(farmId, fillTypeName)
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
    if fillTypeIdx == nil or g_currentMission == nil or g_currentMission.storageSystem == nil then
        return 0
    end
    local storages = g_currentMission.storageSystem.storages
    if storages == nil then
        return 0
    end
    local total = 0
    for _, storage in pairs(storages) do
        if storage ~= nil and storage.getOwnerFarmId ~= nil then
            local owner = storage:getOwnerFarmId()
            if owner == farmId and storage.getFillLevel ~= nil then
                local ok, level = pcall(storage.getFillLevel, storage, fillTypeIdx)
                if ok and level ~= nil and level > 0 then
                    total = total + level
                end
            end
        end
    end
    return total
end

-- Pulls up to `requestedLiters` from farm-owned storages. Returns amount pulled.
function ADLogisticsService.takeFromFarmStorage(farmId, fillTypeName, requestedLiters)
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
    if fillTypeIdx == nil or requestedLiters <= 0 or g_server == nil then
        return 0
    end
    if g_currentMission == nil or g_currentMission.storageSystem == nil then
        return 0
    end
    local storages = g_currentMission.storageSystem.storages
    if storages == nil then
        return 0
    end

    local remaining = requestedLiters
    for _, storage in pairs(storages) do
        if remaining <= 0 then
            break
        end
        if storage ~= nil and storage.getOwnerFarmId ~= nil and storage:getOwnerFarmId() == farmId then
            local ok, available = pcall(storage.getFillLevel, storage, fillTypeIdx)
            if ok and available ~= nil and available > 0 then
                local take = math.min(available, remaining)
                local okSet = pcall(storage.setFillLevel, storage, available - take, fillTypeIdx)
                if okSet then
                    remaining = remaining - take
                end
            end
        end
    end
    return requestedLiters - remaining
end

-- Stores up to `liters` into a farm-owned storage. Returns amount actually stored.
function ADLogisticsService.addToFarmStorage(farmId, fillTypeName, liters)
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
    if fillTypeIdx == nil or liters <= 0 or g_server == nil then
        return 0
    end
    if g_currentMission == nil or g_currentMission.storageSystem == nil then
        return 0
    end
    local storages = g_currentMission.storageSystem.storages
    if storages == nil then
        return 0
    end

    local remaining = liters
    for _, storage in pairs(storages) do
        if remaining <= 0 then
            break
        end
        if storage ~= nil and storage.getOwnerFarmId ~= nil and storage:getOwnerFarmId() == farmId then
            local okAllowed, allowed = pcall(function()
                if storage.getIsFillTypeSupported ~= nil then
                    return storage:getIsFillTypeSupported(fillTypeIdx)
                end
                return true
            end)
            if okAllowed and allowed then
                local okLvl, cur = pcall(storage.getFillLevel, storage, fillTypeIdx)
                local okFree, freeCap = pcall(function()
                    if storage.getFreeCapacity ~= nil then
                        return storage:getFreeCapacity(fillTypeIdx)
                    end
                    return math.max(0, (storage.capacity or 0) - (cur or 0))
                end)
                if okLvl and okFree and freeCap ~= nil and freeCap > 0 then
                    local put = math.min(freeCap, remaining)
                    local okSet = pcall(storage.setFillLevel, storage, (cur or 0) + put, fillTypeIdx)
                    if okSet then
                        remaining = remaining - put
                    end
                end
            end
        end
    end
    return liters - remaining
end

-- Zero-waste supply acquisition:
-- If `vehicle` is present, matches the exact compatible fillType (e.g. SOLID vs LIQUID fert)
-- and ONLY pulls/purchases what actually fits inside the implement tank!
-- Returns: ok, pulledFromSilo, boughtFromShop, totalCost, reason, usedFillTypeName
function ADLogisticsService.acquireAndLoadSupply(farmId, fillTypeCandidates, targetLiters, vehicle, freightPct)
    if g_server == nil then
        return false, 0, 0, 0, "not_server", nil
    end

    local candidates = type(fillTypeCandidates) == "table" and fillTypeCandidates or { fillTypeCandidates }
    local chosenName = candidates[1]
    local impl, unitIndex, matchedName, matchedIdx, curLevel, cap = nil, nil, nil, nil, 0, 0
    local actualNeeded = targetLiters

    if vehicle ~= nil then
        impl, unitIndex, matchedName, matchedIdx, curLevel, cap =
            ADFieldJobService.findFillableImplementAny(vehicle, candidates)
        if impl == nil or unitIndex == nil or cap <= 0 then
            return false, 0, 0, 0, "no_compatible_tank", chosenName
        end
        chosenName = matchedName
        local freeSpace = math.max(0, cap - curLevel)
        -- Only buy/pull up to what fits in the tank (preventing phantom overflow waste!)
        actualNeeded = math.min(targetLiters, freeSpace)
        if actualNeeded <= 1 then
            return true, 0, 0, 0, nil, chosenName
        end
    end

    local pulled = ADLogisticsService.takeFromFarmStorage(farmId, chosenName, actualNeeded)
    local deficit = math.max(0, actualNeeded - pulled)
    local bought = 0
    local totalCost = 0

    if deficit > 0 then
        local unitPrice = ADUtils.getSupplyUnitPrice(chosenName)
        local rawCost = deficit * unitPrice
        local freightCost = rawCost * ((freightPct or 0) / 100.0)
        local estTotal = rawCost + freightCost

        local availableMoney = ADUtils.getFarmMoney(farmId)
        if availableMoney < estTotal then
            if pulled > 0 then
                ADLogisticsService.addToFarmStorage(farmId, chosenName, pulled)
            end
            return false, 0, 0, estTotal, "no_money", chosenName
        end

        local moneyKey = (string.upper(chosenName) == "SEEDS") and "SEED" or "FERTILIZER"
        ADUtils.addMoney(-estTotal, farmId, moneyKey)
        bought = deficit
        totalCost = estTotal
    end

    if impl ~= nil and unitIndex ~= nil and matchedIdx ~= nil and (pulled + bought) > 0 then
        local okAdd, added = pcall(function()
            return impl:addFillUnitFillLevel(
                farmId,
                unitIndex,
                pulled + bought,
                matchedIdx,
                ToolType ~= nil and ToolType.UNDEFINED or 0,
                nil
            )
        end)
        if not okAdd then
            ADUtils.warn("acquireAndLoadSupply failed to load %s into %s: %s",
                tostring(chosenName), ADFieldJobService.getVehicleDisplayName(impl), tostring(added))
        end
    end

    return true, pulled, bought, totalCost, nil, chosenName
end

-- Check and automatically top up an active sower or sprayer if tank drops below threshold.
function ADLogisticsService.checkAndTopUpVehicle(farmId, vehicle, fillTypeCandidates, freightPct)
    if g_server == nil or vehicle == nil then
        return true, 0, nil
    end
    local impl, unitIndex, matchedName, _, cur, cap =
        ADFieldJobService.findFillableImplementAny(vehicle, fillTypeCandidates)
    if impl == nil or unitIndex == nil or cap <= 0 then
        return true, 0, nil
    end
    if (cur / cap) > ADConstants.MID_JOB_REFILL_THRESHOLD then
        return true, 0, nil
    end
    local topUpAmount = math.max(0, cap - cur)
    local ok, _, _, cost, reason = ADLogisticsService.acquireAndLoadSupply(
        farmId, { matchedName }, topUpAmount, vehicle, freightPct
    )
    return ok, cost, reason
end

-- Load grain into a farm trailer and return actual liters loaded.
function ADLogisticsService.loadTrailer(farmId, vehicle, fillTypeName, liters)
    if g_server == nil or vehicle == nil or liters <= 0 then
        return 0
    end
    local impl, unitIndex, _, ftIdx, cur, cap =
        ADFieldJobService.findFillableImplementAny(vehicle, { fillTypeName })
    if impl == nil or unitIndex == nil or ftIdx == nil or cap <= 0 then
        return 0
    end
    local addAmt = math.min(math.max(0, cap - cur), liters)
    if addAmt <= 0 then
        return 0
    end
    local ok = pcall(function()
        impl:addFillUnitFillLevel(
            farmId,
            unitIndex,
            addAmt,
            ftIdx,
            ToolType ~= nil and ToolType.UNDEFINED or 0,
            nil
        )
    end)
    return ok and addAmt or 0
end

-- Empty remaining grain from a trailer (used on fallback completion).
function ADLogisticsService.drainTrailer(farmId, vehicle, fillTypeName)
    if g_server == nil or vehicle == nil then
        return 0
    end
    local impl, unitIndex, _, ftIdx, cur, _ =
        ADFieldJobService.findFillableImplementAny(vehicle, { fillTypeName })
    if impl == nil or unitIndex == nil or ftIdx == nil or cur <= 0 then
        return 0
    end
    local ok = pcall(function()
        impl:addFillUnitFillLevel(
            farmId,
            unitIndex,
            -cur,
            ftIdx,
            ToolType ~= nil and ToolType.UNDEFINED or 0,
            nil
        )
    end)
    return ok and cur or 0
end

-- Find a farm-owned unloading station (silo/barn) accepting fillTypeName.
function ADLogisticsService.findFarmUnloadingStation(farmId, fillTypeName)
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
    if fillTypeIdx == nil or g_currentMission == nil then
        return nil
    end

    local function stationAccepts(station, requireAI)
        if station == nil then
            return false
        end
        if requireAI and station.getIsFillTypeAISupported ~= nil then
            local okAI, aiOk = pcall(station.getIsFillTypeAISupported, station, fillTypeIdx)
            if okAI then
                return aiOk == true
            end
        end
        if station.getIsFillTypeSupported ~= nil then
            local ok, sup = pcall(station.getIsFillTypeSupported, station, fillTypeIdx)
            if ok and sup then return true end
        end
        if station.getIsFillTypeAllowed ~= nil then
            local ok, allow = pcall(station.getIsFillTypeAllowed, station, fillTypeIdx)
            if ok and allow then return true end
        end
        return false
    end

    local fallbackStation = nil

    local placeables = (g_currentMission.placeableSystem ~= nil and g_currentMission.placeableSystem.placeables)
        or g_currentMission.placeables
    if placeables ~= nil then
        for _, placeable in pairs(placeables) do
            if placeable ~= nil and placeable.getOwnerFarmId ~= nil and placeable:getOwnerFarmId() == farmId then
                local station = placeable.spec_silo ~= nil and placeable.spec_silo.unloadingStation or nil
                if stationAccepts(station, true) then
                    return station
                elseif fallbackStation == nil and stationAccepts(station, false) then
                    fallbackStation = station
                end
            end
        end
    end

    local storageStations = nil
    if g_currentMission.storageSystem ~= nil then
        if g_currentMission.storageSystem.getUnloadingStations ~= nil then
            local okS, list = pcall(g_currentMission.storageSystem.getUnloadingStations, g_currentMission.storageSystem)
            if okS and list ~= nil then
                storageStations = list
            end
        end
        storageStations = storageStations or g_currentMission.storageSystem.unloadingStations
    end
    if storageStations ~= nil then
        for _, station in pairs(storageStations) do
            if station ~= nil and station.getOwnerFarmId ~= nil and station:getOwnerFarmId() == farmId then
                if stationAccepts(station, true) then
                    return station
                elseif fallbackStation == nil and stationAccepts(station, false) then
                    fallbackStation = station
                end
            end
        end
    end
    return fallbackStation
end

-- Find the SellingStation offering the highest effective price for fillTypeName.
-- Returns table: { station, name, pricePerLiter, fillTypeIndex }
function ADLogisticsService.findBestSellingStation(fillTypeName)
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
    if fillTypeIdx == nil then
        return nil
    end

    local bestAI = nil
    local bestAny = nil
    local placeables = nil
    if g_currentMission ~= nil and g_currentMission.placeableSystem ~= nil then
        placeables = g_currentMission.placeableSystem.placeables
    elseif g_currentMission ~= nil then
        placeables = g_currentMission.placeables
    end

    if placeables ~= nil then
        for _, placeable in pairs(placeables) do
            local station = placeable ~= nil and placeable.spec_sellingStation ~= nil
                and placeable.spec_sellingStation.sellingStation or nil
            if station == nil and placeable ~= nil and placeable.spec_sellingStation ~= nil then
                station = placeable.spec_sellingStation
            end
            if station ~= nil and station.getIsFillTypeAllowed ~= nil and station.getEffectiveFillTypePrice ~= nil then
                local okAllow, allowed = pcall(station.getIsFillTypeAllowed, station, fillTypeIdx)
                if okAllow and allowed then
                    local okPrice, price = pcall(station.getEffectiveFillTypePrice, station, fillTypeIdx)
                    if okPrice and price ~= nil and price > 0 then
                        local name = station.getName ~= nil and station:getName()
                            or (placeable.getName ~= nil and placeable:getName())
                            or "Market"
                        local entry = {
                            station = station,
                            name = tostring(name),
                            pricePerLiter = price,
                            fillTypeIndex = fillTypeIdx,
                        }
                        if bestAny == nil or price > bestAny.pricePerLiter then
                            bestAny = entry
                        end
                        local aiOk = true
                        if station.getIsFillTypeAISupported ~= nil then
                            local okAI, resAI = pcall(station.getIsFillTypeAISupported, station, fillTypeIdx)
                            aiOk = (okAI and resAI == true)
                        end
                        if aiOk and (bestAI == nil or price > bestAI.pricePerLiter) then
                            bestAI = entry
                        end
                    end
                end
            end
        end
    end

    local best = bestAI or bestAny
    if best == nil then
        local ft = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeByIndex(fillTypeIdx) or nil
        local basePrice = (ft ~= nil and ft.pricePerLiter) or 0.55
        local mult = 1.0
        if g_currentMission ~= nil and g_currentMission.economyManager ~= nil then
            local ok, m = pcall(g_currentMission.economyManager.getPriceMultiplier, g_currentMission.economyManager, fillTypeIdx)
            if ok and m ~= nil and m > 0 then
                mult = m
            end
        end
        best = {
            station = nil,
            name = "Market",
            pricePerLiter = basePrice * mult,
            fillTypeIndex = fillTypeIdx,
        }
    end

    return best
end

-- Launch native FS22 AIJobDeliver (loaded trailer -> target station).
function ADLogisticsService.startDeliverJob(vehicle, farmId, unloadingStation, fillTypeIdx)
    if g_server == nil or vehicle == nil or unloadingStation == nil then
        return nil, "missing_station"
    end
    if g_currentMission == nil or g_currentMission.aiJobTypeManager == nil or g_currentMission.aiSystem == nil then
        return nil, "ai_system_unavailable"
    end

    local jobTypeIdx = nil
    if g_currentMission.aiJobTypeManager.getJobTypeIndexByName ~= nil then
        jobTypeIdx = g_currentMission.aiJobTypeManager:getJobTypeIndexByName("DELIVER")
    end
    if jobTypeIdx == nil and AIJobType ~= nil then
        jobTypeIdx = AIJobType.DELIVER
    end
    if jobTypeIdx == nil then
        return nil, "deliver_unavailable"
    end

    local ok, job = pcall(function()
        return g_currentMission.aiJobTypeManager:createJob(jobTypeIdx)
    end)
    if not ok or job == nil then
        return nil, "create_job_failed"
    end

    local configured, cfgErr = pcall(function()
        if job.applyCurrentState ~= nil then
            pcall(job.applyCurrentState, job, vehicle, g_currentMission, farmId, false)
        end
        if job.vehicleParameter ~= nil and job.vehicleParameter.setVehicle ~= nil then
            job.vehicleParameter:setVehicle(vehicle)
        end
        if job.unloadingStationParameter ~= nil then
            if job.unloadingStationParameter.setUnloadingStation ~= nil then
                job.unloadingStationParameter:setUnloadingStation(unloadingStation)
            elseif job.unloadingStationParameter.setStation ~= nil then
                job.unloadingStationParameter:setStation(unloadingStation)
            end
        end
        if job.fillTypeParameter ~= nil then
            if job.fillTypeParameter.setFillType ~= nil then
                job.fillTypeParameter:setFillType(fillTypeIdx)
            elseif job.fillTypeParameter.setFillTypeIndex ~= nil then
                job.fillTypeParameter:setFillTypeIndex(fillTypeIdx)
            end
        end
        if job.loopingParameter ~= nil and job.loopingParameter.setIsLooping ~= nil then
            job.loopingParameter:setIsLooping(false)
        end
        if job.setValues ~= nil then
            job:setValues()
        end
    end)

    if not configured then
        return nil, "configure_job_failed: " .. tostring(cfgErr)
    end

    local started, err = pcall(function()
        if job.validate ~= nil then
            local isValid, errMsg = job:validate(farmId)
            if isValid == false then
                error(tostring(errMsg or "validation_failed"), 0)
            end
        end
        g_currentMission.aiSystem:startJob(job, farmId)
    end)
    if not started then
        return nil, tostring(err or "start_job_failed")
    end

    return job, nil
end

-- Execute direct sale on server and return netRevenue, stationName, pricePerLiter, freightCost.
function ADLogisticsService.sellLitersAtBestStation(farmId, fillTypeName, liters, freightPct)
    if g_server == nil or liters <= 0 then
        return 0, "-", 0, 0
    end
    local best = ADLogisticsService.findBestSellingStation(fillTypeName)
    if best == nil then
        return 0, "-", 0, 0
    end
    local grossRevenue = liters * best.pricePerLiter
    local freightCost = grossRevenue * ((freightPct or 0) / 100.0)
    local netRevenue = math.max(0, grossRevenue - freightCost)
    ADUtils.addMoney(netRevenue, farmId, "HARVEST")
    return netRevenue, best.name, best.pricePerLiter, freightCost
end

-- Summary of top crops stored in farm silos + current market best price per 1000L.
function ADLogisticsService.getMarketAndSiloSnapshot(farmId)
    local list = {}
    for _, name in ipairs(ADConstants.PREFERRED_CROPS) do
        local ftIdx = ADUtils.getFillTypeIndexByName(name)
        if ftIdx ~= nil then
            local stored = ADLogisticsService.getFarmStorageAmount(farmId, name)
            local best = ADLogisticsService.findBestSellingStation(name)
            table.insert(list, {
                name = name,
                title = ADUtils.getFillTypeTitle(name),
                storedLiters = math.floor(stored),
                bestStation = best ~= nil and best.name or "-",
                pricePer1000L = best ~= nil and math.floor(best.pricePerLiter * 1000 + 0.5) or 0,
            })
        end
    end
    return list
end
