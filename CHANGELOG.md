# Changelog

All notable changes to QUI will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## v5.6.0-alpha4 - 2026-12-22

> **Alpha release.** One download targets Midnight 12.2.0 PTR and experimental
> WoW Forever 1.60.2 PTR (interfaces 120200 and 16002).

### Fixed

- Switching back to Character from Reputation or Currency keeps the Blizzard
  border and background from reappearing around the character model.
- Unit frames, nameplates and Cooldown Manager handle restricted health values
  when showing heal predictions, absorbs, execute highlights and combat bars.
  Nameplates also keep raid markers visible when Blizzard restricts the icon index.
- Power and missing-health text, totem timers and cooldown counts handle
  restricted combat values. Brewmaster Stagger shows the raw amount when
  the percentage is unavailable.
- Damage Meter and resource bars keep valid fills when the client cannot
  check a value’s permissions. Tooltips and icon overlays handle temporary
  restrictions on Blizzard frames.
- Forever bank tabs now use the correct bag slots when switching between
  character and account storage or changing pages. The flight map title and
  tabard controls follow Blizzard’s updated UI.

## v5.6.0-alpha3 - 2026-12-04

> **Alpha release.** One download targets Midnight 12.2.0 PTR and experimental
> WoW Forever 1.60.1 PTR (interfaces 120200 and 16001).

### Fixed

- Cooldown Manager keeps its anchor chain in place when you summon or dismiss
  a pet in combat.
- Tracked Buff Icons can appear and expire during combat when Retail PTR
  restricts layout changes. Rows may have gaps while those restrictions are active.
- Action-button proc glows recover when a reused glow frame becomes accessible.
- Tooltip cursor follow, tooltip styling, and Quick Salvage handle temporary
  tooltip restrictions without throwing forbidden-object errors.

## v5.6.0-alpha2 - 2026-12-03

> **Alpha release.** One download targets Midnight 12.2.0 PTR and experimental
> WoW Forever 1.60.1 PTR (interfaces 120200 and 16001).

### Fixed

- Cooldown Manager handles restricted Blizzard frames during layout updates,
  tooltips, keypress highlights, and proc glow animations.
- QUI action buttons update cooldowns and spell alerts through their own
  handlers. Rotation Assist follows Blizzard's setting until you make a QUI
  choice, and updates after settings or profile changes.
- Damage Meter and Soul Fragment bars handle values the PTR restricts. Damage
  Meter totals remain readable when bar fills are unavailable.
- Reload confirmations use the supported settings reload path on Retail PTR.
- The detached Blizzard minimap header stays hidden after entering the world.
  Switching to a profile with QUI's minimap disabled restores the native header.

## v5.6.0-alpha1 - 2026-12-03

> **Alpha release.** One download targets Midnight 12.2.0 PTR and experimental
> WoW Forever 1.60.1 PTR (interfaces 120200 and 16001).

### Updated

- Includes stable 5.5.6 and the changes through Beta 5.5.7-beta1, including
  automatic Forever action-bar spell rank upgrades, castbar timing fixes, and
  the settings and skinning improvements listed below.
- Refreshes the API documentation, FrameXML, taint contracts, and editor
  definitions for Retail PTR 12.2.0.71269 and Forever PTR 1.60.1.71091.

### Fixed

- Cooldown Manager keeps its last layout when Retail PTR restricts access to
  Blizzard's cooldown and aura frames. Layout and spell proc glows update
  again when access returns. Blizzard's own proc alerts remain available.
- Keeps Alpha's bank-cache migration, empty bag slot and minimap styling, and
  native Mail and Trainer compatibility.

## v5.5.8-beta3 - 2026-12-28

> **Beta release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Added

- **Click-to-Edit** (top-right **Click to Edit** in `/qui`, or `/qui pick`):
  Click any live QUI element to open its setting. Alt-click cycles overlaps;
  Right-click or Esc cancels.
- **Settings Undo & Redo** (**Undo** / **Redo** in `/qui` footer, or
  `Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y`): Global and group-scoped undo/redo
  across settings pages.
- **Conditional Spec & Activity Overrides** (**General > Overrides**):
  Auto-switch profile and layout overrides by spec and activity with
  layout-save protection.
- **Gear & Talent Loadouts** (**Quality of Life > Loadouts**): Switch gear and
  talent loadouts with delayed-update protection.
- **Integrated Group Finder** (**Quality of Life > Group Finder**): Opt-in
  Group Finder filters, helpers, and roster tools with privacy lifecycle
  handling.
- **Automatic Debuff Priority** (**Group Frames > Auras > Automatic Debuff
  Priority**, or **Auras > Group Frames**): Ranked debuff priority across aura
  strips while preserving private auras and pooled styles.
- **Nameplate Debuff Conditions** (**Nameplates > Auras** or **Auras >
  Nameplates** — add a tracked aura with **Health Bar Tint** & **Debuffs
  (Harmful)**): Match active or missing debuffs with unified filters, tint
  opacity, and stale-tint resets.
- **Per-Icon Talent Conditions** (**Cooldown Manager > Entries** — pick an
  Essential/Utility entry, then **Talent Conditions**): Show, hide, or style
  icons by talents across combat and spec swaps.
- **Party Interrupt Tracker** (**Gameplay > Combat > Party Interrupts**): Track
  party interrupt cooldowns with nameplate integration and live spell/timer
  updates.

### Performance

- **Faster login, `/reload`, and lower memory:** Split Options locales off
  startup with an `enUS` fastpath; fixed `profile` LoD so disabled `QUI_*`
  modules skip startup and deferred Layout Mode, Alts, and Blizzard LoD skins
  until opened; replaced the login defaults walk with an O(1) fingerprint and
  trimmed SavedVariables; staggered startup storage scanners and deferred
  combat bag scans to remove the `+0.5 s` post-login freeze.
- **Higher, steadier raid & Mythic+ FPS:** O(1) nameplate `UNIT_FLAGS` restyles
  with precompiled debuff tints and zero steady-state allocations; gated unused
  Group Frame events, stopped per-tick health relayouts, and cached debuff
  priority and missing-aura containers; deduplicated `UNIT_AURA` with a secret
  fastpath; scoped CDM aura rows and Unit Frame events while parking idle
  mirror, HUD visibility, and ToT pollers; localized Action Bar lookups and
  batched cooldown updates; pooled Damage Meter tables and parked idle Spell
  Reminder tickers.
- **Smoother combat-end transitions:** Consolidated 76 `PLAYER_REGEN_ENABLED`
  listeners into a shared combat queue (frame-0 protected work, staggered
  cosmetic work) with cached anchoring order and targeted subtree applies.
- **Lower idle CPU & snappier UI:** Memoized pixel-scaling, font fallback, and
  LibSharedMedia lookups; removed per-frame `OnUpdate` pollers on rounded
  surfaces; parked idle tickers and disabled unit events; eliminated
  first-keystroke Options search stalls and cached DB paths; cached Resource
  Bar styles/dividers, pooled Bag/Bank/Guild slots with item-info caching, and
  added a secret-safe Chat fastpath.

### Fixed

- **Inspect frame:** Fixed deferred combat blank titles, stale item-level
  flashes, Guild-tab sizing/background restores, and roster-swap tracking
  across chain pulls and unreadable GUIDs.
- **Resource Bars & Bags:** Refused client textures/fonts are no longer
  permanently cached, and resolved item levels survive Bag searches.
- **Aura Browse:** Fixed "Add all" and row clicks during spell catalog updates.
- **Combat & taint hardening:** Hardened anchoring/queue lockdown guards and
  secret-value paths on Retail and Forever.

## v5.5.8-beta2 - 2026-12-21

> **Beta release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Added

- Independent **Party Frames** and **Raid Frames** toggles under
  **Group Frames > General** let you enable or disable QUI frames separately
  for party and raid while cleanly restoring Blizzard frames when disabled.
- Opt-in **Friendly Boss NPCs** frames under **Group Frames > General** display
  healable encounter units with targeting, unit menus, group click-casting, and
  an on-screen preview.
- Live party and raid pet frames now render through secure headers with
  targeting, click-casting, and roster updates.
- Separate party and raid dispel settings support displaying one to five dispel
  type icons per group frame with configurable spacing and growth direction.
- Custom role and class ordering under **Group Frames > Layout** lets you drag
  or reorder member priorities per layout, with optional **Split Melee and
  Ranged DPS** and **Ranged DPS First** sorting.
- Opt-in **Health Fading** under party and raid **Health** settings fades
  healthy frames above a chosen threshold while keeping out-of-range, offline,
  dead, and dispellable-debuff states clear.
- Opt-in **AFK**, **Main Tank**, **Main Assist**, **In Combat**, **PvP
  Objective**, and **Incoming Ping** indicators under **Group Frames >
  Indicators** with separate party and raid sizing and placement.
- **Show When Missing** for helpful tracked group-frame auras displays
  desaturated icons, squares, tints, or borders when tracked buffs are absent,
  including during restricted combat.
- **Undo** and **Redo** buttons beside **Unit Group** track up to 100 in-session
  Group Frames settings changes across party and raid views outside combat.
- Opt-in **My Nickname**, **Local Nicknames**, **Share My Nickname**, and
  **Show Shared Nicknames** controls under **Group Frames > Appearance** let
  consenting group members display custom frame names without affecting sorting,
  targeting, or click-casting.

### Fixed

- Tracked aura borders on group frames now update live during restricted combat
  using native aura slots.
- Group frame health, power, absorb, and incoming-heal bursts throttle per unit
  instead of delaying unrelated frames or re-running stale refreshes.
- Group frame targeted spell indicators reject conflicting unit evidence, clear
  promptly on retargets, and report accurate cast durations.
- **Smart Resurrection** now applies across all friendly click-cast bindings
  (mouse buttons, modifiers, keyboard keys, and scroll wheel) and updates when
  resurrection spells change.
- Per-spec default chat tabs no longer switch out of an open whisper tab on
  group-member specialization updates, and clicking a whisper tab no longer
  errors under restricted edit-box focus.
- Hovering QUI action buttons no longer overwrites configured keybind text
  colors with Blizzard's default range colors.
- Completed quest enemies on Forever clear their quest nameplate color and icon
  once objectives finish.
- Faded option sliders no longer show overlapping track lines behind the thumb.
- Micro menu alerts and reminders now stay on screen below top-edge buttons and
  remain hidden while their button is hidden or faded on Retail and Forever.

## v5.5.8-beta1 - 2026-12-03

> **Beta release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Changed

- Starts the 5.5.8 beta cycle with all changes from stable 5.5.7, including
  the Retail minimap header fix on world entry and the fix that hides the
  previous QUI zone label when switching to a profile with QUI's minimap disabled.

## v5.5.7 - 2026-12-03

> **Stable release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Fixed

- The Blizzard minimap header no longer appears as a horizontal bar in the
  center of the screen when entering the world on Retail 12.1.7.
- Switching to a profile with QUI's minimap disabled hides the previous QUI
  zone label.

## v5.5.7-beta2 - 2026-12-03

> **Beta release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Fixed

- The Blizzard minimap header no longer reappears as a horizontal bar in the
  center of the screen when entering the world on Retail 12.1.7. The native
  header stays in place when QUI's minimap is disabled.

## v5.5.7-beta1 - 2026-12-02

> **Beta release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Changed

- Starts the 5.5.7 beta cycle from stable 5.5.6 with all of its features and
  fixes. This release updates version labels and documentation. Addon
  behavior is unchanged from 5.5.6.

## v5.5.6 - 2026-12-02

> **Stable release.** One download supports Retail 12.1.7 and experimental WoW
> Forever 1.60.1 (interfaces 120107 and 16001).

### Added

- Forever action bars automatically upgrade slots using the previous highest
  spell rank when a new rank is learned. This is on by default and preserves
  deliberately selected lower ranks, macros, and items. Updates wait until
  combat ends and the cursor is free.

### Improved

- Filled-bar borders use rounded corners across Retail and Forever, including
  swing timers and thicker border settings.
- Cooldown Manager's spell picker hides lower ranks while preserving existing
  selections and manually entered spell IDs.

### Fixed

- Prevent protected cooldown values from causing Lua errors in action bars,
  the cursor reticle, and action-button glows.
- Keep QUI's AceDB and LibRangeCheck fixes active when another addon loads
  an older copy first. Update LibSharedMedia to report rejected media assets.
- TradeSkillMaster's settings window opens while QUI Chat is enabled instead
  of failing with an assertion error and an empty page.
- A module's **Enable** switch on its settings page, in search results, and in
  the setup wizard matches its sidebar switch when the module's addon is
  disabled for the current character.
- Turning a module on or off from search results or the setup wizard also
  enables or disables its addon for the current character, as the sidebar
  switch does.
- Unit-frame castbars update their progress and countdown when damage delays
  a cast, staying visible until the updated completion time.
- Channel bars refresh when the game's channel duration changes.
- Long boss casts preserve their elapsed progress when timing updates arrive
  instead of restarting the displayed timer.
- Empty bag and bank slots retain QUI styling when Blizzard refreshes them.
- Forever's spellbook filter dropdown is styled, and the expand button no
  longer draws a background outside its header.
- The character panel includes Forever surnames.
- Opening Reminders no longer attempts to restore an invalid Encounter
  Journal tier.
- Quest interaction casts show localized "Opening" instead of the internal
  "Opening - No Text" name, while preserving descriptive cast labels.

## v5.5.6-beta4 - 2026-11-22

> **Beta release.** QUI supports WoW Retail and WoW Forever.

### Fixed

- TradeSkillMaster's settings window opens while QUI Chat is enabled instead
  of failing with an assertion error and an empty page.
- A module's **Enable** switch on its settings page, in search results, and in
  the setup wizard matches its sidebar switch when the module's addon is
  disabled for the current character.
- Turning a module on or off from search results or the setup wizard also
  enables or disables its addon for the current character, as the sidebar
  switch does.

## v5.5.6-beta3 - 2026-11-09

> **Beta release.** QUI supports WoW Retail and WoW Forever.

### Fixed

- Unit-frame castbars update their progress and countdown when damage delays
  a cast, staying visible until the updated completion time.
- Channel bars refresh when the game's channel duration changes.
- Long boss casts preserve their elapsed progress when timing updates arrive
  instead of restarting the displayed timer.

## v5.5.6-beta2 - 2026-11-08

> **Beta release.** QUI supports WoW Retail and WoW Forever.

### Added

- Forever action bars automatically upgrade slots using the previous highest
  spell rank when a new rank is learned. This is on by default and preserves
  deliberately selected lower ranks, macros, and items. Updates wait until
  combat ends and the cursor is free.

### Improved

- Filled-bar borders use rounded corners across Retail and Forever, including
  swing timers and thicker border settings.
- Cooldown Manager's spell picker hides lower ranks while preserving existing
  selections and manually entered spell IDs.

### Fixed

- Empty bag and bank slots retain QUI styling when Blizzard refreshes them.
- Forever's spellbook filter dropdown is styled, and the expand button no
  longer draws a background outside its header.
- The character panel includes Forever surnames.
- Opening Reminders no longer attempts to restore an invalid Encounter
  Journal tier.
- Quest interaction casts show localized "Opening" instead of the internal
  "Opening - No Text" name, while preserving descriptive cast labels.

## v5.5.6-beta1 - 2026-11-07

> **Beta release.** QUI supports WoW Retail and WoW Forever.

### Changed

- Starts the 5.5.6 beta cycle from stable 5.5.5, retaining all of its features
  and fixes. This release updates version labels and release documentation;
  addon behavior is unchanged from 5.5.5.

## v5.5.5 - 2026-11-07

> **Stable release.** One download supports Midnight 12.1 live, Midnight
> 12.1.5 PTR, and experimental WoW Forever 1.60.1 (interfaces 120100,
> 120105, and 16001).

### Added

- Unit frames have an optional Level Difficulty Color setting for player,
  target, target-of-target, focus, pet, and boss frames. It uses Blizzard's
  difficulty colors while preserving the chosen opacity. The setting is off
  by default, and saved manual colors remain available.
- Forever nameplates, player and other unit frames, and party and raid frames
  show first and last names by default. Each has a Show Last Name setting;
  party-target companions follow the party setting. Existing name-length limits
  still apply.

### Improved

- Shared background color controls are available alongside matching feature
  settings. Bag windows can use their own background and border colors.

### Fixed

- Unit-frame text stays aligned with the health area and clears mana bars in
  both live frames and settings previews.
- Selective profile exports preserve background settings, and border settings
  navigation opens reliably on its first use.
- Cast and channel bars use the action name when the game supplies an empty
  display label, preserving the game-supplied icon.

## v5.5.4-beta3 - 2026-11-07

### Added

- Unit frames have an optional Level Difficulty Color setting for player,
  target, target-of-target, focus, pet, and boss frames. It uses Blizzard's
  difficulty colors while preserving the chosen opacity. The setting is off
  by default, and saved manual colors remain available.

### Improved

- Shared background color controls are available alongside matching feature
  settings. Bag windows can use their own background and border colors.

### Fixed

- Unit-frame text stays aligned with the health area and clears mana bars in
  both live frames and settings previews.
- Selective profile exports preserve background settings, and border settings
  navigation opens reliably on its first use.

## v5.5.4-beta2 - 2026-11-07

### Added

- Forever nameplates, player and other unit frames, and party and raid frames
  show first and last names by default. Each has a Show Last Name setting;
  party-target companions follow the party setting. Existing name-length limits
  still apply.

### Fixed

- Cast and channel bars use the action name when the game supplies an empty
  display label, preserving the game-supplied icon.

## v5.5.4 - 2026-11-06

> **Stable release.** One download supports Midnight 12.1 live, Midnight
> 12.1.5 PTR, and experimental WoW Forever 1.60.1 (interfaces 120100,
> 120105, and 16001).

### Fixed

- Damage Meter handles restricted native icons safely and preserves Mythic+
  meter choices when importing profiles.
- Deleting every Damage Meter window stays saved after reload. Recreated
  windows start with fresh anchors.
- Rebuilding settings pages no longer retains resize callbacks from old widgets.
- Cooldown Manager avoids indexing incomplete category ordering data.
- Forever's Cooldown Manager composer shows labels and representative icons for
  additional consumable categories, slot icons for empty or uncached trinkets,
  and a question mark when a picker icon is unavailable.

## v5.5.4-beta1 - 2026-11-06

### Fixed

- Damage Meter handles restricted native icons safely and preserves Mythic+
  meter choices when importing profiles.
- Deleting every Damage Meter window stays saved after reload. Recreated
  windows start with fresh anchors.
- Rebuilding settings pages no longer retains resize callbacks from old widgets.
- Cooldown Manager avoids indexing incomplete category ordering data.
- Forever's Cooldown Manager composer shows labels and representative icons for
  additional consumable categories, slot icons for empty or uncached trinkets,
  and a question mark when a picker icon is unavailable.

## v5.5.3 - 2026-11-05

> **Stable release.** One download supports Midnight 12.1 live, Midnight
> 12.1.5 PTR, and experimental WoW Forever 1.60.1 (interfaces 120100,
> 120105, and 16001).

### Improved

- Settings search includes more Action Bar, Minimap, Info Bar, and other
  controls, opening the matching page, section, and selected unit or display.
- Navigation uses compact groups and individual Spell Reminder entries.
  Cached settings pages retain editor state and module scroll positions.
- Settings cards, pickers, and editors adapt to narrower windows. Opening
  inherited settings preserves shared values until edited, and confirmation
  dialogs remain above their options window.
- Refined Blizzard window, alert, loot, tooltip, status-bar, and color-picker
  styling. Loot previews preserve active loot windows and roll choices.

### Fixed

- Layout Mode preserves linked mover spacing. Castbars and Objective Tracker
  placement survive combat reloads, resizing, and native layout changes.
- Raid Buff reminders reappear after combat. Consumable settings honor
  character-specific choices, and cached bag contents remain visible when
  native item buttons cannot be created during combat.
- Retail and Forever profiles can be imported across clients, including
  selected settings and nameplate profiles. Existing payload validation remains
  in place; imports do not convert spell or specialization data.
- Cooldown Manager notices wait for saved settings and clear when enabled;
  cooldown assignments refresh after specialization changes. Durability anchors,
  Forever movement stats, and swing timer styling preserve native state.
- Info Bar Spellbook and Talents use separate native buttons when available.
  Group-frame glow animations preserve opacity, and disconnected members lose
  stale auras.

## v5.5.3-beta5 - 2026-11-05

### Fixed

- Raid Buff reminders reappear after combat when a tracked buff is missing,
  including when the buff expires after combat.
- Profiles exported in Retail can be imported in Forever and vice versa,
  including selected settings and nameplate profiles. Existing import
  validation remains in place.

## v5.5.3-beta4 - 2026-10-26

### Improved

- Settings search includes more Action Bar, Minimap, and Info Bar controls and
  opens the matching page, section, and selected unit or display.
- Spell Reminders appear individually in navigation, with direct links to each
  reminder's settings and a separate Add Reminder entry.
- Settings cards, text, pickers, and editors adapt more consistently to the
  available window width.

### Fixed

- Returning to cached settings pages preserves editor state instead of
  rebuilding unchanged controls. Pages refresh controls when their selected
  context changes elsewhere.
- Opening settings or search no longer turns inherited values into local
  overrides. Search keeps controls with the same label bound to their own
  settings.
- Confirmation dialogs stay above their options window, and reminder font
  selection includes the Global Font option.

## v5.5.3-beta3 - 2026-10-25

### Improved

- Settings navigation uses compact nested groups and restores each module's
  sidebar scroll position. Search and navigation include additional Sound Mute,
  Blizzard Mover, Import/Export, and Chat controls.

### Fixed

- Castbars follow their configured anchors after combat reloads, layout
  changes, movement, and resizing. Saved frame placement is preserved during
  startup.
- Both consumable settings pages honor character-specific selections.
- Spell Reminder management controls open on the main page, and editors retain
  their layout when revisited. Temporary settings controls avoid repeated
  profile scans.
- Bags prepare native item buttons outside combat and reuse them during combat.
  When a native button is unavailable, cached item cells remain visible until
  the button can be created after combat.

## v5.5.3-beta2 - 2026-10-24

### Fixed

- Objective Tracker placement in QUI Layout Mode stays consistent across
  scenario changes and native layout resets, with tracker skinning on or off.
  Blizzard Edit Mode dragging no longer displaces it; restricted positioning
  changes recover after combat.
- Info Bar Spellbook and Talents shortcuts use their dedicated native buttons
  when available, retaining the secure shared fallback on other clients.
- Group-frame Cleanse-Ready Glow animations preserve the configured opacity.

## v5.5.3-beta1 - 2026-10-20

### Improved

- Mover Open settings links select the matching section, unit tab, or aura
  display/group and reveal the destination in the navigation sidebar. Swing
  timer drawers keep layout controls; gameplay and appearance controls remain
  in the main settings page.
- Refined Blizzard window, alert, loot, tooltip, and status-bar styling,
  including bank rarity borders and native hover states.

### Fixed

- Resizing movers preserves saved anchor gaps across attached movers without
  reopening Layout Mode. Settings drawers fit after their contents settle.
- Forever movement-speed stats and tooltips use native values without
  restricted arithmetic. Swing timer styling and previews preserve native
  timing, visibility registration, and range presentation.
- Cooldown Manager setup warnings wait for saved settings to load and clear
  when the viewer is enabled. Durability anchors survive native repositioning.
- Bag button creation waits until combat ends, cooldown identities refresh
  after specialization changes, and offline group members lose stale auras.
- Loot and loot-roll previews no longer replace or hide active loot windows
  and roll choices.
- Theme changes preserve settings navigation, and color-picker styling is
  consistent across settings controls.

## v5.5.2 - 2026-10-19

> **Stable release.** One download supports Midnight 12.1 live, Midnight
> 12.1.5 PTR, and experimental WoW Forever 1.60.1 (interfaces 120100,
> 120105, and 16001).

### Improved

- **Group-frame Cleanse-Ready Glow** has independent debuff scope, custom or
  per-type colors, opacity, and static, pulse, or moving-highlight animations.
  Previews reflect these choices separately from the dispel border.
- **Settings navigation** provides consistent sidebar links on pages with three
  or more available sections. Links follow selected settings, including action
  bars, and jump to the correct headings on first use. Pages switch without
  flashing, retain their scrolling area on resize, and keep expanded group-aura
  editors from overlapping following sections.
- **Spell Reminders and Layout Mode** have clearer controls, saved-reminder
  lists, stable previews, a picker for overlapping movers, a settings gear, and
  compact settings that fit their content. Power Infusion samples can be moved
  from the full recipient preview. Mover settings open the matching reminder,
  refresh saved anchors and offsets, and follow icon-size changes.
- **Startup and native panels** do less repeated action-bar and aura setup.
  Hidden Blizzard panels defer skinning until first shown, including in combat.
  Updated Retail and Forever API references.

### Fixed

- **Objective Tracker:** Max Height uses the full configured space and is
  restored during native refreshes, including supported combat updates. Quest
  and recipe text is measured with its styled font, preventing overlap and
  height flashes. Appearance refreshes no longer request shared native tracker
  updates; font changes take effect on the next native layout so text and
  measured spacing stay consistent. Collapse buttons retain QUI glyphs.
- **Combat and visibility:** Hidden essential and utility Cooldown Manager
  buttons no longer intercept clicks under supported mounted and out-of-combat
  visibility settings; the HUD appears before clicks resume. Raid frames show
  players joining previously empty allowed subgroups during combat, with group
  labels following visible frames. Info Bar icons use native secure clicks in
  combat. Spellbook and Talents also use native clicks outside combat to avoid
  secret-value cooldown errors; on Retail, both follow Blizzard's remembered
  Player Spells tab.
- **Reminders and saved state:** Reminder toggles update existing movers, and
  closing Layout Mode with the master switch off preserves each reminder's
  saved enabled choice. Entering combat restores normal cooldown output and
  hides samples while respecting hidden frames and anchors. Chat history loads
  before login messages and default-chat backfill. Reputation scans restore
  collapsed headers, including shared faction IDs. Missing raid-buff icons
  follow current spell ranks without changing saved selections.
- **Blizzard windows:** PlayerChoice windows, including the Codex, no longer
  grow taller on repeated opens. Character and Inspect recognize permanent
  glove enchants; Inspect models have more camera clearance. Trade rows and
  acceptance highlights align correctly. Loot, money, and collection alerts
  and Achievement hover highlights retain QUI styling. World Map quest and
  campaign text remains readable. Delve Companion's Adventure Guide tab keeps
  its own position. Character tabs and Close remain usable when enhancements
  are off. Stable windows no longer retain decorative artwork over QUI.
- **Compatibility and controls:** Rounded surfaces handle restricted Blizzard
  positioning, and font styling avoids recursive font-object updates. Paging
  arrows use native images instead of font-dependent symbols. The minimap's
  external-event shortcut remains clickable without its backdrop. Forever
  experience/reputation backgrounds align with their fills, and Hide Border
  (Top) supports newer minimap headers while restoring native effects when
  disabled or in Edit Mode.

## v5.5.2-beta12 - 2026-10-19

### Improved

- Group-frame Cleanse-Ready Glow has its own debuff scope, custom or per-type
  colors, opacity, and static, pulse, or moving-highlight animations. Settings
  previews reflect these choices independently of the dispel border.

### Fixed

- Hidden essential and utility Cooldown Manager buttons no longer intercept
  clicks under supported mounted and out-of-combat visibility settings. When
  combat makes the HUD visible, it appears before clicks are enabled.
- Inspect models have more camera clearance. Trade item rows and acceptance
  highlights align correctly, with duplicate decorative borders removed.
- Rated-loot, money, and collection alerts retain QUI styling through native
  animations. Achievement hover highlights use QUI styling.

## v5.5.2-beta11 - 2026-10-18

### Improved

- Settings use consistent sidebar section links on pages with three or more
  available sections. Links follow the selected settings and jump directly to
  their headings, including when switching action bars or opening a page for
  the first time.
- Reduced repeated action bar and aura setup during startup. Hidden Blizzard
  panels defer skinning until first shown.

### Fixed

- Raid frames can display players joining previously empty allowed subgroups
  during combat, with group labels following the visible frames.
- Saved chat history loads before new login messages and default-chat backfill,
  preserving message order.
- Info Bar icons use native secure clicks in combat. Spellbook and Talents also
  use native clicks outside combat to avoid secret-value cooldown errors;
  on Retail, both follow Blizzard's remembered Player Spells tab.
- First-show skinning no longer waits for combat to end, and font styling avoids
  recursive font-object updates.
- Reputation scans restore collapsed headers correctly, including headers that
  share faction IDs.

## v5.5.2-beta10 - 2026-10-18

### Fixed

- PlayerChoice windows, including the Codex, no longer grow taller on repeated
  opens because of stale widget rows.
- Objective Tracker appearance refreshes no longer request a shared Blizzard
  tracker update. Font changes now wait for the next native layout, keeping
  text sizes consistent with their measured spacing.

## v5.5.2-beta9 - 2026-10-17

### Fixed

- Objective Tracker quest and profession recipe text now uses the correct layout
  height, preventing wrapped text and font changes from overlapping nearby items.
- Objective Tracker restores Max Height immediately during refreshes, including
  unrestricted combat updates, preventing extra objectives from briefly flashing
  before they are hidden.

## v5.5.2-beta8 - 2026-10-17

### Fixed

- Expanding group-frame aura settings now keeps Targeted Spells, Dispel, and
  following sections below the editor instead of overlapping it.
