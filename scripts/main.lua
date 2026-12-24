-- =============================================================================
-- FS22_AutoDirector - main.lua (v1.2)
-- Entry point hooking cleanly into FS22 mission lifecycle, savegame XML,
-- multiplayer client-join sync, ONFOOT + VEHICLE global input contexts,
-- GUI loading, and live HUD.
-- =============================================================================

AutoDirector = {
    modDirectory = g_currentModDirectory,
    modName = g_currentModName or ADConstants.MOD_NAME,
    manager = ADDirectorManager.new(),
    guiLoaded = false,
}

function AutoDirector:loadMap(name)
    self.manager:reset()
    self.manager:subscribeAIEvents()

    if g_server ~= nil and g_currentMission ~= nil and g_currentMission.missionInfo ~= nil then
        local saveDir = g_currentMission.missionInfo.savegameDirectory
        if saveDir ~= nil then
            self.manager:loadFromSavegame(saveDir)
        end
    end

    if not self.guiLoaded and g_gui ~= nil then
        local profilesPath = Utils.getFilename("gui/guiProfiles.xml", self.modDirectory)
        local screenPath = Utils.getFilename("gui/DirectorScreen.xml", self.modDirectory)
        local okProf, errProf = pcall(g_gui.loadProfiles, g_gui, profilesPath)
        if not okProf then
            ADUtils.warn("Could not load GUI profiles: %s", tostring(errProf))
        end
        local controller = ADDirectorScreen.new()
        local okGui, errGui = pcall(g_gui.loadGui, g_gui, screenPath, "ADDirectorScreen", controller, false)
        if okGui then
            self.guiLoaded = true
            ADUtils.log("Loaded GUI screen ADDirectorScreen successfully.")
        else
            ADUtils.warn("Could not load GUI screen: %s", tostring(errGui))
        end
    end

    if g_server == nil and g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADRequestSyncEvent.new())
    end

    ADUtils.log("Initialized v%s (server=%s)", ADConstants.MOD_VERSION, tostring(g_server ~= nil))
end

function AutoDirector:deleteMap()
    if ADFieldPilot ~= nil then
        ADFieldPilot.clearAll()
    end
    if ADRouteSystem ~= nil and ADRouteSystem.clearAll ~= nil then
        ADRouteSystem.clearAll()
    end
    if ADFleetService ~= nil and ADFleetService.clearAllNoClip ~= nil then
        ADFleetService.clearAllNoClip()
    end
    self.manager:unsubscribeAIEvents()
    self.manager:reset()
end

function AutoDirector:update(dt)
    if g_currentMission ~= nil and g_currentMission.isMissionStarted then
        if ADRouteSystem ~= nil and ADRouteSystem.update ~= nil then
            ADRouteSystem.update(dt)
        end
        if g_server ~= nil and ADFieldPilot ~= nil then
            ADFieldPilot.update(dt)
        end
        self.manager:update(dt)
    end
end

function AutoDirector:draw()
    if ADRouteSystem ~= nil and ADRouteSystem.draw3D ~= nil then
        ADRouteSystem.draw3D()
    end
    ADDirectorHud.draw(self.manager)
end

function AutoDirector:onActionOpenMenu(actionName, inputValue)
    if g_gui ~= nil and not g_gui:getIsGuiVisible() and self.guiLoaded then
        g_gui:showGui("ADDirectorScreen")
    end
end

function AutoDirector:onActionToggleHud(actionName, inputValue)
    self.manager.localHudVisible = not self.manager.localHudVisible
end

function AutoDirector:onActionToggleNoClip(actionName, inputValue)
    if g_currentMission == nil or g_currentMission.controlledVehicle == nil or ADFleetService == nil then
        return
    end
    local nowOn, vehName = ADFleetService.toggleVehicleNoClip(g_currentMission.controlledVehicle)
    local msg = ADUtils.formatText(nowOn and "ad_msg_noclip_on" or "ad_msg_noclip_off", vehName)
    if g_currentMission.showBlinkingWarning ~= nil then
        pcall(g_currentMission.showBlinkingWarning, g_currentMission, msg, 3000)
    end
    self.manager:addAlert(msg, nowOn and 3 or 1)
