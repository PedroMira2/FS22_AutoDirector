-- =============================================================================
-- FS22_AutoDirector - AutomationService.lua (v1.3)
-- Auto-Expand Fields (#11), Auto-Sell Production Outputs (#12),
-- Bale & Silage Helper (#13), Lime/Stone Field Check (#14).
-- =============================================================================

ADAutomationService = {}

local function getPlaceables()
    if g_currentMission == nil then
        return nil
    end
    return (g_currentMission.placeableSystem ~= nil and g_currentMission.placeableSystem.placeables)
        or g_currentMission.placeables
end

-- #11 Find cheapest unowned farmland using the real FS22 FarmlandManager API.
-- Prefers farmlands that actually contain a workable field.
function ADAutomationService.findCheapestAvailableFarmland()
    if g_farmlandManager == nil then
        return nil
    end
    local farmlands = (g_farmlandManager.getFarmlands ~= nil and g_farmlandManager:getFarmlands())
        or g_farmlandManager.farmlands
    if farmlands == nil then
        return nil
    end

    local fieldCounts = {}
    if g_fieldManager ~= nil and g_fieldManager.getFields ~= nil then
        local fields = g_fieldManager:getFields()
        if fields ~= nil then
            for _, field in pairs(fields) do
                if field ~= nil and field.farmland ~= nil and field.farmland.id ~= nil then
                    fieldCounts[field.farmland.id] = (fieldCounts[field.farmland.id] or 0) + 1
                end
            end
        end
    end

    local bestWithField = nil
    local bestAny = nil
    for id, fl in pairs(farmlands) do
        if fl ~= nil and (fl.showOnFarmlandsScreen ~= false) then
            local flId = fl.id or id
            local owner = 0
            if g_farmlandManager.getFarmlandOwner ~= nil then
                local okOwn, o = pcall(g_farmlandManager.getFarmlandOwner, g_farmlandManager, flId)
                if okOwn and o ~= nil then
                    owner = o
                end
            end
            local price = fl.price or 0
            if owner == 0 and price > 0 then
                local entry = {
                    farmlandId = flId,
                    price = price,
                    areaHa = fl.areaInHa or 0,
                    hasField = (fieldCounts[flId] or 0) > 0,
                }
                if entry.hasField and (bestWithField == nil or price < bestWithField.price) then
                    bestWithField = entry
                end
                if bestAny == nil or price < bestAny.price then
                    bestAny = entry
                end
            end
        end
    end
    return bestWithField or bestAny
end

function ADAutomationService.buyCheapestFieldIfAffordable(farmId, reserveCash)
    if g_server == nil or g_farmlandManager == nil then
        return false, nil, 0
    end
    local best = ADAutomationService.findCheapestAvailableFarmland()
    if best == nil then
        return false, nil, 0
    end
    local money = ADUtils.getFarmMoney(farmId)
    local needed = best.price + (reserveCash or 0)
    if money < needed then
        return false, best.farmlandId, best.price
    end
    local ok = pcall(function()
        if g_farmlandManager.setLandOwnership ~= nil then
            g_farmlandManager:setLandOwnership(best.farmlandId, farmId)
            ADUtils.addMoney(-best.price, farmId, "WAGE")
            -- Sync ownership change to multiplayer clients
            if FarmlandStateEvent ~= nil and g_server ~= nil then
                g_server:broadcastEvent(FarmlandStateEvent.new(best.farmlandId, farmId, 0))
            end
        end
    end)
    return ok, best.farmlandId, best.price
end

-- #12 Auto-sell farm-owned production point / greenhouse outputs at best price.
-- Returns: soldCount, totalRevenue
function ADAutomationService.sellProductionOutputs(farmId, freightPct, minThreshold)
    if g_server == nil then
        return 0, 0
    end
    local placeables = getPlaceables()
    if placeables == nil then
        return 0, 0
    end
    local threshold = minThreshold or ADConstants.PRODUCTION_SELL_THRESHOLD
    local soldCount = 0
    local totalRevenue = 0

    for _, p in pairs(placeables) do
        if p ~= nil and p.getOwnerFarmId ~= nil and p:getOwnerFarmId() == farmId
            and p.spec_productionPoint ~= nil and p.spec_productionPoint.productionPoint ~= nil
        then
            local pp = p.spec_productionPoint.productionPoint
            if pp.outputFillTypeIds ~= nil and pp.storage ~= nil and pp.storage.getFillLevel ~= nil then
                for ftIdx, _ in pairs(pp.outputFillTypeIds) do
                    local okLvl, lvl = pcall(pp.storage.getFillLevel, pp.storage, ftIdx)
                    if okLvl and lvl ~= nil and lvl >= threshold then
                        local ftName = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeNameByIndex(ftIdx) or nil
                        if ftName ~= nil then
                            local okSet = pcall(pp.storage.setFillLevel, pp.storage, 0, ftIdx)
                            if okSet then
                                local netRev = ADLogisticsService.sellLitersAtBestStation(farmId, ftName, lvl, freightPct)
                                totalRevenue = totalRevenue + netRev
                                soldCount = soldCount + 1
                            end
                        end
                    end
                end
            end
        end
    end
    return soldCount, totalRevenue
end

-- #13 Collect & sell/store bales belonging to the farm (safe helper for Bale & Silage orders).
function ADAutomationService.collectAndSettleFieldBales(farmId, sellStrategy, freightPct)
    if g_server == nil then
        return 0, 0
    end
    local totalLiters = 0
    local totalRevenue = 0
    if g_currentMission ~= nil and g_currentMission.itemSystem ~= nil and g_currentMission.itemSystem.itemsToSave ~= nil then
        local toRemove = {}
        for _, entry in pairs(g_currentMission.itemSystem.itemsToSave) do
            local item = entry ~= nil and entry.item or nil
            if item ~= nil and item.isa ~= nil and Bale ~= nil and item:isa(Bale) then
                if item.getOwnerFarmId ~= nil and item:getOwnerFarmId() == farmId then
                    local lvl = item.getFillLevel ~= nil and item:getFillLevel() or 0
                    local ftIdx = item.getFillType ~= nil and item:getFillType() or nil
                    local ftName = (ftIdx ~= nil and g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeNameByIndex(ftIdx)) or "STRAW"
                    if lvl > 0 then
                        totalLiters = totalLiters + lvl
                        if sellStrategy == ADConstants.SELL.STORE_ONLY then
                            ADLogisticsService.addToFarmStorage(farmId, ftName, lvl)
                        else
                            local rev = ADLogisticsService.sellLitersAtBestStation(farmId, ftName, lvl, freightPct)
                            totalRevenue = totalRevenue + rev
                        end
                        table.insert(toRemove, item)
                    end
                end
            end
        end
        for _, bale in ipairs(toRemove) do
            pcall(bale.delete, bale)
        end
    end
    return totalLiters, totalRevenue
end

-- #14 Check if field needs lime safely using official FS22 FieldGroundSystem density map.
function ADAutomationService.fieldNeedsLime(field)
    if field == nil or g_currentMission == nil or g_currentMission.missionInfo == nil then
        return false
    end
    if g_currentMission.missionInfo.limeRequired == false then
        return false
    end
    local wx, wz = ADFieldJobService.getFieldCenter(field)
    if g_currentMission.fieldGroundSystem ~= nil and FieldDensityMap ~= nil and FieldDensityMap.LIME_LEVEL ~= nil
        and getDensityAtWorldPos ~= nil and bitAND ~= nil and bitShiftRight ~= nil
    then
        local fgs = g_currentMission.fieldGroundSystem
        local okD, mapId, firstCh, numCh = pcall(fgs.getDensityMapData, fgs, FieldDensityMap.LIME_LEVEL)
        if okD and mapId ~= nil and firstCh ~= nil and numCh ~= nil then
            local okB, bits = pcall(getDensityAtWorldPos, mapId, wx, 0, wz)
            if okB and bits ~= nil then
                local limeVal = bitAND(bitShiftRight(bits, firstCh), (2 ^ numCh) - 1)
                return limeVal == 0
            end
        end
    end
    return false
end

function ADAutomationService.fieldHasWeeds(field)
    if field == nil or g_currentMission == nil or g_currentMission.fieldGroundSystem == nil or FieldDensityMap == nil then
        return false
    end
    local weedMapType = FieldDensityMap.WEED
    if weedMapType == nil or getDensityAtWorldPos == nil or bitAND == nil or bitShiftRight == nil then
        return false
    end
    local cx, cz = ADFieldJobService.getFieldCenter(field)
    local fgs = g_currentMission.fieldGroundSystem
    local okD, mapId, firstCh, numCh = pcall(fgs.getDensityMapData, fgs, weedMapType)
    if not okD or mapId == nil or firstCh == nil or numCh == nil then
        return false
    end
    local okB, bits = pcall(getDensityAtWorldPos, mapId, cx, 0, cz)
    if okB and bits ~= nil then
        local val = bitAND(bitShiftRight(bits, firstCh), (2 ^ numCh) - 1)
        return val > 0
    end
    return false
end