- Objective Tracker Max Height now uses the full configured height, allowing
  more tracked quests and recipes to fit beyond Blizzard's original height.

## v5.5.2-beta7 - 2026-10-17

### Fixed

- Settings pages no longer flash or fade when switching modules or subpages.
  Navigation flyouts retain their entrance animation.
- Paging arrows use native images so fonts without triangle symbols no longer
  display missing-character boxes, including on vendor page buttons.

## v5.5.2-beta6 - 2026-10-17

### Fixed

- Character and Inspect windows now recognize permanent glove enchants and show
  the missing-enchant marker when gloves have no enchant applied.
- Options navigation keeps its full scrolling area when the window is resized,
  including when layout updates briefly report a zero-height content area.
- World Map quest and campaign headers retain readable title and progress text
  after native updates, with campaign backgrounds below the text and spacing
  beneath the next objective.
- Objective Tracker collapse buttons keep their QUI plus/minus glyphs without
  native artwork reappearing behind them.

## v5.5.2-beta5 - 2026-10-17

### Improved

- Spell Reminders settings explain each control, list saved reminders clearly,
  and resize to fit the selected reminder's options.
- Spell Reminder previews keep their positions during refresh and can be moved
  from the full Power Infusion recipient sample. Layout Mode opens the matching
  reminder settings and updates mover bounds when icon sizes change.
- Layout Mode offers a picker for overlapping movers, a settings gear, and a
  compact settings window that fits its content. Position and size controls
  keep enough space as sections resize.

### Fixed

- Reminder enable toggles update existing movers. Closing Layout Mode with the
  master switch off preserves each reminder's saved enabled choice.
- Entering combat from Layout Mode restores normal reminder cooldown output and
  hides preview samples, while respecting hidden gameplay frames and anchors.
- Reopening mover settings refreshes saved offsets and anchor selections.
- Character window tabs and the close button remain usable when Character pane
  enhancements are disabled.

## v5.5.2-beta4 - 2026-10-16

### Fixed

- Missing raid-buff icons now show the current spell rank after spell changes,
  while retaining saved spell selections and hidden-buff settings.
- The native external-event minimap shortcut remains visible and clickable when
  QUI hides the minimap backdrop.
- Character experience and reputation track backgrounds align with their native
  fill areas on WoW Forever.
- Stable windows no longer retain decorative footer, divider, and panel artwork
  over QUI styling. Native slot states, models, and controls remain intact.
- **Hide Border (Top)** supports the new WoW Forever minimap header textures and
  restores native hover and pressed effects when disabled or in Edit Mode.

### Compatibility

- Refreshed Retail and WoW Forever API and interface references. WoW Forever
  support remains experimental.

## v5.5.2-beta3 - 2026-10-16

### Fixed

- Fixed Lua errors when rounded surfaces update on Blizzard frames with
  restricted positioning. Rounded borders retain their native anchors and resume
  pixel alignment when measurements become available.

## v5.5.2-beta2 - 2026-10-15

### Fixed

- The Adventure Guide's Delves tab from Delve Companion no longer merges into
  the Dungeons tab. It sits between Suggested Content and Dungeons with QUI
  styling.

## v5.5.2-beta1 - 2026-10-15

### Beta Line

- Starts the 5.5.2 beta line from stable 5.5.1.
- Updates release versions only; runtime behavior is unchanged from 5.5.1.

## v5.5.1 - 2026-10-13

### Fixed

- Fixed a Lua error that could interrupt the loot window when transmog markers
  were enabled, including for items such as Stinging Nettle.

## v5.5.1-beta1 - 2026-10-13

### Fixed

- Fixed a Lua error that could interrupt the loot window when transmog markers
  were enabled, including for items such as Stinging Nettle.

## v5.5.0 - 2026-10-11

> **Stable release.** One download supports WoW 12.1.0 live Retail,
> WoW 12.1.5 PTR, and WoW Forever 1.60.1 (interfaces 120100, 120105, and 16001).
> Forever support remains experimental.

QUI 5.5.0 brings the improvements since stable 5.3.1 to the stable channel,
including Spell Reminders, the Underlight Angler Helper, Satin appearance,
expanded native-window styling, and Forever compatibility.

### Added

- **Spell Reminders** provide cooldown prompts, sounds, spoken alerts, and load
  conditions for Power Infusion, Innervate, and custom spells. Enable them under
  **Reminders → Spell Reminders**; they default to Off. **Power Infusion
  coordination** adds offensive-buff tracking, group-frame highlights, focus
  alerts, and optional whisper-triggered priority or rotation lists. Configured
  lists choose the recipient. Estimated early alerts are optional and never
  mark a spell ready.
- **Underlight Angler Helper** provides an unlock checklist, a restored artifact
  trait tree with purchase confirmations, and fishing tips for alts. The module
  ships enabled and can be toggled under **Module Addons**. `/angler` or
  `/quiangler` opens the standalone Checklist; opening the Underlight Angler
  artifact shows the helper on its tree tab, without the Checklist tab.
- **Quality of Life → Automation** adds optional automatic resurrection
  acceptance and appearance-buff removal, both Off by default. Resurrection
  modes are separate for dungeons, raids, PvP, and the open world; hold Shift to
  keep an offer manual. Appearance removal lets you select supported
  transformations and profession outfits, waits for combat and aura
  restrictions to end, and preserves fishing outfits while casting. **Keystone
  Reroll Reminder** shows “Re-roll key?” after eligible dungeon completions;
  it defaults to enabled for 15 seconds, with Off and 15/30/60-second controls.
- **Damage Meter result sharing** sends the selected metric and segment to
  Party, Raid, or Whisper from **Share Results**. Choose Top 3, Top 5, Top 10,
  or All; the default is five data rows, All is capped at 40, and reports use
  the shared chat-throttling queue.
- **Encounter Debuffs** is a new Aura Display selection that hides player- and
  pet-applied debuffs and common noise. Existing displays retain their selected
  filter until changed.

### Improved

- **Satin appearance and rounded native controls** give QUI surfaces, bars,
  icons, and Blizzard windows a consistent finish while retaining configured
  colors and native interactions. Satin is the default; the profile-selectable
  Legacy finish remains available. **Objective Tracker appearance** now offers
  theme, custom-color, transparent, or Blizzard-opacity backgrounds,
  independent opacity, and shared or custom border colors. These controls are
  included in profile exports.
- **Settings navigation and previews** have streamlined layouts, responsive
  sizing, section navigation, updated search routes, and translations. Pages
  build when selected and search jumps wait for layout to settle. Nameplate
  previews fit their viewport, with preview controls accessible by scrolling.
- **Layout Mode and Aura Displays** preserve precision when moving or nudging
  anchored groups. Shift-drag aligns frame edges, detaching clears pending
  anchors, and right-click settings for aura displays and groups expose
  **Anchor To**, attachment points, and offsets. Vertical growth, wrapping,
  outlines, and row spacing match live layouts; action-bar size and spacing
  previews update their buttons while dragging.
- **Recipe tooltips and bag tinting** show which characters can learn a recipe
  or already know it, using each character's last checked result. Known or
  unavailable recipes receive red tint when **Mark Unusable Items** is enabled;
  it defaults on for new profiles and the Starter Profile, while existing
  saved choices remain intact. **Damage Meter text without outlines** gains a
  black shadow and readable fills on bright bars, preserving hue and opacity.
- **Forever compatibility** includes native swing timer appearance and Layout
  Mode controls, native combo points and druid mana, character stats and sidebar
  navigation, bank and group frames, mouse-button clickcasting, Quick Salvage,
  and optional Legacy System and Pet Stable skins, both Off by default.
  Blizzard handles swing timing. Profile exports identify their client and
  reject imports tagged for a different client; existing untagged exports remain
  compatible. GSE integration remains unavailable on Forever.

### Fixed

- **Combat and cooldown updates** respect native receiver restrictions and
  repaint deferred Action Bar, Group Frame, bag, and world-map teleport
  cooldowns when allowed. Consumable-check layout waits until combat ends,
  Spell Reminders retry initialization when restrictions lift, and Cooldown
  Manager reuses released icons. Hidden player castbars retain Edit Mode
  geometry, and action-bar range indicators avoid duplicate scans while keeping
  range tint active independently of usability coloring.
- **Profiles survive character-identity changes**, including existing regional
  character-name changes and Forever talent-group specialization switching.
  Existing long profile names remain selected after login and work with profile
  and specialization selection; new names retain the supported length limit.
  Forever reload buttons and confirmation dialogs use the supported reload path.
- **Native windows retain their layout and controls**, including World Map
  navigation and campaign headers, character tabs and model controls, and
  protected Spellbook sizing after combat. Rounded surfaces avoid errors from
  restricted coordinates. Journals, achievements, professions, auctions,
  social panels, mail, and interaction dialogs style recycled rows correctly;
  hidden bank, guild-bank, and macro icon selectors no longer fail before first
  opening. Standalone item and pet tooltips keep native content layout, status
  bars retain hover tooltips, and Suggested Content paging arrows remain readable.
- **Objective Tracker and loot layouts stay consistent.** The tracker retains
  its configured anchor during native panel updates, and scenario text stages
  keep native spacing and height with QUI-styled headers, countdowns, and bars.
  Loot notifications refresh changed or empty slots; loot windows preserve
  scrolling and click controls, and timers follow remaining time. Loot History
  has matching timer borders, scrollbar styling, and a visible resize grip;
  setting changes take effect on reload, with consistent installed artwork if
  reload is deferred. Encounter power bars retain native timers.
- **Bags, group frames, chat, and movable panels refresh reliably.** Category
  bags honor sort key and reverse settings after sorting, stack changes, and
  item-detail updates. Group frames initialize on a fresh login without a
  reload. Guild and Communities messages and input follow the global font;
  unroutable channel notices are skipped and guild communication respects
  speaking permissions. Gold tooltips deduplicate legacy realm-name aliases.
  Selected movable panels stay in front, Talents opens safely when mover setup
  is disabled or deferred, and loot windows and previews use the supported
  item-quality color API.

## v5.5.0-beta3 - 2026-10-11

### Fixed

- World Map navigation and campaign headers preserve native layout state while
  retaining QUI styling.
- Scenario text stages retain native spacing and height while their headers,
  countdowns, and status bars keep QUI styling.
- Loot History's countdown fits its track and follows remaining time, with
  matching timer borders, scrollbar styling, and a visible resize grip.
- Loot History setting changes take effect on reload. Deferring the reload keeps
  the installed timer layout and artwork consistent.

## v5.5.0-beta2 - 2026-10-11

### Added and Changed

- **Objective Tracker appearance controls** offer QUI theme, custom-color,
  transparent, or Blizzard-opacity backgrounds, independent background opacity,
  and shared or custom border colors. These settings are included in profile
  exports.
- **Settings pages build when selected**, with section and search jumps waiting
  for the layout to settle. Nameplate previews fit their viewport and keep
  preview controls accessible by scrolling.

### Fixed

- The Objective Tracker stays at its configured anchor during native panel
  updates, and Layout Mode moves its holder with consistent scaled coordinates.
- Scenario headers, countdowns, and status bars retain QUI styling during native
  widget updates. Simple stages use tighter spacing while preserving native
  timers, layout, and interactions.
- Character tabs retain native state and ownership. Protected Spellbook control
  sizing waits until combat ends.
- Rounded surfaces handle restricted native coordinates and dimensions without
  secret-value comparison or arithmetic errors.
- Forever bank bag slots receive quality borders, and unavailable live bank
  choices are disabled. Social invite borders fit their controls, and the
  Encounter Journal keeps its circular overview portrait.

## v5.5.0-beta1 - 2026-10-10

> **Alpha promoted to Beta.** One download supports WoW 12.1.0 live Retail,
> WoW 12.1.5 PTR, and WoW Forever 1.60.1 (interfaces 120100, 120105, and 16001).
> Forever support remains experimental.

### Added and Changed

- **Satin appearance** provides a profile-selectable finish across QUI surfaces
  and icons, with matching Starter profile defaults.
- **Rounded native panels and controls** extend consistent styling across
  Blizzard windows, character controls, gameplay displays, bars, and icons while
  preserving native interactions, configured borders, and profession colors.
- **Native window refinements** cover journals, achievements, professions,
  auction listings, social panels, mail, and interaction dialogs, including
  recycled rows and controls. Character and Inspect windows retain native
  model controls and Forever sidebar geometry.
- **Options navigation and previews** use streamlined layouts, responsive sizing,
  and updated search routes and translations.
- **Forever client support** includes native swing timer controls, resource bars,
  character stats and sidebar behavior, bank and group frames, clickcasting,
  Quick Salvage, and optional Legacy System and Pet Stable skins. Profile exports
  identify their client to prevent importing settings from a different client.
- **All Beta11 features and fixes remain included**, including Spell Reminders,
  Encounter Debuffs, recipe knowledge tinting, the Angler overlay checklist,
  Guild and Communities fonts, and cold-login group frame initialization.

### Fixed

- Existing bag profiles retain their saved unusable-item tint preference.
- Spell Reminders retry initialization when execution restrictions end.
- Existing long profile names remain selected after login and continue to work
  with profile selection and specialization switching. New profile names retain
  the supported length limit.
- Existing profiles survive regional character-name changes, and Forever
  specialization profiles follow the native talent groups.
- Hidden bank, guild-bank, and macro icon selectors no longer trigger a
  ScrollBox initialization error before their first opening.
- Standalone item and pet-ability tooltips receive matching chrome while
  preserving their native content layout. Status tracking bars retain hover
  tooltips, and Suggested Content paging shows readable arrows.

## v5.5.0-ptr-alpha10 - 2026-10-04

> **WoW 12.1.5 PTR and WoW Forever 1.60.1 alpha.** One download supports
> interfaces 120105 and 16001. Forever support remains experimental.

### Added

- **Underlight Angler Helper** provides an unlock checklist, artifact trait tree
  with purchase confirmations, and fishing tips for alts. Open it with
  `/angler` or `/quiangler`; enable the module under **Module Addons**.
- **Damage Meter result sharing** sends selected rows to Party, Raid, or Whisper.
  Choose Top 3, Top 5, Top 10, or All from **Share Results**; the default is five
  data rows, All is capped at 40, and reports use the chat-throttling queue.
- **Mythic+ keystone reroll reminders** show a temporary “Re-roll key?” prompt
  after eligible dungeon completions. The reminder defaults to enabled with a
  15-second duration; Quality of Life → Automation offers Off and 15/30/60-second
  duration controls. Missing owned-key data is retried for up to five seconds.
- **Optional appearance-buff removal** lets you select supported transformations
  and profession outfits to remove. It defaults to Off, waits until combat and
  aura restrictions end, and keeps fishing outfits while casting.
- **Optional Forever Legacy System and Pet Stable skins** follow the native
  windows while preserving challenge lists, pet selection, and purchase controls.

### Improved and Fixed

- **Forever compatibility follows current native UI contracts.** Shared secure
  UI paths and QUI-owned flyouts are available on the current client; character
  sidebar tabs open the correct pages and popouts. Quick Salvage retains native
  callbacks, and GSE integration remains unavailable on Forever.
- **Blizzard window skins follow loaded panels and native controls**, including
  Collections, Spellbook/Talents, guild charters, professions, and world maps.
  Loot notifications refresh changed or emptied slots correctly; loot windows
  preserve scroll position and native click controls, and roll timers follow
  native remaining time. Encounter power bars retain native timers. Skin choices
  remain selectable through profile imports and search.
- **Aura Displays and action-bar previews match their live layouts.** Vertical
  aura growth, wrapping, outlines, and spacing are corrected. Right-clicking an
  aura display or group in Layout Mode opens Position/Anchor To controls;
  action-bar buttons update while dragging size and spacing settings.
- **Layout Mode and bags update consistently.** Shift-drag aligns chosen frame
  edges; anchored movement/nudges preserve precision and detached frames stay
  detached. Category bag views honor sort key/reverse settings and refresh after
  sorting, item-detail updates, and stack changes.
- **Combat and interface behavior is more reliable.** Consumable-check layout
  waits until combat ends; resurrection automation accepts eligible raid offers
  while retaining Shift override. Cooldown Manager reuses released icons, hidden
  castbars preserve Edit Mode geometry, and selected movable panels stay in front.
  Range indicators avoid duplicate scans, chat skips unroutable notices, guild
  messages respect speaking permissions, and gold tooltips deduplicate legacy
  realm aliases.

## v5.5.0-ptr-alpha9 - 2026-09-18

> **WoW 12.1.5 PTR and WoW Forever 1.60.1 alpha.** One download supports
> interfaces 120105 and 16001. Forever support remains experimental.

### Changed

- **Restored the original account-wide saving for Forever.** QUI settings,
  profiles, and tracked data again use the account-wide database. The temporary
  character-only storage workaround from alpha8 has been removed.
  **Retail continues using its normal account-wide storage.**
- This rollback does not fix the reported Forever client persistence issue;
  that issue remains unresolved. Other alpha8 features are unchanged.

### Upgrading from Alpha8 on Forever

- **Before updating, export any profile you want to keep and back up your WTF
  folder.** Settings and tracked data saved in alpha8's character-local files
  are **not automatically migrated** into the account-wide database.
- After updating, import your same-client profile export if needed. Profile
  exports preserve settings; retain the WTF backup for character-local tracked
  data. Your previous account-wide settings may differ from your alpha8 setup.

## v5.5.0-ptr-alpha8 - 2026-09-18

> **WoW 12.1.5 PTR and WoW Forever 1.60.1 alpha.** One download supports
> interfaces 120105 and 16001. Forever support remains experimental.

### Added

- **Forever native swing timers** for main hand, off hand, and ranged weapons,
  with Gameplay settings and Layout Mode controls for position, size, texture,
  labels, and visibility. Blizzard continues to handle swing timing.
- **More Forever features are available:** QUI bank and group frames,
  mouse-button clickcasting, Quick Salvage outside combat, and position controls
  for supported open Blizzard panels.
- **Forever resource bars support native combo points and druid mana**, and
  defensive-spell suggestions include known spells from class metadata.

### Fixed

- **Forever character stats use the native stat catalog and correct viewport**,
  including resistance labels, stat refreshes, and Character/Equipment navigation.
- **Swing timer drawer controls no longer overlap** when choosing a bar texture
  or font size.

### Temporary Forever Storage Workaround

- **Forever saves QUI settings and stored data per character** to work around
  the reported client persistence issue. Existing account-wide data is not
  automatically migrated, and settings/storage are not shared across characters.
  **Retail retains its normal account-wide storage.** This workaround is intended
  to be reverted after Blizzard fixes the underlying issue.
- Back up your WTF folder before updating and retain those backups for the
  eventual storage transition. A successful Forever persistence probe has been
  reported; complete live validation remains pending.

### Alpha Limits

- Forever GSE integration and hover keyboard/wheel clickcasting remain
  unavailable. Protected placement covers supported registered panels, not
  arbitrary protected frames or protected scaling.
- Automated checks cover both clients; combat behavior, feature visuals, and
  defensive-spell coverage still need live verification.

## v5.5.0-ptr-alpha7 - 2026-09-18

> **WoW 12.1.5 PTR and WoW Forever 1.60.1 alpha.** One download supports
> interfaces 120105 and 16001. Forever support remains experimental.

### Added

- **Optional automatic resurrection acceptance** under Quality of Life →
  Automation, with separate Off, Out of Combat, and Always modes for dungeons,
  raids, PvP, and the open world. All locations default to Off; hold Shift to
  keep an incoming offer manual.

### Changed

- **Damage Meter improves readability on bright bars without text outlines**,
  automatically darkening their fills while preserving hue and configured
  transparency. Text without an outline also receives a black shadow.
- **Forever compatibility workarounds now apply across Forever builds**,
  including native action-bar fallback and Cooldown Manager Edit Mode previews.

### Fixed

- **Forever reload buttons and confirmation dialogs reload correctly**,
  including module toggles in the settings sidebar.
- **Forever preserves existing character settings and profile selection across
  the character-identity update.** Invalid profile names show an error instead
  of interrupting profile controls; automatic spec switching skips invalid
  saved mappings without deleting their data.
- **Forever Character and Reputation panels avoid anchor and progress-bar
  errors**, main action-bar divider artwork stays hidden, and the Info Bar
  Legacy button follows the native keyboard-toggle behavior.
- **Loot windows, roll prompts, previews, and bag tooltips use the supported
  item-quality color API**, fixing missing-function errors.

### Alpha Limits

- Forever retains native bank and group controls. QUI clickcasting, Quick
  Salvage, GSE integration, protected-frame mover placement, secondary resource
  bars, and automatic defensive-spell suggestions remain unavailable there.
- This release has automated coverage for both clients. Combat behavior and
  visual changes still need live testing; back up your WTF folder before updating.

## v5.5.0-ptr-alpha6 - 2026-09-17

> **WoW 12.1.5 PTR and WoW Forever 1.60.1 alpha.** This package supports
> interfaces 120105 and 16001. It does not target the live 12.1 client.

### Added

- **Initial WoW Forever support in the same download as the PTR build**, with
  client-aware API handling, bank tab ranges, and primary resource tracking.
- **Profile exports identify their client**, and imports reject profiles tagged
  for a different client. Existing untagged exports remain compatible.

### Changed

- **Forever build 69893 keeps Blizzard's secure action buttons and party/raid
  controls**, with QUI action-bar styling, positioning, microbar and bag controls.
  Native paging, flyouts, bindings, and casting remain available.
- **Forever keeps its native bank and Edit Mode behavior.** Secondary resource
  bars and defensive-spell suggestions requiring LibOpenRaid data are unavailable
  on Forever in this initial alpha. On build 69893, QUI clickcasting, Quick Salvage,
  GSE integration, and protected-frame mover placement are also unavailable.

### Fixed

- **Forever Collections tabs switch without the unsupported OnClick error**,
  retain their icons, and highlight the selected tab correctly.

## v5.5.0-ptr-alpha5 - 2026-09-14

> ⚠️ **WoW 12.1.5 PTR ONLY.** This alpha targets interface 120105 and will
> not load on the live 12.1 client.

Includes the stable 5.3.1 fixes while retaining PTR features.

### Fixed

- **Cooldown Manager keeps native buff slots distinct and correctly placed in
  combat**, hides duplicate base icons, and keeps mixed aura rows centered.
- **Target and focus auras refresh when you switch units**, including native
  buff mirrors, custom aura containers, and unit-frame auras.
- **Pandemic glows honor the selected style and settings**, preserve the size
  of resized and non-square native icons, and retain PTR pulse and flash styles.
  Native proc and cast-highlight glows also avoid restricted-size errors.
- **New party and raid members use the configured Group Frame dimensions**,
  including separate raid groups, self frames, and spotlights.
- **Chat honors realm-name preferences for restricted senders**, upgraded bag
  items keep the correct item level, and imported click-cast macros retain
  their names when edited or saved.

## v5.5.0-ptr-alpha4 - 2026-09-12

> ⚠️ **WoW 12.1.5 PTR ONLY.** This alpha targets interface 120105 and will
> not load on the live 12.1 client.

Includes the beta updates through v5.3.1-beta8 while retaining PTR features.

### Added

- **Reminders is a new optional module, off by default**, with defensive
  callouts driven by BigWigs, DBM, or Blizzard's encounter timeline. Configure
  per-spec priorities, movable callouts, sound or text-to-speech, and CDM glows.
- **Bonus Roll filters** can hide prompts by raid difficulty, boss, dungeon,
  Delve, or Mythic+ key level. Recover an unexpired hidden offer with
  `/qui bonusroll show`.
- **Group Frames can hide raid groups 7 and 8 in Mythic raids and hide unit
  tooltips during combat.**

### Changed

- **Options load on demand and raid frames reuse secure unit buttons**,
  reducing startup work and repeated styling during roster updates.
- **Cooldown Manager custom auras use native tracking and rendering**, with
  improved buff-row spacing, alignment, group boundaries, and aura glows.

### Fixed

- **Cooldown Manager aura sounds no longer modify Blizzard's native alert
  layouts**, preventing taint in native cooldown and aura tracking. Configure
  native sounds and text-to-speech in Blizzard's Cooldown Manager settings.
- **Chat preserves whisper recipients, replies, and Battle.net routing**,
  follows the active window, and safely handles restricted achievement messages
  and channel names.
- **Castbar anchor chains no longer restrict resizing during combat**, arena target health bars
  retain class colors, and minimap datatexts keep their saved positions.
- **Settings searches skip restricted preview text**, unchanged pinned values
  avoid full refreshes, and Rotation Helper clears stale suggestions.

## v5.5.0-ptr-alpha3 - 2026-09-08

> ⚠️ **WoW 12.1.5 PTR ONLY.** This alpha targets interface 120105 and will
> not load on the live 12.1 client.

### Fixed

- **Restored the Info Bar Shop button**, preserving its existing settings and
  combat, kiosk, and shop-toggle guards.

## v5.5.0-ptr-alpha2 - 2026-09-08

> ⚠️ **WoW 12.1.5 PTR ONLY.** This alpha targets interface 120105 and will
> not load on the live 12.1 client.

Includes the beta catch-ups and PTR improvements since alpha1.

### Added

- **Aura Displays offer templates, guided creation, nested groups, share strings,
  and compact layouts**, with improved encounter-based preparation and imports.
- **Aura icons support optional caster labels and pandemic pulse/flash styles.**
  Settings and bag searches use native Unicode case folding on the PTR client.
- **Cooldown Manager buff icons have growth-direction and anchor controls**,
  with clearer setup guidance when Blizzard's native viewers are disabled.
- **Alt equipment supports filtering, sorting, scrolling, and item tooltips**;
  weekly progress includes inline lockouts and compact Great Vault summaries.
- **Quality-of-life controls include summon automation, teleport cooldowns,
  a dedicated Notifications tab, and the native Rotate Minimap setting.**

### Fixed

- **Possession abilities stay visible with their usual action keys**, including
  after fade timers expire; deferred microbar construction recovers correctly.
- **Raid markers display when WoW restricts their indices**, and boss castbar
  retries are consolidated and cleaned up when no longer needed.
- **Cooldown Manager preserves unusable tint and native frame ownership**,
  defers settings updates, and avoids writes to Blizzard's layout serializer.
- **Aura Displays retain sound configuration and validate imported settings**;
  weapon-oil timers recover after zoning, and grouped displays handle previews
  and encounter load conditions more reliably.
- **Damage Meter retains the selected death recap**, dimmed group frames keep
  their tooltips, and the info bar no longer overlaps foreground UI. The unsafe
  info-bar Shop shortcut has been removed; bundled libraries include API fixes.

## v5.5.0-ptr-alpha1 - 2026-09-03

> ⚠️ **WoW 12.1.5 PTR ONLY.** This alpha targets PTR build 12.1.5.69594
> (interface 120105) and will not load on the live 12.1 client.

Opens the 5.5 PTR alpha line with 12.1.5 API compatibility and protected-frame
hardening.

### Changed

- **QUI now targets the WoW 12.1.5 PTR**, including refreshed Blizzard API and
  FrameXML corpora plus regenerated LuaLS and taint metadata.
- **Protected cooldown updates use each receiver's native mutation verdict.**
  Unprotected addon cooldowns continue updating during combat, while protected
  receivers defer and repaint when combat ends.
- **Settings and Blizzard-frame chrome use a unified higher-contrast visual
  treatment**, including clearer controls, smoother scrolling, and shared
  Character panel styling.

### Fixed

- **Action Bars, Group Frames, Bags, and world-map teleports recover deferred
  cooldowns after combat** instead of leaving missing or stale swipes.
- **Incoming targeted-cast markers avoid combat allocations**, preserve active
  casts across combat exit, and repaint protected cooldowns when legal.
- **Cooldown Manager leaves the native viewer enable state to Blizzard** and
  suppresses native buff bars before data readiness, avoiding tainted callbacks
  and startup flicker.

## v5.3.2-beta11 - 2026-10-10

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Encounter Debuffs** is a new Aura Display selection that hides player- and
  pet-applied debuffs and common noise. Existing displays keep their current
  selection until changed.

### Improved

- **The Underlight Angler artifact overlay hides the Checklist tab.**
  `/quiangler` opens the standalone helper on its Checklist tab.

### Fixed

- **Guild and Communities chat messages and input follow the global font**,
  including when the window loads after login.

## v5.3.2-beta10 - 2026-10-05

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Spell Reminders** for Power Infusion, Innervate, and custom spells provide
  cooldown prompts, sounds, spoken alerts, and load conditions. Enable them
  under **Reminders → Spell Reminders**.
- **Power Infusion coordination** adds offensive-buff tracking, group-frame
  highlights, focus alerts, and optional whisper-triggered priority or rotation
  lists. Configured lists choose the recipient.
- **Recipe tooltips** show which characters can learn a recipe or already know
  it, using each character's last checked result.

### Improved

- **Recipes already known or unavailable to your character receive red tint**
  in bags and storage. **Mark Unusable Items** defaults on for new profiles and
  the Starter Profile; existing saved settings are preserved.
- **Opening the Underlight Angler artifact shows the helper directly over the
  artifact window**, on its tree tab.

### Fixed

- **Group frames appear reliably after a fresh login**, without requiring
  `/reload` to initialize them.

## v5.3.2-beta9 - 2026-10-04

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Improved

- **Keystone Reroll Reminder duration** can be set to 15, 30, or 60 seconds
  under **Quality of Life → Automation**. The default remains 15 seconds.

### Fixed

