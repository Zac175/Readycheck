------------------------------------------------------------------------
-- Readycheck - Gear Manager: riding, drinking, instances, resting
-- (2026-12-01, Zac after the NaowhForever audit: "kinda like all 12 build
-- it all". The spec & stance rules know your stance and spec; this is the
-- other half: where you are and what you are doing.)
--
-- FOUR SITUATIONS, EACH WITH ITS OWN SET (or none):
--   riding    on a mount (a flight path is not riding)
--   drinking  the Drink buff is on you
--   instance  inside a raid, a dungeon or a battleground
--   resting   in a city or an inn
-- When more than one holds, the first in that order wins. A situation
-- with no set picked is as if it did not exist.
--
-- WHAT IT DOES. When the situation CHANGES (not while it stays the same):
--   * into one: the set you are wearing is remembered - when it is one
--     of your saved sets - and the situation's set goes on;
--   * from one to another: the other's set goes on, what was remembered
--     stays remembered;
--   * out of all of them: the remembered set goes back on. If you put
--     another set on by hand in the meantime, that one is kept and
--     nothing is put back.
-- What was remembered and which situation is on are saved, so logging
-- out on a mount or in town still puts your set back the next time.
--
-- WHO ELSE MOVES GEAR.
--   * A fight: armor cannot change in one. The change is acted on when
--     the fight ends, for the situation you are in THEN.
--   * Dead: waits until you are alive.
--   * A boss gear swap, lazy mode's boss set, a hotswap in flight: it
--     waits and looks again once a second, a few times.
--   * In a raid that runs on lazy mode, the "instance" situation stands
--     down: lazy mode's two sets are the raid's gear.
--
-- SAVED: RC.db.gearSituations = { use, sets = { mounted, drinking,
-- instance, resting }, back, announce, on, returnTo }. A setting that is
-- nil is its shipped value (SG.DEFAULTS). Off until switched on.
--
-- COST. Nothing is listened to while it is off or no set is picked.
-- On: the mount / rest / zone events and (only with a riding or a
-- drinking set) the shared aura callback, half a second apart at most;
-- each only starts one short timer, and the work is four cheap checks.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end
local GM = RC.GearManager
if not GM then return end

local InCombatLockdown, GetTime, C_Timer = InCombatLockdown, GetTime, C_Timer
local type, ipairs, tostring = type, ipairs, tostring
local string_format = string.format

local SG = {}
RC.SituationGear = SG
GM.Situations = SG

SG.KINDS = { "mounted", "drinking", "instance", "resting" }      -- the first that holds wins
SG.LABEL = { mounted = "Riding", drinking = "Drinking", instance = "In a raid, dungeon or battleground",
    resting = "Resting (a city or an inn)" }
