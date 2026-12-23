-- =============================================================================
-- FS22_AutoDirector - FieldJobService.lua
-- Multi-point field inspection, fleet readiness diagnostics, compatible idle
-- machine discovery (with direct-drill, liquid/solid fert, combine grain tank,
-- and human-driver guards), and native AIJobFieldWork orchestration.
-- =============================================================================

ADFieldJobService = {}

function ADFieldJobService.getFieldById(fieldId)
    if g_fieldManager == nil or fieldId == nil then
        return nil
    end
    local fields = g_fieldManager:getFields()
    if fields == nil then
        return nil
    end
    for _, field in pairs(fields) do
        if field.fieldId == fieldId then
            return field
        end
    end
    return nil
end

function ADFieldJobService.getFieldOwnerFarmId(field)
    if field == nil then
        return 0
    end
    if field.farmland ~= nil and field.farmland.farmId ~= nil then
        return field.farmland.farmId
    end
    local wx, wz = ADFieldJobService.getFieldCenter(field)
    if g_farmlandManager ~= nil then
        local ok, owner = pcall(function()
            return g_farmlandManager:getFarmlandOwnerAtWorldPosition(wx, wz)
        end)
        if ok and owner ~= nil then
            return owner
        end
    end
    return 0
end

function ADFieldJobService.getFieldCenter(field)
    if field == nil then
        return 0, 0
    end
    local x = field.posX
    local z = field.posZ
    if (x == nil or z == nil) and field.fieldMapIndicator ~= nil then
        local ok, wx, _, wz = pcall(getWorldTranslation, field.fieldMapIndicator)
        if ok then
            x, z = wx, wz
        end
    end
    if (x == nil or z == nil) and field.fieldIndicator ~= nil then
        local ok, wx, _, wz = pcall(getWorldTranslation, field.fieldIndicator)
        if ok then
            x, z = wx, wz
        end
    end
    return x or 0, z or 0
end

-- Sample 5 points around the field center for reliable crop/growth detection
-- even on irregular or L-shaped fields.
function ADFieldJobService.inspectField(field)
    local info = {
        cropName = nil,
        cropTitle = "-",
        growthState = 0,
        maxGrowthState = 0,
        isReadyToHarvest = false,
        needsSoilPrep = false,
        hasCrop = false,
        sampleCount = 0,
        readySamples = 0,
    }
    if field == nil then
        return info
    end

    local cx, cz = ADFieldJobService.getFieldCenter(field)
    local offset = math.min(25, math.max(8, math.sqrt((field.fieldArea or 1.0) * 10000) * 0.18))
    local points = {
        { cx, cz },
        { cx + offset, cz },
        { cx - offset, cz },
        { cx, cz + offset },
        { cx, cz - offset },
    }

    local counts = {}
    local bestFruitKey = nil
    local bestCount = 0
    local maxGStateByFruit = {}

    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFruitTypeIndexAtWorldPos ~= nil then
        for _, pt in ipairs(points) do
            local ok, fruitIdx, gState = pcall(FSDensityMapUtil.getFruitTypeIndexAtWorldPos, pt[1], pt[2])
            if ok and fruitIdx ~= nil and gState ~= nil and FruitType ~= nil and fruitIdx ~= FruitType.UNKNOWN and gState > 0 then
                info.sampleCount = info.sampleCount + 1
                counts[fruitIdx] = (counts[fruitIdx] or 0) + 1
                if gState > (maxGStateByFruit[fruitIdx] or 0) then
                    maxGStateByFruit[fruitIdx] = gState
                end
                if counts[fruitIdx] > bestCount then
                    bestCount = counts[fruitIdx]
                    bestFruitKey = fruitIdx
                end
            end
        end
    end

    if bestFruitKey ~= nil then
        local desc = g_fruitTypeManager ~= nil and g_fruitTypeManager:getFruitTypeByIndex(bestFruitKey) or nil
        if desc ~= nil then
            local gState = maxGStateByFruit[bestFruitKey] or 0
            local minH = desc.minHarvestingGrowthState or 99
            local maxH = desc.maxHarvestingGrowthState or 99
            info.cropName = desc.name
            info.cropTitle = ADUtils.getFillTypeTitle(desc.name)
            info.growthState = gState
            info.maxGrowthState = desc.maxHarvestingGrowthState or desc.numGrowthStates or 8
            info.hasCrop = gState > 0
            info.isReadyToHarvest = (gState >= minH and gState <= maxH)
        end
    end

    if not info.hasCrop then
        info.needsSoilPrep = true
    end
    return info
