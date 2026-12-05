local ADDON_NAME = ...

local SECONDS_PER_HOUR = 3600
local SECONDS_PER_DAY = 86400
local DEFAULT_DECAY_DAYS = 7

-- Standard Classic / WoW: Forever cost tiers (in gold)
local CLASS_TIERS = { 1, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50 }
local LEGACY_TIERS = { 1, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50 }

local pendingGossipKind = nil
local pendingGossipTime = 0
local pendingConfirm = nil -- { kind = "class"|"legacy", cost = copper, time = ts, source = string }

local classBar = nil
local legacyBar = nil

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function DebugPrint(...)
    if RespecTrackerDB and RespecTrackerDB.debug then
        print("|cff66ccff[RespecTracker Debug]|r", ...)
    end
end

local function PrintMsg(msg)
    print("|cffffd100[RespecTracker]|r " .. msg)
end

local function GetCharKey()
    local name, realm = UnitFullName("player")
    if not realm or realm == "" then
        realm = GetRealmName() or "Unknown"
    end
    return (name or "Player") .. "-" .. realm
end

local function GetDB()
    if not RespecTrackerDB then
        RespecTrackerDB = {}
    end
    if not RespecTrackerDB.decayDays then
        RespecTrackerDB.decayDays = DEFAULT_DECAY_DAYS
    end
    if not RespecTrackerDB.chars then
        RespecTrackerDB.chars = {}
    end
    local key = GetCharKey()
    if not RespecTrackerDB.chars[key] then
        RespecTrackerDB.chars[key] = {
            class = {},
            legacy = {},
        }
    end
    local charDB = RespecTrackerDB.chars[key]
    if not charDB.class then charDB.class = {} end
    if not charDB.legacy then charDB.legacy = {} end
    return charDB, RespecTrackerDB
end

local function GetDecaySeconds()
    local _, root = GetDB()
    return (root.decayDays or DEFAULT_DECAY_DAYS) * SECONDS_PER_DAY
end

local function FormatGold(copper)
    if not copper or copper <= 0 then
        return "Unknown"
    end
    if GetCoinTextureString then
        return GetCoinTextureString(copper)
    end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    if s == 0 and c == 0 then
        return g .. "g"
    end
    return string.format("%dg %ds %dc", g, s, c)
end

local function FormatDate(ts)
    if not ts then return "-" end
    return date("%Y-%m-%d %H:%M", ts)
end

local function FormatShortDate(ts)
    if not ts then return "-" end
    return date("%Y-%m-%d", ts)
end

local function FormatDuration(sec)
    if not sec or sec <= 0 then
        return "0m"
    end
    local days = math.floor(sec / SECONDS_PER_DAY)
    local hours = math.floor((sec % SECONDS_PER_DAY) / SECONDS_PER_HOUR)
    local mins = math.floor((sec % SECONDS_PER_HOUR) / 60)
    if days > 0 then
        return string.format("%dd %dh %dm", days, hours, mins)
    elseif hours > 0 then
        return string.format("%dh %dm", hours, mins)
    else
        return string.format("%dm", math.max(1, mins))
    end
end

local function FormatShortDuration(sec)
    if not sec or sec <= 0 then
        return "0m"
    end
    local days = math.floor(sec / SECONDS_PER_DAY)
    local hours = math.floor((sec % SECONDS_PER_DAY) / SECONDS_PER_HOUR)
    local mins = math.floor((sec % SECONDS_PER_HOUR) / 60)
    if days > 0 then
        return string.format("%dd %dh", days, hours)
    elseif hours > 0 then
        return string.format("%dh %dm", hours, mins)
    else
        return string.format("%dm", math.max(1, mins))
    end
end

local function GetTiers(kind)
    return (kind == "legacy") and LEGACY_TIERS or CLASS_TIERS
end

