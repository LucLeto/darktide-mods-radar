# Radar

Radar adds a compact, camera-oriented HUD radar for **Warhammer 40,000: Darktide**. It is built to surface the targets that matter most during live missions: nearby pickups, objective items, the world interactions of the active mission objective, Martyr's Skull riddle controls, live-event pickups and objectives, deployed support tools, environment interactables, expedition points of interest, teammates and their companions, player smart tags, tagged targets, supported ability-outlined enemies, high-priority enemies and, with the optional [Respawn Rewind](#respawn-rewind) and [SafeRoute](#saferoute) mods, respawn locations and the safe road at branching paths. Everything is configurable from the mod options menu. A centered overview mode can also be toggled during missions when you need a wider tactical read.

This README serves two audiences. The first half is a feature and settings reference. The second half, starting at [Architecture](#architecture), explains how the Lua code is organized, how markers flow from the game to the HUD, how the optional integrations and the settings migrations work, and how the regression specs are run.

## What's new in 4.1.0

- **Darktide 1.14.** Radar is updated for Darktide 1.14 and its hotfixes. Several of the fixes below repair what the update broke without an error message. See [Notes](#notes).
- **Pox Gas.** In a mission with the **Pox Gas** condition, a hazard indicator beside the radar works like a traffic light for where you stand, and the gas zones show on the radar's floor, faint while their gas builds up. See [Pox Gas](#pox-gas).
- **Hazards on the radar's floor.** The game's short-lived fire, gas and slime patches, the electrified floors of Expeditions while their current runs, and hazard zones: the Karnak Twins' mines, the strikes of the Voltaic Storm and the Dust Vortex in Expeditions, the blast reach of barrels and the burning rings of Rodin Karnak's dance in Spillway. See [Hazard patches](#hazard-patches), [Electrified floors](#electrified-floors) and [Hazard zones](#hazard-zones).
- **Poxwalker Spewer.** The new Havoc enemy of Darktide 1.14 gets a marker of its own among the Specialists, with an **Icon only** / **Marked icon** / **Off** setting of its own, **Icon only** by default, and a color of its own, which starts as the default green of the **Tox enemy color** the Poxburster keeps. See [Specialists](#specialists).
- **Sister Novitiate.** Teammates who play the new class show its class icon instead of an empty marker. See [Teammates](#teammates).
- **Rodin Karnak, Prophet of Decay.** The boss of Spillway has a marker of his own on the radar, with an emblem instead of the Monstrosity skull and an **Icon** / **Off** setting of his own after **Karnak Twins**, on by default. His emblem takes the boss color and his skull a color of its own under that setting, white like the Scab enemies by default. He keeps every other boss setting and the boss colors. A profile that hid Monstrosities, which hid him too, starts with him hidden. See [Enemy radar controls](#enemy-radar-controls) and [High-Priority Enemies](#high-priority-enemies).
- **Defend the Faithful.** The Shrines of Saint Messelina of the live event show on the radar with the game's horde mission icon, each from the moment the game places it ahead of the team. Like every event marker, a shrine is drawn above enemies, teammates and other markers. They have an **Icon** / **Off** setting of their own at the end of **Event Related Items**, on by default, and a gold marker color and a highlight color of their own. While you can still pray at a shrine, the **Event Related Items** nearby highlight frames it, and with **Outlines** it outlines the shrine itself in gold. The area around a shrine where the game grants its **Zeal Of The Faithful** buff (double melee and ranged damage among other bonuses) is drawn on the radar's floor in a translucent gold, under a setting of its own, cut to the floor you can stand on. Once the shrine's boss is dead, the shrine and its area leave the radar. See [Event Controls](#event-controls) and [Event-Related Items](#event-related-items).
- **Field Improvisation.** Ammo Crates and Medical Crates that the Veteran talent **Field Improvisation** improves for the whole team show the game's Consecrate upgrade icon left of their marker: collectible crates and deployed Ammo Crates while someone on your side has the talent, and a deployed Medical Crate when it was placed improved. **Improved crates**, at the end of **Items → Deployed Items**, picks the upgrade icon, a marker color of its own, both (the default) or neither, on collectible crates, deployed ones or both, and estimates deployed Medical Crates on official servers, where the game does not tell your client. See [Improved Ammo Crates and Medical Crates](#improved-ammo-crates-and-medical-crates).
- **Bomber icons.** The Scab Bomber and the Dreg Tox Bomber drew a white square on the radar and in their settings, because Darktide 1.14 no longer ships their grenade art. They now use the grenade icon of the game's team panel. See [Specialists](#specialists).
- **Tagged targets.** Since Darktide 1.14.0, **Tagged enemies only** and **Tagged items only** hid tagged enemies and items, a tagged item no longer stayed at the radar's edge, and **Only highlight visible targets** hid tagged items behind walls. All three work again, also for an enemy that carries several tags, such as a Veteran's tag and a Cyber Mastiff's attack order. A tag now keeps a target at the radar's edge, and highlighted behind walls, only while its filter is on, as the options describe, so turning a filter off takes effect at once. A deployed Medical Crate or Stimm Supply counts as tagged only while it carries a tag, such as the 10 s tag the game puts on a new Medical Crate for whoever deployed it.
- **Only highlight visible targets.** Darktide 1.14 deprecated the raycast behind this option's wall test and logged a warning for every test, more than a thousand lines a second with many outlines on screen. Radar now uses the current call. A barrel built into a pipe also gets its outline again in plain sight. See [Highlight outlines](#highlight-outlines) and [Notes](#notes).
- **Expeditions.** The Live scan floor rebuilds for every section again, and markers inside a Deadsider Sanctuary no longer vanish while the next location loads. Darktide 1.14 moved the game data Radar reads them from. See [Map geometry](#map-geometry) and [Marker Rules](#marker-rules).
- **Companion orders.** **Ability-marked enemies** again counts an enemy you send a Cyber Mastiff or Servo Skull after, because Darktide 1.14.0 renamed the outline of that order. See [Ability outline and smart-tag examples](#ability-outline-and-smart-tag-examples).
- **Settings tabs.** The **Pickups** tab is now **Items**, since it also holds the Medicae Stations, Power Sockets, Heretical Idols, barrels and deployed crates, and the hazard options have a **Hazards** tab of their own right after it. In **Expeditions**, **Expedition hazards & tools** is now **Expedition tools**, since everything in it is yours to pick up and use. **Nearby Highlights** moved from **Layout** to **General**, right after **Limits & filtering**. Every setting keeps its value. See [Settings menu](#settings-menu).
- **Labels.** More option names and tooltips use the game's own terms, in 10 languages: for example Havoc, which nine languages had left in English, and the Mortis Trials, the Cyber Mastiff and the Arbitrator where they differed. Polish texts also get their missing diacritics.
- **Credits.** The [Credits](#credits) now name **Ducky**, the author of Respawn Rewind, whose explanation of the game's respawn rules led to the **Respawn** integration, and **SpartanSith118**, who asked for the Pox Gas indicator and gas zones.
- **Regression specs.** Eight new specs, for Pox Gas, the liquid area capture, hazard patches, hazard zones, electrified floors, who tagged a unit, the Defend the Faithful shrines and the improved crates, and checks for the Poxwalker Spewer, every class icon, Rodin Karnak's emblem, its two colors and its setting, the renamed companion order outline, the Expedition data Darktide 1.14 moved and the icon materials it removed. See [Testing](#testing).

## Feature Overview

- Tracks nearby pickups, materials, mission items, deployables, environment interactables, live-event pickups and objectives, expedition POIs, teammates, player companions, player smart tags, tagged targets, supported ability-outlined enemies, and high-priority enemies on a single camera-oriented radar or the temporary centered overview.
- Supports **Square**, **Circle**, and **Auspex** radar styles. All three use the configurable **outline**. Square and Circle also use the **guide** options, including the Auspex background guide, while **Auspex** adds its dedicated scanner frame treatment.
- Optionally draws the mission's walkable **map geometry** beneath all markers, sourced from a built-in **live scan** of the navigation mesh or from the **Strikemap** mod's pre-baked floor plans, with configurable floor-band colors and floor range windows.
- In **Pox Gas** missions, shows a **hazard indicator** beside the radar that works like a traffic light: white outside every gas zone, yellow inside a zone whose gas is off, yellow and red in turns, ever faster, while its gas builds up, and green inside harmful gas. Also draws the **gas zones** on the radar's floor, faint while their gas builds up and in full once it hurts. See [Pox Gas](#pox-gas).
- Draws the game's short-lived **hazard patches** on the radar's floor where they hurt or slow you, in three families with a toggle each: **fire** (Scab Bomber grenades, fire barrels, Scab Flamers and Plague Ogryns with the Blight Mark Combustion in orange, Dreg Tox Flamers in bright green), **gas** (Dreg Tox Bomber grenades, the Karnak Twins, Rotten Armour, Plague Ogryns with the Blight Mark Fuming) and **slime** (the Beast of Nurgle, The Blight Spreads, Corruptors, Hab Dreyko's own slime, and the vomit of Poxwalker Spewers, which slows). Every color has its own picker. See [Hazard patches](#hazard-patches).
- Draws the **electrified floors** of Expeditions, which hurt whoever stands on them, in a blue-violet while their current runs: faint for the second a floor charges, gone once a switch or its own timer cuts the power. See [Electrified floors](#electrified-floors).
- Draws five **hazard zones** as circles on the radar's floor, cut at the radar's edge instead of vanishing there: the **Karnak Twins' mines** (the blast reach filled, faint until armed, an outline and an icon that flash once set off), the strikes of the Expedition's **Voltaic Storm** (a disc that fills as the bolt nears), the Expedition's **Dust Vortex** (grab, pull and slow zones as it moves), the blast reach of **explosive and fire barrels**, drawn while the barrel's marker is on the radar and flashing with it while the barrel is triggered, and the dance of **Rodin Karnak**, the boss of Spillway (everything but the safe ring filled, the middle in full and the rest faint until the floor burns, the safe ring outlined and flashing until then). See [Hazard zones](#hazard-zones).
- The gas zones, the hazard patches, the electrified floors and the hazard zones work with every map geometry source and without one. Their settings share the **Hazards** tab.
- Lets you tune **radar size**, normal radar **range**, centered overview **zoom range**, **Radar Colors**, **maximum marker count**, **nearby highlight range**, supported vertical arrow and hiding behavior, and the dedicated nearby-highlight presentation settings.
- Supports per-category **Icon size (%)** sliders across item, player, player companion, enemy, event, and debug marker groups, plus dedicated enemy sub-category scaling.
- Supports separate display, range, and vertical arrow controls for **bosses**, **enemy groups**, **teammates**, **player companions**, **player smart tags**, **tagged-only enemy and item filtering**, supported **ability outlines**, and the local **player center dot**, including **Infinite** marker range modes for bosses, teammates and player companions.
- Includes mission-ready keybinds for **toggle radar on or off**, **toggle overview mode**, temporary radar zoom, and radar movement, plus per-mode enable toggles for **Regular Missions**, **Havoc**, **Mortis Trials**, and **Expeditions**.
- Supports anchor-based **radar positioning** with offsets, movement keybinds, configurable movement step size, and an optional unrestricted positioning fallback for ultrawide or advanced layouts.
- Supports **Artwork**, **Icon**, and **Off** display modes for the supported artwork-based pickup families, with automatic migration from older boolean settings.
- Adds optional nearby highlights for supported non-enemy marker groups, drawn per group as screen-space **Highlight markers** (brackets) or as **Outlines** on the items themselves, with configurable thickness, per-marker highlight colors, optional distance labels on the screen highlight, the radar marker, or both, and an option to show them only while the target is in view.
- Adds optional remaining-charge annotations for Medicae Stations and deployed Ammo Crates, plus scaled effect-radius rings for deployed Medical Crates and the Hive Scum's Stimm Supply.
- Marks the Ammo Crates and Medical Crates that the Veteran talent **Field Improvisation** improves with the game's Consecrate upgrade icon, optionally in a color of their own. See [Improved Ammo Crates and Medical Crates](#improved-ammo-crates-and-medical-crates).
- Adds dedicated **Martyr's Skull riddle interactable** markers for supported mission-specific keys, levers, switches, buttons, and related puzzle controls. Markers clear automatically when individual steps are used or the riddle is completed.
- Adds **Mission Objective Interactable** markers for the world interactions that drive mission progression, split into **Scanner targets**, **Hacking terminals**, **Servo skull objectives**, **Daemonic growth**, **Targets to destroy**, and **Other objective interactions**, each with its own **Icon only**, **Icon + Distance m**, and **Off** display mode and icon. Markers come from the game's own objective systems rather than from what the HUD happens to be drawing, so a step appears as soon as it becomes relevant instead of only once you are close enough for the interaction prompt, and clears again the moment it is completed.
- Adds optional **Respawn** markers for the active respawn beacon, the run-back threshold and Respawn Rewind's practice layout. They are mirrored from the [Respawn Rewind](#respawn-rewind) mod when it is installed, and nothing is drawn without it.
- Adds optional **Safe route** markers for the road a mission keeps at each branching path and **Wrong way** markers for the roads it does not. They are mirrored from the [SafeRoute](#saferoute) mod when it is installed, and nothing is drawn without it.
- Adds dedicated **Expedition POI** support for numbered **Sites of Interest**, **Deadsider Sanctuaries**, **Data Harvesters**, **Main Objective**, **Valkyrie Extraction Zone**, and **Valkyrie Arrival Zone**, with per-category **Icon only**, **Icon + Distance m**, and **Off** display modes. Player-marked navigation POIs show an evenly divided ring containing the slot colors of up to four marking players.
- Supports tech-remnant loot modes for **Default**, **Scale by value**, and **Merge nearby piles**, plus optional cluster value text and radius tuning.
- Includes optional distance text for bosses, player tags, nearby marker highlights, and expedition POIs, per-enemy-category vertical arrow toggles, **Infinite** boss, teammate and companion range modes, **debug logs**, and an **unknown pickups** toggle for discovery and troubleshooting.
- Fades markers on other floors with their height difference from you, the same above and below, so markers at your height stand out. One shared curve sits under **General → Limits & filtering → Elevation fading**, and each marker category has its own **Fade … by height** toggle in its section, all on by default. See [Elevation fading](#elevation-fading).
- Keeps working while you are dead or captured and spectate a teammate, showing the radar from that teammate's point of view with your own settings. See [While spectating](#while-spectating).

## Settings menu

Radar's settings menu uses the native mod options of [DMF](https://www.nexusmods.com/warhammer40kdarktide/mods/8), so no other settings extension is needed:

- The options are split into eleven tabs: **General**, **Layout**, **Items**, **Hazards**, **Objectives**, **Expeditions**, **Enemies**, **Players**, **Respawn (requires Respawn Rewind)**, **Safe route (requires SafeRoute)**, and **Debug**.
- Every configurable color is a single ARGB color picker.
- Settings that only affect one marker, such as its colors, are shown under that marker and hidden while it is **Off**. They reappear as soon as the marker is switched back on, without reopening the menu. In **Artwork** mode, a marker's icon color is hidden because artwork is never tinted.
- Sliders accept typed values and keep their step sizes. Dropdown options show their marker icons in the configured colors. Markers drawn as a Darktide glyph, such as Diamantine, Plasteel and the respawn markers, show that glyph in the marker color in the option label.

[Alf's Mod Settings Extensions](https://www.nexusmods.com/warhammer40kdarktide/mods/864) is not required. Radar works the same with or without it installed. How the menu is built and how older settings are migrated is covered in [Settings and Migration](#settings-and-migration).

## In-Game Radar Examples

The screenshots below show the live radar styles in gameplay. Together they illustrate the camera-oriented layout, mixed pickup categories, teammate markers, expedition POIs, smart tag support, priority targets, and the optional centered overview mode.

### Circle Radar

<p>
  <img src="doc/img/circle_radar_1.png" width="31%" alt="Circle radar example 1" />
  <img src="doc/img/circle_radar_2.png" width="31%" alt="Circle radar example 2" />
  <img src="doc/img/circle_radar_3.png" width="31%" alt="Circle radar example 3" />
</p>

### Square Radar

<p>
  <img src="doc/img/square_radar_1.png" width="31%" alt="Square radar example 1" />
  <img src="doc/img/square_radar_2.png" width="31%" alt="Square radar example 2" />
  <img src="doc/img/square_radar_3.png" width="31%" alt="Square radar example 3" />
</p>

### Auspex Radar

The **Auspex** style provides a more diegetic scanner look. It supports the same gameplay marker data as the other radar styles, plus an optional animated sweep that can be disabled independently. In 2.2.0, the Auspex scanner background can also be selected as a guide option for Square and Circle radar styles.

<p>
  <img src="doc/img/auspex_radar_solid.gif" width="24%" alt="Auspex radar solid variant" />
  <img src="doc/img/auspex_radar_dotted.gif" width="24%" alt="Auspex radar dotted variant" />
  <img src="doc/img/auspex_radar_off.gif" width="24%" alt="Auspex radar outline off variant" />
  <img src="doc/img/auspex_radar_no_sweep.gif" width="24%" alt="Auspex radar with sweep disabled" />
</p>

### Centered overview mode

The keybind-based **centered overview mode** temporarily expands the radar into a larger centered tactical view. It uses its own zoom range from **25 m** to **500 m**, can show scale legends beside the radar, and has a separate marker cap so dense overview scans can be tuned independently from the normal radar.

### Nearby highlight example

Nearby highlights mark supported non-enemy items in the world once you are close enough for them to matter. Each item group has its own **Highlight nearby …** dropdown:

- **Outlines**, the default, outlines the item itself in its highlight color with the game's own outline effect, the one it uses for tagged enemies. A target that cannot carry an outline keeps a bracket instead, such as a Martyr's Skull riddle position without a unit or an objective zone without a visible model, and an item you carry is not outlined. Every eye of a daemonic growth tentacle is outlined, and a target to destroy outlines the object you actually destroy, such as Rolling Steel's cogitators. See [Highlight outlines](#highlight-outlines).
- **Highlight markers** draws small screen-space brackets around the item. Objective brackets frame the middle of the device, and hazard barrel brackets sit on the barrel body even when the barrel hangs from a ceiling mount. See [Screen highlight anchoring](#screen-highlight-anchoring).
- **Off** draws no highlight for that group.

Both styles use a per-marker highlight color, set with an ARGB color picker next to the marker color; outlines use its RGB channels only. Brackets can be made thicker and can show the item's distance above them, and the radar markers of a group can show their distance as well. With **Only highlight visible targets** on, brackets and outlines are hidden while level geometry blocks the view of their target, instead of being dimmed; an item a player has tagged is still highlighted through walls while **Tagged items only** is on.

<p>
  <img src="doc/img/Radar_Outline_example_1.jpg" width="49%" alt="Outlines on a crate in an Expedition" />
  <img src="doc/img/Radar_Outline_example_2.jpg" width="49%" alt="Outlines on a crate and on a hanging and a standing explosive barrel" />
</p>

<p>
  <img src="doc/img/highlight_example.png" width="70%" alt="Highlight markers drawn as screen-space brackets" />
</p>

If you also run [GoodOldOutlines](https://www.nexusmods.com/warhammer40kdarktide/mods/1455) with its **Highlight tagged items** option, it draws its own outline, in its own color (teal by default), on every item a player tags. That outline is not Radar's: it appears on items Radar does not outline, and it shows for a moment before Radar's outline of a newly tagged item takes over.

### Resource charges and deployed medical radius

Medicae Stations and deployed Ammo Crates can show their remaining team-resource charges as a small number near the top-right of the marker. If **Show distance on radar markers** is also enabled for that marker group, distance text stays below the icon.

<p>
  <img src="doc/img/medicae_station_charges.png" width="80" alt="Medicae Station marker with remaining charges" />
  <img src="doc/img/medicae_station_unpowered.png" width="80" alt="Unpowered Medicae Station marker" />
  <img src="doc/img/pickup_ammo_cache_deployable_charges.png" width="80" alt="Deployed Ammo Crate marker with remaining charges" />
  <img src="doc/img/pickup_medkit_radius.png" width="80" alt="Deployed Medical Crate marker with healing-radius ring" />
</p>

Deployed Medical Crates add a circular healing-radius indicator behind the marker. The ring scales with the current radar range so the radar area reflects the in-game healing radius, and it is hidden when the full ring would extend outside the radar bounds. The Hive Scum's Stimm Supply has its own purple marker and draws its 4 m effect radius the same way.

### Improved Ammo Crates and Medical Crates

The Veteran talent **Field Improvisation** improves the team's Ammo Crates and Medical Crates: a deployed Ammo Crate also refills grenades, and a deployed Medical Crate heals twice as fast, cleanses corruption and restores toughness. The game checks every player on your side, bots included, not only the Veteran who has the talent, and coherency plays no part. Radar marks an improved crate with the game's Consecrate upgrade icon left of its marker, vertically centered, in the marker's color, and fades it with the marker. By default the marker also takes a paler improved color, as in the pictures below. The marker itself stays where it was. The icon keeps the same distance from the art of a deployed crate as from a pickup's, although the deployed crates' art sits inside wider margins of its box.

<p>
  <img src="doc/img/pocketable_ammo_crate_improved.png" width="80" alt="Improved collectible Ammo Crate marker with the upgrade icon" />
  <img src="doc/img/pocketable_medical_crate_improved.png" width="80" alt="Improved collectible Medical Crate marker with the upgrade icon" />
  <img src="doc/img/pickup_ammo_cache_deployable_improved.png" width="80" alt="Improved deployed Ammo Crate marker with the upgrade icon and its charges" />
  <img src="doc/img/pickup_medkit_improved.png" width="80" alt="Improved deployed Medical Crate marker with the upgrade icon" />
</p>

- **Collectible crates** lying in the level are marked while deploying one now would give an improved crate, that is while someone on your side has the talent. A crate is not upgraded for good when you pick it up.
- **Deployed Ammo Crates** follow the team's state live, like the game, which checks it on every use. Their remaining charges stay at the top right. A live event that improves Ammo Crates alone marks Ammo Crates and never Medical Crates.
- **Deployed Medical Crates** keep the state they were placed with for their whole life, so a crate placed improved stays marked when the Veteran leaves or dies, and one placed before a Veteran joined stays plain. The upgrade icon sits left of the marker like on the other crates, and the healing ring keeps showing exactly where the crate heals.

Only the machine that runs a crate's heal knows whether a deployed Medical Crate is improved. In solo play, in the Psykhanium and when you host, Radar reads the game's own state. On official servers the game does not tell your client, so there **Estimate deployed Medical Crates** (on by default) marks a crate from the team's state instead: Radar takes the team's state at the moment the crate appears while your radar is running. Crates already placed when you joined or reloaded the mod stay unmarked.

Another player's Medical Crate improvement is not sent to your client either. Radar counts another player for Medical Crates when the Ammo Crate improvement the game does send comes with **Field Improvisation** among that player's talents. The look is set by **Improved crates** in [Deployed Items Controls](#deployed-items-controls). Nearby highlights and outlines keep the color of the crate's own item, and the Hive Scum's Stimm Supply is never marked.

### Facing direction

A small arrow beside a teammate, Cyber Mastiff or enemy marker points the way the target faces: where a teammate is looking (their view, not their walking direction), or the way a mastiff or an enemy is turned. It turns with your view exactly like the markers do and follows a target turning on the spot at the **Marker update rate**. The marker itself, its icon, dot or state icon, stays upright and keeps its display style; the arrow is a separate option and works with **Icon only** and **Marked icon** alike. It is the game's own world-marker direction arrow, in the marker's bracket color.

<p>
  <img src="doc/img/radar_facing_teammates.gif" width="320" alt="Three teammates following the player, each arrow turning with where that teammate looks" />
  <img src="doc/img/radar_facing_camera_turn.gif" width="320" alt="Boss and enemy arrows turning with the camera" />
</p>

Left: teammates following you, each arrow turning with where that teammate looks. Right: bosses and enemies while you turn, each arrow still pointing the way its enemy faces.

The arrow sits just beyond everything its marker draws in that direction: the brackets, the teammate coherency frame, whose side bars it swings round at 3 and 9 o'clock, the vertical arrow, and texts such as the boss distance. Only what lies in its path counts, so a text below the marker moves it only when it points down. A teammate who is dead, needs rescue or is captured shows no arrow, and neither does a target whose direction cannot be read.

<p>
  <img src="doc/img/player_teammate_facing_sample.png" width="80" alt="Teammate icon with its look direction arrow" />
  <img src="doc/img/player_teammate_coherency_facing_sample.png" width="80" alt="Teammate in its coherency frame with its look direction arrow" />
  <img src="doc/img/player_companion_cyber_mastiff_facing.png" width="80" alt="Cyber Mastiff in its coherency frame with its facing arrow" />
  <img src="doc/img/enemy_facing_sample.png" width="80" alt="Enemy marker with its facing arrow" />
  <img src="doc/img/enemy_monstrosity_facing.png" width="80" alt="Monstrosity with brackets and distance text, its facing arrow below the text" />
</p>

From left to right: a teammate with **Teammate coherency** off, a teammate in its coherency frame, a Cyber Mastiff in its coherency frame, an enemy, and a monstrosity whose arrow clears its brackets and distance text.

**Teammate look direction** and **Cyber Mastiff facing direction** are on by default. Enemies have one option per category, off by default; see [Enemy facing direction controls](#enemy-facing-direction-controls). While a Cyber Mastiff pins an enemy, neither of them shows an arrow.

### Enemy threat awareness

Each enemy category but Misc can show which of its enemies are after you. The enemy's marker sits on a backplate inside a frame, the game's own pickup marker frame and backplate, sized to the marker's brackets: the frame wraps the marker just inside them and the backplate fills the frame. An enemy with a background of its own, every enemy but the bosses and hordes, trades its background disc for the backplate in its own background color, red by default. Bosses and horde enemies have no background and sit on the **Backplate color**. The frame takes the **Targeting frame color** while the enemy targets you, and the **Neutral frame color** while it targets a teammate, nobody, or a target Radar cannot read. When an enemy starts targeting you, its marker flashes once with the game's critical tag, growing outward and fading within 0.8 seconds. The options are off by default; see [Enemy threat awareness controls](#enemy-threat-awareness-controls).

<p>
  <img src="doc/img/radar_threat_awareness.gif" width="320" alt="Enemies in cream neutral frames and red targeting frames, some flashing as they turn to the player" />
</p>

A fight alongside bots, with the default colors: cream frames on the enemies after a teammate or nobody, red frames on the ones after you, and a red glow on each enemy that has just turned to you.

| The enemy | Backplate | Frame | Flash |
| --- | --- | --- | --- |
| Its category's option is off | None, the marker looks as before | None | None |
| Targets you | Shown | **Targeting frame color** | Once, when it starts |
| Targets a teammate | Shown | **Neutral frame color** | None |
| Targets nobody | Shown | **Neutral frame color** | None |
| Its target cannot be read | Shown | **Neutral frame color** | None |
| Stops targeting you | Shown | Back to the **Neutral frame color** | None |
| Targets you again later | Shown | **Targeting frame color** | Once more |
| Is pinned by a Cyber Mastiff | None, the marker looks as with the option off | None | None |

<p>
  <img src="doc/img/enemy_threat_neutral_sample.png" width="80" alt="Enemy on its backplate inside the neutral frame" />
  <img src="doc/img/enemy_threat_targeting_sample.png" width="80" alt="The same enemy inside the targeting frame" />
  <img src="doc/img/enemy_threat_acquired.gif" width="80" alt="The same enemy's frame turning red as a red glow grows outward and fades" />
</p>

From left to right: an enemy that is not targeting you, the same enemy once it targets you, and the flash as it turns to you.

**What "targets you" means.** Radar reads the target each enemy is after as the game's server sends it to every player, so it works the same as a client in an online mission as in a solo or hosted one. It never guesses from distance, facing, line of sight or alertness. While you are dead or captured and spectate a teammate, "you" is that teammate, as everywhere on the radar (see [While spectating](#while-spectating)). The server picks an enemy's target again about once a second, and Radar reads the drawn enemies again every 0.15 seconds.

The flash only marks a change from another target, or none, to you. An enemy first seen while it already targets you shows the targeting frame without a flash, and so does one back on the radar after a while or one whose target could not be read just before. Switching to another spectated teammate never flashes.

Some enemies' targets are worth knowing:
- Daemonhosts and Houndmasters target nobody while passive, so their frame stays neutral until they wake.
- Hordes spawn with a target, and Plague Ogryns, Poxbursters, Trappers, Mutants and Scab Bombers keep one at any distance, so they can show the targeting frame while still far away.
- Ritualists, so far the only Misc enemies, target their ritual and never a player, so Misc has no threat awareness option.
- A Pox Hound's pounce, a Trapper's net or a Mutant's charge can catch a different player than the one it targets; the frame shows the target.

The backplate, frame and flash sit below every marker's icon, so the backplate of an elite or boss never hides a teammate's or another enemy's icon; an enemy's own background, drawn as its backplate, sits there too. Everything else about the marker stays as it is: its icon and background colors, display style and brackets, vertical arrow, facing arrow, size and texts. The emblems of the Daemonhost, Captain, Karnak Twins and Rodin Karnak fill their whole marker, so inside the frame they are drawn a quarter smaller to clear it, as the Monstrosities' skull does, while the frame, brackets and distance text stay where they are. An enemy pinned by a Cyber Mastiff shows no backplate, frame or flash, as with the option off: its fill is hidden for the mastiff drawn over it, and the mastiff's own coherency frame crosses nothing. Its threat look comes back once the mastiff lets go.

### Vertical item and enemy arrows

Vertical arrows add a small **up** or **down** overlay to supported markers when the target is on a different level but still close enough horizontally to matter. Item markers can use this behavior globally, and enemy markers can now use it per enemy category: **Boss**, **Horde**, **Common**, **Shooter**, **Elite**, **Specialist**, and **Misc**.

The arrow range and vertical hiding threshold remain global, so enemy arrows reuse the same distance behavior as supported item arrows without adding separate per-category hiding rules.

<p>
  <img src="doc/img/material_expeditions_loot.png" width="50" alt="Same-level item marker example" />
  <img src="doc/img/material_expeditions_loot_up.png" width="50" alt="Item marker with up arrow example" />
  <img src="doc/img/material_expeditions_loot_down.png" width="50" alt="Item marker with down arrow example" />
</p>

### Elevation fading

Markers on another floor fade with their height difference from you, so the markers at your height stand out. The height difference is measured between the target's position and your own position, the one the radar is centered on, not your camera, and it counts the same above and below you. A marker keeps its configured opacity up to **Elevation fade start**, fades in a straight line to **Minimum elevation opacity** at **Elevation fade end**, and stays there beyond:

| Height difference | Opacity kept (defaults) |
| --- | --- |
| 0 to 2 m | 100 % |
| 5 m | 67.5 % |
| 8 m and more | 35 % |

<p>
  <img src="doc/img/radar_elevation_fade_off.png" width="49%" alt="Radar with elevation fading off: markers on the ring structure above the player as bright as those on the player's floor" />
  <img src="doc/img/radar_elevation_fade_on.png" width="49%" alt="The same view with the default elevation fading: markers on the ring structure above the player dimmed" />
</p>

Left: **Minimum elevation opacity** at 100 %, so nothing fades. Right: the same spot with the defaults. The enemies and items on the ring structure above you dim, while the ones on your floor and your teammates stay as they were.

The opacity kept multiplies each color's own opacity, so a color you made partly transparent keeps its proportions and a fully transparent layer stays invisible. Everything that belongs to the marker fades together: its icon, artwork or glyph, backplate and overlays, the teammate coherency backplate, frame and flash, the healing radius ring, the Expedition player-marked ring, the brackets, the facing arrow, the vertical arrow, and its value and distance texts. Ability outline colors keep their precedence and fade the same way. Nearby highlights and outlines in the world, the map geometry, the radar frame and guides, and your own center dot keep their own presentation.

Fading only changes how opaque a marker is. Whether a marker is drawn at all is still decided by its own settings, the radar range, the tag filters, the marker limit and **Hide vertical markers above/below (m)**, including their exemptions: a marker that is hidden stays hidden, and a marker exempt from hiding, such as a mission objective, a respawn marker or a target with **Infinite** range, still fades when its category does. Switching a category's fading off does not switch its height hiding off. Every category fades whether or not it shows vertical arrows, on the normal radar and in the centered overview, on every radar style, and also when it is pinned to the radar's edge. A target whose height cannot be read keeps its configured opacity.

The fade follows your height and the target's at the **Marker update rate**. The mission servo skull hovers above the floor and bobs as it flies, so with the defaults it can look slightly faded even while you follow it on the same floor; switch off **Fade objective interactables by height** under **Mission Objective Interactables** if you want it at full opacity.

## Map geometry

Since 2.6.0, Radar can draw the mission's walkable floor plan as the bottom layer of the radar, above the radar background but beneath the outline, guides, Auspex effects, and every marker. The geometry uses the same position, rotation, range, and zoom as the markers, works with the **Square**, **Circle**, and **Auspex** styles, and also renders in the centered overview mode.

The screenshots below show the centered overview with map geometry in a multi-storey interior and over an open Expedition scavenge zone, where the floor bands separate the canyon levels:

<p>
  <img src="doc/img/Radar_map_example_2.jpg" width="49%" alt="Centered overview mode drawing map geometry in a multi-storey interior" />
  <img src="doc/img/Radar_map_example_4.png" width="49%" alt="Centered overview mode drawing map geometry with floor bands over an Expedition scavenge zone" />
</p>

The **Map geometry source** dropdown in the **Map Geometry** settings group selects how the floor plan is produced. Exactly one source is drawn at a time:

| Source | Behavior |
| --- | --- |
| **Off** | Default. No geometry layer; the radar renders exactly as in earlier versions. |
| **Live scan (built-in)** | Reads the mission's navigation mesh directly. Works in every game mode, including Expeditions, where it follows each section's new navmesh, and needs no other mods. |
| **Strikemap floor plan** | Draws the pre-baked floor plan from the [Strikemap](https://www.nexusmods.com/warhammer40kdarktide/mods/1022) mod through its public compatibility API. Requires Strikemap to be installed and active. |
| **Auto** | Prefers the Strikemap floor plan and falls back to the live scan whenever no Strikemap geometry is available. |

The built-in **Live scan** source, its navmesh reader, and the geometry renderer were contributed by **dreams**.

### Floor bands

The floor plan is shaded in three height bands relative to your current position, so overlapping levels stay readable:

- **Current floor** (within about 2.5 m of your height) renders brightest, in sage green by default.
- **Floors above** render as a faint cool-blue veil drawn on top, so upper walkways read as "over you" without hiding your own floor.
- **Floors below** render dimmer in a warm umber beneath your floor.

Each band has its own ARGB color picker under **Map Geometry**, shown while a geometry source is selected; its **A** channel is that band's opacity, and **0** hides the band entirely. On the normal radar, **Floors Above Range** and **Floors Below Range** (in meters) limit how far up and down geometry is shown. The defaults, **7 m** above and **7 m** below, are tuned for stacked interiors; on open terrain with large height differences, such as Expedition canyons, raise them (for example **15 m**) to keep ramps and upper areas visible. Centered overview mode ignores both sliders and always uses **30 m** above and below.

With the **Strikemap floor plan**, "your height" is the walkable floor under you rather than your raw height, the same reference Strikemap's own minimap uses. Where decks stack, it is the one under your feet, so an overhang you jump under does not take over. Standing at the edge of a pit, it stays your floor until you actually drop in. The reference eases over about a quarter of a second, so jumping, climbing stairs or a small height offset between you and the floor plan does not re-band whole walkways at once. It switches immediately when the mission, the Expedition section or the spectated teammate changes. The live scan still measures from your own height.

On Strikemap's mission maps, **your floor is the whole connected floor you stand on** rather than a 2.5 m band. Radar joins the floor plan's pieces wherever they meet with a small step, so a walkway lights up with its ramps and stairs even where they climb past the band or beyond the floor ranges, while a deck stacked above or below stays a floor of its own. Every other floor in range is shown as a floor above or below by its height. Radar works this out in about a second after the floor plan arrives; until then, and on Expedition maps, the bands apply.

On the compact radar, the floor plan stays beneath the regular marker presentation, so pickups, tagged targets, teammates, and distance text render unchanged on top of the geometry:

<p>
  <img src="doc/img/Radar_map_example_1.png" width="240" alt="Compact radar drawing floor-plan geometry beneath markers and distance text" />
  <img src="doc/img/Radar_map_example_3.png" width="240" alt="Compact radar drawing current-floor geometry beneath tagged enemy and pickup markers" />
</p>

### What the live scan covers

The live scan draws the mission's navigation mesh: where the game's AI can walk, not every surface you can see. Its floors stop about 0.4 m short of walls and obstacles, and barrels, crates, tables, shelves and other props leave holes in it. A pickup lying on a barrel or a shelf therefore sits in such a hole, a little past the edge of the drawn floor, even while you can pick it up.

Markers always keep their real positions; Radar never moves them onto the floor. Their icons keep the same size at every zoom while the floor scales, so the same gap looks larger when you zoom in: from 25 m to 10 m it becomes two and a half times as wide on screen. An icon that overlapped the floor's edge zoomed out can sit clearly inside the hole zoomed in.

**Checking a marker against the floor.** With **Debug logs** on in the Debug tab, a Live scan radar writes `[Radar] live floor probe` lines to the DMF log when its range, size or style changes, and once more when the change has held for half a second. A header line gives the range, pixels per metre, the Radar player's position and facing, and the floor triangles selected for the draw. Then one `[Radar] live floor probe target` line follows per target within 4 m, every other kind before enemies, at most 6:
- `marker`, `floor` and `delta`: where the marker and the floor projections put the target, in UI pixels, and how far apart they are. `delta` stays 0 unless the two disagree.
- `under=inside` or `under=outside`: whether a floor triangle lies under the target at its own height, from 3 m below to 0.5 m above it. Outside, `dist_m` is the distance to the nearest floor at that height; for a pickup on a prop, that is the prop's size plus the clearance.
- `selected`, `window`, `shape`, `band` and `drawn`: what the draw did with that triangle. A triangle under a target that is not `drawn` would be a Radar defect.
- `root` and `node`: for live units, how far the unit's origin and its `ui_interaction_marker` node lie from the position Radar tracks.

### Pox Gas

In a mission with the **Pox Gas** condition, alone or combined with another one, Radar reads the mission gas the game cycles through the level and shows it in two ways. Each has its own setting in the **Hazards** tab, on by default, and neither needs a map geometry source.

<p>
  <img src="doc/img/radar_pox_gas.gif" width="320" alt="A square radar with map geometry inside a Pox Gas zone that shows faint while its gas warns and, on your floor, turns full green once it hurts, while the indicator at the lower right goes from yellow to red and yellow, ever faster, with a short white blink, then green, and white once you are out of the gas" />
</p>

Walking through a gas zone while its gas builds up, on a square radar with **Live scan** map geometry, an opaque background and the default Pox Gas colors. In the zone with its gas off, the indicator at the radar's lower right is yellow. Once the gas warns, the zone shows faint and the indicator changes between red and yellow, once a second at first and ever faster. As you drop to the zone's lower layer, Radar's check finds you outside the gas for half a second and the indicator turns white. Once the gas hurts, the indicator turns green and the zone on your floor full green, while its part on the floor above stays faint, as other floors do. The indicator turns white again once you are out of the gas.

**The hazard indicator** (**Pox Gas indicator**) is an icon just outside the radar's border: the coral of the Pox Gas condition in the frame the game draws around its objective markers. It is shown for the whole mission, also while no gas is near, and tells like a traffic light where you stand:

| State | You are | Indicator |
| --- | --- | --- |
| Safe | Outside every gas zone | An off-white frame and coral on a dark plate. |
| Potential danger | Inside a gas zone whose gas is off | A dark coral on a yellow plate. |
| Imminent danger | Inside a zone whose gas warns, the low gas the game shows for 8.5 seconds before the gas hurts | The plate changes between red and yellow, once a second when the warning starts and ever faster, up to three times a second, as the gas comes closer. |
| Active danger | Inside gas that hurts | A dark coral on a plate in the green of the gas zones. |

Outside a zone the plate is dark and inside one it is filled, so safe and unsafe read apart without color. Each state has its own color picker under the option.

<p>
  <img src="doc/img/pox_gas_indicator_safe.png" width="80" alt="The indicator outside the gas: an off-white frame and coral on a dark plate" />
  <img src="doc/img/pox_gas_indicator_potential.png" width="80" alt="The indicator inside a zone whose gas is off: a dark coral on a yellow plate" />
  <img src="doc/img/pox_gas_indicator_imminent.png" width="80" alt="The indicator inside a zone whose gas warns, on its red turn" />
  <img src="doc/img/pox_gas_indicator_active.png" width="80" alt="The indicator inside gas that hurts: a dark coral on a green plate" />
  <img src="doc/img/pox_gas_indicator_warning.gif" width="80" alt="The indicator changing between red and yellow ever faster until the gas starts and it turns green" />
</p>

From left to right: safe, potential danger, imminent danger, active danger, and the last seconds of a warning while you stand in its zone.

- **Where it sits.** **Indicator position (degrees)**, from 0 to 359 with 135 as the default, places it around the radar, clockwise from the top center: 0 is the top, 90 the right, 180 the bottom and 270 the left, so by default it sits at the lower right. Around a **Circle** radar it moves on a circle. Around a **Square** or **Auspex** radar it follows the radar's box and nestles against a corner as the diamond it is. It is a fifth of the radar size wide, within 36 to 56 pixels, and moves with the radar's size and position.
- **Legends and screen edges.** The centered overview's two scale legends and the zoom indicator are drawn beside the radar. Where one of them is in the indicator's way, the indicator moves outward along its angle until it is clear of it, and back when the legend goes. Where its place does not fit on the screen, as with the radar in a corner, it takes the nearest angle that fits, clockwise first, and where none does it is moved onto the screen.
- **What it reads.** About four times a second Radar asks the engine the game's own question, whether a point 0.1 m above your feet lies in a cloud's gas volume, for the clouds whose bounds you stand in, and reads from each cloud whether its gas is off, warns or hurts. Where clouds overlap, the most dangerous one counts. While you spectate, it follows the teammate you watch.
- **How fast it blinks.** The blinking follows the time the warning has left. Where your own game runs the mission, as the host of a private game does, Radar reads the game's timer. On a mission server that timer is not sent to you, so Radar counts the game's 8.5 seconds from the moment it first sees the low gas, which is right to a quarter of a second. A warning that was already running when you joined is not sent to you at all: the indicator stays yellow until the gas starts and then turns green.
- **A map without gas clouds.** The condition can run on a map that holds no gas cloud, as seen in private games. The indicator then stays white for the whole mission.

**The gas zones** (**Pox Gas zones**) are drawn on the radar's floor as blocks of 1 m, in a translucent green with its own color picker: faint, at two fifths of that opacity, while a zone's gas warns, in full once it hurts, and gone when the game switches the gas off. They are drawn with every map geometry source, **Off** included, and in the centered overview, above the floor plan and beneath the [hazard patches](#hazard-patches), the radar's outline, guides and every marker.

How to read them:

- **A block is a square meter whose center lies in the gas.** For every cell of a 1 m grid Radar asks the engine whether the cell's center lies in the cloud's gas volume, at the middle of the volume's height. The drawn edge is therefore within about 0.7 m of the real one. For whether you stand in the gas yourself, trust the indicator, which tests your own position.
- **The blocks follow the gas, not the floor.** A zone is the gas volume seen from above. It can reach past walls, over gaps and beyond the level where the volume does. It needs no floor data, which is why it is drawn with every map geometry source and without one.
- **Your floor is drawn in full color, other floors fainter.** As with a hazard patch, a zone within 2.5 m of your height is drawn in its color, farther up or down at two fifths of that opacity, and beyond **Floors Above Range** and **Floors Below Range**, 30 m in the centered overview, not at all. A zone's height is set so that everyone inside a gas volume up to 5 m tall sees its blocks in full color; in a taller volume they turn faint near its top and bottom.
- **Where clouds overlap, the floor is covered once.** The clouds that warn form one zone and the clouds that hurt another, each without darker overlaps. A warning zone and an active zone that overlap are both drawn.
- **No blocks means clear as far as Radar can read it.** It can also mean that gas data is missing. A cloud's blocks take a number of scans to work out. Radar works through all of the mission's clouds ahead of time, and through those that warn or hurt first, so a zone is usually known before its gas starts; right after you join a mission in progress or switch the option on it can show a moment late. A cloud whose gas volume cannot be read is never drawn, and the indicator ignores it.
- **The server alone decides when a cloud turns on and off.** Radar reads the state the game mirrors to every client, about four times a second, so the zones and the indicator follow the game within a quarter of a second.
- **Only the mission's Pox Gas is shown here.** The gas of Tox Bombers and of the Karnak Twins fight is drawn as [hazard patches](#hazard-patches), the gas of Expedition events is not shown, and Radar suggests no routes.

**Checking it against the game.** With **Debug logs** on in the Debug tab, Radar writes `[Radar] pox gas` lines to the DMF log:

- `discovery` and one `cloud` line per gas cloud when a mission is first read: how many fog units and clouds were found and how many can be read, and per cloud its group (`section/id`), position, phase, its volume's size, base and height, and its `BuffVolume` data.
- `phase` whenever a cloud changes between `dormant`, `warning`, `active` and `fading`, with the gameplay time.
- `footprint` when a cloud's blocks are known: its cells, the runs of cells they form, and the samples and scans it took.
- `zone` whenever the warning zone or the active zone is rebuilt: its clouds, runs and rectangles, with the gameplay time.
- `indicator` whenever your state changes: the state, the cloud you stand in, the seconds its warning has left and whether they come from the game's timer (`host`) or from the first sight of the low gas (`sight`).
- `scan failed`, `volume failed`, `footprint failed` or `exposure failed`, once per cause, when the game's data could not be read. A failing cloud is left out of both parts, and a failing scan rests for 5 seconds.

The `[Radar] hazard layer` line of the [hazard patches](#hazard-patches) counts the zone rectangles drawn as `pox_gas`.

### Hazard patches

Burning floor, gas clouds and slime come and go within seconds, often behind you or under a horde. Radar draws them on the radar's floor where the game treats the floor as hazardous, in the color of their family. Each family has its own setting in the **Hazards** tab, on by default, with a color picker for each of its colors:

| Setting | Draws | Lasts |
| --- | --- | --- |
| **Fire patches** (orange) | The fire of a **Scab Bomber**'s grenade, also when a Captain throws it | 8 s |
| | The fire of a **Fire Barrel** | 15 s |
| | The fire a **Scab Flamer** paints with its stream | 11 s |
| | The fire of a Scab Flamer's exploding backpack | 8 s, or 2 s when the backpack bursts after a few hits |
| | The fire a **Plague Ogryn** with the Blight Mark **Combustion** trails behind it | 10 s for each piece of the trail |
| **Fire patches** (bright green) | The fire a **Dreg Tox Flamer** paints with its stream | 11 s |
| | The fire of a Dreg Tox Flamer's exploding backpack | 8 s, or 2 s when the backpack bursts after a few hits |
| **Gas patches** (green) | The gas of a **Dreg Tox Bomber**'s grenade, also when one of the Karnak Twins throws it | 16 s |
| | The gas of the **Karnak Twins**' ambushes and of their arena, with its buildup | Until the game removes it |
| | The gas burst of **Rotten Armour** | 6 s |
| | The gas a **Plague Ogryn** with the Blight Mark **Fuming** trails | 10 s for each piece of the trail |
| **Slime patches** (ochre) | The slime a **Beast of Nurgle** trails and vomits | 20 s |
| | The pool a corrupted enemy leaves under **The Blight Spreads** | 19 s |
| | The spill of a dying **Corruptor** | 8 s |
| | The slime **Hab Dreyko** itself pours out in bursts | 10 s |
| | The vomit of a **Poxwalker Spewer**, which slows you instead of hurting you | 10 s |

The patches are drawn with every map geometry source, **Off** included, and in the centered overview, above the floor plan, the [Pox Gas](#pox-gas) zones and the [electrified floors](#electrified-floors) and beneath the radar's outline, guides and every marker. No marker, warning or route comes with them.

<p>
  <img src="doc/img/radar_hazard_fire.png" width="24%" alt="The burning floor of a Fire Barrel in orange on a square radar" />
  <img src="doc/img/radar_hazard_tox_fire.png" width="24%" alt="Fire a Dreg Tox Flamer painted with its stream, in bright green" />
  <img src="doc/img/radar_hazard_gas.png" width="24%" alt="Two gas clouds of Dreg Tox Bomber grenades in green over the Karnak Twins' arena" />
  <img src="doc/img/radar_hazard_slime.png" width="24%" alt="The slime trail of a Beast of Nurgle in ochre around the boss marker" />
</p>

From left to right, with the default colors: the burning floor of a Fire Barrel, the fire a Dreg Tox Flamer painted with its stream, the gas clouds of two Dreg Tox Bomber grenades, and the slime trail of a Beast of Nurgle.

How to read them:

- **A patch is drawn where it hurts.** The game keeps such a patch as cells on a grid and applies its effect to whoever stands in a filled cell. Radar draws the filled cells, each as the rectangle the game tests, and leaves out the rim of cells that exist but never fill, which does not hurt. A patch shows within a quarter of a second of appearing, grows while it spreads or is painted, loses the cells the game clears from it, as a Sister Novitiate's Sanctification Grenade does to fire, and goes when the game removes it. Radar runs no timer of its own.
- **Your floor is drawn in full color, other floors fainter.** A patch within 2.5 m of your height, the current floor band of the [floor plan](#floor-bands), is drawn in its color. Farther up or down it is drawn at two fifths of that opacity, so a fire on the deck below never reads as fire at your feet. Beyond **Floors Above Range** and **Floors Below Range**, 30 m in the centered overview, it is not drawn. The rule is the same with and without a floor plan, and each part of a patch is judged at its own height, so fire running down stairs changes its look where it leaves your floor. Height is measured from your own height, also with the Strikemap floor plan.
- **A Dreg Tox Flamer's fire is green.** The game burns it green, and Radar draws it in a bright green of its own, brighter than the green of the gas patches and of the Pox Gas zones, so the three read apart where they meet. It follows the **Fire patches** setting and has its own color picker, **Fire patch color (Dreg Tox Flamer)**.
- **The Karnak Twins' buildup is faint.** Before a gas cloud of their arena starts, the game lays a buildup over the same cells that hurts an eighth as often. Radar draws it in the faint look on every floor, and the gas that replaces it in full.
- **Only hostile patches are drawn.** A player's fire or gas grenade and the Expedition's Purgation Snare, Voltaic Snare and Promethium Barrel leave patches of the same kind that do not hurt players, and Radar leaves them out. Radar tells patches apart by the game's own template name and draws only the templates it lists, so a kind of patch the game adds later is not drawn until Radar lists it. Two hostile ones are not listed yet, because no capture has shown them in game: the gas a fleeing Twin leaves, and the tank spills some levels place. Hab Dreyko's own slime is listed because a client capture showed it in game, and the game gives it the same effect as the pools of The Blight Spreads, which hurts. Darktide 1.14.0 added three, listed from the game's source before any capture showed them: the fire and the gas a Plague Ogryn trails with the Blight Mark Combustion or Fuming, marks the game gives bosses in Maelstrom missions and in Havoc, and the vomit of the Poxwalker Spewer, an enemy the source spawns only through a Havoc condition. The vomit does not hurt: it slows you by a fifth and makes your dodges slower while you stand in it.
- **Where two patches overlap, the overlap is darker.** Each patch is drawn on its own. The pools of The Blight Spreads often overlap.
- **A patch Radar cannot read reliably is not drawn.** A client receives each cell's position rounded to about 0.12 m. Radar rebuilds the game's grid from the patch's own position, and a patch with a filled cell that does not land on that grid is left out rather than guessed.

**Checking it against the game.** With **Debug logs** on in the Debug tab, Radar writes `[Radar] hazard patch` lines to the DMF log:

- One line for every rebuild of a patch: its id, template, family, cells, filled cells, rectangles and the gameplay time.
- `gone` when a patch's unit has left the game's liquid area system.
- `refused` with the reason when a patch or a template cannot be drawn: a cell off the grid, a cell without a position, no cell size or no unit position.
- `scan failed`, once per cause, when the game's data could not be read. The scan then rests for 5 seconds.
- `[Radar] hazard layer`, at most every 5 seconds while patches or Pox Gas zones are drawn: the patches, the Pox Gas zone rectangles among those drawn (`pox_gas`), the electrified floor rectangles among them (`electric`), the rectangles drawn in full and faint, the triangles they took and the floor ranges in use.

The [liquid area capture](#liquid-area-capture) writes the cell under your feet and the game's effect on you beside these lines.

### Electrified floors

In some Expedition rooms the floor is electrified: lightning runs over it and hurts whoever stands on it, and the crates on it cannot be looted until a player cuts the power at a switch nearby. Other electrified floors switch on and off on their own. Radar draws such a floor on the radar's floor while its current runs, as blocks of half a metre in a blue-violet like its lightning. **Electrified floors** in the **Hazards** tab switches it, on by default, with its color picker **Electrified floor color**.

<p align="center">
  <img src="doc/img/radar_electric_floor.png" width="300" alt="An electrified floor room of an Expedition in blue-violet around its objective marker, on a square radar with the floor plan" />
</p>

The electrified floor of an Expedition room while its current runs, in the default color, around the room's objective marker.

How to read them:

- **A floor is drawn where the game hurts.** Radar reads the floor's own damage volume, the one the game tests a player's feet against, on a world-aligned grid of half a metre: each cell whose center lies in the volume is drawn, and equal rows join into one rectangle. A floor's footprint is read once, a budget of cells per scan with the live floors first, so a large floor fills in over a few scans the first time it is live.
- **Faint while it charges, gone while its power is off.** A floor warns for a second before its current runs. Radar draws it faint for that second, in full while it is live, and not at all while its power is off, whether a player cut it at the switch or the floor runs on its own timer.
- **Your floor in full, other floors fainter.** The same floor rules as for the [hazard patches](#hazard-patches). The floors are drawn above the [Pox Gas](#pox-gas) zones and beneath the hazard patches, so a fire on a live floor stays readable.
- **As a host and as a client.** The floor runs its state on every machine, and the switch reaches a client as it reaches the host, so a client sees the floor go off with the host's.

**Checking it against the game.** With **Debug logs** on in the Debug tab, Radar writes `[Radar] electric floor` lines to the DMF log: one per floor found, with whether its volume can be read, its bounds and its height; `footprint` with the cells, rectangles and tests it took; `state` whenever a floor changes state, with whether the game's damage volume on it is enabled (`damage=true`, `false`, or `none` without one); and `failed` once per cause. The `[Radar] hazard layer` line counts the floor rectangles drawn as `electric`.

### Hazard zones

Four hazards catch, hurt, throw or slow you inside a circle around a point, and a fifth, the dance of Rodin Karnak in Spillway, burns everywhere but one ring around the middle of his arena. Radar draws each as a zone on the radar's floor: a filled disc where the hazard catches you, outlines for how far it reaches, and its icon in the middle. The mines, the storm, the vortex and the dance each have their own setting in the **Hazards** tab, on by default, with a color picker. A barrel's blast zone belongs to its marker: **Explosive Barrels** and **Fire Barrels** under **Items → Environment** each have a **Blast zone** dropdown, **While triggered** by default and hidden while the marker is **Off**, drawn in that marker's color.

| Setting | Filled zone | Outlines | Icon | Drawn |
| --- | --- | --- | --- | --- |
| **Karnak Twins' mines** (red) | Up to the outline, where the blast hurts in full and where a player sets the mine off: its 2 m trigger radius finds a player's feet up to 1 m farther | 3 m, the reach of its blast | The warning icon | From its landing until it blows. Faint until it is armed, 3 s after landing; its outline and its icon flash once it is set off, over the 1 s fuse |
| **Voltaic Storm** (blue) | 5 m, where the strike hurts: a faint disc, and a full one growing from its middle over the 2.5 s wind-up | | The warning icon | While the game marks the strike on the ground, until the bolt lands |
| **Dust Vortex** (sand) | 3 m, where it grabs you, spins you and throws you away, and a lighter band from there to the 8 m outline, where it pulls you in | 8 m, where it pulls you in, and 14 m, faint, where it slows you | The warning icon | For the vortex's whole life, following it as it walks. Faint while it builds up and while it dies down |
| **Rodin Karnak's rings** (magenta) | Everything but the safe ring, out to the outermost ring at 24.5 m: the middle within 3 m in full, the rest faint until the floor burns and in full while it burns | Both edges of the safe ring, flashing until the floor burns | None, since the boss dances in the middle | From the first wave of a dance you see begin until the dance ends. Each wave of about 8 s makes another ring safe, and the floor burns from about 4.8 s into the wave until its end |
| **Blast zone** of **Explosive Barrels** and **Fire Barrels** (the marker's color) | | 6 m around an explosive barrel, 5 m around a fire barrel | The barrel's own marker | **While triggered**: from the hit until the blast, 3 s or at once on a second hit. **Always**: around every barrel that can still blow. **Off**: never. Drawn only while the barrel's marker is on the radar: never while the marker is **Off** or the barrel is beyond the radar range, except in the centered overview, which keeps barrels at any range, and not while **Hide vertical markers above/below**, the marker limit or **Tagged items only** leave the marker out. The outline flashes with the marker while the fuse runs |

The zones are drawn with every map geometry source, **Off** included, and in the centered overview, above the floor plan, the [Pox Gas](#pox-gas) zones, the [electrified floors](#electrified-floors) and the [hazard patches](#hazard-patches), beneath the radar's outline, guides and every marker. The icons take their zone's color, each with a thin dark outline so it reads on its zone: eight black copies of the icon one pixel off in every direction, one layer below it. They sit just above the radar's outline and beneath every marker. All three share the game's warning icon, 32 px at a radar size of 300, and follow **Scale icons with radar size** like the markers, up to 96 px; no **Icon size (%)** slider applies to them. An icon spans at most three fifths of its zone's width, down to 12 px, so it shrinks as you zoom out and the zone stays visible around it, a strike's fill growing included: at a radar size of 300, a strike's icon keeps its 32 px up to a range of about 27 m and is 17 px at 50 m, and a mine's is 20 px at 25 m. At 12 px it shrinks no further, so zoomed out farther it covers more of its zone, and all of it once the zone is narrower than 12 px: at a radar size of 300, beyond about 71 m for a mine, 118 m for a strike and 189 m for a vortex.

<p>
  <img src="doc/img/radar_hazard_mines.gif" width="19%" alt="Four Karnak Twins' mines in red, faint while they arm, filled once armed, flashing yellow once set off and gone at the blast" />
  <img src="doc/img/radar_hazard_storm.gif" width="19%" alt="Three Voltaic Storm strikes in blue appearing near the player as faint discs, their fills growing from the middle under the warning icon until the first bolt lands" />
  <img src="doc/img/radar_hazard_vortex.gif" width="19%" alt="A Dust Vortex in sand walking beside an electrified floor, with its filled grab zone, its lighter pull band and its faint slow outline, fading as it dies down" />
  <img src="doc/img/radar_hazard_barrel.gif" width="19%" alt="A triggered fire barrel's blast outline flashing between orange and yellow, ever faster, and the burning floor after the blast" />
  <img src="doc/img/radar_hazard_karnak_rings.gif" width="19%" alt="Rodin Karnak's dance in magenta around his marker: the second ring safe with its edges flashing yellow while the rest is faint, the floor burning everywhere but that ring, then the next wave making the outermost ring safe" />
</p>

From left to right, with the default colors: four Karnak Twins' mines land, faint while they arm, fill once armed, flash yellow once set off and are gone at the blast; three Voltaic Storm strikes appear near you as faint discs, their fills grow from the middle over the wind-up, and the first is gone as its bolt lands; a Dust Vortex walks beside an electrified floor and fades as it dies down; a triggered fire barrel's blast outline flashes with its marker, ever faster, until the blast leaves a burning floor (the radar is zoomed out for the last second before it); in Rodin Karnak's dance the player stands in the second ring, which stays safe while its edges flash, until the floor burns everywhere else, and the next wave makes the outermost ring safe.

How to read them:

- **A zone is cut at the radar's edge.** It is drawn as far as the radar shows it, so a zone you stand in stays visible at any range. The healing radius of a deployed Medical Crate, a marker's own ring, instead hides once it would cross the edge. A barrel's blast outline goes with its marker: it is drawn, and cut at the edge, while the barrel lies within the radar range, and gone once the barrel is beyond it, where its marker is left out; the centered overview keeps barrels at any range, so their outlines too.
- **A fill takes half of its color's opacity, an outline and an icon all of it.** One color picker sets all three; the icon's dark outline fades with it.
- **A mine is filled to its outline, a vortex shaded by zone.** A mine's blast hurts in full out to 3 m, so its fill reaches its outline. A vortex's grab zone runs on to its pull outline in a band at half of the fill's opacity, so the zone that grabs you and the one that pulls you in read apart, with no floor showing between them; the zone that slows you is a faint outline.
- **A blast is drawn in full color while it can reach your height.** The game finds the players a blast can hit by their feet, within its radius and 1 m more, and then hurts those whose hips lie within its radius and half a metre more. So Radar draws a mine's, a strike's or a barrel's blast in full color while it goes off within its radius and 1 m above or below your feet, past **Floors Above Range** and **Floors Below Range** too, and a mine goes off half a metre above where it lies: up to 6 m above and below you for a strike, 3.5 m above and 4.5 m below for a mine, 7 m for an explosive barrel and 6 m for a fire barrel. That span holds in every pose, also while you hang from a ledge, where the game keeps you at your hands; standing, a blast below you has to reach your hips as well, so it reaches you from less far below than that. Farther up or down a blast is drawn at two fifths of the opacity within the floor ranges, 30 m in the centered overview, and beyond them not at all. Measured to your hips, a blast also hurts you up to about half a metre past its drawn edge, and solid level geometry between you and the blast can shield you, which Radar does not check. A barrel's blast outline also goes once **Hide vertical markers above/below** hides its marker.
- **A vortex is drawn in full color while it can pull you in.** The game pulls you in and grabs you while your feet are from 6.5 m below the vortex to 13 m above it, half its height and its full height, and slows you within 14 m at any height. So Radar draws a vortex in full color while it lies from 6.5 m above your feet to 13 m below them, past **Floors Above Range** and **Floors Below Range** too. Farther up or down it is drawn at two fifths of the opacity within the floor ranges, 30 m in the centered overview, and beyond them not at all, though its slow still reaches you there. Radar draws a vortex where its dust is, the place the game measures the grab, the pull and the start of the slow from. While a vortex walks, its dust trails it by up to about 5 m, and the game ends a slow only 14 m from the vortex itself, so ahead of a walking vortex a slow can last up to about 5 m past the faint outline, and behind it the outermost 5 m or so of the outline may not slow you. While a vortex dies down, its dust stays where it is, but the vortex itself can walk on for a few more seconds to the end of its path, so a slow you already have can last farther past the faint outline.
- **A zone is faint on every floor while it is not dangerous.** A mine before it is armed, a vortex while it builds up and while it dies down.
- **Rodin Karnak's dance burns everywhere but one ring.** His four rings lie 3 to 8 m, 8 to 13.5 m, 13.5 to 19 m and 19 to 24.5 m from the middle of the dance. Each wave makes another ring safe, never the one before, and in his second dance, the one with the turning lightning walls, never the innermost. About 4.8 s into the wave the floor starts to burn everywhere else, every half second until the wave ends 8 s after it began, and the next wave begins at once. The middle within 3 m burns every half second for the whole dance. So Radar fills everything but the safe ring, the middle in full color all along and the rest faint until the floor burns, outlines the safe ring on both sides and flashes those outlines until the burn, faster as it nears. The game also burns whoever stands beyond the outermost ring, which Radar does not fill past 24.5 m. The game measures the rings from the middle in every direction, so Radar draws each ring where it meets your height: 4 m above or below the middle, the ring of 8 to 13.5 m lies at about 6.9 to 12.9 m, and from 3 m up or down the middle's constant burn no longer reaches you. More than 24.5 m above or below the middle no ring is safe, and nothing is drawn, though the floor burns you there too. The game also measures the rings from where the boss stood as the dance began, which can lie up to about a metre from the middle Radar draws them around, the middle the game draws its own rings around. The lightning walls of the second dance are not drawn.
- **The outline and the icon flash while a fuse runs.** A mine's outline and icon, and a triggered barrel's marker and blast outline, turn yellow, the yellow the [Pox Gas](#pox-gas) indicator blinks with, and back, together, once a second at first and three times a second at the end, the blink of the indicator. A barrel's marker flashes whatever its **Blast zone** is set to.
- **Radii, heights and times are the game's own.** A mine's trigger and blast radius, arming time, fuse and the height it blasts at come from its projectile template, a strike's radius from its event's settings, a vortex's radii and height from the vortex itself and a barrel's blast radius from the game's explosion template for its content. Rodin Karnak's rings and wave times come from his action data. The values above are those of game version 1.13.4, and Rodin Karnak's of 1.14.0, which Radar falls back to when one cannot be read.
- **As a host and as a client.** As the host, Radar reads a mine's arming and fuse from the game's own timers and a barrel's fuse from its own countdown. As a client, the game sends neither, so Radar counts a mine's arming and fuse from the moment the game plays the mine's landing and fuse effects to you, and a barrel's 3 s fuse from its first sight of the barrel triggered, up to a quarter of a second late. When a player joins, the game plays them the fuse of every mine already set off and then the landing of every mine on the ground, so a mine already set off flashes at once, and one lying in wait is faint for its 3 s arming time from the join. Every machine computes the storm's strikes from the same seed, so a client draws them as the host does, at the places its own view of the players puts them. The host starts each volley of the storm a network delay before a client does and deals the damage, so as a client a strike can hit you up to about your ping before its disc disappears. Rodin Karnak's dance runs on the host, which tells every player its safe ring, its middle, its burn and its end; as a client Radar learns of each a network delay later, as the game's own rings do. A dance already running when you join, or when you switch its option on, is drawn from its next wave, and so is a wave that began while Radar was not scanning: in the few seconds after your death before the camera follows a teammate, while you watch yourself captured, or while the radar is off. A wave that runs on through such a pause stays drawn.
- **Only strikes the game warns of are drawn.** The storm also strikes all over the level; Radar draws the strikes the game marks with its warning on the ground, the ones that can hurt a player: those it aims at a player and those whose spot lies within 25 m of where a player, not a bot, stands as their volley begins. The game sets up a level-wide volley all at once, and the first strike it places that near a player turns the warning on for itself and for every strike it places after it in that volley, wherever they land and in whatever order they come down; those hurt too, so Radar draws them as well, at times far from everyone. As a client, your game makes these choices from its own view of the players, so near 25 m they can differ from the host's, which deals the damage.
- **A mine is drawn from its landing.** Nothing is drawn while it flies. The same mine dropped by a Havoc mutator is drawn alike.
- **The burning floor a fire barrel leaves is a fire patch.** The **Fire patches** option draws it after the blast.

**Checking it against the game.** With **Debug logs** on in the Debug tab, Radar writes `[Radar] hazard zone` lines to the DMF log:

- One line for every new zone: its id, kind, position, filled radius, outline radius, faint outline radius and the gameplay time.
- `mine impact` and `mine fuse` when the game plays a mine's landing and fuse, with the gameplay time.
- `barrel triggered` when a barrel's fuse starts, with the time it has left.
- `dance wave` when a wave of Rodin Karnak's dance begins, with its safe ring and the ring's edges; `dance burn` when its floor starts to burn, with the seconds since the wave began; and `dance end` with its reason: `stopping` when the game stops the dance, `no_wave` when no new wave follows within 2 s of a wave's end, and `gap` when the safe ring changed while Radar did not read the dance for over a second, while you were dead or captured or the radar was off; that wave is left out, and the dance is drawn from its next one.
- `gone` when a zone's hazard has ended.
- `scan failed` or `mine effect failed`, once per cause, when the game's data could not be read. The scan then rests for 5 seconds.
- The `[Radar] hazard layer` line ends with `zones`, the zones drawn.

### Strikemap integration notes

- The combined mode requires an active [Strikemap](https://www.nexusmods.com/warhammer40kdarktide/mods/1022) installation with its compatibility API enabled (**Allow External Mods to Use Strikemap Geometry**, on by default in Strikemap's settings). Radar itself never requires Strikemap.
- Radar remains responsible for all displayed markers, filtering, and interaction; only the floor plan comes from Strikemap. No Strikemap map data or assets are bundled with Radar, and no additional entity scans are added.
- The integration fails safely: if Strikemap is missing, disabled, still loading, has no map for the current mission, or exposes an incompatible API version, Radar falls back to its standard background, or to the live scan when the source is **Auto**, and logs the reason once.
- **Show geometry in overview mode** controls whether the Strikemap floor plan is also drawn in the centered overview.
- Floors are drawn in a fixed order, so the picture no longer depends on how the map data is stored:
  - floors below, then their hatching and dashed outlines;
  - your floor;
  - the faint floors above;
  - the hatching of upper decks and the slope marks of your floor;
  - the thin outlines of upper floors, then your floor's walls.

  Details of lower floors therefore stay beneath your floor's fill instead of being drawn across it, and holes in your floor show what lies below.
- **Strikemap tactical detail lines** (on by default) adds Strikemap's vector details, filtered to your floor:
  - walls of your floor, extended slightly so corners join;
  - thin outlines of the floors above, and dashed outlines and hatching of the floors below;
  - light dashed slope marks on your floor's ramps;
  - on Expedition maps that are still growing, edges Strikemap has since closed off are skipped.

  Dashes stay fixed in the world instead of crawling while you move, turn or zoom. **Hatch upper decks** (off by default) also hatches the decks above you. Your colors, opacities and floor ranges apply to all of it; Strikemap's own palette and settings are never read.
- Your floor is lit as a whole, like in Strikemap's own minimap, and its walls are drawn wherever it reaches. Radar derives the floors from the shape of the floor plan alone (see [Floor bands](#floor-bands)). They match Strikemap's closely but not exactly: Strikemap also lights a few neighbouring floors together with yours, and Radar shows those as floors above or below.
- Some of Strikemap's own presentation needs data its compatibility API does not provide yet:
  - the neighbouring floors Strikemap lights together with yours;
  - open doorways;
  - the stair flights, which Strikemap marks with a step symbol.

  Doorway edges are drawn as walls. The stair data Strikemap does share marks the edges where its finer source mesh changes height. Those edges run at any angle to the steps, so drawn as they are they looked like scratches rather than stairs, and Radar does not draw them. On Expedition maps, which Strikemap builds while you play, Radar keeps the height bands, as Strikemap itself does. The details are listed under [Strikemap](#strikemap).
- Strikemap's own mission recording and report browser keep working alongside the integration, and its optional geometry-only settings let it hand the live minimap over to Radar entirely.
- How the integration is loaded and how it fails safe is covered in [Compatibility Integrations](#strikemap).

## Display and Behavior

**Square** and **Circle** radar styles support the same outline and guide options, and the frame rendering is tuned so crosshairs fit the active frame, view guides reach the border cleanly, circle range rings stay thin and solid, circle outlines remain visually continuous, and square dotted outlines render as proper dots.

The **Auspex** style still provides its own frame treatment, and the same scanner background can also be used as an **Auspex background** guide on Square or Circle radar styles. The animated sweep toggle applies to both.

The centered overview mode reuses the active radar presentation but moves it to the center of the screen and expands it up to the available UI space. Overview zoom is separate from the normal radar range, so you can briefly scan a wider area without permanently changing the compact HUD radar.

### Square radar variants
| Guide | Solid | Dotted | Off |
|---|---|---|---|
| Crosshair | <img src="doc/img/radar_1_square_solid_crosshair.png" width="200" /> | <img src="doc/img/radar_2_square_dotted_crosshair.png" width="200" /> | <img src="doc/img/radar_1_square_off_crosshair.png" width="200" /> |
| View Guides | <img src="doc/img/radar_2_square_solid_view_guides.png" width="200" /> | <img src="doc/img/radar_2_square_dotted_view_guides.png" width="200" /> | <img src="doc/img/radar_2_square_off_view_guides.png" width="200" /> |
| Rings | <img src="doc/img/radar_3_square_solid_rings.png" width="200" /> | <img src="doc/img/radar_2_square_dotted_rings.png" width="200" /> | <img src="doc/img/radar_3_square_off_rings.png" width="200" /> |
| Auspex | <img src="doc/img/radar_5_square_solid_auspex.png" width="200" /> | <img src="doc/img/radar_5_square_dotted_auspex.png" width="200" /> | <img src="doc/img/radar_5_square_off_auspex.png" width="200" /> |
| Off | <img src="doc/img/radar_4_square_solid_off.png" width="200" /> | <img src="doc/img/radar_2_square_dotted_off.png" width="200" /> | <img src="doc/img/radar_4_square_off_off.png" width="200" /> |

### Circle radar variants
| Guide | Solid | Dotted | Off |
|---|---|---|---|
| Crosshair | <img src="doc/img/radar_1_circle_solid_crosshair.png" width="200" /> | <img src="doc/img/radar_2_circle_dotted_crosshair.png" width="200" /> | <img src="doc/img/radar_1_circle_off_crosshair.png" width="200" /> |
| View Guides | <img src="doc/img/radar_2_circle_solid_view_guides.png" width="200" /> | <img src="doc/img/radar_2_circle_dotted_view_guides.png" width="200" /> | <img src="doc/img/radar_2_circle_off_view_guides.png" width="200" /> |
| Rings | <img src="doc/img/radar_3_circle_solid_rings.png" width="200" /> | <img src="doc/img/radar_2_circle_dotted_rings.png" width="200" /> | <img src="doc/img/radar_3_circle_off_rings.png" width="200" /> |
| Auspex | <img src="doc/img/radar_5_circle_solid_auspex.png" width="200" /> | <img src="doc/img/radar_5_circle_dotted_auspex.png" width="200" /> | <img src="doc/img/radar_5_circle_off_auspex.png" width="200" /> |
| Off | <img src="doc/img/radar_4_circle_solid_off.png" width="200" /> | <img src="doc/img/radar_2_circle_dotted_off.png" width="200" /> | <img src="doc/img/radar_4_circle_off_off.png" width="200" /> |

### While spectating

When you are dead or captured and the game's spectator camera follows a teammate, the radar shows what that teammate's radar would show, with your own settings and keybinds. It is centered on the teammate and turns with the spectator camera, the center dot takes their slot color, and they get no second marker; while you are captured, you show up as a teammate waiting for rescue. Distances, ranges, heights, floors, map geometry, nearby highlights, coherency, companions, ability-marked enemies, and which interactions show a marker (such as sockets while the teammate carries a luggable) all follow the teammate. Who tagged a target and who owns a companion stay as they are. Switching to another teammate switches the radar at once, and the centered overview stays open.

The radar hides while there is nobody to show: during the death camera right after you die, while you watch your own captured character, while the teammate you watch is captured or dead, and when nobody can be spectated, for example with only bots left, since the game never spectates bots. It comes back on its own as soon as the game follows a teammate again, and returns to you once you are rescued or respawn.

The game draws no world markers for spectators, so what the radar takes from them is missing while you spectate: the range exemption of objectives the game points at, and the **Respawn Rewind** and **SafeRoute** markers. A spectated Veteran's Executioner's Stance outlines are not shown either, since the game does not send them to other players.

## Expedition POI display modes

Expedition POI settings use dropdown display modes instead of simple on/off toggles. Each supported POI category can be configured independently.

- **Icon only** shows the POI icon without distance text.
- **Icon + Distance m** shows the POI icon together with its current distance in meters.
- **Off** hides that POI category.
- Existing saved boolean settings are migrated automatically, with old `true` values becoming **Icon only** and old `false` values becoming **Off**.

| POI category | Default display mode |
| --- | --- |
| Sites of Interest | **Icon + Distance m** |
| Deadsider Sanctuaries | **Icon only** |
| Data Harvesters | **Icon only** |
| Main Objective | **Icon only** |
| Valkyrie Extraction Zone | **Icon only** |
| Valkyrie Arrival Zone | **Icon only** |

### Player-marked POI rings

When players mark an Expedition navigation POI through the Auspex map, Radar surrounds its icon with the same segmented marker material used by the game:

- One marking player fills the complete ring with that player's bright slot color.
- Two to four marking players divide the ring into equal colored sections, ordered consistently by player slot.
- If the local player is one of several markers, the center icon uses the local player's slot color. Otherwise, Radar uses the lowest marked player slot for the center icon.
- The ring follows POI icon scaling and updates immediately when its display mode, marked players, or size changes.

## Artwork, Icon, Off display modes

Supported artwork-based markers now use dropdowns instead of simple booleans. Each supported marker can be shown as **Artwork**, **Icon**, or **Off**.

- **Artwork** uses the original item artwork or pickup art.
- **Icon** uses a simplified HUD icon material with a configurable ARGB tint.
- **Off** hides that specific marker entirely.
- Existing saved boolean settings are migrated automatically: old `true` values become **Artwork** and old `false` values become **Off**.

### Common pickups and materials

| Marker | Artwork | Icon | Off |
| --- | --- | --- | --- |
| Crates | <img src="doc/img/crate_unknown.png"  width="80" alt="Crate artwork mode" /> | <img src="doc/img/crate_unknown_alternative.png"  width="80" alt="Crate icon mode" /> | Hidden |
| Diamantine | <img src="doc/img/material_diamantine.png"  width="80" alt="Diamantine artwork mode" /> | <img src="doc/img/material_diamantine_alternative.png"  width="80" alt="Diamantine icon mode" /> | Hidden |
| Plasteel | <img src="doc/img/material_plasteel.png"  width="80" alt="Plasteel artwork mode" /> | <img src="doc/img/material_plasteel_alternative.png"  width="80" alt="Plasteel icon mode" /> | Hidden |

### Expeditions-specific items with display modes

| Marker | Artwork | Icon | Off |
| --- | --- | --- | --- |
| Salvage | <img src="doc/img/material_expeditions_currency.png"  width="80" alt="Salvage artwork mode" /> | <img src="doc/img/material_expeditions_currency_alternative.png"  width="80" alt="Salvage icon mode" /> | Hidden |
| Tech-Remnants | <img src="doc/img/material_expeditions_loot.png"  width="80" alt="Tech-Remnants artwork mode" /> | <img src="doc/img/material_expeditions_loot_alternative.png"  width="80" alt="Tech-Remnants icon mode" /> | Hidden |
| Dropped Tech-Remnants | <img src="doc/img/material_expeditions_loot_player_drop.png"  width="80" alt="Dropped Tech-Remnants artwork mode" /> | <img src="doc/img/material_expeditions_loot_player_drop_alternative.png"  width="80" alt="Dropped Tech-Remnants icon mode" /> | Hidden |
| Servo-Triggered Mine | <img src="doc/img/pocketable_landmine_explosive.png"  width="80" alt="Explosive mine artwork mode" /> | <img src="doc/img/pocketable_landmine_explosive_alternative.png"  width="80" alt="Explosive mine icon mode" /> | Hidden |
| Purgation Snare | <img src="doc/img/pocketable_landmine_fire.png"  width="80" alt="Fire mine artwork mode" /> | <img src="doc/img/pocketable_landmine_fire_alternative.png"  width="80" alt="Fire mine icon mode" /> | Hidden |
| Voltaic Snare | <img src="doc/img/pocketable_landmine_shock.png"  width="80" alt="Shock mine artwork mode" /> | <img src="doc/img/pocketable_landmine_shock_alternative.png"  width="80" alt="Shock mine icon mode" /> | Hidden |
| Void Shell | <img src="doc/img/pocketable_void_shield.png"  width="80" alt="Void Shell artwork mode" /> | <img src="doc/img/pocketable_void_shield_alternative.png"  width="80" alt="Void Shell icon mode" /> | Hidden |
| Bombing Run Signal Marker | <img src="doc/img/pocketable_airstrike.png"  width="80" alt="Airstrike artwork mode" /> | <img src="doc/img/pocketable_airstrike_alternative.png"  width="80" alt="Airstrike icon mode" /> | Hidden |
| Artillery Locator Beacon | <img src="doc/img/pocketable_artillery_strike.png"  width="80" alt="Artillery artwork mode" /> | <img src="doc/img/pocketable_artillery_strike_alternative.png"  width="80" alt="Artillery icon mode" /> | Hidden |
| Modified Grenade | <img src="doc/img/pocketable_big_grenade.png"  width="80" alt="Modified grenade artwork mode" /> | <img src="doc/img/pocketable_big_grenade_alternative.png"  width="80" alt="Modified grenade icon mode" /> | Hidden |
| Fire-Support Signal Marker | <img src="doc/img/pocketable_valkyrie_hover.png"  width="80" alt="Valkyrie hover artwork mode" /> | <img src="doc/img/pocketable_valkyrie_hover_alternative.png"  width="80" alt="Valkyrie hover icon mode" /> | Hidden |

### Live-event items with display modes

| Marker | Artwork | Icon | Off |
| --- | --- | --- | --- |
| Tainted Skulls | <img src="doc/img/material_skulls_live_event_small.png"  width="80" alt="Tainted Skull artwork mode" /> | <img src="doc/img/pickup_tainted_skull.png"  width="80" alt="Tainted Skull icon mode" /> | Hidden |
| Holy Relics, Small | <img src="doc/img/material_saints_live_event_small.png"  width="80" alt="Small Holy Relic artwork mode" /> | <img src="doc/img/pickup_saints.png"  width="80" alt="Holy Relic icon mode" /> | Hidden |
| Holy Relics, Medium | <img src="doc/img/material_saints_live_event_medium.png"  width="80" alt="Medium Holy Relic artwork mode" /> | <img src="doc/img/pickup_saints.png"  width="80" alt="Holy Relic icon mode" /> | Hidden |
| Holy Relics, Large | <img src="doc/img/material_saints_live_event_large.png"  width="80" alt="Large Holy Relic artwork mode" /> | <img src="doc/img/pickup_saints.png"  width="80" alt="Holy Relic icon mode" /> | Hidden |
| Heretical Artifacts, Small | <img src="doc/img/material_leftover_live_event_small.png"  width="80" alt="Small Heretical Artifact artwork mode" /> | <img src="doc/img/pickup_leftover.png"  width="80" alt="Heretical Artifact icon mode" /> | Hidden |
| Heretical Artifacts, Medium | <img src="doc/img/material_leftover_live_event_medium.png"  width="80" alt="Medium Heretical Artifact artwork mode" /> | <img src="doc/img/pickup_leftover.png"  width="80" alt="Heretical Artifact icon mode" /> | Hidden |
| Heretical Artifacts, Large | <img src="doc/img/material_leftover_live_event_large.png"  width="80" alt="Large Heretical Artifact artwork mode" /> | <img src="doc/img/pickup_leftover.png"  width="80" alt="Heretical Artifact icon mode" /> | Hidden |
| Stolen Rations, Small | <img src="doc/img/pickup_stolen_rations_small.png"  width="80" alt="Small Stolen Rations artwork mode" /> | <img src="doc/img/pickup_stolen_rations.png"  width="80" alt="Stolen Rations icon mode" /> | Hidden |
| Stolen Rations, Medium | <img src="doc/img/pickup_stolen_rations_medium.png"  width="80" alt="Medium Stolen Rations artwork mode" /> | <img src="doc/img/pickup_stolen_rations.png"  width="80" alt="Stolen Rations icon mode" /> | Hidden |

### Tech-Remnant cluster example

The example below shows **Tech-Remnant marker mode** set to **Merge nearby piles**. In this mode, nearby piles are combined into a single clustered radar marker, which helps reduce clutter in dense expedition loot areas.
Also for reference **Show tech-remnant value text** is set to **true**.

<p>
  <img src="doc/img/tech-remnants_scale_amount_example.png" width="70%" alt="Tech-Remnant cluster example with Merge nearby piles enabled" />
</p>

## Radar Controls

| Option | What it controls |
| --- | --- |
| Enable radar | Master on or off switch for the HUD element. |
| Enable in Regular Missions | Enables or disables the radar for standard mission runs. |
| Enable in Havoc | Enables or disables the radar in Havoc. |
| Enable in Mortis Trials | Enables or disables the radar in Mortis Trials. |
| Enable in Expeditions | Enables or disables the radar in Expeditions. |
| Toggle radar on or off | Assign a key to switch the radar HUD visibility during gameplay without opening the options menu. |
| Toggle overview mode | Assign a key to switch the centered overview mode on or off during gameplay. |
| Radar zoom modifier | Hold this key to make the radar zoom keybinds control the normal radar instead of only overview mode. While held, shared zoom inputs such as mouse wheel are captured for radar zoom only. |
| Radar zoom in | Zooms the radar in. Works in overview mode, or on the normal radar while the radar zoom modifier is held. |
| Radar zoom out | Zooms the radar out. Works in overview mode, or on the normal radar while the radar zoom modifier is held. |
| Reset radar zoom | In overview mode, fits the overview scale to the currently rendered normal-range markers. On the normal radar, hold the radar zoom modifier and press this key to reset to **10 m / 2.0x**. |
| Show scale legends | Shows overview scale legends next to the radar while centered overview mode is active. |
| Radar size | Adjustable from **100** to **1200**. |
| Radar range / filter distance | Adjustable from **10 m** to **200 m** for the normal radar. |
| Show vertical arrows within range (m) | Adjustable from **25 m** to **100 m**. Supported item markers and enemy markers with vertical arrows enabled show a small **up** or **down** arrow when they are on another level and still within this horizontal range. |
| Hide vertical markers above/below (m) | Adjustable from **8 m** to **50 m**. Supported item markers and enemy markers with vertical arrows enabled are hidden when their vertical separation is larger than this value. |
| Elevation fade start (m) | Adjustable from **0 m** to **50 m** (default **2 m**), at the end of **Limits & filtering** under **Elevation fading**. Markers of a category with fading on keep their configured opacity up to this height difference above or below you. See [Elevation fading](#elevation-fading). |
| Elevation fade end (m) | Adjustable from **0 m** to **50 m** (default **8 m**). Fading markers reach the minimum opacity at this height difference and keep it beyond. A value at or below the fade start turns the fade into a step at the start. |
| Minimum elevation opacity (%) | Adjustable from **0 %** to **100 %** (default **35 %**). The share of a marker's configured opacity kept from the fade end on; **100 %** turns fading off for every category. |
| Fade … by height | One checkbox per marker category, all on by default, in that category's own section, as the enemy vertical arrow options are. In the item, objective and Expedition sections it follows the section's highlight and distance options (in **Expeditions Specific Items** under its items group, covering Tech-Remnants too). In each enemy section it follows that category's vertical arrow and facing options, so **Common & shooters** has one for common enemies and one for shooters. **Fade teammates by height** sits under **Teammates** beside the look direction option, **Fade player tags by height** under **Player Tags**, and the **Player Companions**, **Respawn** and **Safe route** toggles below their icon size. Unknown pickups from the **Debug** tab fade with **Common Pickups**. A category switched off keeps its configured opacity; the others still fade. |
| Max radar markers | Adjustable from **10** to **200** for the normal radar. |
| Max overview markers | Adjustable from **100** to **300** for centered overview mode. |
| Marker update rate | **Low (4 per second)**, **Medium (10 per second)**, or **High (20 per second)**. Controls how often enemies, teammates, and companions are rescanned so their markers move more smoothly. Droppable items such as pocketables and deployables always update at the **Low** rate, and fully static props update even less often. |
| Scale icons with radar size | Keeps marker size fixed or scales it with the radar. The radar-size factor is the radar size divided by **300**, limited to **0.5x** to **3.0x**. |
| Radar style | **Square**, **Circle**, or **Auspex**. |
| Radar outline | **Solid**, **Dotted**, or **Off**. Used by all three radar styles; on **Auspex** it selects the scanner frame. |
| Radar guides | **Crosshair**, **View guides**, **Range rings**, **Auspex**, or **Off**. Only used by the **Square** and **Circle** radar styles. |
| Radar Colors | ARGB color pickers for Radar UI colors such as background, outline, guides, Auspex layers, marker text, vertical arrows, and overview legend indicators. |
| Animated radar sweep | Enables or disables the animated sweep used by the **Auspex** radar style and **Auspex** guides. |
| Map geometry source | **Off**, **Live scan (built-in)**, **Strikemap floor plan**, or **Auto**. Draws the mission's walkable floor plan beneath all radar markers; **Auto** prefers Strikemap and falls back to the live scan. |
| Map geometry colors | ARGB color pickers for the current-floor, floor-above, and floor-below bands. Each band's **A** channel is its opacity; **0** hides that band. |
| Floors Above Range | Adjustable from **1 m** to **30 m** for the normal radar. Geometry more than this far above you is hidden; centered overview always uses **30 m**. |
| Floors Below Range | Adjustable from **1 m** to **30 m** for the normal radar. Geometry more than this far below you is hidden; centered overview always uses **30 m**. |
| Show geometry in overview mode | Also draws the Strikemap floor plan while centered overview mode is active. |
| Strikemap tactical detail lines | Draws Strikemap's vector details: your floor's walls and slope marks, plus outlines and hatching of other floors. On by default; needs a Strikemap version that provides vector geometry. |
| Hatch upper decks | Also hatches the decks above you. Decks below are always hatched while detail lines are on. Off by default. |
| Nearby highlight range (m) | Adjustable from **5 m** to **20 m**. Controls how close supported items must be before their bracket highlights or outlines appear. |
| Nearby highlight thickness | Adjusts the line thickness used by nearby screen-space highlight brackets, from **0** to **6**. **0**, the default, keeps the adaptive thickness. |
| Only highlight visible targets | Hides nearby highlight brackets and outlines while level geometry blocks the view of their target, instead of dimming them. Items a player has tagged are still highlighted through walls while **Tagged items only** is on. Off by default. |
| Show distance above nearby highlights | Shows item distance text above each highlight marker (bracket). Outlined items show none. |
| Show distance on radar markers | Per marker group. Shows distance text under every radar marker of that group, independent of the nearby highlight setting and range. |
| Medicae Station Charges | Shows remaining healing charges on Medicae Station radar markers when their marker is visible. |
| Ammo Crate Charges | Shows remaining resupply charges on deployed Ammo Crate radar markers when their marker is visible. |
| Boss marker style | **Icon only** or **Marked icon**. |
| Boss marker range | **Normal** or **Infinite**. Lets boss-type markers follow the normal radar range or stay visible at any distance. |
| Show boss distance text | Shows yellow distance text in meters for bosses except the daemonhost. |
| Teammate marker style | **Icon only**, **Marked icon**, **Dot only**, **Marked dot**, or **Off**. The teammate settings below are hidden while it is **Off**. |
| Teammate state icons | Replaces teammate class or dot markers with contextual state icons. |
| Teammate coherency | Puts teammate markers on a dark backplate inside a frame. The frame takes the teammate's color while that teammate is in coherency with you, following the team panel, and the **Frame color** while they are not; a short flash marks the change. On by default; while it is off, teammate markers look as before. **Backplate color**, **Frame color**, **Gained flash color** and **Lost flash color** below it set those colors and opacities. **Frame color** defaults to the objective frame's color. |
| Teammate look direction | Shows a small arrow beside each teammate marker, pointing where that teammate is looking. Hidden while the teammate is dead, needs rescue or is captured. On by default. See [Facing direction](#facing-direction). |
| Teammate marker range | **Normal** or **Infinite**. Lets teammate markers follow the normal radar range or stay visible at any distance. |
| Player center dot | **Icon** or **Off**. Shows or hides your own center point on the radar. |
| Icon size (%) (Player Companions) | Resizes Cyber Mastiff and Servo Skull markers independently from player markers. Default: **100%**. |
| Companion marker range | **Normal** or **Infinite**. Lets Cyber Mastiff and Servo Skull markers follow the normal radar range or stay visible at any distance, like **Teammate marker range**. |
| Show Cyber Mastiff | Shows or hides friendly Arbitrator Cyber Mastiff markers. |
| Cyber Mastiff coherency | Gives a Cyber Mastiff whose owner has the **Part of the Squad** aura the teammate coherency look: a dark backplate inside a frame, the frame in the owner's color while the mastiff counts towards your coherency and in the **Frame color** while it does not, with the same short flash on a change. Other mastiffs never count towards coherency and look as before. On by default. It uses the colors under **Teammate coherency**. |
| Cyber Mastiff facing direction | Shows a small arrow beside each Cyber Mastiff marker, pointing the way the mastiff faces, except while it pins an enemy. On by default. |
| Show Servo Skulls | Shows or hides friendly Skitarii Servo Skull markers. |
| Player Tags | Shows or hides player smart tags and pings on the radar. |
| Show player tag distance text | Shows the current distance in meters next to player tag markers. |
| Ability-marked enemies | Also includes supported ability-marked and smart-tag outlined enemies such as keystone, passive, and callout-driven outline states. |
| Tagged enemies only | Only shows enemy markers while the enemy has an active in-game tag. Tagged enemies also ignore the normal radar range limit while tagged. |
| Tagged items only | Only shows supported item markers while the item has an active in-game tag. Tagged items also ignore the normal radar range limit while tagged. |
| Player tag style | **Icon only** or **Marked icon**. |
| Radar anchor | **Top left**, **Top right**, **Bottom left**, or **Bottom right**. Sets the corner the radar offsets from. |
| Allow unrestricted radar positioning | Removes the normal UI-space clamping fallback, which is useful for ultrawide or highly customized layouts. |
| Horizontal offset | Sets the radar's horizontal offset from the selected anchor. |
| Vertical offset | Sets the radar's vertical offset from the selected anchor. |
| Steps per input | Sets how far each radar movement key press nudges the radar. |
| Move radar left | Assign a key to move the radar left by the configured step size. |
| Move radar right | Assign a key to move the radar right by the configured step size. |
| Move radar up | Assign a key to move the radar up by the configured step size. |
| Move radar down | Assign a key to move the radar down by the configured step size. |


### Marker display mode controls

| Option group | Markers | Modes |
| --- | --- | --- |
| Common Pickups | Crates | **Artwork**, **Icon**, **Off** |
| Collectable Materials | Diamantine, Plasteel | **Artwork**, **Icon**, **Off** |
| Expeditions-Specific Items | Salvage, Tech-Remnants, Dropped Tech-Remnants, Servo-Triggered Mine, Purgation Snare, Voltaic Snare, Void Shell, Bombing Run Signal Marker, Artillery Locator Beacon, Modified Grenade, Fire-Support Signal Marker | **Artwork**, **Icon**, **Off** |
| Event-Related Items | Tainted Skulls, Holy Relics, Heretical Artifacts, Stolen Rations | **Artwork**, **Icon**, **Off** |
| Expedition POIs | Sites of Interest, Deadsider Sanctuaries, Data Harvesters, Main Objective, Valkyrie Extraction Zone, Valkyrie Arrival Zone | **Icon only**, **Icon + Distance m**, **Off** |
| Mission Objective Interactables | Scanner targets, Hacking terminals, Servo skull objectives, Daemonic growth, Targets to destroy, Other objective interactions | **Icon only**, **Icon + Distance m**, **Off** |
| Environment | Explosive Barrels, Fire Barrels | **Icon only**, **Icon + Distance m**, **Off** |
| Respawn | Active respawn, Run-back threshold, Practice respawn points, Practice thresholds | **Icon only**, **Icon + Distance m**, **Off** |
| Safe route | Safe route, Wrong way | **Icon only**, **Icon + Distance m**, **Off** |
| Enemy bosses (Boss marker style) | Daemonhost, Monstrosities, Captains, Karnak Twins, Rodin Karnak | **Icon only**, **Marked icon** |
| Individual enemies | Dreg and Scab Bruisers and Vanguards, Dreg and Scab Stalkers, Scab Shooters, and the Elite, Specialist, and Misc enemies listed below | **Icon only**, **Marked icon**, **Off** |
| Teammates | Teammate marker style | **Icon only**, **Marked icon**, **Dot only**, **Marked dot**, **Off** |
| Single markers | Every other pickup, luggable, objective item, environment, and deployed-item marker, Martyr's Skull and its Power Cell, Dark Rites Totems and Servo Skulls, Tainted Communications Device, Shrines of Saint Messelina, Monstrosities, Captains, Karnak Twins, Rodin Karnak, Horde enemies, Player center dot, and Show unknown pickups | **Icon**, **Off** |

Riddle interactables, the charge annotations, the teammate state icon and teammate coherency toggles, the companion toggles and Cyber Mastiff coherency, and the player tag toggle remain checkboxes.

### Per-category icon size controls

Each major option group now includes an **Icon size (%)** slider. These sliders resize the whole marker family from **50%** to **300%**. They multiply with the **Scale icons with radar size** factor, and the final size is clamped to fixed pixel limits: **10** to **48** px for most markers, and per enemy category for enemy markers (up to **72** px for bosses, elites, specials, and misc enemies).

| Option group | Affects |
| --- | --- |
| Common Pickups | Crates, ammo, grenades, portable crates, and stimms |
| Collectable Materials | Diamantine and Plasteel |
| Primary Objective Items | Mission luggables and primary objective pickups |
| Secondary Objective Items | Grimoires and Scriptures |
| Mission Objective Interactables | Scanner targets, hacking terminals, servo skull objectives, daemonic growth, targets to destroy, and other objective interaction points |
| Expeditions POI | Sites of Interest, sanctuaries, harvesters, main objective, extraction, and arrival markers |
| Expeditions-Specific Items | Salvage, Tech-Remnants, expedition pocketables, and related expedition pickups |
| Martyr's Skull Items | Martyr's Skull markers, riddle interactables, and related power cell markers |
| Environment | Medicae Station, Power Socket, Heretical Idol, Explosive Barrels, and Fire Barrels |
| Deployed Items | Ammo Crate, Medical Crate, and Stimm Supply deployables |
| All enemy icon size | Every enemy marker, combined with the category slider below |
| Monstrosity/Captain/Twins icon size | Daemonhost, Monstrosities, Captains, Karnak Twins, Rodin Karnak |
| Horde enemy icon size | Horde enemies |
| Common enemy icon size | Common enemies |
| Shooter enemy icon size | Shooter enemies |
| Elite enemy icon size | Elite enemies |
| Specialist icon size | Specialists |
| Misc enemy icon size | Ritualists |
| Players (Teammates) | Teammate markers and player tag markers |
| Player Companions | Cyber Mastiffs and Servo Skulls |
| Event-Related Items | Event pickups and event objectives, including Dark Rites totems and servo skulls and the Shrines of Saint Messelina |
| Respawn | Active respawn, run-back threshold, and the practice respawn points and thresholds |
| Safe route | Safe route and wrong way markers |
| Debugging | Unknown pickup markers and debug visuals |

### Enemy radar controls

| Option | What it controls |
| --- | --- |
| Monstrosities | Shows the Daemonhost and Monstrosity markers. |
| Ability-marked enemies | Also includes enemies while they have a supported ability or smart-tag outline, subject to the normal enemy display rules. |
| Captains | Shows captain markers. |
| Karnak Twins | Shows the dedicated Karnak Twins marker. |
| Rodin Karnak, Prophet of Decay | Shows Rodin Karnak, the boss of Spillway, with an emblem of his own in the boss marker color and his skull in the **Rodin Karnak skull color** under this setting, white like the Scab enemies by default, which fades with his emblem. On by default; a profile that hid Monstrosities before he had a setting of his own starts with him hidden. |
| Horde enemies | Single **Icon** / **Off** setting for all horde markers, off by default. Horde enemies do not use per-unit display modes. |
| Common enemies | Independent display-style dropdowns for Dreg Bruisers, Scab Bruisers, Dreg Vanguards, and Scab Vanguards. |
| Shooters | Independent display-style dropdowns for Dreg Stalkers, Scab Stalkers, and Scab Shooters. |
| Elite enemies | Per-unit display-style dropdowns for Dreg Gunners, Ragers, Shotgunners, Scab Gunners, Maulers, Plasma Gunners, Ragers, Shotgunners, and Ogryn elites. |
| Specialists | Per-unit display-style dropdowns for Bombers, Flamers, Mutants, Poxbursters, Poxwalker Spewers, Hounds, Snipers, and Trappers. |
| Ritualist | Dedicated toggle under the misc enemy category. |

### Enemy vertical arrow controls

Enemy vertical arrows are controlled per enemy category. Enabling them lets the **up** or **down** arrow overlay be shown for that category, and also makes that category subject to **Hide vertical markers above/below (m)**: its markers are hidden beyond that height difference, like item markers. Enemy categories without vertical arrows are never hidden for height. The toggles do not change display style, range mode, or tagged-only behavior.

| Option | What it controls |
| --- | --- |
| Show boss vertical arrows | Enables vertical arrows for daemonhost, monstrosity, captain, Karnak Twin, and Rodin Karnak markers. |
| Show horde vertical arrows | Enables vertical arrows for horde enemy markers. |
| Show common enemy vertical arrows | Enables vertical arrows for common enemy markers. |
| Show shooter vertical arrows | Enables vertical arrows for shooter enemy markers. |
| Show elite vertical arrows | Enables vertical arrows for elite enemy markers. |
| Show specialist vertical arrows | Enables vertical arrows for specialist markers. |
| Show misc enemy vertical arrows | Enables vertical arrows for misc enemy markers, currently Ritualists. |

All enemy vertical arrow options use the shared **Show vertical arrows within range (m)** and **Hide vertical markers above/below (m)** settings.

### Enemy facing direction controls

Each enemy category can show the [facing direction](#facing-direction) arrow beside its markers, pointing the way the enemy faces. The options are off by default, sit below each category's vertical arrow option, and do not change display style, range mode, or tagged-only behavior. An enemy marked by an ability shows the arrow only when its category does, and an enemy a Cyber Mastiff pins shows none while pinned, nor does the mastiff.

| Option | What it controls |
| --- | --- |
| Show boss facing direction | Daemonhost, monstrosity, captain, Karnak Twin, and Rodin Karnak markers. |
| Show horde facing direction | Horde enemy markers. |
| Show common enemy facing direction | Common enemy markers. |
| Show shooter facing direction | Shooter enemy markers. |
| Show elite facing direction | Elite enemy markers. |
| Show specialist facing direction | Specialist markers. |
| Show misc enemy facing direction | Misc enemy markers, currently Ritualists. |

### Enemy threat awareness controls

Each enemy category can show [threat awareness](#enemy-threat-awareness): a backplate and frame around its markers, the frame changing color while the enemy targets you, and a short flash when it starts. The options are off by default, sit last in each category's section, below its height fading option, and do not change display style, range mode, tagged-only behavior or the other category options. Every enemy type follows its category's option; there are no options per enemy type. Misc enemies have no option: so far they are only Ritualists, who never target a player.

| Option | What it controls |
| --- | --- |
| Boss threat awareness | Daemonhost, monstrosity, captain, Karnak Twin, and Rodin Karnak markers. |
| Horde threat awareness | Horde enemy markers. |
| Common enemy threat awareness | Common enemy markers. |
| Shooter threat awareness | Shooter enemy markers. |
| Elite threat awareness | Elite enemy markers. |
| Specialist threat awareness | Specialist markers. |

Every category shares the four colors in the **Threat awareness colors** section at the end of the Enemies tab. Changing one takes effect at once and changes nothing else.

| Color | What it colors |
| --- | --- |
| Neutral frame color | The frame while the enemy is not known to target you. Defaults to the objective frame's color. |
| Targeting frame color | The frame while the enemy targets you. Defaults to the enemy background red. |
| Backplate color | The plate behind the bosses and horde enemies of a category with threat awareness, which have no background of their own. Every other enemy's plate is its own background, in its background color. Defaults to the objective backplate's near-black, so a red boss icon stands out on it. |
| Acquisition flash color | The flash when an enemy starts targeting you. Defaults to the enemy background red. |

### Nearby highlight controls

| Option | What it controls |
| --- | --- |
| Nearby highlight thickness | Adjusts the line thickness used by nearby screen-space highlight brackets, from **0** to **6**. **0**, the default, keeps the adaptive thickness. |
| Only highlight visible targets | Hides nearby highlight brackets and outlines while level geometry blocks the view of their target, instead of dimming them. Items a player has tagged are still highlighted through walls while **Tagged items only** is on. Off by default. |
| Marker highlight colors | ARGB color pickers used directly by nearby highlights and outlines for a specific supported marker. Outlines use the RGB channels only. |
| Show distance above nearby highlights | Shows item distance text above each highlight marker (bracket). Outlined items show none. |
| Show distance on radar markers | Per marker group. Shows distance text under every radar marker of that group, independent of the nearby highlight setting and range. |

Each group below has a nearby highlight dropdown with **Highlight markers** (screen-space brackets), **Outlines** (the item itself is outlined) and **Off**. The default is **Outlines**. A profile from a release with the old checkboxes keeps its choices: a ticked group starts on **Outlines**, an unticked one stays **Off**, and Deployed Items, which had no checkbox, starts **Off** too.

| Option group | What it controls |
| --- | --- |
| Common Pickups | Highlights nearby ammo, grenades, crates, portable crates, and stimms. |
| Collectable Materials | Highlights nearby diamantine and plasteel. |
| Primary Objective Items | Highlights nearby mission luggables and main objective pickups. |
| Secondary Objective Items | Highlights nearby grimoires and scriptures. |
| Mission Objective Interactables | Highlights nearby scanner targets, hacking terminals, and other active objective interaction points. Servo skull objectives are excluded because the game already draws its own on-screen marker for them. With **Outlines**, every eye of a daemonic growth tentacle is outlined, and a target to destroy outlines the object you actually destroy, such as Rolling Steel's cogitators. |
| Expeditions-Specific Items | Highlights nearby salvage, tech-remnants, expedition pocketables, and related expedition pickups. |
| Martyr's Skull Items | Highlights nearby Martyr's Skull items, riddle interactables, and orange power cell markers. |
| Environment | Highlights nearby medicae stations, power sockets, heretical idols, and hazard barrels. |
| Deployed Items | Highlights nearby deployed ammo crates, medical crates, and Stimm Supply. |
| Event-Related Items | Highlights nearby event pickups and event objectives, including Dark Rites totems and servo skulls and the Shrines of Saint Messelina. A shrine is highlighted only while you can still pray at it; with **Outlines**, its body and candles are outlined, not its floor decal or torches. |

### Tech-Remnant controls

| Option | What it controls |
| --- | --- |
| Tech-Remnant marker mode | **Default**, **Scale by value**, or **Merge nearby piles**. |
| Cluster horizontal range radius (m) | Horizontal merge range for clustered tech-remnant markers, **1** to **10** m (default **5**). |
| Cluster vertical range radius (m) | Vertical merge range for clustered tech-remnant markers, **1** to **5** m (default **3**). |
| Show tech-remnant value text | Shows each tech-remnant marker's value, the combined value for merged piles. |

### Expedition POI Controls

| Option | Modes / default | What it controls |
| --- | --- | --- |
| Expeditions POI | Option group | Contains independent display mode dropdowns for expedition location markers. |
| Ignore range limit for POI | Checkbox, default on | Lets expedition POI markers, except Data Harvesters, bypass the normal radar range filter. |
| Sites of Interest | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon + Distance m**. | Controls registered expedition opportunity locations, including numbered scanner-map opportunity markers. |
| Deadsider Sanctuaries | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls expedition transition or sanctuary locations with the dedicated transition icon. |
| Data Harvesters | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls expedition loot converters with the dedicated harvester icon while inside the sanctuary where they are usable, and clears stale harvester markers across sanctuary transitions. |
| Main Objective | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls expedition main objective locations with the dedicated objective icon. |
| Valkyrie Extraction Zone | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls extraction points with the dedicated extraction icon. |
| Valkyrie Arrival Zone | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls arrival points with the dedicated arrival icon. |

### Mission Objective Interactable Controls

These markers show the world interactions of the **currently active** objective step:
- **Appears early.** A step appears as soon as the mission arms it, not only once you are close enough for the interaction prompt, so objectives are visible from across a room.
- **Clears when done.** A marker clears when its step is used, scanned, solved, broken or completed, and when the objective itself ends.
- **Unused alternatives stay hidden.** Where a mission places several copies of a device or files several alternatives under one objective, only the one the mission actually uses is shown.
- **Range.** A step the game is itself pointing at stays on the radar beyond its range, but only while the game draws that marker.
- **Height.** Objective markers are never hidden for being above or below you, whatever **Hide vertical markers above/below** is set to. They still fade with their height difference while **Fade objective interactables by height** is on; see [Elevation fading](#elevation-fading).

How these rules are implemented is explained in [Mission objective tracking](#mission-objective-tracking).

Objective devices that carry a puzzle, such as Auspex decoding or bomb defusal, show in color whether they need somebody, following the device's own hologram:

| Puzzle | Marker |
| --- | --- |
| Not started yet | The shared objective tint, like any other objective marker |
| Running, nobody at it | **Red**: the device is asking for a player |
| A player at the device | **Yellow**: the device is being worked on |
| Solved | The shared objective tint again; the device stays part of the objective |

A device keeps its marker for as long as its objective runs, so nothing blinks out and comes back red when an objective arms the same device for another round. The two live colors have their own color pickers under **Hacking terminals**, because every puzzle device is configured there whichever category it belongs to. The icon, display mode and icon size stay those of the device's own category. Only the color follows the puzzle, and the on-screen highlight bracket follows it too.

| Option | Modes / default | What it controls |
| --- | --- | --- |
| Mission Objective Interactables | Option group | Groups the icon-size, nearby-highlight, distance-text, and per-category display mode controls. |
| Scanner targets | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls scanning targets tied to the current mission objective. |
| Hacking terminals | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls hacking terminals and decoding spots tied to the current mission objective. |
| Servo skull objectives | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls the mission servo skull while you follow it. Its position updates at the configured **Marker update rate** rather than the slower pickup rate, since it moves. It gets no nearby highlight bracket and needs a larger height difference than other markers before a vertical arrow appears, because it hovers and bobs in flight. |
| Daemonic growth | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls the daemonic growth targets of a purge event. Has its own icon and color rather than the shared objective tint. |
| Targets to destroy | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls the targets any other objective marks for destruction, such as ice on machinery, tanks and cogitators. Has its own icon, icon color and highlight color. |
| Other objective interactions | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | Controls the remaining objective-bound interaction points, such as switches, buttons, and mission-scripted interactions that do not fall into the categories above. |

### Martyr's Skull Controls

| Option | What it controls |
| --- | --- |
| Martyr's Skull Items | Groups the icon-size, nearby-highlight, distance-text, skull, riddle-interactable, and power-cell controls. |
| Martyr's Skull | Shows the collectible Martyr's Skull. |
| Riddle interactables | Shows active, supported Martyr's Skull riddle keys, levers, switches, buttons, and related puzzle controls. Completed or used steps clear automatically instead of returning on later scans. On Smelter Complex the two growth tentacles blocking the riddle's door carry this marker until they are destroyed; the one above the skull is not needed and is not drawn. |
| Power Cell | Shows orange power cells used by Martyr's Skull riddles. |

### Environment Controls

| Option | What it controls |
| --- | --- |
| Environment | Group of toggles for interactable world objects and hazard barrels that are useful to spot on the radar. |
| Explosive Barrels | Shows static explosive hazard barrels. Supports **Icon only**, **Icon + Distance m**, and **Off**; defaults to **Icon only**. A triggered barrel's marker flashes until it blows. |
| Fire Barrels | Shows static fire/promethium hazard barrels. Supports **Icon only**, **Icon + Distance m**, and **Off**; defaults to **Icon only**. A triggered barrel's marker flashes until it blows. |
| Blast zone | Under each of **Explosive Barrels** and **Fire Barrels**, hidden while that marker is **Off**. Outlines how far the barrel's blast reaches, 6 m for an explosive and 5 m for a fire barrel, in the marker's color, flashing with the marker while the fuse runs: **Off**, **While triggered** (default) or **Always**. It is drawn only while the barrel's marker is on the radar: not beyond the radar range, except in the centered overview, which keeps barrels at any range, and not while **Hide vertical markers above/below**, the marker limit or **Tagged items only** leave the marker out. See [Hazard zones](#hazard-zones). |
| Medicae Station | Shows medicae station and equivalent health station interactions. |
| Medicae Station Charges | Shows the remaining healing charges on visible Medicae Station markers. Unpowered stations with a missing battery use a light grey marker, while fully depleted stations follow the game's marker visibility. |
| Power Socket | Shows luggable power socket targets. Sockets for other mission cargo, such as vacuum capsules, ammunition canisters, cryonic rods, Moebian samples, and the Prismata case, follow Other objective interactions instead. |
| Heretical Idol | Shows active heretical idols while they are still present. |

### Deployed Items Controls

| Option | What it controls |
| --- | --- |
| Deployed Items | Group of controls for player-deployed team support tools. |
| Show distance on radar markers | Shows distance text below deployed Ammo Crate, Medical Crate, and Stimm Supply radar markers. |
| Ammo Crate | Shows deployed Ammo Crate markers. |
| Ammo Crate Charges | Shows remaining resupply charges on visible deployed Ammo Crate markers. |
| Medical Crate | Shows deployed Medical Crate markers with a radar-scaled healing-radius ring. |
| Stimm Supply | Shows the Hive Scum's deployed Stimm Supply with a radar-scaled 4 m effect-radius ring, independently of Medical Crate. |
| Improved crates | How the Ammo Crates and Medical Crates that Field Improvisation improves are marked, collectible ones included: **Upgrade icon and color** (default) marks an improved crate with the Consecrate icon and draws its marker in the improved color, **Upgrade icon** and **Marker color** do one of the two, and **Off** draws every crate as before. See [Improved Ammo Crates and Medical Crates](#improved-ammo-crates-and-medical-crates). |
| Improved Ammo Crate color, Improved Medical Crate color | The marker colors of improved crates, shown under **Improved crates** in its two color modes. They default to a paler gold and a paler green than the crates' own colors. |
| Show on | Under **Improved crates**: marks **Collectible and deployed** crates (default), **Collectible only** or **Deployed only**. Each crate's own option still decides whether its marker shows. |
| Estimate deployed Medical Crates | Under **Improved crates**, on by default. On official servers, marks a deployed Medical Crate placed while your radar is running from the team's state at that moment. Solo play, the Psykhanium and hosting always use the game's own state. |


### Hazard Controls

| Option | What it controls |
| --- | --- |
| Hazards | Tab of the hazards Radar shows beside the radar and on its floor, right after **Items**. The hazard barrel markers stay in **Items → Environment**. |
| Pox Gas indicator | Shows the hazard indicator beside the radar for the whole of a Pox Gas mission. On by default. See [Pox Gas](#pox-gas). |
| Indicator color (safe), (potential danger), (imminent danger), (active danger) | One ARGB color picker per state of the indicator: an off-white close to the radar outline's cream, yellow, red and the green of the gas zones by default. While a warning runs, the indicator changes between the imminent and the potential color. |
| Indicator position (degrees) | Adjustable from **0** to **359** (default **135**). Where the indicator sits around the radar, clockwise from the top center: **0** is the top, **90** the right, **180** the bottom and **270** the left. |
| Pox Gas zones | Draws the zones of the mission's Pox Gas on the radar's floor as blocks of 1 m, faint while the gas warns and in full once it hurts, with its own ARGB color picker. On by default; drawn with every map geometry source and without one. See [Pox Gas](#pox-gas). |
| Fire patches | Draws the burning floor that Scab Bombers, fire barrels, Flamers and Plague Ogryns with the Blight Mark Combustion leave, where the game treats it as burning. On by default; drawn with every map geometry source and without one. Has one ARGB color picker for the fire, orange by default, and one for a Dreg Tox Flamer's fire, bright green by default. See [Hazard patches](#hazard-patches). |
| Gas patches | Draws the gas of Dreg Tox Bombers, the Karnak Twins, Rotten Armour and Plague Ogryns with the Blight Mark Fuming the same way, with its own ARGB color picker. On by default. |
| Slime patches | Draws the slime of a Beast of Nurgle, of The Blight Spreads, of a dying Corruptor and of Hab Dreyko itself, and the vomit of a Poxwalker Spewer, which slows instead of hurting, the same way, with its own ARGB color picker. On by default. |
| Electrified floors | Draws the electrified floors of Expeditions while their current runs, as blocks of half a metre: faint for the second a floor charges, in full while it is live and gone once its power is off. On by default; drawn with every map geometry source and without one. Has its own ARGB color picker, a blue-violet by default. See [Electrified floors](#electrified-floors). |
| Karnak Twins' mines | Draws the mines the Karnak Twins throw: the 3 m blast zone filled and outlined, faint until armed, with its icon in the middle; the outline and the icon flash once set off. On by default, with its own ARGB color picker, red by default. See [Hazard zones](#hazard-zones). |
| Voltaic Storm | Draws the Expedition storm's strikes the game marks on the ground: a faint 5 m disc with a full one growing from its middle until the bolt lands. On by default, with its own ARGB color picker, blue by default. |
| Dust Vortex | Draws an Expedition's Dust Vortex as it walks: the 3 m grab zone filled, the 8 m pull zone in a lighter band and outlined, and the 14 m slow zone outlined faint, all faint while it builds up and dies down. On by default, with its own ARGB color picker, sand by default. |
| Rodin Karnak's rings | Draws the dance of Rodin Karnak, the boss of Spillway: everything but the safe ring filled out to 24.5 m, the middle in full and the rest faint until the floor burns, and the safe ring outlined on both sides, flashing until then. On by default, with its own ARGB color picker, magenta by default. |
| Mine color, Voltaic Storm color, Dust Vortex color, Ring color | A zone's fill takes half of the color's opacity or less, its outlines and its icon all of it; everything is fainter where a blast or a vortex's pull cannot reach your height, and while the hazard is not dangerous; Rodin Karnak's rings are drawn where they meet your height. |

### Event Controls

| Option | What it controls |
| --- | --- |
| Event-Related Items | Group of controls for live-event pickups and event objectives. |
| Tainted Skulls | Shows tainted skull pickups from skull live-event circumstances as artwork, simplified icon, or hidden. |
| Dark Rites Totems | Shows destroyable Dark Rites ritual totems while they are still active. |
| Dark Rites Servo Skulls | Shows the spawned Dark Rites servo skull objective interactable. |
| Tainted Communications Device | Shows corrupted auspex scanner event pickups. |
| Holy Relics | Shows Holy Relics event pickups as artwork, simplified icon, or hidden. Artwork mode distinguishes small, medium, and large relic pickups. |
| Heretical Artifacts | Shows Heretical Artifacts event pickups as artwork, simplified icon, or hidden. Artwork mode distinguishes small, medium, and large pickups. |
| Stolen Rations | Shows Stolen Rations event pickups as artwork, simplified icon, or hidden. Artwork mode distinguishes small and medium pickups, but its art is currently missing from the game (see [Notes](#notes)). |
| Shrines of Saint Messelina | Shows the shrines of the Defend the Faithful live event, where you pray and then defend the shrine from the Heretic attack. The game places each shrine only as the team nears it, so a shrine appears ahead of you and stays until the boss its prayer brings is dead. Its nearby highlight ends once someone has prayed there. Under it, **Zeal Of The Faithful area** draws the area around the shrine where the game grants that buff, on the radar's floor in a translucent gold, on by default. The area covers only the floor where the buff reaches you, not the walls or drops its box spans, and leaves with the shrine. |

### Respawn Controls

The **Respawn (requires Respawn Rewind)** tab controls markers mirrored from the [Respawn Rewind](#respawn-rewind) mod. Without that mod installed and enabled, these settings have no effect. Each marker also needs the matching Respawn Rewind setting switched on, and the tooltips name it. Radar never changes Respawn Rewind's settings itself.

| Option | Modes / default | What it controls |
| --- | --- | --- |
| Icon size (%) | Slider, default **100%** | Resizes all respawn markers together. |
| Active respawn | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon + Distance m**. | The respawn beacon a dead teammate will return to. Shown only while Respawn Rewind shows it, that is while a teammate is dead or awaiting respawn. |
| Run-back threshold | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon + Distance m**. | The point the team has to stay behind for the earlier beacon to be kept. |
| Show run-back offset | Checkbox under **Run-back threshold**, default on | Shows Respawn Rewind's team offset from the threshold instead of the distance to the marker. A negative value is the room the team still has. Needs Respawn Rewind's distance text. Without it, or for its `Hold back` fallback, the normal distance is shown. |
| Practice respawn points | **Icon only**, **Icon + Distance m**, **Off**. Default: **Off**. | Every respawn point of the mission, from Respawn Rewind's map practice mode. |
| Practice thresholds | **Icon only**, **Icon + Distance m**, **Off**. Default: **Off**. | The threshold of every respawn point, from the same practice mode. |
| Practice markers in overview only | Checkbox, default on | Keeps the practice markers out of the normal radar and shows them only in the centered overview, where the whole mission fits. |

Each marker has its own icon color picker, which is hidden while the marker is **Off**. The active respawn and the run-back threshold stay on the radar beyond its range, pinned to the edge in their direction the way player tags are. All four respawn markers are never hidden for being above or below you.

### Safe Route Controls

The **Safe route (requires SafeRoute)** tab controls markers mirrored from the [SafeRoute](#saferoute) mod. Without that mod installed and enabled, these settings have no effect. Radar never changes SafeRoute's settings itself.

| Option | Modes / default | What it controls |
| --- | --- | --- |
| Icon size (%) | Slider, default **100%** | Resizes both route markers together. |
| Safe route | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | The road the mission keeps at a branching path, from SafeRoute's **SAFE ROUTE** marker. |
| Wrong way | **Icon only**, **Icon + Distance m**, **Off**. Default: **Icon only**. | The roads the mission does not keep, from SafeRoute's **WRONG WAY** markers. Needs SafeRoute's **Mark wrong roads** setting. |

Each marker has its own icon, frame and backplate color pickers, which are hidden while the marker is **Off**. The frame starts in the marker color and the backplate in the near-black of the mission objective backplate, and neither is shared with the mission objective markers. Both markers follow the normal radar range and are never hidden for being above or below you. SafeRoute's guide dots are not shown on the radar.

### Positioning and Toggle Use

- Use **Toggle radar on or off** for quick in-mission HUD control, or the per-mode enable toggles if you want Radar active only in selected activities.
- Use **Toggle overview mode** when you need a temporary centered tactical scan without changing your normal anchored radar placement.
- Use **Radar zoom in**, **Radar zoom out**, and **Reset radar zoom** in overview mode to control the overview scale. Hold **Radar zoom modifier** to apply those same zoom controls to the normal radar instead.
- Use **Radar anchor**, **Horizontal offset**, and **Vertical offset** for stable placement, then fine-tune with the movement keybinds and **Steps per input**.
- Standard placement stays clamped to the visible UI space, while **Allow unrestricted radar positioning** is available for ultrawide or advanced layouts.
- Radar follows the game's **HUD scale**: below 100% the radar, its markers and its texts get smaller, positions still count from the real screen corners, and the overview keeps filling the screen.

### Marker Rules

- **Enemies**, **teammates**, **player companions**, and **player smart tags** each use their own display rules and settings. Teammates also have a **Teammate marker range** mode, an optional **Teammate state icons** override for disabled, rescue, luggable, and dead states, and an optional coherency annotation built from the game's own interaction marker backplate, ring and flash. The local **center dot** has its own toggle and always keeps its normal dot icon.
- Companion markers use their owning player's slot color, as the game's own companion nameplates do, so mods that recolor players recolor their companions too. Player markers take priority over following companions at the same position, while Servo Skulls performing an active task and Cyber Mastiffs pinning an enemy are drawn above the assisted or disabled unit. **Companion marker range** lets companions follow the normal radar range or stay visible at any distance, as **Teammate marker range** does for teammates.
- Following Servo Skulls are hidden when they are very close to their visible owner marker. Hacking, reviving, and active Purgator/Flamer skulls remain visible near their owner.
- While a Cyber Mastiff is mauling an enemy that uses Darktide's actual companion-disable behavior, that enemy's icon and background are made transparent so the Mastiff remains readable, the enemy shows neither its facing arrow nor the [threat awareness](#enemy-threat-awareness) backplate and frame, and the Mastiff hides its own facing arrow until it lets go; enabled enemy marker brackets remain visible.
- A Cyber Mastiff on its target, within 2 m of it, stays on the radar however far away. An enemy you send it after with an attack order stays pinned to the radar's edge while **Tagged enemies only** or **Ability-marked enemies** is on, since the order tags and outlines it, and the mastiff stays there with it, drawn over the enemy's cleared marker.
- Supported enemies can also be surfaced through active ability-mark or smart-tag outline states when **Ability-marked enemies** is enabled.
- **Tagged enemies only** and **Tagged items only** restrict visibility to actively tagged targets, and those tagged targets ignore the usual radar range limit while the tag remains active.
- Supported item markers and enemy markers from enabled enemy categories can show vertical **up** and **down** arrows. They use the shared vertical arrow range and shared vertical hide threshold, while nearby highlight brackets and optional distance text remain item-focused presentation features.
- Every marker category, enemies, teammates, companions and tags included, fades with its height difference from you while its **Fade … by height** toggle is on, independently of vertical arrows and of the vertical hide threshold. See [Elevation fading](#elevation-fading).
- Medicae Stations and deployed Ammo Crates can show their remaining team-resource charges as a small top-right number. If **Show distance on radar markers** is enabled for the same marker group, the distance remains below the icon.
- Medicae Stations use the normal green marker while powered and usable. Unpowered stations with a missing battery use a light grey marker. Depleted stations without remaining charges follow the game's normal marker visibility.
- Deployed Medical Crates include a circular healing-radius indicator that scales with the configured radar range. The ring is hidden when the full radius would extend outside the radar bounds.
- The Hive Scum's Stimm Supply carries the same smart tag target type as a Medical Crate but gets its own marker, setting, and color, with a 4 m effect-radius ring drawn the same way.
- Event-related markers use elevated marker priority so event objectives stay visible when dense enemy markers are nearby.
- **Expedition POIs**, **environment markers**, and **tech-remnant clusters** follow their own category-specific rules so outdated markers clear correctly and context-sensitive markers only appear when relevant.
- Expedition POIs can be shown as **Icon only**, **Icon + Distance m**, or **Off** per category. Existing boolean settings migrate to **Icon only** for enabled markers and **Off** for disabled markers.
- Player-marked Expedition navigation POIs use a segmented ring with up to four player-slot colors. One marker fills the ring; multiple markers divide it into equal sections.
- Expedition section filtering also handles **Deadsider Sanctuary** transitions. Store fixtures and sanctuary-only markers are cleared when moving back into open expedition zones, while active player-dropped Tech-Remnants remain eligible for radar display.

## Target Markers

The legend below follows the option groups exposed by `Radar_data.lua`. Enemy markers are listed in the same gameplay-oriented order used by the enemy settings: bosses, horde, common, shooters, elites, specialists, and misc. Each enemy category can also enable vertical **up** and **down** arrows independently. The preview tiles were generated from the included `doc/img` assets and the default ARGB values used by the HUD presentations.

### Ability outline and smart-tag examples

These examples show supported outline states that can optionally count as radar-visible enemy targets when **Ability-marked enemies** is enabled.

| Preview | Source | Notes                                                                                                                            |
| --- | --- |----------------------------------------------------------------------------------------------------------------------------------|
| <img src="doc/img/adamant_mark_target.png" width="80" alt="Adamant marked target outline" /> | Adamant mark target | Example of Arbitrator's "Execution Order" target outline.                                                                        |
| <img src="doc/img/adamant_smart_tag.png" width="80" alt="Companion order target outline" /> | Companion order target | Example of a Cyber Mastiff or Servo Skull attack order outline state.                                                            |
| <img src="doc/img/broker_proximity_target.png" width="80" alt="Broker proximity target outline" /> | Broker proximity target | Example of a Hive Scum's "Enhanced Desperado" outline state.                                                                     |
| <img src="doc/img/psyker_marked_target.png" width="80" alt="Psyker marked target outline" /> | Psyker marked target | Example of a Psyker's "Disrupt Destiny" effect.                                                                                  |
| <img src="doc/img/veteran_smart_tag.png" width="80" alt="Veteran smart tag outline" /> | Veteran smart tag | Example of a Veteran's "Focus Target!" outline state, which the Sister Novitiate's double tag uses too.                          |
| <img src="doc/img/veteran_special_target.png" width="80" alt="Veteran special target outline" /> | Veteran special target | Example of a Veteran's "Executioner's Stance" outline state, with local-owning-context gating to avoid unrelated shared outlines. |

### High-Priority Enemies

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/enemy_daemonhost.png"  width="80" alt="Daemonhost marker" /> | Daemonhost | Separate presentation under the **Monstrosities** toggle. It uses the boss marker style settings, but does **not** show boss distance text. |
| <img src="doc/img/enemy_monstrosity.png"  width="80" alt="Monstrosity marker" /> | Monstrosities | Covers the generic monstrosity presentation used for Beast of Nurgle, Plague Ogryn, Chaos Spawn and Ogryn Houndmaster. **Boss marker range** can be set to **Normal** or **Infinite**, and optional boss distance text is supported. |
| <img src="doc/img/enemy_captain.png"  width="80" alt="Captain marker" /> | Captains | Red danger marker with bracket accent in marked mode. |
| <img src="doc/img/enemy_karnak_twin.png"  width="80" alt="Karnak Twins marker" /> | Karnak Twins | Dedicated presentation for the twins. |
| <img src="doc/img/enemy_renegade_wizard.png"  width="80" alt="Rodin Karnak marker" /> | Rodin Karnak | Rodin Karnak, Prophet of Decay, the boss of Spillway, with an emblem of his own under his own **Icon** / **Off** toggle. He uses the boss marker style, range, distance text, icon size and colors like the Monstrosities, Captains and Karnak Twins; his skull has a color of its own, white by default. |

Display style example for boss and enemy markers:

<p>
  <img src="doc/img/enemy_icon_only_sample.png"  width="80" alt="Enemy icon only example" />
  <img src="doc/img/enemy_monstrosity.png"  width="80" alt="Enemy marked icon example" />
</p>

Left: **Icon only**. Right: **Marked icon**.

**Marked icon** adds brackets around the marker. The filled disc behind the icon belongs to both styles; every enemy but the bosses and hordes has one.

To show the icons without the disc, set the **A** channel of **Enemy background color** under **Global enemy settings** to **0**. It applies to all of these enemies at once. With [threat awareness](#enemy-threat-awareness) on, their backplates take the same color, so they turn transparent too and only the frame stays around the icon.

### Horde Enemies

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/horde.png"  width="80" alt="Horde enemy marker" /> | Horde enemies | Shared horde presentation used for Groaners, Moebian 21st infantry, Poxwalkers, lesser mutated poxwalkers, mutated poxwalkers, and related horde-only infected. Horde enemies use a single **Icon** / **Off** setting plus the **Horde enemy icon size** slider. |

### Common Enemies

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/cultist_melee.png"  width="80" alt="Dreg Bruiser marker" /> | Dreg Bruiser | Individual common enemy display-style dropdown. |
| <img src="doc/img/renegade_melee.png"  width="80" alt="Scab Bruiser marker" /> | Scab Bruiser | Individual common enemy display-style dropdown. |
| <img src="doc/img/cultist_vanguard.png"  width="80" alt="Dreg Vanguard marker" /> | Dreg Vanguard | Shield-melee common enemy with an independent display-style dropdown and Dreg coloring. |
| <img src="doc/img/renegade_vanguard.png"  width="80" alt="Scab Vanguard marker" /> | Scab Vanguard | Shield-melee common enemy with an independent display-style dropdown and Scab coloring. |

### Shooter Enemies

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/cultist_assault.png"  width="80" alt="Dreg Stalker marker" /> | Dreg Stalker | Individual shooter enemy display-style dropdown. |
| <img src="doc/img/renegade_assault.png"  width="80" alt="Scab Stalker marker" /> | Scab Stalker | Individual shooter enemy display-style dropdown. |
| <img src="doc/img/renegade_rifleman.png"  width="80" alt="Scab Shooter marker" /> | Scab Shooter | Individual shooter enemy display-style dropdown. |

### Elite Enemies

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/cultist_gunner.png"  width="80" alt="Dreg Gunner marker" /> | Dreg Gunner | Individual elite enemy toggle. |
| <img src="doc/img/cultist_berzerker.png"  width="80" alt="Dreg Rager marker" /> | Dreg Rager | Individual elite enemy toggle. |
| <img src="doc/img/cultist_shocktrooper.png"  width="80" alt="Dreg Shotgunner marker" /> | Dreg Shotgunner | Individual elite enemy toggle. |
| <img src="doc/img/renegade_gunner.png"  width="80" alt="Scab Gunner marker" /> | Scab Gunner | Individual elite enemy toggle. |
| <img src="doc/img/renegade_radio_operator.png"  width="80" alt="Scab Gunner mutator variant marker" /> | Scab Gunner, mutator variant | Uses the same toggle and scale settings as **Scab Gunner**. |
| <img src="doc/img/renegade_executor.png"  width="80" alt="Scab Mauler marker" /> | Scab Mauler | Individual elite enemy toggle. |
| <img src="doc/img/renegade_plasma_gunner.png"  width="80" alt="Scab Plasma Gunner marker" /> | Scab Plasma Gunner | Individual elite enemy toggle. |
| <img src="doc/img/renegade_berzerker.png"  width="80" alt="Scab Rager marker" /> | Scab Rager | Individual elite enemy toggle. |
| <img src="doc/img/renegade_shocktrooper.png"  width="80" alt="Scab Shotgunner marker" /> | Scab Shotgunner | Individual elite enemy toggle. |
| <img src="doc/img/chaos_ogryn_bulwark.png"  width="80" alt="Ogryn Bulwark marker" /> | Ogryn - Bulwark | Individual elite enemy toggle. |
| <img src="doc/img/chaos_ogryn_executor.png"  width="80" alt="Ogryn Crusher marker" /> | Ogryn - Crusher | Individual elite enemy toggle. |
| <img src="doc/img/chaos_ogryn_gunner.png"  width="80" alt="Ogryn Reaper marker" /> | Ogryn - Reaper | Individual elite enemy toggle. |

### Specialists

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/renegade_grenadier.png"  width="80" alt="Scab Bomber marker" /> | Scab Bomber | Individual specialist toggle. |
| <img src="doc/img/cultist_grenadier.png"  width="80" alt="Dreg Tox Bomber marker" /> | Dreg Tox Bomber | Individual specialist toggle. |
| <img src="doc/img/renegade_flamer.png"  width="80" alt="Scab Flamer marker" /> | Scab Flamer | Individual specialist toggle. |
| <img src="doc/img/renegade_flamer_mutator.png"  width="80" alt="Scab Flamer mutator variant marker" /> | Scab Flamer, mutator variant | Uses the same toggle and scale settings as **Scab Flamer**. |
| <img src="doc/img/cultist_flamer.png"  width="80" alt="Dreg Tox Flamer marker" /> | Dreg Tox Flamer | Individual specialist toggle. |
| <img src="doc/img/cultist_mutant.png"  width="80" alt="Mutant marker" /> | Mutant | Individual specialist toggle. |
| <img src="doc/img/chaos_hound.png"  width="80" alt="Pox Hound marker" /> | Pox Hound | Individual specialist toggle. |
| <img src="doc/img/chaos_hound_mutator.png"  width="80" alt="Pox Hound mutator variant marker" /> | Pox Hound, mutator variant | Uses the same toggle and scale settings as **Pox Hound**. |
| <img src="doc/img/chaos_armored_hound.png"  width="80" alt="Armored Pox Hound marker" /> | Armored Pox Hound | Individual specialist toggle. |
| <img src="doc/img/chaos_poxwalker_bomber.png"  width="80" alt="Poxburster marker" /> | Poxburster | Individual specialist toggle. The default display style is **Marked icon**. |
| <img src="doc/img/chaos_poxwalker_spewer.png"  width="80" alt="Poxwalker Spewer marker" /> | Poxwalker Spewer | Individual specialist toggle, with a color of its own that starts as the Poxburster's default Tox green. The game spawns it only through a Havoc condition. |
| <img src="doc/img/renegade_sniper.png"  width="80" alt="Sniper marker" /> | Sniper | Individual specialist toggle. |
| <img src="doc/img/renegade_netgunner.png"  width="80" alt="Trapper marker" /> | Trapper | Individual specialist toggle. |

Poxburster style example:

<p>
  <img src="doc/img/chaos_poxwalker_bomber.png"  width="80" alt="Poxburster icon only example" />
  <img src="doc/img/chaos_poxwalker_bomber_marked.png"  width="80" alt="Poxburster marked icon example" />
</p>

Left: **Icon only**. Right: **Marked icon**.

### Misc Enemies

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/chaos_ritualist.png"  width="80" alt="Ritualist marker" /> | Ritualist | Dedicated misc enemy toggle with its own **Misc enemy icon size** slider. |

### Teammates

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/player_teammate_sample.png"  width="80" alt="Teammate marker sample" /> | Teammates | Uses class icons, colored by teammate slot at runtime. **Teammate marker style** shows them as **Icon only**, **Marked icon**, **Dot only**, or **Marked dot**, or turns them **Off**. Optional contextual state icons replace the selected marker while a teammate is disabled, needs rescue, carries a luggable, or is dead. With **Teammate coherency** on, every style draws the teammate on a black backplate inside a frame. The frame takes the teammate's color while that teammate is in coherency with you and turns the near-white **Frame color** of the objective frames while they are out of coherency, dead or hogtied, as the team panel shows it. A short flash marks the change: green and growing outward when coherency is gained, red and shrinking inward when it is lost, so the direction also reads without telling the colors apart. These are the backplate, ring and tag flash of the game's own interaction markers. A player color too dark to read on the backplate, which mods such as ColorSelection allow, is lightened just enough to stay readable. **Teammate marker range** can be set to **Normal** or **Infinite**, and teammate visibility can be toggled independently from the unchanged local player center dot. |

Display style example for teammate markers:

<p>
  <img src="doc/img/player_teammate_icon_only_sample.png"  width="80" alt="Teammate icon only example" />
  <img src="doc/img/player_teammate_sample.png"  width="80" alt="Teammate marked icon example" />
  <img src="doc/img/player_teammate_dot_only_sample.png"  width="80" alt="Teammate dot only example" />
  <img src="doc/img/player_teammate_marked_dot_sample.png"  width="80" alt="Teammate marked dot example" />
</p>

Left to right:
- **Icon only**
- **Marked icon**
- **Dot only**
- **Marked dot**

Teammate coherency examples:

<p>
  <img src="doc/img/player_teammate_coherency_sample.png" width="80" alt="Teammate in coherency, its frame in its slot color" />
  <img src="doc/img/player_teammate_coherency_out_sample.png" width="80" alt="Teammate out of coherency, its frame in the Frame color" />
  <img src="doc/img/player_teammate_coherency_gained.gif" width="80" alt="Green flash growing outward as a teammate gains coherency" />
  <img src="doc/img/player_teammate_coherency_lost.gif" width="80" alt="Red flash shrinking inward as a teammate loses coherency" />
</p>

From left to right: **In coherency**, **Out of coherency**, **Coherency gained**, **Coherency lost**. The arrows beside them show the [facing direction](#facing-direction).

Contextual state icon examples:

<p>
  <img src="doc/img/player_state_disabled.png" width="80" alt="Disabled or captured teammate state icon" />
  <img src="doc/img/player_state_rescue.png" width="80" alt="Teammate requires rescue state icon" />
  <img src="doc/img/player_state_luggable.png" width="80" alt="Teammate carrying a luggable state icon" />
  <img src="doc/img/player_state_dead.png" width="80" alt="Dead teammate state icon" />
</p>

From left to right: **Disabled or captured**, **Requires rescue**, **Carrying a luggable**, **Dead**. Each icon retains the teammate's assigned radar color.

Supported class icon mappings in the HUD:

<p>
  <img src="doc/img/player_veteran.png" width="48" alt="Veteran teammate class icon" />
  <img src="doc/img/player_zealot.png" width="48" alt="Zealot teammate class icon" />
  <img src="doc/img/player_psyker.png" width="48" alt="Psyker teammate class icon" />
  <img src="doc/img/player_ogryn.png" width="48" alt="Ogryn teammate class icon" />
  <img src="doc/img/player_adamant.png" width="48" alt="Arbitrator teammate class icon" />
  <img src="doc/img/player_broker.png" width="48" alt="Hive Scum teammate class icon" />
  <img src="doc/img/player_cryptic.png" width="48" alt="Skitarii teammate class icon" />
  <img src="doc/img/player_dauntless.png" width="48" alt="Sister Novitiate teammate class icon" />
</p>

From left to right: **Veteran**, **Zealot**, **Psyker**, **Ogryn**, **Arbitrator**, **Hive Scum**, **Skitarii**, **Sister Novitiate**.

### Player Companions

Radar detects friendly companions belonging to the local player and teammates. Their base marker uses the owning player's slot color, the same color as that player's marker and as the game's companion nameplate, so each companion is easy to associate with its owner.

| Preview | Companion | Notes |
| --- | --- | --- |
| <img src="doc/img/player_companion_cyber_mastiff.png" width="80" alt="Cyber Mastiff companion marker" /> | Cyber Mastiff | Uses Darktide's official companion glyph. When it pins and mauls a disable-capable enemy, it is drawn above that enemy; the enemy icon and background become transparent while any enabled marker brackets remain visible, and the enemy shows neither its facing arrow nor, when its category shows [threat awareness](#enemy-threat-awareness), its backplate and frame, which would cross the mastiff's own coherency frame, and the mastiff hides its own facing arrow until it lets go. On its target, the mastiff stays on the radar however far away, so it stays on an enemy that a tag keeps at the radar's edge. With **Cyber Mastiff coherency** on, a mastiff whose owner has the **Part of the Squad** aura sits on the teammate coherency backplate inside a frame, in the owner's color while the mastiff counts towards your coherency and in the **Frame color** while it does not, and flashes on a change as teammates do. The game counts it once it is chained to you, directly or through a teammate. |
| <img src="doc/img/player_companion_servo_skull.png" width="80" alt="Default Servo Skull companion marker" /> | Default / Hack Servo Skull | Uses the normal Servo Skull base marker. While actively solving a hacking puzzle, it adds a white auspex annotation and remains visible near its owner. |
| <img src="doc/img/player_companion_medicae_servo_skull.png" width="80" alt="Medicae Servo Skull companion marker" /> | Medicae Servo Skull | Adds a green medkit annotation. It remains visible and is drawn above the player it is actively reviving. |
| <img src="doc/img/player_companion_purgator_servo_skull.png" width="80" alt="Purgator Flamer Servo Skull companion marker" /> | Purgator / Flamer Servo Skull | Adds an orange flame annotation and remains visible near its owner while its flamethrower action is active. |

Cyber Mastiff coherency and facing example:

<p>
  <img src="doc/img/player_companion_cyber_mastiff_coherency.png" width="80" alt="Cyber Mastiff in coherency, its frame in its owner's slot color" />
  <img src="doc/img/player_companion_cyber_mastiff_facing.png" width="80" alt="Cyber Mastiff in coherency with its facing arrow" />
</p>

Left: **Cyber Mastiff coherency**, in its owner's color while it counts towards your coherency. Right: the same mastiff with **Cyber Mastiff facing direction**.

Companion marker size is controlled by the **Icon size (%)** slider of the **Player Companions** group, with **100%** as the default. **Show Cyber Mastiff** and **Show Servo Skulls** control the two companion families independently.

### Player Tags

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/player_tag_enemy_marked.png" width="80" alt="Enemy player tag marker" /> | Enemy | Radar support for enemy callout tags. Uses the dedicated **Player tag style** setting and can optionally show distance text. |
| <img src="doc/img/player_tag_go_there_marked.png" width="80" alt="Go there player tag marker" /> | Go There | Radar support for movement and positioning callouts placed by players. |
| <img src="doc/img/player_tag_look_there_marked.png" width="80" alt="Look there player tag marker" /> | Look There | Radar support for attention and look-here callouts placed by players. |

Display style example for player tags:

| Tag | Icon only | Marked icon |
| --- | --- | --- |
| Enemy | <img src="doc/img/player_tag_enemy.png" width="80" alt="Enemy player tag icon only" /> | <img src="doc/img/player_tag_enemy_marked.png" width="80" alt="Enemy player tag marked icon" /> |
| Go There | <img src="doc/img/player_tag_go_there.png" width="80" alt="Go there player tag icon only" /> | <img src="doc/img/player_tag_go_there_marked.png" width="80" alt="Go there player tag marked icon" /> |
| Look There | <img src="doc/img/player_tag_look_there.png" width="80" alt="Look there player tag icon only" /> | <img src="doc/img/player_tag_look_there_marked.png" width="80" alt="Look there player tag marked icon" /> |

Player tags intentionally stay flatter and cleaner than supported item markers. They do not use the item-style elevation arrow presentation.

### Common Pickups

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/crate_unknown.png"  width="80" alt="Crate marker" /> | Crates | Supports **Artwork**, **Icon**, and **Off**. Artwork keeps the pickup art, icon mode uses a simplified loot icon. |
| <img src="doc/img/pickup_ammo_small.png"  width="80" alt="Ammo tin marker" /> | Ammo Tin | Small ammo pickup, recolored with an ammo-specific yellow. |
| <img src="doc/img/pickup_ammo_big.png"  width="80" alt="Ammo stash marker" /> | Ammo Stash | Large ammo pickup, recolored with an ammo-specific yellow. |
| <img src="doc/img/pickup_grenade.png"  width="80" alt="Grenade marker" /> | Grenade | Uses a warm grenade-specific amber tint. |
| <img src="doc/img/pocketable_ammo_crate.png"  width="80" alt="Ammo crate marker" /> | Ammo Crate | Pocketable ammo crate, recolored to match the ammo family. Shows the upgrade icon on its left while Field Improvisation improves it. |
| <img src="doc/img/pocketable_medical_crate.png"  width="80" alt="Medical crate marker" /> | Medical Crate | Pocketable medical crate with a medicae green tint. Shows the upgrade icon on its left while Field Improvisation improves it. |
| <img src="doc/img/pocketable_syringe_ability.png"  width="80" alt="Concentration Stimm marker" /> | Concentration Stimm | Recolored syringe template. |
| <img src="doc/img/pocketable_syringe_corruption.png"  width="80" alt="Med Stimm marker" /> | Med Stimm | Recolored syringe template. |
| <img src="doc/img/pocketable_syringe_power.png"  width="80" alt="Combat Stimm marker" /> | Combat Stimm | Recolored syringe template. |
| <img src="doc/img/pocketable_syringe_speed.png"  width="80" alt="Celerity Stimm marker" /> | Celerity Stimm | Recolored syringe template. |

### Collectable Materials

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/material_diamantine.png"  width="80" alt="Diamantine marker" /> | Diamantine | Supports **Artwork**, **Icon**, and **Off**. Icon mode uses the official Diamantine glyph. |
| <img src="doc/img/material_plasteel.png"  width="80" alt="Plasteel marker" /> | Plasteel | Supports **Artwork**, **Icon**, and **Off**. Icon mode uses the official Plasteel glyph. |

### Primary Objective Items

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/luggable_power_cell_teal.png"  width="80" alt="Power Cell marker" /> | Power Cell | Teal luggable objective marker. |
| <img src="doc/img/luggable_cryonic_rod.png"  width="80" alt="Cryonic Rod marker" /> | Cryonic Rod | Pale ice-blue luggable marker. |
| <img src="doc/img/luggable_moebian_pox_zetaphyte_13_sample.png"  width="80" alt="Moebian Pox Zetaphyte-13 Sample marker" /> | Moebian Pox Zetaphyte-13 Sample | Sickly green luggable marker. |
| <img src="doc/img/luggable_vacuum_capsule.png"  width="80" alt="Vacuum Capsule marker" /> | Vacuum Capsule | Dark steel-grey luggable marker. |
| <img src="doc/img/luggable_special_issue_ammo.png"  width="80" alt="Special Issue Ammo marker" /> | Special Issue Ammo | Olive-green luggable marker. |
| <img src="doc/img/luggable_prismata_crystal_repository.png"  width="80" alt="Prismata Crystal Repository marker" /> | Prismata Crystal Repository | Bright red luggable marker. |
| <img src="doc/img/pickup_mortis_relic.png"  width="80" alt="Mortis Relic marker" /> | Mortis Relic | Recolored device icon. |
| <img src="doc/img/pickup_coordinates_paper.png"  width="80" alt="Coordinates marker" /> | Coordinates | Uses the paper document icon. |

### Secondary Objective Items

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/pocketable_grimoire.png"  width="80" alt="Grimoire marker" /> | Grimoire | Secondary objective pocketable. |
| <img src="doc/img/pocketable_scripture.png"  width="80" alt="Scriptures marker" /> | Scriptures | Secondary objective pocketable. |

### Mission Objective Interactables

| Preview | Marker | Source | Notes |
| --- | --- | --- | --- |
| <img src="doc/img/mission_objective_scanner.png" width="80" alt="Scanner target marker" /> | Scanner targets | Scan zone selection | The Auspex targets the active scan zone selected for this run, dropped individually as each one is scanned. |
| <img src="doc/img/mission_objective_hacking.png" width="80" alt="Hacking terminal marker" /> | Hacking terminals | Decoder device system | Decoder and hacking terminals used for mission progression. Puzzle devices change color with their puzzle state, as shown below. The marker stays until the objective ends. |
| <img src="doc/img/mission_objective_servo_skull.png" width="80" alt="Servo skull objective marker" /> | Servo skull objectives | Servo skull interaction | The mission servo skull while you follow it. |
| <img src="doc/img/mission_objective_growth.png" width="80" alt="Daemonic growth marker" /> | Daemonic growth | Objective target system and growth tentacles | The growth tentacles of a purge event, one marker per tentacle, on every mission that runs the event. Tentacles blocking a Martyr's Skull riddle belong to the riddle instead. Has its own display mode, color and icon. |
| <img src="doc/img/mission_objective_destroy.png" width="80" alt="Target to destroy marker" /> | Targets to destroy | Objective target system | What any other objective marks for destruction, such as ice on machinery, tanks and cogitators. Has its own display mode, icon color, highlight color and icon. |
| <img src="doc/img/mission_objective_other.png" width="80" alt="Other objective interaction marker" /> | Other objective interactions | Objective target system | The remaining interaction points of the active objective, such as switches, buttons, valves and destructible steps, each cleared as it is completed. Also covers containers still holding a luggable objective's cargo, and the sockets for mission cargo other than power cells: vacuum capsules, ammunition canisters, cryonic rods, Moebian samples and the Prismata case. |

Puzzle state colors, shown on a hacking terminal:

<p>
  <img src="doc/img/mission_objective_hacking.png" width="80" alt="Puzzle device not started or solved, in the shared objective tint" />
  <img src="doc/img/mission_objective_hacking_inactive.png" width="80" alt="Puzzle device running with nobody at it, in red" />
  <img src="doc/img/mission_objective_hacking_solving.png" width="80" alt="Puzzle device with a player at it, in yellow" />
</p>

From left to right: **not started or solved**, **running with nobody at it**, **a player at the device**.

Each category has its own icon, drawn inside the diamond frame and backplate the game itself uses around objective markers. That makes the whole family easy to tell apart from enemy markers and standard points of interest at a glance. All six categories share one frame size and default to the vanilla objective marker tint, so the radar reads as the same family as the on-screen HUD marker. Each icon is sized as a proportion of the frame, so it keeps its fit at any icon scale. Each category has its own icon color picker. The frame and its backplate have one shared color each; they default to the vanilla objective tint and to the near-black the game uses behind its own objective markers.

### Expedition POIs

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/expedition_unmarked_xi_2_4x.png" width="48" alt="Expedition unmarked XI 2 marker" /> <img src="doc/img/expedition_unmarked_n_4_4x.png" width="48" alt="Expedition unmarked N 4 marker" /> <img src="doc/img/expedition_unmarked_m_1_4x.png" width="48" alt="Expedition unmarked M 1 marker" /> | Sites of Interest | Unmarked expedition opportunity markers, using scanner-map glyphs with location numbering. |
| <img src="doc/img/expedition_marked_blue_m_1_4x.png" width="48" alt="Site of Interest marked by one player" /> <img src="doc/img/expedition_marked_purple_xi_2_4x.png" width="48" alt="Site of Interest marked by two players" /> <img src="doc/img/expedition_marked_yellow_n_4_4x.png" width="48" alt="Site of Interest marked by three players" /> | Sites of Interest, player-marked | One player fills the ring; additional marking players divide it into equal slot-colored sections. Up to four player colors are supported. |
| <img src="doc/img/expedition_objective_transition.png"  width="80" alt="Expedition transition marker" /> | Deadsider Sanctuaries | Transition marker for sanctuary travel and section movement. |
| <img src="doc/img/expedition_loot_converter.png"  width="80" alt="Expedition loot converter marker" /> | Data Harvesters | Uses the expedition harvester icon and is only shown while inside the sanctuary where the converter is relevant. |
| <img src="doc/img/expedition_objective_main_objective.png"  width="80" alt="Expedition main objective marker" /> | Main Objective | Main expedition objective location marker. |
| <img src="doc/img/expedition_objective_extraction.png"  width="80" alt="Expedition extraction marker" /> | Valkyrie Extraction Zone | Extraction location marker. |
| <img src="doc/img/expedition_objective_arrival.png"  width="80" alt="Expedition arrival marker" /> | Valkyrie Arrival Zone | Arrival location marker. |

These markers are driven by expedition navigation data rather than standard pickup scanning. **Sites of Interest** can appear as unmarked opportunity markers or player-marked variants. Marked navigation POIs use a full player-colored ring for one marker and equal player-slot-colored sections for two to four markers, while the remaining expedition POIs use dedicated objective-style icons. Each POI category supports **Icon only**, **Icon + Distance m**, and **Off**. Sites of Interest default to distance text, while the other POI categories default to icon-only markers. Expedition POIs can optionally ignore the normal radar range limit, are filtered to the currently active expedition section, and clear outdated location markers when the active section or Deadsider Sanctuary state changes.

### Expeditions-Specific Items

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/material_expeditions_currency.png"  width="80" alt="Salvage marker" /> | Salvage | Supports **Artwork**, **Icon**, and **Off**. Artwork uses the salvage item art, icon mode uses a simplified salvage icon. |
| <img src="doc/img/material_expeditions_loot.png"  width="80" alt="Tech-Remnants marker" /> | Tech-Remnants | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/material_expeditions_loot_player_drop.png"  width="80" alt="Dropped Tech-Remnants marker" /> | Dropped Tech-Remnants | Supports **Artwork**, **Icon**, and **Off**. Icon mode uses a red-tinted simplified icon to distinguish dropped loot. |
| <img src="doc/img/luggable_data_reliquary.png"  width="80" alt="Data Reliquary marker" /> | Data Reliquaries | Gold luggable marker. |
| <img src="doc/img/pocketable_landmine_explosive.png"  width="80" alt="Servo-Triggered Mine marker" /> | Servo-Triggered Mine | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_landmine_fire.png"  width="80" alt="Purgation Snare marker" /> | Purgation Snare | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_landmine_shock.png"  width="80" alt="Voltaic Snare marker" /> | Voltaic Snare | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_void_shield.png"  width="80" alt="Void Shell marker" /> | Void Shell | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_airstrike.png"  width="80" alt="Bombing Run Signal Marker marker" /> | Bombing Run Signal Marker | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_artillery_strike.png"  width="80" alt="Artillery Locator Beacon marker" /> | Artillery Locator Beacon | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_big_grenade.png"  width="80" alt="Modified Grenade marker" /> | Modified Grenade | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/pocketable_valkyrie_hover.png"  width="80" alt="Fire-Support Signal Marker marker" /> | Fire-Support Signal Marker | Supports **Artwork**, **Icon**, and **Off**. |
| <img src="doc/img/luggable_promethium_barrel.png"  width="80" alt="Promethium Barrel marker" /> | Promethium Barrel | Orange explosive barrel marker. |
| <img src="doc/img/pickup_large_ammunition_crate.png"  width="80" alt="Large Ammunition Crate marker" /> | Large Ammunition Crate | Large ammo container, recolored to match the ammo family. |
| <img src="doc/img/pocketable_anti_rad_stimm.png"  width="80" alt="Anti-Rad Stimms marker" /> | Anti-Rad Stimms | Uses the expedition time syringe icon. |

### Martyr's Skull Items

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/pickup_martyr_skull.png"  width="80" alt="Martyr's Skull marker" /> | Martyr's Skull | Gold skull marker. |
| <img src="doc/img/martyr_skull_riddle_interactables.png" width="80" alt="Martyr's Skull riddle interactables marker" /> | Riddle Interactables | Gold interaction marker for active Martyr's Skull riddle keys, levers, switches, buttons, and related puzzle controls, and for the growth tentacles blocking Smelter Complex's riddle door. Completed or used steps clear automatically. |
| <img src="doc/img/luggable_power_cell_orange.png"  width="80" alt="Orange Power Cell marker" /> | Power Cell | Orange luggable marker used for the Martyr's Skull group. |

### Environment Markers

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/medicae_station.png"  width="80" alt="Medicae Station marker" /> | Medicae Station | Green medical interaction marker used for medicae stations and equivalent health-station interactions. Can show remaining healing charges as a top-right number. Unpowered stations with a missing battery use a light grey marker. |
| <img src="doc/img/luggable_socket.png"  width="80" alt="Power Socket marker" /> | Power Socket | Yellow power socket marker for luggable socket targets. While you carry a luggable, sockets stay on the radar beyond its range and on any floor. Sockets for mission cargo -- vacuum capsules, ammunition canisters, cryonic rods, Moebian samples, and the Prismata case -- feed the mission's own machinery rather than a power line, so they are drawn as Other objective interactions instead. |
| <img src="doc/img/heretic_idol.png"  width="80" alt="Heretical Idol marker" /> | Heretical Idol | Sickly green idol marker shown while the idol is still active. Active idols now appear reliably on the radar. |
| <img src="doc/img/hazard_explosive_barrel.png"  width="80" alt="Explosive Barrel marker" /> | Explosive Barrel | Tan hazard marker for static explosive barrels. Supports **Icon only**, **Icon + Distance m**, and **Off**. Flashes yellow while triggered, until it blows. |
| <img src="doc/img/hazard_fire_barrel.png"  width="80" alt="Fire Barrel marker" /> | Fire Barrel | Orange hazard marker for static fire/promethium barrels. Supports **Icon only**, **Icon + Distance m**, and **Off**. Flashes yellow while triggered, until it blows. |

### Deployed Items

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/pickup_ammo_cache_deployable.png"  width="80" alt="Deployable ammo crate marker" /> | Ammo Crate | Ammo-yellow deployable ammo crate marker. Can show remaining resupply charges as a top-right number, and the upgrade icon on its left while Field Improvisation improves it. |
| <img src="doc/img/pickup_medkit.png"  width="80" alt="Deployable medical crate marker" /> | Medical Crate | Green deployable medical crate marker with a circular healing-radius indicator that scales with radar range. A crate placed improved shows the upgrade icon on its left. |
| <img src="doc/img/broker_stimm_field_crate_deployable.png"  width="80" alt="Deployed Stimm Supply marker" /> | Stimm Supply | Purple Hive Scum Stimm Supply marker with a circular 4 m effect-radius indicator that scales with radar range. |

### Event-Related Items

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/material_skulls_live_event_small.png"  width="80" alt="Tainted Skull artwork marker" /> | Tainted Skulls | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the skull live-event pickup art; icon mode uses the green skull marker. |
| <img src="doc/img/dark_rites_totem.png"  width="80" alt="Dark Rites Totem marker" /> | Dark Rites Totems | Green heretics icon marker for destroyable Dark Rites ritual totems. |
| <img src="doc/img/dark_rites_servo_skull.png"  width="80" alt="Dark Rites Servo Skull marker" /> | Dark Rites Servo Skulls | Green ability icon marker for spawned Dark Rites servo skull objective interactables. |
| <img src="doc/img/pocketable_corrupted_auspex_scanner.png"  width="80" alt="Tainted Communications Device marker" /> | Tainted Communications Device | Orange auspex scanner marker. |
| <img src="doc/img/material_saints_live_event_small.png"  width="80" alt="Small Holy Relic artwork marker" /> | Holy Relics, Small | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the small relic pickup art. |
| <img src="doc/img/material_saints_live_event_medium.png"  width="80" alt="Medium Holy Relic artwork marker" /> | Holy Relics, Medium | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the medium relic pickup art. |
| <img src="doc/img/material_saints_live_event_large.png"  width="80" alt="Large Holy Relic artwork marker" /> | Holy Relics, Large | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the large relic pickup art. |
| <img src="doc/img/material_leftover_live_event_small.png"  width="80" alt="Small Heretical Artifact artwork marker" /> | Heretical Artifacts, Small | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the small artifact pickup art. |
| <img src="doc/img/material_leftover_live_event_medium.png"  width="80" alt="Medium Heretical Artifact artwork marker" /> | Heretical Artifacts, Medium | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the medium artifact pickup art. |
| <img src="doc/img/material_leftover_live_event_large.png"  width="80" alt="Large Heretical Artifact artwork marker" /> | Heretical Artifacts, Large | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the large artifact pickup art. |
| <img src="doc/img/pickup_stolen_rations_small.png"  width="80" alt="Small Stolen Rations artwork marker" /> | Stolen Rations, Small | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the small rations pickup art. |
| <img src="doc/img/pickup_stolen_rations_medium.png"  width="80" alt="Medium Stolen Rations artwork marker" /> | Stolen Rations, Medium | Supports **Artwork**, **Icon**, and **Off**. Artwork mode uses the medium rations pickup art. |
| <img src="doc/img/pickup_stolen_rations.png"  width="80" alt="Stolen Rations icon marker" /> | Stolen Rations, Icon mode | Green crate icon shared by both sizes. |
| <img src="doc/img/saints_grudge_shrine.png"  width="80" alt="Shrine of Saint Messelina marker" /> | Shrines of Saint Messelina | Gold horde mission icon marker for the shrines of the Defend the Faithful live event, where the game placed each shrine. |

<p>
  <img src="doc/img/radar_saints_grudge_shrine_area.gif" width="320" alt="A Shrine of Saint Messelina with its gold Zeal Of The Faithful area cut to the floor around walls and pillars while its boss fights inside it, then the shrine, the boss and the area gone from the radar" />
</p>

The end of a shrine's fight, with the default colors: the **Zeal Of The Faithful area** in gold around the shrine, cut to the floor around its walls and pillars, and the boss its prayer brought fighting inside it. Once the boss is dead, the shrine and its area leave the radar.

### Respawn Markers

These markers only appear while the [Respawn Rewind](#respawn-rewind) mod is installed, enabled and publishing the corresponding marker. They use Darktide's respawn point glyph (`U+E005`) and run-back point glyph (`U+E007`). The default colors start from the colors Respawn Rewind uses for its own markers, and from then on they are ordinary Radar color settings.

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/respawn_active.png" width="80" alt="Active respawn marker" /> | Active respawn | Where a dead teammate will respawn. Stays on the radar beyond its range, pinned to the edge. Survives the marker limit ahead of event markers, bosses and every other enemy or pickup; only player-dropped Tech-Remnants rank higher. |
| <img src="doc/img/respawn_runback.png" width="80" alt="Run-back threshold marker" /> | Run-back threshold | The line the team has to stay behind. Can show Respawn Rewind's team offset instead of a distance. Stays on the radar beyond its range and ranks just below the active respawn. |
| | Practice respawn points | The respawn glyph at a smaller size, in grey-blue. Off by default, and overview-only by default. |
| | Practice thresholds | The run-back glyph at a smaller size, in grey. Off by default, and overview-only by default. |

### Safe Route Markers

These markers only appear while the [SafeRoute](#saferoute) mod is installed, enabled and publishing its route markers, which it does on missions whose main path has branching roads, such as Spillway. They are drawn the way SafeRoute draws its own markers in the world: the location or attention icon inside the diamond objective frame, on the objective backplate. Unlike the mission objective markers, whose frame and backplate keep one shared color each, every SafeRoute marker has its own frame and backplate color. The frame defaults to the marker color, so frame and icon are both green or both red, and the backplate to the near-black of the mission objective backplate (`(235, 16, 18, 20)`). The default colors are SafeRoute's green and red, and from then on they are ordinary Radar color settings.

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/saferoute_safe.png" width="80" alt="Safe route marker" /> | Safe route | Green frame and location icon on the road the mission keeps. Survives the marker limit ahead of bosses and every other enemy or pickup; live-event and respawn markers rank higher. |
| <img src="doc/img/saferoute_wrong.png" width="80" alt="Wrong way marker" /> | Wrong way | Red frame and attention icon on every road the mission does not keep. Ranks just below the safe route. |

### Debug Marker

| Preview | Marker | Notes |
| --- | --- | --- |
| <img src="doc/img/pickup_unknown.png"  width="80" alt="Unknown pickup marker" /> | Unknown pickups | Optional fallback marker used when debug discovery is enabled. |

## Display Modes and Color Rules

The readme preview icons follow the default HUD presentations used by the mod. Most fixed marker and Radar UI colors are configurable in the mod options through native DMF ARGB color pickers:

- **A** controls the alpha channel (opacity).
- **R**, **G**, and **B** control the color channels.
- Colors customized with the four separate ARGB sliders of earlier Radar versions are carried over automatically.

The ARGB values listed below are the default values used after a fresh install or reset to defaults. Changing a color picker changes the rendered Radar colors without editing the source.

### Configurable color groups

Color pickers are placed with the setting they affect. A color that belongs to a single marker is shown under that marker and hidden while the marker is **Off**. Colors shared by several markers, such as the boss colors and the Martyr's Skull colors, stay visible:

| Area | Examples |
| --- | --- |
| Radar Colors | Radar background, outline, guides, Auspex layers, marker text, vertical arrows, and overview legend indicators |
| Marker icon colors | Pickup, objective, expedition, event, enemy, and other icon-mode marker colors |
| Marker background colors | The disc behind every enemy icon but the bosses and hordes, in both display styles, and the enemy and boss bracket colors |
| Threat awareness colors | The neutral and targeting frame, backplate and acquisition flash colors every enemy category with threat awareness shares |
| Nearby highlight colors | Per-marker highlight colors for marker groups that support nearby screen-space highlights |

Artwork mode uses original item artwork and is not tinted by these colors. Player teammate markers, player companions, and the local player center dot use runtime player/HUD colors instead of fixed configurable marker colors.

### Artwork mode

Artwork mode keeps the original item artwork for supported markers. This is the default mode for all markers that support the new display dropdowns.

Examples:
- Crates use the pickup artwork tile.
- Diamantine, Plasteel, Salvage, Tech-Remnants, and Dropped Tech-Remnants keep their resource artwork.
- Expeditions pocketables such as Void Shell, the landmines, and the strike markers keep their existing item artwork.
- Tainted Skulls, Holy Relics, Heretical Artifacts, and Stolen Rations use live-event artwork. Holy Relics and Heretical Artifacts resolve small, medium, and large pickup art from the actual pickup name, and Stolen Rations resolves small and medium. The Stolen Rations art is currently missing from the game (see [Notes](#notes)).

### Icon mode

Icon mode swaps supported markers to simplified HUD icon materials with configurable ARGB colors, or to a Darktide glyph where the game provides one. The table lists the default ARGB values.

| Marker family | Icon material | ARGB |
| --- | --- | --- |
| Crates | `content/ui/materials/icons/generic/loot` | `(255, 225, 200, 136)` |
| Diamantine | Darktide glyph `U+E02C` | `(255, 70, 130, 220)` |
| Plasteel | Darktide glyph `U+E02D` | `(255, 130, 135, 140)` |
| Salvage | `content/ui/materials/hud/interactions/icons/expeditions_salvage` | `(255, 120, 160, 140)` |
| Tech-Remnants | `content/ui/materials/hud/interactions/icons/expeditions_loot` | `(255, 192, 160, 0)` |
| Dropped Tech-Remnants | `content/ui/materials/hud/interactions/icons/expeditions_loot` | `(220, 255, 0, 0)` |
| Bombing Run Signal Marker | `content/ui/materials/hud/interactions/icons/valkyrie_payload` | `(255, 95, 125, 70)` |
| Artillery Locator Beacon | `content/ui/materials/hud/interactions/icons/artillery_strike` | `(255, 95, 125, 70)` |
| Modified Grenade | `content/ui/materials/hud/interactions/icons/big_fn_grenade` | `(255, 205, 156, 77)` |
| Fire-Support Signal Marker | `content/ui/materials/hud/interactions/icons/valkyrie_hover` | `(255, 95, 125, 70)` |
| Servo-Triggered Mine | `content/ui/materials/hud/interactions/icons/landmine_explosive` | `(255, 205, 156, 77)` |
| Purgation Snare | `content/ui/materials/hud/interactions/icons/landmine_fire` | `(255, 255, 110, 0)` |
| Voltaic Snare | `content/ui/materials/hud/interactions/icons/landmine_shock` | `(255, 80, 160, 255)` |
| Void Shell | `content/ui/materials/hud/interactions/icons/void_shield` | `(255, 181, 166, 66)` |
| Tainted Skulls | `content/ui/materials/hud/interactions/icons/enemy` | `(255, 150, 190, 60)` |
| Holy Relics | `content/ui/materials/icons/circumstances/live_event_01` | `(255, 192, 160, 0)` |
| Heretical Artifacts | `content/ui/materials/icons/circumstances/live_event_01` | `(255, 150, 190, 60)` |
| Stolen Rations | `content/ui/materials/icons/pickups/default` | `(255, 150, 190, 60)` |

The Diamantine and Plasteel glyphs are drawn through the same glyph text pass as the Cyber Mastiff companion marker, so their size, color, scaling and vertical arrows behave exactly as they did with the old texture.

### Semantic recolors for regular markers

The remaining formerly white pickup icons were recolored so marker families read more clearly at a glance.

| Marker | ARGB | Note |
| --- | --- | --- |
| Ammo Tin | `(255, 240, 210, 80)` | Small ammo pickup |
| Ammo Stash | `(255, 240, 210, 80)` | Large ammo pickup |
| Large Ammunition Crate | `(255, 240, 210, 80)` | Expeditions ammo container |
| Deployable Ammo Crate | `(255, 240, 210, 80)` | Team deployable ammo |
| Deployed Medical Crate | `(255, 38, 205, 26)` | Team deployable healing |
| Deployed Medical Crate Radius Ring | `(140, 38, 205, 26)` | Healing area indicator |
| Deployed Stimm Supply | `(255, 160, 80, 220)` | Hive Scum stimm field |
| Deployed Stimm Supply Radius Ring | `(140, 160, 80, 220)` | Stimm field area indicator |
| Grenade | `(255, 205, 156, 77)` | Grenade pickup |
| Pocketable Ammo Crate | `(255, 240, 210, 80)` | Ammo pickup family tint |
| Pocketable Medical Crate | `(255, 38, 205, 26)` | Medical supply tint |
| Improved Ammo Crate | `(255, 255, 240, 150)` | Field Improvisation, in the color modes of Improved crates |
| Improved Medical Crate | `(255, 160, 255, 140)` | Field Improvisation, in the color modes of Improved crates |
| Medicae Station | `(255, 38, 205, 26)` | Environment medical interaction |
| Unpowered Medicae Station | `(255, 190, 190, 190)` | Missing battery / chargeable health station state |
| Power Socket | `(255, 255, 245, 80)` | Environment power interaction |
| Heretical Idol | `(255, 150, 190, 60)` | Environment idol marker |
| Explosive Barrel | `(255, 205, 156, 77)` | Environment explosive hazard marker |
| Fire Barrel | `(255, 255, 110, 0)` | Environment fire hazard marker |

### Other recolored template families

| Base template | Variants in this readme | ARGB colors |
| --- | --- | --- |
| `content/ui/materials/icons/player_states/lugged` | Data Reliquary, Power Cell, Cryonic Rod, Moebian Pox Zetaphyte-13 Sample, Vacuum Capsule, Special Issue Ammo, Prismata Crystal Repository, Martyr's Skull Power Cell | `(255, 192, 160, 0)`, `(255, 0, 200, 200)`, `(255, 180, 220, 255)`, `(255, 150, 190, 60)`, `(255, 80, 85, 90)`, `(255, 95, 125, 70)`, `(255, 255, 70, 90)`, `(255, 255, 140, 0)` |
| `party_syringe` family | Concentration, Med, Combat, Celerity Stimms | `(255, 230, 192, 13)`, `(255, 38, 205, 26)`, `(255, 205, 51, 26)`, `(255, 0, 127, 218)` |
| Enemy backgrounds and boss brackets | The disc behind every enemy icon but the bosses and hordes, in both display styles, and the brackets of marked bosses | `(220, 255, 0, 0)` |
| Enemy brackets | The brackets of every other marked enemy | `(180, 255, 0, 0)` |
| `content/ui/materials/icons/item_types/devices` | Mortis Relic | `(255, 110, 95, 125)` |
| `content/ui/materials/hud/interactions/icons/barrel_explosive` | Promethium Barrel, Explosive Barrel, Fire Barrel | `(255, 255, 110, 0)`, `(255, 205, 156, 77)`, `(255, 255, 110, 0)` |
| `content/ui/materials/icons/circumstances/live_event_01` | Holy Relics icon mode | `(255, 192, 160, 0)` |
| `content/ui/materials/icons/circumstances/live_event_01` | Heretical Artifacts icon mode | `(255, 150, 190, 60)` |
| `content/ui/materials/hud/interactions/icons/enemy` | Martyr's Skull, Tainted Skulls icon mode | `(255, 255, 215, 0)`, `(255, 150, 190, 60)` |
| `content/ui/materials/icons/achievements/categories/category_heretics` | Dark Rites Totems | `(255, 150, 190, 60)` |
| `content/ui/materials/icons/abilities/default` | Dark Rites Servo Skulls | `(255, 150, 190, 60)` |

### Player companion marker sources

| Marker element | Glyph or material | Color |
| --- | --- | --- |
| Cyber Mastiff | Companion glyph `U+E051` rendered with Darktide's `hud_body` font | Owning player's slot color |
| Servo Skull base | `content/ui/materials/icons/abilities/default` | Owning player's slot color |
| Active hacking annotation | `content/ui/materials/icons/pocketables/hud/auspex_scanner` | `(255, 255, 255, 255)` |
| Medicae annotation | `content/ui/materials/hud/interactions/icons/pocketable_medkit` | `(255, 38, 205, 26)` |
| Purgator / Flamer annotation | `content/ui/materials/icons/presets/preset_20` | `(255, 255, 102, 0)` |

Servo Skull role and activity annotations are placed at the bottom-right of the owner-colored base marker and scale together with the companion marker.

### Runtime-dynamic colors

Not every radar marker uses a configurable fixed ARGB color:

- **Teammates** use the class icon for the detected archetype and take their color from the active HUD slot color at runtime. Enabled state icons retain the same slot color.
- **Player companions** use their owner's HUD slot color, like the game's companion nameplates. Servo Skull annotations retain their fixed semantic colors.
- **The radar center dot** also uses the local player's HUD color.
- **Player smart tags** use their own tag presentations: attention and location tags follow player-slot colors, while threat tags keep their built-in warning color.

## Architecture

This section is for anyone reading or changing Radar's Lua code. All paths below are relative to `Radar/scripts/mods/Radar/` unless they start with `Radar/` or `tests/`.

### Entry points

| File | Loaded by | Role |
| --- | --- | --- |
| `Radar/Radar.mod` | Darktide Mod Loader | Calls DMF's `new_mod("Radar", ...)` with `mod_script`, `mod_data` and `mod_localization`. Its `packages` list names the UI and live-event packages that hold the icon materials Radar draws, which DMF loads and releases. It has no `load_after` list; every optional mod is resolved lazily at runtime. |
| `Radar/info.json` | DMF | Release metadata (name, description, version, author, homepage, source, funding) shown in the options header. |
| `Radar_data.lua` | DMF `mod_data` | The whole options menu, plus the migrations that must run before DMF saves option defaults. It is not part of the runtime environment. See [Settings and Migration](#settings-and-migration). |
| `Radar_localization.lua` | DMF `mod_localization` | Every title, option label and `<setting_id>_tooltip`, in 12 languages. |
| `Radar.lua` | DMF `mod_script` | Builds the shared runtime environment and installs the runtime modules. |

### The shared installer environment

`Radar.lua` builds one table, `shared_env`, and runs every runtime module inside it. `shared_env` is preloaded with `mod` and three game modules (`Pickups`, `PlayerUnitVisualLoadout`, `CompanionServoSkullSettings`), and its metatable falls back to `_G`:

```lua
local shared_env = { mod = mod, Pickups = Pickups, ... }
setmetatable(shared_env, { __index = _G })

_install("Radar/scripts/mods/Radar/Radar_enemy_definitions", shared_env)
```

`_install` runs the file through `mod:io_dofile` and raises if the chunk does not return a function. Every installer module has the same shape:

```lua
return function(env)
    setfenv(1, env)

    local mod = mod                -- locals cache shared or game values

    SCAN_INTERVAL = 0.25           -- a global assignment lands in shared_env
    local _scratch_seen = {}       -- a local stays private to this module

    function _track_unit(unit, kind, source, meta)   -- shared with every module
    end

    local function _helper()                         -- private helper
    end
end
```

What this means in practice:

- **Globals are shared.** Anything an installer assigns without `local` lands in `shared_env`, not in `_G`: upper-case registries such as `KIND_TO_SETTING` and `_`-prefixed functions such as `_track_unit`. Every other installer can see it, and Radar's runtime state never reaches the real global table or collides with other mods.
- **Locals are private.** A `local` is visible only inside its module. Use locals for anything no other module needs.
- **Game globals still resolve.** Reads that miss in `shared_env` fall through to `_G`, so engine and game globals (`Unit`, `ScriptUnit`, `Managers`, `CLASS`) and DMF's `get_mod` work unchanged.
- **Install order matters only at install time.** Code that runs while a module installs can only use what earlier modules defined. For example, `Radar_tracking.lua` computes its scan tiers from `SCAN_INTERVAL` as it installs, so `Radar_enemy_definitions.lua` goes first. Function bodies look shared names up when they are called, so `Radar_tracking.lua` can call `_scan_respawn_rewind_markers`, which is installed later. Call sites that must cope with a function that may not exist guard it with `~= nil`.

Install order in `Radar.lua`:

1. `Radar_enemy_definitions`
2. `Radar_runtime_helpers`
3. `Radar_tracking`
4. `Radar_players`, `Radar_pickups`, `Radar_mission_objectives`, `Radar_expeditions`, `Radar_events`, `Radar_pox_gas`, `Radar_liquid_areas`, `Radar_hazard_patches`, `Radar_hazard_zones`, `Radar_electric_floors`, `Radar_improved_deployables`
5. `Radar_navmesh`
6. `compatibility/Radar_respawn_rewind`
7. `compatibility/Radar_safe_route`
8. `Radar_highlight_outlines`

`compatibility/Radar_strikemap.lua` is loaded last as an explicit module.

The installer mechanism itself is older than 3.0.0. Up to 2.6.x there were five installers, and `Radar_expeditions.lua` also held the player, pickup, mission objective and live-event logic. 3.0.0 moved that logic into dedicated feature modules, installs `Radar_tracking` before them, adds the `compatibility/` installer, and documents every production file.

### Module map

| Module | Loaded as | Responsibility |
| --- | --- | --- |
| `Radar_enemy_definitions.lua` | Installer 1 | Marker kind registries (`KIND_TO_SETTING`, `MARKER_SCALE_GROUP_BY_KIND`, `ARTWORK_MODE_KIND_TO_SETTING`, `EXPEDITION_*`, `RESPAWN_MARKER_KINDS`, `SAFEROUTE_MARKER_KINDS`, nearby-highlight tables), per-breed enemy definitions (`ENEMY_RADAR_DEFINITIONS_BY_BREED`), the enemy scan `_scan_minions`, the display-mode, scale, priority and render-layer `mod` getters, and the `mod.on_all_mods_loaded` migrations. Installs the color runtime. |
| `Radar_runtime_helpers.lua` | Installer 2 | Defensive `_safe_*` access to engine and game state (networked game object fields and the target a minion's perception replicates among them), the [Radar player](#the-radar-player) (`_radar_player`) and its resolver, the rules that decide whether the radar may run at all, radar position constants, the game's world marker list (`_safe_world_markers_list`), HUD projection and occlusion `mod` methods, and nearby-highlight collection. Holds no feature logic. |
| `Radar_tracking.lua` | Installer 3 | Category-independent tracking: the tracked unit and point stores, scan scheduling, interactee dispatch, target filtering and the marker limit, the enemy [threat awareness](#enemy-threat-awareness) pass, the radar snapshot, overview, zoom and position, settings getters, the mission reset, the hooks, the DMF callbacks, the opt-in [performance profiler](#performance-profiling) and the HUD element registration. Feature modules decide what a unit is; tracking decides whether and where it is shown. |
| `Radar_players.lua` | Installer 4 | Teammates and their states, player companions, player smart tags and tag attribution, ability-outlined enemies, and whether a player carries a luggable. |
| `Radar_pickups.lua` | Installer 4 | `_classify_interactee` and its fixed classifier order, plus chests, hazard barrels, destructibles (Heretical Idols, Dark Rites totems) and tagged medical crates and Stimm Supply crates. Shares where a barrel is drawn, `_hazard_prop_position`, with the barrel blast zones. |
| `Radar_mission_objectives.lua` | Installer 4 | Objective interactable discovery and lifecycle, luggable containers and cargo sockets, puzzle-state colors, the objective range exemption, and Martyr's Skull riddle data, fallbacks and solve detection. |
| `Radar_expeditions.lua` | Installer 4 | Expedition sections and sanctuary transitions, Expedition pickups, Tech-Remnant values and clustering, navigation POIs and player-marked rings. Outside an Expedition every rule lets everything pass. |
| `Radar_events.lua` | Installer 4 | Live-event pickup and interactable classification (Dark Rites skulls, saints, leftovers, stolen rations), the Dark Rites circumstance gate, and the Defend the Faithful shrines, read from the level instances the game has spawned, with the area each grants Zeal Of The Faithful in, sampled from its level's `BuffVolume` unit like an electric floor, cut to the cells with navmesh where a player's feet are inside the volume (`GwNavQueries.triangle_from_position`, once per cell while it is sampled) and exposed as `mod:get_saints_grudge_shrine_area_patches`. A shrine and its area are dropped once its boss is dead: only the server learns of the death, but the stack of the game's `live_event_saints_grudge_shrine_buff` it gives every living player reaches the player's own machine, so each new stack closes the shrine prayed at earliest. |
| `Radar_pox_gas.lua` | Installer 4 | The mission's [Pox Gas](#pox-gas), gated on the `mutator_toxic_gas_volumes` mutator. On the droppable tick it discovers the fog units through the component system and reads each cloud's phase from its component's own fields with `rawget`. It samples each cloud's gas volume with the engine's volume test into a footprint of 1 m cells, a budget of cells per scan with the clouds that warn or hurt first, and joins the finished footprints of the clouds in one phase into the warning zone and the active zone, each rebuilt only when a cloud of its phase changes. For the indicator it tests the Radar player's position against the volumes whose bounds hold it, and takes the time a warning has left from the host's own timer or counts it from the first sight of the low gas. Exposes the zones as `mod:get_pox_gas_patches` and the state as `mod:get_pox_gas_indicator`. Hooks nothing. |
| `Radar_liquid_areas.lua` | Installer 4 | The [liquid area capture](#liquid-area-capture): a debug log of the game's fire and gas patches, read from the extensions of the liquid area system through their own fields at the end of every scan. Works only while **Debug logs** are on, draws nothing and hooks nothing. |
| `Radar_hazard_patches.lua` | Installer 4 | The [hazard patches](#hazard-patches). On the droppable tick it follows the liquid areas whose template is on its allow-list, by family, through the liquid area system's unit map and each extension's own fields. It snaps a patch's filled cells onto the game's grid from the unit's position, merges each row's run of cells into one rectangle with one height, rebuilds a patch only when a cell count changes and refuses one with a cell off the grid. Exposes the patches as `mod:get_hazard_patches`. Hooks nothing. |
| `Radar_hazard_zones.lua` | Installer 4 | The [hazard zones](#hazard-zones). One `hook_safe` on `ProjectileFxExtension.start_fx` records the Karnak Twins' mines as the game plays their landing and fuse effects, on the host and on a client; on the droppable tick the module follows them, and on the host corrects their arming and fuse from the mine's damage extension. On every scan it reads the Voltaic Storm strikes the game warns of from the running environmental modifiers of the Expedition game mode's handler and the Dust Vortices from the vortex system's extensions; on every scan it also finds Rodin Karnak among the boss system's units, once per boss by breed, and reads his dance from the fields the game syncs on his game object, its safe ring, middle, burn and end, with the rings and wave times from his action data; on the droppable tick it reads every barrel's state and content from the hazard prop system, with the fuse from the host's own countdown or from a client's first sight, and wants a barrel's outline by its kind's **Blast zone** option. Tracking hands every target collection over through `_sync_hazard_barrel_outlines`, so an outline is drawn only while its barrel's marker is on the radar. Radii come from the game's templates. Each zone carries how far its centre may lie above and below a player's feet while it may still reach them: a blast its radius and 1 m more from where it goes off, for a mine the height its template blasts at, and a vortex half its height above the feet and its height below them, the height the vortex itself holds, since its pull takes a player whose feet lie from half its height below it to its height above it. Keeps one zone per hazard in the order they appeared and exposes them as `mod:get_hazard_zones`, and a barrel's running fuse as `_hazard_barrel_fuse_end_t`, which tracking hands to the barrel's radar target. |
| `Radar_electric_floors.lua` | Installer 4 | The [electrified floors](#electrified-floors). On every scan it reads the units with the game's `ElectricFloor` component from the component system, once per change of that list, and each floor's state from the component's own `_state`: active is drawn in full, charging faint and idle not at all. A floor's footprint is read once from its `damage_volume` on a half-metre grid, at the middle of the volume's height, a budget of cells per scan with the live floors first, equal rows joined into one rectangle. Exposes the live floors as `mod:get_electric_floor_patches`, shaped like hazard patches. Its volume reader and footprint sampler are shared with the shrine areas of `Radar_events.lua` as `_read_volume_footprint` and `_sample_volume_footprint`, the volume named by the record, which may also name a nav world to keep only the cells with navmesh. Hooks nothing and calls no method of the game's floor. |
| `Radar_improved_deployables.lua` | Installer 4 | The [improved crates](#improved-ammo-crates-and-medical-crates). On the droppable tick it reads, over the Radar player's side, whether the team improves Ammo Crates and Medical Crates: the ammo keyword the game syncs, the medical keyword where the buff extension knows it, and for another player on a client the ammo keyword together with Field Improvisation's buff template among the player's talents. On every scan it reads each deployed Medical Crate's own state from its proximity job where the game runs one. One `hook_safe` on the medical crate unit template's `husk_init`, installed through `hook_require`, records the team's medical state as an estimate for a crate whose husk appears after the client's hot-join sync while the radar runs. Exposes `mod:get_improved_deployable_look` for the HUD element, which sets or clears the upgrade icon and the improved color on the crate's marker. Drives nothing in the game. |
| `Radar_navmesh.lua` | Installer 5 | The built-in live geometry source. It reads the `GwNavWorld` navmesh into bucketed triangle arrays and exposes them only through `mod` methods. With the `live` source it builds as the mission state starts, through a chained `mod.on_game_state_changed`; otherwise, and for game modes that spawn their navmesh during the mission, it builds on the first radar draw. An Expedition replaces each section's navmesh inside the same nav world, so there it also watches the nav data of the level spawner the Expedition mechanism holds: a new section's navmesh is built once its bake has finished and the game's database holds it, and nothing is drawn in between. |
| `compatibility/Radar_respawn_rewind.lua` | Installer 6 | Optional import of Respawn Rewind's respawn markers. See [Respawn Rewind](#respawn-rewind). |
| `compatibility/Radar_safe_route.lua` | Installer 7 | Optional import of SafeRoute's SAFE ROUTE and WRONG WAY markers. See [SafeRoute](#saferoute). |
| `Radar_highlight_outlines.lua` | Installer 8 | Nearby highlight outlines: adds, colors, shows, hides and removes the outline material layer on the target units of groups set to **Outlines**, and switches every outline off when the radar stops. See [Highlight outlines](#highlight-outlines). |
| `compatibility/Radar_strikemap.lua` | Explicit, singleton | Optional consumer of Strikemap's geometry API. See [Strikemap](#strikemap). |
| `Radar_color_settings.lua` | Explicit | The single source of truth for every configurable color: prefix, default ARGB value, the marker kinds that resolve to it and the widget it is anchored under. Also the cached color getters and the color migrations. |
| `ui/Radar_hud_element.lua` | DMF HUD element `HudElementRadar` | Draws the snapshot: frame, map geometry layer, hazard patches and zones, pooled marker widgets (a triggered barrel's with the hazard layer's flash), brackets, texts, facing arrows, center dot, overview legends, the Pox Gas hazard indicator and on-screen highlights. Notes the screen boxes of the legends it draws, for the indicator to keep clear of. Owns the static presentation of every marker kind (`PRESENTATIONS`, `ARTWORK_MODE_ICON_PRESENTATIONS`, `LIVE_EVENT_ARTWORK_BY_KIND`). |
| `ui/Radar_hud_renderer.lua` | Explicit | Immediate-mode primitives for the radar frame, guides, marker brackets and facing arrows. |
| `ui/Radar_hud_widgets.lua` | Explicit | Widget definitions, the marker widget pool and the marker widget draw, and the gap of an overlay beside a marker's icon. |
| `ui/Radar_navmesh_renderer.lua` | Explicit | Draws the live navmesh in floor bands, and in debug mode writes the live floor probe. |
| `ui/Radar_strikemap_geometry.lua` | Explicit | Draws Strikemap's floor plan and vector details. |
| `ui/Radar_hazard_patch_renderer.lua` | Explicit | Draws the rectangles `mod:get_saints_grudge_shrine_area_patches`, `mod:get_pox_gas_patches`, `mod:get_electric_floor_patches` and `mod:get_hazard_patches` report on the map geometry layer, through the triangle clipper, the Defend the Faithful shrine areas first, the gas zones over them, the electrified floors over those and the patches over all three: in full color within the current floor band, faint on other floors within the floor ranges, the faint ones first. Over them it draws the zones of `mod:get_hazard_zones` as filled discs and outline bands tessellated in radar pixels and sent through the same clipper, faint fills, full fills, faint outlines and full outlines in turn, a mine's fill reaching its outline and a vortex's grab zone running on to its pull outline in a band, on the outline's own circle, and a dance filled everywhere but its safe ring, each ring where it meets the player's height since the game measures them in three directions, its middle in the zone's look and the rest faint until it burns, with the ring's two outlines on the circle of its outermost ring, and their icons in the zone's colour with `UIRenderer.draw_texture`, each over eight black copies one pixel off that outline it and no wider than three fifths of its zone, down to 12 px. A blast or a vortex is drawn in full color while it lies within the reach its zone carries above and below the player's feet, past the floor ranges too, and faint farther up or down within the floor ranges; a mine's outline and icon and a barrel's outline flash in the Pox Gas indicator's yellow with its blink curve. Outside the centered overview, a barrel's outline is drawn only while the barrel lies within the radar range, the test that drops its marker, so the outline never outlives the marker between two scans; the overview keeps barrels at any range. The zones and fuses are timed in the gameplay time `mod:get_hazard_time` gives, never in the time the HUD draws with, which is the game's main clock and runs since the game started. Also loads the indicator module and hands its draw to the HUD element, whose main chunk has no room for another module local, and gives the HUD element a triggered barrel's flashing marker visual. |
| `ui/Radar_pox_gas_indicator.lua` | Explicit, loaded by the hazard patch renderer | Draws the Pox Gas hazard indicator from `mod:get_pox_gas_indicator`, and lends its blink curve to the hazard zones' flashes: the condition's coral in the game's objective marker frame, in the color of its state, changing between two colors while a warning runs. Places it at the configured angle just outside the radar's border, outward of the legend boxes the HUD element notes and inside the screen, and works the place out again only when the radar, the angle, the UI size or a legend box changes. |
| `ui/Radar_triangle_clipper.lua` | Explicit | Clips geometry triangles to the radar shape and submits them with `Gui.triangle`. |

### Boundaries and conventions

- **The HUD element is outside `shared_env`.** DMF loads it from the `mod:register_hud_element` call in `Radar_tracking.lua`, and it reaches the runtime only through `mod` methods: `mod:get_radar_snapshot()`, `mod:radar_projection_forward()`, `mod:project_target_to_radar()`, `mod:get_radar_color()` and the settings getters. Anything new the HUD needs should be exposed the same way.
- **Explicit modules run again on every load.** `mod:io_dofile` re-executes the file each time it is called. `Radar_color_settings.lua` is loaded by `Radar_data.lua`, `Radar_enemy_definitions.lua` and the HUD element; each load builds an identical registry, and `install_runtime` adds the color getters to `mod` only once. `Radar_strikemap.lua` caches its singleton on `mod._strikemap_compatibility`.
- **DMF callbacks are chained.** `Radar_color_settings.lua`, `Radar_data.lua`, `Radar_tracking.lua`, `Radar_improved_deployables.lua` and `Radar_strikemap.lua` all need `mod.on_setting_changed`. Each keeps the previous handler and calls it first. `mod.on_settings_reset` and `mod.on_disabled` follow the same pattern. A new handler must chain too, never assign over an existing one.
- **Engine calls fail soft.** Engine and extension calls are existence-checked and wrapped in `pcall`, so a game patch that changes an API disables a feature instead of raising inside the update loop.
- **Hot paths do not allocate.** The update loop reuses pooled target tables, per-pass scratch caches and per-unit meta tables. New scan and filter code should do the same.
- **Watch the 200-local limit.** LuaJIT allows at most 200 locals per function. Several installer bodies and the HUD element's main chunk are close to it, so new constants belong in existing tables. `tests/Radar_mission_objective_wiring_spec.lua` checks the headroom.
- **LDoc colon-style documentation.** Every production file starts with a `--- Summary.` header that says what the module contributes to `shared_env` and what it relies on, followed by `module:` (or `classmod:`) and `author:` lines. Documented functions list their parameters as `type: name description` lines, such as `?string: kind marker kind`, and their results as `treturn:` lines.

### Where new code goes

| Change | Where |
| --- | --- |
| New pickup or item marker | Classify it in `Radar_pickups.lua` (`PICKUP_KIND_BY_NAME` or `_classify_pickup_like`). Register the kind in `Radar_enemy_definitions.lua`: `KIND_TO_SETTING` and `MARKER_SCALE_GROUP_BY_KIND`, plus `ARTWORK_MODE_KIND_TO_SETTING` or the nearby-highlight list when it has artwork or a highlight. Add its color with `_add_marker` in `Radar_color_settings.lua`, anchored to its widget in `Radar_data.lua`. Add its presentation to `PRESENTATIONS` in `ui/Radar_hud_element.lua` and its strings to `Radar_localization.lua`. |
| Enemy breed | `ENEMY_RADAR_DEFINITIONS_BY_BREED` in `Radar_enemy_definitions.lua`, with its setting in `Radar_data.lua`. A boss breed is matched by name in `_classify_enemy_from_breed` instead (`MONSTROSITY_BREEDS`, `CAPTAIN_BREEDS`, `TWIN_BREEDS`). A boss with a setting of its own gets a kind of its own, as `enemy_rodin_karnak` does: a branch in `_classify_enemy_from_breed`, `KIND_TO_SETTING`, the boss icon scale, vertical arrow, facing, threat and elevation fade maps, and the boss checks of `mod:get_target_selection_priority` and `mod:get_target_render_layer` in `Radar_enemy_definitions.lua`; `_is_boss_marker_kind` in `Radar_tracking.lua`; `_is_boss_enemy_kind`, `_is_boss_distance_text_kind` and a `PRESENTATIONS` entry in `ui/Radar_hud_element.lua`; an `_add_marker` with the boss colors and no anchor in `Radar_color_settings.lua`; a checkbox in the Bosses group with `MARKER_DROPDOWN_PRESENTATIONS` and `DROPDOWN_COLOR_PREFIX_BY_SETTING_ID` entries in `Radar_data.lua`; and its label and tooltip in `Radar_localization.lua`. |
| Player, companion or smart-tag marker | `Radar_players.lua`. |
| Mission objective interaction | `Radar_mission_objectives.lua`. A new objective kind also joins `MISSION_OBJECTIVE_MARKER_KINDS` and the `KINDS` list of `tests/Radar_mission_objective_wiring_spec.lua`, which checks that it is registered everywhere. |
| Martyr's Skull riddle on another mission | Data only: `MARTYR_SKULL_RIDDLE_SIGNATURES_BY_MISSION`, and `MARTYR_SKULL_RIDDLE_SOLVE_DOORS_BY_MISSION` where needed, in `Radar_mission_objectives.lua`. See the [debug workflow](#martyrs-skull-riddle-tracking). |
| Expedition POI or Expedition item | `Radar_expeditions.lua` (`_scan_expedition_objectives` and the item classifiers), plus the `EXPEDITION_*` registries in `Radar_enemy_definitions.lua`. |
| Live-event item | `Radar_events.lua` maps the pickup name to a kind. Size-specific artwork goes into `LIVE_EVENT_ARTWORK_BY_KIND` in `ui/Radar_hud_element.lua`, and the event's UI package into the `packages` list of `Radar.mod`. A place the event spawns as a level instance, like the Defend the Faithful shrines, is found by its level name in `_scan_saints_grudge_shrines` and tracked as the unit in that level that carries its interaction, or as a point where none is found. |
| Optional integration with another mod | A new installer under `compatibility/`, installed from `Radar.lua`. Resolve the other mod lazily with `get_mod` and a retry interval, feed results through `_track_point` or `_track_unit`, call the scan from `_update_internal` and the reset from `_reset_runtime_state` in `Radar_tracking.lua`. `compatibility/Radar_respawn_rewind.lua` is the reference implementation. |
| HUD drawing | `ui/Radar_hud_element.lua` for presentations, per-target visuals and draw order; `ui/Radar_hud_widgets.lua` for widget passes, the pool and the marker draw; `ui/Radar_hud_renderer.lua` for frame, bracket and facing arrow primitives. |
| Map geometry | `Radar_navmesh.lua` and `ui/Radar_navmesh_renderer.lua` for the live scan; `compatibility/Radar_strikemap.lua` and `ui/Radar_strikemap_geometry.lua` for Strikemap; `ui/Radar_triangle_clipper.lua` for both. `Radar_hazard_patches.lua`, `Radar_hazard_zones.lua`, `Radar_pox_gas.lua` and `ui/Radar_hazard_patch_renderer.lua` for the hazard patches, hazard zones and Pox Gas zones drawn over either, and without one. |
| New setting | A widget in `Radar_data.lua`, a title and `_tooltip` in `Radar_localization.lua`, any runtime reaction in a chained `mod.on_setting_changed`, and a migration if it replaces a saved setting. |

`_kind_enabled` decides a kind's visibility through the setting maps above. A kind that appears in none of them is always enabled, so a new kind without a registered setting cannot be switched off.

## Marker Tracking Model

### Pipeline

```text
game extension systems, world marker list, other mods
  -> feature scans (players, pickups, objectives, expeditions, events, compatibility)
  -> _track_unit(unit, kind, source, meta)     -> mod._tracked_units
     _track_point(id, kind, position, ...)     -> mod._tracked_points
  -> _prune_units
  -> _collect_radar_targets                    -> mod._radar_targets
  -> _collect_screen_highlight_targets         -> mod._screen_highlight_targets
     _mark_highlight_outline, _sync_highlight_outlines (outlined units)
  -> mod._radar_snapshot                       -> mod:get_radar_snapshot()
  -> ui/Radar_hud_element.lua                  (mod:project_target_to_radar, presentations, widgets)
```

`Radar_tracking.lua` drives the loop from `mod:hook_safe("StateGameplay", "update", ...)`, with `mod.update` as a second entry point while `GameplayStateRun` is active. Each gameplay time is processed only once. Before anything is scanned, `_get_runtime_state` in the runtime helpers decides whether the radar may run at all. It does not run in the hub or menus or in a game mode whose **Enable in …** toggle is off, and otherwise resolves the [Radar player](#the-radar-player) the radar is centered on; without a usable one it does not run either.

Scans run in three tiers:

| Tier | Interval | Work |
| --- | --- | --- |
| Every scan | **Marker update rate** (`radar_scan_rate`): 0.25 s, 0.1 s or 0.05 s | Enemies (`_scan_minions`), teammates and companions (`_refresh_player_units`), and the positions of moving units. |
| Droppable | 0.25 s | Interactees, including mission objectives and riddle steps, the objective passes, smart-tag targets and the riddle solve check. Also rebuilds `mod._tracked_points` from scratch: Expedition POIs, riddle coordinate fallbacks, player tag points, Respawn Rewind markers and SafeRoute markers. In a [Pox Gas](#pox-gas) mission it reads the phase of every gas cloud, the gas zones and the Radar player's exposure. Follows the [hazard patches](#hazard-patches). Refreshes the stored position of every tracked unit. |
| Static | 0.5 s | Chests, destructibles (Heretical Idols, Dark Rites totems) and hazard barrels. |

**Tracked units.** `_track_unit` stores `{ kind, source, position, meta, last_seen_t }` per unit. Positions are copied into plain tables, so engine vectors are never kept across frames. A unit that no scan refreshes for 2.5 seconds is pruned. `_clear_tracked_unit_from_source(unit, source)` removes an entry only when the given source owns it, so one scan can never drop a unit another scan claimed. The sources include `interactee_system`, `mission_objective_system`, `destructible_system`, `smart_tag_system`, `unit_data_system` and `player_manager`.

**Tracked points.** `_track_point` stores markers that have a position but no unit. Because points are rebuilt on every droppable tick, a point disappears as soon as its producer stops reporting it.

**Meta.** `meta` carries kind-specific data to the HUD element, for example `marked_by_player_slot`, `minigame_state` or `respawn_offset_text`.

### The Radar player

The Radar player is the actor whose point of view the radar shows: the local player in play, or the teammate the game's spectator camera follows while the local player is dead or captured. It is one table in `Radar_runtime_helpers.lua`, read through `_radar_player()` and written only by its resolver and `_reset_radar_player`:

| Field | Meaning |
| --- | --- |
| `player`, `unit` | The local player and their unit, or the spectated teammate and theirs. |
| `position` | The origin of every scan, distance, height, floor band and map. |
| `view_rotation` | The camera basis the radar turns with, always the local camera's. |
| `slot` | The Radar player's slot, for the center dot and the slot an Expedition ring prefers. |
| `mode` | `local`, `spectating` or `unavailable`. |
| `usable`, `reason` | Whether the radar may run around it, and why not, such as `player_not_alive`, `player_captured`, `no_spectator_target` or a game state such as `loading`. |
| `revision` | Grows with every change of player, unit or mode, and on every reset. |

`_get_runtime_state` resolves it once per gameplay time, after the game state checks. The source is the unit `local_player.camera_handler` follows while `is_observing()` holds, else the local player's own unit, and its owner comes from `Managers.state.player_unit_spawn:owner`; it is never guessed from where the camera is. One rule decides for the local player's unit and a spectated teammate's alike: a dead unit, by its state or its health, and a captured (hogtied) one are no source, while a knocked down or otherwise disabled one is, as in normal play. A followed unit no player owns, and a local player whose unit belongs to someone else while nobody is spectated, leave the radar without a source. Anything unusable publishes `unavailable` with every field cleared.

Every player-relative consumer reads the table instead of the local player: target collection and clustering, the interactee prompt (`show_marker`), the luggable socket rule, nearby highlights, teammates and companions (the Radar player gets no teammate marker, and coherency is relative to it), ability marks, the Expedition ring's preferred slot, the snapshot and the map layers. Tag authorship and companion ownership stay the actual players'. The client's own identity still supplies the viewport, camera, field of view, input, settings and debug logs. When the revision changes, `_update_internal` drops the tracked units and runs every scan tier in that update, the navmesh layer selects its triangles again, the Strikemap layer takes the new player's floor at once instead of easing to it, and the HUD element starts its coherency flashes over, while overview stays open. While the radar may not run, tracked units, outputs, highlights and outlines are dropped and overview closes.

While spectating, the game replaces the player HUD with a spectator HUD for the spectated player. DMF injects `HudElementRadar` into it as well, and its `alive` visibility group then checks the spectated player, so the registration needs no extra group. That HUD has no world marker element, so `request_world_markers_list` goes unanswered and the world marker inputs fall back as they do without a HUD. A spectated teammate's unit is a husk, whose ability name getters raise, so `_safe_unit_ability_name` reads the synced `equipped_abilities()` first.

### Target filtering

`_collect_radar_targets` checks each tracked unit and point in this order:

1. **Enabled.** `_kind_enabled(kind)` resolves the kind through the player and companion settings, the enemy dropdown, the icon / distance dropdown, the Expedition dropdown, the artwork dropdown and finally `KIND_TO_SETTING`. Supported ability-marked enemies pass even when their kind is off.
2. **Visibility filters.** Servo skulls hidden by their owner, **Tagged enemies only** and **Tagged items only**, luggables still shut in a container the radar is drawing (unless a player tagged them), and Heretical Idols that carry no collectible id.
3. **Range.** Horizontal distance against the collection range, unless the target is exempt (see below).
4. **Height.** Hidden beyond **Hide vertical markers above/below** unless exempt. A vertical arrow is set within **Show vertical arrows within range (m)** once the height difference passes the kind's deadzone.
5. **Priority.** Render layer and selection priority are attached.

Survivors are written into pooled target tables, each with its height difference from the player (`vertical_delta`, for every kind). The unclustered list is copied for nearby highlights. Tech-Remnants are then clustered, the list is sorted by selection priority, then horizontal distance, then kind, and cut to the active marker limit (**Max radar markers**, or **Max overview markers** while the overview is open). Last, every target left gets `elevation_alpha`, the share of its opacity its category's [elevation fade](#elevation-fading) keeps (`nil` for all of it). The category comes from `mod:get_elevation_fade_setting(kind)` in `Radar_enemy_definitions.lua` and the curve from `mod:get_elevation_fade_curve()`. The HUD element multiplies the alpha of the widget's own color copies, the value texts and a scratch copy of the bracket and facing arrow color by it, so shared presentations are never changed.

### Rule exceptions

| Rule | Exceptions | Decided in |
| --- | --- | --- |
| Radar range | Player smart tags. Tagged targets while their **Tagged enemies only** or **Tagged items only** filter is on (`tag_exempt`), a player's mark on a kind neither filter covers (a marked Expedition point of interest, a tagged loot converter) always, and supported ability-marked enemies. A Cyber Mastiff within 2 m of its target (`_player_companion_action_active`), so the enemy it pins never sits at the edge without it. Dropped Tech-Remnants, and teammates, player companions and bosses set to **Infinite**. Expedition POIs other than loot converters while **Ignore range limit for POI** is on. `respawn_active` and `respawn_runback`. Mission objectives the game is currently pointing at (`_objective_ignores_radar_range`). Power sockets while the local player carries a luggable. | `_ignore_radar_range_for_kind`, `_has_infinite_radar_range_for_kind`, `_collect_radar_targets` |
| Height hiding | Infinite-range kinds. `VERTICAL_HIDE_EXEMPT_KINDS`: the Heretical Idol, all four respawn kinds and both SafeRoute kinds. Every mission objective kind, matched by predicate so new categories are covered automatically. Sockets while carrying a luggable. | `_is_vertical_hide_exempt` |
| Tagged items only | Players, companions, smart tags, enemies, Expedition POIs, respawn kinds and SafeRoute kinds are not items, so this filter never hides them. | `_is_item_kind` |
| Marker limit | Sorted by selection priority first: dropped Tech-Remnants 650, active respawn 620, run-back threshold 610, live-event markers 600, safe route 590, wrong way 580, bosses 500, specialists 400, elites 350, misc enemies 325, player smart tags 300, shooters 200, common enemies 100, horde 50, everything else 0. | `mod:get_target_selection_priority` |
| Vertical arrow deadzone | 2 m by default and 6 m for the flying mission servo skull, whose position is also refreshed on every scan. | `VERTICAL_ARROW_Z_DEADZONE_BY_KIND`, `MOVING_TRACK_KINDS` |

`mod:project_target_to_radar` pins a range-exempt target that lies beyond the range to the radar edge in its direction, on the circle or the square. In the centered overview, targets outside the zoom range are pinned the same way. The radar's facing direction is the same for every marker, so the HUD reads it once per draw with `mod:radar_projection_forward` and passes it to each projection; without a usable direction the radar is north-up.

### Screen highlight anchoring

`_collect_screen_highlight_targets` in `Radar_runtime_helpers.lua` builds the list of on-screen brackets. It considers the unclustered targets within **Nearby highlight range** whose settings group has highlights enabled, excluding the kinds in `NEARBY_HIGHLIGHT_EXCLUDED_KINDS`: the mission servo skull, which already carries the game's own marker. Each entry carries two positions:

- **`world_position`:** the unit's `ui_interaction_marker` node, else its origin, else the tracked position, raised by a per-kind offset (+0.8 m for pickups). When the game draws its own interaction marker, the bracket sits on that marker and this position is used for the occlusion test.
- **`fallback_world_position`:** from `_screen_highlight_projection_fallback_position`, used when the game draws no interaction marker for the unit. The HUD projects it itself and also uses it for the occlusion test, so the bracket's position and its dimming behind geometry always agree.

| Target | Fallback anchor |
| --- | --- |
| Mission objective kinds | The center of the unit's bounding box (`Unit.box`). A wall terminal's origin is its mounting point, not the panel. |
| Defend the Faithful shrines | The center of the unit's bounding box, since a shrine's origin is the floor. A shrine gets a bracket or outline only while a player can still pray there (`_saints_grudge_shrine_highlightable`). |
| Explosive and fire barrels | 1. The live `c_explosion` node the game detonates from. 2. The position tracking recorded. 3. The unit origin. |
| Other kinds, such as pickups | The unit origin. A pickup's `ui_interaction_marker` floats where the prompt goes and looks detached when no prompt is shown. |
| Targets without a unit | The tracked position. |

The barrel order exists because of hanging barrels. Their unit origin is the ceiling mount, so an origin-anchored bracket sat on the mount and was occlusion-tested there instead of at the barrel. Tracking stores the barrel's radar position the same way: `c_explosion`, then the hazard extension's broadphase position, then the origin. Every engine call is `pcall`-guarded, and a failure falls through to the next step. `tests/Radar_screen_highlight_anchor_spec.lua` pins this order.

**Only highlight visible targets.** While this option is on, a bracket whose target is hidden is left out, along with its distance text, instead of being drawn in its dimmed color. Whether the target is hidden is decided by `mod:is_hud_target_hidden_by_geometry`, the way the game decides it for its own interaction markers. It casts one ray from the camera to the anchor with the game's `filter_interactable_line_of_sight_marker_check` filter, collecting every hit, and any hit on another unit than the target hides it. The target's own collider therefore never hides it; an objective's box center lies inside that collider. The dimming test (`mod:is_hud_world_position_occluded`) is not used for this. Three of its four filter names do not exist in the game, and the fourth is the filter enemy shots use, which reported every target as hidden in game. A target a player has tagged is exempt while **Tagged items only** is on, and is dimmed as before. The collection marks it `tagged` from the target's `tag_exempt`, which tracking sets for a tagged target while the filter of its kind is on. With the option off, the test runs exactly as before.

### Highlight outlines

A group set to **Outlines** is still collected by `_collect_screen_highlight_targets`, which hands each of its targets to `_mark_highlight_outline` instead of adding a bracket entry. `Radar_highlight_outlines.lua` draws the outline the way the game's `OutlineSystem` outlines minions:

- **Layer.** A prop has no outline layer of its own. The first time a unit is outlined, it gets a material layer built from `content/characters/materials/minion_outline` (`Unit.add_material_layer`). That material ships in `packages/boot_assets`, so it is always loaded. The layer then stays on the unit and is only switched on and off, until it comes off again (see **Removal**). It is marked in the unit's script data, so a unit whose layer could not be removed never gets a second one.
- **Removal.** The engine warns about a unit destroyed with a layer added at runtime, once for every mesh carrying it, so the layer comes off first. `_outline_layered_units` remembers every unit carrying one, also while it is not outlined. A single unit loses its layer in a hook on `ExtensionManager.unregister_units`, right before the game unregisters it. Only a unit in `ALIVE` gets a layer and this is the one place a unit leaves `ALIVE`, so every way out passes here: a pickup being taken, an idol being destroyed, the game session ending, a level section despawning. The hook runs once per unit leaving the game, never per frame. Every other unit loses its layer in `_reset_highlight_outlines`, which tracking calls when the game leaves `GameplayStateRun`. The mod loader raises that exit before the state's `on_exit`, so this is before the mission's cleanup destroys anything. Disabling or unloading Radar takes every layer off too; a unit outlined again gets a new one. The radar merely stopping keeps the layers.
- **The removal call.** No game code calls `Unit.remove_material_layer`, so its arguments were read from the game binary: `(unit, layer_name, walk_child_units, meshes)`. It crashes the game on a dead unit and on any mesh it walks that lacks the layer, and `pcall` does not catch that, only a Lua error such as a bad argument. Radar therefore checks `Unit.alive` first, passes the mesh list the layer was added with, and never asks the engine to walk child units, since one linked after the layer was added does not carry it. Adding with `true` as the fourth argument did give the layer to the child units linked at that moment, so those are listed when it is added and each loses it by its own call. If the call is missing or raises an error, debug mode logs it once, the marker stays and the unit keeps its layer.
- **Color.** The marker's highlight color is written to the layer's `outline_color` as RGB from 0 to 1 every time the outline is switched on, and at once when it changes while shown. It goes to the unit and two levels of its child units. In game, a color written only while the layer was off showed the material's default color once the outline came on, and the parts of multi-part props kept it too; the game's `OutlineSystem` likewise writes the color each time it shows an outline.
- **Culling.** While the outline shows, unit culling is off, as the game does for its own outlines. Twice a second, culling is switched off again for every shown outline, because other code switches it back on; GoodOldOutlines does when a tag ends, which hid Radar's outline behind walls. It is restored when the outline goes off, unless the game's outline system is showing an outline of its own on that unit.
- **Carried items.** A luggable whose locomotion state is `carried` is not outlined and gets no bracket, since it hangs in the middle of the first-person view.
- **Growth tentacles.** The radar draws one marker per tentacle, carried by one of its three eyes. The outline goes on every eye still standing: `_growth_tentacle_eyes` in `Radar_mission_objectives.lua` lists them from the tentacle registry, and each eye is tested for line of sight at its own box center. A destroyed eye is left out, since its outline would draw its debris. With **Highlight markers**, a tentacle keeps its single bracket.
- **Destroy targets.** A destroy target is not always the thing to destroy. Rolling Steel's train controls are helper units with one small mesh the game never draws, about a metre from the cogitator that takes the damage, so their outline showed nothing. `_destroy_objective_prop` in `Radar_mission_objectives.lua` hands the outline to the objective prop the target stands for: the target itself when its unit data has the `objective_prop` breed type, otherwise the nearest such prop within three metres. The answer is kept for the mission. With no prop nearby, the target itself is outlined.
- **Lifecycle.** Tracking calls `_sync_highlight_outlines` after every collection. That shows what was marked and switches off and forgets everything else. Every outline is also switched off when the radar stops or is not allowed to run, at the end of a mission, during a cinematic, and when Radar is disabled or unloaded.
- **Fallback.** `_mark_highlight_outline` returns false, and the target keeps its bracket, for a target without a unit (a Martyr's Skull riddle coordinate fallback), a unit without meshes (such as an objective zone), and a unit the engine refuses the layer for. Refused units are remembered until the mission ends.
- **Hidden meshes.** A layer covers every mesh of a unit, including hidden meshes and ones the game never draws. `Unit.add_material_layer` takes an undocumented sixth argument, a list of mesh names the layer is limited to (the fifth is unknown and passed as `nil`). The names cannot be read at runtime, so `OUTLINE_MESHES_BY_ROOT_NODE` lists them per unit, found by the unit's root node, or another node of its own where the root node's name is unknown; they were read from the units' compiled resources, where names are stored as 32-bit Murmur hashes. A hanging hazard barrel (`rp_hazard_sphere_01`) keeps the fragments of its exploded state in a hidden `broken` visibility group, which showed as arcs around it; its sphere, ceiling mount and cables are listed. A Heretical Idol, standing (`rp_collectible_destructible_01`) or hanging (`rp_collectible_destructible_01_hanging`), carries a glow box and a convex collision hull, which showed as a box of flat planes around it; its body's four levels of detail are listed. A Defend the Faithful shrine, found by its `candles_01` mesh, stands on a floor decal 2.8 m across (`g_decals_01`), whose outline would be a flat rectangle; its body's four levels of detail (`g_body_01`) and its candles are listed. If the engine rejects a list, the layer goes on every mesh and debug mode logs it once. A standing barrel keeps its broken fragments inside its own outline and needs no list.
- **Visible targets only.** The HUD element calls `mod:update_highlight_outline_visibility` every frame, which runs the same line-of-sight test against the anchor `_screen_highlight_projection_fallback_position` returns. A new outline starts hidden in this mode, so it never shows through a wall before its first test. A unit whose tag counts (`tag_exempt`, see above) skips the test and shows through walls. For a hazard barrel, whose anchor is its explosion node, the outline's test also ignores hits within the barrel's bounding radius before the anchor, read once per outline and at most 1 m, so a barrel built into a pipe, whose anchor lies inside the pipe's level collider, is not hidden by that pipe. With **Debug logs** on, the first test that hides such an outline writes one `[Radar] outline sight` line with the ray's length, the radius and every hit. Brackets test without the radius.

How the outline looks on a prop (its thickness, and whether it shows through walls) is decided by the game's renderer, not by Radar. GoodOldOutlines was only read to learn which engine calls make a prop outlinable; none of its code is used.

### Mission objective tracking

Ordinary pickup markers come from the interactee scan. An interactee that is active, unused and currently offering its prompt (`show_marker`) is classified by its pickup name, interaction type, icon and description. That model does not work for mission objectives, which is why they have their own subsystem in `Radar_mission_objectives.lua`:

- Objective steps must appear before the game offers their prompt, and `show_marker` is only true near the unit.
- Many objective units are not interactees at all: scan targets, zone trigger volumes, destructible targets, growth tentacles.
- A level holds around a hundred objective-bound units across its stages. Only the few tied to the live objective matter.
- The HUD's world marker list only contains what the HUD is drawing right now. Using it as the source made objectives appear late or not at all, so it is only used as a signal.

**Sources.** Each objective unit comes from, and is checked against, these systems:

| Source | Read | Used for |
| --- | --- | --- |
| `mission_objective_system` | `_active_objectives`, and each objective's `_name` and `_objective_type` | Which objectives are live. `demolition` objectives are daemonic growth; `luggable` objectives enable the container and socket rules. |
| `mission_objective_target_system` | `_objective_name`, `_add_marker_on_objective_start`, `_ui_target_type` | Units tied to a named objective, and which alternative the level itself will mark. |
| `mission_objective_zone_system`, `mission_objective_zone_scannable_system` | The zone's selection and progress, and each scannable's `_is_active` | Scanner targets, cleared one by one as they are scanned. |
| `decoder_device_system`, `scanning_event_system` | Membership | Hacking terminals and scanner targets. These small dedicated systems are shown without active-objective confirmation. |
| `minigame_system` | `_minigame._current_state` and the extension's `_active` | Puzzle state colors. |
| `destructible_system` | Destructible units and their positions | Growth tentacles, found by shape: three destructible eyes of one prefab within half a meter of each other. |
| World marker list (`request_world_markers_list`) | Units with a marker, objective-type markers, markers within the game's own draw distance | Which unit the game is pointing at, retiring steps that carry no state of their own, and the range exemption. |
| `interactee_system` | `active`, `used`, `show_marker` | The lifecycle and the early-appearance path. These are query methods, called through `pcall`. |

**Read-only contract.** Objective extensions are read field by field with `rawget`, and their methods are never called. On classes such as `MissionObjectiveZoneExtension` the methods drive live, server-authoritative mission state, such as equipping the Auspex, deactivating zones and completion routines. Calling them from a client mod would change the mission. Missing or unreplicated fields degrade to "no marker", never to an error.

**Per droppable scan:**

1. `_refresh_mission_objective_markers` refreshes the enabled kinds, the world marker unit sets and the puzzle states before the interactee scan.
2. In `_scan_interactees`, each interactee's `active` and `used` state feeds `_update_mission_objective_lifecycle` before classification. Interactees whose prompt is still hidden are classified anyway when `_hidden_mission_objective_kind` says they are objective-bound. Inactive interactees are dropped, because missions place several copies of a device and arm one at a time.
3. `_classify_pickup_like` tries the objective classifier last, so a unit that is already a luggable, a socket or a pickup keeps that kind.
4. `_scan_mission_objective_targets` runs its passes in order: scan zones, dedicated systems, the target system, then growth tentacles. Any `mission_objective_system` entry that no pass claimed this scan is removed.

**Target-system filters.** These are decided per objective, since missions run several objectives at once:

- The unit's objective must be in `_active_objectives`.
- **Start marker.** When one of an objective's units claims `_add_marker_on_objective_start`, the units that do not are alternatives the mission did not choose, such as the eight empty cargo containers beside the real one.
- **Steps versus hints.** An objective that mixes actionable units with bare position hints, such as spawn points and waypoints, keeps only the actionable units. An objective made only of bare units keeps all of them.
- **Targets that are not interactees** are kept only while the game marks them. This applies only to objectives the world marker list has been seen to cover (latched for the mission), and only after a 2-second settle window once the objective starts.
- **Luggable containers.** In a bank of identical containers, only those holding the objective's luggable are kept. The luggable itself is hidden until its container opens.
- **Repeated steps.** A generic interactable the game has once marked as an objective follows that marker from then on, such as cargo valves turned after each delivery.
- **The game's own marker wins.** It overrides the start-marker and hint guesses, except for a daemonic growth's `demolition` helper targets, which would otherwise stack four markers on the center eye.

**Lifecycle and retirement:**

- A unit reported used is retired. A unit seen active and later inactive is retired. A unit never seen active is treated as upcoming.
- Scan targets retire when their scannable's `_is_active` clears. On a client, the zone's selection is not replicated, so it is recovered from those flags and trusted only when its size matches the zone's own outstanding count.
- Destructible steps retire one at a time as each is broken. Steps with no state of their own retire when the game's marker on them goes away.
- Everything tied to an objective leaves when the objective leaves `_active_objectives`. `_reset_mission_objective_marker_state` clears every unit reference on mission reset.

**Presentation-related rules:**

- **Puzzle colors.** `_minigame_marker_meta` writes `meta.minigame_state`:
  - `waiting` (red) while the puzzle is running with nobody attached **and** the game is marking the device. A solved device that re-enters the same state carries no game marker, so it does not turn red.
  - `active` (yellow) while a player is at the device.
  - Unstarted and completed puzzles get no state and keep the shared tint.

  The radar marker and the screen bracket both resolve their color through `mod:get_marker_color_kind`.
- **Cargo sockets.** `_luggable_socket_display_kind` returns `mission_objective_other` for a socket whose objective carries mission cargo: vacuum capsule, special-issue ammunition, cryonic rod, Moebian sample or Prismata case. The cargo is learned from the objective the socket shares with its luggables. Power-cell sockets stay `luggable_socket`, and the range rule still treats both as sockets.
- **Range.** `_objective_ignores_radar_range(unit)` is true while the game holds a marker on the unit within that marker's own draw distance, while a container still holds its objective's luggable, or while one of the passes exempts the unit (a selected, unscanned scan target, or a tentacle of a growth the game is marking). The exemptions are rebuilt every scan. Objective markers stop at 300 m, so the far-away arena starts of Mortis Trials stay off the radar.
- **Growth.** A growth is recognized by the objective's own type, `demolition`, rather than by name, so every mission running the event is covered.
- **Frame.** All six kinds share the game's diamond objective frame (`point_of_interest_top`, 26 px) and a backplate, with a separate icon per category.

`tests/Radar_mission_objective_interactable_spec.lua` exercises each of these rules against fake objective systems.

### Martyr's Skull riddle tracking

Riddle interactables are world interactables: buttons, levers, valves, candles, cranes, gates and switches. They are not pickups. Nothing in their pickup name or interaction data says "riddle", and the same descriptions are used by unrelated doors and buttons elsewhere. Radar therefore recognizes them from recorded, per-mission data in `Radar_mission_objectives.lua`:

```lua
MARTYR_SKULL_RIDDLE_SIGNATURES_BY_MISSION = {
    cm_habs = {
        ["default|default|loc_interactable_button_01"] = {
            fallback = true,
            { x = 143.653, y = -157.591, z = -13.257 },
        },
        -- ...
    },
    -- 15 missions in total
}
```

- **Keys.** Entries are keyed by mission name, then by the signature `interaction_type|ui_interaction_type|description`. Where a description is shared with other interactables, the signature is extended with `|unit_name`.
- **Matching.** A unit matches only when both its signature matches and it stands within 0.1 m of one of the recorded positions.
- **Flags.** `fallback = true` enables coordinate fallback points for an entry. `tentacles = true` marks the entry that growth tentacles block.

**Lifecycle:**

- While the current mission has riddle data and its riddle is unsolved, the interactee scan also classifies interactees whose prompt is not shown yet. That way riddle steps appear before you are standing next to them.
- A used or inactive step is not classified, so completed steps clear one at a time.
- `MARTYR_SKULL_RIDDLE_SOLVE_DOORS_BY_MISSION` lists the doors that open when a riddle is solved (`require_all` where there are several). Once they report an open state in `door_system`, the mission is latched as solved, and every riddle marker and fallback stops until the mission resets. Missions without solve-door data rely on the per-step lifecycle alone.

**Coordinate fallbacks.** Some riddle units are not always visible to the interactee scan; currently this applies to the three `cm_habs` buttons. For entries with `fallback = true`, each recorded position is tracked as a point (`_track_point`, source `martyr_skull_riddle_coordinate_fallback`), so the marker exists even before the unit is observed. A fallback position then follows this lifecycle:

- A live riddle interactable within about 0.5 m replaces the point.
- A unit seen at the position feeds its state. Used retires the position, including on a hot join into a riddle that is already used. Seen active and later inactive retires it. Seen active again clears the retirement.
- A unit that is inactive and unused from the start stays visible, and failed state reads never retire anything.
- Retirement survives the per-tick point rebuild and toggling Radar. It is cleared by the mission reset.

**Tentacles.** On Smelter Complex (`dm_forge`), growth tentacles within 8 m of the riddle's door button and no more than 3 m above or below it carry the riddle marker rather than the daemonic growth marker. Any other tentacle near the button gets no marker at all, including the one above the skull that is not needed to solve the riddle, and so does every tentacle there once the riddle is solved.

**Presentation.** The kind is `martyr_skull_riddle_interactable`, in the Martyr's Skull settings group (`show_martyr_skull_riddle_interactables`, the group's icon size and highlight settings). It uses the Martyr's Skull marker and highlight color through a color alias. That color is shared and stays visible in the menu while the Skull marker itself is **Off**.

`tests/Radar_martyr_skull_riddle_lifecycle_spec.lua` covers the fallback lifecycle, and the objective spec covers the `dm_forge` tentacle attribution.

**Debug workflow.** Enable **Debug logs** (`debug_mode`) in the Debug tab. Each line below is written to the DMF log once per key per mission, and nothing is logged while debug mode is off:

- `Unclassified interactable: mission=… signature=… unit_signature=… position=…` for every interactable Radar does not classify. The signatures use the table's format, so a new riddle step is added by copying its signature and position into `MARTYR_SKULL_RIDDLE_SIGNATURES_BY_MISSION`.
- `Classified Martyr's Skull riddle interactable: …` confirms a match.
- `Door candidate: mission=… state=… nearest_riddle_point=…` lists every door on a riddle mission with its state, to find the solve doors.
- `Martyr's Skull fallback state: …` and `Martyr's Skull riddle solved: … reason=…` trace the fallback lifecycle and the solve latch.

## Compatibility Integrations

All three integrations are optional. Radar never requires any of these mods. Each integration resolves the other mod lazily, so no load order is needed, and fails safe: when the other mod is missing, disabled or silent, it contributes nothing and the rest of Radar is unaffected. Radar bundles no code, data or assets from any of them.

### Respawn Rewind

The Respawn Rewind mod works out which respawn beacon is active, where the run-back threshold lies and, in its practice mode, the whole respawn layout of the mission. It publishes all of that as ordinary HUD world markers of type `respawn_rewind`. `compatibility/Radar_respawn_rewind.lua` is a read-only consumer of those markers. Radar does not re-implement the beacon selection; the rules stay in the one mod that tracks them.

**Resolution.**
- The other mod is looked up with `get_mod` under the names `RespawnRewind`, `respawn_rewind` and `Respawn Rewind`.
- A mod whose `is_enabled()` is not `true` is skipped.
- While the mod is unavailable, the lookup is retried at most every 5 seconds and nothing else runs: no world marker request and no targets.
- The whole scan is skipped while every respawn kind is **Off**.
- The resolved mod is forgotten on mission reset and looked up again for the next mission.

**Import.**
- On the droppable scan tick the module reads the world marker list through `_safe_world_markers_list` and keeps markers whose `type` is `respawn_rewind`.
- Unit markers are positioned through their unit. Position markers are read by unboxing their `Vector3Box` inside `pcall` and copying the result; the engine vector is never kept.
- Each recognized marker becomes a point with the id `respawn_rewind:<role>:<marker id>`. Points are rebuilt on every droppable tick, so a marker that Respawn Rewind removes stops being tracked on the next one.

**Classification.** Each marker is assigned one of four roles:

| Role | Radar kind | Respawn Rewind marker shape | Default display |
| --- | --- | --- | --- |
| `active` | `respawn_active` | Unit marker | **Icon + Distance m** |
| `runback` | `respawn_runback` | Position marker | **Icon + Distance m** |
| `practice_beacon` | `respawn_practice_beacon` | Unit marker | **Off** |
| `practice_line` | `respawn_practice_line` | Position marker | **Off** |

The role is resolved in this order:

1. `data.role`, when Respawn Rewind provides a known role. This is the preferred contract, and a future Respawn Rewind that sets it needs no change in Radar.
2. Respawn Rewind's icon color (`data.color`), accepted only when it agrees with the marker shape.
3. Respawn Rewind's untranslated label (`Respawn`, `Respawn | 29m`, `Respawn 3`, `Run back`, `Stay behind`, `Hold back`, `3 ends`, `Line`), also checked against the shape.

The color step exists because a numberless practice beacon and the active respawn both read exactly `Respawn` once Respawn Rewind's distance text is off. A marker that none of the three recognizes is ignored, since drawing a practice set as high-priority active respawns would be worse than drawing nothing. Malformed marker data never stops the scan.

**Run-back offset.**
- `Run back | 29m` and `Stay behind | -12m` report the team's offset from the threshold, not a distance to the marker. The module stores it in the point's meta (`respawn_status`, `respawn_offset_text`), and the HUD shows it in place of Radar's distance while **Show run-back offset** is on.
- `Hold back` is Respawn Rewind's fallback where no main path exists. Its number is a plain distance, so no offset is taken from it.
- Meta tables are reused per point id and cleared on every scan, so a stale offset never survives.

**Practice markers.** They cover the whole map. With **Practice markers in overview only** on, they are tracked only while the overview is open. The rule is applied inside the module rather than in the shared target filter, so the hot filter path stays untouched.

**Radar-side rules.**
- Respawn kinds are not items, so **Tagged items only** never hides them.
- They keep vertical arrows and are never hidden for height.
- The active respawn (priority 620) and the run-back threshold (610) outrank the marker limit and draw on higher layers.
- Both ignore the radar range and are pinned to the edge. The practice markers keep priority 0 and the normal range.

**What Radar never does.** It never hooks Respawn Rewind or any HUD element for this. It never creates, removes or edits Respawn Rewind's markers, never changes its settings, and never runs its beacon code. Radar's respawn colors start from Respawn Rewind's own colors but are ordinary Radar settings from then on.

**Tests.**
- `tests/Radar_respawn_rewind_spec.lua` covers classification, including the color-against-shape and label-only paths. It also covers position copying, marker removal, a missing or disabled Respawn Rewind, the idle path with every kind off, malformed data, run-back offsets including the stale-offset case, the overview rule and the mission reset.
- `tests/Radar_mission_objective_wiring_spec.lua` pins the kind registration, the priorities, the glyphs and the "requires Respawn Rewind" text in every language.

### SafeRoute

The [SafeRoute](https://github.com/Vansinnet/SafeRoute) mod works out from the level seed which road a mission keeps at each branching path, for example at Spillway's two forks. It publishes the result as ordinary HUD world markers of type `SafeRoute_marker`: a **SAFE ROUTE** marker on the kept road and a **WRONG WAY** marker on every other road. `compatibility/Radar_safe_route.lua` is a read-only consumer of those markers. Radar does not re-implement the crossroad selection; the rules stay in the one mod that tracks them.

**Resolution.**
- The other mod is looked up with `get_mod("SafeRoute")`, the name SafeRoute registers with DMF.
- A mod whose `is_enabled()` is not `true` is skipped.
- While the mod is unavailable, the lookup is retried at most every 5 seconds and nothing else runs: no world marker request and no targets.
- The resolved mod is forgotten on mission reset and looked up again for the next mission.

**Mission gate.** SafeRoute marks only missions whose main path has branching roads. The game picks the road of every crossroad once, as it builds the mission's main path manager (`Managers.state.main_path`), on clients too, and keeps the picks in `_chosen_crossroads` only when the main path has crossroads. The module reads that field once per manager, which is once per mission, and caches the answer. On a mission without forks the scan stops after comparing the manager, before any world marker request. The gate covers Spillway and any other mission with forks, with no mission names listed. While no manager exists yet nothing is cached, and the mission reset drops the cached manager and answer.

The gate fails open. `_chosen_crossroads` is an internal field, and a game update that stored the picks under another name would otherwise read as a mission without forks and take the markers off the radar while SafeRoute still placed them. So an absent field is confirmed through the game's own `is_crossroad_segment_available`, called once with a crossroad id that does not exist. That method reads the picks wherever the game keeps them and returns `nil` only when there are none. Any other result, a field of an unexpected type, a missing method or a raised error counts as a mission with forks, and the scan keeps running.

**Import.**
- The scan is skipped while both SafeRoute kinds are **Off**.
- On the droppable scan tick the module reads the world marker list through `_safe_world_markers_list` and keeps markers whose `type` is `SafeRoute_marker`.
- SafeRoute's markers are position markers. They are read by unboxing their `Vector3Box` inside `pcall` and copying the result; the engine vector is never kept.
- Each recognized marker becomes a point with the id `safe_route:<marker id>` and the source `safe_route`. Points are rebuilt on every droppable tick, so a marker that SafeRoute removes stops being tracked on the next one.

**Guide dots.** SafeRoute also draws guide dots about every 2 m along its recorded routes, under the same marker type. They are not imported, since dozens of them around every fork would fill the marker limit. A marker is a guide dot when `data.safe_route_guide` is `true`. Where SafeRoute sets no such field, as in 1.2.0, a dot is recognized by `data.check_line_of_sight == true`, because the dots are the only SafeRoute markers that hide behind walls.

**Classification.**

| Role | Radar kind | SafeRoute 1.2.0 icon | Default display |
| --- | --- | --- | --- |
| `safe` | `saferoute_safe` | `content/ui/materials/hud/interactions/icons/location` | **Icon only** |
| `wrong` | `saferoute_wrong` | `content/ui/materials/hud/interactions/icons/attention` | **Icon only** |

The role is resolved in this order:

1. `data.safe_route_role`, when SafeRoute provides a known role. This is the preferred contract, and a future SafeRoute that sets it needs no change in Radar.
2. SafeRoute's icon (`data.icon`).

The label is never read, because SafeRoute localizes it. A marker that neither step recognizes is ignored. Malformed marker data never stops the scan.

**Radar-side rules.**
- SafeRoute kinds are not items, so **Tagged items only** never hides them.
- They keep vertical arrows and are never hidden for height, since SafeRoute shows its main markers through walls.
- The safe route (priority 590) and the wrong way (580) outrank enemies and pickups under the marker limit, below the live-event and respawn markers, and draw on higher layers.
- They wear the objective frame (`point_of_interest_top`, 26 px) on the objective backplate, with SafeRoute's icon at its own share of the frame (28 of 52 px, so 14 px). Each kind registers a frame and a backplate color of its own (`frame_prefix` and `plate_prefix` in `_add_marker`, read through `mod:get_marker_frame_color` and `mod:get_marker_plate_color`), which the HUD uses in place of the shared objective frame and backplate colors. Kinds without them, every mission objective kind among them, keep the shared colors.
- Both follow the normal radar range. SafeRoute's own marker range (`data.max_distance`) is not applied on the radar.

**What Radar never does.** It never hooks SafeRoute or any HUD element for this. It never creates, removes or edits SafeRoute's markers, never changes its settings, never reads its private state and never loads its route tables. Radar's route colors start from SafeRoute's own colors but are ordinary Radar settings from then on.

**Tests.**
- `tests/Radar_safe_route_spec.lua` covers classification, including explicit roles against the icon fallback and labels that never decide. It also covers guide-dot filtering, position copying, malformed data, the idle path with both kinds off, the mission gate (no forks, an empty crossroad table, a main path that does not exist yet, one read per mission, and failing open for moved picks, an unknown field type, a missing or raising crossroad lookup), marker removal, a missing, disabled or late-loaded SafeRoute and the mission reset.
- `tests/Radar_mission_objective_wiring_spec.lua` pins the kind registration, the priorities, the icons and colors, the normal range, the mission gate ahead of the world marker request, and the "requires SafeRoute" text in every language.

### Strikemap

`compatibility/Radar_strikemap.lua` consumes the public geometry API of [Strikemap](https://www.nexusmods.com/warhammer40kdarktide/mods/1022). The player-facing behavior is described in [Strikemap integration notes](#strikemap-integration-notes).

- **Loading.** It is an explicit module, loaded by `Radar.lua` and by `ui/Radar_strikemap_geometry.lua`. `mod:io_dofile` re-runs the file on each load, so the singleton is cached on `mod._strikemap_compatibility`.
- **Resolution.** Strikemap and its versioned API are resolved lazily, so `Radar.mod` needs no `load_after`. Radar registers as a geometry consumer, validates the map context (walkable triangles and their spatial index) and the optional vector context, and caches both per geometry revision.
- **Status machine.**
  - `waiting` and `map_unavailable` retry after an interval.
  - `active` polls Strikemap for new geometry revisions.
  - `incompatible` and `error` stay until a reset (a map geometry source change or a mod reload).
  - Each status change is logged once. Drawing errors in the renderer are reported back to the module instead of being raised.
- **Callbacks.** The module chains `mod.on_setting_changed` and `mod.on_disabled`, and adds `mod:reset_strikemap_integration`, which the mission reset in `Radar_tracking.lua` calls.
- **Ownership.** Only the floor plan is imported. Every marker, filter and interaction stays Radar's own.

`ui/Radar_strikemap_geometry.lua` draws the floor plan from those contexts.

- **Floor reference.** The bands are measured from a floor height picked in the Radar player's grid cell. The pick works like Strikemap's own reference for maps without levels:
  - the triangle under the player wins, scored by its height difference, 1.6 times over above the feet;
  - otherwise the nearest triangle centre within 4 m;
  - pits are guarded: a pick more than 4 m off falls back to the nearby pick, then to the raw height.

  The shown height eases with a 0.24 s time constant, and the pick is renewed after 0.25 m of movement or a new revision. It snaps for:
  - another source map (a new triangle array, fewer triangles or another map id);
  - another Radar player revision;
  - a missing or rewound gameplay time;
  - a pause over 0.5 s.

  A live revision of the same map keeps easing, as Strikemap does, so a growing Expedition map never flickers between treatments.
- **Floor pieces.** On a baked mission map the current floor is a connected piece of the floor plan instead of the ±2.5 m band. A map counts as baked when its vector context has stair transitions and no deck hatching, because API v1 has no flag for it; Strikemap's runtime-built Expedition layers hatch every triangle and have no transitions. Without a vector context the bands apply.
  - Triangle corners are matched at 1 cm, and triangles sharing an edge with at most 3 m between their heights join one piece (union-find). Triangles on the same edge key are chained, so decks stacked on the same corners stay apart.
  - The build handles 2,048 triangles per frame and then 256 contours per frame. With the JIT off that is at most about 1.2 ms in a frame and 4 to 27 ms in all on the shipped maps, measured offline. Until it is done the bands apply.
  - The floor pick records its triangle, and a triangle of the current piece scores 1.2 less, as in Strikemap's level picker, so a landing never flips the floor.
  - The lit piece is the current fill whatever its height or the floor ranges. Every other triangle in range is a floor below or above by the sign of its height difference.
  - A contour takes the piece of the triangle on its edge with the closest height within 1.5 m, else the piece its end points' first triangles share, else that of a triangle with an edge through its midpoint. The lit piece's contours are walls, other pieces' contours are outlines above or below, and contours without a piece keep the bands.

  Checked offline against Strikemap's own baked levels, with the map files read only for that check: on all 25 shipped maps the lit area matched Strikemap's at 92 % on average within 30 m (75.6 % with the bands), and on `fm_resurgence`, through this module, at 96.5 % within 25 m (74.5 %). The misses are the companion levels Strikemap lights with yours, which overlap your floor and cannot be derived from the triangles.
- **Composition.** Each frame first lists the triangles and vector segments in range by band and line class, then draws them in a fixed order on the three layers above the pass layer:
  - the geometry layer gets the below fill, below hatching, dashed below contours, the current fill and the above fill, relying on submission order within a layer, as the live navmesh layer does;
  - one layer up gets above hatching and slope marks;
  - two layers up gets above contours and walls.

  Four `pcall` steps keep the error isolation:
  - selecting geometry and drawing the below fill;
  - selecting vectors and drawing the lower vectors;
  - drawing the current and above fills;
  - drawing the upper vectors.

  A geometry error is the sticky `error` status. A vector error disables vectors for the revision, and a failed vector selection skips the upper vectors of that frame. Triangles go through the shared `ui/Radar_triangle_clipper.lua` for every radar shape.
- **Vector filters.**
  - `dead_contours` entries are left out of the contour index and checked again while selecting, because the set grows in place.
  - Walls are the lit piece's contours, or the current band's without floor pieces, extended by half their width before clipping.
  - Stair records (`stairs`) are neither indexed nor drawn. They are the edges where Strikemap's finer source mesh steps in height, not edges of the exported triangles: none of `fm_resurgence`'s 786 records lies on an exported corner, and their angle to the climbing direction is spread evenly from 0 to 90°. Drawn as they are, they read as scratches. Three offline attempts to rebuild stairs from API v1 data alone (averaged corner heights, one plane per stair region, flights clustered from the records) gave zig-zags, hatched open halls or, at best, lines at 70 % of Strikemap's flights with 23 % of them misplaced, so none of them shipped.
  - Slope marks keep to the current band, dashed.
  - Dashes are anchored to the world: a power-of-two period in metres at least 7 unscaled pixels long, phased along each line from its lower-x end.
- **Caches.** The triangle grid and the vector indices are keyed by context table and revision. The floor pieces are keyed by the triangle and contour arrays, which Strikemap hands out with every context of a map. The floor reference is keyed by source map and Radar player. `mod._strikemap_geometry_renderer_reset` clears all of them with the per-frame lists.
- **Not possible with API v1.** These need data Strikemap uses internally but does not export. They are the request list for a later conversation with Strikemap's author, not dependencies:
  1. Level metadata: triangle-to-level membership, contour level and wall/doorway relations, level bounds and companion levels. Radar's floor pieces approximate the levels, but only this data lights companion levels together, keeps doorways open and would remove the need to infer which maps are baked.
  2. Stair-flight records `cx, cy, dx, dy, zlo, zhi, level`, with each flight's length along its climb and width across it, so Radar can mark the flights on the floor plan. Strikemap draws its step symbol from these records.
  3. A spatial index for the flights, or stable ids to build one.
  4. A documented capability and revision lifecycle contract for those additions.

  Two more gaps would help. API v1 cannot tell runtime-built layers from baked ones, which a wall classifier for Expedition edges would need and which the floor pieces infer from transitions and hatching. And in Strikemap's geometry-only mode, runtime vector layers grow by at most 1,500 triangles per revision, so Expedition contours can lag behind the triangles.
- **Tests.** `tests/Radar_strikemap_geometry_spec.lua`.

## Settings and Migration

3.0.0 moves the menu from the Radar-specific integration with Alf's Mod Settings Extensions to DMF's native options API. Radar no longer uses per-widget `tab`, `tab_overrides`, `get` or `change` fields, and `Radar.mod` no longer loads after Alf's extensions.

### Files

| File | Role |
| --- | --- |
| `Radar_data.lua` | Returns the DMF mod data: `name`, `description`, `is_togglable` and the `options.widgets` tree. It also defines `mod:migrate_marker_enabled_dropdown_settings`. |
| `Radar_color_settings.lua` | The color registry that the menu, the runtime and the HUD read, plus the color migrations. |
| `Radar_localization.lua` | Titles, option labels and `<setting_id>_tooltip` strings. |
| `Radar/Radar.mod` | The UI packages DMF loads and releases. |
| `Radar/info.json` | The release metadata DMF shows in the options header. |

### How the menu is built

The widget tree is declared inline in `Radar_data.lua`, with one top-level `group` per tab, which DMF turns into its native tab navigation. Four passes then post-process it:

1. **`_apply_marker_enabled_dropdowns`** turns the marker checkboxes listed in `MARKER_DROPDOWN_PRESENTATIONS` into icon / off dropdowns. The player marker becomes the player style dropdown. Any saved checkbox value is migrated first.
2. **`_insert_color_settings`** adds the native `color` widgets registered in `Radar_color_settings.lua`:
   - A color owned by a single marker becomes a sub-widget of that marker's widget.
   - An icon color under an artwork dropdown gets `show_in_mode = "icon"`, since artwork is never tinted.
   - A color can name its own `show_in_mode`, one mode or a list of modes. The improved crate colors are shown only in the two color modes of **Improved crates**.
   - Colors marked `shared` are inserted as siblings so they stay visible. These are the boss colors, the Martyr's Skull colors and the puzzle state colors.
   - A group that holds only colors, **Radar Colors** and **Threat awareness colors**, lists them itself through `_color_setting_widgets` and is marked `skip_color_settings`.
3. **`_apply_sub_widget_visibility`** gives every option of a dropdown that has sub-widgets a `show_widgets` list. `off` shows none; any other option shows the sub-widgets without a `show_in_mode` plus those whose `show_in_mode` matches or lists the option. DMF already hides checkbox sub-widgets while the box is unticked.
4. **`_apply_missing_tooltips`** gives every widget without a tooltip the id `<setting_id>_tooltip`.

`tests/Radar_settings_menu_spec.lua` builds this tree for a fresh profile and checks:
- the eleven tabs and their group order
- that no Alf-only fields remain
- the color widgets and the `show_widgets` lists
- that building the menu for a fresh profile saves no setting

### Colors

A color with prefix `p` is saved as one native setting, `p_color = { a, r, g, b }`. Each registration in `Radar_color_settings.lua` names:
- the default value
- the marker kinds and aliases that resolve to the color
- the `anchor` widget the color picker appears under

Radar reads colors through `mod:get_radar_color(prefix)` and the marker and highlight getters. They are cached per prefix, and a chained `mod.on_setting_changed` invalidates the cache. Default marker colors are read from this registry by the enemy definitions, the menu and the HUD fallbacks, so each default is written down in exactly one place.

**Dropdown previews.**
- A dropdown option carries its marker's `icon` and an `icon_style`, one shared style table per color. When a color changes, the options it tints get a fresh style.
- A native option icon is a material and cannot render a glyph. For glyph markers (Diamantine, Plasteel and the respawn markers), the glyph therefore goes into the option label, wrapped in Darktide color tags (`{#color(r,g,b)}…{#reset()}`) and padded to line up with its icon-bearing siblings. The label is rebuilt when its color changes.

### Runtime reactions

DMF's native options ignore widget `get` and `change` callbacks, which the old extension-based menu relied on. Those reactions now run in chained `mod.on_setting_changed` handlers:
- clamping the radar offsets to the screen
- keeping the radar in place when its anchor changes
- re-clamping when the size changes
- mirroring the player marker style
- rebuilding the zoom-key input capture
- rescanning at once when a teammate state icon, coherency or enemy threat awareness option changes, and for threat awareness also reading the enemies' targets again at once
- starting or stopping the performance profiler
- reading the Improved crates options again and rescanning at once
- invalidating the color cache
- re-tinting dropdown icons
- resetting the Strikemap integration

`mod.on_settings_reset` re-applies the default anchor and offsets after DMF has reset every setting. The value normalization the old widget getters did is done by the runtime getters themselves.

### Migrations

| When | What is migrated | Code |
| --- | --- | --- |
| While `Radar_data.lua` builds the menu, before DMF saves the option defaults | Colors saved as the four channel settings `p_opacity`, `p_red`, `p_green` and `p_blue`, plus the pre-color `background_opacity`, are folded into `p_color`. Missing channels take the default, and an existing native setting is never overwritten. The channel keys are deleted afterwards. | `ColorSettings.migrate_channel_settings` |
| Same | `map_geometry_source` is derived from the old `use_strikemap_geometry` and `show_navmesh` toggles, while it has never been saved. | `_migrate_map_geometry_source_setting` |
| Same | `show_rodin_karnak` is saved as `off` while it has never been saved and `show_monstrosities` is `false` or `off`, because Rodin Karnak was drawn as a Monstrosity before he had a setting of his own. Otherwise nothing is written, and DMF saves the **Icon** default. | `_migrate_rodin_karnak_setting` |
| Same | Dropdowns that still hold a saved checkbox value: `true` becomes the enabled mode, `false` becomes `off`. The per-group nearby highlight dropdowns are among them; a ticked box becomes **Outlines**. | `_migrate_marker_enabled_dropdown_setting`, `_migrate_checkbox_display_mode_setting` |
| Same | `nearby_highlight_deployables` is saved as `off` while it has never been saved and the profile still holds one of the old nearby highlight checkboxes, so a profile from the checkbox release does not take the new **Outlines** default for a group it could not tick. Runs before the checkboxes are converted. | `_migrate_nearby_highlight_deployables_setting` |
| `mod.on_all_mods_loaded` | Marker checkboxes to dropdowns; artwork and Expedition POI booleans to dropdown values; the per-breed enemy settings split out of the old common and shooter settings (seeded only while unset); the old teammate checkbox and player style into `show_players`. | `Radar_enemy_definitions.lua` |
| `mod.on_all_mods_loaded` | The old global nearby-highlight opacity and custom color are copied into every per-marker highlight color still at its default, then deleted. Once per profile, the enemy bracket color takes the RGB of a customized enemy background color, latched by `enemy_bracket_color_migrated`. | `mod:migrate_radar_color_settings` |

**Idempotency.** Each migration runs once:
- Retired keys are deleted with `mod:set(setting_id, nil)` rather than reset, so a later start finds nothing to migrate and never overrides a value the player has since set back to its default.
- One-time migrations that cannot be detected from the data are latched with a saved flag instead.
- The channel migration must run before DMF initializes the options, because DMF saves the default of every native color setting that is still unset. That is why it lives in `Radar_data.lua` rather than in `on_all_mods_loaded`.

## Performance profiling

**Performance profiling** (`debug_profiling`) in the Debug tab measures how much CPU time Radar itself uses. It is off by default. While it is off, the input hook, the tracking update and the HUD draw only test a flag. Turn **Debug logs** off while profiling, because debug mode builds log keys inside the marker draw loop and would distort the draw times.

Switching it on writes `[Radar] profile | started` to the DMF log, with the clock it uses, the clock's resolution and the cost of one read; switching it off writes `[Radar] profile | stopped`. If the setting is already on when the game starts, the start line appears while the mod loads. Without a start line, profiling is not running.

Every 5 seconds of frame time, Radar writes a summary, six lines starting with `[Radar] profile`:
- Timings are milliseconds (`_ms`) or microseconds (`_us`), given as `avg/p95/max`. The 95th percentile covers the last 1024 samples of the window.
- Counts are given as `avg/max`, and rates per second.
- A window without any input read, update or draw is dropped.

| Line | Fields |
| --- | --- |
| `profile` | Window length, the clock with its resolution and the cost of one read (`performance_counter` is the engine's high-resolution timer, `os_clock` the fallback), frame rate and frame time, and the settings the numbers depend on: radar on, overview open, marker update rate, map geometry source, nearby highlights, marker limit. |
| `profile input` | Action reads through the `InputService` hook per second, how many were zoom scroll actions (`candidates`), how many of those were swallowed, and the time of the capture check for other actions and for candidates. |
| `profile update` | Tracking updates per second, and updates skipped as same-timestamp duplicates, blocked (no usable Radar player, such as while dead, captured or with nobody to spectate, the hub, a disabled game mode) or disabled (radar off). `runtime_ms` is the runtime check and snapshot refresh every update pays; `scan_ms` is a whole scan update. Then scans per second for each tier, and `threat_ms` and `threats/s`, the enemy [threat awareness](#enemy-threat-awareness) pass and how often it ran (it stops at once while every category is off). |
| `profile scan` | Time per scan of the moving tier (enemies, teammates, companions), the droppable tier (interactees, smart tags, tracked points) and the static tier (chests, destructibles, hazards), and of the collection after them (pruning, target filtering, clustering and sorting, highlights, outlines, snapshot). Per scan, the collected targets, the targets left after the marker limit, the screen highlights and the tracked units. |
| `profile draw` | HUD draws per second and the draw time: total, the draw check (`gate`), scenegraph and pass setup, the draw cache with its refreshes per second, the radar size, range, rotation and geometry checks (`layout`), the radar frame and guides (`frame`), the map geometry layer (`geometry`, only while one is drawn), the markers with the markers drawn, the overview legends, zoom indicator and Pox Gas hazard indicator (`overlays`), the screen highlights, and the widget cleanup and pass end (`finish`). For either map geometry source, per draw, the triangles selected around the player, those left after the radar shape check (`geometry_in_shape`) and the `Gui.triangle` calls of the floor fills (`geometry_triangles`). The [hazard patches](#hazard-patches) and [Pox Gas](#pox-gas) zones are timed on their own (`hazards`, only while one is there), with their `Gui.triangle` calls (`hazard_triangles`). |
| `profile markers` | The marker step split into its parts, each added up over all markers of a draw: projecting the target onto the radar (`project`, also for targets that end up off the radar), picking its visual and sizes (`visual`), drawing brackets and the facing arrow (`brackets`), updating the pooled widget (`widget`), drawing it (`widget_draw`) and drawing its value and distance texts (`text`). Each part is given per draw as `avg/p95/max`, then as microseconds per drawn marker. The radar's facing direction, read once per draw before the markers, counts towards the marker step but not towards any part. While profiling, each part adds two clock reads per marker. |

Each successful navmesh build also writes one `[Radar] profile build` line, outside the 5 second summary: where it ran (`state_entry` on entering the mission, `draw` on a radar draw), its total time split into the engine's visual representation build (`visual_ms`), reading the triangles (`triangles_ms`) and building the bucket grid (`buckets_ms`), and the number of tiles and triangles.

At the low, medium and high marker update rates the moving tier runs about 4, 10 and 20 times a second, the droppable tier 4 times and the static tier twice a second. Rates come out slightly lower at low frame rates, because a scan waits for the first frame after its interval. During an overview zoom transition, scans run every 0.05 seconds.

Each timing starts from a fresh engine counter handle and is read within the same frame, the way the game uses these handles. Every timing includes a clock read, whose cost the start line reports. Compare like with like, before and after a change:
1. Radar disabled in DMF (compare the game's frame time), then enabled with few targets nearby.
2. Dense combat with many enemies and pickups.
3. Low, medium and high marker update rate.
4. Overview mode with many markers, zooming with the mouse wheel.
5. Map geometry off, live navmesh and Strikemap.
6. Nearby highlights on and off.
7. Rebound zoom keys, mission transitions, death and respawn, and switching the radar off and on.

## Liquid area capture

The game keeps a Scab Bomber's fire, a Tox Bomber's gas and a burning barrel's fire as liquid areas, and Radar draws the hostile ones as [hazard patches](#hazard-patches). `Radar_liquid_areas.lua` records what Radar can read of every liquid area, so the drawing can be checked against the game, and only while **Debug logs** (`debug_mode`) are on. While they are off it tests that setting and nothing else.

**What is read.** Each liquid area is a unit in the game's `liquid_area_system`. Its extension keeps the patch as cells on a hex grid in `_flow`, a cell being its position and whether it is filled (`full`), and names its template in `_area_template_name`. The host's extension spreads the cells and applies the patch's buff; a client's extension holds what the host sends it. Both are read through these fields alone at the end of every scan, which is 4, 10 or 20 times a second by the marker update rate. Nothing is hooked or changed.

**A cell's region.** The game applies a patch to a unit whose position falls into a filled cell. Its grid makes that region a rectangle around the cell's center: one cell size wide along world X and 0.866 cell sizes deep along world Y, each row shifted by half a cell. The capture tests the Radar player's feet against the same rectangle. On a client each cell's position arrives rounded to steps of about 0.12 m, so the tested rectangle sits up to 0.06 m off the game's along each axis, and a `feet` line can report no cell for one scan while the player crosses from one cell into the next.

The lines start with `[Radar] liquid area`:

| Line | Written | Fields |
| --- | --- | --- |
| `template` | Once per game start, for every template of the game | Life time, cell limit, cell size, layer height, the buff inside the patch, the buff after leaving it, and the side relation. |
| `capture` | Once per mission | The units at that moment, whether the game is the server, whether the templates could be read, and the marker update rate. |
| `new` | When a patch is first seen | Its id for the lines that follow, its template and extension class, its cells and how many are filled, its position and its template's values. On the host also the time it has left and its own cell limit. |
| `cells` | On every change of a patch's counts, at most 80 times per patch | Gameplay time, age and both counts. |
| `shape` | Once, when the counts have rested for a second | The extent on each axis, and the distance from a cell to its nearest neighbor, smallest to largest, for up to 128 cells. |
| `dump` | With `shape`, for the first three patches of a template | Ten cells to a line, each as `x,y,z,filled`. |
| `gone` | When a patch's unit has left the system | How long it was seen, its last and highest counts and the number of changes. |
| `feet` | When the cell under the Radar player's feet or a patch buff on that player changes | The patch, whether its cell is filled (`full`) or still spreading (`rim`), the feet's height above the cell and the patch buffs present. The game shows buffs on your own unit only. |
| `limit` | Once per mission | More than 48 patches exist at once. The others are followed as followed ones end. |
| `read failed`, `capture failed` | Once per cause | A unit without cells is skipped. Any other failure rests the capture for 5 seconds. |

Offline, with the JIT compiler off as in the game, one capture takes about 0.05 microseconds per cell: 33 microseconds for ten patches of 60 cells.

## Testing

`tests/` holds standalone LuaJIT specs that need no Darktide session. Each spec:
- loads the production files by repository-relative path with `loadfile`
- runs them against a fake `mod`, fake engine APIs and fake extension systems, or installs the real installer modules into a fake shared environment
- asserts on the result, prints a summary, and exits with status `1` if anything fails

There is no test runner or CI configuration. Run a spec from the repository root, for example:

```bash
luajit tests/Radar_settings_menu_spec.lua
```

| Spec | Contracts it protects |
| --- | --- |
| `Radar_cyber_mastiff_pin_spec.lua` | A Cyber Mastiff on its target, with the real runtime helpers, players and tracking modules through the real collection: a mastiff within 2 m of the tagged enemy it pins beyond the range kept at the edge with it under **Tagged enemies only** and drawn above it, a mastiff just outside the range kept on an enemy just inside it, and a mastiff 5 m from its target or without one, and a hacking servo skull, kept to the range; a mastiff pinning its target without a heading until it lets go, and one on an enemy it does not pin, or still running to one another mastiff pins, keeping its own; and **Companion marker range** (Normal while unset) on Infinite keeping a far mastiff and servo skull at the edge but no teammate, the teammate range keeping no companion, and the option named in every language the teammate one is. Through `_supported_ability_marker_state_for_unit`: an enemy under a Cyber Mastiff's or Servo Skull's attack order ability-marked by the game's `companion_order_target` outline, in the colour of the game's outline settings or, without them, Radar's own red, and no longer by the `adamant_smart_tag` name of 1.13.4; the Sister Novitiate's double tag ability-marking through the Veteran's `veteran_smart_tag` outline, with an attack order counting alongside it. |
| `Radar_elevation_fade_spec.lua` | Elevation fading. With the real runtime helpers and tracking modules: the default curve (100 % through 2 m, 67.5 % at 5 m, 35 % from 8 m, above and below), configured curves, invalid, non-finite and out-of-range settings falling back or clamped, an end at or below the start as a step with no division, and, through the real collection, every kind getting its height difference, a category switched off keeping its opacity while others fade, a changed curve on the next scan, the vertical hide unchanged, hide-exempt and infinite-range targets still fading, unreadable heights, pooled targets and later scans never keeping an earlier fade, cluster targets, every target the marker limit keeps, and the barrel blast outlines handed that very list once per collection, without a barrel beyond the radar range and cut to the marker limit. With the real enemy definitions: every marker kind mapped to its category's toggle, enemies by category, teammates and player tags apart, unknown pickups with Common Pickups. With the real settings menu: the curve at the end of Limits & filtering, each of the 23 toggles in its own category's section (an enemy category's after its vertical arrow and facing options) with their defaults, their text in every language, and every localized text surviving DMF's `string.format`. |
| `Radar_enemy_threat_spec.lua` | Enemy threat awareness, from an enemy's replicated target to its marker. With the real enemy definitions: every enemy kind follows its category's checkbox and the bosses the boss checkbox, all off at first, while Misc enemies (Ritualists) never show it, even with every checkbox on; the frame and backplate drawn at twice the brackets, never twice the background's box. With the real runtime helpers and tracking modules over a fake game session: a minion's `target_unit_id` read as targeting the Radar player, another unit or none, and as unknown whenever the field, game object, session or Radar player's id cannot be read; nothing but the replicated field is consulted; only drawn enemies of an enabled category are read, once per pass and never when the marker limit cuts them; a new Radar player read against at once with nothing of the old one kept; nothing read while every category is off; a pooled target never keeping a state; the states dropped when the radar stops or the mission ends; Rodin Karnak following the boss marker range like every boss but the Daemonhost. With the real HUD element: every enemy of the real definitions with a background drawing it as the backplate in its own background color instead of its disc, hordes and bosses keeping their icon on the shared backplate color, the frame in the shared colors and in the targeting color only while the enemy targets the Radar player, the flash once per confirmed acquisition (never on first sight, after a gap, from an unknown target or for a new Radar player), two enemies of one kind apart, the flash smooth between reads and kept through a color change, a pinned enemy drawn as without threat awareness until it is freed, the layer drop by render layer, a boss's distance text kept, the emblems of the Daemonhost, Captain, Karnak Twins and Rodin Karnak drawn a quarter smaller inside the frame and nowhere else, Rodin Karnak drawn from his own kind's presentation while every Monstrosity keeps the skull, his breed included, his emblem in his kind's marker color over his skull filled in its fill color, or white without one, the fill kept inside the frame, the fill covering his skull and showing nowhere past his emblem at every drawn size from 4 to 96 px, no garbage per frame, and the texts in every language. |
| `Radar_hazard_patches_spec.lua` | [Hazard patches](#hazard-patches), with the real module against a fake liquid area system with client and host extensions and the game's template table. All three options off reading nothing of the game, the options asked before the system, each family following its own, and a family switched off dropped on the next scan. The allow-list: all 21 templates as their family, a Dreg Tox Flamer's three as a fire family of their own under the fire option, with the two buildups faint, and no cell read of a player's, an Expedition item's, an uncaptured or an unknown template. Footprints: a client's rounded cells giving the host's rectangles for every cell size, a pool of Hab Dreyko's own slime as a client captured it drawn on its 60 filled cells and none of its rim, the rectangles covering exactly the cells the game's own rounding calls filled, once, the rim left out, a row's run as one rectangle with rows half a cell apart, a grid position drawn once and a second level on its own, and a run ending where the height leaves half a metre, with its mean height. A patch's life: rebuilt only when a count changes, a resting scan and the renderer's question creating no garbage, a painted patch followed until its unit goes, cells cleared during its life leaving its rectangles, the others keeping their order, and a reused unit followed anew. A unit without a readable position asked again, a template without a cell size never drawn, a cell off the grid refusing its patch alone, a failing scan dropping its state, resting 5 seconds and recovering, the mission reset, disabling the mod, and the debug lines. With the real patch renderer and clipper: the layer active only while a patch has a rectangle, two triangles per rectangle in the family's color on circle, square and auspex radars, the current floor band in full, other floors faint and nothing beyond the floor ranges (settings, clamps, the overview's 30 m), a buildup faint on every floor, the Pox Gas zones under the patches with a warning zone faint on every floor, faint rectangles before full ones in a fixed order, the color settings with colors made in every frame, clipping to the radar shape with far rectangles left out, the markers' view alignment and north-up without one, a failing draw pausing the layer, a draw creating no garbage, and the debug count line; and the module's patches reaching the radar as the area of their filled cells. With the real HUD element: the frame split around the patches with the live scan, Strikemap and no map geometry, the patches after the floor plan on its layer, and the frame drawn as before without a patch; the radar's corner, size and style and the legends' boxes handed to the Pox Gas indicator in every frame; and, with the real overview legends, zoom indicator and indicator drawn together, every legend part inside a box the HUD noted, the indicator pushed clear of them below and left of the radar, unmoved at its default place, and back where it was once they leave; and a triggered barrel's marker in the flash's yellow at the start of each flash, in its own color between flashes and at rest. Also a Defend the Faithful shrine area, which makes the layer active on its own and is drawn first, under the gas zones and the patches, in the shrine gold. |
| `Radar_hazard_zones_spec.lua` | [Hazard zones](#hazard-zones), with the real module against fake game objects shaped like the game's: a mine's projectile effect extension and, on the host, its damage extension; an Expedition game mode's environmental modifier handler with the running modifiers and their strike entries; vortex and hazard prop extensions. One safe hook on the projectile effects recording the Twins' and the mutator's mines and nothing else, a mine shown from its landing with its template's radii, faint until armed, a bounce keeping the first arming time, the fuse flashing until the blast and a quarter second past it, a mine first seen by its fuse armed at once, the host's own arming, fuse and blast, the option hiding mines while they are still followed, and a mine's place read until it is armed. Each blast's reach of its radius and 1 m more above and below a player's feet: a mine's from its template's blast height, a negative one applied and one that is not a finite number taken as none, or the game's, a strike's and both barrels'. Strikes: only those the game warns of, from the warning until the bolt lands with the delay counting only once the warning runs, the event's radius and the strike's own wind-up, the game mode asked once outside an Expedition and its environmental modifier handler asked for once and kept in one, a game mode without the handler, a failing getter or none handed out drawing no strike and asked again on the next scan, a modifier started later followed, the option dropping the strikes and an unreadable strike not drawn. Vortices: radii from the extension and its template, a pull reaching from half the vortex's height below it to its height above it, or the game's 13 m without a usable height, followed on every scan, faint before their first update, while they start up and while they die down, followed anew with another extension and gone with their unit. Barrels: the game's blast radius by content, the outline drawn while triggered, always or never, a content that arrives later, a broken barrel and one that leaves, each kind's outline following its own option and drawn only while the barrel's marker is among the targets tracking last handed over, between droppable ticks too, wherever its marker stands in the list, and none before the first handover, and the fuse by the host's own timer or a client's first sight, which the outline flashes over. Rodin Karnak: found among the bosses once by breed and asked again while his breed is unknown, his dance listed hidden at its middle, a wave from each change of the safe ring and never at first sight or for a ring the dance lacks, the burn from the game's flag only from shortly before the action data's burn timing, the flash until the burn, a wave whose start fell in a pause of over a second without a read, as while the player is dead, left out, also across a burn, and a wave that ran on through such a pause kept with its burn, a dance ending when the game stops it or no wave follows, a stop still set as the next dance changes its ring, the action data read once per mission with the game's values for broken data, the option dropping the dance unread and bringing it back, a boss leaving or getting another extension, a failing scan and the mission reset dropping the dance until its next wave, a dance's scans between the droppable ticks creating nothing, and the debug lines of a wave, a burn and each kind of end. The zones' order, resting scans creating nothing, a failing scan resting 5 seconds, the mission reset, disabling the mod and the debug lines, a strike's end with the times its warning showed and its bolt landed. With the real layer and clipper, drawn with a main clock far ahead of the gameplay time as in the game: the zones and the barrel flash timed in the zone module's time, a disc as a fan in half of its color's opacity, an outline as a band two pixels wide, a mine's fill reaching its outline's corners, a vortex's grab zone running on to its pull outline in a band at half the fill's opacity on the outline's corners, a zone across the radar's edge cut there on circle, square and auspex radars, outlines around the whole radar and zones beyond its reach handed to no clipper, a barrel's outline only while the barrel lies within the radar range, and at any range in the centered overview, while a mine as far away still reaches in, a zone in a square's corner drawn, a blast of every kind and a vortex in full color up to its reach above and below the player's feet, past short floor ranges too, faint beyond it and gone beyond both, the centered overview's 30 m included, a zone's start and end, a mine faint until armed with its outline and icon flashing in yellow over the fuse, faint out of its blast's reach, a strike's fill growing over a faint disc, a vortex's three zones, a barrel's outline in its marker's color without an icon, a dance filled everywhere but its safe ring with its middle in full and the rest faint until it burns, its two outlines on the fill's corners and flashing together, its colour setting, each ring drawn where it meets the player's height, the middle's reach cut with them, everything out to the outermost ring burning where the safe ring does not reach that height, and nothing out of the dance's reach, its middle and outermost ring ending at its safe ring, and the outermost ring's circle when zoomed out, the icons' place, layer, size and color, an icon no wider than three fifths of its zone's fill or outline, not its faint slow outline, and no smaller than 12 px, their dark outline of eight copies one pixel off one layer below, faint with the icon and dark through a flash, the draw order, the colors made in every frame, a draw creating no garbage, a barrel marker's flashing visual and the barrel's outline flashing with it; and the module's zones reaching the radar where the game keeps its hazards, Rodin Karnak's dance from the fields the game syncs. |
| `Radar_electric_floors_spec.lua` | [Electrified floors](#electrified-floors), with the real module against a fake component system, floor and damage components and damage volumes shaped like the engine's, a polygon with a height. A live floor as its volume on a half-metre grid, asked at the middle of its height and lifted when tall; active in full, charging faint, idle and stateless not drawn, a known footprint never sampled again; an L, a diamond and a slanted strip covering exactly the cells whose center lies inside, equal rows joined; the sampling budget with the live floors first and a large live floor filling in; unreadable volumes (none, refused points, two points, no height, too wide, far away) left out and a refused test costing that floor alone; the setting off reading nothing; the unit list changing, a destroyed unit neither drawn nor sampled and a newcomer in its place found; resting scans creating nothing; a failing scan resting 5 seconds; the mission reset, disabling the mod and the debug lines. With the real patch layer and clipper: the floors in their colour over the Pox Gas zones and under the patches, frame after frame, a floor alone keeping the layer active, a charging floor and one on another floor faint, one beyond the floor range not drawn, and the module's floors reaching the radar. |
| `Radar_highlight_outlines_spec.lua` | Highlight outlines with the real module against a fake engine: the layer added once per unit (also across a reload) from the minion outline material, colors written whenever an outline is switched on and on change (child units included), culling switched off again twice a second, unmarked units switched off and forgotten, the bracket fallback for missing, mesh-less, refused and dead units, the mesh lists of hanging barrels and Heretical Idols and the fallback when the engine rejects one, carried units, culling left to the game's own outlines, the visible-only mode and its tagged exemption, the line-of-sight test (`PhysicsWorld.raycast` and never the name Darktide 1.14 deprecated, the game's marker filter, collecting every hit, as many hits as the engine counts, the target's own collider ignored, hits within a radius before the target ignored, failures counted as visible), the radius read once from a hazard barrel's bounding box and capped at 1 m, no radius for other units, the one debug line describing a hiding test, the dimming test asking for the closest hit, cinematics, the clear, reset, disable and unload paths, the layer's removal (before a unit is unregistered, on a mission reset, disable and unload, including units no longer outlined, a limited layer's mesh list, the child units it reached but not ones linked later, no call for dead or never outlined units, a missing or refusing engine call, a unit outlined again afterwards), no engine call while idle, and, through the real collection, which groups get outlines and which keep brackets, every eye of a growth tentacle, the prop behind a destroy target, and a Defend the Faithful shrine outlined on its body and candles, not its floor decal, only while a player can still pray there. |
| `Radar_hud_renderer_spec.lua` | Circle radar frame pixels with the real renderer: the fill, its soft edge, the solid outline and the view guides cover exactly the pixels, colors and overlap counts of drawing them one row or pixel at a time (midpoint circle, Bresenham line), at several sizes, UI scales and draw phases, while using far fewer rectangles. The view guides' cone follows the camera's field of view, made horizontal with the screen's aspect ratio and kept between 30 and 170 degrees (the default camera, a zoomed weapon, a 3440 by 1440 screen, both limits), and spans 90 degrees without a camera. The facing arrow: just beyond a round marker and turned along the heading for 16 directions and the four cardinals, round the coherency frame's side bars as measured from the game's texture, clear of every box within its width and only of those (400 random cases against sampled boxes), the outline reset per marker, and nothing drawn without a heading or a color. |
| `Radar_hud_scale_spec.lua` | The game's HUD scale. With the real runtime helpers and tracking modules, checked in screen pixels on six resolutions at four HUD scales: the UI space covers the whole screen, the overview is centred on it and fills it, a radar anchored to a corner keeps its offsets from that corner, the position limits end at the screen's edges and a point straight ahead is projected onto the middle. A scale changed in the options counts without a draw in between, during a draw the scale the game draws with is used without asking for it, and a missing or failing scale falls back to the resolution's own. With the real HUD element: that scale is known during a draw only, also when the draw fails, and marker texts, overview legends and the zoom indicator get a font size that follows the render scale like their boxes. |
| `Radar_improved_deployables_spec.lua` | The improved deployables module installed into a fake shared environment: the team read over the Radar player's side, else the default side, on droppable scans only, every player unit once through the array part; another player counted for Medical Crates only with the ammo keyword and Field Improvisation's buff template on the same unit, the client's own unit answering for itself, and a live event's ammo buff never marking Medical Crates; missing, refusing and destroyed extensions counting nothing; a deployed Medical Crate's stored state read from its proximity job, `false` included, replacing an estimate; the `husk_init` estimate taken only after the hot-join sync while the radar runs, shown only with its checkbox, fixed afterwards, never for crates from before a join or reload; dead crates pruned, also while Off; the look and Show on combinations; no `mod:get` per lookup and nothing allocated by lookups or resting scans; the failure rest, the reset, chained DMF callbacks and the debug lines. |
| `Radar_input_capture_spec.lua` | Mouse wheel zoom input capture with the real tracking module, with profiling off and on: one handler on both `InputService` read paths, the lazily built capture map, the default wheel keys and rebinding them, the neutral values, a truth table over overview, modifier key, grace period, UI input and game mode, and the overview and modifier keybinds. Also the profiler: nothing while off, its counters and summary lines, windows of frame time, empty windows, draw steps added up over a draw and recorded once, the per-marker figures, the start and stop lines, a restart opening a new window, the scan tier rates of a profiled update, and no counter handle read outside the frame it was taken in. Also that toggling an enemy category's threat awareness rescans and reads the threat states at once, and a threat color does neither. |
| `Radar_liquid_areas_spec.lua` | The [liquid area capture](#liquid-area-capture), with the real module against a fake liquid area system with client and host extensions, the game's template table and a Radar player. Nothing read or written while debug logs are off or set to anything but on, and the patches dropped silently when they are switched off. The templates once and the start line once per mission, telling host from client. A patch's first line with its template's values and, on the host, the time it has left and its own cell limit; a line per change of its counts and none without one, 80 per patch at most; its extent and cell spacing once the counts have rested for a second, the spacing left out above 128 cells; the cells of the first three patches of a template, ten to a line; its end with the highest counts; a unit the game reuses; 48 patches at most with one limit line. The feet: a rectangle one cell wide and one row deep, a filled cell before a rim cell and the nearer height between two of a kind, the patch buffs asked once per template and only for a usable Radar player. A unit without cells skipped and written once, a failing read resting the capture for 5 seconds, a missing system, the mission reset, nothing written into the game's tables, and a rested capture creating no garbage. |
| `Radar_live_floor_parity_spec.lua` | Markers against the live scan floor, with the real runtime helpers and tracking modules placing the markers and the real navmesh renderer and clipper drawing the floor for the same fake mod: one world point lands on the same pixel through both at every zoom step and overview range, 24 headings (some pitched) and on circle, square and auspex radars, and zooming only scales the gap between a marker and a floor corner. A pickup on a barrel sits in the hole the barrel and the agent's clearance leave, while floor pickups and teammates stay on drawn floor, at every zoom and on the first frame after one. Stacked decks and ramps give the floor at the target's own height. The live floor probe writes only in debug mode, once per change and once settled, reports `under`, `dist_m`, `delta`, the anchor offsets and what the draw did with the triangle, never changes the triangles drawn, and a probe error is logged once without pausing the floor. |
| `Radar_marker_projection_spec.lua` | Marker placement with the real runtime helpers and tracking modules: a target ahead is drawn straight up and the radar turns with the view, height and look pitch do not move a marker, a rotation without a usable direction leaves the radar north-up, targets beyond the range are dropped or, when range-exempt or in the overview, pinned to the circle or square edge in their direction, unusable input draws nothing, and 2,000 random targets land where the rule puts them. A target's heading turns with the view the same way, points where the target would move on the radar for 2,000 random cases, and gives no direction when it is missing or not finite. |
| `Radar_marker_size_spec.lua` | How big a marker and its brackets are drawn and where, through the real HUD draw loop with the renderer, widget pool and map geometry swapped out: an item's marker and brackets scale with the radar size and their settings group within 10 to 48 and 10 to 64 pixels, an enemy's brackets follow its drawn marker within its category's limits, both boxes are centred on the marker's whole-pixel position, a changed slider reaches the markers when the settings are read again, only kinds starting with `enemy_` are drawn as enemies, and 6,000 random markers get the size and place the rules give them. A target with a heading gets its facing arrow after its marker, with the brackets, coherency frame, vertical arrow and texts it drew as the outline to clear, in the bracket color with the ability color first and the icon color without brackets. A target that fades with its height draws its brackets, facing arrow and texts with that share of their opacity, from copies that leave the shared colors untouched. |
| `Radar_marker_widget_apply_spec.lua` | How a pooled marker widget is styled for a target, with the real HUD element and widget modules against a fake UI stack: each layer a target shows is drawn in its own color and in pass order, an enemy pinned by a mastiff is drawn with its icon and overlay transparent, a target that fades with its height draws every layer (glyph, coherency layers and marked ring included) with that share of its opacity while transparent layers stay transparent and shared colors are untouched, a layer the target does not show is left untouched, an enemy's vertical arrow sits on its brackets and takes its size from the overlay whether the overlay is shown or not, an enemy's threat flash, backplate and frame are centred on its icon by their ratio and stay on the layers below every icon whatever its render layer, and without its background disc every other layer stays where it was, an icon scale shrinks only the base icon, centred, and a reused widget draws the whole icon again, an emblem's fill is centred on the icon as drawn by its ratio one layer below it, at full size, at three quarters and above threat layers lowered by a boss's render layer, takes the icon's box without a ratio, is gone from a reused widget, takes the share of its opacity the icon is drawn with, faded or see-through, and is left out under a pinned icon, and over 600 random targets a widget handed from target to target draws exactly what a fresh widget draws, left overlays included. An overlay at `center_left` sits a proportional gap left of the icon, or the gap a deployed crate's own `overlay_gap_ratio` sets, centred on its row, in the marker color when it has none of its own, faded once, while bottom right and centred overlays keep their place and white. Through `_target_visual`, an improved crate gets the upgrade icon and in the color modes its improved color, the next plain crate of its kind draws as before, the icon joins charges and distance texts, and Stimm Supply is never asked about. |
| `Radar_marker_widget_draw_spec.lua` | The marker widget draw, with the real widget module against a fake UI stack: for every mix of visible texture layers it draws the same bitmaps, in pass order, at the same positions, sizes and colors as a model of the game's `UIWidget.draw`, leaves a shown marked ring or glyph, a draw without render settings and forced retained mode to `UIWidget.draw`, applies the renderer's alpha and color intensity multipliers only while the widget draws, clears the widget's dirty flag, and draws none of its layers once cleared. |
| `Radar_martyr_skull_riddle_lifecycle_spec.lua` | The riddle coordinate-fallback lifecycle on `cm_habs`: fallbacks for buttons not yet observed, replacement by a live unit, retirement on use or on an active-to-inactive transition (including hot joins), conservative visibility when state is unknown or unreadable, persistence across point rebuilds and toggles, clearing on the runtime reset, and the solved latch suppressing every fallback. |
| `Radar_mission_objective_interactable_spec.lua` | Objective discovery and lifecycle against fake objective systems: dedicated systems, scan zones and the client-side recovery, active-objective confirmation, appearance before the prompt, armed copies only, used and inactive retirement, category toggles, existing classifications preserved, puzzle colors, the start-marker, hint, world-marker, container and socket rules, growth recognition and tentacles, the eyes and objective props the outlines go on, the range exemption, the debug lines, and the Expedition game mode's getters: a dropped Tech-Remnant pile's value from its loot handler, the active sanctuary's section as the active one while the next location loads, a new player tag generation for each new sanctuary section, and store products hidden outside a sanctuary through the game mode's store check alone. |
| `Radar_mission_objective_wiring_spec.lua` | Module wiring. Installs the real definition and helper modules and checks that every objective kind is registered everywhere a kind must be (settings, scale groups, colors, highlights, presentations). Also checks the shared presentation rules, the respawn and SafeRoute registration and priorities, Pox Gas (no marker kind left of the Nurgle corals in any module, the indicator drawing the condition's coral art, loaded by the hazard patch layer and drawn after the legends with their boxes, its position slider sharing the indicator's default, its four state colors in state order with their defaults, the scan and reset wiring, the mission gate coming first and both options asked before the game, nothing hooked, and the texts in every language with the game's own word for Pox Gas), the liquid area capture (installed with the feature modules, run at the end of every scan after the scan log, cleared by the mission reset, the debug setting asked before the game is read, nothing hooked), the hazard patches (installed after the capture, scanned on the droppable tick after Pox Gas, cleared by the mission reset, the three options asked before the game, nothing hooked, the 18 templates of the allow-list and none of the friendly or uncaptured ones, the HUD draw order and layer, the profiler fields, the floor rules shared with the floor plans and the Pox Gas zones, the five colors in family order with their defaults, a Dreg Tox Flamer's fire in a brighter green than either gas, the zones asked by the patch layer and by no floor plan renderer, and the texts in every language with their sources named as the game names them), the hazard zones (installed after the hazard patches, scanned on every scan after the droppable block, cleared by the mission reset, one safe hook on the projectile effects and no call into the game's hazards, the mine templates, the fields read for each hazard and the game's values as fallbacks, a barrel's fuse carried by its radar target and flashed by the HUD, the blast zones hanging off the barrel markers, following their options and handed every target collection by tracking, so they follow their markers onto and off the radar, the barrel outline placed where the marker is, the Pox Gas indicator's blink curve, a fill at half of its color's opacity, the zone icons, the three colors under their toggles with the barrel marker colors as fallbacks, the storm and vortex titled with the game's own names, and the texts in every language with the blast zone tooltips naming their options and the tagged-items filter), no icon material Darktide 1.14 removed left in any module that draws icons, the Bombers drawing the grenade icon of the game's team panel, the Bombers' and the Poxwalker Spewer's dropdowns previewing the icon their markers draw, no Expedition module reading the game mode's logic object Darktide 1.14.0 removed, the Poxwalker Spewer (its breed classified as a Specialist with a setting of its own, drawn as the Nurgle emblem on a Specialist's background at the Poxburster's size, ranked, layered and faded like the Poxburster, following every Specialist setting and only its own dropdown, and its label, tooltip and color title in every language, the label and tooltip with the game's own name), Rodin Karnak (his breed a boss kind of his own and no longer a Monstrosity, with no other boss moved, ranked, layered, faded and colored like the Karnak Twins with a skull fill color of his own, read from its own setting and white until saved, and no frame or backplate color, his skull filled with the disc the enemy backgrounds draw, following every boss setting, named in the HUD's boss checks, no presentation keyed by breed, his dropdown previewing the emblem his marker draws, and his label with the game's own name, his tooltip, skull color title and skull color tooltip in every language, each naming him as his tooltip does, the skull color tooltip naming the Scab and boss colors by their titles), localization requirements, declaration order of shared locals, and headroom under LuaJIT's 200-local limit. The improved deployables module installed after the electric floors, scanned right after the target collection and cleared by the mission reset, its game names, its one `husk_init` hook through `hook_require`, the four crate presentations and the deployed crates' gap ratios, `get_marker_color_kind` left alone, and its texts in every language. A deployed crate records the player who tagged it while **Tagged items only** is on, and looks up no tagger while it is off. |
| `Radar_navmesh_prebuild_spec.lua` | The live navmesh build on entering a mission, with the real navmesh module against a fake GwNav database: built once with no second build on the first draw, the previous state handler called first, skipped for other state changes, other geometry sources, a disabled mod, disallowed game modes and game modes that spawn their navmesh later, failures kept inside the callback and retried by a radar draw after the cooldown, the next mission replacing the geometry, and the `profile build` line. In an Expedition, a section's new navmesh replaces the old floor on the next draw, nothing is built while it is missing, baking or not yet in the database, the same section is never built twice, the level spawner is the one the Expedition mechanism hands out, a normal mission never asks the mechanism, and a missing level spawner or a failing mechanism builds as before. |
| `Radar_navmesh_renderer_spec.lua` | The live navmesh radar shape check, with the real renderer and clipper against a fake GUI: on circle, square and auspex radars, at several headings and ranges, a draw emits the same triangles in the same order as clipping every selected triangle, a triangle past the shape is dropped, and one crossing the shape, covering the whole radar or sitting in a square's corner is kept. A new Radar player revision selects the triangles around the new origin at once, and the same one keeps its selection. Zooming the normal radar out selects the wider ring at once, while zooming in and the overview's animated zoom keep the refresh interval. |
| `Radar_pox_gas_spec.lua` | [Pox Gas](#pox-gas), with the real Pox Gas module against a fake mutator manager, component system, fog components and gas volumes. The scope gate (no mutator, the Karnak Twins' or another mutator read nothing; a combined condition is in scope), both options off or no usable component system reading nothing and dropping what was held, and each option working without the other. Discovery: once per mission and again when the fog units or the component system change, keeping what is known, a unit read through its last fog component, a fog that cannot hurt or cannot be read left out of both parts by a check and never by an engine error, an engine failure costing one cloud alone, and a unit found dead asked nothing more. Footprints: the 1 m cells whose center lies in the volume, asked at the middle of its height, also for a volume that is no box, a budget of cells per scan with no cell asked twice, the clouds that hurt first, the warning ones next and the rest last, and a zone known before its gas starts. Zones: a warning cloud in the faint zone and a harmful one in the full zone, equal runs of neighbouring rows and clouds side by side as one rectangle, overlapping clouds covering every cell once, levels more than half a metre apart kept apart, a rectangle's height keeping its whole volume on the player's floor, the bounds, and a rebuild only when a cloud of that phase changes. The indicator state: safe, potential, imminent and active from where the player stands and what the gas there does, hidden without a usable Radar player, the test 0.1 m up, only clouds that hold the player and could raise the state asked, on the host a cloud the mutator never starts being no hazard and its own timer counting a warning down, and of several warnings the one that ends first. A failing scan dropping its state, resting 5 seconds and recovering, the mission reset, disabling the mod, the debug lines, and a resting scan and a draw's two questions creating no garbage. With the real patch renderer and clipper: the zones reaching circle, square and auspex radars as the area of their cells in the Pox Gas color. With the real indicator: nothing drawn without a state, the off-white frame and coral on a dark plate outside the gas, the plate in the state's color with a dark coral inside a zone, a warning blinking red and yellow, red first and faster towards its end, the size following the radar size within its limits, the place just outside the border at its angle, clockwise from the top, the angle wrapping around and read again every thirty draws, legends pushing it outward along its angle whichever is listed first, the nearest fitting angle at the screen's edge, clockwise first, the indicator whole on the screen and off the radar for every size, place, style and angle, placed anew only when something its place depends on changes, a failing draw pausing it, the render settings' material flags kept, no garbage per draw, and the module's reading of the game shown from safe to harmful gas. |
| `Radar_player_coherency_spec.lua` | Teammate and Cyber Mastiff coherency, from the scan to the marker. With the real players module against a fake game: the team panel's rule (a unit the Radar player owns in the teammate's coherency list, also their companion, while alive, not hogtied and with unit data), unreadable extensions counting as out of coherency, the setting and hidden teammates reading nothing, leaving coherency, replaced units and departed teammates; a mastiff counting only with its owner's Part of the Squad aura and then while the Radar player's own list holds it, directly or through a teammate, and reading nothing while its setting is off. While the local player spectates, coherency and companions follow the spectated teammate, who gets no teammate marker while the captured local player does, and both switch back once the local player is rescued. With the real HUD element: the backplate, frame and flash for every teammate style and for a mastiff in its owner's slot colour (never the bright slot colours), the look with the setting off, the class icon of every Darktide 1.14 class, the Sister Novitiate's included, the contrast guard, the flash direction and colours, one visual per unit with no garbage per frame, the in-place colour refresh (also for a recoloured slot reaching servo skulls), and the text in every language. |
| `Radar_radar_player_spec.lua` | The [Radar player](#the-radar-player), with the real runtime helpers, tracking and players modules against a fake player manager, camera handler, owner map, units and clock: the local player in play (downed and disabled too), the teammate the game's spectator camera follows and never the one nearest the camera, and no source for a dead, captured, destroyed or positionless unit, a unit nobody owns or plays, someone else's unit nobody spectates or a game state that stops the radar, with nothing of an earlier source published; the revision on every change of player, unit or mode and on a reset; one resolution per gameplay time. Through the update: a source change dropping the tracked units and running every scan tier at once with overview left open, the snapshot, distances, heights, teammates and the interactee prompt following the Radar player, nothing drawn or kept without one, and the return to the local player. Also the `alive` HUD registration, a spectated teammate's synced ability name, the mission reset, and, with the real HUD element, its coherency and enemy threat states starting over, the threat states forgetting enemies not drawn for over a second, and the navmesh layer receiving the revision. |
| `Radar_respawn_rewind_spec.lua` | Compatibility behavior: role classification and its fallbacks, position copying, removed markers, a missing or disabled Respawn Rewind, malformed data, run-back offsets, the overview rule and the mission reset. |
| `Radar_safe_route_spec.lua` | Compatibility behavior: role classification and its icon fallback, guide dots left out, position copying, removed markers, the once-per-mission branching road gate, a missing, disabled or late-loaded SafeRoute, malformed data and the mission reset. |
| `Radar_saints_grudge_shrine_spec.lua` | The Defend the Faithful shrines, with the real events module against a fake level instance manager, levels and interactee extensions shaped like the game's: a shrine's level instance tracked as a point where it was spawned, other live event levels and the older Saints shrine left out, a point per shrine and a late shrine on the next scan, each position read once, an unreadable position retried, nothing read while the setting is off, a missing or failing manager, and the mission reset. The shrine's own unit, found once by its interaction among its level's units and tracked instead of the point, the buff volume found among the same units and sampled within the scan's budget into an area of family 7 for the renderer, following its setting and the shrines', a volume that cannot be read or sampled left out, the reset and the debug lines, the area cut to the floor that holds a player's feet inside the volume (both height limits, a gap making two rectangles, a floor test counted as a cell of the budget) or left uncut without navmesh at the shrine or a nav world that refuses, the shrine and its area dropped with the done buff's stack in the order of the prayers (a usable shrine never, a stack without a prayed shrine still counted, a shrine active only later numbered by its prayer, nothing without the player's unit or buffs, the buff read only while a prayed shrine is open), its meta following whether a player can still pray there and who tagged it, the search waiting for the interactee system, a level that cannot be read or a dead unit keeping the point, and the highlight gate. Also the droppable-tick and reset wiring, the kind's setting, group and colors, the horde mission icon at size 28 and its package, and the game's names for the shrines and the event in every language. |
| `Radar_target_heading_spec.lua` | Which way a target faces, with the real runtime helpers and tracking modules: a teammate's first person rotation, never its body, the root rotation of a Cyber Mastiff or an enemy, unreadable, infinite or dead units giving no heading, and, through the real collection, which targets take one (teammates and the mastiff unless switched off, enemies whose category is switched on) and which do not (servo skulls, pickups, other categories, teammates who are dead, need rescue or are captured, and an enemy a Cyber Mastiff pins), and a pooled target never keeping an earlier target's heading. |
| `Radar_screen_highlight_anchor_spec.lua` | Screen highlight placement with the real runtime helpers: objective and Defend the Faithful shrine box centers, pickups on their origin, the barrel `c_explosion` → tracked position → origin order, every engine failure path, and which world markers count as the game marking an objective. |
| `Radar_settings_menu_spec.lua` | The settings schema and migrations: `Radar.mod` packages and no Alf dependency, the eleven tabs and their order, native color widgets and their placement, `show_widgets`, a fresh profile saving nothing, the per-group nearby highlight dropdowns and the visible-only option, a profile saved by the previous release migrating its channel colors, teammate, map geometry and checkbox settings (including the old nearby highlight checkboxes, a ticked one becoming outlines, and Deployed Items staying off for them) (old keys deleted, unrelated settings untouched, a second build changing nothing), live dropdown tinting, and the runtime highlight and bracket color migrations. Also the six enemy threat awareness checkboxes (off by default, each in its category's section after the fade option, none for Misc) and exactly four threat colors in their own group with their defaults. Also the companion marker range right after the companions' fade option, with the teammate range's options and default. Also the **Hazards** tab right after the Items tab: ten checkboxes, on by default, each owning exactly its sub-widgets (the Pox Gas indicator its four opaque state colors and its position slider of 0 to 359 whole degrees with 135 as the default, the Pox Gas zones their color, the fire patches the fire and the Dreg Tox Flamer colors, the gas and slime patches, the electrified floors, the mines, the Voltaic Storm, the Dust Vortex and Rodin Karnak's rings one color each, the last four translucent with the hazard zone tooltip in a red, a blue, a sand color and a magenta), each barrel marker in Environment owning its marker and highlight colors and then its Blast zone, an Off, While triggered and Always dropdown, While triggered by default, without a color of its own and hidden while the marker is Off, no hazard setting left under Map Geometry, no coral widget, the barrels still in Environment, and a saved profile keeping its hazard settings and colors. Also the Poxwalker Spewer right after the Poxburster among the Specialists, Icon only by default, with a color of its own under its dropdown that starts as the Tox color, and its option icons and radar color following that color while the Poxburster's follow the Tox color. Also Rodin Karnak right after the Karnak Twins among the Bosses, an Icon / Off dropdown shown by default with his emblem in the boss color, which it follows with the other bosses, that owns exactly one color, his skull color, which starts as the Scab color's white, is hidden while he is Off and never tints his option; and his setting saved as Off only while it was never saved on a profile that hid Monstrosities, a saved one never touched. **Improved crates** at the end of Deployed Items, its defaults and options, the two improved colors it owns, shown only in its color modes, and Show on and the estimate under it. Each tab's sections in their order, with **Nearby Highlights** in General right after Limits & filtering. |
| `Radar_smart_tag_attribution_spec.lua` | Who tagged a unit, with the real runtime helpers, players and tracking modules against a fake smart tag system shaped like the game's since 1.14: no slot for an untagged unit, a unit the system keeps no tags for, a dead unit (its tags not read), a missing system or one with neither query; one tag giving its tagger's slot; of several tags (four, an enemy's most) the first deciding while teammates add theirs, and the next once it is removed; a tag whose tagger's unit is gone passed over, and alone leaving the unit untagged; taggers without a slot or with a raising one, an id the system no longer knows, a raising or malformed tag id list and a raising or missing tagger query never escaping; the single tag of game versions before 1.14, read only without the tag id list; no garbage per lookup; and, through the real collection, **Tagged enemies only** and **Tagged items only** keeping a far tagged target at the radar's edge and leaving an untagged one out, and both off leaving it in; a tag keeping its target at the edge and highlighted behind walls only while its filter is on, also across a toggle; a deployed crate counting as tagged only while it carries a tag, inside the range and beyond it; and a mark on a kind no filter covers keeping it at the edge with both filters off. |
| `Radar_strikemap_geometry_spec.lua` | The Strikemap floor plan, with the real renderer, compatibility module and clipper against a fake GUI, a fake Strikemap API and a fake mod.<br>**Draw order.** Floors below, their hatching and dashed outlines come before the current floor's fill on the geometry layer, the floors above after it, upper hatching and slope marks one layer up, upper outlines and walls two layers up. Each layer gets the same triangles whatever the triangle and grid order. The fills equal the shared clipper run over each band in band order, on circle, square and Auspex radars.<br>**Floor reference.** It picks the deck underfoot over a stacked deck, an overhang during a jump, a pit floor at the edge and the raw height. It picks again after a quarter metre and eases, and snaps for a new Radar player, a new source map, fewer triangles and a pause, while a live revision of the same map picks again and keeps easing.<br>**Floor pieces.** On a baked map the whole connected floor under the player is the current floor, past the band and the floor ranges, while a deck stacked above and a room apart at the same height are floors above. Hatched maps and maps without transitions or vectors keep the bands. Steps over 3 m and decks stacked on the same corners stay apart, the floor shown wins over a landing it overlaps, and a step off the floor plan keeps it. Walls follow the lit piece by edge, end points or midpoint, at their own height. The build keeps to its budget per frame, the bands apply until it is done, a new map starts over, and the reset clears it.<br>**Vectors and failures.** Vectors are optional. Dead contours are skipped, also once the set grows in place, and a malformed set is rejected. Stair records are never drawn or indexed, not even at a steep chain's anchor on the current floor. Slope marks stay on the current floor, and upper decks are hatched only with the toggle. Triangles and segments added in place are drawn after a revision, and the reset clears the floor. A failing vector step keeps the fills and a failing geometry step stops the layer.<br>**Dashes and shapes.** Dashes keep their world positions under clipping, rotation, reversed direction, a collinear split and zoom within one period step, and need no more quads than before. Walls reach half their width past their ends, every shape keeps fills and lines inside, and the map stays north-up without a rotation. |

Some checks in the wiring spec read the production source as text, for example to pin a condition, an upvalue name or the declaration order of a local. A refactor that moves such code has to update the spec deliberately.

## Contributing

- Follow the module boundaries in [Where new code goes](#where-new-code-goes) and the conventions in [Boundaries and conventions](#boundaries-and-conventions).
- Keep new marker kinds registered in every table the wiring spec checks, and add a localized title and tooltip for every new setting in all 12 languages.
- Run the specs in `tests/` before submitting a change.

### Traditional Chinese localization

When editing Traditional Chinese (`zh-tw`) strings, consult the [Darktide translation glossary](https://github.com/SyuanTsai/Warhammer-40-000-DARKTIDE-Mods/blob/main/Referneces/Translation.md).
When the glossary lists multiple translations, preserve the existing context-specific terminology unless there is a clear reason to change it.

## Requirements

- **[Darktide Mod Framework](https://www.nexusmods.com/warhammer40kdarktide/mods/8)**, a release with native mod options (tabs, color pickers, and `.mod` package loading; version 26.08.19 or later)
- **[Darktide Mod Loader](https://www.nexusmods.com/warhammer40kdarktide/mods/19)**

Optional, never required:

- **[Strikemap](https://www.nexusmods.com/warhammer40kdarktide/mods/1022)**, for the **Strikemap floor plan** and **Auto** map geometry sources.
- **[Respawn Rewind](https://www.nexusmods.com/warhammer40kdarktide/mods/1214)**, for the markers of the **Respawn** tab.
- **[SafeRoute](https://github.com/Vansinnet/SafeRoute)**, for the markers of the **Safe route** tab.

[Alf's Mod Settings Extensions](https://www.nexusmods.com/warhammer40kdarktide/mods/864) is not required and not used.

## Notes

- The radar is intended for active gameplay and suppresses itself outside valid runtime states such as hub and menu contexts.
- The radar now remains visible while the comms wheel is open, which makes live callouts and tag placement easier to track.
- Radar no longer hooks the DMF options view to restore its scroll position; DMF now remembers the position itself.
- Centered overview mode is intended as a temporary tactical view. It has separate zoom, scale-legend, and marker-cap controls and automatically exits when the radar runtime state is no longer valid.
- Normal radar range now supports **10 m** to **200 m**, and the zoom keybinds can temporarily control that range while the radar zoom modifier is held.
- **Auspex** is a full radar style with an optional animated sweep, and the same Auspex scanner background can also be selected as a guide option for Square and Circle radar styles.
- Teammates, teammate marker range, the local player center dot, and player smart tags now have separate controls, so ally information can be tuned more precisely.
- Player smart tags support optional distance text, but no longer use player-tag elevation arrows or related elevation hiding behavior. Enemy markers can use vertical arrows separately through their own category options.
- Supported ability-marked and smart-tag outlined enemies can optionally be treated as radar-visible targets, and shared `special_target` outline handling is gated to the local owning context so unrelated outlines do not leak into radar visibility. Enemy vertical arrow toggles do not decide whether those enemies are eligible for radar visibility, but an enabled category is hidden beyond **Hide vertical markers above/below (m)** like item markers.
- Nearby highlights now support thickness, per-marker ARGB highlight colors, and optional distance labels, and their placement was adjusted to stay aligned more reliably under scaled HUD layouts.
- Standard marked-enemy brackets remain one pixel thick at every marker size, avoiding abrupt visual weight changes when category scaling crosses a size threshold. The separate nearby-highlight thickness setting is unaffected.
- **Tagged enemies only** and **Tagged items only** are filters, not new marker families. They reuse the game's active tag state and let tagged targets ignore the normal radar range limit while tagged.
- Expedition POIs and section-scoped expedition items are filtered to the active expedition section. POI categories can independently show icon-only markers, include meter distance text, or be hidden. Sanctuary-state transitions trigger cleanup so stale safe-zone markers do not leak into open zones, while active player-dropped Tech-Remnants can still be shown.
- Darktide 1.12.0 compatibility uses the current `packages/ui/views/expedition_view/expedition_view` package instead of the removed `expedition_play_view` package. Like every package Radar draws from, it is declared in `Radar.mod`.
- Darktide 1.13.0 no longer ships the Stolen Rations pickup artwork, so **Artwork** mode currently draws a white square, both in the settings dropdown and on the radar. Switch Stolen Rations to **Icon** until the art returns with the event.
- Darktide 1.14.0 no longer ships `content/ui/materials/icons/abilities/throwables/default`, the grenade art of the Scab Bomber and Dreg Tox Bomber markers and dropdowns, which then drew a white square. They now use `content/ui/materials/icons/throwables/hud/small/party_grenade`, the grenade icon of the game's team panel, from the `player_weapon` package that `Radar.mod` already declares.
- Darktide 1.14 deprecated `PhysicsWorld.immediate_raycast` and logs a warning for every call. The line-of-sight tests of **Only highlight visible targets** and the highlight dimming, which run every frame, now use `PhysicsWorld.raycast`, which takes the same arguments and returns the same hits.
- Darktide 1.14.0 keeps up to four tags on one enemy, such as a Veteran's tag next to a companion's attack order, and removed the single-tag query Radar read the tagging player from. Radar now reads the unit's tag list: the first tag decides, as it does for the game's own tag prompt, and a tag whose player's unit is gone is passed over. Items still carry one tag.
- Darktide 1.14.0 split the Expedition game mode's logic object into handlers. Radar now reads the Voltaic Storm strikes from the game mode's environmental modifier handler, a dropped Tech-Remnant pile's amount from its loot handler, the active sanctuary from its active safe zone section, and each section's navmesh from the level spawner the Expedition mechanism holds. Only the host knows the amount of a dropped pile, and Fatshark's servers host every Expedition, so the amount shows only in a session your own game hosts.
- Darktide 1.14.0 renamed the outline of a companion's attack order, which the game puts on an enemy you send a Cyber Mastiff or Servo Skull after, from `adamant_smart_tag` to `companion_order_target`. **Ability-marked enemies** looks for the new name, so such an enemy counts again.
- Most marker previews in this readme show the markers as Radar draws them at 1440p with its default colors: captured in game, or drawn from the game's own art with Radar's sizes. The rest were generated from the included template assets so the legend matches the mod's configured presentations as closely as possible.

## Credits

- **dreams** contributed the built-in **Live scan** map geometry source, its navmesh reader, and the geometry renderer.
- The author of [Strikemap](https://www.nexusmods.com/warhammer40kdarktide/mods/1022) worked with Radar on the **Strikemap floor plan** source and Strikemap's public compatibility API.
- **[Ducky](https://www.nexusmods.com/warhammer40kdarktide/users/16610179)**, author of [Respawn Rewind](https://www.nexusmods.com/warhammer40kdarktide/mods/1214), explained the game's respawn rules and built the first respawn branch, which led to the **Respawn** integration.
- **[SpartanSith118](https://next.nexusmods.com/profile/SpartanSith118)** asked for a way to see where the Pox Gas is and where to fall back, which led to the **Pox Gas** hazard indicator and gas zones.
- **[deluxghost](https://www.nexusmods.com/profile/deluxghost)** and **[tdopz](https://www.nexusmods.com/profile/tdopz?gameId=4943)** helped with the **Outlines**, including the tip that keeps hidden parts of an item, such as a hanging barrel's fragments, out of its outline.
- **[Alfthebigheaded](https://www.nexusmods.com/warhammer40kdarktide/users/5378401)** wrote the settings-menu scroll position persistence and the settings extensions used by earlier Radar versions.
- **CaimaoLittle2** and **SyuanTsai** contributed translations.

Thank you all!