- **Layout Mode Shift-drag anchors align flush with their target**, preserving
  precise positions when nudging or moving anchored groups. Detaching an
  element clears its pending anchor so saving does not restore it.
- **Aura Display previews and outlines honor vertical wrapping and row
  spacing.** Aura displays and groups now expose **Anchor To**, attachment
  points, and offsets in Layout Mode's right-click settings.
- **Action-bar size changes update the buttons during slider previews**,
  keeping the visible layout aligned with its mover outside combat.
- **Category bags honor the selected sort order and reverse setting**,
  refreshing their layout when sorting settings or item details change.

## v5.3.2-beta8 - 2026-10-02

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Underlight Angler Helper** adds an unlock checklist, a restored artifact
  trait tree with purchase confirmations, and fishing tips for alts. Open it
  with `/angler` or `/quiangler`; configure the module under **Module Addons**.
- **Keystone Reroll Reminder** can now be toggled under **Quality of Life →
  Automation**. It remains enabled by default.

### Fixed

- **Keystone reroll reminders retry unavailable key data for up to five seconds**
  after completion instead of stopping after the first check.

## v5.3.2-beta7 - 2026-10-01

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Share damage-meter results to Party, Raid or Whisper** from the meter header's
  **Share Results** menu. **Rows → Top 3 / Top 5 / Top 10 / All** defaults to five
  data rows plus the heading and remembers your choice per window. All is capped
  at 40 rows. Reports use the selected metric and segment, route instance groups
  to instance chat, and use the shared chat-throttling queue.
- **Keystone reroll reminder** shows a large “Re-roll key?” prompt after a
  non-practice dungeon completion when the completed key level is at least your
  refreshed owned key level. The reminder expires after 15 seconds.

### Fixed

- **Consumable-check layout waits until combat ends**, including ready checks,
  avoiding protected UI work during combat.

### Maintenance

- **GitHub coding automation selects alpha or beta from the reported context**
  while preserving the branch of an existing pull request.

## v5.3.2-beta6 - 2026-09-25

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Gold tooltips no longer double-count characters whose realm name changed
  punctuation or spacing**, such as Kelthuzad and Kel'Thuzad. Removing a
  character also clears matching legacy entries so they stay removed.

## v5.3.2-beta5 - 2026-09-23

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Action-bar range indicators avoid duplicate full-bar scans** on clients with
  native range events. Range tint remains active when usability coloring is off,
  and configured hidden buttons are tracked before they become visible.
- **Chat skips channel notices that have no valid destination**, matching native
  chat routing while preserving invitations and system errors.
- **Guild addon communication respects speaking permissions**, avoiding automatic
  guild messages when you cannot speak in guild chat. Group communication remains
  available.
- **Opening Talents avoids a panel-initialization error** when movable-panel
  setup is disabled or deferred.

## v5.3.2-beta4 - 2026-09-20

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Optional appearance-buff removal** under Quality of Life → Automation lets
  you choose which supported transformations and profession outfits to remove.
  The feature defaults to Off.
  Removal waits until combat and aura restrictions end, and fishing outfits
  stay active while casting. Equipped transmog and class forms are unchanged.

### Fixed

- **Resurrection automation accepts eligible raid offers reliably**, including
  offers without a visible popup. Out of Combat mode checks the resurrector's
  combat state, accepts unidentified offerers, and preserves the Shift override
  and recovery exclusions.
- **Cooldown Manager reuses released icons**, preventing abandoned frames from
  accumulating during repeated layout changes. Hiding the Blizzard player
  castbar also preserves the geometry needed by Edit Mode.
- **Movable Blizzard panels stay in front when selected**, including during
  merchant updates. Party keystones follow the instance window, the lust timer
  stays below other panels, and extra ability buttons retain safe layout ownership.
- **Battle.net friend invite menus hide disabled entries for other games**,
  keeping the available invite choices easier to find.

## v5.3.2-beta3 - 2026-09-18

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Damage Meter text is easier to read without font outlines.** Bright bar
  fills, including priest-white and rogue-yellow, automatically darken behind
  light text while preserving their hue and configured opacity. Unoutlined
  window text also receives a black shadow; existing dark-text and outlined
  bar styles keep their original fills.

## v5.3.2-beta2 - 2026-09-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Optional automatic resurrection acceptance** under Quality of Life →
  Automation, with separate Off, Out of Combat, and Always modes for dungeons,
  raids, PvP, and the open world. All locations default to Off; hold Shift to
  keep an incoming offer manual.

## v5.3.2-beta1 - 2026-09-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Beta Line

- Starts the 5.3.2 beta line from stable 5.3.1.
- Updates release versions only; runtime behavior is unchanged from 5.3.1.

## v5.3.1 - 2026-09-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

QUI 5.3.1 brings the beta improvements to the stable release, including defensive
reminders, Bonus Roll filters, and more reliable cooldown, aura, chat, and raid UI.

### Added

- **Optional defensive Reminders** suggest a ready defensive from your per-spec
  priority list when BigWigs, DBM, or Blizzard's encounter timeline announces an
  upcoming boss ability. Enable the module under Module Addons and preview it
  with `/qui reminders test`.
- **Bonus Roll filters** can hide prompts by raid difficulty, boss, dungeon,
  Delve, or minimum Mythic+ key level. Recover an unexpired hidden offer with
  `/qui bonusroll show`, its chat link, or the settings page.
- **Group Frames can hide tooltips during combat and raid groups 7 and 8 in
  Mythic raids.**

### Improved

- **Options load on demand and Group Frames allocate raid headers as needed**,
  reducing repeated startup and roster styling work.
- **Cooldown Manager custom auras use native tracking and rendering**, with
  improved refresh handling and reusable glow animations. Native aura sound and
  text-to-speech settings remain managed through Blizzard's Cooldown Manager.

### Fixed

- **Cooldown Manager preserves distinct native buff slots, centered aura rows,
  and group spacing through combat.** Target and focus auras refresh when units
  change, pandemic glows honor settings, and Rotation Helper clears stale hints.
- **Chat preserves native whisper recipients, reply routing, realm formatting,
  and achievement links** when WoW restricts message information. Input follows
  the active QUI window, and channel menus create filtered chat tabs.
- **Castbar and minimap anchors retain their intended behavior**, including
  protected followers, Danders frames, frame scale, and saved datatext positions.
- **New raid members use configured frame dimensions**, arena target health
  bars retain class colors, and click-cast editing preserves imported macro names.
- **Bags preserve item levels for upgraded variants**, and pinning unchanged
  settings avoids unnecessary full-addon refreshes.

## v5.3.1-beta11 - 2026-09-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Changed

- **Release version updated to 5.3.1-beta11.** This build contains the same
  runtime changes as beta10.

## v5.3.1-beta10 - 2026-09-13

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **New raid members use the configured Group Frame dimensions** when joining
  an active roster.
- **Cooldown Manager native glows avoid errors from restricted frame sizes**,
  preserving the selected style and offsets.
- **Cooldown Manager keeps distinct native buff slots visible and correctly
  placed through combat**, while hiding duplicate base icons.
- **Bags preserve the correct item level for upgraded item variants** instead
  of reusing cached information from another version of the same item.
- **Click-cast bindings preserve imported macro names** when editing or saving.

## v5.3.1-beta9 - 2026-09-12

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Cooldown Manager buff rows avoid duplicate aura icons** during combat and
  stay centered as the number of visible native and custom auras changes.
- **Target and focus auras refresh when you switch units**, including built-in
  and custom Cooldown Manager tracking.
- **Pandemic glows follow the selected style and settings**, including changes
  made during an active pandemic window.
- **Chat sender names honor the realm-name setting** when WoW restricts sender
  information.

## v5.3.1-beta8 - 2026-09-12

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Cooldown Manager aura sounds no longer modify Blizzard's native alert
  layouts**, preventing QUI from tainting native cooldown and aura tracking.
  Configure or disable native sounds and text-to-speech in Blizzard's Cooldown
  Manager settings; QUI's sound status now explains where to change them.

## v5.3.1-beta7 - 2026-09-12

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Changed

- **Options load on demand**, reducing startup work and avoiding unnecessary
  gameplay skin refreshes when opening settings.
- **Group Frames allocate raid headers on demand** and reuse secure unit buttons,
  reducing repeated styling during roster updates.

### Fixed

- **Chat handles restricted achievement messages and channel names safely**,
  preserving achievement formatting and sender links.
- **Minimap datatexts keep their saved positions during refresh**, preventing
  circular anchors while preserving Layout Mode dragging and automatic sizing.

## v5.3.1-beta6 - 2026-09-11

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Cooldown Manager custom auras use native tracking and rendering**. Aura alert
  settings explain native sound and text-to-speech limitations.
- **Buff rows retain their spacing, alignment, and group boundaries**, including
  mixed native and custom aura rows and layouts refreshed during combat.
- **Aura glows reuse animations and avoid redundant refresh work**, with fixes
  for animation script warnings, inactive proc effects, and custom bar glows.
- **Chat replies and sender links preserve the intended whisper recipient**,
  including Battle.net routing. Channel menus create filtered QUI chat tabs.

## v5.3.1-beta5 - 2026-09-10

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Combat whispers keep their native recipient and reply routing** while
  displaying the input inside QUI, including Reply, character links, and
  Battle.net whisper initiation. Restricted identities use a shared Whispers tab.
- **Chat input follows the active QUI window**, including when switching or
  deleting windows.
- **Whisper preferences are preserved**, and duplicate Blizzard whisper sounds
  are suppressed while QUI chat is active.

## v5.3.1-beta4 - 2026-09-10

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Arena target health bars retain player class colors** when WoW restricts
  class information, instead of falling back to hostility colors.

## v5.3.1-beta3 - 2026-09-09

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Reminders module** (`QUI_Reminders`, off by default under Module Addons).
  When BigWigs, DBM, or the Blizzard encounter timeline says a boss ability is
  coming, QUI names the first defensive on your per-spec priority list that is
  ready to press: a movable icon-and-text callout, optional sound or
  text-to-speech, an optional chat line, and a glow on the matching Cooldown
  Manager icon. Bosses and abilities are read from your own Dungeon Journal;
  tank specs only get called when the boss is on them, and a defensive that is
  already active keeps it quiet. `/qui reminders test` previews the pick.

### Fixed

- **Danders party and raid anchors no longer restrict castbar visibility in
  combat**, while keeping movement and scale updates working.
- **Settings searches skip secret preview text**, preventing errors while
  keeping matching controls reachable.
- **Rotation Helper updates its suggested-spell highlight reliably** and clears
  stale highlights when the suggestion resets or becomes unavailable.

## v5.3.1-beta2 - 2026-09-09

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Bonus Roll filters** under Quality of Life let you hide prompts by raid
  difficulty, boss, dungeon or Delve, or set a Mythic+ minimum key level.
  Filtering is off by default and saved per profile. Recover an unexpired
  hidden offer through its chat link, the settings page, or `/qui bonusroll show`.
- **Group Frames can hide raid groups 7 and 8 in Mythic raids**, while keeping
  those groups visible outside Mythic.
- **Group Frames can hide unit tooltips during combat.**

### Fixed

- **Pinning settings and unpinning unchanged values avoid unnecessary full
  addon refreshes.** Restoring a changed active value still applies it correctly.
- **Castbar anchor chains no longer let protected followers restrict castbar
  resizing.** Follower positions refresh as targets change, protected followers
  reconcile after combat, and absolute anchors account for frame scale.

## v5.3.1-beta1 - 2026-09-08

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Changed

- **Opens the 5.3.1 beta line** for the next planned stable release.
- **Carries forward the v5.3 runtime after synchronizing beta with main.**
  This release updates version metadata and release notes; it introduces no
  gameplay or UI behavior changes from v5.3-beta15.

## v5.3 - 2026-09-08

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

QUI 5.3 brings the 5.3 beta improvements to the stable release: expanded Aura
Displays, a richer Damage Meter workspace, combat alerts, and UI refinements.

### Added

- **Aura Displays support guided setup, templates, nested groups, share strings,
  draggable previews, gap collapsing, and Blizzard-native sound alerts.**
- **Damage Meter rows open a resizable five-pane detail workspace**, with richer
  historical-session controls and target-to-spell drilldowns.
- **Combat alerts include killing-blow details for Group Death Alert and
  per-entry sound and text-to-speech alerts for Cooldown Manager.**
- **Auto Accept Summons has Always and Out of Combat modes**, while dungeon
  teleports show cooldowns in the Mythic+ window, world map, and Info Bar.
- **Cooldown Manager buff icons have growth and anchor controls**, and minimap
  settings include Blizzard's native Rotate Minimap toggle.

### Improved

- **Settings and Blizzard-window skins have more consistent styling**, including
  the Character window, Social, talents, and Crafting Orders.
- **Alt equipment supports filtering, sorting, dedicated tooltips, and a guild
  column**, while weekly progress shows lockouts and compact Great Vault summaries.
- **Incoming Casts can collapse readable hidden icons**, and Battle Res Counter
  can hide when charge information is unavailable.

### Fixed

- **Cooldown Manager preserves native layouts, buff anchors, visibility, and
  unusable-spell tint** across loading, combat, and cooldown transitions.
- **Action bars preserve secure button state and possession key bindings**,
  recover cooldown animations after fades, and refresh layouts after minimap changes.
- **Unit-frame castbars defer restricted layout changes**, raid markers handle
  restricted indices, and dimmed group frames retain tooltips.
- **Damage Meter retains spell names and healing rows during combat.**
- **Bank money dialogs and guild-bank transfers work reliably**, including the
  combined All view and reopening the bank.
- **QUI Chat preserves literal messages, other addons retain their `/pull`
  commands, and weapon-oil timers refresh after zone changes.**
- **The Info Bar Shop button is restored.**

## v5.3-beta15 - 2026-09-08

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Restored the Info Bar Shop button** with its working beta13 behavior and
  existing settings. The button was unintentionally removed in beta14.

## v5.3-beta14 - 2026-09-08

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Encounter-gated Aura Display groups activate during combat**, and individual
  editing previews stay visible when their group uses dynamic packing.
- **Aura Display imports reject malformed legacy duration and color settings**
  before they can cause rendering errors.
- **Damage Meter death recaps retain the selected death**, including when the
  same player dies multiple times and when the detail view refreshes.
- **Cooldown Manager shows setup instructions when Blizzard's native viewers
  are disabled**, without changing Blizzard's settings.
- **The MicroMenu finishes initializing after a temporary owner releases it.**
  The custom Info Bar Shop button is removed to leave shop opening to Blizzard.

### Improved

- **Reduced repeated combat work** by reusing Aura Display visibility lists,
  moving aura-sound normalization out of rendering, and keeping one cancellable
  boss-cast retry instead of accumulating retry chains.

## v5.3-beta13 - 2026-09-08

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Possession abilities stay visible and retain their usual key bindings**
  when vehicles without a dedicated action-bar skin use Action Bar 1,
  including after fade timers expire.

## v5.3-beta12 - 2026-09-07

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Raid markers display on focus and other unit frames when Blizzard returns
  a restricted marker index.**
- **Updated bundled libraries for current API compatibility**, preserving
  secret-value handling for addon chat traffic and supporting legacy and
  namespaced inventory APIs.

## v5.3-beta11 - 2026-09-07

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Improved

- **Alt equipment is easier to browse**, with filtering, sorting, scrolling,
  dedicated item tooltips, and an optional guild column in the roster.
- **Weekly progress shows lockouts inline**, with row toggles and compact
  Great Vault summaries.
- **Minimap general settings use a compact two-column toggle layout.**

### Fixed

- **Cooldown Manager preserves unusable-spell tint across cooldown transitions**
  and defers settings refreshes to avoid rebuilding during Blizzard updates.
- **Cooldown Manager avoids writing to Blizzard's native layout serializer.**
- **Dimmed group frames retain their tooltips**, while fully hidden frames
  still suppress them.
- **The info bar sits below foreground UI**, and the gold datatext keeps its
  gold color.

## v5.3-beta10 - 2026-09-07

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Rotate Minimap is available in minimap settings.** The toggle follows
  Blizzard's native rotation setting, including changes made outside QUI.

### Fixed

- **Action-bar suppression preserves Blizzard's secure button state**, and
  cooldown animations recover when faded buttons become visible again.
- **Cooldown Manager icons stay correctly hidden and anchored.** Unclaimed
  cooldowns stay offscreen, buff icons retain their native anchors, and viewer
  visibility remains consistent when Blizzard refreshes it.
- **QUI preserves other addons' `/pull` commands** during registration and cleanup.

## v5.3-beta9 - 2026-09-06

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Weapon-oil timers refresh after entering an instance or changing zones.**
  QUI refreshes the native buff container to recover missing enchantment durations.

## v5.3-beta8 - 2026-09-06

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Right-side Blizzard action bars recover their layout when the minimap cluster
  is hidden.** QUI refreshes the cluster bounds after minimap button and position
  updates so stale geometry does not leave negative space for the action bars.

## v5.3-beta7 - 2026-09-06

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Auto-accepted summons now close Blizzard's confirmation popup**, including
  summons accepted after combat or a teleport finishes.

## v5.3-beta6 - 2026-09-06

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Aura Display creation and layout tools, buff-icon growth controls, and focused
combat UI fixes for the 5.3 beta line.

### Added

- **Aura Displays have templates, guided setup, and custom creation.** Browse
  spells with clearer same-name variants, choose a display style, and configure
  its unit, position, and load conditions.
- **Aura Displays support nested groups, draggable previews, and share strings**
  for individual displays or whole groups, with configurable spacing,
  alignment, and sizing.
- **Aura Displays can collapse gaps left by inactive tracked icons.** Compatible
  grouped displays watching the same unit can also pack together.
- **Cooldown Manager buff icons have growth direction and anchor controls.**
  Grow centered, left, right, up, or down; choose which edge stays fixed during
  free placement. Existing anchors to other frames remain in control.

### Changed

- **Group Death Alert settings now live under QoL → Notifications.** Existing
  pinned alert settings open the new tab.

### Fixed

- **Cooldown Manager respects per-spell duration-text visibility overrides**
  on native icons, and settings tooltips remain above the override panel.
- **Replaced Blizzard buff bars stay hidden through HUD fades**, and tracked
  bars refresh after closing Blizzard's Cooldown Manager settings.
- **Hidden unit-frame castbars can appear during combat** when Blizzard allows
  the frame to be shown.
- **Damage Meter preserves spell names and healing rows during combat.** When
  restricted values prevent combining healing and absorbs, it retains the
  native healing view.

## v5.3-beta5 - 2026-09-04

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Unit-frame castbars no longer attempt blocked resizing when layout remains
  restricted after a deferred update.** Pending updates resume when allowed and
  stop when the cast ends, preventing duplicate background retries.

## v5.3-beta4 - 2026-09-04

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Summon automation, visible teleport cooldowns, and focused castbar and settings
layout fixes for the 5.3 beta line.

### Added

- **Auto Accept Summons offers Off, Always, and Out of Combat modes.** Always
  waits until combat ends before accepting a still-active summon; Out of Combat
  leaves summons received during combat for manual confirmation.
- **Dungeon teleport buttons show cooldowns** in the Mythic+ window and world
  map, while the Info Bar travel flyout shows countdowns for known teleports.

### Fixed

- **Unit-frame castbars defer restricted layout changes** and retry their
  positioning without attaching to protected targets.
- **QoL Automation settings stay in two columns**, including the final DELETE
  confirmation control.

## v5.3-beta3 - 2026-09-04

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Settings and Character-window polish plus targeted Bags, Incoming Casts, and
Cooldown Manager fixes for the 5.3 beta line.

### Changed

- **QUI settings have clearer contrast and more consistent interaction states.**
  Tooltips fade smoothly, scrolling is animated, and buttons, checkboxes,
  dropdowns, tabs, and disabled controls share consistent visual feedback.
- **The Character window skin now covers its full chrome**, including the
  shell, bottom tabs, equipment and title popouts, and Reputation and Currency
  panes. Character and Inspect settings flyouts now share the same styling and
  scrolling behavior.

### Fixed

- **Bank and guild-bank money dialogs accept exact gold, silver, and copper**
  and close cleanly with their bank window.
- **Guild-bank item transfers work from the displayed tab**, including the
  combined All view, and continue working after closing and reopening the bank.
- **Incoming Casts and group-frame targeted-spell markers remain reliable
  through combat transitions** without creating new UI elements during combat.
- **Cooldown Manager leaves Blizzard's native viewer setting under Blizzard's
  control.** Replaced native buff bars hide during early loading and restore
  correctly when suppression is disabled.

## v5.3-beta2 - 2026-09-01

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Alert customization, tighter combat HUD layouts, and detail-view refinements
for the 5.3 beta line.

### Added

- **The Group Death Alert can name the killing blow** — "Zol died to Heavy
  Slam!" — with an optional attacker name, class-colored names, an
  instances-only mode, and an on-screen duration slider. Reads Blizzard's
  death recap data, so it works where the combat log is restricted.
- **Aura Displays can play Blizzard-native sounds** when an aura is applied,
  gains stacks, or is removed.
- **Cooldown Manager entries have QUI-owned sound and text-to-speech alerts**
  for cooldown and aura state changes, with searchable sounds and previews.
- **The Battle Res Counter can hide without charge information**, removing its
  unavailable icon between supported encounters and in unsupported content.

### Changed

- **Incoming Casts can collapse readable hidden icons** so visible casts pack
  together while restricted targets retain fixed-width gaps.
- **The Damage Meter detail workspace is resizable and remembers its size.**
  Target rows drill down to their spells, and player hover details refresh item
  levels.

### Fixed

- **Cooldown Manager no longer writes Blizzard's Edit Mode layouts during
  login.** Layout mismatches are detected without mutation and corrected through
  guided Edit Mode steps, preventing protected aura-map and cooldown-cache
  errors.
- **QUI Chat preserves literal player messages**, including apostrophes and
  percent tokens, instead of treating chat bodies as format templates.

## v5.3-beta1 - 2026-08-31

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Opens the 5.3 beta line with a modern Damage Meter detail workspace, broader
Blizzard-frame styling, and focused combat UI corrections.

### Added

- **Damage Meter rows open a reusable five-pane detail workspace** for spells,
  targets, attackers, and death recaps while row-hover details remain
  independent and interactive.
- **Historical sessions and individual Damage Meter windows have richer
  controls**, with persisted pane sizes and safer combat and Mythic+ state
  selection.
- **Initiative Tasks use QUI's Objective Tracker styling** and refresh with
  Blizzard's native tracking events.

### Changed

- **Unrestricted Blizzard frames remain movable during combat**, while secure
  and proxy-owned frames continue to wait until combat ends.
- **Shared frame styling is more consistent** across Social, talents, Crafting
  Orders, tabs, text, and close controls.

### Fixed

- **Group Frame summon indicators handle secret status values safely** and
  refresh when combat ends.
- **Mail's Open All action keeps the Mail window above overlapping moved
  panels.**

## v5.2.3 - 2026-08-28

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

QUI 5.2.3 expands shared HUD visibility, cross-profile controls, and utility
windows while hardening Action Bars, Cooldown Manager, Objective Tracker, and
Blizzard-owned UI transitions.

### Added

- **Aura Displays and Group / Raid Frames can be pinned across every profile.**
  Individual destination profiles can Ignore the shared source for local edits
  and Apply it again later.
- **Aura Displays have dedicated HUD Visibility controls** for combat, target,
  group, instance, mouseover, mounted, vehicle, flight, opacity, and fade rules.
- **The Alts window is resizable**, preserves its position and dimensions, and
  stops active moves or resizes cleanly when combat begins.
- **Currency tooltips show saved per-character balances**, while account-wide
  currencies show one live Warband total.

### Changed

- **Overflowing QUI Chat tabs open a direct picker**, and conversation tabs
  have close buttons with predictable adjacent-tab selection.
- **Mythic+ enemy forces follow the selected Count, Percentage, or Both
  format**, including current and required counts alongside percentage.
- **Moved Blizzard panels rise above overlapping panels** after QUI restores
  their saved positions.
- **The custom Info Bar Micro Menu no longer duplicates Blizzard's Shop
  button.** Blizzard's native Micro Menu remains the supported Shop path.

### Fixed

- **Action Bar proc glows track the current action immediately** through paging,
  special bars, flyouts, duplicate slots, hidden-bar reveals, and Rotation
  Assist ownership changes.
- **Action Bar range and usability tints respect live and autohide state**, and
  deferred Micro Menu cold starts complete after Blizzard releases temporary
  ownership.
- **Cooldown Manager swipes remain synchronized without full-overlay flashes**
  across ordinary cooldowns, charge recharges, item cooldowns, and GCD-only
  refreshes.
- **Objective Tracker and Mythic+ transitions preserve Blizzard's Scenario
  ownership**, restore the native tracker when QUI's timer closes, and retain
  configured castbar widths.
- **Protected UI updates stay in their native lifecycle.** Cooldown Viewer is no
  longer force-loaded, Group Frame aura layering waits for combat to end, and
  OPie editor widgets are excluded from action-button scans.
- **Freshly shown nameplates initialize absorb bars immediately**, and resource
  bars rebuild automatically after Fluid Form changes.
- **Blizzard's vehicle exit button remains available when leaving is allowed**
  while QUI continues to skin the surrounding override bar.

## v5.2.3-beta10 - 2026-08-28

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Action Bar proc-glow lifecycle corrections for the 5.2.3 beta line.

### Fixed

- **Action Bar proc glows update immediately when their current action
  changes.** Paging, special bars, flyouts, duplicate slots, hidden-bar reveals,
  and Rotation Assist coexistence no longer wait for a later refresh or leave
  stale highlights.

## v5.2.3-beta9 - 2026-08-28

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Aura Display visibility plus Bags, Chat, and Blizzard panel interaction
improvements for the 5.2.3 beta line.

### Added

- **Aura Displays now have their own HUD Visibility controls.** Configure
  combat, target, group, instance, mouseover, mounted, vehicle, flight, fade,
  and hidden-opacity rules without revealing inactive displays.
- **QUI Bags currency tooltips can show tracked totals for every character.**
  Character-specific currencies list saved per-character amounts and a combined
  total, while account-wide currencies show one live Warband total.

### Changed

- **Overflowing QUI Chat tabs are directly selectable.** The overflow menu
  lists every saved and conversation tab with unread counts, and selecting a
  hidden tab scrolls it into view.
- **Whisper conversation tabs are easier to close.** Active and hovered
  conversations expose a close button, and closing the active conversation
  selects the nearest remaining tab.

### Fixed

- **Moved Blizzard panels open above overlapping panels.** Newly shown
  supported panels raise to the front outside combat.

## v5.2.3-beta8 - 2026-08-27

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager swipe synchronization for the 5.2.3 beta line.

### Fixed

- **Cooldown Manager cooldown swipes no longer disappear early.** Ordinary
  abilities, charge recharges, item cooldowns, and GCD-only swipes stay
  synchronized when Blizzard refreshes their timing.

## v5.2.3-beta7 - 2026-08-27

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Alts table readability and persistent window resizing for the 5.2.3 beta line.

### Added

- **The Alts window can be resized from its bottom-right corner.** Its size and
  position persist across reloads, and an active move or resize stops cleanly
  when combat begins.

### Changed

- **Weeklies now has localized column headers**, and both Weeklies and
  Currencies size their left-aligned columns to their longest rendered text.

## v5.2.3-beta6 - 2026-08-27

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Objective Tracker, Cooldown Manager, and castbar lifecycle fixes for the 5.2.3
beta line.

### Fixed

- **Objective Tracker sizing transitions cleanly through Scenarios and
  Delves.** Blizzard's native dimensions return during Scenario content, then
  QUI's configured maximum width and height resume afterward.
- **Objective Tracker styling better respects Blizzard-owned content.** Safer
  refresh paths keep collapse, mover geometry, icons, bars, and backdrops in
  sync without full content scans during combat.
- **Closing or disabling QUI's Mythic+ timer restores Blizzard's Scenario
  tracker** when QUI originally hid it, including combat transitions.
- **Manual castbar widths remain authoritative when Auto-Width is disabled.**
  Anchored castbars and their settings previews use the configured width.
- **QUI no longer force-loads Blizzard's Cooldown Viewer.** Blizzard retains
  ownership of its loading lifecycle and later settings callbacks.

## v5.2.3-beta5 - 2026-08-26

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Objective Tracker taint containment and OPie compatibility fixes for the 5.2.3
beta line.

### Fixed

- **Scenario Objective Tracker layouts stay on Blizzard's native aura path.**
  QUI no longer hooks module layout updates that could taint restricted aura
  reads.
- **OPie macro editing no longer throws errors during QUI keybind scans.** QUI
  skips editor widgets instead of treating any `GetAction` method as an action
  button.

## v5.2.3-beta4 - 2026-08-25

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Settings layout and focused combat UI corrections for the 5.2.3 beta line.

### Changed

- **Cooldown Manager pressed effects apply only to cooldown icon containers.**
  Buff icons no longer expose or receive the effect.

### Fixed

- **Expanding Group Frame aura settings keeps every following control in
  place.** Targeted Spells, Dispel settings, and guidance text remain stacked
  once below the growing aura list.
- **Inactive Aura Display movers remain usable in Layout Mode.** Empty displays
  retain their saved size instead of collapsing.
- **Override Action Bar skinning leaves Micro Menu layout state to Blizzard.**
  Temporary bar transitions no longer risk protected layout changes.

## v5.2.3-beta3 - 2026-08-25

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Blizzard UI ownership and combat-safe Group Frame aura updates for the 5.2.3
beta line.

