-- =============================================================================
-- FS22_AutoDirector - DirectorHud.lua (v1.3)
-- Compact floating status HUD with mini progress bars + latest priority alert.
-- =============================================================================

ADDirectorHud = {
    bgOverlay = nil,
}

local function drawBox(x, y, w, h, r, g, b, a)
    if ADDirectorHud.bgOverlay == nil and createImageOverlay ~= nil then
        local ok, ov = pcall(createImageOverlay, "dataS/menu/blank.png")
        if ok and ov ~= nil and ov ~= 0 then
            ADDirectorHud.bgOverlay = ov
        end
    end
    if ADDirectorHud.bgOverlay ~= nil and setOverlayColor ~= nil and renderOverlay ~= nil then
        setOverlayColor(ADDirectorHud.bgOverlay, r, g, b, a)
        renderOverlay(ADDirectorHud.bgOverlay, x, y, w, h)
    elseif drawFilledRect ~= nil then
        drawFilledRect(x, y, w, h, r, g, b, a)
    end
end

function ADDirectorHud.draw(manager)
    if manager == nil then
        return
    end
    if g_currentMission == nil or (g_gui ~= nil and g_gui:getIsGuiVisible()) then
        return
    end

    -- Prominent top-center badge whenever Vehicle NoClip is active on the current vehicle
    local controlledVeh = g_currentMission.controlledVehicle
    if controlledVeh ~= nil and ADFleetService ~= nil and ADFleetService.isVehicleNoClip(controlledVeh) then
        local bw, bh = 0.30, 0.026
        local bx, by = 0.5 - bw * 0.5, 0.945
        drawBox(bx, by, bw, bh, 0.06, 0.14, 0.20, 0.85)
        drawBox(bx, by, bw, 0.0025, 0.25, 0.88, 0.95, 0.95)
        setTextAlignment(RenderText.ALIGN_CENTER)
        setTextBold(true)
        setTextColor(0.35, 0.95, 1.0, 1.0)
        renderText(0.5, by + 0.007, 0.0125, ADUtils.getText("ad_hud_noclip_active"))
        setTextAlignment(RenderText.ALIGN_LEFT)
        setTextBold(false)
        setTextColor(1, 1, 1, 1)
    end

    -- Prominent top-center badge whenever free-drive Route Recording is active
    if ADRouteSystem ~= nil and ADRouteSystem.isRecording() and ADRouteSystem.recording ~= nil then
        local rec = ADRouteSystem.recording
        local rw, rh = 0.34, 0.026
        local rx, ry = 0.5 - rw * 0.5, 0.912
        drawBox(rx, ry, rw, rh, 0.18, 0.06, 0.06, 0.88)
        drawBox(rx, ry, rw, 0.0025, 1.0, 0.32, 0.25, 0.95)
        setTextAlignment(RenderText.ALIGN_CENTER)
        setTextBold(true)
        setTextColor(1.0, 0.55, 0.45, 1.0)
        renderText(0.5, ry + 0.007, 0.0125, ADUtils.formatText("ad_hud_recording_route", rec.fieldId or 0, #(rec.points or {})))
        setTextAlignment(RenderText.ALIGN_LEFT)
        setTextBold(false)
        setTextColor(1, 1, 1, 1)
    end

    if not manager.localHudVisible then
        return
    end

    local farmId = ADUtils.getLocalFarmId()
    local active = manager:getActiveOrdersForFarm(farmId)
    local topAlert = (manager.alerts ~= nil and #manager.alerts > 0) and manager.alerts[1] or nil
    if #active == 0 and topAlert == nil then
        return
    end

    local maxLines = math.min(#active, 4)
    local hasMore = #active > maxLines
    local boxW = 0.275
    local lineH = 0.032
    local alertH = topAlert ~= nil and 0.018 or 0
    local pad = 0.008
    local headerH = 0.024
    local boxH = headerH + alertH + (maxLines * lineH) + (hasMore and 0.018 or 0) + pad * 2
    local x = 0.985 - boxW
    local y = 0.72 - boxH

    drawBox(x, y, boxW, boxH, 0.04, 0.08, 0.05, 0.78)
    drawBox(x, y + boxH - 0.003, boxW, 0.003, 0.82, 0.65, 0.20, 0.95)

    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextBold(true)
    setTextColor(0.95, 0.85, 0.42, 1.0)
    local headerY = y + boxH - pad - 0.015
    renderText(x + pad, headerY, 0.014, string.format("%s (%d)", ADUtils.getText("ad_hud_header"), #active))

    local cursorY = headerY - 0.016
    if topAlert ~= nil then
        setTextBold(false)
        if topAlert.level == 2 then
            setTextColor(1.0, 0.45, 0.35, 1.0)
        elseif topAlert.level == 3 then
            setTextColor(0.55, 0.92, 0.45, 1.0)
        else
            setTextColor(0.86, 0.90, 0.78, 1.0)
        end
        renderText(x + pad, cursorY, 0.0102, "★ " .. tostring(topAlert.text))
        cursorY = cursorY - alertH
    end

    setTextBold(false)
    local barW = boxW - pad * 2
    for i = 1, maxLines do
        local o = active[i]
        local rowTop = cursorY - ((i - 1) * lineH)
        local stateText = ADUtils.getText("ad_state_" .. ADConstants.getStateName(o.state))
        local cropTitle = ADUtils.getFillTypeTitle(o.cropName)
        local fieldLabel = o.fieldId > 0 and string.format("F%d", o.fieldId) or "Silo"
        local pct = ADUtils.clamp((o.progress or 0) / 100.0, 0, 1)

        if o.state == ADConstants.STATE.ERROR then
            setTextColor(1.0, 0.45, 0.35, 1.0)
        elseif o.state == ADConstants.STATE.PAUSED then
            setTextColor(0.85, 0.80, 0.50, 1.0)
        else
            setTextColor(0.92, 0.95, 0.89, 1.0)
        end

        renderText(x + pad, rowTop, 0.0115, string.format("#%d %s | %s (%s) %d%%", o.id, o.workerName, fieldLabel, cropTitle, o.progress or 0))
        setTextColor(0.68, 0.82, 0.62, 0.95)
        renderText(x + pad + 0.004, rowTop - 0.011, 0.0098, stateText)

        local barY = rowTop - 0.016
        drawBox(x + pad, barY, barW, 0.0035, 0.16, 0.24, 0.17, 0.9)
        local r, g, b = 0.46, 0.78, 0.32
        if o.state == ADConstants.STATE.ERROR then
            r, g, b = 0.88, 0.30, 0.24
        elseif o.state == ADConstants.STATE.PAUSED then
            r, g, b = 0.85, 0.72, 0.24
        end
        drawBox(x + pad, barY, barW * pct, 0.0035, r, g, b, 0.95)
    end

    if hasMore then
        setTextColor(0.75, 0.82, 0.70, 0.9)
        renderText(x + pad, y + pad, 0.0105, ADUtils.formatText("ad_hud_more", #active - maxLines))
    end

    setTextColor(1, 1, 1, 1)
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextBold(false)
end
