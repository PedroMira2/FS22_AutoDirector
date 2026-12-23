-- =============================================================================
-- FS22_AutoDirector - FieldJobService.lua
-- Multi-point field inspection, fleet readiness diagnostics, compatible idle
-- machine discovery (with direct-drill, liquid/solid fert, combine grain tank,
-- and human-driver guards), and native AIJobFieldWork orchestration.
-- =============================================================================

ADFieldJobService = {}

function ADFieldJobService.getEntityWorldPos(obj)
    if obj == nil or obj.rootNode == nil or getWorldTranslation == nil then
        return nil, nil, nil
    end
    local ok, x, y, z = pcall(getWorldTranslation, obj.rootNode)
    if ok and x ~= nil and z ~= nil then
        return x, y or 0, z
    end
    return nil, nil, nil
end

function ADFieldJobService.getDistance2D(x1, z1, x2, z2)
    if x1 == nil or z1 == nil or x2 == nil or z2 == nil then
        return math.huge
    end
    local dx = x1 - x2
    local dz = z1 - z2
    return math.sqrt(dx * dx + dz * dz)
end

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
    -- Official FS22 API: field.farmland.id -> g_farmlandManager:getFarmlandOwner(farmlandId)
    if g_farmlandManager ~= nil then
        if field.farmland ~= nil and field.farmland.id ~= nil and g_farmlandManager.getFarmlandOwner ~= nil then
            local ok, owner = pcall(g_farmlandManager.getFarmlandOwner, g_farmlandManager, field.farmland.id)
            if ok and owner ~= nil then
                return owner
            end
        end
        local wx, wz = ADFieldJobService.getFieldCenter(field)
        if g_farmlandManager.getFarmlandIdAtWorldPosition ~= nil and g_farmlandManager.getFarmlandOwner ~= nil then
            local okId, flId = pcall(g_farmlandManager.getFarmlandIdAtWorldPosition, g_farmlandManager, wx, wz)
            if okId and flId ~= nil and flId > 0 then
                local okOwn, owner = pcall(g_farmlandManager.getFarmlandOwner, g_farmlandManager, flId)
                if okOwn and owner ~= nil then
                    return owner
                end
            end
        end
        if g_farmlandManager.getFarmlandOwnerAtWorldPosition ~= nil then
            local ok, owner = pcall(function()
                return g_farmlandManager:getFarmlandOwnerAtWorldPosition(wx, wz)
            end)
            if ok and owner ~= nil then
                return owner
            end
        end
    end
    -- Direct fallback if a custom map populates farmland.farmId
    if field.farmland ~= nil and field.farmland.farmId ~= nil then
        return field.farmland.farmId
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

-- Return a verified world coordinate that actually sits on the field (handles L-shaped fields).
function ADFieldJobService.findBestFieldStartPos(field, farmId)
    local cx, cz = ADFieldJobService.getFieldCenter(field)
    if field == nil then
        return cx, cz
    end
    local offset = math.min(25, math.max(8, math.sqrt((field.fieldArea or 1.0) * 10000) * 0.18))
    local candidates = {
        { cx, cz },
        { cx + offset, cz },
        { cx - offset, cz },
        { cx, cz + offset },
        { cx, cz - offset },
    }
    -- Also include fieldDimensions triangle sample if available
    if field.fieldDimensions ~= nil and getNumOfChildren ~= nil and getChildAt ~= nil and getWorldTranslation ~= nil then
        pcall(function()
            if getNumOfChildren(field.fieldDimensions) > 0 then
                local tri = getChildAt(field.fieldDimensions, 0)
                if tri ~= nil then
                    local tx, _, tz = getWorldTranslation(tri)
                    if tx ~= nil and tz ~= nil then
                        table.insert(candidates, 1, { tx, tz })
                    end
                end
            end
        end)
    end

    for _, pt in ipairs(candidates) do
        local px, pz = pt[1], pt[2]
        local ownerOk = true
        if farmId ~= nil and g_farmlandManager ~= nil and g_farmlandManager.getFarmlandOwnerAtWorldPosition ~= nil then
            local ok, owner = pcall(g_farmlandManager.getFarmlandOwnerAtWorldPosition, g_farmlandManager, px, pz)
            if ok and owner ~= nil and owner ~= farmId then
                ownerOk = false
            end
        end
        local onField = false
        if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldStatusAtWorldPos ~= nil then
            local ok, hasField = pcall(FSDensityMapUtil.getFieldStatusAtWorldPos, px, pz)
            if ok and hasField then
                onField = true
            end
        end
        if ownerOk and onField then
            return px, pz
        end
    end
    return cx, cz
