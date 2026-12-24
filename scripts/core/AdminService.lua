-- =============================================================================
-- FS22_AutoDirector - AdminService.lua (v1.3)
-- Server-authoritative Admin, Economy, Achievements, Smart Bank Loan,
-- Time/Weather Control, and Multiplayer Audit/Alert helpers.
-- =============================================================================

ADAdminService = {}

function ADAdminService.isAdmin(connection)
    if connection == nil then
        return true -- Direct server / singleplayer call
    end
    if connection.getIsLocal ~= nil then
        local ok, isLocal = pcall(connection.getIsLocal, connection)
        if ok and isLocal then
            return true
        end
    end
    if g_currentMission ~= nil and g_currentMission.userManager ~= nil then
        local user = g_currentMission.userManager:getUserByConnection(connection)
        if user ~= nil and user.getIsMasterUser ~= nil and user:getIsMasterUser() then
            return true
        end
    end
    return false
end

function ADAdminService.getActorName(connection)
    if connection == nil then
        return "Server"
    end
    if g_currentMission ~= nil and g_currentMission.userManager ~= nil then
        local user = g_currentMission.userManager:getUserByConnection(connection)
        if user ~= nil and user.getNickname ~= nil then
            local nick = user:getNickname()
            if nick ~= nil and nick ~= "" then
                return tostring(nick)
            end
        end
    end
    return "Player"
end

-- #1 Add or remove money (server-only, audited).
function ADAdminService.adjustMoney(farmId, amount)
    if g_server == nil or amount == nil or amount == 0 then
        return false
    end
    local clamped = ADUtils.clamp(amount, -10000000, 10000000)
    ADUtils.addMoney(clamped, farmId, clamped >= 0 and "HARVEST" or "WAGE")
    return true
end

-- #2 Trigger unlock on native FS22 achievements via g_achievementManager:tryUnlock.
-- Returns count of achievement attempts invoked.
function ADAdminService.unlockAllAchievements()
    if g_achievementManager == nil or g_achievementManager.tryUnlock == nil then
        return 0
    end
    local attempted = 0
    local seen = {}

    local function tryOne(name, threshold)
        if name == nil or name == "" or seen[name] then
            return
        end
        seen[name] = true
        local ok = pcall(g_achievementManager.tryUnlock, g_achievementManager, name, threshold or 99999999)
        if ok then
            attempted = attempted + 1
        end
    end

    -- Dynamic scan of all registered achievements
    local tables = {
        g_achievementManager.achievements,
        g_achievementManager.achievementByName,
    }
    for _, tbl in ipairs(tables) do
        if type(tbl) == "table" then
            for k, v in pairs(tbl) do
                if type(v) == "table" then
                    local aName = v.name or (type(k) == "string" and k) or nil
                    local target = (v.needed ~= nil and v.needed > 0 and v.needed) or 99999999
                    tryOne(aName, target)
                elseif type(k) == "string" then
                    tryOne(k, 99999999)
                end
            end
        end
    end

    -- Fallback known FS22 achievement IDs
    for _, name in ipairs(ADConstants.FALLBACK_ACHIEVEMENTS) do
        tryOne(name, 99999999)
    end

    return attempted
end

-- #3 Smart Bank Loan operations (borrow / repay / settle).
function ADAdminService.borrowLoan(manager, farmId, amount)
    if g_server == nil or manager == nil or amount <= 0 then
        return false
    end
    local st = manager:getFarmStats(farmId)
    st.loanBalance = (st.loanBalance or 0) + amount
    ADUtils.addMoney(amount, farmId, "HARVEST")
    return true
end

function ADAdminService.repayLoan(manager, farmId, amount)
    if g_server == nil or manager == nil or amount <= 0 then
        return false
    end
    local st = manager:getFarmStats(farmId)
    local owed = st.loanBalance or 0
    if owed <= 0 then
        return false
    end
    local pay = math.min(owed, amount, math.max(0, ADUtils.getFarmMoney(farmId)))
    if pay <= 0 then
        return false
    end
    st.loanBalance = math.max(0, owed - pay)
    ADUtils.addMoney(-pay, farmId, "WAGE")
    return true
