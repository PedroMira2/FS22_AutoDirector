-- =============================================================================
-- FS22_AutoDirector - DirectorManager.lua (v1.2)
-- Complete server-authoritative autonomous farm OS:
--  - Seasonal planting calendar awareness (WAITING_SEASON)
--  - Direct-drill sower detection & anti-duplicate field lock
--  - Zero-waste mid-job seed/fert/herbicide refill (solid & liquid)
--  - Optional double-fertilization (+100%) and weed control (mechanical/herbicide)
--  - Automatic fuel top-up & damage auto-repair (ADMaintenanceService)
--  - Autonomous animal pens & greenhouse water care (ADHusbandryService)
--  - Live combine unloading (>= 85%) & real AIJobDeliver trailer logistics
--  - Persistent XML save/load (orders, settings, peakPrices, farm care stats)
-- =============================================================================

ADDirectorManager = {}
local ADDirectorManager_mt = Class(ADDirectorManager)

function ADDirectorManager.new()
    local self = setmetatable({}, ADDirectorManager_mt)
    self.orders = {}              -- orderId -> order table
    self.nextOrderId = 1
    self.farmSettings = {}        -- farmId -> settings table
    self.farmStats = {}           -- farmId -> { careActions, careCost, maintCost }
    self.peakPrices = {}          -- fillTypeName -> max pricePerLiter observed
    self.elapsedMs = 0
    self.husbandryElapsedMs = 0
    self.lastSyncMs = 0
    self.dirty = false
    self.localHudVisible = true
    return self
end

function ADDirectorManager:reset()
    self.orders = {}
    self.nextOrderId = 1
    self.farmSettings = {}
    self.farmStats = {}
    self.peakPrices = {}
    self.elapsedMs = 0
    self.husbandryElapsedMs = 0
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
        }
    end
    return self.farmStats[fid]
end

function ADDirectorManager:getFarmSettings(farmId)
    local fid = farmId or 1
    if self.farmSettings[fid] == nil then
        self.farmSettings[fid] = {
            farmId = fid,
            logisticsMode = ADConstants.MODE.HYBRID,
            maxWorkers = ADConstants.DEFAULT_MAX_WORKERS,
            hourlyWage = ADConstants.DEFAULT_HOURLY_WAGE,
            freightPct = ADConstants.DEFAULT_FREIGHT_PCT,
            allowContractor = false,
            doubleFertilize = true,
            autoWeed = true,
            autoMaintenance = true,
            autoAnimals = true,
            showHud = true,
        }
    end
    return self.farmSettings[fid]
end

function ADDirectorManager:setFarmSettings(farmId, settings, noEventSend)
    local s = self:getFarmSettings(farmId)
    s.logisticsMode = ADUtils.clamp(math.floor(tonumber(settings.logisticsMode) or s.logisticsMode), 1, 3)
    s.maxWorkers = ADUtils.clamp(math.floor(tonumber(settings.maxWorkers) or s.maxWorkers), 1, 20)
    s.hourlyWage = ADUtils.clamp(math.floor(tonumber(settings.hourlyWage) or s.hourlyWage), 0, 50000)
    s.freightPct = ADUtils.clamp(math.floor(tonumber(settings.freightPct) or s.freightPct), 0, 30)
    s.allowContractor = settings.allowContractor == true
    s.doubleFertilize = settings.doubleFertilize ~= false
    s.autoWeed = settings.autoWeed ~= false
    s.autoMaintenance = settings.autoMaintenance ~= false
    s.autoAnimals = settings.autoAnimals ~= false
    s.showHud = settings.showHud ~= false

    if farmId == ADUtils.getLocalFarmId() then
        self.localHudVisible = s.showHud
    end

    if g_server ~= nil and not noEventSend then
        self:broadcastFullSync()
    end
end

