-- =============================================================================
-- FS22_AutoDirector - FleetService.lua (v1.3)
-- Chauffeur (AIJobGoTo), Follow-Me Convoy, Park Idle Vehicles at Garage,
-- Quick Teleport to Employee Vehicle, and Fleet Speed / Cruise Limit.
-- =============================================================================

ADFleetService = {}

-- Start a native FS22 AIJobGoTo toward (tx, tz) for `vehicle`.
function ADFleetService.sendVehicleGoTo(vehicle, farmId, tx, tz, angle)
    if g_server == nil or vehicle == nil or tx == nil or tz == nil then
        return nil, "invalid_args"
    end
    if g_currentMission == nil or g_currentMission.aiJobTypeManager == nil or g_currentMission.aiSystem == nil then
        return nil, "ai_system_unavailable"
    end
    local jobTypeIdx = nil
    if g_currentMission.aiJobTypeManager.getJobTypeIndexByName ~= nil then
        jobTypeIdx = g_currentMission.aiJobTypeManager:getJobTypeIndexByName("GOTO")
    end
    if jobTypeIdx == nil and AIJobType ~= nil then
        jobTypeIdx = AIJobType.GOTO
    end
    if jobTypeIdx == nil then
        return nil, "goto_unavailable"
    end

    -- Delegate to ADFieldJobService.startGoToJob so applyCurrentState + validate are always invoked cleanly
    if ADFieldJobService ~= nil and ADFieldJobService.startGoToJob ~= nil then
        return ADFieldJobService.startGoToJob(vehicle, tx, tz, angle or 0, farmId)
    end

    local ok, job = pcall(function()
        return g_currentMission.aiJobTypeManager:createJob(jobTypeIdx)
    end)
    if not ok or job == nil then
        return nil, "create_job_failed"
    end

    local configured = pcall(function()
        if job.applyCurrentState ~= nil then
            pcall(job.applyCurrentState, job, vehicle, g_currentMission, farmId, false)
        end
        if job.vehicleParameter ~= nil and job.vehicleParameter.setVehicle ~= nil then
            job.vehicleParameter:setVehicle(vehicle)
        end
        if job.positionAngleParameter ~= nil then
            if job.positionAngleParameter.setPosition ~= nil then
                job.positionAngleParameter:setPosition(tx, tz)
            end
            if job.positionAngleParameter.setAngle ~= nil then
                job.positionAngleParameter:setAngle(angle or 0)
            end
        end
        if job.setValues ~= nil then
            job:setValues()
        end
    end)
    if not configured then
        return nil, "configure_failed"
    end

    local started, err = pcall(function()
        if job.validate ~= nil then
            local isValid, errMsg = job:validate(farmId)
            if isValid == false then
                error(tostring(errMsg or "validation_failed"), 0)
            end
        end
        g_currentMission.aiSystem:startJob(job, farmId)
    end)
    if not started then
        return nil, tostring(err or "start_failed")
    end
    return job, nil
end

-- Find map shop coordinates safely via official FS22 g_currentMission.storeSpawnPlaces.
function ADFleetService.getShopPosition()
    if g_currentMission ~= nil then
        if g_currentMission.storeSpawnPlaces ~= nil and #g_currentMission.storeSpawnPlaces > 0 then
            local p = g_currentMission.storeSpawnPlaces[1]
            if p ~= nil and p.startX ~= nil and p.startZ ~= nil then
                return p.startX, p.startZ
            end
        end
        if g_currentMission.loadSpawnPlaces ~= nil and #g_currentMission.loadSpawnPlaces > 0 then
            local p = g_currentMission.loadSpawnPlaces[1]
            if p ~= nil and p.startX ~= nil and p.startZ ~= nil then
                return p.startX, p.startZ
            end
        end
    end
    return 0, 0
end

-- Find clear farm silo / home yard parking coordinates safely (offset from building collision box).
function ADFleetService.getFarmHomePosition(farmId)
    if g_currentMission ~= nil then
        local placeables = (g_currentMission.placeableSystem ~= nil and g_currentMission.placeableSystem.placeables)
            or g_currentMission.placeables
        if placeables ~= nil then
            for _, p in pairs(placeables) do
                if p ~= nil and p.getOwnerFarmId ~= nil and p:getOwnerFarmId() == farmId then
                    if p.spec_silo ~= nil or p.spec_farmhouse ~= nil then
                        local ok, x, _, z = pcall(getWorldTranslation, p.rootNode)
                        if ok and x ~= nil and z ~= nil then
                            -- Pick a reachable yard point offset from the building rootNode so AI doesn't aim into a wall
                            local offsets = { { 14, 0 }, { -14, 0 }, { 0, 14 }, { 0, -14 }, { 12, 12 }, { 0, 0 } }
                            for _, off in ipairs(offsets) do
                                local tx, tz = x + off[1], z + off[2]
                                if ADFieldJobService == nil or ADFieldJobService.isPositionReachableByAI(tx, tz) then
                                    return tx, tz
                                end
                            end
                            return x, z
                        end
                    end
                end
            end
        end
    end
    local fields = ADFieldJobService.getFarmFields(farmId)
    if #fields > 0 then
        return fields[1].posX, fields[1].posZ
    end
    return 0, 0
