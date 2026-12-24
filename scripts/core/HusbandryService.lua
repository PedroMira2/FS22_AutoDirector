-- =============================================================================
-- FS22_AutoDirector - HusbandryService.lua (v1.2)
-- Autonomous care for farm-owned Animal Pens (food, water, straw) and
-- Greenhouses (water) while the player roams the map.
-- Pulls from farm silos first, purchases deficit at real market prices.
-- =============================================================================

ADHusbandryService = {}

local function getPlaceablesList()
    if g_currentMission == nil then
        return nil
    end
    if g_currentMission.placeableSystem ~= nil and g_currentMission.placeableSystem.placeables ~= nil then
        return g_currentMission.placeableSystem.placeables
    end
    return g_currentMission.placeables
end

-- Choose the best accepted food fillType for an animal pen (silage/TMR/grain/hay).
local function pickBestFoodFillType(placeable)
    local spec = placeable.spec_husbandryFood
    if spec == nil then
        return nil, nil
    end
    local candidates = { "FORAGE", "PIGFOOD", "WHEAT", "BARLEY", "SILAGE", "DRYGRASS_WINDROW", "GRASS_WINDROW", "OAT" }
    -- Prefer fillTypes explicitly registered on the husbandry animalFood
    if spec.animalFood ~= nil and spec.animalFood.groups ~= nil then
        for _, grp in pairs(spec.animalFood.groups) do
            if grp.fillTypes ~= nil then
                for _, ftIdx in pairs(grp.fillTypes) do
                    local name = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeNameByIndex(ftIdx) or nil
                    if name ~= nil then
                        return name, ftIdx
                    end
                end
            end
        end
    end
    for _, name in ipairs(candidates) do
        local ftIdx = ADUtils.getFillTypeIndexByName(name)
        if ftIdx ~= nil then
            if placeable.getIsFillTypeAllowed ~= nil then
                local ok, allowed = pcall(placeable.getIsFillTypeAllowed, placeable, ftIdx)
                if ok and allowed then
                    return name, ftIdx
                end
            else
                return name, ftIdx
            end
        end
    end
    return nil, nil
end

-- Count farm-owned animal pens & greenhouses for the Fleet & Finance dashboard.
function ADHusbandryService.getSummary(farmId)
    local info = {
        pensCount = 0,
        greenhousesCount = 0,
        lowPensCount = 0,
    }
    local placeables = getPlaceablesList()
    if placeables == nil then
        return info
    end

    for _, p in pairs(placeables) do
        if p ~= nil and p.getOwnerFarmId ~= nil and p:getOwnerFarmId() == farmId then
            if p.spec_husbandryFood ~= nil or p.spec_husbandryAnimals ~= nil then
                info.pensCount = info.pensCount + 1
                if p.spec_husbandryFood ~= nil and p.getTotalFood ~= nil and p.getFoodCapacity ~= nil then
                    local okT, cur = pcall(p.getTotalFood, p)
                    local okC, cap = pcall(p.getFoodCapacity, p)
                    if okT and okC and cap ~= nil and cap > 0 and (cur / cap) < ADConstants.HUSBANDRY_REFILL_THRESHOLD then
                        info.lowPensCount = info.lowPensCount + 1
                    end
                end
            elseif p.spec_productionPoint ~= nil and p.spec_productionPoint.productionPoint ~= nil then
                local pp = p.spec_productionPoint.productionPoint
                local waterIdx = ADUtils.getFillTypeIndexByName("WATER")
                if waterIdx ~= nil and pp.inputFillTypeIds ~= nil and pp.inputFillTypeIds[waterIdx] then
                    info.greenhousesCount = info.greenhousesCount + 1
                end
            end
        end
    end
    return info
end