function ADDirectorManager:countRunningOrders(farmId)
    local count = 0
    for _, order in pairs(self.orders) do
        if order.farmId == farmId
            and order.state ~= ADConstants.STATE.QUEUED
            and order.state ~= ADConstants.STATE.WAITING_SEASON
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
        if order.activeVehicleId ~= nil and order.activeVehicleId > 0
            and order.state ~= ADConstants.STATE.COMPLETED
            and order.state ~= ADConstants.STATE.CANCELLED
            and order.state ~= ADConstants.STATE.PAUSED
        then
            busy[order.activeVehicleId] = true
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
        totalRevenue = 0,
        netProfit = 0,
        totalHarvestLiters = 0,
        careActions = stats.careActions or 0,
        careCost = stats.careCost or 0,
        maintCost = stats.maintCost or 0,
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

function ADDirectorManager:createOrder(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat)
    if g_server == nil then
        return nil, "not_server"
    end

    local field = nil
    local areaHa = 1.0
    local resolvedCrop = string.upper(cropName or "WHEAT")

    if cycleType ~= ADConstants.CYCLE.SELL_FROM_SILO then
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
    self.dirty = true
    ADUtils.log("Created order #%d farm=%d field=%d crop=%s worker=%s",
        id, farmId, order.fieldId, order.cropName, order.workerName)
    self:broadcastFullSync()
    return order, nil
end

function ADDirectorManager:applyOrderAction(farmId, orderId, action)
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
            self.dirty = true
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
            self.dirty = true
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
            self.dirty = true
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
            self.dirty = true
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
            self.dirty = true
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
        self.dirty = true
        self:broadcastFullSync()
        return true
    end
    return false
end

function ADDirectorManager:releaseVehicle(order)
    order.activeVehicleId = 0
    order.activeVehicleName = "-"
    order.usingRealJob = false
    order.usingRealDeliver = false
    order.attachingPhase = false
    order.pendingImplementId = 0
    order.pendingRole = nil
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
            end
        end
    end
end

function ADDirectorManager:chargeStageWage(order, dtMs, settings)
    if settings.hourlyWage <= 0 then
        return
    end
    local hours = dtMs / 3600000.0
    local wage = settings.hourlyWage * hours
    if wage >= 0.01 then
        ADUtils.addMoney(-wage, order.farmId, "WAGE")
        order.wageCost = order.wageCost + wage
    end
end

