-- MoveMyBags.Kuro -- the layout pass: snapshot every shown bag, give any bag
-- without a position one, settle a dropped window, then place every bag.
--
-- Every bag has a position of its own (SPECS/SPEC-EveryBagPositioned.md). The
-- first time a bag is shown with none, the position is seeded from where
-- Blizzard just laid it out; from then on the addon places it. Nothing here
-- models or replays Blizzard's column: the addon does not reason about a
-- column at all, which is what makes it the same on every flavour.

local _, ns = ...

local core = ns.core
local S = ns.state

local Fail = core.Fail
local Option = core.Option
local Containers = core.Containers
local FrameKey = core.FrameKey
local ScaleFactor = core.ScaleFactor
local ReadPos = core.ReadPos
local Place = core.Place
local Clamp = core.Clamp
local SelectContext = core.SelectContext
local SavedFor = core.SavedFor
local Seed = core.Seed
local EngageLayers = core.EngageLayers
local ApplyLevels = core.ApplyLevels
local SeatItems = core.SeatItems
local SNAP_DISTANCE = core.SNAP_DISTANCE

local UIParent = UIParent
local wipe = wipe

-- Contact is not overlap: two flush windows share an edge exactly, and the
-- arithmetic that put them there leaves the odd trailing bit behind.
local OVERLAP_EPSILON = 0.5

-- Moving a window clear of one neighbour can land it on another, so the search
-- runs again from wherever it got to. Bounded, because a crowded screen can
-- have no clear spot at all and a drop must not spin looking for one.
local OVERLAP_PASSES = 8

-- Reused across passes so a bag-heavy layout does not churn the allocator.
local order, snapX, snapY = {}, {}, {}

-- A bag window's height is ceil(slots / 4) rows, so it grows when the bag is
-- upgraded -- and the same bag ID can be a different size on another character.
-- Blizzard's bags are bottom-anchored and grow upward, which is right for a bag
-- parked low on the screen but wrong for one parked high: it would grow off the
-- top and be clamped back down, moving the window the player placed. So a bag
-- remembers how tall it was, and one sitting in the upper half of the screen
-- keeps its top edge instead of its bottom.
local function RestoreY(frame, saved)
    if type(saved.h) ~= "number" then
        return saved.y   -- stored before heights were recorded
    end

    -- The recorded height is the frame's own, not the scaled one: SetScale does
    -- not change GetHeight, so this moves only when the bag's row count does.
    -- Blizzard shrinking every bag must not be mistaken for a bag upgrade.
    local delta = frame:GetHeight() - saved.h
    if delta == 0 then
        return saved.y
    end

    local scale = ScaleFactor(frame)
    if saved.y + frame:GetHeight() * scale * 0.5 <= UIParent:GetHeight() * 0.5 then
        return saved.y   -- lower half: grow upward, the way Blizzard's own do
    end

    return saved.y - delta * scale
end

--------------------------------------------------------------------------
-- settling a dropped window: flush to its neighbours, never on top of one
--------------------------------------------------------------------------

-- Bag windows are opaque, so any overlap hides the window underneath, and a
-- window dropped squarely on another hides it completely. Two rules settle a
-- drop, in this order:
--
--   * snapping -- a drop landing within SNAP_DISTANCE of another window's edge,
--     or the screen's, aligns exactly flush to it, so a deliberate arrangement
--     does not end up a few pixels out;
--   * clearing -- a drop still overlapping a window moves to the nearest
--     position flush against one, so it ends up beside what it landed on rather
--     than over it.
--
-- Only the window just dropped ever moves. Nothing already parked shifts on its
-- own; that is the rule the rest of the addon is built on, and it is why the
-- search moves the one window the player still has hold of.

-- Where the placement loop at the end of Flush is about to put this frame, in
-- UIParent units. Shared with that loop so the two can never disagree. Every
-- frame in `order` has a saved position by the time this is called (the flush
-- seeds any that lacked one first); the snapshot is only a fallback for a
-- frame the seed could not write, such as one the addon stood down on.
local function FinalPosition(frame)
    local saved = SavedFor(frame)
    if saved then
        return Clamp(frame, saved.x, RestoreY(frame, saved))
    end
    return snapX[frame], snapY[frame]
end

-- The rects every other shown window is about to occupy. Measured once per
-- drop and reused between passes -- and read instead of the frames themselves,
-- so the search never walks Containers() from inside another iteration of it.
local rects, rectCount = {}, 0

local function AddRect(frame, x, y)
    local s = ScaleFactor(frame)
    rectCount = rectCount + 1
    local rect = rects[rectCount]
    if not rect then
        rect = {}
        rects[rectCount] = rect
    end
    rect.x, rect.y = x, y
    rect.w, rect.h = frame:GetWidth() * s, frame:GetHeight() * s
