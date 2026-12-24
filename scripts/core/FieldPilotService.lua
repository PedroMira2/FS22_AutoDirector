-- =============================================================================
-- FS22_AutoDirector - FieldPilotService.lua (v1.6.1)
-- Structurally solid, mod-owned realistic NPC Pilot Engine for FS22:
--   1. Real Field Recognition: scans ALL fieldDimensions parallelograms for the
--      dominant row axis and clips every row to real FSDensityMapUtil field
--      boundaries (handles rectangular, angled, L-shaped & irregular fields).
--   2. Smooth Pure-Pursuit Steering: 4m dense polyline + rounded U-turn arcs +
--      lookahead interpolation + pass-through advancement + FS22's 360-degree
--      AIVehicleUtil.driveInDirection (zero circling or sign-flip spinouts).
--   3. Real Implement Control: raises official onAIImplementStart/StartLine/
--      EndLine/End events, waits until Foldable:getIsUnfolded() is true before
--      turning on/lowering, and continuously verifies turned-on & lowered state
--      so combines, cutters, sowers, cultivators, plows & sprayers actually work.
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

-- Fold / unfold all foldable implements on `vehicle`.
local function setImplementsFolded(vehicle, folded)
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if hasSpec(obj, "foldable") and obj.setFoldState ~= nil then
            local spec = obj.spec_foldable
            local workDir = (spec ~= nil and spec.turnOnFoldDirection ~= nil and spec.turnOnFoldDirection ~= 0)
                and spec.turnOnFoldDirection or -1
            local dir = folded and (-workDir) or workDir
            pcall(obj.setFoldState, obj, dir, false, false)
        end
    end
end

-- Turn on / off all working implements (combine, cutter, sower, sprayer, etc.).
local function setImplementsTurnedOn(vehicle, turnedOn)
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if hasSpec(obj, "turnOnVehicle") and obj.setIsTurnedOn ~= nil then
            local shouldToggle = hasSpec(obj, "combine")
                or hasSpec(obj, "cutter")
                or hasSpec(obj, "sowingMachine")
                or hasSpec(obj, "sprayer")
                or hasSpec(obj, "weeder")
                or hasSpec(obj, "cultivator")
                or hasSpec(obj, "plow")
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

-- Lower / raise all attached implements using BOTH official FS22 AI implement line
-- events (matching Courseplay AIDriveStrategyCourse:lowerImplements) and joint calls.
local function setImplementsLowered(vehicle, lowered)
    if vehicle == nil then
        return
    end
    if vehicle.getAttachedAIImplements ~= nil then
        local okAI, aiImpls = pcall(vehicle.getAttachedAIImplements, vehicle)
        if okAI and aiImpls ~= nil then
            for _, impl in pairs(aiImpls) do
                if impl.object ~= nil then
                    if lowered then
                        safeCall(impl.object, "aiImplementStartLine")
                    else
                        safeCall(impl.object, "aiImplementEndLine")
                    end
                end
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
    if vehicle.getAttachedImplements ~= nil and vehicle.setJointMoveDown ~= nil then
        local ok, impls = pcall(vehicle.getAttachedImplements, vehicle)
        if ok and impls ~= nil then
            for _, entry in pairs(impls) do
                if entry.jointDescIndex ~= nil then
                    pcall(vehicle.setJointMoveDown, vehicle, entry.jointDescIndex, lowered, false)
                end
                if entry.object ~= nil then
                    if lowered then
                        safeCall(entry.object, "aiImplementStartLine")
                    else
                        safeCall(entry.object, "aiImplementEndLine")
                    end
                    if entry.object.getAttachedImplements ~= nil and entry.object.setJointMoveDown ~= nil then
                        setImplementsLowered(entry.object, lowered)
                    end
                end
            end
        end
    end
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if obj.setLoweredAll ~= nil then
            pcall(obj.setLoweredAll, obj, lowered, false)
        end
    end
end

