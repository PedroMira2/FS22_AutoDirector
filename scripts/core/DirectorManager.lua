-- =============================================================================
-- FS22_AutoDirector - DirectorManager.lua (v1.3)
-- Complete server-authoritative autonomous farm OS integrating all 20 features.
-- =============================================================================

ADDirectorManager = {}
local ADDirectorManager_mt = Class(ADDirectorManager)

function ADDirectorManager.new()
    local self = setmetatable({}, ADDirectorManager_mt)
    self.orders = {}
    self.nextOrderId = 1
    self.farmSettings = {}
    self.farmStats = {}        -- farmId -> { careActions, careCost, maintCost, loanBalance, prodRev }
    self.workerStats = {}      -- farmId -> { [workerName] = { revenue, cost, ha, cycles } }
    self.templates = {}        -- farmId -> array of saved order templates
    self.auditLog = {}         -- array of { day, actor, text }
    self.alerts = {}           -- array of { text, level } (level: 1=info, 2=warn, 3=good)
    self.followPairs = {}      -- farmId -> { followerId, leaderId }
    self.peakPrices = {}
    self.elapsedMs = 0
    self.husbandryElapsedMs = 0
    self.expandElapsedMs = 0
    self.caseiroElapsedMs = 0
    self.followElapsedMs = 0
    self.lastInterestDay = 0
    self.lastSyncMs = 0
    self.dirty = false
    self.localHudVisible = true
    self.aiEventSubscribed = false
    return self
end

function ADDirectorManager:subscribeAIEvents()
    if g_server == nil or self.aiEventSubscribed then
        return
    end
    if g_messageCenter ~= nil and MessageType ~= nil and MessageType.AI_JOB_STOPPED ~= nil then
        pcall(g_messageCenter.subscribe, g_messageCenter, MessageType.AI_JOB_STOPPED, self.onAIJobStopped, self)
        self.aiEventSubscribed = true
    end
end

function ADDirectorManager:unsubscribeAIEvents()
    if not self.aiEventSubscribed then
        return
    end
    if g_messageCenter ~= nil then
        pcall(g_messageCenter.unsubscribeAll, g_messageCenter, self)
    end
    self.aiEventSubscribed = false
end

function ADDirectorManager:onAIJobStopped(job, aiMessage)
    if g_server == nil or job == nil then
        return
    end
    local veh = nil
    if job.vehicleParameter ~= nil and job.vehicleParameter.getVehicle ~= nil then
        local ok, v = pcall(job.vehicleParameter.getVehicle, job.vehicleParameter)
        if ok then
            veh = v
        end
    end
    local vehId = veh ~= nil and (veh.id or 0) or 0
    local msgClass = ""
    local msgText = ""
    if aiMessage ~= nil then
        if ClassUtil ~= nil and ClassUtil.getClassNameByObject ~= nil then
            local okC, cn = pcall(ClassUtil.getClassNameByObject, aiMessage)
            if okC and cn ~= nil then
                msgClass = tostring(cn)
            end
        end
        if msgClass == "" and aiMessage.className ~= nil then
            msgClass = tostring(aiMessage.className)
        end
        if aiMessage.getMessage ~= nil then
            local okM, txt = pcall(aiMessage.getMessage, aiMessage, job)
            if not okM or txt == nil or txt == "" then
                okM, txt = pcall(aiMessage.getMessage, aiMessage)
            end
            if okM and txt ~= nil then
                msgText = tostring(txt)
            end
        end
    end

    for _, order in pairs(self.orders) do
        local matched = (order.activeJobRef ~= nil and order.activeJobRef == job)
            or (vehId > 0 and order.activeVehicleId == vehId and (order.usingRealJob or order.usingRealDeliver or order.attachingPhase))
        if matched then
            order.lastAIStopClass = msgClass
            order.lastAIStopText = msgText
            ADUtils.log("Order #%d AI job stopped (veh=%d, class=%s, msg=%s)",
                order.id or 0, vehId, msgClass ~= "" and msgClass or "?", msgText ~= "" and msgText or "-")
            break
        end
    end
end

function ADDirectorManager:reset()
    self.orders = {}
    self.nextOrderId = 1
    self.farmSettings = {}
    self.farmStats = {}
    self.workerStats = {}
    self.templates = {}
    self.auditLog = {}
    self.alerts = {}
    self.followPairs = {}
    self.peakPrices = {}
    self.elapsedMs = 0
    self.husbandryElapsedMs = 0
    self.expandElapsedMs = 0
    self.caseiroElapsedMs = 0
    self.followElapsedMs = 0
    self.lastInterestDay = 0
    self.lastSyncMs = 0
    self.dirty = false
end

function ADDirectorManager:getFarmStats(farmId)
    local fid = farmId or 1
    if self.farmStats[fid] == nil then
        self.farmStats[fid] = {
            careActions = 0,
            careCost = 0,
            maintCost = 0,
            loanBalance = 0,
            prodRev = 0,
        }
    end
    return self.farmStats[fid]
end

function ADDirectorManager:getFarmSettings(farmId)
    local fid = farmId or 1
    if self.farmSettings[fid] == nil then
        self.farmSettings[fid] = {
            farmId = fid,
            logisticsMode = ADConstants.MODE.REALISTIC,
            maxWorkers = ADConstants.DEFAULT_MAX_WORKERS,
            hourlyWage = ADConstants.DEFAULT_HOURLY_WAGE,
            freightPct = ADConstants.DEFAULT_FREIGHT_PCT,
            subsidyPct = 0,
            speedLimitKmh = 32,
            allowContractor = false,
            autoRent = false,
            doubleFertilize = true,
            autoWeed = true,
            autoLime = true,
            autoMaintenance = true,
            autoAnimals = true,
            autoSellProductions = false,
            autoExpand = false,
            cropRotation = false,
            caseiroEnabled = false,
            caseiroGoal = ADConstants.CASEIRO_GOAL.BALANCED,
            showHud = true,
        }
    end
    return self.farmSettings[fid]
end

function ADDirectorManager:setFarmSettings(farmId, settings, noEventSend, actorName)
    local s = self:getFarmSettings(farmId)
    s.logisticsMode = ADUtils.clamp(math.floor(tonumber(settings.logisticsMode) or s.logisticsMode), 1, 3)
    s.maxWorkers = ADUtils.clamp(math.floor(tonumber(settings.maxWorkers) or s.maxWorkers), 1, 20)
    s.hourlyWage = ADUtils.clamp(math.floor(tonumber(settings.hourlyWage) or s.hourlyWage), 0, 50000)
    s.freightPct = ADUtils.clamp(math.floor(tonumber(settings.freightPct) or s.freightPct), 0, 30)
    s.subsidyPct = ADUtils.clamp(math.floor(tonumber(settings.subsidyPct) or s.subsidyPct), 0, 50)
    s.speedLimitKmh = ADUtils.clamp(math.floor(tonumber(settings.speedLimitKmh) or s.speedLimitKmh), 15, 60)
    s.allowContractor = settings.allowContractor == true
    s.autoRent = settings.autoRent == true
    s.doubleFertilize = settings.doubleFertilize ~= false
    s.autoWeed = settings.autoWeed ~= false
    s.autoLime = settings.autoLime ~= false
    s.autoMaintenance = settings.autoMaintenance ~= false
    s.autoAnimals = settings.autoAnimals ~= false
    s.autoSellProductions = settings.autoSellProductions == true
    s.autoExpand = settings.autoExpand == true
    s.cropRotation = settings.cropRotation == true
    s.caseiroEnabled = settings.caseiroEnabled == true
    s.caseiroGoal = ADUtils.clamp(math.floor(tonumber(settings.caseiroGoal) or s.caseiroGoal or 1), 1, 3)
    s.showHud = settings.showHud ~= false

    if farmId == ADUtils.getLocalFarmId() then
        self.localHudVisible = s.showHud
    end

    if g_server ~= nil then
        ADFleetService.applySpeedLimit(farmId, s.speedLimitKmh)
        if actorName ~= nil then
            self:addAudit(actorName, string.format("Config F%d atualizada", farmId))
        end
        if not noEventSend then
            self:broadcastFullSync()
        end
    end
end

function ADDirectorManager:addAudit(actor, text)
    local entry = {
        time = ADAdminService.getCurrentDayAndTimeStr(),
        actor = tostring(actor or "System"),
        text = tostring(text or ""),
    }
    table.insert(self.auditLog, 1, entry)
    while #self.auditLog > ADConstants.MAX_AUDIT_LOG do
        table.remove(self.auditLog)
    end
    self.dirty = true
end

function ADDirectorManager:addAlert(text, level)
    table.insert(self.alerts, 1, {
        text = tostring(text or ""),
        level = level or 1,
    })
    while #self.alerts > ADConstants.MAX_ALERTS do
        table.remove(self.alerts)
    end
    self.dirty = true
end

function ADDirectorManager:recordWorkerMetric(farmId, workerName, revenueDelta, costDelta, haDelta, cycleDelta)
    local fid = farmId or 1
    local wn = tostring(workerName or "Auto")
    self.workerStats[fid] = self.workerStats[fid] or {}
    local ws = self.workerStats[fid][wn] or { revenue = 0, cost = 0, ha = 0, cycles = 0 }
    ws.revenue = ws.revenue + (revenueDelta or 0)
    ws.cost = ws.cost + (costDelta or 0)
    ws.ha = ws.ha + (haDelta or 0)
    ws.cycles = ws.cycles + (cycleDelta or 0)
    self.workerStats[fid][wn] = ws
end

function ADDirectorManager:getWorkerRanking(farmId)
    local list = {}
    local tbl = self.workerStats[farmId] or {}
    for name, ws in pairs(tbl) do
        table.insert(list, {
            name = name,
            revenue = ws.revenue or 0,
            cost = ws.cost or 0,
            profit = (ws.revenue or 0) - (ws.cost or 0),
            ha = ws.ha or 0,
            cycles = ws.cycles or 0,
        })
    end
    table.sort(list, function(a, b)
        return a.profit > b.profit
    end)
    return list
end

function ADDirectorManager:getTemplates(farmId)
    self.templates[farmId] = self.templates[farmId] or {}
    return self.templates[farmId]
end

function ADDirectorManager:saveTemplate(farmId, cropName, cycleType, sellStrategy, autoRepeat, actorName)
    local list = self:getTemplates(farmId)
    while #list >= ADConstants.MAX_TEMPLATES do
        table.remove(list, 1)
    end
    table.insert(list, {
        cropName = string.upper(cropName or "WHEAT"),
        cycleType = cycleType or 1,
        sellStrategy = sellStrategy or 1,
        autoRepeat = autoRepeat == true,
    })
    self:addAudit(actorName, "Template salvo: " .. tostring(cropName))
    self:broadcastFullSync()
end

function ADDirectorManager:deleteTemplate(farmId, idx)
    local list = self:getTemplates(farmId)
    if idx ~= nil and idx >= 1 and idx <= #list then
        table.remove(list, idx)
        self.dirty = true
        self:broadcastFullSync()
    end
end

function ADDirectorManager:applySubsidy(farmId, rawCost, settings)
    local pct = settings ~= nil and (settings.subsidyPct or 0) or 0
    if pct <= 0 or rawCost <= 0 then
        return rawCost
    end
    return rawCost * (1.0 - pct / 100.0)
end

function ADDirectorManager:countRunningOrders(farmId)
    local count = 0
    for _, order in pairs(self.orders) do
        if order.farmId == farmId
            and order.state ~= ADConstants.STATE.QUEUED
            and order.state ~= ADConstants.STATE.WAITING_SEASON
            and order.state ~= ADConstants.STATE.WAITING_GROWTH
            and order.state ~= ADConstants.STATE.WAITING_PRICE
            and order.state ~= ADConstants.STATE.COMPLETED
            and order.state ~= ADConstants.STATE.CANCELLED
            and order.state ~= ADConstants.STATE.PAUSED
            and order.state ~= ADConstants.STATE.ERROR
        then
            count = count + 1
        end
    end
    return count
end

function ADDirectorManager:hasActiveOrderOnField(farmId, fieldId)
    if fieldId == nil or fieldId <= 0 then
        return false
    end
    for _, order in pairs(self.orders) do
        if order.farmId == farmId
            and order.fieldId == fieldId
            and order.state ~= ADConstants.STATE.COMPLETED
            and order.state ~= ADConstants.STATE.CANCELLED
        then
            return true
        end
    end
    return false
end

function ADDirectorManager:getBusyVehicleIds()
    local busy = {}
    for _, order in pairs(self.orders) do
        if order.state ~= ADConstants.STATE.COMPLETED
            and order.state ~= ADConstants.STATE.CANCELLED
            and order.state ~= ADConstants.STATE.PAUSED
        then
            if order.activeVehicleId ~= nil and order.activeVehicleId > 0 then
                busy[order.activeVehicleId] = true
            end
            if order.pendingImplementId ~= nil and order.pendingImplementId > 0 then
                busy[order.pendingImplementId] = true
            end
        end
    end
    for _, pair in pairs(self.followPairs) do
        if pair ~= nil and pair.followerId ~= nil and pair.followerId > 0 then
            busy[pair.followerId] = true
        end
    end
    return busy
end