end

local function CollectRects(exclude)
    rectCount = 0
    for i = 1, #order do
        local frame = order[i]
        if frame ~= exclude then
            AddRect(frame, FinalPosition(frame))
        end
    end
end

-- The rects the other windows occupy *right now*, read from the frames rather
-- than from a snapshot. This is what a live drag settles against: mid-drag the
-- only honest answer is what the player can actually see on screen.
function core.CollectLiveRects(exclude)
    rectCount = 0
    for _, frame in ipairs(Containers()) do
        if frame ~= exclude and frame:IsShown() then
            local x, y = ReadPos(frame)
            if x then
                AddRect(frame, x, y)
            end
        end
    end
end

-- How much of the two ranges is shared. Zero or less when they only touch.
local function Span(aMin, aMax, bMin, bMax)
    local low = aMin > bMin and aMin or bMin
    local high = aMax < bMax and aMax or bMax
    return high - low
end

-- Total area a window at this position would hide. Summed rather than counted
-- so the search can still rank positions when a crowded screen offers no
-- completely clear one.
local function OverlapArea(x, y, width, height)
    local total = 0
    for i = 1, rectCount do
        local rect = rects[i]
        local px = Span(x, x + width, rect.x, rect.x + rect.w)
        if px > OVERLAP_EPSILON then
            local py = Span(y, y + height, rect.y, rect.y + rect.h)
            if py > OVERLAP_EPSILON then
                total = total + px * py
            end
        end
    end
    return total
end

-- Two ranges overlap, or come within the snap distance of touching.
local function Alongside(aMin, aMax, bMin, bMax)
    return aMin - SNAP_DISTANCE <= bMax and bMin - SNAP_DISTANCE <= aMax
end

-- Which alignments a neighbour may offer depends on how the two windows sit.
-- Overlapping on the other axis means they are face to face, and the only
-- alignment that means anything there is contact: this edge to that opposite
-- edge. Merely sitting near each other means they are side by side or stacked,
-- and the useful alignment is the shared gridline: left to left, top to top.
--
-- Offering both regardless is what makes a drop line its left edge up with a
-- window it is face to face with -- landing it squarely on top, which is exactly
-- what the clearing pass below would then have to undo.
--
-- A window on the far side of the screen offers nothing either way. Without
-- that rule a drop jumps to the edge of something it shares no rows or columns
-- with, which reads as the window moving for no reason.
--
-- X is settled first and Y judged against the result, so a window that has just
-- gone flush against a neighbour's side is then free to line its bottom edge up
-- with that neighbour's.
local function SnapPosition(frame, x, y)
    local s = ScaleFactor(frame)
    local width, height = frame:GetWidth() * s, frame:GetHeight() * s
    local best

    local function consider(edge, target)
        local delta = target - edge
        if math.abs(delta) <= SNAP_DISTANCE and (not best or math.abs(delta) < math.abs(best)) then
            best = delta
        end
    end

    best = nil
    consider(x, 0)
    consider(x + width, UIParent:GetWidth())
    for i = 1, rectCount do
        local rect = rects[i]
        local right, top = rect.x + rect.w, rect.y + rect.h
        if Span(y, y + height, rect.y, top) > OVERLAP_EPSILON then
            consider(x + width, rect.x)   -- our right edge to their left
            consider(x, right)            -- our left edge to their right
        elseif Alongside(y, y + height, rect.y, top) then
            consider(x, rect.x)           -- share a left edge
            consider(x + width, right)    -- share a right edge
        end
    end
    x = x + (best or 0)

    best = nil
    consider(y, 0)
    consider(y + height, UIParent:GetHeight())
    for i = 1, rectCount do
        local rect = rects[i]
        local right, top = rect.x + rect.w, rect.y + rect.h
        if Span(x, x + width, rect.x, right) > OVERLAP_EPSILON then
            consider(y + height, rect.y)  -- our top edge to their bottom
            consider(y, top)              -- our bottom edge to their top
        elseif Alongside(x, x + width, rect.x, right) then
            consider(y, rect.y)           -- share a bottom edge
            consider(y + height, top)     -- share a top edge
        end
    end

    return x, y + (best or 0)
end
core.SnapPosition = SnapPosition