end

-- #6 Chauffeur: dispatch player's vehicle to Shop / Silo / Field.
function ADFleetService.runChauffeur(farmId, vehicleId, destType, fieldId)
    local vehicle = ADFieldJobService.getVehicleById(vehicleId)
    if vehicle == nil then
        return false, "no_vehicle"
    end
    local tx, tz = 0, 0
    if destType == "SHOP" then
        tx, tz = ADFleetService.getShopPosition()
    elseif destType == "SILO" then
        tx, tz = ADFleetService.getFarmHomePosition(farmId)
    elseif destType == "FIELD" then
        local f = ADFieldJobService.getFieldById(fieldId)
        if f == nil then
            return false, "invalid_field"
        end
        tx, tz = ADFieldJobService.getFieldCenter(f)
    end
    local job, err = ADFleetService.sendVehicleGoTo(vehicle, farmId, tx, tz, 0)
    return job ~= nil, err
end

-- #8 Park all idle farm vehicles near home garage with clean spacing.
function ADFleetService.parkIdleVehicles(farmId, busyVehicleIds)
    if g_server == nil or g_currentMission == nil or g_currentMission.vehicles == nil then
        return 0
    end
    local hx, hz = ADFleetService.getFarmHomePosition(farmId)
    local parked = 0
    local col = 0
    for _, v in pairs(g_currentMission.vehicles) do
        if v ~= nil
            and v.getOwnerFarmId ~= nil and v:getOwnerFarmId() == farmId
            and v.spec_drivable ~= nil and v.spec_aiJobVehicle ~= nil
        then
            local vid = v.id or 0
            local busy = (busyVehicleIds ~= nil and busyVehicleIds[vid] == true)
                or (v.getIsAIActive ~= nil and v:getIsAIActive())
                or (v.getIsEntered ~= nil and v:getIsEntered())
            if not busy then
                local tx = hx + ((col % 4) - 1.5) * 8
                local tz = hz + math.floor(col / 4) * 14 + 10
                local job = ADFleetService.sendVehicleGoTo(v, farmId, tx, tz, 0)
                if job ~= nil then
                    parked = parked + 1
                    col = col + 1
                end
            end
        end
    end
    return parked
end

-- #9 Client-side quick teleport into employee's active vehicle.
function ADFleetService.teleportToVehicle(vehicleId)
    if g_currentMission == nil or g_currentMission.requestToEnterVehicle == nil then
        return false
    end
    local vehicle = ADFieldJobService.getVehicleById(vehicleId)
    if vehicle == nil then
        return false
    end
    local ok = pcall(g_currentMission.requestToEnterVehicle, g_currentMission, vehicle)
    return ok
end

-- #10 Apply fleet speed limit (cruise control max speed) across owned vehicles.
function ADFleetService.applySpeedLimit(farmId, speedKmh)
    if g_currentMission == nil or g_currentMission.vehicles == nil then
        return 0
    end
    local limit = ADUtils.clamp(tonumber(speedKmh) or 32, 10, 60)
    local count = 0
    for _, v in pairs(g_currentMission.vehicles) do
        if v ~= nil and v.getOwnerFarmId ~= nil and v:getOwnerFarmId() == farmId then
            if v.setCruiseControlMaxSpeed ~= nil then
                local ok = pcall(v.setCruiseControlMaxSpeed, v, limit)
                if ok then
                    count = count + 1
                end
            end
        end
    end
    return count
end

-- #11 Vehicle NoClip mode: keeps terrain/ground contact while disabling collisions
-- against walls, fences, buildings, trees, poles, and other vehicles. Restores exact
-- original collision masks on every component & attached implement when disabled.
ADFleetService.noclipState = {}

local function getNoClipKeepMask()
    if CollisionFlag ~= nil then
        local t1 = CollisionFlag.TERRAIN or 256
        local t2 = CollisionFlag.TERRAIN_DELTA or 512
        local tv = CollisionFlag.TRIGGER_VEHICLE or 0
        local tf = CollisionFlag.FILLABLE or 0
        if bitOR ~= nil then
            return bitOR(bitOR(t1, t2), bitOR(tv, tf))
        end
        return t1 + t2 + tv + tf
    end
    return 256 + 512 -- TERRAIN + TERRAIN_DELTA
