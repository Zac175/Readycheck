------------------------------------------------------------------------
-- Readycheck - Equipment: riding, drinking, instances, resting
-- The "Riding & resting" tab of the Gear Manager page: one switch and a
-- gear set for each of four situations. The engine is
-- Readycheck_Gear/Manager/GM_Situations.lua (RC.SituationGear); this
-- page only calls its setters and is rebuilt after each change.
--   RC:BuildGearSituationsTab(parent, yPos, frame) -> yPos
------------------------------------------------------------------------
local RC = _G.Readycheck
if not (RC and RC.UI) then return end
RC._seq = RC._seq or {}
local _seq = RC._seq

local ipairs = ipairs
local string_format = string.format

local function Col(cat, key)
    local c = RC:GetColor(cat, key)
    return c.r or 1, c.g or 1, c.b or 1
end
local function Text(card, x, y, text, size, cat, key)
    local fs = RC:CreateFontString(card, "OVERLAY", nil, size or 11)
    fs:SetPoint("TOPLEFT", card, "TOPLEFT", x, y)
    fs:SetText(text)
    fs:SetTextColor(Col(cat or "text", key or "normal"))
    return fs
end
local function Pick(dd, items, value)
    for _, it in ipairs(items) do
        if it.value == value then
            dd:SetSelectedValue(it.value, it.text)
            if it.icon and dd.SetSelectedIcon then dd:SetSelectedIcon(it.icon) end
            return true
        end
    end
    return false
end

function RC:BuildGearSituationsTab(parent, yPos, frame)
    local L = _seq.Look
    local SG = RC.SituationGear
    if not (SG and SG.DB and SG.DB()) then
        return (L.Card(parent, yPos, RCL["Riding & resting"], function(card, cy)
            return L.Desc(card, cy, RCL["The Gear addon (Readycheck_Gear) is not loaded. Enable it in your AddOns list and /reload."])
        end))
    end
    local UI = self.UI
    local function Rebuild() RC:ShowSidebarGearManagerConfig(frame, true) end
    local use = SG.Use()

    yPos = L.Card(parent, yPos, RCL["Riding & resting"], function(card, cy)
        cy = L.Check(card, cy, RCL["A gear set for riding, drinking, instances and resting"], use, function(on)
            SG.SetUse(on)
            Rebuild()
        end)
        if not use then
            return L.Desc(card, cy + 2, RCL["Off. Turn it on to pick a gear set that goes on by itself while you ride, drink, are inside a raid, dungeon or battleground, or rest in a city. When it ends, the set you wore before goes back on."])
        end
        cy = L.Desc(card, cy + 2, RCL["On. When more than one fits, the one higher in this list wins. One with no set picked changes nothing. Armor cannot change in a fight, so a change waits until the fight ends."])

        local items = { { text = RCL["No set"], value = "" } }
        for _, e in ipairs(RC:GetAllGearSets()) do
            items[#items + 1] = { text = (e.source == "ItemRack") and (e.name .. " (ItemRack)") or e.name,
                value = e.name, icon = e.icon or RC:GetGearSetIcon(e.name) }
        end
        -- the labels first: every dropdown starts past the widest one, at any font size
        local rows = {}
        local left = 96
        for i, kind in ipairs(SG.KINDS) do
            local fs = Text(card, 14, cy - 6 - (i - 1) * 34, RCL[SG.LABEL[kind]])
            rows[i] = { kind = kind, fs = fs }
            left = math.max(left, 14 + (fs:GetStringWidth() or 0) + 12)
        end
        for _, row in ipairs(rows) do
            local kind = row.kind
            local dd = UI:CreateScrollableDropdown(card, 220, "", 10)
            dd:SetPoint("TOPLEFT", card, "TOPLEFT", left, cy)
            dd:SetItems(items, function(value)
                SG.SetSet(kind, value or "")
                Rebuild()
            end)
            local name = SG.Set(kind)
            if not Pick(dd, items, name) then
                -- a set that was deleted or renamed: still shown, so it is not lost without a word
                dd:SetSelectedValue(name, string_format(RCL["%s (this set is gone)"], name))
            end
            dd._rcLabel = RCL[SG.LABEL[kind]]
            cy = cy - 34
        end
        return cy
    end)
    if not use then return yPos end

    yPos = L.Card(parent, yPos, RCL["When it ends"], function(card, cy)
        cy = L.Check(card, cy, RCL["Put the set I wore before back on"], SG.Opt("back") == true, function(on)
            SG.SetOpt("back", on)
        end, RCL["The set you were wearing when the first of these started is remembered, when it is one of your saved sets, and goes back on when none of them fits any more. A set you put on by hand in the meantime is kept instead. It is remembered through a logout."])
        cy = L.Check(card, cy - 2, RCL["Say each of these swaps in chat"], SG.Opt("announce") == true, function(on)
            SG.SetOpt("announce", on)
        end, RCL["The gear swap notice already says why a set went on (Gear Manager > Settings > Swap notices)."])

        -- right now (kept current while the page is on show: SG.OnState)
        local function Now()
            local st = SG.Status()
            local line
            if st.on then
                line = string_format(RCL["Right now: %s."], RCL[SG.LABEL[st.on]])
                if st.returnTo then line = line .. " " .. string_format(RCL["%s goes back on after."], st.returnTo) end
            else
                line = RCL["Right now: none of them, so nothing changes."]
            end
            if st.pending then
                line = line .. " " .. (st.combat and RCL["In a fight it waits until the fight ends."] or RCL["A set is waiting to go on."])
            end
            return line
        end
        local fs = Text(card, 14, cy - 4, Now(), 11, "ui", "accentGold")
        fs:SetPoint("RIGHT", card, "RIGHT", -14, 0)
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(true)
        SG.OnState = function()
            if fs:IsVisible() then fs:SetText(Now()) end
        end
        return cy - 4 - math.max(14, fs:GetStringHeight() or 14) - 8
    end)

    return yPos
end
