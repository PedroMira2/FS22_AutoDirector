-- =============================================================================
-- FS22_AutoDirector - DirectorScreen.lua (v1.2)
-- Controller for the 4-tab management dashboard:
--   1. Nova Ordem (with live economics & seasonal window preview)
--   2. Ordens Ativas (pagination + Pause All / Resume All)
--   3. Frota & Finanças (equipment readiness, silo/market prices, husbandry, P&L)
--   4. Configurações (10 per-farm controls synced across multiplayer)
-- =============================================================================

ADDirectorScreen = {}
ADDirectorScreen.instance = nil
local ADDirectorScreen_mt = Class(ADDirectorScreen, ScreenElement)

ADDirectorScreen.CONTROLS = {
    "tabBtnNew", "tabBtnOrders", "tabBtnFleet", "tabBtnSettings",
    "panelNew", "panelOrders", "panelFleet", "panelSettings",
    "valField", "txtFieldStatus", "valCrop", "valCycle", "valSell", "valWorker", "valRepeat",
    "txtOrderPreview1", "txtOrderPreview2", "txtFeedback",
    "txtNoOrders", "txtPageInfo",
    "orderRow1", "orderTitle1", "orderDetail1", "orderFinance1", "orderPause1", "orderCancel1",
    "orderRow2", "orderTitle2", "orderDetail2", "orderFinance2", "orderPause2", "orderCancel2",
    "orderRow3", "orderTitle3", "orderDetail3", "orderFinance3", "orderPause3", "orderCancel3",
    "orderRow4", "orderTitle4", "orderDetail4", "orderFinance4", "orderPause4", "orderCancel4",
    "txtFleetPrep", "txtFleetPlant", "txtFleetFert", "txtFleetWeed", "txtFleetHarvest", "txtFleetTrailer",
    "txtMarket1", "txtMarket2", "txtMarket3", "txtMarket4", "txtMarket5", "txtMarket6",
    "txtFinanceLine1", "txtFinanceLine2", "txtHusbandrySummary",
    "valMode", "valMaxWorkers", "valWage", "valFreight", "valContractor",
    "valDoubleFert", "valAutoWeed", "valAutoMaint", "valAutoAnimals", "valShowHud",
    "txtSettingsFeedback",
}

function ADDirectorScreen.new(target, custom_mt)
    local self = ScreenElement.new(target, custom_mt or ADDirectorScreen_mt)
    self:registerControls(ADDirectorScreen.CONTROLS)

    self.isOpen = false
    self.activeTab = 1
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
        logisticsMode = ADConstants.MODE.HYBRID,
        maxWorkers = ADConstants.DEFAULT_MAX_WORKERS,
        hourlyWage = ADConstants.DEFAULT_HOURLY_WAGE,
        freightPct = ADConstants.DEFAULT_FREIGHT_PCT,
        allowContractor = false,
        doubleFertilize = true,
        autoWeed = true,
        autoMaintenance = true,
        autoAnimals = true,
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
    self:switchTab(self.activeTab or 1)
    self:refreshView()
end

function ADDirectorScreen:onClose()
    ADDirectorScreen:superClass().onClose(self)
    self.isOpen = false
end

function ADDirectorScreen:showFeedback(msg)
    if self.txtFeedback ~= nil then
        self.txtFeedback:setText(tostring(msg or ""))
    end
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
        self.editSettings = {
            logisticsMode = s.logisticsMode,
            maxWorkers = s.maxWorkers,
            hourlyWage = s.hourlyWage,
            freightPct = s.freightPct,
            allowContractor = s.allowContractor,
            doubleFertilize = s.doubleFertilize ~= false,
            autoWeed = s.autoWeed ~= false,
            autoMaintenance = s.autoMaintenance ~= false,
            autoAnimals = s.autoAnimals ~= false,
            showHud = s.showHud,
        }
    end
end

local function setTabHighlight(btn, isActive)
    if btn ~= nil and btn.applyProfile ~= nil then
        pcall(btn.applyProfile, btn, isActive and "adTabActive" or "adTabButton")
    end