-- Move a still-overlapping drop to the nearest position that hides nothing.
-- The candidates are the four flush positions around each window in the way --
-- left of it, right of it, below it, above it -- which is what makes the result
-- land against a neighbour rather than merely beside it. Candidates that would
-- put the window off screen are not offered, since a window you cannot reach is
-- worse than one you cannot read.
--
-- Nearest is measured from the drop, not from the last hop, so a chain of
-- pushes still ends up as close as it can to where the player aimed.
local function ClearOverlap(frame, x, y)
    local s = ScaleFactor(frame)
    local width, height = frame:GetWidth() * s, frame:GetHeight() * s
    if OverlapArea(x, y, width, height) <= 0 then
        return x, y
    end

    local maxX = UIParent:GetWidth() - width
    local maxY = UIParent:GetHeight() - height
    local dropX, dropY = x, y

    for _ = 1, OVERLAP_PASSES do
        local bestX, bestY, bestArea, bestMove

        local function consider(cx, cy)
            if cx < 0 or cx > maxX or cy < 0 or cy > maxY then
                return
            end
            local area = OverlapArea(cx, cy, width, height)
            local dcx, dcy = cx - dropX, cy - dropY
            local move = dcx * dcx + dcy * dcy
            if not bestArea or area < bestArea - OVERLAP_EPSILON
                or (area <= bestArea + OVERLAP_EPSILON and move < bestMove) then
                bestX, bestY, bestArea, bestMove = cx, cy, area, move
            end
        end

        for i = 1, rectCount do
            local rect = rects[i]
            consider(rect.x - width, y)
            consider(rect.x + rect.w, y)
            consider(x, rect.y - height)
            consider(x, rect.y + rect.h)
        end

        if not bestX then
            break
        end
        if bestArea <= 0 then
            return bestX, bestY
        end
        if bestX == x and bestY == y then
            break   -- the best on offer is where we already are
        end
        x, y = bestX, bestY
    end

    -- Nowhere on screen is clear: more windows than fit, or one wider than the
    -- screen. Leave the drop exactly where the player put it rather than move it
    -- somewhere arbitrary that is still overlapping.
    return dropX, dropY
end
core.ClearOverlap = ClearOverlap

-- Settle the window just dropped against the positions this pass is about to
-- produce. Runs once, on the flush that drop triggered; from then on the saved
-- position is the player's and is never revisited.
local function SettleDrop(frame)
    local saved = S.pos[FrameKey(frame)]
    if not saved or not Option("snap") then
        return
    end

    -- Not clamped here: a saved position is the player's, and the restore
    -- clamps it for display without rewriting it. Every alignment offered above
    -- is to an on-screen edge, and the clearing pass rejects any candidate that
    -- would put the window out of reach, so neither introduces one.
    CollectRects(frame)
    saved.x, saved.y = ClearOverlap(frame, SnapPosition(frame, saved.x, saved.y))
end

--------------------------------------------------------------------------
-- the flush
--------------------------------------------------------------------------

