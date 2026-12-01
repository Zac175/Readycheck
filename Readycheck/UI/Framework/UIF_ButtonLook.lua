local type, tonumber, pairs, setmetatable = type, tonumber, pairs, setmetatable

------------------------------------------------------------------------
-- Readycheck - UI Framework: the look of the on-screen buttons
-- The gear manager's dockable buttons and hover-menu tiles, and the
-- consumables, potions, weapons and trinket bars, in one of two looks:
--   "zacui"    flat, a thin edge - how they have always been drawn
--   "classic"  the game's own action button: the round-cornered ring
--              (UI-Quickslot2) round the icon and its square highlight
--
-- WHY (2026-11-28, Zac: "with the dockable buttons in the standalone gear
-- release and in readycheck it should have a zui style and a classic style
-- that if users have zui installed and they pick a classic style the
-- dockable buttons will use that style as well same with consumable bars").
--
-- WHICH ONE. db.fontSettings.buttonLook (the appearance table):
--   nil        Automatic. Beside ZacUI, what ZacUI's own on-screen buttons
--              wear (its Style page: a game look there is the game's ring
--              here). Without ZacUI: flat.
--   "zacui"    always flat
--   "classic"  always the game's ring
-- So nothing changes for anyone until they pick it, or wear a game look
-- in ZacUI.
--
--   RC.ButtonLook.Id()                  "zacui" | "classic" | "modern"
--   RC.ButtonLook.Game()                true under either game ring
--   RC.ButtonLook.Apply(button, size)   the ring on / off one button;
--                                       true when a game ring is on it
--   RC.ButtonLook.Hilite(tex)           a hover texture in the look's art
--   RC.ButtonLook.Set(value)            nil | "zacui" | "classic", then
--                                       every button restyled
--   RC.ButtonLook.Changed()             restyle (ZacUI's look changed)
--
-- "modern" is only ever reached by following ZacUI: its Blizzard style and
-- WoW Forever looks ring their buttons with the client's own
-- UI-HUD-ActionBar-IconFrame where the client has it.
--
-- Only regions are made and moved here, so it is safe on a secure button
-- in combat. Nothing is made for a button that never wears a ring.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end

local BL = {}
RC.ButtonLook = BL

BL.RING = "Interface\\Buttons\\UI-Quickslot2"
BL.HILITE = "Interface\\Buttons\\ButtonHilight-Square"
BL.RING_SCALE, BL.RING_DY = 66 / 36, -1 / 36       -- the template's ring on a 36 px button
BL.MODERN = "UI-HUD-ActionBar-IconFrame"
BL.CHOICES = { "auto", "zacui", "classic" }

local function Saved()
    local fs = RC.db and RC.db.fontSettings
    local v = fs and fs.buttonLook
    return (v == "zacui" or v == "classic") and v or nil
end
function BL.Setting() return Saved() or "auto" end

local function AtlasKnown(name)
    local CT = _G.C_Texture
    return (CT and CT.GetAtlasInfo and CT.GetAtlasInfo(name)) and true or false
end

-- What ZacUI's own on-screen buttons wear, or nil without ZacUI.
local function FromZacUI()
    local Z = _G.ZacUI
    local L = type(Z) == "table" and Z.Look
    if not (type(L) == "table" and type(L.For) == "function") then return nil end
    local ok, look = pcall(L.For, "consumables")
    if not (ok and type(look) == "table") then return nil end
    if look.id == "zacui" then return "zacui" end
    if look.iconRing then return "classic" end
    return AtlasKnown(BL.MODERN) and "modern" or "classic"
end
-- is ZacUI there to follow (for the settings card's wording)
function BL.ZacUIThere() return FromZacUI() ~= nil end

function BL.Id()
    return Saved() or FromZacUI() or "zacui"
end
function BL.Game() return BL.Id() ~= "zacui" end

-- the rings made so far, beside their buttons and never on them
local rings = setmetatable({}, { __mode = "k" })

function BL.Apply(button, size)
    if not button then return false end
    local id = BL.Id()
    local ring = rings[button]
    if id == "zacui" then
        if ring then ring:Hide() end
        return false
    end
    if not ring then
        ring = button:CreateTexture(nil, "OVERLAY", nil, -1)
        rings[button] = ring
    end
    size = tonumber(size) or (button.GetWidth and button:GetWidth()) or 0
    if not size or size <= 0 then size = 36 end
    if ring._rcLook ~= id or ring._rcSize ~= size then
        ring._rcLook, ring._rcSize = id, size
        ring:ClearAllPoints()
        ring:SetTexCoord(0, 1, 0, 1)
        if id == "modern" then
            ring:SetAtlas(BL.MODERN, false)
            ring:SetPoint("TOPLEFT", button, "TOPLEFT", -2, 2)
            ring:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 2, -2)
        else
            ring:SetTexture(BL.RING)
            ring:SetSize(size * BL.RING_SCALE, size * BL.RING_SCALE)
            ring:SetPoint("CENTER", button, "CENTER", 0, size * BL.RING_DY)
        end
    end
    ring:Show()
    return true
end
function BL.RingOf(button) return rings[button] end

-- A hover texture in the look's art: the game's square highlight under a
-- game ring, else the plain light the caller gives (r, g, b, a).
function BL.Hilite(tex, r, g, b, a)
    if not tex then return end
    if BL.Game() then
        if tex._rcHilite ~= "game" then
            tex._rcHilite = "game"
            tex:SetTexture(BL.HILITE)
            tex:SetVertexColor(1, 1, 1, 1)
        end
    elseif tex._rcHilite ~= "flat" then
        tex._rcHilite = "flat"
        tex:SetColorTexture(r, g, b, a)
        tex:SetVertexColor(1, 1, 1, 1)
    end
end

-- every on-screen button again
function BL.Changed()
    local GM = RC.GearManager
    if GM and GM.RestyleAllButtons then GM:RestyleAllButtons() end
    if RC.RestyleAllBars then RC:RestyleAllBars() end
end

function BL.Set(value)
    local db = RC.db
    if not db then return end
    if type(db.fontSettings) ~= "table" then db.fontSettings = {} end
    db.fontSettings.buttonLook = (value == "zacui" or value == "classic") and value or nil
    BL.Changed()
end