function ADDirectorManager:getOrdersForFarm(farmId)
    local list = {}
    for _, order in pairs(self.orders) do
        if order.farmId == farmId then
            table.insert(list, order)
        end
    end
    table.sort(list, function(a, b)
        return (a.id or 0) < (b.id or 0)
    end)
    return list
end

function ADDirectorManager:getActiveOrdersForFarm(farmId)
    local list = {}
    for _, order in pairs(self.orders) do
        if order.farmId == farmId
            and order.state ~= ADConstants.STATE.COMPLETED
            and order.state ~= ADConstants.STATE.CANCELLED
        then
            table.insert(list, order)
        end
    end
    table.sort(list, function(a, b)
        return (a.id or 0) < (b.id or 0)
    end)
    return list
end

function ADDirectorManager:getFarmTotals(farmId)
    local stats = self:getFarmStats(farmId)
    local totals = {
        activeOrders = 0,
        completedCycles = 0,
        totalCost = (stats.careCost or 0) + (stats.maintCost or 0),
        totalRevenue = (stats.prodRev or 0),
        netProfit = 0,
        totalHarvestLiters = 0,
        careActions = stats.careActions or 0,
        careCost = stats.careCost or 0,
        maintCost = stats.maintCost or 0,
        loanBalance = stats.loanBalance or 0,
        prodRev = stats.prodRev or 0,
    }
    for _, o in pairs(self.orders) do
        if o.farmId == farmId then
            if o.state ~= ADConstants.STATE.COMPLETED and o.state ~= ADConstants.STATE.CANCELLED then
                totals.activeOrders = totals.activeOrders + 1
            end
            totals.completedCycles = totals.completedCycles + (o.cyclesCompleted or 0)
            local cost = (o.seedCost or 0) + (o.fertilizerCost or 0) + (o.wageCost or 0) + (o.contractorCost or 0) + (o.freightCost or 0)
            totals.totalCost = totals.totalCost + cost
            totals.totalRevenue = totals.totalRevenue + (o.revenue or 0)
            totals.totalHarvestLiters = totals.totalHarvestLiters + (o.harvestLiters or 0)
        end
    end
    totals.netProfit = totals.totalRevenue - totals.totalCost
    return totals
end

function ADDirectorManager:createOrder(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat, actorName)
    if g_server == nil then
        return nil, "not_server"
    end

    local field = nil
    local areaHa = 1.0
    local resolvedCrop = string.upper(cropName or "WHEAT")

    if cycleType ~= ADConstants.CYCLE.SELL_FROM_SILO and cycleType ~= ADConstants.CYCLE.BALE_AND_COLLECT then
        field = ADFieldJobService.getFieldById(fieldId)
        if field == nil then
            return nil, "invalid_field"
        end
        local owner = ADFieldJobService.getFieldOwnerFarmId(field)
        if owner ~= farmId then
            return nil, "field_not_owned"
        end
        if self:hasActiveOrderOnField(farmId, fieldId) then
            return nil, "field_already_ordered"
        end
        areaHa = field.fieldArea or 1.0

        if cycleType == ADConstants.CYCLE.HARVEST_ONLY then
            local info = ADFieldJobService.inspectField(field)
            if info.hasCrop and info.cropName ~= nil then
                resolvedCrop = string.upper(info.cropName)
            end
        end
    end

    local id = self.nextOrderId
    self.nextOrderId = self.nextOrderId + 1

    local assignedName = (workerName ~= nil and workerName ~= "" and workerName ~= "AUTO")
        and workerName
        or ADUtils.getDefaultWorkerName(id)

    local resolvedCycle = cycleType or ADConstants.CYCLE.FULL_CYCLE
    local resolvedSell = sellStrategy or ADConstants.SELL.SELL_NOW
    if resolvedCycle == ADConstants.CYCLE.SELL_FROM_SILO and resolvedSell == ADConstants.SELL.STORE_ONLY then
        resolvedSell = ADConstants.SELL.SELL_NOW
    end
    local resolvedRepeat = (autoRepeat == true) and (resolvedCycle == ADConstants.CYCLE.FULL_CYCLE)

    local order = {
        id = id,
        farmId = farmId,
        fieldId = fieldId or 0,
        areaHa = areaHa,
        cropName = resolvedCrop,
        cycleType = resolvedCycle,
        sellStrategy = resolvedSell,
        autoRepeat = resolvedRepeat,
        workerName = assignedName,
        state = ADConstants.STATE.QUEUED,
        prevState = ADConstants.STATE.QUEUED,
        progress = 0,
        activeVehicleId = 0,
        activeVehicleName = "-",
        usingRealJob = false,
        usingRealDeliver = false,
        attachingPhase = false,
        pendingImplementId = 0,
        pendingRole = nil,
        deliverStationName = "",
        deliverPricePerLiter = 0,
        loadedOnTrailerLiters = 0,
        needsDispatch = false,
        realHarvestMeasured = false,
        fertPasses = 0,
        weedDone = false,
        limeDone = false,
        retryCount = 0,
        stageTimerMs = 0,
        stageDurationMs = 15000,
        seedCost = 0,
        fertilizerCost = 0,
        wageCost = 0,
        contractorCost = 0,
        freightCost = 0,
        harvestLiters = 0,
        revenue = 0,
        lastNote = "",
        cyclesCompleted = 0,
    }

    self.orders[id] = order
    self:addAudit(actorName or "Player", string.format("Criou ordem #%d (%s)", id, resolvedCrop))
    self:broadcastFullSync()
    return order, nil
end

function ADDirectorManager:applyOrderAction(farmId, orderId, action, actorName)
    if g_server == nil then
        return false
    end

    if action == ADConstants.ACTION.CLEAR_DONE then
        local removed = false
        for id, order in pairs(self.orders) do
            if order.farmId == farmId and (order.state == ADConstants.STATE.COMPLETED or order.state == ADConstants.STATE.CANCELLED) then
                self.orders[id] = nil
                removed = true
            end
        end
        if removed then
            self:addAudit(actorName, "Limpou ordens concluidas")
            self:broadcastFullSync()
        end
        return removed
    elseif action == ADConstants.ACTION.PAUSE_ALL then
        local changed = false
        for _, order in pairs(self.orders) do
            if order.farmId == farmId
                and order.state ~= ADConstants.STATE.PAUSED
                and order.state ~= ADConstants.STATE.COMPLETED
                and order.state ~= ADConstants.STATE.CANCELLED
            then
                order.prevState = order.state
                order.state = ADConstants.STATE.PAUSED
                if order.activeVehicleId > 0 then
                    ADFieldJobService.stopVehicleAI(ADFieldJobService.getVehicleById(order.activeVehicleId))
                    self:releaseVehicle(order)
                end
                order.needsDispatch = true
                changed = true
            end
        end
        if changed then
            self:addAudit(actorName, "Pausou todas as ordens")
            self:broadcastFullSync()
        end
        return changed
    elseif action == ADConstants.ACTION.RESUME_ALL then
        local changed = false
        for _, order in pairs(self.orders) do
            if order.farmId == farmId and (order.state == ADConstants.STATE.PAUSED or order.state == ADConstants.STATE.ERROR) then
                order.state = (order.prevState ~= nil and order.prevState ~= ADConstants.STATE.PAUSED and order.prevState ~= ADConstants.STATE.ERROR)
                    and order.prevState or ADConstants.STATE.QUEUED
                order.lastNote = ""
                order.retryCount = 0
                order.stageTimerMs = 0
                order.needsDispatch = true
                changed = true
            end
        end
        if changed then
            self:addAudit(actorName, "Retomou todas as ordens")
            self:broadcastFullSync()
        end
        return changed
    end

    local order = self.orders[orderId]
    if order == nil or order.farmId ~= farmId then
        return false
    end

    if action == ADConstants.ACTION.PAUSE then
        if order.state ~= ADConstants.STATE.PAUSED
            and order.state ~= ADConstants.STATE.COMPLETED
            and order.state ~= ADConstants.STATE.CANCELLED
        then
            order.prevState = order.state
            order.state = ADConstants.STATE.PAUSED
            if order.activeVehicleId > 0 then
                ADFieldJobService.stopVehicleAI(ADFieldJobService.getVehicleById(order.activeVehicleId))
                self:releaseVehicle(order)
            end
            order.needsDispatch = true
            self:addAudit(actorName, string.format("Pausou #%d", orderId))
            self:broadcastFullSync()
            return true
        end
    elseif action == ADConstants.ACTION.RESUME then
        if order.state == ADConstants.STATE.PAUSED or order.state == ADConstants.STATE.ERROR then
            order.state = (order.prevState ~= nil and order.prevState ~= ADConstants.STATE.PAUSED and order.prevState ~= ADConstants.STATE.ERROR)
                and order.prevState or ADConstants.STATE.QUEUED
            order.lastNote = ""
            order.retryCount = 0
            order.stageTimerMs = 0
            order.needsDispatch = true
            self:addAudit(actorName, string.format("Retomou #%d", orderId))
            self:broadcastFullSync()
            return true
        end
    elseif action == ADConstants.ACTION.CANCEL then
        if order.activeVehicleId > 0 then
            local v = ADFieldJobService.getVehicleById(order.activeVehicleId)
            ADFieldJobService.stopVehicleAI(v)
        end
        self:releaseVehicle(order)
        order.state = ADConstants.STATE.CANCELLED
        order.progress = 0
        self:addAudit(actorName, string.format("Cancelou #%d", orderId))
        self:broadcastFullSync()
        return true
    end
    return false
end

function ADDirectorManager:releaseVehicle(order)
    order.activeVehicleId = 0
    order.activeVehicleName = "-"
    order.usingRealJob = false
    order.usingCustomPilot = false
    order.usingRealDeliver = false
    order.attachingPhase = false
    order.pendingImplementId = 0
    order.pendingRole = nil
    order.activeJobRef = nil
    order.lastAIStopClass = nil
    order.lastAIStopText = nil
end

function ADDirectorManager:setOrderState(order, newState, progress, note)
    if order.state ~= newState then
        order.prevState = order.state
        order.state = newState
        order.stageTimerMs = 0
        order.retryCount = 0
        order.needsDispatch = false
        self.dirty = true
    end
    if progress ~= nil then
        order.progress = ADUtils.clamp(math.floor(progress + 0.5), 0, 100)
    end
    if note ~= nil then
        order.lastNote = note
    end
end

function ADDirectorManager:updateMarketPeaks()
    for _, name in ipairs(ADConstants.PREFERRED_CROPS) do
        local best = ADLogisticsService.findBestSellingStation(name)
        if best ~= nil and best.pricePerLiter > 0 then
            local prev = self.peakPrices[name] or 0
            if best.pricePerLiter > prev then
                self.peakPrices[name] = best.pricePerLiter
                if prev > 0 then
                    self:addAlert(string.format("Pico %s: %d/1k", ADUtils.getFillTypeTitle(name), math.floor(best.pricePerLiter * 1000)), 3)
                end
            end
        end
    end
end

function ADDirectorManager:chargeStageWage(order, dtMs, settings)
    if settings.hourlyWage <= 0 then
        return
    end
    local hours = dtMs / 3600000.0
    local wage = self:applySubsidy(order.farmId, settings.hourlyWage * hours, settings)
    if wage >= 0.01 then
        ADUtils.addMoney(-wage, order.farmId, "WAGE")
        order.wageCost = order.wageCost + wage
        self:recordWorkerMetric(order.farmId, order.workerName, 0, wage, 0, 0)
    end
end

function ADDirectorManager:maintainActiveVehicle(order, vehicle, settings)
    if not settings.autoMaintenance or vehicle == nil then
        return
    end
    local fuelCost = ADMaintenanceService.checkAndRefuel(vehicle, order.farmId, settings.freightPct)
    local repairCost = ADMaintenanceService.checkAndRepairTree(vehicle, order.farmId)
    local total = self:applySubsidy(order.farmId, (fuelCost or 0) + (repairCost or 0), settings)
    if total > 0 then
        local st = self:getFarmStats(order.farmId)
        st.maintCost = (st.maintCost or 0) + total
        self.dirty = true
    end
end

function ADDirectorManager:roleForState(state)
    if state == ADConstants.STATE.PREPARE_SOIL then return "SOIL_PREP", 0.8 end
    if state == ADConstants.STATE.PLANTING then return "PLANT", 0.9 end
    if state == ADConstants.STATE.FERTILIZING then return "FERTILIZE", 0.6 end
    if state == ADConstants.STATE.LIMING then return "LIME", 0.6 end
    if state == ADConstants.STATE.WEEDING then return "WEED", 0.5 end
    if state == ADConstants.STATE.HARVESTING then return "HARVEST", 1.0 end
    return nil, 1.0
end

