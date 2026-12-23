-- =============================================================================
-- FS22_AutoDirector - DirectorEvents.lua (v1.3)
-- Server-authoritative multiplayer Event classes with strict farmId/admin
-- validation and symmetric bit-packed stream serialization.
-- =============================================================================

local function getFarmBits()
    if FarmManager ~= nil and FarmManager.FARM_ID_SEND_NUM_BITS ~= nil then
        return FarmManager.FARM_ID_SEND_NUM_BITS
    end
    return 4
end

-- -----------------------------------------------------------------------------
-- 1. ADDirectorSyncEvent (Server -> Client(s))
-- -----------------------------------------------------------------------------
ADDirectorSyncEvent = {}
local ADDirectorSyncEvent_mt = Class(ADDirectorSyncEvent, Event)
InitEventClass(ADDirectorSyncEvent, "ADDirectorSyncEvent")

function ADDirectorSyncEvent.emptyNew()
    return Event.new(ADDirectorSyncEvent_mt)
end

function ADDirectorSyncEvent.new(manager)
    local self = ADDirectorSyncEvent.emptyNew()
    self.orders = (manager ~= nil and manager.orders) or {}
    self.farmSettings = (manager ~= nil and manager.farmSettings) or {}
    self.farmStats = (manager ~= nil and manager.farmStats) or {}
    self.workerStats = (manager ~= nil and manager.workerStats) or {}
    self.templates = (manager ~= nil and manager.templates) or {}
    self.auditLog = (manager ~= nil and manager.auditLog) or {}
    self.alerts = (manager ~= nil and manager.alerts) or {}
    self.nextOrderId = (manager ~= nil and manager.nextOrderId) or 1
    return self
end

