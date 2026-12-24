-- =============================================================================
-- FS22_AutoDirector - FieldPilotService.lua (v1.8)
-- Structurally solid, mod-owned realistic NPC Pilot Engine for FS22:
--   1. Critically Damped Stanley Heading Controller: uses the exact same
--      steerNode for position & heading, combines cross-track error (e) with
--      heading-error damping (-psi), gentler gain for rear-steer combines, and
--      fixed 10m synthetic point for AIVehicleUtil.driveToPoint (ZERO "minhoca").
--   2. 2-Stage Corner & Headland Alignment: APPROACH (14m back) -> PREPARE
--      (wait until Foldable:getIsUnfolded() + re-measure unfolded working width)
--      -> ALIGN (straight Stanley runway into field border) -> ROW (edge-to-edge).
--   3. 100% Edge-to-Edge Coverage: 1.0m density sampling + binary refinement,
--      math.ceil row spacing, and longitudinal implement offset (workZ) so rear
--      sowers/cultivators and front combine headers cover 100% of every row.
--   4. Verified FS22 Implement Control: proper setLoweredAll(lowered, nil),
--      Attachable:setLowered(lowered), Foldable foldMiddleAnimTime, lower-first
--      then turn-on, and setSeedIndex fallback so sowers actually plant!
-- =============================================================================

ADFieldPilot = {
    jobs = {}, -- [vehicleId] = pilotJob
    MODE = {
        GOTO = 1,
        FIELDWORK = 2,
    },
    STATUS = {
        RUNNING = "RUNNING",
        FINISHED = "FINISHED",
        STOPPED_BY_USER = "STOPPED_BY_USER",
        BLOCKED = "BLOCKED",
        VEHICLE_MISSING = "VEHICLE_MISSING",
    },
}

local function safeCall(obj, fnName, ...)
    if obj ~= nil and obj[fnName] ~= nil then
        return pcall(obj[fnName], obj, ...)
    end
    return false, nil
end

local function hasSpec(obj, specName)
    return obj ~= nil and obj["spec_" .. specName] ~= nil
end

local function getSteerNode(vehicle)
    if vehicle == nil then
        return nil
    end
    if vehicle.getAISteeringNode ~= nil then
        local okN, n = pcall(vehicle.getAISteeringNode, vehicle)
        if okN and n ~= nil then
            return n
        end
    end
    return vehicle.rootNode
end

local function getNodePosAndForward(node)
    local x, z = 0, 0
    local fwdX, fwdZ = 0, 1
    if node == nil then
        return x, z, fwdX, fwdZ
    end
    if getWorldTranslation ~= nil then
        local ok, wx, _, wz = pcall(getWorldTranslation, node)
        if ok and wx ~= nil and wz ~= nil then
            x, z = wx, wz
        end
    end
    if localDirectionToWorld ~= nil then
        local okD, dx, _, dz = pcall(localDirectionToWorld, node, 0, 0, 1)
        if okD and dx ~= nil and dz ~= nil then
            local len = math.sqrt(dx * dx + dz * dz)
            if len > 0.001 then
                fwdX, fwdZ = dx / len, dz / len
            end
        end
    end
    return x, z, fwdX, fwdZ
end

-- Place a visible FS22 NPC helper inside the vehicle cab and start the engine.
local function activateVehicleNPC(vehicle)
    local helper = nil
    if g_helperManager ~= nil then
        if g_helperManager.getRandomHelper ~= nil then
            local ok, h = pcall(g_helperManager.getRandomHelper, g_helperManager)
            if ok and h ~= nil then
                helper = h
            end
        end
        if helper == nil and g_helperManager.getHelperByIndex ~= nil then
            local ok, h = pcall(g_helperManager.getHelperByIndex, g_helperManager, 1)
            if ok and h ~= nil then
                helper = h
            end
        end
        if helper ~= nil and g_helperManager.useHelper ~= nil then
            pcall(g_helperManager.useHelper, g_helperManager, helper)
        end
    end

    if vehicle.setRandomVehicleCharacter ~= nil then
        pcall(vehicle.setRandomVehicleCharacter, vehicle, helper)
    end
    if vehicle.getIsMotorStarted ~= nil and vehicle.startMotor ~= nil then
        local okM, started = pcall(vehicle.getIsMotorStarted, vehicle)
        if not okM or not started then
            pcall(vehicle.startMotor, vehicle, false)
        end
    end
    safeCall(vehicle, "raiseActive")
    return helper
end

local function releaseVehicleNPC(vehicle, helper)
    if vehicle ~= nil then
        if Drivable ~= nil and Drivable.CRUISECONTROL_STATE_OFF ~= nil then
            safeCall(vehicle, "setCruiseControlState", Drivable.CRUISECONTROL_STATE_OFF, true)
        end
        safeCall(vehicle, "brake", 1)
        safeCall(vehicle, "stopVehicle")
        if vehicle.restoreVehicleCharacter ~= nil then
            pcall(vehicle.restoreVehicleCharacter, vehicle)
        end
        local entered = false
        if vehicle.getIsEntered ~= nil then
            local okE, e = pcall(vehicle.getIsEntered, vehicle)
            entered = (okE and e == true)
        end
        if not entered and vehicle.stopMotor ~= nil then
            pcall(vehicle.stopMotor, vehicle, false)
        end
    end
    if helper ~= nil and g_helperManager ~= nil and g_helperManager.releaseHelper ~= nil then
        pcall(g_helperManager.releaseHelper, g_helperManager, helper)
    end
end

-- Check if all foldable attachments on `vehicle` are unfolded and ready to work.
local function areAllImplementsUnfolded(vehicle)
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if hasSpec(obj, "foldable") then
            if obj.getIsUnfolded ~= nil then
                local ok, unfolded = pcall(obj.getIsUnfolded, obj)
                if ok and unfolded == false then
                    return false
                end
            elseif obj.getCanBeTurnedOn ~= nil and hasSpec(obj, "turnOnVehicle") then
                local ok, canTurn = pcall(obj.getCanBeTurnedOn, obj)
                if ok and canTurn == false then
                    return false
                end
            end
        end
    end
    return true