-- Server-side periodic maintenance of animal pens (food + water) & greenhouses (water).
-- Returns: actionsDone (int), totalCost (number)
function ADHusbandryService.runFarmCareTick(farmId, freightPct)
    if g_server == nil then
        return 0, 0
    end
    local placeables = getPlaceablesList()
    if placeables == nil then
        return 0, 0
    end

    local actionsDone = 0
    local totalCost = 0
    local waterIdx = ADUtils.getFillTypeIndexByName("WATER")

    for _, p in pairs(placeables) do
        if p ~= nil and p.getOwnerFarmId ~= nil and p:getOwnerFarmId() == farmId then
            -- 1. Animal pen food care
            if p.spec_husbandryFood ~= nil and p.getTotalFood ~= nil and p.getFoodCapacity ~= nil then
                local okT, cur = pcall(p.getTotalFood, p)
                local okC, cap = pcall(p.getFoodCapacity, p)
                if okT and okC and cap ~= nil and cap > 0 and (cur / cap) < ADConstants.HUSBANDRY_REFILL_THRESHOLD then
                    local needed = math.max(0, cap - cur)
                    local foodName, foodIdx = pickBestFoodFillType(p)
                    if foodName ~= nil and foodIdx ~= nil and needed > 50 and (p.addFood ~= nil or p.addFillLevelFromTool ~= nil) then
                        local pulled = ADLogisticsService.takeFromFarmStorage(farmId, foodName, needed)
                        local deficit = math.max(0, needed - pulled)
                        local cost = 0
                        if deficit > 0 then
                            local unitPrice = ADUtils.getSupplyUnitPrice(foodName)
                            if unitPrice <= 0 then
                                unitPrice = ADConstants.DEFAULT_FEED_PRICE_PER_L
                            end
                            cost = deficit * unitPrice * (1.0 + (freightPct or 0) / 100.0)
                            if ADUtils.getFarmMoney(farmId) < cost then
                                deficit = 0
                                cost = 0
                            else
                                ADUtils.addMoney(-cost, farmId, "OTHER")
                            end
                        end
                        local addAmt = pulled + deficit
                        if addAmt > 0 then
                            local tt = ToolType ~= nil and ToolType.UNDEFINED or 0
                            local okAdd, added = false, 0
                            if p.addFood ~= nil then
                                okAdd, added = pcall(p.addFood, p, farmId, addAmt, foodIdx, nil, tt, nil)
                            elseif p.addFillLevelFromTool ~= nil then
                                okAdd, added = pcall(p.addFillLevelFromTool, p, farmId, addAmt, foodIdx, nil, tt)
                            end
                            if okAdd and (added == nil or added > 0) then
                                actionsDone = actionsDone + 1
                                totalCost = totalCost + cost
                            else
                                -- Refund silo & money if engine rejected the food delivery
                                if pulled > 0 then
                                    ADLogisticsService.addToFarmStorage(farmId, foodName, pulled)
                                end
                                if cost > 0 then
                                    ADUtils.addMoney(cost, farmId, "OTHER")
                                end
                            end
                        end
                    end
                end
            end

            -- 2. Animal pen water care (only if pen does NOT have automaticWaterSupply)
            if p.spec_husbandryWater ~= nil and not p.spec_husbandryWater.automaticWaterSupply and waterIdx ~= nil then
                local storage = p.spec_husbandryWater.storage or (p.spec_husbandry ~= nil and p.spec_husbandry.storage)
                if storage ~= nil and storage.getFillLevel ~= nil and storage.getCapacity ~= nil and storage.setFillLevel ~= nil then
                    local okL, cur = pcall(storage.getFillLevel, storage, waterIdx)
                    local okC, cap = pcall(storage.getCapacity, storage, waterIdx)
                    if okL and okC and cap ~= nil and cap > 0 and (cur / cap) < ADConstants.HUSBANDRY_REFILL_THRESHOLD then
                        local needed = math.max(0, cap - cur)
                        local cost = needed * ADConstants.DEFAULT_WATER_PRICE_PER_L
                        if ADUtils.getFarmMoney(farmId) >= cost then
                            local okSet = pcall(storage.setFillLevel, storage, cur + needed, waterIdx)
                            if okSet then
                                ADUtils.addMoney(-cost, farmId, "OTHER")
                                actionsDone = actionsDone + 1
                                totalCost = totalCost + cost
                            end
                        end
                    end
                end
            end

            -- 3. Greenhouses water supply care
            if p.spec_productionPoint ~= nil and p.spec_productionPoint.productionPoint ~= nil and waterIdx ~= nil then
                local pp = p.spec_productionPoint.productionPoint
                if pp.inputFillTypeIds ~= nil and pp.inputFillTypeIds[waterIdx] and pp.storage ~= nil and pp.storage.setFillLevel ~= nil then
                    local okL, cur = pcall(pp.storage.getFillLevel, pp.storage, waterIdx)
                    local okC, cap = pcall(pp.storage.getCapacity, pp.storage, waterIdx)
                    if okL and okC and cap ~= nil and cap > 0 and (cur / cap) < ADConstants.HUSBANDRY_REFILL_THRESHOLD then
                        local needed = math.max(0, cap - cur)
                        local cost = needed * ADConstants.DEFAULT_WATER_PRICE_PER_L
                        if ADUtils.getFarmMoney(farmId) >= cost then
                            local okSet = pcall(pp.storage.setFillLevel, pp.storage, cur + needed, waterIdx)
                            if okSet then
                                ADUtils.addMoney(-cost, farmId, "OTHER")
                                actionsDone = actionsDone + 1
                                totalCost = totalCost + cost
                            end
                        end
                    end
                end
            end
        end
    end

    return actionsDone, totalCost
end