end

function ADFieldJobService.getFarmFields(farmId)
    local result = {}
    if g_fieldManager == nil then
        return result
    end
    local fields = g_fieldManager:getFields()
    if fields == nil then
        return result
    end
    for _, field in pairs(fields) do
        local owner = ADFieldJobService.getFieldOwnerFarmId(field)
        if owner == farmId then
            local cx, cz = ADFieldJobService.getFieldCenter(field)
            table.insert(result, {
                fieldId = field.fieldId,
                areaHa = field.fieldArea or 1.0,
                posX = cx,
                posZ = cz,
                ownerFarmId = owner,
                status = ADFieldJobService.inspectField(field),
            })
        end
    end
    table.sort(result, function(a, b)
        return (a.fieldId or 0) < (b.fieldId or 0)
    end)
    return result
end

-- Gather a vehicle and all recursively attached implements.
local function collectAttachments(vehicle, outList, visited)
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
                    collectAttachments(entry.object, outList, visited)
                end
            end
        end
    end
end

local function hasSpec(obj, specName)
    return obj ~= nil and obj["spec_" .. specName] ~= nil
end

local function isVehicleDrivenByHuman(vehicle)
    if vehicle == nil then
        return false
    end
    if vehicle.getIsEntered ~= nil then
        local ok, entered = pcall(vehicle.getIsEntered, vehicle)
        if ok and entered then
            return true
        end
    end
    if vehicle.getIsControlled ~= nil then
        local ok, ctrl = pcall(vehicle.getIsControlled, vehicle)
        if ok and ctrl then
            return true
        end
    end
    return false
end

local function vehicleMatchesRole(vehicle, role, cropName)
    local all = {}
    collectAttachments(vehicle, all, {})

    local hasPlow = false
    local hasCultivator = false
    local hasSower = false
    local hasSprayer = false
    local hasWeeder = false
    local hasCombine = false
    local hasHeader = false
    local hasTrailer = false
    local supportsCrop = (cropName == nil)
    local headerSupportsCrop = (cropName == nil)

    local targetFillIdx = cropName ~= nil and ADUtils.getFillTypeIndexByName(cropName) or nil
    local targetFruitIdx = nil
    if cropName ~= nil and g_fruitTypeManager ~= nil and g_fruitTypeManager.getFruitTypeIndexByName ~= nil then
        targetFruitIdx = g_fruitTypeManager:getFruitTypeIndexByName(string.upper(cropName))
    end

    for _, obj in ipairs(all) do
        if hasSpec(obj, "plow") then
            hasPlow = true
        end
        if hasSpec(obj, "cultivator") or hasSpec(obj, "subsoiler") then
            hasCultivator = true
        end
        if hasSpec(obj, "sowingMachine") then
            hasSower = true
            if targetFruitIdx ~= nil and obj.getSowingMachineIsSeedAllowed ~= nil then
                local ok, allowed = pcall(obj.getSowingMachineIsSeedAllowed, obj, targetFruitIdx)
                if ok and allowed then
                    supportsCrop = true
                end
            elseif targetFruitIdx == nil then
                supportsCrop = true
            end
        end
        if hasSpec(obj, "sprayer") or hasSpec(obj, "manureBarrel") then
            hasSprayer = true
        end
        if hasSpec(obj, "weeder") or hasSpec(obj, "sprayer") then
            hasWeeder = true
        end
        if hasSpec(obj, "combine") then
            hasCombine = true
        end
        if hasSpec(obj, "cutter") then
            hasHeader = true
            if targetFruitIdx ~= nil and obj.spec_cutter ~= nil and obj.spec_cutter.fruitTypes ~= nil then
                if obj.spec_cutter.fruitTypes[targetFruitIdx] then
                    headerSupportsCrop = true
                end
            else
                headerSupportsCrop = true
            end
        end
        if hasSpec(obj, "trailer") and obj.getFillUnitAllowsFillType ~= nil then
            if targetFillIdx == nil then
                hasTrailer = true
            else
                local units = obj.getFillUnits ~= nil and obj:getFillUnits() or {}
                for unitIdx, _ in ipairs(units) do
                    local ok, allowed = pcall(obj.getFillUnitAllowsFillType, obj, unitIdx, targetFillIdx)
                    if ok and allowed then
                        hasTrailer = true
                        break
                    end
                end
            end
        end
    end

    if role == "SOIL_PREP" then
        return hasPlow or hasCultivator
    elseif role == "PLANT" then
        return hasSower and (supportsCrop or targetFruitIdx == nil)
    elseif role == "FERTILIZE" then
        return hasSprayer
    elseif role == "WEED" then
        return hasWeeder
    elseif role == "HARVEST" then
        -- Prefer combine with matching cutter attached (or self-contained harvester)
        return hasCombine and (not hasHeader or headerSupportsCrop)
    elseif role == "TRAILER" then
        return hasTrailer
    end
    return false