function ADDirectorManager:maintainActiveVehicle(order, vehicle, settings)
    if not settings.autoMaintenance or vehicle == nil then
        return
    end
    local fuelCost = ADMaintenanceService.checkAndRefuel(vehicle, order.farmId, settings.freightPct)
    local repairCost = ADMaintenanceService.checkAndRepairTree(vehicle, order.farmId)
    local total = (fuelCost or 0) + (repairCost or 0)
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

    -- Handle unattached implement pairing (auto-attach if nearby, or drive over with AIJobGoTo)
    if match ~= nil and match.needsAttach and match.implement ~= nil and field ~= nil and settings.logisticsMode ~= ADConstants.MODE.MANAGER then
        local impl = match.implement
        local pairDist = match.pairDistance or math.huge
        if pairDist <= 30 then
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
                local goJob, goErr = ADFieldJobService.startGoToJob(vehicle, ix, iz, 0, order.farmId)
                if goJob ~= nil then
                    order.activeVehicleId = vehicle.id or 0
                    order.activeVehicleName = match.displayName
                    order.attachingPhase = true
                    order.pendingImplementId = impl.id or 0
                    order.pendingRole = role
                    order.usingRealJob = false
                    order.stageTimerMs = 0
                    order.lastNote = ADUtils.formatText("ad_msg_going_to_impl", ADFieldJobService.getVehicleDisplayName(impl))
                    self.dirty = true
                    return true
                else
                    ADUtils.warn("Order #%d AIJobGoTo to implement failed: %s", order.id, tostring(goErr))
                end
            end
        end
    end

    if vehicle ~= nil and field ~= nil and not (match ~= nil and match.needsAttach) and not (match ~= nil and match.missingHeader) and settings.logisticsMode ~= ADConstants.MODE.MANAGER then
        -- Top up herbicide if spraying weeds with a non-mechanical sprayer
        if role == "WEED" and not ADFieldJobService.isMechanicalWeeder(vehicle) then
            local okHerb, _, _, hCost = ADLogisticsService.acquireAndLoadSupply(
                order.farmId, { "HERBICIDE" }, order.areaHa * 250, vehicle, settings.freightPct
            )
            if okHerb then
                order.fertilizerCost = (order.fertilizerCost or 0) + (hCost or 0)
            end
        end

        self:maintainActiveVehicle(order, vehicle, settings)

        local job, err = ADFieldJobService.startFieldWorkJob(vehicle, field, order.farmId, order.cropName)
        if job ~= nil then
            order.activeVehicleId = vehicle.id or 0
            order.activeVehicleName = ADFieldJobService.getVehicleDisplayName(vehicle)
            order.usingRealJob = true
            order.attachingPhase = false
            order.pendingImplementId = 0
            order.pendingRole = nil
            order.stageTimerMs = 0
            order.lastNote = order.activeVehicleName
            self.dirty = true
            return true
        else
            ADUtils.warn("Order #%d real AIJobFieldWork (%s) failed: %s", order.id, role, tostring(err))
            -- In HYBRID/REALISTIC without contractor fallback, surface the REAL AI error!
            if settings.logisticsMode ~= ADConstants.MODE.MANAGER and not settings.allowContractor then
                local realMsg = ADUtils.formatText("ad_msg_ai_failed", role, tostring(err))
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, realMsg)
                return false
            end
        end
    end

    if settings.logisticsMode == ADConstants.MODE.MANAGER or settings.allowContractor then
        if settings.allowContractor and vehicle == nil then
            local fee = order.areaHa * ADConstants.CONTRACTOR_FEE_PER_HA
            if ADUtils.getFarmMoney(order.farmId) < fee then
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_money"))
                return false
            end
            ADUtils.addMoney(-fee, order.farmId, "CONTRACTOR")
            order.contractorCost = order.contractorCost + fee
            order.activeVehicleName = "Contractor"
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

    -- For optional WEEDING without a weeder/sprayer, skip gracefully instead of blocking harvest!
    if role == "WEED" then
        order.weedDone = true
        self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, order.progress, "Weed skipped")
        return false
    end

    -- For optional FERTILIZING without a sprayer/spreader, skip gracefully so the planted crop still grows!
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
        self:setOrderState(order, ADConstants.STATE.ERROR, order.progress,
            ADUtils.formatText("ad_msg_ai_failed", role, "missing_header"))
        return false
    end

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