end

-- Fold / unfold all foldable implements on `vehicle` (respecting startMoveDirection & foldMiddleAnimTime).
local function setImplementsFolded(vehicle, folded)
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if hasSpec(obj, "foldable") and obj.setFoldState ~= nil then
            local spec = obj.spec_foldable
            local workDir = -1
            if spec ~= nil and spec.turnOnFoldDirection ~= nil and spec.turnOnFoldDirection ~= 0 then
                workDir = spec.turnOnFoldDirection
            elseif spec ~= nil and spec.startMoveDirection ~= nil and spec.startMoveDirection ~= 0 then
                workDir = -spec.startMoveDirection
            end
            local dir = folded and (-workDir) or workDir
            local moveToMiddle = (not folded) and (spec ~= nil and spec.foldMiddleAnimTime ~= nil)
            pcall(obj.setFoldState, obj, dir, moveToMiddle, false)
        end
    end
end

-- Turn on / off all working implements (combine, cutter, sower, sprayer, cultivator, etc.).
local function setImplementsTurnedOn(vehicle, turnedOn, onlySprayers)
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if hasSpec(obj, "turnOnVehicle") and obj.setIsTurnedOn ~= nil then
            local isSprayer = hasSpec(obj, "sprayer") or hasSpec(obj, "manureBarrel")
            local shouldToggle = isSprayer
                or (not onlySprayers and (
                    hasSpec(obj, "combine")
                    or hasSpec(obj, "cutter")
                    or hasSpec(obj, "sowingMachine")
                    or hasSpec(obj, "weeder")
                    or hasSpec(obj, "cultivator")
                    or hasSpec(obj, "plow")
                    or hasSpec(obj, "subsoiler")
                    or hasSpec(obj, "mulcher")
                    or hasSpec(obj, "roller")
                ))
            if shouldToggle then
                local currentlyOn = false
                if obj.getIsTurnedOn ~= nil then
                    local okOn, isOn = pcall(obj.getIsTurnedOn, obj)
                    if okOn and isOn == true then
                        currentlyOn = true
                    end
                end
                if turnedOn and not currentlyOn then
                    local canOn = true
                    if obj.getCanBeTurnedOn ~= nil then
                        local okCan, c = pcall(obj.getCanBeTurnedOn, obj)
                        if okCan and c == false then
                            canOn = false
                        end
                    end
                    if canOn then
                        pcall(obj.setIsTurnedOn, obj, true, false)
                    end
                elseif not turnedOn and currentlyOn then
                    pcall(obj.setIsTurnedOn, obj, false, false)
                end
            end
        end
    end
end

-- Lower / raise all attached & trailed implements cleanly.
-- Uses nil as 2nd arg of setLoweredAll (NOT false!) AND calls Attachable:setLowered directly
-- so wheel-lowered trailed sowers, planters, cultivators, and plows actually lower!
local function setImplementsLowered(vehicle, lowered, fireLineEvent)
    if vehicle == nil then
        return
    end
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)

    -- 1. Lower/raise via attacher joints on every vehicle in the chain
    for _, obj in ipairs(all) do
        if obj.setLoweredAll ~= nil then
            pcall(obj.setLoweredAll, obj, lowered, nil)
        end
        if obj.getAttachedImplements ~= nil and obj.setJointMoveDown ~= nil then
            local ok, impls = pcall(obj.getAttachedImplements, obj)
            if ok and impls ~= nil then
                for _, entry in pairs(impls) do
                    if entry.jointDescIndex ~= nil then
                        pcall(obj.setJointMoveDown, obj, entry.jointDescIndex, lowered, false)
                    end
                end
            end
        end
        -- 2. Direct Attachable:setLowered(lowered) for trailed/wheel-lowered implements!
        if obj ~= vehicle and obj.setLowered ~= nil then
            local allows = true
            if obj.getAllowsLowering ~= nil then
                local okA, a = pcall(obj.getAllowsLowering, obj)
                if okA and a == false then
                    allows = false
                end
            end
            if allows then
                pcall(obj.setLowered, obj, lowered)
            end
        end
    end

    -- 3. Fire official FS22 AI implement line events ONCE per transition
    if fireLineEvent then
        local seen = {}
        if vehicle.getAttachedAIImplements ~= nil then
            local okAI, aiImpls = pcall(vehicle.getAttachedAIImplements, vehicle)
            if okAI and aiImpls ~= nil then
                for _, impl in pairs(aiImpls) do
                    if impl.object ~= nil and not seen[impl.object] then
                        seen[impl.object] = true
                        if lowered then
                            safeCall(impl.object, "aiImplementStartLine")
                        else
                            safeCall(impl.object, "aiImplementEndLine")
                        end
                    end
                end
            end
        end
        for _, obj in ipairs(all) do
            if obj ~= vehicle and not seen[obj] then
                seen[obj] = true
                if lowered then
                    safeCall(obj, "aiImplementStartLine")
                else
                    safeCall(obj, "aiImplementEndLine")
                end
            end
        end
        if Vehicle ~= nil and vehicle.raiseStateChange ~= nil then
            if lowered and Vehicle.STATE_CHANGE_AI_START_LINE ~= nil then
                pcall(vehicle.raiseStateChange, vehicle, Vehicle.STATE_CHANGE_AI_START_LINE)
            elseif not lowered and Vehicle.STATE_CHANGE_AI_END_LINE ~= nil then
                pcall(vehicle.raiseStateChange, vehicle, Vehicle.STATE_CHANGE_AI_END_LINE)
            end
        end
    end
end

-- Ensure all working implements stay unfolded, lowered FIRST, and turned on during WORK rows.
local function ensureImplementsWorking(vehicle)
    if not areAllImplementsUnfolded(vehicle) then
        setImplementsFolded(vehicle, false)
    end
    local needsLower = false
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if obj.getIsLowered ~= nil then
            local allows = true
            if obj.getAllowsLowering ~= nil then
                local okA, a = pcall(obj.getAllowsLowering, obj)
                if okA and a == false then
                    allows = false
                end
            end
            if allows then
                local okL, isLow = pcall(obj.getIsLowered, obj, true)
                if okL and isLow == false then
                    needsLower = true
                    break
                end
            end
        end
    end
    if needsLower then
        setImplementsLowered(vehicle, true, false)
    end
    setImplementsTurnedOn(vehicle, true, false)
