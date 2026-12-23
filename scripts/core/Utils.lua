-- =============================================================================
-- FS22_AutoDirector - Utils.lua
-- Defensive helpers for FS22 APIs, logging, localization, money, and permissions.
-- Dedicated-server safe (never assumes g_client exists).
-- =============================================================================

ADUtils = {}

function ADUtils.log(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    if not ok then
        msg = tostring(fmt)
    end
    print(string.format("[%s] %s", ADConstants.MOD_NAME, msg))
end

function ADUtils.warn(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    if not ok then
        msg = tostring(fmt)
    end
    print(string.format("[%s][WARN] %s", ADConstants.MOD_NAME, msg))
end

function ADUtils.getText(key, fallback)
    if g_i18n ~= nil then
        local txt = g_i18n:getText(key)
        if txt ~= nil and txt ~= "" and txt ~= key then
            return txt
        end
    end
    return fallback or key
end

function ADUtils.formatText(key, ...)
    local template = ADUtils.getText(key, key)
    local ok, res = pcall(string.format, template, ...)
    if ok then
        return res
    end
    return template
end

function ADUtils.notify(msg, durationMs)
    if g_currentMission ~= nil and g_currentMission.showBlinkingWarning ~= nil then
        pcall(function()
            g_currentMission:showBlinkingWarning(msg, durationMs or 3500)
        end)
    end
    ADUtils.log("Notify: %s", tostring(msg))
end

function ADUtils.formatMoney(amount)
    local n = math.floor((tonumber(amount) or 0) + 0.5)
    local sign = n < 0 and "-" or ""
    local s = tostring(math.abs(n))
    local formatted = s
    while true do
        local k
        formatted, k = string.gsub(formatted, "^(%d+)(%d%d%d)", "%1.%2")
        if k == 0 then
            break
        end
    end
    return sign .. formatted
end

function ADUtils.getFarmMoney(farmId)
    if g_farmManager ~= nil then
        local farm = g_farmManager:getFarmById(farmId)
        if farm ~= nil and farm.money ~= nil then
            return farm.money
        end
    end
    if g_currentMission ~= nil and g_currentMission.getMoney ~= nil then
        local ok, val = pcall(g_currentMission.getMoney, g_currentMission, farmId)
        if ok and val ~= nil then
            return val
        end
    end
    return 0
end

function ADUtils.addMoney(amount, farmId, moneyTypeKey)
    if g_server == nil or g_currentMission == nil or amount == nil or amount == 0 then
        return false
    end
    local mt = nil
    if MoneyType ~= nil then
        if moneyTypeKey == "SEED" then
            mt = MoneyType.PURCHASE_SEEDS or MoneyType.SHOP_SUPPLIES or MoneyType.OTHER
        elseif moneyTypeKey == "FERTILIZER" then
            mt = MoneyType.PURCHASE_FERTILIZER or MoneyType.SHOP_SUPPLIES or MoneyType.OTHER
        elseif moneyTypeKey == "WAGE" then
            mt = MoneyType.AI or MoneyType.VEHICLE_RUNNING_COSTS or MoneyType.OTHER
        elseif moneyTypeKey == "HARVEST" then
            mt = MoneyType.HARVEST_INCOME or MoneyType.SOLD_PRODUCTS or MoneyType.OTHER
        elseif moneyTypeKey == "CONTRACTOR" then
            mt = MoneyType.LEASING_COSTS or MoneyType.AI or MoneyType.OTHER
        else
            mt = MoneyType.OTHER
        end
    end
    local ok = pcall(function()
        g_currentMission:addMoney(amount, farmId, mt, true, true)
    end)
    return ok
end

function ADUtils.getFillTypeIndexByName(name)
    if g_fillTypeManager == nil or name == nil then
        return nil
    end
    return g_fillTypeManager:getFillTypeIndexByName(string.upper(name))
end

function ADUtils.getFillTypeTitle(fillTypeName)
    if g_fillTypeManager == nil or fillTypeName == nil then
        return tostring(fillTypeName or "")
    end
    local idx = g_fillTypeManager:getFillTypeIndexByName(string.upper(fillTypeName))
    if idx ~= nil then
        local ft = g_fillTypeManager:getFillTypeByIndex(idx)
        if ft ~= nil and ft.title ~= nil and ft.title ~= "" then
            return ft.title
        end
    end
    return tostring(fillTypeName)
end

function ADUtils.getSupplyUnitPrice(fillTypeName)
    local upper = string.upper(fillTypeName or "")
    local fallback = ADConstants.DEFAULT_FERT_PRICE_PER_L
    if upper == "SEEDS" then
        fallback = ADConstants.DEFAULT_SEED_PRICE_PER_L
    elseif upper == "LIQUIDFERTILIZER" then
        fallback = ADConstants.DEFAULT_LIQUID_FERT_PRICE
    end

    if g_fillTypeManager ~= nil then
        local idx = g_fillTypeManager:getFillTypeIndexByName(upper)
        if idx ~= nil then
            local ft = g_fillTypeManager:getFillTypeByIndex(idx)
            if ft ~= nil and ft.pricePerLiter ~= nil and ft.pricePerLiter > 0 then
                local mult = 1.0
                if g_currentMission ~= nil and g_currentMission.economyManager ~= nil then
                    local ok, em = pcall(function()
                        return g_currentMission.economyManager:getPriceMultiplier(idx)
                    end)
                    if ok and em ~= nil and em > 0 then
                        mult = em
                    end
                end
                return ft.pricePerLiter * mult
            end
        end
    end
    return fallback
end

function ADUtils.getLocalFarmId()
    if g_currentMission ~= nil then
        if g_currentMission.player ~= nil and g_currentMission.player.farmId ~= nil and g_currentMission.player.farmId > 0 then
            return g_currentMission.player.farmId
        end
        if g_currentMission.getFarmId ~= nil then
            local ok, fid = pcall(g_currentMission.getFarmId, g_currentMission)
            if ok and fid ~= nil and fid > 0 then
                return fid
            end
        end
    end
    if g_farmManager ~= nil and g_farmManager.SINGLEPLAYER_FARM_ID ~= nil then
        return g_farmManager.SINGLEPLAYER_FARM_ID
    end
    return 1
end

-- Verify if a network connection is authorized to manage the given farmId.
-- Dedicated-server safe: handles nil g_client and checks master user / farm membership.
function ADUtils.hasFarmPermission(connection, farmId)
    if connection == nil then
        return true -- Direct local server call
    end
    if farmId == nil or farmId <= 0 then
        return false
    end

    -- Listen-server local host connection
    if connection.getIsLocal ~= nil then
        local okLocal, isLocal = pcall(connection.getIsLocal, connection)
        if okLocal and isLocal then
            return true
        end
    end

    if g_currentMission == nil or g_currentMission.userManager == nil then
        return false
    end

    local user = g_currentMission.userManager:getUserByConnection(connection)
    if user ~= nil then
        if user.getIsMasterUser ~= nil and user:getIsMasterUser() then
            return true
        end
        if g_farmManager ~= nil then
            local userId = user:getId()
            local farm = g_farmManager:getFarmById(farmId)
            if farm ~= nil then
                if farm.isUserFarmManager ~= nil and farm:isUserFarmManager(userId) then
                    return true
                end
                if farm.getUserByUserId ~= nil and farm:getUserByUserId(userId) ~= nil then
                    return true
                end
            end
            if g_farmManager.getFarmByUserId ~= nil then
                local userFarm = g_farmManager:getFarmByUserId(userId)
                if userFarm ~= nil and userFarm.farmId == farmId then
                    return true
                end
            end
        end
    end

    return false
end

function ADUtils.getAvailableCrops()
    local crops = {}
    for _, name in ipairs(ADConstants.PREFERRED_CROPS) do
        local ftIdx = ADUtils.getFillTypeIndexByName(name)
        local registered = true
        if g_fruitTypeManager ~= nil and g_fruitTypeManager.getFruitTypeByName ~= nil then
            registered = (g_fruitTypeManager:getFruitTypeByName(name) ~= nil)
        end
        if registered and ftIdx ~= nil then
            table.insert(crops, {
                name = name,
                title = ADUtils.getFillTypeTitle(name),
                fillTypeIndex = ftIdx,
            })
        end
    end
    if #crops == 0 then
        table.insert(crops, { name = "WHEAT", title = "Wheat", fillTypeIndex = 1 })
    end
    return crops
end

function ADUtils.getDefaultWorkerName(index)
    local roster = ADConstants.WORKER_NAMES
    local idx = ((math.max(1, index or 1) - 1) % #roster) + 1
    return roster[idx]
end

function ADUtils.clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function ADUtils.safeDiv(a, b, fallback)
    if b == nil or b == 0 then
        return fallback or 0
    end
    return a / b
end