function ADDirectorManager:tryStartRealDelivery(order, settings)
    if settings.logisticsMode == ADConstants.MODE.MANAGER then
        return false
    end
    local field = ADFieldJobService.getFieldById(order.fieldId)
    local fx, fz = nil, nil
    if field ~= nil then
        fx, fz = ADFieldJobService.getFieldCenter(field)
    end
    local busy = self:getBusyVehicleIds()
    local trailerVeh = ADFieldJobService.findIdleVehicleForRole(order.farmId, "TRAILER", order.cropName, busy, fx, fz, true)
    if trailerVeh == nil then
        return false
    end

    local targetStation = nil
    local stationName = ""
    local pricePerLiter = 0
    local fillTypeIdx = ADUtils.getFillTypeIndexByName(order.cropName)

    if order.sellStrategy == ADConstants.SELL.SELL_NOW then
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
        return false
    end

    self:maintainActiveVehicle(order, trailerVeh, settings)

    local loaded = ADLogisticsService.loadTrailer(order.farmId, trailerVeh, order.cropName, order.harvestLiters)
    if loaded <= 0 then
        return false
    end

    local job, err = ADLogisticsService.startDeliverJob(trailerVeh, order.farmId, targetStation, fillTypeIdx)
    if job == nil then
        ADLogisticsService.drainTrailer(order.farmId, trailerVeh, order.cropName)
        ADUtils.warn("Order #%d real AIJobDeliver fallback reason: %s", order.id, tostring(err))
        return false
    end

    order.activeVehicleId = trailerVeh.id or 0
    order.activeVehicleName = ADFieldJobService.getVehicleDisplayName(trailerVeh)
    order.usingRealDeliver = true
    order.deliverStationName = stationName
    order.deliverPricePerLiter = pricePerLiter
    order.loadedOnTrailerLiters = loaded
    order.stageTimerMs = 0
    order.lastNote = string.format("-> %s (%d L)", stationName, math.floor(loaded))
    self.dirty = true
    return true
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

    -- Monitor active AIJobGoTo trip to fetch & auto-attach an unattached implement
    if order.attachingPhase and order.activeVehicleId > 0 then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = ADFieldJobService.getVehicleById(order.activeVehicleId)
        local impl = ADFieldJobService.getVehicleById(order.pendingImplementId)
        local pendingRole = order.pendingRole or self:roleForState(st)
        if vehicle == nil or impl == nil then
            self:releaseVehicle(order)
            self:beginFieldStage(order, settings, pendingRole, 1.0)
            return
        end
        local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
        local ix, _, iz = ADFieldJobService.getEntityWorldPos(impl)
        local dist = ADFieldJobService.getDistance2D(vx, vz, ix, iz)
        local isAI = vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() or false
        if dist <= 30 or not isAI then
            if isAI then
                ADFieldJobService.stopVehicleAI(vehicle)
            end
            local attached, aErr = ADFieldJobService.tryAttachImplement(vehicle, impl, order.farmId)
            order.attachingPhase = false
            order.pendingImplementId = 0
            order.pendingRole = nil
            if attached then
                ADUtils.log("Order #%d arrived & attached %s to %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), ADFieldJobService.getVehicleDisplayName(vehicle))
                self:beginFieldStage(order, settings, pendingRole, 1.0, vehicle)
            else
                ADUtils.warn("Order #%d arrived but could not attach %s: %s", order.id,
                    ADFieldJobService.getVehicleDisplayName(impl), tostring(aErr))
                self:releaseVehicle(order)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress,
                    ADUtils.formatText("ad_msg_ai_failed", tostring(pendingRole), tostring(aErr)))
            end
        end
        return
    end

    -- Monitor active REAL AIJobDeliver trailer trip
    if order.usingRealDeliver and order.activeVehicleId > 0 then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = ADFieldJobService.getVehicleById(order.activeVehicleId)
        if vehicle ~= nil then
            self:maintainActiveVehicle(order, vehicle, settings)
        end
        local isAI = vehicle ~= nil and vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() or false
        local timedOut = (settings.logisticsMode == ADConstants.MODE.HYBRID) and (order.stageTimerMs >= ADConstants.LOGISTICS_TIMEOUT_MS)

        if not isAI or timedOut then
            if timedOut and vehicle ~= nil then
                ADFieldJobService.stopVehicleAI(vehicle)
                ADUtils.warn("Order #%d delivery timed out in HYBRID mode; finishing via direct fallback.", order.id)
            end
            local leftover = ADLogisticsService.drainTrailer(order.farmId, vehicle, order.cropName)
            local physicallyDelivered = math.max(0, (order.loadedOnTrailerLiters or 0) - leftover)
            local remainingUnloaded = math.max(0, (order.harvestLiters or 0) - physicallyDelivered)
            self:releaseVehicle(order)

            if order.sellStrategy == ADConstants.SELL.SELL_NOW and physicallyDelivered > 0 then
                order.revenue = (order.revenue or 0) + (physicallyDelivered * (order.deliverPricePerLiter or 0))
            end

            order.harvestLiters = remainingUnloaded
            if remainingUnloaded > 1 then
                if settings.logisticsMode == ADConstants.MODE.REALISTIC and not timedOut then
                    if self:tryStartRealDelivery(order, settings) then
                        return
                    end
                end
                self:completeLogisticsDirect(order, settings)
            else
                if order.sellStrategy == ADConstants.SELL.SELL_BEST_MONTH then
                    self:setOrderState(order, ADConstants.STATE.WAITING_PRICE, 92, order.deliverStationName)
                else
                    self:finishOrderOrRepeat(order, string.format("%s (%d L)", order.deliverStationName, math.floor(physicallyDelivered)))
                end
            end
        end
        return
    end

    -- Monitor active REAL AIJobFieldWork
    if order.usingRealJob and order.activeVehicleId > 0 then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local vehicle = ADFieldJobService.getVehicleById(order.activeVehicleId)

        if vehicle ~= nil then
            self:maintainActiveVehicle(order, vehicle, settings)
        end

        if vehicle ~= nil and st == ADConstants.STATE.PLANTING then
            local okRefill, cost, reason = ADLogisticsService.checkAndTopUpVehicle(order.farmId, vehicle, { "SEEDS" }, settings.freightPct)
            order.seedCost = (order.seedCost or 0) + (cost or 0)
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
            order.fertilizerCost = (order.fertilizerCost or 0) + (cost or 0)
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

        local isAI = vehicle ~= nil and vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() or false
        if not isAI then
            if st == ADConstants.STATE.HARVESTING and vehicle ~= nil then
                self:unloadCombineIfNeeded(order, vehicle, true)
            end

            local stillHarvestable = false
            if st == ADConstants.STATE.HARVESTING then
                stillHarvestable = ADFieldJobService.isFieldReadyForHarvest(order.fieldId, order.cropName)
            end
            local stoppedTooEarly = (order.stageTimerMs < ADConstants.MIN_REAL_STAGE_MS) or stillHarvestable

            if stoppedTooEarly then
                if (order.retryCount or 0) < ADConstants.MAX_STAGE_RETRIES then
                    order.retryCount = (order.retryCount or 0) + 1
                    self:releaseVehicle(order)
                    local role, durFactor = self:roleForState(st)
                    ADUtils.log("Order #%d (%s) stopped early / crop remains; auto-retry %d/%d",
                        order.id, ADConstants.getStateName(st), order.retryCount, ADConstants.MAX_STAGE_RETRIES)
                    self:beginFieldStage(order, settings, role, durFactor)
                    return
                end
                -- Retries exhausted on a stage that didn't finish: DO NOT falsely advance!
                self:releaseVehicle(order)
                self:setOrderState(order, ADConstants.STATE.ERROR, order.progress,
                    ADUtils.formatText("ad_msg_ai_stopped", ADConstants.getStateName(st)))
                return
            end

            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end
        return
    end

    -- =========================================================================
    -- State Machine Transitions
    -- =========================================================================
    if st == ADConstants.STATE.QUEUED then
        local runningNow = self:countRunningOrders(order.farmId)
        if runningNow >= settings.maxWorkers then
            order.lastNote = "Queue"
            return
        end

        if order.cycleType == ADConstants.CYCLE.SELL_FROM_SILO then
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

            if sameCrop and info.isReadyToHarvest and order.cycleType == ADConstants.CYCLE.FULL_CYCLE then
                self:setOrderState(order, ADConstants.STATE.HARVESTING, 72, "Ready!")
                self:beginFieldStage(order, settings, "HARVEST", 1.0)
            elseif sameCrop then
                self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, string.format("%d/%d", info.growthState, info.maxGrowthState))
            else
                -- Check seasonal planting window before starting soil prep/planting!
                if not ADFieldJobService.canCropBePlantedNow(order.cropName) then
                    self:setOrderState(order, ADConstants.STATE.WAITING_SEASON, 5, ADUtils.getFillTypeTitle(order.cropName))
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

    elseif st == ADConstants.STATE.WAITING_SEASON then
        if ADFieldJobService.canCropBePlantedNow(order.cropName) then
            self:setOrderState(order, ADConstants.STATE.QUEUED, 6, "Season OK")
        end

    elseif st == ADConstants.STATE.PREPARE_SOIL then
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
        -- Prevent phantom seed purchase when no sower exists and Contractor/Manager mode is off!
        if match == nil and settings.logisticsMode ~= ADConstants.MODE.MANAGER and not settings.allowContractor then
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
            local msg = reason == "no_money" and ADUtils.getText("ad_msg_no_money") or tostring(reason)
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, msg)
            return
        end
        order.seedCost = order.seedCost + cost
        local note = string.format("Silo:%dL / Loja:%dL", math.floor(pulled), math.floor(bought))
        self:setOrderState(order, ADConstants.STATE.PLANTING, 25, note)
        local preVeh = (match ~= nil and not match.needsAttach) and match.vehicle or nil
        self:beginFieldStage(order, settings, "PLANT", 0.9, preVeh)

    elseif st == ADConstants.STATE.PLANTING then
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
        -- If no sprayer/spreader exists and Contractor/Manager mode is off, skip optional fertilization gracefully!
        if match == nil and settings.logisticsMode ~= ADConstants.MODE.MANAGER and not settings.allowContractor then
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
            local msg = reason == "no_money" and ADUtils.getText("ad_msg_no_money") or tostring(reason)
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, msg)
            return
        end
        order.fertilizerCost = order.fertilizerCost + cost
        local note = string.format("%s S:%dL L:%dL", ADUtils.getFillTypeTitle(usedType or "FERTILIZER"), math.floor(pulled), math.floor(bought))
        self:setOrderState(order, ADConstants.STATE.FERTILIZING, 46, note)
        local preVeh = (match ~= nil and not match.needsAttach) and match.vehicle or nil
        self:beginFieldStage(order, settings, "FERTILIZE", 0.6, preVeh)

    elseif st == ADConstants.STATE.FERTILIZING then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(58, math.floor(46 + pct * 12))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.WEEDING then
        self:chargeStageWage(order, dtMs, settings)
        order.stageTimerMs = order.stageTimerMs + dtMs
        local pct = ADUtils.safeDiv(order.stageTimerMs, order.stageDurationMs, 1)
        order.progress = math.min(66, math.floor(58 + pct * 8))
        if order.stageTimerMs >= order.stageDurationMs then
            self:releaseVehicle(order)
            self:advanceAfterStage(order, settings)
        end

    elseif st == ADConstants.STATE.WAITING_GROWTH then
        local ready, gState, maxState = ADFieldJobService.isFieldReadyForHarvest(order.fieldId, order.cropName)
        if ready then
            self:setOrderState(order, ADConstants.STATE.HARVESTING, 72, "Ready!")
            self:beginFieldStage(order, settings, "HARVEST", 1.0)
        elseif settings.autoWeed and not order.weedDone and gState >= 1 and gState <= 2 and maxState > 2 then
            self:setOrderState(order, ADConstants.STATE.WEEDING, 60, "Weed control")
            self:beginFieldStage(order, settings, "WEED", 0.5)
        elseif settings.doubleFertilize and (order.fertPasses or 0) < 2 and gState >= 2 and gState < maxState then
            self:setOrderState(order, ADConstants.STATE.RESUPPLY_FERT, 64, "2a Fertilização (+100%)")
        elseif maxState > 0 then
            local ratio = ADUtils.clamp(ADUtils.safeDiv(gState, maxState, 0), 0, 1)
            order.progress = math.floor(58 + ratio * 13)
            order.lastNote = string.format("%d/%d", gState, maxState)
        else
            order.stageTimerMs = order.stageTimerMs + dtMs
            order.lastNote = "Growing..."
            if order.stageTimerMs >= 30000 and settings.logisticsMode == ADConstants.MODE.MANAGER then
                self:setOrderState(order, ADConstants.STATE.HARVESTING, 72, "")
                self:beginFieldStage(order, settings, "HARVEST", 1.0)
            end
        end

    elseif st == ADConstants.STATE.HARVESTING then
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
            if not order.realHarvestMeasured then
                local profile = ADConstants.getCropProfile(order.cropName)
                local fertBonus = (order.fertPasses or 0) >= 2 and 1.45 or ((order.fertPasses or 0) == 1 and 1.225 or 1.0)
                order.harvestLiters = math.floor(order.areaHa * profile.yieldPerHa * fertBonus)
            else
                self:finishOrderOrRepeat(order, "0 L")
                return
            end
        end

        if order.stageTimerMs == 0 and self:tryStartRealDelivery(order, settings) then
            return
        end

        if settings.logisticsMode == ADConstants.MODE.REALISTIC and not settings.allowContractor then
            self:setOrderState(order, ADConstants.STATE.ERROR, order.progress, ADUtils.getText("ad_msg_no_trailer"))
            return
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
                self:setOrderState(order, ADConstants.STATE.SELLING, 96, best.name)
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
        local msg = ADUtils.formatText("ad_msg_sold",
            order.workerName,
            math.floor(sellQty),
            ADUtils.getFillTypeTitle(order.cropName),
            stationName,
            math.floor(netRev)
        )
        self:finishOrderOrRepeat(order, msg)
    end