end

function ADAdminService.chargeWeeklyLoanInterest(manager, farmId)
    if g_server == nil or manager == nil then
        return 0
    end
    local st = manager:getFarmStats(farmId)
    local owed = st.loanBalance or 0
    if owed <= 0 then
        return 0
    end
    local interest = math.floor(owed * (ADConstants.LOAN_INTEREST_PCT / 100.0))
    if interest > 0 then
        ADUtils.addMoney(-interest, farmId, "WAGE")
    end
    return interest
end

-- #17 Time & Weather control (Admin, server-side).
-- Uses official FS22 Environment:consoleCommandSetDayTime(decimalHour).
function ADAdminService.advanceHours(hours)
    if g_server == nil or g_currentMission == nil or g_currentMission.environment == nil then
        return false
    end
    local env = g_currentMission.environment
    local curHours = (env.dayTime or 0) / 3600000.0
    local targetHours = (curHours + math.max(1, hours or 1)) % 24.0
    local ok = pcall(function()
        if env.consoleCommandSetDayTime ~= nil then
            env:consoleCommandSetDayTime(targetHours)
        elseif env.setEnvironmentTime ~= nil then
            env:setEnvironmentTime(env.currentMonotonicDay or env.currentDay or 1, env.currentDay or 1, targetHours * 3600000, env.daysPerPeriod or 1, true)
        end
    end)
    return ok
end

function ADAdminService.skipNight()
    if g_server == nil or g_currentMission == nil or g_currentMission.environment == nil then
        return false
    end
    local env = g_currentMission.environment
    local ok = pcall(function()
        if env.setEnvironmentTime ~= nil then
            local monoDay = (env.currentMonotonicDay or env.currentDay or 1) + 1
            local curDay = (env.currentDay or 1) + 1
            env:setEnvironmentTime(monoDay, curDay, 7 * 3600000, env.daysPerPeriod or 1, true)
        elseif env.consoleCommandSetDayTime ~= nil then
            env:consoleCommandSetDayTime(7.0)
        end
    end)
    return ok
end

function ADAdminService.setTimeScale(scale)
    if g_server == nil or g_currentMission == nil then
        return false
    end
    local s = ADUtils.clamp(tonumber(scale) or 1, 1, 120)
    local ok = pcall(function()
        if g_currentMission.setTimeScale ~= nil then
            g_currentMission:setTimeScale(s)
        elseif g_currentMission.missionInfo ~= nil then
            g_currentMission.missionInfo.timeScale = s
        end
    end)
    return ok
end

function ADAdminService.setWeather(wantRain)
    if g_server == nil or g_currentMission == nil or g_currentMission.environment == nil then
        return false
    end
    local env = g_currentMission.environment
    local w = env.weather
    if w == nil then
        return false
    end
    local targetType = nil
    if WeatherType ~= nil then
        targetType = wantRain and WeatherType.RAIN or WeatherType.SUN
    end
    local ok = pcall(function()
        if w.setWeatherTypeAtTime ~= nil and targetType ~= nil then
            w:setWeatherTypeAtTime(targetType, env.currentDay or 1, env.dayTime or 0)
        elseif w.forecast ~= nil and w.forecast.setCurrentWeather ~= nil and targetType ~= nil then
            w.forecast:setCurrentWeather(targetType)
        elseif w.consoleCommandSetWeather ~= nil then
            w:consoleCommandSetWeather(wantRain and "RAIN" or "SUN")
        end
    end)
    return ok
end

function ADAdminService.getCurrentDayAndTimeStr()
    if g_currentMission == nil or g_currentMission.environment == nil then
        return "Dia 1 08:00"
    end
    local env = g_currentMission.environment
    local day = env.currentDay or 1
    local ms = env.dayTime or 0
    local h = math.floor(ms / 3600000) % 24
    local m = math.floor((ms % 3600000) / 60000)
    return string.format("Dia %d %02d:%02d", day, h, m)
end
