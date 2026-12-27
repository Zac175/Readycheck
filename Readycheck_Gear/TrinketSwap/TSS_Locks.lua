------------------------------------------------------------------------
-- Readycheck - Trinket Swap Locks and Boss Death Swaps
-- Owns trinketSwapSystem/bossTrinketState init, the one hold per trinket
-- slot (RC:HoldTrinket / RC:TrinketHold, below), the EquipTrinketById/
-- EquipTrinketSet equip primitives, and RunPendingDeathTrinketSwap.
--
-- bossTrinketState is the boss the gear is for (appliedBoss/appliedRaid);
-- what the auto-swap must leave alone is the slot's hold.
------------------------------------------------------------------------
local RCC = _G.Readycheck
local GetItemInfoInstant = GetItemInfoInstant or (RCC and RCC.Compat and RCC.Compat.GetItemInfoInstant)
local GetItemSpell = GetItemSpell or (RCC and RCC.Compat and RCC.Compat.GetItemSpell)
local UnitBuff = UnitBuff or (RCC and RCC.Compat and RCC.Compat.UnitBuff)

local pairs, ipairs, type, tostring, tonumber = pairs, ipairs, type, tostring, tonumber
local math_floor, math_max, math_min = math.floor, math.max, math.min
local table_insert, table_remove = table.insert, table.remove
local GetTime = GetTime
local GetItemInfo = GetItemInfo or (_G.Readycheck and _G.Readycheck.Compat and _G.Readycheck.Compat.GetItemInfo)
local GetItemIcon = GetItemIcon or (_G.Readycheck and _G.Readycheck.Compat and _G.Readycheck.Compat.GetItemIcon)
local GetInventoryItemID = GetInventoryItemID
local GetInventoryItemLink = GetInventoryItemLink
local GetInventoryItemCooldown = GetInventoryItemCooldown
local InCombatLockdown = InCombatLockdown
local UnitAffectingCombat = UnitAffectingCombat
local UnitCastingInfo = UnitCastingInfo
local UnitChannelInfo = UnitChannelInfo
local C_Container = C_Container
local C_Timer = C_Timer
local CreateFrame = CreateFrame
local WRF = _G.Readycheck
if not WRF then return end
WRF._tssInit = WRF._tssInit or {}
WRF._tss = WRF._tss or {}
WRF._tssInit[#WRF._tssInit + 1] = function()
    local RC = _G.Readycheck
    local _tss = WRF._tss
    local SLOT_KEYS = {"slot1", "slot2"}
    local INVENTORY_SLOTS = {13, 14}

    RC.trinketSwapSystem = {
        enabled = false,
        lastSwapTime = {slot1 = 0, slot2 = 0},
        -- Anti-spam throttle: SwapTrinket (TSS_Queue.lua) refuses a
        -- second swap for a slot within this many seconds.
        swapCooldown = 1.0,
        availableTrinkets = {},
        currentQueue = "default",
        pollingActive = false,
        ourSwapInProgress = false,
        -- [slotKey] = { itemId, at }. A trinket this addon pushed into a
        -- slot by exchanging with the other one. It was not the user's
        -- choice, so the rotation must be free to replace it instead of
        -- treating an unqueued trinket as a deliberate manual pick.
        displacedInto = {},
        lastCombatChange = 0,
        combatStateStable = true,
        pollCount = 0,
        itemInfoCache = {},
        lastScanTime = 0,
        trinketPool = {},
        pendingUpdate = false,

        trinketStates = {
            slot1 = {
                itemId = nil, isOnUse = false, cooldownStart = 0, cooldownDuration = 0,
                fullCooldown = 0, lastEquipTime = 0, wasOnCooldown = false,
                buffExpireTime = 0, cooldownDetectedAt = 0, lockedOutUntil = 0,
                inheritedCD = false
            },
            slot2 = {
                itemId = nil, isOnUse = false, cooldownStart = 0, cooldownDuration = 0,
                fullCooldown = 0, lastEquipTime = 0, wasOnCooldown = false,
                buffExpireTime = 0, cooldownDetectedAt = 0, lockedOutUntil = 0,
                inheritedCD = false
            }
        },

        bagTrinketCooldowns = {},
        bagLocationLookup = {},
        retryCount = {slot1 = 0, slot2 = 0},
        retryPending = {slot1 = false, slot2 = false},
        equipRetryActive = false,
        equipRetryElapsed = 0,
        equipRetryMaxTime = 0,

        queueNames = {
            default = "Default", config1 = "Config 1", config2 = "Config 2",
            config3 = "Config 3", config4 = "Config 4", config5 = "Config 5"
        },
        queueOrder = {"default", "config1", "config2", "config3", "config4", "config5"}
    }

    function RC:GetCachedTrinketInfo(itemId)
        if not itemId then return nil end
        local cache = self.trinketSwapSystem.itemInfoCache
        if not cache[itemId] then
            local name, link, rarity, _, _, _, _, _, _, icon = GetItemInfo(itemId)
            if name then
                cache[itemId] = {name = name, link = link, rarity = rarity, icon = icon}
            end
        end
        return cache[itemId]
    end

    -- The old built-in "Priority" flag (Kiss, Slayer's Crest) is retired
    -- (2026-10-23): the player's own order decides - their list, or their
    -- priority numbers (RC:GetRankedQueue). Kept as a function for callers.
    function RC:IsPriorityTrinket(itemId)
        return false
    end

    RC.gearSwapState = {
        lastBossTarget = nil,
        lastEquippedSet = nil,
        postCombatSet = nil
    }

    RC.bossTrinketState = {
        appliedBoss = nil,
        appliedRaid = nil,
    }

    -- ============================================================
    -- ONE HOLD PER TRINKET SLOT
    -- The auto-swap leaves a slot alone while it is held. Every reason
    -- to hold one is a hold here, and one rule says when it ends.
    --   "boss"    a boss's own trinket, asked for when you target the
    --             boss (TE_ForceEquip). Held from the moment it is asked
    --             for, on yet or not, until the boss changes, the fight
    --             ends (a kill or a wipe), or an on-use one has been used
    --             (below).
    --   "kill"    a boss's or a route's after-kill trinket, once it is on
    --             (RunPendingDeathTrinketSwap).
    --   "placed"  any other trinket the auto-swap did not put there: your
    --             own pick (the trinket bar, the gear buttons, a gear set,
    --             a macro, the character window, TrinketMenu) or another
    --             Readycheck swap. Who moved a slot is the equip engine's
    --             own record (RC.Equip:LastMove): the auto-swap's moves,
    --             and the gear manager's swap-back after a use, hold nothing.
    -- A "kill" or "placed" hold ends when:
    --   * the trinket is no longer in the slot;
    --   * an on-use trinket has been used since the hold began and its
    --     effect is over (one still cooling down from an earlier use is
    --     kept for its next use);
    --   * a passive trinket: one of the slot's queued trinkets with a use
    --     comes off cooldown after the hold began (one that was ready
    --     already was passed over on purpose, so it is no reason);
    --   * "placed" only: a passive the slot's queue does not have stays
    --     until the slot changes, and one the queue has, with nothing on
    --     cooldown to wait for, stays through your next fight.
    -- Your own change to a held slot is a new "placed" hold for what you
    -- put on. The rule is checked on every ask (RC:TrinketHold), so a hold
    -- that has ended is never read.
    --   RC:HoldTrinket(slotNumber, itemId, kind)  RC:TrinketHold(slotNumber)
    --   RC:ReleaseTrinketHolds(kinds, why)       RC:AnyTrinketHold(kind)
    --   RC:NoteTrinketHoldsFight(inCombat)
    -- ============================================================
    local holds = {}
    RC.trinketSwapSystem.holds = holds
    local function PreEquipWindow() return _tss.PRE_EQUIP_WINDOW or 33 end

    local function InQueue(self, slotNumber, itemId)
        for _, q in ipairs(self:GetRankedQueue(slotNumber) or {}) do
            if q == itemId then return true end
        end
        return false
    end

    -- why the hold has ended, or nil while it stands
    local function HoldEnds(self, slotNumber, h)
        local cur = GetInventoryItemID("player", INVENTORY_SLOTS[slotNumber])
        if cur ~= h.item then
            -- (a boss's trinket is held while it is still going on)
            if h.kind == "boss" then return nil end
            return "no longer in the slot"
        end
        if self:IsTrinketOnUse(h.item) then
            local state = self.trinketSwapSystem.trinketStates[SLOT_KEYS[slotNumber]]
            -- used since the hold began: one still on the cooldown of an
            -- earlier use is kept for its next use
            if not (state and state.itemId == h.item and state.wasOnCooldown
                    and (state.cooldownStart or 0) >= h.at - 0.5) then return nil end
            local now = GetTime()
            if self:IsTrinketBuffActive(h.item) then return nil end
            if (state.buffExpireTime or 0) > now then return nil end
            if (state.cooldownDetectedAt or 0) > 0 and now - state.cooldownDetectedAt < 3 then return nil end
            return "used"
        end
        if h.kind == "boss" then return nil end
        for qId in pairs(h.waiting) do
            if self:FindTrinketInBags(qId) and self:IsBagTrinketReady(qId, PreEquipWindow()) then
                return self:TrinketDiagName(qId) .. " is ready"
            end
        end
        if h.kind == "placed" and h.fightOver and not next(h.waiting)
           and InQueue(self, slotNumber, h.item) then
            return "the fight with it is over"
        end
        return nil
    end

    local function Say(self, fmt, ...)
        self:DebugPrint(string.format(fmt, ...), "trinket")
        if self.DiagLog then self:DiagLog("trinket", fmt, ...) end
    end

    function RC:HoldTrinket(slotNumber, itemId, kind)
        if (slotNumber ~= 1 and slotNumber ~= 2) or not itemId or itemId == 0 then return end
        local h = holds[slotNumber]
        -- the same trinket again: a boss's or an after-kill hold is not
        -- turned into a plain one, and an older hold keeps its start
        if h and h.item == itemId and (kind == "placed" or kind == h.kind) then return end
        local waiting = {}
        if not self:IsTrinketOnUse(itemId) then
            for _, qId in ipairs(self:GetRankedQueue(slotNumber) or {}) do
                if qId and qId ~= 0 and qId ~= itemId and self:IsTrinketOnUse(qId)
                   and not self:IsBagTrinketReady(qId, PreEquipWindow()) then
                    waiting[qId] = true
                end
            end
        end
        holds[slotNumber] = { item = itemId, kind = kind, at = GetTime(), waiting = waiting }
        Say(self, "slot %d held for %s (%s)", slotNumber, self:TrinketDiagName(itemId), kind)
    end

    -- the slot's hold while it stands, or nil
    function RC:TrinketHold(slotNumber)
        local h = holds[slotNumber]
        if not h then return nil end
        local why = HoldEnds(self, slotNumber, h)
        if not why then return h end
        holds[slotNumber] = nil
        Say(self, "slot %d let go of %s - %s", slotNumber, self:TrinketDiagName(h.item), why)
        return nil
    end

    -- kinds: a set of kinds ({ boss = true, kill = true }), or nil for all
    function RC:ReleaseTrinketHolds(kinds, why)
        for n = 1, 2 do
            local h = holds[n]
            if h and (not kinds or kinds[h.kind]) then
                holds[n] = nil
                Say(self, "slot %d let go of %s - %s", n, self:TrinketDiagName(h.item), tostring(why or "?"))
            end
        end
    end

    function RC:AnyTrinketHold(kind)
        for n = 1, 2 do
            local h = self:TrinketHold(n)
            if h and h.kind == kind then return true end
        end
        return false
    end

    -- a fight started with a hold on, and ended: "placed" passives the
    -- queue has, with nothing to wait for, let go then
    function RC:NoteTrinketHoldsFight(inCombat)
        for n = 1, 2 do
            local h = holds[n]
            if h then
                if inCombat then h.inFight = true
                elseif h.inFight then h.fightOver = true end
            end
        end
    end

    -- held for a boss: its pull trinket or its after-kill trinket
    function RC:IsBossTrinketLocked(slotNumber)
        local h = self:TrinketHold(slotNumber)
        return h ~= nil and (h.kind == "boss" or h.kind == "kill")
    end

    -- Who a trinket move is recorded as (RC.Equip): the auto-swap's own
    -- ("tss") or the caller's mode, so a boss's or a pick's move holds.
    local function MoveBy(mode)
        if mode == nil or mode == "auto" then return "tss" end
        return "trinket:" .. tostring(mode)
    end
    _tss.MoveBy = MoveBy

    -- allowExchange: the caller is setting BOTH trinket slots and accepts
    -- that pulling from the other slot displaces its trinket, because it
    -- is about to overwrite that slot too. Single-slot callers must leave
    -- it false.
    function RC:EquipTrinketById(itemId, slotNumber, forceSeq, allowExchange, mode)
        if not itemId or not slotNumber then return false end
        if InCombatLockdown() then
            self:DebugPrint("EquipTrinketById blocked - in combat", "trinket")
            return false
        end
        local inventorySlot = INVENTORY_SLOTS[slotNumber]
        if not inventorySlot then return false end
        local currentItemId = GetInventoryItemID("player", inventorySlot)
        -- Idempotent: a repeated call (e.g. a spammed gear-set macro) for
        -- a trinket already in place is a no-op, not a fresh equip.
        if currentItemId == itemId then
            self:DebugPrint("EquipTrinketById: " .. itemId .. " already in slot " .. slotNumber, "trinket")
            return true
        end

        local otherSlotNumber = slotNumber == 1 and 2 or 1
        local otherInventorySlot = INVENTORY_SLOTS[otherSlotNumber]
        if otherInventorySlot then
            local otherItemId = GetInventoryItemID("player", otherInventorySlot)
            -- Taking the trinket from the OTHER equipped slot is an
            -- exchange, not a move: this slot's current trinket is pushed
            -- over there. That is only acceptable when the caller is
            -- setting BOTH slots and will immediately correct the other
            -- one. For a single-slot request it silently plants a trinket
            -- in a slot the user never configured for it - which is how
            -- Hand of Justice ended up in slot 13 when it was only ever
            -- queued for slot 14.
            --
            -- So when a bag copy exists, always prefer it: the displaced
            -- trinket goes back to the bag and the other slot is untouched.
            if otherItemId == itemId and not allowExchange
                and self:FindTrinketInBags(itemId) then
                self:DebugPrint("EquipTrinketById: " .. itemId
                    .. " is in the other slot but also in bags - using the bag copy"
                    .. " so slot " .. otherSlotNumber .. " is left alone", "trinket")
                otherItemId = nil
            end
            if otherItemId == itemId then
                if not allowExchange then
                    self:DebugPrint("EquipTrinketById: " .. itemId
                        .. " only exists in slot " .. otherSlotNumber
                        .. " - exchanging, slot " .. otherSlotNumber
                        .. " will receive " .. tostring(currentItemId), "trinket")
                end
                self:DebugPrint("EquipTrinketById: " .. itemId .. " is in the other trinket slot - moving directly", "trinket")
                -- this slot's trinket comes off here: it may not be one that
                -- has to stay (see TrinketSwapVeto). The one being moved
                -- stays equipped, so it is not asked about.
                local veto = self:TrinketSwapVeto(slotNumber, itemId, mode)
                if veto then
                    self:DebugPrint("EquipTrinketById: move kept off - " .. veto, "trinket")
                    if self.DiagLog then self:DiagLog("trinket", "slot %d kept: %s (wanted %s from slot %d, %s)", slotNumber, veto, self:TrinketDiagName(itemId), otherSlotNumber, tostring(mode or "auto")) end
                    return false
                end

                local sysT = self.trinketSwapSystem
                local thisKey  = SLOT_KEYS[slotNumber]
                local otherKey = SLOT_KEYS[otherSlotNumber]
                sysT.ourSwapInProgress           = true

                if RC.Equip:SlotToSlot(otherInventorySlot, inventorySlot, { by = MoveBy(mode), method = "cursor" }) then
                    sysT.lastSwapTime[thisKey]  = GetTime()
                    sysT.lastSwapTime[otherKey] = GetTime()

                    -- The direct move exchanges the two slots: the other slot
                    -- receives this slot's previous trinket. Record WHY it
                    -- is there: the rotation has its own hold for an
                    -- unqueued on-use trinket, and without this the
                    -- displaced item sits in the wrong slot until it is
                    -- used - which for a trinket you never press is forever.
                    if currentItemId then
                        sysT.displacedInto[otherKey] = {
                            itemId = currentItemId, at = GetTime(),
                        }
                    end
                    sysT.displacedInto[thisKey] = nil

                    C_Timer.After(1.2, function()
                        if RC.trinketSwapSystem then
                            RC.trinketSwapSystem.ourSwapInProgress = false
                        end
                    end)

                    return true
                end

                sysT.ourSwapInProgress = false
                return false
            end
        end

        local loc = self:FindTrinketInBags(itemId)
        if not loc then
            self:DebugPrint("EquipTrinketById: " .. itemId .. " not found in bags or equipped slots", "trinket")
            return false
        end
        return self:SwapTrinket(loc.bag, loc.slot, inventorySlot, slotNumber, true, forceSeq, mode) and true or false
    end

    -- slotTable.mode1 / mode2: a slot's own mode where the two differ (an
    -- after-kill request that carries your own pick for one slot).
    function RC:EquipTrinketSet(slotTable, reason)
        if not slotTable then return end
        -- who is asking decides how firmly (see TrinketSwapVeto)
        local r = tostring(reason or "")
        local mode = slotTable.mode
            or ((r:find("^boss death") and "death") or ((r:find("^boss") or r:find("^engage")) and "boss") or "auto")
        local mode1, mode2 = slotTable.mode1 or mode, slotTable.mode2 or mode
        -- The second half of a two-step swap, the moment the first is
        -- answered (it was 0.4s later by a timer, and put on once more
        -- 0.5s after that; whoever asked checks the result and asks again).
        local function Then(itemId, slotNumber, m)
            RC.Equip:WhenSettled(INVENTORY_SLOTS, function()
                if InCombatLockdown() then return end
                RC:EquipTrinketById(itemId, slotNumber, true, true, m)
                RC:DebugPrint("EquipTrinketSet (" .. (reason or "?") .. "): second slot asked for", "trinket")
            end)
        end
        if self.DiagLog then
            self:DiagLog("trinket", "asked (%s): slot 1 %s, slot 2 %s", r,
                slotTable.slot1 and self:TrinketDiagName(slotTable.slot1) or "-",
                slotTable.slot2 and self:TrinketDiagName(slotTable.slot2) or "-")
        end

        local want1 = slotTable.slot1
        local want2 = slotTable.slot2
        if RC.NoteSwapIntent then RC:NoteSwapIntent(RCL["Trinkets"], nil, true) end

        if want1 and want2 and want1 == want2 then
            self:DebugPrint("EquipTrinketSet: want1 == want2 (" .. want1 .. ") - skipping", "trinket")
            return
        end

        local cur1 = GetInventoryItemID("player", INVENTORY_SLOTS[1])
        local cur2 = GetInventoryItemID("player", INVENTORY_SLOTS[2])

        local need1 = want1 and want1 ~= 0 and want1 ~= cur1
        local need2 = want2 and want2 ~= 0 and want2 ~= cur2

        if need1 and need2 and want2 == cur1 and want1 ~= cur2 then
            self:DebugPrint("EquipTrinketSet: cross-slot  -  equip slot1 first then slot2", "trinket")
            self:EquipTrinketById(want1, 1, nil, true, mode1)
            Then(want2, 2, mode2)
            return

        elseif need1 and need2 and want1 == cur2 and want2 ~= cur1 then
            self:DebugPrint("EquipTrinketSet: cross-slot  -  equip slot2 first then slot1", "trinket")
            self:EquipTrinketById(want2, 2, nil, true, mode2)
            Then(want1, 1, mode1)
            return

        elseif need1 and need2 and want1 == cur2 and want2 == cur1 then
            -- (one move trades the two; the second ask finds it done, or
            -- finishes it had the first been turned down)
            self:DebugPrint("EquipTrinketSet: full exchange  -  single slot-to-slot swap", "trinket")
            self:EquipTrinketById(want1, 1, nil, true, mode1)
            Then(want2, 2, mode2)
            return
        end

        local equipped = 0
        for slotNumber = 1, 2 do
            local key    = SLOT_KEYS[slotNumber]
            local itemId = slotTable[key]
            if itemId and itemId ~= 0 then
                -- (your own pick is not held to the one-swap-a-second limit)
                local m = slotNumber == 1 and mode1 or mode2
                if self:EquipTrinketById(itemId, slotNumber, m == "pick" or nil, nil, m) then
                    equipped = equipped + 1
                end
            end
        end
        if equipped > 0 then
            self:DebugPrint("EquipTrinketSet (" .. (reason or "unknown") .. "): equipped " .. equipped .. " trinket(s)", "trinket")
        end
    end

    -- Queues a trinket request for when combat ends. A request already
    -- waiting (a newer boss's) keeps the slots it sets; this one fills the
    -- rest. at[invSlot] remembers when each slot was asked for.
    local function Requeue(dt)
        local cur = RC.pendingDeathTrinketSwap
        if not cur then
            RC.pendingDeathTrinketSwap = dt
            return
        end
        for s = 1, 2 do
            local key = SLOT_KEYS[s]
            if dt[key] and dt[key] ~= 0 and not (cur[key] and cur[key] ~= 0) then
                cur[key] = dt[key]
                cur.at = cur.at or {}
                cur.at[INVENTORY_SLOTS[s]] = (dt.at and dt.at[INVENTORY_SLOTS[s]]) or dt.since
            end
        end
    end

    -- THE AFTER-BOSS TRINKETS (a boss page's after-kill trinkets, a route
    -- step's, a macro or trinket bar pick made in a fight). Only the
    -- trinkets this character carries are asked for, a slot you change
    -- yourself after the request is left to you (its retries included),
    -- and the slots are held for the swap while it runs (GearHands.lua).
    --
    -- WHEN IT GOES (2026-12-23). The moment the trinket slots are free: it
    -- used to wait 0.3s, or a full second when a set went on with it, look
    -- 0.6s after asking whether the trinkets were on, and look every 4s
    -- whether a trinket buff had ended. It starts when the client has
    -- answered whatever is on those slots (nothing, as a rule: a set going
    -- on leaves a waiting request's slots out), looks the moment its own
    -- moves are answered, and looks twice a second for the buff.
    --
    -- YOUR OWN PICK in the request (the trinket bar or /rc equip, in a
    -- fight or out) goes on as you asked: it is not held back for the
    -- trinket it replaces - a buff still running on it, or it being ready
    -- while yours is cooling down. Those rules are for swaps you did not
    -- ask for.
    local BUFF_STEP, BUFF_WAIT = 0.5, 40
    function RC:RunPendingDeathTrinketSwap()
        if not RC.pendingDeathTrinketSwap then return end
        local dt = RC.pendingDeathTrinketSwap
        RC.pendingDeathTrinketSwap = nil
        local GH = RC.GearHands
        dt.since = dt.since or GetTime()

        -- Drops what this swap no longer puts on. True while a slot is left.
        -- held: the slots are held by now, and one a newer swap has taken
        -- over is that swap's.
        local function Trim(held)
            for s = 1, 2 do
                local key, inv = SLOT_KEYS[s], INVENTORY_SLOTS[s]
                local want = dt[key]
                if want and want ~= 0 and GH then
                    local why
                    if held and GH:IsClaimed(inv, dt) then
                        why = "a newer swap has it"
                    elseif GH:TouchedSince(inv, (dt.at and dt.at[inv]) or dt.since) then
                        why = "you changed it"
                    elseif not GH:Owns(want) then
                        why = RC:TrinketDiagName(want) .. " is not in your bags"
                    end
                    if why then
                        dt[key] = nil
                        GH:Release(inv, dt)
                        RC:DebugPrint("Death trinket swap (" .. tostring(dt.boss) .. "): slot " .. s .. " left alone - " .. why, "trinket")
                        if RC.DiagLog then RC:DiagLog("trinket", "after %s: slot %d left alone - %s", tostring(dt.boss), s, why) end
                    end
                end
            end
            return (dt.slot1 and dt.slot1 ~= 0) or (dt.slot2 and dt.slot2 ~= 0)
        end
        local function Done()
            if GH then GH:ReleaseAll(dt) end
        end

        if not Trim() then return end
        if GH then
            for s = 1, 2 do
                local want = dt[SLOT_KEYS[s]]
                if want and want ~= 0 then GH:Claim(INVENTORY_SLOTS[s], dt) end
            end
        end
        local MAX_ATTEMPTS, RETRY_GAP = RC:GearSwapRetryCfg()
        local attempt = 0

        -- the slot was your own pick: asked for in the same moment you
        -- touched it (the trinket bar, a macro), or touched since
        local function Yours(n)
            local inv = INVENTORY_SLOTS[n]
            local asked = (dt.at and dt.at[inv]) or dt.since or 0
            return GH ~= nil and (GH:LastTouch(inv) or -1) >= asked
        end

        local function Verify()
            local e13 = GetInventoryItemID and GetInventoryItemID("player", 13) or nil
            local e14 = GetInventoryItemID and GetInventoryItemID("player", 14) or nil
            local ok1 = (not dt.slot1) or dt.slot1 == 0 or e13 == dt.slot1
            local ok2 = (not dt.slot2) or dt.slot2 == 0 or e14 == dt.slot2
            return ok1 and ok2, e13, e14
        end

        -- Holds the slots once Verify() below confirms the trinkets are on -
        -- never before. A slot you picked yourself for this swap (the
        -- trinket bar, a macro) is a plain hold; a boss's or a route's is an
        -- after-kill hold (see ONE HOLD PER TRINKET SLOT).
        local function HoldSwapped()
            for n = 1, 2 do
                local id = dt["slot" .. n]
                if id and id ~= 0 then
                    RC:HoldTrinket(n, id, Yours(n) and "placed" or "kill")
                end
            end
        end

        local waitingSince
        local function DoAttempt()
            attempt = attempt + 1
            if InCombatLockdown() then
                local st = RC.bossTrinketState
                local newBossActive = st and st.appliedBoss
                                      and st.appliedBoss ~= dt.boss
                                      and not dt.isRoute
                Done()
                if not newBossActive then
                    Requeue(dt)
                    RC:DebugPrint("Death trinket swap re-queued: combat re-engaged with adds", "trinket")
                else
                    RC:DebugPrint("Death trinket swap dropped: different boss now active", "trinket")
                end
                return
            end
            local st = RC.bossTrinketState
            if st and st.appliedBoss and st.appliedBoss ~= dt.boss and not dt.isRoute then
                RC:DebugPrint(string.format(
                    RCL["Death trinket swap for %s aborted - different boss now active (%s)"],
                    dt.boss or "?", tostring(st.appliedBoss)), "trinket")
                Done()
                return
            end
            if not Trim(true) then Done() return end
            if RC.NoteSwapIntent and attempt == 1 then
                RC:NoteSwapIntent(RCL["Trinkets"], nil)
                if dt.boss and RC.NoteSwapContext then
                    RC:NoteSwapContext(dt.isRoute and dt.boss or (RCL["After "] .. dt.boss))
                end
            end
            -- a slot whose trinket has to stay (a buff still running, or a
            -- ready one for one still cooling down) is left as it is
            -- a buff still running only delays it (looked at twice a
            -- second, for up to 40s); a ready one for one still cooling
            -- down drops it. Your own pick is held back for neither.
            local wait = false
            for s = 1, 2 do
                local want = dt["slot" .. s]
                if want and want ~= 0 and GetInventoryItemID("player", INVENTORY_SLOTS[s]) ~= want
                    and not Yours(s) and RC:TrinketKeepReason(s) == "buff" then
                    wait = true
                end
            end
            if wait and (not waitingSince or GetTime() - waitingSince < BUFF_WAIT) then
                attempt = attempt - 1
                if not waitingSince then
                    waitingSince = GetTime()
                    RC:DebugPrint("Death trinket swap for " .. tostring(dt.boss) .. " waits for a trinket buff to end", "trinket")
                    if RC.DiagLog then RC:DiagLog("trinket", "after %s: waiting for a trinket buff to end", tostring(dt.boss)) end
                end
                C_Timer.After(BUFF_STEP, DoAttempt)
                return
            end
            for s = 1, 2 do
                local key = "slot" .. s
                local want = dt[key]
                if want and want ~= 0 and not Yours(s)
                   and GetInventoryItemID("player", INVENTORY_SLOTS[s]) ~= want then
                    local veto = RC:TrinketSwapVeto(s, want, "death")
                    if veto then
                        RC:DebugPrint("Death trinket swap: slot " .. s .. " kept - " .. veto, "trinket")
                        if RC.DiagLog then RC:DiagLog("trinket", "after %s: slot %d kept - %s", tostring(dt.boss), s, veto) end
                        dt[key] = nil
                        if GH then GH:Release(INVENTORY_SLOTS[s], dt) end
                    end
                end
            end
            if not (dt.slot1 and dt.slot1 ~= 0) and not (dt.slot2 and dt.slot2 ~= 0) then Done() return end
            RC:EquipTrinketSet({ slot1 = dt.slot1, slot2 = dt.slot2,
                    mode1 = Yours(1) and "pick" or nil, mode2 = Yours(2) and "pick" or nil },
                "boss death: " .. (dt.boss or "?") .. " attempt " .. attempt)
            -- looked at when the client has answered (it was 0.6s later)
            RC.Equip:WhenSettled(INVENTORY_SLOTS, function()
                -- (a slot changed by you in the meantime is no longer asked for)
                if not Trim(true) then Done() return end
                local ok, e13, e14 = Verify()
                if ok then
                    RC:DebugPrint(string.format(RCL["Death trinket swap verified (attempt %d) for %s"],
                        attempt, dt.boss or "?"), "trinket")
                    HoldSwapped()
                    Done()
                elseif attempt < MAX_ATTEMPTS then
                    RC:DebugPrint(string.format(RCL["Death trinket swap attempt %d incomplete (t13=%s/%s t14=%s/%s) - retrying"],
                        attempt, tostring(e13), tostring(dt.slot1), tostring(e14), tostring(dt.slot2)), "trinket")
                    C_Timer.After(RETRY_GAP, DoAttempt)
                else
                    RC:DebugPrint(string.format(RCL["Death trinket swap could not fully equip for %s after %d attempts"],
                        dt.boss or "?", MAX_ATTEMPTS), "trinket")
                    local off = {}
                    if dt.slot1 and dt.slot1 ~= 0 and e13 ~= dt.slot1 then off[#off + 1] = 13 end
                    if dt.slot2 and dt.slot2 ~= 0 and e14 ~= dt.slot2 then off[#off + 1] = 14 end
                    RC:GearSwapWarn(RCL["after-boss trinkets for "] .. (dt.boss or "?"), MAX_ATTEMPTS, off)
                    Done()
                end
            end)
        end

        -- (it waits for the slots it puts on, not for the other one)
        local mine = {}
        for s = 1, 2 do
            local want = dt[SLOT_KEYS[s]]
            if want and want ~= 0 then mine[#mine + 1] = INVENTORY_SLOTS[s] end
        end
        RC.Equip:WhenSettled(mine, DoAttempt)
    end

    _tss.SLOT_KEYS = SLOT_KEYS
    _tss.INVENTORY_SLOTS = INVENTORY_SLOTS

    -- How early a trinket sitting in bags counts as "ready" and may be
    -- pre-equipped. Priority trinkets used to get a wider 45s window than
    -- everything else, which left a Priority trinket eligible almost
    -- continuously so nothing else in the queue ever got a turn. One
    -- window for everything - queue order decides, not the flag.
    _tss.PRE_EQUIP_WINDOW = 33
end