end

-- Check whether a sowing vehicle supports direct planting (cultivates + sows in 1 pass).
function ADFieldJobService.isDirectDrillVehicle(vehicle)
    if vehicle == nil then
        return false
    end
    local all = {}
    collectAttachments(vehicle, all, {})
    for _, obj in ipairs(all) do
        if hasSpec(obj, "sowingMachine") and obj.spec_sowingMachine ~= nil then
            if obj.spec_sowingMachine.useDirectPlanting == true then
                return true
            end
        end
    end
    return false
end

function ADFieldJobService.findIdleVehicleForRole(farmId, role, cropName, busyVehicleIds)
    if g_currentMission == nil or g_currentMission.vehicles == nil then
        return nil
    end
    for _, vehicle in pairs(g_currentMission.vehicles) do
        if vehicle ~= nil
            and vehicle.getOwnerFarmId ~= nil
            and vehicle:getOwnerFarmId() == farmId
            and hasSpec(vehicle, "drivable")
            and hasSpec(vehicle, "aiJobVehicle")
        then
            local vid = vehicle.id or 0
            local busyByOrder = busyVehicleIds ~= nil and busyVehicleIds[vid] == true
            local busyByAI = vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() or false
            local drivenByPlayer = isVehicleDrivenByHuman(vehicle)
            if not busyByOrder and not busyByAI and not drivenByPlayer then
                if vehicleMatchesRole(vehicle, role, cropName) then
                    return vehicle
                end
            end
        end
    end
    return nil
end

-- Fleet readiness summary for the GUI Fleet & Economics tab.
-- Returns map: role -> { total = N, idle = M }
function ADFieldJobService.getFleetSummary(farmId, busyVehicleIds)
    local summary = {}
    for _, role in ipairs(ADConstants.ROLES) do
        summary[role] = { total = 0, idle = 0 }
    end
    if g_currentMission == nil or g_currentMission.vehicles == nil then
        return summary
    end
    for _, vehicle in pairs(g_currentMission.vehicles) do
        if vehicle ~= nil
            and vehicle.getOwnerFarmId ~= nil
            and vehicle:getOwnerFarmId() == farmId
            and hasSpec(vehicle, "drivable")
            and hasSpec(vehicle, "aiJobVehicle")
        then
            local vid = vehicle.id or 0
            local isIdle = not (busyVehicleIds ~= nil and busyVehicleIds[vid] == true)
                and not (vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive())
                and not isVehicleDrivenByHuman(vehicle)
            for _, role in ipairs(ADConstants.ROLES) do
                if vehicleMatchesRole(vehicle, role, nil) then
                    summary[role].total = summary[role].total + 1
                    if isIdle then
                        summary[role].idle = summary[role].idle + 1
                    end
                end
            end
        end
    end
    return summary
end

-- Find a fillable implement on a vehicle accepting ANY of the given fillTypeNames.
-- Returns: implObject, unitIndex, matchedFillTypeName, fillTypeIndex, currentLevel, capacity
function ADFieldJobService.findFillableImplementAny(vehicle, fillTypeNames)
    if vehicle == nil or fillTypeNames == nil then
        return nil, nil, nil, nil, 0, 0
    end
    local all = {}
    collectAttachments(vehicle, all, {})
    for _, fillTypeName in ipairs(fillTypeNames) do
        local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
        if fillTypeIdx ~= nil then
            for _, obj in ipairs(all) do
                if obj.getFillUnits ~= nil and obj.getFillUnitAllowsFillType ~= nil and obj.addFillUnitFillLevel ~= nil then
                    local units = obj:getFillUnits()
                    if units ~= nil then
                        for unitIndex, _ in ipairs(units) do
                            local ok, allowed = pcall(obj.getFillUnitAllowsFillType, obj, unitIndex, fillTypeIdx)
                            if ok and allowed then
                                local cap = obj:getFillUnitCapacity(unitIndex) or 0
                                if cap > 0 then
                                    local cur = obj:getFillUnitFillLevel(unitIndex) or 0
                                    return obj, unitIndex, fillTypeName, fillTypeIdx, cur, cap
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return nil, nil, nil, nil, 0, 0
end