end

function ADDirectorManager:completeLogisticsDirect(order, settings)
    if order.sellStrategy == ADConstants.SELL.STORE_ONLY then
        local stored = ADLogisticsService.addToFarmStorage(order.farmId, order.cropName, order.harvestLiters)
        local msg = ADUtils.formatText("ad_msg_stored", order.workerName, math.floor(stored), ADUtils.getFillTypeTitle(order.cropName))
        self:finishOrderOrRepeat(order, msg)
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
    if st == ADConstants.STATE.PREPARE_SOIL then
        self:setOrderState(order, ADConstants.STATE.RESUPPLY_SEED, 20, "")
    elseif st == ADConstants.STATE.PLANTING then
        self:setOrderState(order, ADConstants.STATE.RESUPPLY_FERT, 42, "")
    elseif st == ADConstants.STATE.FERTILIZING then
        order.fertPasses = (order.fertPasses or 0) + 1
        if order.cycleType == ADConstants.CYCLE.PLANT_ONLY then
            self:finishOrderOrRepeat(order, ADUtils.getText("ad_msg_plant_done"))
        else
            self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 58, string.format("Fert %d/2", math.min(2, order.fertPasses)))
        end
    elseif st == ADConstants.STATE.WEEDING then
        order.weedDone = true
        self:setOrderState(order, ADConstants.STATE.WAITING_GROWTH, 66, "Weed OK")
    elseif st == ADConstants.STATE.HARVESTING then
        if not order.realHarvestMeasured and order.harvestLiters <= 0 then
            local profile = ADConstants.getCropProfile(order.cropName)
            local fertBonus = (order.fertPasses or 0) >= 2 and 1.45 or ((order.fertPasses or 0) == 1 and 1.225 or 1.0)
            order.harvestLiters = math.floor(order.areaHa * profile.yieldPerHa * fertBonus)
        end
        self:setOrderState(order, ADConstants.STATE.LOGISTICS_DELIVER, 86, string.format("%d L", math.floor(order.harvestLiters)))
    end
