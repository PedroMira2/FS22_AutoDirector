-- =============================================================================
-- FS22_AutoDirector - MaintenanceService.lua (v1.2)
-- Automatic fuel top-up (Diesel / DEF / Electric / Methane) and wear/damage
-- auto-repair for active farm vehicles and attached implements.
-- =============================================================================

ADMaintenanceService = {}

local FUEL_TYPES = { "DIESEL", "DEF", "ELECTRICCHARGE", "METHANE" }

local function collectVehicleTree(vehicle, outList, visited)
    if vehicle == nil or visited[vehicle] then
        return
    end
    visited[vehicle] = true
    table.insert(outList, vehicle)
    if vehicle.getAttachedImplements ~= nil then
        local ok, impls = pcall(vehicle.getAttachedImplements, vehicle)
        if ok and impls ~= nil then
            for _, entry in pairs(impls) do
                if entry.object ~= nil then
                    collectVehicleTree(entry.object, outList, visited)
                end
            end
        end
    end
end

-- Auto-refuel vehicle if any fuel consumer tank drops below threshold.
-- Returns: costCharged (number)
function ADMaintenanceService.checkAndRefuel(vehicle, farmId, freightPct)
    if g_server == nil or vehicle == nil or vehicle.getConsumerFillUnitIndex == nil then
        return 0
    end

    local totalCost = 0
    for _, fuelName in ipairs(FUEL_TYPES) do
        local ftIdx = ADUtils.getFillTypeIndexByName(fuelName)
        if ftIdx ~= nil then
            local okIdx, unitIdx = pcall(vehicle.getConsumerFillUnitIndex, vehicle, ftIdx)
            if okIdx and unitIdx ~= nil and vehicle.getFillUnitCapacity ~= nil and vehicle.getFillUnitFillLevel ~= nil then
                local cap = vehicle:getFillUnitCapacity(unitIdx) or 0
                local cur = vehicle:getFillUnitFillLevel(unitIdx) or 0
                if cap > 0 and (cur / cap) <= ADConstants.FUEL_REFILL_THRESHOLD then
                    local missing = math.max(0, cap - cur)
                    if missing > 1 then
                        local unitPrice = ADUtils.getSupplyUnitPrice(fuelName)
                        if unitPrice <= 0 then
                            unitPrice = ADConstants.DEFAULT_FUEL_PRICE_PER_L
                        end
                        local cost = missing * unitPrice * (1.0 + (freightPct or 0) / 100.0)
                        if ADUtils.getFarmMoney(farmId) >= cost then
                            ADUtils.addMoney(-cost, farmId, "WAGE")
                            pcall(function()
                                vehicle:addFillUnitFillLevel(
                                    farmId,
                                    unitIdx,
                                    missing,
                                    ftIdx,
                                    ToolType ~= nil and ToolType.UNDEFINED or 0,
                                    nil
                                )
                            end)
                            totalCost = totalCost + cost
                        end
                    end
                end
            end
        end
    end
    return totalCost
end

-- Auto-repair vehicle and attached implements when damage >= threshold.
-- Returns: costCharged (number), repairedCount (number)
function ADMaintenanceService.checkAndRepairTree(vehicle, farmId)
    if g_server == nil or vehicle == nil then
        return 0, 0
    end

    local tree = {}
    collectVehicleTree(vehicle, tree, {})

    local totalCost = 0
    local repairedCount = 0

    for _, obj in ipairs(tree) do
        if obj.getDamageAmount ~= nil and obj.setDamageAmount ~= nil then
            local okDmg, dmg = pcall(obj.getDamageAmount, obj)
            if okDmg and dmg ~= nil and dmg >= ADConstants.REPAIR_DAMAGE_THRESHOLD then
                local repairCost = 0
                if obj.getRepairPrice ~= nil then
                    local okPrice, p = pcall(obj.getRepairPrice, obj)
                    if okPrice and p ~= nil and p > 0 then
                        repairCost = p
                    end
                end
                if repairCost <= 0 then
                    -- Realistic fallback cost proportional to vehicle price & damage
                    local basePrice = (obj.price ~= nil and obj.price > 0) and obj.price or 40000
                    repairCost = basePrice * dmg * 0.04
                end

                if ADUtils.getFarmMoney(farmId) >= repairCost then
                    local mt = (MoneyType ~= nil and (MoneyType.VEHICLE_REPAIR or MoneyType.VEHICLE_RUNNING_COSTS)) or nil
                    pcall(function()
                        g_currentMission:addMoney(-repairCost, farmId, mt, true, true)
                    end)
                    pcall(obj.setDamageAmount, obj, 0, true)
                    totalCost = totalCost + repairCost
                    repairedCount = repairedCount + 1
                end
            end
        end
    end

    return totalCost, repairedCount
end