### Fixed

- **Group Frame aura layering waits until combat ends.** Aura containers no
  longer read protected frame state while combat restrictions are active.
- **Micro Menu ownership survives temporary Blizzard UI transitions.** Override
  Action Bars, Pet Battles, and other external owners keep control until they
  release the native menu.
- **The Info Bar Shop button follows Blizzard's guarded toggle path.** Opening
  the Shop closes other panels and respects Kiosk and frame-toggle restrictions.

## v5.2.3-beta2 - 2026-08-25

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Action Bar autohide tint fixes for the 5.2.3 beta line.

### Fixed

- **Action Bar range and usability colors respect autohide state.** Reloading
  while a bar is fully hidden or partially faded no longer reveals those colors
  early, and the saved tint returns only when the bar is fully shown.

## v5.2.3-beta1 - 2026-08-24

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Opens the 5.2.3 beta line with account-wide feature pins, automatic runtime
refreshes, and Cooldown Manager taint containment.

### Added

- **Aura Display and Group / Raid Frame settings can be pinned across every
  profile.** The current profile supplies the shared settings, while individual
  profiles can Ignore or Apply the pin without changing the source.

### Fixed

- **Action Bar range and usability tints clear when their live condition
  ends.** Buttons repaint after mount and display changes and no longer retain
  stale range or unusable overlays.
- **Druid Resource Bars follow automatic form changes.** Fluid Form transitions
  rebuild the active resource and reveal Cat Form combo points.
- **Cooldown Manager Edit Mode corrections no longer leave native viewers
  running in a tainted session.** QUI requires a reload after saving the
  corrected layout and defers pooled-frame reclaims until Blizzard finishes
  acquisition.

## v5.2.2 - 2026-08-24

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

QUI 5.2.2 expands profile sharing, combat feedback, and group tools while
hardening Cooldown Manager, protected UI, and native event handling.

### Added

- **Feature settings can be shared across profiles.** Aura Displays and Group /
  Raid Frames can copy or pin settings without replacing click-cast bindings.
- **Tracked aura displays can keep inactive icons visible.** Choose active-only,
  instance-only, or always-visible placeholders with desaturated styling.
- **Group-frame click-casting supports items.** Bind items to mouse buttons,
  keyboard keys, or the mouse wheel.
- **Group tools expose more actionable state.** Debuff gradients show
  non-dispellable types, and raid releases can require Ctrl after a safety delay.
- **Combat modules gain focused controls.** Cooldown Manager cooldown-icon pressed effects,
  Totem Bar sizing, and Damage Meter item-level tooltips are configurable.

### Changed

- **Action Bar range and usability colors follow native state events.** Updates
  stay current through slot and paging changes without disabling shared events.
- **Translations cover the complete settings surface.** All ten non-English
  locale overlays include the previously missing interface text.

### Fixed

- **Cooldown Manager follows Blizzard's live cooldown sources.** Consumables,
  charges, aura phases, item counts, cast highlights, and partial source updates
  remain correct through combat, pooling, and remapping.
- **Protected UI paths remain safe and current.** The Lust Timer, castbars, bank
  controls, and combat-reload startup avoid restricted mutations and stale state.
- **Group-frame visuals refresh consistently.** Names, range fades, life-state
  colors, debuff indicators, and hidden aura buttons track their live state.
- **Inactive tracked buff bars hide after Layout Mode exits.** Preview state no
  longer leaves inactive owned bars visible.

## v5.2.2-beta9 - 2026-08-24

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Group-frame awareness, raid-release protection, and combat-feedback fixes for
the 5.2.2 beta line.

### Added

- **Raid releases can require Ctrl after a three-second safety delay.** Enable
  Block Release in Raids to reduce accidental releases before a battle rez.
- **Group frames can show non-dispellable debuff types as health gradients.**
  Actionable dispels retain the full overlay and cleanse-ready glow.
- **Cooldown Manager cooldown icon containers have configurable pressed effects.**
  Choose Off, Blizzard Default, or QUI independently for each container.

### Fixed

- **Group-frame range fading preserves life-state visuals.** Dead, offline, and
  other state fades no longer get replaced by the range result, and invisible
  aura buttons no longer intercept mouse input.
- **Action Bar range and usability colors follow native state events.** Button
  tinting stays current through paging, stance, and combat transitions.
- **Cooldown Manager feedback follows the active icon and action.** Cast
  highlights and held-press effects work across reanchored, pooled, and remapped
  icons without carrying stale state between abilities.
- **Inactive tracked buff bars hide after Layout Mode exits.** Preview state no
  longer keeps an inactive owned bar visible.

## v5.2.2-beta8 - 2026-08-24

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Combat-safe Lust Timer, castbar anchoring, and Cooldown Manager count fixes for
the 5.2.2 beta line.

### Fixed

- **The Lust Timer follows Blizzard's live aura state.** Its countdown and
  visibility stay current when Lust is applied or expires during combat.
- **Target and boss castbars avoid protected unit-frame anchors.** Configured
  position and width are preserved without inheriting restricted geometry.
- **Owned cooldown icons show spell cast and use counts.** Resource counts such
  as Vengeance Soul Fragments display through secret-safe native sinks.

## v5.2.2-beta7 - 2026-08-23

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager proc-glow cleanup for the 5.2.2 beta line.

### Fixed

- **Cooldown Manager proc glows stop when icons are released.** Blizzard pool
  releases and QUI factory cleanup now stop owned glow state, preventing stale
  animations from carrying into recycled icon frames.

## v5.2.2-beta6 - 2026-08-23

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Combat UI additions, search-routing fixes, and completed locale coverage for
the 5.2.2 beta line.

### Added

- **Group-frame click-casting supports items.** Drag an item into a binding and
  trigger it with a mouse button, keyboard key, or mouse wheel.
- **Tracked nameplate debuffs can tint health bars.** Configure the color and
  opacity applied while a tracked aura is active.
- **Damage Meter tooltips show player item level.** Hovered player rows use the
  shared inspection cache and refresh when asynchronous inspection completes.
- **Totem Bar buttons can be resized.** A new Button Size setting updates the
  bar layout.

### Changed

- **Translations cover previously missing UI text.** All ten non-English locale
  overlays now include the previously untranslated settings and interface text.

### Fixed

- **Stopped boss castbars stay hidden.** HUD visibility refreshes no longer
  reveal a castbar after its boss frame disappears.
- **Settings search opens the intended destination.** Group Frames, Nameplates,
  and Action Bars results now resolve to their correct subpages.

## v5.2.2-beta5 - 2026-08-23

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Profile sharing, aura-display visibility, and combat-reload hardening for the
5.2.2 beta line.

### Added

- **Feature settings can be shared across profiles.** Aura Displays and Group /
  Raid Frames can copy settings and anchors from another profile or stay pinned
  to a source profile without replacing click-cast bindings.
- **Tracked aura displays can keep inactive icons visible.** Choose active-only,
  instance-only, or always-visible placeholders with desaturated icon styling.

### Fixed

- **Combat reloads preserve protected UI ownership.** Cooldown Manager, Chat,
  Info Bar, Minimap, and Travel initialize or refresh through their safe startup
  paths without blocked geometry or stale native frames.
- **Cooldown charge and aura-phase state follows Blizzard's live sources.** Owned
  icons retain native charge metadata and suppress eligible inactive aura phases.
- **Bank and guild-bank controls use native protected flows.** Tab purchases,
  guild-money dialogs, combat state, cursor deposits, and item tooltips stay in
  sync with Blizzard's bank APIs.
- **Group-frame names refresh their live layout.** Anchor, justification, bottom
  padding, and party/raid preview context update without requiring a reload.

## v5.2.2-beta4 - 2026-08-22

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager target-debuff, custom-bar storage, and consumable fixes for
the 5.2.2 beta line.

### Fixed

- **Target-debuff cooldowns repair stale linked state.** Eligible Essential
  and Utility entries recover their native cooldown display while preserving
  Blizzard's timing ownership.
- **Custom bars keep stable profile storage.** Custom containers migrate to
  their canonical nested store without overwriting built-in container settings.
- **Consumable categories resolve owned items consistently.** Cooldowns,
  counts, usability, range state, tooltips, secure clicks, and debug identity
  follow the currently owned potion or consumable.
- **Secret duration values remain comparison-safe.** Consumable and cooldown
  refreshes avoid unsafe comparisons when the client returns protected values.

## v5.2.2-beta3 - 2026-08-21

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager cross-unit aura refresh and combat-safe reanchor fixes for
the 5.2.2 beta line.

### Fixed

- **Linked aura refreshes follow self-unit changes.** Cooldown icons now
  refresh when linked auras appear or change on another self unit, including
  pet aura deltas and unknown/full refreshes.
- **Aura-phase reanchors preserve native ownership.** Native cooldown timing
  stays Blizzard-owned while QUI-owned replacements handle suppressed phases,
  including expiry and duplicate-update guards.
- **Combat refreshes defer protected work.** Aura-phase transitions queue
  reanchors until combat ends instead of mutating protected frames in combat.
- **Consumable cooldowns refresh consistently.** Linked aura state,
  visibility, and cooldown bling now update for consumable entries.

## v5.2.2-beta2 - 2026-08-21

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager aura timing and runtime safety fixes for the 5.2.2 beta line.

### Fixed

- **Cooldown Manager aura timing follows stable ownership metadata.** Aura-
  phase display changes now reanchor correctly when tracked aura state changes.
- **Keystone insertion closes QUI's bag takeover.** The bag takeover state now
  releases after a keystone is inserted.
- **Quest auto-acceptance requires a strict boolean result.** Protected or
  non-boolean values no longer accidentally authorize automatic acceptance.

## v5.2.2-beta1 - 2026-08-21

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Opens the 5.2.2 beta line with tracked buff-bar color override fixes.

### Fixed

- **Tracked buff bars respect configured per-spell colors.** Overrides now
  apply through the live renderer for configured and linked spell identities
  instead of falling back to class color.

## v5.2.1 - 2026-08-20

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

QUI 5.2.1 completes the aura-display and combat-safety work from the beta
series, with incoming-cast tracking and group-frame dispel improvements.

### Added

- **Incoming casts can be tracked in a dedicated display.** Configure and
  place incoming-cast bars alongside the rest of the QUI combat HUD.

### Changed

- **Aura displays support configurable row layout.** Set row direction,
  alignment, and spacing while keeping editor previews matched to runtime.
- **Cooldown Manager refresh paths do less unnecessary work.** Aura callbacks,
  lookup paths, and changed-icon updates preserve state with less churn.

### Fixed

- **Cooldown Manager aura and cooldown state stays safe and complete.** Secret-
  safe stacks, duration objects, metadata, native swipes, and aura-phase
  styling survive refreshes without exposing protected values.
- **Combat and roster refreshes stay current.** Action-bar pings, target auras,
  tracked bars, keybind labels, objective tracking, and UI-hider state recover
  without stale indicators or unnecessary combat allocations.
- **Group-frame dispel indicators follow live unit state.** Dispel feeder slots
  respect unit life state, player-dispellable types, frame alpha, and Enrage
  coverage.

## v5.2.1-beta7 - 2026-08-20

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager aura and cooldown refresh fixes, plus incoming-cast tracking
and group-frame dispel improvements.

### Added

- **Incoming casts can be tracked in a dedicated display.** Configure and place
  incoming-cast bars alongside the rest of the QUI combat HUD.

### Fixed

- **Cooldown Manager aura state stays safe and complete.** Secret-safe stacks,
  duration objects, metadata, native swipes, and aura-phase styling survive
  refreshes without exposing protected values.
- **Combat refreshes avoid unnecessary allocations and relayout work.** Aura
  callbacks, lookup paths, and changed-icon updates now preserve state with less
  churn.
- **Group-frame dispel indicators follow live unit state.** Dispel feeder slots
  respect unit life state, player-dispellable types, frame alpha, and Enrage
  coverage.

## v5.2.1-beta6 - 2026-08-20

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Action-bar ping, combat tooltip, Objective Tracker, roster, and Raid Buffs
refresh fixes.

### Fixed

- **Action-bar pings preserve sender formatting.** Ping messages now render the
  sender and role text through Blizzard's expected chat format.
- **Roster-driven group-frame state stays current.** Roster changes refresh
  missing Raid Buffs, click-cast state, targeted spells, and aura displays
  without stale indicators or unnecessary combat allocations.
- **Combat tooltip content remains safely scoped.** Custom tooltip content is
  kept out of combat while visual skinning continues to refresh.
- **Objective Tracker and UI-hider updates recover after roster changes.**
  Widget pools and hidden-frame state now catch up when the relevant UI changes.

## v5.2.1-beta5 - 2026-08-19

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager visibility and refresh fixes for global recovery, GCD swipes,
secret values, and consumable identities.

### Fixed

- **Cooldown completion refreshes stay current without redundant work.** Idle
  resolution, coalesced completion updates, and targeted cast refreshes now
  keep visible cooldowns synchronized.
- **GCD and secret recovery state stays safe.** Disabled GCD swipes remain
  hidden, recovery categories avoid unreadable values, and global recovery
  matching remains trusted.
- **Consumable cooldowns preserve their spell and item identities.** Payloads
  now carry the identities needed to keep item-backed cooldowns visible.

## v5.2.1-beta4 - 2026-08-17

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Aura display layout and tracked-spell mapping improvements.

### Added

- **Display-level aura row layout controls.** Configure row direction,
  alignment, and spacing while keeping editor preview geometry matched to the
  runtime display.

### Fixed

- **Tracked spells preserve linked aura candidates.** Multi-aura mappings now
  retain every linked aura ID instead of collapsing to one resolved ID.
- **Aura display bounds follow the configured layout.** Multi-icon rows and
  upward or downward growth now measure and place elements along the correct
  axis without overlapping neighboring rows.

## v5.2.1-beta3 - 2026-08-16

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Secret-value safety and combat-layout fixes for Cooldown Manager and the
character pane.

### Fixed

- **Cooldown Manager rejects secret values at resolver boundaries.** Aura,
  cooldown, item, slot, and totem paths no longer pass unreadable values into
  cached state, metadata, or DurationObject construction.
- **Opaque aura presence remains usable without exposing payloads.** Secret
  aura results are represented as clean presence metadata and are not memoized.
- **Character-pane layout updates immediately during combat.** Scale,
  decorations, equipment slots, model, and stats layout no longer wait for
  combat to end.

## v5.2.1-beta2 - 2026-08-16

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Cooldown Manager custom aura rows now use Blizzard's secure aura containers
where supported, so mixed cooldown and aura layouts can collapse and refresh
safely through combat and target changes without losing their configured order
or styling.

### Fixed

- **Dynamic mixed custom aura rows stay accurate in combat.** Eligible
  right-growing, single-row bars prepare secure aura runs out of combat, then
  follow active-only visibility without forbidden combat layout work; order,
  sizing, spacing, and styling remain intact.
- **Target auras refresh on friendly and enemy swaps.** Helpful and harmful
  target routes update unit identity and visibility without leaving stale icons
  or empty-run spacing.
- **Existing aura configuration keeps its behavior.** Fixed and manual layouts,
  clickables, per-spell overrides, glow effects, and unsupported visibility
  modes keep their existing renderer, while external skins retain their texture
  crop.
- **Tracked buff bars and action-bar keybind labels stay current.** Native
  tracked bars preserve Blizzard state through pairing gaps and live active
  state changes, while keybinds rebuild after action-slot changes.

## v5.2.1-beta1 - 2026-08-16

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

A combat-safety fix pass for Cooldown Manager and resource bars: Roll the
Bones bars can reach their live Blizzard variant again, rune and fragmented
resource displays keep updating, and aura previews match their configured
size.

### Fixed

- **Roll the Bones buff bars follow the active combat variant.** Tracked bars
  preserve Blizzard's linked spell family for frame pairing when the live
  singular variant is unreadable, allowing the native name and icon to reach
  QUI's existing mirror sinks.
- **Rune and fragmented resource displays keep updating in combat.** Secret
  resource values pass directly to the game's display sinks instead of being
  compared or converted in Lua, while the last readable rune state remains
  available for layout decisions.
- **Cooldown Manager avoids secret-state control flow.** Tracked-bar layout and
  repair paths no longer branch on combat-unreadable UI state.
- **Aura bar previews match the configured frame size.** Preview geometry now
  uses the same dimensions as the rendered aura bar.

## v5.2.0 - 2026-08-16

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

QUI 5.2 expands profile management, aura-display setup, and objective tracking
while delivering a broad reliability pass for action bars, Cooldown Manager,
group frames, and other combat-facing modules. The beta1 through beta6 entries
below contain the complete fix-by-fix history.

### Added

- **Named account-wide nameplate profiles.** Create, rename, delete, assign by
  specialization, import, and export nameplate setups. Existing per-spec
  presets migrate automatically.
- **Guided load conditions for aura displays.** Pick classes,
  specializations, roles, and encounters from lists, with a faster display
  list, quick creation, and a focused preview.
- **Objective tracker styling.** Skin progress bars and recolor in-progress
  bullets and completed-objective checkmarks.
- **Quick feature toggles in the options sidebar.** Applicable feature
  sections expose their master switch beside the section name.
- **Group frame health and tracked-aura styling.** Set a custom health color
  when class coloring is off, and configure tracked-aura bar orientation and
  appearance.
- **New 12.1 consumables in macro dropdowns.** Midnight potions, flasks, and
  the Tides Vantus Rune are available to consumable macros.

### Fixed

- **Action bars stay responsive in combat.** Cooldowns, glows, pressed states,
  icons, paging, stances, assisted-rotation indicators, and protected updates
  now remain live or safely queue until combat ends.
- **Cooldown Manager state stays accurate.** Spell variants, tracked buff
  bars, tooltips, keybind labels, frame levels, row opacity, and in-combat
  refreshes no longer drift or stall.
- **Objective and Mythic+ trackers keep updating.** Skinned tracker geometry,
  boss kills, objective names, and weighted progress catch up safely through
  combat.
- **Group frame colors and expiring aura bars update correctly.** Health tints
  route through the shared feeder and tracked bars recolor during expiration.
- **Bag overlays, dark-skinned mail, module-aware skinning, and community help
  links work as intended.**

### Changed

- **Cooldown Manager mouseover detection does less per-frame work.** A
  viewer's child list is built once per frame instead of once per child.

## v5.2.0-beta6 - 2026-08-16

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

A fix pass across action bars, group frames, and the objective tracker: QUI's
own action buttons stop dropping updates and throwing blocked-action errors in
combat, group frame health colors and tracked aura bars work again, and the
skinned objective tracker and Mythic+ timer keep updating through a fight.

### Added

- **Quick feature toggles in the options sidebar.** Applicable feature
  sections expose their master switch beside the section name, synchronized
  with both Feature Toggles and the feature's own General tab.
- **Health bar colors for group frames without class coloring.** Group
  frames can set their own health bar color when class coloring is off.
- **Orientation and styling options for tracked aura bars.** Group frame
  tracked aura bars expose orientation and styling controls alongside the
  existing tracked aura settings.

### Fixed

- **Action bar buttons keep painting in combat.** QUI's action buttons
  inherit the game's own button behaviour, and several of its update paths
  either read values that go unreadable in combat or write protected
  attributes, which silently stalled cooldowns, glows, and pressed states
  until the fight ended. QUI now paints those buttons itself and queues the
  protected writes until combat drops.
- **The assisted rotation arrow shows on QUI's action bars.** The arrow
  overlay marking the assisted combat rotation action was never created on
  QUI-owned buttons, and its repaint timer could keep running against a
  stale slot.
- **The skinned objective tracker keeps updating.** Reading the tracker's
  own geometry in combat froze its layout after the first unreadable value;
  the tracker now holds position instead of stalling.
- **Mythic+ timer objectives and progress bar update again.** Boss kills,
  objective names, and the weighted progress bar are driven directly from
  the game's values and catch up when combat ends.
- **Group frame health colors and expiring aura bars work again.** Health
  tints route through the shared aura feeder, and tracked aura bars recolor
  during their expiring window.
- **Tracked buff bars stay on the variant that actually rolled.** A buff bar
  paired to one of the game's frames could freeze on whatever variant was
  live when a fight started; its mirror now keeps ticking for as long as the
  pairing exists.
- **Cooldown Manager row opacity survives layout changes.** Reanchoring a
  row's icons no longer resets their configured opacity.
- **Cooldown Manager tooltips no longer error on unreadable auras.**

### Changed

- **Cooldown Manager mouseover detection does less work per frame.** The
  detector rebuilt a viewer's whole child list once per child; it now builds
  it once per frame.

## v5.2.0-beta5 - 2026-08-15

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

A focused Cooldown Manager pass: Frame Levels controls work again, tracked
buff bars mirror their paired icon exactly, and tooltips can show aura
spell IDs.

### Added

- **Show Aura Spell ID tooltip setting.** A new tooltip toggle surfaces the
  client's aura spell ID line on buff and debuff tooltips, re-applied at
  login so the choice survives sessions.

### Fixed

- **Frame Levels sliders move Cooldown Manager containers again.** The
  Frame Levels tab wrote layering keys no Cooldown Manager container ever
  read, and the game's own viewers were never leveled alongside them; both
  now route through per-container keys so the sliders visibly reorder the
  HUD.
- **Tracked buff bars mirror their paired icon every update.** Multi-variant
  buff bars could still show a stale variant between refreshes; the bar now
  copies its paired icon's visuals on every tick and resolves tooltips by
  aura instance, so the bar and its tooltip always show the variant that
  actually rolled.

## v5.2.0-beta4 - 2026-08-15

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Aura displays gain proper load condition pickers, and a fix pass across
action bars, Cooldown Manager, and skinning: combat cooldowns stay live,
tracked buff bars follow spell variants, double keybinds are gone, and
skinning respects module toggles.

### Added

- **Load condition pickers for aura displays.** Aura displays now pick
  their load conditions from lists — classes, specializations, roles, and
  encounters — instead of typing comma-separated IDs, alongside a reworked
  display list with quick create and a single-display preview.

### Fixed

- **Action bar cooldowns, glows, and pressed states stay live in combat.**
  Reading a button's action in combat can hand back an unreadable secret
  value, which silently skipped cooldown paints until the fight ended. All
  slot consumers now resolve the slot from the button's action attribute,
  which is never secret.
- **Cooldown Manager icons no longer drop in-combat updates.** When a
  cooldown event carries a spell that cannot be identified mid-combat, the
  viewer now refreshes all icons instead of dropping the update.
- **Tracked buff bars follow the active spell variant.** Multi-variant
  buffs rendered the wrong bar because tracked-bar matching ignored the
  linked spell; the linked variant now leads resolution and carries its
  own name and icon onto the bar.
- **Cooldown Manager keybind labels no longer double up.** The keybind
  sweep labelled both a native icon and its invisible click shell, drawing
  two overlapping keybind texts whenever the two drifted apart.
- **Edit Mode layouts save against the right layout list.** Both places
  QUI writes Edit Mode layouts now follow the client's own indexing
  convention, so a save can no longer edit a layout you never had active.
- **Objective tracker styling no longer runs inside protected code.** Line
  icon styling is deferred out of the game's secure hooks and each styled
  frame is isolated, so one bad frame only costs its own styling.
- **Skinning leaves disabled modules alone.** The world map and character
  pane refreshers ran on profile changes even with their modules turned
  off, burying third-party map buttons and restyling the character pane
  uninvited.

## v5.2.0-beta3 - 2026-08-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

An action-bar reliability pass plus skinning fixes: cooldowns and icons keep
updating in combat, tooltips stay skinned, the micro menu survives vehicle
exits, and the special bars get their own settings tabs.

### Added

- **Special bars get their own settings tabs.** Totem Bar, Raid Markers, Bag
  Bar, and a combined Extra & Zone page now have their own sub-tabs under
  Action Bars instead of hiding at the bottom of the Per-Bar dropdown, and
  the raid markers bar picks up button size and spacing sliders.

### Fixed

- **Action bar cooldowns no longer freeze mid-fight.** In combat a button's
  action can become an unreadable secret value; one throw inside the shared
  cooldown painter froze every swipe until leaving combat. The painter now
  handles secret state and paints undecidable cooldowns straight from the
  game's duration objects, and pet and stance buttons use the same path.
- **Action bar icons repaint on page and stance changes.** The owned icon
  pipeline never repainted on paging or stance switches and scheduled no
  pass on leaving combat, so icons could stay stale until moused over.
- **Edit Mode no longer re-taints every login after a pending save.** A
  session interrupted mid-save re-ran the tainted layout save at every
  login with no way to clear it.
- **The micro menu recovers its size and layout after vehicle exits.** The
  override-bar reclaim brought it back shrunk and stacked through the
  taint-recovery path.
- **Tooltips stay skinned after the first widget tooltip.** Stale widget
  state latched on the tooltip's widget container and made every later
  tooltip read as widget-active, which stopped skinning until reload; the
  check now only asks whether a widget container is actually shown.
- **The scenario and widget objective trackers are left alone.** Styling
  their pooled blocks corrupted the shared widget pool behind them, so QUI
  now skips those two trackers entirely; they keep the stock look.

## v5.2.0-beta2 - 2026-08-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Two features: nameplate profiles you can name and share, and an objective
tracker that matches the rest of your UI.

### Added

- **Named nameplate profiles with import/export.** Nameplate setups are now
  account-wide named profiles instead of numbered per-spec presets: create
  them, rename them, delete them, assign them per specialization, and share
  them as import/export strings. Existing spec presets are migrated into
  named profiles automatically.
- **Objective tracker progress bars and icons.** The Skinning page can now
  replace tracker progress bars with flat skinned bars in a color of your
  choice, and recolor the bullet points next to objectives in progress and
  the checkmarks next to completed ones.

## v5.2.0-beta1 - 2026-08-14

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

An action-bar taint pass plus small fixes: re-showing a bar in combat no
longer throws blocked-action or cooldown errors, bag icon overlays sit on the
button again, opened mail is readable with the dark skin, and the new 12.1
consumables are in the macro dropdowns.

### Added

- **New 12.1 consumables in the macro dropdowns.** Liquid Luster, Alluring
  Nostrum, Concentrated Silvermoon Health Potion, the fleeting Silvermoon
  variants, and Vantus Rune: Tides are now available in the consumable macro
  definitions and dropdowns.

### Fixed

- **Re-showing an action bar in combat no longer throws errors.** Leaving a
  vehicle or override bar mid-combat could trigger blocked SetAttribute and
  rejected cooldown errors; QUI's buttons no longer run Blizzard's tainted
  show handler and are kept out of Blizzard's event dispatch entirely.
- **Bag item icon overlays line up again.** The overlay texture was pinned at
  a fixed size in the button center, so resized bag buttons drew it
  misplaced. It now anchors to the button itself.
- **Opened mail is readable with the dark skin.** Hiding the parchment left
  the dark-ink letter body, subject, sender, and invoice text nearly
  invisible; each text type is now recolored explicitly.
- **The Help page's community links work again.** The Discord, GitHub, and
  CurseForge links point at the current QUI homes.

## v5.1.0-beta6 - 2026-08-13

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

A polish pass on icons: cooldown manager borders draw crisp at every scale,
duration and stack text is styled again, and the buff and debuff border
controls are back — now per strip.

### Added

- **Per-strip border controls for buff and debuff icons.** Each aura strip can
  now show or hide its icon borders and set its own border thickness, on top
  of the global setting.

### Fixed

- **Cooldown manager borders are crisp again.** Icon rectangles are snapped to
  physical pixels before borders are drawn, so a border no longer lands
  between pixels and comes out blurry or a pixel thicker on one side at odd
  UI scales.
- **Duration and stack text on cooldown icons follows its settings again.**
  Icons the cooldown manager rebuilds mid-combat skipped the text pass, so
  countdown and stack numbers could sit in the wrong corner with the wrong
  font. They are re-anchored and restyled now. Options dropdowns also open
  scrolled to the top instead of wherever the last menu left off.
- **Buff and debuff icon borders obey the border settings again.** The global
  border toggle and thickness had stopped being applied to aura icons.

## v5.1.0-beta5 - 2026-08-13

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

One fix for players carrying settings over from older versions: custom text
colors no longer error out the resource bars.

### Fixed

- **Custom resource bar text colors from old profiles work again.** Older
  profiles saved the custom text color in a different table shape than the
  current options panel writes. Reading it the new way produced a nil color
  and threw "bad argument" on every secondary power bar update, spamming
  errors whenever the bar refreshed. Both shapes are now accepted, with a
  white fallback if the saved color is missing or malformed.

## v5.1.0-beta4 - 2026-08-13

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Two fixes that keep QUI out of Blizzard's own code: the vehicle bar can hide
itself again, and cooldown swipes stop flickering.

### Fixed

- **Leaving a vehicle no longer jams the override bar.** Blizzard's slide-out
  code read a field QUI had tainted, so the final hide was blocked — the bar
  could stick on screen with an "Interface action failed" error. QUI's action
  buttons now stay out of the event table Blizzard reads, the micro menu is
  moved back directly instead of through Blizzard's repositioning call, and a
  bar that still gets stuck hides itself as soon as it legally can.
- **Cooldown swipes stop flickering.** Two writers alternated on the swipe
  draw flag: Blizzard rewrote it on every cooldown event and QUI forced it
  back moments later. The flag belongs to Blizzard again, and recharging
  charge spells return to their native edge-only look.

## v5.1.0-beta3 - 2026-08-12

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

