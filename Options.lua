-- MoveMyBags.Kuro -- the product surface: the Settings panel page, the
-- keybinding, and the addon-compartment entry.
--
-- The page is a canvas (Settings.RegisterCanvasLayoutCategory) in the GotJunk
-- style -- our own scroll frame, Section / Check helpers -- rather than
-- Blizzard's vertical layout, whose checkbox template clips long labels to
-- '...'. SPECS/SPEC-OptionsRework-LayoutProfiles.md. A client without the
-- Settings API falls back to InterfaceOptions_AddCategory; everything the
-- page controls is also a slash command.
--
-- The Enable switch cannot be applied in place (hooksecurefunc has no undo),
-- so toggling it shows a red banner at the bottom of the page with a Reload
-- UI button, and closing Settings with it pending reloads (the
-- VelocityFrameStyle pattern).

local ADDON, ns = ...
local L = ns.L
local api = ns.api

local PREFIX = "|cff33ff99MoveMyBags.Kuro|r: "
local COMMAND = "|cffffff78%s|r"

local function Print(msg)
    print(PREFIX .. msg)
end

--------------------------------------------------------------------------
-- keybinding
--------------------------------------------------------------------------

BINDING_HEADER_MOVEMYBAGSKURO = "MoveMyBags.Kuro"
BINDING_NAME_MoveMyBagsKuro_TOGGLE_LOCK = L["Lock or unlock bag windows"]

-- Global, because Bindings.xml and the compartment call it by name. Prints
-- the new state, since a keybind gives no other feedback.
function MoveMyBagsKuro_ToggleLock()
    if not api.IsReady() then
        return
    end
    if not api.Enabled() then
        Print(L["MoveMyBags.Kuro is disabled; enable it in the options."])
        return
    end
    local locked = api.SetLocked(not api.IsLocked())
    if locked then
        Print(L["bags locked. %s to move them again."]:format(COMMAND:format("/mmbk unlock")))
    else
        Print(L["bags unlocked."])
    end
    if ns.RefreshOptions then
        ns.RefreshOptions()
    end
end

--------------------------------------------------------------------------
-- settings page
--------------------------------------------------------------------------

local optionsFrame, optionsCategory
local widgets = {}          -- everything with an .Update, refreshed on show
local reloadNeeded = false
local reloadBanner

local function RefreshAll()
    for _, w in ipairs(widgets) do
        if w.Update then w:Update() end
    end
    if reloadBanner then reloadBanner:SetShown(reloadNeeded) end
end
ns.RefreshOptions = RefreshAll

local function RequestReload()
    reloadNeeded = true
    if reloadBanner then reloadBanner:Show() end
end

if StaticPopupDialogs then
    StaticPopupDialogs["MOVEMYBAGSKURO_CLEAR_ALL"] = {
        text = L["Clear ALL MoveMyBags.Kuro data?\n\nEvery saved bag position in every layout profile and every setting is removed, the addon is disabled, and the UI reloads."],
        button1 = L["Clear and disable"],
        button2 = CANCEL or "Cancel",
        OnAccept = function()
            MoveMyBagsKuroDB = { enabled = false }
            MoveMyBagsKuroCharDB = nil
            ReloadUI()
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        showAlert = true,
        preferredIndex = 3,
    }
end

