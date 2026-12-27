------------------------------------------------------------------------
-- Readycheck - UI Mover
-- Drag-to-reposition overlay for every movable Readycheck frame, via
-- UM:RegisterFrame(frameKey, frame, displayName, defaultPos, saveCallback).
-- Frames bound to RC.Position are saved through it (their own pinned
-- point, whole units) and ignore saveCallback; other frames are saved as
-- CENTER offsets through saveCallback(x, y). defaultPos = {point,
-- relPoint, x, y} is the Reset spot for unbound frames.
-- Re-registering the same key with the same frame keeps its overlay;
-- a different frame under the same key gets a new one.
-- opts (6th, optional, unbound frames only): { point, relPoint } = the
-- frame's own convention (its `point` at UIParent's `relPoint`), so the
-- readout and saveCallback(x, y) use the numbers its settings page shows;
-- onReset = what Reset does instead of moving to defaultPos.
-- Every handle is named from LABELS by its key (one plain name per frame,
-- whoever registers it); a key not listed keeps the name it was given.
-- Secure frames (and bars holding secure buttons) cannot move in combat:
-- their handles show a lock and refuse to start a drag until it ends; a
-- drag already under way when combat starts is put down after combat.
--
-- THE WAY IN (2026-11-14, the same shape as ZacUI's Edit Mode). A bar
-- along the top of the screen: what this is, how many frames are out and
-- how many have moved, a box that finds one by name, Grid, Snap, the
-- Frames panel, Undo, Cancel, Save & Exit; a line under it says how to
-- use it. The box you click wears its own actions (Reset, Hide). The
-- Frames panel (the old floating Move UI window) lists every frame with a
-- tick and holds the exact numbers and the grid and snap sizes. Save &
-- Exit, the X and Escape keep everything; Cancel puts back every frame
-- moved in this pass; Ctrl+Z undoes the last move; the arrow keys nudge
-- the picked box (Shift: 10).
------------------------------------------------------------------------
local ADDON_NAME = ...      -- the folder this file was loaded from ("Readycheck", or a stand-alone build's own)
local function InitializeUIMover()
    local RC = _G.Readycheck or _G.WR
    if not RC then
        C_Timer.After(0.5, InitializeUIMover)
        return
    end

    if not RC.UI then
        C_Timer.After(0.5, InitializeUIMover)
        return
    end

    local UM = {}
    RC.UIMover = UM

    UM.isMoving = false
    UM.frames = {}
    UM.anchors = {}
    UM.grid = nil
    UM.controlPanel = nil
    UM.selectedFrame = nil
    UM.gridSize = 25
    UM.showGrid = true
    UM.snapEnabled = false
    UM.snapSize = 10
    UM.undo = {}            -- this pass's moves, newest last (Undo / Ctrl+Z)
    UM.redo = {}            -- what Undo took back, newest last (Redo / Ctrl+Y; 2026-12-02)
    UM.entry = {}           -- [frameKey] = where it was when the pass opened (Cancel)
    UM.filterText = ""      -- the top bar's "Find a frame..." text, lower case

    local function GetColor(key)
        if RC.GetColor then
            return RC:GetColor("uiMover", key)
        end
        local fallbacks = {
            panelBackground = {r = 0.06, g = 0.06, b = 0.06, a = 0.95},
            panelBorder = {r = 0, g = 0, b = 0, a = 1},
            headerBackground = {r = 0.12, g = 0.12, b = 0.12, a = 1},
            headerText = {r = 1, g = 0.82, b = 0, a = 1},
            anchorBackground = {r = 0.1, g = 0.4, b = 0.7, a = 0.18},
            anchorBorder = {r = 0.2, g = 0.6, b = 1, a = 0.85},
            anchorSelected = {r = 0.2, g = 0.7, b = 0.3, a = 0.8},
            anchorSelectedBorder = {r = 0.3, g = 1, b = 0.4, a = 1},
            anchorText = {r = 1, g = 1, b = 1, a = 1},
            anchorPosText = {r = 0.8, g = 0.8, b = 0.8, a = 1},
            gridLine = {r = 0.3, g = 0.3, b = 0.3, a = 0.3},
            gridCenter = {r = 0.5, g = 0.5, b = 0.8, a = 0.5},
            inputBackground = {r = 0.1, g = 0.1, b = 0.1, a = 1},
            labelText = {r = 0.7, g = 0.7, b = 0.7, a = 1},
        }
        return fallbacks[key] or {r = 1, g = 1, b = 1, a = 1}
    end

    -- Positions are plain UI units. The mover moves a frame by its
    -- CENTER; a frame bound to RC.Position is then saved through it (in
    -- that frame's own pinned point), so the numbers on the panel are
    -- exactly the numbers in the profile. Nothing is rounded except to
    -- whole units on a drop.
    local function Round(v) return math.floor(v + 0.5) end

    local function FmtCoord(v)
        local r = math.floor(v * 10 + 0.5) / 10
        if r == math.floor(r) then return tostring(math.floor(r)) end
        return tostring(r)
    end

    -- UIParent units per unit of `frame` (1 unless the frame is scaled).
    local function ScaleK(frame)
        return UIParent:GetEffectiveScale() / frame:GetEffectiveScale()
    end

    -- Every registered frame stays on screen but may touch the client edge:
    -- clamp on, zero insets. Insets follow the client's sign convention
    -- (positive left / negative right / negative top / positive bottom
    -- let that much cross the edge; the opposite signs hold the frame in).
    local function ClampFrame(frame, l, r, t, b)
        if not (frame and frame.SetClampedToScreen) then return end
        pcall(frame.SetClampedToScreen, frame, true)
        if frame.SetClampRectInsets then
            pcall(frame.SetClampRectInsets, frame, l or 0, r or 0, t or 0, b or 0)
        end
    end

    -- True per axis when the overlay box is resting on a screen edge
    -- (its BOX_PAD overhang plus a unit of slack).
    function UM.EdgeContact(box)
        if not (box and box.GetLeft and box:GetLeft()) then return false, false end
        local tol = 2
        local w, h = UIParent:GetWidth(), UIParent:GetHeight()
        local ex = box:GetLeft() <= tol or box:GetRight() >= w - tol
        local ey = box:GetBottom() <= tol or box:GetTop() >= h - tol
        return ex, ey
    end

    -- Defined after VisibleBounds below: clamps a frame by what the mover
    -- box shows (visible content, or a dock group's full extent), not by
    -- its raw rect, so the visible edge is what stops at the screen edge.
    local ClampToContent

    -- Screen-centre offsets of the frame's centre, in the frame's units.
    local function FrameCenter(frame)
        local x, y = RC.Position.Capture(frame, "CENTER")
        return x or 0, y or 0
    end

    -- Defined after the anchor-fitting helpers below.
    local Readout, AttachAnchor, MoveCenter, SetStored, ResetStored

    -- The name on each handle, in the list and in the dropdown: what the
    -- frame is called on its settings page, in plain words.
    local LABELS = {
        reminderFrame           = RCL["Reminder Popup"],
        statsBar                = RCL["Stats Bar"],
        ttkDisplay              = RCL["Time-to-Kill Display"],
        buffPushoffAlert        = RCL["Buff Pushoff Alert"],
        consumablesChecker      = RCL["Consumables Checker"],
        consumablesHelper       = RCL["Consumables Bar"],
        potionsBar              = RCL["Potions Bar"],
        weaponsBar              = RCL["Weapons Bar"],
        trinketBar              = RCL["Trinket Bar"],
        fastWeaponReminder      = RCL["Equipment Reminder"],
        battleShoutReminder     = RCL["Battle Shout Reminder"],
        trinketToggle           = RCL["Trinket Swap Button"],
        battleShoutPartyTracker = RCL["Battle Shout Party Tracker"],
        raidBuffTracker         = RCL["Raid Buff Tracker"],
        bossDebuffTracker       = RCL["Boss Debuff Tracker"],
        bossNotes               = RCL["Boss Notes"],
        polarityBar             = RCL["Polarity Countdown Bar"],
        mustHaveAlert           = RCL["Must-Have Items Alert"],
        routeTracker            = RCL["Route Tracker"],
        worldBuffMini           = RCL["World Buffs Board"],
        swapToast               = RCL["Gear Swap Notice"],
        meshProgress            = RCL["Sync Transfer Bar"],
        gearSetPrompt           = RCL["Gear Set Picker"],
        afterRaidBuffs          = RCL["After-Raid World Buffs"],
        raidInspect             = RCL["Raid Gear Check"],
        wtPullTimersMain        = RCL["Buff Drop Bars (Main)"],
        wtPullTimersIdle        = RCL["Buff Drop Bars (Small)"],
        wtScreenAlert           = RCL["Buff Drop Screen Alert"],
        specPopup               = RCL["Spec Popup"],
    }
    UM.LABELS = LABELS

    -- DOUBLE-CLICK A BOX FOR ITS SETTINGS (2026-12-02, Zac): the settings
    -- page each piece has. Move mode is left first (it saves, as Save &
    -- Lock does), then the page opens. A piece with no page of its own is
    -- not offered.
    local PAGES = {
        reminderFrame           = "reminder_settings",
        statsBar                = "stats_bar",
        ttkDisplay              = "ttk_display",
        buffPushoffAlert        = "buff_pushoff",
        consumablesChecker      = "consumables_checker",
        consumablesHelper       = "consumables_bar",
        potionsBar              = "potions_bar",
        weaponsBar              = "weapons_bar",
        trinketBar              = "trinket_bar",
        fastWeaponReminder      = "equipment_reminder",
        battleShoutReminder     = "battle_shout",
        trinketToggle           = "trinkets",
        battleShoutPartyTracker = "battle_shout",
        raidBuffTracker         = "raid_buff_tracker",
        bossDebuffTracker       = "boss_debuff_tracker",
        bossNotes               = "boss_notes",
        worldBuffMini           = "world_buffs",
        afterRaidBuffs          = "world_buffs",
        wtPullTimersMain        = "world_buffs",
        wtPullTimersIdle        = "world_buffs",
        wtScreenAlert           = "world_buffs",
        swapToast               = "gear_manager",
        gearSetPrompt           = "gear_manager",
        meshProgress            = "mesh_sync",
        specPopup               = "spec_detection",
    }
    UM.PAGES = PAGES
    function UM:PageOf(frameKey) return PAGES[frameKey] end
    -- (2026-12-02, Zac: "when i click settings it closes the edit mode
    -- shouldnt do that") Move mode stays open: the settings window comes
    -- up on the page, lifted over the boxes until move mode closes (the
    -- boxes are on the TOOLTIP layer, the window on DIALOG; the top bar
    -- and the picked box's buttons stay over it). Escape closes the window
    -- first.
    function UM:LiftConfig(on)
        local f = RC.sidebarConfigFrame
        if on then
            if not (f and f.SetFrameStrata) then return end
            if not self._configLifted then
                self._configLifted = { strata = f:GetFrameStrata(), level = f:GetFrameLevel() }
                if not f._rcMoverLiftHook then
                    f._rcMoverLiftHook = true
                    f:HookScript("OnHide", function() UM:LiftConfig(false) end)
                end
            end
            f:SetFrameStrata("TOOLTIP")
            f:SetFrameLevel(1500)
        elseif self._configLifted then
            local was = self._configLifted
            self._configLifted = nil
            if f and f.SetFrameStrata then
                f:SetFrameStrata(was.strata or "DIALOG")
                if was.level then f:SetFrameLevel(was.level) end
            end
        end
    end
    function UM:OpenPageOf(frameKey)
        local id = PAGES[frameKey]
        if not (id and RC.OpenConfig) then return false end
        if not self.isMoving then
            RC:OpenConfig({ type = "panel", panelId = id })
            return true
        end
        -- (it was put away when move mode opened: it is up now, not on the way out)
        local f = RC.sidebarConfigFrame
        if f then f._rcReopenAfterEdit = nil end
        RC:OpenConfig({ type = "panel", panelId = id })
        self:LiftConfig(true)
        return true
    end

    -- Called repeatedly (every RegisterAddonFrames pass, including each
    -- EnterMoveMode); it must stay idempotent for a frame that is still
    -- the same object, and must tear down the stale anchor when the
    -- frame object behind a key changes (dock buttons get rebuilt).
    function UM:RegisterFrame(frameKey, frame, displayName, defaultPos, saveCallback, opts)
        if not frame then return end

        local prior = self.frames[frameKey]
        ClampToContent(frame)

        local spare = self._spareAnchors and self._spareAnchors[frameKey]
        if spare then self._spareAnchors[frameKey] = nil end
        local data = {
            frame = frame,
            displayName = LABELS[frameKey] or displayName or frameKey,
            defaultPos = defaultPos or {point = "CENTER", relPoint = "CENTER", x = 0, y = 0},
            saveCallback = saveCallback,
            convPoint = opts and opts.point,
            convRel = opts and (opts.relPoint or opts.point),
            onReset = opts and opts.onReset,
            -- The overlay is reused (frames are never freed); it is
            -- re-fitted to the current frame on the next AttachAnchor.
            anchor = (prior and prior.anchor) or spare,
        }
        if prior and prior.frame == frame then
            -- Re-registered mid-session: keep the preview bookkeeping so
            -- Save & Lock can still undo it.
            data._hideBlocked, data._hideReported = prior._hideBlocked, prior._hideReported
            data._previewShown, data._previewReminder = prior._previewShown, prior._previewReminder
            data._previewNote, data._pausedOnUpdate = prior._previewNote, prior._pausedOnUpdate
            data._pending, data._hideAfterCombat = prior._pending, prior._hideAfterCombat
        end
        if data.anchor then
            data.anchor.frameKey = frameKey
            data.anchor.targetFrame = frame
        end
        self.frames[frameKey] = data

        if RC.DebugPrint then
            RC:DebugPrint("UIMover: Registered '" .. frameKey .. "'", "uimover")
        end
    end

    ------------------------------------------------------------------
    -- ONE SCALE FOR THE PIECES ON THE SCREEN (2026-11-19)
    -- Every bar, tracker and alert has a size of its own, and a player on
    -- a smaller screen had to go through them one by one.
    -- fontSettings.pieceScale (0.5 to 1.5, nil = 1; kept beside the
    -- window's own scale, so it travels with the profile) sizes them all
    -- at once.
    --   HOW. The pieces that sit on the screen itself (their parent is
    --   UIParent) are moved under one plain frame, ReadycheckScreen, that
    --   covers the screen and carries the scale. A frame's size and its
    --   offsets are both in its own units (Core_Position's rule), so a
    --   piece gets smaller or bigger and keeps its place in the layout.
    --   Nothing saved is rewritten; back at 100% everything is exactly
    --   where it was.
    --   WHO IS LEFT ALONE. At 100% - every character until its owner
    --   moves the slider - no frame is touched at all. Never taken: the
    --   windows among the movable frames (the gear set picker, the spec
    --   popup, the consumables checker, the after-raid window) and the
    --   gear buttons docked to the character window.
    --   (2026-11-20) The stats bar and the route tracker are taken like
    --   the rest: the bar is as wide as its cells and placed by
    --   Core_Position; the tracker's hover strip follows its size on the
    --   screen, and docked to ZacUI's raid chat it is drawn in the
    --   screen's own units whatever this scale is (RR_Tracker).
    --   A piece that holds secure buttons is taken, and the scale
    --   changed, only outside a fight.
    ------------------------------------------------------------------
    local Screen = { MIN = 0.5, MAX = 1.5 }
    RC.Screen = Screen
    local SCREEN_SKIP = {
        gearSetPrompt = true, specPopup = true, consumablesChecker = true, afterRaidBuffs = true,
    }
    local screenHolder
    local screenTaken = setmetatable({}, { __mode = "k" })
    local screenWait = false

    function Screen.Covers(key)
        return type(key) == "string" and not SCREEN_SKIP[key] and not key:find("^dockGrp")
    end
    function Screen.Scale()
        local fs = RC.db and RC.db.fontSettings
        local v = type(fs) == "table" and tonumber(fs.pieceScale) or 1
        if v ~= v then v = 1 end
        if v < Screen.MIN then v = Screen.MIN elseif v > Screen.MAX then v = Screen.MAX end
        if math.abs(v - 1) < 0.005 then v = 1 end
        return v
    end
    function Screen.Holder() return screenHolder end
    function Screen.Has(f) return f ~= nil and screenTaken[f] == true end

    local function ScreenHolder()
        if not screenHolder then
            screenHolder = CreateFrame("Frame", "ReadycheckScreen", UIParent)
            screenHolder:SetAllPoints(UIParent)
        end
        return screenHolder
    end

    -- one piece under the holder; false when it has to wait for the fight to end
    local function ScreenTake(f)
        if type(f) ~= "table" or screenTaken[f] or f == screenHolder then return true end
        if not f.GetParent or f:GetParent() ~= UIParent then return true end
        if InCombatLockdown() and f.IsProtected and f:IsProtected() then return false end
        local strata = f.GetFrameStrata and f:GetFrameStrata()
        local level = f.GetFrameLevel and f:GetFrameLevel()
        f:SetParent(ScreenHolder())
        -- (a new parent hands the frame its own strata and a level under it)
        if strata and f.SetFrameStrata then f:SetFrameStrata(strata) end
        if level and f.SetFrameLevel then f:SetFrameLevel(level) end
        screenTaken[f] = true
        return true
    end

    local function ScreenSweep()
        local all = true
        for key, data in pairs(UM.frames or {}) do
            local f = data and data.frame
            if f and not screenTaken[f] and Screen.Covers(key) then
                if not ScreenTake(f) then all = false end
            end
        end
        return all
    end

    -- The scale as saved, onto the screen. Safe to call at any time.
    function Screen.Apply()
        local k = Screen.Scale()
        if k == 1 and not screenHolder then return true end   -- never used: nothing exists, nothing to do
        if InCombatLockdown() then
            screenWait = true
            return false
        end
        ScreenHolder():SetScale(k)
        local all = true
        if k ~= 1 then all = ScreenSweep() end
        if not all then screenWait = true end
        -- (the pieces' edges are whole screen pixels at the new size: UIF_Widgets, RC.Pixel)
        if RC.Pixel and RC.Pixel.Resnap then RC.Pixel.Resnap() end
        -- (the route tracker's hover strip and its chat dock are sized
        -- from where the tracker now stands: RR_Tracker)
        do
            local RR = RC.RaidRoute
            if RR and RR.trackerFrame and RR.RefreshTracker and screenTaken[RR.trackerFrame] and not RR._measuring then
                pcall(RR.RefreshTracker, RR)
            end
        end
        -- pieces are made as they are first needed, and a profile switch
        -- brings another scale: looked at again every two seconds once the
        -- scale has been in use
        if not Screen.ticker and RC.Profiler and RC.Profiler.TrackTicker then
            Screen.ticker = RC.Profiler:TrackTicker("UIMover:ScreenScale", 2, function()
                if InCombatLockdown() then return end
                local want = Screen.Scale()
                if screenHolder and math.abs((screenHolder:GetScale() or 1) - want) > 0.0005 then
                    Screen.Apply()
                elseif want ~= 1 and not ScreenSweep() then
                    screenWait = true
                end
            end)
        end
        return all
    end

    function Screen.Set(v)
        if not RC.db then return end
        v = tonumber(v) or 1
        if v < Screen.MIN then v = Screen.MIN elseif v > Screen.MAX then v = Screen.MAX end
        RC.db.fontSettings = RC.db.fontSettings or {}
        RC.db.fontSettings.pieceScale = (math.abs(v - 1) >= 0.005) and v or nil
        Screen.Apply()
        if RC.DebugPrint then RC:DebugPrint("On-screen pieces scale: " .. tostring(Screen.Scale()), "uimover") end
    end

    do
        local ev = CreateFrame("Frame")
        ev:RegisterEvent("PLAYER_REGEN_ENABLED")
        ev:SetScript("OnEvent", function()
            if screenWait then
                screenWait = false
                Screen.Apply()
            end
        end)
    end

    ------------------------------------------------------------------
    -- UNDER THE MAP (2026-11-20, Zac, with pictures of a reminder icon,
    -- bar icons, a dock button's name and timer texts drawn over the open
    -- world map: "can you fix things like this" ... "i know i pointed out
    -- 1 thing but it needs to be fixed for all")
    --   WHY THEY WERE ON TOP. The game's map as a window is on the MEDIUM
    --   layer and is not a "top level" window, so its level stays low:
    --   every piece on MEDIUM with a higher level, and every piece on HIGH
    --   or above, is drawn over it. Raising the map is not the fix (it
    --   would cover bags, the character window and every popup).
    --   WHAT HAPPENS. While the map window is open every on-screen piece of
    --   Readycheck's whose box overlaps the map's is put one layer under
    --   the map, and put back the moment the map closes, the piece hides
    --   or the two no longer overlap. Nothing saved is touched; a piece
    --   beside the map is not touched; full screen the map is over every
    --   piece already.
    --   ALL OF THEM, NOT A LIST OF THE ONES SEEN IN A PICTURE:
    --     1. every movable frame (UM.frames) and every frame RC.Position
    --        places (a frame made after the mover's own pass - the weapon
    --        reminder - is on that list only);
    --     2. the dockable gear buttons (RC.GearManager.buttons);
    --     3. the pieces on the dialog layer, by name (PIECE_NAMES: the
    --        nameplate icons' host, the world-tools alert and its timer
    --        anchors) - a layer is no test of what is a window here;
    --     4. what a file adds for itself: RC.UnderMapProviders (a list any
    --        file may add fn(each) to at any time, this one loaded or not
    --        - the pull timers' live bars hang on the screen, not on
    --        their anchor);
    --     5. THE NET: every frame on the screen (a child of UIParent or of
    --        the pieces' holder) that Readycheck's code made, whoever
    --        forgot to list it. Whose it is comes from the client itself
    --        (issecurevariable names the addon that made a global or wrote
    --        a field), so no other addon's frame and nothing of the
    --        game's is ever touched.
    --   INSIDE A PIECE. A child that was put on a layer of its own (a dock
    --   button's name and timer texts are on HIGH) does not follow its
    --   parent down on this client: each is put under by itself and its own
    --   layer is noted first, so it goes back to exactly that - also on a
    --   client where the parent's change does carry it along.
    --   BESIDE A PIECE. What hangs on the screen next to a frame goes with
    --   it: its handle strip (RC.UI:AttachHudHandle), the route tracker's
    --   step arrows (navHolder), and anything in frame._rcSatellites.
    --   AT ONCE. A piece that shows, or sets its own layer again, while
    --   the map is open is looked at in that same moment (its OnShow and
    --   SetFrameStrata are hooked once), not at the next quarter second:
    --   the weapon reminder puts itself on HIGH each time it shows and was
    --   in front for an instant.
    --   NEVER a window: a top-level frame or one on the dialog layers that
    --   is not named a piece, the mover's own windows (SCREEN_SKIP), the
    --   after-boss set picker, the stats panel on the character window,
    --   the key-picking covers; and never a frame that fills the screen
    --   (a holder, not a piece).
    --   IN A FIGHT a secure frame cannot change layer: it is left as it is
    --   and looked at again when the fight ends (its texts, which are not
    --   secure, still go under).
    --   WHEN IT STARTS. This file starts a second after the login, so the
    --   map is hooked the moment this runs (the first version waited for
    --   a login event already past and never hooked anything).
    --   fontSettings.underMap = false switches it off (Appearance >
    --   Window look). The same thing ZacUI does for its own pieces.
    --   Cost: nothing while the map is closed (two script hooks, and one
    --   early return in each hooked piece's show); open, one walk of the
    --   pieces four times a second, their children every other time.
    ------------------------------------------------------------------
    do
        local Under = {}
        RC.UnderMap = Under
        RC.UnderMapProviders = RC.UnderMapProviders or {}
        local RANK = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6,
            FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }
        local BY_RANK = { "BACKGROUND", "LOW", "MEDIUM", "HIGH", "DIALOG", "FULLSCREEN", "FULLSCREEN_DIALOG", "TOOLTIP" }
        -- pieces on a window's layer, windows on a piece's, and the host
        -- whose icons stand all over the screen (no box of its own)
        local PIECE_NAMES = { RC_WTAlertFrame = true, RC_WTPullTimerMainAnchor = true,
            RC_WTPullTimerIdleAnchor = true, ReadycheckNameplateHost = true }
        local WINDOW_NAMES = { WR_GearSetPrompt = true, WR_CharacterStatsPanel = true }
        local ALWAYS_NAMES = { ReadycheckNameplateHost = true }
        local KID_DEPTH = 3
        local weak = { __mode = "k" }
        local lowered = setmetatable({}, weak)   -- piece -> { had, put, moved, kids = { [frame] = its own layer } }
        local hooks = setmetatable({}, weak)     -- piece -> true: its show / layer change is looked at at once
        local owned = setmetatable({}, weak)     -- frame -> true | false: made by Readycheck (the net)
        local windowSet = {}                     -- this look's windows among the listed frames
        local seen = {}
        local netList, netCount = {}, -1
        local ticker
        local waiting = false                    -- a secure frame could not be touched in a fight
        local working = false                    -- our own layer change: the hooks stay quiet
        local active = false                     -- the map is open as a window and the switch is on
        local deep = true                        -- this look also walks the pieces' children
        local tick = 0
        local screenW, screenH = 0, 0
        -- THE WINDOWS (2026-12-01, Zac, with a picture of the raid consumes
        -- reminder drawn over the game's Options: "you need to fix this issue
        -- everywhere not just in the places i tell you my addon hud stuff
        -- overlapping menus and ingame options ... this should apply to all of
        -- my addons"). The map was ONE window. A piece now goes under ANY open
        -- window its box overlaps, one layer under the lowest of them:
        --   1. the game's own windows by name (GAME_WINDOWS) and every bag;
        --   2. whatever the game closes with Escape (UISpecialFrames), its
        --      panels (UIPanelWindows) and menus (UIMenus): the game's own
        --      lists, so every addon's windows that are on them too;
        --   3. what an addon of this family names for the others
        --      (_G.ZacWindowNames, name -> true);
        --   4. THE LOOK OF A WINDOW: a frame straight on the screen that is
        --      "top level" (it comes to the front when clicked) and takes the
        --      mouse - an addon's options window nobody listed.
        -- Never a frame on LOW or under (unit frames, the chat), never one that
        -- fills the screen (a holder or a dim, not a window; the map full
        -- screen is over everything by itself) and never one of our pieces.
        -- COST while nothing is open: one look a second at the windows known
        -- so far (is one showing), names read again every fifth; a window's own
        -- show starts the work at once. Open: as before, four looks a second.
        local GAME_WINDOWS = { "WorldMapFrame", "SettingsPanel", "GameMenuFrame", "AddonList", "HelpFrame", "MacroFrame",
            "KeyBindingFrame", "ChatConfigFrame", "ColorPickerFrame", "OpacityFrame", "InterfaceOptionsFrame", "VideoOptionsFrame",
            "AudioOptionsFrame", "CharacterFrame", "SpellBookFrame", "PlayerTalentFrame", "TalentFrame", "ClassTalentFrame",
            "PlayerSpellsFrame", "QuestLogFrame", "QuestLogDetailFrame", "FriendsFrame", "GuildFrame", "CommunitiesFrame",
            "ChannelFrame", "RaidInfoFrame", "PVPFrame", "BattlefieldFrame", "WorldStateScoreFrame", "LFGParentFrame", "PVEFrame",
            "MerchantFrame", "MailFrame", "OpenMailFrame", "AuctionFrame", "AuctionHouseFrame", "BankFrame", "GuildBankFrame",
            "TradeFrame", "GossipFrame", "QuestFrame", "ItemTextFrame", "TaxiFrame", "FlightMapFrame", "ClassTrainerFrame",
            "CraftFrame", "TradeSkillFrame", "ProfessionsFrame", "InspectFrame", "DressUpFrame", "SideDressUpFrame", "LootFrame",
            "PetStableFrame", "TabardFrame", "GuildRegistrarFrame", "PetitionFrame", "ItemSocketingFrame", "BarberShopFrame",
            "CollectionsJournal", "EncounterJournal", "AchievementFrame", "CalendarFrame", "TimeManagerFrame", "EngravingFrame",
            "EditModeManagerFrame", "ContainerFrameCombinedBags", "StaticPopup1", "StaticPopup2", "StaticPopup3", "StaticPopup4",
            "DropDownList1", "DropDownList2", "DropDownList3" }
        for i = 1, 13 do GAME_WINDOWS[#GAME_WINDOWS + 1] = "ContainerFrame" .. i end
        local MIN_W, MIN_H = 40, 20                    -- smaller than this is no window
        local named = {}                               -- name -> its frame, once there is one
        local wins, winCount, winAt = {}, -1, 0        -- frames with the look of a window (4)
        local coverHooks = setmetatable({}, weak)      -- window -> true: its show and hide are watched
        local covers, nCovers, coverSet = {}, 0, {}    -- this look's open windows: { frame, l, b, r, t, rank }
        local allMin                                   -- the lowest layer among them
        local watcher, watchTick = nil, 0
        local Start, Stop
        -- A PIECE IS NEVER A WINDOW, whatever list it is on (a reminder that
        -- closes with Escape is on the game's Escape list): each look first
        -- gathers every piece there is, and none of them is counted as a window.
        local pieceSet = setmetatable({}, weak)        -- frame -> true: one of our pieces
        local cand, nCand, collecting = {}, 0, false   -- this look's pieces, gathered before the windows

        function Under.On()
            local fs = RC.db and RC.db.fontSettings
            return not (type(fs) == "table" and fs.underMap == false)
        end
        function Under.Lowered(f)
            local rec = lowered[f]
            return rec ~= nil and rec.moved == true
        end

        local function Rank(st) return RANK[st or ""] or 3 end
        local function Rect(f)
            if not (f.GetRect and f.GetEffectiveScale) then return nil end
            local ok, l, b, w, h = pcall(f.GetRect, f)
            if not ok or type(l) ~= "number" or type(w) ~= "number" or type(h) ~= "number" then return nil end
            local sc = f:GetEffectiveScale() or 1
            return l * sc, b * sc, (l + w) * sc, (b + h) * sc
        end
        -- ---- the open windows ----
        local function NamedPiece(f)
            local name = f.GetName and f:GetName()
            return name ~= nil and PIECE_NAMES[name] == true
        end
        -- l, b, r, t, rank of a window that is open now and can cover a piece; nil otherwise
        local function Open(f)
            if type(f) ~= "table" or not f.IsVisible or (f.IsForbidden and f:IsForbidden()) then return nil end
            if not f:IsVisible() or pieceSet[f] or NamedPiece(f) then return nil end
            local rank = Rank(f:GetFrameStrata())
            if rank < RANK.MEDIUM then return nil end
            if f.GetEffectiveAlpha and (f:GetEffectiveAlpha() or 1) < 0.05 then return nil end
            local l, b, r, t = Rect(f)
            if not l or (r - l) < MIN_W or (t - b) < MIN_H then return nil end
            if screenW > 0 and (r - l) >= screenW * 0.9 and (t - b) >= screenH * 0.9 then return nil end
            return l, b, r, t, rank
        end
        local function OpenSafe(f)
            local ok, l, b, r, t, rank = pcall(Open, f)
            if ok then return l, b, r, t, rank end
        end
        local OnCoverShow, OnCoverHide
        local function HookCover(f)
            if coverHooks[f] or not f.HookScript then return end
            coverHooks[f] = true
            pcall(f.HookScript, f, "OnShow", OnCoverShow)
            pcall(f.HookScript, f, "OnHide", OnCoverHide)
        end
        -- names -> the frames that exist by now
        local function Resolve()
            local function take(name)
                if type(name) ~= "string" or named[name] then return end
                local f = _G[name]
                if type(f) == "table" and f.GetFrameStrata and f.IsVisible and not (f.IsForbidden and f:IsForbidden()) then
                    named[name] = f
                    HookCover(f)
                end
            end
            for i = 1, #GAME_WINDOWS do take(GAME_WINDOWS[i]) end
            local list = _G.UISpecialFrames
            if type(list) == "table" then for i = 1, #list do take(list[i]) end end
            list = _G.UIMenus
            if type(list) == "table" then for i = 1, #list do take(list[i]) end end
            list = _G.UIPanelWindows
            if type(list) == "table" then for name in pairs(list) do take(name) end end
            list = _G.ZacWindowNames
            if type(list) == "table" then for name in pairs(list) do take(name) end end
        end
        -- (on HIGH or above, or with a close button: a top-level frame on MEDIUM with neither is as
        -- likely another addon's bar or raid frame, and a piece does not go under those)
        local function LooksLikeWindow(f)
            if type(f) ~= "table" or not f.IsToplevel or not f.GetFrameStrata or (f.IsForbidden and f:IsForbidden()) then return false end
            if not (f:IsToplevel() and f.IsMouseEnabled ~= nil and f:IsMouseEnabled()) then return false end
            if Rank(f:GetFrameStrata()) >= RANK.HIGH then return true end
            return (rawget(f, "CloseButton") or rawget(f, "closeButton") or rawget(f, "Close") or rawget(f, "close")) ~= nil
        end
        local WIN_W, WIN_H = 160, 120
        local function OpenWin(f)
            local l, b, r, t, rank = OpenSafe(f)
            if l and (r - l) >= WIN_W and (t - b) >= WIN_H then return l, b, r, t, rank end
        end
        -- (read again when a frame was made since, and then at most every five seconds)
        local function Wins()
            local n = UIParent.GetNumChildren and UIParent:GetNumChildren() or 0
            local now = GetTime and GetTime() or 0
            if n ~= winCount and (winCount < 0 or now - winAt >= 5) then
                winCount, winAt = n, now
                wipe(wins)
                local kids = { UIParent:GetChildren() }
                for i = 1, #kids do
                    local ok, yes = pcall(LooksLikeWindow, kids[i])
                    if ok and yes then
                        wins[#wins + 1] = kids[i]
                        HookCover(kids[i])
                    end
                end
            end
            return wins
        end
        local function ScreenSize()
            local us = UIParent:GetEffectiveScale() or 1
            screenW, screenH = (UIParent:GetWidth() or 0) * us, (UIParent:GetHeight() or 0) * us
        end
        -- true when a window is open (the cheap question the idle watch asks)
        local function AnyOpen()
            for _, f in pairs(named) do
                if OpenSafe(f) then return true end
            end
            for i = 1, #wins do
                if OpenWin(wins[i]) then return true end
            end
            return false
        end
        local function BuildCovers()
            nCovers, allMin = 0, nil
            wipe(coverSet)
            local function add(f, look)
                if coverSet[f] then return end
                local l, b, r, t, rank
                if look then l, b, r, t, rank = OpenWin(f) else l, b, r, t, rank = OpenSafe(f) end
                if not l then return end
                coverSet[f] = true
                nCovers = nCovers + 1
                local c = covers[nCovers]
                if not c then c = {} covers[nCovers] = c end
                c[1], c[2], c[3], c[4], c[5], c[6] = l, b, r, t, rank, f
                if not allMin or rank < allMin then allMin = rank end
            end
            for _, f in pairs(named) do add(f) end
            local w = Wins()
            for i = 1, #w do add(w[i], true) end
        end
        -- the lowest layer among the open windows this box overlaps (nil: none)
        local function LimitFor(l, b, r, t)
            local lim
            for i = 1, nCovers do
                local c = covers[i]
                if r > c[1] + 1 and l < c[3] - 1 and t > c[2] + 1 and b < c[4] - 1 and (not lim or c[5] < lim) then lim = c[5] end
            end
            return lim
        end
        function Under.Covers() return nCovers, covers end

        -- the piece's box in screen pixels; a holder with no size of its
        -- own (icons hung on a 1 x 1 frame) is as big as what it holds
        local function Box(f)
            local l, b, r, t = Rect(f)
            if l and (r - l) > 2 and (t - b) > 2 then return l, b, r, t end
            local L, B, R, T
            if f.GetChildren then
                local kids = { f:GetChildren() }
                for i = 1, #kids do
                    local c = kids[i]
                    if type(c) == "table" and c.IsShown and c:IsShown() then
                        local cl, cb, cr, ct = Rect(c)
                        if cl and (cr - cl) > 0 and (ct - cb) > 0 then
                            if not L or cl < L then L = cl end
                            if not B or cb < B then B = cb end
                            if not R or cr > R then R = cr end
                            if not T or ct > T then T = ct end
                        end
                    end
                end
            end
            return L, B, R, T
        end
        local function IsWindow(f)
            local name = f.GetName and f:GetName()
            if name then
                if PIECE_NAMES[name] then return false end
                if WINDOW_NAMES[name] then return true end
            end
            if windowSet[f] then return true end
            if f.IsToplevel and f:IsToplevel() then return true end
            return Rank(f:GetFrameStrata()) >= RANK.DIALOG
        end
        local function Protected(f)
            return (f.IsProtected and f:IsProtected()) and true or false
        end
        local function Set(f, strata)
            working = true
            pcall(f.SetFrameStrata, f, strata)
            working = false
        end
        local function EachKid(f, depth, fn)
            if depth <= 0 or not f.GetChildren then return end
            local kids = { f:GetChildren() }
            for i = 1, #kids do
                local c = kids[i]
                if type(c) == "table" and c.GetFrameStrata and not (c.IsForbidden and c:IsForbidden()) then
                    fn(c)
                    EachKid(c, depth - 1, fn)
                end
            end
        end

        local function Restore(f)
            local rec = lowered[f]
            if not rec then return end
            local combat = InCombatLockdown and InCombatLockdown()
            local left = false
            if rec.put then
                if combat and Protected(f) then
                    left = true
                else
                    -- (only while it is still where it was put: a piece that took a layer of its own since keeps that)
                    if f.GetFrameStrata and f:GetFrameStrata() == rec.put then Set(f, rec.had) end
                    rec.put, rec.had = nil, nil
                end
            end
            -- (after the parent: where a parent's change carries its children, this is what puts
            -- them right. A parent that has to wait for the fight to end: its children go back
            -- now and stay on record, to be put right once more after it)
            local parentWaits = left
            for k, ks in pairs(rec.kids) do
                if combat and Protected(k) then
                    left = true
                else
                    if k.GetFrameStrata and k:GetFrameStrata() ~= ks then Set(k, ks) end
                    if not parentWaits then rec.kids[k] = nil end
                end
            end
            if left then waiting = true else lowered[f] = nil end
        end
        local function RestoreAll()
            for f in pairs(lowered) do pcall(Restore, f) end
        end

        -- limit: the layer of the lowest open window over the piece. The piece (and each child
        -- on a layer of its own) goes one under it when its own layer is that high, and back to
        -- its own when a higher window is all that is left over it.
        local function Lower(f, walk, limit)
            local rec = lowered[f]
            local combat = InCombatLockdown and InCombatLockdown()
            local below = BY_RANK[limit - 1]
            if not rec then
                rec = { kids = {} }
                lowered[f] = rec
                -- noted BEFORE the piece moves: every child on a layer of its own
                EachKid(f, KID_DEPTH, function(k)
                    local p = k:GetParent()
                    local ks = k:GetFrameStrata()
                    if p and p.GetFrameStrata and ks ~= p:GetFrameStrata() then rec.kids[k] = ks end
                end)
                walk = true
            end
            if rec.limit ~= limit then walk = true end
            rec.limit = limit
            local st = f:GetFrameStrata()
            local own = (rec.put and st == rec.put) and rec.had or st      -- the layer the piece itself asks for
            if Rank(own) >= limit then
                if st ~= below then
                    if combat and Protected(f) then
                        waiting = true
                    else
                        rec.had, rec.put, rec.moved = own, below, true
                        Set(f, below)
                    end
                end
            elseif rec.put and st == rec.put then
                if combat and Protected(f) then
                    waiting = true
                else
                    Set(f, rec.had)
                    rec.put, rec.had = nil, nil
                end
            end
            if walk then
                EachKid(f, KID_DEPTH, function(k)
                    local ks = k:GetFrameStrata()
                    local kown = rec.kids[k] or ks
                    if Rank(kown) >= limit then
                        if ks ~= below then
                            if combat and Protected(k) then
                                waiting = true
                            else
                                rec.kids[k] = kown
                                rec.moved = true
                                Set(k, below)
                            end
                        end
                    elseif rec.kids[k] and ks ~= kown and Rank(ks) < Rank(kown) then
                        if combat and Protected(k) then waiting = true else Set(k, kown) end
                    end
                end)
            end
        end

        local Look
        -- a piece that shows, or sets its own layer, while the map is open
        local function Nudge(f)
            if working or not active or type(f) ~= "table" then return end
            seen[f] = nil
            local was = deep
            deep = true
            pcall(Look, f)
            deep = was
        end
        local function Hook(f)
            if hooks[f] then return end
            hooks[f] = true
            if f.HookScript then pcall(f.HookScript, f, "OnShow", Nudge) end
            -- (never a method hook on a secure frame: the game's own code calling that method
            -- would run through our hook; its show script is enough there)
            if not Protected(f) and type(f.SetFrameStrata) == "function" and hooksecurefunc then
                pcall(hooksecurefunc, f, "SetFrameStrata", Nudge)
            end
        end
        -- with: nil = by its own box, true / false = as the frame it hangs beside
        Look = function(f, with)
            if type(f) ~= "table" or not f.GetFrameStrata or coverSet[f] or seen[f] then return end
            if f.IsForbidden and f:IsForbidden() then return end
            seen[f] = true
            Hook(f)
            local under = false          -- false, or the layer of the lowest open window over it
            if f.IsShown and f:IsShown() and not IsWindow(f) then
                local name = f.GetName and f:GetName()
                if with ~= nil then
                    under = with
                elseif name and ALWAYS_NAMES[name] then
                    under = allMin or false
                else
                    local l, b, r, t = Box(f)
                    -- (a frame that fills the screen holds pieces; it is not one)
                    if l and not ((r - l) >= screenW * 0.9 and (t - b) >= screenH * 0.9) then
                        under = LimitFor(l, b, r, t) or false
                    end
                end
            end
            if under then Lower(f, deep, under) else Restore(f) end
            -- what hangs on the screen beside it
            local h = rawget(f, "handle")
            if type(h) == "table" and h.GetFrameStrata and rawget(h, "frame") == f and h:GetParent() ~= f then Look(h, under) end
            local nav = rawget(f, "navHolder")
            if type(nav) == "table" and nav.GetFrameStrata and nav:GetParent() ~= f then Look(nav, under) end
            local sats = rawget(f, "_rcSatellites")
            if type(sats) == "table" then
                for i = 1, #sats do Look(sats[i], under) end
            end
        end
        local function LookSafe(f)
            if type(f) ~= "table" then return end
            if collecting then
                if f.GetFrameStrata and not (f.IsForbidden and f:IsForbidden()) then
                    nCand = nCand + 1
                    cand[nCand] = f
                    local okw, isWin = pcall(IsWindow, f)
                    pieceSet[f] = (okw and not isWin) or nil
                end
                return
            end
            pcall(Look, f)
        end

        -- THE NET. true when Readycheck's code made this frame: the client
        -- names the addon that created a global, or that wrote a field
        -- (the family this file was loaded by: "Readycheck" and its parts, or the one folder
        -- of a stand-alone build made from this code)
        local FAMILY = ((type(ADDON_NAME) == "string" and ADDON_NAME:match("^[^_]+")) or "Readycheck"):lower()
        local function Ours(who)
            return type(who) == "string" and who:sub(1, #FAMILY):lower() == FAMILY
        end
        local function Owned(f)
            local v = owned[f]
            if v ~= nil then return v end
            v = false
            if issecurevariable then
                pcall(function()
                    local name = f.GetName and f:GetName()
                    if name and _G[name] == f then
                        local secure, who = issecurevariable(_G, name)
                        if not secure and Ours(who) then v = true end
                        return
                    end
                    -- no name: its fields. Ours when every field on it was written by our code and none by
                    -- the game or another addon (a frame of theirs that we only dressed carries both)
                    local n, mine = 0, 0
                    for k in pairs(f) do
                        if type(k) == "string" then
                            n = n + 1
                            local secure, who = issecurevariable(f, k)
                            if secure or not Ours(who) then return end
                            mine = mine + 1
                            if n >= 12 then break end
                        end
                    end
                    if mine > 0 then v = true end
                end)
            end
            owned[f] = v
            return v
        end
        local function Net()
            local holder = Screen.Holder and Screen.Holder()
            local n = (UIParent.GetNumChildren and UIParent:GetNumChildren() or 0)
                + (holder and holder.GetNumChildren and holder:GetNumChildren() or 0) * 10000
            if n ~= netCount then      -- (something was made, or changed parent, since)
                netCount = n
                wipe(netList)
                local kids = { UIParent:GetChildren() }
                for i = 1, #kids do
                    local f = kids[i]
                    -- (one frame that cannot be asked never stops the scan)
                    local ok, mine = pcall(function()
                        return type(f) == "table" and f ~= holder and not (f.IsForbidden and f:IsForbidden()) and Owned(f)
                    end)
                    if ok and mine then netList[#netList + 1] = f end
                end
                if holder and holder.GetChildren then
                    kids = { holder:GetChildren() }
                    for i = 1, #kids do
                        if type(kids[i]) == "table" then netList[#netList + 1] = kids[i] end
                    end
                end
            end
            return netList
        end

        local Sweep
        -- (a look that fails says so once in the debug log and is tried again at the next)
        function Under.Sweep()
            local ok, err = pcall(Sweep)
            if not ok then
                active = false
                if RC.DebugPrint then RC:DebugPrint("Under the map: " .. tostring(err), "uimover") end
                -- (told once, so it is seen and not repeated four times a second)
                if not Under._erred then Under._erred = true if geterrorhandler then geterrorhandler()("Readycheck, under the map: " .. tostring(err)) end end
            end
        end
        Sweep = function()
            ScreenSize()
            if not Under.On() then
                nCovers, active = 0, false
                RestoreAll()
                return
            end
            -- every piece there is, first (none of them is a window)
            collecting, nCand = true, 0
            wipe(windowSet)
            -- the mover's own windows (the gear set picker, the spec popup,
            -- the consumables checker, the after-raid window) and the
            -- key-picking covers
            for key, data in pairs(UM.frames or {}) do
                local f = data and data.frame
                if type(f) == "table" and SCREEN_SKIP[key] then windowSet[f] = true end
            end
            local covers = RC._smartKeyCovers
            if type(covers) == "table" then
                for _, c in pairs(covers) do if type(c) == "table" then windowSet[c] = true end end
            end
            for _, data in pairs(UM.frames or {}) do
                LookSafe(data and data.frame)
            end
            local P = RC.Position
            if P and type(P.bound) == "table" then
                for f in pairs(P.bound) do LookSafe(f) end
            end
            local GM = RC.GearManager
            if GM and type(GM.buttons) == "table" then
                for _, b in pairs(GM.buttons) do LookSafe(b) end
            end
            for name in pairs(PIECE_NAMES) do LookSafe(_G[name]) end
            local provs = RC.UnderMapProviders
            if type(provs) == "table" then
                for i = 1, #provs do pcall(provs[i], LookSafe) end
            end
            local okNet, list = pcall(Net)
            if okNet and list then
                for i = 1, #list do LookSafe(list[i]) end
            end
            collecting = false
            BuildCovers()
            active = nCovers > 0
            if not active then RestoreAll() return end
            waiting = false
            tick = tick + 1
            deep = (tick % 2 == 1)
            wipe(seen)
            for i = 1, nCand do pcall(Look, cand[i]) end
            -- a piece that is gone from every list
            for f in pairs(lowered) do
                if not seen[f] then pcall(Restore, f) end
            end
        end

        Stop = function()
            if ticker then ticker:Cancel() ticker = nil end
            active = false
            RestoreAll()
        end
        Start = function()
            if not Under.On() then return end
            if ticker then Under.Sweep() return end      -- (already looking: this window is seen now)
            -- (a frame looked at before its fields were written is asked again)
            for f, v in pairs(owned) do if v == false then owned[f] = nil end end
            netCount = -1
            tick = 0
            Under.Sweep()
            if not active then return end
            if RC.Profiler and RC.Profiler.TrackTicker then
                ticker = RC.Profiler:TrackTicker("UIMover:UnderMap", 0.25, function()
                    Under.Sweep()
                    if not active then Stop() end
                end)
            end
        end
        -- A window's own show and hide: looked at in that moment, but never
        -- more than ten times in a second (a frame that flickers costs no
        -- more than that: the quarter-second look or the idle watch has it).
        local burstAt, burst = -1, 0
        local function Soon()
            if working or not Under.On() then return false end
            local now = GetTime and GetTime() or 0
            if now - burstAt >= 1 or now < burstAt then burstAt, burst = now, 0 end
            burst = burst + 1
            return burst <= 10
        end
        OnCoverShow = function() if Soon() then Start() end end
        OnCoverHide = function()
            if ticker and Soon() then
                Under.Sweep()
                if not active then Stop() end
            end
        end
        -- THE IDLE WATCH: is a window open that nobody's show told us about
        local function WatchTick()
            if ticker or not Under.On() then return end
            watchTick = watchTick + 1
            if watchTick % 5 == 0 then Resolve() end
            pcall(Wins)
            ScreenSize()
            if AnyOpen() then Start() end
        end
        local function Watch()
            if watcher then return end
            if not (RC.Profiler and RC.Profiler.TrackTicker) then return end
            watcher = RC.Profiler:TrackTicker("UIMover:WindowWatch", 1, WatchTick)
        end
        -- the switch: at once
        function Under.Set(on)
            if not RC.db then return end
            RC.db.fontSettings = RC.db.fontSettings or {}
            if on then RC.db.fontSettings.underMap = nil else RC.db.fontSettings.underMap = false end
            if on then Resolve() Start() else Stop() end
        end
        -- (the name other files call at their start; the map is one of the windows now)
        Under.Hook = function() Resolve() end
        -- this addon's own settings window, for the family's other addons
        _G.ZacWindowNames = _G.ZacWindowNames or {}
        _G.ZacWindowNames["ReadycheckSidebarConfig"] = true

        local ev = CreateFrame("Frame")
        ev:RegisterEvent("PLAYER_LOGIN")
        ev:RegisterEvent("ADDON_LOADED")
        ev:RegisterEvent("PLAYER_REGEN_ENABLED")
        ev:SetScript("OnEvent", function(self, event, name)
            if event == "PLAYER_REGEN_ENABLED" then
                -- what a fight kept on the wrong layer, either way
                if waiting or next(lowered) then
                    waiting = false
                    Under.Sweep()
                    if not active and ticker then Stop() end
                end
                return
            end
            -- (a part of the game or an addon that loads brings its windows)
            Resolve()
            if event == "PLAYER_LOGIN" then
                Watch()
                Start()
            end
        end)
        -- (this file starts after the login: the windows are there already)
        Resolve()
        Watch()
        Start()
    end

    -- The Frames panel (the old floating Move UI window): a flat 300px
    -- window in the ZacUI family - fill + 1px border, 30px title bar with a
    -- gold hairline under it, and a chromeless X. Every fill below is
    -- WHITE8X8 vertex-coloured; no Blizzard input/button art anywhere on
    -- it. The top bar's Frames button opens it; it lists every frame with
    -- a tick (untick: out of the way while you move the rest; click a
    -- name: pick it) and holds the picked frame's exact numbers and the
    -- grid and snap sizes.
    local FLAT = "Interface\\Buttons\\WHITE8X8"
    local PANEL_W, PANEL_PAD, TITLEBAR_H = 300, 12, 30
    local VIS_ROW, LIST_ROWS = 22, 7

    local function FlatFill(frame, color, alpha, layer)
        local tex = frame:CreateTexture(nil, layer or "BACKGROUND")
        tex:SetAllPoints()
        tex:SetTexture(FLAT)
        tex:SetVertexColor(color.r, color.g, color.b, alpha or color.a or 1)
        return tex
    end

    -- A line of help on a control of the bar or the panel.
    local function Tip(owner, title, body, side)
        owner:HookScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, side or "ANCHOR_BOTTOM")
            local w = GetColor("whiteText")
            GameTooltip:SetText(title, w.r, w.g, w.b)
            if body then
                local c = GetColor("tooltipText")
                GameTooltip:AddLine(body, c.r, c.g, c.b, true)
            end
            GameTooltip:Show()
        end)
        owner:HookScript("OnLeave", function() GameTooltip:Hide() end)
    end

    function UM:CreateControlPanel()
        if self.controlPanel then return self.controlPanel end

        local panelBg = GetColor("panelBackground")
        local panelBorder = GetColor("panelBorder")
        local headerBg = GetColor("headerBackground")
        local headerTxt = GetColor("headerText")
        local labelTxt = GetColor("labelText")
        local grayTxt = RC:GetColor("text", "gray")
        local INNER_W = PANEL_W - 2 * PANEL_PAD

        local panel = CreateFrame("Frame", "WR_UIMoverPanel", UIParent)
        panel:SetSize(PANEL_W, 430)
        panel:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -30, -80)
        panel:SetFrameStrata("TOOLTIP")
        -- above every handle (ANCHOR_LEVEL + one level per handle)
        panel:SetFrameLevel(2000)
        panel:SetMovable(true)
        panel:EnableMouse(true)
        panel:RegisterForDrag("LeftButton")
        panel:SetClampedToScreen(true)
        panel:SetScript("OnDragStart", panel.StartMoving)
        panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
        -- Escape closes the panel (it sits in UISpecialFrames); with the
        -- panel closed the next Escape leaves move mode (the key frame).
        RC.UI:RegisterEscapeClose(panel)
        panel:HookScript("OnHide", function()
            if UM.isMoving then UM:RefreshTop() end
        end)
        panel:HookScript("OnShow", function()
            UM:RefreshVisibilityList()
            UM:RefreshTop()
        end)

        panel.bg = FlatFill(panel, panelBg)
        panel.border = RC.UI:CreateSimpleBorder(panel)
        RC.UI:UpdateBorderColor(panel.border, panelBorder)

        -- Title bar: flat header fill, 1px gold rule along its bottom,
        -- 15px gold title, chromeless X at the right.
        local header = CreateFrame("Frame", nil, panel)
        header:SetHeight(TITLEBAR_H)
        header:SetPoint("TOPLEFT", panel, "TOPLEFT", 1, -1)
        header:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -1, -1)
        local headerFill = FlatFill(header, headerBg)

        local accent = header:CreateTexture(nil, "ARTWORK")
        accent:SetTexture(FLAT)
        Readycheck.Line(accent, "H", 1)
        accent:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 0, 0)
        accent:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
        local gold = RC:GetColor("ui", "accentGold")
        accent:SetVertexColor(gold.r, gold.g, gold.b, 0.6)
        -- the same header as every other Readycheck window: gradient fill,
        -- stepped rule, the sheen on opening and the living mark
        if RC.UI.ApplyHeaderArt then
            accent:Hide()
            RC.UI:ApplyHeaderArt(header, { fill = headerFill, stepX = 110 })
        end

        local titleIcon = RC.UI:AddTitleIcon(header, 16, 8)

        local title = RC:CreateFontString(header, "OVERLAY", nil, 15)
        title:SetPoint("LEFT", titleIcon, "RIGHT", 8, 0)
        title:SetText(RCL["Frames"])
        title:SetTextColor(headerTxt.r, headerTxt.g, headerTxt.b, 1)

        -- The X closes the panel only: the bar's Save & Exit leaves.
        local closeButton = RC.UI:CreateXCloseButton(header, 22, function()
            panel:Hide()
        end)
        closeButton:SetPoint("RIGHT", header, "RIGHT", -5, 0)

        local yPos = -(TITLEBAR_H + 1 + 10)

        local desc = RC:CreateFontString(panel, "OVERLAY", nil, 10)
        desc:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)
        desc:SetWidth(INNER_W)
        desc:SetJustifyH("LEFT")
        desc:SetText(RCL["Untick a frame to hide it while you move the rest. Click a name to pick it."])
        desc:SetTextColor(grayTxt.r, grayTxt.g, grayTxt.b, 1)
        yPos = yPos - 26 - 6

        -- THE LIST: a row per frame (RefreshVisibilityList fills it).
        local LIST_H = LIST_ROWS * VIS_ROW
        local body = CreateFrame("Frame", nil, panel)
        body:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)
        body:SetSize(INNER_W + 6, LIST_H)
        local scroll = CreateFrame("ScrollFrame", nil, body)
        scroll:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
        scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -22, 0)
        local content = CreateFrame("Frame", nil, scroll)
        content:SetSize(INNER_W - 16, 1)
        scroll:SetScrollChild(content)
        panel.scroll, panel.content = scroll, content
        panel.scrollBar = RC.UI:AttachScrollbar(scroll, body, { width = 12 })
        panel.rows = {}
        yPos = yPos - LIST_H - 8

        -- Show all / Hide all / Reset all: three equal buttons.
        local BTN_GAP = 4
        local BTN_W = math.floor((INNER_W - 2 * BTN_GAP) / 3)
        local BTN_H = 22

        local showAll = RC.UI:CreateStyledButton(panel, RCL["Show all"], BTN_W, BTN_H)
        showAll:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)
        showAll:SetScript("OnClick", function()
            for key in pairs(UM.frames) do
                if UM.hiddenKeys[key] then
                    UM.hiddenKeys[key] = nil
                    UM:ApplyHidden(key)
                end
            end
            UM:RefreshVisibilityList()
            UM:PlaceActions()
        end)

        local hideAll = RC.UI:CreateStyledButton(panel, RCL["Hide all"], BTN_W, BTN_H)
        hideAll:SetPoint("LEFT", showAll, "RIGHT", BTN_GAP, 0)
        hideAll:SetScript("OnClick", function()
            for key, data in pairs(UM.frames) do
                if data.frame and not UM.hiddenKeys[key] then
                    UM.hiddenKeys[key] = true
                    UM:ApplyHidden(key)
                end
            end
            UM:RefreshVisibilityList()
            UM:PlaceActions()
        end)

        local resetAllBtn = RC.UI:CreateStyledButton(panel, RCL["Reset all"], INNER_W - 2 * (BTN_W + BTN_GAP), BTN_H)
        resetAllBtn:SetPoint("LEFT", hideAll, "RIGHT", BTN_GAP, 0)
        if resetAllBtn.text then
            local red = RC:GetColor("text", "red")
            resetAllBtn.text:SetTextColor(red.r, red.g, red.b, 1)
        end
        resetAllBtn:SetScript("OnClick", function()
            UM:ChangeMany(function()
                for frameKey, _ in pairs(UM.frames) do
                    UM:ResetFramePosition(frameKey)
                end
            end)
            if UM.selectedFrame then
                UM:UpdateCoordinateInputs(UM.selectedFrame)
            end
            UM:PlaceActions()
        end)
        Tip(resetAllBtn, RCL["Reset all"], RCL["Every frame back to its default spot. Undo puts them all back."], "ANCHOR_TOP")
        yPos = yPos - BTN_H - 10

        local function Divider(y)
            local divider = panel:CreateTexture(nil, "ARTWORK")
            divider:SetTexture(FLAT)
            Readycheck.Line(divider, "H", 1)
            divider:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, y)
            divider:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -PANEL_PAD, y)
            local divCol = RC:GetColor("ui", "borderNormal")
            divider:SetVertexColor(divCol.r, divCol.g, divCol.b, divCol.a or 1)
        end
        Divider(yPos)
        yPos = yPos - 1 - 10

        -- THE PICKED FRAME: its name, and at the right of the same line
        -- the point its numbers are measured from.
        local pickedName = RC:CreateFontString(panel, "OVERLAY", nil, 11)
        pickedName:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)
        pickedName:SetWidth(INNER_W - 80)
        pickedName:SetJustifyH("LEFT")
        pickedName:SetWordWrap(false)
        pickedName:SetText(RCL["Click a frame to pick it"])
        local whiteTxt = GetColor("whiteText")
        pickedName:SetTextColor(whiteTxt.r, whiteTxt.g, whiteTxt.b, 1)
        panel.pickedName = pickedName

        local selectedLabel = RC:CreateFontString(panel, "OVERLAY", nil, 10)
        selectedLabel:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -PANEL_PAD, yPos)
        selectedLabel:SetJustifyH("RIGHT")
        selectedLabel:SetText("")
        selectedLabel:SetTextColor(grayTxt.r, grayTxt.g, grayTxt.b, 1)
        panel.selectedLabel = selectedLabel
        yPos = yPos - 15

        local ARROW_UP = "Interface\\AddOns\\Readycheck\\Media\\arrowUp"
        local ARROW_DOWN = "Interface\\AddOns\\Readycheck\\Media\\arrow"
        local ARROW_LEFT = "Interface\\AddOns\\Readycheck\\Media\\arrowLeft"

        local function CreateArrowButton(parent, direction, size)
            local btn = CreateFrame("Button", nil, parent)
            btn:SetSize(size, size)

            btn.bg = FlatFill(btn, GetColor("buttonBackground"))
            btn.border = RC.UI:CreateSimpleBorder(btn, 1)
            RC.UI:UpdateBorderColor(btn.border, GetColor("borderBlack"))

            local arrow = btn:CreateTexture(nil, "ARTWORK")
            arrow:SetSize(size - 12, size - 12)
            arrow:SetPoint("CENTER")

            if direction == "up" then
                arrow:SetTexture(ARROW_UP)
            elseif direction == "down" then
                arrow:SetTexture(ARROW_DOWN)
            elseif direction == "left" then
                arrow:SetTexture(ARROW_LEFT)
            elseif direction == "right" then
                arrow:SetTexture(ARROW_UP)
                arrow:SetRotation(-math.pi / 2)
            end
            local arrowNormal = GetColor("arrowNormal")
            arrow:SetVertexColor(arrowNormal.r, arrowNormal.g, arrowNormal.b, 1)
            btn.arrow = arrow

            btn:SetScript("OnEnter", function(self)
                local btnHoverBg = GetColor("buttonBackgroundHover")
                self.bg:SetVertexColor(btnHoverBg.r, btnHoverBg.g, btnHoverBg.b, btnHoverBg.a or 1)
                local arrowHover = GetColor("arrowHover")
                self.arrow:SetVertexColor(arrowHover.r, arrowHover.g, arrowHover.b, 1)
            end)
            btn:SetScript("OnLeave", function(self)
                local btnBg = GetColor("buttonBackground")
                self.bg:SetVertexColor(btnBg.r, btnBg.g, btnBg.b, btnBg.a or 1)
                local arrowNormal = GetColor("arrowNormal")
                self.arrow:SetVertexColor(arrowNormal.r, arrowNormal.g, arrowNormal.b, 1)
            end)

            return btn
        end

        -- One axis: a 10px label over a 24px strip of
        -- [arrow][flat value box][arrow]. Returns the EditBox.
        local COL_GAP = 8
        local COL_W = math.floor((INNER_W - COL_GAP) / 2)
        local STRIP_H = 24
        local function CreateAxisStrip(x, y, axisLabel, negDir, posDir, onNeg, onPos)
            local lbl = RC:CreateFontString(panel, "OVERLAY", nil, 10)
            lbl:SetPoint("TOPLEFT", panel, "TOPLEFT", x, y)
            lbl:SetText(axisLabel)
            lbl:SetTextColor(labelTxt.r, labelTxt.g, labelTxt.b, 1)

            local sy = y - 13
            local negBtn = CreateArrowButton(panel, negDir, STRIP_H)
            negBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", x, sy)
            negBtn:SetScript("OnClick", onNeg)

            local box = CreateFrame("Frame", nil, panel)
            box:SetSize(COL_W - 2 * STRIP_H - 4, STRIP_H)
            box:SetPoint("LEFT", negBtn, "RIGHT", 2, 0)
            box.bg = FlatFill(box, GetColor("inputBackground"))
            box.border = RC.UI:CreateSimpleBorder(box)
            RC.UI:UpdateBorderColor(box.border, GetColor("borderBlack"))

            local input = CreateFrame("EditBox", nil, box)
            input:SetPoint("TOPLEFT", box, "TOPLEFT", 4, 0)
            input:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -4, 0)
            input:SetAutoFocus(false)
            input:SetNumeric(false)
            input:SetMaxLetters(7)
            input:SetJustifyH("CENTER")
            if RC.ApplyCustomFont then RC:ApplyCustomFont(input, 11) end
            local whiteText = GetColor("whiteText")
            input:SetTextColor(whiteText.r, whiteText.g, whiteText.b, 1)
            input:SetText("0")
            input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
            -- Enter puts the typed numbers on the frame, as Apply does.
            input:SetScript("OnEnterPressed", function(self)
                self:ClearFocus()
                UM:ApplyCoordinates()
            end)
            -- Focus lights the box gold; it is the only affordance a flat
            -- box has for "you are typing here".
            input:SetScript("OnEditFocusGained", function()
                RC.UI:UpdateBorderColor(box.border, RC:GetColor("ui", "borderHover"))
            end)
            input:SetScript("OnEditFocusLost", function()
                RC.UI:UpdateBorderColor(box.border, GetColor("borderBlack"))
            end)

            local posBtn = CreateArrowButton(panel, posDir, STRIP_H)
            posBtn:SetPoint("LEFT", box, "RIGHT", 2, 0)
            posBtn:SetScript("OnClick", onPos)

            return input
        end

        panel.xInput = CreateAxisStrip(PANEL_PAD, yPos, RCL["X"], "left", "right",
            function() UM:NudgePosition(-1, 0) end,
            function() UM:NudgePosition(1, 0) end)
        panel.yInput = CreateAxisStrip(PANEL_PAD + COL_W + COL_GAP, yPos, RCL["Y"], "down", "up",
            function() UM:NudgePosition(0, -1) end,
            function() UM:NudgePosition(0, 1) end)
        yPos = yPos - 13 - STRIP_H - 8

        -- Apply / Reset: the typed numbers on the picked frame, or its
        -- default spot.
        local HALF_W = math.floor((INNER_W - BTN_GAP) / 2)
        local applyBtn = RC.UI:CreateStyledButton(panel, RCL["Apply"], HALF_W, BTN_H)
        applyBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)
        applyBtn:SetScript("OnClick", function()
            UM:ApplyCoordinates()
        end)

        local resetBtn = RC.UI:CreateStyledButton(panel, RCL["Reset"], INNER_W - HALF_W - BTN_GAP, BTN_H)
        resetBtn:SetPoint("LEFT", applyBtn, "RIGHT", BTN_GAP, 0)
        resetBtn:SetScript("OnClick", function()
            if UM.selectedFrame then
                local key = UM.selectedFrame
                UM:Change(key, function() UM:ResetFramePosition(key) end)
                UM:UpdateCoordinateInputs(key)
                UM:PlaceActions()
            end
        end)
        yPos = yPos - BTN_H - 10

        Divider(yPos)
        yPos = yPos - 1 - 10

        -- A slider row: 60px label at the left, the slider filling the
        -- middle, its value text at the right. The value/edit containers
        -- are only re-anchored when the helper keeps them as separate
        -- frames; otherwise the helper's own placement stands.
        local SLIDER_ROW_H = 30
        local SLIDER_LABEL_W = 60
        local SLIDER_VALUE_W = 44
        local function LayoutSliderRow(y, labelText, slider)
            local row = CreateFrame("Frame", nil, panel)
            row:SetSize(INNER_W, SLIDER_ROW_H)
            row:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, y)

            local lbl = RC:CreateFontString(row, "OVERLAY", nil, 10)
            lbl:SetPoint("LEFT", row, "LEFT", 0, 0)
            lbl:SetWidth(SLIDER_LABEL_W)
            lbl:SetText(labelText)
            lbl:SetTextColor(labelTxt.r, labelTxt.g, labelTxt.b, 1)

            local host = slider.parentFrame
            if host then
                host:SetSize(INNER_W - SLIDER_LABEL_W - SLIDER_VALUE_W, SLIDER_ROW_H)
            end
            slider:SetPoint("LEFT", row, "LEFT", SLIDER_LABEL_W, 0)

            local function ParkRight(f)
                if f and f ~= host and f ~= slider then
                    f:ClearAllPoints()
                    f:SetSize(SLIDER_VALUE_W, 20)
                    f:SetPoint("RIGHT", row, "RIGHT", 0, 0)
                end
            end
            ParkRight(slider.Text and slider.Text:GetParent())
            ParkRight(slider.editBox and slider.editBox:GetParent())
            return row
        end

        local gridCheckbox = RC.UI:CreateCheckbox(panel, RCL["Show alignment grid"], UM.showGrid)
        gridCheckbox.parentFrame:SetSize(INNER_W, 14)
        gridCheckbox.parentFrame:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)

        gridCheckbox:SetScript("OnClick", function(self)
            UM:SetGridShown(self:GetChecked() and true or false)
        end)

        panel.gridCheckbox = gridCheckbox
        yPos = yPos - 14 - 8

        local gridSizeSlider = RC.UI:CreateSlider(panel, 10, 100, UM.gridSize, 5)
        gridSizeSlider.Text:SetText(UM.gridSize .. RCL["px"])
        gridSizeSlider:SetScript("OnValueChanged", function(slider, value)
            value = math.floor(value)
            UM.gridSize = value
            slider.Text:SetText(value .. RCL["px"])
            if UM.isMoving and UM.showGrid then
                -- Re-lays out the one pooled grid frame at the new size;
                -- the frame and its line textures are reused, not recreated.
                UM:ShowGrid()
            end
        end)
        LayoutSliderRow(yPos, RCL["Grid"], gridSizeSlider)
        yPos = yPos - SLIDER_ROW_H - 6

        local snapCheckbox = RC.UI:CreateCheckbox(panel, RCL["Snap to grid while dragging"], UM.snapEnabled)
        snapCheckbox.parentFrame:SetSize(INNER_W, 14)
        snapCheckbox.parentFrame:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)

        snapCheckbox:SetScript("OnClick", function(self)
            UM:SetSnap(self:GetChecked() and true or false)
        end)

        panel.snapCheckbox = snapCheckbox
        yPos = yPos - 14 - 8

        local snapSizeSlider = RC.UI:CreateSlider(panel, 2, 50, UM.snapSize, 1)
        snapSizeSlider.Text:SetText(UM.snapSize .. RCL["px"])
        snapSizeSlider:SetScript("OnValueChanged", function(slider, value)
            value = math.floor(value)
            if value < 1 then value = 1 end
            UM.snapSize = value
            slider.Text:SetText(value .. RCL["px"])
        end)
        LayoutSliderRow(yPos, RCL["Snap"], snapSizeSlider)
        yPos = yPos - SLIDER_ROW_H - 6

        -- the pieces' one scale (RC.Screen, above)
        local sizeSlider = RC.UI:CreateSlider(panel, 50, 150, math.floor(Screen.Scale() * 100 + 0.5), 5)
        sizeSlider.Text:SetText(math.floor(Screen.Scale() * 100 + 0.5) .. "%")
        sizeSlider:SetScript("OnValueChanged", function(slider, value)
            value = math.floor(value / 5 + 0.5) * 5
            slider.Text:SetText(value .. "%")
            if math.abs(Screen.Scale() * 100 - value) < 0.5 then return end
            Screen.Set(value / 100)
            -- the handles follow their frames
            if UM.isMoving then
                for _, data in pairs(UM.frames) do
                    if data.anchor and data.anchor:IsShown() then pcall(AttachAnchor, data) end
                end
            end
        end)
        local sizeRow = LayoutSliderRow(yPos, RCL["Size"], sizeSlider)
        Tip(sizeRow, RCL["Size of everything"], RCL["One size for Readycheck's bars, trackers and alerts on your screen. They get smaller or bigger together and keep their places. Each piece's own size settings still apply on top. The stats bar, the route tracker and the windows keep their own."], "ANCHOR_TOP")
        panel.sizeSlider = sizeSlider
        yPos = yPos - SLIDER_ROW_H - 10

        -- Cancel / Save & Exit along the bottom, as on the bar.
        local cancelBtn = RC.UI:CreateStyledButton(panel, RCL["Cancel"], HALF_W, 26)
        cancelBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, yPos)
        cancelBtn:SetScript("OnClick", function()
            UM:CancelMoveMode()
        end)
        Tip(cancelBtn, RCL["Cancel"], RCL["Put back every frame moved since this opened, and leave."], "ANCHOR_TOP")

        -- Save & Exit: the one "positive" fill on the panel - green fill
        -- with a gold ring.
        local saveBtn = RC.UI:CreateStyledButton(panel, RCL["Save & Exit"], INNER_W - HALF_W - BTN_GAP, 26)
        saveBtn:SetPoint("LEFT", cancelBtn, "RIGHT", BTN_GAP, 0)
        saveBtn:SetScript("OnClick", function()
            UM:ExitMoveMode("save & exit")
        end)
        UM.PaintSave(saveBtn)
        Tip(saveBtn, RCL["Save & Exit"], RCL["Keep everything where it is now, lock it and leave. (Escape does the same.)"], "ANCHOR_TOP")
        yPos = yPos - 26 - PANEL_PAD
        panel:SetHeight(-yPos)

        -- the 5.0 popup header (UIF_Dialogs); the panel keeps its own
        -- Move UI colours and buttons
        RC.UI:SkinPopup(panel, { header = header, title = title, close = closeButton, chrome = false, scan = false })
        panel:Hide()
        self.controlPanel = panel
        -- (the list lives in the panel now; the name the rest of the
        -- addon knows it by is kept)
        self.visList = panel

        return panel
    end

    -- Grid and Snap, from the bar's buttons or the panel's ticks: the two
    -- always agree.
    function UM:SetGridShown(on)
        self.showGrid = on and true or false
        if self.showGrid then
            if self.isMoving then self:ShowGrid() end
        else
            self:HideGrid()
        end
        local p = self.controlPanel
        if p and p.gridCheckbox and (p.gridCheckbox:GetChecked() and true or false) ~= self.showGrid then
            p.gridCheckbox:SetChecked(self.showGrid)
        end
        self:RefreshTop()
    end

    function UM:SetSnap(on)
        self.snapEnabled = on and true or false
        local p = self.controlPanel
        if p and p.snapCheckbox and (p.snapCheckbox:GetChecked() and true or false) ~= self.snapEnabled then
            p.snapCheckbox:SetChecked(self.snapEnabled)
        end
        self:RefreshTop()
    end

    -- The green "this keeps your work" look of Save & Exit (bar and panel).
    function UM.PaintSave(saveBtn)
        if RC.UI.SetButtonConfigured then
            RC.UI:SetButtonConfigured(saveBtn, true)
        end
        if saveBtn.bg then
            local saveBtnBg = GetColor("saveButtonBg")
            saveBtn.bg:SetVertexColor(saveBtnBg.r, saveBtnBg.g, saveBtnBg.b, 1)
        end
        -- (hooked, after the button's own hover paint: a tooltip hooked
        -- on before or after stays)
        saveBtn:HookScript("OnEnter", function(self)
            if self.bg then
                local saveBtnHover = GetColor("saveButtonBgHover")
                self.bg:SetVertexColor(saveBtnHover.r, saveBtnHover.g, saveBtnHover.b, 1)
            end
        end)
        saveBtn:HookScript("OnLeave", function(self)
            if self.bg then
                local saveBtnBg = GetColor("saveButtonBg")
                self.bg:SetVertexColor(saveBtnBg.r, saveBtnBg.g, saveBtnBg.b, 1)
            end
        end)
    end

    -- (kept for callers from before the list moved into the panel)
    function UM:InitializeDropdown()
        self:RefreshVisibilityList()
    end

    function UM:SelectFrame(frameKey)
        self.selectedFrame = frameKey
        local data = self.frames[frameKey]
        if not data then return end

        self:UpdateCoordinateInputs(frameKey)

        self:HighlightAnchor(frameKey)
        self:PlaceActions()
        self:RefreshVisibilityList()
    end

    function UM:UpdateCoordinateInputs(frameKey)
        if not self.controlPanel then return end
        local data = self.frames[frameKey]
        if not data or not data.frame then return end
        local point, x, y = Readout(data)
        self.controlPanel.xInput:SetText(FmtCoord(x))
        self.controlPanel.yInput:SetText(FmtCoord(y))
        -- The picked frame's name, and the point its numbers are from.
        if self.controlPanel.pickedName then
            self.controlPanel.pickedName:SetText(data.displayName or frameKey)
        end
        if self.controlPanel.selectedLabel then
            self.controlPanel.selectedLabel:SetText(point)
        end
    end

    -- Refuses (and says why, in debug) while the frame is combat-locked.
    function UM:RefuseLocked(frameKey)
        if not self:IsLocked(frameKey) then return false end
        if RC.DebugPrint then
            RC:DebugPrint("Mover: '" .. tostring(frameKey) .. "' is locked in combat", "uimover")
        end
        return true
    end

    function UM:ApplyCoordinates()
        if not self.selectedFrame or not self.controlPanel then return end
        if self:RefuseLocked(self.selectedFrame) or self:RefusePinned(self.selectedFrame) then
            self:UpdateCoordinateInputs(self.selectedFrame)
            return
        end
        local data = self.frames[self.selectedFrame]
        if not data or not data.frame then return end
        local x = tonumber(self.controlPanel.xInput:GetText()) or 0
        local y = tonumber(self.controlPanel.yInput:GetText()) or 0
        self:Change(self.selectedFrame, function() SetStored(data, x, y) end)
        self:UpdateCoordinateInputs(self.selectedFrame)
        self:PlaceActions()
    end

    -- One arrow press = one UI unit.
    function UM:NudgePosition(deltaX, deltaY)
        if not self.selectedFrame then return end
        if self:RefuseLocked(self.selectedFrame) or self:RefusePinned(self.selectedFrame) then return end
        local data = self.frames[self.selectedFrame]
        if not data or not data.frame then return end
        local _, x, y = Readout(data)
        self:Change(self.selectedFrame, function() SetStored(data, x + deltaX, y + deltaY) end, nil, true)
        self:UpdateCoordinateInputs(self.selectedFrame)
        self:PlaceActions()
    end

    function UM:HighlightAnchor(frameKey)
        local normalBg = GetColor("anchorBackground")
        local normalBorder = GetColor("anchorBorder")
        local selectedBg = GetColor("anchorSelected")
        local selectedBorder = GetColor("anchorSelectedBorder")

        for key, data in pairs(self.frames) do
            if data.anchor then
                if key == frameKey then
                    data.anchor.bg:SetColorTexture(selectedBg.r, selectedBg.g, selectedBg.b, selectedBg.a)
                    if data.anchor.border then
                        data.anchor.border.top:SetColorTexture(selectedBorder.r, selectedBorder.g, selectedBorder.b, selectedBorder.a)
                        data.anchor.border.bottom:SetColorTexture(selectedBorder.r, selectedBorder.g, selectedBorder.b, selectedBorder.a)
                        data.anchor.border.left:SetColorTexture(selectedBorder.r, selectedBorder.g, selectedBorder.b, selectedBorder.a)
                        data.anchor.border.right:SetColorTexture(selectedBorder.r, selectedBorder.g, selectedBorder.b, selectedBorder.a)
                    end
                else
                    data.anchor.bg:SetColorTexture(normalBg.r, normalBg.g, normalBg.b, normalBg.a)
                    if data.anchor.border then
                        data.anchor.border.top:SetColorTexture(normalBorder.r, normalBorder.g, normalBorder.b, normalBorder.a)
                        data.anchor.border.bottom:SetColorTexture(normalBorder.r, normalBorder.g, normalBorder.b, normalBorder.a)
                        data.anchor.border.left:SetColorTexture(normalBorder.r, normalBorder.g, normalBorder.b, normalBorder.a)
                        data.anchor.border.right:SetColorTexture(normalBorder.r, normalBorder.g, normalBorder.b, normalBorder.a)
                    end
                end
                -- a locked handle keeps its red edge whichever is selected
                -- (and a picked-together one its gold edge)
                if (data.anchor._locked or (UM.group and UM.group[key])) and UM.PaintLock then UM.PaintLock(data) end
            end
        end
    end

    -- The blue line is drawn just OUTSIDE the rect it marks, one unit
    -- all round, so it hugs the frame's edge without covering the
    -- frame's own border. The overlay's centre is the frame's centre,
    -- which is all the drop math uses, so the extra unit changes nothing.
    local BOX_PAD = 1

    -- A bar that has hidden its background and border shows nothing but
    -- its buttons; the box follows what is visible.
    local function VisibleBounds(frame)
        if RC.Position and RC.Position.VisibleBounds then return RC.Position.VisibleBounds(frame) end
        local bd = frame.border
        if not (bd and bd.top and not bd.top:IsShown()) then return nil end
        local l, r, t, b
        for _, c in ipairs({ frame:GetChildren() }) do
            if c:IsShown() and c:GetLeft() then
                local cl, cr, ct, cb = c:GetLeft(), c:GetRight(), c:GetTop(), c:GetBottom()
                l = (l and math.min(l, cl)) or cl
                r = (r and math.max(r, cr)) or cr
                t = (t and math.max(t, ct)) or ct
                b = (b and math.min(b, cb)) or cb
            end
        end
        if l and r > l and t > b then return l, r, t, b end
        return nil
    end

    -- Insets are (frame edge - content edge) per side: a rect larger than
    -- its visible content loosens the clamp by the invisible margin, a
    -- dock group whose children reach past the root tightens it. Same
    -- units as the frame's own rect.
    ClampToContent = function(frame, slots)
        local P = RC.Position
        if not (P and P.ClampToContent) then return ClampFrame(frame) end
        if not (slots and frame and frame.GetLeft and frame:GetLeft()) then
            return P.ClampToContent(frame)
        end
        -- Dock group: the content rect is every button in the group.
        local cl, cr, ct, cb = frame:GetLeft(), frame:GetRight(), frame:GetTop(), frame:GetBottom()
        local GM = RC.GearManager
        if GM and GM.buttons then
            for _, s in ipairs(slots) do
                local b = GM.buttons[s]
                if b and b.GetLeft and b:GetLeft() and b:IsShown() then
                    cl = math.min(cl, b:GetLeft())
                    cr = math.max(cr, b:GetRight())
                    ct = math.max(ct, b:GetTop())
                    cb = math.min(cb, b:GetBottom())
                end
            end
        end
        P.ClampToContent(frame, cl, cr, ct, cb)
    end

    local function FitAnchorToFrame(anchor, frame)
        local k = ScaleK(frame)
        local w, h, offX, offY = frame:GetWidth() or 0, frame:GetHeight() or 0, 0, 0
        local l, r, t, b = VisibleBounds(frame)
        if l then
            local cx, cy = frame:GetCenter()
            w, h = r - l, t - b
            offX, offY = (l + r) / 2 - cx, (t + b) / 2 - cy
        end
        anchor:SetSize(w / k + 2 * BOX_PAD, h / k + 2 * BOX_PAD)
        anchor:ClearAllPoints()
        anchor:SetPoint("CENTER", frame, "CENTER", offX / k, offY / k)
        anchor.contentOffX, anchor.contentOffY = offX / k, offY / k
    end

    -- Dock groups: the box is the exact bounding rect of every button in
    -- the group, offset from the root button so the drop math is exact.
    local function FitAnchorToDockGroup(anchor, parentBtn, slots)
        local GM = RC.GearManager
        if not GM or not GM.buttons or not parentBtn or not slots then return false end
        local minL, maxR, maxT, minB
        for _, s in ipairs(slots) do
            local b = GM.buttons[s]
            if b and b.GetLeft and b:GetLeft() and b:IsShown() then
                local l, r, t, bm = b:GetLeft(), b:GetRight(), b:GetTop(), b:GetBottom()
                minL = (minL and math.min(minL, l)) or l
                maxR = (maxR and math.max(maxR, r)) or r
                maxT = (maxT and math.max(maxT, t)) or t
                minB = (minB and math.min(minB, bm)) or bm
            end
        end
        if not (minL and maxR and maxT and minB) then return false end
        local pcx, pcy = parentBtn:GetCenter()
        if not pcx or not pcy then return false end
        local offX = ((minL + maxR) / 2) - pcx
        local offY = ((minB + maxT) / 2) - pcy
        anchor:SetSize((maxR - minL) + 2 * BOX_PAD, (maxT - minB) + 2 * BOX_PAD)
        anchor:ClearAllPoints()
        anchor:SetPoint("CENTER", parentBtn, "CENTER", offX, offY)
        anchor.contentOffX, anchor.contentOffY = offX, offY
        return true
    end

    -- The convention a frame's numbers are in: its pinned point and the
    -- UIParent point they are measured from. RC.Position frames pin their
    -- own point at UIParent's CENTER; a frame registered with opts.point
    -- uses that pair (the spec popup: TOP at TOP); anything else CENTER.
    local function Convention(data)
        local P = RC.Position
        if P and P.IsBound(data.frame) then return data.frame.__rcPos.point, "CENTER" end
        if data.convPoint then return data.convPoint, data.convRel or data.convPoint end
        return "CENTER", "CENTER"
    end

    local FXF = { TOPLEFT = 0, LEFT = 0, BOTTOMLEFT = 0, TOP = 0.5, CENTER = 0.5, BOTTOM = 0.5,
                  TOPRIGHT = 1, RIGHT = 1, BOTTOMRIGHT = 1 }
    local FYF = { TOPLEFT = 1, TOP = 1, TOPRIGHT = 1, LEFT = 0.5, CENTER = 0.5, RIGHT = 0.5,
                  BOTTOMLEFT = 0, BOTTOM = 0, BOTTOMRIGHT = 0 }

    -- Where `point` of a frame whose CENTER sits at screen-centre offsets
    -- (fx, fy) lands, measured from UIParent's `relPoint`; all in the
    -- frame's own units (what its SetPoint, and so its save, wants).
    local function PointFromCenter(frame, point, relPoint, fx, fy)
        local k = ScaleK(frame)
        local w, h = frame:GetWidth() or 0, frame:GetHeight() or 0
        local W, H = UIParent:GetWidth() * k, UIParent:GetHeight() * k
        local x = fx + ((FXF[point] or 0.5) - 0.5) * w - ((FXF[relPoint] or 0.5) - 0.5) * W
        local y = fy + ((FYF[point] or 0.5) - 0.5) * h - ((FYF[relPoint] or 0.5) - 0.5) * H
        return x, y
    end
    UM.PointFromCenter = PointFromCenter

    local function FormatReadout(point, x, y)
        return point .. "  X: " .. FmtCoord(x) .. "  Y: " .. FmtCoord(y)
    end

    -- What the panel shows and what gets saved: the bound point's offsets
    -- for RC.Position frames, the frame's own convention for frames
    -- registered with one, CENTER offsets for everything else.
    Readout = function(data)
        local frame = data.frame
        local P = RC.Position
        if P and P.IsBound(frame) then
            local b = frame.__rcPos
            local st = b.getStore()
            if st and st[b.markKey] and type(st[b.xKey]) == "number" and type(st[b.yKey]) == "number" then
                return b.point, st[b.xKey], st[b.yKey]
            end
            local x, y = P.Capture(frame, b.point)
            return b.point, x or 0, y or 0
        end
        local x, y = FrameCenter(frame)
        if data.convPoint then
            local point, rel = Convention(data)
            local px, py = PointFromCenter(frame, point, rel, x, y)
            return point, px, py
        end
        return "CENTER", x, y
    end
    UM.Readout = Readout

    -- COMBAT. A secure frame - a gear button, or a bar that holds secure
    -- buttons (the client protects the parent too) - cannot be anchored in
    -- combat, so its handle is locked: no drag starts, the panel's arrows,
    -- Apply and Reset leave it alone, and the handle says so. A drop that
    -- lands in combat (the drag began before it) is kept and put down the
    -- moment combat ends.
    -- PLAYER_REGEN_DISABLED fires just before the lockdown starts, so
    -- the flag counts that moment as combat already.
    local function InCombat()
        return (UM._inCombat or InCombatLockdown()) and true or false
    end

    local function FrameProtected(data)
        local f = data.frame
        if f and f.IsProtected and f:IsProtected() then return true end
        if data.groupSlots then
            local GM = RC.GearManager
            for _, s in ipairs(data.groupSlots) do
                local b = GM and GM.buttons and GM.buttons[s]
                if b and b.IsProtected and b:IsProtected() then return true end
            end
        end
        return false
    end

    function UM:IsLocked(frameKey)
        local data = self.frames[frameKey]
        return (data and InCombat() and FrameProtected(data)) and true or false
    end

    -- Small handles carry their name above the box and the numbers under
    -- it, on a dark plate, so neither is squeezed into (or past) the box.
    local function LayoutTexts(anchor)
        local label, pos = anchor.label, anchor.posText
        if not (label and pos) then return end
        local w, h = anchor:GetWidth() or 0, anchor:GetHeight() or 0
        local need = math.max(label:GetStringWidth() or 0, pos:GetStringWidth() or 0) + 8
        local inside = w >= need and h >= 30
        if anchor._textsInside == inside then return end
        anchor._textsInside = inside
        label:ClearAllPoints()
        pos:ClearAllPoints()
        if inside then
            label:SetPoint("CENTER", anchor, "CENTER", 0, 7)
            pos:SetPoint("CENTER", anchor, "CENTER", 0, -8)
        else
            label:SetPoint("BOTTOM", anchor, "TOP", 0, 4)
            pos:SetPoint("TOP", anchor, "BOTTOM", 0, -4)
        end
        if anchor.labelPlate then anchor.labelPlate:SetShown(not inside) end
        if anchor.posPlate then anchor.posPlate:SetShown(not inside) end
    end
    UM.LayoutTexts = LayoutTexts

    -- Border, lock line and level-independent look of one handle: red and
    -- "Locked in combat" while its frame cannot move.
    local function PaintLock(data)
        local anchor = data.anchor
        if not anchor then return end
        local locked = InCombat() and FrameProtected(data)
        anchor._locked = locked or nil
        if anchor.lockText then
            if data._pending then
                anchor.lockText:SetText(RCL["Moves when combat ends"])
            else
                anchor.lockText:SetText(RCL["Locked in combat"])
            end
            anchor.lockText:SetShown((locked or data._pending) and true or false)
        end
        if anchor.border then
            if locked then
                RC.UI:UpdateBorderColor(anchor.border, RC:GetColor("text", "red"))
            elseif UM.group and UM.group[anchor.frameKey] then
                -- (one of several picked together: PICK SEVERAL)
                RC.UI:UpdateBorderColor(anchor.border, RC:GetColor("ui", "accentGold"))
            else
                local key = (UM.selectedFrame == anchor.frameKey) and "anchorSelectedBorder" or "anchorBorder"
                RC.UI:UpdateBorderColor(anchor.border, GetColor(key))
            end
        end
    end
    UM.PaintLock = PaintLock

    -- The overlay is re-anchored to its frame after every move, so the
    -- box and the frame can never disagree.
    AttachAnchor = function(data)
        local anchor = data.anchor
        if not anchor or not data.frame then return end
        if data._pending then return end   -- stays where it was dropped until combat ends
        FitAnchorToFrame(anchor, data.frame)
        if data.groupSlots then
            anchor._groupSlots = data.groupSlots
            FitAnchorToDockGroup(anchor, data.frame, data.groupSlots)
        end
        ClampToContent(data.frame, data.groupSlots)
        if anchor.posText then
            local point, x, y = Readout(data)
            anchor.posText:SetText(FormatReadout(point, x, y))
        end
        LayoutTexts(anchor)
    end

    -- Saves whatever the frame's stored form is; whole units.
    local function Commit(data)
        local frame = data.frame
        local P = RC.Position
        if P and P.IsBound(frame) then
            local x, y = P.Capture(frame, frame.__rcPos.point)
            if x then P.SetFrame(frame, Round(x), Round(y)) end
        elseif data.convPoint then
            local point, rel = Convention(data)
            local fx, fy = FrameCenter(frame)
            local x, y = PointFromCenter(frame, point, rel, fx, fy)
            x, y = Round(x), Round(y)
            frame:ClearAllPoints()
            frame:SetPoint(point, UIParent, rel, x, y)
            if data.saveCallback then data.saveCallback(x, y) end
        else
            local x, y = FrameCenter(frame)
            x, y = Round(x), Round(y)
            frame:ClearAllPoints()
            frame:SetPoint("CENTER", UIParent, "CENTER", x, y)
            if data.saveCallback then data.saveCallback(x, y) end
        end
        AttachAnchor(data)
    end

    -- Puts the frame's CENTER at screen-centre offsets (cx, cy) and saves.
    -- In combat a secure frame keeps the drop for later (see COMBAT).
    MoveCenter = function(data, cx, cy)
        if InCombat() and FrameProtected(data) then
            data._pending = { cx, cy }
            PaintLock(data)
            return
        end
        data.frame:ClearAllPoints()
        data.frame:SetPoint("CENTER", UIParent, "CENTER", cx, cy)
        Commit(data)
    end

    -- Sets the stored coordinates directly (panel inputs, nudge arrows).
    SetStored = function(data, x, y)
        local frame = data.frame
        local P = RC.Position
        if P and P.IsBound(frame) then
            P.SetFrame(frame, x, y)
            AttachAnchor(data)
        elseif data.convPoint then
            local point, rel = Convention(data)
            frame:ClearAllPoints()
            frame:SetPoint(point, UIParent, rel, x, y)
            Commit(data)
        else
            MoveCenter(data, x, y)
        end
    end

    ResetStored = function(data)
        local frame = data.frame
        local P = RC.Position
        if P and P.IsBound(frame) then
            P.ResetFrame(frame)
            AttachAnchor(data)
        elseif data.onReset then
            data.onReset()
            AttachAnchor(data)
        else
            local def = data.defaultPos
            frame:ClearAllPoints()
            frame:SetPoint(def.point or "CENTER", UIParent, def.relPoint or "CENTER", def.x or 0, def.y or 0)
            Commit(data)
        end
    end

    -- ============================================================
    -- A SIZE OF ITS OWN FOR EACH PIECE (2026-11-19)
    -- The picked box has Smaller, its size, Bigger. No new number is
    -- kept: it is the scale the piece already has in its settings -
    --   * framePos.scale ("layer and scale" on its page) for a piece
    --     dressed through RC:ApplyFrameCustom (which notes the settings
    --     table on the frame), unless the feature told it scale = false;
    --   * the feature's own Scale where it has one and says so
    --     (frame._rcSize = { get, set, min, max }: the aura tracker, the
    --     Battle Shout tracker, the gear swap notice).
    -- A piece with neither (the consumable bars: their button size is on
    -- their pages) has no size here. The piece stays where it is: a
    -- SetPoint offset is in the frame's own units, so the saved spot is
    -- rewritten for the new scale (Core_Position's SetScaleKeepingPoint
    -- for a bound frame, its centre kept for the others).
    -- ============================================================
    local SIZE_MIN, SIZE_MAX = 0.5, 2
    -- A piece is dressed (and its settings table noted on it) the first
    -- time its feature draws it; one that has not been on screen yet this
    -- session is found here by its mover key instead: [mover key] = the
    -- name of its settings table in RC.db (the pieces whose "layer and
    -- scale" card has a Scale).
    local SIZE_DB = {
        battleShoutReminder = "battleShoutReminder", fastWeaponReminder = "fastWeaponReminder",
        buffPushoffAlert = "buffPushoffAlert", meshProgress = "meshProgressBar", reminderFrame = "reminderPopup",
    }
    local SIZE_DB_OPTS = { chrome = false }
    local function KeyOf(data)
        for key, d in pairs(UM.frames) do if d == data then return key end end
    end
    -- -> the settings table, and (for a piece not dressed yet) how to dress it
    local function SizeRoot(data)
        local f = data and data.frame
        if not f then return nil end
        local root = f._rcFrameRoot
        if root then
            local o = f._rcFrameOpts
            if type(o) == "table" and (o.scale == false or o.sample) then return nil end
            if type(root) == "function" then root = root() end
            return type(root) == "table" and root or nil
        end
        local name = SIZE_DB[KeyOf(data) or ""]
        local t = name and RC.db and RC.db[name]
        if type(t) ~= "table" then return nil end
        return t, function() return RC.db and RC.db[name] end
    end
    -- -> the piece's scale now, lowest, highest (nil: it has none here)
    function UM:FrameScale(frameKey)
        local data = self.frames[frameKey]
        local f = data and data.frame
        if not f then return nil end
        local own = f._rcSize
        if type(own) == "table" and own.get and own.set then
            local ok, v = pcall(own.get)
            v = ok and tonumber(v) or 1
            return (v and v > 0) and v or 1, tonumber(own.min) or SIZE_MIN, tonumber(own.max) or SIZE_MAX
        end
        local root = SizeRoot(data)
        if not root then return nil end
        local fp = root.framePos
        local v = type(fp) == "table" and tonumber(fp.scale) or nil
        if not v or v <= 0 then
            -- nothing set: the frame as its feature made it
            local d = f._rcFrameDef
            v = (type(d) == "table" and tonumber(d.scale)) or 1
        end
        return v, SIZE_MIN, SIZE_MAX
    end
    local function SizeRaw(data, v)
        local f = data.frame
        local own = f._rcSize
        if type(own) == "table" and own.set then
            own.set(v)
            return
        end
        local root, late = SizeRoot(data)
        if not root then return end
        local P = RC.Position
        local bound = P and P.IsBound(f)
        local cx, cy, k1
        if not bound then
            cx, cy = FrameCenter(f)
            k1 = f:GetScale() or 1
        end
        -- (2026-11-20) a placed piece's saved spot is in the units of its
        -- SAVED scale. A piece its feature put back to another scale while
        -- it was away (the reminder popup goes to 100 % on hide) is at the
        -- saved scale first, or the spot would be rewritten from the wrong one.
        if bound then
            local was = type(root.framePos) == "table" and tonumber(root.framePos.scale) or nil
            if not was or was <= 0 then
                local d = f._rcFrameDef
                was = type(d) == "table" and tonumber(d.scale) or nil
            end
            if was and was > 0 and math.abs((f:GetScale() or 1) - was) > 0.0005 then f:SetScale(was) end
        end
        if type(root.framePos) ~= "table" then root.framePos = {} end
        root.framePos.scale = v
        if bound and P.SetScaleKeepingPoint then P.SetScaleKeepingPoint(f, v) end
        if late then RC:ApplyFrameCustom(f, late, SIZE_DB_OPTS)
        else RC:ApplyFrameCustom(f, f._rcFrameRoot, f._rcFrameOpts) end
        if not bound then
            local k2 = f:GetScale() or 1
            if k2 > 0 and math.abs(k1 - k2) > 0.0005 then
                f:ClearAllPoints()
                f:SetPoint("CENTER", UIParent, "CENTER", cx * k1 / k2, cy * k1 / k2)
                Commit(data)
            end
        end
    end
    -- -> true when the piece has the size asked for (or as near as its range allows)
    function UM:SetFrameScale(frameKey, v)
        local data = self.frames[frameKey]
        local cur, lo, hi = self:FrameScale(frameKey)
        v = tonumber(v)
        if not (cur and v and v == v) then return false end
        if self:IsLocked(frameKey) then
            self:RefuseLocked(frameKey)
            return false
        end
        if v < lo then v = lo elseif v > hi then v = hi end
        v = math.floor(v * 100 + 0.5) / 100
        if math.abs(v - cur) < 0.0005 then return true end
        SizeRaw(data, v)
        AttachAnchor(data)
        if RC.Pixel and RC.Pixel.Resnap then RC.Pixel.Resnap() end
        if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
        if RC.DebugPrint then RC:DebugPrint(tostring(frameKey) .. " size: " .. tostring(v), "uimover") end
        return true
    end
    -- One step smaller (dir -1) or bigger (+1): to the next 5 %, Shift 1 %.
    function UM:StepFrameScale(frameKey, dir)
        local cur = self:FrameScale(frameKey)
        if not cur then return false end
        local step = (IsShiftKeyDown and IsShiftKeyDown()) and 1 or 5
        local pct = cur * 100
        local to
        if dir > 0 then to = math.floor(pct / step + 1.0001) * step
        else to = math.ceil(pct / step - 1.0001) * step end
        self:Change(frameKey, function() self:SetFrameScale(frameKey, to / 100) end)
        self:UpdateCoordinateInputs(frameKey)
        self:PlaceActions()
        return true
    end

    -- ------------------------------------------------------------
    -- EVERY PIECE HAS A SIZE HERE (2026-11-19, Zac: "i want sizing and
    -- stuff in both the addons moveui as well"). A piece whose size is not
    -- a scale is sized by the numbers its settings page has, in their own
    -- unit: a bar's button size, a timer bar's width and height, the
    -- alert's text size, the after-raid window's icon size. Nothing new is
    -- saved: each entry reads and writes the setting the page does, and
    -- calls what the page calls.
    --   UM:FrameSizes(key) -> { { label, tip, unit, get, set, min, max,
    --     step, fine, def }, ... }   (one or two; a scale is the one
    --     entry "%" from UM:FrameScale above)
    -- ------------------------------------------------------------
    local function DbSize(dbKey, field, def, lo, hi, step, unit, label, tip, apply)
        return { label = label, tip = tip, unit = unit, def = def, min = lo, max = hi, step = step, fine = 1,
            get = function()
                local t = RC.db and RC.db[dbKey]
                return (type(t) == "table" and tonumber(t[field])) or def or lo
            end,
            set = function(v)
                local t = RC.db and RC.db[dbKey]
                if type(t) ~= "table" then return end
                t[field] = v
                apply()
            end }
    end
    local function TimerSize(savedKey, def, lo, hi, step, unit, label, tip)
        local function Store()
            local WT = RC.WorldTools
            local st = WT and WT.Store and WT.Store()
            return type(st) == "table" and type(st.timerSettings) == "table" and st.timerSettings or nil
        end
        return { label = label, tip = tip, unit = unit, def = def, min = lo, max = hi, step = step, fine = 1,
            get = function()
                local ts = Store()
                return (ts and tonumber(ts[savedKey])) or def
            end,
            set = function(v)
                local ts = Store()
                if not ts then return end
                ts[savedKey] = v
                local PT = RC.WorldTools and RC.WorldTools.Bars
                if PT then
                    if PT.UpdateAnchorSizes then PT.UpdateAnchorSizes() end
                    if PT.RefreshPreviewLayout then PT:RefreshPreviewLayout() end
                end
            end }
    end
    local BTN_TIP = RCL["The size of this bar's buttons - the same number its settings page has."]
    local SIZE_OWN = {
        consumablesHelper = {
            DbSize("consumablesHelper", "buttonSize", 36, 24, 64, 2, "px", RCL["Buttons"], BTN_TIP,
                function() if RC.UpdateConsumablesButtons then RC:UpdateConsumablesButtons() end end),
            DbSize("consumablesHelper", "buttonsPerRow", 10, 1, 40, 1, nil, RCL["Per row"], RCL["How many buttons a row holds."],
                function() if RC.UpdateConsumablesButtons then RC:UpdateConsumablesButtons() end end),
            DbSize("consumablesHelper", "iconSpacing", 4, 0, 20, 1, "px", RCL["Spacing"], RCL["The space between two buttons."],
                function() if RC.UpdateConsumablesButtons then RC:UpdateConsumablesButtons() end end),
        },
        potionsBar = {
            DbSize("potionsBar", "buttonSize", 36, 24, 64, 2, "px", RCL["Buttons"], BTN_TIP,
                function() if RC.UpdatePotionsButtons then RC:UpdatePotionsButtons() end end),
            DbSize("potionsBar", "buttonsPerRow", 10, 1, 40, 1, nil, RCL["Per row"], RCL["How many buttons a row holds."],
                function() if RC.UpdatePotionsButtons then RC:UpdatePotionsButtons() end end),
            DbSize("potionsBar", "iconSpacing", 4, 0, 20, 1, "px", RCL["Spacing"], RCL["The space between two buttons."],
                function() if RC.UpdatePotionsButtons then RC:UpdatePotionsButtons() end end),
        },
        weaponsBar = {
            DbSize("weaponsBar", "buttonSize", 36, 24, 64, 2, "px", RCL["Buttons"], BTN_TIP,
                function() if RC.UpdateWeaponsButtons then RC:UpdateWeaponsButtons() end end),
            DbSize("weaponsBar", "buttonsPerRow", 4, 1, 12, 1, nil, RCL["Per row"], RCL["How many buttons a row holds."],
                function() if RC.UpdateWeaponsButtons then RC:UpdateWeaponsButtons() end end),
            DbSize("weaponsBar", "iconSpacing", 4, 0, 12, 1, "px", RCL["Spacing"], RCL["The space between two buttons."],
                function() if RC.UpdateWeaponsButtons then RC:UpdateWeaponsButtons() end end),
        },
        trinketBar = {
            DbSize("trinketBar", "buttonSize", 36, 24, 64, 2, "px", RCL["Buttons"], BTN_TIP,
                function() if RC.UpdateTrinketBarButtons then RC:UpdateTrinketBarButtons() end end),
            DbSize("trinketBar", "buttonsPerRow", 4, 1, 12, 1, nil, RCL["Per row"], RCL["How many buttons a row holds."],
                function() if RC.UpdateTrinketBarButtons then RC:UpdateTrinketBarButtons() end end),
            DbSize("trinketBar", "iconSpacing", 4, 0, 12, 1, "px", RCL["Spacing"], RCL["The space between two buttons."],
                function() if RC.UpdateTrinketBarButtons then RC:UpdateTrinketBarButtons() end end),
        },
        wtPullTimersMain = {
            TimerSize("pullTimerMainBarWidth", 224, 150, 500, 10, "px", RCL["Width"], RCL["The main buff drop bars' width."]),
            TimerSize("pullTimerMainBarHeight", 18, 16, 48, 2, "px", RCL["Height"], RCL["The main buff drop bars' height."]),
        },
        wtPullTimersIdle = {
            TimerSize("pullTimerSmallBarWidth", 150, 100, 400, 10, "px", RCL["Width"], RCL["The small buff drop bars' width."]),
            TimerSize("pullTimerSmallBarHeight", 14, 10, 32, 2, "px", RCL["Height"], RCL["The small buff drop bars' height."]),
        },
        wtScreenAlert = { TimerSize("alertFontSize", 18, 10, 40, 1, "pt", RCL["Text"], RCL["The screen alert's text size."]) },
        afterRaidBuffs = { { label = RCL["Icons"], tip = RCL["The size of the buff icons in this window."], unit = "px",
            def = 36, min = 24, max = 64, step = 2, fine = 1,
            get = function()
                local AR = RC.AfterRaidBuffs
                return (AR and AR.IconSize and AR.IconSize()) or 36
            end,
            set = function(v)
                local AR = RC.AfterRaidBuffs
                if AR and AR.SetIconSize then AR.SetIconSize(v) end
            end } },
        mustHaveAlert = { { label = RCL["Icons"], tip = RCL["The size of the missing must-have icons - the same number its settings page has."],
            unit = "px", def = 56, min = 32, max = 128, step = 4, fine = 1,
            get = function()
                local ESS = RC.Essentials
                local e = ESS and ESS.Settings and ESS.Settings()
                return (e and tonumber(e.iconSize)) or 56
            end,
            set = function(v)
                local ESS = RC.Essentials
                local e = ESS and ESS.Settings and ESS.Settings()
                if not e then return end
                e.iconSize = v
                if ESS.Refresh then ESS.Refresh() end
            end } },
        routeTracker = { { label = RCL["Size"], tip = RCL["The route tracker's scale - the same number its settings page has."], unit = "%",
            def = 0.85, min = 0.6, max = 1.6, step = 0.05, fine = 0.01,
            get = function()
                local RR = RC.RaidRoute
                local st = RR and RR.GetSettings and RR:GetSettings()
                return (st and tonumber(st.trackerScale)) or (RR and RR.TRACKER_SCALE) or 0.85
            end,
            set = function(v)
                local RR = RC.RaidRoute
                local st = RR and RR.GetSettings and RR:GetSettings()
                if not st then return end
                st.trackerScale = v
                if RR.RefreshTracker then RR:RefreshTracker() end
            end },
            -- (2026-11-20) its width: what dragging its title bar's grip sets
            -- (never set, it is as wide as its lines need and this shows that)
            { label = RCL["Width"], tip = RCL["The route tracker's width - what dragging the grip on its title bar sets."], unit = "px",
            min = 180, max = 480, step = 10, fine = 1,
            get = function()
                local RR = RC.RaidRoute
                local st = RR and RR.GetSettings and RR:GetSettings()
                local w = st and tonumber(st.trackerW)
                if w and w >= 180 and w <= 480 then return w end
                local f = RR and RR.trackerFrame
                w = f and f.GetWidth and f:GetWidth() or 180
                return math.max(180, math.min(480, math.floor(w + 0.5)))
            end,
            set = function(v)
                local RR = RC.RaidRoute
                local st = RR and RR.GetSettings and RR:GetSettings()
                local f = RR and RR.trackerFrame
                if not st or (f and f._rcDocked) then return end
                st.trackerW = v
                if RR.RefreshTracker then RR:RefreshTracker() end
            end } },
    }
    -- (2026-11-20) THE LAST PIECES WITHOUT A SIZE ON THEIR BOX: the gear set
    -- picker, the spec popup, the consumables checker, and the boss notes'
    -- text. The same settings their own pages and resize corners write.
    local function TableSize(root, field, def, lo, hi, step, unit, label, tip, apply, fine)
        return { label = label, tip = tip, unit = unit, def = def, min = lo, max = hi, step = step, fine = fine or 1,
            get = function()
                local t = root(false)
                return (type(t) == "table" and tonumber(t[field])) or def or lo
            end,
            set = function(v)
                local t = root(true)
                if type(t) ~= "table" then return end
                t[field] = v
                if apply then apply() end
            end }
    end
    do
        local function PromptRoot(make)
            local d = RC.db
            if not d then return nil end
            if type(d.gearSetPrompt) ~= "table" then
                if not make then return nil end
                d.gearSetPrompt = {}
            end
            return d.gearSetPrompt
        end
        local function PromptLive() if RC.RelayoutGearSetPrompt then RC:RelayoutGearSetPrompt() end end
        SIZE_OWN.gearSetPrompt = function()
            local G = RC.GEAR_PROMPT_SIZES
            if type(G) ~= "table" then return nil end
            return {
                TableSize(PromptRoot, "buttonWidth", G.col, G.colMin, G.colMax, 2, "px", RCL["Buttons"],
                    RCL["How wide the picker's set buttons are - what dragging its corner sets."], PromptLive),
                TableSize(PromptRoot, "rowHeight", G.row, G.rowMin, G.rowMax, 1, "px", RCL["Row height"],
                    RCL["How tall one row of the picker is."], PromptLive),
            }
        end
        local function SpecRoot(make)
            local d = RC.db
            if not d then return nil end
            if type(d.specDetection) ~= "table" then
                if not make then return nil end
                d.specDetection = {}
            end
            if type(d.specDetection.look) ~= "table" then
                if not make then return nil end
                d.specDetection.look = {}
            end
            return d.specDetection.look
        end
        local function SpecLive()
            local f = RC.specDisplayFrame
            if not f then return end
            if RC.StyleSpecDisplay then RC:StyleSpecDisplay(f) end
            -- (its icons and height follow at once while it is up)
            if f:IsShown() and RC.FillSpecDisplay and RC.specDetection then
                local specs = RC.specDetection.specs or {}
                local spec = RC.DetectWarriorSpec and RC:DetectWarriorSpec()
                if not (spec and specs[spec]) then spec = "fury" end
                if specs[spec] then
                    local talents = RC.GetDisplayTalents and RC:GetDisplayTalents(spec, 8) or nil
                    RC:FillSpecDisplay(f, specs[spec], spec, talents)
                end
            end
        end
        SIZE_OWN.specPopup = {
            -- (its spot is in its own scaled units, measured from the top
            -- of the screen: rewritten with the scale so the popup stays put)
            { label = RCL["Scale"], tip = RCL["The spec popup's scale - the same number its Look tab has."], unit = "%",
              def = 1, min = 0.5, max = 2, step = 0.05, fine = 0.01,
              get = function()
                  local t = SpecRoot(false)
                  local v = type(t) == "table" and tonumber(t.scale) or 1
                  return (v and v > 0) and v or 1
              end,
              set = function(v)
                  local t = SpecRoot(true)
                  if type(t) ~= "table" or not (v and v > 0) then return end
                  local old = tonumber(t.scale) or 1
                  if old <= 0 then old = 1 end
                  if math.abs(old - v) < 0.0005 then return end
                  t.x, t.y = (tonumber(t.x) or 0) * old / v, (tonumber(t.y) or -150) * old / v
                  t.scale = v
                  SpecLive()
                  local f = RC.specDisplayFrame
                  if f then
                      f:ClearAllPoints()
                      f:SetPoint("TOP", UIParent, "TOP", t.x, t.y)
                  end
              end },
            TableSize(SpecRoot, "width", 320, 220, 600, 5, "px", RCL["Width"], RCL["The spec popup's width."], SpecLive),
            TableSize(SpecRoot, "iconSize", 48, 24, 96, 1, "px", RCL["Icon"], RCL["The spec icon's size."], SpecLive),
            TableSize(SpecRoot, "talentSize", 28, 16, 48, 1, "px", RCL["Talents"], RCL["The talent icons' size."], SpecLive),
        }
        SIZE_OWN.bossNotes = {
            DbSize("bossNotes", "fontSize", 14, 8, 24, 1, "px", RCL["Text"], RCL["The boss note's text size."], function()
                if RC.UpdateBossNotes then RC:UpdateBossNotes() end
            end),
        }
        local function CheckerRoot()
            local d = RC.db
            return d and type(d.consumablesChecker) == "table" and d.consumablesChecker or nil
        end
        local function CheckerLive()
            local c = RC.consumablesChecker
            local f = c and c.frame
            local st = CheckerRoot()
            if not (f and st) then return end
            f:SetSize(tonumber(st.width) or 320, tonumber(st.height) or 480)
            if f.scrollChild and f.scrollFrame then f.scrollChild:SetWidth(f.scrollFrame:GetWidth()) end
            if RC.Position and RC.Position.IsBound and RC.Position.IsBound(f) then RC.Position.RestoreFrame(f) end
        end
        SIZE_OWN.consumablesChecker = {
            TableSize(CheckerRoot, "width", 320, 200, 500, 10, "px", RCL["Width"], RCL["The consumables checker's width - what dragging its corner sets."], CheckerLive),
            TableSize(CheckerRoot, "height", 480, 200, 800, 10, "px", RCL["Height"], RCL["The consumables checker's height."], CheckerLive),
        }
    end
    -- WIDTH, HEIGHT AND THE REST BESIDE A SCALE (2026-11-19, Zac:
    -- "everything needs full sizing width height and scaling"). The
    -- pieces that have a scale name their other sizes here too - the
    -- same settings, ranges and calls their pages use.
    SIZE_OWN.polarityBar = {
        DbSize("polarityMode", "barWidth", 170, 100, 400, 10, "px", RCL["Width"], RCL["The polarity bar's width."],
            function() if RC.polarityMode and RC.polarityMode.barFrame and RC.PolarityApplyBarSettings then RC:PolarityApplyBarSettings() end end),
        DbSize("polarityMode", "barHeight", 22, 14, 40, 1, "px", RCL["Height"], RCL["The polarity bar's height."],
            function() if RC.polarityMode and RC.polarityMode.barFrame and RC.PolarityApplyBarSettings then RC:PolarityApplyBarSettings() end end),
    }
    local function ShoutIcon()
        if RC.UpdateBattleShoutReminderAppearance then RC:UpdateBattleShoutReminderAppearance() end
        if RC.battleShoutReminder and RC.battleShoutReminder.ticker and RC.UpdateBattleShoutReminder then RC:UpdateBattleShoutReminder() end
    end
    SIZE_OWN.battleShoutReminder = {
        DbSize("battleShoutReminder", "iconSize", 40, 20, 80, 1, "px", RCL["Icon"], RCL["The Battle Shout icon's size."], ShoutIcon),
    }
    local function ShoutTracker()
        local f = RC.battleShoutPartyTracker and RC.battleShoutPartyTracker.frame
        if f and RC.StyleBattleShoutTracker then RC:StyleBattleShoutTracker(f) end
        local pt = RC.db and RC.db.battleShoutPartyTracker
        if pt and pt.enabled and RC.UpdateBattleShoutPartyTracker then RC:UpdateBattleShoutPartyTracker() end
    end
    SIZE_OWN.battleShoutPartyTracker = {
        DbSize("battleShoutPartyTracker", "width", 165, 120, 280, 5, "px", RCL["Width"], RCL["The Battle Shout tracker's width."], ShoutTracker),
        DbSize("battleShoutPartyTracker", "rowHeight", 17, 14, 26, 1, "px", RCL["Row height"], RCL["The height of one row of the tracker."], ShoutTracker),
    }
    local function TTKLook()
        local TTK = RC.TTKDisplay
        if TTK and TTK.UpdateTTKDisplayAppearance then TTK:UpdateTTKDisplayAppearance() end
    end
    SIZE_OWN.ttkDisplay = {
        DbSize("ttkDisplay", "width", 120, 100, 300, 5, "px", RCL["Width"], RCL["The time-to-kill frame's width."], TTKLook),
        DbSize("ttkDisplay", "height", 70, 40, 120, 5, "px", RCL["Height"], RCL["The time-to-kill frame's height (it grows by itself when its rows need more)."], TTKLook),
    }
    -- (the two aura trackers: which sizes they have follows their layout)
    local function TrackerSizes(objKey, dbKey)
        return function()
            local t = RC.db and RC.db[dbKey]
            if type(t) ~= "table" then return nil end
            local function Live()
                local tr = RC[objKey]
                if tr and tr.LiveAppearance then tr:LiveAppearance() end
                if tr and tr.Refresh then tr:Refresh() end
            end
            if t.layout == "compact" then
                return {
                    DbSize(dbKey, "compactIconSize", 32, 16, 48, 1, "px", RCL["Icons"], RCL["The tracker's icon size."], Live),
                    DbSize(dbKey, "compactSpacing", 2, 0, 12, 1, "px", RCL["Spacing"], RCL["The space between two icons."], Live),
                }
            end
            return {
                DbSize(dbKey, "iconSize", 16, 10, 32, 1, "px", RCL["Icons"], RCL["The tracker's icon size."], Live),
                DbSize(dbKey, "rowWidth", 180, 120, 320, 5, "px", RCL["Width"], RCL["The width of one row of the tracker."], Live),
                DbSize(dbKey, "spacing", 0, 0, 10, 1, "px", RCL["Spacing"], RCL["The space between two rows."], Live),
            }
        end
    end
    SIZE_OWN.raidBuffTracker = TrackerSizes("raidBuffTracker", "raidBuffTracker")
    SIZE_OWN.bossDebuffTracker = TrackerSizes("bossDebuffTracker", "bossDebuffTracker")
    -- (the trinket button: nothing saved = the feature's own default size)
    SIZE_OWN.trinketToggle = function()
        local D = RC.TRINKET_TOGGLE or { width = 75, height = 22 }
        local function Apply()
            if RC.trinketToggleButton and RC.trinketToggleButton.UpdateButtonState then RC.trinketToggleButton.UpdateButtonState() end
        end
        return {
            DbSize("trinketSwap", "buttonWidth", D.width, 50, 200, 5, "px", RCL["Width"], RCL["The trinket button's width."], Apply),
            DbSize("trinketSwap", "buttonHeight", D.height, 14, 48, 1, "px", RCL["Height"], RCL["The trinket button's height."], Apply),
        }
    end

    -- (2026-11-19 22:10, the rest of the pieces that had a scale only)
    -- a size kept straight in RC.db (not in a feature's own table)
    local function TopSize(field, def, lo, hi, step, unit, label, tip, apply)
        return { label = label, tip = tip, unit = unit, def = def, min = lo, max = hi, step = step, fine = 1,
            get = function() return (RC.db and tonumber(RC.db[field])) or def end,
            set = function(v)
                if not RC.db then return end
                RC.db[field] = v
                if apply then apply() end
            end }
    end
    SIZE_OWN.statsBar = {
        TopSize("statsBarHeight", 20, 14, 40, 1, "px", RCL["Height"], RCL["The stats bar's height."], function()
            local CS = RC.CharacterStats
            if CS and CS.barFrame and CS.RefreshStatsBar then CS:RefreshStatsBar() end
        end),
    }
    SIZE_OWN.buffPushoffAlert = {
        DbSize("buffPushoffAlert", "iconSize", 32, 16, 64, 2, "px", RCL["Icon"], RCL["The buff push-off alert's icon size."], function()
            local CS = RC.CharacterStats
            if CS and CS.UpdateBuffPushoffAlertAppearance then CS:UpdateBuffPushoffAlertAppearance() end
        end),
    }
    SIZE_OWN.reminderFrame = {
        TopSize("iconSize", 80, 16, 256, 4, "px", RCL["Icons"], RCL["The reminder popup's icon size."], function()
            if RC.RefreshReminderPopupLook then RC:RefreshReminderPopupLook() end
        end),
        TopSize("iconSpacing", 5, 0, 100, 1, "px", RCL["Spacing"], RCL["The space between two reminder icons."], function()
            if RC.RefreshReminderPopupLook then RC:RefreshReminderPopupLook() end
        end),
    }
    SIZE_OWN.fastWeaponReminder = {
        DbSize("fastWeaponReminder", "iconSize", 48, 24, 96, 2, "px", RCL["Box"], RCL["The weapon reminder's box size."], function()
            if RC.UpdateEquipmentReminderIconSize then RC:UpdateEquipmentReminderIconSize() end
        end),
    }
    SIZE_OWN.meshProgress = function()
        local m = RC.db and RC.db.meshProgressBar
        if type(m) ~= "table" then return nil end
        return { { label = RCL["Width"], tip = RCL["The sync bar's width."], unit = "px", def = 240, min = 180, max = 420, step = 10, fine = 2,
            get = function()
                local l = RC.db.meshProgressBar and RC.db.meshProgressBar.look
                return (type(l) == "table" and tonumber(l.width)) or 240
            end,
            set = function(v)
                local mm = RC.db.meshProgressBar
                if type(mm) ~= "table" then return end
                if type(mm.look) ~= "table" then mm.look = {} end
                mm.look.width = v
                if RC.ApplyMeshLook then RC.ApplyMeshLook() end
            end } }
    end
    SIZE_OWN.worldBuffMini = function()
        local wb = RC.db and RC.db.worldBuffs
        if type(wb) ~= "table" then return nil end
        local function E(label, tip, field, def, lo, hi)
            return { label = label, tip = tip, unit = "px", def = def, min = lo, max = hi, step = 1, fine = 1,
                get = function()
                    local l = RC.db.worldBuffs and RC.db.worldBuffs.look
                    return (type(l) == "table" and tonumber(l[field])) or def
                end,
                set = function(v)
                    local w = RC.db.worldBuffs
                    if type(w) ~= "table" then return end
                    if type(w.look) ~= "table" then w.look = {} end
                    w.look[field] = v
                    if RC._wbApplyLook then RC._wbApplyLook() end
                end }
        end
        return { E(RCL["Cells"], RCL["The world buffs board's cell size."], "iconSize", 20, 14, 40),
            E(RCL["Row height"], RCL["The height of one row of the board."], "rowHeight", 38, 26, 70) }
    end
    -- (the gear swap notice has its Scale through frame._rcSize: its icons here)
    SIZE_OWN.swapToast = { { label = RCL["Icons"], tip = RCL["The gear swap notice's icon size."], unit = "px",
        def = 18, min = 12, max = 36, step = 1, fine = 1,
        get = function()
            local ST = RC.SwapToast
            local st = ST and ST.Settings and ST:Settings()
            return (st and tonumber(st.iconSize)) or (ST and ST.ICON_SIZE) or 18
        end,
        set = function(v)
            local ST = RC.SwapToast
            local st = ST and ST.Settings and ST:Settings()
            if not st then return end
            st.iconSize = v
            if ST.Refresh then ST:Refresh() end
        end } }

    -- a piece's sizes that are not its scale (a list, or made when asked)
    local function OwnSizes(frameKey)
        local own = SIZE_OWN[frameKey]
        if type(own) == "function" then
            local ok, list = pcall(own)
            own = ok and list or nil
        end
        return (type(own) == "table" and #own > 0) and own or nil
    end
    local SCALE_TIP = RCL["This piece's own size - the Scale on its settings page."]
    function UM:FrameSizes(frameKey)
        local data = self.frames[frameKey]
        if not (data and data.frame) then return nil end
        local list = {}
        local cur, lo, hi = self:FrameScale(frameKey)
        if cur then
            -- (one entry made per ask: it only wraps the two calls above)
            list[1] = { label = RCL["Scale"], tip = SCALE_TIP, unit = "%", def = 1, min = lo, max = hi, step = 0.05, fine = 0.01, scale = true,
                get = function() return (UM:FrameScale(frameKey)) or 1 end,
                set = function(v) UM:SetFrameScale(frameKey, v) end }
        end
        for _, size in ipairs(OwnSizes(frameKey) or {}) do list[#list + 1] = size end
        return (#list > 0) and list or nil
    end
    -- what the strip writes for a value: "105%", "36px", "18pt"
    function UM.SizeText(size, v)
        if size.unit == "%" then return math.floor(v * 100 + 0.5) .. "%" end
        return math.floor(v + 0.5) .. (size.unit or "")
    end
    local function SizeClamp(size, v)
        if v < size.min then v = size.min elseif v > size.max then v = size.max end
        if size.unit == "%" then return math.floor(v * 100 + 0.5) / 100 end
        return math.floor(v + 0.5)
    end
    -- One of a piece's sizes to a value (index: which of its sizes); -> true
    -- when it is set (or already was). A step in the undo stack.
    function UM:SetFrameSize(frameKey, index, v)
        local sizes = self:FrameSizes(frameKey)
        local size = sizes and sizes[index or 1]
        v = tonumber(v)
        if not (size and v and v == v) then return false end
        if self:IsLocked(frameKey) then
            self:RefuseLocked(frameKey)
            return false
        end
        if self:RefusePinned(frameKey) then return false end
        v = SizeClamp(size, v)
        if math.abs(v - size.get()) < 0.0005 then return true end
        local data = self.frames[frameKey]
        self:Change(frameKey, function()
            size.set(v)
            AttachAnchor(data)
        end)
        if not size.scale then
            if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
            if RC.DebugPrint then RC:DebugPrint(tostring(frameKey) .. " " .. tostring(size.label) .. ": " .. tostring(v), "uimover") end
        end
        self:UpdateCoordinateInputs(frameKey)
        self:PlaceActions()
        return true
    end
    -- One step smaller (dir -1) or bigger (+1) on the size's own grid
    -- (Shift: its fine step).
    function UM:StepFrameSize(frameKey, index, dir)
        local sizes = self:FrameSizes(frameKey)
        local size = sizes and sizes[index or 1]
        if not size then return false end
        local step = (IsShiftKeyDown and IsShiftKeyDown()) and (size.fine or size.step) or size.step
        local cur = size.get()
        local n = cur / step
        local to
        if dir > 0 then to = math.floor(n + 1.0001) * step else to = math.ceil(n - 1.0001) * step end
        return self:SetFrameSize(frameKey, index, to)
    end

    -- ============================================================
    -- THE PASS: UNDO AND CANCEL
    -- Where every frame was when move mode opened is kept (UM.entry) and
    -- every change made since is on a stack (UM.undo). Undo (Ctrl+Z) puts
    -- the last one back; Cancel puts back everything. A spot is the
    -- frame's own stored numbers - what Readout shows - so putting one
    -- back goes through the same save a drop does.
    -- ============================================================
    local function Spot(data)
        if not (data and data.frame) then return nil end
        local _, x, y = Readout(data)
        local spot = { x = x or 0, y = y or 0 }
        -- (its size rides along where it has one: A SIZE OF ITS OWN, above)
        local key = KeyOf(data)
        spot.scale = key and UM:FrameScale(key) or nil
        -- (and the sizes that are not a scale: EVERY PIECE HAS A SIZE HERE)
        local own = key and OwnSizes(key)
        if own then
            spot.own = {}
            for i, size in ipairs(own) do spot.own[i] = size.get() or 0 end
        end
        return spot
    end
    local function SameSpot(a, b)
        if not (a and b and math.abs(a.x - b.x) < 0.05 and math.abs(a.y - b.y) < 0.05
            and math.abs((a.scale or 1) - (b.scale or 1)) < 0.0005) then return false end
        if a.own or b.own then
            local ao, bo = a.own or {}, b.own or {}
            for i = 1, math.max(#ao, #bo) do
                if math.abs((ao[i] or 0) - (bo[i] or 0)) >= 0.0005 then return false end
            end
        end
        return true
    end
    local function PutBack(data, spot)
        if not (data and data.frame and spot) then return end
        data._pending = nil
        if spot.scale then
            local key = KeyOf(data)
            local cur = key and UM:FrameScale(key)
            if cur and math.abs(cur - spot.scale) >= 0.0005 then SizeRaw(data, spot.scale) end
        end
        if spot.own then
            local own = OwnSizes(KeyOf(data) or "")
            for i, size in ipairs(own or {}) do
                local v = spot.own[i]
                if v and math.abs(size.get() - v) >= 0.0005 then size.set(v) end
            end
        end
        SetStored(data, spot.x, spot.y)
    end
    UM.Spot = Spot

    -- One change to one frame (a drop, a nudge, typed numbers, a reset):
    -- where the frame was is remembered when it moved. `before` is the
    -- spot taken when a drag began; `nudge` folds a run of arrow presses
    -- on one frame into a single step back.
    function UM:Change(frameKey, fn, before, nudge)
        local data = self.frames[frameKey]
        if not (data and data.frame) then return end
        before = before or Spot(data)
        fn()
        if data._pending or not SameSpot(before, Spot(data)) then
            local last = self.undo[#self.undo]
            if not (nudge and last and last.nudge == frameKey) then
                self.undo[#self.undo + 1] = { { key = frameKey, spot = before }, nudge = nudge and frameKey or nil }
            end
            -- (a new move: what Undo took back cannot be done again over it)
            self.redo = {}
        end
        self:RefreshTop()
    end

    -- Several frames in one step (Reset all): one Undo puts them all back.
    function UM:ChangeMany(fn)
        local before = {}
        for key, data in pairs(self.frames) do
            if data.frame then before[key] = Spot(data) end
        end
        fn()
        local entry = {}
        for key, spot in pairs(before) do
            local data = self.frames[key]
            if data and data.frame and (data._pending or not SameSpot(spot, Spot(data))) then
                entry[#entry + 1] = { key = key, spot = spot }
            end
        end
        if #entry > 0 then
            self.undo[#self.undo + 1] = entry
            self.redo = {}
        end
        self:RefreshTop()
    end

    function UM:CanUndo() return #self.undo > 0 end

    -- Puts back the last move. A secure frame cannot be anchored in a
    -- fight: its move stays on the stack until combat ends (a drop that
    -- was still waiting for combat to end is simply dropped).
    function UM:Undo()
        local n = #self.undo
        if n == 0 then return false end
        local entry = self.undo[n]
        for _, e in ipairs(entry) do
            local d = self.frames[e.key]
            if d and not d._pending and self:IsLocked(e.key) then
                self:RefuseLocked(e.key)
                return false
            end
        end
        self.undo[n] = nil
        -- (where they are now, for Redo)
        local again = {}
        for _, e in ipairs(entry) do
            local d = self.frames[e.key]
            if d and d.frame and not d._pending then again[#again + 1] = { key = e.key, spot = Spot(d) } end
        end
        if #again > 0 then self.redo[#self.redo + 1] = again end
        for _, e in ipairs(entry) do
            local d = self.frames[e.key]
            if d and d.frame then
                if d._pending and self:IsLocked(e.key) then
                    d._pending = nil
                    AttachAnchor(d)
                    UM.PaintLock(d)
                else
                    PutBack(d, e.spot)
                end
            end
        end
        if self.selectedFrame then self:UpdateCoordinateInputs(self.selectedFrame) end
        self:RefreshTop()
        return true
    end

    function UM:CanRedo() return #(self.redo or {}) > 0 end

    -- Does again what the last Undo took back (one step on the Undo list).
    function UM:Redo()
        local n = #(self.redo or {})
        if n == 0 then return false end
        local entry = self.redo[n]
        for _, e in ipairs(entry) do
            if self.frames[e.key] and self:IsLocked(e.key) then
                self:RefuseLocked(e.key)
                return false
            end
        end
        self.redo[n] = nil
        local back = {}
        for _, e in ipairs(entry) do
            local d = self.frames[e.key]
            if d and d.frame then
                back[#back + 1] = { key = e.key, spot = Spot(d) }
                PutBack(d, e.spot)
            end
        end
        if #back > 0 then self.undo[#self.undo + 1] = back end
        if self.selectedFrame then self:UpdateCoordinateInputs(self.selectedFrame) end
        self:RefreshTop()
        return true
    end

    -- How many frames are not where they were when the pass opened.
    function UM:MovedCount()
        local n = 0
        for key, spot in pairs(self.entry) do
            local d = self.frames[key]
            if d and d.frame and (d._pending or not SameSpot(spot, Spot(d))) then n = n + 1 end
        end
        return n
    end

    -- Cancel: every frame moved in this pass goes back to where it was
    -- when the pass opened. A secure one waits for combat to end.
    function UM:RestoreEntry()
        for key, spot in pairs(self.entry) do
            local d = self.frames[key]
            if d and d.frame then
                if d._pending then
                    d._pending = nil
                    AttachAnchor(d)
                end
                if not SameSpot(spot, Spot(d)) then
                    if self:IsLocked(key) then
                        d._restoreAfterCombat = spot
                    else
                        PutBack(d, spot)
                    end
                end
            end
        end
        self.undo = {}
        self.redo = {}
    end

    -- Combat over: put down every drop that waited, repaint the locks.
    function UM:OnCombatEnd()
        for _, data in pairs(self.frames) do
            local p = data._pending
            if p then
                data._pending = nil
                if data.frame then MoveCenter(data, p[1], p[2]) end
            end
            if data._restoreAfterCombat then
                local spot = data._restoreAfterCombat
                data._restoreAfterCombat = nil
                if data.frame then PutBack(data, spot) end
            end
            if data._hideAfterCombat then
                data._hideAfterCombat = nil
                if data.frame and not self.isMoving then data.frame:Hide() end
            end
            PaintLock(data)
        end
        if self.isMoving and self.selectedFrame then self:UpdateCoordinateInputs(self.selectedFrame) end
        if self.isMoving then
            self:RefreshTop()
            self:ApplyKeys()
        end
    end

    function UM:OnCombatStart()
        if not self.isMoving then return end
        for _, data in pairs(self.frames) do PaintLock(data) end
        self:RefreshTop()
    end

    do
        local combatWatch = CreateFrame("Frame")
        combatWatch:RegisterEvent("PLAYER_REGEN_DISABLED")
        combatWatch:RegisterEvent("PLAYER_REGEN_ENABLED")
        combatWatch:SetScript("OnEvent", function(_, event)
            if event == "PLAYER_REGEN_DISABLED" then
                UM._inCombat = true
                UM:ClosingEnd()     -- (boxes still fading away go before the fight begins)
                UM:OnCombatStart()
            else
                UM._inCombat = nil
                UM:OnCombatEnd()
            end
        end)
    end

    function UM:CreateAnchor(frameKey)
        local data = self.frames[frameKey]
        if not data or not data.frame then return nil end

        local frame = data.frame
        local anchorBg = GetColor("anchorBackground")
        local anchorBorder = GetColor("anchorBorder")
        local anchorTxt = GetColor("anchorText")
        local anchorPos = GetColor("anchorPosText")

        local anchor = CreateFrame("Frame", "WR_Anchor_" .. frameKey, UIParent)
        anchor:SetFrameStrata("TOOLTIP")
        anchor:SetFrameLevel(10)

        -- Flat fill + 1px ring; HighlightAnchor swaps both to the
        -- selected pair, so the textures stay colour-swappable.
        anchor.bg = anchor:CreateTexture(nil, "BACKGROUND")
        anchor.bg:SetAllPoints()
        anchor.bg:SetColorTexture(anchorBg.r, anchorBg.g, anchorBg.b, anchorBg.a)

        anchor.border = RC.UI:CreateSimpleBorder(anchor, 1)
        RC.UI:UpdateBorderColor(anchor.border, anchorBorder)

        local label = RC:CreateFontString(anchor, "OVERLAY", nil, 12)
        label:SetPoint("CENTER", anchor, "CENTER", 0, 7)
        label:SetJustifyH("CENTER")
        label:SetText(data.displayName)
        label:SetTextColor(anchorTxt.r, anchorTxt.g, anchorTxt.b, 1)
        anchor.label = label

        local posText = RC:CreateFontString(anchor, "OVERLAY", nil, 10)
        posText:SetPoint("CENTER", anchor, "CENTER", 0, -8)
        posText:SetJustifyH("CENTER")
        posText:SetTextColor(anchorPos.r, anchorPos.g, anchorPos.b, 1)
        anchor.posText = posText

        -- Dark plates behind the name and numbers when a small handle
        -- carries them outside its box (LayoutTexts).
        local plateCol = GetColor("panelBackground")
        local function Plate(fs)
            local t = anchor:CreateTexture(nil, "BORDER")
            t:SetColorTexture(plateCol.r, plateCol.g, plateCol.b, 0.85)
            t:SetPoint("TOPLEFT", fs, "TOPLEFT", -3, 2)
            t:SetPoint("BOTTOMRIGHT", fs, "BOTTOMRIGHT", 3, -2)
            t:Hide()
            return t
        end
        anchor.labelPlate = Plate(label)
        anchor.posPlate = Plate(posText)

        -- "Locked in combat" / "Moves when combat ends", over the box.
        local lockText = RC:CreateFontString(anchor, "OVERLAY", nil, 10)
        lockText:SetPoint("BOTTOM", label, "TOP", 0, 2)
        local red = RC:GetColor("text", "red")
        lockText:SetTextColor(red.r, red.g, red.b, 1)
        lockText:Hide()
        anchor.lockText = lockText

        anchor:SetMovable(true)
        anchor:EnableMouse(true)
        anchor:RegisterForDrag("LeftButton")
        -- The box overhangs the frame by BOX_PAD; let exactly that much
        -- cross the edge so the frame itself can reach it.
        ClampFrame(anchor, BOX_PAD, -BOX_PAD, -BOX_PAD, BOX_PAD)

        anchor.frameKey = frameKey
        anchor.targetFrame = frame
        data.anchor = anchor
        AttachAnchor(data)

        anchor:SetScript("OnMouseDown", function(self, button)
            if button == "LeftButton" then
                -- Ctrl+click: into (or out of) the boxes picked together
                if IsControlKeyDown and IsControlKeyDown() then
                    UM:GroupClick(self.frameKey)
                    return
                end
                -- (one of several picked: the others go along with it; a
                -- plain click on any other box ends the picking)
                local grouped = UM:InGroup(self.frameKey) and UM:GroupCount() > 1
                if not grouped then
                    if UM:GroupCount() > 0 then UM:ClearGroup() end
                    UM:SelectFrame(self.frameKey)
                end
                -- (where the click began: a drag is not half of a double-click)
                local cx, cy = GetCursorPosition()
                self._downX, self._downY = cx, cy
                -- a secure frame cannot move in combat, nor one the
                -- player locked: no drag starts
                if UM:IsLocked(self.frameKey) or UM:IsPinned(self.frameKey) then return end
                self._spotBefore = Spot(UM.frames[self.frameKey])
                if grouped then
                    local gx, gy = FrameCenter(self)
                    self._groupFrom = { gx, gy }
                end
                self:StartMoving()
                self.isDragging = true
            end
        end)

        anchor:SetScript("OnMouseUp", function(self, button)
            if button == "LeftButton" and self.isDragging then
                self:StopMovingOrSizing()
                self.isDragging = false
                local before = self._spotBefore
                self._spotBefore = nil
                local from = self._groupFrom
                self._groupFrom = nil
                if from and UM:InGroup(self.frameKey) then
                    UM:GroupDrop(self.frameKey, self, from)
                else
                    UM:Change(self.frameKey, function() UM:SaveFramePosition(self.frameKey, self) end, before)
                end
                UM:UpdateCoordinateInputs(self.frameKey)
                UM:PlaceActions()
                -- a second click within 0.4 s, without moving: its settings
                local cx, cy = GetCursorPosition()
                local still = self._downX and math.abs(cx - self._downX) < 4 and math.abs(cy - self._downY) < 4
                local now = GetTime()
                if still and self._lastClick and now - self._lastClick <= 0.4 and UM:PageOf(self.frameKey) then
                    self._lastClick = nil
                    GameTooltip:Hide()
                    UM:OpenPageOf(self.frameKey)
                    return
                end
                self._lastClick = still and now or nil
            elseif button == "RightButton" and IsShiftKeyDown() then
                GameTooltip:Hide()
                UM:SetFrameHidden(self.frameKey, true)
            elseif button == "RightButton" then
                if UM:RefusePinned(self.frameKey) then return end
                UM:Change(self.frameKey, function() UM:ResetFramePosition(self.frameKey) end)
                UM:UpdateCoordinateInputs(self.frameKey)
                UM:PlaceActions()
            end
        end)

        -- Live readout while dragging: where the frame will land, in the
        -- same point and numbers its settings show (and the drop saves).
        anchor:SetScript("OnUpdate", function(self)
            if not self.isDragging or not self.posText then return end
            local x, y = FrameCenter(self)
            x, y = x - (self.contentOffX or 0), y - (self.contentOffY or 0)
            if UM.snapEnabled and UM.snapSize and UM.snapSize > 0 then
                local g = UM.snapSize
                local sx, sy = Round(x / g) * g, Round(y / g) * g
                -- An axis resting on the screen edge stays there; the grid
                -- must not pull it back in.
                local ex, ey = UM.EdgeContact(self)
                if ex then sx = x end
                if ey then sy = y end
                if sx ~= x or sy ~= y then
                    self:ClearAllPoints()
                    self:SetPoint("CENTER", UIParent, "CENTER",
                        sx + (self.contentOffX or 0), sy + (self.contentOffY or 0))
                    x, y = sx, sy
                end
            end
            local d = UM.frames[self.frameKey]
            if not (d and d.frame) then return end
            local k = ScaleK(d.frame)
            local point, rel = Convention(d)
            local px, py = PointFromCenter(d.frame, point, rel, x * k, y * k)
            self.posText:SetText(FormatReadout(point, Round(px), Round(py)))
        end)

        anchor:SetScript("OnEnter", function(self)
            local d = UM.frames[self.frameKey]
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            local nameCol = GetColor("anchorText")
            GameTooltip:AddLine((d and d.displayName) or "", nameCol.r, nameCol.g, nameCol.b)
            local tooltipText = GetColor("tooltipText")
            if d and d.frame then
                local point, x, y = Readout(d)
                local posCol = GetColor("anchorPosText")
                GameTooltip:AddLine(FormatReadout(point, x, y), posCol.r, posCol.g, posCol.b)
            end
            if UM:IsLocked(self.frameKey) then
                local red = RC:GetColor("text", "red")
                GameTooltip:AddLine(RCL["Locked in combat: it can be moved again when combat ends."], red.r, red.g, red.b, true)
            end
            if UM:IsPinned(self.frameKey) then
                local gold = RC:GetColor("ui", "accentGold")
                GameTooltip:AddLine(RCL["Locked: it stays where it is until you unlock it (the Unlock button under it)."], gold.r, gold.g, gold.b, true)
            end
            GameTooltip:AddLine(RCL["Left-click: Select & drag"], tooltipText.r, tooltipText.g, tooltipText.b)
            GameTooltip:AddLine(RCL["Ctrl+click: Pick several to line up or move together"], tooltipText.r, tooltipText.g, tooltipText.b)
            GameTooltip:AddLine(RCL["Arrow keys: Nudge the picked box (Shift: 10)"], tooltipText.r, tooltipText.g, tooltipText.b)
            GameTooltip:AddLine(RCL["Right-click: Reset position"], tooltipText.r, tooltipText.g, tooltipText.b)
            GameTooltip:AddLine(RCL["Shift+Right-click: Hide while moving"], tooltipText.r, tooltipText.g, tooltipText.b)
            if UM:PageOf(self.frameKey) then
                GameTooltip:AddLine(RCL["Double-click: Its settings"], tooltipText.r, tooltipText.g, tooltipText.b)
            end
            GameTooltip:Show()
        end)

        anchor:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)

        anchor:Hide()
        return anchor
    end

    -- Drop: the frame's CENTER goes where the overlay's centre is, less
    -- the overlay's content offset.
    function UM:SaveFramePosition(frameKey, anchor)
        local data = self.frames[frameKey]
        if not data or not data.frame then return end
        local cx, cy = FrameCenter(anchor)
        cx, cy = cx - (anchor.contentOffX or 0), cy - (anchor.contentOffY or 0)
        if self.snapEnabled and self.snapSize and self.snapSize > 0 then
            local g = self.snapSize
            local ex, ey = UM.EdgeContact(anchor)
            if not ex then cx = Round(cx / g) * g end
            if not ey then cy = Round(cy / g) * g end
        end
        local k = ScaleK(data.frame)
        MoveCenter(data, cx * k, cy * k)
    end

    function UM:ResetFramePosition(frameKey)
        local data = self.frames[frameKey]
        if not data or not data.frame then return end
        if self:RefuseLocked(frameKey) or self:RefusePinned(frameKey) then return end
        data._pending = nil
        ResetStored(data)
    end

    -- SETUP2: a registered frame put at a screen spot by code (the setup's
    -- layout presets): cx, cy are CENTER offsets from the screen's centre
    -- in UIParent units, saved the way a drop saves them. In combat a
    -- protected frame waits for the fight to end, as a drop does.
    function UM:PlaceFrame(frameKey, cx, cy)
        local data = self.frames[frameKey]
        if not data or not data.frame then return false end
        local k = ScaleK(data.frame)
        MoveCenter(data, (tonumber(cx) or 0) * k, (tonumber(cy) or 0) * k)
        return true
    end

    -- One persistent WR_MoverGrid frame for the addon session. Line
    -- textures are pooled in grid.lines and re-laid out when the grid
    -- size changes - recreating the frame per size change orphaned it
    -- (frames are never GC'd by the client).
    local function LayoutGrid(grid)
        local gridLine = GetColor("gridLine")
        local gridCenter = GetColor("gridCenter")

        local screenWidth = UIParent:GetWidth()
        local screenHeight = UIParent:GetHeight()
        local gridSize = UM.gridSize

        grid.lines = grid.lines or {}
        local used = 0
        local function AcquireLine()
            used = used + 1
            local line = grid.lines[used]
            if not line then
                line = grid:CreateTexture(nil, "BACKGROUND")
                line:SetTexture(FLAT)
                grid.lines[used] = line
            end
            line:SetVertexColor(gridLine.r, gridLine.g, gridLine.b, gridLine.a)
            line:ClearAllPoints()
            line:Show()
            return line
        end

        for x = gridSize, screenWidth, gridSize do
            local line = AcquireLine()
            line:SetSize(1, screenHeight)
            line:SetPoint("TOPLEFT", grid, "TOPLEFT", x, 0)
        end

        for y = gridSize, screenHeight, gridSize do
            local line = AcquireLine()
            line:SetSize(screenWidth, 1)
            line:SetPoint("TOPLEFT", grid, "TOPLEFT", 0, -y)
        end

        for i = used + 1, #grid.lines do
            grid.lines[i]:Hide()
        end

        -- Centre lines: same 1px hairline, just the brighter colour, so
        -- the middle of the screen is findable at a glance.
        if not grid.centerV then
            grid.centerV = grid:CreateTexture(nil, "ARTWORK")
            grid.centerV:SetTexture(FLAT)
            grid.centerH = grid:CreateTexture(nil, "ARTWORK")
            grid.centerH:SetTexture(FLAT)
        end
        grid.centerV:SetVertexColor(gridCenter.r, gridCenter.g, gridCenter.b, gridCenter.a)
        grid.centerV:SetSize(1, screenHeight)
        grid.centerV:ClearAllPoints()
        grid.centerV:SetPoint("CENTER", grid, "CENTER", 0, 0)

        grid.centerH:SetVertexColor(gridCenter.r, gridCenter.g, gridCenter.b, gridCenter.a)
        grid.centerH:SetSize(screenWidth, 1)
        grid.centerH:ClearAllPoints()
        grid.centerH:SetPoint("CENTER", grid, "CENTER", 0, 0)

        grid._layoutSize = gridSize
    end

    function UM:ShowGrid()
        if not self.grid then
            local grid = CreateFrame("Frame", "WR_MoverGrid", UIParent)
            grid:SetAllPoints(UIParent)
            grid:SetFrameStrata("BACKGROUND")
            grid:SetFrameLevel(0)
            self.grid = grid
        end
        if self.grid._layoutSize ~= self.gridSize then
            LayoutGrid(self.grid)
        end
        -- (the grid comes up over a moment, once per showing; a grid just
        -- made is shown already and has not come up yet)
        if self._gridUp and self.grid:IsShown() then return end
        self._gridUp = true
        RC.UI:PopIn(self.grid, self._gridIn or 0.2, true)
    end

    function UM:HideGrid()
        self._gridUp = nil
        if self.grid then
            self.grid:Hide()
        end
    end

    -- ============================================================
    -- SHOW / HIDE WHILE MOVING
    -- A frame unticked in the list (or Shift+Right-clicked on its box) is
    -- out of the way for as long as the mover is open: its box goes and
    -- the frame itself is faded to nothing, so the rest is easy to reach.
    -- Leaving the mover (Save & lock, Escape) fades everything back in. The ticks are kept for the
    -- session, so the next pass starts with the same frames out of the
    -- way; a /reload shows everything again. Nothing is saved.
    -- Faded (alpha), not hidden: owners show and hide these frames
    -- themselves and the previews swallow Hide() while moving. Some
    -- owners also set their own alpha, so a light ticker puts the fade
    -- back while anything is hidden.
    -- ============================================================
    UM.hiddenKeys = UM.hiddenKeys or {}
    local faded = {}      -- [frame] = the alpha it had before the fade

    -- The frame, and for a dock group every button in it.
    local function ContentFrames(data)
        local list = {}
        if data.frame then list[1] = data.frame end
        if data.groupSlots then
            local GM = RC.GearManager
            for _, s in ipairs(data.groupSlots) do
                local b = GM and GM.buttons and GM.buttons[s]
                if b and b ~= data.frame then list[#list + 1] = b end
            end
        end
        return list
    end

    local function Fade(frame)
        if not (frame and frame.SetAlpha and frame.GetAlpha) then return end
        if faded[frame] == nil then faded[frame] = frame:GetAlpha() or 1 end
        frame:SetAlpha(0)
    end

    local function Unfade(frame)
        local a = faded[frame]
        if a == nil then return end
        faded[frame] = nil
        frame:SetAlpha(a)
    end

    local function StopKeeper()
        if UM._keepTicker then
            UM._keepTicker:Cancel()
            UM._keepTicker = nil
        end
    end

    local function KeepTick()
        if not UM.isMoving or next(faded) == nil then
            StopKeeper()
            return
        end
        for frame in pairs(faded) do
            if frame:GetAlpha() ~= 0 then frame:SetAlpha(0) end
        end
    end

    local function StartKeeper()
        if UM._keepTicker or next(faded) == nil then return end
        UM._keepTicker = RC.Profiler:TrackTicker("UIMover:KeepHidden", 0.25, KeepTick)
    end

    -- Puts one frame in the state its tick asks for. Only while moving.
    function UM:ApplyHidden(frameKey)
        local data = self.frames[frameKey]
        if not (data and self.isMoving) then return end
        if self.hiddenKeys[frameKey] then
            if data.anchor then data.anchor:Hide() end
            for _, f in ipairs(ContentFrames(data)) do Fade(f) end
            StartKeeper()
        else
            for _, f in ipairs(ContentFrames(data)) do Unfade(f) end
            if data.anchor and data.frame then
                AttachAnchor(data)
                -- (a box the top bar's filter has put away stays away)
                data.anchor:SetShown(self:FilterMatches(frameKey))
            end
        end
    end

    function UM:SetFrameHidden(frameKey, hide)
        self.hiddenKeys[frameKey] = hide and true or nil
        self:ApplyHidden(frameKey)
        self:RefreshVisibilityList()
    end

    -- Every faded frame back to the alpha it had. The ticks stay.
    function UM:RestoreHidden()
        StopKeeper()
        local list = {}
        for frame in pairs(faded) do list[#list + 1] = frame end
        for _, frame in ipairs(list) do Unfade(frame) end
    end

    -- THE LIST lives in the Frames panel: a row per frame - a tick (shown
    -- while moving) and its name (click: pick it). The box the top bar's
    -- "Find a frame..." filters is the same list.
    function UM:FilterMatches(frameKey)
        local t = self.filterText
        if not t or t == "" then return true end
        local data = self.frames[frameKey]
        local name = data and (data.displayName or frameKey) or frameKey
        return tostring(name):lower():find(t, 1, true) ~= nil
    end

    -- The top bar's box: for the moment, only the boxes whose name holds
    -- what was typed (the frames themselves stay as they are).
    function UM:SetFilter(text)
        self.filterText = tostring(text or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
        if not self.isMoving then return end
        for key, data in pairs(self.frames) do
            if data.anchor and data.frame and not self.hiddenKeys[key] then
                data.anchor:SetShown(self:FilterMatches(key))
            end
        end
        self:RefreshVisibilityList()
        self:PlaceActions()
        self:RefreshTop()
    end

    function UM:CreateVisibilityList()
        return self:CreateControlPanel()
    end

    function UM:RefreshVisibilityList()
        local w = self.controlPanel
        if not (w and w:IsShown()) then return end
        local items = {}
        for key, data in pairs(self.frames) do
            if data.frame and self:FilterMatches(key) then
                items[#items + 1] = { key = key, text = data.displayName or key }
            end
        end
        table.sort(items, function(a, b) return a.text < b.text end)
        local normal = GetColor("checkboxLabel")
        local picked = GetColor("anchorPosText")
        for i, it in ipairs(items) do
            local cb = w.rows[i]
            if not cb then
                cb = RC.UI:CreateCheckbox(w.content, "", true)
                cb.parentFrame:SetSize(w.content:GetWidth(), VIS_ROW)
                cb:SetScript("OnClick", function(self)
                    if self.frameKey then
                        UM:SetFrameHidden(self.frameKey, not self:GetChecked())
                        UM:PlaceActions()
                    end
                end)
                -- the name is the way to pick the frame
                local pick = CreateFrame("Button", nil, cb.parentFrame)
                pick:SetPoint("TOPLEFT", cb.parentFrame, "TOPLEFT", (cb:GetWidth() or 14) + 4, 0)
                pick:SetPoint("BOTTOMRIGHT", cb.parentFrame, "BOTTOMRIGHT", 0, 0)
                pick:SetScript("OnClick", function()
                    if cb.frameKey then UM:SelectFrame(cb.frameKey) end
                end)
                -- (the name lights under the mouse; no fill of its own)
                RC.UI:AttachHover(pick, normal, GetColor("whiteText"),
                    { text = cb.Text, normTextColor = normal, hoverTextColor = GetColor("whiteText") })
                cb.pick = pick
                w.rows[i] = cb
            end
            cb.frameKey = it.key
            cb.Text:SetText(it.text)
            local c = (it.key == self.selectedFrame) and picked or normal
            cb.Text:SetTextColor(c.r, c.g, c.b, 1)
            cb.pick._hoverNormText = c
            cb:SetChecked(not self.hiddenKeys[it.key])
            cb.parentFrame:ClearAllPoints()
            cb.parentFrame:SetPoint("TOPLEFT", w.content, "TOPLEFT", 0, -(i - 1) * VIS_ROW)
            cb.parentFrame:Show()
        end
        for i = #items + 1, #w.rows do
            w.rows[i].frameKey = nil
            w.rows[i].parentFrame:Hide()
        end
        local contentH = math.max(1, #items * VIS_ROW)
        w.content:SetHeight(contentH)
        w.scrollBar:SyncRange(contentH, w.scroll:GetHeight())
    end

    -- The Frames panel, opened and closed (the bar's Frames button).
    function UM:ToggleVisibilityList()
        local w = self:CreateControlPanel()
        if w:IsShown() then
            w:Hide()
            return
        end
        RC.UI:PopIn(w, 0.15)
        self:RefreshVisibilityList()
        self:RefreshTop()
    end

    -- ============================================================
    -- THE TOP BAR
    -- One strip along the top of the screen, the way into everything move
    -- mode does (the same bar ZacUI's Edit Mode has): what this is, how
    -- many frames are out and how many have moved, a box that finds one
    -- by name, Grid, Snap, the Frames panel, Undo, Cancel, Save & Exit. A
    -- line under it says how to use it.
    -- ============================================================
    local TOP_H, HINT_H = 44, 22
    local FILTER_MIN, FILTER_MAX = 120, 240
    local HINT_TEXT = RCL["Drag a box to move it.     Arrows nudge (Shift: 10).     Ctrl+click: pick several.     Double-click: its settings.     Ctrl+Z / Ctrl+Y: undo / redo.     Escape saves and exits."]
    local HINT_SHORT = RCL["Drag to move.   Arrows nudge.   Ctrl+click: several.   Double-click: settings.   Ctrl+Z / Y.   Escape saves."]

    -- What fits, from what the texts measure. Right to left: Save & Exit,
    -- Cancel, Undo | Frames, Snap, Grid | the search box. Left: the title
    -- and a status line. The search box gets what is left between the
    -- two, between FILTER_MIN and FILTER_MAX. When that is too little the
    -- status line shortens, then goes; then the search box goes. Nothing
    -- is ever laid over anything.
    function UM:LayoutTop()
        local top = self.top
        if not top then return end
        local width = top:GetWidth() or 640
        local x = 12
        local function Put(b, gap)
            b:ClearAllPoints()
            b:SetPoint("RIGHT", top, "RIGHT", -x, 0)
            x = x + (b:GetWidth() or 0) + gap
        end
        Put(top.save, 6) Put(top.cancel, 6) Put(top.redo, 4) Put(top.undo, 16)
        Put(top.list, 6) Put(top.layouts, 6) Put(top.snap, 6) Put(top.grid, 16)
        local left = 14 + 3 + 9 + math.ceil(top.title:GetStringWidth() or 80)
        local st = top._status or { "", "" }
        local tries = { { st[1], true }, { st[2], true }, { "", true }, { st[2], false }, { "", false } }
        for _, t in ipairs(tries) do
            local status, withFilter = t[1], t[2]
            local sw = 0
            if status ~= "" then
                top.count:SetText(status)
                sw = 10 + math.ceil(top.count:GetStringWidth() or (#status * 6))
            end
            local room = width - x - left - sw - 16
            if room >= (withFilter and FILTER_MIN or 0) then
                top.count:SetText(status)
                top.count:SetShown(status ~= "")
                top.filter:SetShown(withFilter)
                if withFilter then
                    top.filter:SetWidth(math.min(FILTER_MAX, room))
                    top.filter:ClearAllPoints()
                    top.filter:SetPoint("RIGHT", top, "RIGHT", -x, 0)
                end
                top._layout = { status = status, filter = withFilter, room = room }
                return
            end
        end
        top.count:SetText("")
        top.count:Hide()
        top.filter:Hide()
        top._layout = { status = "", filter = false, room = 0 }
    end

    function UM:CreateTopBar()
        if self.top then return self.top end
        local top = CreateFrame("Frame", "WR_UIMoverTop", UIParent)
        top:SetFrameStrata("TOOLTIP")
        -- above every handle, as the Frames panel is
        top:SetFrameLevel(2000)
        top:SetHeight(TOP_H)
        local sw = UIParent:GetWidth() or 1024
        top:SetWidth(math.max(640, math.min(1040, sw - 40)))
        top:SetPoint("TOP", UIParent, "TOP", 0, 0)
        top:EnableMouse(true)
        top.bg = FlatFill(top, GetColor("panelBackground"), 0.97)
        top.border = RC.UI:CreateSimpleBorder(top)
        RC.UI:UpdateBorderColor(top.border, GetColor("panelBorder"))
        top:Hide()

        local tick = top:CreateTexture(nil, "ARTWORK")
        tick:SetTexture(FLAT)
        tick:SetSize(3, 20)
        tick:SetPoint("LEFT", top, "LEFT", 14, 0)
        local gold = RC:GetColor("ui", "accentGold")
        tick:SetVertexColor(gold.r, gold.g, gold.b, 1)

        local headerTxt = GetColor("headerText")
        top.title = RC:CreateFontString(top, "OVERLAY", nil, 15)
        top.title:SetPoint("LEFT", tick, "RIGHT", 9, 0)
        top.title:SetText(RCL["Edit Mode"])
        top.title:SetTextColor(headerTxt.r, headerTxt.g, headerTxt.b, 1)
        -- the status line: how many frames, and how many moved in this
        -- pass (LayoutTop shortens or drops it when the bar is narrow)
        local grayTxt = RC:GetColor("text", "gray")
        top.count = RC:CreateFontString(top, "OVERLAY", nil, 10)
        top.count:SetPoint("LEFT", top.title, "RIGHT", 10, -1)
        top.count:SetWordWrap(false)
        top.count:SetTextColor(grayTxt.r, grayTxt.g, grayTxt.b, 1)

        local function Btn(label, w, tip, body, fn)
            local b = RC.UI:CreateStyledButton(top, label, w, 24)
            b:SetScript("OnClick", fn)
            Tip(b, tip, body)
            return b
        end
        top.save = Btn(RCL["Save & Exit"], 96, RCL["Save & Exit"],
            RCL["Keep everything where it is now, lock it and leave. (Escape does the same.)"],
            function() UM:ExitMoveMode("save & exit") end)
        UM.PaintSave(top.save)
        top.cancel = Btn(RCL["Cancel"], 64, RCL["Cancel"],
            RCL["Put back every frame moved since this opened, and leave."],
            function() UM:CancelMoveMode() end)
        top.undo = Btn(RCL["Undo"], 56, RCL["Undo  (Ctrl+Z)"], RCL["Put back the last move."],
            function() UM:Undo() end)
        top.redo = Btn(RCL["Redo"], 56, RCL["Redo  (Ctrl+Y)"], RCL["Do again what Undo took back."],
            function() UM:Redo() end)
        top.list = Btn(RCL["Frames"], 66, RCL["Frames"],
            RCL["The list of everything that can be moved: untick one to hide it while you place the rest, pick one by name, type exact numbers, reset one or all of them, set the grid and snap sizes."],
            function() UM:ToggleVisibilityList() end)
        top.layouts = Btn(RCL["Layouts"], 70, RCL["Layouts"],
            RCL["Keep where everything is now under a name, and put it all back there later in one click."],
            function() UM:ToggleLayoutsPanel() end)
        top.snap = Btn(RCL["Snap"], 52, RCL["Snap to grid"],
            RCL["A dragged frame lands on the snap grid (its size is in the Frames panel). A frame resting on the screen's edge stays there."],
            function() UM:SetSnap(not UM.snapEnabled) end)
        top.grid = Btn(RCL["Grid"], 52, RCL["Grid"], RCL["The alignment grid under everything (its size is in the Frames panel)."],
            function() UM:SetGridShown(not UM.showGrid) end)

        top.filter = RC.UI:CreateSearchBox(top, { width = FILTER_MIN, height = 24, placeholder = RCL["Find a frame..."],
            onChange = function(text) UM:SetFilter(text) end })

        -- HOW TO USE IT, in one line under the bar.
        local hint = CreateFrame("Frame", "WR_UIMoverHint", top)
        hint:SetFrameStrata("TOOLTIP")
        hint:SetFrameLevel(2000)
        hint:SetHeight(HINT_H)
        hint:EnableMouse(false)
        hint.bg = FlatFill(hint, GetColor("panelBackground"), 0.80)
        hint.text = RC:CreateFontString(hint, "OVERLAY", nil, 10)
        hint.text:SetPoint("CENTER", 0, 0)
        hint.text:SetWordWrap(false)
        hint.text:SetTextColor(grayTxt.r, grayTxt.g, grayTxt.b, 1)
        hint.text:SetText(HINT_TEXT)
        hint:SetPoint("TOP", top, "BOTTOM", 0, 0)
        -- as wide as its text, never wider than the bar (a short version
        -- when even that is too much)
        local tw = math.ceil(hint.text:GetStringWidth() or 560) + 28
        if tw > top:GetWidth() then
            hint.text:SetText(HINT_SHORT)
            tw = math.min(top:GetWidth(), math.ceil(hint.text:GetStringWidth() or 400) + 28)
        end
        hint:SetWidth(tw)
        top.hint = hint

        self.top = top
        self:LayoutTop()
        return top
    end

    -- A bar button that is a switch: the green "this is on" look.
    local function SetOn(b, on)
        if RC.UI.SetButtonConfigured then RC.UI:SetButtonConfigured(b, on and true or false) end
    end

    -- The bar's numbers and switches, after anything that changes them.
    function UM:RefreshTop()
        local top = self.top
        if not (top and self.isMoving) then return end
        local live = 0
        for _, data in pairs(self.frames) do
            if data.frame then live = live + 1 end
        end
        local n = self:MovedCount()
        if n > 0 then
            top._status = { n .. (n == 1 and RCL[" frame moved"] or RCL[" frames moved"]), n .. RCL[" moved"] }
        else
            top._status = { live .. (live == 1 and RCL[" frame"] or RCL[" frames"]), "" }
        end
        if RC.UI.SetWidgetEnabled then
            RC.UI:SetWidgetEnabled(top.undo, self:CanUndo())
            RC.UI:SetWidgetEnabled(top.redo, self:CanRedo())
        elseif top.undo.SetEnabled then
            top.undo:SetEnabled(self:CanUndo())
            top.redo:SetEnabled(self:CanRedo())
        end
        SetOn(top.grid, self.showGrid)
        SetOn(top.snap, self.snapEnabled)
        SetOn(top.list, self.controlPanel and self.controlPanel:IsShown())
        SetOn(top.layouts, self.layoutsPanel and self.layoutsPanel:IsShown())
        self:LayoutTop()
    end

    -- ============================================================
    -- THE PICKED BOX'S ACTIONS
    -- Click a box and what can be done with it sits under it (over it
    -- when the box is at the bottom of the screen): Reset, Hide.
    -- ============================================================
    function UM:CreateActions()
        if self.acts then return self.acts end
        local acts = CreateFrame("Frame", "WR_UIMoverActs", UIParent)
        acts:SetFrameStrata("TOOLTIP")
        -- over every handle, under the bar and the panel
        acts:SetFrameLevel(1990)
        acts:SetSize(56 + 4 + 48 + 4 + 60, 20)
        acts:Hide()
        acts.reset = RC.UI:CreateStyledButton(acts, RCL["Reset"], 56, 20)
        -- (top left: the strip grows downward by a row for each size)
        acts.reset:SetPoint("TOPLEFT", acts, "TOPLEFT", 0, 0)
        acts.reset:SetScript("OnClick", function()
            local key = UM.selectedFrame
            if not key then return end
            UM:Change(key, function() UM:ResetFramePosition(key) end)
            UM:UpdateCoordinateInputs(key)
            UM:PlaceActions()
        end)
        Tip(acts.reset, RCL["Reset"], RCL["Back to its default spot. Undo puts it back."])
        acts.hide = RC.UI:CreateStyledButton(acts, RCL["Hide"], 48, 20)
        acts.hide:SetPoint("LEFT", acts.reset, "RIGHT", 4, 0)
        acts.hide:SetScript("OnClick", function()
            local key = UM.selectedFrame
            if not key then return end
            GameTooltip:Hide()
            UM:SetFrameHidden(key, true)
            UM:PlaceActions()
        end)
        Tip(acts.hide, RCL["Hide"], RCL["Out of the way while you place the rest. The Frames button on the top bar brings it back."])
        -- (2026-12-02) Lock / Unlock: LOCK, PICK SEVERAL, LAYOUTS below
        acts.lock = RC.UI:CreateStyledButton(acts, RCL["Lock"], 60, 20)
        acts.lock:SetPoint("LEFT", acts.hide, "RIGHT", 4, 0)
        acts.lock:SetScript("OnClick", function()
            local key = UM.selectedFrame
            if not key then return end
            UM:SetPinned(key, not UM:IsPinned(key))
        end)
        acts.lock:HookScript("OnEnter", function(btn)
            local key = UM.selectedFrame
            local pinned = key and UM:IsPinned(key)
            GameTooltip:SetOwner(btn, "ANCHOR_BOTTOM")
            local w = GetColor("whiteText")
            GameTooltip:SetText(pinned and RCL["Unlock"] or RCL["Lock"], w.r, w.g, w.b)
            local c = GetColor("tooltipText")
            GameTooltip:AddLine(pinned and RCL["It can be dragged, nudged, reset and resized again."]
                or RCL["Keep it where it is: no drag, nudge, reset or size change moves it until you unlock it. Kept for this character."],
                c.r, c.g, c.b, true)
            GameTooltip:Show()
        end)
        acts.lock:HookScript("OnLeave", function() GameTooltip:Hide() end)
        -- its size, where it has one: smaller, what it is now (a click:
        -- back to 100%), bigger
        -- (2026-11-19) THE PIECE'S SIZES, a row each under Reset / Hide:
        -- "-  Width 224px  +". A scale, a width and height, an icon size,
        -- a spacing - whatever the piece has (UM:FrameSizes). Made as
        -- they are needed.
        acts.groups = {}
        acts.rowH, acts.rowW = 22, 22 + 2 + 132 + 2 + 22
        local function SizeAt(i)
            local key = UM.selectedFrame
            local sizes = key and UM:FrameSizes(key)
            return sizes and sizes[i]
        end
        function acts:Group(i)
            local g = self.groups[i]
            if g then return g end
            g = {}
            g.smaller = RC.UI:CreateStyledButton(self, "-", 22, 20)
            g.smaller:SetPoint("TOPLEFT", self, "TOPLEFT", 0, -i * self.rowH)
            g.smaller:SetScript("OnClick", function()
                if UM.selectedFrame then UM:StepFrameSize(UM.selectedFrame, i, -1) end
            end)
            g.size = RC.UI:CreateStyledButton(self, "100%", 132, 20)
            g.size:SetPoint("LEFT", g.smaller, "RIGHT", 2, 0)
            g.size:SetScript("OnClick", function()
                local size = SizeAt(i)
                if size and size.def ~= nil then UM:SetFrameSize(UM.selectedFrame, i, size.def) end
            end)
            g.bigger = RC.UI:CreateStyledButton(self, "+", 22, 20)
            g.bigger:SetPoint("LEFT", g.size, "RIGHT", 2, 0)
            g.bigger:SetScript("OnClick", function()
                if UM.selectedFrame then UM:StepFrameSize(UM.selectedFrame, i, 1) end
            end)
            -- (the tips are written for the picked piece's size)
            local function SizeTip(owner, which)
                owner:HookScript("OnEnter", function(btn)
                    local size = SizeAt(i)
                    if not size then return end
                    local stepText = UM.SizeText(size, size.step)
                    local title, body
                    if which == 0 then
                        title = size.label
                        body = size.tip or ""
                        if size.def ~= nil then body = body .. " " .. string.format(RCL["Click: back to %s."], UM.SizeText(size, size.def)) end
                    else
                        title = which < 0 and RCL["Smaller"] or RCL["Bigger"]
                        body = string.format(which < 0 and RCL["%s less (hold Shift for a finer step). Undo puts it back."]
                            or RCL["%s more (hold Shift for a finer step). Undo puts it back."], stepText)
                    end
                    -- (the colours Tip above uses)
                    GameTooltip:SetOwner(btn, "ANCHOR_BOTTOM")
                    local w = GetColor("whiteText")
                    GameTooltip:SetText(title, w.r, w.g, w.b)
                    local c = GetColor("tooltipText")
                    GameTooltip:AddLine(body, c.r, c.g, c.b, true)
                    GameTooltip:Show()
                end)
                owner:HookScript("OnLeave", function() GameTooltip:Hide() end)
            end
            SizeTip(g.smaller, -1) SizeTip(g.size, 0) SizeTip(g.bigger, 1)
            self.groups[i] = g
            return g
        end
        -- (the first row under its old names: tests and callers know them)
        local g1 = acts:Group(1)
        acts.smaller, acts.size, acts.bigger = g1.smaller, g1.size, g1.bigger
        acts.baseW = (acts.reset:GetWidth() or 56) + 4 + (acts.hide:GetWidth() or 48) + 4 + (acts.lock:GetWidth() or 60)
        acts:SetWidth(acts.baseW)
        self.acts = acts
        return acts
    end

    function UM:PlaceActions()
        local acts = self.acts
        local data = self.selectedFrame and self.frames[self.selectedFrame]
        local anchor = data and data.anchor
        if not (self.isMoving and anchor and anchor:IsShown()) then
            if acts then acts:Hide() end
            return
        end
        acts = self:CreateActions()
        -- (locked: Unlock, and no Reset or sizes)
        local pinned = self:IsPinned(self.selectedFrame)
        RC.UI:SetButtonText(acts.lock, pinned and RCL["Unlock"] or RCL["Lock"])
        if RC.UI.SetButtonConfigured then RC.UI:SetButtonConfigured(acts.lock, pinned and true or false) end
        if RC.UI.SetWidgetEnabled then RC.UI:SetWidgetEnabled(acts.reset, not pinned) else acts.reset:SetEnabled(not pinned) end
        -- (its size, where it has one)
        do
            local sizes = (not pinned) and self:FrameSizes(self.selectedFrame) or {}
            local n = #sizes
            for i = 1, math.max(n, #acts.groups) do
                local size = sizes[i]
                local g = size and acts:Group(i) or acts.groups[i]
                if g then
                    local has = size ~= nil
                    g.smaller:SetShown(has)
                    g.size:SetShown(has)
                    g.bigger:SetShown(has)
                    if has then
                        local cur = size.get() or 0
                        -- (one size: just its value; several: each says which it is)
                        local text = UM.SizeText(size, cur)
                        if n > 1 then text = tostring(size.label or "") .. " " .. text end
                        RC.UI:SetButtonText(g.size, text)
                        g.smaller:SetEnabled(cur > size.min + 0.0005)
                        g.bigger:SetEnabled(cur < size.max - 0.0005)
                    end
                end
            end
            acts:SetSize(math.max(acts.baseW, n > 0 and acts.rowW or 0), 20 + n * acts.rowH)
        end
        -- (a small box carries its name over it and its numbers under it)
        local out = (anchor._textsInside == false) and 20 or 4
        acts:ClearAllPoints()
        local bottom = anchor.GetBottom and anchor:GetBottom()
        if bottom and bottom < 30 + out then
            acts:SetPoint("BOTTOM", anchor, "TOP", 0, out)
        else
            acts:SetPoint("TOP", anchor, "BOTTOM", 0, -out)
        end
        -- (up for a box it was not on: it fades in; a refill for the same
        -- box leaves it as it is)
        if acts:IsShown() and acts._rcFor == anchor then return end
        acts._rcFor = anchor
        RC.UI:PopIn(acts, 0.12, true)
    end

    -- ============================================================
    -- LOCK, PICK SEVERAL, LAYOUTS (2026-12-02, Zac: "I want this shit so
    -- easy to use and configure". The tools ZacUI's Edit Mode got the
    -- same day, from NaowhForever's HUD editor: ideas only.)
    --  * Lock: a locked box is not dragged, nudged, typed to, reset or
    --    resized until it is unlocked (Undo, Cancel and a layout still put
    --    it back). Kept per character: RC.db.moverTools.locked[frameKey].
    --  * Pick several: Ctrl+click boxes (the one picked before joins
    --    too). A bar under the hint lines them up on the first one picked
    --    (left, center, right, top, middle, bottom), spaces three or more
    --    evenly, locks or unlocks them all. Dragging one takes the others
    --    along; the arrows nudge them all. Each is one Undo step. A
    --    locked one stays where it is.
    --  * Layouts: every frame's spot (and size) kept under a name and put
    --    back in one go, one Undo step: RC.db.moverTools.layouts[name] =
    --    { at = time, spots = { [frameKey] = spot } }. A frame that is not
    --    out now keeps its spot in a layout saved over.
    -- Nothing is kept until something is locked or saved (moverTools is
    -- {} for everyone until then).
    -- ============================================================
    local function Tools(create)
        local db = RC.db
        if type(db) ~= "table" then return nil end
        local t = db.moverTools
        if type(t) ~= "table" then
            if not create then return nil end
            t = {}
            db.moverTools = t
        end
        return t
    end
    local function ToolList(name, create)
        local t = Tools(create)
        if not t then return nil end
        if type(t[name]) ~= "table" then
            if not create then return nil end
            t[name] = {}
        end
        return t[name]
    end
    -- (an emptied list goes, so nothing is kept for nothing)
    local function DropEmpty(name)
        local t = Tools(false)
        if t and type(t[name]) == "table" and next(t[name]) == nil then t[name] = nil end
    end

    -- "|cffrrggbb" for a colour from the colour table
    local function Hex(c)
        local function B(v) return math.max(0, math.min(255, math.floor((v or 1) * 255 + 0.5))) end
        return string.format("|cff%02x%02x%02x", B(c.r), B(c.g), B(c.b))
    end

    function UM:IsPinned(frameKey)
        local l = ToolList("locked", false)
        return (l and frameKey and l[frameKey] == true) and true or false
    end

    -- Refuses (and says why, in debug) while the player has it locked.
    function UM:RefusePinned(frameKey)
        if not self:IsPinned(frameKey) then return false end
        if RC.DebugPrint then
            RC:DebugPrint("Mover: '" .. tostring(frameKey) .. "' is locked by the player", "uimover")
        end
        return true
    end

    -- The box's name: "(Hidden)" when its frame was not up, "(locked)"
    -- when the player locked it.
    function UM:PaintName(data)
        local anchor = data and data.anchor
        if not (anchor and anchor.label) then return end
        local text = data.displayName or ""
        if anchor._hiddenName then text = text .. RCL[" |cff888888(Hidden)|r"] end
        if anchor.frameKey and self:IsPinned(anchor.frameKey) then
            text = text .. " " .. Hex(RC:GetColor("ui", "accentGold")) .. RCL["(locked)"] .. "|r"
        end
        anchor.label:SetText(text)
        anchor._textsInside = nil
        LayoutTexts(anchor)
    end

    function UM:SetPinned(frameKey, on)
        if not (frameKey and self.frames[frameKey]) then return end
        local l = ToolList("locked", on and true or false)
        if l then l[frameKey] = on and true or nil end
        DropEmpty("locked")
        self:PaintName(self.frames[frameKey])
        if self.selectedFrame == frameKey then self:PlaceActions() end
        if self.groupBar and self.groupBar:IsShown() then self:FillGroupBar() end
    end

    -- ------------------------------------------------------------ pick several
    UM.group, UM.groupOrder = {}, {}

    function UM:InGroup(frameKey) return frameKey ~= nil and self.group[frameKey] == true end
    function UM:GroupCount() return #self.groupOrder end

    local function Repaint(frameKey)
        local data = UM.frames[frameKey]
        if data and data.anchor then PaintLock(data) end
    end

    function UM:GroupAdd(frameKey)
        if self.group[frameKey] then return end
        self.group[frameKey] = true
        self.groupOrder[#self.groupOrder + 1] = frameKey
        Repaint(frameKey)
    end

    function UM:GroupRemove(frameKey)
        if not self.group[frameKey] then return end
        self.group[frameKey] = nil
        for i, k in ipairs(self.groupOrder) do
            if k == frameKey then table.remove(self.groupOrder, i) break end
        end
        Repaint(frameKey)
    end

    function UM:ClearGroup()
        local was = self.groupOrder or {}
        self.group, self.groupOrder = {}, {}
        for _, k in ipairs(was) do Repaint(k) end
        if self.groupBar then self.groupBar:Hide() end
    end

    -- Ctrl+click on a box: into the picked set, or out of it again.
    function UM:GroupClick(frameKey)
        local data = self.frames[frameKey]
        if not (data and data.anchor) then return end
        local sel = self.selectedFrame
        local sd = sel and self.frames[sel]
        if #self.groupOrder == 0 and sel and sel ~= frameKey and sd and sd.anchor and sd.anchor:IsShown() then
            self:GroupAdd(sel)
        end
        if self.group[frameKey] then self:GroupRemove(frameKey) else self:GroupAdd(frameKey) end
        if #self.groupOrder <= 1 then
            local only = self.groupOrder[1]
            self:ClearGroup()
            if only then self:SelectFrame(only) end
            return
        end
        -- (several picked: no single box is "the picked one")
        self.selectedFrame = nil
        self:HighlightAnchor(nil)
        self:PlaceActions()
        self:FillGroupBar()
    end

    -- The picked boxes' rects (UI units), first picked first.
    local function GroupRects()
        local out = {}
        for _, key in ipairs(UM.groupOrder) do
            local data = UM.frames[key]
            local a = data and data.anchor
            local l, r, t, b = a and a:GetLeft(), a and a:GetRight(), a and a:GetTop(), a and a:GetBottom()
            if l and r and t and b and a:IsShown() then
                out[#out + 1] = { key = key, l = l, r = r, t = t, b = b }
            end
        end
        return out
    end

    -- One frame moved by (dx, dy) UI units; a locked one stays.
    local function ShiftBy(frameKey, dx, dy)
        local data = UM.frames[frameKey]
        if not (data and data.frame) or UM:IsPinned(frameKey) then return false end
        if math.abs(dx or 0) < 0.01 and math.abs(dy or 0) < 0.01 then return false end
        local k = ScaleK(data.frame)
        local fx, fy
        if data._pending then
            fx, fy = data._pending[1], data._pending[2]
        else
            fx, fy = FrameCenter(data.frame)
        end
        MoveCenter(data, fx + (dx or 0) * k, fy + (dy or 0) * k)
        return true
    end
    UM.ShiftBy = ShiftBy

    function UM:AfterGroupMove()
        for _, key in ipairs(self.groupOrder) do Repaint(key) end
        if self.selectedFrame then self:UpdateCoordinateInputs(self.selectedFrame) end
        self:PlaceActions()
        if self.groupBar and self.groupBar:IsShown() then self:FillGroupBar() end
    end

    -- Each picked box's edge (or middle) on the first one picked. -> how
    -- many moved
    function UM:AlignGroup(how)
        local list = GroupRects()
        if #list < 2 then return 0 end
        local first = list[1]
        local cx, cy = (first.l + first.r) / 2, (first.b + first.t) / 2
        local n = 0
        self:ChangeMany(function()
            for i = 2, #list do
                local it = list[i]
                local dx, dy = 0, 0
                if how == "left" then dx = first.l - it.l
                elseif how == "right" then dx = first.r - it.r
                elseif how == "center" then dx = cx - (it.l + it.r) / 2
                elseif how == "top" then dy = first.t - it.t
                elseif how == "bottom" then dy = first.b - it.b
                else dy = cy - (it.b + it.t) / 2 end
                if ShiftBy(it.key, dx, dy) then n = n + 1 end
            end
        end)
        self:AfterGroupMove()
        return n
    end

    -- The same gap between each; the two outermost stay. -> how many moved
    function UM:SpaceGroup(axis)
        local list = GroupRects()
        if #list < 3 then return 0 end
        local lo = axis == "x" and "l" or "b"
        local hi = axis == "x" and "r" or "t"
        table.sort(list, function(a, b) return (a[lo] + a[hi]) < (b[lo] + b[hi]) end)
        local total = list[#list][hi] - list[1][lo]
        local used = 0
        for _, it in ipairs(list) do used = used + (it[hi] - it[lo]) end
        local gap = (total - used) / (#list - 1)
        local at = list[1][hi] + gap
        local n = 0
        self:ChangeMany(function()
            for i = 2, #list - 1 do
                local it = list[i]
                local d = at - it[lo]
                if axis == "x" then
                    if ShiftBy(it.key, d, 0) then n = n + 1 end
                elseif ShiftBy(it.key, 0, d) then
                    n = n + 1
                end
                at = at + (it[hi] - it[lo]) + gap
            end
        end)
        self:AfterGroupMove()
        return n
    end

    function UM:NudgeGroup(dx, dy)
        self:ChangeMany(function()
            for _, key in ipairs(self.groupOrder) do
                if not self:IsLocked(key) then ShiftBy(key, dx, dy) end
            end
        end)
        self:AfterGroupMove()
    end

    -- One of the picked boxes dropped: it lands as a drop does, the rest
    -- move by as much. One Undo step.
    function UM:GroupDrop(frameKey, anchor, from)
        self:ChangeMany(function()
            self:SaveFramePosition(frameKey, anchor)
            local ax, ay = FrameCenter(anchor)
            local dx, dy = ax - from[1], ay - from[2]
            for _, key in ipairs(self.groupOrder) do
                if key ~= frameKey then ShiftBy(key, dx, dy) end
            end
        end)
        self:AfterGroupMove()
    end

    function UM:AllPinned()
        if #self.groupOrder == 0 then return false end
        for _, key in ipairs(self.groupOrder) do
            if not self:IsPinned(key) then return false end
        end
        return true
    end

    function UM:PinGroup(on)
        for _, key in ipairs(self.groupOrder) do
            local l = ToolList("locked", on and true or false)
            if l then l[key] = on and true or nil end
            self:PaintName(self.frames[key])
        end
        DropEmpty("locked")
        self:FillGroupBar()
    end

    -- The bar under the hint while several are picked.
    local GROUP_BTNS = {
        { "left", "Left", 44, "Line up: left edges", "Each picked box's left edge where the first one picked has it." },
        { "center", "Center", 54, "Line up: centers", "Each picked box centred across on the first one picked." },
        { "right", "Right", 48, "Line up: right edges", "Each picked box's right edge where the first one picked has it.", 10 },
        { "top", "Top", 40, "Line up: tops", "Each picked box's top edge where the first one picked has it." },
        { "middle", "Middle", 54, "Line up: middles", "Each picked box centred up and down on the first one picked." },
        { "bottom", "Bottom", 56, "Line up: bottoms", "Each picked box's bottom edge where the first one picked has it.", 10 },
        { "spacex", "Space across", 92, "Space evenly across", "The same gap between each, left to right. The two outermost stay. (Three or more.)" },
        { "spacey", "Space down", 84, "Space evenly down", "The same gap between each, top to bottom. The two outermost stay. (Three or more.)", 10 },
        { "lock", "Lock all", 70, "Lock or unlock them all", "A locked box stays where it is until it is unlocked." },
        { "done", "Done", 50, "Done", "Stop picking (Escape does the same).", 0 },
    }
    function UM:CreateGroupBar()
        if self.groupBar then return self.groupBar end
        local bar = CreateFrame("Frame", "WR_UIMoverGroup", UIParent)
        bar:SetFrameStrata("TOOLTIP")
        bar:SetFrameLevel(2000)
        bar:SetHeight(32)
        bar:EnableMouse(true)
        bar.bg = FlatFill(bar, GetColor("panelBackground"), 0.97)
        bar.border = RC.UI:CreateSimpleBorder(bar)
        RC.UI:UpdateBorderColor(bar.border, RC:GetColor("ui", "accentGold"))
        bar:Hide()
        local headerTxt = GetColor("headerText")
        bar.count = RC:CreateFontString(bar, "OVERLAY", nil, 11)
        bar.count:SetPoint("LEFT", bar, "LEFT", 10, 0)
        bar.count:SetTextColor(headerTxt.r, headerTxt.g, headerTxt.b, 1)
        bar.count:SetText(string.format(RCL["%d picked"], 10))
        bar.countW = math.ceil(bar.count:GetStringWidth() or 60) + 4
        bar.b = {}
        local x = 10 + bar.countW + 10
        for _, def in ipairs(GROUP_BTNS) do
            local id = def[1]
            local b = RC.UI:CreateStyledButton(bar, RCL[def[2]], def[3], 22)
            b:SetPoint("LEFT", bar, "LEFT", x, 0)
            x = x + def[3] + 4 + (def[6] or 0)
            b:SetScript("OnClick", function()
                if id == "spacex" then UM:SpaceGroup("x")
                elseif id == "spacey" then UM:SpaceGroup("y")
                elseif id == "lock" then UM:PinGroup(not UM:AllPinned())
                elseif id == "done" then UM:ClearGroup()
                else UM:AlignGroup(id) end
            end)
            Tip(b, RCL[def[4]], RCL[def[5]])
            bar.b[id] = b
        end
        bar:SetWidth(x + 6)
        self.groupBar = bar
        return bar
    end

    function UM:FillGroupBar()
        local n = #self.groupOrder
        if not (self.isMoving and n > 1) then
            if self.groupBar then self.groupBar:Hide() end
            return
        end
        local bar = self:CreateGroupBar()
        bar.count:SetText(string.format(RCL["%d picked"], n))
        RC.UI:SetButtonText(bar.b.lock, self:AllPinned() and RCL["Unlock all"] or RCL["Lock all"])
        if RC.UI.SetWidgetEnabled then
            RC.UI:SetWidgetEnabled(bar.b.spacex, n >= 3)
            RC.UI:SetWidgetEnabled(bar.b.spacey, n >= 3)
        end
        bar:ClearAllPoints()
        local top = self.top
        if top and top:IsShown() and top.hint then
            bar:SetPoint("TOP", top.hint, "BOTTOM", 0, -4)
        else
            bar:SetPoint("TOP", UIParent, "TOP", 0, -70)
        end
        if not bar:IsShown() then RC.UI:PopIn(bar, 0.12) end
    end

    -- ------------------------------------------------------------ layouts
    local function CleanName(name)
        name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if #name > 40 then name = name:sub(1, 40) end
        return name
    end
    UM.CleanLayoutName = CleanName

    local function CopySpot(spot)
        if type(spot) ~= "table" then return nil end
        local c = { x = tonumber(spot.x) or 0, y = tonumber(spot.y) or 0, scale = tonumber(spot.scale) }
        if type(spot.own) == "table" then
            c.own = {}
            for i, v in ipairs(spot.own) do c.own[i] = tonumber(v) or 0 end
        end
        return c
    end

    function UM:LayoutNames()
        local out = {}
        for name in pairs(ToolList("layouts", false) or {}) do out[#out + 1] = name end
        table.sort(out, function(a, b) return a:lower() < b:lower() end)
        return out
    end

    function UM:HasLayout(name)
        local l = ToolList("layouts", false)
        return l ~= nil and l[name] ~= nil
    end

    -- Every frame's spot now under `name` (new, or over the old). -> true,
    -- how many; or false, why
    function UM:SaveLayout(name)
        name = CleanName(name)
        if name == "" then return false, RCL["A layout needs a name."] end
        local old = (ToolList("layouts", false) or {})[name]
        local spots, n = {}, 0
        -- (a frame not out now keeps its spot from the layout saved over)
        if type(old) == "table" and type(old.spots) == "table" then
            for key, spot in pairs(old.spots) do
                local d = self.frames[key]
                if not (d and d.frame) then spots[key] = CopySpot(spot) end
            end
        end
        for key, data in pairs(self.frames) do
            if data.frame then
                local spot = CopySpot(Spot(data))
                if spot then spots[key] = spot n = n + 1 end
            end
        end
        ToolList("layouts", true)[name] = { at = time and time() or 0, spots = spots }
        return true, n
    end

    -- Every frame back where `name` has it, as one Undo step. -> how many
    -- moved; or false, why
    function UM:LoadLayout(name)
        local lay = (ToolList("layouts", false) or {})[name]
        if type(lay) ~= "table" then return false, RCL["There is no layout by that name."] end
        local n = 0
        self:ChangeMany(function()
            for key, spot in pairs(lay.spots or {}) do
                local d = self.frames[key]
                if d and d.frame and type(spot) == "table" and not SameSpot(CopySpot(spot), Spot(d)) then
                    PutBack(d, CopySpot(spot))
                    n = n + 1
                end
            end
        end)
        for _, data in pairs(self.frames) do
            if data.anchor and data.anchor:IsShown() then PaintLock(data) end
        end
        if self.selectedFrame then self:UpdateCoordinateInputs(self.selectedFrame) end
        self:PlaceActions()
        return n
    end

    function UM:RenameLayout(old, new)
        local l = ToolList("layouts", false)
        new = CleanName(new)
        if not (l and l[old]) then return false, RCL["There is no layout by that name."] end
        if new == "" then return false, RCL["A layout needs a name."] end
        if new == old then return true end
        if l[new] then return false, RCL["There is already a layout by that name."] end
        l[new], l[old] = l[old], nil
        return true
    end

    function UM:DeleteLayout(name)
        local l = ToolList("layouts", false)
        if not (l and l[name]) then return false end
        l[name] = nil
        DropEmpty("layouts")
        return true
    end

    -- A name or yes / no asked while move mode is up: the shared dialogs
    -- sit at the DIALOG layer, under the boxes, so the one asked comes up
    -- to the boxes' layer until it closes.
    local function OverBoxes(dialog)
        if not (dialog and dialog.SetFrameStrata) then return end
        dialog:SetFrameStrata("TOOLTIP")
        dialog:SetFrameLevel(2300)
        if not dialog._rcOverBoxes then
            dialog._rcOverBoxes = true
            dialog:HookScript("OnHide", function(f)
                f:SetFrameStrata("DIALOG")
                f:SetFrameLevel(210)
            end)
        end
    end
    function UM:DialogUp()
        local a, b = _G.WRInputDialog, _G.WRConfirmDialog
        return ((a and a:IsShown() and a:GetFrameStrata() == "TOOLTIP")
            or (b and b:IsShown() and b:GetFrameStrata() == "TOOLTIP")) and true or false
    end

    local LAY_W, LAY_PAD, LAY_ROW, LAY_ROWS = 330, 12, 26, 10
    function UM:CreateLayoutsPanel()
        if self.layoutsPanel then return self.layoutsPanel end
        local p = CreateFrame("Frame", "WR_UIMoverLayouts", UIParent)
        p:SetFrameStrata("TOOLTIP")
        p:SetFrameLevel(2010)
        p:SetWidth(LAY_W)
        p:EnableMouse(true)
        p.bg = FlatFill(p, GetColor("panelBackground"), 0.97)
        p.border = RC.UI:CreateSimpleBorder(p)
        RC.UI:UpdateBorderColor(p.border, GetColor("panelBorder"))
        p:Hide()
        p:HookScript("OnShow", function() UM:RefreshTop() end)
        p:HookScript("OnHide", function() UM:RefreshTop() end)

        local headerTxt = GetColor("headerText")
        local grayTxt = RC:GetColor("text", "gray")
        p.title = RC:CreateFontString(p, "OVERLAY", nil, 13)
        p.title:SetPoint("TOPLEFT", p, "TOPLEFT", LAY_PAD, -LAY_PAD)
        p.title:SetText(RCL["Layouts"])
        p.title:SetTextColor(headerTxt.r, headerTxt.g, headerTxt.b, 1)
        p.close = RC.UI:CreateXCloseButton(p, 16, function() p:Hide() end)
        p.close:ClearAllPoints()
        p.close:SetPoint("TOPRIGHT", p, "TOPRIGHT", -8, -8)

        p.about = RC:CreateFontString(p, "OVERLAY", nil, 10)
        p.about:SetPoint("TOPLEFT", p.title, "BOTTOMLEFT", 0, -6)
        p.about:SetWidth(LAY_W - 2 * LAY_PAD)
        p.about:SetJustifyH("LEFT")
        p.about:SetWordWrap(true)
        p.about:SetTextColor(grayTxt.r, grayTxt.g, grayTxt.b, 1)
        p.about:SetText(RCL["Where every frame is now (and its size), kept under a name for this character. Load puts them all back there; Undo takes that back."])

        local SAVE_W = 76
        p.name = RC.UI:CreateSearchBox(p, { width = LAY_W - 2 * LAY_PAD - SAVE_W - 6, height = 22,
            placeholder = RCL["Name for where things are now..."], maxLetters = 40,
            onChange = function() UM:RefreshLayoutsPanel() end })
        p.name:SetPoint("TOPLEFT", p.about, "BOTTOMLEFT", 0, -10)
        p.save = RC.UI:CreateStyledButton(p, RCL["Save"], SAVE_W, 22)
        p.save:SetPoint("LEFT", p.name, "RIGHT", 6, 0)
        local function SaveTyped()
            local name = CleanName(p.name:GetSearchText())
            if name == "" then return end
            local done = UM:SaveLayout(name)
            if done then
                p.name:ClearSearch()
                UM:RefreshLayoutsPanel()
            end
        end
        p.save:SetScript("OnClick", SaveTyped)
        p.name.editBox:HookScript("OnEnterPressed", SaveTyped)
        p.name.editBox:HookScript("OnEscapePressed", function(eb) eb:ClearFocus() end)
        Tip(p.save, RCL["Save"], RCL["Keep where every frame is now under this name. A name already in the list is saved over."])

        p.empty = RC:CreateFontString(p, "OVERLAY", nil, 10)
        p.empty:SetPoint("TOPLEFT", p.name, "BOTTOMLEFT", 0, -12)
        p.empty:SetWidth(LAY_W - 2 * LAY_PAD)
        p.empty:SetJustifyH("LEFT")
        p.empty:SetWordWrap(true)
        p.empty:SetTextColor(grayTxt.r, grayTxt.g, grayTxt.b, 1)
        p.empty:SetText(RCL["No layouts yet. Type a name and press Save."])

        p.rows = {}
        self.layoutsPanel = p
        return p
    end

    local function LayoutRow(p, i)
        local row = p.rows[i]
        if row then return row end
        row = CreateFrame("Frame", nil, p)
        row:SetSize(LAY_W - 2 * LAY_PAD, LAY_ROW - 4)
        row:SetPoint("TOPLEFT", p.name, "BOTTOMLEFT", 0, -10 - (i - 1) * LAY_ROW)
        local txt = GetColor("labelText")
        row.text = RC:CreateFontString(row, "OVERLAY", nil, 11)
        row.text:SetPoint("LEFT", row, "LEFT", 2, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        row.text:SetTextColor(txt.r, txt.g, txt.b, 1)
        row.del = RC.UI:CreateStyledButton(row, RCL["Delete"], 54, 20)
        row.del:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row.ren = RC.UI:CreateStyledButton(row, RCL["Rename"], 60, 20)
        row.ren:SetPoint("RIGHT", row.del, "LEFT", -4, 0)
        row.load = RC.UI:CreateStyledButton(row, RCL["Load"], 46, 20)
        row.load:SetPoint("RIGHT", row.ren, "LEFT", -4, 0)
        row.text:SetPoint("RIGHT", row.load, "LEFT", -6, 0)
        row.load:SetScript("OnClick", function()
            if row.layout then UM:LoadLayout(row.layout) end
        end)
        Tip(row.load, RCL["Load"], RCL["Every frame back where this layout has it. Undo takes it back."])
        row.ren:SetScript("OnClick", function()
            local old = row.layout
            if not old then return end
            local d = RC.UI:CreateInputDialog(RCL["Rename layout"], RCL["A new name for this layout:"], old, function(text)
                local ok = UM:RenameLayout(old, text)
                if not ok then return false end
                UM:RefreshLayoutsPanel()
            end)
            OverBoxes(d)
        end)
        row.del:SetScript("OnClick", function()
            local name = row.layout
            if not name then return end
            local d = RC.UI:CreateConfirmDialog(RCL["Delete layout"],
                string.format(RCL["Delete the layout \"%s\"? The frames stay where they are."], name),
                function()
                    UM:DeleteLayout(name)
                    UM:RefreshLayoutsPanel()
                end, nil, RCL["Delete"], true)
            OverBoxes(d)
        end)
        p.rows[i] = row
        return row
    end

    function UM:RefreshLayoutsPanel()
        local p = self.layoutsPanel
        if not (p and p:IsShown()) then return end
        local names = self:LayoutNames()
        local typed = CleanName(p.name:GetSearchText())
        RC.UI:SetButtonText(p.save, (typed ~= "" and self:HasLayout(typed)) and RCL["Save over"] or RCL["Save"])
        if RC.UI.SetWidgetEnabled then RC.UI:SetWidgetEnabled(p.save, typed ~= "") end
        local shown = math.min(#names, LAY_ROWS)
        for i = 1, math.max(shown, #p.rows) do
            local name = names[i]
            if i <= shown and name then
                local row = LayoutRow(p, i)
                row.layout = name
                row.text:SetText(name)
                row:Show()
            elseif p.rows[i] then
                p.rows[i].layout = nil
                p.rows[i]:Hide()
            end
        end
        p.empty:SetShown(#names == 0)
        local aboutH = math.ceil(p.about:GetStringHeight() or 24)
        local listH = (#names == 0) and (math.ceil(p.empty:GetStringHeight() or 14) + 12) or (shown * LAY_ROW + 8)
        p:SetHeight(LAY_PAD + 16 + 6 + aboutH + 10 + 22 + listH + LAY_PAD)
    end

    function UM:ToggleLayoutsPanel()
        local p = self:CreateLayoutsPanel()
        if p:IsShown() then p:Hide() return end
        p:ClearAllPoints()
        local top = self.top
        if top and top:IsShown() and top.layouts then
            p:SetPoint("TOPRIGHT", top.layouts, "BOTTOMRIGHT", 0, -HINT_H - 4)
        else
            p:SetPoint("TOP", UIParent, "TOP", 0, -80)
        end
        p:Show()
        self:RefreshLayoutsPanel()
    end

    -- ============================================================
    -- KEYS
    -- One keyboard frame, up for the pass: the arrow keys nudge the picked
    -- box (Shift: 10), Ctrl+Z undoes, Escape closes the Frames panel when
    -- it is open and otherwise leaves keeping everything. Every other key
    -- goes on to the game. In combat a frame's key propagation cannot be
    -- changed, so nothing is swallowed there; the keys still act.
    -- ============================================================
    local ARROWS = { LEFT = { -1, 0 }, RIGHT = { 1, 0 }, UP = { 0, 1 }, DOWN = { 0, -1 } }
    function UM:OnKey(key)
        -- (a name being typed, or a question up: those have the keys)
        if self:DialogUp() then return false end
        if key == "ESCAPE" then
            local p = self.controlPanel
            local cfg = RC.sidebarConfigFrame
            if self._configLifted and cfg and cfg:IsShown() then
                cfg:Hide()
            elseif self.layoutsPanel and self.layoutsPanel:IsShown() then
                self.layoutsPanel:Hide()
            elseif p and p:IsShown() then
                p:Hide()
            elseif self:GroupCount() > 0 then
                self:ClearGroup()
            else
                self:ExitMoveMode("escape")
            end
            return true
        end
        if key == "Z" and IsControlKeyDown and IsControlKeyDown() then
            if IsShiftKeyDown and IsShiftKeyDown() then self:Redo() else self:Undo() end
            return true
        end
        if key == "Y" and IsControlKeyDown and IsControlKeyDown() then
            self:Redo()
            return true
        end
        local dir = ARROWS[key]
        -- (several picked: the arrows move them all)
        if dir and self:GroupCount() > 1 then
            local step = (IsShiftKeyDown and IsShiftKeyDown()) and 10 or 1
            self:NudgeGroup(dir[1] * step, dir[2] * step)
            return true
        end
        local data = dir and self.selectedFrame and self.frames[self.selectedFrame]
        if data and data.anchor and data.anchor:IsShown() then
            local step = (IsShiftKeyDown and IsShiftKeyDown()) and 10 or 1
            self:NudgePosition(dir[1] * step, dir[2] * step)
            return true
        end
        return false
    end

    function UM:ApplyKeys()
        local kf = self.keyFrame
        if not kf then
            if not self.isMoving then return end
            kf = CreateFrame("Frame", "WR_UIMoverKeys", UIParent)
            kf:Hide()
            kf:EnableKeyboard(true)
            if kf.SetPropagateKeyboardInput then kf:SetPropagateKeyboardInput(true) end
            kf:SetScript("OnKeyDown", function(self, key)
                local handled = UM.isMoving and UM:OnKey(key)
                if self.SetPropagateKeyboardInput and not InCombatLockdown() then
                    self:SetPropagateKeyboardInput(not handled)
                end
            end)
            self.keyFrame = kf
        end
        kf:SetShown(self.isMoving and true or false)
    end

    -- Cancel: everything back to where it was when the pass opened, then
    -- out the same way Save & Exit goes.
    function UM:CancelMoveMode()
        if not self.isMoving then return end
        -- (the pieces' one scale, as it was when this opened)
        if self._entryScale and RC.Screen and math.abs(RC.Screen.Scale() - self._entryScale) > 0.0005 then
            RC.Screen.Set(self._entryScale)
        end
        self:RestoreEntry()
        self:ExitMoveMode("cancel")
    end

    -- While the mover is open, hidden frames are force-shown with their real
    -- content (bars stay populated via the RC._uiMoverActive visibility
    -- gates) so you place actual UI, not empty labeled boxes. Everything is
    -- restored on Save & Lock.
    local function IsPreviewSkipped(frameKey)
        if frameKey == "minimapButton" then return true end
        return frameKey:find("^dockGrp") ~= nil or frameKey:find("^dockBtn") ~= nil
    end

    function UM:ActivatePreviews()
        local nShown, nVisible, nSkipped, nErr, nTotal = 0, 0, 0, 0, 0
        for frameKey, data in pairs(self.frames) do
            nTotal = nTotal + 1
            local frame = data.frame
            if not frame then
                nSkipped = nSkipped + 1
            elseif IsPreviewSkipped(frameKey) then
                nSkipped = nSkipped + 1
            elseif InCombat() and FrameProtected(data) then
                -- a secure frame cannot be shown in combat
                nSkipped = nSkipped + 1
            elseif frame:IsShown() then
                nVisible = nVisible + 1
            else
                local ok, err = pcall(UM.PreviewOneFrame, UM, frameKey, data, frame)
                if ok then
                    nShown = nShown + 1
                else
                    nErr = nErr + 1
                    if RC.DebugPrint then
                        RC:DebugPrint("Mover preview error [" .. tostring(frameKey) .. "]: " .. tostring(err), "uimover")
                    end
                end
            end
        end
        self._lastPreviewCounts = { shown = nShown, visible = nVisible, skipped = nSkipped, err = nErr, total = nTotal }
        if RC.DebugPrint then
            RC:DebugPrint(string.format("Mover previews: %d force-shown, %d already visible, %d skipped, %d errors (of %d frames)",
                nShown, nVisible, nSkipped, nErr, nTotal), "uimover")
        end

        UM:_PreviewExtras()

        -- Self-diagnosis (debug only): a moment after entering, report any
        -- preview that is no longer shown or is shown-but-invisible.
        if RC.IsDebugEnabled and RC:IsDebugEnabled("uimover") then
            C_Timer.After(1.5, function()
                if not UM.isMoving then return end
                local bad = 0
                for fk, d in pairs(UM.frames) do
                    if d._previewShown and d.frame then
                        local f = d.frame
                        if not f:IsShown() then
                            bad = bad + 1
                            RC:DebugPrint("Mover check: [" .. fk .. "] got HIDDEN after preview", "uimover")
                        elseif f.IsVisible and not f:IsVisible() then
                            bad = bad + 1
                            local p = f.GetParent and f:GetParent()
                            local pname = p and ((p.GetName and p:GetName()) or "unnamed parent") or "no parent"
                            local pshown = p and p.IsShown and p:IsShown()
                            RC:DebugPrint("Mover check: [" .. fk .. "] shown but INVISIBLE - parent "
                                .. tostring(pname) .. " (parent shown=" .. tostring(pshown) .. ")", "uimover")
                        end
                    end
                end
                if bad == 0 then
                    RC:DebugPrint("Mover check: all previewed frames visible", "uimover")
                end
            end)
        end
    end

    function UM:PreviewOneFrame(frameKey, data, frame)
        do
                -- Owners aggressively re-hide these frames (no route, no
                -- fight, no buffs, empty party, OnShow validators...).
                -- Swallow Hide/SetShown(false) BEFORE showing so not even a
                -- synchronous re-hide can win; restored on Save & Lock.
                if not data._hideBlocked then
                    data._hideBlocked = true
                    frame.Hide = function()
                        if not data._hideReported then
                            data._hideReported = true
                            if RC.DebugPrint then
                                RC:DebugPrint("Mover: swallowed Hide() on [" .. frameKey .. "]", "uimover")
                            end
                        end
                    end
                    frame.SetShown = function(s, shown) if shown then s:Show() end end
                end

                if frameKey == "reminderFrame" and RC.ShowReminderForced then
                    -- The real reminder popup, dismissed on exit, with two
                    -- sample icons on it (2026-11-20) so its icon size, its
                    -- spacing and its scale are seen as they are set. The
                    -- forced path's quiet flag: no sound, nothing spoken -
                    -- the mover stays silent.
                    RC._suppressReminderTTSOnce = true
                    RC:ShowReminderForced(RCL["Reminder preview - place me"], { "trinket1", "trinket2" }, 0, true)
                    RC._suppressReminderTTSOnce = nil
                    -- held still at rest (no entrance playing under the handle)
                    if RC.Motion and RC.Motion.Stop then RC.Motion.Stop(frame) end
                    data._previewReminder = frame:IsShown() and true or nil
                    data._previewShown = true
                    frame:Show()
                    -- at its saved layer and scale even when the popup could
                    -- not be built (it goes back to 100 % each time it hides,
                    -- and its saved spot is in the units of the saved scale)
                    if RC.ApplyFrameCustom then
                        RC:ApplyFrameCustom(frame, function() return RC.db and RC.db.reminderPopup end)
                    end
                    if frame.SetAlpha then frame:SetAlpha(1) end
                elseif frameKey == "specPopup" and RC.FillSpecDisplay and RC.specDetection then
                    -- the real popup with this character's spec (or Fury),
                    -- held still: no entrance, no timer to fade it out
                    if RC.Motion and RC.Motion.Stop then RC.Motion.Stop(frame) end
                    if frame._rcHoldTimer then frame._rcHoldTimer:Cancel() frame._rcHoldTimer = nil end
                    local specs = RC.specDetection.specs or {}
                    local spec = RC.DetectWarriorSpec and RC:DetectWarriorSpec()
                    if not (spec and specs[spec]) then spec = "fury" end
                    if specs[spec] then
                        if RC.StyleSpecDisplay then RC:StyleSpecDisplay(frame) end
                        local talents = RC.GetDisplayTalents and RC:GetDisplayTalents(spec, 8) or nil
                        RC:FillSpecDisplay(frame, specs[spec], spec, talents)
                    end
                    frame:SetAlpha(1)
                    data._previewShown = true
                    frame:Show()
                elseif frameKey == "swapToast" and RC.SwapToast and RC.SwapToast.Sample then
                    -- a sample swap laid out, so the box is its real size
                    local ST = RC.SwapToast
                    ST:Style(frame)
                    ST:Layout(ST.Sample("set"))
                    frame:SetAlpha(1)
                    data._previewShown = true
                    frame:Show()
                else
                    data._previewShown = true
                    frame:Show()
                end

                if frameKey == "polarityBar" and frame:IsShown() then
                    -- Freeze the bar full instead of letting its OnUpdate
                    -- count down and fire real LIP/dummy reminders.
                    data._pausedOnUpdate = frame:GetScript("OnUpdate")
                    frame:SetScript("OnUpdate", nil)
                    if RC.PolarityApplyBarSettings then RC:PolarityApplyBarSettings() end
                    if frame.fill then
                        frame.fill:SetWidth(math.max(0.01, (frame:GetWidth() or 170) - 2))
                    end
                    if frame.timeText then
                        local lip = (RC.db and RC.db.polarityMode and RC.db.polarityMode.lipTime) or 5
                        frame.timeText:SetText(string.format("%.1f", lip))
                    end
                end
            end
        end

    function UM:_PreviewExtras()
        local function TryCall(label, fn)
            if not fn then return end
            local ok, err = pcall(fn, RC)
            if not ok and RC.DebugPrint then
                RC:DebugPrint("Mover preview error [" .. label .. "]: " .. tostring(err), "uimover")
            end
        end

        -- Rebuild the bars right away so the previews come up populated
        -- instead of waiting for the next bag/zone event (their ShouldShow
        -- gates return true while the mover is active).
        TryCall("consumablesBar", RC.UpdateConsumablesButtons)
        TryCall("potionsBar", RC.UpdatePotionsButtons)
        TryCall("weaponsBar", RC.UpdateWeaponsButtons)
        TryCall("trinketBar", RC.UpdateTrinketBarButtons)

        -- Party tracker renders a fake party while the mover is active.
        TryCall("bsPartyTracker", RC.UpdateBattleShoutPartyTracker)
        TryCall("bsPartyTrackerTicker", RC.StartBattleShoutPartyTrackerUpdates)

        -- Aura trackers render sample rows while the mover is active;
        -- Refresh starts their tickers (ShouldRun is true under the mover).
        TryCall("raidBuffTracker", RC.RefreshRaidBuffTracker)
        TryCall("bossDebuffTracker", RC.RefreshBossDebuffTracker)

        -- Boss notes: use the built-in note preview with sample text.
        local notesData = self.frames.bossNotes
        if notesData and notesData._previewShown and RC.PreviewBossNoteText
           and RC.bossNotes and not RC.bossNotes.isPreviewing then
            local ok, err = pcall(RC.PreviewBossNoteText, RC,
                RCL["Note preview: tank swap at 2 stacks - hug the wall on the teleport."])
            if not ok and RC.DebugPrint then
                RC:DebugPrint("Mover preview error [bossNotes]: " .. tostring(err), "uimover")
            end
            notesData._previewNote = true
        end

        -- TTK display: sample numbers instead of blank dashes.
        local ttkData = self.frames.ttkDisplay
        if ttkData and ttkData._previewShown and ttkData.frame then
            local tf = ttkData.frame
            if tf.predictedValue then tf.predictedValue:SetText("1:24") end
            if tf.realtimeValue then tf.realtimeValue:SetText("1:31") end
            if tf.paceValue then tf.paceValue:SetText("-7s") end
        end

        -- Enforcement pass: the refresh calls above may have re-hidden a
        -- previewed frame through a path we don't own - put them back up.
        local shown = 0
        for frameKey, data in pairs(self.frames) do
            if data._previewShown and data.frame then
                if not data.frame:IsShown() then data.frame:Show() end
                shown = shown + 1
            end
        end
        if RC.DebugPrint then
            RC:DebugPrint("UIMover previews: " .. shown .. " hidden frame(s) force-shown", "uimover")
        end
    end

    function UM:DeactivatePreviews()
        for frameKey, data in pairs(self.frames) do
            local frame = data.frame
            if frame then
                if data._pausedOnUpdate then
                    frame:SetScript("OnUpdate", data._pausedOnUpdate)
                    data._pausedOnUpdate = nil
                end
                if data._hideBlocked then
                    frame.Hide = nil
                    frame.SetShown = nil
                    data._hideBlocked = nil
                end
                if data._previewNote then
                    if RC.HideBossNotesPreview then RC:HideBossNotesPreview() end
                    data._previewNote = nil
                end
                if data._previewReminder then
                    if RC.HideReminder then RC:HideReminder() end
                    data._previewReminder = nil
                    data._previewShown = nil
                elseif data._previewShown then
                    if InCombat() and FrameProtected(data) then
                        data._hideAfterCombat = true   -- OnCombatEnd hides it
                    else
                        frame:Hide()
                    end
                    data._previewShown = nil
                end
            end
        end

        -- TTK display: clear the sample numbers back to idle.
        if RC.TTKDisplay and RC.TTKDisplay.ttkFrame then
            local tf = RC.TTKDisplay.ttkFrame
            if tf.predictedValue then tf.predictedValue:SetText("--:--") end
            if tf.realtimeValue then tf.realtimeValue:SetText("--:--") end
            if tf.paceValue then tf.paceValue:SetText("--") end
        end
    end

    -- Overlapping handles stay grabbable: the smaller box always sits
    -- above the bigger one, all of them above any frame they cover (the
    -- spec popup draws at TOOLTIP level 1000) and below the panel (2000).
    local ANCHOR_LEVEL = 1100
    function UM:StackAnchors()
        local list = {}
        for key, data in pairs(self.frames) do
            if data.anchor then list[#list + 1] = { key = key, a = data.anchor } end
        end
        for _, e in ipairs(list) do
            e.area = (e.a:GetWidth() or 0) * (e.a:GetHeight() or 0)
        end
        table.sort(list, function(p, q)
            if p.area ~= q.area then return p.area > q.area end
            return p.key < q.key
        end)
        for i, e in ipairs(list) do e.a:SetFrameLevel(ANCHOR_LEVEL + i) end
    end

    -- Moves are guarded per frame (see COMBAT): addon frames move freely
    -- in combat, secure ones (gear buttons, bars of secure buttons) wait.
    -- ============================================================
    -- THE OPENING AND THE CLOSING (2026-12-21)
    -- Zac, of another UI's editor: "it has an annimation when opening edit
    -- mode thats the kind of proffesional stuff i want added to my addons",
    -- then a clip of it, measured frame by frame (facts; none of its art
    -- or code is here): about 1.2 s, its parts overlapping - nothing just
    -- appears. Edit Mode here used to put every box and the top bar up in
    -- one frame and take them away in one.
    --   OPENING, on one clock (UM.BEATS, seconds): the grid comes up, the
    -- boxes fade in together, each to the alpha it rests at, and the top
    -- bar comes down last. The first time since the UI loaded, Readycheck's
    -- tick lands in the middle of the screen from twice its size with a
    -- ring going out from it and the words Edit Mode rise in under it over
    -- a line drawing out; then that fades away. Every later opening is the
    -- short one: the same parts in half a second, no mark.
    --   CLOSING: the boxes fade out while the bar goes back up and the grid
    -- fades, a quarter of a second. Edit Mode itself is over the moment
    -- ExitMoveMode runs; only hiding the boxes waits, and for that moment
    -- a clear frame over the screen takes the mouse so a box on its way
    -- out cannot be picked up. At once instead in a fight, when one
    -- starts mid-fade or Edit Mode opens again (ClosingEnd), and with
    -- Motion off.
    --   All BY HAND (an alpha, a size, a place: UIF_Anim, by hand or by a
    -- group, never both). The boxes take clicks from the first frame.
    do
        local MEDIA = "Interface\\AddOns\\Readycheck\\Media\\"
        local MARK_SIZE, MARK_FROM, RING_TO, LINE, RISE = 64, 2.2, 2.6, 240, 14
        UM.BEATS = {
            full  = { grid = 0.8, boxes = { 0.35, 1.1 }, bar = { 0.85, 1.15 },
                      mark = { 0.05, 0.45 }, ring = { 0.3, 0.95 }, title = { 0.4, 0.8 }, hold = 2.2, out = 0.5 },
            short = { grid = 0.45, boxes = { 0.1, 0.5 }, bar = { 0.25, 0.5 } },
            close = 0.25,
        }
        local stage             -- the mark and its words; it carries the clock
        local shut              -- takes the mouse while the boxes fade away
        local going             -- the boxes still fading away
        local seen = false      -- the mark has played since the UI loaded
        local function Span(t, a, b)
            if t <= a then return 0 elseif t >= b then return 1 end
            return (t - a) / (b - a)
        end
        local function Out3(p) return 1 - (1 - p) ^ 3 end
        local function InOut(p) return p * p * (3 - 2 * p) end
        -- the top bar y above where it sits (under ZacUI's own bar when that is up)
        local function TopY(y)
            local top = UM.top
            if not top then return end
            top:ClearAllPoints()
            top:SetPoint("TOP", UIParent, "TOP", 0, (top._rcBaseY or 0) + y)
        end
        -- every box at k of the alpha it rests at
        local function BoxesAlpha(k)
            for _, data in pairs(UM.frames) do
                local a = data.anchor
                if a and a._rcRestA then a:SetAlpha(a._rcRestA * k) end
            end
        end
        local function BoxesRest()
            for _, data in pairs(UM.frames) do
                local a = data.anchor
                if a and a._rcRestA then
                    a:SetAlpha(a._rcRestA)
                    a._rcRestA = nil
                end
            end
        end
        local function Stage()
            if stage then return stage end
            stage = CreateFrame("Frame", "WR_UIMoverIntro", UIParent)
            stage:SetFrameStrata("FULLSCREEN_DIALOG")
            stage:SetSize(LINE + 40, MARK_SIZE + 90)
            stage:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
            stage:EnableMouse(false)
            local gold = RC:GetColor("ui", "accentGold")
            stage.ring = stage:CreateTexture(nil, "BACKGROUND")
            stage.ring:SetTexture(MEDIA .. "markRing")
            stage.ring:SetBlendMode("ADD")
            stage.ring:SetVertexColor(gold.r, gold.g, gold.b, 1)
            stage.ring:SetPoint("CENTER", stage, "TOP", 0, -MARK_SIZE / 2)
            stage.mark = stage:CreateTexture(nil, "ARTWORK")
            stage.mark:SetTexture(MEDIA .. "Checkmark")
            stage.mark:SetPoint("CENTER", stage, "TOP", 0, -MARK_SIZE / 2)
            local head = GetColor("headerText")
            stage.title = RC:CreateFontString(stage, "OVERLAY", nil, 28)
            stage.title:SetText(RCL["Edit Mode"])
            stage.title:SetTextColor(head.r, head.g, head.b, 1)
            stage.line = stage:CreateTexture(nil, "ARTWORK")
            stage.line:SetTexture(FLAT)
            stage.line:SetVertexColor(gold.r, gold.g, gold.b, 1)
            stage.line:SetHeight(2)
            stage.line:SetPoint("TOP", stage.title, "BOTTOM", 0, -8)
            local gray = RC:GetColor("text", "gray")
            stage.sub = RC:CreateFontString(stage, "OVERLAY", nil, 11)
            stage.sub:SetText(RCL["Drag a box, or click it for its actions.  Escape saves."])
            stage.sub:SetTextColor(gray.r, gray.g, gray.b, 1)
            stage.sub:SetPoint("TOP", stage.line, "BOTTOM", 0, -8)
            stage:Hide()
            return stage
        end
        -- everything where an opening leaves it
        local function Rest()
            BoxesRest()
            TopY(0)
            if stage then stage:Hide() end
        end
        -- which opening this one is; the grid's seconds come back
        function UM:OpenPlan()
            local mark = not seen and RC.Motion.Enabled()
            self._openBeats, self._openMark = mark and UM.BEATS.full or UM.BEATS.short, mark
            return self._openBeats.grid
        end
        function UM:PlayOpening()
            local B, mark = self._openBeats, self._openMark
            self._openBeats, self._openMark = nil, nil
            if stage then RC.UI:StopAnimate(stage, "openAnim") end
            if not B or not RC.Motion.Enabled() then
                Rest()
                return
            end
            Stage()
            for _, data in pairs(self.frames) do
                local a = data.anchor
                if a and a:IsShown() then a._rcRestA = a:GetAlpha() end
            end
            if mark then seen = true end
            stage:SetShown(mark)
            local total = mark and (B.hold + B.out) or B.bar[2]
            local function Pose(t)
                BoxesAlpha(InOut(Span(t, B.boxes[1], B.boxes[2])))
                TopY((TOP_H + HINT_H) * (1 - Out3(Span(t, B.bar[1], B.bar[2]))))
                if not mark then return end
                -- the tick: from MARK_FROM times its size down to its own, clear to whole
                local m = Out3(Span(t, B.mark[1], B.mark[2]))
                local size = MARK_SIZE * (MARK_FROM + (1 - MARK_FROM) * m)
                stage.mark:SetSize(size, size)
                stage.mark:SetAlpha(m)
                -- the ring: out from it as it lands, up fast and away slowly
                local r = Span(t, B.ring[1], B.ring[2])
                local rs = MARK_SIZE * (1.2 + (RING_TO - 1.2) * Out3(r))
                stage.ring:SetSize(rs, rs)
                stage.ring:SetAlpha(0.7 * math.min(1, r * 6) * (1 - r))
                -- the words rise in under it, their line drawing out
                local w = Out3(Span(t, B.title[1], B.title[2]))
                stage.title:ClearAllPoints()
                stage.title:SetPoint("TOP", stage, "TOP", 0, -(MARK_SIZE + 12) - RISE * (1 - w))
                stage.title:SetAlpha(w)
                stage.line:SetWidth(math.max(1, LINE * w))
                stage.line:SetAlpha(w)
                stage.sub:SetAlpha(w)
                -- and all of it goes
                local o = Span(t, B.hold, B.hold + B.out)
                stage:SetAlpha(1 - o * o)
            end
            Pose(0)
            RC.UI:Animate(stage, "openAnim", total, "linear", function(_, raw) Pose(raw * total) end, Rest)
        end
        -- the boxes that were fading away are hidden, now
        function UM:ClosingEnd()
            if not going then return end
            local list = going
            going = nil
            if stage then RC.UI:StopAnimate(stage, "openAnim") end
            if shut then shut:Hide() end
            for _, a in ipairs(list) do
                a._rcRestA = nil
                a:SetAlpha(1)
                a:Hide()
            end
            if self.top then
                self.top:Hide()
                TopY(0)
            end
            self:HideGrid()
            if self.grid then self.grid:SetAlpha(1) end
        end
        -- true: the boxes, the top bar and the grid are fading away (and are
        -- hidden when they have); false: the caller hides them at once
        function UM:PlayClosing()
            self:ClosingEnd()
            if stage then RC.UI:StopAnimate(stage, "openAnim") end
            self._openBeats, self._openMark = nil, nil
            Rest()
            if not RC.Motion.Enabled() or (InCombatLockdown and InCombatLockdown()) then return false end
            local list = {}
            for _, data in pairs(self.frames) do
                local a = data.anchor
                if a and a:IsShown() then
                    a._rcRestA = a:GetAlpha()
                    list[#list + 1] = a
                end
            end
            going = list
            if not shut then
                shut = CreateFrame("Frame", "WR_UIMoverShut", UIParent)
                shut:SetFrameStrata("TOOLTIP")
                shut:SetFrameLevel(3000)
                shut:SetAllPoints(UIParent)
                shut:EnableMouse(true)
            end
            shut:Show()
            Stage():Hide()
            local grid = self.grid
            local gridFrom = grid and grid:IsShown() and grid:GetAlpha() or nil
            RC.UI:Animate(stage, "openAnim", UM.BEATS.close, "easeOutQuad", function(e)
                BoxesAlpha(1 - e)
                TopY((TOP_H + HINT_H) * e)
                if gridFrom then grid:SetAlpha(gridFrom * (1 - e)) end
            end, function() UM:ClosingEnd() end)
            return true
        end
    end

    function UM:EnterMoveMode()
        if self.isMoving then return end
        self:ClosingEnd()       -- (boxes still fading away from the last pass go now)
        self.isMoving = true
        do
            local GM = RC.GearManager
            if GM and GM.Unlock and GM.Lock then
                self._gmWasLocked = GM.locked and true or false
                if self._gmWasLocked then GM:Unlock() end
            end
            RC._uiMoverActive = true
        end
        self._entryScale = RC.Screen and RC.Screen.Scale() or nil
        if self.controlPanel and self.controlPanel.sizeSlider and self._entryScale then
            self.controlPanel.sizeSlider:SetValue(math.floor(self._entryScale * 100 + 0.5))
        end

        self:RegisterAddonFrames()
        self:ActivatePreviews()

        -- a new pass: nothing moved yet, nothing filtered, nothing picked
        self.undo, self.entry, self.filterText = {}, {}, ""
        self.redo = {}
        self:ClearGroup()
        for frameKey, data in pairs(self.frames) do
            if data.frame then self.entry[frameKey] = Spot(data) end
        end

        -- the bar is the way in; the Frames panel waits for its button
        self:CreateControlPanel()
        self.controlPanel:Hide()
        local top = self:CreateTopBar()
        if top.filter and top.filter.ClearSearch and top.filter:GetSearchText() ~= "" then
            top.filter:ClearSearch()
            self.filterText = ""
        end
        -- (ZacUI's own Edit Mode bar sits in the same place: when both
        -- are open this one goes under it and its hint line)
        local other = _G.ZacUIEditModeTop
        top:ClearAllPoints()
        if other and other.IsShown and other:IsShown() then
            top._rcBaseY = -((other:GetHeight() or TOP_H) + HINT_H)
        else
            top._rcBaseY = 0
        end
        top:SetPoint("TOP", UIParent, "TOP", 0, top._rcBaseY)
        top:Show()

        for frameKey, data in pairs(self.frames) do
            if data.frame then
                if not data.anchor then
                    self:CreateAnchor(frameKey)
                end
                if data.anchor then
                    AttachAnchor(data)
                    data.anchor:Show()

                    if not data.frame:IsShown() then
                        data.anchor:SetAlpha(0.5)
                        data.anchor._hiddenName = true
                    else
                        data.anchor:SetAlpha(1)
                        data.anchor._hiddenName = nil
                    end
                    -- (its name, "(Hidden)" and "(locked)": LOCK below)
                    self:PaintName(data)
                    data.anchor._textsInside = nil
                    LayoutTexts(data.anchor)
                    PaintLock(data)
                end
            end
        end
        self:StackAnchors()

        -- frames ticked off earlier this session stay out of the way
        for frameKey in pairs(self.hiddenKeys) do
            self:ApplyHidden(frameKey)
        end
        self:RefreshVisibilityList()

        -- (the grid, the boxes and the top bar come up together: THE OPENING)
        self._gridIn = self:OpenPlan()
        if self.showGrid then
            self:ShowGrid()
        end
        self._gridIn = nil
        self:ApplyKeys()
        self:RefreshTop()
        self:PlaceActions()
        self:PlayOpening()
    end

    -- LEAVING MOVE MODE LOCKS EVERYTHING IT MOVES. Some frames carry a
    -- lock of their own, flipped on the frame itself: right-click a bar or
    -- the TTK display, the padlock on a gear button. One left unlocked
    -- that way used to stay unlocked after "Save & lock", which then had
    -- not locked it. Each bar is locked through its own toggle, so it
    -- repaints (title, gold edge, hint) exactly as when locked by hand.
    -- A frame whose lock is only a checkbox on its settings page is left
    -- as the player set it.
    local BAR_LOCKS = {
        { "weaponsBar",        "ToggleWeaponsBarLock" },
        { "trinketBar",        "ToggleTrinketBarLock" },
        { "consumablesHelper", "ToggleConsumablesHelperLock" },
        { "potionsBar",        "TogglePotionsBarLock" },
    }
    function UM:LockOwnLocks()
        local db = RC.db
        if type(db) ~= "table" then return end
        for _, e in ipairs(BAR_LOCKS) do
            local cfg, toggle = db[e[1]], RC[e[2]]
            local state = RC[e[1]]
            if type(cfg) == "table" and not cfg.locked and toggle
               and type(state) == "table" and state.frame then
                toggle(RC)
            end
        end
        local ttk = db.ttkDisplay
        if type(ttk) == "table" and not ttk.locked then
            ttk.locked = true
            local f = RC.TTKDisplay and RC.TTKDisplay.ttkFrame
            if f and f.SetMovable then f:SetMovable(false) end
        end
    end

    function UM:ExitMoveMode(reason)
        -- Hiding the panel below fires its OnHide, which is also the hook
        -- that turns an ESC into an exit. Without this guard the two call
        -- each other.
        if self._exiting then return end
        self._exiting = true
        if RC.DebugPrint then
            RC:DebugPrint("Mover: exit requested (" .. tostring(reason or "?")
                .. ") isMoving=" .. tostring(self.isMoving), "uimover")
        end
        if not self.isMoving then
            local uiUp = self.controlPanel and self.controlPanel:IsShown()
            if not uiUp then
                for _, d in pairs(self.frames) do
                    if d.anchor and d.anchor:IsShown() then uiUp = true; break end
                end
            end
            if not uiUp then self._exiting = nil; return end
            if RC.DebugPrint then
                RC:DebugPrint(RCL["Mover: state was desynced - forcing Save & Lock cleanup."], "uimover")
            end
        end
        self.isMoving = false
        do
            -- Always locked on the way out, not put back to how they were:
            -- buttons unlocked from their own padlock are part of what
            -- "Save & lock" is expected to lock.
            local GM = RC.GearManager
            if GM and GM.Lock and GM.settings and GM.buttonData then
                GM:Lock()
            end
            self._gmWasLocked = nil
            RC._uiMoverActive = nil
            if GM and GM.buttons then
                for _, btn in pairs(GM.buttons) do
                    if btn and btn._moverGlow then btn._moverGlow:Hide() end
                end
            end
        end
        if self.acts then self.acts:Hide() end
        -- (nothing stays picked; the layouts list goes with the bar; a
        -- settings window opened from a box stays, on its own layer)
        self:ClearGroup()
        self:LiftConfig(false)
        if self.layoutsPanel then self.layoutsPanel:Hide() end
        self:ApplyKeys()
        self.undo, self.entry = {}, {}
        self.redo = {}
        self:RestoreHidden()

        self:DeactivatePreviews()

        -- (the boxes, the top bar and the grid fade away: THE CLOSING)
        local fading = self:PlayClosing()
        for frameKey, data in pairs(self.frames) do
            if data.anchor then
                data.anchor._hiddenName = nil
                if data.anchor.label then
                    data.anchor.label:SetText(data.displayName)
                end
                if not fading then
                    data.anchor:SetAlpha(1)
                    data.anchor:Hide()
                end
            end
        end
        if not fading and self.top then self.top:Hide() end

        if self.controlPanel then
            self.controlPanel:Hide()
        end

        if not fading then self:HideGrid() end

        -- After the previews are gone, so each bar repaints from its real
        -- state. Guarded: an error here must not leave _exiting set, or
        -- move mode could never be left again.
        local ok, err = pcall(self.LockOwnLocks, self)
        if not ok and RC.DebugPrint then
            RC:DebugPrint("Mover: lock pass failed: " .. tostring(err), "uimover")
        end

        if RC.SaveConfigurationToProfile then
            pcall(RC.SaveConfigurationToProfile, RC)
        end

        self._exiting = nil
    end

    function UM:RegisterAddonFrames()
        if not RC then return end

        if RC.RaidRoute and RC.RaidRoute.EnsureTrackerFrame and RC:FeatureOn("raid_route") then
            RC.RaidRoute:EnsureTrackerFrame()
        end

        if RC.EnsureMeshProgressBar then RC.EnsureMeshProgressBar() end
        if RC.EnsureWorldBuffMini then RC.EnsureWorldBuffMini() end
        if RC.EnsureGearSetPrompt and RC:FeatureOn("boss_gear_prompt") then RC.EnsureGearSetPrompt() end

        -- Frames their features make only when first needed: made now
        -- (hidden) for a feature that is on, so it can be placed before it
        -- ever shows. Only on the way into the mover, never at login.
        if self.isMoving then
            local db = RC.db or {}
            local function Make(label, fn, ...)
                if not fn then return end
                local ok, err = pcall(fn, ...)
                if not ok and RC.DebugPrint then
                    RC:DebugPrint("Mover: could not make " .. label .. ": " .. tostring(err), "uimover")
                end
            end
            if type(db.polarityMode) == "table" and db.polarityMode.enabled and RC:FeatureOn("polarity") then
                Make("polarityBar", RC.PolarityEnsureBar, RC)
            end
            local CS = RC.CharacterStats
            if CS and type(db.buffPushoffAlert) == "table" and db.buffPushoffAlert.enabled
               and RC:FeatureOn("buff_pushoff") then
                Make("buffPushoffAlert", CS.CreateBuffPushoffAlertFrame, CS)
            end
            if RC.SwapToast and RC.SwapToast.Ensure then
                Make("swapToast", RC.SwapToast.Ensure, RC.SwapToast)
            end
            if RC.AfterRaidBuffs and RC.AfterRaidBuffs.Enabled() then
                Make("afterRaidBuffs", RC.AfterRaidBuffs.Ensure)
            end
            if RC.consumablesChecker and RC.CreateConsumablesCheckerFrame then
                Make("consumablesChecker", RC.CreateConsumablesCheckerFrame, RC)
            end
            local sd = db.specDetection
            if not (type(sd) == "table" and sd.enabled == false) and RC.CreateSpecDisplayFrame then
                Make("specPopup", RC.CreateSpecDisplayFrame, RC)
            end
        end

        -- Frames bound to RC.Position in their own files.
        local function Bound(key, frame, label, point, x, y)
            if not frame then return end
            self:RegisterFrame(key, frame, label,
                {point = point, relPoint = point, x = x, y = y})
        end

        Bound("reminderFrame", RC.reminderFrame, "Reminder Alert", "CENTER", 0, 200)
        Bound("statsBar", RC.CharacterStats and RC.CharacterStats.barFrame, "Stats Bar", "TOP", 0, -5)
        Bound("ttkDisplay", RC.TTKDisplay and RC.TTKDisplay.ttkFrame, "TTK Display", "TOP", 0, -100)
        Bound("buffPushoffAlert", RC.CharacterStats and RC.CharacterStats.buffPushoffAlertFrame,
            "Buff Alert", "CENTER", 0, 150)
        Bound("consumablesChecker", RC.consumablesChecker and RC.consumablesChecker.frame,
            "Consumables Checker", "CENTER", 0, 0)
        Bound("consumablesHelper", RC.consumablesHelper and RC.consumablesHelper.frame,
            "Consumables Helper", "TOPLEFT", -200, -100)
        Bound("potionsBar", RC.potionsBar and RC.potionsBar.frame, "Potions Bar", "TOPLEFT", -10, -300)
        Bound("weaponsBar", RC.weaponsBar and RC.weaponsBar.frame, "Weapons Bar", "TOPLEFT", -10, -200)

        do
            local GM = RC.GearManager
            if GM and GM.buttons then
                -- Dock groups are rebuilt from the live tree each pass;
                -- their overlays are parked and reused (frames are never
                -- freed).
                self._spareAnchors = self._spareAnchors or {}
                for k, d in pairs(self.frames) do
                    if type(k) == "string"
                       and (k:find("^dockBtn") or k:find("^dockGrp")) then
                        if d.anchor then
                            d.anchor:Hide()
                            self._spareAnchors[k] = d.anchor
                        end
                        self.frames[k] = nil
                    end
                end
                for slot, btn in pairs(GM.buttons) do
                    local parentSlot = (GM.FindParentButton
                        and GM:FindParentButton(slot)) or slot
                    if btn and parentSlot == slot then
                        local group = { slot }
                        if GM.AddDockedChildren then
                            GM:AddDockedChildren(slot, group)
                        end
                        local nm = (GM.slotInfo and GM.slotInfo[slot]
                            and GM.slotInfo[slot].real)
                            or (slot == 999 and "Gear Set")
                            or ("Button " .. tostring(slot))
                        local label = (#group > 1)
                            and string.format(RCL["Gear Buttons: %s + %d docked"], nm, #group - 1)
                            or string.format(RCL["Gear Button: %s"], nm)
                        local capSlot = slot
                        self:RegisterFrame("dockGrp" .. slot, btn, label,
                            nil, function()
                                if GM.SaveDockGroup then
                                    GM:SaveDockGroup(capSlot)
                                end
                            end)
                        local ent = self.frames["dockGrp" .. slot]
                        if ent then
                            -- Keep the slot list, not two edge buttons: the box
                            -- is measured from every button in the group.
                            ent.groupSlots = group
                            ClampToContent(btn, group)
                        end
                    end
                end
            end
        end

        Bound("trinketBar", RC.trinketBar and RC.trinketBar.frame, "Trinket Bar", "TOPRIGHT", -10, -400)
        Bound("fastWeaponReminder", RC.fastWeaponReminder and RC.fastWeaponReminder.frame,
            "Weapon Reminder", "CENTER", 0, 100)
        Bound("battleShoutReminder", RC.battleShoutReminder and RC.battleShoutReminder.frame,
            "Battle Shout", "CENTER", 200, 0)
        Bound("trinketToggle", RC.trinketToggleButton, "Trinket Toggle", "CENTER", 200, -200)
        Bound("battleShoutPartyTracker", RC.battleShoutPartyTracker and RC.battleShoutPartyTracker.frame,
            "BS Party Tracker", "CENTER", 300, 100)
        Bound("raidBuffTracker", RC.raidBuffTracker and RC.raidBuffTracker.frame,
            "Raid Buff Tracker", "CENTER", 260, 140)
        Bound("bossDebuffTracker", RC.bossDebuffTracker and RC.bossDebuffTracker.frame,
            "Boss Debuff Tracker", "CENTER", 260, 20)
        Bound("bossNotes", RC.bossNotes and RC.bossNotes.frame, "Boss Notes", "CENTER", 0, 150)
        Bound("polarityBar", RC.polarityMode and RC.polarityMode.barFrame, "Polarity Bar", "CENTER", 0, 80)

        -- Frames that register themselves when made; made before the mover
        -- was up (login), their own call found nothing to register with.
        do
            local ess = RC.Essentials and RC.Essentials.Settings and RC.Essentials.Settings()
            if not (type(ess) == "table" and ess.enabled == false) then
                Bound("mustHaveAlert", _G.ReadycheckMustHaveAlert, nil, "CENTER", 0, 180)
            end
            Bound("swapToast", _G.ReadycheckSwapToast, nil, "CENTER", 0, 220)
        end

        -- The spec popup keeps its own numbers (Spec Detection > Position:
        -- its top middle from the top middle of the screen, in
        -- specDetection.look.x / .y), so its handle reads and saves those.
        local spec = RC.specDisplayFrame
        if spec then
            local function SpecLookStore()
                local d = RC.db
                if not d then return nil end
                if type(d.specDetection) ~= "table" then d.specDetection = {} end
                if type(d.specDetection.look) ~= "table" then d.specDetection.look = {} end
                return d.specDetection.look
            end
            local function Place()
                local L = (RC.SpecPopupLook and RC:SpecPopupLook()) or {}
                spec:ClearAllPoints()
                spec:SetPoint("TOP", UIParent, "TOP", L.x or 0, L.y or -150)
            end
            -- not while it is up for real: ShowSpecDisplay placed it
            if not spec:IsShown() then Place() end
            self:RegisterFrame("specPopup", spec, nil,
                { point = "TOP", relPoint = "TOP", x = 0, y = -150 },
                function(x, y)
                    local L = SpecLookStore()
                    if not L then return end
                    L.x, L.y = x, y
                    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
                end,
                { point = "TOP", relPoint = "TOP", onReset = function()
                    local L = SpecLookStore()
                    if L then L.x, L.y = nil, nil end
                    Place()
                    if RC.SaveConfigurationToProfile then RC:SaveConfigurationToProfile() end
                end })
        end

        -- the pieces' one scale: what was just registered follows it
        if RC.Screen and RC.Screen.Scale() ~= 1 then RC.Screen.Apply() end

        if RC.DebugPrint then
            local count = 0
            for _ in pairs(self.frames) do count = count + 1 end
            RC:DebugPrint("UIMover: Registered " .. count .. " frames", "uimover")
        end
    end

    C_Timer.After(2.5, function()
        UM:RegisterAddonFrames()
    end)

    if RC.DebugPrint then
        RC:DebugPrint("UIMover module initialized", "uimover")
    end
end

C_Timer.After(1, InitializeUIMover)

local _WRm = _G.Readycheck
if _WRm then
    _WRm._buildMarks = _WRm._buildMarks or {}
    _WRm._buildMarks["uimover"] = "mover-previews"
end