function ADDirectorManager:beginFieldStage(order, settings, role, durationFactor, preselectedVehicle)
    order.needsDispatch = false
    local field = ADFieldJobService.getFieldById(order.fieldId)
    local fx, fz = nil, nil
    if field ~= nil then
        fx, fz = ADFieldJobService.getFieldCenter(field)
    end

    local busy = self:getBusyVehicleIds()
    local match = nil
    if preselectedVehicle ~= nil then
        match = {
            vehicle = preselectedVehicle,
            needsAttach = false,
            displayName = ADFieldJobService.getVehicleDisplayName(preselectedVehicle),
        }
    else
        match = ADFieldJobService.findBestEquipmentForRole(
            order.farmId, role, order.cropName, busy, fx, fz, true
        )
    end

    local vehicle = match ~= nil and match.vehicle or nil

    -- Handle unattached implement pairing (smooth auto-attach <= 15m, or drive NPC over via AIJobGoTo)
    local attachRadius = ADConstants.AUTO_ATTACH_RADIUS_M or 15
    if match ~= nil and match.needsAttach and match.implement ~= nil and field ~= nil and settings.logisticsMode ~= ADConstants.MODE.MANAGER then
        local impl = match.implement
        local pairDist = match.pairDistance or math.huge
        if pairDist <= attachRadius then
            local attached, aErr = ADFieldJobService.tryAttachImplement(vehicle, impl, order.farmId)
            if attached then
                ADUtils.log("Order #%d auto-attached %s to %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), ADFieldJobService.getVehicleDisplayName(vehicle))
                order.lastNote = ADUtils.formatText("ad_msg_attached_impl", ADFieldJobService.getVehicleDisplayName(impl))
                match.needsAttach = false
            else
                ADUtils.warn("Order #%d could not auto-attach %s: %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), tostring(aErr))
            end
        else
            local ix, _, iz = ADFieldJobService.getEntityWorldPos(impl)
            if ix ~= nil and iz ~= nil then
                local goJob, goErr = nil, nil
                if ADFieldPilot ~= nil then
                    goJob, goErr = ADFieldPilot.startGoTo(order.id, vehicle, ix, iz, math.max(5, attachRadius - 2), 20)
                else
                    goJob, goErr = ADFieldJobService.startGoToJob(vehicle, ix, iz, 0, order.farmId)
                end
                if goJob ~= nil then
                    order.activeVehicleId = vehicle.id or 0
                    order.activeVehicleName = match.displayName
                    order.activeJobRef = goJob
                    order.lastAIStopClass = nil
                    order.lastAIStopText = nil
                    order.attachingPhase = true
                    order.pendingImplementId = impl.id or 0
                    order.pendingRole = role
                    order.usingRealJob = false
                    order.usingCustomPilot = (ADFieldPilot ~= nil)
                    order.stageTimerMs = 0
                    order.lastNote = ADUtils.formatText("ad_msg_going_to_impl", ADFieldJobService.getVehicleDisplayName(impl))
                    self.dirty = true
                    return true
                else
                    ADUtils.warn("Order #%d pilot GoTo implement failed: %s", order.id, tostring(goErr))
                end
            end
        end
    end

    if vehicle ~= nil and field ~= nil and not (match ~= nil and match.needsAttach) and not (match ~= nil and match.missingHeader) and settings.logisticsMode ~= ADConstants.MODE.MANAGER then
        if role == "WEED" and not ADFieldJobService.isMechanicalWeeder(vehicle) then
            local okHerb, _, _, hCost = ADLogisticsService.acquireAndLoadSupply(
                order.farmId, { "HERBICIDE" }, order.areaHa * 250, vehicle, settings.freightPct
            )
            if okHerb then
                order.fertilizerCost = (order.fertilizerCost or 0) + (hCost or 0)
            end
        elseif role == "LIME" then
            local okLime, _, _, lCost = ADLogisticsService.acquireAndLoadSupply(
                order.farmId, { "LIME" }, order.areaHa * 2800, vehicle, settings.freightPct
            )
            if okLime then
                order.fertilizerCost = (order.fertilizerCost or 0) + (lCost or 0)
            end
        end

        self:maintainActiveVehicle(order, vehicle, settings)

        -- Set tracking fields BEFORE starting the pilot
        order.activeVehicleId = vehicle.id or 0
        order.activeVehicleName = ADFieldJobService.getVehicleDisplayName(vehicle)
        order.usingRealJob = true
        order.usingCustomPilot = (ADFieldPilot ~= nil)
        order.attachingPhase = false
        order.pendingImplementId = 0
        order.pendingRole = nil
        order.lastAIStopClass = nil
        order.lastAIStopText = nil

        local job, err = nil, nil
        if ADFieldPilot ~= nil then
            job, err = ADFieldPilot.startFieldWork(order.id, vehicle, field, role, order.cropName, order.farmId)
        else
            job, err = ADFieldJobService.startFieldWorkJob(vehicle, field, order.farmId, order.cropName, role, order.retryCount or 0)
        end

        if job ~= nil then
            order.activeJobRef = job
            order.stageTimerMs = 0
            order.lastNote = order.activeVehicleName
            self.dirty = true
            return true
        else
            self:releaseVehicle(order)
            ADUtils.warn("Order #%d ADFieldPilot (%s) failed: %s", order.id, role, tostring(err))
            -- In REALISTIC mode, NEVER silently fall back to an invisible background timer!
            if settings.logisticsMode == ADConstants.MODE.REALISTIC
                or (settings.logisticsMode ~= ADConstants.MODE.MANAGER and not settings.allowContractor and not settings.autoRent)
            then
                local realMsg = ADUtils.formatText("ad_msg_ai_failed", role, tostring(err))
                self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                return false
            end
        end
    end

    -- Simulated timer fallback ONLY allowed outside REALISTIC mode (explicit Manager mode, or Hybrid+Contractor/AutoRent)
    if settings.logisticsMode == ADConstants.MODE.MANAGER
        or (settings.logisticsMode ~= ADConstants.MODE.REALISTIC and (settings.allowContractor or settings.autoRent))
    then
        if vehicle == nil and (settings.allowContractor or settings.autoRent) then
            local rate = settings.autoRent and ADConstants.RENTAL_FEE_PER_HA or ADConstants.CONTRACTOR_FEE_PER_HA
            local fee = self:applySubsidy(order.farmId, order.areaHa * rate, settings)
            if ADUtils.getFarmMoney(order.farmId) < fee then
                self:addAlert(ADUtils.getText("ad_msg_no_money"), 2)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_money"))
                return false
            end
            ADUtils.addMoney(-fee, order.farmId, "CONTRACTOR")
            order.contractorCost = order.contractorCost + fee
            self:recordWorkerMetric(order.farmId, order.workerName, 0, fee, 0, 0)
            order.activeVehicleName = settings.autoRent and "Aluguel Auto" or "Contractor"
        elseif vehicle ~= nil then
            order.activeVehicleName = ADFieldJobService.getVehicleDisplayName(vehicle)
        else
            order.activeVehicleName = "Auto"
        end
        order.usingRealJob = false
        local baseMs = math.max(12000, (order.areaHa / ADConstants.DEFAULT_SIM_SPEED_HA_PER_HOUR) * 60000 * (durationFactor or 1.0))
        order.stageDurationMs = math.min(baseMs, 90000)
        order.stageTimerMs = 0
        self.dirty = true
        return true
    end

    if role == "WEED" then
        order.weedDone = true
        self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, order.progress, "Weed skipped")
        return false
    end
    if order.state == ADConstants.STATE.LIMING then
        order.limeDone = true
        self:setOrderState(order, ADConstants.STATE.QUEUED, 10, "Lime skipped")
        return false
    end
    if role == "FERTILIZE" then
        order.fertPasses = math.max(order.fertPasses or 0, 2)
        if order.cycleType == ADConstants.CYCLE.PLANT_ONLY then
            self:finishOrderOrRepeat(order, ADUtils.getText("ad_msg_fert_skipped"))
        else
            self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, ADUtils.getText("ad_msg_fert_skipped"))
        end
        return false
    end

    if match ~= nil and match.missingHeader then
        local realMsg = ADUtils.formatText("ad_msg_ai_failed", role, "missing_header")
        self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
        self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
        return false
    end

    self:addAlert(string.format("#%d: %s", order.id, ADUtils.getText("ad_msg_no_machine")), 2)
    self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_machine"))
    return false
end

function ADDirectorManager:unloadCombineIfNeeded(order, vehicle, forceDrain)
    if vehicle == nil then
        return 0
    end
    local _, _, lvl, cap, _, ftName = ADFieldJobService.getCombineGrainTank(vehicle)
    if cap <= 0 or lvl <= 0 then
        return 0
    end
    if not forceDrain and (lvl / cap) < ADConstants.COMBINE_UNLOAD_THRESHOLD then
        return 0
    end
    local drained, drainedName = ADFieldJobService.drainCombineGrainTank(vehicle, order.farmId)
    if drained > 0 then
        order.harvestLiters = (order.harvestLiters or 0) + drained
        order.realHarvestMeasured = true
        if drainedName ~= nil and drainedName ~= "" then
            order.cropName = string.upper(drainedName)
        end
        order.lastNote = string.format("%d L", math.floor(order.harvestLiters))
        self.dirty = true
    end
    return drained
end

-- Send the NPC driving `vehicle` back to the farm yard/garage cleanly after completing work.
function ADDirectorManager:startReturnHome(order, vehicle, finishNote)
    if vehicle == nil or ADFleetService == nil or ADFieldJobService == nil then
        self:releaseVehicle(order)
        self:finishOrderOrRepeat(order, finishNote)
        return false
    end
    local hx, hz = ADFleetService.getFarmHomePosition(order.farmId)
    if ADRouteSystem ~= nil and order.fieldId ~= nil and order.fieldId > 0 then
        local savedRoute = ADRouteSystem.getRoute(order.farmId, order.fieldId)
        if savedRoute ~= nil and savedRoute.parkPt ~= nil then
            hx, hz = savedRoute.parkPt.x, savedRoute.parkPt.z
        end
    end
    local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
    local dist = ADFieldJobService.getDistance2D(vx, vz, hx, hz)
    -- Already near the park/garage point: complete right away
    if dist <= 18 then
        self:releaseVehicle(order)
        self:finishOrderOrRepeat(order, finishNote)
        return false
    end

    local job = nil
    if ADFieldPilot ~= nil then
        job = ADFieldPilot.startGoTo(order.id, vehicle, hx, hz, 10, 22)
    else
        job = ADFieldJobService.startGoToJob(vehicle, hx, hz, 0, order.farmId)
    end
    if job == nil then
        self:releaseVehicle(order)
        self:finishOrderOrRepeat(order, finishNote)
        return false
    end

    order.activeVehicleId = vehicle.id or 0
    order.activeVehicleName = ADFieldJobService.getVehicleDisplayName(vehicle)
    order.usingRealJob = false
    order.usingCustomPilot = (ADFieldPilot ~= nil)
    order.usingRealDeliver = false
    order.attachingPhase = false
    order.pendingImplementId = 0
    order.pendingRole = nil
    order.returnFinishNote = finishNote or "OK"
    self:setOrderState(order, ADConstants.STATE.RETURNING_HOME, 96, order.activeVehicleName)
    self.dirty = true
    return true
end

