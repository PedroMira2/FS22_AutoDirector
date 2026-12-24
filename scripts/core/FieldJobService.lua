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

-- Real FS22 check whether world position (px, pz) lies on a field.
function ADFieldJobService.isPointOnField(px, pz)
    if px == nil or pz == nil then
        return false
    end
    if FSDensityMapUtil ~= nil then
        if FSDensityMapUtil.getIsFieldAtWorldPos ~= nil then
            local ok, onField = pcall(FSDensityMapUtil.getIsFieldAtWorldPos, px, pz)
            if ok and onField ~= nil then
                return onField == true
            end
        end
        if FSDensityMapUtil.getFieldDataAtWorldPosition ~= nil then
            local ok, onField = pcall(FSDensityMapUtil.getFieldDataAtWorldPosition, px, 0, pz)
            if ok and onField ~= nil then
                return onField == true
            end
        end
    end
    -- Direct engine fallback (works on all FS22 versions)
    if g_currentMission ~= nil and g_currentMission.fieldGroundSystem ~= nil and FieldDensityMap ~= nil
        and getDensityAtWorldPos ~= nil and bitAND ~= nil and bitShiftRight ~= nil
    then
        local okD, mapId, firstCh, numCh = pcall(g_currentMission.fieldGroundSystem.getDensityMapData, g_currentMission.fieldGroundSystem, FieldDensityMap.GROUND_TYPE)
        if okD and mapId ~= nil and firstCh ~= nil and numCh ~= nil then
            local okB, bits = pcall(getDensityAtWorldPos, mapId, px, 0, pz)
            if okB and bits ~= nil then
                local gVal = bitAND(bitShiftRight(bits, firstCh), (2 ^ numCh) - 1)
                return gVal ~= 0
            end
        end
    end
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldStatusAtWorldPos ~= nil then
        local ok, hasField = pcall(FSDensityMapUtil.getFieldStatusAtWorldPos, px, pz)
        if ok and hasField then
            return true
        end
    end
    return false
end

-- Real FS22 lookup of field ground type at (px, pz).
function ADFieldJobService.getFieldGroundAtWorldPos(px, pz)
    if px == nil or pz == nil then
        return 0
    end
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldDataAtWorldPosition ~= nil then
        local ok, _, _, groundType = pcall(FSDensityMapUtil.getFieldDataAtWorldPosition, px, 0, pz)
        if ok and groundType ~= nil then
            return groundType
        end
    end
    -- Direct engine fallback via FieldGroundSystem
    if g_currentMission ~= nil and g_currentMission.fieldGroundSystem ~= nil and FieldDensityMap ~= nil
        and getDensityAtWorldPos ~= nil and bitAND ~= nil and bitShiftRight ~= nil
    then
        local fgs = g_currentMission.fieldGroundSystem
        local okD, mapId, firstCh, numCh = pcall(fgs.getDensityMapData, fgs, FieldDensityMap.GROUND_TYPE)
        if okD and mapId ~= nil and firstCh ~= nil and numCh ~= nil then
            local okB, bits = pcall(getDensityAtWorldPos, mapId, px, 0, pz)
            if okB and bits ~= nil then
                local rawVal = bitAND(bitShiftRight(bits, firstCh), (2 ^ numCh) - 1)
                if rawVal > 0 and fgs.getGroundTypeByValue ~= nil then
                    local okT, gt = pcall(fgs.getGroundTypeByValue, fgs, rawVal)
                    if okT and gt ~= nil then
                        return gt
                    end
                end
                return rawVal
            end
        end
    end
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldGroundValueAtWorldPos ~= nil then
        local ok, gVal = pcall(FSDensityMapUtil.getFieldGroundValueAtWorldPos, px, pz)
        if ok and gVal ~= nil then
            return gVal
        end
    end
    return 0
end