end

local function showQuickBanner(manager, msg, level)
    if g_currentMission ~= nil and g_currentMission.showBlinkingWarning ~= nil then
        pcall(g_currentMission.showBlinkingWarning, g_currentMission, msg, 3200)
    end
    if manager ~= nil then
        manager:addAlert(msg, level or 3)
    end
end

function AutoDirector:onActionToggleRoutes3D()
    if ADRouteSystem == nil then return end
    local m = ADRouteSystem.cycleVisMode()
    local labels = { [0] = "Linhas 3D: DESLIGADAS", [1] = "Linhas 3D: CAMPO ATUAL / ATIVO", [2] = "Linhas 3D: TODAS AS ROTAS" }
    showQuickBanner(self.manager, labels[m] or "Linhas 3D", 1)
end

function AutoDirector:onActionRouteStart()
    if ADRouteSystem == nil then return end
    local farmId = ADUtils.getLocalFarmId()
    local x, z, dx, dz = ADRouteSystem.getPlayerPosAndDir()
    if x == nil or z == nil then return end
    local fieldId = ADRouteSystem.resolveTargetFieldId(farmId, x, z)
    if fieldId <= 0 then
        showQuickBanner(self.manager, "Nenhum campo próprio encontrado por perto!", 2)
        return
    end
    local w = nil
    if g_currentMission ~= nil and g_currentMission.controlledVehicle ~= nil and ADFieldPilot ~= nil then
        w = ADFieldPilot.detectWorkingWidth(g_currentMission.controlledVehicle)
    end
    local route, err = ADRouteSystem.generateFromStart(farmId, fieldId, x, z, dx, dz, { workingWidth = w })
    if route ~= nil then
        showQuickBanner(self.manager, "INÍCIO definido! " .. ADRouteSystem.describeRoute(farmId, fieldId), 3)
    else
        showQuickBanner(self.manager, "Erro ao gerar rota: " .. tostring(err), 2)
    end
end

function AutoDirector:onActionRouteEnd()
    if ADRouteSystem == nil then return end
    local farmId = ADUtils.getLocalFarmId()
    local x, z = ADRouteSystem.getPlayerPosAndDir()
    if x == nil or z == nil then return end
    local fieldId = ADRouteSystem.resolveTargetFieldId(farmId, x, z)
    if fieldId <= 0 then return end
    ADRouteSystem.setEndPoint(farmId, fieldId, x, z)
    showQuickBanner(self.manager, string.format("FIM da rota F%d definido em (%.0f, %.0f)!", fieldId, x, z), 3)
end

function AutoDirector:onActionRoutePark()
    if ADRouteSystem == nil then return end
    local farmId = ADUtils.getLocalFarmId()
    local x, z = ADRouteSystem.getPlayerPosAndDir()
    if x == nil or z == nil then return end
    local fieldId = ADRouteSystem.resolveTargetFieldId(farmId, x, z)
    if fieldId <= 0 then return end
    ADRouteSystem.setParkPoint(farmId, fieldId, x, z)
    showQuickBanner(self.manager, string.format("GARAGEM da rota F%d definida em (%.0f, %.0f)!", fieldId, x, z), 3)
end

function AutoDirector:onActionRouteRecord()
    if ADRouteSystem == nil then return end
    if ADRouteSystem.isRecording() then
        local route, pts = ADRouteSystem.stopAndSaveRecording()
        if route ~= nil then
            showQuickBanner(self.manager, string.format("Rota gravada salva para F%d (%d pts)!", route.fieldId, pts), 3)
        else
            showQuickBanner(self.manager, "Gravação cancelada (poucos pontos).", 2)
        end
    else
        local farmId = ADUtils.getLocalFarmId()
        local x, z = ADRouteSystem.getPlayerPosAndDir()
        local fieldId = ADRouteSystem.resolveTargetFieldId(farmId, x, z)
        if fieldId <= 0 then
            showQuickBanner(self.manager, "Nenhum campo próprio encontrado para gravar rota!", 2)
            return
        end
        local veh = g_currentMission ~= nil and g_currentMission.controlledVehicle or nil
        local ok = ADRouteSystem.startRecording(farmId, fieldId, veh)
        if ok then
            showQuickBanner(self.manager, string.format("Gravando rota livre p/ F%d! Dirija e aperte Alt+G para salvar.", fieldId), 3)
        end
    end
