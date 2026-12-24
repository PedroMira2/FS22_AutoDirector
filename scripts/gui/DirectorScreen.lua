-- =============================================================================
-- FS22_AutoDirector - DirectorScreen.lua (v1.3)
-- 6-Tab Command Center Controller:
--   1. Nova Ordem (live forecast + 1-click templates)
--   2. Ordens (pagination + teleport + pause/resume all)
--   3. Frota & IA (readiness + worker ranking + chauffeur + follow-me + park + speed)
--   4. Finanças (market/silo + smart bank loan + auto-expand + productions + P&L)
--   5. Admin (money +/-, unlock achievements, time/weather, audit log)
--   6. Config (all 16 per-farm options synced in multiplayer)
-- =============================================================================

ADDirectorScreen = {}
ADDirectorScreen.instance = nil
local ADDirectorScreen_mt = Class(ADDirectorScreen, ScreenElement)

ADDirectorScreen.CONTROLS = {
    "tabBtnAuto", "tabBtnNew", "tabBtnOrders", "tabBtnFleet", "tabBtnFinance", "tabBtnAdmin", "tabBtnSettings",
    "panelAuto", "panelNew", "panelOrders", "panelFleet", "panelFinance", "panelAdmin", "panelSettings",
    "btnToggleCaseiro", "txtCaseiroStatus", "btnGoalBalanced", "btnGoalProfit", "btnGoalExpand",
    "txtAutoSummary1", "txtAutoSummary2", "txtAutoSummary3", "txtAutoSummary4", "txtAutoFeedback",
    "valField", "txtFieldStatus", "valCrop", "valCycle", "valSell", "valWorker", "valRepeat",
    "txtOrderPreview1", "txtOrderPreview2", "btnTpl1", "btnTpl2", "btnTpl3", "btnTpl4", "txtFeedback",
    "txtNoOrders", "txtPageInfo",
    "orderRow1", "orderTitle1", "orderDetail1", "orderFinance1", "orderTp1", "orderPause1", "orderCancel1",
    "orderRow2", "orderTitle2", "orderDetail2", "orderFinance2", "orderTp2", "orderPause2", "orderCancel2",
    "orderRow3", "orderTitle3", "orderDetail3", "orderFinance3", "orderTp3", "orderPause3", "orderCancel3",
    "orderRow4", "orderTitle4", "orderDetail4", "orderFinance4", "orderTp4", "orderPause4", "orderCancel4",
    "txtFleetPrep", "txtFleetPlant", "txtFleetFert", "txtFleetWeed", "txtFleetHarvest", "txtFleetTrailer",
    "txtRank1", "txtRank2", "txtRank3", "txtRank4", "txtRank5", "txtFleetFeedback",
    "txtMarket1", "txtMarket2", "txtMarket3", "txtMarket4", "txtMarket5", "txtMarket6",
    "txtLoanStatus", "txtHusbandrySummary", "txtFinanceLine1", "txtFinanceLine2", "txtFinanceLine3",
    "txtAdminFeedback", "txtWorldTime", "txtAudit1", "txtAudit2", "txtAudit3", "txtAudit4", "txtAudit5", "txtAudit6",
    "valMode", "valMaxWorkers", "valWage", "valFreight", "valSubsidy", "valContractor", "valAutoRent",
    "valDoubleFert", "valAutoWeed", "valAutoLime", "valAutoMaint", "valAutoAnimals", "valAutoProd", "valAutoExpand",
    "valRotation", "valShowHud", "txtSettingsFeedback",
}

function ADDirectorScreen.new(target, custom_mt)
    local self = ScreenElement.new(target, custom_mt or ADDirectorScreen_mt)
    self:registerControls(ADDirectorScreen.CONTROLS)

    self.isOpen = false
    self.activeTab = 0
    self.fields = {}
    self.crops = {}
    self.workerOptions = {}
    self.fieldIdx = 1
    self.cropIdx = 1
    self.cycleIdx = 1
    self.sellIdx = 1
    self.workerIdx = 1
    self.autoRepeat = false
    self.ordersPage = 1
    self.pageOrders = {}

    self.editSettings = {
        logisticsMode = ADConstants.MODE.REALISTIC,
        maxWorkers = ADConstants.DEFAULT_MAX_WORKERS,
        hourlyWage = ADConstants.DEFAULT_HOURLY_WAGE,
        freightPct = ADConstants.DEFAULT_FREIGHT_PCT,
        subsidyPct = 0,
        speedLimitKmh = 32,
        allowContractor = false,
        autoRent = false,
        doubleFertilize = true,
        autoWeed = true,
        autoLime = true,
        autoMaintenance = true,
        autoAnimals = true,
        autoSellProductions = false,
        autoExpand = false,
        cropRotation = false,
        showHud = true,
    }

    ADDirectorScreen.instance = self
    return self
end

function ADDirectorScreen:onOpen()
    ADDirectorScreen:superClass().onOpen(self)
    self.isOpen = true
    if g_server == nil and g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADRequestSyncEvent.new())
    end
    self:reloadFormData()
    self:switchTab(self.activeTab or 0)
    self:refreshView()
end

function ADDirectorScreen:onClose()
    ADDirectorScreen:superClass().onClose(self)
    self.isOpen = false
end

function ADDirectorScreen:showFeedback(msg)
    if self.txtFeedback ~= nil then self.txtFeedback:setText(tostring(msg or "")) end
    if self.txtAdminFeedback ~= nil then self.txtAdminFeedback:setText(tostring(msg or "")) end
    if self.txtAutoFeedback ~= nil then self.txtAutoFeedback:setText(tostring(msg or "")) end
end