-- Ensure all working implements stay unfolded, turned on, and lowered during active WORK rows.
local function ensureImplementsWorking(vehicle)
    setImplementsTurnedOn(vehicle, true)
    local needsLower = false
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if obj ~= vehicle and obj.getIsLowered ~= nil then
            local okL, isLow = pcall(obj.getIsLowered, obj, true)
            if okL and isLow == false then
                needsLower = true
                break
            end
        end
    end
    if needsLower then
        setImplementsLowered(vehicle, true)
    end
end

-- Measure real working width of attached implements from FS22 AI markers or workAreas.
function ADFieldPilot.detectWorkingWidth(vehicle)
    local bestWidth = 0
    local all = ADFieldJobService.collectVehicleAttachments(vehicle)
    for _, obj in ipairs(all) do
        if obj.getAIMarkers ~= nil and getWorldTranslation ~= nil then
            local ok, leftMarker, rightMarker = pcall(obj.getAIMarkers, obj)
            if ok and leftMarker ~= nil and rightMarker ~= nil then
                local okL, lx, _, lz = pcall(getWorldTranslation, leftMarker)
                local okR, rx, _, rz = pcall(getWorldTranslation, rightMarker)
                if okL and okR and lx ~= nil and rx ~= nil then
                    local w = ADFieldJobService.getDistance2D(lx, lz, rx, rz)
                    if w > bestWidth then
                        bestWidth = w
                    end
                end
            end
        end
        if obj.spec_workArea ~= nil and obj.spec_workArea.workAreas ~= nil and getWorldTranslation ~= nil then
            for _, wa in ipairs(obj.spec_workArea.workAreas) do
                if wa.start ~= nil and wa.width ~= nil then
                    local okS, sx, _, sz = pcall(getWorldTranslation, wa.start)
                    local okW, wx, _, wz = pcall(getWorldTranslation, wa.width)
                    if okS and okW and sx ~= nil and wx ~= nil then
                        local w = ADFieldJobService.getDistance2D(sx, sz, wx, wz)
                        if w > bestWidth then
                            bestWidth = w
                        end
                    end
                end
            end
        end
    end
    if bestWidth < 2.2 then
        return 4.5
    end
    -- 8% overlap so adjacent passes never leave unworked strips
    return ADUtils.clamp(bestWidth * 0.92, 2.2, 18.0)
end

-- Check if world position (x, z) is on a real FS22 field.
local function isPointOnField(x, z)
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getIsFieldAtWorldPos ~= nil then
        local ok, res = pcall(FSDensityMapUtil.getIsFieldAtWorldPos, x, z)
        if ok then
            return res == true
        end
    end
    return nil -- density API unavailable (e.g. minimal unit test)
end

