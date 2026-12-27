------------------------------------------------------------------------
-- Readycheck - Role Announce (2026-12-21)
-- Tells the group whether this character is a tank, on the ZacRole addon
-- prefix: "T" a tank, "D" not one. Nothing on a nameplate can see another
-- player's talents, but each copy of Readycheck knows its own - so the
-- nameplates of anyone running ZacUI can mark who really is a tank, and
-- flag a damage warrior holding a mob, from the first second of a pull.
-- Zac: "i lost buffs this week during 1 raid because i was hitting a mob
-- that was tanked by a dps warrior and not a tank", then: "you can use
-- readycheck raid profiles etc. if that helps".
--
-- Sent to RAID / PARTY when the character joins a group, when its talents
-- change, and in answer to a newcomer's "?" - throttled and jittered like
-- the version check. One letter; nothing is saved, nothing is read from
-- other players here (ZacUI is the listener).
--
-- The role: the setup's own answer when it is not "auto" (tank, or one of
-- the others), else the talents - Protection or Fury with Protection for
-- a warrior, Protection for a paladin. A Feral druid says nothing (bear or
-- cat, the talents do not tell); classes that cannot tank say nothing.
------------------------------------------------------------------------
local function InitializeRoleAnnounce()
    local RC = _G.Readycheck
    if not RC then C_Timer.After(0.1, InitializeRoleAnnounce); return end

    RC.RoleAnnounce = RC.RoleAnnounce or {}
    local RA = RC.RoleAnnounce

    local PREFIX = "ZacRole"
    local TANK_SPEC = { prot = true, furyProt = true, pal_prot = true }
    local CAN_TANK = { WARRIOR = true, PALADIN = true, DRUID = true }
    local lastSent, lastAsked = -100, -100

    -- "T", "D", or nil when there is nothing sure to say
    function RA:Mine()
        local _, class = UnitClass("player")
        if not CAN_TANK[class] then return nil end
        local wizard = RC.db and RC.db.setupWizard
        local role = type(wizard) == "table" and wizard.role or nil
        if role == "tank" then return "T" end
        if role == "melee" or role == "ranged" or role == "healer" then return "D" end
        -- (a client without the talent API reads as no talents: say nothing)
        if not (GetNumTalentTabs and GetNumTalents and GetTalentInfo) then return nil end
        local spec = RC.DetectWarriorSpec and RC:DetectWarriorSpec() or nil
        if not spec then return nil end
        if TANK_SPEC[spec] then return "T" end
        if spec == "dru_feral" then return nil end
        return "D"
    end

    local function Channel()
        if IsInRaid and IsInRaid() then return "RAID" end
        if IsInGroup and IsInGroup() then return "PARTY" end
        return nil
    end

    local function Send(word)
        if not C_ChatInfo or not C_ChatInfo.SendAddonMessage then return false end
        -- not delivered inside an instance on Forever (Core_Flavor)
        if RC:AddonMessagesBlocked() then return false end
        local ch = Channel()
        if not ch then return false end
        C_ChatInfo.SendAddonMessage(PREFIX, word, ch)
        return true
    end

    function RA:Broadcast()
        local now = GetTime()
        -- 10s floor between sends: a "?" from every newcomer in a forming
        -- raid would otherwise be answered each time
        if now - lastSent < 10 then return end
        local mine = self:Mine()
        if not mine then return end
        if Send(mine) then
            lastSent = now
            RC:DebugPrint("Role announce: " .. mine, "core")
        end
    end

    function RA:ScheduleBroadcast(baseDelay)
        if self._pending then return end
        self._pending = true
        -- spread out, so a raid full of copies does not answer on one frame
        C_Timer.After((baseDelay or 0) + math.random() * 3, function()
            RA._pending = nil
            RA:Broadcast()
        end)
    end

    -- joining a group, or a login inside one: ask who is what, then say
    function RA:Ask()
        local now = GetTime()
        if now - lastAsked < 30 then return end
        if Send("?") then lastAsked = now end
        self:ScheduleBroadcast(1)
    end

    local wasGrouped = false
    local frame = CreateFrame("Frame")
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    frame:RegisterEvent("GROUP_ROSTER_UPDATE")
    frame:RegisterEvent("CHAT_MSG_ADDON")
    frame:RegisterEvent("CHARACTER_POINTS_CHANGED")
    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "CHAT_MSG_ADDON" then
            local prefix, message, distType = ...
            if prefix == PREFIX and message == "?" and (distType == "RAID" or distType == "PARTY") then
                RA:ScheduleBroadcast(1)
            end
        elseif event == "CHARACTER_POINTS_CHANGED" then
            -- (the spec is read again a moment after the points settle)
            RA:ScheduleBroadcast(3)
        else
            local grouped = Channel() ~= nil
            if grouped and (not wasGrouped or event == "PLAYER_ENTERING_WORLD") then
                C_Timer.After(4 + math.random() * 3, function() RA:Ask() end)
            end
            wasGrouped = grouped
        end
    end)

    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        local ok = C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        if not ok then
            C_Timer.After(2, function() C_ChatInfo.RegisterAddonMessagePrefix(PREFIX) end)
        end
    end
end

InitializeRoleAnnounce()