local function FindTierIndex(kind, copper)
    if not copper or copper <= 0 then return nil end
    local gold = math.floor(copper / 10000 + 0.5)
    local tiers = GetTiers(kind)
    local bestIdx = 1
    for i, tierGold in ipairs(tiers) do
        if gold >= tierGold then
            bestIdx = i
        end
    end
    return bestIdx
end

local function GetActiveSpecIndex()
    if GetActiveTalentGroup then
        return GetActiveTalentGroup()
    end
    return nil
end

-- Computes current decay state for a given kind ("class" or "legacy")
local function ComputeState(kind)
    local charDB = GetDB()
    local entry = charDB[kind]
    local now = time()
    local decaySec = GetDecaySeconds()
    local tiers = GetTiers(kind)

    local state = {
        hasData = entry.lastRespecTime ~= nil or entry.knownCost ~= nil,
        lastRespecTime = entry.lastRespecTime,
        lastCost = entry.lastCost,
        lastSpec = entry.lastSpec,
        knownCost = entry.knownCost,
        knownCostTime = entry.knownCostTime,
        estimatedCost = nil,
        nextReductionTime = nil,
        nextReductionRemaining = nil,
        fullDecayTime = nil,
        fullDecayRemaining = nil,
        atMinimum = false,
        stepsRemaining = nil,
    }

    if not entry.lastRespecTime then
        if entry.knownCost then
            state.estimatedCost = entry.knownCost
        end
        return state
    end

    local elapsed = math.max(0, now - entry.lastRespecTime)
    local completedDecays = math.floor(elapsed / decaySec)

    -- Determine tier immediately after the last respec
    local postRespecTier = nil
    if entry.lastCost and entry.lastCost > 0 then
        local paidTier = FindTierIndex(kind, entry.lastCost)
        postRespecTier = math.min(#tiers, paidTier + 1)
    elseif entry.knownCost and entry.knownCost > 0 then
        -- If we observed the current cost from the trainer after lastRespecTime
        local knownTier = FindTierIndex(kind, entry.knownCost)
        if entry.knownCostTime and entry.knownCostTime >= entry.lastRespecTime then
            local decaysBeforeCheck = math.floor(math.max(0, entry.knownCostTime - entry.lastRespecTime) / decaySec)
            postRespecTier = math.min(#tiers, knownTier + decaysBeforeCheck)
        else
            postRespecTier = knownTier
        end
    end

    if postRespecTier then
        local currentTier = math.max(1, postRespecTier - completedDecays)
        state.estimatedCost = tiers[currentTier] * 10000
        if currentTier <= 1 then
            state.atMinimum = true
            state.stepsRemaining = 0
        else
            state.stepsRemaining = currentTier - 1
            state.nextReductionTime = entry.lastRespecTime + (completedDecays + 1) * decaySec
            state.nextReductionRemaining = math.max(0, state.nextReductionTime - now)
            state.fullDecayTime = entry.lastRespecTime + (postRespecTier - 1) * decaySec
            state.fullDecayRemaining = math.max(0, state.fullDecayTime - now)
        end
    else
        -- Cost unknown: show rolling 7-day window from lastRespecTime
        state.nextReductionTime = entry.lastRespecTime + (completedDecays + 1) * decaySec
        state.nextReductionRemaining = math.max(0, state.nextReductionTime - now)
    end

    return state
end

----------------------------------------------------------------------
-- Recording & Manual Entry
----------------------------------------------------------------------

local function UpdateAllBars()
    if classBar and classBar.Refresh then classBar:Refresh() end
    if legacyBar and legacyBar.Refresh then legacyBar:Refresh() end
end

local function RecordRespec(kind, costCopper, timestamp, specOverride)
    local charDB = GetDB()
    local entry = charDB[kind]
    entry.lastRespecTime = timestamp or time()
    if costCopper and costCopper > 0 then
        entry.lastCost = costCopper
        entry.knownCost = nil
        entry.knownCostTime = nil
    end
    if kind == "class" then
        entry.lastSpec = specOverride or GetActiveSpecIndex()
    end

    local label = (kind == "legacy") and "Legacy Talents" or "Class Talents"
    local costText = (costCopper and costCopper > 0) and (" (" .. FormatGold(costCopper) .. ")") or ""
    PrintMsg(string.format("%s respec recorded: %s%s", label, FormatDate(entry.lastRespecTime), costText))
    UpdateAllBars()
end

local function RecordObservedCost(kind, costCopper)
    if not costCopper or costCopper <= 0 then return end
    local charDB = GetDB()
    local entry = charDB[kind]
    entry.knownCost = costCopper
    entry.knownCostTime = time()
    DebugPrint("Observed cost for", kind, FormatGold(costCopper))
    UpdateAllBars()
end

-- Parses flexible user date strings:
-- "heute" / "jetzt" / "now", "3d" / "5h" (relative ago),
-- "DD.MM.YYYY", "DD.MM.YYYY HH:MM", "YYYY-MM-DD", "YYYY-MM-DD HH:MM"
local function ParseDateInput(str)
    if not str then return nil end
    str = strtrim(str)
    local lower = str:lower()
    local now = time()

    if lower == "heute" or lower == "jetzt" or lower == "now" or lower == "today" then
        return now
    end

    local relDays = lower:match("^(%d+)%s*[dt]$")
    if relDays then
        return now - (tonumber(relDays) * SECONDS_PER_DAY)
    end

    local relHours = lower:match("^(%d+)%s*h$")
    if relHours then
        return now - (tonumber(relHours) * SECONDS_PER_HOUR)
    end

    local d, m, y, hh, mm = str:match("^(%d%d?)%.(%d%d?)%.(%d%d%d%d)%s+(%d%d?):(%d%d)$")
    if d then
        return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(hh), min = tonumber(mm), sec = 0 })
    end

    d, m, y = str:match("^(%d%d?)%.(%d%d?)%.(%d%d%d%d)$")
    if d then
        return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12, min = 0, sec = 0 })
    end

    y, m, d, hh, mm = str:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)%s+(%d%d?):(%d%d)$")
    if y then
        return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(hh), min = tonumber(mm), sec = 0 })
    end

    y, m, d = str:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$")
    if y then
        return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12, min = 0, sec = 0 })
    end

    return nil