SG.DEFAULTS = {
    back = true,          -- when no situation holds any more, the set worn before goes back on
    announce = false,     -- a chat line for each of its swaps
}
SG.DELAY = 0.5            -- seconds after a change before anything moves (a quick there-and-back does nothing)
SG.RETRIES = 8
SG.DRINK = 430            -- (any rank: they share the buff's name)

------------------------------------------------------------------------
-- SETTINGS
------------------------------------------------------------------------
function SG.DB()
    local db = RC.db
    if type(db) ~= "table" then return nil end
    if type(db.gearSituations) ~= "table" then db.gearSituations = {} end
    local s = db.gearSituations
    if type(s.sets) ~= "table" then s.sets = {} end
    return s
end
local function Save()
    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
end
local function Tell()
    if SG.OnState then pcall(SG.OnState) end
end
function SG.Opt(key)
    local s = SG.DB()
    local v = s and s[key]
    if v == nil then return SG.DEFAULTS[key] end
    return v
end
function SG.Use()
    local s = SG.DB()
    return (s and s.use == true) or false
end
function SG.Set(kind)
    local s = SG.DB()
    local v = s and s.sets[kind]
    return type(v) == "string" and v or ""
end
function SG.SetExists(name)
    if type(name) ~= "string" or name == "" then return false end
    if RC.AutoSets and RC.AutoSets.SetExists then return RC.AutoSets.SetExists(name) end
    return (GM.sets and GM.sets[name]) and true or false
end
-- is any situation given a set
function SG.AnySet()
    for _, k in ipairs(SG.KINDS) do
        if SG.Set(k) ~= "" then return true end
    end
    return false
end

------------------------------------------------------------------------
-- WHAT HOLDS RIGHT NOW
------------------------------------------------------------------------
local drinkName
local function Drinking()
    if drinkName == nil then
        local fn = _G.GetSpellInfo or (RC.Compat and RC.Compat.GetSpellInfo)
        drinkName = (fn and fn(SG.DRINK)) or false
    end
    if not drinkName then return false end
    if AuraUtil and AuraUtil.FindAuraByName then
        return AuraUtil.FindAuraByName(drinkName, "player", "HELPFUL") ~= nil
    end
    if UnitBuff then
        for i = 1, 40 do
            local name = UnitBuff("player", i)
            if not name then return false end
            if name == drinkName then return true end
        end
    end
    return false
end
SG.Drinking = Drinking

local TESTS = {
    mounted = function()
        return (IsMounted and IsMounted() and not (UnitOnTaxi and UnitOnTaxi("player"))) and true or false
    end,
    drinking = Drinking,
    instance = function()
        if not IsInInstance then return false end
        local inside, kind = IsInInstance()
        if not inside or not (kind == "raid" or kind == "party" or kind == "pvp") then return false end
        -- a raid on lazy mode: its two sets are the raid's gear
        if RC.LazyGear and RC.LazyGear.Active and RC.LazyGear.Active() then return false end
        return true
    end,
    resting = function() return (IsResting and IsResting()) and true or false end,
}
function SG.Holds(kind)
    local fn = TESTS[kind]
    return (fn and fn()) and true or false
end
-- the situation that is on: the first that holds and has a set (nil: none)
function SG.Now()
    for _, k in ipairs(SG.KINDS) do
        if SG.Set(k) ~= "" and SG.Holds(k) then return k end
    end
    return nil
end

------------------------------------------------------------------------
-- PUTTING A SET ON
------------------------------------------------------------------------
local pending, retryN, retryTimer = false, 0, false
local function Busy()
    local AS = RC.AutoSets
    if AS and AS.BossBusy and AS.BossBusy() then return true end
    if AS and AS.HotswapBusy and AS.HotswapBusy() then return true end
    return false
end
local function Worn()
    if GM.GetCurrentEquippedSet then return GM:GetCurrentEquippedSet() end
    return nil
end
local function IsOurSet(name)
    for _, k in ipairs(SG.KINDS) do
        if SG.Set(k) == name then return true end
    end
    return false
end
local function PutOn(name, why)
    if not SG.SetExists(name) then return false end
    if GM.sets and GM.sets[name] and GM.IsSetEquipped and GM:IsSetEquipped(name) then return true end
    if RC.NoteSwapContext then RC:NoteSwapContext(why) end
    SG.last = { set = name, why = why, at = GetTime() }
    RC:EquipGearSet(name)
    if SG.Opt("announce") and RC.Print then RC:Print(string_format("%s: %s", why, name)) end
    if RC.DebugPrint then RC:DebugPrint("SituationGear: " .. tostring(name) .. " (" .. tostring(why) .. ")", "gear") end
    return true
end

local Check
local function Retry()
    if retryTimer then return end
    retryTimer = true
    C_Timer.After(1.0, function()
        retryTimer = false
        if not pending then retryN = 0 return end
        retryN = retryN + 1
        if retryN > SG.RETRIES then pending, retryN = false, 0 return end
        Check("retry")
    end)
end

-- Acts on a change of situation. Returns "off", "same", "wait" (a fight,
-- dead, another swap in flight: looked at again by itself), "on" (a
-- situation's set went on), "back" (the remembered set went back on),
-- "kept" (left a situation; nothing to put back, or you changed sets by
-- hand).
Check = function(why)
    local s = SG.DB()
    if not (s and SG.Use()) then return "off" end
    local now = SG.Now()
    if now == s.on then pending = false return "same" end
    if InCombatLockdown() or (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")) then
        pending = true              -- (the end of the fight, or coming back to life, looks again)
        return "wait"
    end
    if Busy() then
        pending = true
        Retry()
        return "wait"
    end
    pending = false
    local was = s.on
    if now then
        -- into a situation (from none): remember what is worn, when it is a saved set of yours
        if was == nil and SG.Opt("back") then
            local worn = Worn()
            s.returnTo = (type(worn) == "string" and worn ~= "" and not IsOurSet(worn)) and worn or nil
        end
        s.on = now
        PutOn(SG.Set(now), SG.LABEL[now])
        Save()
        Tell()
        return "on"
    end
    -- out of every situation
    s.on = nil
    local back = s.returnTo
    s.returnTo = nil
    local result = "kept"
    if SG.Opt("back") and type(back) == "string" and back ~= "" then
        -- (a set put on by hand while it lasted is kept: only our own set is replaced)
        local worn = Worn()
        if worn == nil or worn == SG.Set(was) then
            if PutOn(back, "Back to what you wore") then result = "back" end
        end
    end
    Save()
    Tell()
    return result
end
SG.Check = Check

------------------------------------------------------------------------
-- LISTENING (only while it is on and a set is picked)
------------------------------------------------------------------------
local ev, timer, listening, auraOn = nil, false, false, false
local function Soon(why)
    if timer then return end
    timer = true
    C_Timer.After(SG.DELAY, function()
        timer = false
        Check(why)
    end)
end
SG.Soon = Soon
function SG.Listening() return listening end
function SG.WatchingAuras() return auraOn end

function SG.Apply()
    local want = SG.Use() and SG.AnySet()
    if not want then
        if listening then
            listening = false
            if ev then ev:UnregisterAllEvents() end
        end
        if auraOn then
            auraOn = false
            if RC.UnregisterUnitAuraCallback then RC:UnregisterUnitAuraCallback("SituationGear") end
        end
        pending = false
        return
    end
    if not ev then
        ev = CreateFrame("Frame")
        ev:SetScript("OnEvent", function(_, event)
            if event == "PLAYER_REGEN_ENABLED" then
                -- (after the swaps queued in the fight, which land in the first half second)
                C_Timer.After(0.8, function() if not InCombatLockdown() then Check("after the fight") end end)
            elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
                -- (the game still answers for the old place for a moment)
                C_Timer.After(2.5, function() Check("zone") end)
            else
                Soon(event)
            end
        end)
    end
    if not listening then
        listening = true
        for _, e in ipairs({ "PLAYER_MOUNT_DISPLAY_CHANGED", "PLAYER_UPDATE_RESTING", "ZONE_CHANGED_NEW_AREA",
                             "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST" }) do
            pcall(ev.RegisterEvent, ev, e)
        end
    end
    -- the Drink buff, and a mount on a client without the mount event: the shared aura callback
    local wantAuras = SG.Set("drinking") ~= "" or SG.Set("mounted") ~= ""
    if wantAuras and not auraOn then
        auraOn = true
        if RC.RegisterUnitAuraCallback then RC:RegisterUnitAuraCallback("SituationGear", 0.5, function() Soon("aura") end) end
    elseif not wantAuras and auraOn then
        auraOn = false
        if RC.UnregisterUnitAuraCallback then RC:UnregisterUnitAuraCallback("SituationGear") end
    end
end

-- the setters the page calls
function SG.SetUse(on)
    local s = SG.DB()
    if not s then return end
    s.use = on and true or false
    if not s.use then s.on, s.returnTo = nil, nil end
    Save()
    SG.Apply()
    if s.use then Soon("switch") end
    Tell()
end
function SG.SetSet(kind, name)
    local s = SG.DB()
    if not (s and SG.LABEL[kind]) then return end
    s.sets[kind] = (type(name) == "string" and name ~= "") and name or nil
    Save()
    SG.Apply()
    if SG.Use() then Soon("set") end
    Tell()
end
function SG.SetOpt(key, v)
    local s = SG.DB()
    if not s or SG.DEFAULTS[key] == nil then return end
    s[key] = v and true or false
    Save()
end
-- for the page's "right now" line
function SG.Status()
    local s = SG.DB() or {}
    return { on = s.on, now = SG.Now(), returnTo = s.returnTo, pending = pending,
        combat = InCombatLockdown() and true or false }
end
function SG._State() return pending, retryN end

do
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN")
    f:SetScript("OnEvent", function(self)
        self:UnregisterAllEvents()
        C_Timer.After(3, function()
            SG.Apply()
            if SG.Use() and SG.AnySet() then Check("login") end
        end)
    end)
end