-- Returns true when the work is done, false to retry on the next frame.
local function Flush()
    if not SelectContext() then
        -- The layout hook is installed at login, so a layout pass can flag one
        -- of these before ADDON_LOADED has built the database. Drop the flag
        -- with the flush it belonged to rather than letting it apply to a
        -- later one, for the same reason the retry give-up does.
        S.blizzardLaidOut = false
        S.droppedFrame = nil
        return true
    end

    -- A drag that never gets its OnDragStop -- the window hidden from under it --
    -- would leave the marker set and make every later flush skip that window, so
    -- its saved position would stop being applied. The addon drives the drag
    -- itself, so IsDragging has nothing to say about it: the window still being
    -- on screen is the condition, and the drag updater checks the same thing.
    local dragging = S.dragging
    if dragging and not dragging:IsShown() then
        dragging = nil
        S.dragging = nil
        S.dragger:Hide()
    end

    wipe(order)
    wipe(snapX)
    wipe(snapY)

    local incomplete = false

    for _, frame in ipairs(Containers()) do
        -- A frame being dragged is following the cursor, and a layout pass can
        -- fire mid-drag: clicking a vendor or the bank while holding a bag runs
        -- OpenAllBagsMatchingContext. Its rect is then wherever the mouse
        -- happens to be, so it must not be snapshotted -- recording that as
        -- Blizzard's own slot breaks a reset for the bag. The drag updater owns
        -- that window's position until it is dropped; the flush leaves it be.
        if frame:IsShown() and frame ~= dragging then
            local x, y = ReadPos(frame)
            if x then
                order[#order + 1] = frame
                snapX[frame], snapY[frame] = x, y
            else
                -- Blizzard's layout pass is still in flight. Retry rather than
                -- snapshotting a rect that does not exist yet.
                incomplete = true
            end
        end
    end

    if incomplete then
        return false
    end

    -- Every bag is the addon's to place, which is the same ask as picking one
    -- up: the windows are layered. Re-asserted on every pass rather than only
    -- when the order changes, because Blizzard raises each window to the top
    -- of the strata as it generates it, which undoes the band on every open.
    -- Kuro: hook SetFrameLevel on every container before the band touches any
    -- of them, so the trace sees our own calls as well as Blizzard's.
    core.TraceAttach()
    if Option("layers") and #order > 0 then
        EngageLayers()
        ApplyLevels()
    end

    -- Every pass, layered or not: Blizzard rebuilds a window's item buttons
    -- each time it generates the window, and this is the first pass after.
    SeatItems()

    -- Remember where Blizzard wants each bag: the seed for a bag with no
    -- position yet, and where "Reset to Blizzard's slot" sends one. Only a
    -- pass following Blizzard's own layout may refresh it; on any other pass
    -- the bags are sitting where *we* put them.
    local fromBlizzard = S.blizzardLaidOut
    S.blizzardLaidOut = false
    if fromBlizzard then
        local defaults = S.defaults
        for i = 1, #order do
            local frame = order[i]
            local key = FrameKey(frame)
            local d = defaults[key]
            if not d then
                d = {}
                defaults[key] = d
            end
            d.x, d.y = snapX[frame], snapY[frame]
            -- The window's size and scale as last seen, for anything that has
            -- to stand in for the window while it is closed (Edit Mode).
            d.w, d.h, d.s = frame:GetWidth(), frame:GetHeight(), ScaleFactor(frame)
        end
    end

    -- Mid-drag, do the one thing that cannot wait -- re-anchoring the other
    -- windows to UIParent, so the bag being dragged cannot tow its followers --
    -- and hold every cached reading as it is. The drop brings its own
    -- Request(), which is the pass that gets to act on all of it.
    if dragging then
        for i = 1, #order do
            local frame = order[i]
            Place(frame, FinalPosition(frame))
        end
        return true
    end

    -- A bag shown with no position of its own takes one from where it is now,
    -- which after a Blizzard layout pass is Blizzard's slot -- and otherwise
    -- is wherever the last pass left it, which is the same place. Seed is a
    -- no-op for a window the addon stood down on.
    for i = 1, #order do
        local frame = order[i]
        if not SavedFor(frame) then
            Seed(frame, snapX[frame], snapY[frame])
        end
    end

    -- Settle a just-dropped window against everything else, then forget the
    -- drop: this is the one pass that is allowed to move it. Cleared even when
    -- the window is no longer eligible -- closed between the drop and this pass,
    -- or reset out from under it -- so a stale marker cannot move a later drop.
    local drop = S.droppedFrame
    S.droppedFrame = nil
    if drop and snapX[drop] and SavedFor(drop) then
        SettleDrop(drop)
    end

    -- Place every bag. Re-anchoring each to UIParent breaks Blizzard's
    -- bag-to-bag chain, so no bag can tow another, and a later Blizzard layout
    -- pass (which re-anchors them to each other again) is undone by the flush
    -- that pass triggers.
    for i = 1, #order do
        local frame = order[i]
        Place(frame, FinalPosition(frame))
    end

    return true
end

-- Flush retries when a shown bag has no rect yet, which normally lasts a single
-- frame while Blizzard's layout lands. If one never acquires a rect -- another
-- addon clearing its points, a reparent gone wrong -- an unbounded retry would
-- run this OnUpdate every frame for the rest of the session, which is a
-- permanent framerate cost with nothing to trace it back to. Give up after a
-- second and wait: the next bag open, drag or reset tries again.
local RETRY_SECONDS = 1

S.flusher:SetScript("OnUpdate", function(self, elapsed)
    if S.broken then
        self:Hide()
        return
    end

    local ok, done = pcall(Flush)
    if not ok then
        -- Drop the pass, flags and all, the way the retry give-up does: a
        -- pending layout flag or drop marker must not outlive the pass that
        -- raised it. The stand-down, if this is the error that triggers it,
        -- has already hidden this frame.
        S.retrying = 0
        S.blizzardLaidOut = false
        S.droppedFrame = nil
        self:Hide()
        Fail(done)
        return
    end
    if done then
        S.retrying = 0
        self:Hide()
        return
    end

    S.retrying = S.retrying + (elapsed or 0)
    if S.retrying >= RETRY_SECONDS then
        -- Abandoning the flush has to drop the pending-layout flag too. Flush()
        -- only clears it once it gets past the retry check, so leaving it set
        -- here would make the *next* flush -- typically one a drag triggered --
        -- believe it follows a Blizzard layout pass, and record the position the
        -- bag was just dropped on as Blizzard's own slot.
        --
        -- The pending drop goes with it. Settling belongs to the flush the drop
        -- asked for; carrying the marker into some later pass would shuffle a
        -- window the player parked a while ago against a layout they never
        -- dropped it into.
        S.retrying = 0
        S.blizzardLaidOut = false
        S.droppedFrame = nil
        self:Hide()
    end
end)