A short follow-up to beta2: resource bars that keep working in combat, two
action bar fixes that keep QUI out of Blizzard's own code, and one new option
for aura duration text.

### Added

- **Hide Time Unit** for aura duration text, per text region. Shows `4` instead
  of `4s`; durations over 90 seconds keep their m/h/d unit.

### Fixed

- **Resource bars keep drawing in combat.** On 12.1 the client can hand back a
  protected power value, and the bar took a separate path whenever it did —
  dropping its text placement, tick marks and indicator lines for as long as the
  value stayed protected. It now renders the same way either way: the value goes
  straight to the bar and to the text, and indicator lines are positioned by the
  game instead of by arithmetic QUI is no longer allowed to do. Soul fragments
  show their real count rather than falling back to zero, and both power bars
  reuse their frame instead of stacking a second one over the first.
- **Action bar cooldowns stay off Blizzard's own fields.** The loss-of-control
  swirl was stored on a field Blizzard's code reads, so that code inherited QUI's
  taint; it lives on a private field now. A button that carries its own
  assisted-combat rotation frame builds that frame itself instead of receiving a
  second one.
- **The original QUI logo is back.**

## v5.1.0-beta2 - 2026-08-12

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

The first build with real work on the 5.1 line: aura displays you place
yourself, a hidden-players filter for group frames, and a run of fixes for
settings that looked like they were doing nothing.

### Added

- **Aura displays you place yourself.** Build a display, point it at a unit,
  filter it per unit, give it load conditions and drag it where you want it.
  Displays can be renamed, and a reaction can be parked out of the way.
- **A hidden-players filter for group frames**, to keep specific players off the
  raid frames.
- **Plate Scale for nameplates** (Nameplates → Behavior). One slider grows the
  whole plate — bar, text, icons and borders together — and the clickable area
  grows with it, so plates stay clickable at their edges. It multiplies on top
  of Target Scale and the simplified-plate scale rather than replacing either.
- **Item cosmetic overlays in bags**, on live and cached bag buttons alike.

### Fixed

- **Cast on Key Press now does something.** Owned action buttons dispatched
  through a path that forced casting on key release, so the setting wrote a
  value nothing ever read. Abilities fire on the press when it is on.
- **Skins survive being loaded early.** When another addon force-loaded a
  Blizzard frame before QUI had a profile, the skin's one-shot fired against a
  profile that did not exist yet and never came back — profession windows and
  their siblings stayed unskinned for the rest of the session.
- **QUI no longer runs other addons' code while sweeping for action buttons.**
  The sweep classified frames by calling a method on every global, which threw
  inside a widget library's generated methods and surfaced as that addon's
  error with QUI's frames underneath it.
- **Duplicate abilities in the cooldown composer.** A spell the client replaces
  with an override was tracked under whichever ID happened to be stored, so it
  could be offered as available while already owned, or appear twice in a built
  list.
- **Group frame headers stop churning.** Re-configuring a header rewrote every
  secure attribute even when nothing had changed, forcing a re-layout each time.
- **Orphaned movers are released** instead of lingering in Layout Mode.
- **The nameplate settings preview opens at real size.** It used to open zoomed
  all the way in; the grip now zooms both ways from life size.

### Changed

- **The Alts window is translated.** It had been hard-coded English throughout,
  and the `Back` label it shared with a cloak slot and a UI layer is split so
  each reads correctly in every language.
- **Terminology is consistent across all ten locales** — frame and spec wording
  unified, realm and roster wording unified, five mistranslations corrected and
  the hidden-players strings translated everywhere.
- **Discord announcements come only from tagged releases.** The workflow that
  posted a second notification on every feature-branch push is gone.
- The vendored Blizzard API corpus is refreshed to 12.1.0.69273.

## v5.1.0-beta1 - 2026-08-11

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

Opens the 5.1 beta line. No addon code changes: this ships the 5.0.0 tree and
moves the version on, so the next round of work has a beta channel to land in.

### Changed

- Documentation only. The README pointed at an archived repository whose
  documentation site had been switched off, and its migration guide had been
  collapsed by an old rename into instructions that told you to copy a file over
  itself. The docs site still advertised support for 12.0, which this build does
  not load on, and still described a build from June.
- The addon list now credits **Zol** alongside **Drew** as the author.

## v5.0.0 - 2026-08-11

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

The 5.0.0 line, released. Nameplates become their own addon, nameplates and
group frames and unit frames move onto one shared aura engine, the suite drops
from 22 addon folders to 11, and QUI adapts to 12.1's stricter rules about what
an addon is allowed to read. Everything below landed across alpha1 to beta4; the
per-build entries under this one carry the full detail.

### Added

- **Nameplates are their own addon**, with a setup wizard and a settings preview
  that renders a real plate 1:1 and follows whatever you are editing.
- **Every plate type gets its own config** — pets and minions, friendly units,
  bosses and elites, minor and trivial units, enemy players and enemy NPCs —
  picked from a dropdown with a Copy From control.
- **Target indicators** (arrow, brackets and glow line), class power pips on the
  target plate, execute-threshold health colouring and threat colour mapping.
- **A nameplate Visibility tab** with an enemy-plate master toggle, friendly NPCs
  exposed, and Minions nesting Guardians, Pets and Totems on both sides.
  `Show In Instances` is a never / name-only / always choice.
- **Pandemic glow on aura icons**, driven by the game's own pandemic region
  rather than a timer QUI approximates, so it stays in step with the real
  duration.
- **Dispel borders and stealable buffs come from the game.** An aura element can
  be set to `Debuffs + Stealable Buffs` or `All Auras`.

### Changed

- **One aura engine drives nameplates, group frames and unit frames**, so an
  element configured on one behaves the same on the others.
- **Name-only is a real render mode** — QUI draws the name and hides the bar and
  aura containers instead of restyling Blizzard's own text.
- **The suite is 11 addon folders instead of 22.** Locales ship packed, so only
  the language in use is ever compiled, and login memory drops by roughly 2.3 MB.
- **Settings search is 2.5–3x faster.** One English index ships instead of ten
  translated copies, and typing the English term still finds the translated row
  on non-English clients.
- **The options panel opens instantly**, building on the first frame after login,
  and moving between settings tabs reuses the page it already built.
- **Every non-English locale is actually translated now.** Nine of the ten had
  been falling back to English for roughly 900 strings each.
- **Atonement tracking no longer reads the combat log.** 12.1 closed combat log
  events to addons, so the counter watches auras directly.

### Removed

- **The Brez counter's resurrection list.** Naming who battle-rezzed whom needed
  combat log events, which 12.1 does not give addons. The charge count, the
  recharge timer and the per-pull tally are unaffected.

### Upgrading

4.x to 5.0 is an install over the top: the same addon folders and the same saved
variables (`QUIDB` and `QUI_StorageDB`), so nothing moves by hand. Profiles
migrate to the current schema on first login and are backed up beforehand —
`/qui migration status` and `/qui migration restore` expose those backups.

If you hand-installed 5.0.0-alpha29 or earlier, the eleven `QUI_OptionsSearch`
folders are left behind after updating. Nothing loads them; delete them.

## v5.0.0-beta4 - 2026-08-11

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Missing raid buff icons were unreliable.** The indicator could keep showing
  a buff as missing after it had been cast, miss the change entirely when the
  game reported an aura update it could not fully read, or flag a buff as
  missing because the ally carrying it had moved out of range. Range, specialization
  and aura-change handling were all reworked so the icon follows the real state.
- **Missing raid buff names and icons could stay wrong for the session.** When
  the indicator was built before the game had finished loading spell data, the
  English placeholder name and the question-mark icon were cached permanently,
  so on a non-English client the buff kept the wrong label. Both now refresh
  until the real values are available.

## v5.0.0-beta3 - 2026-08-11

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Fixed

- **Friendly NPC nameplates could not be turned on.** Auto-Hide shipped with
  friendly player and NPC nameplates hidden, and that setting quietly outranked
  the one on the nameplate page, so ticking Friendly NPCs there changed nothing
  and the game's own Nameplates options showed the option off. Both pages now
  read and write the same setting, so either one turns it on and it stays on.
- **Settings rows escaped the options window.** Toggling a nameplate visibility
  option left cards and checkboxes drawing loose over the game world while the
  panel below them went blank, until the page was reopened.

### Changed

- **Auto-Hide's two nameplate rows now read "Friendly Nameplates" and "Friendly
  NPCs".** They are the same two settings as the nameplate page's Visibility
  tab rather than separate ones that fought it, so ticking a box now means show,
  not hide, and both pages stay in step.

## v5.0.0-beta2 - 2026-08-10

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

### Added

- **Pandemic glow on aura icons.** An icon flashes once its aura enters the
  refresh window. The glow is driven by the game's own pandemic region rather
  than a timer QUI approximates, so it stays in step with the real duration.
- **Dispel borders and stealable buffs come from the game.** Border colour and
  artwork per dispel type are handed to Blizzard's aura button instead of being
  redrawn on top of it, and an aura element can now be set to
  `Debuffs + Stealable Buffs` or `All Auras`.

### Changed

- **Moving between settings tabs is instant.** Each tab body is built once per
  variant and kept, so switching unit, plate type or context reuses the page it
  already built instead of rebuilding it.
- **Nameplate settings open on Enemy NPCs**, which is the plate type most people
  are there to edit.
- **QUI no longer adds an entry to the game's Settings > AddOns list.** It held
  one button that opened the QUI panel, which `/qui` already does.
- **A suite-wide consistency pass** landed under this release: shared helpers
  replace hand-rolled duplicates for time formatting, accent-insensitive search
  and secret-value guards, and a long tail of settings keys nothing ever read
  are gone. No behaviour changes with it; it is groundwork for 12.1's stricter
  rules about what an addon may touch.

### Fixed

- **Edit Mode could get stuck asking to reload.** When the game refused to save
  a cooldown manager layout, QUI asked for a reload, and the same refusal met it
  on the way back up. The pending save is now recorded and the loop breaks on
  the next login.
- **Atonement tracking no longer reads the combat log.** 12.1 closed combat log
  events to addons, so the counter watches auras directly and caches what it has
  already resolved per unit.

### Removed

- **The Brez counter's resurrection list.** Naming who battle-rezzed whom needed
  combat log events, which 12.1 does not give addons. The charge count, the
  recharge timer and the per-pull tally are unaffected.

## v5.0.0-beta1 - 2026-08-07

> ⚠️ **WoW 12.1 ONLY.** This build targets patch 12.1 (interface 120100) and
> will not load on the 12.0.x client.

First beta of the 5.0.0 line. Everything below has landed since v5.0.0-alpha29.

### Added

- **Nameplates are their own addon**, with a sidebar tile, a setup wizard, and a
  settings preview that renders a real plate 1:1 and follows whatever you are
  editing. A control strip toggles ten plate states plus reaction, so you can see
  each one without going and finding the unit.
- **Every plate type gets its own config** instead of one config for all plates —
  pets and minions, friendly units, bosses and elites, minor and trivial units,
  enemy players and enemy NPCs, picked from a dropdown with a Copy From control.
  A plate re-resolves its type live on classification, flag and faction changes.
- **Target indicators** — arrow, brackets and glow line — plus class power pips on
  the target plate, execute-threshold health colouring and threat colour mapping.
- **A nameplate Visibility tab**: an enemy-plate master toggle, friendly NPCs
  exposed, and Minions nesting Guardians, Pets and Totems on both sides.
  `Show In Instances` becomes a never / name-only / always choice.

### Changed

- **Nameplate auras use the same engine as group frames and unit frames.** One
  shared aura surface renders all three, so an element configured on one behaves
  the same on the others. Duration text and mine-only are per channel, and
  `Nameplate Only` is a per-element field rather than a filter flag.
- **Nameplate settings split from five tabs to eight** — General, Visibility,
  Frame, Text, Indicators, Auras, Castbar, Colors. Absorbs, heal prediction and
  Fading And Scale moved to Frame; Render Mode moved to Visibility.
- **Name-only is a real render mode** — QUI draws the name and hides the bar and
  aura containers instead of restyling Blizzard's own text.
- **Settings search is 2.5–3x faster.** One English index ships instead of ten
  translated copies, labels are localized as the index is applied, and scoring
  only visits entries that can actually match what you typed. Typing the English
  term still finds the translated row on non-English clients.
- **The suite is 11 addon folders instead of 22.** The eleven `QUI_OptionsSearch`
  folders are gone — the index moved into `QUI_Options` and the translations into
  `QUI`. Locale files ship packed, so only the language in use is ever compiled,
  and login memory drops by roughly 2.3 MB.
- **The options panel opens instantly.** It builds on the first frame after login
  rather than the first time you open it.
- **Dispel Colors** moved into Auras > Group Frames.
- **Chat button bar**: built-in and custom buttons collapse into one ordered list,
  so custom buttons can sit ahead of built-ins. Existing profiles fold at runtime
  — nothing to do.
- **Every non-English locale is actually translated now.** Nine of the ten had
  been falling back to English for roughly 900 strings each. English plural
  suffixes are gone from six strings no other language could express, the `KB`
  keybind column header is translated everywhere (ruRU had been rendering it as a
  kilobyte unit), and koKR uses one word for "cooldown" across all 25 keys that
  used it instead of two.

### Fixed

- **Friendly pet, guardian, totem and minion plates never appeared.** All four
  toggles shipped off and were re-asserted on every settings change, overriding
  the game's own Nameplates options. They ship on now, and existing profiles pick
  the change up once.
- **Macro creation errored on every attempt on 12.1.** The macro limit constants
  moved on Blizzard's side and were still being read as bare globals. The
  focus-marker index scan also started from the wrong base.
- **A fresh install could end up with a permanently empty cooldown catalog.**
  Seeding ran through a file that lives inside the load-on-demand options addon,
  so the per-character catalog stayed empty until `/qui` was opened once.
- **Totem cooldowns show their remaining duration again**, and their icons update
  when the totem is placed or drops. A totem summoned under a linked or override
  spell ID never matched an active slot, and nothing re-scanned the slots.
- **A cooldown manager icon could report a cooldown it never drew.** A recycled
  icon kept its old duration binding after the widget itself had been cleared, so
  the swipe was never re-applied.
- **The unit-frame options preview mangled CJK names.** It truncated on raw bytes
  while the live frame walks codepoints, so on koKR, zhCN and zhTW any Max Name
  Length not divisible by three cut a character in half.
- **Raid frames rendered party dispel colors.**
- **The chat button bar jumped about a second after login.**
- esES: Windrunner is Brisaveloz. zhTW: Mythic difficulty is 傳奇, not the
  client's word for Epic item quality.

### Upgrading

If you installed v5.0.0-alpha29 by hand rather than through an addon manager, the
eleven `QUI_OptionsSearch` folders are left behind after updating. Nothing loads
them, but you can delete them from `Interface/AddOns` to tidy the list.

## v5.0.0-alpha29 - 2026-07-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client.

First release under the QUI name. Same codebase as QUI 5.0.0-alpha28,
continued independently — see the credits in the README.

### Changed

- The addon is now **QUI**. Every addon folder, TOC, global, and saved
  variable moved from the `QUI` namespace to `QUI`; settings now live in
  `QUIDB` rather than `QUIDB`.
- Slash commands moved to the `dui` family: `/qui` is now `/qui` (with a
  `/qui` alias), and `/quibags`, `/quialts`, `/quidp`, `/quilog`, and the rest
  are now `/quibags`, `/quialts`, `/quidp`, `/quilog`, and so on. The legacy
  `/quaziiui` alias was removed.
- Profile schema 60 renames the `quiUnitFrames`, `quiGroupFrames`, and
  `quiDatatexts` key namespaces to their `drew*` spellings, and rewrites the
  `__QUI_GLOBAL__` font sentinel. Existing profiles migrate automatically.
- Profile strings are exported with a `QUI1:` prefix. QUI's `QUI1:` strings
  are still imported natively.

### Added

- One-time, non-destructive adoption of an existing `QUIDB` on first login, so
  a QUI install's settings carry over. QUI's saved variables are never
  modified. This requires QUI to still be installed and enabled; otherwise use
  a profile export string.



## v5.0.0-alpha28 - 2026-07-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- Auras placed in a cooldown container you built yourself stayed invisible when
  the container was set to show only active icons. The active check was asking
  whether the ability was on cooldown, which an aura never is, so buffs like
  Anti-Magic Shell never appeared even while running. Custom containers now
  judge auras by whether the aura is actually on you, matching how the built-in
  containers already behaved. Cooldown entries in the same container are
  unaffected.

## v5.0.0-alpha27 - 2026-07-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- The duplicate-placement aura mirrors added in alpha26 kept a small internal
  bookkeeping list that grew every time a placement retired and came back —
  toggling a container off and on, swapping specs, or an entry dropping out for
  a refresh. Nothing visible went wrong and no frames were retained, but memory
  crept up over a long session. Retired records are now released exactly, so
  the list stays bounded.

## v5.0.0-alpha26 - 2026-07-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Added
- Placing the same ability in more than one cooldown container now shows it in
  every container you put it in. Blizzard hands out a single frame per ability,
  so one placement keeps that native icon and the others are drawn from QUI's
  own timing sources — exact duration for cooldowns, and a managed aura slot
  for aura-kind entries so stacks and remaining time stay real. Duplicated
  items, equipment, consumables, and totem instances still show exactly one
  icon: they have no exact public timing source, so they fail closed with a
  diagnostic instead of drawing a mirror that could drift.
- Group frames can show the Blizzard dispel type icon — Magic, Curse, Disease,
  Poison, or Bleed — with its own size, opacity, anchor, and offset, separate
  from the colored dispel border. A new **Show For** choice adds *All Typed
  Debuffs* next to *Dispellable by Me*, so awareness-only types such as Bleed
  and Enrage can surface without widening Cleanse-Ready Glow, which stays
  strictly on what you can actually dispel.
- Hovering an item in your bags now clears its new-item glow immediately
  instead of waiting for a click.

### Fixed
- The Cooldown Composer, Action Bars, and Resource Bars settings previews now
  measure what they actually drew and resize their pane to fit, so tall icon
  stacks and long value text are no longer clipped or stranded in empty space.
  All three headers now read *Live Preview*, matching the rest of the settings.
- The totem bar read the player class token without collapsing a restricted
  value first, so slot ordering could fall through to the wrong priorities; it
  now falls back to the standard order when the token is not readable. Active
  totem buttons also sit above the invisible placeholders they pack over, so a
  right-click to dismiss always hits the totem you aimed at.

## v5.0.0-alpha25 - 2026-07-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- Dark Mode looked inert in the group frame preview whenever Use Class Color
  was also enabled: the preview painted the class color over the dark fill,
  while the live frames do it the other way round. The preview now follows the
  live rule — Dark Mode wins while it is on, with its configured color and
  alpha honored — so the two surfaces finally agree.

## v5.0.0-alpha24 - 2026-07-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Added
- The group frame settings preview now shows what the live frames show. It is
  built from the same frame skeleton the runtime uses, so it picks up cleanse
  glow, Party Target Frames, Spotlight role and name filters with their growth
  direction, party show-player / hide-DPS / sort / self-first, and a dedicated
  Targeted Spells chip instead of that unexplained centre cooldown.
- Aura previews are drawn with the real icon styler: icon skins, dispel
  borders, cooldown swipes, duration text, and stack counts all appear in the
  preview, so settings that only existed on the live path can finally be judged
  before you commit to them.
- **Auras > Unit Frames** gets a pinned preview of the unit frame itself,
  outside the scrolling settings body.

### Changed
- The aura element editor opens quietly: Basics, Filters, and Appearance &
  Advanced start collapsed, and expanding a section reflows the rows in place
  rather than repainting the whole tab. "What to Show" latches manual mode when
  you pick Custom…, and the spell Browse window stays open for multi-select
  while the inline list updates live behind it.
- Both unit frame previews measure what is actually visible — body, portrait,
  auras, cast bar — recentre on it and shrink the pane to fit, instead of
  reserving space for a cast bar that is not there.
- Threat and target fill opacity are no longer inert settings; both now tint a
  real fill on live frames and in the preview.

### Fixed
- Buff/debuff settings in search results sent you to **Action Bars > Per-Bar**,
  a page that contains none of them. All 46 of those entries now land on
  **Auras > Buff/Debuff Frames**, where they moved.
- The Cooldown Manager composer listed spells your class can never learn — for
  example Shaman auras offered on a Demon Hunter — and they looked active while
  never appearing on the real frame. Those rows are hidden now. Same-class
  abilities missing from your current loadout keep their Dormant treatment, and
  spell IDs you entered by hand are still yours to manage.
- The Group Frames tile and the Auras hub's Group Frames sub-page each keep
  their own Party/Raid choice; opening one no longer silently retargets the
  other.
- An automatic Missing Raid Buff container previewed as empty on classes with
  no raid buff of their own (Death Knight), leaving nothing to position. The
  preview now shows a representative icon; live frames are unchanged.
- Resource bars honour the colour mode dropdown on every path, so a static
  colour no longer stays white on Blood Death Knight Runic Power.

## v5.0.0-alpha23 - 2026-07-24

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

> 🔄 **Profile schema migrated to v59.** Removes the tracked auras that earlier
> alphas seeded into the Healer HoTs element. Your profile is backed up
> automatically before it runs.

### Removed
- The 42-spell **Healer HoTs** default seed. Alpha22 shipped that element
  pre-filled with every healer specialization's healing-over-time spells; the
  element itself stays, but its tracked auras are now yours to choose. Spells
  you added by hand are kept — only the seeded ones are swept, on every group
  frame and raid bucket, including profiles you import.
- Specialization-based aura suggestions in the aura editor and wizard.
  Suggestions now come from the Blizzard cooldown-manager catalog only.

### Added
- Aura tooltip and dispel controls in the options panel, promised in alpha22:
  hide aura tooltips in combat, anchor them to each icon (or at the cursor),
  and override the per-dispel-type ring colors for a single element. Dispel
  types you leave alone keep the engine color.
- The docked options preview panel can be detached, dragged, collapsed, and
  scaled by its grip for the rest of the session.

### Changed
- Dispel-type borders and symbols moved onto the 12.1 dispel-texture API that
  replaced the names removed after 12.1, and custom dispel artwork now reaches
  tracked-aura element buttons alongside custom dispel colors.

### Fixed
- Cooldown-manager icons no longer trigger an action-blocked error when the
  cooldown manager re-anchors during combat. Clickable icons are held in their
  own pool and only reused while they are still safe to touch, so nothing is
  dropped or leaked while you are in a fight.
- Restored the cast bar detach that a 12.1 PTR guard had been suppressing.
- A taint-scan gate check no longer accepts a look-alike namespace-prefixed
  name in place of the real one.

## v5.0.0-alpha22 - 2026-07-23

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Added
- Aura tooltips can now be positioned per element (anchor point and offset)
  and hidden in combat through profile settings. Options-panel controls for
  these arrive in a later alpha.

### Changed
- Aura containers now lay out through the 12.1 native flow layout, giving
  real multi-column growth where the old layout degraded to a single column.
- Aura tooltips now carry QUI's backdrop and border styling instead of the
  default Blizzard chrome.
- Dispel-type aura borders use the new 12.1 dispel texture API, keeping
  Blizzard's per-type artwork intact under QUI sizing.
- Aura "index" sorting uses the client's new instance-ID ordering when
  available, keeping positions stable as auras refresh.

### Fixed
- Adopted the re-shipped 12.1 PTR build 68914 API surface.
- More spots no longer error when the client withholds combat data
  ("secret" values): the party leader icon, guild names in tooltips, and
  raid buff class lookups.
- A full-repo hardening sweep closed out the remaining strict taint-scan
  findings across 32 files.

## v5.0.0-alpha21 - 2026-07-23

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Removed
- The **Encounters** browser under the Auras tab, along with instance- and
  encounter-specific aura setups. 12.1 no longer exposes the encounter
  identity they keyed on. The boss and role-on-boss visibility conditions
  remain, and per-element boss strips you created keep working; instance- or
  encounter-specific setups saved by older profiles are ignored.

### Changed
- Modules now repaint only what an event actually changed instead of doing a
  full render per event: **Bags** re-dress changed slots in place when the
  layout provably didn't move, **Resource Bars** route power ticks through a
  value-only path, **Unit Frames** coalesce rapid power updates, the
  **Damage Meter** restyles bars only when appearance actually changed and
  follows the session's own clock for Current-session rates, the **Minimap**
  clock wakes once a minute instead of once a second, and the consumable
  check reuses a cached inventory snapshot on aura ticks.
- **Bags** skip their loading-screen compile entirely when the module is
  disabled in the profile.

### Fixed
- Adopted the 12.1 PTR build 68824 API changes: action button cooldown
  updates, flyout lookups (which now hard-error on unknown IDs), and cast
  bar suppression no longer error or risk taint.
- Moving or saving frame positions while the client withholds anchor data
  ("secret" values) no longer errors, and the extra action button position
  save skips unreadable coordinates instead of writing 0,0.
- Several spots that silently treated combat-hidden values as 0 now handle
  them properly: unknown unit reactions fall through to class colors instead
  of hostile red, and tooltips with unreadable alpha are treated as visible.
- Profiles version-stamped by earlier dev builds now re-run all repair
  migrations, healing states those builds may have left behind.

## v5.0.0-alpha20 - 2026-07-22

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

> 🔄 **Profile schema migrated to v58.** Seeds the new Healer HoTs element into
> existing profiles and extends the shipped defensives element to instance- and
> encounter-specific override setups. Your profile is backed up automatically
> before it runs.

### Added
- New **Healer HoTs** tracked aura element on group frames, pre-seeded with the
  healing-over-time spells of every healer specialization so HoT tracking works
  out of the box. Existing profiles receive it via migration; deleting it is
  respected and it will not re-seed.

### Changed
- Aura tracking adopted the latest 12.1 PTR aura API (build 68824): aura groups
  keep stable identities across updates, filtering uses the native filter
  string, and weapon enchant frames are enumerated through the engine rather
  than tracked ad hoc.
- Buff presence checks now treat combat-hidden ("secret") results as unknown
  instead of missing, so indicators no longer flicker off when the client
  withholds aura data mid-combat.

### Fixed
- Broad 12.1 secret-value hardening (rounds 18–23): class colors, tooltips, the
  character pane, on-screen error messages, and aura scans no longer error when
  the client hides unit or aura data during combat.
- The shipped defensives element now also applies inside instance- and
  encounter-specific override setups, where it previously vanished.
- Repairs profiles where an earlier dev build injected a lone Healer HoTs
  element into spec, instance, or encounter overrides that were deliberately
  left empty.

## v5.0.0-alpha19 - 2026-07-18

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Changed
- Extra action button and zone ability takeover reworked for 12.1's secure
  layout: QUI now owns the shared container for the whole session, so
  disabling the takeover asks for a `/reload` to hand the frames back to
  Blizzard instead of risking a protected-layout error mid-session.
- The zone ability mover now defaults to its own screen position instead of
  riding the extra action button's anchor.

### Fixed
- In-combat frame moves are now gated behind secret-safe protection probes,
  fixing errors the 12.1 client could throw when QUI checked whether a frame
  was movable during combat; blocked moves retry automatically after combat.
- Action bar cooldown reads no longer risk a secret-value error when the
  12.1 client hides cooldown data during combat.
- Cooldown viewer icons whose text or values are hidden by the 12.1 client
  now count as present and stay visible instead of disappearing.
- The mail window position is re-asserted when Blizzard's panel manager
  re-stamps it while open.
- Frame anchoring resolves retries per consumer, so one frame's pending
  retry can no longer suppress or hijack another's; anchor work blocked by
  combat is replayed reliably once combat ends.

## v5.0.0-alpha18 - 2026-07-14

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

> 🔄 **Profile schema migrated to v56.** Repairs boss-debuff strips that
> earlier alpha dev builds could duplicate or orphan in spec-override buckets,
> so the Encounters page toggle always addresses the strip that actually
> renders. Your profile is backed up automatically before it runs.

### Added
- New **Auras** configuration hub unifying aura setup across unit frames,
  group frames, and buff/debuff frames, with a guided **Setup Wizard** as its
  first page.
- **Encounters** page: a journal-sourced encounter catalog with per-encounter
  boss aura settings and spec-specific overrides (spec × encounter cascade).
- **Dispel Colors** page with role-based dispel and bleed seeding.

### Changed
- "Action Bar Auras" is now named **Buff/Debuff Frames**; cross-links updated.
- The Setup Wizard replaces a tracked HoT wherever it appears in multi-spell
  elements, and corner placement now spaces indicators by their real pixel
  footprint — stacked HoTs on the same corner no longer overlap.
- The legacy "dispellable by me" debuff filter checkbox is ported to the 12.1
  filter token that preserves its meaning.

### Fixed
- Boss-debuff strips duplicated or orphaned by earlier alpha builds are
  repaired by the v56 migration; the strip the Encounters page controls is
  the one that renders.
- A raid-cooldown library no longer scans aura data unguarded while the 12.1
  client restricts it.

## v5.0.0-alpha17 - 2026-07-11

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

> 🔄 **Profile schema migrated to v51.** A single squashed migration repairs
> aura filter data corrupted under alpha16, folds the group-frame defensive
> indicator into the unified aura elements, and purges orphaned cooldown-viewer
> settings. Your profile is backed up automatically before it runs.

### Changed
- The Unit Frames **Icons** tab is now named **Auras**, matching the unified
  aura element system it configures.
- The group-frame defensive indicator is now a standard **defensives** aura
  element, gaining the element system's filters, sorting, layout, and placement.
