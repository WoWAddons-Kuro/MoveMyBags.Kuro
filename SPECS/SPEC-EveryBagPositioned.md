# MoveMyBags.Kuro -- every bag has a position; there is no stack

Owner decision 2026-11-28, superseding the "stack object" draft that briefly lived in this file:
*"When our addon is enabled, we just force-position ALL bags and there is no more stack. Enable
dragging bags by default. Add a checkbox 'always open all bags together' so opening any bag opens all
bags."*

Status: **APPROVED 2026-11-28** (see Decisions). Supersedes the stack-object draft.

## Why

The inherited model treats Blizzard's column as the resting state and only overrides bags the player
moved, closing the hole they leave by *replaying Blizzard's placement loop* (`Core\Layout.lua`
`Reflow` / `ModelMatches`). On Classic Era the replay never matches Blizzard's
`UpdateContainerFrameAnchors` (`_ref\blizzard\classic_era\ContainerFrame_Shared.lua:998`: open-order
iteration, `VISIBLE_CONTAINER_SPACING` accounting, down-scaling near the bank), so compaction stands
down and Blizzard re-stacks the remaining bags straight through a moved one. Modelling Blizzard is
fragile by construction. Owning every position is not.

The addon is now opt-in (the **Enable** switch, `SPEC-OptionsRework-LayoutProfiles.md`), so the old
"never moved a window: Blizzard's behaviour completely unmodified" promise is already kept by Enable=off.
Enabled means: *the addon places the bags.* All of them.

## The model

| Term | Meaning |
|---|---|
| `MMBK_BagPosition` | `{ x, y, h, w, s }` per bag key, per context, per layout profile -- today's record, unchanged. |
| Seeding | A shown bag with **no** `MMBK_BagPosition` gets one written from where Blizzard just laid it out (the `S.defaults` snapshot the flush already takes). From then on it is the addon's. |
| Placing | Every flush places **every** shown, attached bag at its `MMBK_BagPosition` (clamped), re-anchored to UIParent so Blizzard's bag-to-bag chain is broken. No compaction, no reflow, no default slot. |
| Reset | Deletes positions. The next time the bag is shown, Blizzard lays it out and it is re-seeded there. |
| Combined window (Forever) | Just another key (`COMBINED_KEY`), as today. |

Invariant: **the addon never replays or verifies Blizzard's layout, and never reasons about a column.**

### What "Blizzard's slot" still means

`S.defaults` (where Blizzard last put each bag) is kept for exactly two things: seeding a bag with no
position, and the Edit Mode card's *Reset Position* (library button) / Shift-right-click, which delete
the position and re-seed. Nothing else reads it. `ParkOnDefaults` (used on context and profile switches
to park windows the old arrangement moved) becomes unnecessary: the new arrangement places every bag
anyway, and a bag the new arrangement has no position for is seeded on the spot.

### Drag

