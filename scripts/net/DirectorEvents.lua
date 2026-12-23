-- =============================================================================
-- FS22_AutoDirector - DirectorEvents.lua (v1.2)
-- Server-authoritative multiplayer Event classes with strict farmId validation,
-- symmetric bit-packed stream serialization, and client error feedback.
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

function ADDirectorSyncEvent.new(orders, farmSettings, farmStats, nextOrderId)
    local self = ADDirectorSyncEvent.emptyNew()
    self.orders = orders or {}
    self.farmSettings = farmSettings or {}
    self.farmStats = farmStats or {}
    self.nextOrderId = nextOrderId or 1
    return self
end

function ADDirectorSyncEvent:writeStream(streamId, connection)
    local bits = getFarmBits()
    streamWriteInt32(streamId, self.nextOrderId or 1)

    local sList = {}
    for _, s in pairs(self.farmSettings) do
        table.insert(sList, s)
    end
    streamWriteUInt16(streamId, #sList)
    for _, s in ipairs(sList) do
        local fid = s.farmId or 1
        local st = self.farmStats[fid] or {}
        streamWriteUIntN(streamId, fid, bits)
        streamWriteUIntN(streamId, s.logisticsMode or 1, 3)
        streamWriteUIntN(streamId, s.maxWorkers or 6, 6)
        streamWriteInt32(streamId, s.hourlyWage or 1200)
        streamWriteUIntN(streamId, s.freightPct or 5, 6)
        streamWriteBool(streamId, s.allowContractor == true)
        streamWriteBool(streamId, s.doubleFertilize ~= false)
        streamWriteBool(streamId, s.autoWeed ~= false)
        streamWriteBool(streamId, s.autoMaintenance ~= false)
        streamWriteBool(streamId, s.autoAnimals ~= false)
        streamWriteBool(streamId, s.showHud ~= false)
        streamWriteInt32(streamId, st.careActions or 0)
        streamWriteFloat32(streamId, st.careCost or 0)
        streamWriteFloat32(streamId, st.maintCost or 0)
    end

    local oList = {}
    for _, o in pairs(self.orders) do
        table.insert(oList, o)
    end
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
            allowContractor = streamReadBool(streamId),
            doubleFertilize = streamReadBool(streamId),
            autoWeed = streamReadBool(streamId),
            autoMaintenance = streamReadBool(streamId),
            autoAnimals = streamReadBool(streamId),
            showHud = streamReadBool(streamId),
        }
        self.farmStats[fid] = {
            careActions = streamReadInt32(streamId),
            careCost = streamReadFloat32(streamId),
            maintCost = streamReadFloat32(streamId),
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

    self:run(connection)
end

function ADDirectorSyncEvent:run(connection)
    if AutoDirector ~= nil and AutoDirector.manager ~= nil then
        AutoDirector.manager:applySyncedState(self.orders, self.farmSettings, self.farmStats, self.nextOrderId)
    end
end

-- -----------------------------------------------------------------------------
-- 2. ADFeedbackEvent (Server -> Requesting Client)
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
            ADUtils.warn("Rejected ADCreateOrderEvent: no permission for farm %d", self.farmId)
            if connection ~= nil then
                connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission"))
            end
            return
        end
        local _, err = AutoDirector.manager:createOrder(
            self.farmId,
            self.fieldId,
            self.cropName,
            self.cycleType,
            self.sellStrategy,
            self.workerName,
            self.autoRepeat
        )
        if err ~= nil and connection ~= nil then
            connection:sendEvent(ADFeedbackEvent.new("ad_msg_" .. err))
        end
    end
end

function ADCreateOrderEvent.send(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat)
    if g_server ~= nil then
        if AutoDirector ~= nil and AutoDirector.manager ~= nil then
            return AutoDirector.manager:createOrder(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat)
        end
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(
            ADCreateOrderEvent.new(farmId, fieldId, cropName, cycleType, sellStrategy, workerName, autoRepeat)
        )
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
            ADUtils.warn("Rejected ADOrderActionEvent: no permission for farm %d", self.farmId)
            if connection ~= nil then
                connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission"))
            end
            return
        end
        AutoDirector.manager:applyOrderAction(self.farmId, self.orderId, self.action)
    end
end

function ADOrderActionEvent.send(farmId, orderId, action)
    if g_server ~= nil then
        if AutoDirector ~= nil and AutoDirector.manager ~= nil then
            AutoDirector.manager:applyOrderAction(farmId, orderId, action)
        end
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
    streamWriteUIntN(streamId, self.farmId, bits)
    streamWriteUIntN(streamId, self.settings.logisticsMode or 1, 3)
    streamWriteUIntN(streamId, self.settings.maxWorkers or 6, 6)
    streamWriteInt32(streamId, self.settings.hourlyWage or 1200)
    streamWriteUIntN(streamId, self.settings.freightPct or 5, 6)
    streamWriteBool(streamId, self.settings.allowContractor == true)
    streamWriteBool(streamId, self.settings.doubleFertilize ~= false)
    streamWriteBool(streamId, self.settings.autoWeed ~= false)
    streamWriteBool(streamId, self.settings.autoMaintenance ~= false)
    streamWriteBool(streamId, self.settings.autoAnimals ~= false)
    streamWriteBool(streamId, self.settings.showHud ~= false)
end

function ADSettingsEvent:readStream(streamId, connection)
    local bits = getFarmBits()
    self.farmId = streamReadUIntN(streamId, bits)
    self.settings = {
        logisticsMode = streamReadUIntN(streamId, 3),
        maxWorkers = streamReadUIntN(streamId, 6),
        hourlyWage = streamReadInt32(streamId),
        freightPct = streamReadUIntN(streamId, 6),
        allowContractor = streamReadBool(streamId),
        doubleFertilize = streamReadBool(streamId),
        autoWeed = streamReadBool(streamId),
        autoMaintenance = streamReadBool(streamId),
        autoAnimals = streamReadBool(streamId),
        showHud = streamReadBool(streamId),
    }
    self:run(connection)
end

function ADSettingsEvent:run(connection)
    if g_server ~= nil and AutoDirector ~= nil and AutoDirector.manager ~= nil then
        if not ADUtils.hasFarmPermission(connection, self.farmId) then
            ADUtils.warn("Rejected ADSettingsEvent: no permission for farm %d", self.farmId)
            if connection ~= nil then
                connection:sendEvent(ADFeedbackEvent.new("ad_msg_no_permission"))
            end
            return
        end
        AutoDirector.manager:setFarmSettings(self.farmId, self.settings, false)
    end
end

function ADSettingsEvent.send(farmId, settings)
    if g_server ~= nil then
        if AutoDirector ~= nil and AutoDirector.manager ~= nil then
            AutoDirector.manager:setFarmSettings(farmId, settings, false)
        end
    elseif g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADSettingsEvent.new(farmId, settings))
    end
end

-- -----------------------------------------------------------------------------
-- 6. ADRequestSyncEvent (Client -> Server on join / menu open)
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
