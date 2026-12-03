------------------------------------------------------------------------
-- Readycheck - Equipment: lazy mode
-- The "Lazy mode" tab of the Gear Manager page: one switch, the boss set,
-- the trash set, whether it is offered in the raid profile picker and the
-- pick for the raid you are standing in. The engine is
-- Readycheck_Gear/Manager/GM_Lazy.lua (RC.LazyGear); this page only calls
-- its setters and is rebuilt after each change.
--   RC:BuildGearLazyTab(parent, yPos, frame) -> yPos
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

local MODE_NAME = { lazy = "Lazy mode", pages = "My raid profile", off = "No gear swaps" }

function RC:BuildGearLazyTab(parent, yPos, frame)
    local L = _seq.Look
    local LZ = RC.LazyGear
    if not (LZ and LZ.DB and LZ.DB()) then
        return (L.Card(parent, yPos, RCL["Lazy mode"], function(card, cy)
            return L.Desc(card, cy, RCL["The Gear addon (Readycheck_Gear) is not loaded. Enable it in your AddOns list and /reload."])
        end))
    end
    local UI = self.UI
    local function Rebuild() RC:ShowSidebarGearManagerConfig(frame, true) end
    local use = LZ.Use()

    ------------------------------------------------------------------
    -- 1. the switch and the two sets
    ------------------------------------------------------------------
    yPos = L.Card(parent, yPos, RCL["Lazy mode"], function(card, cy)
        cy = L.Check(card, cy, RCL["One boss set and one trash set for any raid"], use, function(on)
            LZ.SetUse(on)
            Rebuild()
        end)
        if not use then
            return L.Desc(card, cy + 2, RCL["Off. Turn it on to pick two gear sets: one that goes on when you target a boss in a raid, and one that goes back on after it. It needs no boss pages, so it works in every raid, old ones too."])
        end
        cy = L.Desc(card, cy + 2, RCL["On. In a raid, targeting a boss puts the boss set on. When the fight is over, or when you target trash, the trash set goes back on. Armour cannot be changed in a fight, so target the boss before you pull."])

        local items = { { text = RCL["Choose a set"], value = "" } }
        for _, e in ipairs(RC:GetAllGearSets()) do
            items[#items + 1] = { text = (e.source == "ItemRack") and (e.name .. " (ItemRack)") or e.name,
                value = e.name, icon = e.icon or RC:GetGearSetIcon(e.name) }
        end
        -- the two labels first: both dropdowns start past the wider one, at any font size
        local rows = { { "boss", RCL["Boss set"] }, { "trash", RCL["Trash set"] } }
        local left = 96
        for i, row in ipairs(rows) do
            row.fs = Text(card, 14, cy - 6 - (i - 1) * 34, row[2])
            left = math.max(left, 14 + (row.fs:GetStringWidth() or 0) + 12)
        end
        for _, row in ipairs(rows) do
            local which, label = row[1], row[2]
            local dd = UI:CreateScrollableDropdown(card, 220, "", 10)
            dd:SetPoint("TOPLEFT", card, "TOPLEFT", left, cy)
            dd:SetItems(items, function(value)
                LZ.SetSet(which, value or "")
                Rebuild()
            end)
            local name = LZ.Set(which)
            if not Pick(dd, items, name) then
                -- a set that was deleted or renamed: still shown, so it is not lost without a word
                dd:SetSelectedValue(name, string_format(RCL["%s (this set is gone)"], name))
            end
            dd._rcLabel = label
            cy = cy - 34
        end
        if LZ.Set("boss") == "" or LZ.Set("trash") == "" then
            cy = L.Desc(card, cy + 2, RCL["A side with no set picked changes nothing: with only a boss set, it stays on until you change it yourself."])
        end
        return cy
    end)
    if not use then return yPos end

    ------------------------------------------------------------------
    -- 2. which raids, and the raid you are in
    ------------------------------------------------------------------
    yPos = L.Card(parent, yPos, RCL["Which raids"], function(card, cy)
        cy = L.Desc(card, cy, RCL["A raid you have made no profiles for runs on lazy mode by itself. A raid with profiles asks in the raid profile picker."])
        cy = L.Check(card, cy - 2, RCL["Offer lazy mode in the raid profile picker"], LZ.Opt("ask") == true, function(on)
            LZ.SetOpt("ask", on)
            Rebuild()
        end, RCL["Zoning into a raid you have made profiles for opens the raid profile picker with a Lazy mode row under them. Click it for lazy mode, or a profile for that profile and its boss gear. It opens again when that raid was last answered more than 12 hours ago. Unticked: every raid runs on lazy mode."])

        -- right now (kept current while the page is on show: LZ.OnState)
        local function Now()
            local st = LZ.Status()
            if not st.zone then return RCL["Right now: not in a raid, so nothing happens."] end
            local line = string_format(RCL["Right now: %s runs on %s."], st.zone, RCL[MODE_NAME[st.mode] or "Lazy mode"])
            if st.mode == "lazy" then
                if st.combat then line = line .. " " .. RCL["In a fight it waits until the fight ends."]
                elseif st.pending then line = line .. " " .. RCL["A set is waiting to go on."] end
            end
            return line
        end
        local fs = Text(card, 14, cy - 4, Now(), 11, "ui", "accentGold")
        fs:SetPoint("RIGHT", card, "RIGHT", -14, 0)
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(true)
        LZ.OnState = function()
            if fs:IsVisible() then fs:SetText(Now()) end
        end
        cy = cy - 4 - math.max(14, fs:GetStringHeight() or 14) - 8

        -- the pick for the raid you are in, changed here at any time
        local st = LZ.Status()
        if st.zone and LZ.Opt("ask") then
            local x = 14
            for _, m in ipairs(LZ.Offered()) do
                local b = UI:CreateStyledButton(card, RCL[MODE_NAME[m]], 130, 22)
                b:SetPoint("TOPLEFT", card, "TOPLEFT", x, cy)
                if b.SetActive then b:SetActive(st.mode == m) end
                b:SetScript("OnClick", function()
                    LZ.SetMode(m)
                    Rebuild()
                end)
                b._rcLabel = string_format(RCL["This raid: %s"], RCL[MODE_NAME[m]])
                x = x + 138
            end
            cy = cy - 30
            cy = L.Desc(card, cy, LZ.ProfilesMade() > 0
                and RCL["Lazy mode: your two sets, and the gear sets from the raid profile's boss pages stand down. My raid profile: those gear sets, as without lazy mode. No gear swaps: neither. Boss trinket locks are not touched."]
                or RCL["Lazy mode: your two sets. No gear swaps: nothing changes in this raid."])
        end
        cy = L.Check(card, cy - 2, RCL["Say each lazy mode swap in chat"], LZ.Opt("announce") == true, function(on)
            LZ.SetOpt("announce", on)
        end, RCL["The gear swap notice already says why a set went on (Gear Manager > Settings > Swap notices)."])
        return cy
    end)

    ------------------------------------------------------------------
    -- 3. cooldown reminders (TE_LazyCooldowns.lua; needs the reminders
    --    addon, so a build without it has no such card)
    ------------------------------------------------------------------
    local LC = RC.LazyCooldowns
    if LC then
        yPos = L.Card(parent, yPos, RCL["Cooldown reminders"], function(card, cy)
            local on = LC.On()
            cy = L.Check(card, cy, RCL["Remind me to use my cooldowns on bosses"], on, function(v)
                LC.SetOn(v)
                Rebuild()
            end)
            if not on then
                return L.Desc(card, cy + 2, RCL["Off. Turn it on and, on any boss in a raid that runs on lazy mode, Readycheck reminds you to use your damage cooldowns, your racial and your trinkets, timed so they run out as the boss dies."])
            end
            cy = L.Desc(card, cy + 2, RCL["Each reminder comes up when the boss has about as long left to live as the cooldown lasts, so it runs out as the boss dies. Pick the pull instead for any of them, or leave one out. Your boss pages are not used while lazy mode runs a raid."])

            cy = select(1, L.Slider(card, cy - 2, {
                label = RCL["Start them this many seconds early"], min = 0, max = 20, step = 1,
                value = LC.Early(), width = 260,
                fmt = function(v) return v == 0 and RCL["Right at the end"] or string_format(RCL["%d s early"], v) end,
                set = function(v) LC.SetEarly(v) end,
            }))

            local list = LC.Candidates()
            if #list == 0 then
                return L.Desc(card, cy, RCL["Nothing to time right now: no damage cooldown you know, no racial for it, and no trinket with a use equipped."])
            end
            local WHEN_ITEMS = {
                { text = RCL["End of the fight"], value = "end" },
                { text = RCL["On the pull"], value = "pull" },
                { text = RCL["Don't remind"], value = "off" },
            }
            for _, c in ipairs(list) do
                local icon = card:CreateTexture(nil, "ARTWORK")
                icon:SetSize(20, 20)
                icon:SetPoint("TOPLEFT", card, "TOPLEFT", 14, cy - 2)
                if c.icon then icon:SetTexture(c.icon) end
                icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                local name = Text(card, 42, cy - 5, c.name or c.id)
                name:SetWidth(170)
                name:SetWordWrap(false)
                local dd = UI:CreateScrollableDropdown(card, 160, "", 10)
                dd:SetPoint("TOPLEFT", card, "TOPLEFT", 220, cy)
                local id = c.id
                dd:SetItems(WHEN_ITEMS, function(value)
                    LC.SetWhen(id, value)
                end)
                Pick(dd, WHEN_ITEMS, LC.When(id))
                dd._rcLabel = c.name
                local lasts = c.guessed and string_format(RCL["lasts about %d s"], c.length) or string_format(RCL["lasts %d s"], c.length)
                local fs = Text(card, 392, cy - 5, lasts, 10, "text", "gray")
                fs:SetWordWrap(false)
                cy = cy - 30
            end
            return cy - 2
        end)
    end

    return yPos
end
