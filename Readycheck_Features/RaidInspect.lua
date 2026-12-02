------------------------------------------------------------------------
-- Readycheck - Raid gear check (/rc raid)
-- One window with everyone in your raid or party: average item level,
-- the pieces with no enchant, empty slots, and who runs Readycheck.
--
-- HOW IT FILLS. The game hands out one player's gear at a time, and only
-- for someone standing near you (inspect range). While the window is
-- open, every STEP seconds the next person not yet read who is in range
-- is asked for (NotifyInspect); the answer (INSPECT_READY) is read and
-- kept for this session. So the list fills as the raid gathers; people
-- who are away, offline or out of range say so in their row.
--
-- WHAT IT NEVER DOES. Nothing runs while the window is closed: no event,
-- no ticker. Nothing is asked for in a fight or while you are dead. While
-- the game's own Inspect window is open the list waits, so the player
-- you are looking at is not taken from you.
--
-- ENCHANTS. Counted: back, chest, wrists, hands, feet, main hand, and the
-- off hand when it holds a weapon or a shield. Head, legs and shoulders
-- are counted when the box at the bottom is ticked (ticked as shipped on
-- the Burning Crusade client, where every raider has them; not on Era).
--
-- SAVED (RC.db.raidInspect): the window's place, the sort, the box.
-- What was read from other players is never saved.
--
-- WHO RUNS READYCHECK comes from the version line every copy already
-- sends its group (Systems\Sync\VersionCheck.lua); nothing new is sent.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local RI = {}
RC.RaidInspect = RI