function ADDirectorManager:tryStartRealDelivery(order, settings, preselectedVehicle)
    if settings.logisticsMode == ADConstants.MODE.MANAGER then
        return false, "manager_mode"
    end

    local targetStation = nil
    local stationName = ""
    local pricePerLiter = 0
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(order.cropName)

    if order.sellStrategy == ADConstants.SELL.SELL_NOW or order.deliverForceSellNow then
        local best = ADLogisticsService.findBestSellingStation(order.cropName)
        if best ~= nil and best.station ~= nil then
            targetStation = best.station
            stationName = best.name
            pricePerLiter = best.pricePerLiter
        end
    else
        targetStation = ADLogisticsService.findFarmUnloadingStation(order.farmId, order.cropName)
        stationName = "Farm Silo"
    end

    if targetStation == nil or fillTypeIdx == nil then
        return false, "missing_station"
    end

    local field = ADFieldJobService.getFieldById(order.fieldId)
    local fx, fz = nil, nil
    if field ~= nil then
        fx, fz = ADFieldJobService.getFieldCenter(field)
    end
    local busy = self:getBusyVehicleIds()
    local match = nil
    if preselectedVehicle ~= nil then
        match = {
            vehicle = preselectedVehicle,
            needsAttach = false,
            displayName = ADFieldJobService.getVehicleDisplayName(preselectedVehicle),
        }
    else
        match = ADFieldJobService.findBestEquipmentForRole(order.farmId, "TRAILER", order.cropName, busy, fx, fz, true)
    end

    if match == nil or match.vehicle == nil then
        return false, "no_trailer"
    end

    local trailerVeh = match.vehicle

    -- Pair & hitch an unattached farm trailer realistically (smooth auto-attach <= 15m, or drive NPC over via ADFieldPilot)
    local attachRadius = ADConstants.AUTO_ATTACH_RADIUS_M or 15
    if match.needsAttach and match.implement ~= nil then
        local impl = match.implement
        local pairDist = match.pairDistance or math.huge
        if pairDist <= attachRadius then
            local attached, aErr = ADFieldJobService.tryAttachImplement(trailerVeh, impl, order.farmId)
            if not attached then
                ADUtils.warn("Order #%d could not auto-attach trailer %s: %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), tostring(aErr))
                return false, tostring(aErr or "attach_failed")
            end
        else
            local ix, _, iz = ADFieldJobService.getEntityWorldPos(impl)
            if ix ~= nil and iz ~= nil then
                local goJob, goErr = nil, nil
                if ADFieldPilot ~= nil then
                    goJob, goErr = ADFieldPilot.startGoTo(order.id, trailerVeh, ix, iz, math.max(5, attachRadius - 2), 22)
                else
                    goJob, goErr = ADFieldJobService.startGoToJob(trailerVeh, ix, iz, 0, order.farmId)
                end
                if goJob ~= nil then
                    order.activeVehicleId = trailerVeh.id or 0
                    order.activeVehicleName = match.displayName
                    order.activeJobRef = goJob
                    order.lastAIStopClass = nil
                    order.lastAIStopText = nil
                    order.attachingPhase = true
                    order.pendingImplementId = impl.id or 0
                    order.pendingRole = "TRAILER"
                    order.usingRealJob = false
                    order.usingCustomPilot = (ADFieldPilot ~= nil)
                    order.usingRealDeliver = false
                    order.stageTimerMs = 0
                    order.lastNote = ADUtils.formatText("ad_msg_going_to_impl", ADFieldJobService.getVehicleDisplayName(impl))
                    self.dirty = true
                    return true, nil
                end
                return false, tostring(goErr or "goto_failed")
            end
            return false, "no_trailer"
        end
    end

    self:maintainActiveVehicle(order, trailerVeh, settings)

    local loadQty = order.harvestLiters
    local pulledFromSilo = 0
    if order.cycleType == ADConstants.CYCLE.SELL_FROM_SILO or order.deliverFromSilo then
        pulledFromSilo = ADLogisticsService.takeFromFarmStorage(order.farmId, order.cropName, loadQty)
        if pulledFromSilo <= 0 then
            return false, "silo_empty"
        end
        loadQty = pulledFromSilo
    end

    local loaded = ADLogisticsService.loadTrailer(order.farmId, trailerVeh, order.cropName, loadQty)
    if loaded <= 0 then
        if pulledFromSilo > 0 then
            ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, pulledFromSilo)
        end
        return false, "load_trailer_failed"
    end
    -- Refund any excess pulled from silo that did not fit into this trailer trip
    if pulledFromSilo > loaded then
        ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, pulledFromSilo - loaded)
    end

    order.activeVehicleId = trailerVeh.id or 0
    order.activeVehicleName = ADFieldJobService.getVehicleDisplayName(trailerVeh)
    order.usingRealDeliver = true
    order.attachingPhase = false
    order.pendingImplementId = 0
    order.pendingRole = nil
    order.lastAIStopClass = nil
    order.lastAIStopText = nil

    local job, err = ADLogisticsService.startDeliverJob(trailerVeh, order.farmId, targetStation, fillTypeIdx)
    if job == nil then
        ADLogisticsService.drainTrailer(order.farmId, trailerVeh, order.cropName)
        if pulledFromSilo > 0 then
            ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, loaded)
        end
        self:releaseVehicle(order)
        ADUtils.warn("Order #%d real AIJobDeliver failed: %s", order.id, tostring(err))
        return false, tostring(err or "deliver_failed")
    end

    order.activeJobRef = job
    order.deliverStationName = stationName
    order.deliverPricePerLiter = pricePerLiter
    order.loadedOnTrailerLiters = loaded
    order.stageTimerMs = 0
    order.lastNote = string.format("-> %s (%d L)", stationName, math.floor(loaded))
    self.dirty = true
    return true, nil
end