function ADDirectorScreen:reloadFormData()
    local farmId = ADUtils.getLocalFarmId()
    self.fields = ADFieldJobService.getFarmFields(farmId)
    self.crops = ADUtils.getAvailableCrops()
    self.workerOptions = { "AUTO" }
    for _, name in ipairs(ADConstants.WORKER_NAMES) do
        table.insert(self.workerOptions, name)
    end
    self.fieldIdx = ADUtils.clamp(self.fieldIdx, 1, math.max(1, #self.fields))
    self.cropIdx = ADUtils.clamp(self.cropIdx, 1, math.max(1, #self.crops))
    self.workerIdx = ADUtils.clamp(self.workerIdx, 1, math.max(1, #self.workerOptions))

    if AutoDirector ~= nil and AutoDirector.manager ~= nil then
        local s = AutoDirector.manager:getFarmSettings(farmId)
        for k, v in pairs(s) do
            self.editSettings[k] = v
        end
    end
end

local function setTabHighlight(btn, isActive)
    if btn ~= nil and btn.applyProfile ~= nil then
        pcall(btn.applyProfile, btn, isActive and "adTabActive" or "adTabButton")
    end
end

local function setChoiceHighlight(btn, isActive)
    if btn ~= nil and btn.applyProfile ~= nil then
        pcall(btn.applyProfile, btn, isActive and "adPrimaryButton" or "adSecondaryButton")
    end
end

function ADDirectorScreen:switchTab(tabIndex)
    self.activeTab = tabIndex
    if self.panelAuto ~= nil then self.panelAuto:setVisible(tabIndex == 0) end
    if self.panelNew ~= nil then self.panelNew:setVisible(tabIndex == 1) end
    if self.panelOrders ~= nil then self.panelOrders:setVisible(tabIndex == 2) end
    if self.panelFleet ~= nil then self.panelFleet:setVisible(tabIndex == 3) end
    if self.panelFinance ~= nil then self.panelFinance:setVisible(tabIndex == 4) end
    if self.panelAdmin ~= nil then self.panelAdmin:setVisible(tabIndex == 5) end
    if self.panelSettings ~= nil then self.panelSettings:setVisible(tabIndex == 6) end

    setTabHighlight(self.tabBtnAuto, tabIndex == 0)
    setTabHighlight(self.tabBtnNew, tabIndex == 1)
    setTabHighlight(self.tabBtnOrders, tabIndex == 2)
    setTabHighlight(self.tabBtnFleet, tabIndex == 3)
    setTabHighlight(self.tabBtnFinance, tabIndex == 4)
    setTabHighlight(self.tabBtnAdmin, tabIndex == 5)
    setTabHighlight(self.tabBtnSettings, tabIndex == 6)
    self:refreshView()
end

function ADDirectorScreen:refreshView()
    if self.activeTab == 0 then self:refreshAutoTab()
    elseif self.activeTab == 1 then self:refreshNewOrderTab()
    elseif self.activeTab == 2 then self:refreshOrdersTab()
    elseif self.activeTab == 3 then self:refreshFleetTab()
    elseif self.activeTab == 4 then self:refreshFinanceTab()
    elseif self.activeTab == 5 then self:refreshAdminTab()
    elseif self.activeTab == 6 then self:refreshSettingsTab()
    end
end

function ADDirectorScreen:refreshAutoTab()
    if AutoDirector == nil or AutoDirector.manager == nil then return end
    local farmId = ADUtils.getLocalFarmId()
    local s = AutoDirector.manager:getFarmSettings(farmId)
    local fields = ADFieldJobService.getFarmFields(farmId)
    local active = AutoDirector.manager:getActiveOrdersForFarm(farmId)
    local totals = AutoDirector.manager:getFarmTotals(farmId)
    local busy = AutoDirector.manager:getBusyVehicleIds()
    local fleet = ADFieldJobService.getFleetSummary(farmId, busy)
    local goal = s.caseiroGoal or ADConstants.CASEIRO_GOAL.BALANCED
    local modeName = ADUtils.getText("ad_mode_" .. ADConstants.getModeName(s.logisticsMode or ADConstants.MODE.REALISTIC))

    if self.txtCaseiroStatus ~= nil then
        self.txtCaseiroStatus:setText(s.caseiroEnabled and "STATUS: ATIVO" or "STATUS: DESLIGADO")
    end
    if self.btnToggleCaseiro ~= nil then
        self.btnToggleCaseiro:setText(ADUtils.getText(s.caseiroEnabled and "ad_btn_caseiro_pause" or "ad_btn_caseiro_start"))
        if self.btnToggleCaseiro.applyProfile ~= nil then
            pcall(self.btnToggleCaseiro.applyProfile, self.btnToggleCaseiro, s.caseiroEnabled and "adDangerButton" or "adPrimaryButton")
        end
    end

    setChoiceHighlight(self.btnGoalBalanced, goal == ADConstants.CASEIRO_GOAL.BALANCED)
    setChoiceHighlight(self.btnGoalProfit, goal == ADConstants.CASEIRO_GOAL.PROFIT)
    setChoiceHighlight(self.btnGoalExpand, goal == ADConstants.CASEIRO_GOAL.EXPAND)

    local plantOk = (fleet.PLANT ~= nil and fleet.PLANT.total > 0) and "OK" or "FALTA"
    local harvOk = (fleet.HARVEST ~= nil and fleet.HARVEST.total > 0) and "OK" or "FALTA"
    local trlOk = (fleet.TRAILER ~= nil and fleet.TRAILER.total > 0) and "OK" or "FALTA"

    if self.txtAutoSummary1 ~= nil then
        self.txtAutoSummary1:setText(string.format("Modo: %s (NPCs Reais) | Campos: %d", modeName, #fields))
    end
    if self.txtAutoSummary2 ~= nil then
        self.txtAutoSummary2:setText(string.format("Ordens / NPCs ativos agora: %d", #active))
    end
    if self.txtAutoSummary3 ~= nil then
        self.txtAutoSummary3:setText(string.format("Frota: Plantio %s | Colheita %s | Carreta %s", plantOk, harvOk, trlOk))
    end
    if self.txtAutoSummary4 ~= nil then
        self.txtAutoSummary4:setText(string.format("Caixa: R$ %s  |  Lucro: R$ %s",
            ADUtils.formatMoney(ADUtils.getFarmMoney(farmId)), ADUtils.formatMoney(totals.netProfit)))
    end
end

function ADDirectorScreen:refreshNewOrderTab()
    local farmId = ADUtils.getLocalFarmId()
    local cycle = self.cycleIdx
    local isSilo = (cycle == ADConstants.CYCLE.SELL_FROM_SILO)
    local isBales = (cycle == ADConstants.CYCLE.BALE_AND_COLLECT)
    local isPlantOnly = (cycle == ADConstants.CYCLE.PLANT_ONLY)
    local isHarvestOnly = (cycle == ADConstants.CYCLE.HARVEST_ONLY)
    local isFullCycle = (cycle == ADConstants.CYCLE.FULL_CYCLE)

    if isSilo and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = ADConstants.SELL.SELL_NOW
    end
    if not isFullCycle and self.autoRepeat then
        self.autoRepeat = false
    end

    local selectedField = nil
    local areaHa = 1.0
    local fieldObj = nil
    local fieldStatus = nil
    if #self.fields > 0 and not isSilo and not isBales then
        selectedField = self.fields[self.fieldIdx]
        areaHa = selectedField.areaHa or 1.0
        fieldObj = ADFieldJobService.getFieldById(selectedField.fieldId)
        fieldStatus = selectedField.status
    end

    if self.valField ~= nil then
        if isSilo then
            self.valField:setText(ADUtils.getText("ad_msg_na_silo"))
            if self.txtFieldStatus ~= nil then self.txtFieldStatus:setText(ADUtils.getText("ad_label_field_info") .. " " .. ADUtils.getText("ad_msg_na_silo")) end
        elseif isBales then
            self.valField:setText(ADUtils.getText("ad_msg_na_bales"))
            if self.txtFieldStatus ~= nil then self.txtFieldStatus:setText(ADUtils.getText("ad_label_field_info") .. " " .. ADUtils.getText("ad_msg_na_bales")) end
        elseif selectedField ~= nil then
            self.valField:setText(string.format("Campo %d (%.1f ha)", selectedField.fieldId, areaHa))
            if self.txtFieldStatus ~= nil then
                local st = fieldStatus
                local desc
                if st.hasCrop then
                    desc = string.format("%s (%d/%d)%s", st.cropTitle, st.growthState, st.maxGrowthState, st.isReadyToHarvest and " [PRONTO]" or "")
                elseif st.isAlreadyWorked then
                    desc = "Vazio (solo já preparado)"
                else
                    desc = "Vazio / Pronto para preparo"
                end
                local routeSuffix = ""
                if ADRouteSystem ~= nil then
                    routeSuffix = " | Rota 3D: " .. ADRouteSystem.describeRoute(farmId, selectedField.fieldId)
                end
                self.txtFieldStatus:setText(ADUtils.getText("ad_label_field_info") .. " " .. desc .. routeSuffix)
            end
        else
            self.valField:setText("-")
            if self.txtFieldStatus ~= nil then self.txtFieldStatus:setText(ADUtils.getText("ad_msg_no_fields")) end
        end
    end

    local crop = self.crops[self.cropIdx]
    local effectiveCropName = crop ~= nil and crop.name or "WHEAT"
    local effectiveCropTitle = crop ~= nil and crop.title or "-"

    if isBales then
        if self.valCrop ~= nil then self.valCrop:setText(ADUtils.getText("ad_msg_na_bales")) end
    elseif isHarvestOnly and fieldStatus ~= nil then
        if fieldStatus.hasCrop and fieldStatus.cropName ~= nil then
            effectiveCropName = string.upper(fieldStatus.cropName)
            effectiveCropTitle = fieldStatus.cropTitle
            if self.valCrop ~= nil then self.valCrop:setText(ADUtils.formatText("ad_msg_detected_crop", fieldStatus.cropTitle)) end
        else
            if self.valCrop ~= nil then self.valCrop:setText(ADUtils.getText("ad_msg_field_empty")) end
        end
    elseif self.valCrop ~= nil and crop ~= nil then
        if isSilo then
            local stored = math.floor(ADLogisticsService.getFarmStorageAmount(farmId, crop.name))
            self.valCrop:setText(string.format("%s (%d L)", crop.title, stored))
        else
            self.valCrop:setText(crop.title)
        end
    end

    if self.valCycle ~= nil then self.valCycle:setText(ADUtils.getText("ad_cycle_" .. ADConstants.getCycleName(cycle))) end
    if self.valSell ~= nil then
        if isPlantOnly then
            self.valSell:setText(ADUtils.getText("ad_msg_na_no_harvest"))
        else
            self.valSell:setText(ADUtils.getText("ad_sell_" .. ADConstants.getSellName(self.sellIdx)))
        end
    end
    if self.valWorker ~= nil then
        local w = self.workerOptions[self.workerIdx]
        self.valWorker:setText(w == "AUTO" and ADUtils.getText("ad_auto_worker") or tostring(w))
    end
    if self.valRepeat ~= nil then
        if isFullCycle then
            self.valRepeat:setText(ADUtils.getText(self.autoRepeat and "ad_bool_yes" or "ad_bool_no"))
        else
            self.valRepeat:setText(ADUtils.getText("ad_msg_na_only_full"))
        end
    end

    if self.txtOrderPreview1 ~= nil and self.txtOrderPreview2 ~= nil then
        local destShort = "Vender"
        if self.sellIdx == ADConstants.SELL.STORE_ONLY then
            destShort = "Silo"
        elseif self.sellIdx == ADConstants.SELL.SELL_BEST_MONTH then
            destShort = "Pico de Preço"
        end
        local best = ADLogisticsService.findBestSellingStation(effectiveCropName)
        local price1k = best ~= nil and math.floor(best.pricePerLiter * 1000 + 0.5) or 0
        local busy = (AutoDirector ~= nil and AutoDirector.manager ~= nil) and AutoDirector.manager:getBusyVehicleIds() or {}

        if isBales then
            self.txtOrderPreview1:setText(string.format("Fluxo: Recolher fardos da fazenda -> %s", destShort))
            self.txtOrderPreview2:setText("Automático: coleta fardos soltos pertencentes à fazenda.")
        elseif isSilo then
            local stored = math.floor(ADLogisticsService.getFarmStorageAmount(farmId, effectiveCropName))
            local estRev = best ~= nil and math.floor(stored * best.pricePerLiter) or 0
            local machText = ADFieldJobService.describeFleetMatch(farmId, "TRAILER", effectiveCropName, busy, nil)
            self.txtOrderPreview1:setText(string.format("Fluxo: Silo (%d L de %s) -> %s", stored, effectiveCropTitle, destShort))
            self.txtOrderPreview2:setText(string.format("Próx. carreta: %s | %s (%s/1k) -> ~%s",
                machText, best ~= nil and best.name or "-", ADUtils.formatMoney(price1k), ADUtils.formatMoney(estRev)))
        elseif isHarvestOnly then
            local machText = ADFieldJobService.describeFleetMatch(farmId, "HARVEST", effectiveCropName, busy, fieldObj)
            self.txtOrderPreview1:setText(string.format("Fluxo: Colher (%s) -> %s", effectiveCropTitle, destShort))
            self.txtOrderPreview2:setText(string.format("Próx. máq.: %s | Melhor venda: %s (%s/1k)",
                machText, best ~= nil and best.name or "-", ADUtils.formatMoney(price1k)))
        else
            local profile = ADConstants.getCropProfile(effectiveCropName)
            local estSeedL = math.floor(areaHa * profile.seedPerHa)
            local estFertL = math.floor(areaHa * profile.fertPerHa * (self.editSettings.doubleFertilize and 2 or 1))
            local estCost = (estSeedL * ADUtils.getSupplyUnitPrice("SEEDS")) + (estFertL * ADUtils.getSupplyUnitPrice("FERTILIZER"))
            local yieldMult = self.editSettings.doubleFertilize and 1.45 or 1.225
            local estYieldL = math.floor(areaHa * profile.yieldPerHa * yieldMult)
            local estRev = best ~= nil and math.floor(estYieldL * best.pricePerLiter) or 0
            local seasonTag = ADFieldJobService.canCropBePlantedNow(effectiveCropName) and "[Época OK]" or "[Fora de Época -> Aguardará]"
            local startRole = (fieldStatus ~= nil and fieldStatus.needsSoilPrep) and "SOIL_PREP" or "PLANT"
            local machText = ADFieldJobService.describeFleetMatch(farmId, startRole, effectiveCropName, busy, fieldObj)
            local flow = isPlantOnly
                and string.format("Plantar (%s) -> Fert.", effectiveCropTitle)
                or string.format("Preparo -> %s -> Fert. -> Colher -> %s", effectiveCropTitle, destShort)
            self.txtOrderPreview1:setText(string.format("Fluxo: %s | %s | Insumos ~%s", flow, seasonTag, ADUtils.formatMoney(estCost)))
            if isPlantOnly then
                self.txtOrderPreview2:setText(string.format("Próx. máq.: %s | Sementes ~%d L | Fert ~%d L", machText, estSeedL, estFertL))
            else
                self.txtOrderPreview2:setText(string.format("Próx. máq.: %s | Colheita ~%d L -> ~%s (%s)",
                    machText, estYieldL, ADUtils.formatMoney(estRev), best ~= nil and best.name or "-"))
            end
        end
    end

    local tpls = (AutoDirector ~= nil and AutoDirector.manager ~= nil) and AutoDirector.manager:getTemplates(farmId) or {}
    for i = 1, 4 do
        local btn = self["btnTpl" .. i]
        if btn ~= nil then
            local t = tpls[i]
            if t ~= nil then
                btn:setText(string.format("%d: %s%s", i, ADUtils.getFillTypeTitle(t.cropName), t.autoRepeat and " [R]" or ""))
            else
                btn:setText(string.format("%d: (vazio)", i))
            end
        end
    end
end

function ADDirectorScreen:refreshOrdersTab()
    if AutoDirector == nil or AutoDirector.manager == nil then return end
    local orders = AutoDirector.manager:getOrdersForFarm(ADUtils.getLocalFarmId())
    local perPage = 4
    local totalPages = math.max(1, math.ceil(#orders / perPage))
    self.ordersPage = ADUtils.clamp(self.ordersPage, 1, totalPages)
    if self.txtNoOrders ~= nil then self.txtNoOrders:setVisible(#orders == 0) end
    if self.txtPageInfo ~= nil then self.txtPageInfo:setText(string.format("%d / %d", self.ordersPage, totalPages)) end

    self.pageOrders = {}
    local startIdx = (self.ordersPage - 1) * perPage + 1
    for slot = 1, perPage do
        local row = self["orderRow" .. slot]
        local order = orders[startIdx + slot - 1]
        self.pageOrders[slot] = order
        if row ~= nil then
            if order == nil then
                row:setVisible(false)
            else
                row:setVisible(true)
                local fieldStr = order.fieldId > 0 and string.format("Campo %d", order.fieldId) or "Silo"
                local stateStr = ADUtils.getText("ad_state_" .. ADConstants.getStateName(order.state))
                local cropTitle = ADUtils.getFillTypeTitle(order.cropName)
                local totalCost = (order.seedCost or 0) + (order.fertilizerCost or 0) + (order.wageCost or 0) + (order.contractorCost or 0) + (order.freightCost or 0)
                local profit = (order.revenue or 0) - totalCost

                self["orderTitle" .. slot]:setText(string.format("#%d %s | %s - %s | %s (%d%%)",
                    order.id, order.workerName, fieldStr, cropTitle, stateStr, order.progress or 0))
                self["orderDetail" .. slot]:setText(string.format("Máquina: %s | %s",
                    tostring(order.activeVehicleName or "-"), tostring(order.lastNote or "-")))
                self["orderFinance" .. slot]:setText(string.format("Custo: %s | Receita: %s | %s: %s",
                    ADUtils.formatMoney(totalCost), ADUtils.formatMoney(order.revenue or 0), ADUtils.getText("ad_hud_profit"), ADUtils.formatMoney(profit)))

                local tpBtn = self["orderTp" .. slot]
                if tpBtn ~= nil then tpBtn:setVisible((order.activeVehicleId or 0) > 0) end
                local pauseBtn = self["orderPause" .. slot]
                if pauseBtn ~= nil then
                    local isPaused = order.state == ADConstants.STATE.PAUSED or order.state == ADConstants.STATE.ERROR
                    local canToggle = order.state ~= ADConstants.STATE.COMPLETED and order.state ~= ADConstants.STATE.CANCELLED
                    pauseBtn:setVisible(canToggle)
                    pauseBtn:setText(ADUtils.getText(isPaused and "ad_btn_resume" or "ad_btn_pause"))
                end
                local cancelBtn = self["orderCancel" .. slot]
                if cancelBtn ~= nil then
                    cancelBtn:setVisible(order.state ~= ADConstants.STATE.COMPLETED and order.state ~= ADConstants.STATE.CANCELLED)
                end
            end
        end
    end
end

function ADDirectorScreen:refreshFleetTab()
    if AutoDirector == nil or AutoDirector.manager == nil then return end
    local farmId = ADUtils.getLocalFarmId()
    local fleet = ADFieldJobService.getFleetSummary(farmId, AutoDirector.manager:getBusyVehicleIds())
    local function fmtRole(k)
        local r = fleet[k] or { idle = 0, total = 0 }
        local tag = r.total == 0 and "[FALTA]" or (r.idle > 0 and "[OK]" or "[OCUP.]")
        return string.format("%s: %d/%d %s", ADUtils.getText("ad_role_" .. k), r.idle, r.total, tag)
    end
    self.txtFleetPrep:setText(fmtRole("SOIL_PREP"))
    self.txtFleetPlant:setText(fmtRole("PLANT"))
    self.txtFleetFert:setText(fmtRole("FERTILIZE"))
    self.txtFleetWeed:setText(fmtRole("WEED"))
    self.txtFleetHarvest:setText(fmtRole("HARVEST"))
    self.txtFleetTrailer:setText(fmtRole("TRAILER"))

    local rank = AutoDirector.manager:getWorkerRanking(farmId)
    for i = 1, 5 do
        local ctrl = self["txtRank" .. i]
        if ctrl ~= nil then
            local w = rank[i]
            if w ~= nil then
                ctrl:setText(string.format("%d. %s | Lucro: R$ %s | %.1f ha (%d)", i, w.name, ADUtils.formatMoney(w.profit), w.ha, w.cycles))
            else
                ctrl:setText(i == 1 and "-" or "")
            end
        end
    end
end

function ADDirectorScreen:refreshFinanceTab()
    if AutoDirector == nil or AutoDirector.manager == nil then return end
    local farmId = ADUtils.getLocalFarmId()
    local market = ADLogisticsService.getMarketAndSiloSnapshot(farmId)
    for i = 1, 6 do
        local ctrl = self["txtMarket" .. i]
        if ctrl ~= nil then
            local m = market[i]
            ctrl:setText(m ~= nil and string.format("%s: %d L | R$ %s/1k (%s)", m.title, m.storedLiters, ADUtils.formatMoney(m.pricePer1000L), m.bestStation) or "")
        end
    end

    local totals = AutoDirector.manager:getFarmTotals(farmId)
    local husb = ADHusbandryService.getSummary(farmId)
    self.txtLoanStatus:setText(string.format("Dívida: R$ %s (%.1f%%/sem)", ADUtils.formatMoney(totals.loanBalance), ADConstants.LOAN_INTEREST_PCT))
    self.txtHusbandrySummary:setText(string.format("Currais: %d (%d baixo) | Estufas: %d | Cuidados: %d", husb.pensCount, husb.lowPensCount, husb.greenhousesCount, totals.careActions))
    self.txtFinanceLine1:setText(string.format("Ativas: %d | Ciclos: %d | Colhido: %d L | Fábricas: +R$ %s", totals.activeOrders, totals.completedCycles, math.floor(totals.totalHarvestLiters), ADUtils.formatMoney(totals.prodRev)))
    self.txtFinanceLine2:setText(string.format("Custo: R$ %s | Receita: R$ %s | Lucro Líquido: R$ %s", ADUtils.formatMoney(totals.totalCost), ADUtils.formatMoney(totals.totalRevenue), ADUtils.formatMoney(totals.netProfit)))
    self.txtFinanceLine3:setText(string.format("Manutenção/Combustível: R$ %s | Pecuária: R$ %s", ADUtils.formatMoney(totals.maintCost), ADUtils.formatMoney(totals.careCost)))
end

function ADDirectorScreen:refreshAdminTab()
    if AutoDirector == nil or AutoDirector.manager == nil then return end
    if self.txtWorldTime ~= nil then self.txtWorldTime:setText("Jogo: " .. ADAdminService.getCurrentDayAndTimeStr()) end
    local log = AutoDirector.manager.auditLog or {}
    for i = 1, 6 do
        local ctrl = self["txtAudit" .. i]
        if ctrl ~= nil then
            local a = log[i]
            ctrl:setText(a ~= nil and string.format("[%s] %s: %s", a.time or "", a.actor or "", a.text or "") or (i == 1 and "-" or ""))
        end
    end
end

function ADDirectorScreen:refreshSettingsTab()
    local s = self.editSettings
    local yn = function(v) return ADUtils.getText(v and "ad_bool_yes" or "ad_bool_no") end
    self.valMode:setText(ADUtils.getText("ad_mode_" .. ADConstants.getModeName(s.logisticsMode)))
    self.valMaxWorkers:setText(tostring(s.maxWorkers))
    self.valWage:setText(ADUtils.formatMoney(s.hourlyWage))
    self.valFreight:setText(tostring(s.freightPct) .. "%")
    self.valSubsidy:setText(tostring(s.subsidyPct or 0) .. "%")
    self.valContractor:setText(yn(s.allowContractor))
    self.valAutoRent:setText(yn(s.autoRent))
    self.valDoubleFert:setText(yn(s.doubleFertilize))
    self.valAutoWeed:setText(yn(s.autoWeed))
    self.valAutoLime:setText(yn(s.autoLime))
    self.valAutoMaint:setText(yn(s.autoMaintenance))
    self.valAutoAnimals:setText(yn(s.autoAnimals))
    self.valAutoProd:setText(yn(s.autoSellProductions))
    self.valAutoExpand:setText(yn(s.autoExpand))
    self.valRotation:setText(yn(s.cropRotation))
    self.valShowHud:setText(yn(s.showHud))
end

local function wrapIdx(idx, delta, count)
    if count <= 0 then return 1 end
    return ((idx - 1 + delta) % count) + 1
end

local function getCurrentVehicleId()
    if g_currentMission ~= nil and g_currentMission.controlledVehicle ~= nil then
        return g_currentMission.controlledVehicle.id or 0
    end
    return 0
end

-- Navigation
function ADDirectorScreen:onClickClose() g_gui:showGui("") end
function ADDirectorScreen:onClickBack() g_gui:showGui("") end
function ADDirectorScreen:onClickTabAuto() self:switchTab(0) end
function ADDirectorScreen:onClickTabNew() self:switchTab(1) end
function ADDirectorScreen:onClickTabOrders() self:switchTab(2) end
function ADDirectorScreen:onClickTabFleet() self:switchTab(3) end
function ADDirectorScreen:onClickTabFinance() self:switchTab(4) end
function ADDirectorScreen:onClickTabAdmin() self:switchTab(5) end
function ADDirectorScreen:onClickTabSettings() self:switchTab(6) end

-- Auto (Caseiro) tab
function ADDirectorScreen:onClickBuildCompleteFarm()
    ADAutopilotEvent.send(ADUtils.getLocalFarmId(), ADConstants.AUTO_ACTION.BUILD_COMPLETE_FARM, 0)
    self:refreshAutoTab()
    self:showFeedback("Comprando máquinas faltantes (com plataforma) e iniciando NPCs reais!")
end
function ADDirectorScreen:onClickToggleCaseiro()
    local farmId = ADUtils.getLocalFarmId()
    ADAutopilotEvent.send(farmId, ADConstants.AUTO_ACTION.TOGGLE_CASEIRO, 0)
    self:refreshAutoTab()
    local on = (AutoDirector ~= nil and AutoDirector.manager ~= nil and AutoDirector.manager:getFarmSettings(farmId).caseiroEnabled)
    self:showFeedback(on and "Caseiro LIGADO! NPCs reais assumindo seus campos." or "Caseiro DESLIGADO.")
end
function ADDirectorScreen:onClickGoalBalanced()
    ADAutopilotEvent.send(ADUtils.getLocalFarmId(), ADConstants.AUTO_ACTION.SET_CASEIRO_GOAL, ADConstants.CASEIRO_GOAL.BALANCED)
    self:refreshAutoTab()
    self:showFeedback("Estratégia: Guardar colheita no Silo da Fazenda.")
end
function ADDirectorScreen:onClickGoalProfit()
    ADAutopilotEvent.send(ADUtils.getLocalFarmId(), ADConstants.AUTO_ACTION.SET_CASEIRO_GOAL, ADConstants.CASEIRO_GOAL.PROFIT)
    self:refreshAutoTab()
    self:showFeedback("Estratégia: Guardar no Silo e vender no Pico de Preço.")
end
function ADDirectorScreen:onClickGoalExpand()
    ADAutopilotEvent.send(ADUtils.getLocalFarmId(), ADConstants.AUTO_ACTION.SET_CASEIRO_GOAL, ADConstants.CASEIRO_GOAL.EXPAND)
    self:refreshAutoTab()
    self:showFeedback("Estratégia: Vender agora e comprar novas terras automaticamente.")
end

-- New order tab
function ADDirectorScreen:onClickFieldPrev()
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO or self.cycleIdx == ADConstants.CYCLE.BALE_AND_COLLECT then return end
    self.fieldIdx = wrapIdx(self.fieldIdx, -1, #self.fields)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickFieldNext()
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO or self.cycleIdx == ADConstants.CYCLE.BALE_AND_COLLECT then return end
    self.fieldIdx = wrapIdx(self.fieldIdx, 1, #self.fields)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCropPrev()
    if self.cycleIdx == ADConstants.CYCLE.HARVEST_ONLY or self.cycleIdx == ADConstants.CYCLE.BALE_AND_COLLECT then return end
    self.cropIdx = wrapIdx(self.cropIdx, -1, #self.crops)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCropNext()
    if self.cycleIdx == ADConstants.CYCLE.HARVEST_ONLY or self.cycleIdx == ADConstants.CYCLE.BALE_AND_COLLECT then return end
    self.cropIdx = wrapIdx(self.cropIdx, 1, #self.crops)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCyclePrev()
    self.cycleIdx = wrapIdx(self.cycleIdx, -1, 5)
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = ADConstants.SELL.SELL_NOW
    end
    if self.cycleIdx ~= ADConstants.CYCLE.FULL_CYCLE then
        self.autoRepeat = false
    end
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCycleNext()
    self.cycleIdx = wrapIdx(self.cycleIdx, 1, 5)
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = ADConstants.SELL.SELL_NOW
    end
    if self.cycleIdx ~= ADConstants.CYCLE.FULL_CYCLE then
        self.autoRepeat = false
    end
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickSellPrev()
    if self.cycleIdx == ADConstants.CYCLE.PLANT_ONLY then return end
    self.sellIdx = wrapIdx(self.sellIdx, -1, 3)
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = wrapIdx(self.sellIdx, -1, 3)
    end
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickSellNext()
    if self.cycleIdx == ADConstants.CYCLE.PLANT_ONLY then return end
    self.sellIdx = wrapIdx(self.sellIdx, 1, 3)
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = wrapIdx(self.sellIdx, 1, 3)
    end
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickWorkerPrev() self.workerIdx = wrapIdx(self.workerIdx, -1, #self.workerOptions); self:refreshNewOrderTab() end
function ADDirectorScreen:onClickWorkerNext() self.workerIdx = wrapIdx(self.workerIdx, 1, #self.workerOptions); self:refreshNewOrderTab() end

function ADDirectorScreen:onClickRepeatToggle()
    if self.cycleIdx ~= ADConstants.CYCLE.FULL_CYCLE then return end
    self.autoRepeat = not self.autoRepeat
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickSaveTemplate()
    local crop = self.crops[self.cropIdx]
    if crop ~= nil then
        local sell = self.sellIdx
        if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and sell == ADConstants.SELL.STORE_ONLY then
            sell = ADConstants.SELL.SELL_NOW
        end
        local rep = (self.cycleIdx == ADConstants.CYCLE.FULL_CYCLE) and self.autoRepeat or false
        ADTemplateEvent.send(ADUtils.getLocalFarmId(), ADConstants.TEMPLATE_ACTION.SAVE, 0, crop.name, self.cycleIdx, sell, rep)
        self:showFeedback("Template salvo!")
    end
end

function ADDirectorScreen:applyTemplate(idx)
    local tpls = AutoDirector.manager:getTemplates(ADUtils.getLocalFarmId())
    local t = tpls[idx]
    if t == nil then return end
    for i, c in ipairs(self.crops) do
        if string.upper(c.name) == string.upper(t.cropName) then self.cropIdx = i; break end
    end
    self.cycleIdx = t.cycleType or 1
    self.sellIdx = t.sellStrategy or 1
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = ADConstants.SELL.SELL_NOW
    end
    self.autoRepeat = (self.cycleIdx == ADConstants.CYCLE.FULL_CYCLE) and (t.autoRepeat == true) or false
    self:refreshNewOrderTab()
    self:showFeedback(string.format("Template %d aplicado!", idx))
end

function ADDirectorScreen:onClickApplyTpl1() self:applyTemplate(1) end
function ADDirectorScreen:onClickApplyTpl2() self:applyTemplate(2) end
function ADDirectorScreen:onClickApplyTpl3() self:applyTemplate(3) end
function ADDirectorScreen:onClickApplyTpl4() self:applyTemplate(4) end

function ADDirectorScreen:onClickCreateOrder()
    local farmId = ADUtils.getLocalFarmId()
    local fieldId = 0
    local crop = self.crops[self.cropIdx]
    local cropName = crop ~= nil and crop.name or "WHEAT"
    local cropTitle = crop ~= nil and crop.title or cropName

    if self.cycleIdx ~= ADConstants.CYCLE.SELL_FROM_SILO and self.cycleIdx ~= ADConstants.CYCLE.BALE_AND_COLLECT then
        if #self.fields == 0 then self:showFeedback(ADUtils.getText("ad_msg_no_fields")); return end
        local selField = self.fields[self.fieldIdx]
        fieldId = selField.fieldId
        if self.cycleIdx == ADConstants.CYCLE.HARVEST_ONLY then
            if selField.status ~= nil and selField.status.hasCrop and selField.status.cropName ~= nil then
                cropName = string.upper(selField.status.cropName)
                cropTitle = selField.status.cropTitle
            else
                self:showFeedback(ADUtils.getText("ad_msg_field_empty"))
                return
            end
        end
    end

    local sellStrategy = self.sellIdx
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and sellStrategy == ADConstants.SELL.STORE_ONLY then
        sellStrategy = ADConstants.SELL.SELL_NOW
    end
    local autoRepeat = (self.cycleIdx == ADConstants.CYCLE.FULL_CYCLE) and self.autoRepeat or false
    local worker = self.workerOptions[self.workerIdx] or "AUTO"

    local order, err = ADCreateOrderEvent.send(farmId, fieldId, cropName, self.cycleIdx, sellStrategy, worker, autoRepeat)
    if err ~= nil then
        self:showFeedback(ADUtils.getText("ad_msg_" .. err, err))
    else
        local label = fieldId > 0 and string.format("Campo %d", fieldId) or "Fazenda"
        self:showFeedback(order ~= nil and ADUtils.formatText("ad_msg_order_created", order.id, label, cropTitle) or ADUtils.formatText("ad_msg_order_sent", label, cropTitle))
        self:switchTab(2)
    end
end

-- Orders tab
function ADDirectorScreen:handleTpSlot(slot)
    local order = self.pageOrders[slot]
    if order ~= nil and (order.activeVehicleId or 0) > 0 then
        g_gui:showGui("")
        ADFleetService.teleportToVehicle(order.activeVehicleId)
    end
end

function ADDirectorScreen:handlePauseSlot(slot)
    local order = self.pageOrders[slot]
    if order == nil then return end
    local action = (order.state == ADConstants.STATE.PAUSED or order.state == ADConstants.STATE.ERROR) and ADConstants.ACTION.RESUME or ADConstants.ACTION.PAUSE
    ADOrderActionEvent.send(ADUtils.getLocalFarmId(), order.id, action)
end

function ADDirectorScreen:handleCancelSlot(slot)
    local order = self.pageOrders[slot]
    if order == nil then return end
    ADOrderActionEvent.send(ADUtils.getLocalFarmId(), order.id, ADConstants.ACTION.CANCEL)
end

function ADDirectorScreen:onClickOrderTp1() self:handleTpSlot(1) end
function ADDirectorScreen:onClickOrderTp2() self:handleTpSlot(2) end
function ADDirectorScreen:onClickOrderTp3() self:handleTpSlot(3) end
function ADDirectorScreen:onClickOrderTp4() self:handleTpSlot(4) end
function ADDirectorScreen:onClickOrderPause1() self:handlePauseSlot(1) end
function ADDirectorScreen:onClickOrderPause2() self:handlePauseSlot(2) end
function ADDirectorScreen:onClickOrderPause3() self:handlePauseSlot(3) end
function ADDirectorScreen:onClickOrderPause4() self:handlePauseSlot(4) end
function ADDirectorScreen:onClickOrderCancel1() self:handleCancelSlot(1) end
function ADDirectorScreen:onClickOrderCancel2() self:handleCancelSlot(2) end
function ADDirectorScreen:onClickOrderCancel3() self:handleCancelSlot(3) end
function ADDirectorScreen:onClickOrderCancel4() self:handleCancelSlot(4) end
function ADDirectorScreen:onClickOrdersPrevPage() self.ordersPage = math.max(1, self.ordersPage - 1); self:refreshOrdersTab() end
function ADDirectorScreen:onClickOrdersNextPage() self.ordersPage = self.ordersPage + 1; self:refreshOrdersTab() end
function ADDirectorScreen:onClickPauseAll() ADOrderActionEvent.send(ADUtils.getLocalFarmId(), 0, ADConstants.ACTION.PAUSE_ALL) end
function ADDirectorScreen:onClickResumeAll() ADOrderActionEvent.send(ADUtils.getLocalFarmId(), 0, ADConstants.ACTION.RESUME_ALL) end
function ADDirectorScreen:onClickClearDone() ADOrderActionEvent.send(ADUtils.getLocalFarmId(), 0, ADConstants.ACTION.CLEAR_DONE) end

-- Fleet tab
function ADDirectorScreen:onClickChauffeurShop() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.CHAUFFEUR_SHOP, getCurrentVehicleId(), 0); self.txtFleetFeedback:setText("Motorista indo para a Loja!") end
function ADDirectorScreen:onClickChauffeurSilo() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.CHAUFFEUR_SILO, getCurrentVehicleId(), 0); self.txtFleetFeedback:setText("Motorista indo para o Silo!") end
function ADDirectorScreen:onClickFollowToggle() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.FOLLOW_TOGGLE, getCurrentVehicleId(), 0); self.txtFleetFeedback:setText("Comboio alternado.") end
function ADDirectorScreen:onClickParkIdle() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.PARK_IDLE, 0, 0); self.txtFleetFeedback:setText("Enviando ociosos para a garagem!") end
function ADDirectorScreen:onClickSpeed18() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.SET_SPEED, 0, 18); self.txtFleetFeedback:setText("Velocidade: 18 km/h") end
function ADDirectorScreen:onClickSpeed32() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.SET_SPEED, 0, 32); self.txtFleetFeedback:setText("Velocidade: 32 km/h") end
function ADDirectorScreen:onClickSpeed50() ADFleetEvent.send(ADUtils.getLocalFarmId(), ADConstants.FLEET_ACTION.SET_SPEED, 0, 50); self.txtFleetFeedback:setText("Velocidade: 50 km/h") end
function ADDirectorScreen:onClickToggleRoutes3D()
    if ADRouteSystem ~= nil then
        local _, label = ADRouteSystem.cycleVisMode()
        if self.txtFleetFeedback ~= nil then
            self.txtFleetFeedback:setText("Linhas 3D: " .. tostring(label))
        end
    end
end

-- Finance tab
function ADDirectorScreen:onClickLoanBorrow() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.LOAN_BORROW, 100000) end
function ADDirectorScreen:onClickLoanRepay() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.LOAN_REPAY, 100000) end
function ADDirectorScreen:onClickLoanSettle() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.LOAN_SETTLE, 0) end
function ADDirectorScreen:onClickBuyField() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.BUY_CHEAPEST_FIELD, 0) end
function ADDirectorScreen:onClickSellProds() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.SELL_PRODUCTIONS_NOW, 0) end

-- Admin tab
function ADDirectorScreen:onClickMoneyAdd10k() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.ADD_MONEY, 10000); self:showFeedback("+R$ 10.000") end
function ADDirectorScreen:onClickMoneyAdd100k() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.ADD_MONEY, 100000); self:showFeedback("+R$ 100.000") end
function ADDirectorScreen:onClickMoneyAdd1M() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.ADD_MONEY, 1000000); self:showFeedback("+R$ 1.000.000") end
function ADDirectorScreen:onClickMoneySub10k() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.ADD_MONEY, -10000); self:showFeedback("-R$ 10.000") end
function ADDirectorScreen:onClickMoneySub100k() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.ADD_MONEY, -100000); self:showFeedback("-R$ 100.000") end
function ADDirectorScreen:onClickUnlockAchievements() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.UNLOCK_ACHIEVEMENTS, 0); self:showFeedback("Conquistas disparadas!") end
function ADDirectorScreen:onClickTimeAdd1h() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_ADD_HOURS, 1) end
function ADDirectorScreen:onClickTimeAdd6h() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_ADD_HOURS, 6) end
function ADDirectorScreen:onClickSkipNight() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_SKIP_NIGHT, 0) end
function ADDirectorScreen:onClickWeatherSun() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.WEATHER_SUN, 0) end
function ADDirectorScreen:onClickWeatherRain() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.WEATHER_RAIN, 0) end
function ADDirectorScreen:onClickScale1() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_SET_SCALE, 1) end
function ADDirectorScreen:onClickScale5() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_SET_SCALE, 5) end
function ADDirectorScreen:onClickScale30() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_SET_SCALE, 30) end
function ADDirectorScreen:onClickScale120() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.TIME_SET_SCALE, 120) end
function ADDirectorScreen:onClickClearAlerts() ADAdminEvent.send(ADUtils.getLocalFarmId(), ADConstants.ADMIN_ACTION.CLEAR_ALERTS, 0) end