end

-- Measure real working width AND longitudinal workZ offset (in steerNode frame)
-- of attached implements from FS22 AI markers (or workAreas fallback).
function ADFieldPilot.detectWorkingMetrics(vehicle)
    local bestWidth = 0
    local workZ = 0
    local steerNode = getSteerNode(vehicle)
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)

    -- Prefer official getAIMarkers() first (exact working width)
    for _, obj in ipairs(all) do
        if obj.getAIMarkers ~= nil and getWorldTranslation ~= nil then
            local ok, leftMarker, rightMarker = pcall(obj.getAIMarkers, obj)
            if ok and leftMarker ~= nil and rightMarker ~= nil then
                local okL, lx, ly, lz = pcall(getWorldTranslation, leftMarker)
                local okR, rx, ry, rz = pcall(getWorldTranslation, rightMarker)
                if okL and okR and lx ~= nil and rx ~= nil then
                    local w = ADFieldJobService.getDistance2D(lx, lz, rx, rz)
                    if w > bestWidth then
                        bestWidth = w
                        if steerNode ~= nil and worldToLocal ~= nil then
                            local okM, _, _, mz = pcall(worldToLocal, steerNode, (lx + rx) * 0.5, ((ly or 0) + (ry or 0)) * 0.5, (lz + rz) * 0.5)
                            if okM and mz ~= nil then
                                workZ = ADUtils.clamp(mz, -6.0, 6.0)
                            end
                        end
                    end
                end
            end
        end
    end

    -- Only fall back to spec_workArea if no AI markers were found
    if bestWidth < 1.5 then
        for _, obj in ipairs(all) do
            if obj.spec_workArea ~= nil and obj.spec_workArea.workAreas ~= nil and getWorldTranslation ~= nil then
                for _, wa in ipairs(obj.spec_workArea.workAreas) do
                    if wa.start ~= nil and wa.width ~= nil and (WorkAreaType == nil or wa.type ~= WorkAreaType.AUXILIARY) then
                        local okS, sx, sy, sz = pcall(getWorldTranslation, wa.start)
                        local okW, wx, wy, wz = pcall(getWorldTranslation, wa.width)
                        if okS and okW and sx ~= nil and wx ~= nil then
                            local w = ADFieldJobService.getDistance2D(sx, sz, wx, wz)
                            if w > bestWidth then
                                bestWidth = w
                                if steerNode ~= nil and worldToLocal ~= nil then
                                    local okM, _, _, mz = pcall(worldToLocal, steerNode, (sx + wx) * 0.5, ((sy or 0) + (wy or 0)) * 0.5, (sz + wz) * 0.5)
                                    if okM and mz ~= nil then
                                        workZ = ADUtils.clamp(mz, -6.0, 6.0)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    if bestWidth < 2.2 then
        return 4.5, workZ
    end
    -- 6% overlap so adjacent rows never leave missed strips
    return ADUtils.clamp(bestWidth * 0.94, 2.2, 18.0), workZ
end

function ADFieldPilot.detectWorkingWidth(vehicle)
    local w = ADFieldPilot.detectWorkingMetrics(vehicle)
    return w
end

-- Check if world position (x, z) is on a real FS22 field (using all FS22 density fallbacks).
local function isPointOnField(x, z)
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getIsFieldAtWorldPos ~= nil then
        local ok, res = pcall(FSDensityMapUtil.getIsFieldAtWorldPos, x, z)
        if ok then
            return res == true
        end
    end
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldDataAtWorldPosition ~= nil then
        local ok, isOn = pcall(FSDensityMapUtil.getFieldDataAtWorldPosition, x, 0, z)
        if ok then
            return isOn == true
        end
    end
    return nil
end

