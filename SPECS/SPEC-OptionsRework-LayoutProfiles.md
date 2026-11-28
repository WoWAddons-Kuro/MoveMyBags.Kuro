# MoveMyBags.Kuro -- Options rework, Enable switch, Reset section, Layout-profile keyed positions

Owner request 2026-11-28. Four items, one coherent change:

1. Options page in the **GotJunk canvas style** (own scroll frame, `Section`/`Check` helpers), with a
   description paragraph and an **Enable** checkbox as the first item.
2. A **Reset** section at the bottom: **Reset this profile** and **Clear all data and disable**.
3. Positions are **always keyed by the active Edit Mode layout** ("layout profile"). The three
   mechanisms this makes redundant are removed.
4. Labels no longer truncated (`...`) -- a side effect of (1): Blizzard's `Settings.CreateCheckbox`
   vertical layout clips long labels; our canvas does not.

Reference implementations in the workspace (no shared code across repos -- copy, do not link):

| Pattern | Source |
|---|---|
| Canvas options page, `Section`/`Check`/`Place` helpers | `GotJunk\GotJunk.lua` `CreateOptions()`, `VelocityChatFrames\...\UI\Options.lua` |
| Reload banner + reload-on-close | `VelocityFrameStyle\...\UI\Options.lua` `AttachReloadBanner` / `RequestReload` |
| Active Edit Mode layout tracking, records per layout | `VelocityPlateStyle\LayoutProfile.lua` |
| "Layout: NAME" status + **Open Edit Mode** button | `VelocityFrameStyle\...\UI\Options.lua` About section (`ShowUIPanel(EditModeManagerFrame)`) |
| Two-button Reset row | `VelocityQuestTracker\...\UI\Options.lua` Reset section |
| Edit Mode layouts API facts | `AddonManagement\_EXTERNAL_APIS\wow_edit_mode_layouts_api.md` |

## Decisions (from owner answers)

| Question | Decision |
|---|---|
| Enable off semantics | Addon stands down completely: no drags, no saved positions applied, no compaction/layers/snap, no Edit Mode placeholders. Positions stay on disk. |
| Enable change applies | Via **reload**: toggling it shows the VFS-style red banner with a Reload UI button; closing Settings with it pending reloads automatically. No live tear-down. |
| Profile key | Active Edit Mode layout name (as VPS `LayoutProfile`). A new Edit Mode layout inherits a copy of the active profile; rename moves it; delete drops it. |
| Removed | *This character keeps its own arrangement* (`MoveMyBagsKuroCharDB.positions`/`.own`), *Follow Edit Mode layouts* (`followlayouts`), named layouts `/mmbk save\|load\|delete\|layouts` (`MoveMyBagsKuroDB.layouts`), *Project page* button. |
| Migration | Existing account-wide `MoveMyBagsKuroDB.positions` is copied **once** into the first profile resolved after login, then deleted. `CharDB.positions`/`layouts` are deleted without migration. |
| Reset buttons | **Reset this profile** = wipe the active profile's three contexts (no confirm, same as today's `/mmbk reset all`). **Clear all data and disable** = confirm popup; wipe both SavedVariables, set `enabled=false`, `ReloadUI()`. |
| Lock | Default **on**; second checkbox under Enable. |
| `/mmbk status` | Gains the active profile name. |
| Layout Profile card | Section titled **"Layout Profile"** (not "About"): one line `Layout: NAME` (+ "not yet reported by Edit Mode" while unresolved), a sentence explaining positions are stored per Edit Mode layout, and an **Open Edit Mode** button. |

## Storage shape (DB_VERSION 3)

```lua
MoveMyBagsKuroDB = {
  version   = 3,
  enabled   = true,          -- MMBK_Enabled; false => addon stands down at load
  locked    = true,
  snap = true, compact = true, layers = true, contexts = true, editmode = true,   -- nil reads as on (core.Option)
  kuroDefaultsVersion = 1,
  profiles  = {              -- MMBK_LayoutProfileName -> MMBK_ContextsTable
    ["Modern"] = { default = { [bagKey] = {x,y,h,w,s} }, bank = {...}, merchant = {...} },
  },
  -- removed: positions (migrated into profiles[first]), layouts, followlayouts
}
MoveMyBagsKuroCharDB = {}    -- kept declared in the TOC; emptied. own/positions deleted on upgrade.
```

Naming (linguistic keying, used in code comments and locals):

| Name | Meaning |
|---|---|
| `MMBK_LayoutProfileName` | string: an Edit Mode layout's `layoutName` (preset or saved) |
| `MMBK_ContextsTable` | `{ default = flat, bank = flat, merchant = flat }` -- exactly today's `positions` value shape |
| `MMBK_Enabled` | `MoveMyBagsKuroDB.enabled`; the only switch that needs a reload |