-- (asked for when used: C_Item's on a client that has moved it there)
local function GetItemInfo(link)
    local fn = _G.GetItemInfo or (RC.Compat and RC.Compat.GetItemInfo)
    if fn then return fn(link) end
end
local GetTime, pairs, ipairs, type, tonumber = GetTime, pairs, ipairs, type, tonumber
local math_floor, math_max, math_min = math.floor, math.max, math.min
local table_sort = table.sort

local STEP    = 1.5   -- between two players asked for (the game limits how fast)
local TICK    = 0.5   -- the window's clock
local TIMEOUT = 3     -- no answer after this long: the next one, this one later
local RETRY   = 20    -- before someone who did not answer is asked again
local KEEP    = 600   -- a read is fresh this long; after it, read again when near
local FORGET  = 1800  -- reads older than this are dropped when the window opens
local REREADS = 3     -- looks at an answer whose item links are still loading

-- the slots, in the order the tooltip lists them (no shirt, no tabard)
local SLOTS = { 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 12, 13, 14, 16, 17, 18 }
RI.SLOTS = SLOTS
local SLOT_GLOBAL = {
    [1] = "HEADSLOT", [2] = "NECKSLOT", [3] = "SHOULDERSLOT", [15] = "BACKSLOT", [5] = "CHESTSLOT",
    [9] = "WRISTSLOT", [10] = "HANDSSLOT", [6] = "WAISTSLOT", [7] = "LEGSSLOT", [8] = "FEETSLOT",
    [11] = "FINGER0SLOT", [12] = "FINGER1SLOT", [13] = "TRINKET0SLOT", [14] = "TRINKET1SLOT",
    [16] = "MAINHANDSLOT", [17] = "SECONDARYHANDSLOT", [18] = "RANGEDSLOT",
}
local SLOT_PLAIN = {
    [1] = "Head", [2] = "Neck", [3] = "Shoulders", [15] = "Back", [5] = "Chest", [9] = "Wrists",
    [10] = "Hands", [6] = "Waist", [7] = "Legs", [8] = "Feet", [11] = "Ring 1", [12] = "Ring 2",
    [13] = "Trinket 1", [14] = "Trinket 2", [16] = "Main hand", [17] = "Off hand", [18] = "Ranged",
}
function RI.SlotName(slot)
    local g = SLOT_GLOBAL[slot] and _G[SLOT_GLOBAL[slot]]
    if type(g) == "string" and g ~= "" then return g end
    return RCL[SLOT_PLAIN[slot] or "?"]
end

-- always counted / counted with the box
local ENCHANT_ALWAYS = { [15] = true, [5] = true, [9] = true, [10] = true, [8] = true, [16] = true }
local ENCHANT_EXTRA  = { [1] = true, [7] = true, [3] = true }
-- what an off hand must be to take an enchant (a held-in-off-hand item cannot)
local OFFHAND_ENCHANTS = { INVTYPE_SHIELD = true, INVTYPE_WEAPON = true, INVTYPE_WEAPONOFFHAND = true }

------------------------------------------------------------------------
-- Saved
------------------------------------------------------------------------
function RI.DB()
    local db = RC.db
    if type(db) ~= "table" then return {} end
    if type(db.raidInspect) ~= "table" then db.raidInspect = {} end
    return db.raidInspect
end

local function Save()
    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
end

-- head, legs and shoulders counted? (nil saved = the client's own answer)
function RI.Extra()
    local v = RI.DB().extraSlots
    if v ~= nil then return v and true or false end
    return (RC.Flavor and RC:Flavor() == "tbc") and true or false
end
function RI.SetExtra(on)
    on = on and true or false
    local default = (RC.Flavor and RC:Flavor() == "tbc") and true or false
    RI.DB().extraSlots = (on ~= default) and on or nil
    Save()
    RI.Rejudge()
    RI.MarkDirty()
end

local SORTS = { group = true, name = true, ilvl = true, enchants = true, empty = true, addon = true }
function RI.Sort()
    local s = RI.DB().sort
    return SORTS[s] and s or "group"
end
function RI.SetSort(key)
    if not SORTS[key] then return end
    RI.DB().sort = (key ~= "group") and key or nil
    Save()
    RI.MarkDirty()
end

------------------------------------------------------------------------
-- Reading an item
------------------------------------------------------------------------
-- the enchant written in an item link (nil = none)
function RI.EnchantOf(link)
    if type(link) ~= "string" then return nil end
    local e = tonumber(link:match("item:%d+:(%d*)"))
    if e and e > 0 then return e end
    return nil
end

local function EquipLoc(link)
    if GetItemInfoInstant then
        local _, _, _, loc = GetItemInfoInstant(link)
        if loc then return loc end
    end
    return (select(9, GetItemInfo(link)))
end

-- item level, or nil while the game has not loaded the item yet
local function LevelOf(link)
    local detailed = (C_Item and C_Item.GetDetailedItemLevelInfo) or GetDetailedItemLevelInfo
    if detailed then
        local lvl = detailed(link)
        if type(lvl) == "number" and lvl > 0 then return lvl end
    end
    local lvl = select(4, GetItemInfo(link))
    if type(lvl) == "number" and lvl > 0 then return lvl end
    return nil
end

-- items: [slot] = link, false (nothing worn), or nil (worn, not loaded yet).
-- Returns { ilvl, bare = { slots with no enchant }, empty = { slots },
-- pending = true while an item is still loading }.
function RI.Judge(items, extra)
    local out = { bare = {}, empty = {} }
    local sum, n = 0, 0
    local main = items[16]
    local twoHand = type(main) == "string" and EquipLoc(main) == "INVTYPE_2HWEAPON"
    for _, slot in ipairs(SLOTS) do
        local link = items[slot]
        if link == nil then
            out.pending = true
        elseif link == false then
            -- a two-hander leaves the off hand empty on purpose
            if not (slot == 17 and twoHand) then out.empty[#out.empty + 1] = slot end
        else
            local lvl = LevelOf(link)
            if lvl then sum, n = sum + lvl, n + 1 else out.pending = true end
            local wants = ENCHANT_ALWAYS[slot] or (extra and ENCHANT_EXTRA[slot])
            if slot == 17 then wants = OFFHAND_ENCHANTS[EquipLoc(link) or ""] end
            if wants and not RI.EnchantOf(link) then out.bare[#out.bare + 1] = slot end
        end
    end
    if n > 0 then out.ilvl = sum / n end
    return out
end

-- what a unit wears right now: items, complete (false while a link loads)
function RI.Read(unit)
    local items, complete = {}, true
    for _, slot in ipairs(SLOTS) do
        local link = GetInventoryItemLink(unit, slot)
        if link then
            items[slot] = link
        elseif GetInventoryItemID(unit, slot) then
            complete = false
        else
            items[slot] = false
        end
    end
    return items, complete
end

------------------------------------------------------------------------
-- The group and what has been read
------------------------------------------------------------------------
local cache = {}     -- [guid] = { t, items, judged, complete }
local tried = {}     -- [guid] = when someone did not answer
local pending        -- { guid, t, reads }: the one asked for
local lastStep = 0
RI.cache = cache

function RI.Roster()
    local out = {}
    local function Add(unit)
        if not UnitExists(unit) then return end
        local guid = UnitGUID(unit)
        if not guid then return end
        local _, class = UnitClass(unit)
        out[#out + 1] = {
            unit = unit, guid = guid, name = UnitName(unit) or "?", class = class,
            index = #out + 1, me = UnitIsUnit(unit, "player") and true or false,
        }
    end
    if IsInRaid and IsInRaid() then
        for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do Add("raid" .. i) end
    else
        Add("player")
        for i = 1, 4 do Add("party" .. i) end
    end
    return out
end

function RI.Fresh(guid, now)
    local rec = cache[guid]
    return rec ~= nil and rec.complete and (now - rec.t) < KEEP
end

local function Store(guid, items, complete, now)
    cache[guid] = { t = now, items = items, complete = complete and true or false }
end

function RI.ReadMe(now)
    local guid = UnitGUID("player")
    if not guid then return end
    local items, complete = RI.Read("player")
    Store(guid, items, complete, now or GetTime())
end

-- judged once per read; again while an item was still loading
local function Judged(rec)
    if not rec.judged or rec.judged.pending then rec.judged = RI.Judge(rec.items, RI.Extra()) end
    return rec.judged
end
function RI.Rejudge()
    for _, rec in pairs(cache) do rec.judged = nil end
end

-- near enough, online, and the game will let us ask
function RI.Reachable(unit)
    if not UnitIsConnected(unit) then return false, "offline" end
    if UnitIsVisible and not UnitIsVisible(unit) then return false, "far" end
    -- (the range questions are not asked in a fight: the game does not
    -- answer them there, and nothing is read in a fight anyway)
    if InCombatLockdown() then return true end
    if CanInspect and not CanInspect(unit, false) then return false, "far" end
    if CheckInteractDistance and not CheckInteractDistance(unit, 1) then return false, "far" end
    return true
end

local function UnitOf(guid)
    for _, m in ipairs(RI.Roster()) do
        if m.guid == guid then return m.unit end
    end
    return nil
end

local function OwnInspectOpen()
    local f = rawget(_G, "InspectFrame")
    return f and f.IsShown and f:IsShown() and true or false
end

-- why nothing is being asked for right now (nil = it runs)
function RI.Paused()
    if InCombatLockdown() then return "fight" end
    if UnitIsDeadOrGhost("player") then return "dead" end
    if OwnInspectOpen() then return "inspect" end
    return nil
end

-- One step of the queue. Returns what it did: "closed", "paused",
-- "waiting", "asked" (and whose), or "idle".
function RI.Step(now)
    if not RI.open then return "closed" end
    if RI.Paused() then return "paused" end
    if pending then
        if now - pending.t < TIMEOUT then return "waiting" end
        tried[pending.guid] = now
        pending = nil
    end
    for _, m in ipairs(RI.Roster()) do
        if not m.me and not RI.Fresh(m.guid, now)
           and not (tried[m.guid] and now - tried[m.guid] < RETRY)
           and RI.Reachable(m.unit) then
            pending = { guid = m.guid, t = now, reads = 0 }
            NotifyInspect(m.unit)
            RC:DebugPrint("Raid gear: asked for " .. tostring(m.name), "raidinspect")
            return "asked", m.guid
        end
    end
    return "idle"
end

local function Finish(guid, items, complete, now)
    Store(guid, items, complete, now)
    -- (links that never loaded: what there is is shown, and they are
    -- asked for again later, not every step)
    tried[guid] = (not complete) and now or nil
    pending = nil
    -- let the game drop its hold on the player (never while the game's
    -- own Inspect window shows someone)
    if ClearInspectPlayer and not OwnInspectOpen() then ClearInspectPlayer() end
    RI.MarkDirty()
end

-- the answer to what was asked for
function RI.OnReady(guid)
    local p = pending
    if not (p and guid and p.guid == guid) then return false end
    local unit = UnitOf(guid)
    if not unit then pending = nil return false end
    local items, complete = RI.Read(unit)
    p.reads = p.reads + 1
    if complete or p.reads >= REREADS then
        Finish(guid, items, complete, GetTime())
    else
        -- some links are still loading: look again in a moment
        C_Timer.After(0.4, function()
            if pending == p and RI.open then RI.OnReady(guid) end
        end)
    end
    return true
end

function RI.Pending() return pending and pending.guid or nil end

-- "Scan again": everything read is dropped
function RI.Reset()
    for k in pairs(cache) do cache[k] = nil end
    for k in pairs(tried) do tried[k] = nil end
    pending = nil
    lastStep = 0
    RI.ReadMe()
    RI.MarkDirty()
end

------------------------------------------------------------------------
-- The rows
------------------------------------------------------------------------
local function VersionOf(m)
    if m.me then return RC.version and tostring(RC.version) or nil end
    local VC = RC.VersionCheck
    return VC and VC.VersionOf and VC:VersionOf(m.name) or nil
end

-- one line per member: { name, class, me, ilvl, bare, empty, version,
-- state = "read" | "old" | "offline" | "far" | "waiting", index }
function RI.Rows(now)
    now = now or GetTime()
    local rows = {}
    for _, m in ipairs(RI.Roster()) do
        local row = { name = m.name, class = m.class, me = m.me, index = m.index, guid = m.guid,
                      version = VersionOf(m) }
        local rec = cache[m.guid]
        if rec then
            local j = Judged(rec)
            row.ilvl, row.bare, row.empty, row.items = j.ilvl, j.bare, j.empty, rec.items
            row.state = (now - rec.t < KEEP) and "read" or "old"
        else
            local ok, why = RI.Reachable(m.unit)
            row.state = ok and "waiting" or why
        end
        rows[#rows + 1] = row
    end
    local sort = RI.Sort()
    if sort ~= "group" then
        -- unread rows go last whatever the sort; ties keep the group's order
        local function Key(r)
            if sort == "name" then return r.name end
            if sort == "ilvl" then return r.ilvl and -r.ilvl or nil end
            if sort == "enchants" then return r.bare and -#r.bare or nil end
            if sort == "empty" then return r.empty and -#r.empty or nil end
            if sort == "addon" then return r.version and 0 or 1 end
        end
        table_sort(rows, function(a, b)
            local ka, kb = Key(a), Key(b)
            if ka == nil and kb ~= nil then return false end
            if kb == nil and ka ~= nil then return true end
            if ka ~= kb and ka ~= nil then return ka < kb end
            return a.index < b.index
        end)
    end
    return rows
end

-- how many have been read, of how many
function RI.Progress(rows)
    local done = 0
    for _, r in ipairs(rows) do if r.items then done = done + 1 end end
    return done, #rows
end

------------------------------------------------------------------------
-- The window
------------------------------------------------------------------------
local W, ROW_H, HEAD_H, MAX_ROWS, MIN_ROWS = 600, 22, 24, 20, 5
local HEADER_H, FOOTER_H = 52, 56
local COLS = {   -- key, title, left edge, width, justify
    { "name",     "Name",       14, 200, "LEFT" },
    { "ilvl",     "Item level", 222, 80,  "CENTER" },
    { "enchants", "No enchant", 308, 90,  "CENTER" },
    { "empty",    "Empty",      404, 60,  "CENTER" },
    { "addon",    "Readycheck", 470, 100, "CENTER" },
}
local frame, ticker, events
local dirty = false

function RI.MarkDirty() dirty = true end

local function Col(cat, key, fb)
    local c = RC.GetColor and RC:GetColor(cat, key)
    if type(c) == "table" and c.r then return c end
    return fb or { r = 1, g = 1, b = 1 }
end

local function ClassColor(class)
    local cc = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if cc then return cc.r, cc.g, cc.b end
    local c = Col("text", "normal")
    return c.r, c.g, c.b
end

local STATE_TEXT = {
    offline = "offline", far = "out of range", waiting = "waiting",
}

local function SlotList(slots)
    local names = {}
    for i, slot in ipairs(slots) do names[i] = RI.SlotName(slot) end
    return table.concat(names, ", ")
end

local function RowTooltip(self)
    local row = self.data
    if not row then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local r, g, b = ClassColor(row.class)
    GameTooltip:SetText(row.name, r, g, b)
    local gray, red, white = Col("text", "gray"), Col("text", "red"), Col("text", "white")
    if not row.items then
        local why = row.state == "offline" and RCL["Offline."]
            or row.state == "far" and RCL["Too far away to read. Stand near them with this window open."]
            or RCL["In range. Their gear is read in a moment."]
        GameTooltip:AddLine(why, gray.r, gray.g, gray.b, true)
        GameTooltip:Show()
        return
    end
    local bare = {}
    for _, slot in ipairs(row.bare or {}) do bare[slot] = true end
    for _, slot in ipairs(SLOTS) do
        local link = row.items[slot]
        local label = RI.SlotName(slot)
        if link == false then
            -- (an off hand left empty by a two-hander is not listed as missing)
            local missing = false
            for _, s in ipairs(row.empty or {}) do if s == slot then missing = true end end
            if missing then
                GameTooltip:AddDoubleLine(label, RCL["empty"], gray.r, gray.g, gray.b, red.r, red.g, red.b)
            end
        elseif link == nil then
            GameTooltip:AddDoubleLine(label, RCL["loading"], gray.r, gray.g, gray.b, gray.r, gray.g, gray.b)
        else
            local text = link
            if bare[slot] then text = link .. "  " .. RCL["(no enchant)"] end
            local c = bare[slot] and red or white
            GameTooltip:AddDoubleLine(label, text, gray.r, gray.g, gray.b, c.r, c.g, c.b)
        end
    end
    if row.state == "old" then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(RCL["Read a while ago. It is read again when they are near."], gray.r, gray.g, gray.b, true)
    end
    GameTooltip:Show()
end

local function MakeRow(parent, i)
    local FLAT = RC.UI.FLAT or "Interface\\Buttons\\WHITE8X8"
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(i - 1) * ROW_H)
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -(i - 1) * ROW_H)
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetTexture(FLAT)
    local hover = Col("buttons", "hoverBackground")
    -- every other row a shade lighter; the rest see-through
    local stripe = Col("ui", "elementBackground")
    local norm = { r = stripe.r, g = stripe.g, b = stripe.b, a = (i % 2 == 0) and 0.35 or 0 }
    row.bg:SetVertexColor(norm.r, norm.g, norm.b, norm.a)
    RC.UI:AttachHover(row, norm, hover, {
        onEnter = RowTooltip,
        onLeave = function() GameTooltip:Hide() end,
    })
    row.cells = {}
    for _, col in ipairs(COLS) do
        local fs = RC:CreateFontString(row, "OVERLAY", nil, 11, "")
        fs:SetPoint("LEFT", row, "LEFT", col[3], 0)
        fs:SetWidth(col[4])
        fs:SetJustifyH(col[5])
        fs:SetWordWrap(false)
        row.cells[col[1]] = fs
    end
    return row
end

local function PaintRow(row, data)
    row.data = data
    local gray, red, green, white = Col("text", "gray"), Col("text", "red"), Col("text", "green"), Col("text", "white")
    local c = row.cells
    local r, g, b = ClassColor(data.class)
    c.name:SetText(data.name)
    c.name:SetTextColor(r, g, b, data.state == "offline" and 0.5 or 1)
    if data.items then
        local dim = data.state == "old"
        local base = dim and gray or white
        c.ilvl:SetText(data.ilvl and tostring(math_floor(data.ilvl + 0.5)) or "...")
        c.ilvl:SetTextColor(base.r, base.g, base.b)
        local nb, ne = #data.bare, #data.empty
        c.enchants:SetText(tostring(nb))
        local cb = nb > 0 and red or green
        c.enchants:SetTextColor(cb.r, cb.g, cb.b)
        c.empty:SetText(tostring(ne))
        local ce = ne > 0 and red or green
        c.empty:SetTextColor(ce.r, ce.g, ce.b)
    else
        c.ilvl:SetText(RCL[STATE_TEXT[data.state] or "waiting"])
        c.ilvl:SetTextColor(gray.r, gray.g, gray.b)
        c.enchants:SetText("")
        c.empty:SetText("")
    end
    if data.version then
        c.addon:SetText(data.version)
        c.addon:SetTextColor(green.r, green.g, green.b)
    else
        c.addon:SetText("-")
        c.addon:SetTextColor(gray.r, gray.g, gray.b)
    end
    row:Show()
end

local function StatusText(rows)
    local done, total = RI.Progress(rows)
    local paused = RI.Paused()
    if paused == "fight" then
        return RCL["Read %d of %d. Waiting for the fight to end."]:format(done, total)
    elseif paused == "dead" then
        return RCL["Read %d of %d. Waiting until you are alive."]:format(done, total)
    elseif paused == "inspect" then
        return RCL["Read %d of %d. Waiting while your Inspect window is open."]:format(done, total)
    elseif done >= total then
        return RCL["Everyone read (%d)."]:format(total)
    end
    return RCL["Read %d of %d. Stand near the others to read the rest."]:format(done, total)
end

function RI.Paint()
    local f = frame
    if not (f and f:IsShown()) then return end
    dirty = false
    local rows = RI.Rows(GetTime())
    f.shownRows = rows
    for i, data in ipairs(rows) do
        local row = f.rows[i]
        if not row then
            row = MakeRow(f.content, i)
            f.rows[i] = row
        end
        PaintRow(row, data)
    end
    for i = #rows + 1, #f.rows do f.rows[i]:Hide() f.rows[i].data = nil end
    local visible = math_max(MIN_ROWS, math_min(MAX_ROWS, #rows))
    f:SetHeight(HEADER_H + HEAD_H + visible * ROW_H + FOOTER_H + 2)
    f.content:SetHeight(math_max(1, #rows * ROW_H))
    if f.scrollBar and f.scrollBar.SyncRange then f.scrollBar:SyncRange(#rows * ROW_H, visible * ROW_H) end
    f.status:SetText(StatusText(rows))
    local sort = RI.Sort()
    local accent, gray = Col("ui", "accentGold"), Col("text", "gray")
    for key, btn in pairs(f.heads) do
        btn.sorted = (key == sort)
        local c = btn.sorted and accent or gray
        btn.text:SetTextColor(c.r, c.g, c.b, 1)
    end
end

local function Build()
    local UI = RC.UI
    local f = UI:CreatePopupShell("ReadycheckRaidInspect", {
        width = W, height = HEADER_H + HEAD_H + MIN_ROWS * ROW_H + FOOTER_H + 2,
        title = RCL["Raid gear check"],
        headerH = HEADER_H, footerH = FOOTER_H, strata = "HIGH",
        onClose = function() RI.Close() end,
    })
    f.rows, f.heads = {}, {}

    -- the column titles: click one to sort by it, again for the group's order
    local head = CreateFrame("Frame", nil, f.body)
    head:SetPoint("TOPLEFT", f.body, "TOPLEFT", 0, 0)
    head:SetPoint("TOPRIGHT", f.body, "TOPRIGHT", 0, 0)
    head:SetHeight(HEAD_H)
    for _, col in ipairs(COLS) do
        local key = col[1]
        local btn = UI:CreateLinkButton(head, RCL[col[2]], 11)
        btn:SetSize(col[4], HEAD_H)
        btn:SetPoint("LEFT", head, "LEFT", col[3], 0)
        btn.text:ClearAllPoints()
        btn.text:SetPoint(col[5] == "LEFT" and "LEFT" or "CENTER", btn, col[5] == "LEFT" and "LEFT" or "CENTER", 0, 0)
        -- the sorted column keeps the accent when the mouse leaves it
        btn:HookScript("OnLeave", function(self)
            if self.sorted then
                local a = Col("ui", "accentGold")
                self.text:SetTextColor(a.r, a.g, a.b, 1)
            end
        end)
        btn:SetScript("OnClick", function()
            RI.SetSort(RI.Sort() == key and "group" or key)
            RI.Paint()
        end)
        f.heads[key] = btn
    end

    local scroll = CreateFrame("ScrollFrame", nil, f.body)
    scroll:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", f.body, "BOTTOMRIGHT", -20, 0)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(W - 22, 1)
    scroll:SetScrollChild(content)
    f.scroll, f.content = scroll, content
    local sbAnchor = CreateFrame("Frame", nil, f.body)
    sbAnchor:SetWidth(16)
    sbAnchor:SetPoint("TOPRIGHT", head, "BOTTOMRIGHT", 0, 6)
    sbAnchor:SetPoint("BOTTOMRIGHT", f.body, "BOTTOMRIGHT", 0, -6)
    f.scrollBar = UI:AttachScrollbar(scroll, sbAnchor)

    f:AddFooterButton(RCL["Close"], 90, false, function() RI.Close() end, "right")
    local again = f:AddFooterButton(RCL["Scan again"], 110, true, function() RI.Reset() RI.Paint() end, "right")

    -- the box: head, legs and shoulders counted as needing an enchant
    local box = UI:CreateCheckbox(f.footer, RCL["Count head, legs and shoulders"], RI.Extra())
    box:ClearAllPoints()
    box:SetPoint("BOTTOMLEFT", f.footer, "BOTTOMLEFT", 16, 8)
    box:SetScript("OnClick", function(self)
        RI.SetExtra(self:GetChecked() and true or false)
        RI.Paint()
    end)
    f.extraBox = box

    f.status = RC:CreateFontString(f.footer, "OVERLAY", nil, 10, "")
    f.status:SetPoint("TOPLEFT", f.footer, "TOPLEFT", 16, -8)
    f.status:SetPoint("RIGHT", again, "LEFT", -10, 0)
    f.status:SetJustifyH("LEFT")
    f.status:SetWordWrap(false)
    UI:SkinPopup(f, { dims = { f.status } })

    -- dragged by its header, kept where it is put
    f.header:SetScript("OnDragStart", function()
        if InCombatLockdown() then return end
        f.__rcDragging = true
        f:StartMoving()
    end)
    f.header:SetScript("OnDragStop", function()
        if not f.__rcDragging then return end
        f.__rcDragging = nil
        f:StopMovingOrSizing()
        if RC.Position and RC.Position.IsBound(f) then
            RC.Position.SaveFrame(f)
            RC.Position.RestoreFrame(f)
        end
    end)
    -- closed any other way (Escape, the mover): the same tidy-up
    f:HookScript("OnHide", function() if RI.open then RI.Closed() end end)
    -- shown by something else (the mover): what is known, so it has its size
    f:HookScript("OnShow", function() if not RI.open then RI.Paint() end end)
    if RC.Position and RC.Position.Bind then
        RC.Position.Bind(f, RI.DB, { point = "TOP", xKey = "x", yKey = "y", default = { point = "CENTER", x = 0, y = 220 } })
        RC.Position.RestoreFrame(f)
    end
    if RC.UIMover and RC.UIMover.RegisterFrame then
        RC.UIMover:RegisterFrame("raidInspect", f, "Raid Gear Check",
            { point = "CENTER", relPoint = "CENTER", x = 0, y = 220 })
    end
    if type(UISpecialFrames) == "table" then
        local known = false
        for _, n in ipairs(UISpecialFrames) do if n == "ReadycheckRaidInspect" then known = true end end
        if not known then UISpecialFrames[#UISpecialFrames + 1] = "ReadycheckRaidInspect" end
    end
    f:Hide()
    return f
end

------------------------------------------------------------------------
-- Open and closed
------------------------------------------------------------------------
local WATCHED = { "INSPECT_READY", "GROUP_ROSTER_UPDATE", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
                  "PLAYER_EQUIPMENT_CHANGED", "GET_ITEM_INFO_RECEIVED" }
local meChanged = false

local function OnEvent(_, event, arg1)
    if event == "INSPECT_READY" then
        RI.OnReady(arg1)
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        meChanged, dirty = true, true
    else
        -- (the item-loaded event can come in bursts: a mark, never work)
        dirty = true
    end
end

local function Tick()
    if not RI.open then return end
    local now = GetTime()
    if meChanged and not InCombatLockdown() then
        meChanged = false
        RI.ReadMe(now)
    end
    if now - lastStep >= STEP then
        lastStep = now
        local did = RI.Step(now)
        if did == "asked" or did == "paused" then dirty = true end
    end
    if dirty then RI.Paint() end
end

function RI.Listening() return events ~= nil and events.on == true end
function RI.Ticking() return ticker ~= nil end

function RI.Open()
    if RI.open then return true end
    if InCombatLockdown() then
        RC:Print(RCL["The raid gear check opens outside a fight."])
        return false
    end
    if not (RC.UI and RC.UI.CreatePopupShell and RC.db) then return false end
    if not frame then frame = Build() end
    RI.open = true
    local now = GetTime()
    for guid, rec in pairs(cache) do
        if now - rec.t > FORGET then cache[guid] = nil end
    end
    RI.ReadMe(now)
    lastStep = 0
    if not events then
        events = CreateFrame("Frame")
        events:SetScript("OnEvent", OnEvent)
    end
    for _, e in ipairs(WATCHED) do events:RegisterEvent(e) end
    events.on = true
    if not ticker then
        if RC.Profiler and RC.Profiler.TrackTicker then
            ticker = RC.Profiler:TrackTicker("RaidInspect", TICK, Tick)
        else
            ticker = C_Timer.NewTicker(TICK, Tick)
        end
    end
    if frame.extraBox then frame.extraBox:SetChecked(RI.Extra()) end
    frame:Show()
    RI.Paint()
    return true
end

-- the tidy-up, however the window went away
function RI.Closed()
    RI.open = false
    pending = nil
    if events and events.on then
        events:UnregisterAllEvents()
        events.on = false
    end
    if ticker then ticker:Cancel() ticker = nil end
    if frame and GameTooltip then
        for _, row in ipairs(frame.rows) do
            if GameTooltip:IsOwned(row) then GameTooltip:Hide() break end
        end
    end
end

function RI.Close()
    if not RI.open then return end
    RI.Closed()
    if frame then frame:Hide() end
end

function RI.Toggle()
    if RI.open then RI.Close() else RI.Open() end
end

function RI.Frame() return frame end
