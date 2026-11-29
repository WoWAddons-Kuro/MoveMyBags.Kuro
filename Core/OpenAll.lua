-- MoveMyBags.Kuro -- "Open and close all bags together": opening any bag opens
-- them all, closing any bag closes them all (SPECS/SPEC-EveryBagPositioned.md).
--
-- With every bag parked where the player put it, a bag opened on its own can
-- sit alone across the screen from the rest; this keeps the set together.
--
-- Post-hooks only (hooksecurefunc), and the follow-up open/close runs on the
-- next frame, never inside Blizzard's call stack -- the same rule the layout
-- flush lives by. Verified against the UI source for both flavours
-- (_ref/blizzard/classic_era/ContainerFrame_Shared.lua, _ref/blizzard/forever/
-- ContainerFrame.lua): ToggleBag(id), OpenBag(id, force), CloseBag(id),
-- OpenBackpack(), CloseBackpack() and IsBagOpen(id) are globals on both.
-- Classic's OpenAllBags() returns early when ANY bag is already open, so the
-- bags that are still closed are opened one by one with OpenBag rather than
-- through it. On Mainline in combined-bags mode there is one window and
-- nothing to link; the hooks stand aside while that mode is on.

local _, ns = ...

local core = ns.core
local S = ns.state

local Guarded = core.Guarded
local Option = core.Option

local pending = false    -- a follow-up is already queued for this frame

-- The bank and a merchant open every bag themselves (BANKFRAME_OPENED /
-- MERCHANT_SHOW -> OpenAllBags), so there is nothing here to add while
-- either is up -- and calling OpenBag/CloseBag from addon code during the
-- bank's own open/close sequence is the one place this file could taint a
-- secure frame. A blank, unclickable bank window on Forever (owner,
-- 2026-11-28, not reproduced) has exactly that signature, so these hooks
-- stand aside whenever either frame is shown.
local function SecureBagOwnerShown()
    local bank, merchant = _G.BankFrame, _G.MerchantFrame
    return (bank and bank.IsShown and bank:IsShown())
        or (merchant and merchant.IsShown and merchant:IsShown()) or false
end

local function Active()
    if not core.Enabled() or S.standDown or S.broken or not Option("openall") or SecureBagOwnerShown() then
        return false
    end
    -- Mainline combined mode: one window, nothing to keep together.
    if ContainerFrameSettingsManager and ContainerFrameSettingsManager.IsUsingCombinedBags
        and ContainerFrameSettingsManager:IsUsingCombinedBags() then
        return false
    end
    return type(IsBagOpen) == "function" and type(OpenBag) == "function" and type(CloseBag) == "function"
end

local function LastBag()
    return NUM_BAG_FRAMES or 4
end

-- Bag IDs 0..NUM_BAG_FRAMES: the backpack and the held bags. The reagent bag
-- (Mainline, NUM_TOTAL_BAG_FRAMES) and the keyring (Classic, negative) are
-- deliberately not in the set: Blizzard's own ToggleAllBags leaves them alone
-- too, and a player opens those on purpose.
local function CountOpen()
    local open, total = 0, 0
    for id = 0, LastBag() do
        -- A bag slot with no bag in it cannot open; it is not "closed".
        if id == 0 or (C_Container and C_Container.GetContainerNumSlots(id) or 0) > 0 then
            total = total + 1
            if IsBagOpen(id) then
                open = open + 1
            end
        end
    end
    return open, total
end

local function OpenRest()
    for id = 0, LastBag() do
        if not IsBagOpen(id) and (id == 0 or (C_Container and C_Container.GetContainerNumSlots(id) or 0) > 0) then
            if id == 0 and type(OpenBackpack) == "function" then
                OpenBackpack()
            else
                OpenBag(id)
            end
        end
    end
end

local function CloseRest()
    for id = 0, LastBag() do
        if IsBagOpen(id) then
            if id == 0 and type(CloseBackpack) == "function" then
                CloseBackpack()
            else
                CloseBag(id)
            end
        end
    end
end

-- Decided a frame after the call that triggered it, once Blizzard has
-- finished whatever that call was doing: if the set is now split, finish the
-- move in the direction the player started. Opened one -> open the rest;
-- closed one -> close the rest. A set that is all-open or all-closed is left
-- alone, which is also what makes ToggleAllBags and the bank/merchant
-- (which open everything themselves) pass straight through.
local function Reconcile(direction)
    pending = false
    if not Active() then
        return
    end
    local open, total = CountOpen()
    if open == 0 or open == total then
        return
    end
    if direction == "open" then
        OpenRest()
    else
        CloseRest()
    end
end

local function Queue(direction)
    if pending or not Active() then
        return
    end
    pending = true
    C_Timer.After(0, Guarded(function() Reconcile(direction) end))
end

-- The direction is read from the bag the call was about, after the call:
-- ToggleBag(id) may have opened or closed it.
local function AfterToggle(id)
    if type(id) ~= "number" or id < 0 or id > LastBag() then
        return
    end
    Queue(IsBagOpen(id) and "open" or "close")
end

local hooked = false

function core.HookOpenAll()
    if hooked then
        return
    end
    hooked = true
    if type(ToggleBag) == "function" then
        hooksecurefunc("ToggleBag", Guarded(AfterToggle))
    end
    if type(ToggleBackpack) == "function" then
        hooksecurefunc("ToggleBackpack", Guarded(function() AfterToggle(0) end))
    end
    if type(OpenBag) == "function" then
        hooksecurefunc("OpenBag", Guarded(function(id) if type(id) == "number" and id >= 0 and id <= LastBag() then Queue("open") end end))
    end
    if type(OpenBackpack) == "function" then
        hooksecurefunc("OpenBackpack", Guarded(function() Queue("open") end))
    end
    if type(CloseBag) == "function" then
        hooksecurefunc("CloseBag", Guarded(function(id) if type(id) == "number" and id >= 0 and id <= LastBag() then Queue("close") end end))
    end
    if type(CloseBackpack) == "function" then
        hooksecurefunc("CloseBackpack", Guarded(function() Queue("close") end))
    end
end