function ADDirectorManager:processOrder(order, dtMs)
    local settings = self:getFarmSettings(order.farmId)
    local st = order.state

    if st == ADConstants.STATE.PAUSED
        or st == ADConstants.STATE.COMPLETED
        or st == ADConstants.STATE.CANCELLED
        or st == ADConstants.STATE.ERROR
    then
        return
    end

    if order.needsDispatch then
        local role, durFactor = self:roleForState(st)
        if role ~= nil then
            self:beginFieldStage(order, settings, role, durFactor)
            return
        else
            order.needsDispatch = false
        end
    end

    -- Monitor active RETURNING_HOME trip (NPC driving machine back to farm yard/garage)
    if st == ADConstants.STATE.RETURNING_HOME then
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = order.activeVehicleId > 0 and ADFieldJobService.getVehicleById(order.activeVehicleId) or nil
        local pilotActive = (ADFieldPilot ~= nil and order.activeVehicleId > 0 and ADFieldPilot.isVehicleActive(order.activeVehicleId))
        local isAI = pilotActive or (vehicle ~= nil and vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive()) or false
        local arrived = false
        if vehicle ~= nil and ADFleetService ~= nil then
            local hx, hz = ADFleetService.getFarmHomePosition(order.farmId)
            local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
            arrived = ADFieldJobService.getDistance2D(vx, vz, hx, hz) <= 35
        end
        if vehicle == nil or arrived or not isAI or order.stageTimerMs >= 120000 then
            if isAI and vehicle ~= nil then
                ADFieldJobService.stopVehicleAI(vehicle)
            elseif ADFieldPilot ~= nil and order.activeVehicleId > 0 then
                ADFieldPilot.stopVehicle(order.activeVehicleId)
            end
            local note = order.returnFinishNote or "OK"
            order.returnFinishNote = nil
            self:releaseVehicle(order)
            self:finishOrderOrRepeat(order, note)
        end
        return
    end

    -- Monitor active GoTo trip to fetch & auto-attach an unattached implement/trailer
    if order.attachingPhase and order.activeVehicleId > 0 then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = ADFieldJobService.getVehicleById(order.activeVehicleId)
        local impl = ADFieldJobService.getVehicleById(order.pendingImplementId)
        local pendingRole = order.pendingRole or self:roleForState(st)
        if vehicle == nil or impl == nil then
            self:releaseVehicle(order)
            if pendingRole == "TRAILER" then
                local okDel, delErr = self:tryStartRealDelivery(order, settings)
                if not okDel and settings.logisticsMode == ADConstants.MODE.REALISTIC then
                    local realMsg = ADUtils.formatText("ad_msg_ai_failed", "TRAILER", tostring(delErr or "no_trailer"))
                    self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                    self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                end
            else
                self:beginFieldStage(order, settings, pendingRole, 1.0)
            end
            return
        end
        local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
        local ix, _, iz = ADFieldJobService.getEntityWorldPos(impl)
        local dist = ADFieldJobService.getDistance2D(vx, vz, ix, iz)
        local pilotJob = (ADFieldPilot ~= nil) and ADFieldPilot.getJob(order.activeVehicleId) or nil
        local pilotActive = (pilotJob ~= nil and pilotJob.status == ADFieldPilot.STATUS.RUNNING)
        local isAI = pilotActive or (vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive()) or false
        local attachRadius = ADConstants.AUTO_ATTACH_RADIUS_M or 15
        if dist <= attachRadius or not isAI then
            if isAI then
                ADFieldJobService.stopVehicleAI(vehicle)
            elseif pilotJob ~= nil and ADFieldPilot ~= nil then
                ADFieldPilot.stopVehicle(order.activeVehicleId)
            end
            if pilotJob ~= nil and pilotJob.status == ADFieldPilot.STATUS.STOPPED_BY_USER then
                self:releaseVehicle(order)
                order.prevState = st
                order.state = ADConstants.STATE.PAUSED
                order.needsDispatch = true
                order.lastNote = "Pausado (jogador)"
                self.dirty = true
                return
            end
            -- Never teleport an implement across the map if GoTo failed far away
            if dist > (attachRadius + 6) then
                local stopDetail = (pilotJob ~= nil and pilotJob.reason ~= nil and pilotJob.reason ~= "" and pilotJob.reason)
                    or (order.lastAIStopText ~= nil and order.lastAIStopText ~= "" and order.lastAIStopText)
                    or (order.lastAIStopClass ~= nil and order.lastAIStopClass ~= "" and order.lastAIStopClass)
                    or string.format("unreachable_implement_%dm", math.floor(dist))
                self:releaseVehicle(order)
                local realMsg = ADUtils.formatText("ad_msg_ai_failed", tostring(pendingRole), stopDetail)
                self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                return
            end
            local attached, aErr = ADFieldJobService.tryAttachImplement(vehicle, impl, order.farmId)
            order.attachingPhase = false
            order.pendingImplementId = 0
            order.pendingRole = nil
            if attached then
                ADUtils.log("Order #%d arrived & attached %s to %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), ADFieldJobService.getVehicleDisplayName(vehicle))
                if pendingRole == "TRAILER" then
                    local okDel, delErr = self:tryStartRealDelivery(order, settings, vehicle)
                    if not okDel and settings.logisticsMode == ADConstants.MODE.REALISTIC then
                        self:releaseVehicle(order)
                        local realMsg = ADUtils.formatText("ad_msg_ai_failed", "TRAILER", tostring(delErr))
                        self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                        self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                    end
                else
                    self:beginFieldStage(order, settings, pendingRole, 1.0, vehicle)
                end
            else
                ADUtils.warn("Order #%d arrived but could not attach %s: %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), tostring(aErr))
                self:releaseVehicle(order)
                local realMsg = ADUtils.formatText("ad_msg_ai_failed", tostring(pendingRole), tostring(aErr))
                self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
            end
        end
        return
    end

    if order.usingRealDeliver and order.activeVehicleId > 0 then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = ADFieldJobService.getVehicleById(order.activeVehicleId)
        if vehicle ~= nil then
            self:maintainActiveVehicle(order, vehicle, settings)
            -- Multi-compartment trailer edge case: if already loaded and stuck waiting for filling, skip straight to unload
            if order.activeJobRef ~= nil and order.activeJobRef.getCanSkipTask ~= nil and order.activeJobRef.skipCurrentTask ~= nil then
                local okSkip, canSkip = pcall(order.activeJobRef.getCanSkipTask, order.activeJobRef)
                if okSkip and canSkip == true then
                    pcall(order.activeJobRef.skipCurrentTask, order.activeJobRef)
                end
            end
        end
        local isAI = vehicle ~= nil and vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() or false
        local timedOut = (settings.logisticsMode == ADConstants.MODE.HYBRID) and (order.stageTimerMs >= ADConstants.LOGISTICS_TIMEOUT_MS)

        if not isAI or timedOut then
            if timedOut and vehicle ~= nil then
                ADFieldJobService.stopVehicleAI(vehicle)
                self:addAlert(string.format("#%d fallback entrega", order.id), 2)
            end
            local stopClass = order.lastAIStopClass or ""
            local stopText = order.lastAIStopText or ""
            local leftover = ADLogisticsService.drainTrailer(order.farmId, vehicle, order.cropName)
            if leftover > 0 and (order.cycleType == ADConstants.CYCLE.SELL_FROM_SILO or order.deliverFromSilo) then
                ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, leftover)
            end
            local physicallyDelivered = math.max(0, (order.loadedOnTrailerLiters or 0) - leftover)
            local remainingUnloaded = math.max(0, (order.harvestLiters or 0) - physicallyDelivered)
            local finishVeh = vehicle
            self:releaseVehicle(order)

            if (order.sellStrategy == ADConstants.SELL.SELL_NOW or order.deliverForceSellNow) and physicallyDelivered > 0 then
                local rev = physicallyDelivered * (order.deliverPricePerLiter or 0)
                order.revenue = (order.revenue or 0) + rev
                self:recordWorkerMetric(order.farmId, order.workerName, rev, 0, 0, 0)
            elseif order.sellStrategy == ADConstants.SELL.SELL_BEST_MONTH and not order.deliverForceSellNow and physicallyDelivered > 0 then
                order.storedForSaleLiters = (order.storedForSaleLiters or 0) + physicallyDelivered
            end

            order.harvestLiters = remainingUnloaded
            if remainingUnloaded > 1 then
                if settings.logisticsMode == ADConstants.MODE.REALISTIC and not timedOut then
                    -- Never loop infinitely if the trailer failed to unload anything (e.g. farm silo full or blocked trigger)
                    if physicallyDelivered <= 0 then
                        local reasonStr = (stopText ~= "" and stopText)
                            or (stopClass ~= "" and stopClass)
                            or "unload_failed_or_full"
                        local realMsg = ADUtils.formatText("ad_msg_ai_failed", "TRAILER", reasonStr)
                        self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                        self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                        return
                    end
                    local okNext, nextErr = self:tryStartRealDelivery(order, settings, finishVeh)
                    if okNext then
                        return
                    end
                    local realMsg = ADUtils.formatText("ad_msg_ai_failed", "TRAILER", tostring(nextErr))
                    self:addAlert(string.format("#%d: %s", order.id, realMsg), 2)
                    self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                    return
                end
                self:completeLogisticsDirect(order, settings)
            else
                if order.sellStrategy == ADConstants.SELL.SELL_BEST_MONTH and not order.deliverForceSellNow then
                    if finishVeh ~= nil and ADFleetService ~= nil then
                        local hx, hz = ADFleetService.getFarmHomePosition(order.farmId)
                        if ADFieldPilot ~= nil then
                            ADFieldPilot.startGoTo(0, finishVeh, hx, hz, 20, 22)
                        else
                            ADFleetService.sendVehicleGoTo(finishVeh, order.farmId, hx, hz, 0)
                        end
                    end
                    self:setOrderState(order, ADConstants.STATE.WAITING_PRICE, 92, order.deliverStationName)
                else
                    local doneMsg = string.format("%s (%d L)", order.deliverStationName, math.floor(physicallyDelivered))
                    if settings.logisticsMode == ADConstants.MODE.REALISTIC and finishVeh ~= nil then
                        self:startReturnHome(order, finishVeh, doneMsg)
                    else
                        self:finishOrderOrRepeat(order, doneMsg)
                    end
                end
            end
        end
        return
    end

    if order.usingRealJob and order.activeVehicleId > 0 then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = ADFieldJobService.getVehicleById(order.activeVehicleId)
        if vehicle ~= nil then
            self:maintainActiveVehicle(order, vehicle, settings)
        end

        if vehicle ~= nil and st == ADConstants.STATE.PLANTING then
            local okRefill, cost, reason = ADLogisticsService.checkAndTopUpVehicle(order.farmId, vehicle, { "SEEDS" }, settings.freightPct)
            local net = self:applySubsidy(order.farmId, cost or 0, settings)
            order.seedCost = (order.seedCost or 0) + net
            self:recordWorkerMetric(order.farmId, order.workerName, 0, net, 0, 0)
            if not okRefill then
                ADFieldJobService.stopVehicleAI(vehicle)
                self:releaseVehicle(order)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_" .. tostring(reason), tostring(reason)))
                return
            end
        elseif vehicle ~= nil and st == ADConstants.STATE.FERTILIZING then
            local okRefill, cost, reason = ADLogisticsService.checkAndTopUpVehicle(
                order.farmId, vehicle, { "FERTILIZER", "LIQUIDFERTILIZER" }, settings.freightPct
            )
            local net = self:applySubsidy(order.farmId, cost or 0, settings)
            order.fertilizerCost = (order.fertilizerCost or 0) + net
            self:recordWorkerMetric(order.farmId, order.workerName, 0, net, 0, 0)
            if not okRefill then
                ADFieldJobService.stopVehicleAI(vehicle)
                self:releaseVehicle(order)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_" .. tostring(reason), tostring(reason)))
                return
            end
        elseif vehicle ~= nil and st == ADConstants.STATE.WEEDING and not ADFieldJobService.isMechanicalWeeder(vehicle) then
            local _, cost = ADLogisticsService.checkAndTopUpVehicle(order.farmId, vehicle, { "HERBICIDE" }, settings.freightPct)
            order.fertilizerCost = (order.fertilizerCost or 0) + (cost or 0)
        elseif vehicle ~= nil and st == ADConstants.STATE.HARVESTING then
            self:unloadCombineIfNeeded(order, vehicle, false)
        end

        -- Mod-owned ADFieldPilot monitoring branch
        local pilotJob = (ADFieldPilot ~= nil) and ADFieldPilot.getJob(order.activeVehicleId) or nil
        if order.usingCustomPilot or pilotJob ~= nil then
            if pilotJob ~= nil and pilotJob.status == ADFieldPilot.STATUS.RUNNING then
                local p = ADUtils.clamp(pilotJob.progress or 0, 0, 1)
                local pMin, pMax = 8, 20
                if st == ADConstants.STATE.LIMING then pMin, pMax = 6, 14
                elseif st == ADConstants.STATE.PREPARE_SOIL then pMin, pMax = 8, 20
                elseif st == ADConstants.STATE.PLANTING then pMin, pMax = 25, 42
                elseif st == ADConstants.STATE.FERTILIZING then pMin, pMax = 46, 58
                elseif st == ADConstants.STATE.WEEDING then pMin, pMax = 60, 66
                elseif st == ADConstants.STATE.HARVESTING then pMin, pMax = 72, 86
                end
                local mapped = math.floor(pMin + p * (pMax - pMin) + 0.5)
                if mapped ~= order.progress then
                    order.progress = mapped
                    self.dirty = true
                end
                return
            end

            local finishedVeh = vehicle
            local pilotStatus = pilotJob ~= nil and pilotJob.status or ADFieldPilot.STATUS.VEHICLE_MISSING
            local pilotReason = pilotJob ~= nil and pilotJob.reason or "pilot_stopped"

            if st == ADConstants.STATE.HARVESTING and finishedVeh ~= nil then
                self:unloadCombineIfNeeded(order, finishedVeh, true)
            end
            if ADFieldPilot ~= nil and order.activeVehicleId > 0 then
                ADFieldPilot.stopVehicle(order.activeVehicleId)
            end

            if pilotStatus == ADFieldPilot.STATUS.STOPPED_BY_USER then
                self:releaseVehicle(order)
                order.prevState = st
                order.state = ADConstants.STATE.PAUSED
                order.needsDispatch = true
                order.lastNote = "Pausado (jogador)"
                self.dirty = true
                return
            elseif pilotStatus == ADFieldPilot.STATUS.FINISHED then
                self:releaseVehicle(order)
                if st == ADConstants.STATE.HARVESTING and finishedVeh ~= nil and settings.logisticsMode == ADConstants.MODE.REALISTIC and ADFleetService ~= nil then
                    local hx, hz = nil, nil
                    if ADRouteSystem ~= nil and order.fieldId ~= nil then
                        local savedRoute = ADRouteSystem.getRoute(order.farmId, order.fieldId)
                        if savedRoute ~= nil and savedRoute.parkPt ~= nil then
                            hx, hz = savedRoute.parkPt.x, savedRoute.parkPt.z
                        end
                    end
                    if hx == nil or hz == nil then
                        hx, hz = ADFleetService.getFarmHomePosition(order.farmId)
                    end
                    ADFieldPilot.startGoTo(0, finishedVeh, hx, hz, 20, 18)
                end
                self:advanceAfterStage(order, settings)
                return
            else
                self:releaseVehicle(order)
                local msg = ADUtils.formatText("ad_msg_ai_failed", ADConstants.getStateName(st), tostring(pilotReason))
                self:addAlert(string.format("#%d: %s", order.id, msg), 2)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, msg)
                return
            end
        end

        local isAI = vehicle ~= nil and vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() or false
        if not isAI then
            local stopClass = order.lastAIStopClass or ""
            local stopText = order.lastAIStopText or ""
            local finishedVeh = vehicle

            if st == ADConstants.STATE.HARVESTING and finishedVeh ~= nil then
                self:unloadCombineIfNeeded(order, finishedVeh, true)
            end

            -- Handle specific FS22 engine stop messages cleanly!
            if stopClass == "AIMessageSuccessStoppedByUser" then
                self:releaseVehicle(order)
                order.prevState = st
                order.state = ADConstants.STATE.PAUSED
                order.needsDispatch = true
                order.lastNote = "Pausado (jogador)"
                self.dirty = true
                return
            elseif stopClass == "AIMessageErrorWrongSeason" and st == ADConstants.STATE.PLANTING then
                self:releaseVehicle(order)
                self:setOrderState(order, ADConstants.STATE.WAITING_SEASON, 18, ADUtils.getFillTypeTitle(order.cropName))
                return
            elseif (stopClass == "AIMessageErrorGraintankIsFull" or stopClass == "AIMessageErrorIsFull") and st == ADConstants.STATE.HARVESTING and finishedVeh ~= nil then
                -- Combine tank filled to 100% before 2s poll: already drained above, resume immediately without burning a retry
                self:releaseVehicle(order)
                self:beginFieldStage(order, settings, "HARVEST", 1.0, finishedVeh)
                return
            elseif stopClass == "AIMessageErrorOutOfFill" and finishedVeh ~= nil and (st == ADConstants.STATE.PLANTING or st == ADConstants.STATE.FERTILIZING) then
                local fills = (st == ADConstants.STATE.PLANTING) and { "SEEDS" } or { "FERTILIZER", "LIQUIDFERTILIZER" }
                local okRefill, cost, reason = ADLogisticsService.checkAndTopUpVehicle(order.farmId, finishedVeh, fills, settings.freightPct)
                if okRefill then
                    local role, durFactor = self:roleForState(st)
                    self:releaseVehicle(order)
                    self:beginFieldStage(order, settings, role, durFactor, finishedVeh)
                    return
                end
                self:releaseVehicle(order)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_" .. tostring(reason), tostring(reason)))
                return
            end

            local stillHarvestable = false
            if st == ADConstants.STATE.HARVESTING then
                local readyNow, _, _, readyRatio = ADFieldJobService.isFieldReadyForHarvest(order.fieldId, order.cropName)
                -- When FS22 reports AIMessageSuccessFinishedJob after real work, tolerate tiny missed headland corners (<50% samples)
                if stopClass == "AIMessageSuccessFinishedJob" and order.stageTimerMs >= ADConstants.MIN_REAL_STAGE_MS then
                    stillHarvestable = readyNow and (readyRatio or 0) >= 0.5
                else
                    stillHarvestable = readyNow
                end
            end
            local isErrorStop = (stopClass ~= "" and stopClass ~= "AIMessageSuccessFinishedJob")
            local stoppedTooEarly = isErrorStop or (order.stageTimerMs < ADConstants.MIN_REAL_STAGE_MS) or stillHarvestable
            if stoppedTooEarly then
                if (order.retryCount or 0) < ADConstants.MAX_STAGE_RETRIES then
                    order.retryCount = (order.retryCount or 0) + 1
                    self:releaseVehicle(order)
                    local role, durFactor = self:roleForState(st)
                    ADUtils.log("Order #%d (%s) stopped early (%s) / crop remains; auto-retry %d/%d",
                        order.id, ADConstants.getStateName(st), stopClass ~= "" and stopClass or "early", order.retryCount, ADConstants.MAX_STAGE_RETRIES)
                    self:beginFieldStage(order, settings, role, durFactor)
                    return
                end
                self:releaseVehicle(order)
                local detail = (stopText ~= "" and stopText) or (stopClass ~= "" and stopClass) or nil
                local msg = detail ~= nil
                    and ADUtils.formatText("ad_msg_ai_failed", ADConstants.getStateName(st), detail)
                    or ADUtils.formatText("ad_msg_ai_stopped", ADConstants.getStateName(st))
                self:addAlert(string.format("#%d: %s", order.id, msg), 2)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, msg)
                return
            end

            self:releaseVehicle(order)
            if st == ADConstants.STATE.HARVESTING and finishedVeh ~= nil and settings.logisticsMode == ADConstants.MODE.REALISTIC and ADFleetService ~= nil then
                local hx, hz = ADFleetService.getFarmHomePosition(order.farmId)
                ADFleetService.sendVehicleGoTo(finishedVeh, order.farmId, hx, hz, 0)
            end
            self:advanceAfterStage(order, settings)
        end
        return
    end

    -- State Machine Transitions
    if st == ADConstants.STATE.QUEUED then
        local runningNow = self:countRunningOrders(order.farmId)
        if runningNow >= settings.maxWorkers then
            order.lastNote = "Queue"
            return
        end

        if order.cycleType == ADConstants.CYCLE.BALE_AND_COLLECT then
            self:setOrderState(order, ADConstants.STATE.BALING, 35, "Fardos...")

        elseif order.cycleType == ADConstants.CYCLE.SELL_FROM_SILO then
            local available = ADLogisticsService.getFarmStorageAmount(order.farmId, order.cropName)
            if available <= 0 then
                self:setOrderState(order, ADConstants.STATE.COMPLETED, 100, ADUtils.getText("ad_msg_silo_empty"))
                return
            end
            order.harvestLiters = available
            order.realHarvestMeasured = true
            if order.sellStrategy == ADConstants.SELL.SELL_BEST_MONTH then
                self:setOrderState(order, ADConstants.STATE.WAITING_PRICE, 70, string.format("%d L", math.floor(available)))
            else
                self:setOrderState(order, ADConstants.STATE.LOGISTICS_DELIVER, 45, string.format("%d L", math.floor(available)))
            end

        elseif order.cycleType == ADConstants.CYCLE.HARVEST_ONLY then
            local field = ADFieldJobService.getFieldById(order.fieldId)
            local info = ADFieldJobService.inspectField(field)
            if info.hasCrop and info.cropName ~= nil then
                order.cropName = string.upper(info.cropName)
            end
            if info.isReadyToHarvest then
                self:setOrderState(order, ADConstants.STATE.HARVESTING, 70, info.cropTitle)
                self:beginFieldStage(order, settings, "HARVEST", 1.0)
            elseif info.hasCrop then
                self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, string.format("%s %d/%d", info.cropTitle, info.growthState, info.maxGrowthState))
            else
                self:setOrderState(order, ADConstants.STATE.ERROR, 0, ADUtils.getText("ad_msg_field_empty"))
            end

        else
            local field = ADFieldJobService.getFieldById(order.fieldId)
            local info = ADFieldJobService.inspectField(field)
            local sameCrop = info.hasCrop and info.cropName ~= nil and string.upper(info.cropName) == order.cropName

            if info.isReadyToHarvest and order.cycleType == ADConstants.CYCLE.FULL_CYCLE then
                if info.cropName ~= nil then
                    order.cropName = string.upper(info.cropName)
                end
                self:setOrderState(order, ADConstants.STATE.HARVESTING, 72, info.cropTitle or "Ready!")
                self:beginFieldStage(order, settings, "HARVEST", 1.0)
            elseif sameCrop then
                if info.sprayLevel ~= nil and info.sprayLevel < 2 and order.lastFertGrowthState ~= info.growthState then
                    order.lastFertGrowthState = info.growthState
                    self:setOrderState(order, ADConstants.STATE.RESUPPLY_FERT, 46, string.format("Fert %d%% -> +50%%", (info.sprayLevel or 0) * 50))
                else
                    self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, string.format("%d/%d", info.growthState, info.maxGrowthState))
                end
            else
                if not ADFieldJobService.canCropBePlantedNow(order.cropName) then
                    self:setOrderState(order, ADConstants.STATE.WAITING_SEASON, 5, ADUtils.getFillTypeTitle(order.cropName))
                    return
                end
                if settings.autoLime and not order.limeDone and ADAutomationService.fieldNeedsLime(field) then
                    self:setOrderState(order, ADConstants.STATE.LIMING, 6, "Calcário")
                    self:beginFieldStage(order, settings, "FERTILIZE", 0.6)
                    return
                end
                local fx, fz = nil, nil
                if field ~= nil then
                    fx, fz = ADFieldJobService.getFieldCenter(field)
                end
                local busy = self:getBusyVehicleIds()
                local plantMatch = ADFieldJobService.findBestEquipmentForRole(order.farmId, "PLANT", order.cropName, busy, fx, fz, true)
                local canDirectDrill = false
                if plantMatch ~= nil then
                    if plantMatch.implement ~= nil then
                        canDirectDrill = ADFieldJobService.isDirectDrillVehicle(plantMatch.implement)
                    else
                        canDirectDrill = ADFieldJobService.isDirectDrillVehicle(plantMatch.vehicle)
                    end
                end
                if info.needsSoilPrep and not canDirectDrill then
                    self:setOrderState(order, ADConstants.STATE.PREPARE_SOIL, 8, "")
                    self:beginFieldStage(order, settings, "SOIL_PREP", 0.8)
                else
                    local note = canDirectDrill and "Direct Drill" or (info.isAlreadyWorked and "Soil OK" or "")
                    self:setOrderState(order, ADConstants.STATE.RESUPPLY_SEED, 18, note)
                end
            end
        end

    elseif st == ADConstants.STATE.BALING then
        order.stageTimerMs = order.stageTimerMs + dtMs
        order.progress = math.min(90, 35 + math.floor(order.stageTimerMs / 1000 * 8))
        if order.stageTimerMs >= 6000 then
            local liters, rev = ADAutomationService.collectAndSettleFieldBales(order.farmId, order.sellStrategy, settings.freightPct)
            order.harvestLiters = liters
            order.revenue = order.revenue + rev
            self:recordWorkerMetric(order.farmId, order.workerName, rev, 0, 0, 0)
            self:finishOrderOrRepeat(order, string.format("Fardos: %d L (+%d)", math.floor(liters), math.floor(rev)))
        end

    elseif st == ADConstants.STATE.WAITING_SEASON then
        if ADFieldJobService.canCropBePlantedNow(order.cropName) then
            self:setOrderState(order, ADConstants.STATE.QUEUED, 6, "Season OK")
        end

    elseif st == ADConstants.STATE.LIMING then
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            self:beginFieldStage(order, settings, "FERTILIZE", 0.6)
            return
        end
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            order.limeDone = true
            self:setOrderState(order, ADConstants.STATE.PREPARE_SOIL, 10, "Lime OK")
        end

    elseif st == ADConstants.STATE.PREPARE_SOIL then
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            self:beginFieldStage(order, settings, "SOIL_PREP", 0.8)
            return
        end
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(20, math.floor(8 + pct * 12))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.RESUPPLY_SEED then
        if not ADFieldJobService.canCropBePlantedNow(order.cropName) then
            self:setOrderState(order, ADConstants.STATE.WAITING_SEASON, 18, ADUtils.getFillTypeTitle(order.cropName))
            return
        end
        local field = ADFieldJobService.getFieldById(order.fieldId)
        local fx, fz = nil, nil
        if field ~= nil then
            fx, fz = ADFieldJobService.getFieldCenter(field)
        end
        local busy = self:getBusyVehicleIds()
        local match = ADFieldJobService.findBestEquipmentForRole(order.farmId, "PLANT", order.cropName, busy, fx, fz, true)
        if match == nil and (settings.logisticsMode == ADConstants.MODE.REALISTIC or (settings.logisticsMode ~= ADConstants.MODE.MANAGER and not settings.allowContractor and not settings.autoRent)) then
            self:addAlert(string.format("#%d: %s", order.id, ADUtils.getText("ad_msg_no_machine")), 2)
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_machine"))
            return
        end
        local targetFillVeh = (match ~= nil and (match.implement or match.vehicle)) or nil
        local profile = ADConstants.getCropProfile(order.cropName)
        local needed = order.areaHa * profile.seedPerHa
        local ok, pulled, bought, cost, reason = ADLogisticsService.acquireAndLoadSupply(
            order.farmId, { "SEEDS" }, needed, targetFillVeh, settings.freightPct
        )
        if not ok then
            self:addAlert(ADUtils.getText("ad_msg_no_money"), 2)
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_money"))
            return
        end
        local netCost = self:applySubsidy(order.farmId, cost, settings)
        order.seedCost = order.seedCost + netCost
        self:recordWorkerMetric(order.farmId, order.workerName, 0, netCost, 0, 0)
        self:setOrderState(order, ADConstants.STATE.PLANTING, 25, string.format("S:%dL L:%dL", math.floor(pulled), math.floor(bought)))
        local preVeh = (match ~= nil and not match.needsAttach) and match.vehicle or nil
        self:beginFieldStage(order, settings, "PLANT", 0.9, preVeh)

    elseif st == ADConstants.STATE.PLANTING then
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            self:beginFieldStage(order, settings, "PLANT", 0.9)
            return
        end
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(42, math.floor(25 + pct * 17))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.RESUPPLY_FERT then
        local field = ADFieldJobService.getFieldById(order.fieldId)
        local fx, fz = nil, nil
        if field ~= nil then
            fx, fz = ADFieldJobService.getFieldCenter(field)
        end
        local busy = self:getBusyVehicleIds()
        local match = ADFieldJobService.findBestEquipmentForRole(order.farmId, "FERTILIZE", order.cropName, busy, fx, fz, true)
        if match == nil and (settings.logisticsMode == ADConstants.MODE.REALISTIC or (settings.logisticsMode ~= ADConstants.MODE.MANAGER and not settings.allowContractor and not settings.autoRent)) then
            order.fertPasses = math.max(order.fertPasses or 0, 2)
            if order.cycleType == ADConstants.CYCLE.PLANT_ONLY then
                self:finishOrderOrRepeat(order, ADUtils.getText("ad_msg_fert_skipped"))
            else
                self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, ADUtils.getText("ad_msg_fert_skipped"))
            end
            return
        end
        local targetFillVeh = (match ~= nil and (match.implement or match.vehicle)) or nil
        local profile = ADConstants.getCropProfile(order.cropName)
        local needed = order.areaHa * profile.fertPerHa
        local ok, pulled, bought, cost, reason, usedType = ADLogisticsService.acquireAndLoadSupply(
            order.farmId, { "FERTILIZER", "LIQUIDFERTILIZER" }, needed, targetFillVeh, settings.freightPct
        )
        if not ok then
            self:addAlert(ADUtils.getText("ad_msg_no_money"), 2)
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_money"))
            return
        end
        local netCost = self:applySubsidy(order.farmId, cost, settings)
        order.fertilizerCost = order.fertilizerCost + netCost
        self:recordWorkerMetric(order.farmId, order.workerName, 0, netCost, 0, 0)
        self:setOrderState(order, ADConstants.STATE.FERTILIZING, 46, string.format("%s S:%dL L:%dL", ADUtils.getFillTypeTitle(usedType or "FERTILIZER"), math.floor(pulled), math.floor(bought)))
        local preVeh = (match ~= nil and not match.needsAttach) and match.vehicle or nil
        self:beginFieldStage(order, settings, "FERTILIZE", 0.6, preVeh)

    elseif st == ADConstants.STATE.FERTILIZING then
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            self:beginFieldStage(order, settings, "FERTILIZE", 0.6)
            return
        end
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(58, math.floor(46 + pct * 12))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.WEEDING then
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            self:beginFieldStage(order, settings, "WEED", 0.5)
            return
        end
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(66, math.floor(58 + pct * 8))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.WAITING_GROWTH then
        local field = ADFieldJobService.getFieldById(order.fieldId)
        local info = ADFieldJobService.inspectField(field)
        local ready = info.isReadyToHarvest and (order.cropName == nil or info.cropName == nil or string.upper(info.cropName) == string.upper(order.cropName))
        local gState = info.growthState or 0
        local maxState = info.maxGrowthState or 0
        local needsRealFert = (info.sprayLevel ~= nil and info.sprayLevel < 2)
            and (order.lastFertGrowthState ~= gState)
            and ((order.fertPasses or 0) < 2)
            and info.hasCrop and not ready
        local hasWeeds = (ADAutomationService ~= nil and ADAutomationService.fieldHasWeeds ~= nil and ADAutomationService.fieldHasWeeds(field))
        local needsRealWeed = settings.autoWeed and not order.weedDone and info.hasCrop and not ready
            and ((gState >= 1 and gState <= 2 and maxState > 2) or hasWeeds)

        if ready then
            self:setOrderState(order, ADConstants.STATE.HARVESTING, 72, "Ready!")
            self:beginFieldStage(order, settings, "HARVEST", 1.0)
        elseif needsRealWeed then
            self:setOrderState(order, ADConstants.STATE.WEEDING, 60, "Ervas daninhas")
            self:beginFieldStage(order, settings, "WEED", 0.5)
        elseif needsRealFert then
            order.lastFertGrowthState = gState
            local pctNow = (info.sprayLevel or 0) * 50
            self:setOrderState(order, ADConstants.STATE.RESUPPLY_FERT, 64, string.format("Fert %d%% -> +50%%", pctNow))
        elseif settings.doubleFertilize and (order.fertPasses or 0) < 2 and gState >= 2 and gState < maxState and info.sprayLevel == nil then
            order.lastFertGrowthState = gState
            self:setOrderState(order, ADConstants.STATE.RESUPPLY_FERT, 64, "2a Fertilização (+100%)")
        elseif maxState > 0 then
            local ratio = ADUtils.clamp(ADUtils.safeDiv(gState, maxState, 0), 0, 1)
            order.progress = math.floor(58 + ratio * 13)
            if info.sprayLevel ~= nil then
                order.lastNote = string.format("%d/%d | Fert %d%%", gState, maxState, math.min(100, info.sprayLevel * 50))
            else
                order.lastNote = string.format("%d/%d", gState, maxState)
            end
        else
            order.stageTimerMs = order.stageTimerMs + dtMs
            order.lastNote = "Growing..."
            if order.stageTimerMs >= 30000 and settings.logisticsMode == ADConstants.MODE.MANAGER then
                self:setOrderState(order, ADConstants.STATE.HARVESTING, 72, "")
                self:beginFieldStage(order, settings, "HARVEST", 1.0)
            end
        end

    elseif st == ADConstants.STATE.HARVESTING then
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            self:beginFieldStage(order, settings, "HARVEST", 1.0)
            return
        end
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(86, math.floor(72 + pct * 14))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.LOGISTICS_DELIVER then
        if order.harvestLiters <= 0 then
            if settings.logisticsMode ~= ADConstants.MODE.REALISTIC and not order.realHarvestMeasured then
                local profile = ADConstants.getCropProfile(order.cropName)
                local fertBonus = (order.fertPasses or 0) >= 2 and 1.45 or ((order.fertPasses or 0) == 1 and 1.225 or 1.0)
                order.harvestLiters = math.floor(order.areaHa * profile.yieldPerHa * fertBonus)
            else
                self:finishOrderOrRepeat(order, "0 L")
                return
            end
        end
        if settings.logisticsMode == ADConstants.MODE.REALISTIC then
            local okDel, delErr = self:tryStartRealDelivery(order, settings)
            if okDel then
                return
            end
            local errMsg = (delErr == "no_trailer")
                and ADUtils.getText("ad_msg_no_trailer")
                or ADUtils.formatText("ad_msg_ai_failed", "TRAILER", tostring(delErr or "no_trailer"))
            self:addAlert(string.format("#%d: %s", order.id, errMsg), 2)
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, errMsg)
            return
        end
        if order.stageTimerMs == 0 then
            local okDel = self:tryStartRealDelivery(order, settings)
            if okDel then
                return
            end
        end
        order.stageTimerMs = order.stageTimerMs + dtMs
        if order.stageTimerMs >= 6000 then
            self:completeLogisticsDirect(order, settings)
        end

    elseif st == ADConstants.STATE.WAITING_PRICE then
        local best = ADLogisticsService.findBestSellingStation(order.cropName)
        local peak = self.peakPrices[order.cropName] or (best ~= nil and best.pricePerLiter or 0)
        if best ~= nil and peak > 0 then
            local ratio = best.pricePerLiter / peak
            order.lastNote = string.format("%d%% (%s)", math.floor(ratio * 100), best.name)
            if ratio >= ADConstants.BEST_PRICE_RATIO then
                if settings.logisticsMode == ADConstants.MODE.REALISTIC then
                    local avail = ADLogisticsService.getFarmStorageAmount(order.farmId, order.cropName)
                    local stored = (order.storedForSaleLiters ~= nil and order.storedForSaleLiters > 0) and order.storedForSaleLiters or order.harvestLiters
                    local want = (stored ~= nil and stored > 0) and math.min(avail, stored) or avail
                    if want <= 0 then
                        self:finishOrderOrRepeat(order, ADUtils.getText("ad_msg_silo_empty"))
                        return
                    end
                    -- Let tryStartRealDelivery pull from silo right before loading trailer (prevents double-pull & preserves sellStrategy!)
                    order.harvestLiters = want
                    order.realHarvestMeasured = true
                    order.deliverFromSilo = true
                    order.deliverForceSellNow = true
                    self:setOrderState(order, ADConstants.STATE.LOGISTICS_DELIVER, 94, best.name)
                else
                    self:setOrderState(order, ADConstants.STATE.SELLING, 96, best.name)
                end
            end
        end

    elseif st == ADConstants.STATE.SELLING then
        local sellQty = order.harvestLiters
        if order.cycleType == ADConstants.CYCLE.SELL_FROM_SILO or order.sellStrategy == ADConstants.SELL.SELL_BEST_MONTH then
            local pulled = ADLogisticsService.takeFromFarmStorage(order.farmId, order.cropName, sellQty)
            if pulled > 0 then
                sellQty = pulled
            end
        end
        local netRev, stationName, _, freight = ADLogisticsService.sellLitersAtBestStation(
            order.farmId, order.cropName, sellQty, settings.freightPct
        )
        order.revenue = order.revenue + netRev
        order.freightCost = order.freightCost + freight
        self:recordWorkerMetric(order.farmId, order.workerName, netRev, freight, 0, 0)
        local msg = ADUtils.formatText("ad_msg_sold",
            order.workerName, math.floor(sellQty), ADUtils.getFillTypeTitle(order.cropName), stationName, math.floor(netRev)
        )
        self:addAlert(msg, 3)
        self:finishOrderOrRepeat(order, msg)
    end