end

function ADDirectorScreen:switchTab(tabIndex)
    self.activeTab = tabIndex
    if self.panelNew ~= nil then self.panelNew:setVisible(tabIndex == 1) end
    if self.panelOrders ~= nil then self.panelOrders:setVisible(tabIndex == 2) end
    if self.panelFleet ~= nil then self.panelFleet:setVisible(tabIndex == 3) end
    if self.panelSettings ~= nil then self.panelSettings:setVisible(tabIndex == 4) end

    setTabHighlight(self.tabBtnNew, tabIndex == 1)
    setTabHighlight(self.tabBtnOrders, tabIndex == 2)
    setTabHighlight(self.tabBtnFleet, tabIndex == 3)
    setTabHighlight(self.tabBtnSettings, tabIndex == 4)

    self:refreshView()
end

function ADDirectorScreen:refreshView()
    if self.activeTab == 1 then
        self:refreshNewOrderTab()
    elseif self.activeTab == 2 then
        self:refreshOrdersTab()
    elseif self.activeTab == 3 then
        self:refreshFleetTab()
    elseif self.activeTab == 4 then
        self:refreshSettingsTab()
    end
end

function ADDirectorScreen:refreshNewOrderTab()
    local farmId = ADUtils.getLocalFarmId()
    local cycle = self.cycleIdx
    local isSilo = (cycle == ADConstants.CYCLE.SELL_FROM_SILO)
    local isPlantOnly = (cycle == ADConstants.CYCLE.PLANT_ONLY)
    local isHarvestOnly = (cycle == ADConstants.CYCLE.HARVEST_ONLY)
    local isFullCycle = (cycle == ADConstants.CYCLE.FULL_CYCLE)

    -- Never allow STORE_ONLY when selling from the silo
    if isSilo and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = ADConstants.SELL.SELL_NOW
    end
    -- Auto-repeat only applies to FULL_CYCLE
    if not isFullCycle and self.autoRepeat then
        self.autoRepeat = false
    end

    local selectedField = nil
    local areaHa = 1.0
    local fieldObj = nil
    local fieldStatus = nil
    if #self.fields > 0 and not isSilo then
        selectedField = self.fields[self.fieldIdx]
        areaHa = selectedField.areaHa or 1.0
        fieldObj = ADFieldJobService.getFieldById(selectedField.fieldId)
        fieldStatus = selectedField.status
    end

    if self.valField ~= nil then
        if isSilo then
            self.valField:setText(ADUtils.getText("ad_msg_na_silo"))
            if self.txtFieldStatus ~= nil then
                self.txtFieldStatus:setText(ADUtils.getText("ad_label_field_info") .. " " .. ADUtils.getText("ad_msg_na_silo"))
            end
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
                self.txtFieldStatus:setText(ADUtils.getText("ad_label_field_info") .. " " .. desc)
            end
        else
            self.valField:setText("-")
            if self.txtFieldStatus ~= nil then
                self.txtFieldStatus:setText(ADUtils.getText("ad_msg_no_fields"))
            end
        end
    end

    local crop = self.crops[self.cropIdx]
    local effectiveCropName = crop ~= nil and crop.name or "WHEAT"
    local effectiveCropTitle = crop ~= nil and crop.title or "-"

    if isHarvestOnly and fieldStatus ~= nil then
        if fieldStatus.hasCrop and fieldStatus.cropName ~= nil then
            effectiveCropName = string.upper(fieldStatus.cropName)
            effectiveCropTitle = fieldStatus.cropTitle
            if self.valCrop ~= nil then
                self.valCrop:setText(ADUtils.formatText("ad_msg_detected_crop", fieldStatus.cropTitle))
            end
        else
            if self.valCrop ~= nil then
                self.valCrop:setText(ADUtils.getText("ad_msg_field_empty"))
            end
        end
    elseif self.valCrop ~= nil and crop ~= nil then
        if isSilo then
            local stored = math.floor(ADLogisticsService.getFarmStorageAmount(farmId, crop.name))
            self.valCrop:setText(string.format("%s (%d L)", crop.title, stored))
        else
            self.valCrop:setText(crop.title)
        end
    end

    if self.valCycle ~= nil then
        self.valCycle:setText(ADUtils.getText("ad_cycle_" .. ADConstants.getCycleName(cycle)))
    end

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

        if isSilo then
            local stored = math.floor(ADLogisticsService.getFarmStorageAmount(farmId, effectiveCropName))
            local estRev = best ~= nil and math.floor(stored * best.pricePerLiter) or 0
            local machText = ADFieldJobService.describeFleetMatch(farmId, "TRAILER", effectiveCropName, busy, nil)
            self.txtOrderPreview1:setText(string.format("Fluxo: Silo (%d L de %s) -> %s", stored, effectiveCropTitle, destShort))
            self.txtOrderPreview2:setText(string.format("Próx. carreta: %s  |  %s (%s/1k) -> ~%s",
                machText, best ~= nil and best.name or "-", ADUtils.formatMoney(price1k), ADUtils.formatMoney(estRev)))
        elseif isHarvestOnly then
            local machText = ADFieldJobService.describeFleetMatch(farmId, "HARVEST", effectiveCropName, busy, fieldObj)
            self.txtOrderPreview1:setText(string.format("Fluxo: Colher (%s) -> %s", effectiveCropTitle, destShort))
            self.txtOrderPreview2:setText(string.format("Próx. máq.: %s  |  Melhor venda: %s (%s/1k)",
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

            local startRole = "PLANT"
            if fieldStatus ~= nil and fieldStatus.needsSoilPrep then
                startRole = "SOIL_PREP"
            end
            local machText = ADFieldJobService.describeFleetMatch(farmId, startRole, effectiveCropName, busy, fieldObj)

            local flow
            if isPlantOnly then
                flow = string.format("Plantar (%s) -> Fert.", effectiveCropTitle)
            else
                flow = string.format("Preparo -> %s -> Fert. -> Colher -> %s", effectiveCropTitle, destShort)
            end

            self.txtOrderPreview1:setText(string.format("Fluxo: %s  |  %s  |  Insumos ~%s", flow, seasonTag, ADUtils.formatMoney(estCost)))
            if isPlantOnly then
                self.txtOrderPreview2:setText(string.format("Próx. máq.: %s  |  Sementes ~%d L | Fert ~%d L", machText, estSeedL, estFertL))
            else
                self.txtOrderPreview2:setText(string.format("Próx. máq.: %s  |  Colheita ~%d L -> ~%s (%s)",
                    machText, estYieldL, ADUtils.formatMoney(estRev), best ~= nil and best.name or "-"))
            end
        end
    end
end

function ADDirectorScreen:refreshOrdersTab()
    if AutoDirector == nil or AutoDirector.manager == nil then
        return
    end
    local farmId = ADUtils.getLocalFarmId()
    local orders = AutoDirector.manager:getOrdersForFarm(farmId)
    local perPage = 4
    local totalPages = math.max(1, math.ceil(#orders / perPage))
    self.ordersPage = ADUtils.clamp(self.ordersPage, 1, totalPages)

    if self.txtNoOrders ~= nil then
        self.txtNoOrders:setVisible(#orders == 0)
    end
    if self.txtPageInfo ~= nil then
        self.txtPageInfo:setText(string.format("%d / %d", self.ordersPage, totalPages))
    end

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

                self["orderTitle" .. slot]:setText(string.format("#%d %s  |  %s - %s  |  %s (%d%%)",
                    order.id, order.workerName, fieldStr, cropTitle, stateStr, order.progress or 0))
                self["orderDetail" .. slot]:setText(string.format("Máquina: %s  |  Nota: %s",
                    tostring(order.activeVehicleName or "-"), tostring(order.lastNote or "-")))
                self["orderFinance" .. slot]:setText(string.format("Custo: %s  |  Receita: %s  |  %s: %s",
                    ADUtils.formatMoney(totalCost),
                    ADUtils.formatMoney(order.revenue or 0),
                    ADUtils.getText("ad_hud_profit"),
                    ADUtils.formatMoney(profit)))

                local pauseBtn = self["orderPause" .. slot]
                if pauseBtn ~= nil then
                    local isPaused = order.state == ADConstants.STATE.PAUSED or order.state == ADConstants.STATE.ERROR
                    local canToggle = order.state ~= ADConstants.STATE.COMPLETED and order.state ~= ADConstants.STATE.CANCELLED
                    pauseBtn:setVisible(canToggle)
                    pauseBtn:setText(ADUtils.getText(isPaused and "ad_btn_resume" or "ad_btn_pause"))
                end
                local cancelBtn = self["orderCancel" .. slot]
                if cancelBtn ~= nil then
                    local canCancel = order.state ~= ADConstants.STATE.COMPLETED and order.state ~= ADConstants.STATE.CANCELLED
                    cancelBtn:setVisible(canCancel)
                end
            end
        end
    end
end

function ADDirectorScreen:refreshFleetTab()
    if AutoDirector == nil or AutoDirector.manager == nil then
        return
    end
    local farmId = ADUtils.getLocalFarmId()
    local busy = AutoDirector.manager:getBusyVehicleIds()
    local fleet = ADFieldJobService.getFleetSummary(farmId, busy)

    local function fmtRole(roleKey)
        local r = fleet[roleKey] or { idle = 0, total = 0 }
        local tag = r.total == 0 and "[FALTA]" or (r.idle > 0 and "[OK]" or "[OCUPADO]")
        return string.format("%s: %d / %d  %s", ADUtils.getText("ad_role_" .. roleKey), r.idle, r.total, tag)
    end

    if self.txtFleetPrep ~= nil then self.txtFleetPrep:setText(fmtRole("SOIL_PREP")) end
    if self.txtFleetPlant ~= nil then self.txtFleetPlant:setText(fmtRole("PLANT")) end
    if self.txtFleetFert ~= nil then self.txtFleetFert:setText(fmtRole("FERTILIZE")) end
    if self.txtFleetWeed ~= nil then self.txtFleetWeed:setText(fmtRole("WEED")) end
    if self.txtFleetHarvest ~= nil then self.txtFleetHarvest:setText(fmtRole("HARVEST")) end
    if self.txtFleetTrailer ~= nil then self.txtFleetTrailer:setText(fmtRole("TRAILER")) end

    local market = ADLogisticsService.getMarketAndSiloSnapshot(farmId)
    for i = 1, 6 do
        local ctrl = self["txtMarket" .. i]
        if ctrl ~= nil then
            local m = market[i]
            if m ~= nil then
                ctrl:setText(string.format("%s: %d L  |  R$ %s/1k (%s)",
                    m.title, m.storedLiters, ADUtils.formatMoney(m.pricePer1000L), m.bestStation))
            else
                ctrl:setText("")
            end
        end
    end

    local totals = AutoDirector.manager:getFarmTotals(farmId)
    local husb = ADHusbandryService.getSummary(farmId)
    if self.txtFinanceLine1 ~= nil then
        self.txtFinanceLine1:setText(string.format("Ordens Ativas: %d  |  Ciclos: %d  |  Colhido: %d L  |  Comb./Reparo: R$ %s",
            totals.activeOrders, totals.completedCycles, math.floor(totals.totalHarvestLiters), ADUtils.formatMoney(totals.maintCost)))
    end
    if self.txtFinanceLine2 ~= nil then
        self.txtFinanceLine2:setText(string.format("Custo Total: R$ %s   |   Receita Total: R$ %s   |   Lucro Líquido: R$ %s",
            ADUtils.formatMoney(totals.totalCost),
            ADUtils.formatMoney(totals.totalRevenue),
            ADUtils.formatMoney(totals.netProfit)))
    end
    if self.txtHusbandrySummary ~= nil then
        self.txtHusbandrySummary:setText(string.format("Pecuária & Estufas: %d currais (%d c/ estoque baixo) | %d estufas | Cuidados auto: %d (R$ %s)",
            husb.pensCount, husb.lowPensCount, husb.greenhousesCount, totals.careActions, ADUtils.formatMoney(totals.careCost)))
    end
end

function ADDirectorScreen:refreshSettingsTab()
    local s = self.editSettings
    local yesNo = function(v) return ADUtils.getText(v and "ad_bool_yes" or "ad_bool_no") end
    if self.valMode ~= nil then self.valMode:setText(ADUtils.getText("ad_mode_" .. ADConstants.getModeName(s.logisticsMode))) end
    if self.valMaxWorkers ~= nil then self.valMaxWorkers:setText(tostring(s.maxWorkers)) end
    if self.valWage ~= nil then self.valWage:setText(ADUtils.formatMoney(s.hourlyWage)) end
    if self.valFreight ~= nil then self.valFreight:setText(tostring(s.freightPct) .. "%") end
    if self.valContractor ~= nil then self.valContractor:setText(yesNo(s.allowContractor)) end
    if self.valDoubleFert ~= nil then self.valDoubleFert:setText(yesNo(s.doubleFertilize)) end
    if self.valAutoWeed ~= nil then self.valAutoWeed:setText(yesNo(s.autoWeed)) end
    if self.valAutoMaint ~= nil then self.valAutoMaint:setText(yesNo(s.autoMaintenance)) end
    if self.valAutoAnimals ~= nil then self.valAutoAnimals:setText(yesNo(s.autoAnimals)) end
    if self.valShowHud ~= nil then self.valShowHud:setText(yesNo(s.showHud)) end
end

-- Navigation & Action Callbacks
function ADDirectorScreen:onClickClose() g_gui:showGui("") end
function ADDirectorScreen:onClickBack() g_gui:showGui("") end

function ADDirectorScreen:onClickTabNew() self:switchTab(1) end
function ADDirectorScreen:onClickTabOrders() self:switchTab(2) end
function ADDirectorScreen:onClickTabFleet() self:switchTab(3) end
function ADDirectorScreen:onClickTabSettings() self:switchTab(4) end

local function wrapIdx(idx, delta, count)
    if count <= 0 then return 1 end
    return ((idx - 1 + delta) % count) + 1
end

function ADDirectorScreen:onClickFieldPrev()
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO then return end
    self.fieldIdx = wrapIdx(self.fieldIdx, -1, #self.fields)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickFieldNext()
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO then return end
    self.fieldIdx = wrapIdx(self.fieldIdx, 1, #self.fields)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCropPrev()
    if self.cycleIdx == ADConstants.CYCLE.HARVEST_ONLY then return end
    self.cropIdx = wrapIdx(self.cropIdx, -1, #self.crops)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCropNext()
    if self.cycleIdx == ADConstants.CYCLE.HARVEST_ONLY then return end
    self.cropIdx = wrapIdx(self.cropIdx, 1, #self.crops)
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCyclePrev()
    self.cycleIdx = wrapIdx(self.cycleIdx, -1, 4)
    if self.cycleIdx == ADConstants.CYCLE.SELL_FROM_SILO and self.sellIdx == ADConstants.SELL.STORE_ONLY then
        self.sellIdx = ADConstants.SELL.SELL_NOW
    end
    if self.cycleIdx ~= ADConstants.CYCLE.FULL_CYCLE then
        self.autoRepeat = false
    end
    self:refreshNewOrderTab()
end

function ADDirectorScreen:onClickCycleNext()
    self.cycleIdx = wrapIdx(self.cycleIdx, 1, 4)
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

function ADDirectorScreen:onClickCreateOrder()
    local farmId = ADUtils.getLocalFarmId()
    local fieldId = 0
    local crop = self.crops[self.cropIdx]
    local cropName = crop ~= nil and crop.name or "WHEAT"
    local cropTitle = crop ~= nil and crop.title or cropName

    if self.cycleIdx ~= ADConstants.CYCLE.SELL_FROM_SILO then
        if #self.fields == 0 then
            self:showFeedback(ADUtils.getText("ad_msg_no_fields"))
            return
        end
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
        local label = fieldId > 0 and string.format("Campo %d", fieldId) or "Silo"
        if order ~= nil then
            self:showFeedback(ADUtils.formatText("ad_msg_order_created", order.id, label, cropTitle))
        else
            self:showFeedback(ADUtils.formatText("ad_msg_order_sent", label, cropTitle))
        end
        self:switchTab(2)
    end
end

function ADDirectorScreen:handlePauseSlot(slot)
    local order = self.pageOrders[slot]
    if order == nil then return end
    local action = (order.state == ADConstants.STATE.PAUSED or order.state == ADConstants.STATE.ERROR)
        and ADConstants.ACTION.RESUME or ADConstants.ACTION.PAUSE
    ADOrderActionEvent.send(ADUtils.getLocalFarmId(), order.id, action)
end

function ADDirectorScreen:handleCancelSlot(slot)
    local order = self.pageOrders[slot]
    if order == nil then return end
    ADOrderActionEvent.send(ADUtils.getLocalFarmId(), order.id, ADConstants.ACTION.CANCEL)
end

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

-- Settings tab callbacks
function ADDirectorScreen:onClickModePrev() self.editSettings.logisticsMode = wrapIdx(self.editSettings.logisticsMode, -1, 3); self:refreshSettingsTab() end
function ADDirectorScreen:onClickModeNext() self.editSettings.logisticsMode = wrapIdx(self.editSettings.logisticsMode, 1, 3); self:refreshSettingsTab() end
function ADDirectorScreen:onClickMaxWorkersPrev() self.editSettings.maxWorkers = ADUtils.clamp(self.editSettings.maxWorkers - 1, 1, 20); self:refreshSettingsTab() end
function ADDirectorScreen:onClickMaxWorkersNext() self.editSettings.maxWorkers = ADUtils.clamp(self.editSettings.maxWorkers + 1, 1, 20); self:refreshSettingsTab() end
function ADDirectorScreen:onClickWagePrev() self.editSettings.hourlyWage = ADUtils.clamp(self.editSettings.hourlyWage - 200, 0, 50000); self:refreshSettingsTab() end
function ADDirectorScreen:onClickWageNext() self.editSettings.hourlyWage = ADUtils.clamp(self.editSettings.hourlyWage + 200, 0, 50000); self:refreshSettingsTab() end
function ADDirectorScreen:onClickFreightPrev() self.editSettings.freightPct = ADUtils.clamp(self.editSettings.freightPct - 1, 0, 30); self:refreshSettingsTab() end
function ADDirectorScreen:onClickFreightNext() self.editSettings.freightPct = ADUtils.clamp(self.editSettings.freightPct + 1, 0, 30); self:refreshSettingsTab() end
function ADDirectorScreen:onClickContractorToggle() self.editSettings.allowContractor = not self.editSettings.allowContractor; self:refreshSettingsTab() end
function ADDirectorScreen:onClickDoubleFertToggle() self.editSettings.doubleFertilize = not self.editSettings.doubleFertilize; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoWeedToggle() self.editSettings.autoWeed = not self.editSettings.autoWeed; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoMaintToggle() self.editSettings.autoMaintenance = not self.editSettings.autoMaintenance; self:refreshSettingsTab() end
function ADDirectorScreen:onClickAutoAnimalsToggle() self.editSettings.autoAnimals = not self.editSettings.autoAnimals; self:refreshSettingsTab() end
function ADDirectorScreen:onClickHudToggle() self.editSettings.showHud = not self.editSettings.showHud; self:refreshSettingsTab() end

function ADDirectorScreen:onClickSaveSettings()
    ADSettingsEvent.send(ADUtils.getLocalFarmId(), self.editSettings)
    if self.txtSettingsFeedback ~= nil then
        self.txtSettingsFeedback:setText(ADUtils.getText("ad_msg_settings_saved"))
    end
end