-- Check whether world position (px, pz) is owned by farmId using official FS22 FarmlandManager APIs.
function ADFieldJobService.isPointOwnedByFarm(px, pz, farmId)
    if farmId == nil or px == nil or pz == nil or g_farmlandManager == nil then
        return true
    end
    if g_farmlandManager.getFarmlandIdAtWorldPosition ~= nil and g_farmlandManager.getFarmlandOwner ~= nil then
        local okId, flId = pcall(g_farmlandManager.getFarmlandIdAtWorldPosition, g_farmlandManager, px, pz)
        if okId and flId ~= nil and flId > 0 then
            local okOwn, owner = pcall(g_farmlandManager.getFarmlandOwner, g_farmlandManager, flId)
            if okOwn and owner ~= nil then
                return owner == farmId
            end
        end
    end
    if g_farmlandManager.getFarmlandOwnerAtWorldPosition ~= nil then
        local ok, owner = pcall(g_farmlandManager.getFarmlandOwnerAtWorldPosition, g_farmlandManager, px, pz)
        if ok and owner ~= nil then
            return owner == farmId
        end
    end
    return true
end

-- Real FS22 AISystem navmesh reachability check.
function ADFieldJobService.isPositionReachableByAI(px, pz)
    if px == nil or pz == nil then
        return false
    end
    if g_currentMission ~= nil and g_currentMission.aiSystem ~= nil and g_currentMission.aiSystem.getIsPositionReachable ~= nil then
        local ok, reachable = pcall(g_currentMission.aiSystem.getIsPositionReachable, g_currentMission.aiSystem, px, 0, pz)
        if ok and reachable ~= nil then
            return reachable == true
        end
    end
    return true
end

local function dirToYAngle(dx, dz)
    if dx == nil or dz == nil or (dx == 0 and dz == 0) then
        return 0
    end
    if MathUtil ~= nil and MathUtil.getYRotationFromDirection ~= nil then
        local len = math.sqrt(dx * dx + dz * dz)
        if len > 0.0001 then
            return MathUtil.getYRotationFromDirection(dx / len, dz / len)
        end
    end
    return math.atan2(dx, dz)
end

local function isPointHarvestReady(px, pz)
    if FSDensityMapUtil == nil or FSDensityMapUtil.getFruitTypeIndexAtWorldPos == nil or g_fruitTypeManager == nil then
        return false
    end
    local ok, fruitIdx, gState = pcall(FSDensityMapUtil.getFruitTypeIndexAtWorldPos, px, pz)
    if ok and fruitIdx ~= nil and gState ~= nil and FruitType ~= nil and fruitIdx ~= FruitType.UNKNOWN and gState > 0 then
        local desc = g_fruitTypeManager:getFruitTypeByIndex(fruitIdx)
        if desc ~= nil then
            local minH = desc.minHarvestingGrowthState or 99
            local maxH = desc.maxHarvestingGrowthState or 99
            return gState >= minH and gState <= maxH
        end
    end
    return false
end