end

----------------------------------------------------------------------
-- Manual Entry Popup
----------------------------------------------------------------------

StaticPopupDialogs["RESPECTRACKER_MANUAL_SET"] = {
    text = "Enter %s respec date\n(e.g. 2026-12-01 18:30, 3d, or today)\nOptional cost: 2026-12-01 10g",
    button1 = "Save",
    button2 = "Cancel",
    hasEditBox = true,
    maxLetters = 40,
    OnShow = function(self)
        local eb = self.editBox or self.EditBox
        if eb then
            eb:SetText(date("%Y-%m-%d %H:%M"))
            eb:HighlightText()
            eb:SetFocus()
        end
    end,
    OnAccept = function(self, data)
        local eb = self.editBox or self.EditBox
        local raw = strtrim((eb and eb:GetText()) or "")
        local kind = data or "class"

        -- Extract optional trailing gold amount like "10g"
        local goldStr = raw:match("%s+(%d+)[gG]$")
        local datePart = raw
        if goldStr then
            datePart = strtrim(raw:gsub("%s+%d+[gG]$", ""))
        end

        local ts = ParseDateInput(datePart)
        if not ts then
            PrintMsg("|cffff5555Invalid date.|r Examples: 2026-12-01, 2026-12-01 18:30, 01.12.2026, 3d, today")
            return
        end

        local copper = goldStr and (tonumber(goldStr) * 10000) or nil
        RecordRespec(kind, copper, ts)
    end,
    EditBoxOnEnterPressed = function(self)
        local parent = self:GetParent()
        StaticPopupDialogs["RESPECTRACKER_MANUAL_SET"].OnAccept(parent, parent.data)
        parent:Hide()
    end,
    EditBoxOnEscapePressed = function(self)
        self:GetParent():Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

----------------------------------------------------------------------
-- UI Bar Builder (shared by Class Talent Panel & Legacy Tree Page)
----------------------------------------------------------------------

local function ShowStatusInChat()
    local _, root = GetDB()
    PrintMsg(string.format("Status (decay: every %d days):", root.decayDays or DEFAULT_DECAY_DAYS))
    for _, info in ipairs({
        { kind = "class", label = "Class Talents" },
        { kind = "legacy", label = "Legacy Talents" },
    }) do
        local st = ComputeState(info.kind)
        if not st.hasData then
            print("  |cffcccccc" .. info.label .. ":|r No respec recorded yet")
        else
            local dateStr = FormatDate(st.lastRespecTime)
            local timerStr
            if st.atMinimum then
                timerStr = "|cff33ff66At minimum|r"
            elseif st.nextReductionRemaining then
                timerStr = "|cffffcc00" .. FormatDuration(st.nextReductionRemaining) .. "|r"
            else
                timerStr = "-"
            end
            local costStr = st.estimatedCost and (" | Next respec: ~" .. FormatGold(st.estimatedCost)) or ""
            print(string.format("  |cff00ccff%s:|r Last: %s | Next decay: %s%s", info.label, dateStr, timerStr, costStr))
        end
    end
end

local function CreateTrackerBar(name, parent, kind, width)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local bar = CreateFrame("Button", name, parent, template)
    bar:SetSize(width or 150, 24)
    bar:EnableMouse(true)
    bar:RegisterForClicks("LeftButtonUp")

    if bar.SetBackdrop then
        bar:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 16,
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        bar:SetBackdropColor(0.08, 0.06, 0.04, 0.92)
        bar:SetBackdropBorderColor(0.55, 0.45, 0.25, 0.9)
    end

    local icon = bar:CreateTexture(nil, "ARTWORK")
    icon:SetSize(16, 16)
    icon:SetPoint("LEFT", bar, "LEFT", 6, 0)
    icon:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01")
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    bar.icon = icon

    local text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    text:SetPoint("RIGHT", bar, "RIGHT", -6, 0)
    text:SetJustifyH("LEFT")
    text:SetWordWrap(false)
    bar.text = text

    bar.kind = kind

    function bar:Refresh()
        local st = ComputeState(self.kind)
        if not st.lastRespecTime then
            if st.knownCost then
                self.text:SetText(string.format("|cffffd100Respec:|r %s", FormatGold(st.knownCost)))
            else
                self.text:SetText("|cff999999Respec: not set|r")
            end
            return
        end

        local timerPart
        if st.atMinimum then
            timerPart = "|cff44ff66Minimum|r"
        elseif st.nextReductionRemaining then
            timerPart = "|cffffcc00" .. FormatShortDuration(st.nextReductionRemaining) .. "|r"
        else
            timerPart = "|cffaaaaaa-|r"
        end

        self.text:SetText(string.format("|cffffd100Decay:|r %s", timerPart))
    end

    bar:SetScript("OnEnter", function(self)
        if self.SetBackdropBorderColor then
            self:SetBackdropBorderColor(0.95, 0.8, 0.35, 1)
        end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        local title = (self.kind == "legacy") and "Legacy Tree Respec Tracker" or "Class Talents Respec Tracker"
        GameTooltip:AddLine(title, 1, 0.82, 0)

        local st = ComputeState(self.kind)
        local _, root = GetDB()
        local decayDays = root.decayDays or DEFAULT_DECAY_DAYS

        if not st.lastRespecTime then
            GameTooltip:AddLine("No respec recorded yet.", 0.7, 0.7, 0.7)
            if st.knownCost then
                GameTooltip:AddDoubleLine("Observed Cost:", FormatGold(st.knownCost), 0.85, 0.85, 0.85, 1, 1, 1)
            end
        else
            local specSuffix = ""
            if self.kind == "class" and st.lastSpec then
                specSuffix = " (Spec " .. tostring(st.lastSpec) .. ")"
            end
            GameTooltip:AddDoubleLine("Last Respec:", FormatDate(st.lastRespecTime) .. specSuffix, 0.85, 0.85, 0.85, 1, 1, 1)

            if st.lastCost then
                GameTooltip:AddDoubleLine("Last Paid:", FormatGold(st.lastCost), 0.85, 0.85, 0.85, 1, 1, 1)
            end
            if st.estimatedCost then
                GameTooltip:AddDoubleLine("Next Respec (est.):", FormatGold(st.estimatedCost), 0.85, 0.85, 0.85, 1, 0.82, 0)
            end

            GameTooltip:AddLine(" ")
            if st.atMinimum then
                GameTooltip:AddLine("Respec cost is back at minimum!", 0.25, 1, 0.4)
            elseif st.nextReductionTime then
                GameTooltip:AddDoubleLine("Next Cost Reduction:", FormatDuration(st.nextReductionRemaining), 0.85, 0.85, 0.85, 1, 0.82, 0)
                GameTooltip:AddDoubleLine("Reduction Date:", FormatDate(st.nextReductionTime), 0.85, 0.85, 0.85, 0.9, 0.9, 0.9)
                if st.fullDecayTime and st.stepsRemaining and st.stepsRemaining > 1 then
                    GameTooltip:AddDoubleLine(
                        string.format("Full Decay (%d tiers):", st.stepsRemaining),
                        FormatDuration(st.fullDecayRemaining),
                        0.7, 0.7, 0.7, 0.7, 0.9, 0.7
                    )
                end
            end
        end

        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(string.format("Decay interval: %d days (rolling)", decayDays), 0.6, 0.6, 0.6)
        GameTooltip:AddLine("|cff00ff00Click:|r Set date manually", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)

    bar:SetScript("OnLeave", function(self)
        if self.SetBackdropBorderColor then
            self:SetBackdropBorderColor(0.55, 0.45, 0.25, 0.9)
        end
        GameTooltip:Hide()
    end)

    bar:SetScript("OnClick", function(self, button)
        if button == "LeftButton" then
            local label = (self.kind == "legacy") and "Legacy" or "Class"
            StaticPopup_Show("RESPECTRACKER_MANUAL_SET", label, nil, self.kind)
        end
    end)

    local elapsedAcc = 0
    bar:SetScript("OnUpdate", function(self, elapsed)
        elapsedAcc = elapsedAcc + elapsed
        if elapsedAcc >= 1.0 then
            elapsedAcc = 0
            self:Refresh()
        end
    end)

    bar:SetScript("OnShow", function(self)
        self:Refresh()
    end)

    bar:Refresh()
    return bar
end

----------------------------------------------------------------------
-- Attaching Bars to Blizzard Panels
----------------------------------------------------------------------

local function FindSearchBox(root, depth)
    if not root then return nil end
    if root.SearchBox then return root.SearchBox end
    if (depth or 0) > 2 then return nil end
    for _, child in ipairs({ root:GetChildren() }) do
        if child:GetObjectType() == "EditBox" then
            return child
        end
        local nested = FindSearchBox(child, (depth or 0) + 1)
        if nested then
            return nested
        end
    end
    return nil
end

local function TryAttachClassTalentBar()
    if classBar then return end
    if PlayerSpellsFrame and PlayerSpellsFrame.TalentsFrame then
        local talentsPage = PlayerSpellsFrame.TalentsFrame
        classBar = CreateTrackerBar("RespecTrackerClassBar", talentsPage, "class", 145)
        classBar:SetHeight(24)
        classBar:ClearAllPoints()
        local searchBox = FindSearchBox(talentsPage)
        if searchBox then
            classBar:SetPoint("RIGHT", searchBox, "LEFT", -12, 0)
        else
            classBar:SetPoint("TOPRIGHT", talentsPage, "TOPRIGHT", -220, -34)
        end
        classBar:SetFrameLevel(1200)
        DebugPrint("Attached Class Talent bar to PlayerSpellsFrame.TalentsFrame (searchBox:", tostring(searchBox ~= nil) .. ")")
        return
    end

    local parent = PlayerTalentFrame or TalentFrame
    if not parent then return end

    classBar = CreateTrackerBar("RespecTrackerClassBar", parent, "class", 315)
    classBar:ClearAllPoints()
    classBar:SetPoint("BOTTOMLEFT", parent, "TOPLEFT", 14, -2)
    classBar:SetFrameLevel(parent:GetFrameLevel() + 10)
    DebugPrint("Attached Class Talent bar to", parent:GetName())
end

local function TryAttachLegacyBar()
    if legacyBar then return end
    if not LegacySystemFrame or not LegacySystemFrame.TreePage then return end

    local treePage = LegacySystemFrame.TreePage
    legacyBar = CreateTrackerBar("RespecTrackerLegacyBar", treePage, "legacy", 145)
    legacyBar:SetHeight(24)
    legacyBar:ClearAllPoints()
    local searchBox = FindSearchBox(treePage)
    if searchBox then
        legacyBar:SetPoint("RIGHT", searchBox, "LEFT", -12, 0)
    else
        legacyBar:SetPoint("TOPRIGHT", treePage, "TOPRIGHT", -220, -34)
    end
    legacyBar:SetFrameLevel(1200)
    DebugPrint("Attached Legacy Tree bar to LegacySystemFrame.TreePage (searchBox:", tostring(searchBox ~= nil) .. ")")
end

----------------------------------------------------------------------
-- Detecting Class & Legacy Respecs at the Class Trainer
----------------------------------------------------------------------

local function ClassifyText(text)
    if not text or text == "" then return nil end
    local lower = text:lower()
    if lower:find("legacy") or lower:find("vermächtnis") or lower:find("vermaechtnis") or lower:find("erbe") then
        if lower:find("reset") or lower:find("unlearn") or lower:find("verlern") or lower:find("zurücksetz") or lower:find("zuruecksetz") or lower:find("wipe") or lower:find("point") or lower:find("punkt") or lower:find("tree") or lower:find("baum") then
            return "legacy"
        end
    end
    if lower:find("unlearn") or lower:find("verlern") or lower:find("reset") or lower:find("zurücksetz") or lower:find("zuruecksetz") then
        if lower:find("talent") then
            return "class"
        end
    end
    return nil
end

local function GetRecentGossipKind()
    if pendingGossipKind and (time() - pendingGossipTime) <= 60 then
        return pendingGossipKind
    end
    return nil
end

local function HookGossipSelection()
    if C_GossipInfo and C_GossipInfo.SelectOption then
        hooksecurefunc(C_GossipInfo, "SelectOption", function(optionID)
            local options = C_GossipInfo.GetOptions and C_GossipInfo.GetOptions()
            if options then
                for _, opt in ipairs(options) do
                    if opt.gossipOptionID == optionID then
                        local kind = ClassifyText(opt.name)
                        DebugPrint("Gossip clicked:", opt.name, "-> kind:", tostring(kind))
                        if kind then
                            pendingGossipKind = kind
                            pendingGossipTime = time()
                        end
                        break
                    end
                end
            end
        end)
    elseif SelectGossipOption then
        hooksecurefunc("SelectGossipOption", function(index)
            local options = { GetGossipOptions() }
            local text = options[(index - 1) * 2 + 1]
            local kind = ClassifyText(text)
            DebugPrint("Legacy Gossip clicked:", tostring(text), "-> kind:", tostring(kind))
            if kind then
                pendingGossipKind = kind
                pendingGossipTime = time()
            end
        end)
    end
end

local function HookRespecConfirmations()
    -- 1) Standard talent wipe confirmation (fires when player clicks "Yes" on CONFIRM_TALENT_WIPE)
    if ConfirmTalentWipe then
        hooksecurefunc("ConfirmTalentWipe", function()
            local kind = "class"
            local cost = nil
            if pendingConfirm and (time() - pendingConfirm.time) <= 120 then
                kind = pendingConfirm.kind
                cost = pendingConfirm.cost
            elseif GetRecentGossipKind() == "legacy" then
                kind = "legacy"
            end
            DebugPrint("ConfirmTalentWipe hooked -> recording", kind, "cost:", tostring(cost))
            RecordRespec(kind, cost, time())
            pendingConfirm = nil
            pendingGossipKind = nil
        end)
    end

    -- 2) Catch custom StaticPopups for Legacy resets (if Legacy uses its own popup instead of ConfirmTalentWipe)
    if StaticPopup_Show then
        hooksecurefunc("StaticPopup_Show", function(which, text_arg1, text_arg2, data)
            if not which or which == "CONFIRM_TALENT_WIPE" then return end
            local whichLower = tostring(which):lower()
            local recent = GetRecentGossipKind()
            if whichLower:find("legacy") or (recent == "legacy" and (whichLower:find("talent") or whichLower:find("reset") or whichLower:find("wipe") or whichLower:find("confirm"))) then
                local cost = nil
                if type(data) == "number" then
                    cost = data
                elseif type(data) == "table" and type(data.cost) == "number" then
                    cost = data.cost
                end
                DebugPrint("StaticPopup_Show matched legacy:", which, "cost:", tostring(cost))
                pendingConfirm = {
                    kind = "legacy",
                    cost = cost,
                    time = time(),
                    which = which,
                    source = "popup",
                }
                if cost and cost > 0 then
                    RecordObservedCost("legacy", cost)
                end
            end
        end)
    end

    -- Hook StaticPopup1..4 accept buttons to catch custom legacy popup acceptance
    for i = 1, 4 do
        local btn = _G["StaticPopup" .. i .. "Button1"]
        if btn then
            btn:HookScript("OnClick", function(self)
                local popup = self:GetParent()
                if pendingConfirm and pendingConfirm.source == "popup" and popup and popup.which == pendingConfirm.which then
                    local cost = pendingConfirm.cost
                    if (not cost or cost <= 0) and popup.moneyFrame and popup.moneyFrame.staticMoney then
                        cost = popup.moneyFrame.staticMoney
                    end
                    DebugPrint("StaticPopup accept clicked for legacy:", popup.which, "cost:", tostring(cost))
                    RecordRespec("legacy", cost, time())
                    pendingConfirm = nil
                    pendingGossipKind = nil
                end
            end)
        end
    end
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("CONFIRM_TALENT_WIPE")
eventFrame:RegisterEvent("GOSSIP_CLOSED")