end

function ADDirectorManager:finishOrderOrRepeat(order, note)
    order.cyclesCompleted = (order.cyclesCompleted or 0) + 1
    if order.autoRepeat and order.cycleType == ADConstants.CYCLE.FULL_CYCLE then
        order.harvestLiters = 0
        order.realHarvestMeasured = false
        order.fertPasses = 0
        order.weedDone = false
        order.retryCount = 0
        order.stageTimerMs = 0
        self:setOrderState(order, ADConstants.STATE.QUEUED, 0, string.format("Ciclo %d OK", order.cyclesCompleted))
    else
        self:setOrderState(order, ADConstants.STATE.COMPLETED, 100, note or "OK")
    end
    self.dirty = true
    self:broadcastFullSync()
end

function ADDirectorManager:runHusbandryCareAllFarms()
    if g_farmManager == nil or g_farmManager.farms == nil then
        return
    end
    for _, farm in pairs(g_farmManager.farms) do
        local fid = farm ~= nil and farm.farmId or 0
        if fid > 0 then
            local s = self:getFarmSettings(fid)
            if s.autoAnimals then
                local ok, actions, cost = pcall(ADHusbandryService.runFarmCareTick, fid, s.freightPct)
                if ok and actions ~= nil and actions > 0 then
                    local st = self:getFarmStats(fid)
                    st.careActions = (st.careActions or 0) + actions
                    st.careCost = (st.careCost or 0) + (cost or 0)
                    self.dirty = true
                end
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

    self:updateMarketPeaks()

    for _, order in pairs(self.orders) do
        local ok, err = pcall(self.processOrder, self, order, stepDt)
        if not ok then
            ADUtils.warn("Order #%d processing error: %s", order.id or 0, tostring(err))
        end
    end

    if self.husbandryElapsedMs >= ADConstants.HUSBANDRY_INTERVAL_MS then
        self.husbandryElapsedMs = 0
        self:runHusbandryCareAllFarms()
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
    local event = ADDirectorSyncEvent.new(self.orders, self.farmSettings, self.farmStats, self.nextOrderId)
    if targetConnection ~= nil then
        targetConnection:sendEvent(event)
    else
        g_server:broadcastEvent(event, false)
    end