function ADFieldJobService.findFillableImplement(vehicle, fillTypeName)
    local impl, unitIdx, _, _, _, _ = ADFieldJobService.findFillableImplementAny(vehicle, { fillTypeName })
    return impl, unitIdx
end

-- Inspect the grain tank of a combine harvester.
-- Returns: obj, unitIndex, fillLevel, capacity, fillTypeIndex, fillTypeName
function ADFieldJobService.getCombineGrainTank(vehicle)
    if vehicle == nil then
        return nil, nil, 0, 0, nil, nil
    end
    local all = {}
    collectAttachments(vehicle, all, {})
    for _, obj in ipairs(all) do
        if hasSpec(obj, "combine") and obj.getFillUnits ~= nil then
            local unitIndex = (obj.spec_combine ~= nil and obj.spec_combine.fillUnitIndex) or 1
            local cap = obj.getFillUnitCapacity ~= nil and (obj:getFillUnitCapacity(unitIndex) or 0) or 0
            local lvl = obj.getFillUnitFillLevel ~= nil and (obj:getFillUnitFillLevel(unitIndex) or 0) or 0
            local ftIdx = obj.getFillUnitFillType ~= nil and obj:getFillUnitFillType(unitIndex) or nil
            local ftName = nil
            if ftIdx ~= nil and g_fillTypeManager ~= nil and g_fillTypeManager.getFillTypeNameByIndex ~= nil then
                ftName = g_fillTypeManager:getFillTypeNameByIndex(ftIdx)
            end
            if cap > 0 then
                return obj, unitIndex, lvl, cap, ftIdx, ftName
            end
        end
    end
    return nil, nil, 0, 0, nil, nil
end

-- Drain the combine's grain tank and return actual liters drained and fillTypeName.
function ADFieldJobService.drainCombineGrainTank(vehicle, farmId)
    if g_server == nil or vehicle == nil then
        return 0, nil
    end
    local obj, unitIndex, lvl, _, ftIdx, ftName = ADFieldJobService.getCombineGrainTank(vehicle)
    if obj == nil or unitIndex == nil or lvl <= 0 or ftIdx == nil then
        return 0, ftName
    end
    local ok = pcall(function()
        obj:addFillUnitFillLevel(
            farmId,
            unitIndex,
            -lvl,
            ftIdx,
            ToolType ~= nil and ToolType.UNDEFINED or 0,
            nil
        )
    end)
    if ok then
        return lvl, ftName
    end
    return 0, ftName
end

-- Create and start a native FS22 AIJobFieldWork on the server.
function ADFieldJobService.startFieldWorkJob(vehicle, field, farmId, cropName)
    if g_server == nil or vehicle == nil or field == nil then
        return nil, "invalid_args"
    end
    if g_currentMission == nil or g_currentMission.aiJobTypeManager == nil or g_currentMission.aiSystem == nil then
        return nil, "ai_system_unavailable"
    end

    -- Select seed on sower if cropName requested
    if cropName ~= nil and g_fruitTypeManager ~= nil then
        local fruitIdx = g_fruitTypeManager:getFruitTypeIndexByName(string.upper(cropName))
        if fruitIdx ~= nil then
            local all = {}
            collectAttachments(vehicle, all, {})
            for _, obj in ipairs(all) do
                if hasSpec(obj, "sowingMachine") and obj.setSeedFruitType ~= nil then
                    pcall(obj.setSeedFruitType, obj, fruitIdx)
                end
            end
        end
    end

    local jobTypeIdx = nil
    if g_currentMission.aiJobTypeManager.getJobTypeIndexByName ~= nil then
        jobTypeIdx = g_currentMission.aiJobTypeManager:getJobTypeIndexByName("FIELDWORK")
    end
    if jobTypeIdx == nil and AIJobType ~= nil then
        jobTypeIdx = AIJobType.FIELDWORK
    end
    if jobTypeIdx == nil then
        return nil, "fieldwork_type_missing"
    end

    local ok, job = pcall(function()
        return g_currentMission.aiJobTypeManager:createJob(jobTypeIdx)
    end)
    if not ok or job == nil then
        return nil, "create_job_failed"
    end

    local wx, wz = ADFieldJobService.getFieldCenter(field)
    local configured = pcall(function()
        if job.vehicleParameter ~= nil and job.vehicleParameter.setVehicle ~= nil then
            job.vehicleParameter:setVehicle(vehicle)
        end
        if job.positionAngleParameter ~= nil then
            if job.positionAngleParameter.setPosition ~= nil then
                job.positionAngleParameter:setPosition(wx, wz)
            end
            if job.positionAngleParameter.setAngle ~= nil then
                job.positionAngleParameter:setAngle(0)
            end
        end
        if job.setValues ~= nil then
            job:setValues()
        end
    end)

    if not configured then
        return nil, "configure_job_failed"
    end

    local started, err = pcall(function()
        if job.validate ~= nil then
            local isValid, errMsg = job:validate(farmId)
            if isValid == false then
                error(tostring(errMsg or "validation_failed"))
            end
        end
        g_currentMission.aiSystem:startJob(job, farmId)
    end)

    if not started then
        return nil, tostring(err or "start_job_failed")
    end

    return job, nil