end

-- Check if a ground value represents already-worked soil (cultivated/plowed/seedbed/rolled).
local function isGroundWorked(groundValue)
    if groundValue == nil or groundValue == 0 then
        return false
    end
    if FieldGroundType ~= nil then
        if groundValue == FieldGroundType.CULTIVATED
            or groundValue == FieldGroundType.PLOWED
            or groundValue == FieldGroundType.SEEDBED
            or groundValue == FieldGroundType.ROLLED_SEEDBED
        then
            return true
        end
        if groundValue == FieldGroundType.STUBBLE_TILLAGE
            or groundValue == FieldGroundType.HARVEST_READY
            or groundValue == FieldGroundType.HARVEST_READY_OTHER
        then
            return false
        end
    end
    return false
end

-- Sample 5 points around the field center for reliable crop/growth and soil-state detection
-- even on irregular or L-shaped fields.
function ADFieldJobService.inspectField(field)
    local info = {
        cropName = nil,
        cropTitle = "-",
        growthState = 0,
        maxGrowthState = 0,
        isReadyToHarvest = false,
        needsSoilPrep = false,
        isAlreadyWorked = false,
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
    local workedSamples = 0
    local groundSamples = 0

    for _, pt in ipairs(points) do
        if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFruitTypeIndexAtWorldPos ~= nil then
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
        if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldGroundValueAtWorldPos ~= nil then
            local okG, gVal = pcall(FSDensityMapUtil.getFieldGroundValueAtWorldPos, pt[1], pt[2])
            if okG and gVal ~= nil and gVal > 0 then
                groundSamples = groundSamples + 1
                if isGroundWorked(gVal) then
                    workedSamples = workedSamples + 1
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
        if groundSamples > 0 and workedSamples >= math.ceil(groundSamples / 2) then
            info.isAlreadyWorked = true
            info.needsSoilPrep = false
        else
            info.needsSoilPrep = true
        end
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

local function isVehicleStationary(vehicle)
    if vehicle == nil then
        return false
    end
    if vehicle.getLastSpeed ~= nil then
        local ok, spd = pcall(vehicle.getLastSpeed, vehicle)
        if ok and spd ~= nil then
            return math.abs(spd) < 0.8
        end
    end
    return true
end

local function isObjectAttached(obj)
    if obj == nil then
        return false
    end
    if obj.getAttacherVehicle ~= nil then
        local ok, att = pcall(obj.getAttacherVehicle, obj)
        if ok and att ~= nil then
            return true
        end
    end
    if obj.spec_attachable ~= nil and obj.spec_attachable.attacherVehicle ~= nil then
        return true
    end
    return false
end

local function isDrivableAIVehicle(vehicle)
    return vehicle ~= nil
        and hasSpec(vehicle, "drivable")
        and hasSpec(vehicle, "aiJobVehicle")
end

-- Check whether a table (either hash set [idx]=true or array {idx,...}) contains fruitIdx.
local function tableContainsFruit(tbl, targetFruitIdx)
    if tbl == nil or targetFruitIdx == nil then
        return false
    end
    if tbl[targetFruitIdx] == true then
        return true
    end
    for k, v in pairs(tbl) do
        if v == targetFruitIdx then
            return true
        end
        if k == targetFruitIdx and v ~= false and v ~= nil then
            return true
        end
    end
    return false
end

-- Real FS22 SowingMachine crop support check via spec_sowingMachine.seeds.
function ADFieldJobService.sowerSupportsFruit(obj, targetFruitIdx)
    if obj == nil or not hasSpec(obj, "sowingMachine") then
        return false
    end
    if targetFruitIdx == nil then
        return true
    end
    local spec = obj.spec_sowingMachine
    if spec ~= nil and spec.seeds ~= nil and next(spec.seeds) ~= nil then
        return tableContainsFruit(spec.seeds, targetFruitIdx)
    end
    -- Fallback if a mod uses fruitTypeCategories or doesn't populate seeds table yet
    if spec ~= nil and spec.fruitTypeCategories ~= nil and g_fruitTypeManager ~= nil and g_fruitTypeManager.getFruitTypesByCategoryNames ~= nil then
        local ok, list = pcall(g_fruitTypeManager.getFruitTypesByCategoryNames, g_fruitTypeManager, spec.fruitTypeCategories)
        if ok and list ~= nil then
            return tableContainsFruit(list, targetFruitIdx)
        end
    end
    -- Last-resort fallback: if the sower specifies no restriction list, treat as allowed
    return true
end

-- Real FS22 Cutter crop support check (handles set, list, and fruitTypeCategories).
function ADFieldJobService.cutterSupportsFruit(obj, targetFruitIdx)
    if obj == nil or not hasSpec(obj, "cutter") then
        return false
    end
    if targetFruitIdx == nil then
        return true
    end
    local spec = obj.spec_cutter
    if spec == nil then
        return true
    end
    if spec.fruitTypes ~= nil and next(spec.fruitTypes) ~= nil then
        if tableContainsFruit(spec.fruitTypes, targetFruitIdx) then
            return true
        end
        -- Check fruitTypeConverters or categories if fruitTypes didn't match directly
        return false
    end
    if spec.fruitTypeCategories ~= nil and g_fruitTypeManager ~= nil and g_fruitTypeManager.getFruitTypesByCategoryNames ~= nil then
        local ok, list = pcall(g_fruitTypeManager.getFruitTypesByCategoryNames, g_fruitTypeManager, spec.fruitTypeCategories)
        if ok and list ~= nil and next(list) ~= nil then
            return tableContainsFruit(list, targetFruitIdx)
        end
    end
    return true
end

local function getTargetFruitAndFill(cropName)
    local targetFillIdx = cropName ~= nil and ADUtils.getFillTypeIndexByName(cropName) or nil
    local targetFruitIdx = nil
    if cropName ~= nil and g_fruitTypeManager ~= nil and g_fruitTypeManager.getFruitTypeIndexByName ~= nil then
        targetFruitIdx = g_fruitTypeManager:getFruitTypeIndexByName(string.upper(cropName))
    end
    return targetFruitIdx, targetFillIdx
end

local function trailerSupportsFill(obj, targetFillIdx)
    if not hasSpec(obj, "trailer") or obj.getFillUnitAllowsFillType == nil then
        return false
    end
    if targetFillIdx == nil then
        return true
    end
    local units = obj.getFillUnits ~= nil and obj:getFillUnits() or {}
    for unitIdx, _ in ipairs(units) do
        local ok, allowed = pcall(obj.getFillUnitAllowsFillType, obj, unitIdx, targetFillIdx)
        if ok and allowed then
            return true
        end
    end
    return false
end

local function objectMatchesImplementRole(obj, role, cropName)
    local targetFruitIdx, targetFillIdx = getTargetFruitAndFill(cropName)
    if role == "SOIL_PREP" then
        return hasSpec(obj, "plow") or hasSpec(obj, "cultivator") or hasSpec(obj, "subsoiler")
    elseif role == "PLANT" then
        return hasSpec(obj, "sowingMachine") and ADFieldJobService.sowerSupportsFruit(obj, targetFruitIdx)
    elseif role == "FERTILIZE" then
        return hasSpec(obj, "sprayer") or hasSpec(obj, "manureBarrel")
    elseif role == "WEED" then
        return hasSpec(obj, "weeder") or hasSpec(obj, "sprayer")
    elseif role == "HARVEST" then
        return hasSpec(obj, "cutter") and ADFieldJobService.cutterSupportsFruit(obj, targetFruitIdx)
    elseif role == "TRAILER" then
        return trailerSupportsFill(obj, targetFillIdx)
    end
    return false
end

local function vehicleMatchesRole(vehicle, role, cropName, requireHeaderForCombine)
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

    local targetFruitIdx, targetFillIdx = getTargetFruitAndFill(cropName)

    for _, obj in ipairs(all) do
        if hasSpec(obj, "plow") then
            hasPlow = true
        end
        if hasSpec(obj, "cultivator") or hasSpec(obj, "subsoiler") then
            hasCultivator = true
        end
        if hasSpec(obj, "sowingMachine") then
            hasSower = true
            if ADFieldJobService.sowerSupportsFruit(obj, targetFruitIdx) then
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
            if ADFieldJobService.cutterSupportsFruit(obj, targetFruitIdx) then
                headerSupportsCrop = true
            end
        end
        if trailerSupportsFill(obj, targetFillIdx) then
            hasTrailer = true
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
        if not hasCombine then
            return false
        end
        if requireHeaderForCombine then
            return hasHeader and headerSupportsCrop
        end
        return (not hasHeader) or headerSupportsCrop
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

-- Find a compatible free attacher joint pair between a power unit and an unattached implement.
function ADFieldJobService.findCompatibleAttachJoints(attacherVehicle, attachable, farmId)
    if attacherVehicle == nil or attachable == nil or attacherVehicle == attachable then
        return nil, nil
    end
    if not hasSpec(attacherVehicle, "attacherJoints") or not hasSpec(attachable, "attachable") then
        return nil, nil
    end
    if attacherVehicle.getAttacherJoints == nil or attachable.getInputAttacherJoints == nil then
        return nil, nil
    end
    if attachable.isAttachAllowed ~= nil then
        local okAllow, allowed = pcall(attachable.isAttachAllowed, attachable, farmId, attacherVehicle)
        if okAllow and allowed == false then
            return nil, nil
        end
    end

    local vJoints = attacherVehicle:getAttacherJoints() or {}
    local iJoints = attachable:getInputAttacherJoints() or {}
    for vIdx, vJoint in pairs(vJoints) do
        local occupied = false
        if attacherVehicle.getImplementByJointDescIndex ~= nil then
            local okImpl, existing = pcall(attacherVehicle.getImplementByJointDescIndex, attacherVehicle, vIdx)
            if okImpl and existing ~= nil then
                occupied = true
            end
        end
        if not occupied then
            for iIdx, iJoint in pairs(iJoints) do
                local compat = false
                if attacherVehicle.getAttacherJointCompatibility ~= nil then
                    local okC, res = pcall(attacherVehicle.getAttacherJointCompatibility, attacherVehicle, vIdx, iIdx)
                    if okC and res == true then
                        compat = true
                    end
                elseif vJoint.jointType ~= nil and iJoint.jointType ~= nil and vJoint.jointType == iJoint.jointType then
                    compat = true
                end
                if compat then
                    return vIdx, iIdx
                end
            end
        end
    end
    return nil, nil
end

-- Server-side attach of a nearby unattached implement to a tractor/combine.
function ADFieldJobService.tryAttachImplement(attacherVehicle, attachable, farmId)
    if g_server == nil or attacherVehicle == nil or attachable == nil then
        return false, "invalid_args"
    end
    local vIdx, iIdx = ADFieldJobService.findCompatibleAttachJoints(attacherVehicle, attachable, farmId)
    if vIdx == nil or iIdx == nil then
        return false, "incompatible_joint"
    end
    if attacherVehicle.attachImplementFromInfo == nil then
        return false, "attach_api_missing"
    end
    local info = {
        attacherVehicle = attacherVehicle,
        attachable = attachable,
        attacherVehicleJointDescIndex = vIdx,
        attachableJointDescIndex = iIdx,
    }
    local ok, err = pcall(attacherVehicle.attachImplementFromInfo, attacherVehicle, info)
    if not ok then
        return false, tostring(err)
    end
    return isObjectAttached(attachable), isObjectAttached(attachable) and nil or "attach_failed"
end

-- Distance-aware equipment search:
-- Priority 1: closest idle, unentered ALREADY-READY combo (prefer combines with header attached)
-- Priority 2: closest idle, unentered UNATTACHED implement + closest compatible idle power unit
-- Priority 3: (optional) stationary player-occupied matching vehicle (like pressing H in FS22)
-- Priority 4: (for HARVEST) combine without header (flagged missingHeader=true)
function ADFieldJobService.findBestEquipmentForRole(farmId, role, cropName, busyVehicleIds, targetX, targetZ, allowPlayerVehicle)
    if g_currentMission == nil or g_currentMission.vehicles == nil then
        return nil
    end

    local readyIdle = {}
    local readyPlayer = {}
    local bareCombines = {}
    local unattachedImpls = {}
    local powerUnitsIdle = {}
    local powerUnitsPlayer = {}

    local function distToTarget(obj)
        if targetX == nil or targetZ == nil then
            return 0
        end
        local ox, _, oz = ADFieldJobService.getEntityWorldPos(obj)
        return ADFieldJobService.getDistance2D(ox, oz, targetX, targetZ)
    end

    for _, v in pairs(g_currentMission.vehicles) do
        if v ~= nil and v.getOwnerFarmId ~= nil and v:getOwnerFarmId() == farmId then
            local vid = v.id or 0
            local busyByOrder = busyVehicleIds ~= nil and busyVehicleIds[vid] == true
            local busyByAI = v.getIsAIActive ~= nil and v:getIsAIActive() or false
            local driven = isVehicleDrivenByHuman(v)
            local stationary = isVehicleStationary(v)

            if isDrivableAIVehicle(v) and not busyByOrder and not busyByAI then
                local dist = distToTarget(v)
                local matchReady = vehicleMatchesRole(v, role, cropName, role == "HARVEST")
                if matchReady then
                    if not driven then
                        table.insert(readyIdle, { vehicle = v, distance = dist, needsAttach = false, isPlayerVehicle = false })
                    elseif allowPlayerVehicle and stationary then
                        table.insert(readyPlayer, { vehicle = v, distance = dist, needsAttach = false, isPlayerVehicle = true })
                    end
                elseif role == "HARVEST" and hasSpec(v, "combine") and vehicleMatchesRole(v, "HARVEST", cropName, false) then
                    if not driven then
                        table.insert(bareCombines, { vehicle = v, distance = dist })
                    elseif allowPlayerVehicle and stationary then
                        table.insert(powerUnitsPlayer, { vehicle = v, distance = dist, isCombine = true })
                    end
                end

                -- Collect candidate power units for pairing with unattached implements
                if role ~= "HARVEST" and not hasSpec(v, "combine") and hasSpec(v, "attacherJoints") then
                    if not driven then
                        table.insert(powerUnitsIdle, { vehicle = v, distance = dist })
                    elseif allowPlayerVehicle and stationary then
                        table.insert(powerUnitsPlayer, { vehicle = v, distance = dist, isCombine = false })
                    end
                elseif role == "HARVEST" and hasSpec(v, "combine") and not driven then
                    table.insert(powerUnitsIdle, { vehicle = v, distance = dist })
                end
            elseif not isDrivableAIVehicle(v) and not busyByOrder and not isObjectAttached(v) then
                if objectMatchesImplementRole(v, role, cropName) then
                    table.insert(unattachedImpls, { implement = v, distance = distToTarget(v) })
                end
            end
        end
    end

    local function sortByDist(a, b)
        return a.distance < b.distance
    end
    table.sort(readyIdle, sortByDist)
    table.sort(readyPlayer, sortByDist)
    table.sort(unattachedImpls, sortByDist)
    table.sort(powerUnitsIdle, sortByDist)
    table.sort(powerUnitsPlayer, sortByDist)
    table.sort(bareCombines, sortByDist)

    if #readyIdle > 0 then
        local m = readyIdle[1]
        m.displayName = ADFieldJobService.getVehicleDisplayName(m.vehicle)
        return m
    end

    -- Priority 2: pair closest unattached implement with closest compatible idle power unit
    local function tryPair(implList, unitList, isPlayer)
        for _, implEntry in ipairs(implList) do
            local ix, _, iz = ADFieldJobService.getEntityWorldPos(implEntry.implement)
            local bestUnit = nil
            local bestPairDist = math.huge
            for _, unitEntry in ipairs(unitList) do
                local vIdx = ADFieldJobService.findCompatibleAttachJoints(unitEntry.vehicle, implEntry.implement, farmId)
                if vIdx ~= nil then
                    local ux, _, uz = ADFieldJobService.getEntityWorldPos(unitEntry.vehicle)
                    local d = ADFieldJobService.getDistance2D(ux, uz, ix, iz)
                    if d < bestPairDist then
                        bestPairDist = d
                        bestUnit = unitEntry.vehicle
                    end
                end
            end
            if bestUnit ~= nil then
                return {
                    vehicle = bestUnit,
                    implement = implEntry.implement,
                    distance = implEntry.distance,
                    pairDistance = bestPairDist,
                    needsAttach = true,
                    isPlayerVehicle = isPlayer,
                    displayName = ADFieldJobService.getVehicleDisplayName(bestUnit)
                        .. " + " .. ADFieldJobService.getVehicleDisplayName(implEntry.implement),
                }
            end
        end
        return nil
    end

    local paired = tryPair(unattachedImpls, powerUnitsIdle, false)
    if paired ~= nil then
        return paired
    end

    -- Priority 3: stationary player-occupied vehicle (only if explicitly allowed)
    if allowPlayerVehicle then
        if #readyPlayer > 0 then
            local m = readyPlayer[1]
            m.displayName = ADFieldJobService.getVehicleDisplayName(m.vehicle)
            return m
        end
        local pairedPlayer = tryPair(unattachedImpls, powerUnitsPlayer, true)
        if pairedPlayer ~= nil then
            return pairedPlayer
        end
    end

    -- Priority 4: bare combine without cutter (flagged so caller can show a clear message)
    if role == "HARVEST" and #bareCombines > 0 then
        local b = bareCombines[1]
        return {
            vehicle = b.vehicle,
            distance = b.distance,
            needsAttach = false,
            missingHeader = true,
            isPlayerVehicle = false,
            displayName = ADFieldJobService.getVehicleDisplayName(b.vehicle),
        }
    end

    return nil
end

function ADFieldJobService.findIdleVehicleForRole(farmId, role, cropName, busyVehicleIds, targetX, targetZ, allowPlayerVehicle)
    local match = ADFieldJobService.findBestEquipmentForRole(
        farmId, role, cropName, busyVehicleIds, targetX, targetZ, allowPlayerVehicle
    )
    if match == nil or match.needsAttach then
        return nil
    end
    return match.vehicle
end

-- Human-readable preview of the closest compatible machine for the Tab 1 UI.
function ADFieldJobService.describeFleetMatch(farmId, role, cropName, busyVehicleIds, field)
    local tx, tz = nil, nil
    if field ~= nil then
        tx, tz = ADFieldJobService.getFieldCenter(field)
    end
    local match = ADFieldJobService.findBestEquipmentForRole(farmId, role, cropName, busyVehicleIds, tx, tz, true)
    if match == nil then
        return "-", false
    end
    local distTxt = (tx ~= nil and match.distance ~= nil and match.distance < 100000)
        and string.format(" (%d m)", math.floor(match.distance + 0.5))
        or ""
    local suffix = ""
    if match.missingHeader then
        suffix = " [SEM PLATAFORMA]"
    elseif match.needsAttach then
        suffix = " [ACOPLAR]"
    end
    return match.displayName .. distTxt .. suffix, true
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
    local hasIdleTractor = false
    for _, vehicle in pairs(g_currentMission.vehicles) do
        if vehicle ~= nil and vehicle.getOwnerFarmId ~= nil and vehicle:getOwnerFarmId() == farmId then
            if isDrivableAIVehicle(vehicle) then
                local vid = vehicle.id or 0
                local isIdle = not (busyVehicleIds ~= nil and busyVehicleIds[vid] == true)
                    and not (vehicle.getIsAIActive ~= nil and vehicle:getIsAIActive())
                    and not isVehicleDrivenByHuman(vehicle)
                if isIdle and not hasSpec(vehicle, "combine") and hasSpec(vehicle, "attacherJoints") then
                    hasIdleTractor = true
                end
                for _, role in ipairs(ADConstants.ROLES) do
                    if vehicleMatchesRole(vehicle, role, nil, false) then
                        summary[role].total = summary[role].total + 1
                        if isIdle then
                            summary[role].idle = summary[role].idle + 1
                        end
                    end
                end
            end
        end
    end
    for _, vehicle in pairs(g_currentMission.vehicles) do
        if vehicle ~= nil and vehicle.getOwnerFarmId ~= nil and vehicle:getOwnerFarmId() == farmId
            and not isDrivableAIVehicle(vehicle) and not isObjectAttached(vehicle)
        then
            local busy = (busyVehicleIds ~= nil and busyVehicleIds[vehicle.id or 0] == true)
            for _, role in ipairs(ADConstants.ROLES) do
                if role ~= "HARVEST" and objectMatchesImplementRole(vehicle, role, nil) then
                    summary[role].total = summary[role].total + 1
                    if not busy and hasIdleTractor then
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

-- Create and start a native FS22 AIJobGoTo on the server (used to drive to an unattached implement).
function ADFieldJobService.startGoToJob(vehicle, targetX, targetZ, angle, farmId)
    if g_server == nil or vehicle == nil or targetX == nil or targetZ == nil then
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
        return nil, "goto_type_missing"
    end

    local ok, job = pcall(function()
        return g_currentMission.aiJobTypeManager:createJob(jobTypeIdx)
    end)
    if not ok or job == nil then
        return nil, "create_goto_failed"
    end

    local configured, cfgErr = pcall(function()
        if job.applyCurrentState ~= nil then
            pcall(job.applyCurrentState, job, vehicle, g_currentMission, farmId, false)
        end
        if job.vehicleParameter ~= nil and job.vehicleParameter.setVehicle ~= nil then
            job.vehicleParameter:setVehicle(vehicle)
        end
        if job.positionAngleParameter ~= nil then
            if job.positionAngleParameter.setPosition ~= nil then
                job.positionAngleParameter:setPosition(targetX, targetZ)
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
        return nil, "configure_goto_failed: " .. tostring(cfgErr)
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
        return nil, tostring(err or "start_goto_failed")
    end
    return job, nil
end

-- Create and start a native FS22 AIJobFieldWork on the server.
function ADFieldJobService.startFieldWorkJob(vehicle, field, farmId, cropName)
    if g_server == nil or vehicle == nil or field == nil then
        return nil, "invalid_args"
    end
    if g_currentMission == nil or g_currentMission.aiJobTypeManager == nil or g_currentMission.aiSystem == nil then
        return nil, "ai_system_unavailable"
    end

    if vehicle.getCanStartAIVehicle ~= nil then
        local okCan, canStart = pcall(vehicle.getCanStartAIVehicle, vehicle)
        if okCan and canStart == false then
            return nil, "vehicle_cannot_start_ai"
        end
    end

    -- Select seed on sower if cropName requested and supported
    if cropName ~= nil and g_fruitTypeManager ~= nil then
        local fruitIdx = g_fruitTypeManager:getFruitTypeIndexByName(string.upper(cropName))
        if fruitIdx ~= nil then
            local all = {}
            collectAttachments(vehicle, all, {})
            for _, obj in ipairs(all) do
                if hasSpec(obj, "sowingMachine") and obj.setSeedFruitType ~= nil then
                    if ADFieldJobService.sowerSupportsFruit(obj, fruitIdx) then
                        pcall(obj.setSeedFruitType, obj, fruitIdx, false)
                    end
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

    local wx, wz = ADFieldJobService.findBestFieldStartPos(field, farmId)
    local configured, cfgErr = pcall(function()
        if job.applyCurrentState ~= nil then
            pcall(job.applyCurrentState, job, vehicle, g_currentMission, farmId, false)
        end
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
        return nil, "configure_job_failed: " .. tostring(cfgErr)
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

-- Check FS22 Seasonal Growth planting calendar using the engine's own API
-- (matches SowingMachine:getCanAIImplementContinueWork — no hardcoded growthMode magic numbers).
function ADFieldJobService.canCropBePlantedNow(cropName)
    if cropName == nil or g_fruitTypeManager == nil or g_currentMission == nil then
        return true
    end
    local gs = g_currentMission.growthSystem
    if gs == nil or gs.canFruitBePlanted == nil then
        return true
    end
    -- Only skip if GrowthSystem explicitly exposes MODE.SEASONAL and current mode differs
    if GrowthSystem ~= nil and GrowthSystem.MODE ~= nil and GrowthSystem.MODE.SEASONAL ~= nil
        and g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.growthMode ~= nil
    then
        if g_currentMission.missionInfo.growthMode ~= GrowthSystem.MODE.SEASONAL then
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