end

function ADDirectorManager:applySyncedState(orders, farmSettings, farmStats, nextOrderId)
    self.orders = orders or {}
    self.farmSettings = farmSettings or {}
    self.farmStats = farmStats or {}
    self.nextOrderId = nextOrderId or 1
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

    xmlFile:setInt("autoDirector#nextOrderId", self.nextOrderId)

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
        xmlFile:setBool(key .. "#allowContractor", s.allowContractor)
        xmlFile:setBool(key .. "#doubleFertilize", s.doubleFertilize ~= false)
        xmlFile:setBool(key .. "#autoWeed", s.autoWeed ~= false)
        xmlFile:setBool(key .. "#autoMaintenance", s.autoMaintenance ~= false)
        xmlFile:setBool(key .. "#autoAnimals", s.autoAnimals ~= false)
        xmlFile:setBool(key .. "#showHud", s.showHud)
        local st = self:getFarmStats(farmId)
        xmlFile:setInt(key .. "#careActions", st.careActions or 0)
        xmlFile:setFloat(key .. "#careCost", st.careCost or 0)
        xmlFile:setFloat(key .. "#maintCost", st.maintCost or 0)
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

    xmlFile:save()
    xmlFile:delete()
    ADUtils.log("Saved %d orders, %d farm settings, %d peak prices to %s", oIdx, sIdx, pIdx, filename)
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

    self.nextOrderId = xmlFile:getInt("autoDirector#nextOrderId", 1)
    self.peakPrices = {}
    self.farmSettings = {}
    self.farmStats = {}
    self.orders = {}

    xmlFile:iterate("autoDirector.peakPrices.crop", function(_, key)
        local name = xmlFile:getString(key .. "#name", "")
        local price = xmlFile:getFloat(key .. "#price", 0)
        if name ~= "" and price > 0 then
            self.peakPrices[name] = price
        end
    end)

    xmlFile:iterate("autoDirector.farmSettings.farm", function(_, key)
        local fid = xmlFile:getInt(key .. "#farmId", 1)
        self.farmSettings[fid] = {
            farmId = fid,
            logisticsMode = xmlFile:getInt(key .. "#logisticsMode", ADConstants.MODE.HYBRID),
            maxWorkers = xmlFile:getInt(key .. "#maxWorkers", ADConstants.DEFAULT_MAX_WORKERS),
            hourlyWage = xmlFile:getInt(key .. "#hourlyWage", ADConstants.DEFAULT_HOURLY_WAGE),
            freightPct = xmlFile:getInt(key .. "#freightPct", ADConstants.DEFAULT_FREIGHT_PCT),
            allowContractor = xmlFile:getBool(key .. "#allowContractor", false),
            doubleFertilize = xmlFile:getBool(key .. "#doubleFertilize", true),
            autoWeed = xmlFile:getBool(key .. "#autoWeed", true),
            autoMaintenance = xmlFile:getBool(key .. "#autoMaintenance", true),
            autoAnimals = xmlFile:getBool(key .. "#autoAnimals", true),
            showHud = xmlFile:getBool(key .. "#showHud", true),
        }
        self.farmStats[fid] = {
            careActions = xmlFile:getInt(key .. "#careActions", 0),
            careCost = xmlFile:getFloat(key .. "#careCost", 0),
            maintCost = xmlFile:getFloat(key .. "#maintCost", 0),
        }
    end)

    xmlFile:iterate("autoDirector.orders.order", function(_, key)
        local id = xmlFile:getInt(key .. "#id", 0)
        if id > 0 then
            local loadedState = xmlFile:getInt(key .. "#state", ADConstants.STATE.QUEUED)
            local activeFieldStage = (loadedState == ADConstants.STATE.PREPARE_SOIL
                or loadedState == ADConstants.STATE.PLANTING
                or loadedState == ADConstants.STATE.FERTILIZING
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

    xmlFile:delete()
    ADUtils.log("Loaded AutoDirector state from %s", filename)
end