function ADDirectorSyncEvent:writeStream(streamId, connection)
    local bits = getFarmBits()
    streamWriteInt32(streamId, self.nextOrderId or 1)

    local sList = {}
    for _, s in pairs(self.farmSettings) do table.insert(sList, s) end
    streamWriteUInt16(streamId, #sList)
    for _, s in ipairs(sList) do
        local fid = s.farmId or 1
        local st = self.farmStats[fid] or {}
        streamWriteUIntN(streamId, fid, bits)
        streamWriteUIntN(streamId, s.logisticsMode or 1, 3)
        streamWriteUIntN(streamId, s.maxWorkers or 6, 6)
        streamWriteInt32(streamId, s.hourlyWage or 1200)
        streamWriteUIntN(streamId, s.freightPct or 5, 6)
        streamWriteUIntN(streamId, s.subsidyPct or 0, 6)
        streamWriteUIntN(streamId, s.speedLimitKmh or 32, 6)
        streamWriteBool(streamId, s.allowContractor == true)
        streamWriteBool(streamId, s.autoRent == true)
        streamWriteBool(streamId, s.doubleFertilize ~= false)
        streamWriteBool(streamId, s.autoWeed ~= false)
        streamWriteBool(streamId, s.autoLime ~= false)
        streamWriteBool(streamId, s.autoMaintenance ~= false)
        streamWriteBool(streamId, s.autoAnimals ~= false)
        streamWriteBool(streamId, s.autoSellProductions == true)
        streamWriteBool(streamId, s.autoExpand == true)
        streamWriteBool(streamId, s.cropRotation == true)
        streamWriteBool(streamId, s.caseiroEnabled == true)
        streamWriteUIntN(streamId, s.caseiroGoal or 1, 3)
        streamWriteBool(streamId, s.showHud ~= false)
        streamWriteInt32(streamId, st.careActions or 0)
        streamWriteFloat32(streamId, st.careCost or 0)
        streamWriteFloat32(streamId, st.maintCost or 0)
        streamWriteFloat32(streamId, st.loanBalance or 0)
        streamWriteFloat32(streamId, st.prodRev or 0)
    end

    local oList = {}
    for _, o in pairs(self.orders) do table.insert(oList, o) end
    streamWriteUInt16(streamId, #oList)
    for _, o in ipairs(oList) do
        streamWriteInt32(streamId, o.id or 0)
        streamWriteUIntN(streamId, o.farmId or 1, bits)
        streamWriteUInt16(streamId, o.fieldId or 0)
        streamWriteFloat32(streamId, o.areaHa or 1.0)
        streamWriteString(streamId, tostring(o.cropName or "WHEAT"))
        streamWriteUIntN(streamId, o.cycleType or 1, 4)
        streamWriteUIntN(streamId, o.sellStrategy or 1, 3)
        streamWriteBool(streamId, o.autoRepeat == true)
        streamWriteString(streamId, tostring(o.workerName or ""))
        streamWriteUIntN(streamId, o.state or 1, 5)
        streamWriteUIntN(streamId, o.prevState or 1, 5)
        streamWriteUIntN(streamId, ADUtils.clamp(o.progress or 0, 0, 100), 7)
        streamWriteInt32(streamId, o.activeVehicleId or 0)
        streamWriteString(streamId, tostring(o.activeVehicleName or "-"))
        streamWriteUIntN(streamId, ADUtils.clamp(o.fertPasses or 0, 0, 3), 2)
        streamWriteBool(streamId, o.weedDone == true)
        streamWriteBool(streamId, o.limeDone == true)
        streamWriteFloat32(streamId, o.seedCost or 0)
        streamWriteFloat32(streamId, o.fertilizerCost or 0)
        streamWriteFloat32(streamId, o.wageCost or 0)
        streamWriteFloat32(streamId, o.contractorCost or 0)
        streamWriteFloat32(streamId, o.freightCost or 0)
        streamWriteFloat32(streamId, o.harvestLiters or 0)
        streamWriteFloat32(streamId, o.revenue or 0)
        streamWriteString(streamId, tostring(o.lastNote or ""))
        streamWriteUInt16(streamId, o.cyclesCompleted or 0)
    end

    -- Worker ranking (compact)
    local wEntries = {}
    for fid, tbl in pairs(self.workerStats) do
        for name, ws in pairs(tbl) do
            table.insert(wEntries, { fid = fid, name = name, ws = ws })
        end
    end
    streamWriteUInt16(streamId, #wEntries)
    for _, e in ipairs(wEntries) do
        streamWriteUIntN(streamId, e.fid, bits)
        streamWriteString(streamId, tostring(e.name))
        streamWriteFloat32(streamId, e.ws.revenue or 0)
        streamWriteFloat32(streamId, e.ws.cost or 0)
        streamWriteFloat32(streamId, e.ws.ha or 0)
        streamWriteUInt16(streamId, e.ws.cycles or 0)
    end

    -- Audit log (up to MAX_AUDIT_LOG)
    local aCount = math.min(#self.auditLog, ADConstants.MAX_AUDIT_LOG)
    streamWriteUInt8(streamId, aCount)
    for i = 1, aCount do
        local a = self.auditLog[i]
        streamWriteString(streamId, tostring(a.time or ""))
        streamWriteString(streamId, tostring(a.actor or ""))
        streamWriteString(streamId, tostring(a.text or ""))
    end

    -- Priority alerts
    local alCount = math.min(#self.alerts, ADConstants.MAX_ALERTS)
    streamWriteUInt8(streamId, alCount)
    for i = 1, alCount do
        local al = self.alerts[i]
        streamWriteString(streamId, tostring(al.text or ""))
        streamWriteUIntN(streamId, al.level or 1, 3)
    end

    -- Saved templates
    local tEntries = {}
    for fid, list in pairs(self.templates) do
        for _, tpl in ipairs(list) do
            table.insert(tEntries, { fid = fid, tpl = tpl })
        end
    end
    streamWriteUInt8(streamId, math.min(#tEntries, 64))
    for i = 1, math.min(#tEntries, 64) do
        local e = tEntries[i]
        streamWriteUIntN(streamId, e.fid, bits)
        streamWriteString(streamId, tostring(e.tpl.cropName or "WHEAT"))
        streamWriteUIntN(streamId, e.tpl.cycleType or 1, 4)
        streamWriteUIntN(streamId, e.tpl.sellStrategy or 1, 3)
        streamWriteBool(streamId, e.tpl.autoRepeat == true)
    end
end

function ADDirectorSyncEvent:readStream(streamId, connection)
    local bits = getFarmBits()
    self.nextOrderId = streamReadInt32(streamId)

    self.farmSettings = {}
    self.farmStats = {}
    local sCount = streamReadUInt16(streamId)
    for _ = 1, sCount do
        local fid = streamReadUIntN(streamId, bits)
        self.farmSettings[fid] = {
            farmId = fid,
            logisticsMode = streamReadUIntN(streamId, 3),
            maxWorkers = streamReadUIntN(streamId, 6),
            hourlyWage = streamReadInt32(streamId),
            freightPct = streamReadUIntN(streamId, 6),
            subsidyPct = streamReadUIntN(streamId, 6),
            speedLimitKmh = streamReadUIntN(streamId, 6),
            allowContractor = streamReadBool(streamId),
            autoRent = streamReadBool(streamId),
            doubleFertilize = streamReadBool(streamId),
            autoWeed = streamReadBool(streamId),
            autoLime = streamReadBool(streamId),
            autoMaintenance = streamReadBool(streamId),
            autoAnimals = streamReadBool(streamId),
            autoSellProductions = streamReadBool(streamId),
            autoExpand = streamReadBool(streamId),
            cropRotation = streamReadBool(streamId),
            caseiroEnabled = streamReadBool(streamId),
            caseiroGoal = streamReadUIntN(streamId, 3),
            showHud = streamReadBool(streamId),
        }
        self.farmStats[fid] = {
            careActions = streamReadInt32(streamId),
            careCost = streamReadFloat32(streamId),
            maintCost = streamReadFloat32(streamId),
            loanBalance = streamReadFloat32(streamId),
            prodRev = streamReadFloat32(streamId),
        }
    end

    self.orders = {}
    local oCount = streamReadUInt16(streamId)
    for _ = 1, oCount do
        local id = streamReadInt32(streamId)
        self.orders[id] = {
            id = id,
            farmId = streamReadUIntN(streamId, bits),
            fieldId = streamReadUInt16(streamId),
            areaHa = streamReadFloat32(streamId),
            cropName = streamReadString(streamId),
            cycleType = streamReadUIntN(streamId, 4),
            sellStrategy = streamReadUIntN(streamId, 3),
            autoRepeat = streamReadBool(streamId),
            workerName = streamReadString(streamId),
            state = streamReadUIntN(streamId, 5),
            prevState = streamReadUIntN(streamId, 5),
            progress = streamReadUIntN(streamId, 7),
            activeVehicleId = streamReadInt32(streamId),
            activeVehicleName = streamReadString(streamId),
            fertPasses = streamReadUIntN(streamId, 2),
            weedDone = streamReadBool(streamId),
            limeDone = streamReadBool(streamId),
            seedCost = streamReadFloat32(streamId),
            fertilizerCost = streamReadFloat32(streamId),
            wageCost = streamReadFloat32(streamId),
            contractorCost = streamReadFloat32(streamId),
            freightCost = streamReadFloat32(streamId),
            harvestLiters = streamReadFloat32(streamId),
            revenue = streamReadFloat32(streamId),
            lastNote = streamReadString(streamId),
            cyclesCompleted = streamReadUInt16(streamId),
        }
    end

    self.workerStats = {}
    local wCount = streamReadUInt16(streamId)
    for _ = 1, wCount do
        local fid = streamReadUIntN(streamId, bits)
        local name = streamReadString(streamId)
        self.workerStats[fid] = self.workerStats[fid] or {}
        self.workerStats[fid][name] = {
            revenue = streamReadFloat32(streamId),
            cost = streamReadFloat32(streamId),
            ha = streamReadFloat32(streamId),
            cycles = streamReadUInt16(streamId),
        }
    end

    self.auditLog = {}
    local aCount = streamReadUInt8(streamId)
    for _ = 1, aCount do
        table.insert(self.auditLog, {
            time = streamReadString(streamId),
            actor = streamReadString(streamId),
            text = streamReadString(streamId),
        })
    end

    self.alerts = {}
    local alCount = streamReadUInt8(streamId)
    for _ = 1, alCount do
        table.insert(self.alerts, {
            text = streamReadString(streamId),
            level = streamReadUIntN(streamId, 3),
        })
    end

    self.templates = {}
    local tCount = streamReadUInt8(streamId)
    for _ = 1, tCount do
        local fid = streamReadUIntN(streamId, bits)
        self.templates[fid] = self.templates[fid] or {}
        table.insert(self.templates[fid], {
            cropName = streamReadString(streamId),
            cycleType = streamReadUIntN(streamId, 4),
            sellStrategy = streamReadUIntN(streamId, 3),
            autoRepeat = streamReadBool(streamId),
        })
    end

    self:run(connection)
end

function ADDirectorSyncEvent:run(connection)
    if AutoDirector ~= nil and AutoDirector.manager ~= nil then
        AutoDirector.manager:applySyncedState(self)
    end
end

-- -----------------------------------------------------------------------------
-- 2. ADFeedbackEvent (Server -> Client)
-- -----------------------------------------------------------------------------
ADFeedbackEvent = {}
local ADFeedbackEvent_mt = Class(ADFeedbackEvent, Event)
InitEventClass(ADFeedbackEvent, "ADFeedbackEvent")

function ADFeedbackEvent.emptyNew()
    return Event.new(ADFeedbackEvent_mt)
end

function ADFeedbackEvent.new(messageKey)
    local self = ADFeedbackEvent.emptyNew()
    self.messageKey = tostring(messageKey or "")
    return self
end

function ADFeedbackEvent:writeStream(streamId, connection)
    streamWriteString(streamId, self.messageKey)
end

function ADFeedbackEvent:readStream(streamId, connection)
    self.messageKey = streamReadString(streamId)
    self:run(connection)
end

function ADFeedbackEvent:run(connection)
    local text = ADUtils.getText(self.messageKey, self.messageKey)
    if ADDirectorScreen ~= nil and ADDirectorScreen.instance ~= nil and ADDirectorScreen.instance.isOpen then
        ADDirectorScreen.instance:showFeedback(text)
    else
        ADUtils.notify(text, 3500)
    end
end

-- -----------------------------------------------------------------------------
-- 3. ADCreateOrderEvent (Client -> Server)
-- -----------------------------------------------------------------------------
ADCreateOrderEvent = {}
local ADCreateOrderEvent_mt = Class(ADCreateOrderEvent, Event)
InitEventClass(ADCreateOrderEvent, "ADCreateOrderEvent")

function ADCreateOrderEvent.emptyNew()
    return Event.new(ADCreateOrderEvent_mt)
end

function ADCreateOrderEvent.new(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat)
    local self = ADCreateOrderEvent.emptyNew()
    self.farmId = farmId or 1
    self.fieldId = fieldId or 0
    self.cropName = tostring(cropName or "WHEAT")
    self.cycleType = cycleType or ADConstants.CYCLE.FULL_CYCLE
    self.sellStrategy = sellStrategy or ADConstants.SELL.SELL_NOW
    self.workerName = tostring(workerName or "AUTO")
    self.autoRepeat = autoRepeat == true
    return self
end

function ADCreateOrderEvent:writeStream(streamId, connection)
    local bits = getFarmBits()
    streamWriteUIntN(streamId, self.farmId, bits)
    streamWriteUInt16(streamId, self.fieldId)
    streamWriteString(streamId, self.cropName)
    streamWriteUIntN(streamId, self.cycleType, 4)
    streamWriteUIntN(streamId, self.sellStrategy, 3)
    streamWriteString(streamId, self.workerName)
    streamWriteBool(streamId, self.autoRepeat)
end

function ADCreateOrderEvent:readStream(streamId, connection)
    local bits = getFarmBits()
    self.farmId = streamReadUIntN(streamId, bits)
    self.fieldId = streamReadUInt16(streamId)
    self.cropName = streamReadString(streamId)
    self.cycleType = streamReadUIntN(streamId, 4)
    self.sellStrategy = streamReadUIntN(streamId, 3)
    self.workerName = streamReadString(streamId)
    self.autoRepeat = streamReadBool(streamId)
    self:run(connection)
end

function ADCreateOrderEvent:run(connection)
    if g_server ~= nil and AutoDirector ~= nil and AutoDirector.manager ~= nil then
        if not ADUtils.hasFarmPermission(connection, self.farmId) then
            if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission")) end
            return
        end
        local actor = ADAdminService.getActorName(connection)
        local _, err = AutoDirector.manager:createOrder(
            self.farmId, self.fieldId, self.cropName, self.cycleType, self.sellStrategy, self.workerName, self.autoRepeat, actor
        )
        if err ~= nil and connection ~= nil then
            connection:sendEvent(ADFeedbackEvent.new("ad_msg_" .. err))
        end
    end
end

function ADCreateOrderEvent.send(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat)
    if g_server ~= nil then
        return AutoDirector.manager:createOrder(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat, "Host")
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADCreateOrderEvent.new(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat))
    end
    return nil, nil
end

-- -----------------------------------------------------------------------------
-- 4. ADOrderActionEvent (Client -> Server)
-- -----------------------------------------------------------------------------
ADOrderActionEvent = {}
local ADOrderActionEvent_mt = Class(ADOrderActionEvent, Event)
InitEventClass(ADOrderActionEvent, "ADOrderActionEvent")

function ADOrderActionEvent.emptyNew()
    return Event.new(ADOrderActionEvent_mt)
end

function ADOrderActionEvent.new(farmId, orderId, action)
    local self = ADOrderActionEvent.emptyNew()
    self.farmId = farmId or 1
    self.orderId = orderId or 0
    self.action = action or ADConstants.ACTION.PAUSE
    return self
end

function ADOrderActionEvent:writeStream(streamId, connection)
    local bits = getFarmBits()
    streamWriteUIntN(streamId, self.farmId, bits)
    streamWriteInt32(streamId, self.orderId)
    streamWriteUIntN(streamId, self.action, 4)
end

function ADOrderActionEvent:readStream(streamId, connection)
    local bits = getFarmBits()
    self.farmId = streamReadUIntN(streamId, bits)
    self.orderId = streamReadInt32(streamId)
    self.action = streamReadUIntN(streamId, 4)
    self:run(connection)
end

function ADOrderActionEvent:run(connection)
    if g_server ~= nil and AutoDirector ~= nil and AutoDirector.manager ~= nil then
        if not ADUtils.hasFarmPermission(connection, self.farmId) then
            if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission")) end
            return
        end
        AutoDirector.manager:applyOrderAction(self.farmId, self.orderId, self.action, ADAdminService.getActorName(connection))
    end
end

function ADOrderActionEvent.send(farmId, orderId, action)
    if g_server ~= nil then
        AutoDirector.manager:applyOrderAction(farmId, orderId, action, "Host")
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADOrderActionEvent.new(farmId, orderId, action))
    end
end

-- -----------------------------------------------------------------------------
-- 5. ADSettingsEvent (Client -> Server)
-- -----------------------------------------------------------------------------
ADSettingsEvent = {}
local ADSettingsEvent_mt = Class(ADSettingsEvent, Event)
InitEventClass(ADSettingsEvent, "ADSettingsEvent")

function ADSettingsEvent.emptyNew()
    return Event.new(ADSettingsEvent_mt)
end

function ADSettingsEvent.new(farmId, settings)
    local self = ADSettingsEvent.emptyNew()
    self.farmId = farmId or 1
    self.settings = settings or {}
    return self
end

function ADSettingsEvent:writeStream(streamId, connection)
    local bits = getFarmBits()
    local s = self.settings
    streamWriteUIntN(streamId, self.farmId, bits)
    streamWriteUIntN(streamId, s.logisticsMode or 1, 3)
    streamWriteUIntN(streamId, s.maxWorkers or 6, 6)
    streamWriteInt32(streamId, s.hourlyWage or 1200)
    streamWriteUIntN(streamId, s.freightPct or 5, 6)
    streamWriteUIntN(streamId, s.subsidyPct or 0, 6)
    streamWriteUIntN(streamId, s.speedLimitKmh or 32, 6)
    streamWriteBool(streamId, s.allowContractor == true)
    streamWriteBool(streamId, s.autoRent == true)
    streamWriteBool(streamId, s.doubleFertilize ~= false)
    streamWriteBool(streamId, s.autoWeed ~= false)
    streamWriteBool(streamId, s.autoLime ~= false)
    streamWriteBool(streamId, s.autoMaintenance ~= false)
    streamWriteBool(streamId, s.autoAnimals ~= false)
    streamWriteBool(streamId, s.autoSellProductions == true)
    streamWriteBool(streamId, s.autoExpand == true)
    streamWriteBool(streamId, s.cropRotation == true)
    streamWriteBool(streamId, s.caseiroEnabled == true)
    streamWriteUIntN(streamId, s.caseiroGoal or 1, 3)
    streamWriteBool(streamId, s.showHud ~= false)
end

function ADSettingsEvent:readStream(streamId, connection)
    local bits = getFarmBits()
    self.farmId = streamReadUIntN(streamId, bits)
    self.settings = {
        logisticsMode = streamReadUIntN(streamId, 3),
        maxWorkers = streamReadUIntN(streamId, 6),
        hourlyWage = streamReadInt32(streamId),
        freightPct = streamReadUIntN(streamId, 6),
        subsidyPct = streamReadUIntN(streamId, 6),
        speedLimitKmh = streamReadUIntN(streamId, 6),
        allowContractor = streamReadBool(streamId),
        autoRent = streamReadBool(streamId),
        doubleFertilize = streamReadBool(streamId),
        autoWeed = streamReadBool(streamId),
        autoLime = streamReadBool(streamId),
        autoMaintenance = streamReadBool(streamId),
        autoAnimals = streamReadBool(streamId),
        autoSellProductions = streamReadBool(streamId),
        autoExpand = streamReadBool(streamId),
        cropRotation = streamReadBool(streamId),
        caseiroEnabled = streamReadBool(streamId),
        caseiroGoal = streamReadUIntN(streamId, 3),
        showHud = streamReadBool(streamId),
    }
    self:run(connection)
end

function ADSettingsEvent:run(connection)
    if g_server ~= nil and AutoDirector ~= nil and AutoDirector.manager ~= nil then
        if not ADUtils.hasFarmPermission(connection, self.farmId) then
            if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission")) end
            return
        end
        AutoDirector.manager:setFarmSettings(self.farmId, self.settings, false, ADAdminService.getActorName(connection))
    end
end

function ADSettingsEvent.send(farmId, settings)
    if g_server ~= nil then
        AutoDirector.manager:setFarmSettings(farmId, settings, false, "Host")
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADSettingsEvent.new(farmId, settings))
    end
end

-- -----------------------------------------------------------------------------
-- 6. ADAdminEvent (Client -> Server; Admin-gated for cheats/weather/time)
-- -----------------------------------------------------------------------------
ADAdminEvent = {}
local ADAdminEvent_mt = Class(ADAdminEvent, Event)
InitEventClass(ADAdminEvent, "ADAdminEvent")

function ADAdminEvent.emptyNew()
    return Event.new(ADAdminEvent_mt)
end

function ADAdminEvent.new(farmId, action, value)
    local self = ADAdminEvent.emptyNew()
    self.farmId = farmId or 1
    self.action = action or ADConstants.ADMIN_ACTION.ADD_MONEY
    self.value = value or 0
    return self
end

function ADAdminEvent:writeStream(streamId, connection)
    streamWriteUIntN(streamId, self.farmId, getFarmBits())
    streamWriteUIntN(streamId, self.action, 5)
    streamWriteInt32(streamId, self.value)
end

function ADAdminEvent:readStream(streamId, connection)
    self.farmId = streamReadUIntN(streamId, getFarmBits())
    self.action = streamReadUIntN(streamId, 5)
    self.value = streamReadInt32(streamId)
    self:run(connection)
end

function ADAdminEvent:run(connection)
    if g_server == nil or AutoDirector == nil or AutoDirector.manager == nil then
        return
    end
    local mgr = AutoDirector.manager
    local actor = ADAdminService.getActorName(connection)
    local A = ADConstants.ADMIN_ACTION

    -- Loan, sell-productions, clear alerts & buy-field use farm permission
    if self.action == A.LOAN_BORROW or self.action == A.LOAN_REPAY or self.action == A.LOAN_SETTLE
        or self.action == A.BUY_CHEAPEST_FIELD or self.action == A.SELL_PRODUCTIONS_NOW
    then
        if not ADUtils.hasFarmPermission(connection, self.farmId) then
            if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission")) end
            return
        end
        if self.action == A.LOAN_BORROW then
            ADAdminService.borrowLoan(mgr, self.farmId, self.value)
            mgr:addAudit(actor, string.format("Empréstimo +%d", self.value))
        elseif self.action == A.LOAN_REPAY then
            ADAdminService.repayLoan(mgr, self.farmId, self.value)
            mgr:addAudit(actor, string.format("Pagou empréstimo -%d", self.value))
        elseif self.action == A.LOAN_SETTLE then
            local owed = mgr:getFarmStats(self.farmId).loanBalance or 0
            ADAdminService.repayLoan(mgr, self.farmId, owed)
            mgr:addAudit(actor, "Quitou empréstimo")
        elseif self.action == A.BUY_CHEAPEST_FIELD then
            local ok, flId, price = ADAutomationService.buyCheapestFieldIfAffordable(self.farmId, 0)
            if ok then
                mgr:addAudit(actor, string.format("Comprou terra #%d (-%d)", flId or 0, math.floor(price or 0)))
                mgr:addAlert(string.format("Terra #%d adquirida!", flId or 0), 3)
            elseif connection ~= nil then
                connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_money"))
            end
        elseif self.action == A.SELL_PRODUCTIONS_NOW then
            local s = mgr:getFarmSettings(self.farmId)
            local sold, rev = ADAutomationService.sellProductionOutputs(self.farmId, s.freightPct, 1)
            local st = mgr:getFarmStats(self.farmId)
            st.prodRev = (st.prodRev or 0) + (rev or 0)
            mgr:addAudit(actor, string.format("Vendeu fábricas (%d): +%d", sold, math.floor(rev)))
        end
        mgr:broadcastFullSync()
        return
    end

    if self.action == A.CLEAR_ALERTS then
        mgr.alerts = {}
        mgr:broadcastFullSync()
        return
    end

    -- Privileged server Admin actions (Money / Achievements / Weather / Time)
    if not ADAdminService.isAdmin(connection) then
        if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_admin_only")) end
        return
    end

    if self.action == A.ADD_MONEY then
        ADAdminService.adjustMoney(self.farmId, self.value)
        mgr:addAudit(actor, string.format("Dinheiro %+d", self.value))
    elseif self.action == A.UNLOCK_ACHIEVEMENTS then
        local n = ADAdminService.unlockAllAchievements()
        mgr:addAudit(actor, string.format("Conquistas (%d)", n))
        mgr:addAlert(string.format("Conquistas disparadas: %d", n), 3)
    elseif self.action == A.TIME_ADD_HOURS then
        ADAdminService.advanceHours(self.value)
        mgr:addAudit(actor, string.format("Avançou +%dh", self.value))
    elseif self.action == A.TIME_SKIP_NIGHT then
        ADAdminService.skipNight()
        mgr:addAudit(actor, "Pulou a noite (07:00)")
    elseif self.action == A.TIME_SET_SCALE then
        ADAdminService.setTimeScale(self.value)
        mgr:addAudit(actor, string.format("Tempo %dx", self.value))
    elseif self.action == A.WEATHER_SUN then
        ADAdminService.setWeather(false)
        mgr:addAudit(actor, "Clima: Sol")
    elseif self.action == A.WEATHER_RAIN then
        ADAdminService.setWeather(true)
        mgr:addAudit(actor, "Clima: Chuva")
    end
    mgr:broadcastFullSync()
end

function ADAdminEvent.send(farmId, action, value)
    if g_server ~= nil then
        ADAdminEvent.new(farmId, action, value):run(nil)
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADAdminEvent.new(farmId, action, value))
    end
end

-- -----------------------------------------------------------------------------
-- 7. ADFleetEvent (Client -> Server; Chauffeur, Follow-Me, Park, Speed)
-- -----------------------------------------------------------------------------
ADFleetEvent = {}
local ADFleetEvent_mt = Class(ADFleetEvent, Event)
InitEventClass(ADFleetEvent, "ADFleetEvent")

function ADFleetEvent.emptyNew()
    return Event.new(ADFleetEvent_mt)
end

function ADFleetEvent.new(farmId, action, vehicleId, param)
    local self = ADFleetEvent.emptyNew()
    self.farmId = farmId or 1
    self.action = action or ADConstants.FLEET_ACTION.PARK_IDLE
    self.vehicleId = vehicleId or 0
    self.param = param or 0
    return self
end

function ADFleetEvent:writeStream(streamId, connection)
    streamWriteUIntN(streamId, self.farmId, getFarmBits())
    streamWriteUIntN(streamId, self.action, 4)
    streamWriteInt32(streamId, self.vehicleId)
    streamWriteInt32(streamId, self.param)
end

function ADFleetEvent:readStream(streamId, connection)
    self.farmId = streamReadUIntN(streamId, getFarmBits())
    self.action = streamReadUIntN(streamId, 4)
    self.vehicleId = streamReadInt32(streamId)
    self.param = streamReadInt32(streamId)
    self:run(connection)
end

function ADFleetEvent:run(connection)
    if g_server == nil or AutoDirector == nil or AutoDirector.manager == nil then
        return
    end
    if not ADUtils.hasFarmPermission(connection, self.farmId) then
        if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission")) end
        return
    end
    local mgr = AutoDirector.manager
    local actor = ADAdminService.getActorName(connection)
    local F = ADConstants.FLEET_ACTION

    if self.action == F.CHAUFFEUR_SHOP then
        ADFleetService.runChauffeur(self.farmId, self.vehicleId, "SHOP", 0)
        mgr:addAudit(actor, "Motorista -> Loja")
    elseif self.action == F.CHAUFFEUR_SILO then
        ADFleetService.runChauffeur(self.farmId, self.vehicleId, "SILO", 0)
        mgr:addAudit(actor, "Motorista -> Silo")
    elseif self.action == F.CHAUFFEUR_FIELD then
        ADFleetService.runChauffeur(self.farmId, self.vehicleId, "FIELD", self.param)
        mgr:addAudit(actor, string.format("Motorista -> Campo %d", self.param))
    elseif self.action == F.FOLLOW_TOGGLE then
        if mgr.followPairs[self.farmId] ~= nil then
            local prev = mgr.followPairs[self.farmId]
            local fv = ADFieldJobService.getVehicleById(prev.followerId)
            ADFieldJobService.stopVehicleAI(fv)
            mgr.followPairs[self.farmId] = nil
            mgr:addAlert("Comboio desligado", 1)
        else
            local busy = mgr:getBusyVehicleIds()
            local idle = ADFieldJobService.findIdleVehicleForRole(self.farmId, "TRAILER", nil, busy)
                or ADFieldJobService.findIdleVehicleForRole(self.farmId, "SOIL_PREP", nil, busy)
            if idle ~= nil and self.vehicleId > 0 and idle.id ~= self.vehicleId then
                mgr.followPairs[self.farmId] = { followerId = idle.id, leaderId = self.vehicleId }
                mgr:addAlert("Comboio ativo: " .. ADFieldJobService.getVehicleDisplayName(idle), 3)
            end
        end
    elseif self.action == F.PARK_IDLE then
        local parked = ADFleetService.parkIdleVehicles(self.farmId, mgr:getBusyVehicleIds())
        mgr:addAudit(actor, string.format("Estacionou %d veículo(s)", parked))
        mgr:addAlert(string.format("Estacionando %d veículo(s)", parked), 1)
    elseif self.action == F.SET_SPEED then
        local s = mgr:getFarmSettings(self.farmId)
        s.speedLimitKmh = ADUtils.clamp(self.param, 15, 60)
        ADFleetService.applySpeedLimit(self.farmId, s.speedLimitKmh)
        mgr:addAudit(actor, string.format("Vel. frota %d km/h", s.speedLimitKmh))
    end
    mgr:broadcastFullSync()
end

function ADFleetEvent.send(farmId, action, vehicleId, param)
    if g_server ~= nil then
        ADFleetEvent.new(farmId, action, vehicleId, param):run(nil)
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADFleetEvent.new(farmId, action, vehicleId, param))
    end
end

-- -----------------------------------------------------------------------------
-- 8. ADTemplateEvent (Client -> Server; 1-click order templates)
-- -----------------------------------------------------------------------------
ADTemplateEvent = {}
local ADTemplateEvent_mt = Class(ADTemplateEvent, Event)
InitEventClass(ADTemplateEvent, "ADTemplateEvent")

function ADTemplateEvent.emptyNew()
    return Event.new(ADTemplateEvent_mt)
end

function ADTemplateEvent.new(farmId, action, index, cropName, cycleType, sellStrategy, autoRepeat)
    local self = ADTemplateEvent.emptyNew()
    self.farmId = farmId or 1
    self.action = action or ADConstants.TEMPLATE_ACTION.SAVE
    self.index = index or 1
    self.cropName = tostring(cropName or "WHEAT")
    self.cycleType = cycleType or 1
    self.sellStrategy = sellStrategy or 1
    self.autoRepeat = autoRepeat == true
    return self
end

function ADTemplateEvent:writeStream(streamId, connection)
    streamWriteUIntN(streamId, self.farmId, getFarmBits())
    streamWriteUIntN(streamId, self.action, 3)
    streamWriteUInt8(streamId, self.index)
    streamWriteString(streamId, self.cropName)
    streamWriteUIntN(streamId, self.cycleType, 4)
    streamWriteUIntN(streamId, self.sellStrategy, 3)
    streamWriteBool(streamId, self.autoRepeat)
end

function ADTemplateEvent:readStream(streamId, connection)
    self.farmId = streamReadUIntN(streamId, getFarmBits())
    self.action = streamReadUIntN(streamId, 3)
    self.index = streamReadUInt8(streamId)
    self.cropName = streamReadString(streamId)
    self.cycleType = streamReadUIntN(streamId, 4)
    self.sellStrategy = streamReadUIntN(streamId, 3)
    self.autoRepeat = streamReadBool(streamId)
    self:run(connection)
end

function ADTemplateEvent:run(connection)
    if g_server == nil or AutoDirector == nil or AutoDirector.manager == nil then
        return
    end
    if not ADUtils.hasFarmPermission(connection, self.farmId) then
        return
    end
    if self.action == ADConstants.TEMPLATE_ACTION.SAVE then
        AutoDirector.manager:saveTemplate(self.farmId, self.cropName, self.cycleType, self.sellStrategy, self.autoRepeat, ADAdminService.getActorName(connection))
    else
        AutoDirector.manager:deleteTemplate(self.farmId, self.index)
    end
end

function ADTemplateEvent.send(farmId, action, index, cropName, cycleType, sellStrategy, autoRepeat)
    if g_server ~= nil then
        ADTemplateEvent.new(farmId, action, index, cropName, cycleType, sellStrategy, autoRepeat):run(nil)
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADTemplateEvent.new(farmId, action, index, cropName, cycleType, sellStrategy, autoRepeat))
    end
end

-- -----------------------------------------------------------------------------
-- 9. ADAutopilotEvent (Client -> Server; Build Complete Farm / Caretaker Mode)
-- -----------------------------------------------------------------------------
ADAutopilotEvent = {}
local ADAutopilotEvent_mt = Class(ADAutopilotEvent, Event)
InitEventClass(ADAutopilotEvent, "ADAutopilotEvent")

function ADAutopilotEvent.emptyNew()
    return Event.new(ADAutopilotEvent_mt)
end

function ADAutopilotEvent.new(farmId, action, value)
    local self = ADAutopilotEvent.emptyNew()
    self.farmId = farmId or 1
    self.action = action or ADConstants.AUTO_ACTION.BUILD_COMPLETE_FARM
    self.value = value or 1
    return self
end

function ADAutopilotEvent:writeStream(streamId, connection)
    streamWriteUIntN(streamId, self.farmId, getFarmBits())
    streamWriteUIntN(streamId, self.action, 3)
    streamWriteUIntN(streamId, self.value, 3)
end

function ADAutopilotEvent:readStream(streamId, connection)
    self.farmId = streamReadUIntN(streamId, getFarmBits())
    self.action = streamReadUIntN(streamId, 3)
    self.value = streamReadUIntN(streamId, 3)
    self:run(connection)
end

function ADAutopilotEvent:run(connection)
    if g_server == nil or AutoDirector == nil or AutoDirector.manager == nil then
        return
    end
    if not ADUtils.hasFarmPermission(connection, self.farmId) then
        if connection ~= nil then connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission")) end
        return
    end
    local mgr = AutoDirector.manager
    local actor = ADAdminService.getActorName(connection)
    local s = mgr:getFarmSettings(self.farmId)

    if self.action == ADConstants.AUTO_ACTION.BUILD_COMPLETE_FARM then
        ADAutopilotService.buildCompleteFarm(mgr, self.farmId, actor)
    elseif self.action == ADConstants.AUTO_ACTION.TOGGLE_CASEIRO then
        s.caseiroEnabled = not s.caseiroEnabled
        if s.caseiroEnabled then
            s.logisticsMode = ADConstants.MODE.REALISTIC
            s.allowContractor = false
            s.autoRent = false
            ADAutopilotService.runCaretakerTick(mgr, self.farmId)
        end
        mgr:addAudit(actor, "Caseiro: " .. (s.caseiroEnabled and "ATIVADO (Realista)" or "DESLIGADO"))
        mgr:addAlert("Caseiro: " .. (s.caseiroEnabled and "Ativo (NPCs Reais)" or "Desligado"), s.caseiroEnabled and 3 or 1)
        mgr:broadcastFullSync()
    elseif self.action == ADConstants.AUTO_ACTION.SET_CASEIRO_GOAL then
        s.caseiroGoal = ADUtils.clamp(self.value, 1, 3)
        s.autoExpand = (s.caseiroGoal == ADConstants.CASEIRO_GOAL.EXPAND)
        local newSell = ADAutopilotService.getSellStrategyForGoal(s.caseiroGoal)
        for _, o in pairs(mgr.orders) do
            if o.farmId == self.farmId and o.autoRepeat
                and o.state ~= ADConstants.STATE.COMPLETED
                and o.state ~= ADConstants.STATE.CANCELLED
            then
                o.sellStrategy = newSell
            end
        end
        mgr:addAudit(actor, "Estratégia Caseiro: " .. (ADConstants.CASEIRO_GOAL_NAMES[s.caseiroGoal] or "BALANCED"))
        mgr:broadcastFullSync()
    end

    if ADDirectorScreen ~= nil and ADDirectorScreen.instance ~= nil and ADDirectorScreen.instance.isOpen then
        ADDirectorScreen.instance:refreshView()
    end
end

function ADAutopilotEvent.send(farmId, action, value)
    if g_server ~= nil then
        ADAutopilotEvent.new(farmId, action, value):run(nil)
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADAutopilotEvent.new(farmId, action, value))
    end
end

-- -----------------------------------------------------------------------------
-- 10. ADRequestSyncEvent (Client -> Server on join / menu open)
-- -----------------------------------------------------------------------------
ADRequestSyncEvent = {}
local ADRequestSyncEvent_mt = Class(ADRequestSyncEvent, Event)
InitEventClass(ADRequestSyncEvent, "ADRequestSyncEvent")

function ADRequestSyncEvent.emptyNew()
    return Event.new(ADRequestSyncEvent_mt)
end

function ADRequestSyncEvent.new()
    return ADRequestSyncEvent.emptyNew()
end

function ADRequestSyncEvent:writeStream(streamId, connection)
end

function ADRequestSyncEvent:readStream(streamId, connection)
    self:run(connection)
end

function ADRequestSyncEvent:run(connection)
    if g_server ~= nil and AutoDirector ~= nil and AutoDirector.manager ~= nil then
        AutoDirector.manager:broadcastFullSync(connection)
    end
end
