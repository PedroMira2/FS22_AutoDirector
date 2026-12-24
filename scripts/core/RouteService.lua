-- =============================================================================
-- FS22_AutoDirector - RouteService.lua (v2.0)
-- Visual 3D Route System (ADRouteSystem):
--   - Per-field saved routes with START, WORK (generated with 0/1/2 headlands
--     or free-drive recorded), END, and PARK (garage) points.
--   - Live 3D ground-following colored lines & vertical pillars via drawDebugLine:
--       Green  = START & approach
--       Cyan   = WORK rows (with 3D directional arrowheads)
--       Orange = Headland turns / alignment
--       Yellow = END marker
--       Purple = PARK (garage) route & marker
--   - Savegame XML persistence (loadFromXml / saveToXml).
-- =============================================================================

ADRouteSystem = {
    routes = {},        -- [farmId][fieldId] = routeTable
    visMode = 1,        -- 0 = OFF, 1 = SELECTED / ACTIVE, 2 = ALL
    selectedFieldId = 0,
    recording = nil,    -- { farmId, fieldId, vehicleId, isWork, points = {}, lastX, lastZ }
}

local function getTerrainY(x, z)
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        local ok, h = pcall(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, x, 0, z)
        if ok and h ~= nil then
            return h
        end
    end
    return 0
end

-- Get player's current world position (x, z) and forward direction (dirX, dirZ)
-- whether inside a vehicle or walking on foot.
function ADRouteSystem.getPlayerPosAndDir()
    if g_currentMission == nil then
        return nil, nil, 0, 1
    end
    local node = nil
    local veh = g_currentMission.controlledVehicle
    if veh ~= nil then
        if veh.getAISteeringNode ~= nil then
            local ok, n = pcall(veh.getAISteeringNode, veh)
            if ok and n ~= nil then node = n end
        end
        node = node or veh.rootNode
    elseif g_currentMission.player ~= nil then
        node = g_currentMission.player.rootNode
    end
    if node == nil or getWorldTranslation == nil then
        return nil, nil, 0, 1
    end
    local okP, x, _, z = pcall(getWorldTranslation, node)
    if not okP or x == nil or z == nil then
        return nil, nil, 0, 1
    end
    local dirX, dirZ = 0, 1
    if localDirectionToWorld ~= nil then
        local okD, dx, _, dz = pcall(localDirectionToWorld, node, 0, 0, 1)
        if okD and dx ~= nil and dz ~= nil then
            local len = math.sqrt(dx * dx + dz * dz)
            if len > 0.001 then
                dirX, dirZ = dx / len, dz / len
            end
        end
    end
    return x, z, dirX, dirZ
end

-- Find the owned field closest to (x, z) (or currently selected field if valid).
function ADRouteSystem.resolveTargetFieldId(farmId, x, z, preferredFieldId)
    if preferredFieldId ~= nil and preferredFieldId > 0 then
        local f = ADFieldJobService.getFieldById(preferredFieldId)
        if f ~= nil then
            return preferredFieldId
        end
    end
    if ADRouteSystem.selectedFieldId ~= nil and ADRouteSystem.selectedFieldId > 0 then
        local f = ADFieldJobService.getFieldById(ADRouteSystem.selectedFieldId)
        if f ~= nil then
            return ADRouteSystem.selectedFieldId
        end
    end
    local fields = ADFieldJobService.getFarmFields(farmId)
    local bestId = 0
    local bestDist = math.huge
    for _, f in ipairs(fields) do
        local d = (x ~= nil and z ~= nil)
            and ADFieldJobService.getDistance2D(x, z, f.posX or 0, f.posZ or 0)
            or 0
        if d < bestDist then
            bestDist = d
            bestId = f.fieldId
        end
    end
    return bestId
end

function ADRouteSystem.getRoute(farmId, fieldId)
    if farmId == nil or fieldId == nil or fieldId <= 0 then
        return nil
    end
    local byFarm = ADRouteSystem.routes[farmId]
    return byFarm ~= nil and byFarm[fieldId] or nil
end

function ADRouteSystem.ensureRoute(farmId, fieldId)
    if ADRouteSystem.routes[farmId] == nil then
        ADRouteSystem.routes[farmId] = {}
    end
    if ADRouteSystem.routes[farmId][fieldId] == nil then
        ADRouteSystem.routes[farmId][fieldId] = {
            farmId = farmId,
            fieldId = fieldId,
            mode = "GENERATED",
            headlands = 1,
            sideSign = 1,
            workingWidth = 4.5,
            startPt = nil,
            endPt = nil,
            parkPt = nil,
            workWaypoints = {},
        }
    end
    return ADRouteSystem.routes[farmId][fieldId]