local function CreateOptions()
    if optionsFrame then return end
    optionsFrame = CreateFrame("Frame", "MoveMyBagsKuroOptions", UIParent)
    optionsFrame.name = "MoveMyBags.Kuro"
    optionsFrame:Hide()

    local scroll = CreateFrame("ScrollFrame", "MoveMyBagsKuroOptionsScroll", optionsFrame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 0, -4); scroll:SetPoint("BOTTOMRIGHT", -28, 4)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(620, 900)
    scroll:SetScrollChild(content)
    scroll:SetScript("OnSizeChanged", function(_, w) content:SetWidth(math.max(620, w)) end)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local max = self:GetVerticalScrollRange()
        self:SetVerticalScroll(math.max(0, math.min(max, self:GetVerticalScroll() - delta * 40)))
    end)

    local title = content:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16); title:SetText("MoveMyBags.Kuro")
    local sub = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6); sub:SetWidth(560); sub:SetJustifyH("LEFT")
    sub:SetText(L["Drag World of Warcraft's bag windows anywhere -- the separate ones and the combined one -- and they stay there. Every bag has its own position, kept per Edit Mode layout; the first time a bag is opened it takes Blizzard's spot and is yours from then on. Drag a window by its frame, its title bar or its bag icon (hold Shift on the icon where it opens a menu), or arrange them in Edit Mode."])

    local BOX_W, PAD = 580, 10
    local last, lastDy = sub, -14
    local function Place(w, dy, dx) w:SetPoint("TOPLEFT", last, "BOTTOMLEFT", dx or 0, dy or lastDy); last = w; lastDy = -6 end

    -- Check(parent, label, tip, getter, setter): full-width label, never clipped.
    local function Check(parent, label, tip, getter, setter)
        local cb = CreateFrame("CheckButton", nil, parent, "InterfaceOptionsCheckButtonTemplate")
        cb.Text:SetText(label)
        cb.tooltipText = tip
        cb:SetScript("OnClick", function(self) setter(self:GetChecked() and true or false) end)
        cb.Update = function(self) self:SetChecked(getter() and true or false) end
        widgets[#widgets + 1] = cb
        return cb
    end

    local function Button(parent, text, width, onClick)
        local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        b:SetSize(width, 22); b:SetText(text); b:SetScript("OnClick", onClick)
        return b
    end

    local function Note(parent, text)
        local fs = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        fs:SetWidth(BOX_W - 2 * PAD - 8); fs:SetJustifyH("LEFT"); fs:SetText(text)
        return fs
    end

    local function Section(header)
        local box = CreateFrame("Frame", nil, content, BackdropTemplateMixin and "BackdropTemplate" or nil)
        box:SetWidth(BOX_W)
        if box.SetBackdrop then
            box:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
            box:SetBackdropColor(0, 0, 0, 0.25); box:SetBackdropBorderColor(0.6, 0.6, 0.6, 0.6)
        end
        local h = box:CreateFontString(nil, "ARTWORK", "GameFontNormal"); h:SetPoint("TOPLEFT", PAD, -PAD); h:SetText(header)
        box.inner_last, box.inner_h = h, PAD + 14
        function box:Add(w, height, dy, dx)
            dy = dy or -6
            w:SetPoint("TOPLEFT", self.inner_last, "BOTTOMLEFT", dx or 0, dy)
            self.inner_last, self.inner_h = w, self.inner_h - dy + height
            return w
        end
        function box:Finish() self:SetHeight(self.inner_h + PAD) end
        Place(box, -14)
        return box
    end

    -- Headline switches ------------------------------------------------------
    Place(Check(content, L["Enable MoveMyBags.Kuro"],
        L["Untick to hand the bag windows back to Blizzard entirely. Saved positions are kept. Takes effect after the interface reloads (a Reload button appears at the bottom of the page, and the UI reloads when you close Settings)."],
        api.Enabled, function(v) api.SetEnabled(v); RequestReload() end), -14)
    Place(Check(content, L["Lock bag windows"],
        L["Stops bag windows being dragged. Saved positions still apply, and the resets still work."],
        api.IsLocked, function(v) api.SetLocked(v) end))

    -- A mirror of Blizzard's own "Use combined bags" setting (the combinedBags
    -- CVar; its container code reacts via USE_COMBINED_BAGS_CHANGED), here so
    -- the two bag modes can be switched from the same page their positions
    -- are kept on. WoW Forever only (owner 2026-11-28): the switch lives in a
    -- different menu there, and the other clients have Blizzard's within reach.
    local IsForever = WOW_PROJECT_ID ~= nil and WOW_PROJECT_CAMELOT ~= nil and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT
    local haveCVar = C_CVar and C_CVar.GetCVar and C_CVar.GetCVar("combinedBags") ~= nil
    if IsForever and haveCVar then
        local mirror = Check(content, L["Use combined bags (Blizzard setting)"],
            L["The same switch as Blizzard's: one window for every bag instead of one window per bag. Changes the game's own setting."],
            function() return GetCVarBool("combinedBags") end,
            function(v) SetCVar("combinedBags", v and "1" or "0") end)
        -- Blizzard's bag menu can flip it too; keep the box honest while shown.
        mirror:RegisterEvent("USE_COMBINED_BAGS_CHANGED")
        mirror:SetScript("OnEvent", function(self) self:Update() end)
        Place(mirror)
    end

    -- Layout Profile -------------------------------------------------------------
    local lp = Section(L["Layout Profile"])
    local lpStatus = Note(lp, "")
    lpStatus.Update = function(self)
        local name = tostring(api.ProfileName())
        local pending = api.ProfileResolved() and "" or ("  |cff808080" .. L["(not yet reported by Edit Mode)"] .. "|r")
        self:SetText(L["Layout:"] .. " |cffffffff" .. name .. "|r" .. pending)
    end
    widgets[#widgets + 1] = lpStatus
    lp:Add(lpStatus, 14, -8, 4)
    lp:Add(Note(lp, L["Bag positions are stored per Edit Mode layout. Switch layouts in Edit Mode and the bags follow; a new layout starts from a copy of the one it was created from."]), 28, -6, 4)
    lp:Add(Button(lp, L["Open Edit Mode"], 160, function() api.OpenEditMode() end), 22, -8, 4)
    lp:Finish()

    -- Behaviour ------------------------------------------------------------------
    local bh = Section(L["Behaviour"])
    local function Behaviour(key, label, tip, dy)
        bh:Add(Check(bh, label, tip,
            function() return api.Option(key) end,
            function(v) MoveMyBagsKuroDB[key] = v; api.Request() end), 26, dy)
    end
    Behaviour("snap", L["Windows magnetize together while dragging (when unlocked)"],
        L["A window you drag clicks flush against its neighbours and slides around them instead of over them. "
            .. "Off, it goes exactly where the cursor puts it."], -10)
    Behaviour("layers", L["Keep the window you are using in front"],
        L["Each window sits on its own layer, and the one you pick up or click comes to the front. "
            .. "Off, the windows are drawn in whatever order the client has them."])
    Behaviour("contexts", L["Separate arrangements at the bank and at a merchant"],
        L["Blizzard lays the bags out differently beside the bank, and both the bank and a merchant open every bag. "
            .. "On, each place remembers its own arrangement once you move a bag there, and follows your usual one "
            .. "until you do. Off, one arrangement is used everywhere."])
    Behaviour("editmode", L["Show the bag windows in Edit Mode"],
        L["A placeholder for each bag appears in Edit Mode, at the bag's position, and can be dragged like any other "
            .. "part of the UI. Off, Edit Mode leaves the bags alone."])
    Behaviour("openall", L["Open and close all bags together"],
        L["Opening any bag opens them all, and closing any bag closes them all, so a bag parked across the screen "
            .. "is never left behind. Off, each bag opens and closes on its own, as Blizzard has it."])
    bh:Finish()

    -- Reset ----------------------------------------------------------------------
    local rs = Section(L["Reset"])
    local row = CreateFrame("Frame", nil, rs); row:SetSize(BOX_W - 2 * PAD, 22)
    local resetProfile = Button(row, L["Reset this profile"], 170, function()
        api.ResetAll()
        Print(L["all bag positions reset for layout profile '%s'."]:format(tostring(api.ProfileName())))
    end)
    resetProfile:SetPoint("LEFT", 4, 0)
    local clearAll = Button(row, L["Clear all data and disable..."], 200, function()
        if StaticPopup_Show then StaticPopup_Show("MOVEMYBAGSKURO_CLEAR_ALL") end
    end)
    clearAll:SetPoint("LEFT", resetProfile, "RIGHT", 8, 0)
    rs:Add(row, 22, -10)
    rs:Add(Note(rs, L["Reset this profile puts every bag window back on Blizzard's slot, in every context and both bag modes, for the active layout profile only. Clear all data removes every profile and every setting, disables the addon and reloads."]), 28, -6, 4)
    rs:Finish()

    -- Reload banner, pinned to the page bottom, over the scroll frame.
    reloadBanner = CreateFrame("Frame", nil, optionsFrame)
    reloadBanner:SetHeight(44)
    reloadBanner:SetPoint("BOTTOMLEFT", optionsFrame, "BOTTOMLEFT", 0, 0)
    reloadBanner:SetPoint("BOTTOMRIGHT", optionsFrame, "BOTTOMRIGHT", 0, 0)
    reloadBanner:SetFrameLevel(optionsFrame:GetFrameLevel() + 20)
    local bg = reloadBanner:CreateTexture(nil, "BACKGROUND"); bg:SetAllPoints(); bg:SetColorTexture(0.6, 0.1, 0.1, 0.85)
    local msg = reloadBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlight"); msg:SetPoint("LEFT", 16, 0)
    msg:SetText(L["MoveMyBags.Kuro was enabled or disabled. The interface needs to reload for it to take effect."])
    local reloadBtn = Button(reloadBanner, L["Reload UI"], 120, function() ReloadUI() end)
    reloadBtn:SetPoint("RIGHT", -16, 0)
    reloadBanner:Hide()
    -- OnHide fires when Settings closes AND when switching category; only the
    -- former reloads. Checked a frame later, because a category switch hides
    -- this page before the next one shows.
    optionsFrame:HookScript("OnHide", function()
        if not reloadNeeded then return end
        C_Timer.After(0, function()
            if reloadNeeded and not (SettingsPanel and SettingsPanel:IsShown())
                and not (InterfaceOptionsFrame and InterfaceOptionsFrame:IsShown()) then
                ReloadUI()
            end
        end)
    end)

    optionsFrame:SetScript("OnShow", function()
        RefreshAll()
        local top, bottom = content:GetTop(), last:GetBottom()
        if top and bottom then content:SetHeight(top - bottom + 60) end
    end)

    if Settings and Settings.RegisterCanvasLayoutCategory then
        optionsCategory = Settings.RegisterCanvasLayoutCategory(optionsFrame, "MoveMyBags.Kuro")
        Settings.RegisterAddOnCategory(optionsCategory)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(optionsFrame)
    end
end

local function OpenSettings()
    if optionsCategory and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(optionsCategory:GetID())
        return true
    elseif optionsFrame and InterfaceOptionsFrame_OpenToCategory then
        InterfaceOptionsFrame_OpenToCategory(optionsFrame)
        InterfaceOptionsFrame_OpenToCategory(optionsFrame)
        return true
    end
    Print(L["options are not available on this client."])
    return false
end

ns.OpenSettings = OpenSettings

-- The core calls this after it has built the database on ADDON_LOADED. Both
-- files are loaded by then, whichever order the events arrive in.
ns.OnDatabaseReady = CreateOptions

--------------------------------------------------------------------------
-- addon compartment
--------------------------------------------------------------------------

function MoveMyBagsKuro_OnCompartmentClick(_, buttonName)
    if buttonName == "RightButton" then
        MoveMyBagsKuro_ToggleLock()
    else
        OpenSettings()
    end
end

function MoveMyBagsKuro_OnCompartmentEnter(_, button)
    if not GameTooltip then
        return
    end
    GameTooltip:SetOwner(button, "ANCHOR_LEFT")
    GameTooltip:SetText("MoveMyBags.Kuro")
    if not api.Enabled() then
        GameTooltip:AddLine(L["Disabled"], 1, 0.3, 0.3)
    elseif api.IsReady() then
        GameTooltip:AddLine(api.IsLocked() and L["Windows are locked"] or L["Windows are unlocked"], 1, 1, 1)
    end
    GameTooltip:AddLine(L["Left-click: options. Right-click: lock or unlock."], 0.8, 0.8, 0.8, true)
    GameTooltip:AddLine(L["Drag a window by its frame, its title bar or its bag icon to move it. "
        .. "Put one back from Edit Mode, or all of them from the options."], 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end

function MoveMyBagsKuro_OnCompartmentLeave()
    if GameTooltip then
        GameTooltip:Hide()
    end
end

-- Not strictly needed, but it keeps luacheck honest about what this file
-- defines and lets a test confirm the name the TOC points at exists.
ns.compartment = {
    click = MoveMyBagsKuro_OnCompartmentClick,
    enter = MoveMyBagsKuro_OnCompartmentEnter,
    leave = MoveMyBagsKuro_OnCompartmentLeave,
    addon = ADDON,
}