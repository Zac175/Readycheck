------------------------------------------------------------------------
-- Readycheck - Raid data for WoW Forever
-- Forever's first three raids (open since 9 December 2026): the Barrow
-- Deeps (10 players, 8 bosses and a hidden ninth), Hyjal Summit (20 players, 13 bosses -
-- Forever's own raid, not TBC's Battle for Mount Hyjal) and Onyxia's
-- Lair (40 players). The same shape as RaidConfigsTBC.lua; with RAIDS
-- filled, RC:ApplyRaidFlavor (RaidFlavor.lua) lists them and switches
-- the raid features on for Forever.
--
-- Where the numbers come from (2026-12-12): instance ids, encounter ids
-- and boss creature ids are the ones the Forever boss mods players run
-- are built on; boss names and order are from the first week's raid
-- guides. The three Barrow Deeps bosses behind the locked door and the
-- hidden one after them (Umbrinoth: optional, opened by resurrecting
-- Sonya Darkhallow after her kill) were filled in on 2026-12-27, once
-- they had been killed. Trash is
-- not listed: no source names it yet (sections / packs stay empty).
-- Icons are game icons every Classic client has.
------------------------------------------------------------------------
local RC = _G.Readycheck
if not RC then return end
RC._raidFlavors = RC._raidFlavors or {}

local function Off(t) t.enabled = false return t end

-- Forever is a level 60 game: Classic Era's potions
local function Abilities(kind, o)
    o = o or {}
    local a = {
        deathwish = Off({ triggerType = "hp_percent", hpValue = o.dw or 85 }),
        recklessness = Off({ triggerType = "buff_remaining", buffTimeRemaining = 10 }),
        mightyRagePotion = Off({ triggerType = "deathwish_time", buffTimeRemaining = 5, potionType = "mightyRagePotion" }),
        trinket1 = Off({ triggerType = "hp_percent", hpValue = 80 }),
    }
    if o.tank then
        a.stoneshieldPotion = Off({ triggerType = "combat_start", combatTime = 3, potionType = "stoneshieldPotion" })
        a.laststand = Off({ triggerType = "player_hp", playerHpValue = 40 })
    end
    if o.fear then a.berserkerrage = Off({ triggerType = "debuff_present", debuffName = o.fear }) end
    return a
end

local function Trash(o)
    local a = {}
    if o.rage then a.bloodrage = Off({ triggerType = "rage_threshold", rageValue = 20 }) end
    if o.dw then a.deathwish = Off({ triggerType = "hp_percent", hpValue = o.dw }) end
    return { abilities = a }
end

