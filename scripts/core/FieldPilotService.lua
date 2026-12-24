-- =============================================================================
-- FS22_AutoDirector - FieldPilotService.lua (v1.6)
-- Mod-owned realistic NPC Pilot Engine (independent of FS22's fragile native
-- AIJobFieldWork / AITaskDriveTo). Physically places an NPC in the cab, starts
-- the motor, unfolds/lowers/activates implements, drives row-by-row across
-- real fieldDimensions parallelograms, handles turns & stuck recovery, and
-- drives vehicles to implements or back to the farm yard.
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

-- Turn on / off working implements (combine, cutter, sower, sprayer, etc.).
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
                pcall(obj.setIsTurnedOn, obj, turnedOn, false)
            end
        end
    end
end

-- Lower / raise all attached implements cleanly.
local function setImplementsLowered(vehicle, lowered)
    if vehicle == nil then
        return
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
                    -- Recurse for chained implements (e.g. front tank + rear sower)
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

-- Measure real working width of attached implements from FS22 AI markers (or sensible fallback).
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
    end
    if bestWidth < 2.2 then
        return 4.5
    end
    -- Slight 8% overlap so we don't leave unworked strips between passes
    return ADUtils.clamp(bestWidth * 0.92, 2.2, 18.0)
end

-- Generate serpentine back-and-forth row waypoints covering `field` using real FS22
-- fieldDimensions parallelograms (or fallback bounding box around field center).
function ADFieldPilot.generateFieldWaypoints(field, vehicle, workingWidth)
    local width = ADUtils.clamp(workingWidth or 4.5, 2.2, 18.0)
    local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
    local rects = {}

    if field ~= nil and field.fieldDimensions ~= nil and getNumOfChildren ~= nil and getChildAt ~= nil and getWorldTranslation ~= nil then
        pcall(function()
            local numDims = getNumOfChildren(field.fieldDimensions) or 0
            for i = 0, math.min(numDims - 1, 5) do
                local dimWidth = getChildAt(field.fieldDimensions, i)
                if dimWidth ~= nil and getNumOfChildren(dimWidth) >= 2 then
                    local x0, _, z0 = getWorldTranslation(getChildAt(dimWidth, 0))
                    local x1, _, z1 = getWorldTranslation(dimWidth)
                    local x2, _, z2 = getWorldTranslation(getChildAt(dimWidth, 1))
                    if x0 ~= nil and x1 ~= nil and x2 ~= nil then
                        local ux, uz = x1 - x0, z1 - z0
                        local vx2, vz2 = x2 - x0, z2 - z0
                        local uLen = math.sqrt(ux * ux + uz * uz)
                        local vLen = math.sqrt(vx2 * vx2 + vz2 * vz2)
                        if uLen >= 4 and vLen >= 4 then
                            table.insert(rects, {
                                x0 = x0, z0 = z0,
                                ux = ux, uz = uz, uLen = uLen,
                                vx = vx2, vz = vz2, vLen = vLen,
                            })
                        end
                    end
                end
            end
        end)
    end

    -- Fallback rectangle around field center when fieldDimensions has no children (e.g. unit tests / custom maps)
    if #rects == 0 then
        local cx, cz = ADFieldJobService.getFieldCenter(field)
        local side = math.max(24, math.sqrt((field ~= nil and field.fieldArea or 1.0) * 10000))
        local half = side * 0.5
        table.insert(rects, {
            x0 = cx - half, z0 = cz - half,
            ux = side, uz = 0, uLen = side,
            vx = 0, vz = side, vLen = side,
        })
    end

    local waypoints = {}
    for _, r in ipairs(rects) do
        -- Drive along the LONGER axis (rowAxis), step across the SHORTER axis (stepAxis)
        local rowX, rowZ, rowLen, stepX, stepZ, stepLen
        if r.uLen >= r.vLen then
            rowX, rowZ, rowLen = r.ux, r.uz, r.uLen
            stepX, stepZ, stepLen = r.vx, r.vz, r.vLen
        else
            rowX, rowZ, rowLen = r.vx, r.vz, r.vLen
            stepX, stepZ, stepLen = r.ux, r.uz, r.uLen
        end

        local numRows = math.max(1, math.ceil(stepLen / width))
        -- Choose whether to start from step=0 or step=1 based on which side is closer to the vehicle
        local startNearEnd = false
        local reverseFirstRow = false
        if vx ~= nil and vz ~= nil then
            local d00 = ADFieldJobService.getDistance2D(vx, vz, r.x0, r.z0)
            local d10 = ADFieldJobService.getDistance2D(vx, vz, r.x0 + rowX, r.z0 + rowZ)
            local d01 = ADFieldJobService.getDistance2D(vx, vz, r.x0 + stepX, r.z0 + stepZ)
            local d11 = ADFieldJobService.getDistance2D(vx, vz, r.x0 + rowX + stepX, r.z0 + rowZ + stepZ)
            local minNear = math.min(d00, d10)
            local minFar = math.min(d01, d11)
            if minFar < minNear then
                startNearEnd = true
                reverseFirstRow = (d11 < d01)
            else
                reverseFirstRow = (d10 < d00)
            end
        end

        local segLen = 14.0
        local numSegs = math.max(2, math.ceil(rowLen / segLen))
        local rowDirX, rowDirZ = rowX / rowLen, rowZ / rowLen
        local marginFrac = math.min(0.12, 2.0 / rowLen)

        for rowIdx = 0, numRows - 1 do
            local fracStep = (rowIdx + 0.5) / numRows
            if startNearEnd then
                fracStep = 1.0 - fracStep
            end
            local forward = ((rowIdx % 2) == 0)
            if reverseFirstRow then
                forward = not forward
            end

            local tStart = forward and marginFrac or (1.0 - marginFrac)
            local tEnd = forward and (1.0 - marginFrac) or marginFrac

            -- Add a gentle headland turn point outside the previous row end when transitioning rows
            if rowIdx > 0 then
                local prevWp = waypoints[#waypoints]
                local entryX = r.x0 + tStart * rowX + fracStep * stepX
                local entryZ = r.z0 + tStart * rowZ + fracStep * stepZ
                local turnOut = forward and -4.5 or 4.5
                local midX = (prevWp.x + entryX) * 0.5 + rowDirX * turnOut
                local midZ = (prevWp.z + entryZ) * 0.5 + rowDirZ * turnOut
                table.insert(waypoints, { x = midX, z = midZ, isWork = false, isTurn = true })
            end

            for s = 0, numSegs do
                local alpha = s / numSegs
                local t = tStart + (tEnd - tStart) * alpha
                local px = r.x0 + t * rowX + fracStep * stepX
                local pz = r.z0 + t * rowZ + fracStep * stepZ
                table.insert(waypoints, { x = px, z = pz, isWork = true, isTurn = false })
            end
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

-- Start a mod-owned GoTo pilot (physically drives NPC + vehicle straight to tx, tz).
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

-- Start a mod-owned FieldWork pilot (unfolds, lowers, activates, and drives every row visually).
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

-- Drive `vehicle` one frame toward world position (tx, tz) using FS22's AIVehicleUtil.driveToPoint.
local function steerVehicleToward(vehicle, dt, tx, tz, maxSpeedKmh, moveForwards)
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

    local pX, pZ = 0, moveForwards and 5 or -5
    if worldToLocal ~= nil then
        local okL, lx, _, lz = pcall(worldToLocal, steerNode, tx, ty, tz)
        if okL and lx ~= nil and lz ~= nil then
            pX, pZ = lx, lz
        end
    end

    if AIVehicleUtil ~= nil and AIVehicleUtil.driveToPoint ~= nil then
        pcall(AIVehicleUtil.driveToPoint, vehicle, dt, 1, true, moveForwards, pX, pZ, maxSpeedKmh, false)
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
                        end
                        releaseVehicleNPC(vehicle, job.helper)
                        job.progress = 1.0
                        job.status = ADFieldPilot.STATUS.FINISHED
                    else
                        local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
                        local dist = ADFieldJobService.getDistance2D(vx, vz, wp.x, wp.z)

                        -- FIELDWORK phase state machine: APPROACH -> PREPARE -> WORK
                        if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "PREPARE" then
                            safeCall(vehicle, "raiseActive")
                            safeCall(vehicle, "brake", 1)
                            if job.phaseTimerMs >= 2000 then
                                setImplementsTurnedOn(vehicle, true)
                                setImplementsLowered(vehicle, true)
                                job.implementsActive = true
                                job.phase = "WORK"
                                job.phaseTimerMs = 0
                            end
                        else
                            -- Check waypoint arrival
                            local reachDist = (job.mode == ADFieldPilot.MODE.GOTO) and (job.stopRadius or 8.0)
                                or (wp.isTurn and 5.5 or 4.5)
                            if dist <= reachDist then
                                if job.mode == ADFieldPilot.MODE.FIELDWORK and job.phase == "APPROACH" then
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
                                -- Stuck detection & automatic reverse-and-turn recovery
                                local spd = 0
                                if vehicle.getLastSpeed ~= nil then
                                    local okS, s = pcall(vehicle.getLastSpeed, vehicle)
                                    if okS and s ~= nil then spd = math.abs(s) end
                                end

                                if job.reverseTimerMs > 0 then
                                    job.reverseTimerMs = job.reverseTimerMs - dt
                                    -- Reverse away from obstacle with slight steering offset
                                    local rx, rz = vx - (wp.x - vx), vz - (wp.z - vz)
                                    steerVehicleToward(vehicle, dt, rx + 3, rz, 6.0, false)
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
                                            end
                                            releaseVehicleNPC(vehicle, job.helper)
                                            job.status = ADFieldPilot.STATUS.BLOCKED
                                            job.reason = "blocked"
                                        else
                                            job.reverseTimerMs = 2200
                                        end
                                    else
                                        local targetSpeed = job.maxSpeedKmh or 14.0
                                        if job.mode == ADFieldPilot.MODE.FIELDWORK then
                                            if job.phase == "APPROACH" then
                                                targetSpeed = 16.0
                                            elseif wp.isTurn then
                                                targetSpeed = 8.0
                                            else
                                                local lim = 11.0
                                                if vehicle.getSpeedLimit ~= nil then
                                                    local okSL, sl = pcall(vehicle.getSpeedLimit, vehicle, true)
                                                    if okSL and sl ~= nil and sl > 3 and sl < 30 then
                                                        lim = sl
                                                    end
                                                end
                                                targetSpeed = math.min(lim, 12.0)
                                            end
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