end

function ADRouteSystem.clearRoute(farmId, fieldId)
    if ADRouteSystem.routes[farmId] ~= nil then
        ADRouteSystem.routes[farmId][fieldId] = nil
    end
end

function ADRouteSystem.clearAll()
    ADRouteSystem.routes = {}
    ADRouteSystem.recording = nil
end

function ADRouteSystem.cycleVisMode()
    ADRouteSystem.visMode = (ADRouteSystem.visMode + 1) % 3
    return ADRouteSystem.visMode
end

-- Check if world point (x, z) is inside real field density map.
local function isOnRealField(x, z)
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getIsFieldAtWorldPos ~= nil then
        local ok, res = pcall(FSDensityMapUtil.getIsFieldAtWorldPos, x, z)
        if ok then return res == true end
    end
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldDataAtWorldPosition ~= nil then
        local ok, isOn = pcall(FSDensityMapUtil.getFieldDataAtWorldPosition, x, 0, z)
        if ok then return isOn == true end
    end
    return nil
end

-- Mode A: Generate a visual structured route aligned to the player's EXACT START
-- position & heading, with optional 0/1/2 perimeter headland passes + straight rows!
function ADRouteSystem.generateFromStart(farmId, fieldId, startX, startZ, dirX, dirZ, opts)
    local field = ADFieldJobService.getFieldById(fieldId)
    if field == nil or startX == nil or startZ == nil then
        return nil, "invalid_field"
    end

    local route = ADRouteSystem.ensureRoute(farmId, fieldId)
    if opts ~= nil then
        if opts.headlands ~= nil then route.headlands = ADUtils.clamp(math.floor(opts.headlands), 0, 2) end
        if opts.sideSign ~= nil then route.sideSign = (opts.sideSign >= 0) and 1 or -1 end
        if opts.workingWidth ~= nil then route.workingWidth = ADUtils.clamp(opts.workingWidth, 2.5, 18.0) end
    end

    local len = math.sqrt((dirX or 0) * (dirX or 0) + (dirZ or 1) * (dirZ or 1))
    local rDirX = (len > 0.001) and ((dirX or 0) / len) or 0
    local rDirZ = (len > 0.001) and ((dirZ or 1) / len) or 1
    -- Step perpendicular to player's heading (left if sideSign == 1, right if -1)
    local sDirX = rDirZ * route.sideSign
    local sDirZ = -rDirX * route.sideSign

    route.startPt = { x = startX, z = startZ, dirX = rDirX, dirZ = rDirZ }
    route.mode = "GENERATED"
    ADRouteSystem.selectedFieldId = fieldId

    -- Gather all field corners from fieldDimensions
    local corners = {}
    if field.fieldDimensions ~= nil and getNumOfChildren ~= nil and getChildAt ~= nil and getWorldTranslation ~= nil then
        pcall(function()
            local numDims = getNumOfChildren(field.fieldDimensions) or 0
            for i = 0, numDims - 1 do
                local dimWidth = getChildAt(field.fieldDimensions, i)
                if dimWidth ~= nil and getNumOfChildren(dimWidth) >= 2 then
                    local x0, _, z0 = getWorldTranslation(getChildAt(dimWidth, 0))
                    local x1, _, z1 = getWorldTranslation(dimWidth)
                    local x2, _, z2 = getWorldTranslation(getChildAt(dimWidth, 1))
                    if x0 ~= nil and x1 ~= nil and x2 ~= nil then
                        local hx, hz = x2 - x0, z2 - z0
                        table.insert(corners, { x = x0, z = z0 })
                        table.insert(corners, { x = x1, z = z1 })
                        table.insert(corners, { x = x2, z = z2 })
                        table.insert(corners, { x = x1 + hx, z = z1 + hz })
                    end
                end
            end
        end)
    end
    if #corners < 3 then
        local cx, cz = ADFieldJobService.getFieldCenter(field)
        local side = math.max(24, math.sqrt((field.fieldArea or 1.0) * 10000))
        local half = side * 0.5
        corners = {
            { x = cx - half, z = cz - half },
            { x = cx + half, z = cz - half },
            { x = cx - half, z = cz + half },
            { x = cx + half, z = cz + half },
        }
    end

    local minU, maxU = math.huge, -math.huge
    local minV, maxV = math.huge, -math.huge
    for _, c in ipairs(corners) do
        local u = c.x * rDirX + c.z * rDirZ
        local v = c.x * sDirX + c.z * sDirZ
        if u < minU then minU = u end
        if u > maxU then maxU = u end
        if v < minV then minV = v end
        if v > maxV then maxV = v end
    end

    local totalU = maxU - minU
    local totalV = maxV - minV
    if totalU < 6 or totalV < 4 then
        return nil, "field_too_small"
    end

    local function uvToWorld(u, v)
        return u * rDirX + v * sDirX, u * rDirZ + v * sDirZ
    end

    local width = route.workingWidth or 4.5
    local waypoints = {}

    -- Helper to add a straight ROW segment + optional ALIGN/TURN before it
    local function addRowSegment(sx, sz, ex, ez, isFirst)
        local dx, dz = ex - sx, ez - sz
        local rLen = math.sqrt(dx * dx + dz * dz)
        if rLen < 4.0 then return end
        local ux, uz = dx / rLen, dz / rLen
        if isFirst then
            local stX, stZ = sx - ux * 10.0, sz - uz * 10.0
            table.insert(waypoints, { kind = "APPROACH", x = stX, z = stZ, isWork = false, isTurn = false })
            table.insert(waypoints, {
                kind = "ALIGN", x = sx, z = sz,
                startX = stX, startZ = stZ, endX = sx, endZ = sz,
                dirX = ux, dirZ = uz, len = 10.0, isWork = false, isTurn = false,
            })
        end
        table.insert(waypoints, {
            kind = "ROW", x = ex, z = ez,
            startX = sx, startZ = sz, endX = ex, endZ = ez,
            dirX = ux, dirZ = uz, len = rLen, isWork = true, isTurn = false,
        })
    end

    -- 1. Optional Perimeter Headland Passes (0, 1, or 2 full laps around the border!)
    local headlands = route.headlands or 0
    local interiorMargin = 0
    for h = 0, headlands - 1 do
        local inset = width * (0.46 + h * 0.94)
        if (maxU - minU) > inset * 2 + 8 and (maxV - minV) > inset * 2 + 8 then
            local u0, u1 = minU + inset, maxU - inset
            local v0, v1 = minV + inset, maxV - inset
            local c1x, c1z = uvToWorld(u0, v0)
            local c2x, c2z = uvToWorld(u1, v0)
            local c3x, c3z = uvToWorld(u1, v1)
            local c4x, c4z = uvToWorld(u0, v1)
            addRowSegment(c1x, c1z, c2x, c2z, #waypoints == 0)
            table.insert(waypoints, { kind = "TURN", x = c2x + sDirX * 3.0, z = c2z + sDirZ * 3.0, isWork = false, isTurn = true })
            addRowSegment(c2x, c2z, c3x, c3z, false)
            table.insert(waypoints, { kind = "TURN", x = c3x - rDirX * 3.0, z = c3z - rDirZ * 3.0, isWork = false, isTurn = true })
            addRowSegment(c3x, c3z, c4x, c4z, false)
            table.insert(waypoints, { kind = "TURN", x = c4x - sDirX * 3.0, z = c4z - sDirZ * 3.0, isWork = false, isTurn = true })
            addRowSegment(c4x, c4z, c1x, c1z, false)
            interiorMargin = width * ((h + 1) * 0.94)
        end
    end

    -- 2. Straight Parallel Interior Rows (clipped by real density map if available)
    local workMinU = minU + interiorMargin
    local workMaxU = maxU - interiorMargin
    local workMinV = minV + interiorMargin + width * 0.44
    local workMaxV = maxV - interiorMargin - width * 0.44

    if workMaxU > workMinU + 4 and workMaxV >= workMinV then
        local spanV = math.max(0.1, workMaxV - workMinV)
        local numRows = math.max(1, math.ceil(spanV / width) + 1)
        local actualStep = (numRows > 1) and (spanV / (numRows - 1)) or 0
        local probeX, probeZ = uvToWorld((workMinU + workMaxU) * 0.5, (workMinV + workMaxV) * 0.5)
        local hasDensity = (isOnRealField(probeX, probeZ) ~= nil)

        local rows = {}
        for rowIdx = 0, numRows - 1 do
            local v = workMinV + rowIdx * actualStep
            local uS, uE = workMinU, workMaxU
            if hasDensity then
                local firstOn, lastOn = nil, nil
                local u = workMinU
                while u <= workMaxU do
                    local wx, wz = uvToWorld(u, v)
                    if isOnRealField(wx, wz) == true then
                        if firstOn == nil then firstOn = u end
                        lastOn = u
                    end
                    u = u + 1.5
                end
                if firstOn ~= nil and lastOn ~= nil and (lastOn - firstOn) >= 5.0 then
                    uS, uE = firstOn, lastOn
                else
                    uS = nil
                end
            end
            if uS ~= nil and uE ~= nil and uE > uS + 4.0 then
                table.insert(rows, { v = v, uStart = uS, uEnd = uE })
            end
        end

        if #rows == 0 then
            for rowIdx = 0, numRows - 1 do
                local v = workMinV + rowIdx * actualStep
                table.insert(rows, { v = v, uStart = workMinU, uEnd = workMaxU })
            end
        end

        local turnOut = math.max(10.0, width * 1.25)
        for i, r in ipairs(rows) do
            local forward = ((i % 2) == 1)
            local uA = forward and r.uStart or r.uEnd
            local uB = forward and r.uEnd or r.uStart
            local dirSign = forward and 1 or -1
            local sx, sz = uvToWorld(uA, r.v)
            local ex, ez = uvToWorld(uB, r.v)
            local dx, dz = ex - sx, ez - sz
            local rLen = math.sqrt(dx * dx + dz * dz)

            if rLen >= 4.0 then
                local ux, uz = dx / rLen, dz / rLen
                if #waypoints == 0 then
                    addRowSegment(sx, sz, ex, ez, true)
                else
                    local prevR = rows[i - 1]
                    if prevR ~= nil then
                        local prevDirSign = -dirSign
                        local prevEndU = (prevDirSign > 0) and prevR.uEnd or prevR.uStart
                        local uPeak = (prevDirSign > 0)
                            and (math.max(prevEndU, uA) + turnOut)
                            or (math.min(prevEndU, uA) - turnOut)
                        local vMid = (prevR.v + r.v) * 0.5
                        local leadInU = uA - dirSign * 7.5
                        local liX, liZ = uvToWorld(leadInU, r.v)
                        local tPts = {
                            { prevEndU + prevDirSign * (turnOut * 0.65), prevR.v + (r.v - prevR.v) * 0.25 },
                            { uPeak, vMid },
                            { leadInU - dirSign * (turnOut * 0.35), prevR.v + (r.v - prevR.v) * 0.75 },
                            { leadInU, r.v },
                        }
                        for _, tp in ipairs(tPts) do
                            local tx, tz = uvToWorld(tp[1], tp[2])
                            table.insert(waypoints, { kind = "TURN", x = tx, z = tz, isWork = false, isTurn = true })
                        end
                        table.insert(waypoints, {
                            kind = "ALIGN", x = sx, z = sz,
                            startX = liX, startZ = liZ, endX = sx, endZ = sz,
                            dirX = ux, dirZ = uz, len = 7.5, isWork = false, isTurn = true,
                        })
                    else
                        -- Transition from headland finish to first interior row
                        local liX, liZ = sx - ux * 7.5, sz - uz * 7.5
                        table.insert(waypoints, { kind = "TURN", x = liX, z = liZ, isWork = false, isTurn = true })
                        table.insert(waypoints, {
                            kind = "ALIGN", x = sx, z = sz,
                            startX = liX, startZ = liZ, endX = sx, endZ = sz,
                            dirX = ux, dirZ = uz, len = 7.5, isWork = false, isTurn = true,
                        })
                    end
                    addRowSegment(sx, sz, ex, ez, false)
                end
            end
        end
    end

    route.workWaypoints = waypoints
    if ADRouteSystem.visMode == 0 then
        ADRouteSystem.visMode = 1
    end
    ADUtils.log("ADRouteSystem generated route for Field %d: headlands=%d width=%.1fm wps=%d",
        fieldId, route.headlands, route.workingWidth, #waypoints)
    return route, nil
end

function ADRouteSystem.setEndPoint(farmId, fieldId, x, z)
    local route = ADRouteSystem.ensureRoute(farmId, fieldId)
    route.endPt = { x = x, z = z }
    ADRouteSystem.selectedFieldId = fieldId
    if ADRouteSystem.visMode == 0 then ADRouteSystem.visMode = 1 end
    return route
end

function ADRouteSystem.setParkPoint(farmId, fieldId, x, z)
    local route = ADRouteSystem.ensureRoute(farmId, fieldId)
    route.parkPt = { x = x, z = z }
    ADRouteSystem.selectedFieldId = fieldId
    if ADRouteSystem.visMode == 0 then ADRouteSystem.visMode = 1 end
    return route
end

-- Mode B: Free-drive route recording!
function ADRouteSystem.isRecording()
    return ADRouteSystem.recording ~= nil
end

function ADRouteSystem.startRecording(farmId, fieldId, vehicle)
    local x, z, dirX, dirZ = ADRouteSystem.getPlayerPosAndDir()
    if vehicle ~= nil and getWorldTranslation ~= nil then
        local vx, _, vz = ADFieldJobService.getEntityWorldPos(vehicle)
        if vx ~= nil and vz ~= nil then x, z = vx, vz end
    end
    if x == nil or z == nil then
        return false, "no_position"
    end
    ADRouteSystem.selectedFieldId = fieldId
    if ADRouteSystem.visMode == 0 then ADRouteSystem.visMode = 1 end
    ADRouteSystem.recording = {
        farmId = farmId,
        fieldId = fieldId,
        vehicleId = (vehicle ~= nil and vehicle.id) or 0,
        isWork = true,
        startPt = { x = x, z = z, dirX = dirX, dirZ = dirZ },
        points = { { kind = "REC", x = x, z = z, isWork = true, isTurn = false } },
        lastX = x,
        lastZ = z,
    }
    return true, nil
end

function ADRouteSystem.update(dt)
    local rec = ADRouteSystem.recording
    if rec == nil then
        return
    end
    local x, z = ADRouteSystem.getPlayerPosAndDir()
    if x == nil or z == nil then
        return
    end
    local dist = ADFieldJobService.getDistance2D(x, z, rec.lastX, rec.lastZ)
    if dist >= 3.5 then
        local onField = isOnRealField(x, z)
        local isWork = (onField ~= nil) and onField or rec.isWork
        table.insert(rec.points, {
            kind = "REC",
            x = x,
            z = z,
            isWork = isWork,
            isTurn = not isWork,
        })
        rec.lastX = x
        rec.lastZ = z
    end
end

function ADRouteSystem.stopAndSaveRecording()
    local rec = ADRouteSystem.recording
    if rec == nil then
        return nil, 0
    end
    ADRouteSystem.recording = nil
    if #rec.points < 2 then
        return nil, 0
    end
    local route = ADRouteSystem.ensureRoute(rec.farmId, rec.fieldId)
    route.mode = "RECORDED"
    route.startPt = rec.startPt
    route.workWaypoints = rec.points
    local lastPt = rec.points[#rec.points]
    route.endPt = { x = lastPt.x, z = lastPt.z }
    ADUtils.log("ADRouteSystem saved RECORDED route for Field %d (%d pts)", rec.fieldId, #rec.points)
    return route, #rec.points
end

-- Build a runnable waypoint list copy for ADFieldPilot from a saved route.
function ADRouteSystem.buildPilotWaypoints(route)
    if route == nil or route.workWaypoints == nil or #route.workWaypoints == 0 then
        return nil
    end
    local out = {}
    for _, wp in ipairs(route.workWaypoints) do
        local copy = {}
        for k, v in pairs(wp) do copy[k] = v end
        table.insert(out, copy)
    end
    if route.endPt ~= nil then
        table.insert(out, {
            kind = "TURN",
            x = route.endPt.x,
            z = route.endPt.z,
            isWork = false,
            isTurn = true,
        })
    end
    return out
end

-- Describe a field's route in human-readable form for the GUI.
function ADRouteSystem.describeRoute(farmId, fieldId)
    local route = ADRouteSystem.getRoute(farmId, fieldId)
    if route == nil or route.workWaypoints == nil or #route.workWaypoints == 0 then
        return string.format("F%d: Sem rota salva (use Alt+1 p/ gerar ou Alt+G p/ gravar)", fieldId or 0)
    end
    local rows = 0
    for _, wp in ipairs(route.workWaypoints) do
        if wp.kind == "ROW" or (wp.kind == "REC" and wp.isWork) then
            rows = rows + 1
        end
    end
    local modeTag = (route.mode == "RECORDED") and "Gravada" or string.format("Auto | Cab:%d | %.1fm", route.headlands or 0, route.workingWidth or 4.5)
    local endTag = route.endPt ~= nil and "FIM:OK" or "FIM:-"
    local parkTag = route.parkPt ~= nil and "GARAGEM:OK" or "GARAGEM:-"
    return string.format("F%d [%s] %d segs | %s | %s", fieldId, modeTag, rows, endTag, parkTag)
end

-- =============================================================================
-- 3D World Route Line Renderer (drawDebugLine)
-- =============================================================================
local function drawPillar(x, z, r, g, b, height)
    if drawDebugLine == nil or x == nil or z == nil then return end
    local y = getTerrainY(x, z)
    local h = height or 4.0
    drawDebugLine(x, y + 0.1, z, r, g, b, x, y + h, z, r, g, b)
    -- Small cross cap at top for easy visibility from cab
    drawDebugLine(x - 0.6, y + h, z, r, g, b, x + 0.6, y + h, z, r, g, b)
    drawDebugLine(x, y + h, z - 0.6, r, g, b, x, y + h, z + 0.6, r, g, b)
end

local function drawSegmentWithArrow(x1, z1, x2, z2, r, g, b, withArrow)
    if drawDebugLine == nil then return end
    local y1 = getTerrainY(x1, z1) + 0.65
    local y2 = getTerrainY(x2, z2) + 0.65
    drawDebugLine(x1, y1, z1, r, g, b, x2, y2, z2, r, g, b)
    if withArrow then
        local dx, dz = x2 - x1, z2 - z1
        local len = math.sqrt(dx * dx + dz * dz)
        if len >= 4.0 then
            local ux, uz = dx / len, dz / len
            local lx, lz = uz, -ux
            local mx, mz = (x1 + x2) * 0.5, (z1 + z2) * 0.5
            local my = getTerrainY(mx, mz) + 0.65
            local tipX, tipZ = mx + ux * 1.4, mz + uz * 1.4
            local tipY = getTerrainY(tipX, tipZ) + 0.65
            drawDebugLine(tipX, tipY, tipZ, r, g, b, mx - ux * 0.4 + lx * 0.85, my, mz - uz * 0.4 + lz * 0.85, r, g, b)
            drawDebugLine(tipX, tipY, tipZ, r, g, b, mx - ux * 0.4 - lx * 0.85, my, mz - uz * 0.4 - lz * 0.85, r, g, b)
        end
    end
end

local function drawRoute3D(route)
    if route == nil or drawDebugLine == nil then return end
    if route.startPt ~= nil then
        drawPillar(route.startPt.x, route.startPt.z, 0.15, 0.95, 0.25, 4.5) -- Green START pillar
    end

    local wps = route.workWaypoints
    local lastX, lastZ = nil, nil
    if wps ~= nil and #wps > 0 then
        for i, wp in ipairs(wps) do
            if wp.kind == "ROW" then
                if lastX ~= nil then
                    drawSegmentWithArrow(lastX, lastZ, wp.startX, wp.startZ, 1.0, 0.62, 0.12, false)
                end
                drawSegmentWithArrow(wp.startX, wp.startZ, wp.endX, wp.endZ, 0.15, 0.82, 1.0, true) -- Cyan WORK line
                lastX, lastZ = wp.endX, wp.endZ
            elseif wp.kind == "ALIGN" then
                if lastX ~= nil then
                    drawSegmentWithArrow(lastX, lastZ, wp.startX, wp.startZ, 0.2, 0.95, 0.35, false)
                end
                drawSegmentWithArrow(wp.startX, wp.startZ, wp.endX, wp.endZ, 0.2, 0.95, 0.35, true) -- Green ALIGN
                lastX, lastZ = wp.endX, wp.endZ
            else
                local r, g, b = 1.0, 0.62, 0.12 -- Orange TURN
                if wp.kind == "APPROACH" then r, g, b = 0.2, 0.95, 0.35
                elseif wp.kind == "REC" and wp.isWork then r, g, b = 0.15, 0.82, 1.0 end
                if lastX ~= nil then
                    drawSegmentWithArrow(lastX, lastZ, wp.x, wp.z, r, g, b, (i % 3 == 0))
                end
                lastX, lastZ = wp.x, wp.z
            end
        end
    end

    if route.endPt ~= nil then
        drawPillar(route.endPt.x, route.endPt.z, 1.0, 0.92, 0.15, 4.0) -- Yellow END pillar
        if lastX ~= nil then
            drawSegmentWithArrow(lastX, lastZ, route.endPt.x, route.endPt.z, 1.0, 0.92, 0.15, true)
            lastX, lastZ = route.endPt.x, route.endPt.z
        end
    end
    if route.parkPt ~= nil then
        drawPillar(route.parkPt.x, route.parkPt.z, 0.78, 0.28, 1.0, 4.5) -- Purple PARK pillar
        if lastX ~= nil then
            drawSegmentWithArrow(lastX, lastZ, route.parkPt.x, route.parkPt.z, 0.78, 0.28, 1.0, true)
        end
    end
end

function ADRouteSystem.draw3D()
    if drawDebugLine == nil then
        return
    end
    -- Always draw live recording trail in bright cyan/green!
    local rec = ADRouteSystem.recording
    if rec ~= nil and #rec.points >= 2 then
        drawPillar(rec.points[1].x, rec.points[1].z, 0.15, 0.95, 0.25, 4.5)
        for i = 2, #rec.points do
            local a, b = rec.points[i - 1], rec.points[i]
            if b.isWork then
                drawSegmentWithArrow(a.x, a.z, b.x, b.z, 0.15, 0.90, 1.0, (i % 3 == 0))
            else
                drawSegmentWithArrow(a.x, a.z, b.x, b.z, 1.0, 0.62, 0.12, (i % 3 == 0))
            end
        end
    end

    if ADRouteSystem.visMode == 0 then
        return
    end

    local farmId = ADUtils.getLocalFarmId()
    local byFarm = ADRouteSystem.routes[farmId]
    if byFarm ~= nil then
        if ADRouteSystem.visMode == 2 then
            for _, route in pairs(byFarm) do
                drawRoute3D(route)
            end
        else
            -- Mode 1: draw selected field's route + any active ADFieldPilot job's field route
            local drawn = {}
            if ADRouteSystem.selectedFieldId > 0 and byFarm[ADRouteSystem.selectedFieldId] ~= nil then
                drawRoute3D(byFarm[ADRouteSystem.selectedFieldId])
                drawn[ADRouteSystem.selectedFieldId] = true
            end
            if ADFieldPilot ~= nil then
                for _, job in pairs(ADFieldPilot.jobs) do
                    if job.status == ADFieldPilot.STATUS.RUNNING and job.fieldId ~= nil and job.fieldId > 0 then
                        if not drawn[job.fieldId] and byFarm[job.fieldId] ~= nil then
                            drawRoute3D(byFarm[job.fieldId])
                            drawn[job.fieldId] = true
                        end
                        -- Highlight the pilot's active target waypoint with a bright white/gold pillar
                        local curWp = job.waypoints ~= nil and job.waypoints[job.wpIndex] or nil
                        if curWp ~= nil then
                            drawPillar(curWp.x, curWp.z, 1.0, 1.0, 0.85, 3.2)
                        end
                    end
                end
            end
        end
    end
end

-- =============================================================================
-- Savegame XML Persistence
-- =============================================================================
function ADRouteSystem.saveToXml(xml, baseKey)
    local idx = 0
    for farmId, byFarm in pairs(ADRouteSystem.routes) do
        for fieldId, route in pairs(byFarm) do
            if route ~= nil and route.workWaypoints ~= nil and #route.workWaypoints > 0 then
                local rk = string.format("%s.routes.route(%d)", baseKey, idx)
                xml:setInt(rk .. "#farmId", farmId)
                xml:setInt(rk .. "#fieldId", fieldId)
                xml:setString(rk .. "#mode", tostring(route.mode or "GENERATED"))
                xml:setInt(rk .. "#headlands", route.headlands or 1)
                xml:setInt(rk .. "#sideSign", route.sideSign or 1)
                xml:setFloat(rk .. "#workingWidth", route.workingWidth or 4.5)
                if route.startPt ~= nil then
                    xml:setFloat(rk .. "#startX", route.startPt.x)
                    xml:setFloat(rk .. "#startZ", route.startPt.z)
                    xml:setFloat(rk .. "#startDirX", route.startPt.dirX or 0)
                    xml:setFloat(rk .. "#startDirZ", route.startPt.dirZ or 1)
                end
                if route.endPt ~= nil then
                    xml:setFloat(rk .. "#endX", route.endPt.x)
                    xml:setFloat(rk .. "#endZ", route.endPt.z)
                end
                if route.parkPt ~= nil then
                    xml:setFloat(rk .. "#parkX", route.parkPt.x)
                    xml:setFloat(rk .. "#parkZ", route.parkPt.z)
                end
                for wi, wp in ipairs(route.workWaypoints) do
                    local wk = string.format("%s.wp(%d)", rk, wi - 1)
                    xml:setString(wk .. "#kind", tostring(wp.kind or "REC"))
                    xml:setFloat(wk .. "#x", wp.x or 0)
                    xml:setFloat(wk .. "#z", wp.z or 0)
                    xml:setBool(wk .. "#isWork", wp.isWork == true)
                    xml:setBool(wk .. "#isTurn", wp.isTurn == true)
                    if wp.startX ~= nil then
                        xml:setFloat(wk .. "#sx", wp.startX)
                        xml:setFloat(wk .. "#sz", wp.startZ)
                        xml:setFloat(wk .. "#ex", wp.endX)
                        xml:setFloat(wk .. "#ez", wp.endZ)
                        xml:setFloat(wk .. "#dx", wp.dirX or 0)
                        xml:setFloat(wk .. "#dz", wp.dirZ or 1)
                        xml:setFloat(wk .. "#len", wp.len or 0)
                    end
                end
                idx = idx + 1
            end
        end
    end
end

function ADRouteSystem.loadFromXml(xml, baseKey)
    ADRouteSystem.routes = {}
    if xml == nil or xml.iterate == nil then
        return
    end
    xml:iterate(baseKey .. ".routes.route", function(_, rk)
        local farmId = xml:getInt(rk .. "#farmId", 1)
        local fieldId = xml:getInt(rk .. "#fieldId", 0)
        if fieldId > 0 then
            local route = ADRouteSystem.ensureRoute(farmId, fieldId)
            route.mode = xml:getString(rk .. "#mode", "GENERATED")
            route.headlands = xml:getInt(rk .. "#headlands", 1)
            route.sideSign = xml:getInt(rk .. "#sideSign", 1)
            route.workingWidth = xml:getFloat(rk .. "#workingWidth", 4.5)
            local sx = xml:getFloat(rk .. "#startX", nil)
            local sz = xml:getFloat(rk .. "#startZ", nil)
            if sx ~= nil and sz ~= nil then
                route.startPt = {
                    x = sx, z = sz,
                    dirX = xml:getFloat(rk .. "#startDirX", 0),
                    dirZ = xml:getFloat(rk .. "#startDirZ", 1),
                }
            end
            local ex = xml:getFloat(rk .. "#endX", nil)
            local ez = xml:getFloat(rk .. "#endZ", nil)
            if ex ~= nil and ez ~= nil then
                route.endPt = { x = ex, z = ez }
            end
            local px = xml:getFloat(rk .. "#parkX", nil)
            local pz = xml:getFloat(rk .. "#parkZ", nil)
            if px ~= nil and pz ~= nil then
                route.parkPt = { x = px, z = pz }
            end
            route.workWaypoints = {}
            xml:iterate(rk .. ".wp", function(_, wk)
                local wp = {
                    kind = xml:getString(wk .. "#kind", "REC"),
                    x = xml:getFloat(wk .. "#x", 0),
                    z = xml:getFloat(wk .. "#z", 0),
                    isWork = xml:getBool(wk .. "#isWork", false),
                    isTurn = xml:getBool(wk .. "#isTurn", false),
                }
                local wsx = xml:getFloat(wk .. "#sx", nil)
                if wsx ~= nil then
                    wp.startX = wsx
                    wp.startZ = xml:getFloat(wk .. "#sz", 0)
                    wp.endX = xml:getFloat(wk .. "#ex", wp.x)
                    wp.endZ = xml:getFloat(wk .. "#ez", wp.z)
                    wp.dirX = xml:getFloat(wk .. "#dx", 0)
                    wp.dirZ = xml:getFloat(wk .. "#dz", 1)
                    wp.len = xml:getFloat(wk .. "#len", 0)
                end
                table.insert(route.workWaypoints, wp)
            end)
        end
    end)
end