`core.Contexts()` becomes `LayoutProfile.Current()` -- the records table is `MoveMyBagsKuroDB.profiles`, the
seed is `{ default = {} }`, and `ValidateContexts` runs on every record at `InitDB` and on any record created by
inheritance. Everything downstream (`SelectContext`, `WritablePositions`, resets, `GetPosition`/`SetPosition`/
`ClearPosition`) is unchanged because it already goes through `Contexts()`.

### Profile switch at runtime

`LayoutProfile.OnChanged(newName, oldName)` fires when the player picks another Edit Mode layout (or at
login when the name first resolves). Handler, in `MoveMyBags.Kuro.lua`: `if S.pos then ParkOnDefaults() end;
SelectContext(); NotifyArrangement(); Request()` -- the same sequence a context event or `LoadLayout` runs
today, so windows moved under the old profile go back to Blizzard's slot before the new profile's positions
are applied.

### Migration (once, in `InitDB` + first resolve)

- `InitDB`: if `version < 3` and `positions` is a table, stash it in `MoveMyBagsKuroDB._pendingMigration`
  (validated), set `positions = nil`, `layouts = nil`, `followlayouts = nil`; `CharDB.own/positions = nil`.
- First `LayoutProfile` resolve (`OnChanged` with `oldName == nil`): if `_pendingMigration` exists and
  `profiles[newName]` is absent, `profiles[newName] = _pendingMigration`; then `_pendingMigration = nil`
  either way. Printed once: `positions migrated into layout profile 'NAME'.`
- Before the name resolves (a moment after `PLAYER_LOGIN`), `LayoutProfile.Current()` returns a record
  for the placeholder `"Default"`; that record is **not** persisted (seeded in-memory only) so no stray
  `profiles.Default` appears. Implementation: `Current()` writes into `records` only when `IsResolved()`.

## Enable switch

- `core.Enabled()` = `MoveMyBagsKuroDB.enabled ~= false`.
- Honoured at **load**, in `MoveMyBags.Kuro.lua`: on `PLAYER_LOGIN`, if not enabled -> skip `HookLayout()`
  and `AttachAll()`; `S.standDown = "disabled"`. `Drag.lua`'s file-scope `HookLayout()` call moves behind the
  same gate (it currently runs at file load, before the DB exists -- it must become a `PLAYER_LOGIN`-only call,
  and `S.gapsUnavailable` is set there instead). The flusher never shows because nothing calls `Request()`
  from a hook; `core.Request()` additionally early-outs when disabled, and `EditMode.lua`'s `Enabled()` adds
  `api.Enabled()`.
- Keybind / compartment lock toggle when disabled: print `MoveMyBags.Kuro is disabled; enable it in the options.`
- Options checkbox setter: write the flag, call `Options.RequestReload()` (banner). The banner text:
  `MoveMyBags.Kuro was enabled or disabled. The interface needs to reload for it to take effect.`
- `/mmbk status` first line after the version: `enabled: yes` / `enabled: NO (standing down; nothing is hooked)`.

## Options page layout (top to bottom)

```
MoveMyBags.Kuro                                   (GameFontNormalLarge)
<description paragraph, 560 wide>
[x] Enable MoveMyBags.Kuro                        (reload banner on change)
[x] Lock bag windows

+-- Layout Profile -------------------------------------------+
| Layout: |cffffffffModern|r                                 |
| Bag positions are stored per Edit Mode layout. Switch      |
| layouts in Edit Mode and the bags follow.                  |
| [ Open Edit Mode ]                                         |
+------------------------------------------------------------+

+-- Behaviour ------------------------------------------------+
| [x] Connect windows while dragging                          |
| [x] Close the hole a moved bag leaves                       |
| [x] Keep the window you are using in front                  |
| [x] Separate arrangements at the bank and at a merchant     |
| [x] Show the bag windows in Edit Mode                       |
+------------------------------------------------------------+

+-- Reset ----------------------------------------------------+
| [ Reset this profile ]  [ Clear all data and disable... ]   |
| <small note: what each does>                                |
+------------------------------------------------------------+

<red reload banner pinned to the page bottom, hidden until needed>
```

- Description paragraph: *"Drag World of Warcraft's bag windows anywhere -- the separate ones and the
  combined one -- and they stay there. Positions are kept per Edit Mode layout. Drag a window by its frame,
  Shift-drag its title bar or bag icon, Shift-right-click one to put it back. Windows are locked by default:
  arrange them in Edit Mode, or untick the lock to drag them directly."*