end

function ADFieldJobService.stopVehicleAI(vehicle)
    if g_server == nil or vehicle == nil then
        return
    end
    pcall(function()
        if vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive() then
            local msg = nil
            if AIMessageSuccessStoppedByUser ~= nil then
                msg = AIMessageSuccessStoppedByUser.new()
            end
            vehicle:stopCurrentAIJob(msg)
        end
    end)
end

function ADFieldJobService.getVehicleById(vehicleId)
    if vehicleId == nil or vehicleId <= 0 or g_currentMission == nil or g_currentMission.vehicles == nil then
        return nil
    end
    for _, vehicle in pairs(g_currentMission.vehicles) do
        if vehicle ~= nil and vehicle.id == vehicleId then
            return vehicle
        end
    end
    return nil
end

function ADFieldJobService.getVehicleDisplayName(vehicle)
    if vehicle == nil then
        return "-"
    end
    if vehicle.getFullName ~= nil then
        local ok, name = pcall(vehicle.getFullName, vehicle)
        if ok and name ~= nil and name ~= "" then
            return name
        end
    end
    return tostring(vehicle.name or "Vehicle")
end

function ADFieldJobService.isFieldReadyForHarvest(fieldId, expectedCrop)
    local field = ADFieldJobService.getFieldById(fieldId)
    if field == nil then
        return false, 0, 0
    end
    local info = ADFieldJobService.inspectField(field)
    if info.isReadyToHarvest then
        if expectedCrop == nil or info.cropName == nil or string.upper(info.cropName) == string.upper(expectedCrop) then
            return true, info.growthState, info.maxGrowthState
        end
    end
    return false, info.growthState, info.maxGrowthState
end

-- Check FS22 Seasonal Growth planting calendar safely.
-- Returns true if planting is allowed right now (or if seasonal growth is disabled).
function ADFieldJobService.canCropBePlantedNow(cropName)
    if cropName == nil or g_fruitTypeManager == nil or g_currentMission == nil then
        return true
    end
    local gs = g_currentMission.growthSystem
    if gs == nil or gs.canFruitBePlanted == nil then
        return true
    end
    -- If seasonal growth is disabled (growthMode ~= 2 / seasonalGrowthEnabled == false), allow anytime
    if g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.growthMode ~= nil then
        if g_currentMission.missionInfo.growthMode ~= 2 then
            return true
        end
    end
    local fruitIdx = g_fruitTypeManager:getFruitTypeIndexByName(string.upper(cropName))
    if fruitIdx == nil then
        return true
    end
    local ok, allowed = pcall(gs.canFruitBePlanted, gs, fruitIdx)
    if ok and allowed == false then
        return false
    end
    return true
end

-- Check if vehicle has a mechanical weeder (no herbicide required).
function ADFieldJobService.isMechanicalWeeder(vehicle)
    if vehicle == nil then
        return false
    end
    local all = {}
    collectAttachments(vehicle, all, {})
    for _, obj in ipairs(all) do
        if hasSpec(obj, "weeder") then
            return true
        end
    end
    return false
end
