------------------------------------------------------------------------
-- Readycheck - Lazy mode cooldowns
-- In a raid that runs on lazy mode (Gear Manager > Lazy mode, RC.LazyGear)
-- there are no boss pages, so nothing reminds you to use your cooldowns.
-- This makes the boss page lazy mode does not have: on any boss, your
-- damage cooldowns, your racial and your trinkets with a use, each timed
-- so it runs out as the boss dies (the reminder comes up when the
-- predicted time to kill is down to the cooldown's own length). Each one
-- can be moved to the pull instead, or left out.
--
-- HOW. The trigger engine (TE_Triggers.lua, RunTriggerCheck) asks
-- LC.ConfigFor(target) when lazy mode runs the raid and the target is a
-- boss; the answer has the shape of a boss page ({ enabled, abilities =
-- { [key] = { enabled, triggerType, ttkValue | combatStartDelay } } }),
-- so everything after that - the TTK model, readiness, the popup, the
-- voice, dismissal when you press it - is the engine's own. A trinket's
-- ttkValue is the engine's offset on top of the trinket's buff length
-- (its known table, then the scanner, else 20 s), so "the end of the
-- fight" for a trinket is an offset of 0.
--
-- WHAT IS OFFERED (LC.Candidates): your class's damage cooldowns that
-- last a while and that you know (DPS below), Blood Fury / Berserking on
-- the race that has them, and the trinket in each slot when it has a use
-- that is not known to be instant. Settings follow a trinket, not its slot.
--
-- SAVED (RC.db.gearLazy.cds, nothing until changed): on (nil = off),
-- early = seconds before the end (nil = 0), when[id] = "pull" | "off"
-- (nil = the end of the fight); id = the ability key, or "item:<id>".
--
-- COST: the page is built again only when a setting, your gear or your
-- spells change (a mark set by the event; the build waits for the next
-- trigger tick that asks for it). Nothing runs outside lazy mode.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local LC = {}
RC.LazyCooldowns = LC

-- (looked up when used: a client that moved it under C_Item has it in Compat)
local function ItemUse(itemId)
    local fn = _G.GetItemSpell or (RC.Compat and RC.Compat.GetItemSpell)
    return fn and fn(itemId) or nil
end
local pairs, ipairs, type, tostring = pairs, ipairs, type, tostring

-- the class cooldowns worth timing to the end of a fight (keys of
-- RC.abilityData that last a while; "next spell" ones are left out)
LC.DPS = {
    WARRIOR = { "deathwish", "recklessness" },
    MAGE    = { "arcanepower" },
    ROGUE   = { "adrenalinerush" },
    HUNTER  = { "rapidfire", "bestialwrath" },
    PRIEST  = { "powerinfusion" },
}
LC.RACIAL = { Orc = "bloodfury", Troll = "berserking" }
LC.WHEN = { "end", "pull", "off" }

------------------------------------------------------------------------
-- SETTINGS
------------------------------------------------------------------------
local dirty = true
local built = nil

-- the saved table (made only when written)
local function Read()
    local g = RC.db and RC.db.gearLazy
    local c = type(g) == "table" and g.cds
    return type(c) == "table" and c or nil
end
local function Write()
    local db = RC.db
    if type(db) ~= "table" then return nil end
    if type(db.gearLazy) ~= "table" then db.gearLazy = {} end
    if type(db.gearLazy.cds) ~= "table" then db.gearLazy.cds = {} end
    return db.gearLazy.cds
end
local function Changed()
    dirty = true
    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
end

function LC.On()
    local c = Read()
    return (c and c.on == true) or false
end
function LC.SetOn(on)
    local c = Write()
    if not c then return end
    c.on = on and true or nil
    Changed()
end
function LC.Early()
    local c = Read()
    local v = c and tonumber(c.early)
    if not v then return 0 end
    return math.max(0, math.min(20, math.floor(v + 0.5)))
end
function LC.SetEarly(v)
    local c = Write()
    if not c then return end
    v = math.max(0, math.min(20, math.floor((tonumber(v) or 0) + 0.5)))
    c.early = (v ~= 0) and v or nil
    Changed()
end
-- "end" | "pull" | "off" for an ability key or "item:<id>"
function LC.When(id)
    local c = Read()
    local v = c and type(c.when) == "table" and c.when[id]
    if v == "pull" or v == "off" then return v end
    return "end"
end
function LC.SetWhen(id, v)
    if type(id) ~= "string" then return end
    local c = Write()
    if not c then return end
    if type(c.when) ~= "table" then c.when = {} end
    c.when[id] = (v == "pull" or v == "off") and v or nil
    if next(c.when) == nil then c.when = nil end
    Changed()
end
function LC.MarkDirty() dirty = true end

------------------------------------------------------------------------
-- WHAT YOU HAVE
------------------------------------------------------------------------
local function Knows(data)
    if not data then return false end
    if not IsPlayerSpell then return true end
    if type(data.spellIds) == "table" then
        for _, id in ipairs(data.spellIds) do if IsPlayerSpell(id) then return true end end
    end
    return data.spellId ~= nil and IsPlayerSpell(data.spellId) or false
end

-- a trinket's buff length: 0 = instant (nothing to time), nil = unknown
local function TrinketLength(itemId)
    local known = RC.trinketBuffDurations and RC.trinketBuffDurations[itemId]
    if known ~= nil then return known end
    local sc = RC.TrinketScanner and RC.TrinketScanner.autoDetectedTrinkets
    if sc and sc[itemId] and sc[itemId].buffDuration then return sc[itemId].buffDuration end
    return nil
end

-- what can be timed for you now, in order: { id, key, name, icon, length }
-- (key = the engine's ability key; id = the settings key)
function LC.Candidates()
    local out = {}
    local _, class = UnitClass("player")
    for _, key in ipairs(LC.DPS[class or ""] or {}) do
        local d = RC.abilityData and RC.abilityData[key]
        if d and (d.duration or 0) > 0 and Knows(d) then
            out[#out + 1] = { id = key, key = key, name = d.name, icon = d.icon, length = d.duration }
        end
    end
    local _, race = UnitRace("player")
    local rk = LC.RACIAL[race or ""]
    local rd = rk and RC.abilityData and RC.abilityData[rk]
    if rd and (rd.duration or 0) > 0 then
        out[#out + 1] = { id = rk, key = rk, name = rd.name, icon = rd.icon, length = rd.duration }
    end
    for slot = 13, 14 do
        local itemId = GetInventoryItemID("player", slot)
        local use = itemId and ItemUse(itemId)
        local len = itemId and TrinketLength(itemId)
        if itemId and use and len ~= 0 then
            local name, _, _, _, _, _, _, _, _, icon = GetItemInfo(itemId)
            out[#out + 1] = {
                id = "item:" .. itemId, key = (slot == 13) and "trinket1" or "trinket2",
                name = name or ((slot == 13) and RCL["Trinket 1"] or RCL["Trinket 2"]),
                icon = icon or (GetInventoryItemTexture and GetInventoryItemTexture("player", slot)),
                length = len or 20, guessed = (len == nil) or nil,
            }
        end
    end
    return out
end

------------------------------------------------------------------------
-- THE PAGE LAZY MODE DOES NOT HAVE
------------------------------------------------------------------------
-- reminders on for this raid and this target
function LC.Active()
    local LZ = RC.LazyGear
    return LC.On() and LZ ~= nil and LZ.Active and LZ.Active() == true
end

local function Build()
    local abilities = {}
    local early = LC.Early()
    for _, c in ipairs(LC.Candidates()) do
        local when = LC.When(c.id)
        if when == "end" then
            local trinket = c.key == "trinket1" or c.key == "trinket2"
            abilities[c.key] = {
                enabled = true, triggerType = "ttk",
                -- (a trinket: an offset on top of its own buff length)
                ttkValue = trinket and early or (c.length + early),
                lazy = true,
            }
        elseif when == "pull" then
            abilities[c.key] = { enabled = true, triggerType = "combat_start", combatStartDelay = 0, lazy = true }
        end
    end
    if next(abilities) == nil then return false end
    return { enabled = true, abilities = abilities, lazy = true }
end

-- the boss page for this target, or nil (lazy mode not running, the
-- reminders switched off, or nothing to time)
function LC.ConfigFor(target)
    if not LC.Active() then return nil end
    if dirty or built == nil then
        built = Build()
        dirty = false
    end
    return built or nil
end

-- a boss as lazy mode sees one (the game's own marking)
function LC.IsBoss(target)
    if target and target.encounterType == "boss" then return true end
    local LZ = RC.LazyGear
    return LZ and LZ.IsBoss and LZ.IsBoss("target") or false
end

------------------------------------------------------------------------
-- GEAR AND SPELLS CHANGE WHAT IS OFFERED (a mark; built on next use)
------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
ev:RegisterEvent("SPELLS_CHANGED")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:SetScript("OnEvent", function() dirty = true end)

function LC._Built() return built end