end

function ADDirectorManager:completeLogisticsDirect(order, settings)
    if order.sellStrategy == ADConstants.SELL.STORE_ONLY then
        local stored = ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, order.harvestLiters)
        self:finishOrderOrRepeat(order, ADUtils.formatText("ad_msg_stored", order.workerName, math.floor(stored), ADUtils.getFillTypeTitle(order.cropName)))
    elseif order.sellStrategy == ADConstants.SELL.SELL_BEST_MONTH then
        if order.cycleType ~= ADConstants.CYCLE.SELL_FROM_SILO then
            ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, order.harvestLiters)
        end
        self:setOrderState(order, ADConstants.STATE.WAITING_PRICE, 92, "")
    else
        self:setOrderState(order, ADConstants.STATE.SELLING, 92, "")
    end
end

function ADDirectorManager:advanceAfterStage(order, settings)
    local st = order.state
    if st == ADConstants.STATE.LIMING then
        order.limeDone = true
        self:setOrderState(order, ADConstants.STATE.QUEUED, 10, "Lime OK")
    elseif st == ADConstants.STATE.PREPARE_SOIL then
        self:setOrderState(order, ADConstants.STATE.RESUPPLY_SEED, 20, "")
    elseif st == ADConstants.STATE.PLANTING then
        self:setOrderState(order, ADConstants.STATE.RESUPPLY_FERT, 42, "")
    elseif st == ADConstants.STATE.FERTILIZING then
        order.fertPasses = (order.fertPasses or 0) + 1
        local field = ADFieldJobService.getFieldById(order.fieldId)
        local info = ADFieldJobService.inspectField(field)
        order.lastFertGrowthState = info.growthState or 0
        if order.cycleType == ADConstants.CYCLE.PLANT_ONLY then
            self:finishOrderOrRepeat(order, ADUtils.getText("ad_msg_plant_done"))
        else
            self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, string.format("Fert %d/2", math.min(2, order.fertPasses)))
        end
    elseif st == ADConstants.STATE.WEEDING then
        order.weedDone = true
        self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 66, "Weed OK")
    elseif st == ADConstants.STATE.HARVESTING then
        if settings.logisticsMode ~= ADConstants.MODE.REALISTIC and not order.realHarvestMeasured and order.harvestLiters <= 0 then
            local profile = ADConstants.getCropProfile(order.cropName)
            local fertBonus = (order.fertPasses or 0) >= 2 and 1.45 or ((order.fertPasses or 0) == 1 and 1.225 or 1.0)
            order.harvestLiters = math.floor(order.areaHa * profile.yieldPerHa * fertBonus)
        end
        if order.harvestLiters <= 0 then
            self:finishOrderOrRepeat(order, "0 L")
        else
            self:setOrderState(order, ADConstants.STATE.LOGISTICS_DELIVER, 86, string.format("%d L", math.floor(order.harvestLiters)))
        end
    end