end

-- Register global input bindings cleanly across mission, ONFOOT, and VEHICLE contexts
local function registerActionEventsHook()
    if g_inputBinding == nil or InputAction == nil then
        return
    end
    local function reg(actionName, fn, prio, visible)
        if InputAction[actionName] ~= nil then
            local _, eventId = g_inputBinding:registerActionEvent(
                InputAction[actionName], AutoDirector, fn, false, true, false, true
            )
            if eventId ~= nil then
                g_inputBinding:setActionEventTextPriority(eventId, prio)
                g_inputBinding:setActionEventTextVisibility(eventId, visible)
            end
        end
    end
    reg("AUTODIRECTOR_OPEN_MENU", AutoDirector.onActionOpenMenu, GS_PRIO_NORMAL, false)
    reg("AUTODIRECTOR_TOGGLE_HUD", AutoDirector.onActionToggleHud, GS_PRIO_LOW, false)
    reg("AUTODIRECTOR_TOGGLE_NOCLIP", AutoDirector.onActionToggleNoClip, GS_PRIO_NORMAL, true)
    reg("AUTODIRECTOR_TOGGLE_ROUTES_3D", AutoDirector.onActionToggleRoutes3D, GS_PRIO_LOW, false)
    reg("AUTODIRECTOR_ROUTE_START", AutoDirector.onActionRouteStart, GS_PRIO_LOW, false)
    reg("AUTODIRECTOR_ROUTE_END", AutoDirector.onActionRouteEnd, GS_PRIO_LOW, false)
    reg("AUTODIRECTOR_ROUTE_PARK", AutoDirector.onActionRoutePark, GS_PRIO_LOW, false)
    reg("AUTODIRECTOR_ROUTE_RECORD", AutoDirector.onActionRouteRecord, GS_PRIO_LOW, false)
end

addModEventListener(AutoDirector)

-- 1. Mission global context + Multiplayer client join sync
if FSBaseMission ~= nil then
    if FSBaseMission.registerActionEvents ~= nil then
        FSBaseMission.registerActionEvents = Utils.appendedFunction(FSBaseMission.registerActionEvents, function()
            registerActionEventsHook()
        end)
    end
    if FSBaseMission.onConnectionFinishedLoading ~= nil then
        FSBaseMission.onConnectionFinishedLoading = Utils.appendedFunction(
            FSBaseMission.onConnectionFinishedLoading,
            function(_, connection)
                if g_server ~= nil then
                    AutoDirector.manager:broadcastFullSync(connection)
                end
            end
        )
    end
end

-- 2. On-Foot Player context (ensures Alt+D / Alt+H work reliably while walking around)
if Player ~= nil and Player.registerActionEvents ~= nil then
    Player.registerActionEvents = Utils.appendedFunction(Player.registerActionEvents, function(player)
        if player ~= nil and player.isEntered then
            registerActionEventsHook()
        end
    end)
end

-- 3. Inside-Vehicle Enterable context (ensures Alt+D / Alt+H work inside tractors/trucks)
if Enterable ~= nil and Enterable.onRegisterActionEvents ~= nil then
    Enterable.onRegisterActionEvents = Utils.appendedFunction(Enterable.onRegisterActionEvents, function(vehicle)
        if vehicle ~= nil and vehicle.getIsEntered ~= nil and vehicle:getIsEntered() then
            registerActionEventsHook()
        end
    end)
end

-- 4. Savegame XML persistence
if FSCareerMissionInfo ~= nil and FSCareerMissionInfo.saveToXMLFile ~= nil then
    FSCareerMissionInfo.saveToXMLFile = Utils.appendedFunction(
        FSCareerMissionInfo.saveToXMLFile,
        function(missionInfo)
            if g_server ~= nil and missionInfo ~= nil and missionInfo.savegameDirectory ~= nil then
                AutoDirector.manager:saveToSavegame(missionInfo.savegameDirectory)
            end
        end
    )
end