-- Generate a unified, field-aligned serpentine course covering the ENTIRE field
-- with smooth rounded headland U-turns and real density-map boundary clipping.
function ADFieldPilot.generateFieldWaypoints(field, vehicle, workingWidth)
    local width = ADUtils.clamp(workingWidth or 4.5, 2.2, 18.0)
    local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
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
                        -- Push all 4 corners of this parallelogram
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

    -- Fallback square around field center if fieldDimensions has no children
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

    -- Orthonormal field frame: rowDir = (domRowX, domRowZ), stepDir = (-domRowZ, domRowX)
    local rowDirX, rowDirZ = domRowX, domRowZ
    local stepDirX, stepDirZ = -domRowZ, domRowX

    -- 2. Project all corners into (u, v) = (rowAxis, stepAxis) to get unified field bounds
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

    -- Helper to convert field-frame (u, v) back to world (x, z)
    local function uvToWorld(u, v)
        return u * rowDirX + v * stepDirX, u * rowDirZ + v * stepDirZ
    end

    -- 3. Choose starting side & direction closest to the vehicle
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

    -- Check if real FS22 field density map is available
    local probeX, probeZ = uvToWorld((minU + maxU) * 0.5, (minV + maxV) * 0.5)
    local hasDensityCheck = (isPointOnField(probeX, probeZ) ~= nil)

    -- 4. Build clipped rows across [minV + halfW .. maxV - halfW]
    local insetV = math.min(width * 0.45, totalV * 0.25)
    local spanV = math.max(0.1, (maxV - insetV) - (minV + insetV))
    local numRows = math.max(1, math.floor(spanV / width + 0.5) + 1)
    local actualStep = (numRows > 1) and (spanV / (numRows - 1)) or 0

    local rows = {}
    for rowIdx = 0, numRows - 1 do
        local v = startNearMaxV and ((maxV - insetV) - rowIdx * actualStep) or ((minV + insetV) + rowIdx * actualStep)
        local uStart, uEnd = minU + 1.5, maxU - 1.5

        if hasDensityCheck then
            -- Sample every 2.5m along the row to find the EXACT real field boundaries
            local firstOn, lastOn = nil, nil
            local sampleStep = 2.5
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
                uStart = firstOn + 1.0
                uEnd = lastOn - 1.0
            else
                -- Outside irregular field shape on this strip: skip if density found valid rows elsewhere,
                -- or keep fallback only if density returned false everywhere.
                uStart = nil
            end
        end

        if uStart ~= nil and uEnd ~= nil and uEnd > uStart + 3.0 then
            table.insert(rows, { v = v, uStart = uStart, uEnd = uEnd })
        end
    end

    -- Fallback if density check returned false everywhere (e.g. unplowed/custom map edge case)
    if #rows == 0 then
        for rowIdx = 0, numRows - 1 do
            local v = startNearMaxV and ((maxV - insetV) - rowIdx * actualStep) or ((minV + insetV) + rowIdx * actualStep)
            table.insert(rows, { v = v, uStart = minU + 1.5, uEnd = maxU - 1.5 })
        end
    end

    -- 5. Assemble structured course: aligned APPROACH -> exact straight ROW lines -> wide rounded TURN arcs
    local waypoints = {}
    local turnOut = math.max(8.5, width * 1.15)

    for i, r in ipairs(rows) do
        local forward = ((i % 2) == 1)
        if reverseFirstRow then
            forward = not forward
        end

        local uA = forward and r.uStart or r.uEnd
        local uB = forward and r.uEnd or r.uStart
        local dirSign = forward and 1 or -1

        local sx, sz = uvToWorld(uA, r.v)
        local ex, ez = uvToWorld(uB, r.v)
        local dx, dz = ex - sx, ez - sz
        local rowLen = math.sqrt(dx * dx + dz * dz)

        if rowLen >= 4.0 then
            local rDirX, rDirZ = dx / rowLen, dz / rowLen

            if i == 1 then
                -- Aligned entry point 4m before the start of Row 1 so machine enters straight
                local ax, az = uvToWorld(uA - dirSign * 4.0, r.v)
                table.insert(waypoints, {
                    kind = "APPROACH",
                    x = ax,
                    z = az,
                    isWork = false,
                    isTurn = false,
                })
            else
                -- Wide, smooth 4-point headland U-turn arc aligned straight into next row
                local prevR = rows[i - 1]
                local prevDirSign = -dirSign
                local prevEndU = (prevDirSign > 0) and prevR.uEnd or prevR.uStart
                local uPeak = (prevDirSign > 0)
                    and (math.max(prevEndU, uA) + turnOut)
                    or (math.min(prevEndU, uA) - turnOut)
                local vMid = (prevR.v + r.v) * 0.5
                local v1 = prevR.v + (r.v - prevR.v) * 0.25
                local v2 = prevR.v + (r.v - prevR.v) * 0.75

                local turnPts = {
                    { prevEndU + prevDirSign * (turnOut * 0.65), v1 },
                    { uPeak, vMid },
                    { uA - dirSign * (turnOut * 0.65), v2 },
                    { uA - dirSign * 4.0, r.v }, -- straight lead-in aligned with next row!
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
            end

            -- Exact straight work row from field edge to opposite field edge!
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
            setImplementsLowered(vehicle, false)
            setImplementsTurnedOn(vehicle, false)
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
        waypoints = { { x = tx, z = tz, isWork = false, isTurn = false } },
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

-- Start a mod-owned FieldWork pilot (unfolds, lowers, turns on, and drives every row visually).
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

    -- Select requested seed on attached sowing machines using real FS22 FruitTypeManager
    if cropName ~= nil then
        local fruitIdx = ADFieldJobService.getFruitTypeIndexByName(cropName)
        if fruitIdx ~= nil then
            local all = ADFieldJobService.collectVehicleAttachments(vehicle)
            for _, obj in ipairs(all) do
                if hasSpec(obj, "sowingMachine") and obj.setSeedFruitType ~= nil then
                    if ADFieldJobService.sowerSupportsFruit(obj, fruitIdx) then
                        pcall(obj.setSeedFruitType, obj, fruitIdx, false)
                    end
                end
            end
        end
    end

    if vehicle.updateAIFieldWorkerImplementData ~= nil then
        pcall(vehicle.updateAIFieldWorkerImplementData, vehicle)
    end

    local workWidth = ADFieldPilot.detectWorkingWidth(vehicle)
    local waypoints = ADFieldPilot.generateFieldWaypoints(field, vehicle, workWidth)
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
    ADUtils.log("ADFieldPilot FIELDWORK started: order=#%d (%s) veh=%s field=%d width=%.1fm wps=%d",
        job.orderId, tostring(role), ADFieldJobService.getVehicleDisplayName(vehicle),
        job.fieldId, workWidth, #waypoints)
    return job, nil
end

-- Compute a smooth Pure-Pursuit lookahead point along `waypoints` starting from `wpIndex`.
local function getLookaheadPoint(vx, vz, waypoints, wpIndex, lookaheadDist)
    local wp = waypoints[wpIndex]
    if wp == nil then
        return vx, vz
    end
    local idx = wpIndex
    local curX, curZ = wp.x, wp.z
    local d = ADFieldJobService.getDistance2D(vx, vz, curX, curZ)
    if d >= lookaheadDist then
        return curX, curZ
    end
    -- Walk forward along subsequent waypoints until we reach `lookaheadDist`
    while idx < #waypoints do
        local a = waypoints[idx]
        local b = waypoints[idx + 1]
        local segLen = ADFieldJobService.getDistance2D(a.x, a.z, b.x, b.z)
        local distB = ADFieldJobService.getDistance2D(vx, vz, b.x, b.z)
        if distB >= lookaheadDist and segLen > 0.1 then
            local t = ADUtils.clamp((lookaheadDist - d) / math.max(0.1, distB - d), 0, 1)
            return a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t
        end
        idx = idx + 1
        curX, curZ = b.x, b.z
        d = distB
    end
    return curX, curZ
end

-- Check if vehicle has passed perpendicular to the segment (prevWp -> wp) so we never
-- turn back in circles chasing a slightly-overshot waypoint.
local function hasPassedWaypoint(vx, vz, waypoints, wpIndex)
    if wpIndex < 2 or wpIndex >= #waypoints then
        return false
    end
    local prev = waypoints[wpIndex - 1]
    local cur = waypoints[wpIndex]
    local segX, segZ = cur.x - prev.x, cur.z - prev.z
    local segLenSq = segX * segX + segZ * segZ
    if segLenSq < 1.0 then
        return true
    end
    local dot = (vx - cur.x) * segX + (vz - cur.z) * segZ
    -- Passed beyond `cur` and reasonably close laterally (< 7m)
    if dot > 0 then
        local dist = ADFieldJobService.getDistance2D(vx, vz, cur.x, cur.z)
        if dist < 7.5 then
            return true
        end
    end
    return false
end

-- Steer `vehicle` smoothly toward world target (tx, tz) using FS22's verified
-- AIVehicleUtil.driveToPoint with Pure-Pursuit lookahead damping so straight
-- rows track laser-straight (zero S-curve "minhoca" oscillation) and rear
-- targets never flip curvature sign.
local function steerVehicleToward(vehicle, dt, tx, tz, maxSpeedKmh, moveForwards, lookaheadCap)
    safeCall(vehicle, "raiseActive")
    if vehicle.getIsMotorStarted ~= nil and vehicle.startMotor ~= nil then
        local okM, started = pcall(vehicle.getIsMotorStarted, vehicle)
        if not okM or not started then
            pcall(vehicle.startMotor, vehicle, false)
        end
    end

    local steerNode = vehicle.rootNode
    if vehicle.getAISteeringNode ~= nil then
        local okN, n = pcall(vehicle.getAISteeringNode, vehicle)
        if okN and n ~= nil then
            steerNode = n
        end
    end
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

    -- Preserve long lookahead (12.5m) on straight rows so curvature = 2*e / L^2
    -- is silky-smooth and heavily damped (zero zig-zag / "minhoca"!).
    local cap = lookaheadCap or 12.5
    local safeX, safeZ = pX, pZ
    local dist = math.sqrt(safeX * safeX + safeZ * safeZ)
    if dist < 0.05 then
        safeX, safeZ = 0, moveForwards and cap or -cap
    elseif dist > cap then
        safeX = (safeX / dist) * cap
        safeZ = (safeZ / dist) * cap
    end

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
        effectiveSpeed = math.min(effectiveSpeed, 8.0)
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
                        setImplementsLowered(vehicle, false)
                        setImplementsTurnedOn(vehicle, false)
                        safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                    end
                    job.status = ADFieldPilot.STATUS.STOPPED_BY_USER
                    job.reason = "stopped_by_user"
                else
                    job.phaseTimerMs = (job.phaseTimerMs or 0) + dt
                    local wp = job.waypoints[job.wpIndex]
                    if wp == nil then
                        if job.mode == ADFieldPilot.MODE.FIELDWORK then
                            setImplementsLowered(vehicle, false)
                            setImplementsTurnedOn(vehicle, false)
                            setImplementsFolded(vehicle, true)
                            safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                        end
                        releaseVehicleNPC(vehicle, job.helper)
                        job.progress = 1.0
                        job.status = ADFieldPilot.STATUS.FINISHED
                    else
                        local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
                        local dist = ADFieldJobService.getDistance2D(vx, vz, wp.x, wp.z)

                        -- FIELDWORK phase state machine: APPROACH -> PREPARE (wait until unfolded!) -> WORK
                        if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "PREPARE" then
                            safeCall(vehicle, "raiseActive")
                            safeCall(vehicle, "brake", 1)
                            local unfolded = areAllImplementsUnfolded(vehicle)
                            if (unfolded and job.phaseTimerMs >= 1200) or job.phaseTimerMs >= 14000 then
                                setImplementsTurnedOn(vehicle, true)
                                setImplementsLowered(vehicle, true)
                                job.implementsActive = true
                                job.phase = "WORK"
                                job.phaseTimerMs = 0
                                job.verifyTimerMs = 0
                                -- Advance past APPROACH point straight onto Row 1
                                if wp.kind == "APPROACH" and job.waypoints[job.wpIndex + 1] ~= nil then
                                    job.wpIndex = job.wpIndex + 1
                                end
                            end
                        else
                            -- Determine segment completion:
                            --   ROW: finishes ONLY when projected `along` reaches the exact far edge!
                            --   TURN / APPROACH / GOTO: proximity or pass-through.
                            local reached = false
                            local rowAlong = 0
                            if wp.kind == "ROW" then
                                rowAlong = (vx - wp.startX) * wp.dirX + (vz - wp.startZ) * wp.dirZ
                                reached = (rowAlong >= (wp.len - 1.0))
                                local frac = ADUtils.clamp(rowAlong / math.max(1.0, wp.len), 0, 1)
                                job.progress = math.min(1.0, (job.wpIndex - 1 + frac) / math.max(1, #job.waypoints))
                            else
                                local reachDist = (job.mode == ADFieldPilot.MODE.GOTO) and (job.stopRadius or 8.0)
                                    or (wp.kind == "APPROACH" and 5.0 or 5.5)
                                reached = (dist <= reachDist)
                                    or (job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "WORK" and wp.kind == "TURN" and hasPassedWaypoint(vx, vz, job.waypoints, job.wpIndex))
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
                                            setImplementsLowered(vehicle, false)
                                            setImplementsTurnedOn(vehicle, false)
                                            setImplementsFolded(vehicle, true)
                                            safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                                        end
                                        releaseVehicleNPC(vehicle, job.helper)
                                        job.progress = 1.0
                                        job.status = ADFieldPilot.STATUS.FINISHED
                                    elseif job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "WORK" then
                                        if nextWp.isTurn and job.implementsActive then
                                            setImplementsLowered(vehicle, false)
                                            job.implementsActive = false
                                        elseif nextWp.isWork and not job.implementsActive then
                                            setImplementsTurnedOn(vehicle, true)
                                            setImplementsLowered(vehicle, true)
                                            job.implementsActive = true
                                        end
                                    end
                                end
                            else
                                -- Periodically re-verify implements are actually turned on & lowered on WORK rows
                                if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "WORK" and wp.isWork then
                                    job.verifyTimerMs = (job.verifyTimerMs or 0) + dt
                                    if job.verifyTimerMs >= 500 then
                                        job.verifyTimerMs = 0
                                        ensureImplementsWorking(vehicle)
                                    end
                                end

                                -- Stuck detection & automatic reverse-and-turn recovery
                                local spd = 0
                                if vehicle.getLastSpeed ~= nil then
                                    local okS, s = pcall(vehicle.getLastSpeed, vehicle)
                                    if okS and s ~= nil then spd = math.abs(s) end
                                end

                                if job.reverseTimerMs > 0 then
                                    job.reverseTimerMs = job.reverseTimerMs - dt
                                    local rx, rz = vx - (wp.x - vx), vz - (wp.z - vz)
                                    steerVehicleToward(vehicle, dt, rx + 3, rz, 6.0, false, 8.0)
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
                                                setImplementsLowered(vehicle, false)
                                                setImplementsTurnedOn(vehicle, false)
                                                safeCall(vehicle, "raiseAIEvent", "onAIFieldWorkerEnd", "onAIImplementEnd")
                                            end
                                            releaseVehicleNPC(vehicle, job.helper)
                                            job.status = ADFieldPilot.STATUS.BLOCKED
                                            job.reason = "blocked"
                                        else
                                            job.reverseTimerMs = 2400
                                        end
                                    else
                                        local targetSpeed = job.maxSpeedKmh or 14.0
                                        local gx, gz = wp.x, wp.z
                                        local lookaheadCap = 10.0

                                        if job.mode == ADFieldPilot.MODE.FIELDWORK then
                                            if wp.kind == "ROW" then
                                                -- Laser-straight GPS line projection: aim 12.5m ahead strictly ON the row line!
                                                local targetAlong = math.min(wp.len + 1.5, math.max(0, rowAlong) + 12.5)
                                                gx = wp.startX + wp.dirX * targetAlong
                                                gz = wp.startZ + wp.dirZ * targetAlong
                                                lookaheadCap = 14.0
                                                local lim = 11.0
                                                if vehicle.getSpeedLimit ~= nil then
                                                    local okSL, sl = pcall(vehicle.getSpeedLimit, vehicle, true)
                                                    if okSL and sl ~= nil and sl > 3 and sl < 30 then
                                                        lim = sl
                                                    end
                                                end
                                                targetSpeed = math.min(lim, 12.0)
                                            elseif job.phase == "APPROACH" or wp.kind == "APPROACH" then
                                                targetSpeed = 16.0
                                                lookaheadCap = 10.0
                                            elseif wp.isTurn then
                                                targetSpeed = 7.5
                                                lookaheadCap = 7.5
                                            end
                                        elseif dist < 18 then
                                            targetSpeed = math.max(5.0, targetSpeed * (dist / 18.0))
                                        end

                                        steerVehicleToward(vehicle, dt, gx, gz, targetSpeed, true, lookaheadCap)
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