local RAIDS = {
    { name = "The Barrow Deeps", code = "barrow", abbr = "BD", label = "The Barrow Deeps", size = 10,
      instanceId = 3052, icon = "Interface\\Icons\\Spell_Nature_StrangleVines", zones = { "The Barrow Deeps", "Barrow Deeps" },
      bosses = {
        { name = "Chillhowl", encounterId = 3491, npcIds = { 259867 }, kind = "std" },
        { name = "Elder Tangleclaw", encounterId = 3486, npcIds = { 259904 }, kind = "std" },
        { name = "Khalith the Dreadspinner", encounterId = 3489, npcIds = { 259902 },
          members = { { "Broodweaver Arrax", 271308 } }, kind = "std" },
        { name = "Well of Sorrow", encounterId = 3483, npcIds = { 259866 }, kind = "burst",
          notes = "A five minute race" },
        { name = "Amethrax", encounterId = 3484, npcIds = { 259907 }, kind = "std", tank = true },
        { name = "Ravus and Darlissa", encounterId = 3485, npcIds = { 259905, 259906 }, kind = "std",
          notes = "Behind the Vord'anaar door (needs the Brooch of the Wardens)" },
        { name = "Del'lynar Songwood", encounterId = 3487, npcIds = { 259911 }, kind = "std",
          notes = "Behind the Vord'anaar door (needs the Brooch of the Wardens)" },
        { name = "Sonya Darkhallow", encounterId = 3490, npcIds = { 259912 }, kind = "final",
          notes = "Behind the Vord'anaar door (needs the Brooch of the Wardens)" },
        { name = "Umbrinoth", encounterId = 3488, npcIds = { 259913 }, kind = "std",
          notes = "Hidden and optional: resurrect Sonya Darkhallow after her kill" },
      },
    },
    { name = "Hyjal Summit", code = "hyjalsummit", abbr = "Hyjal", label = "Hyjal Summit", size = 20,
      instanceId = 2981, icon = "Interface\\Icons\\Spell_Nature_ResistNature", zones = { "Hyjal Summit" },
      bosses = {
        { name = "Bandalar, Summit Guardian", encounterId = 3337, npcIds = { 249790 }, kind = "std" },
        { name = "Ancient of Decay", encounterId = 3344, npcIds = { 250076 }, kind = "std" },
        { name = "Time-Lost Battalion", encounterId = 3339, npcIds = { 250081, 250080, 261790 },
          members = { { "Vaelorian", 250081 }, { "Basaltus", 250080 }, { "Astraea", 261790 } }, kind = "std" },
        { name = "Sylvestris and Stormwraith", encounterId = 3340, npcIds = { 257638, 250071 },
          members = { { "Sylvestris Dusksong", 257638 }, { "Stormwraith", 250071 } }, kind = "std" },
        { name = "Old Gloomlurker", encounterId = 3338, npcIds = { 250070 }, kind = "std" },
        { name = "Gharalis the Abyssal", encounterId = 3345, npcIds = { 250075 }, kind = "std" },
        { name = "Kathris the Haunted", encounterId = 3346, npcIds = { 250077 }, kind = "std" },
        { name = "Priestess of the Eclipse", encounterId = 3341, npcIds = { 249787 },
          members = { { "Anara Chillwind", 249787 } }, kind = "std" },
        { name = "The Restoration of Ala'ro", encounterId = 3342, npcIds = { 253861, 250073 },
          members = { { "Elder Minderel", 253861 }, { "Ala'ro", 250073 } }, kind = "std" },
        { name = "Tracker Stillwind", encounterId = 3343, npcIds = { 250074 }, kind = "burst",
          notes = "Berserk at four and a half minutes" },
        { name = "Council of Thorns", encounterId = 3347, npcIds = { 250082, 250083, 250084, 250085 },
          members = { { "Elder Sendariel", 250082 }, { "Lady Starsong", 250083 }, { "Baelin Ashleaf", 250084 },
                      { "Mave Whisperwind", 250085 } }, kind = "std" },
        { name = "Nythus the Dreambound", encounterId = 3348, npcIds = { 250078 }, kind = "std" },
        { name = "The Wild King", encounterId = 3349, npcIds = { 250079 },
          members = { { "Valdrus Blackthorne", 250079 } }, kind = "final", fear = "Dreadful Screech" },
      },
    },
    { name = "Onyxia's Lair", code = "onyxia", abbr = "Ony", label = "Onyxia's Lair", size = 40,
      instanceId = 249, icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01", zones = { "Onyxia's Lair" },
      bosses = {
        { name = "Onyxia", encounterId = 1084, npcIds = { 10184 }, kind = "final", fear = "Bellowing Roar" },
      },
    },
}

-- Samples the previews draw (route tracker, swap toast)
local SAMPLE = {
    raid = "The Barrow Deeps",
    boss = "Chillhowl", boss2 = "Elder Tangleclaw", boss3 = "Amethrax",
    routeSteps = {
        { type = "encounter", boss = "Chillhowl", when = "end" },
        { type = "encounter", boss = "Elder Tangleclaw", when = "start" },
        { type = "encounter", boss = "Amethrax", when = "end" },
    },
    routeCounts = {},
}

RC._raidFlavors.forever = {
    raids = RAIDS,
    Abilities = Abilities,
    Trash = Trash,
    sample = SAMPLE,
}