- Faster login and options window: the options engine (~2.9 MB) and the
  new-profile seed data now load on demand instead of at login, the first
  `/qui` open compiles the options UI, per-locale search indexes load when
  needed, and startup runs its profile migration in a single pass.

### Fixed
- Aura filters saved under alpha16 are repaired. An alpha16 seeding bug wrote
  invalid tokens into unit-frame aura filters, which hard-errored on 12.1 when
  the filter string was compiled; the migration strips the bad tokens (a filter
  left empty reverts to off).
- A batch of 12.1 crash fixes around secret (protected) values — cooldown-viewer
  cast/channel tracking, spell-cooldown map teleports, pet proc glows, consumable
  and skyriding aura tracking, the castbar empower probe, and loot-frame
  positioning no longer error when the game returns a protected value.

### Performance
- Reduced per-frame allocations across group frames, resource bars (shared
  resource maps and zero-allocation rune tracking), and unit-frame power updates
  (frequent-power events coalesced to ~5 Hz on non-player frames).
- Trimmed ~448 KB of unused bundled cooldown data and removed dead bag storage
  code.

### Internal
- Development history re-founded on the v4.1.0 fork base as a single linear
  trunk; the packaged addon is unchanged from the prior alpha dev build.
- Blizzard API reference (FrameXML + API docs) refreshed to 12.1.0.68629.

## v5.0.0-alpha16 - 2026-07-09

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

> 🔄 **Profile schema migrated to v50.** Aura settings on all three surfaces
> (action-bar buff borders, unit-frame auras, group-frame auras) are converted
> to the new unified element format. Your profile is backed up automatically
> before the migration runs.

### Added
- feat(auras): tracked aura elements — pin specific spells as icon, square, or
  duration-bar displays — return on group frames and are new on unit frames
  (they had been non-functional since the PTR4 aura rework).
- feat(auras): sort options for unit-frame and group-frame auras, and
  right-click-to-cancel for eligible player buffs (both previously action-bar
  buff borders only).

### Changed
- feat(auras): buff borders, unit-frame auras, and group-frame auras now share
  one element-based configuration model and one editor — add aura elements per
  frame, each with its own filters (classification / whitelist / blacklist),
  sorting, layout, and placement.

