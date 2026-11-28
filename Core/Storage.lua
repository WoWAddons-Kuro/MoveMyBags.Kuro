-- MoveMyBags.Kuro -- the database: contexts, the layout profile, the enable
-- switch, resets, and the per-bag position API.

local _, ns = ...
local L = ns.L

local core = ns.core
local S = ns.state
local LayoutProfile = core.LayoutProfile

local Containers = core.Containers
local FrameKey = core.FrameKey
local Place = core.Place
local Clamp = core.Clamp
local Request = core.Request
local Option = core.Option
local COMBINED_KEY = core.COMBINED_KEY

local _G = _G
local wipe = wipe

local DB_VERSION = 3   -- 2: positions per context; 3: a contexts table per Edit Mode layout profile

--------------------------------------------------------------------------
-- contexts and storage
--------------------------------------------------------------------------

-- Positions are kept per context: "default", "bank" (BankFrame shown) or
-- "merchant" (MerchantFrame shown). A context follows the default arrangement
-- until the first move in it, which copies the default; from then on it is
-- its own, and a reset there forgets the copy. The arrangement -- every
-- context together -- belongs to the active Edit Mode layout (the "layout
-- profile", Core/LayoutProfile.lua): MoveMyBagsKuroDB.profiles[layoutName].
-- Switching layouts in Edit Mode switches arrangements.
local CONTEXT_DEFAULT = "default"
local CONTEXT_BANK = "bank"
local CONTEXT_MERCHANT = "merchant"
core.CONTEXT_DEFAULT = CONTEXT_DEFAULT

S.context = CONTEXT_DEFAULT   -- the context the current pass is in
S.pos = nil                   -- its positions, as read; nil until ADDON_LOADED

-- The contexts table in use: the active layout profile's.
local function Contexts()
    if not MoveMyBagsKuroDB or not MoveMyBagsKuroDB.profiles then
        return nil
    end
    return LayoutProfile.Current()
end
core.Contexts = Contexts

-- Looked up by name on each call rather than captured, so a client without
-- one of these frames, or with a bag addon that replaced it, reads as "not
-- shown" rather than erroring at load.
local function FrameShown(name)
    local frame = _G[name]
    return frame ~= nil and frame.IsShown ~= nil and frame:IsShown() == true
end

local function CurrentContext()
    if not Option("contexts") then
        return CONTEXT_DEFAULT
    end
    if FrameShown("BankFrame") then
        return CONTEXT_BANK
    end
    if FrameShown("MerchantFrame") then
        return CONTEXT_MERCHANT
    end
    return CONTEXT_DEFAULT
end

-- Point `S.pos` at the positions this pass reads. False before the database
-- exists. Called at the start of anything that reads or writes a position,
-- since the context can change between two passes.
local function SelectContext()
    local contexts = Contexts()
    if not contexts then
        S.pos = nil
        return false
    end
    S.context = CurrentContext()
    S.pos = contexts[S.context] or contexts[CONTEXT_DEFAULT]
    return true
end
core.SelectContext = SelectContext

local function CopyPositions(from, into)
    for key, p in pairs(from) do
        into[key] = { x = p.x, y = p.y, h = p.h, w = p.w, s = p.s }
    end
    return into
end

-- The positions this pass may write: the context's own table, created as a
-- copy of the default arrangement the first time a context is written to.
-- Every write goes through here; `S.pos` may be the default table borrowed by
-- a context that is still following it.
local function WritablePositions()
    local contexts = Contexts()
    local own = contexts[S.context]
    if not own then
        own = CopyPositions(contexts[CONTEXT_DEFAULT], {})
        contexts[S.context] = own
    end
    S.pos = own
    return own
end
core.WritablePositions = WritablePositions

function core.ContextIsOwn()
    local contexts = Contexts()
    return contexts ~= nil and contexts[S.context] ~= nil
end

-- Anything standing in for the windows elsewhere (the Edit Mode
-- placeholders) re-reads the arrangement after a change made outside it.
local function NotifyArrangement()
    if ns.OnArrangementChanged then
        ns.OnArrangementChanged()
    end
end

-- A window we stood down on never gets a saved position applied, even if one is
-- left over in the database from before Blizzard took the job over.
local function SavedFor(frame)
    if frame.moveMyBagsKuro ~= "attached" then
        return nil
    end
    return S.pos[FrameKey(frame)]
end
core.SavedFor = SavedFor

-- Put one bag back where Blizzard's last layout pass wanted it. Blizzard keeps
-- laying out moved bags in the column as though they never left, so the
-- remembered slot is the gap the bag came out of -- no restack needed, and no
-- call into Blizzard's layout code from our tainted path.
local function ResetFrame(frame)
    local key = FrameKey(frame)
    if not S.pos or not S.pos[key] then
        return false
    end
    WritablePositions()[key] = nil
    local d = S.defaults[key]
    if d and frame:IsShown() then
        Place(frame, Clamp(frame, d.x, d.y))
    end
    return true
end
core.ResetFrame = ResetFrame

-- Put every shown window that has a saved position back on Blizzard's slot
-- *without* touching the database. For switching arrangements: the flush only
-- ever moves windows that are saved in the arrangement it is reading, so a
-- window moved under the old arrangement and unsaved in the new one would
-- otherwise stay where the old one left it.
local function ParkOnDefaults()
    for _, frame in ipairs(Containers()) do
        if frame:IsShown() and SavedFor(frame) then
            local d = S.defaults[FrameKey(frame)]
            if d then
                Place(frame, Clamp(frame, d.x, d.y))
            end
        end
    end
end
core.ParkOnDefaults = ParkOnDefaults

--------------------------------------------------------------------------
-- the saved variables
--------------------------------------------------------------------------

-- Drop anything a crash or a hand-edit could have left unusable.
local function ValidatePositions(flat)
    for key, p in pairs(flat) do
        if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then
            flat[key] = nil
        else
            -- The position is still good; just forget a size that is not one.
            for _, field in ipairs({ "h", "w", "s" }) do
                if p[field] ~= nil and type(p[field]) ~= "number" then
                    p[field] = nil
                end
            end
        end
    end
end

-- A contexts table: context name -> positions. The default context always
-- exists, so a read has somewhere to fall back to.
local function ValidateContexts(contexts)
    for ctx, flat in pairs(contexts) do
        if type(ctx) ~= "string" or type(flat) ~= "table" then
            contexts[ctx] = nil
        else
            ValidatePositions(flat)
        end
    end
    if type(contexts[CONTEXT_DEFAULT]) ~= "table" then
        contexts[CONTEXT_DEFAULT] = {}
    end
end

function core.InitDB()
    MoveMyBagsKuroDB = MoveMyBagsKuroDB or {}
    MoveMyBagsKuroDB.closeGaps = nil   -- the 1.0 toggle; "compact" below replaced it
    -- The behaviour toggles are true, false or absent; anything else is a
    -- hand-edit and reads as the default.
    for _, key in ipairs({ "snap", "compact", "layers", "contexts", "editmode", "enabled" }) do
        if type(MoveMyBagsKuroDB[key]) ~= "boolean" then
            MoveMyBagsKuroDB[key] = nil
        end
    end

    -- Kuro default: the windows are locked, so out of the box the bags are
    -- arranged in Edit Mode and nowhere else. Applied once per database
    -- (kuroDefaultsVersion), so a database carried over from the original
    -- addon's false default is switched over, and a player who then turns it
    -- off stays off.
    local KURO_DEFAULTS_VERSION = 1
    if (tonumber(MoveMyBagsKuroDB.kuroDefaultsVersion) or 0) < KURO_DEFAULTS_VERSION then
        MoveMyBagsKuroDB.locked = true
        MoveMyBagsKuroDB.kuroDefaultsVersion = KURO_DEFAULTS_VERSION
    end
    MoveMyBagsKuroDB.locked = MoveMyBagsKuroDB.locked == true

    -- Version 1 kept one flat table of positions. Version 2 kept one per
    -- context. Version 3 keeps a contexts table per layout profile; the old
    -- account-wide table is carried into the first profile Edit Mode reports
    -- (core.OnProfileChanged), and the named layouts and the per-character
    -- arrangement are dropped: the profiles replace all three.
    local version = tonumber(MoveMyBagsKuroDB.version) or 1
    if version < DB_VERSION and type(MoveMyBagsKuroDB.positions) == "table" then
        local old = MoveMyBagsKuroDB.positions
        if version < 2 then
            old = { [CONTEXT_DEFAULT] = old }
        end
        ValidateContexts(old)
        MoveMyBagsKuroDB._pendingMigration = old
    end
    MoveMyBagsKuroDB.positions = nil
    MoveMyBagsKuroDB.layouts = nil
    MoveMyBagsKuroDB.followlayouts = nil
    MoveMyBagsKuroDB.version = DB_VERSION
    if type(MoveMyBagsKuroDB._pendingMigration) ~= "table" then
        MoveMyBagsKuroDB._pendingMigration = nil
    end

    if type(MoveMyBagsKuroDB.profiles) ~= "table" then
        MoveMyBagsKuroDB.profiles = {}
    end
    for name, contexts in pairs(MoveMyBagsKuroDB.profiles) do
        if type(name) ~= "string" or type(contexts) ~= "table" then
            MoveMyBagsKuroDB.profiles[name] = nil
        else
            ValidateContexts(contexts)
        end
    end

    -- The per-character arrangement is gone; the table stays declared in the
    -- TOC so an old one is emptied rather than left behind.
    MoveMyBagsKuroCharDB = MoveMyBagsKuroCharDB or {}
    MoveMyBagsKuroCharDB.own = nil
    MoveMyBagsKuroCharDB.positions = nil

    LayoutProfile.Init(MoveMyBagsKuroDB.profiles, function() return { [CONTEXT_DEFAULT] = {} } end)
    LayoutProfile.OnChanged(core.OnProfileChanged)
    SelectContext()
end

--------------------------------------------------------------------------
-- resets
--------------------------------------------------------------------------

-- Forget this context's arrangement. The frames on screen are put back where
-- Blizzard's last layout had them, and the next pass re-opens the column. In
-- the default context that clears the positions; in any other it forgets the
-- context's own copy, so it goes back to following the default.
function core.ResetContext()
    if not SelectContext() then
        return
    end
    for _, frame in ipairs(Containers()) do
        ResetFrame(frame)
    end
    local contexts = Contexts()
    if S.context == CONTEXT_DEFAULT then
        wipe(contexts[CONTEXT_DEFAULT])
    else
        contexts[S.context] = nil
    end
    SelectContext()
    NotifyArrangement()
    Request()
end

-- Forget every context's arrangement.
function core.ResetAll()
    if not SelectContext() then
        return
    end
    for _, frame in ipairs(Containers()) do
        ResetFrame(frame)
    end
    local contexts = Contexts()
    for ctx in pairs(contexts) do
        contexts[ctx] = nil
    end
    contexts[CONTEXT_DEFAULT] = {}
    SelectContext()
    NotifyArrangement()
    Request()
end

--------------------------------------------------------------------------
-- the layout profile, the enable switch, the lock
--------------------------------------------------------------------------

-- The active Edit Mode layout's name, as the profile card and the status
-- report show it.
function core.ProfileName()
    return LayoutProfile.Name()
end

-- Edit Mode has switched layouts (or reported the first one after login):
-- the arrangement in use is now the new profile's. Windows moved under the
-- old profile are parked on Blizzard's slots first, the way a context change
-- is handled, so one the new profile does not mention ends up where Blizzard
-- puts it rather than where the old profile left it. The first resolve also
-- lands a pre-profile database's positions in that profile, once.
function core.OnProfileChanged(newName, oldName)
    if not MoveMyBagsKuroDB then
        return
    end
    if oldName == nil and MoveMyBagsKuroDB._pendingMigration then
        if not MoveMyBagsKuroDB.profiles[newName] then
            MoveMyBagsKuroDB.profiles[newName] = MoveMyBagsKuroDB._pendingMigration
            core.Print(L["positions migrated into layout profile '%s'."]:format(newName))
        end
        MoveMyBagsKuroDB._pendingMigration = nil
    end
    if S.pos then
        ParkOnDefaults()
    end
    SelectContext()
    NotifyArrangement()
    Request()
end

-- The whole addon's switch. False is honoured at load (MoveMyBags.Kuro.lua)
-- and nothing is hooked; changing it takes a reload, which the options page
-- arranges.
local function Enabled()
    return MoveMyBagsKuroDB == nil or MoveMyBagsKuroDB.enabled ~= false
end
core.Enabled = Enabled

function core.SetEnabled(on)
    if not MoveMyBagsKuroDB then
        return false
    end
    MoveMyBagsKuroDB.enabled = on == true
    return Enabled()
end

local function Locked()
    return MoveMyBagsKuroDB and MoveMyBagsKuroDB.locked == true
end
core.Locked = Locked

-- Saved positions still apply while locked; only dragging is off. The resets
-- stay available, since those take a deliberate modifier or command.
function core.SetLocked(lock)
    if not MoveMyBagsKuroDB then
        return false
    end
    MoveMyBagsKuroDB.locked = lock == true
    return Locked()
end

--------------------------------------------------------------------------
-- positions by key, for Edit Mode
--------------------------------------------------------------------------

-- The bag keys a window can carry: the backpack, the held bags, the reagent
-- bag where the client has one, the keyring where it has that (Classic, a
-- negative ID), and the combined window where it exists. Read from Blizzard's
-- constants; the fallback is four held bags.
local bagKeys = {}

function core.BagKeys()
    wipe(bagKeys)
    local last = NUM_TOTAL_BAG_FRAMES or NUM_BAG_FRAMES or 4
    for key = 0, last do
        bagKeys[#bagKeys + 1] = key
    end
    if type(KEYRING_CONTAINER) == "number" then
        bagKeys[#bagKeys + 1] = KEYRING_CONTAINER
    end
    if ContainerFrameCombinedBags then
        bagKeys[#bagKeys + 1] = COMBINED_KEY
    end
    return bagKeys
end

-- The three below act on the *default* context of the arrangement in use,
-- whatever context the player is in: Edit Mode arranges the field, not the
-- bank. They are the only way anything outside the core writes a position.
function core.GetPosition(key)
    local contexts = Contexts()
    return contexts and contexts[CONTEXT_DEFAULT][key] or nil
end

function core.SetPosition(key, x, y)
    local contexts = Contexts()
    if not contexts then
        return false
    end
    local flat = contexts[CONTEXT_DEFAULT]
    local saved = flat[key]
    if not saved then
        saved = {}
        flat[key] = saved
        -- The window's own size, from wherever it was last seen, so a restore
        -- can tell which edge the position means.
        local d = S.defaults[key]
        if d then
            saved.h, saved.w, saved.s = d.h, d.w, d.s
        end
    end
    saved.x, saved.y = x, y
    NotifyArrangement()
    Request()
    return true
end

function core.ClearPosition(key)
    local contexts = Contexts()
    if not contexts or not contexts[CONTEXT_DEFAULT][key] then
        return false
    end
    contexts[CONTEXT_DEFAULT][key] = nil
    -- The window, if open and in the default context, goes back to its slot
    -- the way a shift-right-click sends it: the flush places nothing that is
    -- no longer saved.
    if SelectContext() and S.context == CONTEXT_DEFAULT then
        local d = S.defaults[key]
        for _, frame in ipairs(Containers()) do
            if frame:IsShown() and FrameKey(frame) == key and d then
                Place(frame, Clamp(frame, d.x, d.y))
            end
        end
    end
    NotifyArrangement()
    Request()
    return true
end

function core.DefaultSlot(key)
    return S.defaults[key]
end