eventFrame:SetScript("OnEvent", function(self, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON_NAME then
            GetDB()
            HookGossipSelection()
            HookRespecConfirmations()
        end
        TryAttachClassTalentBar()
        TryAttachLegacyBar()
    elseif event == "PLAYER_LOGIN" then
        GetDB()
        TryAttachClassTalentBar()
        TryAttachLegacyBar()
        -- If LegacySystemFrame is created lazily on first open, watch via ShowUIPanel / ToggleLegacySystemUI
        if ShowUIPanel then
            hooksecurefunc("ShowUIPanel", function()
                TryAttachClassTalentBar()
                TryAttachLegacyBar()
            end)
        end
        if ToggleLegacySystemUI then
            hooksecurefunc("ToggleLegacySystemUI", function()
                TryAttachLegacyBar()
            end)
        end
        if PlayerSpellsUtil and PlayerSpellsUtil.ToggleClassTalentOrSpecFrame then
            hooksecurefunc(PlayerSpellsUtil, "ToggleClassTalentOrSpecFrame", function()
                TryAttachClassTalentBar()
            end)
        end
        if ToggleTalentFrame then
            hooksecurefunc("ToggleTalentFrame", function()
                TryAttachClassTalentBar()
            end)
        end
    elseif event == "CONFIRM_TALENT_WIPE" then
        local cost = arg1
        local respecType = arg2
        local kind = GetRecentGossipKind() or "class"
        DebugPrint("CONFIRM_TALENT_WIPE fired! cost:", tostring(cost), "respecType:", tostring(respecType), "kind:", kind)
        pendingConfirm = {
            kind = kind,
            cost = cost,
            time = time(),
            respecType = respecType,
            source = "event",
        }
        RecordObservedCost(kind, cost)
    elseif event == "GOSSIP_CLOSED" then
        -- Keep pendingGossipKind briefly so the confirmation popup after gossip still knows the context
        if pendingGossipKind then
            pendingGossipTime = time()
        end
    end
end)

----------------------------------------------------------------------
-- Slash Commands
----------------------------------------------------------------------

SLASH_RESPECTRACKER1 = "/respec"
SLASH_RESPECTRACKER2 = "/rt"

SlashCmdList["RESPECTRACKER"] = function(msg)
    msg = strtrim(msg or "")
    if msg == "" then
        ShowStatusInChat()
        return
    end

    local args = {}
    for token in msg:gmatch("%S+") do
        table.insert(args, token)
    end

    local cmd = args[1]:lower()

    if cmd == "debug" then
        local _, root = GetDB()
        root.debug = not root.debug
        PrintMsg("Debug mode: " .. (root.debug and "|cff00ff00ON|r" or "|cffff5555OFF|r"))
        return
    end

    if cmd == "decay" and tonumber(args[2]) then
        local days = math.max(1, math.floor(tonumber(args[2])))
        local _, root = GetDB()
        root.decayDays = days
        PrintMsg(string.format("Decay interval set to %d days.", days))
        UpdateAllBars()
        return
    end

    -- Determine target kind ("class" or "legacy")
    local kind = "class"
    local offset = 1
    if cmd == "legacy" or cmd == "l" then
        kind = "legacy"
        offset = 2
        cmd = (args[2] or ""):lower()
    end

    if cmd == "set" then
        local rest = {}
        for i = offset + 1, #args do
            table.insert(rest, args[i])
        end
        local raw = table.concat(rest, " ")
        local goldStr = raw:match("%s+(%d+)[gG]$")
        local datePart = raw
        if goldStr then
            datePart = strtrim(raw:gsub("%s+%d+[gG]$", ""))
        end
        local ts = ParseDateInput(datePart)
        if not ts then
            PrintMsg("Usage: /respec [legacy] set <date> [gold]  (e.g. /respec set 2026-12-01 18:30 10g or /respec legacy set 3d)")
            return
        end
        local copper = goldStr and (tonumber(goldStr) * 10000) or nil
        RecordRespec(kind, copper, ts)
        return
    elseif cmd == "clear" or cmd == "reset" then
        local charDB = GetDB()
        charDB[kind] = {}
        PrintMsg(((kind == "legacy") and "Legacy" or "Class") .. " respec data cleared.")
        UpdateAllBars()
        return
    end

    PrintMsg("Commands:")
    print("  /respec - Show status")
    print("  /respec set <date> [10g] - Set class respec manually (e.g. 2026-12-01, 3d, today)")
    print("  /respec legacy set <date> [10g] - Set legacy respec manually")
    print("  /respec clear | /respec legacy clear - Clear saved entry")
    print("  /respec decay <days> - Change decay interval (default: 7)")
    print("  /respec debug - Toggle trainer event debug output")
end