end

function ADDirectorManager:finishOrderOrRepeat(order, note)
    local settings = self:getFarmSettings(order.farmId)
    order.cyclesCompleted = (order.cyclesCompleted or 0) + 1
    self:recordWorkerMetric(order.farmId, order.workerName, 0, 0, order.areaHa or 0, 1)
    order.deliverFromSilo = false
    order.deliverForceSellNow = false
    order.storedForSaleLiters = 0

    if order.autoRepeat and order.cycleType == ADConstants.CYCLE.FULL_CYCLE then
        if settings.cropRotation then
            order.cropName = ADConstants.getNextRotationCrop(order.cropName)
        end
        order.harvestLiters = 0
        order.realHarvestMeasured = false
        order.fertPasses = 0
        order.lastFertGrowthState = nil
        order.weedDone = false
        order.limeDone = false
        order.retryCount = 0
        order.stageTimerMs = 0
        self:setOrderState(order, ADConstants.STATE.QUEUED, 0, string.format("Ciclo %d -> %s", order.cyclesCompleted, ADUtils.getFillTypeTitle(order.cropName)))
    else
        self:setOrderState(order, ADConstants.STATE.COMPLETED, 100, note or "OK")
    end
    self.dirty = true
    self:broadcastFullSync()
end

function ADDirectorManager:runPeriodicFarmTasks()
    if g_farmManager == nil or g_farmManager.farms == nil then
        return
    end
    local curDay = (g_currentMission ~= nil and g_currentMission.environment ~= nil and g_currentMission.environment.currentDay) or 1
    local chargeInterest = (curDay >= self.lastInterestDay + 7)
    if chargeInterest then
        self.lastInterestDay = curDay
    end

    for _, farm in pairs(g_farmManager.farms) do
        local fid = farm ~= nil and farm.farmId or 0
        if fid > 0 then
            local s = self:getFarmSettings(fid)
            local st = self:getFarmStats(fid)
            if s.autoAnimals then
                local ok, actions, cost = pcall(ADHusbandryService.runFarmCareTick, fid, s.freightPct)
                if ok and actions ~= nil and actions > 0 then
                    st.careActions = (st.careActions or 0) + actions
                    st.careCost = (st.careCost or 0) + (cost or 0)
                    self.dirty = true
                end
            end
            if s.autoSellProductions then
                local ok, sold, rev = pcall(ADAutomationService.sellProductionOutputs, fid, s.freightPct)
                if ok and sold ~= nil and sold > 0 then
                    st.prodRev = (st.prodRev or 0) + (rev or 0)
                    self:addAlert(string.format("Fábricas: +%d", math.floor(rev or 0)), 3)
                    self.dirty = true
                end
            end
            if chargeInterest then
                ADAdminService.chargeWeeklyLoanInterest(self, fid)
            end
        end
    end
end

function ADDirectorManager:runAutoExpandAllFarms()
    if g_farmManager == nil or g_farmManager.farms == nil then
        return
    end
    for _, farm in pairs(g_farmManager.farms) do
        local fid = farm ~= nil and farm.farmId or 0
        if fid > 0 and self:getFarmSettings(fid).autoExpand then
            local bought, flId, price = ADAutomationService.buyCheapestFieldIfAffordable(fid, ADConstants.AUTO_EXPAND_RESERVE)
            if bought then
                self:addAlert(string.format("Auto-Expansão: Terra #%d (-%d)", flId or 0, math.floor(price or 0)), 3)
                self:addAudit("AutoExpand", string.format("Comprou terra #%d (F%d)", flId or 0, fid))
            end
        end
    end
end

function ADDirectorManager:updateFollowPairs()
    for fid, pair in pairs(self.followPairs) do
        if pair ~= nil and pair.followerId > 0 and pair.leaderId > 0 then
            local follower = ADFieldJobService.getVehicleById(pair.followerId)
            local leader = ADFieldJobService.getVehicleById(pair.leaderId)
            if follower == nil or leader == nil then
                self.followPairs[fid] = nil
            elseif not (follower.getIsEntered ~= nil and follower:getIsEntered()) then
                local lx, _, lz = getWorldTranslation(leader.rootNode)
                local dx, _, dz = localDirectionToWorld(leader.rootNode, 0, 0, -1)
                ADFleetService.sendVehicleGoTo(follower, fid, lx + dx * 12, lz + dz * 12, 0)
            end
        end
    end
end

function ADDirectorManager:update(dt)
    if g_server == nil then
        return
    end
    self.elapsedMs = self.elapsedMs + dt
    if self.elapsedMs < ADConstants.UPDATE_INTERVAL_MS then
        return
    end
    local stepDt = self.elapsedMs
    self.elapsedMs = 0
    self.lastSyncMs = self.lastSyncMs + stepDt
    self.husbandryElapsedMs = self.husbandryElapsedMs + stepDt
    self.expandElapsedMs = self.expandElapsedMs + stepDt
    self.caseiroElapsedMs = (self.caseiroElapsedMs or 0) + stepDt
    self.followElapsedMs = self.followElapsedMs + stepDt

    self:updateMarketPeaks()

    for _, order in pairs(self.orders) do
        local ok, err = pcall(self.processOrder, self, order, stepDt)
        if not ok then
            ADUtils.warn("Order #%d processing error: %s", order.id or 0, tostring(err))
        end
    end

    if self.husbandryElapsedMs >= ADConstants.HUSBANDRY_INTERVAL_MS then
        self.husbandryElapsedMs = 0
        self:runPeriodicFarmTasks()
    end

    if self.expandElapsedMs >= ADConstants.AUTO_EXPAND_INTERVAL_MS then
        self.expandElapsedMs = 0
        self:runAutoExpandAllFarms()
    end

    if (self.caseiroElapsedMs or 0) >= ADConstants.CASEIRO_INTERVAL_MS then
        self.caseiroElapsedMs = 0
        if g_farmManager ~= nil and g_farmManager.farms ~= nil then
            for _, farm in pairs(g_farmManager.farms) do
                local fid = farm ~= nil and farm.farmId or 0
                if fid > 0 then
                    pcall(ADAutopilotService.runCaretakerTick, self, fid)
                end
            end
        end
    end

    if self.followElapsedMs >= ADConstants.FOLLOW_UPDATE_MS then
        self.followElapsedMs = 0
        pcall(self.updateFollowPairs, self)
    end

    if self.dirty or self.lastSyncMs >= 10000 then
        self.dirty = false
        self.lastSyncMs = 0
        self:broadcastFullSync()
    end
end

function ADDirectorManager:broadcastFullSync(targetConnection)
    if g_server == nil or ADDirectorSyncEvent == nil then
        return
    end
    local event = ADDirectorSyncEvent.new(self)
    if targetConnection ~= nil then
        targetConnection:sendEvent(event)
    else
        g_server:broadcastEvent(event, false)
    end
end

function ADDirectorManager:applySyncedState(data)
    self.orders = data.orders or {}
    self.farmSettings = data.farmSettings or {}
    self.farmStats = data.farmStats or {}
    self.workerStats = data.workerStats or {}
    self.templates = data.templates or {}
    self.auditLog = data.auditLog or {}
    self.alerts = data.alerts or {}
    self.nextOrderId = data.nextOrderId or 1

    local localFarm = ADUtils.getLocalFarmId()
    local s = self.farmSettings[localFarm]
    if s ~= nil then
        self.localHudVisible = s.showHud ~= false
    end
    if ADDirectorScreen ~= nil and ADDirectorScreen.instance ~= nil and ADDirectorScreen.instance.isOpen then
        ADDirectorScreen.instance:refreshView()
    end
end