### Fixed
- fix(auras): group-frame aura elements honor their individual anchor and grow
  settings again (alpha15 collapsed all of a frame's aura strips onto the
  first element's layout).

## v5.0.0-alpha15 - 2026-07-08

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- fix(auras): all aura surfaces (unit-frame buffs/debuffs, action-bar buff
  borders, group-frame auras) migrated to the new 12.1 PTR4 aura container
  API — the latest PTR build removed the old aura APIs, which broke every
  aura display in alpha14. Right-click-to-cancel and the sort options now go
  through the game engine directly.

### Changed
- style(auras): aura icons now crop the dark bevel edge baked into icon art,
  matching the rest of the suite's icon treatment.

### Removed
- the private-aura anchor feature on unit frames and group frames. The 12.1
  aura containers render private auras natively, so the dedicated anchors
  would show them twice. Any stored private-aura settings are cleaned up
  automatically (profile schema v49).

## v5.0.0-alpha14 - 2026-07-07

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Added

A large batch of new Quality-of-Life modules. **All are opt-in and default OFF.**

- feat(qol): Group Death Alert — on-screen text plus an optional sound when a
  party/raid member dies (feign-death filtered).
- feat(qol): Healer Mana Watcher — a movable frame with a mana bar for each
  healer in your group.
- feat(qol): Focus Marker — one action to focus and raid-mark your mouseover
  target via a character macro or clickable button.
- feat(qol): Map Teleports — M+ season dungeon teleport panel on the world map
  with click-to-cast buttons and cooldown swipes.
- feat(qol): Vendor Sell Rules — rule-based auto-sell for equippable gear by
  quality/ilvl with force/never lists; runs in preview-only mode until you
  turn previews off.
- feat(qol): Gem Socket Picker — a panel of socketable gems from your bags
  under the item socketing window.
- feat(qol): Mail Contacts — an address-book side panel on the send-mail tab
  (your alts + past recipients), plus a remember-last-recipient toggle.
- feat(qol): Trade & Mail Log — account-wide trade / sent-mail / received-mail
  history, browsable via `/quilog`.
- feat(qol): EJ Loot Specs — spec-eligibility icons on Encounter Journal loot
  rows.
- feat(qol): Communities Privacy — a click-to-reveal cover over community chat
  and rosters.
- feat(qol): Cursor Trail — fading afterimage dots with combat-only and
  class-color options.
- feat(qol): Sound Mute — mute individual game sounds from a built-in catalog.
- feat(qol): Collection Fanfare — auto-clears the "new" fanfare glow on
  freshly collected mounts/pets/toys.
- feat(qol): Merchant Pets — green check on already-collected pets at
  merchants.
- feat(qol): Loot Toast Filter — hide loot-won toasts below a chosen quality,
  with keep-overrides.
- feat(qol): auto-confirm popups for socket replacement, token purchase, and
  high-cost items.
- feat(qol): Audio Device Lock — re-asserts your chosen audio output device
  whenever the OS device list changes.
- feat(qol): Event Sounds — play a chosen sound on whisper / ready check /
  LFG proposal / resurrection offer / loot roll won / loot upgrade.
- feat(qol): Extended Ignore — a user-managed ignore list beyond Blizzard's
  cap; suppresses public chat from listed names and auto-declines their
  invites and duels.
- feat(qol): Friends List class colors — class-colored names for WoW and
  BNet friends playing WoW.
- feat(qol): No-Target Warning — an in-combat "No Target" banner with
  movable placement.
- feat(tooltips): new tooltip options — scale, hide faction/PvP lines,
  connected-realm mark, guild rank, and guild-name coloring.
- feat(character): gem summary on the character pane (per-color counts and
  empty sockets).
- feat(bags): currency bar, corner widgets, and item-button refinements.
- feat(datatexts): additional datatext providers.
- feat(actionbars): position options for the open-ticket icon.

### Fixed
- fix(actionbars): Blizzard's open-ticket (help request) icon now anchors to
  the reclaimed micro bar instead of floating loose.
- fix(core): profile changes made during a Mythic+ run are parked and applied
  when the run ends, instead of being dropped.
- fix(core): cross-suite namespace export collisions are now detected, so two
  sub-addons can no longer silently overwrite each other's shared symbols.
- fix(tooltips): guard GameTooltip widget containers from tainted layout.
- fix(sounds): whispers no longer double-ping when both QUI Chat's new-message
  sound and the QoL Event Sounds whisper alert are enabled — chat owns the
  whisper sound and the QoL module defers to it.
- fix(options): settings tiles with a single sub-page no longer render a lone
  redundant tab that repeated the header title.

### Changed
- perf: idle-cost sweep across the suite — tooltip visibility watcher
  throttled, CDM buff-icon poll made allocation-free with a relaxed cadence,
  CDM mouseover poll and fade fallback stop allocating bar-frame snapshots,
  the action-button global sweep runs once per session, the damage-meter
  ticker stops walking settings every render frame, the cursor-follow watcher
  parks until you move, options sliders debounce their onChange while
  dragging, and the info bar skips mouseover-fade alpha work while settled.


## v5.0.0-alpha13 - 2026-07-05

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- fix(cdm): the cooldown viewer HUD now re-evaluates its visibility rules the
  instant you start or stop moving, so movement-dependent conditions (skyriding,
  flying, mounted) update promptly instead of lagging until the next event.


## v5.0.0-alpha12 - 2026-07-05

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Added
- feat(groupframes): party target frames — an optional companion frame for each
  party member showing the name and health of that member's current target.
  Party only, off by default.
- feat(groupframes): the absorb, heal-absorb, and heal-prediction overlays gain
  per-bar controls — bar texture, draw order, fill direction, and an optional
  leading-edge spark with outline.
- feat(groupframes): detached mini-bar mode for those same overlays — each can
  leave the health bar and render as a standalone mini-bar with its own width,
  height, anchor, and offset. Off by default (overlay stays the default).
- feat(groupframes): debuff icon borders can be colored by dispel type
  (Magic / Curse / Poison / Disease / Bleed). Off by default.
- feat(groupframes): linear (horizontal or vertical) cooldown swipe option for
  aura icons as an alternative to the default radial swipe; the countdown
  number is kept either way.
- feat(groupframes): party frames can expose their unit frames to an external
  cooldown-tracker provider (party frames only, no raid frames).
- feat(qol): merchant grid extender — widen the vendor Items tab into a grid
  (2–4 columns × 5–8 rows) so a multi-page vendor collapses onto one page. Off
  by default; a 2×5 grid matches the vanilla layout.
- feat(qol): a toggle to force Blizzard's floating/scrolling combat text off.
  Off by default.
- feat(damagemeter): a Dark/Light theme preset dropdown for the native meter's
  appearance colors.

### Fixed
- fix(inspect): inspecting a player no longer blanks the open inspect pane's
  item levels and gear tooltips a moment later. A queued tooltip inspect
  request is now suppressed once the Inspect window opens.
- fix(bags): right-clicking a bag item to deposit into a selected bank or
  warband tab now merges into an existing partial stack of the same item
  instead of always dropping the whole stack into the first empty slot.

## v5.0.0-alpha11 - 2026-07-04

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- fix(cdm): Cooldown Manager proc highlights no longer flicker. While a spell
  showed its proc glow, every cooldown, aura, or charge event re-triggered the
  glow's start animation, so the highlight strobed under a burst of events. The
  glow is now painted once and left alone until the proc ends or the icon is
  reused for a different spell.

## v5.0.0-alpha10 - 2026-07-04

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- fix(cdm): a disabled Cooldown Manager tracker no longer flashes its icons in
  the middle of the screen. With a tracker disabled (e.g. Utility) and its
  spells curated into another tracker, every cooldown update briefly pinned
  the disabled tracker's icons at its hidden container's position. Disabled
  trackers now claim no icons at all, and icons they held before being
  disabled are released on the next update.

## v5.0.0-alpha9 - 2026-07-04

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Fixed
- fix(cdm): Cooldown Manager icons no longer snap to Blizzard's mid-screen
  Edit Mode position at the start of combat. The viewer is now glued onto the
  QUI container, so Blizzard's own layout lands in the right place, and icons
  that appear mid-combat stay hidden until QUI has positioned them instead of
  flashing mid-screen.
- fix(auras): aura frames are no longer created during combat, which the 12.1
  client forbids and could crash. Buff borders, group frames, and unit frames
  now update existing icons while in combat and queue brand-new icons for the
  moment combat ends.
- fix(groupframes): party and raid members who join mid-fight now show their
  auras immediately — aura frames are pre-allocated out of combat instead of
  appearing only after the fight.

### Changed
- Buff border layout and settings changes now re-lay existing icons
  immediately, even in combat, instead of waiting for combat to end. The
  weapon-enchant icons now lead the buff grid.

## v5.0.0-alpha8 - 2026-07-03

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Added
- Pandemic glow now works on re-anchored Cooldown Manager icons. It follows
  Blizzard's own per-spell pandemic window, so the flash timing matches the
  actual refresh window for each aura.

### Changed
- Tracked buff bars now mirror their fill and timer text directly from
  Blizzard's live bars. Bars animate smoothly in combat even while aura data
  is secret, instead of freezing or going blank.

### Fixed
- fix(cdm): the aura cache no longer wipes itself mid-combat under the 12.1
  secret-aura rules, which could leave cooldown and buff displays empty until
  the next out-of-combat refresh.
- fix(cdm): combat Potion / Health Potion / Healthstone entries now show their
  proper icons and names in the composer and on rendered icons instead of a
  blank or question-mark icon.
- fix(actionbars): buffs that appear after your buff count grows past its
  previous maximum now show tooltips and accept right-click-to-cancel
  immediately, instead of blocking the mouse until a /reload.

## v5.0.0-alpha7 - 2026-07-03

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Changed
- **Cooldown Manager rebuilt on the re-anchor engine.** QUI now positions and
  skins Blizzard's own cooldown icons in place instead of mirroring them into
  cloned frames. This removes the whole class of "icons hidden in combat",
  ghost-icon, and cooldown-viewer taint failures the old mirror pipeline had.
- Tracked buff bars are now rendered as QUI-owned bars; Blizzard's bar viewer
  acts purely as a data source. Bar skin, ordering, and Edit Mode suppression
  all come from QUI.
- Aura scanning migrated to the 12.1 secret-aura rules (aura getters that were
  removed in 12.1 are replaced, secret combat payloads are skipped safely)
  across the Cooldown Manager, group frames, cast bars, the consumable check,
  and the atonement counter.
- Essential/Utility cooldown icons handle clicks and tooltips through
  QUI-owned hosts, so hover and click behave consistently on re-anchored icons.

### Fixed
- fix(cdm): cold login no longer leaves the Cooldown Manager tainted (aura
  reads going secret / icons refusing to register) until a /reload.
- fix(cdm): with "Show Buff/Debuff Phase on Cooldown Icons" disabled, icons —
  including trinkets and consumables — now show their real cooldown swipe and
  desaturation instead of reading bright "ready" while the cooldown rolls.
- fix(cdm): buff icons no longer get stuck invisible or stale after combat; a
  repair net re-claims them whenever Blizzard re-shows or re-uses a frame.
- fix(cdm): Edit Mode cooldown-viewer visibility settings that conflict with
  QUI's rendering get a one-time reset (with a reload prompt) instead of
  silently fighting the addon.
- fix(unitframes): buff/debuff containers on unit frames now anchor exactly
  where the layout-mode preview shows them on non-default anchor corners.

## v5.0.0-alpha6 - 2026-06-29

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Changed
- folded the **QUI_UI** add-on back into the main QUI add-on, so the suite now
  installs one fewer sibling folder. Skinning, datatexts, info bar, alts, minimap,
  and the QoL features all load from main. Info bar, alts, datatexts, and skinning
  now default **on** — if you had never toggled Info Bar or Alts off, they will
  appear after this update; turn them off under Module Add-ons.
- combat-end recovery now re-applies backdrops only to the frames that errored
  during combat instead of rescanning every frame, and the buff-border / aura
  headers no longer rebuild on a normal combat end.

### Fixed
- fix(chat): when reloading in combat, the Blizzard chat frames are now hidden
  immediately instead of lingering beside the QUI chat until combat ends.
- fix(cdm): the cooldown re-anchor engine no longer throws a protected-call error
  when resizing cooldown containers in combat; the resize is deferred to combat end.

## v5.0.0-alpha5 - 2026-06-29

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

> 🔄 **Profile schema migrated to v48.** Player buffs and debuffs are now two
> separate aura containers. Your profile is backed up automatically before the
> migration runs; profiles older than schema v47 are backed up, reset, and
> reseeded from the starter preset instead of step-migrated.

### Added
- player buffs and debuffs now render on two independent aura containers, each
  with its own mover target, so they can be positioned and styled separately.
- rebuilt the CDM cooldown engine to reposition Blizzard's own cooldown icons in
  place (SetPoint re-anchor) instead of cloning them — no reparenting of Blizzard
  frames. Item cooldowns with no spell ID (trinkets, combat/health potions,
  healthstone) are tracked by slot/category.
- merged Blizzard's CDM Group Buffs into the missing-raid-buff tracker; CDM-
  sourced buffs surface as manual toggles in the Auras editor.
- added an ally maintenance-buff reminder (Beacon of Light / Earth Shield), an
  action-bar raid-marker bar, and a Bloodlust/Heroism cooldown timer.
- added CDM buff-icon absorb-amount text, grow-on-apply, and buff-edge options.
- added Group Frames per-group "Group N" headers, cleanse glow, and a hide-DPS
  toggle; Unit Frames inline target-of-target, class-color, and per-size raid
  positions; a composer absorb-bar texture picker.
- added horizontal scroll with overflow controls to chat window tabs.

### Changed
- the boss-frame out-of-range alpha is now driven by range-update events instead
  of a polling ticker.

### Fixed
- fix(chat): keep player class colors on guild and party/raid senders through
  combat lockdown and on cold-login-into-combat, including plain-body lines with
  a secret sender.
- fix(qol): the focus/cast-alert interrupt sound now follows the same
  interruptibility signal that gates the alert visual.


## v5.0.0-alpha4 - 2026-06-25

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Changed
- consolidated the six cosmetic addons — Skinning, Datatexts, Minimap, Info Bar,
  QoL, and Alts — into a single LoadOnDemand bundle, **QUI_UI**, using 12.1's
  per-file `[Bootstrap]` TOC directive. The visual tier loads at startup; the
  Alts roster UI loads on first open. A "UI Bundle" toggle plus per-module
  dormancy flags (minimap / info bar / alts) control it. ⚠️ Brand-new packaging
  — if a cosmetic module doesn't appear, toggle it in Module Addons and `/reload`.
- unified every aura surface — player, unit, group frames, and buff borders —
  onto a single CustomAuraContainer render path, with a secret-safe stack count
  and per-dispel borders under 12.0 secret values.
- Bags now defaults **on** for new profiles (existing profiles are untouched).


## v5.0.0-alpha3 - 2026-06-23

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

Rebased the QUI5 12.1 line onto the latest 4.x beta (v4.0.4), folding in every
fix and feature that landed on the beta line since alpha2.

### Added
- added Delves/Dressing Room/PvP Match skinning surfaces; expanded the UIKit
  factory tier.
- added professions, quest log, housing, and adventure guide buttons to the
  Info Bar micro menu.

### Fixed
- refactor(font): override the shared Blizzard font objects instead of walking
  frames per-frame, so themed fonts survive Blizzard hover/disable swaps.
- fix(chat): launder hyperlink taint so "Copy Character Name" works again.
- fix(skinning): drop the tooltip refit and adopt 12.0.7 self-sizing; repair
  dead skins, backdrop persistence, and dead-field lookups; consolidate the
  font/backdrop paths and harden persistence.
- fix(tooltip): stop a C stack overflow from reentrant `Show()` in layout refresh.
- fix(cdm): prefer the override cooldown lane when a child override is active.
- fix(anchoring): pin the CDM buff-icon container out of the restricted anchor
  family.
- fix(clickcast): edge-driven keyboard binds, clear keys on last-bind removal,
  keep the mouse-over decision secure, and re-arm on transient mouseover-off.
- perf(groupframes): cut raid-frame cost across 5 hot paths.
- fixed friendly boss frames flickering, tooltips flickering when fading out, and
  LFG category button styling / refresh handling.


## v5.0.0-alpha2 - 2026-06-21

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

### Changed
- chore(toc): pin every shipped TOC to a single `## Interface: 120100`, dropping
  the pre-12.1 forward-compat list (120000/120001/120005/120007). QUI5 now
  declares support for patch 12.1 exclusively.


## v5.0.0-alpha1 - 2026-06-18

> ⚠️ **WoW 12.1 PTR ONLY.** QUI5 targets patch 12.1 (interface 120100) and will
> not load on the 12.0.x live client. Stay on the v4.x beta line for live realms.

First QUI5 alpha. Targets patch 12.1 and pulls the latest fixes and features
forward from the 4.x beta line.

### Added
- feat(cdm): "New Window" / "Delete Window" entries in the cooldown-manager header
  right-click menu.
- feat(cdm): bar duration text now driven via `DurationTextBinding` (12.0.7 API).
- feat(alts): overflow tab strips show scroll bars; fixed equipment ilvl/status
  text overlap.

### Fixed
- fix(12.1): `GetScaledCursorPosition` was removed from the in-world environment
  in patch 12.1 (now glue-screen only) — the cursor reticle errored every frame.
  Reimplemented locally from `GetCursorPosition` and UIParent's effective scale.
- fix(12.1): the global `AnimateTexCoords` moved to `TextureUtil` in 12.1 —
  restored the button glow "ants" animation (LibCustomGlow).
- fix(12.1): 12.1's assisted-combat rotation OnUpdate now calls
  `OnActionBarSlotChanged()`, a method QUI's custom action buttons don't inherit
  — stubbed it on the hosting button to stop the per-frame error.
- fix(chat): class color preserved on secret-sender whisper/party lines.
- fix(skinning,cdm): font-revert/template-drift sweep, mail frame skinning coverage,
  and glow drawn below the cooldown swipe.
- fix(auras): removed the IMPORTANT aura filter (removed by Blizzard in 12.0.7).

### Internal
- Refreshed the vendored FrameXML + Blizzard API doc corpus to 12.1.0.68209 and
  regenerated the LSP API definitions; sanitized control bytes in generated doc
  comments so the defs always parse.
- Regenerated the enUS localization base.



## v4.0.5-beta3 - 2026-06-24

### Fixed
- fixed a taint crash caused by leftover events on legacy party frames
- fixed action bars flickering on skyriding mount/dismount

## v4.0.5-beta2 - 2026-06-24

### Fixed
- fixed raid/party names blanking out for the rest of the session until /reload
- fixed boss cast bars persisting on screen after a wipe

## v4.0.5-beta1 - 2026-06-23

### Added
- reworked click-casting for reference parity — per-frame secure proxies, click direction (up/down), and friend/enemy bind separation

### Fixed
- fixed raid/party name class colors lost in combat
- fixed unreadable dark gossip text on skinned frames
- fixed flight map canvas hidden behind skinned backdrop
- hardened skin button-font walk against bad-self GetObjectType



## v4.1.0 - 2026-07-07

### Added
- feat(qol): add cursor trail, sound mute, loot curation + tooltip/bags extras
- feat(qol): add five QoL modules - audio device lock, event sounds, extended ignore, friends class colors, no-target warning
- feat(actionbars): add position options for the open-ticket icon

### Fixed
- perf(infobar): skip the mouseover-fade alpha work while settled
- perf(options): debounce slider onChange during drags
- perf(qol): park the cursor-follow watcher and gate repositioning on movement
- perf(damagemeter): stop walking settings on every render frame of the ticker
- perf(qol): run the pairs(_G) action-button sweep once per session
- perf(cdm): stop allocating bar-frame snapshots in the mouseover poll and fade fallback
- perf(cdm): make the buff-icon poll allocation-free and relax its cadence
- perf(qol): throttle the tooltip visibility watcher's idle and shown paths
- perf(cdm): gate alpha-enforcer work behind its throttle and child-count cache
- fix(core): park profile changes during Mythic+ instead of dropping them
- fix(core): detect cross-suite namespace export collisions
- fix(options): skip tab strip for single sub-page tiles
- fix(sounds): defer QoL whisper alert to chat when chat owns it
- fix(tooltips): guard GameTooltip widget containers from tainted layout
## v4.0.5 - 2026-07-06

### Added
- feat(groupframes): linear (horizontal/vertical) cooldown swipe option
- feat(groupframes): detached mini-bar mode for health overlays
- feat(groupframes): color debuff icon borders by dispel type
- feat(groupframes): overlay bar texture, draw order, fill, spark + outline
- feat(groupframes): expose party frames to external cooldown-tracker provider API
- feat(groupframes): party target frames
- feat(groupframes): ally-buff reminders + composer absorb texture
- feat(qol): disable scrolling combat text toggle
- feat(qol): merchant grid extender
- feat(damagemeter): dark/light theme preset for native meter
- feat(chat): scroll overflow for window tabs
- feat(clickcast): reference-parity rewrite - per-frame proxies, click direction, friend/enemy
- feat(qol): raid markers, lust timer, group/unit/CDM frames, chat, damage meter

### Changed
- refactor(unitframes): event-driven boss range alpha

### Fixed
- refresh HUD visibility on movement state changes
- fix(actionbars): stop skyriding HUD-visibility show/hide flicker
- fix(bags): merge bag→bank deposits into existing tab stacks
- fix(cdm): gate override-child cooldown lane to real base cooldowns
- fix(cdm): show mirror-child proc icon art when GetOverrideSpell stays on base
- fix(chat): apply suppress synchronously on combat /reload
- fix(chat): class-color guild senders on cold-login into combat
- fix(chat): class-color prefix on plain body with secret sender
- fix(chat): restore class colors on raid/party names in combat
- fix(groupframes): strip events on pooled legacy party frames (12.x taint crash)
- fix(groupframes,castbar): stop sticky name blanks + boss castbar persisting after wipe
- fix(inspect): suppress queued tooltip NotifyInspect once InspectFrame opens
- fix(qol): read AH expansion filter via GetFilters when available
- fix(skinning): raise flight map canvas above skinned backdrop
- fix(skinning): survive bad-self GetObjectType in button-font walk
- fix(skinning): fix unreadable dark gossip text on skinned frame
## v4.0.4 - 2026-06-23

### Added
- added Delves/Dressing Room/PvP Match surfaces; expand UIKit factory tier
- added professions, quest log, housing, adventure guide to micro menu

### Fixed
- fixed friendly boss frames flickering
- fixed tooltips flickering when fading out
- improved LFG category button styling and refresh handling
- refactor(font): override shared font objects instead of per-frame walks
- fix(anchoring): pin CDM buff-icon container out of restricted anchor family
- fix(chat): launder hyperlink taint so Copy Character Name works
- refactor(skinning): consolidate font/backdrop paths, harden persistence
- fix(skinning): drop tooltip refit, adopt 12.0.7 self-sizing
- fix(skinning): repair dead skins, backdrop persistence, dead-field lookups
- fix(cdm): prefer override cooldown lane when child override is active
- fix(clickcast): edge-driven keyboard binds + clear keys on last-bind removal
- fix(clickcast): drop insecure OnShow re-arm; keep mouse-over decision secure
- fix(clickcast): re-arm keyboard binds on transient mouseover-off and re-show
- perf(groupframes): cut raid-frame cost across 5 hot paths + add A/B harness
- fix(tooltip): stop C stack overflow from reentrant Show() in layout refresh
- chore(tools): add font rendering preview check screenshots
## v4.0.3 - 2026-06-21

### Added
- added per-bar action bars content based visibility options (including specifically "show on Mythic L'ura")
- added player level text options to unitframes and groupframes
- added visible scroll bars on overflow tabs + fix equipment ilvl/status overlap
- added global default font, CJK fallback, symbol glyphs + readable skinning text

### Fixed
- perf(cdm): cut in-combat aura/resolve churn + memo queries, drop redundant + self-aura walks
- perf(ui): reduce tooltip refresh churn
- fix(cdm): stop loadout swaps from resetting entries when per-loadout is off
- fix(cdm): mirrored cooldown icon stuck in aura mode after buff ends
- fix(skinning,cdm): font-revert/template-drift sweep, mail coverage, glow-below-swipe
- fix(skinning): harden lifecycle and recolors
- fix(skinning): kill text font/color reverts across skinned frames
- fix(skinning): reassert QUI font on pool-acquired and re-shown text
- fix(skinning): re-assert QUI theming Blizzard clobbers on hover/rebind
- fix(chat): keep player class colors through combat lockdown
- fix(chat): show BN friend name in copy window instead of ???
- fix(chat): preserve class color on secret-sender whisper/party lines
- fix(chat): restore hover tooltips on chat hyperlinks
- fix(qol): stop action tracker mouse toggle taint in combat
- fix(clickcast): proxy modified target/menu clicks
- fix(auras): remove IMPORTANT aura filter (removed in 12.0.7)
- fix(resourcebars): secondary bar swap recenters anchored position
- fix(groupframes): keep unit names visible in restricted-identity combat
- fix(anchoring): don't UIParent-pin a frame that is itself secure
## v4.0.2 - 2026-06-18

### Added
- added Omnium Folio datatext + mission button drawer option
- added resourcebars segment-divider (tick) settings in UI
- added per-bar border color for primary/secondary power bars
- added chat-specific font settings
- added icon skins & glow providers (external skin-library support + proc-glow customization)

### Fixed
- perf(cdm): cut in-combat resolve churn, park idle ticker, skip full resolve on text-only mirror refreshes
- fix(anchoring): pin protected-target frames to UIParent for combat-safe resize
- fix(cdm): fix proc-override icon recharge/glow/stack flicker
- fix(cdm): keep proc-overridden cooldown from going dormant
- fix(cdm): wire glow/effects settings to the composer live preview
- fix(groupframes): abbreviate secret health in absolute/both styles
- fix(gamemenu): unskinned QUI buttons use stock Blizzard look
- fix(gamemenu): inject QUI buttons when skinning disabled
- fix(resourcebars): scope segment dividers to secondary + preview parity
- fix(skinning): stop Blizzard tab/button art + font reverting over QUI skin
- fix(skinning): stop Group Finder text reverting to Blizzard font
## v4.0.1 - 2026-06-16

### Fixed
- fixed curseforge metadata upload
## v4.0.0 - 2026-06-16

QUI 4 is the next major release for Retail/Midnight. It restructures the addon into a small core plus LoadOnDemand feature suites, rebuilds the options experience, adds several full modules, and hardens the runtime for modern combat-taint and secret-value rules. Back up your `WTF` folder before upgrading from 3.x.

### Added
- Split QUI into core plus LoadOnDemand suite add-ons for Action Bars, Cooldown Manager, Chat, Group Frames, Unit Frames, Skinning, Datatexts, Minimap, Info Bar, Alts, Bags, Damage Meter, Debug, Options, Options Search, and QoL.
- Added major new or rebuilt experiences: Bags, Alts tracking, Info Bar, native Damage Meter, QUI-owned Chat display, Group Frames aura tooling, targeted-spell indicators, missing raid-buff tracking, and Resource Bar border controls.
- Added searchable/tiled options, richer Layout Mode tooling, in-game help content, diagnostics, profile/import helpers, generated search caches, and local CI/test helpers.

### Changed
- Rebuilt the Options UI around module pages, section navigation, pins, previews, searchable routes, and deferred loading.
- Reworked Cooldown Manager internals around split resolvers/renderers, custom container parity, per-loadout/spec state, and safer aura/cooldown handling.
- Consolidated skinning, font, border, scaling, storage, settings, migration, and UI-kit infrastructure across Blizzard frames and QUI-owned UI.
- Updated profile defaults and migrations for QUI 4; very old pre-3.5.11 profiles are backed up and reseeded instead of step-migrated.

### Fixed
- Hardened combat-taint and secret-value handling across chat, unit/group frames, action bars, cooldowns, tooltips, skinning, damage meter, and layout mode.
- Fixed many startup, reload, Edit Mode, Layout Mode, packaging, release workflow, search-cache, and module lifecycle issues found during alpha/beta testing.

### Removed
- Retired the old monolithic module layout, obsolete module master flags, first-run popup flow, pre-3.5.11 incremental migrations, stale localization/dev-build artifacts, and dead-code paths guarded by the new test suite.
## v4.0.0 - 2026-06-16

QUI 4 is the next major release for Retail/Midnight. It restructures the addon into a small core plus LoadOnDemand feature suites, rebuilds the options experience, adds several full modules, and hardens the runtime for modern combat-taint and secret-value rules. Back up your `WTF` folder before upgrading from 3.x.

### Added
- Split QUI into core plus LoadOnDemand suite add-ons for Action Bars, Cooldown Manager, Chat, Group Frames, Unit Frames, Skinning, Datatexts, Minimap, Info Bar, Alts, Bags, Damage Meter, Debug, Options, Options Search, and QoL.
- Added major new or rebuilt experiences: Bags, Alts tracking, Info Bar, native Damage Meter, QUI-owned Chat display, Group Frames aura tooling, targeted-spell indicators, missing raid-buff tracking, and Resource Bar border controls.
- Added searchable/tiled options, richer Layout Mode tooling, in-game help content, diagnostics, profile/import helpers, generated search caches, and local CI/test helpers.

### Changed
- Rebuilt the Options UI around module pages, section navigation, pins, previews, searchable routes, and deferred loading.
- Reworked Cooldown Manager internals around split resolvers/renderers, custom container parity, per-loadout/spec state, and safer aura/cooldown handling.
- Consolidated skinning, font, border, scaling, storage, settings, migration, and UI-kit infrastructure across Blizzard frames and QUI-owned UI.
- Updated profile defaults and migrations for QUI 4; very old pre-3.5.11 profiles are backed up and reseeded instead of step-migrated.

### Fixed
- Hardened combat-taint and secret-value handling across chat, unit/group frames, action bars, cooldowns, tooltips, skinning, damage meter, and layout mode.
- Fixed many startup, reload, Edit Mode, Layout Mode, packaging, release workflow, search-cache, and module lifecycle issues found during alpha/beta testing.

### Removed
- Retired the old monolithic module layout, obsolete module master flags, first-run popup flow, pre-3.5.11 incremental migrations, stale localization/dev-build artifacts, and dead-code paths guarded by the new test suite.

## v3.5.11 - 2026-05-28

### Added
- added configurable boss frame group layout (QUI Edit Mode > Boss Frames > Layout)

### Fixed
- fix: disconnect pandemic glow from per spell glow overrides (thx jopierce for the PR)
- fix: custom entries UpdateIconCooldown state mgmt (thx Gholie for the PR)

## v3.5.10 - 2026-05-19

### Added
- added skinning for context menus and some popup dialogs

### Changed
- you can now (re-)apply consumables in the consumable checker before they ran out

### Fixed
- fixed CurseForge upload script to reflect latest game version compatibility
- fixed tooltip added information row rendering and tooltip chrome rendering for player characters
## v3.5.9 - 2026-05-10

### Added
- added aura classification filters to unit frames buffs/debuffs (player and target)

### Fixed
- refresh aura cooldown caches on update in M+/raids
- stabilized dungeon eye sizing during combat
- fixed Blizzard font state across global font toggles
## v3.5.8 - 2026-05-05

### Changed
- stabilized raid frame sorting and re-ordering behaviour

### Fixed
- fixed buff icon stack text to stay above borders
## v3.5.7 - 2026-05-03

### Fixed
- fix(profile-io): include layoutMode and options panel collapsible state in selective export
## v3.5.6 - 2026-05-01

### Fixed
- fix(profile-io): cover orphaned settings dropped by selective export
- harden rogue flash border suppression
- fix(qol): suppress runaway PerksProgram trading post alert callout
- fix(profile-io, trackers): bundle spec-tracker globals on export and validate drag-resolved spell IDs
- refactor(character): forward secret stat values via SetFormattedText
- fix(cdm): honor growDirection on migrated customBar containers
- feat(character): mirror Blizzard stats pane FontStrings during combat
- fix(character): preserve ItemContextOverlay and sibling overlays on slot skin
- fix(buffborders): honor duration text anchor/offset on custom timer
- fix(cdm): restore target debuff stack updates in combat
- fix(minimap): drop background and fill mail icon to button bounds
- fix(buffborders): round countdown to nearest unit instead of floor
- fix(cdm): hide passive trinkets under hideNonUsable filter
- fix(consumablecheck): ceiling-round remaining time
- fix(consumablecheck): show hours+minutes in remaining time
## v3.5.5 - 2026-04-29

### Fixed
- fix(buffborders): guard SlotHasVisibleAura against forbidden children
- fix(minimap): hook QueueStatusButton mutators to stop dungeon eye drift
- fix(actionbars, cdm): port flyout taint + restricted-aura unpack from d7d5a36
- fix(cdm): defer buff-bar SetSize in combat to break inherited taint
- fix(frames, qol): restore proc-swirl + micromenu pulse suppression
- fix(cdm): port taint-resilient aura resolution from 16bcfcc
- feat(groupframes): expand classification filters with RaidInCombat, NotCancelable, BigDefensive, ExternalDefensive
- fix(cdm): collapse custom cooldown bars around filtered icons + mid-combat flips
- fix(frames): reparent PetFrame off managed container instead of flagging
## v3.5.4 - 2026-04-28

### Fixed
- fix(frames): use ignoreInLayout for PetFrame skip in LayoutChildren
- fix(frames): evict PetFrame from managed list to stop combat taint blocks
- fix(cdm): show stacks for buff-viewer spells on custom cooldown containers
- fix(tooltip): guard IsOwnerFadedOut against forbidden frames
- fix(actionbars): keep autohide bars visible while spell flyout is open
- fix(frames): restore boss frame buffs
- CDM tooltip/tint, Shaman OH imbue, aura-snapshot fix
- fix(cdm, anchoring): track parent growth for frames anchored to dynamic-size containers
- fix(cdm): decouple charge stack lookup from Blizzard CDM category
## v3.5.3 - 2026-04-27

### Added
- added animations to aura indicator health bar tints on group frames
- now showing dispellable private auras with dispel overlays on group frames
- added option to limit group visibility in raids (1-4 in myth, 1-6 in flex raids)

### Fixed
- fixed region-owned tooltips
- fixed CDM row opacity not being honored on update
- restored CDM buff stack updates
- raised color picker frame strata above options panel
- show actual mail tooltip information instead of a placeholder line
- fixed m+ character sheet taints, keeping (some) stats visible in protected instances
- fix(groupframes): clear zero absorb overlays
- fix(frames): avoid PetFrame edit mode taint
- fix(cooldowns): defer CDM layout in combat
- fix(cdm, tooltip): cross-class entry detection + tooltip chrome refit
- fix(tooltip, skin): dedupe stacked lines and harden refit measurement
- fix(taint, mirror, tooltip): combat-edge hardening and chrome refit
- fix(clickcast): scope per character via db.char
## v3.5.2 - 2026-04-26

### Added
- restored unit frames portrait settings
- added boss frame (out of) range alpha settings
- added group frames separate buff and debuff duration text settings

### Fixed
- fix(cdm, frames, layoutmode): taint & combat-edge regressions across mirror, stacks, action bars, layout proxy
- fix(frames/groupframes): suppress stale player summon icon without active popup
- fix(cdm/owned): thread safe-window flag through spell-data bootstrap
- fix(ui/buffborders): create secure aura headers in ADDON_LOADED safe window
- fix(frames/actionbars): cooldown swipes on owned flyout buttons + skin gate
- fix(core/assets): derive asset paths from actual addon folder name
- perf(cdm, frames): TTL query caches and per-unit event filtering
- fix(qol/tooltip): don't fade-hide tooltips owned by another tooltip frame
- perf(tooltips, frames): reduce update churn
- perf(tooltip): coalesce restyles, trim QoL hot paths, add tooltipdebug sampler
- perf(qol/tooltip): cut closure/timer churn and bound mount caches
- feat(debug/editmode_diagnose): /qui diagnose for corrupt Edit Mode profiles
- fix(character): widen Settings button so label fits across UI scales
- perf(cdm, frames): cut closure/string/timer churn in hot paths
- fix(cdm, frames): aura ownership filter for player/pet/vehicle
- fix(frames/buffbar, cdm/containers): render initial layout during ADDON_LOADED safe window on combat /reload
- feat(frames/gse_compat): GSE sequence override support on QUI action bars
- fix(frames/cdm): private-aura churn, header attribute order, spell-map leak
## v3.5.1 - 2026-04-24

### Added
- added configurable Great Vault shortcut icon to the minimap

### Fixed
- stabilized resource bar swap mechanic across reload, anchors, and toggles
- fixed CDM startup hover state and tooltip visibility
- fixed tooltip hide delay handling
- fix: harden combat death frame updates
- fix: avoid taint from Blizzard frame anchoring
- fix: improve character stats panel refresh and secret value handling
- made hidden CDM containers click through
- perf(groupframes): avoid caching negative defensive aura matches
## v3.5.0 - 2026-04-23

### Added
- feat(layoutmode): register Bonus Roll as movable Display element
- feat(frames): private auras on player/target/focus + 12.0.5 isContainer fix

### Changed
- updated Nokterian Healing Profile preset
- perf: move group frame aura handling to shared cache

### Fixed
- fixed whisper sound causing taints in raids/m+, making ppl unable to read whispers
- fix: retry buff border refresh after reload
- fix(cdm): forward secret item/slot cooldowns to C-side SetCooldown
- fix(cdm): render resource-wait and recharge swipes via durObj mirror
- fix(cdm): sharper GCD/real-cooldown classification and aura ownership
- fix(cdm): ignore target auras not cast by player
- fix(cdm): enable cooldown swipe by default
- fix(cdm): allow owned tracker rebuilds in combat
- fix(buffborders): ensure secure aura headers render after login/reload
- fix(actionbars): render pet bar when summoning pet in combat
- fix: owned CDM aura ownership, flyout rework, defaults backfill
- Fix stale owned proc glow detection
- Fix owned CDM proc glow tracking
- Fix owned CDM aura slot handling and buff icon rebuilds
## v3.4.3 - 2026-04-21

### Fixed
- fix(chat): defer to Blizzard history on Midnight
- Fix loot frame combat height taint
- fix: avoid minimap middle-click pass-through taint
- fix(actionbars): avoid combat taint when flyout owner remaps
- fix(actionbars): stop forcing Blizzard multibar cvars
- fix(actionbars): hide managed Blizzard bars via safe helper
- feat(actionbars): add secure owned spell flyout for retail
- fix(cdm): harden proc glow detection via Blizzard child state
- refactor(actionbars): unify owned standard bar setup
- refactor: centralize cooldown timing helpers
## v3.4.2 - 2026-04-20

### Added
- feat(qol): auto-close settings panel and layout mode on combat entry
- feat(qol): add 'Block All Microbutton Glows' toggle to popup blocker

### Fixed
- fix(cdm): symmetric icon↔bar viewer fallback; suppress mirror on inactive
- fix(raidbuffs): guard per-icon geometry behind InCombatLockdown
- fix(uihider): use state driver for WorldMap blackout to avoid pin taint
- fix(qol): NEW_COSMETIC_ADDED event doesn't exist; pcall each RegisterEvent
- feat(qol): UIParent fallback for HelpTip sweep + /qui helptipscan debug
- feat(qol): suppress HelpTip callouts on micro buttons via structural sweep
- fix(qol): apply blockMicroButtonGlows to MainMenuMicroButton_ShowAlert hook
- fix(cdm): guard ResolveDisplaySpellID at glow candidate boundary
- fix(cdm): guard secret spellIDs at glow candidate boundary
## v3.4.1 - 2026-04-19

### Added
- added option to show crafted item quality markers on action bars and custom trackers
- added option to only show player-cast aura indicators in group frames

### Changed
- removed group frames party tracker features ahead of 12.0.5 release, as they will break
- skyriding: hide bar while FarmHud is visible

### Fixed
- fixed group frame tracking icon and rotation assist icon layering over fullscreen UI
- fixed several procs not triggering glows in CDM viewers
- fixed cdm custom entries not obeying tooltip visibility settings and row opacity settings
- fix(cdm): evict tick aura caches on encounter/M+/PvP start
- fix(groupframes): event dispatch + raid-only spotlight
- fix(inspect): resolve empty tooltips, flashing overlays, and skinning races
- loot: skip repositioning in combat to avoid taint
- cdm: extract child metadata helpers to spelldata, dedupe in bars
- rotationassist: remove dead spellToKeybind cache
- memaudit: register ~38 probes across previously-invisible caches
- castbar: pool channel tick observation structs
- skyriding: defer frame creation until canGlide context
- perf: reduce allocations across party tracker, private auras, and castbar
## Unreleased

### Removed
- removed party tracker (CC icons, kick timer, party cooldown display)










## v3.4.0 - 2026-04-17

### Added
- anchoring: add Leave Vehicle button to layout mode and frame resolvers

### Changed
- raidbuffs: only display missing buffs in default group view

### Fixed
- fixed aura cancellation in combat
- restored resource bar swap positioning
- fixed groupframes backdrop colors changing in darkmode
- cdm: show keybinds for items added via Composer
- cdm: mirror Blizzard child texture for cycling buffs, memoize resolver lookups
- cdm: add per-tick duration cache, persist texture cache across ticks
- cdm: clean up stale hook state and debug logging after reparent refactor
- cdm: replace stack text hooks with native frame reparenting
- cdm: show "0" stacks for charged abilities when all charges depleted
- cdm: forward all hook SetText calls without filtering
- cdm: clear stack text when hook receives empty value
- cdm: prefer hook-driven stack text over API path for aura icons
- cdm: fix bar icon mirroring, aura tooltip resolution, add bar debug
- cdm: fix aura refresh detection, texture updates, and override stability
- actionbars/cdm/buffborders: UNIT_AURA count updates, parent-check hook detection
- buffborders/cdm: fix right-click cancel via secure attributes, simplify hooks
- buffborders: use INDEX sort to preserve Blizzard aura ordering
- buffborders: fix right-click cancel and stack display on secure aura children
- cdm/actionbars: fix aura icon resolution, simplify assisted combat glow
- cdm/actionbars: guard bar container sizing in combat, fix pet/stance keybinds
- cdm/buffborders: visibility-based hook tracking, banish revert, debug tooling
- cdm/buffborders: fix stack clear on hide, harden Blizzard frame suppression
- cdm/groupframes: add buff pandemic glow, new glow types, GC optimizations
- keybinds/rotation/glows: custom container support, override resolution
- perf: memory audit tooling, GC pressure reduction, party tracker raid guard
- qol/tooltip: fix taint from FlashBorder hooks, HelpTip API, and tooltip deferral
- uihider: replace CompactRaidFrameManager hooks with hidden-parent reparent
- fix taint and interaction issues, add HelpTip suppression
- Revert "cdm: add override cache and handle COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED"
- cdm: guard SyncClickButtonFrameLevel with InCombatLockdown check
- groupframes: create spotlight header at runtime, not just in edit mode
- minimap: prevent collected buttons from being dragged via StartMoving
## v3.3.3 - 2026-04-14

### Fixed
- actionbars: update icons on MODIFIER_STATE_CHANGED for macro conditionals
- castbar: simplify timer-driven time text to use DurationObject directly
- resourcebars: guard geometry calls with InCombatLockdown, suppress talent FlashBorder
## v3.3.2 - 2026-04-14

### Changed
- updated premade Nokterian Healing Profile

### Fixed
- actionbars: remove pcall from C-side assisted combat APIs, inline callbacks
- buffborders: guard FullRefresh against nil containers
- buffborders/layout: fix preview sizing, nil guards, remove bottom padding
- cdm: add passive aura source tab, block debuff texture bleed on cooldown icons
- cdm: add override cache and handle COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED
- cdm/glows: hoist GetSettings above IsPandemicMirroringEnabled
- groupframes/auras: remove pcall overhead from C-side aura APIs
- debug cleanup, rotation helper overlay fixes, and CDM improvements
## v3.3.1 - 2026-04-13

### Added
- added option for pandemic effect glow

### Fixed
- fixed Nokterian's name! <3
- groupframes: hybrid aura updates — skip full scan for stack/duration changes
- groupframes: stop re-registering UNIT_AURA on hidden Blizzard frames
- buffborders: simplify private aura slot parenting and layout math
## v3.3.0 - 2026-04-12

### Added
- added Noktarian healing preset
- added swipe hide options to group frames

### Fixed
- fixed live spec profile swaps
- fixed cdm profile/spec switching
- skip temporary whisper frame styling
- buffborders: remove EnableMouse calls on secure aura headers
- buffborders: fix tooltip fallback, use data.applications for stacks, drop SetDescendantMouse
- buffborders: properly hide/show secure headers based on enable settings
- buffborders: migrate to SecureAuraHeaderTemplate for zero-taint aura display
- groupframes/auras: remove incremental updates, always full-scan
- actionbars: respect alwaysShowInCombat during mouseover fade setup
- actionbars: reanchor micro button alerts near screen edges
- actionbars: PreClick drag suppression for useOnKeyDown, zero-alloc assisted combat
- minimap: stable anchor proxy for external HUD addon compatibility
- anchoring: resolve minimap to QUI_MinimapAnchor proxy
- anchoring: allow buff/debuff frame updates during combat
- qol: suppress all micro button alerts when microbar is hidden
- remove unnecessary InCombatLockdown guards from non-protected operations
- perf: aura event fast paths, group frame OnLoad decoration, taint hardening
## v3.2.3 - 2026-04-12

### Fixed
- avoid premature m+ log stops (should stop the "abandoned" m+ logs)
- consumablecheck: skip enhancement slot when player lacks required spells
- consumablecheck: trim legacy expansion data, always configure buttons 
- groupframes: re-check combat state per decoration batch tick
- defaults: disable auto combat logging by default
- actionbars: cast-on-key-press toggle, assisted combat rotation dedupe 
- buffborders: fix icon flow direction vars, support screen parent anchors
- buffborders: simplify aura icons to DurationObject-only cooldown path
- buffborders: remove global names from aura icon and cooldown frames
## v3.2.2 - 2026-04-11

### Added
- hud: add "Show When Mounted" condition across all visibility systems
- presets: replace Quazii profiles with Oak Tank/DPS and Healer
- actionbars: add popup direction support for spell flyouts

### Changed
- allow arrow keys in offset inputs in layout mode
- align welcome help text with QUI v3
- remove legacy Quazii import strings

### Fixed
- prevent stale CDM spec icons after character swaps
- preserve mouseover-hidden action bars during visibility refreshes
- ensure action bar flyout button directions after zoning/loading in/changed spells
- properly preserve anchor metadata and offsets when nudging in layout mode
- hud: fix visibility precedence — show conditions override hide rules
- totems: remove secure button/click-dismiss (DestroyTotem is protected)
- buffborders: scaled secondary anchor for private aura duration text
- cdm: skip ChargeCount.Hide hook for charged entries (FWD authority)
- actionbars: respect buttonlock on receive-drag, force scan after drag
- hud: route action bar fading through SetBarAlpha for MOD-blend support
- cdm: shared ResolveDisplaySpellID/ResolveDisplayName helpers
- buffborders: use SecureActionButton for weapon enchant cancellation
- actionbars: unify usability tinting, remove desaturate toggle buffborders: add borders and text styling for private aura slots minimap: add enable/disable toggle to layout mode
- actionbars: fix usability tint on empty slots and zone transitions
- gse: full icon/tooltip/watermark management for QUI buttons
- gse: add right-click sequence picker for QUI action bar buttons
- groupframes: delta-aware aura icon refresh for stack/duration updates
- party tracker: deduplicate shared helpers, player spell cache, disable filter
- cdm/actionbars: remove redundant post-combat refresh passes
- lib: fix LibOpenRaid UNIT_PET taint error with pcall wrapper
## v3.2.1 - 2026-04-10

### Added
- now hiding selective import/export selection tables in collapsible sections by default to reduce UI clutter
- layoutmode: add CDM Spells, Party Composer, Raid Composer buttons to toolbar
- layoutmode/settings: add QUI Settings button to edit mode toolbar, fix panel z-order
- aura_events: add "roster" filter for player + party/raid subscribers

### Changed
- uihider: stop auto-hiding CompactRaidFrameManager when QUI group frames are enabled

### Fixed
- restored spellbook lazy-load refresh for action bars, they should now show automatically again on spellbook open
- hardened mythic+ auto combat logging detection
- cdm/bars: skip redundant SetTimerDuration when C-side fill is active
- anchoring: fall back to configured width for castbars with no anchor parent
- cdm: fix spellbook scan skipping non-spec tabs
- actionbars/anchoring: coalesce AssistedCombat events, deregister managed-container reparents
- groupframes: scan-time defensive classification (mirror of dispel set)
- groupframes: scan-time dispel classification + set-change short-circuit + raidbuffs UNIT_FLAGS drop
- perf/taint: drop non-group units in private aura sub, early-out atonement non-Disc, skip forbidden tooltips
- actionbars: empower support, cast-on-up timing, pet bar drag, one-time hook install
- actionbars: drive charge swipes even when primary cooldown is idle
- layoutmode: solo toggle off, skip layer buttons on master rows, sync show/hide-all state
- skinning/inspect: inherit parent strata for custom background
- groupframes: avoid redundant SetBackdrop calls to stay under script budget
- groupframes: stop suppressing CompactRaidFrameManager from blizzard hider
## v3.2.0 - 2026-04-09

### Added
- added private dispel overlay support
- added GSE action bar compatibility shim

### Profile Migration Improvements
- Late migration: import action bar positions from Blizzard Edit Mode
- Migration overhaul > linear schema, chained-parent fixes, shadow defaults
- Migration: stop reading dead `ownedPosition` field as a position source
- Remove _cdmFaCleanupVersion migration and add CDM mover size fallback
- Anchoring overhaul > defaults.lua single source of truth, sentinel parent fixes, all-profile migration
- Frame scale-aware anchoring, M+ timer overlay, flyout direction, minimap zoom level
- Linear schema versioning, migration backup/restore, /qui migration command

### Fixed
- fixed whisper chat history taint
- fixed chat secret string handling
- fixed party tracker secret boolean checks
- fix castbar border sizing, keep it inside the configured castbar footprint
- stabilized totem bar anchor by sizing container to full bar extent
- guard UnitIsUnit boolean result against secret values
- Managed-container reparent, override bar restore, perf + taint fixes
- gate on party scope + avoid UnitIsUnit taint
## Unreleased

### Changed
- **Group Frames are now disabled by default.** Users who had them explicitly enabled will keep them. Users who never toggled the setting will see group frames disabled on first login — re-enable in *Group Frames → Enable* if you want them back.
- **Action Bars 7 and 8 are now disabled by default.** Same rule: explicit user toggles are preserved; users who never touched these bars will find them disabled. Re-enable in *Action Bars → Bar 7/8 → Enable* if you were using them.
- **"Keep In Place When Hidden" is now enabled by default** for every frame that supports the option. When a frame's anchor parent is hidden (e.g. pet bar when no pet, target castbar when no target, etc.), the child frame now stays anchored to its parent's last-known position instead of walking up the chain to find a visible ancestor. Users who had this explicitly disabled keep their setting.
- Migration: removed the redundant `SeedDefaultFrameAnchoring` pass. `defaults.lua` is now the single source of truth for frame anchoring defaults; AceDB serves them natively via the metatable, preventing drift and SV bloat from the parallel seed table.
- Migration: `Migrations.Run` and Tier 0 `StampOldDefaults` now iterate every stored profile instead of only the active one, so upgrading no longer leaves alt profiles frozen in their pre-migration state.
- Anchoring: `ApplyFrameAnchor`'s `hideWithParent` and `keepInPlace` branches now no longer fire when `settings.parent` is `"screen"` or `"disabled"`. For those sentinel parents there's no real frame whose visibility can be tracked and no frame to SetPoint against other than UIParent (which is always visible), so the branches fell through to `SetPoint(point, UIParent, relative, offsetX, offsetY)` — teleporting the frame to UIParent at the configured offsets. When the ghost FA entry had 0/0 offsets (from a freshly materialized default), that meant teleport to screen center. The old code had a similar bug on the `hideWithParent` side: `ResolveFrameForKey("screen")` returned nil, `directVisible` collapsed to false, and the frame got `Hide()`'d entirely. Both paths now fall through to the normal chain-walk, which correctly resolves sentinel parents to UIParent via `ResolveParentFrame`. `hideWithParent` and `keepInPlace` still work exactly as before for any frame whose parent is a real frame.
- Anchoring options: `GetFrameDB` no longer creates entries on read, and the lazy proxy skips `__newindex` writes whose value matches the default. Prevents widget OnChange handlers (dropdowns re-selecting the same value, sliders firing on focus, etc.) from materializing ghost `frameAnchoring` entries.
- Anchoring chain walker: `ResolveParentFrame` takes an optional `originKey` that prevents self-cycle resolution via hardcoded fallbacks (fixes druid tank `primaryPower → secondaryPower → fallback → primaryPower` loop). When the walker detects a cycle (revisiting a key it already tried, or the origin frame), it now consults `FRAME_ANCHOR_FALLBACKS` one more time to continue the walk via a fallback target instead of immediately giving up and returning UIParent.
- Anchoring: added `primaryPower → cdmEssential` to `FRAME_ANCHOR_FALLBACKS`. Classes without a secondary power bar (DK, druid, DH, warrior, rogue, monk) previously had legacy 3.0 profiles with `primaryPower.parent = "secondaryPower"`, which collapsed to a self-anchor loop or (after the cycle guard) dumped the frame offscreen at UIParent BOTTOM. The new fallback chain is `secondaryPower → primaryPower → cdmEssential`, so the power bar and anything chained off it land below the CDM Essential viewer — matching where the current default chain would put them.

### Fixed
- CDM container layout mode mover handles now size correctly even when the container is disabled, empty, or pre-layout. The `CDM_ELEMENTS` layout mode registration provides a `getSize` callback that falls back to `ncdm._lastEssentialWidth/Height` or `ncdm._lastUtilityWidth/Height` when the live container frame is still at its default `1x1` size.
- CDM container `frameAnchoring` entries (`cdmEssential`, `cdmUtility`, `buffIcon`, `buffBar`) are no longer nilled on upgrade. The `_cdmFaCleanupVersion` migration that removed them was designed around bugs that are now fixed at the source (lazy `GetFrameDB` proxy + hardened `__newindex` + `hideWithParent`/`keepInPlace` sentinel gate). Removing the cleanup restores the cooperation pattern: the CDM module yields positioning to the anchoring system when an FA entry exists (via `QUI_HasFrameAnchor` checks), and the settings panel's anchor/position/keepInPlace toggles actually modify something. 3.0 users keep their legitimate CDM container anchor configurations.
- 2.5.5 upgrade: `MigrateAnchoring` v2/v3 helpers now explicitly set `parent = "screen"` on legacy position backfills so `copyDefaults` can't later fill in a chain-rooted parent and misinterpret the offsets. Fixes brezCounter, lootRollAnchor, consumables, zoneAbility, and similar legacy positions landing in wrong places after upgrade.
- `MigrateAnchoring` v1/v2/v3 no longer unconditionally create an empty `profile.frameAnchoring = {}` that would shadow AceDB defaults for fresh profiles. Lazy `EnsureFa`/`ReadFa` helpers only materialize the table when there's actual legacy data to write.







## v3.1.4 - 2026-04-07

### Added
- added lots of legacy profile migration pain mitigations
- added premade profiles (Quazii, Quazii Dark Mode, Coco (Drew)) - this will be extended in the future
- added /qui cdm command to quickly open the QUI Spellmanager
- added chat frame resizing options (size sliders and resizing grip)
## v3.1.3 - 2026-04-05

### Fixed
- Anchoring: don't resolve Blizzard bar frames when action bars are disabled
## v3.1.2 - 2026-04-05

### Added
- added selective profile export

### Fixed
- fixed custom CDM entries menu sync
- restored cdm keybind override options
- fixed self-first group frame gap
- fixed resource bar reload error
- Anchoring: block bulk reapply during layout mode; reset offsets on anchor change
- Buff borders: skip anchor conversion during layout mode; sync handle size
- Fix defaults migration SV pollution, dormant spell recovery, layout mode ordering
- Fix tooltip taint from OnHide hook; CDM layout mode visibility; guard displayName types
- Fix layout mode frame positioning conflicts and dormant spell false positives
## v3.1.1 - 2026-04-05

### Changed
- improved defaults rollover handling from old profiles
## v3.1.0 - 2026-04-05

### Added
- added nudge +/- buttons to sliders
- Raid buffs: toggle aura detection, hide active provider buffs
- DandersFrames: layout mode integration with absolute positioning support
- CDM: add per-spell desaturateIgnoreAura override

### Changed
- Layout mode: right-click to select, middle-click to unanchor, sticky toolbar
- Layout mode: visual toolbar overhaul, group frame enable toggle guard
- Buff borders: simplify right-click cancel to use CancelAuraByAuraInstanceID
- DandersFrames: prompt reload on enable/disable toggle change
- Overhaul defaults for better OOTB experience; fix spec profile sync and spell detection
- stop background search indexing work after closing options panel

### Fixed
- fixed DandersFrames movement regressions
- improved sync between options panels in layout mode and options menu
- Minimap: fix dungeon eye SetPoint error on initial load
- CDM: fix item/trinket/slot ID space separation; buff borders: prefer numeric cooldown path
- stopped minimap provider refresh loops
- Click-cast: resolve base spells for override transform searchability
## v3.0.0 - 2026-04-04

### Added
- Introduced a major new layout mode system with composer UI, anchor providers, layout settings, and broader support for repositioning HUD and frame elements.
- Added Party Tracker support, an Atonement counter, consumable macros, and brought back custom tracker bars.
- Expanded raid-buff and consumable tracking with self-buff coverage, weapon enhancements, visual status states, and better group-relevant buff detection.

### Changed
- Reworked the Cooldown Manager by removing the old classic engine and expanding the owned engine/composer with better swipes, charges, desaturation, proc highlighting, and row/layout control.
- Overhauled group and unit frame customization with pinned/private auras, drag-and-drop aura indicators, new indicator types, improved click-cast handling, and separate self-first behavior for party vs raid.
- Improved action bars, buff/debuff frames, cast bars, resource bars, totem bars, and minimap behavior with more layout options, better visuals, and persistent settings like minimap zoom.
- Expanded Blizzard skinning coverage for major UI surfaces including tooltips, alerts, ready checks, Auction House, Crafting Orders, Professions, and the game menu.

### Fixed
- Hardened the addon against combat taint and secret-value issues across cooldowns, group frames, tooltips, minimap interactions, click-cast, and other secure UI paths.
- Reduced CPU overhead in several hot paths, especially for cooldown processing, action bars, aura handling, and hidden-element updates.
- Improved profile switching, migrations, defaults, import behavior, and refresh ordering to make setup changes safer and more reliable.
## v2.55.3 - 2026-03-30

### Fixed
- fix dungeon portals mapping
- fix minimap zoom not being persistent
- fix dungeon eye drift
## v2.55.2 - 2026-03-27

### Added
- added support for charged combo points (credits: jopierce)
- made m+ timer background configurable

### Fixed
- fixed HousingPhotoSharingFrame tooltip issue
## v2.55.1 - 2026-03-26

### Fixed
- fixed durations of tracked buffs not showing
- more tooltip taint hardening
## v2.55.0 - 2026-03-25

### Fixed
- backported api-change related fixes to QUI mainline
- fixed custom trackers not showing in M+ and raids
- fixed swipes and cooldowns not showing on CDM viewers
## v2.54.1 - 2026-03-24

### Fixed
- fixed datatext placeholders showing when 'no label' is selected
- fixed moneyframe tooltip taint
## v2.54.0 - 2026-03-23

### Added
- added blizzard frame mover feature
- added general status bar skinning (i.e. reputation bars)
- added totembars for all classes that can use them (i.e. brewmasters)

### Fixed
- attempt to fix golden circles appearing around hidden action bars
- attempt to fix worldquest hovering tooltip taint
## v2.53.4 - 2026-03-23

### Added
- added itemIDs in tooltips
- added PvP iLvl display when hovering iLvl on character sheet
## v2.53.3 - 2026-03-21

### Fixed
- fixed rangecheck issues on group frames
- fixed current expansion flasks and oils not showing in consumables checker
## v2.53.2 - 2026-03-19

### Changed
- cache GetPixelSize() in hot loops in buff bars, resource bars and group frames
## v2.53.1 - 2026-03-19

### Added
- added option for spec-specific custom CDM entries
- added "always show me first" option for raid frames

### Fixed
- fixed dungeon difficulty icon anchoring
- fixed raid frames randomly resizing
- fixed raid frame sorting
- fixed several tooltip taint vectors
## v2.53.0 - 2026-03-18

### Added
- added partial profile imports
- added avoidance and stagger to character stats plus some skinning improvements

### Fixed
- fix tooltip combat visibility for custom trackers and CDM viewers
- hopefully fixed tooltips breaking when BtWQuests taints values
- fixed raid tooltip taint
- fixed totem bar taint issue
## v2.52.1 - 2026-03-15

### Added
- added guild rank to tooltip

### Fixed
- fixed targetName comparison taint
## v2.52.0 - 2026-03-15

### Added
- added customizable colors to CDM buff bars
- added mount, target, m+ rating to tooltip information options

### Fixed
- fix group frames defensives would show random buffs when players are out of range
- fix contained tooltips showing their own backdrops and borders
- fix castbar border frame strata
## v2.51.1 - 2026-03-14

### Added
- added option to track Power Infusion on group frames

### Fixed
- fixed skyriding bar rendering
- fixed stance bar skinning issue
- fixed tooltip inspect functions running in unsafe environment
## v2.51.0 - 2026-03-14

### Added
- added configurable breakpoint indicators to resource bars
- added balance druid and frost dk to secondary resource bar swap group
- added options to omit % signs on health text and power text on unit frames
- added x- and y-offset for loot window relative to mouse cursor

### Fixed
- fixed paging arrow showing even when turned off
## v2.50.2 - 2026-03-14

### Added
- added anchoring support for AbilityTimeline / Better Timeline addon

### Fixed
- fixed tooltips disappearing when OPie is enabled
- fixed tooltips not showing spellIDs and iconIDs anymore
- fixed mouseover tooltips on the minimap
- fixed defensives growth direction 'center' not working as intended
## v2.50.1 - 2026-03-14

### Fixed
- fixed own frame being rendered twice with "solo mode" enabled and in a group
- fixed 'show me first' to take precedence over other sorting options
- fixed party frame anchoring when 'show me first' is enabled
## v2.50.0 - 2026-03-13

### Added
- added row growth direction options for horizontal and vertical layouts
- added spec and item level information of players in tooltips
- added CENTER growth direction for all group frame icon layouts
- added scroll wheel click-casting

### Fixed
- fixed tooltip cursor anchoring and border rendering
- fixed gap between castbar border and castbar progress bar
- fixed SetBorderColor issue on profiles page
- fix: defer SafeReload on profile scale change to next frame
- fix: profile switch refresh order and anchoring force bypass
- refactor: remove unnecessary combat-deferred initialization from modules
- fix: combat guards for minimap dragging and edit mode watcher
- fix: minimap middle-click overlay to prevent ping taint, auto-hide toggle refresh
- refactor: strip NineSlice approach for tooltips, comprehensive profile refresh, click-cast fixes
- fix: correct minimap HUD parent check, ensure backdrop visibility
- fix: zero-write tooltip skinning, fix minimap ticker cancel
- fix: strengthen external HUD detection with GetRect fallback and hooks
- refactor: overlay-based tooltip skinning
- fix: improve external HUD detection with size and parent checks
- fix: make click-cast settings live-toggleable without reload
- refactor: migrate all modules from PLAYER_LOGIN to ADDON_LOADED
## v2.49.4 - 2026-03-12

### Added
- added global ping keybinds, self-first header, show solo option
- added ping action types to click-casting system

### Fixed
- fixed crafting order icon always showing
- fix: initialize CDM at ADDON_LOADED for combat reload support
- fix: remove unused CreateBorder helper and tooltip sticking monitor
- fix: eliminate GameTooltip taint from HookScript and hooksecurefunc
## v2.49.3 - 2026-03-12

### Added
- added indicator sizing options for group frames
- added click-casting for target and target-of-target
- added crafting order indicicator to minimap

### Changed
- removed QUI tooltip engine, now back to Blizzard hooks for tooltips

### Fixed
- fix not being able to close consumable check window in combat
- fix action bar paging not working in combat
- fix: propagate secret booleans from UnitInRange, click-through tooltips
- fix: combat-safe tooltip skinning and cursor anchor taint prevention
- fix: refactor click-cast drop zone for reliable spell/macro drag handling
- fix: harden click-casting binding list against invalid data types
- fix: combat-safe cursor tooltips, macro drag-and-drop for click-casting
## v2.49.2 - 2026-03-12

### Added
- made growth direction configurable again on QUI CDM engine, and make it actually honor it

### Fixed
- fixed action bars with flyout buttons fade out when hovering their flown out buttons
- fixed target castbar not showing
- fixed tooltip sizing issues with new tooltip engine
- fix: remove unused SafeHideFrameOffscreen, use SafeHideFrame for party frames
- fix: remove SetAlpha hook to avoid infinite recursion
- fix: guard tooltip fingerprint and hash comparisons against secret values
- feat: discover and handle child tooltips from external addons
- fix: taint-safe guild datatext APIs, tooltip content-hash for late updates
## v2.49.1 - 2026-03-11

### Added
- added indicator sizing controls, improved edit mode fidelity for group frames, added a blacklist filter
- extended click-casting support to unit frames and fixed tooltip height estimation

### Changed
- replaced mixin-level tooltip overrides with a frame-level external registration approach

### Fixed
- fixed secret value handling for UnitInRange booleans and made tooltips click-through
## v2.49.0 - 2026-03-11

### Added
- added dual-engine tooltip system
- added system datatext memory stats
- added unit menu action type to click-cast bindings
- split up group frames settings into separate party and raid profiles

### Changed
- refactor: simplify AH expansion filter to single OnShow hook

### Fixed
- fixed totembar not showing in combat
- fixed unsafe Frame:Hide() on custom trackers
- fix: remove taint-causing method replacement on Blizzard cooldown viewers
- fix: defer custom tracker refresh to combat end when in lockdown
- fix: rework shopping tooltip lifecycle to prevent flash and dedup
- fix: obfuscate global mixin references in tooltip redirects
- fix: size designer inner scroll from parent frame instead of outer viewport
- fix: use actual unit class colors and improve designer scroll sizing
- fix: guard GetAlpha with SafeToNumber for combat taint safety
- fix: derive tooltip anchor from SetOwner when no SetPoint fires
- fix: cache Blizzard tooltip anchor before offscreen override
## v2.48.2 - 2026-03-10

### Changed
- did a major performance pass to reduce unneccesary CPU and memory usage
- entering the search menu should be pretty much instant now

### Fixed
- fixed unitframe class color resolution regression
- fixed blizzard party frames not hiding when wanted
## v2.48.1 - 2026-03-09

### Fixed
- clean up group frames side menu
## v2.48.0 - 2026-03-09

### Added
- added group frame composer
- added option to show GCD of instant spell as a castbar
- added option to make minimap button drawer open on mouseover
- added chat sound alerts with LibSharedMedia support
- added auction house expansion filter

### Changed
- made custom datatext panels lockable

### Fixed
- don't render swipes and glows no hidden actionbar buttons
- fix stancebar and petbar icons not rendering correctly on first load
## v2.47.3 - 2026-03-08

### Changed
- improve pixel perfect implementation to ensure proper borders

### Fixed
- fix: eliminate taint from tooltip hooks, game menu watcher, and group frame posthooks
- fix: remove Blizzard function replacements that permanently taint secure code
- fix: replace OnUpdate watcher with event hooks for CompactRaidFrameManager hide
- fix: skip UIWidget frames in font recursion, clear stale action bar icons on reload
## v2.47.1 - 2026-03-07

### Fixed
- improve tooltip handling and enhance viewer alpha enforcement
## v2.47.0 - 2026-03-07

### Added
- added party and raid frames

### Fixed
- fixed stancebar icons not rendering correctly
- fixed HUD visibility with "show below 100% health" option
- fixed some special secondary resource bars (whirlwind, tip of the spear, essence)
- fixed some resource bar sizing issues
## v2.46.9 - 2026-03-07

### Added
- feat: add Whirlwind, Tip of the Spear, and Essence regen resource bars
- added second icon option for the minimap button drawer

### Fixed
- fixed nested menu entries for action bars and onwards
- fixed missing icons for the target classification
- fix: combat taint safety for keystone tracker hide and tooltip widget setup
- fix: eliminate tooltip taint by skipping all addon work in combat
- fix: detect spell list reordering via fingerprint instead of count
## v2.46.8 - 2026-03-07

### Added
- feat: configurable minimap drawer toggle button size
- feat: add classification icon for target, focus, and boss unit frames
- feat: show unit frames when player health is below 100%

### Fixed
- fix skyriding bar staying visible when flying into dungeons
- fix: exclude maxLength from castbar copy to prevent truncation
- fix: improve CDM aura detection, initial cooldown sync, and tooltip taint safety
- fix: stop clearing layoutType/layoutTextureKit on tooltip frame to prevent taint
- fix: show real item/slot cooldown instead of buff duration in trackers
- fix: gate all tooltip features behind master enabled toggle
- fix: pre-create power bar globals for Edit Mode anchoring at load time
- fix: ensure power bar globals exist for Edit Mode anchoring
## v2.46.7 - 2026-03-06

### Fixed
- revert: restore UISpecialFrames for ESC-to-close on chat and options frames
## v2.46.6 - 2026-03-06

### Fixed
- fix: tooltip combat hide flash and broaden SetSpellByID/SetItemByID suppression
- fix: replace UISpecialFrames with OnKeyDown ESC handler to avoid taint
- fix: sidebar subtab active state reads current tab at click time
- fix: separate aura/cooldown swipe color defaults, clarify options labels
- fix: datapanel init timing and gold datatext initial update
- feat: anchoring system integration, custom tracker improvements, taint safety
- fix: consumable frame SetScale combat taint, tooltip hook taint safety
- fix: remove RefreshTotemData method replacement that tainted CDM viewer
- fix: font system taint safety, CDM bar and buffbar improvements
## v2.46.5 - 2026-03-06

### Added
- added tracked buff bar factory to QUI CDM engine

### Fixed
- fix: buff bar active state, parent mismatch, and Edit Mode taint
- fix: stop overwriting point/relative on container position save
## v2.46.4 - 2026-03-05

### Fixed
- fix(custom-trackers): restore clickable tracker actions after info/usability updates
- fix: remove border debug logging, fix fade-hide flag tracking
- fix: action bar border toggle and NormalTexture re-hide on updates
## v2.46.3 - 2026-03-05

### Fixed
- fix: tooltip taint hardening and anchoring debug silencing
- fix: layoutIndex sorting, loot tooltip guard, respect layout direction flags, sort before subset
- fix: invalidate options panel on profile change
## v2.46.2 - 2026-03-05

### Added
- feat: click-to-cast for CDM icons with macro resolution and secure overlays

### Fixed
- fixed more tooltip taint paths
- fix: trust Edit Mode NumIcons API and restore bars on edit mode enter
- fix: correct secondary stat calculations and tooltips in character panel
## v2.46.1 - 2026-03-04

### Fixed
- rework tooltip skinning a bit to avoid taints
- fix: explicitly hide/show QUI textures on faded and empty action buttons
- don't show a skyriding bar when being a passenger
- fixed action bar 1 not fading when 'keep leave vehicle button visible' was active
- fixed circular anchor dependency introduced by alert skinning
## v2.46.0 - 2026-03-04

### Added
- added new collapsible side menu structure to help people find things (also use the search!)
- added some minimap button drawer enhancements

### Fixed
- fixed search interface scrollbar styling
- fix: simplify CDM cooldown mirroring and swipe classification
- fix: remove LibDBIcon10_QUI from minimap drawer blacklist
- fix: pcall SetLootRollItem to guard against third-party tooltip hook errors
- fix: combat taint safety for scaling, tooltips, and tooltip skinning
- fix: taint-safe font system, overlay-based button tints, and max-level detection
- fix: apply tooltip visibility rules to CDM item tooltips via SetItemByID
- feat: visible-only button spacing and anchor chain walk for hidden parents
## v2.45.2 - 2026-03-04

### Fixed
- resolve trinket slot to item ID for icons, tooltips, and cooldowns
- read bar grid layout from Edit Mode API, support vertical orientation
## v2.45.1 - 2026-03-04

### Fixed
- fixed cdm engine race condition that led to lua errors
- fixed issues with action bars and fixed their growth direction for multirow setups
## v2.45.0 - 2026-03-03

### Added
- added minimap button drawer
- added actionbar button spacing
- added equipment slot tracking for custom trackers
- added option to allow /reload in combat
- added custom tracker bars to anchoring system
- added help and documentation pages
## v2.44.4 - 2026-03-03

### Added
- added factory reset button to profiles page

### Fixed
- fix: respect Blizzard expansion button initialization state
- fix: stabilize expansion landing page button and add buttonSpacing default
- fix: safeguard CDM viewer totem refresh and strip embedded tooltip border
- fix: prevent override action bar taint loop during combat
## v2.44.3 - 2026-03-03

### Added
- allow for ESC to close the settings panel
- added Rotation Assist Icon to Anchoring & Layout (under CDM)

### Fixed
- fixed GCD swipes/glows for some classes
- fixed issues with tooltip parent frames
- fixed skyriding speed math
- fixed missing enchant texts for character pane
- fixed LeaveVehicleButton showing when not in a vehicle
## v2.44.2 - 2026-03-02

### Fixed
- fixed game menu highlighting and "growing"
- fixed GCD glow showing on hidden CDM frames
- fixed some minor performance issues with duplicate recompute paths
- hardened search renderer
- cleaned up duplicate code
## v2.44.1 - 2026-03-02

### Added
- added "Reset All Movers" button to profiles tab

### Changed
- no cursor-anchoring for tooltips in combat anymore to avoid taints

### Fixed
- re-apply frame anchors after profile change
- minor objective tracking skinning fixes
- prevent CDM flash on load
- fixed ESC and slash commands not working in Edit Mode
## v2.44.0 - 2026-03-02

### Added
- added option to hide CDM when in a vehicle
- added option to show hidden action bars when spellbook is open

### Fixed
- fixed a lot of issues with Edit Mode, make sure to enter Edit Mode once and hit save (massive thanks to Drew again)
- fixed stack/charge text for CDM icons in new CDM engine
- fixed keybind text being overlayed by radial swipes
## v2.43.0 - 2026-03-01

### Added
- **added a second CDM engine (you can now pick between our own and the classic blizzard hook one in the CDM options) **
- added minimap menu (click with middle mousebutton on the minimap)
- added main chat frame as an anchoring target
- added pull timer command(s) (/pull (if available), /quipull, /quipull)
- added more anchoring options for tooltips when anchoring to the mouse cursor
## v2.42.0 - 2026-02-28

### Added
- added xp tracker module
- added option to hide player frame in party or raid
- added multiple customization options for the m+ timer

### Changed
- made +/-combat text font configurable

### Fixed
- fixed queue icon being blocked by an overlay frame
- fixed tons of edit mode issues
- fixed tons of taint code paths
- fixed minimap cluster anchoring
## v2.41.1 - 2026-02-24

### Fixed
- fixed devourer DH secondary resource bar
## v2.41.0 - 2026-02-23

### Added
- added custom color feature for cdm swipes and overlays
- added VDH soul fragments as secondary resource bar
- added ability to snap/lock custom tracker bars to non-QUI player/target frames
## v2.40.6 - 2026-02-22

### Fixed
- added safety guards for GetName, NumLines and GetRegions in tooltip skinning
- guarded against applying anchors of blizzard managed frames in combat
- made edit mode keyhandler only stay active when edit mode is actually active
- guarded edit mode keyhandler
## v2.40.5 - 2026-02-22

### Changed
- udpated README with instructions for WoWUp/CurseForge installation

### Fixed
- fixed keybinds for CDM custom entries not showing
- fixed non-arrow keys not working during Edit Mode
- fixed game trying to move locked brez timer frame
- fixed stack overflow error in QoL options
## v2.40.4 - 2026-02-22

### Fixed
- fixed calling SetFrameLevel() on protected frames in combat
- prevent Edit Mode taint from anchoring to hidden system frames
## v2.40.3 - 2026-02-22

### Changed
- detatch skinning border colors from global QUI accent color and give skinning modules per-module override options
## v2.40.2 - 2026-02-22

### Added
- added curseforge upload to release workflow
## v2.40.1 - 2026-02-21

### Fixed
- fixed action tracker taint
## v2.40.0 - 2026-02-21

### Added
- added action tracker feature
- added target distance range bracket display
- added profile import validation

### Changed
- improved callback throttling

### Fixed
- enforce globally set font in all options menus
## v2.39.1 - 2026-02-21

### Changed
- updated QUI base edit mode string (now includes all action bars, blizz party and raid frames)
- updated Discord link to a non-expiring one

### Fixed
- fixed HUD min width regression
## v2.39.0 - 2026-02-21

### Added
- added anchoring integration with BigWigs bars, if addon is detected
- added discord notification for new releases
- added player castbar standalone mode (if you don't want to use QUI Unit Frames, but the player castbar)

### Fixed
- fixed / optimized OnUpdate handling across multiple modules to reduce CPU load
## v2.38.3 - 2026-02-20

### Changed
- reverted last hardening commit

### Fixed
- fixed castbar not showing in combat in some edge cases
## v2.38.2 - 2026-02-20

### Changed
- hardened in-combat re-anchoring for cmd frames
## v2.38.1 - 2026-02-20

### Fixed
- fixed anchoring susceptible to drifts when spell morphs resize frames, fix combat timer anchoring
## v2.38.0 - 2026-02-19

### Added
- added more granular visibility options when mounted/flying for CDM, Unit Frames and Custom Tracker Bars
- added more frames to the anchoring system (i.e. Skyriding, Combat Timer, M+ Timer, BRez Timer, ExtraActionButton etc pp)
## v2.37.4 - 2026-02-19

### Added
- added consumables picking ui to consumables check

### Fixed
- fixed jitter behaviour when setting player/target frame to auto-height after zoning/reloading
## v2.37.3 - 2026-02-18

### Added
- added Welcome page with FAQs and Edit Mode base layout
- added Quazii Details! string (this is old, but it was requested)
## v2.37.2 - 2026-02-18

### Fixed
- fixed castbar related lua errors introduced with the castbar ticks feature
## v2.37.1 - 2026-02-18

### Changed
- added visual distinction for headers on dropdowns

### Fixed
- fixed quick keybinding not working anymore
- fixed not being able to anchor to actionbar 1
- fixed anchoring to secondary resourcebar
## v2.37.0 - 2026-02-17

### Added
- added option for minimum HUD width in anchoring options
- added castbar channel ticks feature
- added more options to suppress Blizzard popup modals and notifications
- added option to lock brez timer and counter in place

### Fixed
- fixed some in-combat frame drifting issues when spells morphed
- fixed missing raid buff preview not working
## v2.36.1 - 2026-02-17

### Added
- added option to reverse target health bar fill direction

### Changed
- added reasonable tracked buff bars defaults

### Fixed
- partial revert of the taint hardening of last release
## v2.36.0 - 2026-02-16

### Added
- added new anchoring and layout options
- added new tracked buff bar options

### Changed
- changed CVar check after leaving combat that would disable CDM entirely when only using CDM buffs

### Fixed
- addressed some potential taint code paths
## v2.35.0 - 2026-02-15

### Added
- added target unitframe to DandersFrames anchor targets
- added option to only have action bars mouseover hide work for chars at max level


### Changed
- updated castbars text clamping logic
- made spacing of castbars anchored to cdm visually consistent between one-row and multi-row layouts

### Fixed
- fixed castbar text anchoring
- fixed and hardened re-skinning and re-layouting as well as custom CD display on custom spells and items on the CDM
- addressed various action bars related taint issues
## v2.34.1 - 2026-02-15

### Fixed
- fixed container anchoring so that we can properly anchor and move DandersFrames preview frames
- fixed resourcebar swap applying to unsupported specs
- no longer alpha-force resource bars by cdm fade controller, which caused fallback center screen positioning
## v2.34.0 - 2026-02-14

### Added
- add customizable color for non-interruptible casts on target and focus target cast bars

### Fixed
- fixed non-interruptible cast detection for cast bars
## v2.33.0 - 2026-02-13

### Added
- **added focus target spell interrupt alert feature**
- added font size option slider to tooltip skinning
- added option to customize Thrill of the Skies color in the skyriding UI

### Fixed
- attempt to fix morphing spells freaking out the cdm and keep the rest as combat safe as possible
- added check for secret values in SafeToNumber and ensure spell text width calculations handle restricted values correctly
## v2.32.0 - 2026-02-13

### Added
- add auto combat logging feature for raids

### Changed

### Fixed
- fixed edge case where the castbar would disappear mid-cast when casting instantly after dropping combat
- add more InCombatLockdown checks in cooldown and buff bar modules
- fixed issue where the objective tracker would trigger show/hide and resize events in combat
- fixed totem event related tainted swipe updates
- force castbar preview cleanup when exiting edit mode
## v2.31.0 - 2026-02-12

### Added
- added options to order currencies in datatexts

### Fixed
- fixed taint issues with cdm swipes
- properly place swapped resource bars
## v2.30.2 - 2026-02-12

### Fixed
- fixed custom glows not showing, only blizzard proc glows
## v2.30.1 - 2026-02-12

### Fixed
- fixed glows not showing up on CDM
- fixed new quests not being skinned in objective tracker
## v2.30.0 - 2026-02-12

### Changed
- this release is mainly a larger scale refactoring of the existing code base

### Fixed
- fixed Blizzard castbar randomly showing after zoning
## v2.29.4 - 2026-02-10

### Fixed
- fixed keybind scan trying to access forbidden tables
## v2.29.3 - 2026-02-09

### Added
- added separate setting to hide info messages (so you can hide errors, but still have quest prog messages)
## v2.29.2 - 2026-02-09

### Changed
- disable castbar previews on profile change, this should fix the perma castbar preview issue (happened, when profile settings got copied with previews on)
## v2.29.1 - 2026-02-09

### Fixed
- attempt to catch Blizzard's errors for them (Edit Mode lua errors)
## v2.29.0 - 2026-02-09

### Added
- **added feature to anchor DandersFrames party/raid/pinned frames to QUI elements**
- added message history feature for chat input
- added option to swap primary and secondary resource bar positions for some specs, and also to hide primary when they are swapped
- added position mover for bnet notification toasts


### Changed
- dynamically shortening castbar spelltexts if bar is too short


### Fixed
- fixed stack text being overlayed by swipe texture on unitframe buffs and debuffs
- fixed global font setting not being honored by the loot window
- fixed an issue where circular anchoring dependencies would move all involved frames off screen
## v2.28.1 - 2026-02-09

### Fixed
- fixed keyboard being unusable after leaving edit mode
## v2.28.0 - 2026-02-08

### Added
- added a defensive patch for Blizzard's EncounterWarning text throwing errors


### Changed
- reworked parts of custom trackers to fix issues with dynamic layouts and clickable icons. **this makes 'dynamic layout' and 'clickable icons' mutually exclusive options for custom trackers.**
- renamed 'Import' menu to 'Import & Export Strings'


### Fixed
- fixed resource bar visibility setting overriding CDM visibility setting in some cases
## v2.27.0 - 2026-02-07

### Added
- added maelstrom weapon as second resource for enhancement shamans

### Changed
- improved mousewheel scroll speed for easier navigation throughout the options panels (thx to Mør)

### Fixed
- fixed unitframes not showing on beta
## v2.26.2 - 2026-02-07

### Changed
- updated LibCustomGlow

### Fixed
- fix autocast shine and button glow on CDM
## v2.26.1 - 2026-02-07

### Changed
- Defer proc and glow updates by a frame to not run within Blizzard update cycle. This is an attempt to solve the issue of the whole CDM disappearing for some specs when they proc certain spells (i.e. Devourer DH). *Let me know, if this breaks things, that I have not discovered yet in my testing, then I will revert the change.*
## v2.26 - 2026-02-07

### Added
- added 'responsive' sub-tab behaviour, wrapping buttons into a second row when necessary

### Fixed
- fixed resource bar visibility check overriding CDM visibility check when mounted
- fixed an issue where a referenced variable was not initialized
- added proper secret value guards in the keybinds module
## v2.25 - 2026-02-06

### Added
- added heal prediction bars to player and target unit frames

### Changed
- keybind-text overrides are now per-character instead of per-profile
- changed hiding logic for CDM resource bars to not interfere with frames anchored to them

### Fixed
- fix 'only show in combat' option not working for custom trackers
- fix an issue with profiles that had 'nil' as their accent color
## v2.24 - 2026-02-06

### Added
- added more visibility options for CDM resource bars
- added option to show ilvl information on blizzard inspect window
- added option to hide tooltips on action bars

### Changed
- reverted a change that attempted to fix the moving CDM issue, because it caused more harm
## v2.23 - 2026-02-05

### Added
- added some visual aid for when dragging spells across hidden slots of action bars

### Fixed
- empty action bar slots should now properly refresh when dragging spells in or out
- the centered CDM should not move around anymore when changing to a profile with more or less spells on it
## v2.22 - 2026-02-05

### Added
- search results now will also capture entire sub-tabs or sections
## v2.21 - 2026-02-05

### Added
- WoWUp-compatible releases
## v2.20 - 2025-02-05

### Added
- Castbars added to QUI Edit Mode for easier positioning
- 1px and 10px nudging with cursor keys and SHIFT+cursor keys in Edit Mode
- Improved existing nudging buttons in Edit Mode

### Fixed
- Totem bar late declaration of Helpers causing errors
