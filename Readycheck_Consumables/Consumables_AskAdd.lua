------------------------------------------------------------------------
-- Readycheck - Consumables: "add it to the bar?"
-- A consumable the bars do not know lands in your bags: ask once whether
-- it should go on the consumables bar. The bar already shows every
-- consumable of its own lists you carry; this is for the ones outside
-- them, which until now had to be added by item ID on the bar's page.
--
--   * Off unless ticked (Consumables Helper > Behavior).
--   * Asked about: an item the game files as a consumable, with a use,
--     that is in none of the bar's lists, not a custom item already and
--     not one you said no to.
--   * Only an item that ARRIVES is asked about: what the bags hold at
--     the first look of a session is taken as known.
--   * One question at a time, never in a fight. Yes adds it as a custom
--     item; no is remembered for that item (consumablesHelper.askDeclined).
--
-- PERFORMANCE: nothing listens to BAG_UPDATE here. The shared bag index
-- (RC.Bags:OnChange) says when the bags really changed; that only arms
-- one half-second timer, and the look walks the index once.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local AA = {}
RC.ConsAskAdd = AA

local CONSUMABLE = (Enum and Enum.ItemClass and Enum.ItemClass.Consumable) or 0
local WAIT = 0.5
local GetItemInfo = GetItemInfo or (RC.Compat and RC.Compat.GetItemInfo)

local function Helper() return RC.db and RC.db.consumablesHelper end
function AA.On()
    local h = Helper()
    return h ~= nil and h.enabled == true and h.askToAdd == true
end

local function InLists(id)
    for _, cat in pairs(RC.raidConsumables or {}) do
        if type(cat) == "table" and cat.items and cat.items[id] then return true end
    end
    return false
end
local function IsCustom(id)
    local h = Helper()
    if h and h.customItems and h.customItems[id] then return true end
    local p = RC.db and RC.db.potionsBar
    return (p and p.customItems and p.customItems[id]) and true or false
end
local function Declined(id)
    local h = Helper()
    return (h and type(h.askDeclined) == "table" and h.askDeclined[id] == true) and true or false
end

-- an item the bar could be asked about
function AA.Candidate(id)
    if type(id) ~= "number" or id <= 0 then return false end
    if InLists(id) or IsCustom(id) or Declined(id) then return false end
    local classID
    if C_Item and C_Item.GetItemInfoInstant then classID = select(6, C_Item.GetItemInfoInstant(id))
    elseif GetItemInfoInstant then classID = select(6, GetItemInfoInstant(id)) end
    if classID ~= CONSUMABLE then return false end
    local spell
    if C_Item and C_Item.GetItemSpell then spell = C_Item.GetItemSpell(id)
    elseif GetItemSpell then spell = GetItemSpell(id) end
    return spell ~= nil
end

-- every candidate the bags hold now: { [id] = true }
function AA.InBags()
    local out = {}
    if RC.Bags and RC.Bags.Each then
        RC.Bags:Each(function(_, _, id)
            if id and out[id] == nil and AA.Candidate(id) then out[id] = true end
        end)
    end
    return out
end

local known = nil             -- what this session has seen (nil until the first look)
local queue, asking = {}, false
function AA.Queue() return queue end

function AA.Add(id)
    local ok, why = RC:AddCustomConsumableItem(id, "consumables", "custom")
    if ok then
        if RC.UpdateConsumablesButtons then RC:UpdateConsumablesButtons() end
        if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
    elseif RC.DebugPrint then
        RC:DebugPrint("Ask to add: " .. tostring(id) .. " not added: " .. tostring(why), "consumables")
    end
    return ok
end
function AA.Decline(id)
    local h = Helper()
    if not h then return end
    if type(h.askDeclined) ~= "table" then h.askDeclined = {} end
    h.askDeclined[id] = true
    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
end
function AA.ForgetDeclined()
    local h = Helper()
    if h then h.askDeclined = nil end
end
function AA.DeclinedCount()
    local h, n = Helper(), 0
    for _ in pairs(h and type(h.askDeclined) == "table" and h.askDeclined or {}) do n = n + 1 end
    return n
end

local Next
local function Ask(id)
    asking = true
    local function Done()
        asking = false
        Next()
    end
    local name, link = nil, nil
    if GetItemInfo then name, link = GetItemInfo(id) end
    RC.UI:CreateConfirmDialog("Consumables",
        "Add " .. (link or name or ("item " .. id)) .. " to the consumables bar?\n\nNo is remembered for this item.",
        function() AA.Add(id) Done() end,
        function() AA.Decline(id) Done() end,
        "Add", false)
end
Next = function()
    if asking or not AA.On() then return end
    if InCombatLockdown() then return end          -- (PLAYER_REGEN_ENABLED comes back here)
    while #queue > 0 do
        local id = table.remove(queue, 1)
        -- still worth asking: not answered, added or gone meanwhile
        if AA.Candidate(id) and AA.InBags()[id] then
            Ask(id)
            return
        end
    end
end
AA.Next = Next

-- one look at the bags
function AA.Look()
    if not AA.On() then return end
    local now = AA.InBags()
    if known == nil then
        known = now             -- the first look: what is there is not new
        return
    end
    for id in pairs(now) do
        if not known[id] then
            known[id] = true
            queue[#queue + 1] = id
        end
    end
    -- an item that left the bags is new again when it comes back
    for id in pairs(known) do
        if not now[id] then known[id] = nil end
    end
    Next()
end

local frame, pending, listening = nil, false, false
local function Soon()
    if pending then return end
    pending = true
    C_Timer.After(WAIT, function()
        pending = false
        AA.Look()
    end)
end
function AA.Listening() return listening end
function AA.Apply()
    if not AA.On() then
        if listening then
            listening = false
            if RC.Bags and RC.Bags.OnChange then RC.Bags:OnChange("ConsAskAdd", nil) end
            if frame then frame:UnregisterAllEvents() end
        end
        known = nil
        wipe(queue)
        return
    end
    if not listening then
        listening = true
        if RC.Bags and RC.Bags.OnChange then RC.Bags:OnChange("ConsAskAdd", Soon) end
        if not frame then
            frame = CreateFrame("Frame")
            frame:SetScript("OnEvent", function() Next() end)
        end
        frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    end
    Soon()
end
function AA.Reset() known = nil wipe(queue) asking = false end

do
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN")
    f:SetScript("OnEvent", function(self)
        self:UnregisterAllEvents()
        C_Timer.After(3, function() AA.Apply() end)
    end)
end
