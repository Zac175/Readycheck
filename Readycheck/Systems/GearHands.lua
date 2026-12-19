------------------------------------------------------------------------
-- Readycheck - Gear Hands
-- Who has the say over a gear slot right now (2026-12-17, Zac: "the boss
-- pages and routes all need to work together and not fight each other
-- ever. also with some of the swaps after a boss some of my warriors dont
-- all have the same trinkets and stuff and if I try to change something
-- right after the boss it will get swapped back and I have to wait a
-- couple seconds").
--
-- Three answers every automatic swap (a boss's gear, a route step, the
-- after-kill set, their retries and checks) asks before it moves a slot:
--
--   YOUR OWN CHANGE WINS. A slot you changed yourself after the swap was
--   asked for is yours: the swap, its retries and the after-kill check
--   leave it alone. Your own change is a pick in Readycheck (the gear
--   buttons and their menu, the trinket bar, a gear set button, the after-
--   kill set picker, /rc equip, /rc gearset, a hotswap macro) or any change
--   Readycheck did not make (the character window, TrinketMenu, ItemRack,
--   an /equip macro).
--   GH:Touch(slot), GH:PickSlots(...), GH:PickSet(name), GH:TouchedSince(slot, t),
--   GH:LastTouch(slot)
--
--   ONLY WHAT YOU CARRY. An item that is neither worn nor in the bags is
--   left out of a swap from the start - several characters can share one
--   raid profile or route without each having every item on it - so a
--   swap never retries, re-equips the rest or warns over an item that is
--   not there.   GH:Owns(itemId)
--
--   ONE SWAP PER SLOT. While a boss's or a route's swap is putting a slot
--   on, it holds that slot; a gear set going on in the meantime (the
--   after-kill set, lazy mode, a situation set) leaves it out, and the
--   trinket auto-swap waits, so two swaps never take turns undoing each
--   other. A newer swap for the slot takes it over and the older one lets
--   it go.   GH:Claim(slot, owner), GH:Release(slot, owner), GH:ReleaseAll(owner),
--            GH:IsClaimed(slot), GH:Holder(slot), GH:ClaimedSlots()
--
-- How a change is told apart: the equip engine records every move it
-- makes (RC.Equip:LastMove). A slot that changes with no Readycheck move on
-- it - or on its pair, since a two-hander clears the off hand and a
-- trinket moved across swaps both - in the last 2.5s was changed by you.
--
-- COST. One small handler on PLAYER_EQUIPMENT_CHANGED (a few table reads),
-- and the checks above only when a swap starts or retries.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local GetTime, GetInventoryItemID = GetTime, GetInventoryItemID
local pairs, type, tonumber = pairs, type, tonumber

local GH = {}
RC.GearHands = GH

GH.OWN_WINDOW = 2.5     -- a change this soon after a Readycheck move on the slot is that move's

local PAIR = { [13] = 14, [14] = 13, [16] = 17, [17] = 16 }
local touched = {}      -- [invSlot] = GetTime() of your last own change
local claims  = {}      -- [invSlot] = the swap holding it

------------------------------------------------------------------------
-- YOUR OWN CHANGE
------------------------------------------------------------------------
function GH:Touch(invSlot)
    if type(invSlot) ~= "number" then return end
    touched[invSlot] = GetTime()
    -- a swap holding the slot lets go: the slot is yours now
    claims[invSlot] = nil
end

-- Strictly after t: a pick made in the same moment a swap is asked for
-- (a queued trinket bar pick is both) is that swap's own.
function GH:TouchedSince(invSlot, t)
    local at = touched[invSlot]
    return at ~= nil and t ~= nil and at > t
end

-- when you last changed the slot yourself (GetTime), or nil
function GH:LastTouch(invSlot)
    return touched[invSlot]
end
function GH:PickSlots(...)
    for i = 1, select("#", ...) do
        local s = select(i, ...)
        if type(s) == "number" then self:Touch(s) end
    end
end

-- every slot a gear set sets (a built-in set, or an ItemRack one)
function GH:PickSet(setName)
    if type(setName) ~= "string" or setName == "" then return end
    local name = setName:gsub("^ItemRack:", "")
    local GM = RC.GearManager
    local set = GM and GM.sets and GM.sets[name]
    local src = set and set.equip
    if not src and ItemRackUser and ItemRackUser.Sets then
        src = ItemRackUser.Sets[name]
    end
    if type(src) ~= "table" then return end
    for slot in pairs(src) do
        local s = tonumber(slot)
        if s then self:Touch(s) end
    end
end

------------------------------------------------------------------------
-- WHAT YOU CARRY
------------------------------------------------------------------------
-- -1 and 0 (take the slot off) need nothing carried.
function GH:Owns(itemId)
    itemId = tonumber(itemId)
    if not itemId or itemId <= 0 then return true end
    for s = 1, 19 do
        if GetInventoryItemID("player", s) == itemId then return true end
    end
    return (RC.Bags and RC.Bags:Find(itemId)) ~= nil
end

------------------------------------------------------------------------
-- ONE SWAP PER SLOT
------------------------------------------------------------------------
function GH:Claim(invSlot, owner)
    if type(invSlot) == "number" and owner then claims[invSlot] = owner end
end

function GH:Release(invSlot, owner)
    if claims[invSlot] == owner then claims[invSlot] = nil end
end

function GH:ReleaseAll(owner)
    for s, o in pairs(claims) do
        if o == owner then claims[s] = nil end
    end
end

-- the swap holding the slot, or nil
function GH:Holder(invSlot)
    return claims[invSlot]
end

-- held by a swap (other than `owner`, when given)
function GH:IsClaimed(invSlot, owner)
    local o = claims[invSlot]
    return o ~= nil and o ~= owner
end

-- adds the held slots to `out` (made when nil); returns it
function GH:ClaimedSlots(out)
    out = out or {}
    for s in pairs(claims) do out[s] = true end
    return out
end

------------------------------------------------------------------------
-- TELLING A CHANGE APART
------------------------------------------------------------------------
local function OursJustNow(invSlot, now)
    local E = RC.Equip
    if not (E and E.LastMove) then return false end
    local mv = E:LastMove(invSlot)
    if mv and now - (mv.at or 0) <= GH.OWN_WINDOW then return true end
    local pair = PAIR[invSlot]
    mv = pair and E:LastMove(pair)
    return mv ~= nil and now - (mv.at or 0) <= GH.OWN_WINDOW
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
f:SetScript("OnEvent", function(_, _, invSlot)
    if type(invSlot) ~= "number" then return end
    if OursJustNow(invSlot, GetTime()) then return end
    GH:Touch(invSlot)
end)