-- Settings tab
function ADDirectorScreen:onClickModePrev() self.editSettings.logisticsMode = wrapIdx(self.editSettings.logisticsMode, -1, 3); self:refreshSettingsTab() end
function ADDirectorScreen:onClickModeNext() self.editSettings.logisticsMode = wrapIdx(self.editSettings.logisticsMode, 1, 3); self:refreshSettingsTab() end
function ADDirectorScreen:onClickMaxWorkersPrev() self.editSettings.maxWorkers = ADUtils.clamp(self.editSettings.maxWorkers - 1, 1, 20); self:refreshSettingsTab() end
function ADDirectorScreen:onClickMaxWorkersNext() self.editSettings.maxWorkers = ADUtils.clamp(self.editSettings.maxWorkers + 1, 1, 20); self:refreshSettingsTab() end
function ADDirectorScreen:onClickWagePrev() self.editSettings.hourlyWage = ADUtils.clamp(self.editSettings.hourlyWage - 200, 0, 50000); self:refreshSettingsTab() end
function ADDirectorScreen:onClickWageNext() self.editSettings.hourlyWage = ADUtils.clamp(self.editSettings.hourlyWage + 200, 0, 50000); self:refreshSettingsTab() end
function ADDirectorScreen:onClickFreightPrev() self.editSettings.freightPct = ADUtils.clamp(self.editSettings.freightPct - 1, 0, 30); self:refreshSettingsTab() end
function ADDirectorScreen:onClickFreightNext() self.editSettings.freightPct = ADUtils.clamp(self.editSettings.freightPct + 1, 0, 30); self:refreshSettingsTab() end
function ADDirectorScreen:onClickSubsidyPrev() self.editSettings.subsidyPct = ADUtils.clamp((self.editSettings.subsidyPct or 0) - 5, 0, 50); self:refreshSettingsTab() end
function ADDirectorScreen:onClickSubsidyNext() self.editSettings.subsidyPct = ADUtils.clamp((self.editSettings.subsidyPct or 0) + 5, 0, 50); self:refreshSettingsTab() end
function ADDirectorScreen:onClickContractorToggle() self.editSettings.allowContractor = not self.editSettings.allowContractor; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoRentToggle() self.editSettings.autoRent = not self.editSettings.autoRent; self:refreshSettingsTab() end
function ADDirectorScreen:onClickDoubleFertToggle() self.editSettings.doubleFertilize = not self.editSettings.doubleFertilize; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoWeedToggle() self.editSettings.autoWeed = not self.editSettings.autoWeed; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoLimeToggle() self.editSettings.autoLime = not self.editSettings.autoLime; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoMaintToggle() self.editSettings.autoMaintenance = not self.editSettings.autoMaintenance; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoAnimalsToggle() self.editSettings.autoAnimals = not self.editSettings.autoAnimals; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoProdToggle() self.editSettings.autoSellProductions = not self.editSettings.autoSellProductions; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoExpandToggle() self.editSettings.autoExpand = not self.editSettings.autoExpand; self:refreshSettingsTab() end
function ADDirectorScreen:onClickRotationToggle() self.editSettings.cropRotation = not self.editSettings.cropRotation; self:refreshSettingsTab() end
function ADDirectorScreen:onClickHudToggle() self.editSettings.showHud = not self.editSettings.showHud; self:refreshSettingsTab() end

function ADDirectorScreen:onClickSaveSettings()
    ADSettingsEvent.send(ADUtils.getLocalFarmId(), self.editSettings)
    if self.txtSettingsFeedback ~= nil then
        self.txtSettingsFeedback:setText(ADUtils.getText("ad_msg_settings_saved"))
    end
end