-- Build a ranked list of verified field entry points { x, z, angle, score, dist } from
-- field.fieldDimensions parallelograms + field center, filtered by field status, ownership, and AI reachability.
function ADFieldJobService.getFieldEntryCandidates(field, farmId, vehicle, role)
    local cx, cz = ADFieldJobService.getFieldCenter(field)
    if field == nil then
        return { { x = cx, z = cz, angle = 0, score = 0, dist = 0 } }
    end

    local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
    local raw = {}
    local defaultAngle = 0

    -- Extract real FS22 fieldDimensions parallelograms (dimWidth, dimStart=child 0, dimHeight=child 1)
    if field.fieldDimensions ~= nil and getNumOfChildren ~= nil and getChildAt ~= nil and getWorldTranslation ~= nil then
        pcall(function()
            local numDims = getNumOfChildren(field.fieldDimensions)
            local limit = math.min(numDims or 0, 4)
            for i = 0, limit - 1 do
                local dimWidth = getChildAt(field.fieldDimensions, i)
                if dimWidth ~= nil and getNumOfChildren(dimWidth) >= 2 then
                    local dimStart = getChildAt(dimWidth, 0)
                    local dimHeight = getChildAt(dimWidth, 1)
                    local x0, _, z0 = getWorldTranslation(dimStart)
                    local x1, _, z1 = getWorldTranslation(dimWidth)
                    local x2, _, z2 = getWorldTranslation(dimHeight)
                    if x0 ~= nil and x1 ~= nil and x2 ~= nil then
                        local wx, wz = x1 - x0, z1 - z0
                        local hx, hz = x2 - x0, z2 - z0
                        local wLen = math.sqrt(wx * wx + wz * wz)
                        local hLen = math.sqrt(hx * hx + hz * hz)
                        local mainDx, mainDz = wx, wz
                        if hLen > wLen then
                            mainDx, mainDz = hx, hz
                        end
                        defaultAngle = dirToYAngle(mainDx, mainDz)
                        -- Center of parallelogram + 4 inset corners (18% inside field borders, facing inward along main row)
                        local pts = {
                            { 0.50, 0.50, mainDx, mainDz },
                            { 0.18, 0.18, mainDx, mainDz },
                            { 0.82, 0.18, (hLen > wLen) and hx or -wx, (hLen > wLen) and hz or -wz },
                            { 0.18, 0.82, (hLen > wLen) and -hx or wx, (hLen > wLen) and -hz or wz },
                            { 0.82, 0.82, -mainDx, -mainDz },
                        }
                        for _, u in ipairs(pts) do
                            local px = x0 + u[1] * wx + u[2] * hx
                            local pz = z0 + u[1] * wz + u[2] * hz
                            table.insert(raw, { x = px, z = pz, angle = dirToYAngle(u[3], u[4]) })
                        end
                    end
                end
            end
        end)
    end

    -- Also add field center + 4 cardinal offsets
    local offset = math.min(25, math.max(8, math.sqrt((field.fieldArea or 1.0) * 10000) * 0.18))
    table.insert(raw, { x = cx, z = cz, angle = defaultAngle })
    table.insert(raw, { x = cx + offset, z = cz, angle = dirToYAngle(-1, 0) })
    table.insert(raw, { x = cx - offset, z = cz, angle = dirToYAngle(1, 0) })
    table.insert(raw, { x = cx, z = cz + offset, angle = dirToYAngle(0, -1) })
    table.insert(raw, { x = cx, z = cz - offset, angle = dirToYAngle(0, 1) })

    local ranked = {}
    for _, pt in ipairs(raw) do
        local onField = ADFieldJobService.isPointOnField(pt.x, pt.z)
        local ownerOk = ADFieldJobService.isPointOwnedByFarm(pt.x, pt.z, farmId)
        local reachable = ADFieldJobService.isPositionReachableByAI(pt.x, pt.z)
        local harvestOk = (role == "HARVEST") and isPointHarvestReady(pt.x, pt.z) or false
        local score = 0
        if onField then score = score + 100 end
        if ownerOk then score = score + 50 end
        if reachable then score = score + 80 end
        if harvestOk then score = score + 40 end
        local dist = (vx ~= nil and vz ~= nil) and ADFieldJobService.getDistance2D(vx, vz, pt.x, pt.z) or 0
        table.insert(ranked, {
            x = pt.x,
            z = pt.z,
            angle = pt.angle or defaultAngle,
            score = score,
            dist = dist,
            onField = onField,
            ownerOk = ownerOk,
            reachable = reachable,
        })
    end

    table.sort(ranked, function(a, b)
        if a.score ~= b.score then
            return a.score > b.score
        end
        return a.dist < b.dist
    end)

    return ranked
end

-- Return a verified world coordinate that actually sits on the field (handles L-shaped fields).
function ADFieldJobService.findBestFieldStartPos(field, farmId, vehicle, role)
    local ranked = ADFieldJobService.getFieldEntryCandidates(field, farmId, vehicle, role)
    if #ranked > 0 then
        return ranked[1].x, ranked[1].z, ranked[1].angle or 0
    end
    local cx, cz = ADFieldJobService.getFieldCenter(field)
    return cx, cz, 0
end

