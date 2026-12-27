------------------------------------------------------------------------
-- Readycheck - Combat Log
-- One reader of the combat log for the whole addon.
--
-- Six features used to listen to COMBAT_LOG_EVENT_UNFILTERED on frames
-- of their own - trash kill counting, each aura tracker, the Overpower
-- dodge window, world buff detection, herald deaths, the Sapphiron
-- engage watch - and each read every line again for itself. In a raid
-- three or four of them were listening at once, so every hit and heal
-- of forty players was unpacked three or four times, mostly to be
-- thrown away on its first comparison.
--
-- Now the line is read once, here, and handed only to the features that
-- asked for that kind of line. A line nobody asked for costs one table
-- lookup. The event itself is registered only while someone listens.
--
--   RC.CombatLog:On(key, sub, fn)   sub: a sub-event name ("UNIT_DIED"),
--                                   a list of them, or "*" for every
--                                   line. fn gets exactly what the
--                                   game's combat log read returns.
--   RC.CombatLog:Off(key)           removes everything under key
--   RC.CombatLog:Has(key)           -> true while key is listening
--
-- Listener lists are rebuilt into new tables on every change, so a
-- listener may call On / Off from inside its own call.
-- WoW Forever has no combat log for addons: On is accepted there and
-- nothing ever arrives.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local L = {}
RC.CombatLog = L

local Read = (C_CombatLog and C_CombatLog.GetCurrentEventInfo) or CombatLogGetCurrentEventInfo
local pairs, ipairs, type, pcall = pairs, ipairs, type, pcall

local reg = {}                 -- key -> { [sub] = fn }
local bySub, all = {}, {}      -- what a line is handed to
local frame, armed

local function Run(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then geterrorhandler()(err) end
end

local function Dispatch(ts, sub, ...)
    local list = bySub[sub]
    if list then
        for i = 1, #list do Run(list[i], ts, sub, ...) end
    end
    local every = all
    for i = 1, #every do Run(every[i], ts, sub, ...) end
end

local function Rebuild()
    local newBySub, newAll, any = {}, {}, false
    for _, subs in pairs(reg) do
        for sub, fn in pairs(subs) do
            any = true
            if sub == "*" then
                newAll[#newAll + 1] = fn
            else
                local l = newBySub[sub]
                if not l then l = {}; newBySub[sub] = l end
                l[#l + 1] = fn
            end
        end
    end
    bySub, all = newBySub, newAll
    local want = any and Read ~= nil and not _G.READYCHECK_IS_FOREVER
    if want == (armed or false) then return end
    armed = want
    if want then
        if not frame then
            frame = CreateFrame("Frame")
            frame:SetScript("OnEvent", function() Dispatch(Read()) end)
        end
        frame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
    else
        frame:UnregisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
    end
end

function L:On(key, sub, fn)
    if not key then return end
    if not fn then return self:Off(key) end
    local subs = {}
    if type(sub) == "table" then
        for _, s in ipairs(sub) do subs[s] = fn end
    else
        subs[sub or "*"] = fn
    end
    reg[key] = subs
    Rebuild()
end

function L:Off(key)
    if key == nil or reg[key] == nil then return end
    reg[key] = nil
    Rebuild()
end

function L:Has(key) return reg[key] ~= nil end