end

local function isValidNode(node)
    if node == nil or node == 0 then
        return false
    end
    if entityExists ~= nil then
        local ok, ex = pcall(entityExists, node)
        return ok and ex == true
    end
    return true
end

local function applyNoClipRecursive(node, savedMasks, keepMask)
    if not isValidNode(node) then
        return
    end
    if getCollisionMask ~= nil and setCollisionMask ~= nil then
        local okG, origMask = pcall(getCollisionMask, node)
        if okG and origMask ~= nil and origMask ~= 0 and savedMasks[node] == nil then
            savedMasks[node] = origMask
            local newMask = 0
            if bitAND ~= nil then
                newMask = bitAND(origMask, keepMask)
            else
                -- Lua 5.1 fallback preserving TERRAIN bit (256)
                newMask = (math.floor(origMask / 256) % 2 == 1) and 256 or 0
            end
            pcall(setCollisionMask, node, newMask)
        end
    end
    if getNumOfChildren ~= nil and getChildAt ~= nil then
        local okN, num = pcall(getNumOfChildren, node)
        if okN and num ~= nil and num > 0 then
            for i = 0, num - 1 do
                local okC, child = pcall(getChildAt, node, i)
                if okC and isValidNode(child) then
                    applyNoClipRecursive(child, savedMasks, keepMask)
                end
            end
        end
    end
end

function ADFleetService.setVehicleNoClip(vehicle, enabled)
    if vehicle == nil then
        return false
    end
    local rootVeh = (vehicle.rootVehicle ~= nil) and vehicle.rootVehicle or vehicle
    local vid = rootVeh.id or 0
    if vid <= 0 then
        return false
    end

    if enabled then
        if ADFleetService.noclipState[vid] ~= nil then
            return true
        end
        local savedMasks = {}
        local keepMask = getNoClipKeepMask()
        local allObjs = (ADFieldJobService ~= nil and ADFieldJobService.collectVehicleAttachments ~= nil)
            and ADFieldJobService.collectVehicleAttachments(rootVeh)
            or { rootVeh }
        for _, obj in ipairs(allObjs) do
            if obj.components ~= nil then
                for _, comp in ipairs(obj.components) do
                    if comp ~= nil and comp.node ~= nil then
                        applyNoClipRecursive(comp.node, savedMasks, keepMask)
                    end
                end
            elseif obj.rootNode ~= nil then
                applyNoClipRecursive(obj.rootNode, savedMasks, keepMask)
            end
        end
        ADFleetService.noclipState[vid] = {
            savedMasks = savedMasks,
            active = true,
        }
        return true
    else
        local entry = ADFleetService.noclipState[vid]
        if entry ~= nil and entry.savedMasks ~= nil and setCollisionMask ~= nil then
            for node, origMask in pairs(entry.savedMasks) do
                if isValidNode(node) then
                    pcall(setCollisionMask, node, origMask)
                end
            end
        end
        ADFleetService.noclipState[vid] = nil
        return false
    end
end

function ADFleetService.toggleVehicleNoClip(vehicle)
    if vehicle == nil then
        return false, "-"
    end
    local rootVeh = (vehicle.rootVehicle ~= nil) and vehicle.rootVehicle or vehicle
    local currentlyOn = ADFleetService.isVehicleNoClip(rootVeh)
    local nowOn = ADFleetService.setVehicleNoClip(rootVeh, not currentlyOn)
    local name = (ADFieldJobService ~= nil and ADFieldJobService.getVehicleDisplayName(rootVeh)) or tostring(rootVeh.name or "Vehicle")
    return nowOn, name
end

function ADFleetService.isVehicleNoClip(vehicle)
    if vehicle == nil then
        return false
    end
    local rootVeh = (vehicle.rootVehicle ~= nil) and vehicle.rootVehicle or vehicle
    local vid = rootVeh.id or 0
    return vid > 0 and ADFleetService.noclipState[vid] ~= nil and ADFleetService.noclipState[vid].active == true
end

function ADFleetService.clearAllNoClip()
    for vid, entry in pairs(ADFleetService.noclipState) do
        if entry ~= nil and entry.savedMasks ~= nil and setCollisionMask ~= nil then
            for node, origMask in pairs(entry.savedMasks) do
                if isValidNode(node) then
                    pcall(setCollisionMask, node, origMask)
                end
            end
        end
        ADFleetService.noclipState[vid] = nil
    end
    ADFleetService.noclipState = {}
end
