------------------------------------------------------------------------
-- Readycheck - gear settings handed between Readycheck and the standalone
-- gear manager (Zac's Gear Manager, which is built from these same files).
-- Only one of the two runs for a character: the standalone sleeps while
-- Readycheck is switched on. Whichever ran last holds the newer gear sets:
--   * the standalone, at logout, stamps the time (handoff[char].out);
--   * Readycheck, at login, takes the standalone's gear settings when that
--     stamp is newer than the last one it took;
--   * Readycheck, at logout, leaves a copy of its own (handoff[char].give)
--     for the standalone to take the same way the next time it runs.
-- All of it sits in the standalone's saved variable, the only one both
-- can see: a saved variable is loaded only for an addon that is switched
-- on, so nothing is handed over while the standalone is unticked.
-- What a take replaces is kept in <saved variable>.handoffBackup[char].
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local BOX = "ZacGearManagerDB"
-- the setting categories (PM_Registry) the standalone has
local CATS = {
    gearManager = true, gearSets = true, hotswap = true,
    trinketSwap = true, repairReminder = true, specDetection = true,
}

local function Keys()
    local out = {}
    for _, s in ipairs(RC.SETTINGS or {}) do
        if CATS[s.cat] then out[#out + 1] = s.key end
    end
    return out
end

local function Copy(v)
    if type(v) == "table" then return RC.DeepCopy(v) end
    return v
end

local function Slot(charKey, make)
    local box = _G[BOX]
    if type(box) ~= "table" then return nil end
    if type(box.handoff) ~= "table" then
        if not make then return nil end
        box.handoff = {}
    end
    local slot = box.handoff[charKey]
    if type(slot) ~= "table" then
        if not make then return nil end
        slot = {}
        box.handoff[charKey] = slot
    end
    return slot, box
end

local function Profile(charKey)
    return type(ReadycheckDB) == "table" and type(ReadycheckDB.characters) == "table"
        and ReadycheckDB.characters[charKey] or nil
end

-- At login, before anything reads the profile. True when settings came over.
function RC:HandoffTake(charKey)
    local profile = Profile(charKey)
    local slot, box = Slot(charKey, false)
    if type(profile) ~= "table" or not slot then return false end

    local stamp, from
    if RC.STANDALONE then
        local give = slot.give
        if type(give) ~= "table" then return false end
        stamp, from = tonumber(give.at), give.data
    else
        stamp = tonumber(slot.out)
        from = type(box.characters) == "table" and box.characters[charKey] or nil
    end
    if type(from) ~= "table" or not stamp then return false end
    if stamp <= (tonumber(profile.handoffTaken) or 0) then return false end

    local old = {}
    for _, key in ipairs(Keys()) do
        if from[key] ~= nil then
            old[key] = profile[key]
            profile[key] = Copy(from[key])
        end
    end
    profile.handoffTaken = stamp
    if type(ReadycheckDB.handoffBackup) ~= "table" then ReadycheckDB.handoffBackup = {} end
    ReadycheckDB.handoffBackup[charKey] = { t = time(), data = old }

    local other = RC.STANDALONE and "Readycheck" or "Zac's Gear Manager"
    C_Timer.After(6, function()
        RC:Print(string.format(RCL["Your gear sets and gear settings came over from %s."], other))
    end)
    return true
end

-- At logout.
function RC:HandoffLeave(charKey)
    local slot = Slot(charKey, true)
    if not slot then return end
    if RC.STANDALONE then
        slot.out = time()
        return
    end
    local profile = Profile(charKey)
    if type(profile) ~= "table" then return end
    if RC.SaveConfigurationToProfile then pcall(RC.SaveConfigurationToProfile, RC) end
    local data = {}
    for _, key in ipairs(Keys()) do data[key] = Copy(profile[key]) end
    slot.give = { at = time(), data = data }
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGOUT")
f:SetScript("OnEvent", function()
    if not RC.db or not RC.GetCharacterKey then return end
    local ok, err = pcall(RC.HandoffLeave, RC, RC:GetCharacterKey())
    if not ok and RC.DebugPrint then
        RC:DebugPrint("Handoff: " .. tostring(err), "config")
    end
end)
