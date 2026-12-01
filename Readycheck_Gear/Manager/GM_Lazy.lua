------------------------------------------------------------------------
-- Readycheck - Gear Manager: lazy mode
-- (2026-11-29, Zac: "i kinda want a lazy mode that will swap to a gear set
-- when targeting any boss in any raid then trash set after. and then when
-- i zone into a raid if this mode is enabled it should allow me to pick
-- lazy mode etc. this would be useful for like old raids and stuff")
--
-- TWO SETS, NO BOSS PAGES. A boss set and a trash set. In a raid:
--   * target a boss, out of a fight: the boss set goes on;
--   * the fight is over and you are not looking at a living boss: the
--     trash set goes on;
--   * target trash, out of a fight: the trash set goes on.
-- A target that is nothing you can attack changes nothing, so the boss
-- set stays on while you walk up to the boss with no target.
--
-- ONLY A CHANGE OF SIDE MOVES GEAR (2026-11-29, Zac: "the lazy mode will
-- try to swap after every time i target a mob then deselct it it was a bit
-- annoying to play with"). It compared what you wear with the set at every
-- target, and anything that had moved a piece since (a trinket swap, a
-- hotswap, your own hand, a set that cannot go on whole) made it put the
-- set on again, target after target. Now it remembers which side it last
-- put on: trash after trash does nothing, a boss after trash swaps once.
--
-- ANY RAID. A boss is what the game itself marks as one
-- (UnitClassification "worldboss", or a skull for a level). No list of
-- names, so it works in raids Readycheck has no boss pages for and on
-- every game version.
--
-- WHICH RAIDS (2026-11-29, Zac: "i kinda want the lazy mode to work with
-- the raid profile picker", "or if no profiles are made for a raid it just
-- defaults to lazy mode").
--   * A raid with no profile that has anything set up (any old raid, any
--     raid Readycheck has no boss pages for): lazy mode, without asking.
--   * A raid with profiles made: the raid profile picker opens at the door
--     with a "Lazy mode" row under the profiles (RC:ShowRaidProfilePicker
--     asks LZ.PickerRow). A click on that row = lazy mode; a click on a
--     profile = that profile and its boss pages' gear. The answer is kept
--     per raid; the picker opens again when that raid was last answered
--     more than 12 hours ago, so a run back in after a wipe does not ask.
--     Until it is answered the raid runs on its last answer, or on its
--     profiles (as without lazy mode) the first time.
--   * "Offer lazy mode in the raid profile picker" unticked: every raid is
--     lazy mode, and the picker is the plain one.
-- The Lazy mode tab can change the raid you stand in at any time, and
-- there also to "no gear swaps".
--
-- IN A FIGHT (fact, not a choice). The game does not let an addon change
-- armour in a fight. A boss targeted when the fight has already started
-- gets nothing; what fits is put on when the fight ends. Dead: when you
-- are alive again. A hotswap in flight: tried again once a second, twenty
-- times at most.
--
-- WHO ELSE MOVES GEAR. While the raid you are in runs on lazy mode, or on
-- "no gear swaps", the boss pages' gear (target set, after-kill set, slot
-- overrides, the after-boss set picker) stands down: RC:RunEngageGearSwap
-- and RC:CheckGearSetPrompt ask RC.LazyGear.HoldsPages() first. Boss
-- trinket locks and the trinket queue are not touched.
--
-- SAVED: RC.db.gearLazy = { use, bossSet, trashSet, ask, announce,
-- picked = { [raid name] = { mode, at } } }. ask and announce are nil
-- until changed (nil = what ships: LZ.DEFAULTS). Ships empty: off until
-- switched on.
--
-- COST. Three events, each a flag and one short timer; the work is two
-- or three unit calls. Nothing runs while it is off or outside a raid.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end
local GM = RC.GearManager
if not GM then return end

local type, tostring, time, pcall = type, tostring, time, pcall
local string_format = string.format
local GetTime, InCombatLockdown = GetTime, InCombatLockdown

local LZ = {}
RC.LazyGear = LZ

LZ.DEFAULTS = { ask = true, announce = false }
LZ.ASK_AGAIN_AFTER = 12 * 3600
LZ.RETRIES = 20

local zone = nil            -- the raid we are in (its name), nil anywhere else
local mode = nil            -- "lazy" | "pages" | "off" for this raid, nil outside one
local pending = nil         -- "boss" | "trash": a set the game would not let us put on yet
local side = nil            -- "boss" | "trash": the side lazy mode last put on (or found on);
                            -- the same side again never moves gear
local lookTimer, fightTimer, zoneTimer, retryTimer = false, false, false, false
local retryN = 0

------------------------------------------------------------------------
-- SETTINGS
------------------------------------------------------------------------
-- the saved table, made when missing
function LZ.DB()
    local db = RC.db
    if type(db) ~= "table" then return nil end
    if type(db.gearLazy) ~= "table" then db.gearLazy = {} end
    local s = db.gearLazy
    if type(s.picked) ~= "table" then s.picked = {} end
    return s
end
local function Save()
    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
end
-- the settings page's "right now" line, while it is on show
local function Tell()
    if LZ.OnState then pcall(LZ.OnState) end
end
-- nil saved = what Readycheck ships
function LZ.Opt(key)
    local s = LZ.DB()
    local v = s and s[key]
    if v == nil then return LZ.DEFAULTS[key] end
    return v
end
function LZ.SetOpt(key, v)
    local s = LZ.DB()
    if not s or LZ.DEFAULTS[key] == nil then return end
    s[key] = v and true or false
    Save()
    if key == "ask" then LZ.Zone("ask") end
end
function LZ.Use()
    local s = LZ.DB()
    return (s and s.use == true) or false
end
function LZ.SetUse(on)
    local s = LZ.DB()
    if not s then return end
    s.use = on and true or false
    Save()
    LZ.Zone("switch")
end
-- which: "boss" | "trash"
function LZ.Set(which)
    local s = LZ.DB()
    local v = s and s[which == "boss" and "bossSet" or "trashSet"]
    return type(v) == "string" and v or ""
end
function LZ.SetSet(which, name)
    local s = LZ.DB()
    if not s then return end
    s[which == "boss" and "bossSet" or "trashSet"] = type(name) == "string" and name or ""
    -- (another set for the side that is on: the next target puts it on)
    if side == which then side = nil end
    Save()
    Tell()
end
function LZ.SetExists(name)
    if type(name) ~= "string" or name == "" then return false end
    if RC.AutoSets and RC.AutoSets.SetExists then return RC.AutoSets.SetExists(name) end
    return (GM.sets and GM.sets[name]) and true or false
end

------------------------------------------------------------------------
-- WHERE AND WHAT
------------------------------------------------------------------------
-- the raid we stand in (its name), nil anywhere else
function LZ.RaidName()
    if not IsInInstance then return nil end
    local inside, kind = IsInInstance()
    if not inside or kind ~= "raid" then return nil end
    local name = GetInstanceInfo and GetInstanceInfo()
    if type(name) ~= "string" or name == "" then name = GetRealZoneText and GetRealZoneText() end
    if type(name) ~= "string" or name == "" then name = "Raid" end
    return name
end
-- something I can fight: there, alive, attackable, not a player
local function Enemy(unit)
    if not UnitExists(unit) or UnitIsDead(unit) then return false end
    if UnitIsPlayer and UnitIsPlayer(unit) then return false end
    if UnitCanAttack and not UnitCanAttack("player", unit) then return false end
    return true
end
-- what the game itself marks as a boss
function LZ.IsBoss(unit)
    unit = unit or "target"
    if not Enemy(unit) then return false end
    if UnitClassification and UnitClassification(unit) == "worldboss" then return true end
    if UnitLevel and UnitLevel(unit) == -1 then return true end
    return false
end
function LZ.Zone_() return zone end
function LZ.Mode() return mode end
-- lazy mode is the pick for the raid we are in
function LZ.Active() return mode == "lazy" end
-- the boss pages' gear stands down here: the raid runs on lazy mode, or
-- on no gear swaps at all
function LZ.HoldsPages() return mode == "lazy" or mode == "off" end
-- this game version has boss pages with gear on them (Core_Flavor): where
-- it has none, no raid has profiles to ask about
function LZ.PagesHere()
    return (RC.FeatureOn and RC:FeatureOn("boss_gear_target")) and true or false
end
-- the raid we stand in, by the name its profiles are kept under (nil for
-- a raid Readycheck has no boss pages for)
local function ProfileRaid()
    return (RC.GetEffectiveRaidName and RC:GetEffectiveRaidName()) or nil
end
-- how many profiles with anything set up the raid we stand in has
function LZ.ProfilesMade()
    if not LZ.PagesHere() then return 0 end
    local name = ProfileRaid()
    if not (name and RC.CountMadeRaidProfiles) then return 0 end
    return RC:CountMadeRaidProfiles(name)
end
-- what the Lazy mode tab offers for the raid we stand in, in order
function LZ.Offered()
    if LZ.ProfilesMade() > 0 then return { "lazy", "pages", "off" } end
    return { "lazy", "off" }
end
-- the boss set is what lazy mode last put on (the spec and stance rules
-- leave it alone when "a boss swap comes first" is ticked: GM_AutoSets)
function LZ.BossOn()
    return (mode == "lazy" and side == "boss") and true or false
end

------------------------------------------------------------------------
-- PUTTING A SET ON
------------------------------------------------------------------------
local function HotswapBusy()
    local HS = RC.Hotswap
    if not HS then return false end
    return (HS.queueSet ~= nil or HS.restorePending == true or HS.combatQueue ~= nil) and true or false
end
local Wear
local function Retry()
    if retryTimer then return end
    retryTimer = true
    C_Timer.After(1.0, function()
        retryTimer = false
        if not pending or mode ~= "lazy" then retryN = 0 return end
        retryN = retryN + 1
        if retryN > LZ.RETRIES then pending, retryN = nil, 0 return end
        if Wear(pending, "retry") ~= "wait" then retryN = 0 end
    end)
end
-- which: "boss" | "trash". Returns "done", "same" (this side is already
-- the one put on, or the set is found on), "none"
-- (no set picked for it), "missing" (the picked set is gone), "wait" (a
-- fight, dead, a hotswap in flight: tried again by itself).
Wear = function(which, why)
    local name = LZ.Set(which)
    if name == "" then pending = nil return "none" end
    if not LZ.SetExists(name) then pending = nil return "missing" end
    -- this side is the one already put on: nothing, whatever moved since
    if side == which then pending = nil return "same" end
    if InCombatLockdown() or (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")) then
        pending = which             -- (the end of the fight, or coming back to life, tries again)
        return "wait"
    end
    if HotswapBusy() then
        pending = which
        Retry()
        return "wait"
    end
    pending = nil
    side = which
    if GM.sets and GM.sets[name] and GM.IsSetEquipped and GM:IsSetEquipped(name) then return "same" end
    local text = which == "boss" and RCL["Lazy mode: a boss"] or RCL["Lazy mode: trash"]
    -- the swap notice's second line says why
    if RC.NoteSwapContext then RC:NoteSwapContext(text) end
    LZ.last = { set = name, which = which, at = GetTime() }
    RC:EquipGearSet(name)
    if LZ.Opt("announce") and RC.Print then
        RC:Print(string_format(RCL["Lazy mode: %s (%s)"], name, which == "boss" and RCL["boss"] or RCL["trash"]))
    end
    if RC.DebugPrint then RC:DebugPrint("LazyGear: " .. tostring(name) .. " for " .. which .. " (" .. tostring(why) .. ")", "gear") end
    return "done"
end

-- Out of a fight: what the target asks for. "off" when lazy mode is not
-- running here, "none" when the target asks for nothing.
function LZ.Look(why)
    if mode ~= "lazy" then return "off" end
    local result
    if LZ.IsBoss("target") then
        result = Wear("boss", why or "target")
    elseif Enemy("target") then
        result = Wear("trash", why or "target")
    else
        result = "none"
    end
    Tell()
    return result
end
-- The fight is over: the boss set when a living boss is still the target
-- (a wipe, a reset), the trash set otherwise.
function LZ.AfterFight()
    if mode ~= "lazy" then return "off" end
    local result = Wear(LZ.IsBoss("target") and "boss" or "trash", "after the fight")
    Tell()
    return result
end

------------------------------------------------------------------------
-- THE PICK FOR THIS RAID
------------------------------------------------------------------------
local function Valid(m)
    return m == "lazy" or m == "pages" or m == "off"
end
-- What the raid we stand in runs on, from what is saved, and whether its
-- door is still to be answered.
local function Saved(name)
    if not LZ.Opt("ask") then return "lazy", false end
    local was = LZ.DB().picked[name]
    local pick = (type(was) == "table" and Valid(was.mode)) and was.mode or nil
    -- no profiles made: lazy mode without asking ("no gear swaps", picked on the tab, stands)
    if LZ.ProfilesMade() == 0 then return pick == "off" and "off" or "lazy", false end
    local fresh = pick ~= nil and (time() - (tonumber(was.at) or 0)) <= LZ.ASK_AGAIN_AFTER
    return pick or "pages", not fresh
end
-- m: "lazy" | "pages" | "off". Kept for this raid.
function LZ.SetMode(m)
    -- (a click in the picker can come before the look a moment after zoning in)
    if not zone then zone = LZ.Use() and LZ.RaidName() or nil end
    if not zone or not Valid(m) then return false end
    local s = LZ.DB()
    if not s then return false end
    mode = m
    pending, side = nil, nil
    s.picked[zone] = { mode = m, at = time() }
    Save()
    if RC.DebugPrint then RC:DebugPrint("LazyGear: " .. zone .. " runs on '" .. m .. "'", "gear") end
    if m == "lazy" and not InCombatLockdown() then LZ.Look("picked") else Tell() end
    return true
end

------------------------------------------------------------------------
-- THE DOOR: A ROW IN THE RAID PROFILE PICKER
------------------------------------------------------------------------
local LAZY_ICON = "Interface\\Icons\\Spell_Nature_Sleep"
local function Picker()
    local f = _G.ReadycheckProfilePicker
    return (f and f:IsShown()) and f or nil
end
-- lazy mode is offered in the picker of the raid we stand in
function LZ.Asks()
    return (LZ.Use() and LZ.Opt("ask") and LZ.RaidName() ~= nil and LZ.ProfilesMade() > 0) and true or false
end
local function SetLine(which)
    local name = LZ.Set(which)
    if name == "" then return RCL["none picked"] end
    if not LZ.SetExists(name) then return string_format(RCL["%s (this set is gone)"], name) end
    return name
end
-- For RC:ShowRaidProfilePicker(raidName): the row to list under that
-- raid's profiles, nil when lazy mode is not offered there.
--   name, sub, icon   what the row shows
--   active            lazy mode is what this raid runs on now
--   onClick()         the row was clicked
--   onProfile()       a profile was clicked instead
function LZ.PickerRow(raidName)
    if raidName == nil or raidName ~= ProfileRaid() or not LZ.Asks() then return nil end
    local name, now = LZ.RaidName(), mode
    if name ~= zone or not now then now = Saved(name) end
    local boss = LZ.Set("boss")
    return {
        name = RCL["Lazy mode"],
        sub = string_format(RCL["Boss: %s, trash: %s"], SetLine("boss"), SetLine("trash"))
            .. (now == "lazy" and RCL[" \194\183 on"] or ""),
        icon = (LZ.SetExists(boss) and RC.GetGearSetIcon and RC:GetGearSetIcon(boss)) or LAZY_ICON,
        active = now == "lazy",
        onClick = function() LZ.SetMode("lazy") end,
        onProfile = function() LZ.SetMode("pages") end,
    }
end
-- Opens the picker of the raid we stand in, with lazy mode's row.
function LZ.Ask()
    local raid = ProfileRaid()
    if not (raid and RC.ShowRaidProfilePicker and LZ.Asks()) then return false end
    local f = Picker()
    -- (it opened by its own rule a moment ago, with the row)
    if f and f.raidName == raid and f.lazyRow then return true end
    RC:ShowRaidProfilePicker(raid)
    return true
end
-- The picker is open with a row that is no longer offered (the switch or
-- "offer" unticked, the raid left): the plain picker, or none when it was
-- only open for the row.
local function DropRow()
    local f = Picker()
    if not (f and f.lazyRow) or LZ.Asks() then return end
    if (f.profileCount or 0) > 1 then
        RC:ShowRaidProfilePicker(f.raidName)
    else
        f.lazyRow = false
        f.ClosePicker()
    end
end

-- Where am I now? Called a moment after every zone change, and when the
-- switch or "offer" is changed.
function LZ.Zone(why)
    local name = LZ.Use() and LZ.RaidName() or nil
    if not name then
        zone, mode, pending, side, LZ.last = nil, nil, nil, nil, nil
        DropRow()
        Tell()
        return
    end
    if name == zone and mode and why ~= "ask" then return end
    if name ~= zone then pending, side = nil, nil end
    zone = name
    local ask
    mode, ask = Saved(name)
    if ask then LZ.Ask() else DropRow() end
    Tell()
end
-- for the settings page
function LZ.Status()
    return { zone = zone, mode = mode, pending = pending, boss = LZ.IsBoss("target"),
             combat = InCombatLockdown() and true or false, last = LZ.last }
end
-- (tests)
function LZ._State() return zone, mode, pending end

------------------------------------------------------------------------
-- EVENTS
------------------------------------------------------------------------
local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "PLAYER_TARGET_CHANGED",
                     "PLAYER_REGEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST" }) do
    pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        -- (the game still answers for the old place for a moment)
        if not zoneTimer then
            zoneTimer = true
            C_Timer.After(2.5, function() zoneTimer = false LZ.Zone("zone") end)
        end
        return
    end
    if mode ~= "lazy" then return end
    if event == "PLAYER_TARGET_CHANGED" then
        if InCombatLockdown() or lookTimer then return end
        lookTimer = true
        C_Timer.After(0.2, function()
            lookTimer = false
            if not InCombatLockdown() then LZ.Look("target") end
        end)
    elseif event == "PLAYER_REGEN_ENABLED" then
        -- (after the swaps queued in the fight, which land in the first half second)
        if fightTimer then return end
        fightTimer = true
        C_Timer.After(0.8, function()
            fightTimer = false
            if not InCombatLockdown() then LZ.AfterFight() end
        end)
    elseif pending then     -- alive again
        C_Timer.After(0.5, function()
            if pending and mode == "lazy" then
                Wear(pending, "alive")
                Tell()
            end
        end)
    end
end)