- Tooltips: reuse the existing `L[...]` tooltip strings verbatim (they are already in `Locales.lua`).
- Every widget has `.Update`; `OnShow` refreshes all (profile name can change while the page is closed).
- `Reset this profile` -> `api.ResetAll()` (which acts on `Contexts()` = the active profile) + print
  `all bag positions reset for layout profile 'NAME'.`
- `Clear all data and disable...` -> `StaticPopup` `MOVEMYBAGSKURO_CLEAR_ALL`: *"Clear ALL MoveMyBags.Kuro
  data?\n\nEvery saved bag position in every layout profile and every setting is removed, the addon is
  disabled, and the UI reloads."* OnAccept: `MoveMyBagsKuroDB = { enabled = false }; MoveMyBagsKuroCharDB = nil;
  ReloadUI()`.
- Keep: `HaveSettingsAPI` gate semantics (register only with `Settings.RegisterCanvasLayoutCategory`;
  `InterfaceOptions_AddCategory` fallback as in GotJunk), keybinding, addon compartment, `ns.OpenSettings`.
- Remove: `MOVEMYBAGSKURO_PROJECT_URL` popup, `PROJECT_URL`, the Project page button, `followlayouts` and
  `own` checkboxes.

## File changes

| File | Change |
|---|---|
| `Core\LayoutProfile.lua` (new) | Copy of `VelocityPlateStyle\LayoutProfile.lua`, namespace `ns.core.LayoutProfile`, placeholder record not persisted until resolved. Loaded after `Util.lua`, before `Storage.lua`. |
| `Core\Storage.lua` | `Contexts()` -> `LayoutProfile.Current()`; `InitDB` v3 + migration stash; delete `SetOwn/IsOwn`, `SaveLayout/LoadLayout/DeleteLayout/LayoutNames/LayoutName`, `S.ownInUse`; add `core.Enabled`, `core.SetEnabled`, `core.ProfileName`. |
| `Core\Util.lua` | `core.Request()` early-out when disabled; `S.standDown`. |
| `Core\Drag.lua` | Remove file-scope `HookLayout()` call; keep the function. |
| `Core\Commands.lua` | Status: enabled line, `layout profile: NAME`; drop `save/load/delete/layouts` branches and help text that mentions them; `reset`/`reset all` unchanged. |
| `MoveMyBags.Kuro.lua` | `ns.api`: add `Enabled`, `SetEnabled`, `ProfileName`, `OpenEditMode`; remove `IsOwn/SetOwn/SaveLayout/LoadLayout/DeleteLayout/LayoutNames`. `PLAYER_LOGIN` gate; `LayoutProfile.Init` after `InitDB`; `OnChanged` handler (park/select/notify/request + migration). |
| `EditMode.lua` | `Enabled()` includes `api.Enabled()`; delete `OnLayout` / the `layout` callback (profiles replace it). |
| `Options.lua` | Rewrite on the canvas pattern per the layout above; reload banner; two reset buttons. |
| `Locales.lua` | Add new strings; remove the ones only the deleted features used (grep each before removing). |
| `MoveMyBags.Kuro.toc` (+ `_Vanilla`, `_Camelot`) | Add `Core\LayoutProfile.lua` after `Core\Util.lua`. |
| `README.md` | Options table, remove layouts/per-character sections, add Layout profile section. |

## Milestones

- [x] M1 `Core\LayoutProfile.lua` + Storage v3 + migration + runtime profile switch; `/mmbk status` shows the profile.
- [x] M2 Enable switch at load + `core.Request` gate + EditMode gate + keybind/compartment message.
- [x] M3 `Options.lua` rewrite (canvas, Enable, Lock, Layout Profile card, Behaviour, Reset, reload banner); dead features removed from Commands/EditMode/Locales; TOCs.
- [x] M4 README; committed `3269e9e` after owner confirmed in game (2026-11-28).

## Follow-ups shipped the same day

- **Use combined bags (Blizzard setting)** -- WoW Forever only (`WOW_PROJECT_ID == WOW_PROJECT_CAMELOT`), third checkbox under Lock. Mirrors the `combinedBags` CVar via `GetCVarBool`/`SetCVar`; re-reads on `USE_COMBINED_BAGS_CHANGED`. In `3269e9e`.
- `snap` option renamed **"Windows magnetize together while dragging (when unlocked)"** (was "Connect windows while dragging"); behaviour unchanged. Commit `6c9c7fa`.

## Open questions

- None outstanding. (Confirmed 2026-11-28: reload path for Enable; remove the three redundant mechanisms; migrate once; two reset buttons as named; no project-page button; lock on by default.)