function ADDirectorManager:saveToSavegame(savegameDirectory)
    if g_server == nil or savegameDirectory == nil or savegameDirectory == "" or XMLFile == nil then
        return
    end
    local filename = savegameDirectory .. "/" .. ADConstants.SAVE_FILENAME
    local xmlFile = XMLFile.create("autoDirectorXML", filename, "autoDirector")
    if xmlFile == nil then
        return
    end

    xmlFile:setInt("autoDirector#schemaVersion", ADConstants.SAVE_SCHEMA_VERSION or 2)
    xmlFile:setInt("autoDirector#nextOrderId", self.nextOrderId)
    xmlFile:setInt("autoDirector#lastInterestDay", self.lastInterestDay or 0)

    local pIdx = 0
    for cropName, price in pairs(self.peakPrices) do
        local key = string.format("autoDirector.peakPrices.crop(%d)", pIdx)
        xmlFile:setString(key .. "#name", cropName)
        xmlFile:setFloat(key .. "#price", price)
        pIdx = pIdx + 1
    end

    local sIdx = 0
    for farmId, s in pairs(self.farmSettings) do
        local key = string.format("autoDirector.farmSettings.farm(%d)", sIdx)
        xmlFile:setInt(key .. "#farmId", farmId)
        xmlFile:setInt(key .. "#logisticsMode", s.logisticsMode)
        xmlFile:setInt(key .. "#maxWorkers", s.maxWorkers)
        xmlFile:setInt(key .. "#hourlyWage", s.hourlyWage)
        xmlFile:setInt(key .. "#freightPct", s.freightPct)
        xmlFile:setInt(key .. "#subsidyPct", s.subsidyPct or 0)
        xmlFile:setInt(key .. "#speedLimitKmh", s.speedLimitKmh or 32)
        xmlFile:setBool(key .. "#allowContractor", s.allowContractor)
        xmlFile:setBool(key .. "#autoRent", s.autoRent == true)
        xmlFile:setBool(key .. "#doubleFertilize", s.doubleFertilize ~= false)
        xmlFile:setBool(key .. "#autoWeed", s.autoWeed ~= false)
        xmlFile:setBool(key .. "#autoLime", s.autoLime ~= false)
        xmlFile:setBool(key .. "#autoMaintenance", s.autoMaintenance ~= false)
        xmlFile:setBool(key .. "#autoAnimals", s.autoAnimals ~= false)
        xmlFile:setBool(key .. "#autoSellProductions", s.autoSellProductions == true)
        xmlFile:setBool(key .. "#autoExpand", s.autoExpand == true)
        xmlFile:setBool(key .. "#cropRotation", s.cropRotation == true)
        xmlFile:setBool(key .. "#caseiroEnabled", s.caseiroEnabled == true)
        xmlFile:setInt(key .. "#caseiroGoal", s.caseiroGoal or 1)
        xmlFile:setBool(key .. "#showHud", s.showHud)
        local st = self:getFarmStats(farmId)
        xmlFile:setInt(key .. "#careActions", st.careActions or 0)
        xmlFile:setFloat(key .. "#careCost", st.careCost or 0)
        xmlFile:setFloat(key .. "#maintCost", st.maintCost or 0)
        xmlFile:setFloat(key .. "#loanBalance", st.loanBalance or 0)
        xmlFile:setFloat(key .. "#prodRev", st.prodRev or 0)
        sIdx = sIdx + 1
    end

    local oIdx = 0
    for _, o in pairs(self.orders) do
        local key = string.format("autoDirector.orders.order(%d)", oIdx)
        xmlFile:setInt(key .. "#id", o.id)
        xmlFile:setInt(key .. "#farmId", o.farmId)
        xmlFile:setInt(key .. "#fieldId", o.fieldId)
        xmlFile:setFloat(key .. "#areaHa", o.areaHa)
        xmlFile:setString(key .. "#cropName", o.cropName)
        xmlFile:setInt(key .. "#cycleType", o.cycleType)
        xmlFile:setInt(key .. "#sellStrategy", o.sellStrategy)
        xmlFile:setBool(key .. "#autoRepeat", o.autoRepeat)
        xmlFile:setString(key .. "#workerName", o.workerName)
        xmlFile:setInt(key .. "#state", o.state)
        xmlFile:setInt(key .. "#prevState", o.prevState)
        xmlFile:setInt(key .. "#progress", o.progress)
        xmlFile:setInt(key .. "#fertPasses", o.fertPasses or 0)
        xmlFile:setBool(key .. "#weedDone", o.weedDone == true)
        xmlFile:setBool(key .. "#limeDone", o.limeDone == true)
        xmlFile:setBool(key .. "#realHarvestMeasured", o.realHarvestMeasured == true)
        xmlFile:setFloat(key .. "#seedCost", o.seedCost)
        xmlFile:setFloat(key .. "#fertilizerCost", o.fertilizerCost)
        xmlFile:setFloat(key .. "#wageCost", o.wageCost)
        xmlFile:setFloat(key .. "#contractorCost", o.contractorCost)
        xmlFile:setFloat(key .. "#freightCost", o.freightCost)
        xmlFile:setFloat(key .. "#harvestLiters", o.harvestLiters)
        xmlFile:setFloat(key .. "#revenue", o.revenue)
        xmlFile:setString(key .. "#lastNote", o.lastNote or "")
        xmlFile:setInt(key .. "#cyclesCompleted", o.cyclesCompleted or 0)
        oIdx = oIdx + 1
    end

    local aIdx = 0
    for _, a in ipairs(self.auditLog) do
        local key = string.format("autoDirector.audit.entry(%d)", aIdx)
        xmlFile:setString(key .. "#time", a.time or "")
        xmlFile:setString(key .. "#actor", a.actor or "")
        xmlFile:setString(key .. "#text", a.text or "")
        aIdx = aIdx + 1
    end

    if ADRouteSystem ~= nil and ADRouteSystem.saveToXml ~= nil then
        ADRouteSystem.saveToXml(xmlFile, "autoDirector")
    end

    xmlFile:save()
    xmlFile:delete()
    ADUtils.log("Saved v%s state (%d orders, %d farms, %d audit) to %s", ADConstants.MOD_VERSION, oIdx, sIdx, aIdx, filename)
end

function ADDirectorManager:loadFromSavegame(savegameDirectory)
    if g_server == nil or savegameDirectory == nil or savegameDirectory == "" or XMLFile == nil then
        return
    end
    local filename = savegameDirectory .. "/" .. ADConstants.SAVE_FILENAME
    if not fileExists(filename) then
        return
    end
    local xmlFile = XMLFile.load("autoDirectorXML", filename)
    if xmlFile == nil then
        return
    end

    local schemaVersion = xmlFile:getInt("autoDirector#schemaVersion", 1)
    local migrateLegacy = schemaVersion < (ADConstants.SAVE_SCHEMA_VERSION or 2)
    self.nextOrderId = xmlFile:getInt("autoDirector#nextOrderId", 1)
    self.lastInterestDay = xmlFile:getInt("autoDirector#lastInterestDay", 0)
    self.peakPrices = {}
    self.farmSettings = {}
    self.farmStats = {}
    self.orders = {}
    self.auditLog = {}

    xmlFile:iterate("autoDirector.peakPrices.crop", function(_, key)
        local name = xmlFile:getString(key .. "#name", "")
        local price = xmlFile:getFloat(key .. "#price", 0)
        if name ~= "" and price > 0 then
            self.peakPrices[name] = price
        end
    end)

    xmlFile:iterate("autoDirector.farmSettings.farm", function(_, key)
        local fid = xmlFile:getInt(key .. "#farmId", 1)
        local loadedMode = xmlFile:getInt(key .. "#logisticsMode", ADConstants.MODE.REALISTIC)
        local loadedContractor = xmlFile:getBool(key .. "#allowContractor", false)
        local loadedAutoRent = xmlFile:getBool(key .. "#autoRent", false)
        if migrateLegacy then
            loadedMode = ADConstants.MODE.REALISTIC
            loadedContractor = false
            loadedAutoRent = false
        end
        self.farmSettings[fid] = {
            farmId = fid,
            logisticsMode = loadedMode,
            maxWorkers = xmlFile:getInt(key .. "#maxWorkers", ADConstants.DEFAULT_MAX_WORKERS),
            hourlyWage = xmlFile:getInt(key .. "#hourlyWage", ADConstants.DEFAULT_HOURLY_WAGE),
            freightPct = xmlFile:getInt(key .. "#freightPct", ADConstants.DEFAULT_FREIGHT_PCT),
            subsidyPct = xmlFile:getInt(key .. "#subsidyPct", 0),
            speedLimitKmh = xmlFile:getInt(key .. "#speedLimitKmh", 32),
            allowContractor = loadedContractor,
            autoRent = loadedAutoRent,
            doubleFertilize = xmlFile:getBool(key .. "#doubleFertilize", true),
            autoWeed = xmlFile:getBool(key .. "#autoWeed", true),
            autoLime = xmlFile:getBool(key .. "#autoLime", true),
            autoMaintenance = xmlFile:getBool(key .. "#autoMaintenance", true),
            autoAnimals = xmlFile:getBool(key .. "#autoAnimals", true),
            autoSellProductions = xmlFile:getBool(key .. "#autoSellProductions", false),
            autoExpand = xmlFile:getBool(key .. "#autoExpand", false),
            cropRotation = xmlFile:getBool(key .. "#cropRotation", false),
            caseiroEnabled = xmlFile:getBool(key .. "#caseiroEnabled", false),
            caseiroGoal = xmlFile:getInt(key .. "#caseiroGoal", ADConstants.CASEIRO_GOAL.BALANCED),
            showHud = xmlFile:getBool(key .. "#showHud", true),
        }
        self.farmStats[fid] = {
            careActions = xmlFile:getInt(key .. "#careActions", 0),
            careCost = xmlFile:getFloat(key .. "#careCost", 0),
            maintCost = xmlFile:getFloat(key .. "#maintCost", 0),
            loanBalance = xmlFile:getFloat(key .. "#loanBalance", 0),
            prodRev = xmlFile:getFloat(key .. "#prodRev", 0),
        }
    end)
    if migrateLegacy then
        ADUtils.log("Migrated legacy savegame (schema v%d -> v%d): enforced 100%% REALISTIC NPC mode on all farms.",
            schemaVersion, ADConstants.SAVE_SCHEMA_VERSION or 2)
    end

    xmlFile:iterate("autoDirector.orders.order", function(_, key)
        local id = xmlFile:getInt(key .. "#id", 0)
        if id > 0 then
            local loadedState = xmlFile:getInt(key .. "#state", ADConstants.STATE.QUEUED)
            local activeFieldStage = (loadedState == ADConstants.STATE.PREPARE_SOIL
                or loadedState == ADConstants.STATE.PLANTING
                or loadedState == ADConstants.STATE.FERTILIZING
                or loadedState == ADConstants.STATE.LIMING
                or loadedState == ADConstants.STATE.WEEDING
                or loadedState == ADConstants.STATE.HARVESTING)
            self.orders[id] = {
                id = id,
                farmId = xmlFile:getInt(key .. "#farmId", 1),
                fieldId = xmlFile:getInt(key .. "#fieldId", 0),
                areaHa = xmlFile:getFloat(key .. "#areaHa", 1.0),
                cropName = xmlFile:getString(key .. "#cropName", "WHEAT"),
                cycleType = xmlFile:getInt(key .. "#cycleType", ADConstants.CYCLE.FULL_CYCLE),
                sellStrategy = xmlFile:getInt(key .. "#sellStrategy", ADConstants.SELL.SELL_NOW),
                autoRepeat = xmlFile:getBool(key .. "#autoRepeat", false),
                workerName = xmlFile:getString(key .. "#workerName", ADUtils.getDefaultWorkerName(id)),
                state = loadedState,
                prevState = xmlFile:getInt(key .. "#prevState", ADConstants.STATE.QUEUED),
                progress = xmlFile:getInt(key .. "#progress", 0),
                activeVehicleId = 0,
                activeVehicleName = "-",
                usingRealJob = false,
                usingRealDeliver = false,
                attachingPhase = false,
                pendingImplementId = 0,
                pendingRole = nil,
                deliverStationName = "",
                deliverPricePerLiter = 0,
                loadedOnTrailerLiters = 0,
                needsDispatch = activeFieldStage,
                realHarvestMeasured = xmlFile:getBool(key .. "#realHarvestMeasured", false),
                fertPasses = xmlFile:getInt(key .. "#fertPasses", 0),
                weedDone = xmlFile:getBool(key .. "#weedDone", false),
                limeDone = xmlFile:getBool(key .. "#limeDone", false),
                retryCount = 0,
                stageTimerMs = 0,
                stageDurationMs = 20000,
                seedCost = xmlFile:getFloat(key .. "#seedCost", 0),
                fertilizerCost = xmlFile:getFloat(key .. "#fertilizerCost", 0),
                wageCost = xmlFile:getFloat(key .. "#wageCost", 0),
                contractorCost = xmlFile:getFloat(key .. "#contractorCost", 0),
                freightCost = xmlFile:getFloat(key .. "#freightCost", 0),
                harvestLiters = xmlFile:getFloat(key .. "#harvestLiters", 0),
                revenue = xmlFile:getFloat(key .. "#revenue", 0),
                lastNote = xmlFile:getString(key .. "#lastNote", ""),
                cyclesCompleted = xmlFile:getInt(key .. "#cyclesCompleted", 0),
            }
        end
    end)

    xmlFile:iterate("autoDirector.audit.entry", function(_, key)
        table.insert(self.auditLog, {
            time = xmlFile:getString(key .. "#time", ""),
            actor = xmlFile:getString(key .. "#actor", ""),
            text = xmlFile:getString(key .. "#text", ""),
        })
    end)

    if ADRouteSystem ~= nil and ADRouteSystem.loadFromXml ~= nil then
        ADRouteSystem.loadFromXml(xmlFile, "autoDirector")
    end

    xmlFile:delete()
    ADUtils.log("Loaded AutoDirector v%s state from %s", ADConstants.MOD_VERSION, filename)
end