-- Generate a unified, field-aligned course with 2-stage corner alignment (APPROACH -> ALIGN),
-- exact straight edge-to-edge ROW segments (with 1m + binary-refined boundaries & workZ
-- implement offset), and wide rounded headland U-turns ending in straight ALIGN runways.
function ADFieldPilot.generateFieldWaypoints(field, vehicle, workingWidth, workZOffset)
    local width = ADUtils.clamp(workingWidth or 4.5, 2.2, 18.0)
    local workZ = workZOffset or 0
    local steerNode = getSteerNode(vehicle)
    local vx, vz = getNodePosAndForward(steerNode)
    local corners = {}
    local bestArea = 0
    local domRowX, domRowZ = 1, 0

    -- 1. Scan ALL fieldDimensions parallelograms to collect true corners & dominant axis
    if field ~= nil and field.fieldDimensions ~= nil and getNumOfChildren ~= nil and getChildAt ~= nil and getWorldTranslation ~= nil then
        pcall(function()
            local numDims = getNumOfChildren(field.fieldDimensions) or 0
            for i = 0, numDims - 1 do
                local dimWidth = getChildAt(field.fieldDimensions, i)
                if dimWidth ~= nil and getNumOfChildren(dimWidth) >= 2 then
                    local dimStart = getChildAt(dimWidth, 0)
                    local dimHeight = getChildAt(dimWidth, 1)
                    local x0, _, z0 = getWorldTranslation(dimStart)
                    local x1, _, z1 = getWorldTranslation(dimWidth)
                    local x2, _, z2 = getWorldTranslation(dimHeight)
                    if x0 ~= nil and x1 ~= nil and x2 ~= nil then
                        local ux, uz = x1 - x0, z1 - z0
                        local hx, hz = x2 - x0, z2 - z0
                        local uLen = math.sqrt(ux * ux + uz * uz)
                        local hLen = math.sqrt(hx * hx + hz * hz)
                        local area = math.abs(ux * hz - uz * hx)
                        table.insert(corners, { x = x0, z = z0 })
                        table.insert(corners, { x = x1, z = z1 })
                        table.insert(corners, { x = x2, z = z2 })
                        table.insert(corners, { x = x1 + hx, z = z1 + hz })
                        if area > bestArea and uLen >= 4 and hLen >= 4 then
                            bestArea = area
                            if uLen >= hLen then
                                domRowX, domRowZ = ux / uLen, uz / uLen
                            else
                                domRowX, domRowZ = hx / hLen, hz / hLen
                            end
                        end
                    end
                end
            end
        end)
    end

    if #corners < 3 then
        local cx, cz = ADFieldJobService.getFieldCenter(field)
        local side = math.max(24, math.sqrt((field ~= nil and field.fieldArea or 1.0) * 10000))
        local half = side * 0.5
        corners = {
            { x = cx - half, z = cz - half },
            { x = cx + half, z = cz - half },
            { x = cx - half, z = cz + half },
            { x = cx + half, z = cz + half },
        }
        domRowX, domRowZ = 1, 0
    end

    -- Orthonormal field frame
    local rowDirX, rowDirZ = domRowX, domRowZ
    local stepDirX, stepDirZ = -domRowZ, domRowX

    -- 2. Project all corners into (u, v) = (rowAxis, stepAxis)
    local minU, maxU = math.huge, -math.huge
    local minV, maxV = math.huge, -math.huge
    for _, c in ipairs(corners) do
        local u = c.x * rowDirX + c.z * rowDirZ
        local v = c.x * stepDirX + c.z * stepDirZ
        if u < minU then minU = u end
        if u > maxU then maxU = u end
        if v < minV then minV = v end
        if v > maxV then maxV = v end
    end

    local totalU = maxU - minU
    local totalV = maxV - minV
    if totalU < 6 or totalV < 4 then
        return {}
    end

    local function uvToWorld(u, v)
        return u * rowDirX + v * stepDirX, u * rowDirZ + v * stepDirZ
    end

    -- 3. Choose starting corner closest to the vehicle
    local startNearMaxV = false
    local reverseFirstRow = false
    if vx ~= nil and vz ~= nil then
        local vehU = vx * rowDirX + vz * rowDirZ
        local vehV = vx * stepDirX + vz * stepDirZ
        local midU = (minU + maxU) * 0.5
        local midV = (minV + maxV) * 0.5
        startNearMaxV = (vehV > midV)
        reverseFirstRow = (vehU > midU)
    end

    local probeX, probeZ = uvToWorld((minU + maxU) * 0.5, (minV + maxV) * 0.5)
    local hasDensityCheck = (isPointOnField(probeX, probeZ) ~= nil)

    -- 4. Build guaranteed-overlap rows using math.ceil (NEVER leaves strips between passes!)
    local insetV = math.min(width * 0.44, totalV * 0.25)
    local spanV = math.max(0.1, (maxV - insetV) - (minV + insetV))
    local numRows = math.max(1, math.ceil(spanV / width) + 1)
    local actualStep = (numRows > 1) and (spanV / (numRows - 1)) or 0

    local function refineBoundary(uOut, uIn, v)
        local lo, hi = uOut, uIn
        for _ = 1, 3 do
            local mid = (lo + hi) * 0.5
            local wx, wz = uvToWorld(mid, v)
            if isPointOnField(wx, wz) == true then
                hi = mid
            else
                lo = mid
            end
        end
        return hi
    end

    local rows = {}
    for rowIdx = 0, numRows - 1 do
        local v = startNearMaxV and ((maxV - insetV) - rowIdx * actualStep) or ((minV + insetV) + rowIdx * actualStep)
        local uStart, uEnd = minU, maxU

        if hasDensityCheck then
            local firstOn, lastOn = nil, nil
            local sampleStep = 1.0
            local u = minU - 2.0
            while u <= maxU + 2.0 do
                local wx, wz = uvToWorld(u, v)
                if isPointOnField(wx, wz) == true then
                    if firstOn == nil then firstOn = u end
                    lastOn = u
                end
                u = u + sampleStep
            end
            if firstOn ~= nil and lastOn ~= nil and (lastOn - firstOn) >= 6.0 then
                uStart = refineBoundary(firstOn - sampleStep, firstOn, v)
                uEnd = refineBoundary(lastOn + sampleStep, lastOn, v)
            else
                uStart = nil
            end
        end

        if uStart ~= nil and uEnd ~= nil and uEnd > uStart + 4.0 then
            table.insert(rows, { v = v, uStart = uStart, uEnd = uEnd })
        end
    end

    if #rows == 0 then
        for rowIdx = 0, numRows - 1 do
            local v = startNearMaxV and ((maxV - insetV) - rowIdx * actualStep) or ((minV + insetV) + rowIdx * actualStep)
            table.insert(rows, { v = v, uStart = minU, uEnd = maxU })
        end
    end

    -- 5. Assemble structured course:
    --    Row 1: APPROACH (14m back) -> ALIGN (straight Stanley runway) -> ROW (edge-to-edge!)
    --    Row 2..N: wide TURN arc -> ALIGN (straight Stanley runway) -> ROW (edge-to-edge!)
    local waypoints = {}
    local turnOut = math.max(11.5, width * 1.35)

    for i, r in ipairs(rows) do
        local forward = ((i % 2) == 1)
        if reverseFirstRow then
            forward = not forward
        end

        local uA = forward and r.uStart or r.uEnd
        local uB = forward and r.uEnd or r.uStart
        local dirSign = forward and 1 or -1

        -- Compensate for implement longitudinal offset (workZ > 0 front header, workZ < 0 rear sower)
        local rowStartU = uA - dirSign * (workZ + 0.5)
        local rowEndU = uB - dirSign * (workZ - 0.5)
        local sx, sz = uvToWorld(rowStartU, r.v)
        local ex, ez = uvToWorld(rowEndU, r.v)
        local dx, dz = ex - sx, ez - sz
        local rowLen = math.sqrt(dx * dx + dz * dz)

        if rowLen >= 4.0 then
            local rDirX, rDirZ = dx / rowLen, dz / rowLen

            if i == 1 then
                -- Stage 1: Approach staging point 13m before Row 1 start (on Row 1's exact line!)
                local stageU = rowStartU - dirSign * 13.0
                local stX, stZ = uvToWorld(stageU, r.v)
                table.insert(waypoints, {
                    kind = "APPROACH",
                    x = stX,
                    z = stZ,
                    isWork = false,
                    isTurn = false,
                })
                -- Stage 2: Straight Stanley alignment runway right up to field border before lowering!
                table.insert(waypoints, {
                    kind = "ALIGN",
                    x = sx,
                    z = sz,
                    startX = stX,
                    startZ = stZ,
                    endX = sx,
                    endZ = sz,
                    dirX = rDirX,
                    dirZ = rDirZ,
                    len = 13.0,
                    isWork = false,
                    isTurn = false,
                })
            else
                -- Wide headland U-turn arc + straight 8m ALIGN lead-in before lowering for next row
                local prevR = rows[i - 1]
                local prevDirSign = -dirSign
                local prevEndU = (prevDirSign > 0) and prevR.uEnd or prevR.uStart
                local uPeak = (prevDirSign > 0)
                    and (math.max(prevEndU, uA) + turnOut)
                    or (math.min(prevEndU, uA) - turnOut)
                local vMid = (prevR.v + r.v) * 0.5
                local v1 = prevR.v + (r.v - prevR.v) * 0.25
                local v2 = prevR.v + (r.v - prevR.v) * 0.75
                local leadInU = rowStartU - dirSign * 8.0
                local liX, liZ = uvToWorld(leadInU, r.v)

                local turnPts = {
                    { prevEndU + prevDirSign * (turnOut * 0.65), v1 },
                    { uPeak, vMid },
                    { leadInU - dirSign * (turnOut * 0.35), v2 },
                    { leadInU, r.v },
                }
                for _, tp in ipairs(turnPts) do
                    local tx, tz = uvToWorld(tp[1], tp[2])
                    table.insert(waypoints, {
                        kind = "TURN",
                        x = tx,
                        z = tz,
                        isWork = false,
                        isTurn = true,
                    })
                end
                table.insert(waypoints, {
                    kind = "ALIGN",
                    x = sx,
                    z = sz,
                    startX = liX,
                    startZ = liZ,
                    endX = sx,
                    endZ = sz,
                    dirX = rDirX,
                    dirZ = rDirZ,
                    len = 8.0,
                    isWork = false,
                    isTurn = true,
                })
            end

            -- Exact straight edge-to-edge work row!
            table.insert(waypoints, {
                kind = "ROW",
                x = ex,
                z = ez,
                startX = sx,
                startZ = sz,
                endX = ex,
                endZ = ez,
                dirX = rDirX,
                dirZ = rDirZ,
                len = rowLen,
                isWork = true,
                isTurn = false,
            })
        end
    end

    return waypoints
end

-- Check whether a vehicle is currently being driven by ADFieldPilot.
function ADFieldPilot.isVehicleActive(vehicleId)
    local job = vehicleId ~= nil and ADFieldPilot.jobs[vehicleId] or nil
    return job ~= nil and job.status == ADFieldPilot.STATUS.RUNNING
end

function ADFieldPilot.getJob(vehicleId)
    return vehicleId ~= nil and ADFieldPilot.jobs[vehicleId] or nil
end

function ADFieldPilot.stopVehicle(vehicleId)
    local job = vehicleId ~= nil and ADFieldPilot.jobs[vehicleId] or nil
    if job == nil then
        return
    end
    local vehicle = ADFieldJobService.getVehicleById(vehicleId)
    if vehicle ~= nil then
        if job.mode == ADFieldPilot.MODE.FIELDWORK then
            setImplementsLowered(vehicle, false, true)
            setImplementsTurnedOn(vehicle, false, false)
            setImplementsFolded(vehicle, true)
            safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
        end
        releaseVehicleNPC(vehicle, job.helper)
    end
    ADFieldPilot.jobs[vehicleId] = nil
end

function ADFieldPilot.clearAll()
    for vid, _ in pairs(ADFieldPilot.jobs) do
        ADFieldPilot.stopVehicle(vid)
    end
    ADFieldPilot.jobs = {}
end

-- Select requested seed on attached sowing machines (with setSeedIndex fallback!).
local function configureSowerSeed(vehicle, cropName)
    if cropName == nil then
        return
    end
    local fruitIdx = ADFieldJobService.getFruitTypeIndexByName(cropName)
    if fruitIdx == nil then
        return
    end
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if hasSpec(obj, "sowingMachine") and ADFieldJobService.sowerSupportsFruit(obj, fruitIdx) then
            if obj.setSeedFruitType ~= nil then
                pcall(obj.setSeedFruitType, obj, fruitIdx, false)
            end
            local spec = obj.spec_sowingMachine
            if spec ~= nil and spec.seeds ~= nil and obj.setSeedIndex ~= nil then
                local curFruit = spec.currentSeed ~= nil and spec.seeds[spec.currentSeed] or nil
                if curFruit ~= fruitIdx then
                    for idx, fId in ipairs(spec.seeds) do
                        if fId == fruitIdx then
                            pcall(obj.setSeedIndex, obj, idx, false)
                            break
                        end
                    end
                end
            end
        end
    end
end

-- Start a mod-owned GoTo pilot (physically drives NPC + vehicle smoothly to tx, tz).
function ADFieldPilot.startGoTo(orderId, vehicle, tx, tz, stopRadius, maxSpeedKmh)
    if g_server == nil or vehicle == nil or tx == nil or tz == nil then
        return nil, "invalid_args"
    end
    local vid = vehicle.id or 0
    if vid <= 0 then
        return nil, "invalid_vehicle"
    end
    ADFieldPilot.stopVehicle(vid)
    ADFieldJobService.stopVehicleAI(vehicle)

    local helper = activateVehicleNPC(vehicle)
    local job = {
        orderId = orderId or 0,
        vehicleId = vid,
        mode = ADFieldPilot.MODE.GOTO,
        status = ADFieldPilot.STATUS.RUNNING,
        helper = helper,
        waypoints = { { kind = "GOTO", x = tx, z = tz, isWork = false, isTurn = false } },
        wpIndex = 1,
        stopRadius = stopRadius or 8.0,
        maxSpeedKmh = maxSpeedKmh or 22.0,
        phase = "DRIVE",
        phaseTimerMs = 0,
        verifyTimerMs = 0,
        stuckTimerMs = 0,
        reverseTimerMs = 0,
        recoverCount = 0,
        implementsActive = false,
        progress = 0,
        reason = "",
    }
    ADFieldPilot.jobs[vid] = job
    ADUtils.log("ADFieldPilot GOTO started: order=#%d veh=%s -> (%.1f, %.1f)",
        job.orderId, ADFieldJobService.getVehicleDisplayName(vehicle), tx, tz)
    return job, nil
end

-- Start a mod-owned FieldWork pilot (aligns at corner, unfolds, lowers, activates, and cuts straight rows).
function ADFieldPilot.startFieldWork(orderId, vehicle, field, role, cropName, farmId)
    if g_server == nil or vehicle == nil or field == nil then
        return nil, "invalid_args"
    end
    local vid = vehicle.id or 0
    if vid <= 0 then
        return nil, "invalid_vehicle"
    end
    ADFieldPilot.stopVehicle(vid)
    ADFieldJobService.stopVehicleAI(vehicle)

    configureSowerSeed(vehicle, cropName)

    if vehicle.updateAIFieldWorkerImplementData ~= nil then
        pcall(vehicle.updateAIFieldWorkerImplementData, vehicle)
    end

    local workWidth, workZ = ADFieldPilot.detectWorkingMetrics(vehicle)
    local usingSavedRoute = false
    local customParkPt = nil
    local waypoints = nil

    if ADRouteSystem ~= nil and ADRouteSystem.getRoute ~= nil then
        local saved = ADRouteSystem.getRoute(farmId or 1, field.fieldId or 0)
        if saved ~= nil then
            waypoints = ADRouteSystem.buildPilotWaypoints(saved)
            if waypoints ~= nil and #waypoints > 0 then
                usingSavedRoute = true
                customParkPt = saved.parkPt
                workWidth = saved.workingWidth or workWidth
            end
        end
    end

    if waypoints == nil or #waypoints == 0 then
        waypoints = ADFieldPilot.generateFieldWaypoints(field, vehicle, workWidth, workZ)
    end
    if #waypoints == 0 then
        return nil, "no_field_waypoints"
    end

    local helper = activateVehicleNPC(vehicle)
    local job = {
        orderId = orderId or 0,
        vehicleId = vid,
        farmId = farmId or 1,
        fieldId = field.fieldId or 0,
        role = role or "WORK",
        cropName = cropName,
        mode = ADFieldPilot.MODE.FIELDWORK,
        status = ADFieldPilot.STATUS.RUNNING,
        helper = helper,
        waypoints = waypoints,
        wpIndex = 1,
        workingWidth = workWidth,
        workZ = workZ,
        usingSavedRoute = usingSavedRoute,
        customParkPt = customParkPt,
        stopRadius = 4.5,
        maxSpeedKmh = 12.0,
        phase = "APPROACH",
        phaseTimerMs = 0,
        verifyTimerMs = 0,
        stuckTimerMs = 0,
        reverseTimerMs = 0,
        recoverCount = 0,
        implementsActive = false,
        progress = 0,
        reason = "",
    }
    ADFieldPilot.jobs[vid] = job
    ADUtils.log("ADFieldPilot FIELDWORK started: order=#%d (%s) veh=%s field=%d savedRoute=%s width=%.1fm workZ=%.1fm wps=%d",
        job.orderId, tostring(role), ADFieldJobService.getVehicleDisplayName(vehicle),
        job.fieldId, tostring(usingSavedRoute), workWidth, workZ, #waypoints)
    return job, nil
end

-- Critically damped Stanley Heading Controller for straight ROW / ALIGN lines!
-- Combines cross-track error (e) with heading-error damping (-psi) and feeds a
-- fixed 10m synthetic point into AIVehicleUtil.driveToPoint -> ZERO "minhoca"!
local function steerAlongLineStanley(vehicle, dt, wp, maxSpeedKmh)
    safeCall(vehicle, "raiseActive")
    if vehicle.getIsMotorStarted ~= nil and vehicle.startMotor ~= nil then
        local okM, started = pcall(vehicle.getIsMotorStarted, vehicle)
        if not okM or not started then
            pcall(vehicle.startMotor, vehicle, false)
        end
    end

    local steerNode = getSteerNode(vehicle)
    if steerNode == nil then
        return 0, 0
    end
    local sx, sz, fwdX, fwdZ = getNodePosAndForward(steerNode)

    -- FS22 right-handed Y-up: +Z forward, +X left => leftNormal = (dirZ, -dirX)
    local leftX, leftZ = wp.dirZ, -wp.dirX
    local e = (sx - wp.startX) * leftX + (sz - wp.startZ) * leftZ
    local psi = math.atan2(fwdX * leftX + fwdZ * leftZ, fwdX * wp.dirX + fwdZ * wp.dirZ)

    local spdKmh = 0
    if vehicle.getLastSpeed ~= nil then
        local okS, s = pcall(vehicle.getLastSpeed, vehicle)
        if okS and s ~= nil then spdKmh = math.abs(s) end
    end
    local vMps = math.max(spdKmh / 3.6, 0.5)

    -- Gentler cross-track gain on rear-wheel-steer combines to eliminate tail-swing oscillation
    local ke = hasSpec(vehicle, "combine") and 0.35 or 0.52
    local desiredPsi = ADUtils.clamp(-math.atan2(ke * e, vMps + 2.5), -0.55, 0.55)
    local steerAngle = ADUtils.clamp(desiredPsi - psi, -0.65, 0.65)

    -- Deadband eliminates micro-wobble when already locked on the straight line
    if math.abs(e) < 0.04 and math.abs(psi) < 0.008 then
        steerAngle = 0
    end

    local effectiveSpeed = maxSpeedKmh
    if math.abs(steerAngle) > 0.35 then
        effectiveSpeed = math.min(effectiveSpeed, 7.5)
    end

    -- Synthetic point at fixed L = 10.0m -> curvature never collapses at row end!
    local L = 10.0
    local safeX = L * math.sin(steerAngle)
    local safeZ = L * math.cos(steerAngle)

    if AIVehicleUtil ~= nil and AIVehicleUtil.driveToPoint ~= nil then
        pcall(AIVehicleUtil.driveToPoint, vehicle, dt, 1, true, true, safeX, safeZ, effectiveSpeed, false)
    end
    return e, psi
end

-- Point-to-point steering for APPROACH, TURN arcs, GOTO, and reverse recovery.
local function steerVehicleToward(vehicle, dt, tx, tz, maxSpeedKmh, moveForwards)
    safeCall(vehicle, "raiseActive")
    if vehicle.getIsMotorStarted ~= nil and vehicle.startMotor ~= nil then
        local okM, started = pcall(vehicle.getIsMotorStarted, vehicle)
        if not okM or not started then
            pcall(vehicle.startMotor, vehicle, false)
        end
    end

    local steerNode = getSteerNode(vehicle)
    if steerNode == nil then
        return
    end

    local ty = 0
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        local okH, h = pcall(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, tx, 0, tz)
        if okH and h ~= nil then
            ty = h
        end
    end

    local pX, pZ = 0, moveForwards and 10 or -10
    if worldToLocal ~= nil then
        local okL, lx, _, lz = pcall(worldToLocal, steerNode, tx, ty, tz)
        if okL and lx ~= nil and lz ~= nil then
            pX, pZ = lx, lz
        end
    end

    local safeX, safeZ = pX, pZ
    local effectiveSpeed = maxSpeedKmh
    if moveForwards and safeZ < 1.5 then
        safeZ = 1.5
        safeX = (safeX >= 0 and 1 or -1) * math.max(math.abs(safeX), 5.5)
        effectiveSpeed = math.min(effectiveSpeed, 6.5)
    elseif not moveForwards and safeZ > -1.5 then
        safeZ = -1.5
        safeX = (safeX >= 0 and 1 or -1) * math.max(math.abs(safeX), 5.5)
        effectiveSpeed = math.min(effectiveSpeed, 6.0)
    elseif math.abs(safeX) > math.abs(safeZ) * 0.65 then
        effectiveSpeed = math.min(effectiveSpeed, 7.5)
    end

    if AIVehicleUtil ~= nil and AIVehicleUtil.driveToPoint ~= nil then
        pcall(AIVehicleUtil.driveToPoint, vehicle, dt, 1, true, moveForwards, safeX, safeZ, effectiveSpeed, false)
    end
end

-- Per-frame server update driving all active ADFieldPilot vehicles smoothly.
function ADFieldPilot.update(dt)
    if g_server == nil or dt == nil or dt <= 0 then
        return
    end

    for vid, job in pairs(ADFieldPilot.jobs) do
        if job.status == ADFieldPilot.STATUS.RUNNING then
            local vehicle = ADFieldJobService.getVehicleById(vid)
            if vehicle == nil then
                job.status = ADFieldPilot.STATUS.VEHICLE_MISSING
                job.reason = "vehicle_missing"
            else
                -- Yield cleanly if a human player manually hops into the cab
                local entered = false
                if vehicle.getIsEntered ~= nil then
                    local okE, e = pcall(vehicle.getIsEntered, vehicle)
                    entered = (okE and e == true)
                end
                if entered then
                    if job.mode == ADFieldPilot.MODE.FIELDWORK then
                        setImplementsLowered(vehicle, false, true)
                        setImplementsTurnedOn(vehicle, false, false)
                        safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                    end
                    job.status = ADFieldPilot.STATUS.STOPPED_BY_USER
                    job.reason = "stopped_by_user"
                else
                    job.phaseTimerMs = (job.phaseTimerMs or 0) + dt
                    local wp = job.waypoints[job.wpIndex]
                    if wp == nil then
                        if job.mode == ADFieldPilot.MODE.FIELDWORK then
                            setImplementsLowered(vehicle, false, true)
                            setImplementsTurnedOn(vehicle, false, false)
                            setImplementsFolded(vehicle, true)
                            safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                        end
                        releaseVehicleNPC(vehicle, job.helper)
                        job.progress = 1.0
                        job.status = ADFieldPilot.STATUS.FINISHED
                    else
                        local steerNode = getSteerNode(vehicle)
                        local vx, vz = getNodePosAndForward(steerNode)
                        local dist = ADFieldJobService.getDistance2D(vx, vz, wp.x, wp.z)

                        -- FIELDWORK phase state machine: APPROACH -> PREPARE (unfold + re-measure width!) -> WORK (ALIGN -> ROW -> TURN -> ...)
                        if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "PREPARE" then
                            safeCall(vehicle, "raiseActive")
                            safeCall(vehicle, "brake", 1)
                            local unfolded = areAllImplementsUnfolded(vehicle)
                            if (unfolded and job.phaseTimerMs >= 1200) or job.phaseTimerMs >= 14000 then
                                -- Re-measure TRUE unfolded working width & regenerate rows only if NOT using a custom saved route
                                if not job.usingSavedRoute then
                                    local newW, newZ = ADFieldPilot.detectWorkingMetrics(vehicle)
                                    if math.abs(newW - (job.workingWidth or 4.5)) > 0.5 then
                                        local field = ADFieldJobService.getFieldById(job.fieldId)
                                        if field ~= nil then
                                            local regen = ADFieldPilot.generateFieldWaypoints(field, vehicle, newW, newZ)
                                            if #regen > 0 then
                                                job.workingWidth = newW
                                                job.workZ = newZ
                                                job.waypoints = regen
                                                job.wpIndex = 1
                                                wp = job.waypoints[1]
                                            end
                                        end
                                    end
                                end
                                job.phase = "WORK"
                                job.phaseTimerMs = 0
                                job.verifyTimerMs = 0
                                -- Advance past APPROACH staging point onto ALIGN runway (implements stay raised until ROW!)
                                if wp ~= nil and wp.kind == "APPROACH" and job.waypoints[job.wpIndex + 1] ~= nil then
                                    job.wpIndex = job.wpIndex + 1
                                    wp = job.waypoints[job.wpIndex]
                                end
                                if wp ~= nil and (wp.kind == "ROW" or (wp.kind == "REC" and wp.isWork)) then
                                    setImplementsLowered(vehicle, true, true)
                                    setImplementsTurnedOn(vehicle, true, false)
                                    job.implementsActive = true
                                end
                            end
                        else
                            -- Segment completion check
                            local reached = false
                            local rowAlong = 0
                            if wp.kind == "ROW" then
                                rowAlong = (vx - wp.startX) * wp.dirX + (vz - wp.startZ) * wp.dirZ
                                reached = (rowAlong >= wp.len)
                                local frac = ADUtils.clamp(rowAlong / math.max(1.0, wp.len), 0, 1)
                                job.progress = math.min(1.0, (job.wpIndex - 1 + frac) / math.max(1, #job.waypoints))
                            elseif wp.kind == "ALIGN" then
                                rowAlong = (vx - wp.startX) * wp.dirX + (vz - wp.startZ) * wp.dirZ
                                reached = (rowAlong >= (wp.len - 0.5)) or (dist <= 2.2)
                            elseif wp.kind == "REC" then
                                reached = (dist <= 3.8)
                            else
                                local reachDist = (job.mode == ADFieldPilot.MODE.GOTO) and (job.stopRadius or 8.0)
                                    or (wp.kind == "APPROACH" and 4.5 or 5.5)
                                reached = (dist <= reachDist)
                            end

                            if reached then
                                if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "APPROACH" then
                                    safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerStart", "onAIImplementStart")
                                    setImplementsFolded(vehicle, false)
                                    job.phase = "PREPARE"
                                    job.phaseTimerMs = 0
                                else
                                    job.wpIndex = job.wpIndex + 1
                                    job.stuckTimerMs = 0
                                    job.progress = math.min(1.0, (job.wpIndex - 1) / math.max(1, #job.waypoints))
                                    local nextWp = job.waypoints[job.wpIndex]
                                    if nextWp == nil then
                                        if job.mode == ADFieldPilot.MODE.FIELDWORK then
                                            setImplementsLowered(vehicle, false, true)
                                            setImplementsTurnedOn(vehicle, false, false)
                                            setImplementsFolded(vehicle, true)
                                            safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                                        end
                                        releaseVehicleNPC(vehicle, job.helper)
                                        job.progress = 1.0
                                        job.status = ADFieldPilot.STATUS.FINISHED
                                    elseif job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "WORK" then
                                        if (nextWp.isTurn or nextWp.kind == "ALIGN") and job.implementsActive then
                                            setImplementsLowered(vehicle, false, true)
                                            setImplementsTurnedOn(vehicle, false, true) -- turn off sprayers on turns!
                                            job.implementsActive = false
                                        elseif nextWp.isWork and not job.implementsActive then
                                            -- Lower FIRST, then turn on!
                                            setImplementsLowered(vehicle, true, true)
                                            setImplementsTurnedOn(vehicle, true, false)
                                            job.implementsActive = true
                                        end
                                    end
                                end
                            else
                                -- Periodically re-verify implements stay lowered & turned on during ROW
                                if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "WORK" and wp.isWork then
                                    job.verifyTimerMs = (job.verifyTimerMs or 0) + dt
                                    if job.verifyTimerMs >= 500 then
                                        job.verifyTimerMs = 0
                                        ensureImplementsWorking(vehicle)
                                    end
                                end

                                -- Stuck detection & automatic reverse recovery
                                local spd = 0
                                if vehicle.getLastSpeed ~= nil then
                                    local okS, s = pcall(vehicle.getLastSpeed, vehicle)
                                    if okS and s ~= nil then spd = math.abs(s) end
                                end

                                if job.reverseTimerMs > 0 then
                                    job.reverseTimerMs = job.reverseTimerMs - dt
                                    local _, _, fx, fz = getNodePosAndForward(steerNode)
                                    -- Reverse straight back slightly angled in vehicle's own local frame
                                    steerVehicleToward(vehicle, dt, vx - fx * 8 + fz * 2, vz - fz * 8 - fx * 2, 6.0, false)
                                else
                                    if spd < 0.35 then
                                        job.stuckTimerMs = job.stuckTimerMs + dt
                                    else
                                        job.stuckTimerMs = 0
                                    end
                                    if job.stuckTimerMs >= 4500 then
                                        job.stuckTimerMs = 0
                                        job.recoverCount = (job.recoverCount or 0) + 1
                                        if job.recoverCount > 6 then
                                            if job.mode == ADFieldPilot.MODE.FIELDWORK then
                                                setImplementsLowered(vehicle, false, true)
                                                setImplementsTurnedOn(vehicle, false, false)
                                                safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                                            end
                                            releaseVehicleNPC(vehicle, job.helper)
                                            job.status = ADFieldPilot.STATUS.BLOCKED
                                            job.reason = "blocked"
                                        else
                                            job.reverseTimerMs = 2400
                                        end
                                    else
                                        if job.mode == ADFieldPilot.MODE.FIELDWORK and (wp.kind == "ROW" or wp.kind == "ALIGN") then
                                            local targetSpeed = 8.0
                                            if wp.kind == "ROW" then
                                                local lim = 11.0
                                                if vehicle.getSpeedLimit ~= nil then
                                                    local okSL, sl = pcall(vehicle.getSpeedLimit, vehicle, true)
                                                    if okSL and sl ~= nil and sl > 3 and sl < 30 then
                                                        lim = sl
                                                    end
                                                end
                                                targetSpeed = math.min(lim, 12.0)
                                            end
                                            steerAlongLineStanley(vehicle, dt, wp, targetSpeed)
                                        else
                                            local targetSpeed = job.maxSpeedKmh or 14.0
                                            if job.mode == ADFieldPilot.MODE.FIELDWORK then
                                                targetSpeed = wp.isTurn and 7.5 or 16.0
                                            elseif dist < 18 then
                                                targetSpeed = math.max(5.0, targetSpeed * (dist / 18.0))
                                            end
                                            steerVehicleToward(vehicle, dt, wp.x, wp.z, targetSpeed, true)
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end