-- Check whether a vehicle is already positioned on or right at the border of `field`
-- facing into it (so AIJobFieldWork can use isDirectStart=true just like pressing H in FS22,
-- avoiding AITaskDriveTo navmesh rejections for wide combines/implements).
function ADFieldJobService.isVehicleReadyForDirectFieldWork(vehicle, field, farmId)
    if vehicle == nil or field == nil then
        return false
    end
    local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
    if vx == nil or vz == nil then
        return false
    end
    -- Sanity-check proximity to the target field so we never direct-start on a neighboring field
    local cx, cz = ADFieldJobService.getFieldCenter(field)
    local approxRadius = math.sqrt((field.fieldArea or 1.0) * 10000) * 1.1 + 45
    if ADFieldJobService.getDistance2D(vx, vz, cx, cz) > approxRadius then
        return false
    end

    -- Check vehicle's own position first
    if ADFieldJobService.isPointOnField(vx, vz) and ADFieldJobService.isPointOwnedByFarm(vx, vz, farmId) then
        return true
    end

    -- Tight forward probes (3..9m) ahead of vehicle (within FS22 AIFieldWorker's lookahead range)
    local dirNode = vehicle.rootNode
    if vehicle.getAIDirectionNode ~= nil then
        local okD, n = pcall(vehicle.getAIDirectionNode, vehicle)
        if okD and n ~= nil then
            dirNode = n
        end
    end
    if dirNode ~= nil and localToWorld ~= nil then
        local probes = {
            { 0, 0, 3 },
            { 0, 0, 6 },
            { 0, 0, 9 },
            { -2.5, 0, 5 },
            { 2.5, 0, 5 },
        }
        for _, p in ipairs(probes) do
            local okP, px, _, pz = pcall(localToWorld, dirNode, p[1], p[2], p[3])
            if okP and px ~= nil and pz ~= nil then
                if ADFieldJobService.isPointOnField(px, pz) and ADFieldJobService.isPointOwnedByFarm(px, pz, farmId) then
                    return true
                end
            end
        end
    end
    return false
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

-- Sample multiple points across the field (using real fieldDimensions + center) for reliable
-- crop/growth and soil-state detection even on irregular or L-shaped fields.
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
        totalSamples = 0,
        readyRatio = 0,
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
    if field.fieldDimensions ~= nil and getNumOfChildren ~= nil and getChildAt ~= nil and getWorldTranslation ~= nil then
        pcall(function()
            if getNumOfChildren(field.fieldDimensions) > 0 then
                local dimWidth = getChildAt(field.fieldDimensions, 0)
                if dimWidth ~= nil and getNumOfChildren(dimWidth) >= 2 then
                    local x0, _, z0 = getWorldTranslation(getChildAt(dimWidth, 0))
                    local x1, _, z1 = getWorldTranslation(dimWidth)
                    local x2, _, z2 = getWorldTranslation(getChildAt(dimWidth, 1))
                    if x0 ~= nil and x1 ~= nil and x2 ~= nil then
                        local wx, wz = x1 - x0, z1 - z0
                        local hx, hz = x2 - x0, z2 - z0
                        table.insert(points, { x0 + 0.5 * wx + 0.5 * hx, z0 + 0.5 * wz + 0.5 * hz })
                        table.insert(points, { x0 + 0.25 * wx + 0.25 * hx, z0 + 0.25 * wz + 0.25 * hz })
                        table.insert(points, { x0 + 0.75 * wx + 0.75 * hx, z0 + 0.75 * wz + 0.75 * hz })
                    end
                end
            end
        end)
    end

    info.totalSamples = #points
    local counts = {}
    local readyByFruit = {}
    local bestFruitKey = nil
    local bestCount = 0
    local maxGStateByFruit = {}
    local workedSamples = 0
    local groundSamples = 0
    local spraySum = 0
    local spraySamples = 0

    local function sampleSprayLevel(px, pz)
        if g_currentMission ~= nil and g_currentMission.fieldGroundSystem ~= nil and FieldDensityMap ~= nil
            and FieldDensityMap.SPRAY_LEVEL ~= nil and getDensityAtWorldPos ~= nil and bitAND ~= nil and bitShiftRight ~= nil
        then
            local fgs = g_currentMission.fieldGroundSystem
            local okD, mapId, firstCh, numCh = pcall(fgs.getDensityMapData, fgs, FieldDensityMap.SPRAY_LEVEL)
            if okD and mapId ~= nil and firstCh ~= nil and numCh ~= nil then
                local okB, bits = pcall(getDensityAtWorldPos, mapId, px, 0, pz)
                if okB and bits ~= nil then
                    return bitAND(bitShiftRight(bits, firstCh), (2 ^ numCh) - 1)
                end
            end
        end
        return nil
    end

    for _, pt in ipairs(points) do
        if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFruitTypeIndexAtWorldPos ~= nil then
            local ok, fruitIdx, gState = pcall(FSDensityMapUtil.getFruitTypeIndexAtWorldPos, pt[1], pt[2])
            if ok and fruitIdx ~= nil and gState ~= nil and FruitType ~= nil and fruitIdx ~= FruitType.UNKNOWN and gState > 0 then
                local desc = g_fruitTypeManager ~= nil and g_fruitTypeManager:getFruitTypeByIndex(fruitIdx) or nil
                local isStubbleOrWithered = false
                if desc ~= nil then
                    if desc.cutState ~= nil and gState == desc.cutState then
                        isStubbleOrWithered = true
                    elseif desc.witheredState ~= nil and gState == desc.witheredState then
                        isStubbleOrWithered = true
                    elseif desc.maxHarvestingGrowthState ~= nil and gState > desc.maxHarvestingGrowthState then
                        isStubbleOrWithered = true
                    end
                end
                if not isStubbleOrWithered then
                    info.sampleCount = info.sampleCount + 1
                    counts[fruitIdx] = (counts[fruitIdx] or 0) + 1
                    if gState > (maxGStateByFruit[fruitIdx] or 0) then
                        maxGStateByFruit[fruitIdx] = gState
                    end
                    if desc ~= nil then
                        local minH = desc.minHarvestingGrowthState or 99
                        local maxH = desc.maxHarvestingGrowthState or 99
                        if gState >= minH and gState <= maxH then
                            readyByFruit[fruitIdx] = (readyByFruit[fruitIdx] or 0) + 1
                        end
                    end
                    if counts[fruitIdx] > bestCount then
                        bestCount = counts[fruitIdx]
                        bestFruitKey = fruitIdx
                    end
                end
            end
        end
        local gVal = ADFieldJobService.getFieldGroundAtWorldPos(pt[1], pt[2])
        if gVal ~= nil and gVal > 0 then
            groundSamples = groundSamples + 1
            if isGroundWorked(gVal) then
                workedSamples = workedSamples + 1
            end
        end
        local sVal = sampleSprayLevel(pt[1], pt[2])
        if sVal ~= nil then
            spraySum = spraySum + sVal
            spraySamples = spraySamples + 1
        end
    end

    if spraySamples > 0 then
        info.sprayLevel = math.floor((spraySum / spraySamples) + 0.5)
        info.needsFertilizer = (info.sprayLevel < 2)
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
            info.readySamples = readyByFruit[bestFruitKey] or 0
            info.readyRatio = (info.totalSamples > 0) and (info.readySamples / info.totalSamples) or 0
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

-- Check whether a table (either boolean hash set [idx]=true or integer array {idx,...}) contains fruitIdx.
local function tableContainsFruit(tbl, targetFruitIdx)
    if tbl == nil or targetFruitIdx == nil then
        return false
    end
    if tbl[targetFruitIdx] == true then
        return true
    end
    for _, v in pairs(tbl) do
        if v == targetFruitIdx then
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

-- Official FS22 fruitType index lookup (FS22 FruitTypeManager exposes getFruitTypeByName, NOT getFruitTypeIndexByName).
function ADFieldJobService.getFruitTypeIndexByName(cropName)
    if cropName == nil or cropName == "" then
        return nil
    end
    local upper = string.upper(tostring(cropName))
    if g_fruitTypeManager ~= nil and g_fruitTypeManager.getFruitTypeByName ~= nil then
        local ok, desc = pcall(g_fruitTypeManager.getFruitTypeByName, g_fruitTypeManager, upper)
        if ok and desc ~= nil and desc.index ~= nil then
            return desc.index
        end
    end
    if FruitType ~= nil and FruitType[upper] ~= nil then
        return FruitType[upper]
    end
    return nil
end

function ADFieldJobService.collectVehicleAttachments(vehicle)
    local all = {}
    collectAttachments(vehicle, all, {})
    return all
end

local function getTargetFruitAndFill(cropName)
    local targetFillIdx = cropName ~= nil and ADUtils.getFillTypeIndexByName(cropName) or nil
    local targetFruitIdx = ADFieldJobService.getFruitTypeIndexByName(cropName)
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

local function objectAllowsAnyFillType(obj, fillNames)
    if obj == nil or obj.getFillUnits == nil or obj.getFillUnitAllowsFillType == nil then
        return false
    end
    local okU, units = pcall(obj.getFillUnits, obj)
    if not okU or units == nil or #units == 0 then
        return true -- minimal mock without fillUnits
    end
    for _, name in ipairs(fillNames) do
        local ftIdx = ADUtils.getFillTypeIndexByName(name)
        if ftIdx ~= nil then
            for unitIdx, _ in ipairs(units) do
                local okA, allowed = pcall(obj.getFillUnitAllowsFillType, obj, unitIdx, ftIdx)
                if okA and allowed then
                    return true
                end
            end
        end
    end
    return false
end

local FERT_FILL_NAMES = { "FERTILIZER", "LIQUIDFERTILIZER", "LIQUIDMANURE", "DIGESTATE", "MANURE" }

local function objectMatchesImplementRole(obj, role, cropName)
    local targetFruitIdx, targetFillIdx = getTargetFruitAndFill(cropName)
    if role == "SOIL_PREP" then
        return hasSpec(obj, "plow") or hasSpec(obj, "cultivator") or hasSpec(obj, "subsoiler")
    elseif role == "PLANT" then
        return hasSpec(obj, "sowingMachine") and ADFieldJobService.sowerSupportsFruit(obj, targetFruitIdx)
    elseif role == "FERTILIZE" then
        if hasSpec(obj, "sowingMachine") then
            return false
        end
        return (hasSpec(obj, "sprayer") or hasSpec(obj, "manureBarrel"))
            and objectAllowsAnyFillType(obj, FERT_FILL_NAMES)
    elseif role == "LIME" then
        return hasSpec(obj, "sprayer") and objectAllowsAnyFillType(obj, { "LIME" })
    elseif role == "WEED" then
        return hasSpec(obj, "weeder")
            or (hasSpec(obj, "sprayer") and not hasSpec(obj, "sowingMachine") and objectAllowsAnyFillType(obj, { "HERBICIDE" }))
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
    local hasLime = false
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
        if (hasSpec(obj, "sprayer") or hasSpec(obj, "manureBarrel")) and not hasSpec(obj, "sowingMachine") then
            if objectAllowsAnyFillType(obj, FERT_FILL_NAMES) then
                hasSprayer = true
            end
        end
        if hasSpec(obj, "sprayer") and objectAllowsAnyFillType(obj, { "LIME" }) then
            hasLime = true
        end
        if hasSpec(obj, "weeder")
            or (hasSpec(obj, "sprayer") and not hasSpec(obj, "sowingMachine") and objectAllowsAnyFillType(obj, { "HERBICIDE" }))
        then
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
    elseif role == "LIME" then
        return hasLime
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
        local occupied = (vJoint.jointIndex ~= nil and vJoint.jointIndex ~= 0)
        if not occupied and attacherVehicle.getImplementByJointDescIndex ~= nil then
            local okImpl, existing = pcall(attacherVehicle.getImplementByJointDescIndex, attacherVehicle, vIdx)
            if okImpl and existing ~= nil then
                occupied = true
            end
        end
        if not occupied then
            for iIdx, iJoint in pairs(iJoints) do
                if vJoint.jointType ~= nil and iJoint.jointType ~= nil and vJoint.jointType == iJoint.jointType then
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
    local attached = isObjectAttached(attachable)
    if attached and attacherVehicle.updateAIFieldWorkerImplementData ~= nil then
        pcall(attacherVehicle.updateAIFieldWorkerImplementData, attacherVehicle)
    end
    return attached, attached and nil or "attach_failed"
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
            local busyByAI = (v.getIsAIActive ~= nil and v:getIsAIActive())
                or (ADFieldPilot ~= nil and ADFieldPilot.isVehicleActive(vid))
                or false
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
                    and not (ADFieldPilot ~= nil and ADFieldPilot.isVehicleActive(vid))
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
-- Prioritizes dedicated sower/sprayer fillUnits (excluding grain trailers for field supplies).
-- Returns: implObject, unitIndex, matchedFillTypeName, fillTypeIndex, currentLevel, capacity
function ADFieldJobService.findFillableImplementAny(vehicle, fillTypeNames)
    if vehicle == nil or fillTypeNames == nil then
        return nil, nil, nil, nil, 0, 0
    end
    local all = {}
    collectAttachments(vehicle, all, {})

    local FIELD_SUPPLY_TYPES = {
        SEEDS = true, FERTILIZER = true, LIQUIDFERTILIZER = true,
        HERBICIDE = true, LIME = true, LIQUIDMANURE = true, DIGESTATE = true, MANURE = true,
    }

    local function tryPick(requireSpec, requireFree)
        for _, fillTypeName in ipairs(fillTypeNames) do
            local upperName = string.upper(fillTypeName or "")
            local isFieldSupply = (FIELD_SUPPLY_TYPES[upperName] == true)
            local fillTypeIdx = ADUtils.getFillTypeIndexByName(fillTypeName)
            if fillTypeIdx ~= nil then
                for _, obj in ipairs(all) do
                    local isExcludedTrailer = isFieldSupply and hasSpec(obj, "trailer") and not hasSpec(obj, "sowingMachine") and not hasSpec(obj, "sprayer")
                    local specOk = true
                    if requireSpec then
                        if upperName == "SEEDS" then
                            specOk = hasSpec(obj, "sowingMachine")
                        elseif isFieldSupply then
                            specOk = hasSpec(obj, "sprayer") or hasSpec(obj, "manureBarrel")
                        else
                            specOk = hasSpec(obj, "trailer")
                        end
                    end
                    if specOk and not isExcludedTrailer and obj.getFillUnits ~= nil and obj.getFillUnitAllowsFillType ~= nil and obj.addFillUnitFillLevel ~= nil then
                        local units = obj:getFillUnits()
                        if units ~= nil then
                            for unitIndex, _ in ipairs(units) do
                                local ok, allowed = pcall(obj.getFillUnitAllowsFillType, obj, unitIndex, fillTypeIdx)
                                if ok and allowed then
                                    local cap = obj:getFillUnitCapacity(unitIndex) or 0
                                    if cap > 0 then
                                        local cur = obj:getFillUnitFillLevel(unitIndex) or 0
                                        if not requireFree or (cap - cur) > 1 then
                                            return obj, unitIndex, fillTypeName, fillTypeIdx, cur, cap
                                        end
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

    -- Pass 1: dedicated sower/sprayer unit with free space
    local a, b, c, d, e, f = tryPick(true, true)
    if a ~= nil then return a, b, c, d, e, f end
    -- Pass 2: dedicated sower/sprayer unit (even if full, so caller knows tank is already full!)
    a, b, c, d, e, f = tryPick(true, false)
    if a ~= nil then return a, b, c, d, e, f end
    -- Pass 3: any non-trailer attachment with free space (e.g. front seed/fert tank)
    a, b, c, d, e, f = tryPick(false, true)
    if a ~= nil then return a, b, c, d, e, f end
    -- Pass 4: any non-trailer attachment
    return tryPick(false, false)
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
-- Supports direct-start (identical to pressing H) when already on/at the field edge,
-- and cycles through distinct reachable field-aligned entry points on retries.
function ADFieldJobService.startFieldWorkJob(vehicle, field, farmId, cropName, role, attemptIdx)
    if g_server == nil or vehicle == nil or field == nil then
        return nil, "invalid_args"
    end
    if g_currentMission == nil or g_currentMission.aiJobTypeManager == nil or g_currentMission.aiSystem == nil then
        return nil, "ai_system_unavailable"
    end

    if g_currentMission.aiSystem.getAILimitedReached ~= nil then
        local okLim, lim = pcall(g_currentMission.aiSystem.getAILimitedReached, g_currentMission.aiSystem)
        if okLim and lim == true then
            return nil, "ai_limit_reached"
        end
    end

    -- Refresh FS22's internal AI implement list (crucial right after attaching a header/sower)
    if vehicle.updateAIFieldWorkerImplementData ~= nil then
        pcall(vehicle.updateAIFieldWorkerImplementData, vehicle)
    end

    if vehicle.getCanStartAIVehicle ~= nil then
        local okCan, canStart = pcall(vehicle.getCanStartAIVehicle, vehicle)
        if okCan and canStart == false then
            return nil, "vehicle_cannot_start_ai"
        end
    end

    if vehicle.getCanStartFieldWork ~= nil then
        local okFW, canFW = pcall(vehicle.getCanStartFieldWork, vehicle)
        if okFW and canFW == false then
            return nil, "no_ai_implement"
        end
    end

    -- Select seed on sower if cropName requested and supported
    if cropName ~= nil then
        local fruitIdx = ADFieldJobService.getFruitTypeIndexByName(cropName)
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

    local tryIdx = attemptIdx or 0
    local alignedAtField = ADFieldJobService.isVehicleReadyForDirectFieldWork(vehicle, field, farmId)
    local candidates = ADFieldJobService.getFieldEntryCandidates(field, farmId, vehicle, role)
    local candOffset = (alignedAtField and tryIdx > 0) and (tryIdx - 1) or tryIdx
    local cand = candidates[(candOffset % math.max(1, #candidates)) + 1]
    local wx = cand ~= nil and cand.x or select(1, ADFieldJobService.getFieldCenter(field))
    local wz = cand ~= nil and cand.z or select(2, ADFieldJobService.getFieldCenter(field))
    local targetAngle = cand ~= nil and (cand.angle or 0) or 0

    -- Direct-start (identical to pressing H in FS22) when vehicle is already on or facing straight into the field.
    -- On retry #1 after a direct-start failure, fall back to driveToTask with candidates[1] (the best interior point).
    local useDirectStart = (tryIdx == 0 and alignedAtField)
        or (tryIdx >= 2 and not alignedAtField and cand ~= nil and (cand.dist or math.huge) <= 25)

    local configured, cfgErr = pcall(function()
        if job.applyCurrentState ~= nil then
            pcall(job.applyCurrentState, job, vehicle, g_currentMission, farmId, useDirectStart)
        end
        job.isDirectStart = useDirectStart
        if job.vehicleParameter ~= nil and job.vehicleParameter.setVehicle ~= nil then
            job.vehicleParameter:setVehicle(vehicle)
        end
        if not useDirectStart and job.positionAngleParameter ~= nil then
            if job.positionAngleParameter.setPosition ~= nil then
                job.positionAngleParameter:setPosition(wx, wz)
            end
            if job.positionAngleParameter.setAngle ~= nil then
                job.positionAngleParameter:setAngle(targetAngle)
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

    ADUtils.log("Started AIJobFieldWork (%s) veh=%s field=%d direct=%s pos=(%.1f,%.1f) ang=%.2f try=%d",
        tostring(role or "?"), ADFieldJobService.getVehicleDisplayName(vehicle), field.fieldId or 0,
        tostring(useDirectStart), wx or 0, wz or 0, targetAngle or 0, tryIdx)

    return job, nil
end

function ADFieldJobService.stopVehicleAI(vehicle)
    if g_server == nil or vehicle == nil then
        return
    end
    if ADFieldPilot ~= nil and vehicle.id ~= nil then
        ADFieldPilot.stopVehicle(vehicle.id)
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
        return false, 0, 0, 0
    end
    local info = ADFieldJobService.inspectField(field)
    if info.isReadyToHarvest then
        if expectedCrop == nil or info.cropName == nil or string.upper(info.cropName) == string.upper(expectedCrop) then
            return true, info.growthState, info.maxGrowthState, info.readyRatio or 0
        end
    end
    return false, info.growthState, info.maxGrowthState, 0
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
    local fruitIdx = ADFieldJobService.getFruitTypeIndexByName(cropName)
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