- **Dragging is on by default**: `locked` defaults to **false** (Kuro default flips back; `KURO_DEFAULTS_VERSION` 2 applies it once to existing databases).
- Drop writes the position. The two "this was not really a move" rules in `Drag.lua` `OnDragStop` (nudge within `SNAP_TOLERANCE` of the start / of Blizzard's slot) collapse to one: a drop within tolerance of where the bag started is put back where it started and nothing is written. Landing on Blizzard's slot is no longer special, because there is no "unmoved" state to return to.
- `snap` (magnetise) and `layers` are unchanged and apply to every bag.

### Always open all bags together

New option `openall` (default **on**): opening any bag opens them all, so a bag parked across the
screen is never left closed while the rest open. Implementation: `hooksecurefunc("ToggleBag", ...)`
and `hooksecurefunc("OpenBag", ...)` -> if the result is that some but not all bags are shown, call
`OpenAllBags()` next frame (never inside Blizzard's call stack: same rule as the flush). Closing one
bag closes all (`CloseBag` -> `CloseAllBags()` next frame) so the pair stays symmetric; the
Backpack's close button and `B` behave as they always did. Bank/merchant already open every bag.
Out of combat only for the *close* side? No -- `OpenAllBags`/`CloseAllBags` are not protected; no gate.

Classic note: `ToggleBag`, `OpenBag`, `CloseBag`, `OpenAllBags`, `CloseAllBags` are globals on every
flavour (`ContainerFrame_Shared.lua` / Mainline `ContainerFrame.lua`). `ToggleBackpack` routes through
`ToggleBag(0)` on both. Verified against `_ref\blizzard\*` before M3 (contract check).

### Edit Mode

- One card per bag, as today. A bag with no position shows at `S.defaults` if seen, else no card (the
  seed-on-enter flash from `479b765` stays and now also *writes* positions, so after the first Edit Mode
  visit every bag has one).
- *Put back* -> renamed **Reset to Blizzard's slot**: deletes the position; card jumps to `S.defaults`.
- **Forever: cards only for the active bag mode** (owner request, earlier this session):
  `GetCVarBool("combinedBags")` -> show only `COMBINED_KEY`; else only the separate keys. Re-evaluated on
  `USE_COMBINED_BAGS_CHANGED` (Refresh). Classic has no combined window; nothing changes there.

## Storage

`MoveMyBagsKuroDB.profiles[name][context][bagKey]` -- **unchanged shape**, DB_VERSION stays 3. New
flags: `openall` (boolean, nil reads as on via `core.Option`). `compact` key deleted in `InitDB`.

## What goes away

`Core\Layout.lua`: `Reflow`, `ModelMatches`, `RemeasureGeometry`, `BuildColumns`, `KeepAll/KeepUnmoved`,
`FinalPosition`'s reflow/reopen branches, `S.geo*`, `S.gapsUnavailable`, `S.compacted`,
`S.warnedAboutGaps`, the `reopening` logic, the *"this client's bag layout is not one this addon can
re-stack"* string. `Core\Storage.lua`: `ParkOnDefaults`, `ResetFrame`'s "place on default" (reset now
deletes and lets the next show re-seed; if the window is shown, re-seed immediately from `S.defaults`).
`Core\Trace.lua` / `/mmbk levels` / `/mmbk trace`: keep (layering diagnostics, unrelated). Options: the
*Close the hole a moved bag leaves* checkbox. `/mmbk status`: the `compacting:` line.

`SnapPosition` / `ClearOverlap` / `CollectLiveRects` / `SettleDrop` **stay** (magnetise).

## Flush, after

```
snapshot shown attached frames -> order, snapX/Y            (unchanged)
retry if any has no rect yet                                (unchanged)
layers                                                      (unchanged; S.layered or any saved -> always true now)
SeatItems                                                   (unchanged)
if fromBlizzard: S.defaults[key] = snapshot for every frame (unchanged)
if dragging: place every non-dragged frame at its position; return
for each frame: if no position then seed from snapshot (write record incl. h/w/s)
settle the dropped frame (snap/overlap) if any
place every frame at its position (clamped, RestoreY for growth direction)
```

## File changes

| File | Change |
|---|---|
| `Core\Layout.lua` | Flush per above; delete the replay machinery. ~300 lines fewer. |
| `Core\Storage.lua` | `Seed(key, x,y,h,w,s)`; `ResetFrame` = delete + re-seed if shown; delete `ParkOnDefaults`; `openall`/`compact` keys; `KURO_DEFAULTS_VERSION` 2 -> `locked=false`. |
| `Core\Drag.lua` | `OnDragStop`: single nudge rule; Shift-right-click gesture removed entirely. |
| `Core\OpenAll.lua` (new) | The open/close-all hooks, gated on `Option("openall")` and `core.Enabled()`. |
| `MoveMyBags.Kuro.lua` | Context/profile switch handlers drop `ParkOnDefaults()`; just `SelectContext(); Request()`. |
| `EditMode.lua` | Mode filter (Forever); *Reset to Blizzard's slot*; seed also writes. |
| `Options.lua` | Remove *Close the hole*; add *Always open all bags together*; README/Locales text. |
| `Core\Commands.lua` | Drop `compacting:`; per-bag line says `at x,y` for all. |
| `README.md`, `Locales.lua`, TOCs (new file), `SPEC-OptionsRework-LayoutProfiles.md` | Update. |

## Milestones (each play-tested on Era AND Forever before the next)

- [x] **M1 Own every position.** Flush seeds and places every bag; replay machinery deleted; `compact` gone; reset = delete + re-seed; `ParkOnDefaults` gone; `locked` default off.
- [x] **M2 Edit Mode.** Mode filter on Forever; *Reset to Blizzard's slot*; seed writes positions.
- [x] **M3 Open and close all bags together.** `Core\OpenAll.lua` + checkbox; verified against `_ref\blizzard\*` for both flavours.
- [x] **M4 Docs + commit.** Owner play-tested Era and Forever 2026-11-28.

## Decisions (owner, 2026-11-28)

1. **`locked` default off.** Dragging on by default: a locked default is one more way a fresh install reads as "MoveMyBags is broken, I can't drag my bags". Options page order stays Enable / Lock / Combined (Forever).
2. **`openall` default on, symmetric.** Label: **"Open and close all bags together"**. Opening any bag opens all; closing any bag closes all.
3. **Bank/merchant contexts kept** (separate arrangement per place, copy-on-first-write).
4. **No Shift-right-click reset.** The gesture is removed from `Drag.lua` (`OnMouseUp` hook, title-button `OnMouseUp` hooks). Resetting a single bag is Edit Mode's *Reset to Blizzard's slot* only; resetting everything is the options page / `/mmbk reset`. README, help text and the compartment tooltip lose the gesture.

## Open Questions

- None outstanding.