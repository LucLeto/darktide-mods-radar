--- The radar HUD element that draws the radar each frame.
-- Turns the radar snapshot published by `Radar_tracking.lua` into what the player sees; the
-- frame and guides, the optional map geometry layer, one pooled marker widget per target
-- (icon, backplate, overlay, title icon, vertical arrow, marked ring, radius icon), marker
-- brackets, value or distance texts and facing chevrons, the player's centre dot, the overview
-- scale legends, the zoom factor indicator, the Pox Gas hazard indicator and the on-screen nearby
-- highlight brackets. It owns the static presentation of every marker kind and the rules that
-- pick a visual for a target.
--
-- Loaded by DMF from the `register_hud_element` call in `Radar_tracking.lua` and returned as
-- the `HudElementRadar` class; it is not part of `shared_env` and reaches the runtime only
-- through `mod` methods. Drawing helpers come from `Radar_hud_renderer.lua` and
-- `Radar_hud_widgets.lua`, map geometry from `Radar_navmesh_renderer.lua` and
-- `Radar_strikemap_geometry.lua`, hazard patches, Pox Gas zones, hazard zones, the flash of a
-- triggered barrel's marker and the Pox Gas hazard indicator from `Radar_hazard_patch_renderer.lua`,
-- default colours from `Radar_color_settings.lua`.
--
-- Layers relative to the radar's base layer are the frame (+1) and the map geometry (+2), which
-- with the layers the frame renderer and the Strikemap lines add reach +5, brackets (+13), marker
-- icons (+14), overview legends and the Pox Gas hazard indicator (+30 to +32), screen highlights
-- (+40) and the zoom indicator (+50); a target's render layer is added to its bracket and icon
-- layers. The hazard patches, the Pox Gas zones and the hazard zones are drawn on the map
-- geometry's own layer, after its fills, and the hazard zone icons on +7 over their dark outlines
-- on +6. The layers a marker draws below its icon, an enemy's threat flash lowest, reach down to
-- +11, and +8 to +10 are unused. The file's main chunk is close to LuaJIT's limit of 200 locals, so
-- new constants belong in existing tables.
-- classmod: HudElementRadar
-- author: LucLeto
local mod = get_mod("Radar")
local UIRenderer = require("scripts/managers/ui/ui_renderer")
local UIFonts = require("scripts/managers/ui/ui_fonts")
local UIFontSettings = require("scripts/managers/ui/ui_font_settings")
local UISettings = require("scripts/settings/ui/ui_settings")
local UIWidget = require("scripts/managers/ui/ui_widget")
local RadarHudRenderer = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_hud_renderer")
local RadarHudWidgets = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_hud_widgets")
local RadarNavmesh = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_navmesh_renderer")
local RadarStrikemapGeometry = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_strikemap_geometry")
local RadarHazardPatches = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer")
local RadarColorSettings = mod:io_dofile("Radar/scripts/mods/Radar/Radar_color_settings")
local Color = Color
local Vector3 = Vector3
local pcall = pcall
local pairs = pairs
local rawget = rawget
local tonumber = tonumber
local tostring = tostring
local type = type
local math_abs = math.abs
local math_clamp = math.clamp
local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local math_rad = math.rad
local math_sqrt = math.sqrt
local math_huge = math.huge
local string_format = string.format
local string_len = string.len
local string_lower = string.lower
local string_sub = string.sub

local table_clear = table.clear or function(t)
    for k in pairs(t) do
        t[k] = nil
    end
end

local UIRenderer_begin_pass = UIRenderer.begin_pass
local UIRenderer_draw_text = UIRenderer.draw_text
local UIRenderer_end_pass = UIRenderer.end_pass
--- The HUD element class, derived from the game's `HudElementBase`.
local HudElementRadar = class("HudElementRadar", "HudElementBase")

-- ----------------------------------------------------------------------------
-- Constants and static presentation data
-- ----------------------------------------------------------------------------

--- Builds an ARGB widget colour array.
-- treturn: tab
local function _widget_color(a, r, g, b)
    return { a, r, g, b }
end

local WHITE_WIDGET_COLOR = { 255, 255, 255, 255 }
--- Scenegraph definition; one full-screen node, resized to the UI space every draw.
local Definitions = {
    scenegraph_definition = {
        screen = {
            scale = "fit",
            position = { 0, 0, 0 },
            size = { 1920, 1080 },
        },
    },
    widget_definitions = {},
}
--- Teammate icons by archetype and by state, and the presentations of player location tags.
-- The state icons also hold the coherency layers, the game's own interaction marker set; a
-- backplate and a frame around every teammate, and a flash when their coherency changes.
local PLAYER_CLASS_ICONS = {
    veteran = "content/ui/materials/icons/classes/veteran",
    zealot = "content/ui/materials/icons/classes/zealot",
    psyker = "content/ui/materials/icons/classes/psyker",
    ogryn = "content/ui/materials/icons/classes/ogryn",
    adamant = "content/ui/materials/icons/classes/adamant",
    broker = "content/ui/materials/icons/classes/broker",
    cryptic = "content/ui/materials/icons/classes/cryptic",
    dauntless = "content/ui/materials/icons/classes/dauntless",
}
local PLAYER_STATE_ICONS = {
    dead = "content/ui/materials/icons/player_states/dead",
    rescue = "content/ui/materials/hud/interactions/icons/help",
    captured = "content/ui/materials/icons/player_states/incapacitated",
    luggable = "content/ui/materials/icons/player_states/lugged",
    coherency_backplate = "content/ui/materials/hud/interactions/frames/mission_back",
    coherency_ring = "content/ui/materials/hud/interactions/frames/mission_top",
    coherency_flash = "content/ui/materials/hud/interactions/frames/mission_tag",
}
--- The enemy threat awareness layers, from the same interaction marker set as the coherency layers.
-- The game draws the pickup frame and backplate around its point of interest markers and the
-- critical tag as the ping of its critical ones; here a backplate and a frame around every enemy
-- of a category with threat awareness on, and a flash when it starts targeting the Radar player.
local ENEMY_THREAT_ICONS = {
    backplate = "content/ui/materials/hud/interactions/frames/pickup_back",
    frame = "content/ui/materials/hud/interactions/frames/pickup_top",
    flash = "content/ui/materials/hud/interactions/frames/critical_tag",
}
local PLAYER_SMART_TAG_PRESENTATIONS = {
    location_attention = {
        icon = "content/ui/materials/hud/interactions/icons/attention",
        size = 15,
        use_player_color = true,
    },
    location_ping = {
        icon = "content/ui/materials/hud/interactions/icons/location",
        size = 15,
        use_player_color = true,
    },
    location_threat = {
        icon = "content/ui/materials/hud/interactions/icons/enemy",
        color = { 255, 255, 64, 64 },
        accent_color = { 220, 255, 0, 0 },
        size = 15,
    },
}
--- Expedition location kinds, the ring drawn around a location marked by players, and the medical crate healing radius.
local EXPEDITION_OBJECTIVE_KINDS = {
    expedition_loot_converter = true,
    expedition_objective_opportunity = true,
    expedition_objective_transition = true,
    expedition_objective_main_objective = true,
    expedition_objective_extraction = true,
    expedition_objective_arrival = true,
}
local EXPEDITION_MARKED_RING_MATERIAL = "content/ui/materials/backgrounds/scanner/scanner_map_marker"
local EXPEDITION_MARKED_RING_SIZE_RATIO = 128 / 84
local MEDICAL_CRATE_RADIUS_MATERIAL = "content/ui/materials/backgrounds/scanner/scanner_drill_wireframe_small"
local MEDICAL_CRATE_HEALING_RADIUS = 4
local MEDICAL_CRATE_RADIUS_WIDGET_COLOR = { 140, 38, 205, 26 }
local PLAYER_BRIGHT_SLOT_COLORS = UISettings.player_bright_slot_colors or UISettings.player_slot_colors
--- Companion markers and the overlay a servo skull shows for its role or current action.
local PLAYER_COMPANION_PRESENTATIONS = {
    player_companion_dog = {
        glyph = "\238\129\145", -- U+E051, official companion glyph
        size = 10,
    },
    player_companion_servo_skull = {
        icon = "content/ui/materials/icons/abilities/default",
        size = 10,
    },
}
local SERVO_SKULL_ANNOTATIONS = {
    hacking = {
        icon = "content/ui/materials/icons/pocketables/hud/auspex_scanner",
        color = { 255, 255, 255, 255 },
    },
    medicae = {
        icon = "content/ui/materials/hud/interactions/icons/pocketable_medkit",
        color = { 255, 38, 205, 26 },
    },
    flamer = {
        icon = "content/ui/materials/icons/presets/preset_20",
        color = { 255, 255, 102, 0 },
    },
}
--- Bit of each player slot in a marked player mask, and the ring material colour field of each marking player.
local PLAYER_SLOT_MASK_BY_SLOT = {
    1,
    2,
    4,
    8,
}
local MARKED_RING_COLOR_FIELD_BY_INDEX = {
    "part_1_color",
    "part_2_color",
    "part_3_color",
    "part_4_color",
}

--- The vanilla on-screen objective marker tint, so the radar reads as the same family.
-- Only a fallback; configured marker colours take precedence.
local VANILLA_OBJECTIVE_WIDGET_COLOR = RadarColorSettings.vanilla_objective_color

--- The frame the game draws around its own objective markers.
-- Read off a live marker widget (its `content.frame`) rather than guessed. Every objective
-- kind shares it and shares one size, so the whole family has a single footprint and reads
-- as one group; each kind then sets `overlay_base_size` alone to fit its own art inside the
-- diamond. The icon is sized as a ratio of the frame, so the fit survives the icon scale
-- slider.
local OBJECTIVE_FRAME_ICON = "content/ui/materials/hud/interactions/frames/point_of_interest_top"

--- The plate the game draws behind that frame, and the shared frame size.
-- Opt-in per marker; naming the plate is what turns the extra layer on, so enemy markers,
-- which build their own coloured background into the base layer, are untouched unless threat
-- awareness gives them a backplate of its own.
local OBJECTIVE_PLATE_ICON = "content/ui/materials/hud/interactions/frames/point_of_interest_back"
local OBJECTIVE_FRAME_SIZE = 26

--- Nominal icon size of each framed kind against the 26 px frame.
-- The frame is shared by the whole family; the icon inside it is not. The game's icons are
-- not normalised (each was drawn to sit differently inside its own box), so one number
-- cannot fit them all, and a category has to be tunable without moving its neighbours. The
-- user's icon scale multiplies the frame afterwards and the icon follows by ratio, so a fit
-- calibrated here holds at every scale. Odd sizes are fine; the renderer's parity correction
-- centres every icon exactly.
local OBJECTIVE_ICON_SIZE_BY_KIND = {
    mission_objective_scanner = 8,
    mission_objective_hacking = 10,
    mission_objective_servo_skull = 9,
    -- The parasite art fills its own box more than the others do.
    mission_objective_growth = 8,
    -- The same mission-type art as the scanner's, so the same share of the frame.
    mission_objective_destroy = 8,
    -- Its texture already carries the inset, so it takes a much larger share of
    -- the frame than the rest and still matches the game's own marker.
    mission_objective_other = 20,
    -- SafeRoute draws its icon at 28 px in its 52 px frame; the same share of this one.
    saferoute_safe = 14,
    saferoute_wrong = 14,
}
--- Fallback colours used until the configured colours are available.
local RADAR_OUTLINE_WIDGET_COLOR = { 255, 213, 226, 206 }
local RADAR_LEGEND_INDICATOR_WIDGET_COLOR = { 255, 213, 226, 206 }
local MARKER_VALUE_TEXT_WIDGET_COLOR = { 255, 255, 225, 0 }
local BOSS_DISTANCE_TEXT_WIDGET_COLOR = MARKER_VALUE_TEXT_WIDGET_COLOR
local VERTICAL_ARROW_WIDGET_COLOR = { 255, 255, 255, 255 }

--- Where the vertical arrow's centre sits, as a fraction of the marker from its top left corner.
-- Placement and size are two separate proportions of the marker, so one can be tuned without
-- moving the other. They used to be pixel sums (`size * 0.45 + 1` for the arrow, and half of
-- that plus three for the corner overlap), which held at the default size and drifted
-- everywhere else; the part of the arrow hanging past the marker grew from nothing at half
-- scale to a sixth of the marker at double. This ratio is what the pixel sums worked out to
-- at the default size, so the placement calibrated by eye is unchanged.
local VERTICAL_ARROW_CENTRE_RATIO = 0.885

--- The vertical arrow's size as a fraction of the marker.
-- The arrow reads as a secondary indicator, not a second marker; at the 26 px objective frame
-- this is a 9 px arrow. Sizing it off the placement's own arithmetic, as the old overlap did,
-- meant shrinking the arrow also walked it outwards.
local VERTICAL_ARROW_SIZE_RATIO = 0.34

--- Smallest vertical arrow in pixels; below this it stops reading as an arrow at all.
local VERTICAL_ARROW_MIN_SIZE = 6
local RADAR_ZOOM_INDICATOR_WIDGET_COLOR = { 210, 0, 255, 0 }
--- Live event artwork, with per-size presentations for the pickups that ship several sizes.
local TAINTED_SKULL_LIVE_EVENT_ICON = "content/ui/materials/icons/currencies/live_events/skulls_live_event_small"
local SAINTS_LIVE_EVENT_SMALL_ICON = "content/ui/materials/icons/currencies/live_events/saints_live_event_small"
local SAINTS_LIVE_EVENT_MEDIUM_ICON = "content/ui/materials/icons/currencies/live_events/saints_live_event_medium"
local SAINTS_LIVE_EVENT_LARGE_ICON = "content/ui/materials/icons/currencies/live_events/saints_live_event_large"
local LEFTOVER_LIVE_EVENT_SMALL_ICON = "content/ui/materials/icons/currencies/live_events/leftover_live_event_small"
local LEFTOVER_LIVE_EVENT_MEDIUM_ICON = "content/ui/materials/icons/currencies/live_events/leftover_live_event_medium"
local LEFTOVER_LIVE_EVENT_LARGE_ICON = "content/ui/materials/icons/currencies/live_events/leftover_live_event_large"
local RATIONS_LIVE_EVENT_SMALL_ICON = "content/ui/materials/icons/currencies/stolen_rations/rations_live_event_small"
local RATIONS_LIVE_EVENT_MEDIUM_ICON = "content/ui/materials/icons/currencies/stolen_rations/rations_live_event_medium"
--- Artwork of every live event pickup that has its own, by marker kind then pickup name.
-- `fallback` is the presentation a kind shows for a pickup name it does not list, and the one
-- `PRESENTATIONS` carries for the kind. It is filled in under the table, because a constructor
-- cannot reference the table it builds.
local LIVE_EVENT_ARTWORK_BY_KIND = {
    pickup_saints = {
        fallback_pickup_name = "live_event_saints_01_pickup_small",
        by_pickup_name = {
            live_event_saints_01_pickup_small = {
                icon = SAINTS_LIVE_EVENT_SMALL_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 14,
            },
            live_event_saints_01_pickup_medium = {
                icon = SAINTS_LIVE_EVENT_MEDIUM_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 14,
            },
            live_event_saints_01_pickup_large = {
                icon = SAINTS_LIVE_EVENT_LARGE_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 14,
            },
        },
    },
    pickup_leftover = {
        fallback_pickup_name = "live_event_leftover_01_pickup_small",
        by_pickup_name = {
            live_event_leftover_01_pickup_small = {
                icon = LEFTOVER_LIVE_EVENT_SMALL_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 14,
            },
            live_event_leftover_01_pickup_medium = {
                icon = LEFTOVER_LIVE_EVENT_MEDIUM_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 16,
            },
            live_event_leftover_01_pickup_large = {
                icon = LEFTOVER_LIVE_EVENT_LARGE_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 18,
            },
        },
    },
    pickup_stolen_rations = {
        fallback_pickup_name = "stolen_rations_01_pickup_medium",
        by_pickup_name = {
            stolen_rations_01_pickup_small = {
                icon = RATIONS_LIVE_EVENT_SMALL_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 14,
            },
            stolen_rations_01_pickup_medium = {
                icon = RATIONS_LIVE_EVENT_MEDIUM_ICON,
                color = WHITE_WIDGET_COLOR,
                size = 14,
            },
        },
    },
}

for _, artwork in pairs(LIVE_EVENT_ARTWORK_BY_KIND) do
    artwork.fallback = artwork.by_pickup_name[artwork.fallback_pickup_name]
end
--- Plain icon presentations for kinds whose artwork dropdown is set to `icon`.
local ARTWORK_MODE_ICON_PRESENTATIONS = {
    crate_unknown = {
        icon = "content/ui/materials/icons/generic/loot",
        color = _widget_color(255, 225, 200, 136),
        size = 20,
    },
    material_diamantine = {
        glyph = "\238\128\172", -- U+E02C, official diamantine glyph
        color = _widget_color(255, 70, 130, 220),
        size = 14,
    },
    material_plasteel = {
        glyph = "\238\128\173", -- U+E02D, official plasteel glyph
        color = _widget_color(255, 130, 135, 140),
        size = 14,
    },
    material_expeditions_currency = {
        icon = "content/ui/materials/hud/interactions/icons/expeditions_salvage",
        color = _widget_color(255, 120, 160, 140),
        size = 14,
    },
    material_expeditions_loot = {
        icon = "content/ui/materials/hud/interactions/icons/expeditions_loot",
        color = _widget_color(255, 192, 160, 0),
        size = 14,
    },
    material_expeditions_loot_player_drop = {
        icon = "content/ui/materials/hud/interactions/icons/expeditions_loot",
        color = _widget_color(220, 255, 0, 0),
        size = 14,
    },
    pocketable_airstrike = {
        icon = "content/ui/materials/hud/interactions/icons/valkyrie_payload",
        color = _widget_color(255, 95, 125, 70),
        size = 14,
    },
    pocketable_artillery_strike = {
        icon = "content/ui/materials/hud/interactions/icons/artillery_strike",
        color = _widget_color(255, 95, 125, 70),
        size = 14,
    },
    pocketable_big_grenade = {
        icon = "content/ui/materials/hud/interactions/icons/big_fn_grenade",
        color = _widget_color(255, 205, 156, 77),
        size = 14,
    },
    pocketable_valkyrie_hover = {
        icon = "content/ui/materials/hud/interactions/icons/valkyrie_hover",
        color = _widget_color(255, 95, 125, 70),
        size = 14,
    },
    pocketable_landmine_explosive = {
        icon = "content/ui/materials/hud/interactions/icons/landmine_explosive",
        color = _widget_color(255, 205, 156, 77),
        size = 14,
    },
    pocketable_landmine_fire = {
        icon = "content/ui/materials/hud/interactions/icons/landmine_fire",
        color = _widget_color(255, 255, 110, 0),
        size = 14,
    },
    pocketable_landmine_shock = {
        icon = "content/ui/materials/hud/interactions/icons/landmine_shock",
        color = _widget_color(255, 80, 160, 255),
        size = 14,
    },
    pocketable_void_shield = {
        icon = "content/ui/materials/hud/interactions/icons/void_shield",
        color = _widget_color(255, 181, 166, 66),
        size = 14,
    },
    pickup_tainted_skull = {
        icon = "content/ui/materials/hud/interactions/icons/enemy",
        color = _widget_color(255, 150, 190, 60),
        size = 14,
    },
    pickup_saints = {
        icon = "content/ui/materials/icons/circumstances/live_event_01",
        color = _widget_color(255, 192, 160, 0),
        size = 14,
    },
    pickup_leftover = {
        icon = "content/ui/materials/icons/circumstances/live_event_01",
        color = _widget_color(255, 150, 190, 60),
        size = 14,
    },
    pickup_stolen_rations = {
        icon = "content/ui/materials/icons/pickups/default",
        color = _widget_color(255, 150, 190, 60),
        size = 14,
    },
}
--- Presentation of every marker kind that has no dedicated visual builder.
-- Entries are shared tables. `_target_visual` rewrites their colour fields for each target
-- before use, so any field that varies per target must be set on every draw. The emblems of the
-- Daemonhost, Captain, Karnak Twins and Rodin Karnak fill their whole box, unlike the
-- Monstrosities' skull, so their `threat_icon_scale` draws them smaller inside the enemy threat
-- frame. Rodin Karnak's emblem cuts his skull out of its art, so his `fill_icon`, the game's
-- filled disc that the enemy backgrounds use, colours the skull from behind; at a `fill_base_size`
-- of 29 the disc reaches past the skull and stays under the emblem's solid ring at every drawn size,
-- which hides it while the emblem is opaque; while the marker fades, a little of the disc shows
-- through the ring around the skull. The crates that Field Improvisation improves name the
-- Consecrate icon as their `improved_icon`; `_target_visual` sets or clears their `overlay_icon`
-- for every target, beside the icon by `overlay_anchor`. A deployed crate's icon art sits inside
-- a wider transparent margin than a pickup crate's, so its `overlay_gap_ratio`, the gap as a share
-- of its icon size, brings the upgrade icon as close to its art as on the pickups.
local PRESENTATIONS = {
    enemy_daemonhost = {
        icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_heinous_rituals",
        color = _widget_color(255, 255, 64, 64),
        accent_color = _widget_color(220, 255, 0, 0),
        size = 16,
        threat_icon_scale = 0.75,
    },
    enemy_monstrosity = {
        icon = "content/ui/materials/icons/presets/preset_05",
        color = _widget_color(255, 255, 64, 64),
        accent_color = _widget_color(220, 255, 0, 0),
        size = 16,
    },
    enemy_captain = {
        icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_fading_light_1",
        color = _widget_color(255, 255, 64, 64),
        accent_color = _widget_color(220, 255, 0, 0),
        size = 16,
        threat_icon_scale = 0.75,
    },
    enemy_karnak_twin = {
        icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_fading_light_2",
        color = _widget_color(255, 255, 64, 64),
        accent_color = _widget_color(220, 255, 0, 0),
        size = 16,
        threat_icon_scale = 0.75,
    },
    enemy_rodin_karnak = {
        icon = "content/ui/materials/icons/circumstances/six_one_01",
        color = _widget_color(255, 255, 64, 64),
        accent_color = _widget_color(220, 255, 0, 0),
        fill_icon = "content/ui/materials/hud/interactions/icons/default",
        fill_color = _widget_color(255, 255, 255, 255),
        fill_base_size = 29,
        size = 16,
        threat_icon_scale = 0.75,
    },
    pickup_ammo_small = {
        icon = "content/ui/materials/hud/interactions/icons/ammunition",
        color = _widget_color(255, 240, 210, 80),
        size = 14,
    },
    pickup_ammo_big = {
        icon = "content/ui/materials/icons/presets/preset_16",
        color = _widget_color(255, 240, 210, 80),
        size = 14,
    },
    pickup_large_ammunition_crate = {
        icon = "content/ui/materials/hud/interactions/icons/pocketable_ammo",
        color = _widget_color(255, 240, 210, 80),
        size = 18,
    },
    pickup_grenade = {
        icon = "content/ui/materials/hud/interactions/icons/grenade",
        color = _widget_color(255, 205, 156, 77),
        size = 14,
    },
    pickup_ammo_cache_deployable = {
        icon = "content/ui/materials/hud/interactions/icons/pocketable_ammo",
        color = _widget_color(255, 240, 210, 80),
        size = 18,
        improved_icon = "content/ui/materials/icons/crafting/upgrade_item",
        overlay_anchor = "center_left",
        overlay_base_size = 10,
        overlay_gap_ratio = -0.22,
    },
    medical_crate_deployable = {
        icon = "content/ui/materials/hud/interactions/icons/pocketable_medkit",
        color = _widget_color(255, 38, 205, 26),
        radius_icon = MEDICAL_CRATE_RADIUS_MATERIAL,
        radius_color = MEDICAL_CRATE_RADIUS_WIDGET_COLOR,
        radius_meters = MEDICAL_CRATE_HEALING_RADIUS,
        size = 18,
        improved_icon = "content/ui/materials/icons/crafting/upgrade_item",
        overlay_anchor = "center_left",
        overlay_base_size = 10,
        overlay_gap_ratio = -0.05,
    },
    broker_stimm_field_crate_deployable = {
        icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_stimmed_minions",
        color = _widget_color(255, 160, 80, 220),
        radius_icon = MEDICAL_CRATE_RADIUS_MATERIAL,
        radius_color = _widget_color(140, 160, 80, 220),
        radius_meters = 4,
        size = 18,
    },
    pickup_coordinates_paper = {
        icon = "content/ui/materials/icons/system/escape/credits",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    luggable_data_reliquary = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 192, 160, 0),
        size = 25,
    },
    luggable_power_cell_teal = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 0, 200, 200),
        size = 25,
    },
    luggable_power_cell_orange = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 255, 140, 0),
        size = 25,
    },
    luggable_cryonic_rod = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 180, 220, 255),
        size = 25,
    },
    luggable_moebian_pox_zetaphyte_13_sample = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 150, 190, 60),
        size = 25,
    },
    luggable_vacuum_capsule = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 80, 85, 90),
        size = 25,
    },
    luggable_special_issue_ammo = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 95, 125, 70),
        size = 25,
    },
    luggable_prismata_crystal_repository = {
        icon = "content/ui/materials/icons/player_states/lugged",
        color = _widget_color(255, 255, 70, 90),
        size = 25,
    },
    luggable_promethium_barrel = {
        icon = "content/ui/materials/hud/interactions/icons/barrel_explosive",
        color = _widget_color(255, 255, 110, 0),
        size = 14,
    },
    hazard_explosive_barrel = {
        icon = "content/ui/materials/hud/interactions/icons/barrel_explosive",
        color = _widget_color(255, 205, 156, 77),
        size = 14,
    },
    hazard_fire_barrel = {
        icon = "content/ui/materials/hud/interactions/icons/barrel_explosive",
        color = _widget_color(255, 255, 110, 0),
        size = 14,
    },
    pickup_unknown = {
        icon = "content/ui/materials/icons/traits/empty",
        size = 14,
    },
    respawn_active = {
        glyph = "\238\128\133", -- U+E005, Darktide respawn point glyph
        color = _widget_color(255, 120, 200, 255),
        size = 18,
    },
    respawn_runback = {
        glyph = "\238\128\135", -- U+E007, Darktide run-back point glyph
        color = _widget_color(255, 120, 220, 120),
        size = 18,
    },
    respawn_practice_beacon = {
        glyph = "\238\128\133", -- U+E005, Darktide respawn point glyph
        color = _widget_color(255, 130, 170, 200),
        size = 14,
    },
    respawn_practice_line = {
        glyph = "\238\128\135", -- U+E007, Darktide run-back point glyph
        color = _widget_color(255, 175, 175, 175),
        size = 14,
    },
    saferoute_safe = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/hud/interactions/icons/location",
        color = _widget_color(255, 90, 230, 110),
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.saferoute_safe,
    },
    saferoute_wrong = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/hud/interactions/icons/attention",
        color = _widget_color(255, 235, 80, 60),
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.saferoute_wrong,
    },
    medicae_station = {
        icon = "content/ui/materials/hud/interactions/icons/respawn",
        color = _widget_color(255, 38, 205, 26),
        size = 20,
    },
    luggable_socket = {
        icon = "content/ui/materials/icons/presets/preset_11",
        color = _widget_color(255, 255, 245, 80),
        size = 14,
    },
    pickup_heretic_idol = {
        icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_rampaging_enemies",
        color = _widget_color(255, 150, 190, 60),
        size = 14,
    },
    pickup_mortis_relic = {
        icon = "content/ui/materials/icons/item_types/devices",
        color = _widget_color(255, 110, 95, 125),
        size = 14,
    },
    pickup_martyr_skull = {
        icon = "content/ui/materials/hud/interactions/icons/enemy",
        color = _widget_color(255, 255, 215, 0),
        size = 14,
    },
    martyr_skull_riddle_interactable = {
        icon = "content/ui/materials/hud/interactions/icons/default",
        color = _widget_color(255, 255, 215, 0),
        size = 14,
    },
    mission_objective_scanner = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/icons/mission_types/mission_type_03",
        color = VANILLA_OBJECTIVE_WIDGET_COLOR,
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.mission_objective_scanner,
    },
    mission_objective_hacking = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/icons/pocketables/hud/auspex_scanner",
        color = VANILLA_OBJECTIVE_WIDGET_COLOR,
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.mission_objective_hacking,
    },
    mission_objective_servo_skull = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/icons/abilities/default",
        color = VANILLA_OBJECTIVE_WIDGET_COLOR,
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.mission_objective_servo_skull,
    },
    -- Growth steps of a purge event. A category of its own, with its own dropdown,
    -- colour and icon size, in the shared objective scale group.
    mission_objective_growth = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_parasite",
        color = VANILLA_OBJECTIVE_WIDGET_COLOR,
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.mission_objective_growth,
    },
    -- Targets any other objective marks for destruction: ice on machinery,
    -- tanks, cogitators. The game gives them no finer type, so one icon, and a
    -- colour of their own that defaults to the generic objective tint.
    mission_objective_destroy = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/icons/mission_types/mission_type_01",
        color = VANILLA_OBJECTIVE_WIDGET_COLOR,
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.mission_objective_destroy,
    },
    mission_objective_other = {
        icon = OBJECTIVE_FRAME_ICON,
        plate_icon = OBJECTIVE_PLATE_ICON,
        overlay_icon = "content/ui/materials/hud/interactions/icons/objective_main",
        color = VANILLA_OBJECTIVE_WIDGET_COLOR,
        size = OBJECTIVE_FRAME_SIZE,
        background_base_size = OBJECTIVE_FRAME_SIZE,
        -- `objective_main` carries its inset inside the texture, so it needs a
        -- larger share of the frame than the other icons -- but not the whole
        -- frame, which drew it larger than the game's own marker. Centring at
        -- every scale is handled by the renderer's parity correction.
        overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND.mission_objective_other,
    },
    pickup_tainted_skull = {
        icon = TAINTED_SKULL_LIVE_EVENT_ICON,
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    dark_rites_totem = {
        icon = "content/ui/materials/icons/achievements/categories/category_heretics",
        color = _widget_color(255, 150, 190, 60),
        size = 20,
    },
    dark_rites_servo_skull = {
        icon = "content/ui/materials/icons/abilities/default",
        color = _widget_color(255, 150, 190, 60),
        size = 14,
    },
    pickup_saints = LIVE_EVENT_ARTWORK_BY_KIND.pickup_saints.fallback,
    pickup_leftover = LIVE_EVENT_ARTWORK_BY_KIND.pickup_leftover.fallback,
    pickup_stolen_rations = LIVE_EVENT_ARTWORK_BY_KIND.pickup_stolen_rations.fallback,
    saints_grudge_shrine = {
        icon = "content/ui/materials/icons/mission_types/mission_type_horde",
        color = _widget_color(255, 192, 160, 0),
        size = 28,
    },
    crate_unknown = {
        icon = "content/ui/materials/icons/engrams/engram_rarity_04",
        color = WHITE_WIDGET_COLOR,
        size = 20,
    },
    material_diamantine = {
        icon = "content/ui/materials/icons/currencies/diamantine_big",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    material_plasteel = {
        icon = "content/ui/materials/icons/currencies/plasteel_big",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    material_expeditions_currency = {
        icon = "content/ui/materials/icons/currencies/salvage_big",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    material_expeditions_loot = {
        icon = "content/ui/materials/icons/currencies/tech_remnant_big",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    material_expeditions_loot_player_drop = {
        icon = "content/ui/materials/icons/notifications/tech_dropped",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_ammo_crate = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_ammo_crate",
        color = _widget_color(255, 240, 210, 80),
        size = 14,
        improved_icon = "content/ui/materials/icons/crafting/upgrade_item",
        overlay_anchor = "center_left",
        overlay_base_size = 8,
    },
    pocketable_anti_rad_stimm = {
        icon = "content/ui/materials/hud/interactions/icons/time_syringe",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_corrupted_auspex_scanner = {
        icon = "content/ui/materials/icons/pocketables/hud/auspex_scanner",
        color = _widget_color(255, 255, 120, 0),
        size = 14,
    },
    pocketable_airstrike = {
        icon = "content/ui/materials/icons/throwables/hud/valkyrie_payload",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_artillery_strike = {
        icon = "content/ui/materials/icons/throwables/hud/artillery_strike",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_big_grenade = {
        icon = "content/ui/materials/icons/throwables/hud/big_fn_grenade",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_grimoire = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_grimoire",
        color = _widget_color(255, 150, 190, 60),
        size = 14,
    },
    pocketable_landmine_explosive = {
        icon = "content/ui/materials/icons/pocketables/hud/landmine_explosive",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_landmine_fire = {
        icon = "content/ui/materials/icons/pocketables/hud/landmine_fire",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_landmine_shock = {
        icon = "content/ui/materials/icons/pocketables/hud/landmine_shock",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_medical_crate = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_medic_crate",
        color = _widget_color(255, 38, 205, 26),
        size = 14,
        improved_icon = "content/ui/materials/icons/crafting/upgrade_item",
        overlay_anchor = "center_left",
        overlay_base_size = 8,
    },
    pocketable_scripture = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_scripture",
        color = _widget_color(255, 192, 160, 0),
        size = 14,
    },
    pocketable_syringe_ability = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_syringe_ability",
        color = _widget_color(255, 230, 192, 13),
        size = 14,
    },
    pocketable_syringe_corruption = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_syringe_corruption",
        color = _widget_color(255, 38, 205, 26),
        size = 14,
    },
    pocketable_syringe_power = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_syringe_power",
        color = _widget_color(255, 205, 51, 26),
        size = 14,
    },
    pocketable_syringe_speed = {
        icon = "content/ui/materials/icons/pocketables/hud/small/party_syringe_speed",
        color = _widget_color(255, 0, 127, 218),
        size = 14,
    },
    pocketable_valkyrie_hover = {
        icon = "content/ui/materials/icons/throwables/hud/valkyrie_hover",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
    pocketable_void_shield = {
        icon = "content/ui/materials/icons/pocketables/hud/void_shield",
        color = WHITE_WIDGET_COLOR,
        size = 14,
    },
}
--- Widget pool size, charge limits, the draw cache refresh interval, text styles and shared icons.
-- The last pooled widget is reserved for the player's centre dot.
local MAX_RADAR_MARKERS = RadarHudWidgets.MAX_RADAR_MARKERS
local HEALTH_STATION_MAX_CHARGES = 4
local AMMO_CACHE_DEPLOYABLE_MAX_CHARGES = 4
local AMMO_CACHE_DEPLOYABLE_PICKUP_NAME = "ammo_cache_deployable"
local HEALTH_STATION_SYSTEM_NAME = "health_station_system"
local GAME_OBJECT_FIELD_CHARGES = "charges"
local DRAW_CACHE_REFRESH_INTERVAL = 1
local MARKER_VALUE_TEXT_STYLE = table.merge_recursive(table.clone(UIFontSettings.body_small), {
    font_size = 12,
    font_type = "proxima_nova_bold",
    text_horizontal_alignment = "center",
    text_vertical_alignment = "center",
    text_color = Color(255, 255, 225, 0),
    offset = { 0, 0, 0 },
})
local OVERVIEW_SCALE_TEXT_STYLE = table.merge_recursive(table.clone(UIFontSettings.body_small), {
    font_size = 18,
    font_type = "proxima_nova_bold",
    text_horizontal_alignment = "center",
    text_vertical_alignment = "center",
    text_color = Color(255, 213, 226, 206),
    offset = { 0, 0, 0 },
})
local ITEM_VERTICAL_ARROW_UP_ICON = "content/ui/materials/icons/circumstances/more_resistance_01"
local ITEM_VERTICAL_ARROW_DOWN_ICON = "content/ui/materials/icons/circumstances/less_resistance_01"
local DEFAULT_INTERACTION_ICON = "content/ui/materials/hud/interactions/icons/default"
local DEFAULT_EXPEDITION_UNMARKED_COLOR = _widget_color(255, 54, 198, 49)
local PLAYER_STATE_ICON_SIZE = 15
local EXPEDITION_UNMARKED_COLORS = {
    expedition_loot_converter = _widget_color(255, 192, 160, 0),
    expedition_objective_opportunity = DEFAULT_EXPEDITION_UNMARKED_COLOR,
    expedition_objective_transition = DEFAULT_EXPEDITION_UNMARKED_COLOR,
    expedition_objective_main_objective = DEFAULT_EXPEDITION_UNMARKED_COLOR,
    expedition_objective_extraction = DEFAULT_EXPEDITION_UNMARKED_COLOR,
    expedition_objective_arrival = DEFAULT_EXPEDITION_UNMARKED_COLOR,
}
local UNPOWERED_MEDICAE_STATION_WIDGET_COLOR = _widget_color(255, 190, 190, 190)

-- ----------------------------------------------------------------------------
-- Mutable state
-- ----------------------------------------------------------------------------

--- Keys already logged by `_log_once`, and the per-kind, role and slot cache of companion visuals.
local LogBuckets = {
    visuals = {},
    draws = {},
}
local PLAYER_COMPANION_VISUAL_CACHE = {}
--- Whether each kind seen so far starts with `enemy_`, filled by `_has_enemy_prefix`.
local ENEMY_PREFIX_BY_KIND = {}
--- Settings and lookups read once for many frames by `_build_draw_cache`.
-- Rebuilt every `DRAW_CACHE_REFRESH_INTERVAL` seconds or when a setting changes the colour
-- cache generation. The per-kind tables are filled lazily while drawing. The teammate colours
-- made readable on the coherency backplate are kept per player slot and worked out again in
-- place after each refresh. The draw time and the drawing HUD element's coherency and enemy
-- threat states are set by `_draw_internal` every frame.
local _draw_cache = {
    valid = false,
    color_generation = nil,
    next_refresh_t = nil,
    marker_display_mode_by_kind = {},
    expedition_marker_display_mode_by_kind = {},
    icon_distance_marker_display_mode_by_kind = {},
    enemy_marker_mode_by_kind = {},
    marker_scale_by_group = {},
    enemy_scale_by_kind = {},
    icon_scale_by_kind = {},
    enemy_visual_by_kind = {},
    nearby_highlight_enabled_by_kind = {},
    nearby_highlight_distance_text_enabled_by_kind = {},
    teammate_color_by_slot = {},
    teammate_color_generation = 0,
    teammate_backplate_color = nil,
    teammate_frame_color = nil,
    coherency_gained_flash_color = nil,
    coherency_lost_flash_color = nil,
    coherency_state_by_unit = nil,
    enemy_threat_neutral_frame_color = nil,
    enemy_threat_targeting_frame_color = nil,
    enemy_threat_backplate_color = nil,
    enemy_threat_acquisition_flash_color = nil,
    threat_state_by_unit = nil,
    draw_t = nil,
    show_player_tag_distance_text = false,
    show_respawn_runback_offset = false,
    show_boss_distance_text = false,
    show_ability_marked_enemies = false,
    show_medicae_station_charges = false,
    show_ammo_crate_deployable_charges = false,
    show_nearby_highlight_distance_text_on_screen = false,
    nearby_highlight_range_sq = 0,
    nearby_highlight_thickness = 0,
    nearby_highlight_visible_only = false,
    script_unit_has_extension = nil,
    health_station_max_charges = HEALTH_STATION_MAX_CHARGES,
    game_session_manager = nil,
    unit_spawner_manager = nil,
    game_session_fn = nil,
    game_object_id_fn = nil,
    game_object_field = nil,
    game_object_exists = nil,
    marker_value_text_color = MARKER_VALUE_TEXT_WIDGET_COLOR,
    marker_distance_text_color = BOSS_DISTANCE_TEXT_WIDGET_COLOR,
}
--- Scratch tables reused by the text draws and the centre dot visual, so drawing text allocates nothing.
-- `accent_color` holds the faded colour of the brackets and facing chevron of a marker that fades
-- with its height difference, so a shared colour is never changed. `boxes` lists what a draw put
-- beside the radar, the two overview legends and the zoom indicator, four numbers each (left,
-- top, right, bottom), for the Pox Gas hazard indicator to keep clear of; `box_count` says how
-- many of them the running draw has. A box is a pixel wider on every side than its exact place,
-- since texts and arrows are drawn on whole pixels.
local _marker_value_text_scratch = {
    position = { 0, 0, 0 },
    size = { 0, 0 },
    color = { 255, 255, 225, 0 },
    options = {},
    accent_color = { 255, 255, 255, 255 },
}
local _overview_scale_text_scratch = {
    position = { 0, 0, 0 },
    size = { 0, 0 },
    color = { 255, 213, 226, 206 },
    options = {},
    boxes = {},
    box_count = 0,
}
local _self_visual = {
    icon = DEFAULT_INTERACTION_ICON,
    color = nil,
    size = 4,
}

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

--- Writes a debug log line once per key, and only while debug mode is enabled.
local function _log_once(bucket, key, message)
    if mod:get("debug_mode") ~= true then
        return
    end

    if bucket[key] then
        return
    end

    bucket[key] = true
    mod:info(message)
end

--- Returns a new ARGB widget colour array from an array or `a`/`r`/`g`/`b` table.
-- treturn: tab
local function _any_to_widget_color(color, fallback)
    local src = color or fallback or WHITE_WIDGET_COLOR

    return {
        src[1] or src.a or 255,
        src[2] or src.r or 255,
        src[3] or src.g or 255,
        src[4] or src.b or 255,
    }
end

--- Returns a widget style's colour table after giving the style a private copy on first use.
-- Widget definitions may share colour tables, which must not be overwritten in place.
local function _style_color_table(style)
    if style._radar_private_color ~= true then
        style.color = _any_to_widget_color(style.color, WHITE_WIDGET_COLOR)
        style._radar_private_color = true
    end

    return style.color
end

--- Copies a colour into an existing ARGB array without allocating.
-- treturn: tab destination
local function _copy_into_widget_color(destination, color, fallback)
    local src = color or fallback or WHITE_WIDGET_COLOR

    destination[1] = src[1] or src.a or 255
    destination[2] = src[2] or src.r or 255
    destination[3] = src[3] or src.g or 255
    destination[4] = src[4] or src.b or 255

    return destination
end

--- Colour getters that defer to the colour runtime and return the fallback until it is installed.
local function _configured_marker_color(kind, fallback)
    local get_marker_color = mod.get_marker_color

    return get_marker_color and get_marker_color(mod, kind, fallback) or fallback
end

local function _marker_color_kind(kind, meta)
    local get_marker_color_kind = mod.get_marker_color_kind

    return get_marker_color_kind and get_marker_color_kind(mod, kind, meta) or kind
end

local function _configured_marker_background_color(kind, fallback)
    local get_marker_background_color = mod.get_marker_background_color

    return get_marker_background_color and get_marker_background_color(mod, kind, fallback) or fallback
end

local function _configured_enemy_icon_color(kind, fallback)
    local get_enemy_radar_icon_color = mod.get_enemy_radar_icon_color

    return get_enemy_radar_icon_color and get_enemy_radar_icon_color(mod, kind, fallback) or fallback
end

local function _configured_enemy_background_color(kind, fallback)
    local get_enemy_radar_background_color = mod.get_enemy_radar_background_color

    return get_enemy_radar_background_color and get_enemy_radar_background_color(mod, kind, fallback) or fallback
end

local function _configured_radar_color(prefix, fallback)
    local get_radar_color = mod.get_radar_color

    return get_radar_color and get_radar_color(mod, prefix, fallback) or fallback
end

--- Returns a copy of a colour with a different alpha.
local function _with_alpha_widget(color, alpha)
    local c = _any_to_widget_color(color)
    c[1] = alpha or c[1] or 255
    return c
end

--- Returns an alpha multiplied by a scale, rounded and clamped to 0 to 255.
local function _scaled_alpha(alpha, scale)
    local base_alpha = tonumber(alpha) or 0
    local alpha_scale = tonumber(scale) or 1

    return math_max(0, math_min(255, math_floor(base_alpha * alpha_scale + 0.5)))
end

--- Normalises a radar style to `square`, `circle` or `auspex`.
local function _normalized_radar_style(value)
    value = tostring(value or "square")

    if value ~= "circle" and value ~= "auspex" then
        value = "square"
    end

    return value
end

--- Returns the effective radar style.
local function _current_radar_style()
    local value = mod:get("radar_style")

    if value == nil and mod.get_radar_style then
        value = mod:get_radar_style()
    end

    return _normalized_radar_style(value)
end

local function _is_finite_number(v)
    return type(v) == "number" and v == v and v ~= math_huge and v ~= -math_huge
end

--- Resizes the element's full-screen scenegraph node to the current UI space.
-- tab: self HUD element
local function _sync_screen_scenegraph(self)
    local scenegraph = self and self._ui_scenegraph
    local screen = scenegraph and scenegraph.screen

    if not screen then
        return
    end

    local width, height = mod:get_ui_space_size()
    width = math_max(1, math_floor(width + 0.5))
    height = math_max(1, math_floor(height + 0.5))

    screen.scale = "fit"

    local size = screen.size
    if size then
        size[1] = width
        size[2] = height
    else
        screen.size = { width, height }
    end

    local position = screen.position
    if position then
        position[1] = 0
        position[2] = 0
        position[3] = 0
    else
        screen.position = { 0, 0, 0 }
    end
end

--- Normalises a teammate display style, defaulting to `marked_icon`.
local function _normalized_player_display_style(value)
    value = tostring(value or "marked_icon")

    if value ~= "icon_only"
        and value ~= "marked_icon"
        and value ~= "dot_only"
        and value ~= "marked_dot" then
        value = "marked_icon"
    end

    return value
end

--- Normalises a boss or tag display style to `icon_only` or `marked_icon`.
local function _normalized_enemy_display_style(value)
    value = tostring(value or "marked_icon")
    return value == "icon_only" and "icon_only" or "marked_icon"
end

--- Returns how much marker icons scale with the radar size (radar size / 300, clamped to 0.5 to 3).
-- 1 when icons do not scale with the radar.
-- treturn: number
local function _icon_scale_factor()
    if mod:get("scale_icons_with_radar_size") == false then
        return 1
    end

    local radar_size = mod.get_configured_radar_size and mod:get_configured_radar_size()
        or tonumber(mod:get("radar_size")) or 300
    local scale = radar_size / 300

    if scale < 0.5 then
        scale = 0.5
    elseif scale > 3.0 then
        scale = 3.0
    end

    return scale
end

--- Returns the draw cache, refreshed when due.
-- Reads the display settings, text colours and engine accessors the frame needs once, and
-- clears the per-kind caches.
-- ?number: t draw time
-- treturn: tab draw cache
local function _build_draw_cache(t)
    local draw_cache = _draw_cache
    local color_generation = mod._radar_color_cache_generation
    local now = tonumber(t)

    if draw_cache.valid
        and draw_cache.color_generation == color_generation
        and now ~= nil
        and draw_cache.next_refresh_t ~= nil
        and now < draw_cache.next_refresh_t then
        return draw_cache
    end

    local get = mod.get
    local get_show_player_center_dot = mod.get_show_player_center_dot
    local get_player_display_style = mod.get_player_display_style
    local get_show_ability_marked_enemies = mod.get_show_ability_marked_enemies
    local get_expedition_loot_marker_mode = mod.get_expedition_loot_marker_mode
    local get_show_expedition_loot_value_text = mod.get_show_expedition_loot_value_text
    local show_nearby_highlight_distance_text_on_screen = mod.show_nearby_highlight_distance_text_on_screen
    local get_nearby_highlight_range = mod.get_nearby_highlight_range
    local get_nearby_highlight_thickness = mod.get_nearby_highlight_thickness
    local is_nearby_highlight_visible_only = mod.is_nearby_highlight_visible_only

    table_clear(draw_cache.marker_display_mode_by_kind)
    table_clear(draw_cache.expedition_marker_display_mode_by_kind)
    table_clear(draw_cache.icon_distance_marker_display_mode_by_kind)
    table_clear(draw_cache.enemy_marker_mode_by_kind)
    table_clear(draw_cache.marker_scale_by_group)
    table_clear(draw_cache.enemy_scale_by_kind)
    table_clear(draw_cache.icon_scale_by_kind)
    table_clear(draw_cache.enemy_visual_by_kind)
    table_clear(draw_cache.nearby_highlight_enabled_by_kind)
    table_clear(draw_cache.nearby_highlight_distance_text_enabled_by_kind)

    draw_cache.teammate_color_generation = draw_cache.teammate_color_generation + 1
    draw_cache.icon_scale = _icon_scale_factor()
    draw_cache.player_display_style = get_player_display_style and get_player_display_style(mod) or
        _normalized_player_display_style(get(mod, "player_display_style"))
    draw_cache.player_tag_display_style = _normalized_enemy_display_style(get(mod, "player_tag_display_style"))
    local show_player_center_dot = get(mod, "show_player_center_dot")
    draw_cache.show_player_center_dot = get_show_player_center_dot and get_show_player_center_dot(mod) or
        (show_player_center_dot ~= false and show_player_center_dot ~= "off")
    draw_cache.show_player_tag_distance_text = get(mod, "show_player_tag_distance_text") == true
    draw_cache.show_respawn_runback_offset = get(mod, "show_respawn_runback_offset") ~= false
    draw_cache.boss_display_style = _normalized_enemy_display_style(get(mod, "boss_display_style"))
    draw_cache.show_ability_marked_enemies = get_show_ability_marked_enemies and
        get_show_ability_marked_enemies(mod) or false
    draw_cache.expedition_loot_marker_mode = get_expedition_loot_marker_mode and
        get_expedition_loot_marker_mode(mod) or "default"
    draw_cache.show_expedition_loot_value_text = get_show_expedition_loot_value_text and
        get_show_expedition_loot_value_text(mod) or false
    draw_cache.show_boss_distance_text = get(mod, "show_boss_distance_text") == true
    draw_cache.show_medicae_station_charges = get(mod, "show_medicae_station_charges") ~= false
    draw_cache.show_ammo_crate_deployable_charges = get(mod, "show_ammo_crate_deployable_charges") ~= false
    draw_cache.show_nearby_highlight_distance_text_on_screen = show_nearby_highlight_distance_text_on_screen and
        show_nearby_highlight_distance_text_on_screen(mod) or false
    local nearby_highlight_range = get_nearby_highlight_range and get_nearby_highlight_range(mod) or 10
    draw_cache.nearby_highlight_range_sq = nearby_highlight_range * nearby_highlight_range
    draw_cache.nearby_highlight_thickness = get_nearby_highlight_thickness and
        get_nearby_highlight_thickness(mod) or 0
    draw_cache.nearby_highlight_visible_only = is_nearby_highlight_visible_only and
        is_nearby_highlight_visible_only(mod) or false
    draw_cache.slot_colors = UISettings and UISettings.player_slot_colors or nil
    draw_cache.teammate_backplate_color = _configured_radar_color("player_teammate_backplate")
        or RadarColorSettings.default_color("player_teammate_backplate")
    draw_cache.teammate_frame_color = _configured_radar_color("player_teammate_frame")
        or RadarColorSettings.default_color("player_teammate_frame")
    draw_cache.coherency_gained_flash_color = _configured_radar_color("player_coherency_gained_flash")
        or RadarColorSettings.default_color("player_coherency_gained_flash")
    draw_cache.coherency_lost_flash_color = _configured_radar_color("player_coherency_lost_flash")
        or RadarColorSettings.default_color("player_coherency_lost_flash")
    draw_cache.enemy_threat_neutral_frame_color = _configured_radar_color("enemy_threat_neutral_frame")
        or RadarColorSettings.default_color("enemy_threat_neutral_frame")
    draw_cache.enemy_threat_targeting_frame_color = _configured_radar_color("enemy_threat_targeting_frame")
        or RadarColorSettings.default_color("enemy_threat_targeting_frame")
    draw_cache.enemy_threat_backplate_color = _configured_radar_color("enemy_threat_backplate")
        or RadarColorSettings.default_color("enemy_threat_backplate")
    draw_cache.enemy_threat_acquisition_flash_color = _configured_radar_color("enemy_threat_acquisition_flash")
        or RadarColorSettings.default_color("enemy_threat_acquisition_flash")
    draw_cache.debug_mode = get(mod, "debug_mode") == true
    draw_cache.marker_value_text_color = _configured_radar_color("marker_value_text", MARKER_VALUE_TEXT_WIDGET_COLOR)
    draw_cache.marker_distance_text_color = _configured_radar_color("marker_distance_text",
        BOSS_DISTANCE_TEXT_WIDGET_COLOR)

    draw_cache.script_unit_has_extension = nil
    draw_cache.health_station_max_charges = HEALTH_STATION_MAX_CHARGES

    if draw_cache.show_medicae_station_charges then
        local script_unit = ScriptUnit
        draw_cache.script_unit_has_extension = script_unit and script_unit.has_extension or nil

        local health_station_class = rawget(_G, "HealthStationExtension")
        draw_cache.health_station_max_charges = health_station_class and health_station_class.MAX_CHARGES or
            HEALTH_STATION_MAX_CHARGES
    end

    draw_cache.game_session_manager = nil
    draw_cache.unit_spawner_manager = nil
    draw_cache.game_session_fn = nil
    draw_cache.game_object_id_fn = nil
    draw_cache.game_object_field = nil
    draw_cache.game_object_exists = nil

    if draw_cache.show_ammo_crate_deployable_charges then
        local state = Managers and Managers.state
        local game_session_manager = state and state.game_session or nil
        local unit_spawner_manager = state and state.unit_spawner or nil
        local game_session_api = GameSession

        draw_cache.game_session_manager = game_session_manager
        draw_cache.unit_spawner_manager = unit_spawner_manager
        draw_cache.game_session_fn = game_session_manager and game_session_manager.game_session or nil
        draw_cache.game_object_id_fn = unit_spawner_manager and unit_spawner_manager.game_object_id or nil
        draw_cache.game_object_field = game_session_api and game_session_api.game_object_field or nil
        draw_cache.game_object_exists = game_session_api and game_session_api.game_object_exists or nil
    end

    draw_cache.valid = true
    draw_cache.color_generation = color_generation
    draw_cache.next_refresh_t = now and (now + DRAW_CACHE_REFRESH_INTERVAL) or nil

    return draw_cache
end

--- Scales a base icon size and clamps it.
-- treturn: int
local function _scaled_icon_size(base_size, icon_scale, min_size, max_size)
    local scale = tonumber(icon_scale) or _icon_scale_factor()
    local scaled = math_floor((tonumber(base_size) or 14) * scale + 0.5)
    local resolved_min = tonumber(min_size) or 1
    local resolved_max = tonumber(max_size)

    if scaled < resolved_min then
        scaled = resolved_min
    end

    if resolved_max and scaled > resolved_max then
        scaled = resolved_max
    end

    return scaled
end

--- Returns the icon scale slider factor of a kind's settings group, cached per group.
local function _cached_group_icon_scale(kind, draw_cache)
    if not kind then
        return 1
    end

    local get_marker_scale_group = mod.get_marker_scale_group
    local group_name = get_marker_scale_group and get_marker_scale_group(mod, kind)

    if not group_name then
        return 1
    end

    local cache = draw_cache and draw_cache.marker_scale_by_group

    if cache then
        local cached = cache[group_name]

        if cached ~= nil then
            return cached
        end

        local get_marker_scale_factor = mod.get_marker_scale_factor
        cached = get_marker_scale_factor and get_marker_scale_factor(mod, group_name) or 1
        cache[group_name] = cached

        return cached
    end

    local get_marker_scale_factor = mod.get_marker_scale_factor
    return get_marker_scale_factor and get_marker_scale_factor(mod, group_name) or 1
end

--- Returns whether a kind is an enemy kind (`enemy_` prefix), remembered per string kind.
local function _has_enemy_prefix(kind)
    if kind == nil then
        return false
    end

    local has_prefix = ENEMY_PREFIX_BY_KIND[kind]

    if has_prefix ~= nil then
        return has_prefix
    end

    if type(kind) ~= "string" then
        return string_sub(tostring(kind), 1, 6) == "enemy_"
    end

    has_prefix = string_sub(kind, 1, 6) == "enemy_"
    ENEMY_PREFIX_BY_KIND[kind] = has_prefix

    return has_prefix
end

--- Returns the enemy category icon scale factor of an enemy kind, cached per kind.
local function _cached_enemy_category_icon_scale(kind, draw_cache)
    if not _has_enemy_prefix(kind) then
        return 1
    end

    local cache = draw_cache and draw_cache.enemy_scale_by_kind

    if cache then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end

        local get_enemy_category_scale_factor = mod.get_enemy_category_scale_factor
        cached = get_enemy_category_scale_factor and get_enemy_category_scale_factor(mod, kind) or 1
        cache[kind] = cached

        return cached
    end

    local get_enemy_category_scale_factor = mod.get_enemy_category_scale_factor
    return get_enemy_category_scale_factor and get_enemy_category_scale_factor(mod, kind) or 1
end

--- Returns a target's total icon scale; radar size, settings group and enemy category combined.
-- Cached per kind until the draw cache reads the scales again.
local function _resolved_icon_scale_for_target(target, draw_cache)
    local kind = target and target.kind
    local cache = kind ~= nil and draw_cache and draw_cache.icon_scale_by_kind or nil

    if cache then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end
    end

    local scale = tonumber(draw_cache and draw_cache.icon_scale) or _icon_scale_factor()

    if kind then
        scale = scale * _cached_group_icon_scale(kind, draw_cache)

        if _has_enemy_prefix(kind) then
            scale = scale * _cached_enemy_category_icon_scale(kind, draw_cache)
        end
    end

    if cache then
        cache[kind] = scale
    end

    return scale
end

--- Returns the smallest and largest icon size of an enemy kind's category.
-- treturn: int minimum
-- treturn: int maximum
local function _enemy_icon_size_limits(kind)
    local get_enemy_radar_definition = mod.get_enemy_radar_definition
    local definition = get_enemy_radar_definition and get_enemy_radar_definition(mod, kind)
    local category = definition and definition.category or nil

    if category == "special" or category == "elite" or category == "misc" then
        return 10, 72
    end

    if category == "shooter" then
        return 8, 56
    end

    if category == "common" then
        return 6, 40
    end

    if category == "horde" then
        return 6, 28
    end

    return 10, 72
end

--- Returns the drawn size of a target's marker and of its brackets, in pixels.
-- Enemy brackets scale with the drawn marker, within the size limits of the enemy's category.
-- treturn: int marker size
-- treturn: int bracket size
local function _target_marker_sizes(target, visual, draw_cache)
    local kind = target and target.kind
    local base_size = visual and visual.size or 14
    local bracket_base_size = visual and (visual.bracket_base_size or visual.size) or 14
    local icon_scale = _resolved_icon_scale_for_target(target, draw_cache)

    if _has_enemy_prefix(kind) then
        local min_size, max_size = _enemy_icon_size_limits(kind)
        local marker_size = _scaled_icon_size(base_size, icon_scale, min_size, max_size)
        local base_marker_size = tonumber(visual and visual.size) or bracket_base_size
        local bracket_scale = 1 + (marker_size / math_max(1, base_marker_size) - 1)

        return marker_size, _scaled_icon_size(bracket_base_size, bracket_scale, min_size, max_size)
    end

    return _scaled_icon_size(base_size, icon_scale, 10, 48), _scaled_icon_size(bracket_base_size, icon_scale, 10, 64)
end

local function _is_enemy_kind(kind)
    return _has_enemy_prefix(kind)
end

local function _is_expedition_objective_kind(kind)
    return kind ~= nil and EXPEDITION_OBJECTIVE_KINDS[kind] == true
end

local function _normalized_enemy_marker_mode(value)
    value = tostring(value or "icon_only")

    if value ~= "icon_only" and value ~= "marked_icon" and value ~= "off" then
        value = "icon_only"
    end

    return value
end

--- Returns whether a kind is a boss, drawn with the boss display style.
local function _is_boss_enemy_kind(kind)
    return kind == "enemy_daemonhost"
        or kind == "enemy_monstrosity"
        or kind == "enemy_captain"
        or kind == "enemy_karnak_twin"
        or kind == "enemy_rodin_karnak"
end

--- Returns the display mode of an enemy kind, cached per kind.
-- treturn: string `icon_only`, `marked_icon` or `off`
local function _enemy_marker_mode_for_kind(kind, draw_cache)
    if _is_boss_enemy_kind(kind) then
        return draw_cache and draw_cache.boss_display_style or
            _normalized_enemy_display_style(mod:get("boss_display_style"))
    end

    if draw_cache then
        local cache = draw_cache.enemy_marker_mode_by_kind
        local mode = cache[kind]

        if mode == nil then
            local get_enemy_marker_mode = mod.get_enemy_marker_mode
            mode = get_enemy_marker_mode and get_enemy_marker_mode(mod, kind) or "off"
            mode = _normalized_enemy_marker_mode(mode)
            cache[kind] = mode
        end

        return mode
    end

    local get_enemy_marker_mode = mod.get_enemy_marker_mode
    return _normalized_enemy_marker_mode(get_enemy_marker_mode and get_enemy_marker_mode(mod, kind) or "off")
end

--- Returns the display style of a kind, which decides whether its brackets are drawn.
-- treturn: string
local function _display_style_for_kind(kind, draw_cache)
    if kind == "player_teammate" then
        if draw_cache and draw_cache.player_display_style then
            return draw_cache.player_display_style
        end

        local get_player_display_style = mod.get_player_display_style

        return get_player_display_style and get_player_display_style(mod) or
            _normalized_player_display_style(mod:get("player_display_style"))
    end

    if PLAYER_SMART_TAG_PRESENTATIONS[kind] ~= nil then
        return draw_cache and draw_cache.player_tag_display_style or
            _normalized_enemy_display_style(mod:get("player_tag_display_style"))
    end

    if _is_enemy_kind(kind) then
        return _enemy_marker_mode_for_kind(kind, draw_cache)
    end

    if _is_expedition_objective_kind(kind) then
        return "marked_icon"
    end

    return "icon_only"
end

local function _target_has_ability_outline_mark(target)
    local meta = target and target.meta or nil

    return meta ~= nil and meta.ability_marked == true
end

--- Returns a target's bracket colour; the ability outline colour when marked, otherwise the visual's accent.
local function _target_bracket_color(target, visual)
    local meta = target and target.meta or nil
    local ability_outline_bracket_color = meta and meta.ability_outline_bracket_color or nil

    if ability_outline_bracket_color ~= nil then
        return ability_outline_bracket_color
    end

    return visual and visual.accent_color or nil
end

--- Returns whether brackets are drawn around a target's marker (a marked style or an ability outline).
-- treturn: bool
local function _should_draw_marker_brackets(target, draw_cache)
    local show_ability_marked_enemies = draw_cache and draw_cache.show_ability_marked_enemies or
        (mod.get_show_ability_marked_enemies and mod:get_show_ability_marked_enemies() or false)

    if show_ability_marked_enemies and _target_has_ability_outline_mark(target) then
        return true
    end

    local style = _display_style_for_kind(target and target.kind, draw_cache)
    return style == "marked_icon" or style == "marked_dot"
end

--- Returns the font size of a marker's value text, shrinking for longer numbers.
local function _marker_value_font_size(icon_size, digits)
    local font_size = math_max(10, math_floor(icon_size * 0.52 + 0.5))

    if digits >= 4 then
        font_size = math_max(9, font_size - 3)
    elseif digits >= 3 then
        font_size = math_max(10, font_size - 2)
    end

    return font_size
end

--- Draws a short text next to a marker.
-- `UIRenderer.draw_text` scales the place and the box but not the font size, so the size handed on is
-- multiplied by the render scale, as the game's own text pass does.
-- Anchors are `bottom_right` (default, moved aside for a vertical arrow), `top_right`,
-- `top_center` and `bottom_center`.
-- tab: ui_renderer active UI renderer
-- ?string: value_text text; nothing is drawn when empty
-- number: x marker left edge
-- number: y marker top edge
-- number: z layer offset
-- number: icon_size marker size
-- bool: has_arrow whether the marker shows a vertical arrow
-- ?tab: value_text_color text colour, the configured value text colour when nil
-- ?string: value_text_anchor anchor
-- ?number: value_text_offset_x extra horizontal offset
-- ?number: value_text_offset_y extra vertical offset
-- ?number: alpha_scale share of the colour's opacity to draw with, all of it when nil
-- treturn: ?number left edge of the text's box, nil when nothing is drawn
-- treturn: ?number top edge of that box
-- treturn: ?number right edge of that box
-- treturn: ?number bottom edge of that box
local function _draw_marker_value_text(ui_renderer, value_text, x, y, z, icon_size, has_arrow, value_text_color,
                                       value_text_anchor, value_text_offset_x, value_text_offset_y, alpha_scale)
    if value_text == nil or value_text == "" then
        return
    end

    local digits = string_len(value_text)

    if digits <= 0 then
        return
    end

    local x0 = x or 0
    local y0 = y or 0
    local z0 = z or 0
    local half_icon_size = icon_size * 0.5
    local font_size = _marker_value_font_size(icon_size, digits)
    local arrow_size = math_max(6, math_floor(icon_size * 0.45 + 1))
    local text_box_width = math_max(font_size + 2, math_floor(font_size * (digits * 0.62 + 0.45) + 0.5))
    local text_box_height = font_size + 2
    local anchor = value_text_anchor or "bottom_right"
    local text_x
    local text_y

    if anchor == "top_center" then
        text_x = math_floor(x0 + half_icon_size - text_box_width * 0.5 + 0.5)
        text_y = math_floor(y0 - text_box_height - 2 + 0.5)
    elseif anchor == "top_right" then
        text_x = math_floor(x0 + icon_size - text_box_width * 0.5 + 0.5)
        text_y = math_floor(y0 - text_box_height * 0.5 + 0.5)
    elseif anchor == "bottom_center" then
        text_x = math_floor(x0 + half_icon_size - text_box_width * 0.5 + 0.5)
        text_y = math_floor(y0 + icon_size + 2 + 0.5)
    else
        text_x = math_floor(x0 + icon_size - text_box_width + 0.5)
        text_y = math_floor(y0 + icon_size - text_box_height + 0.5)

        if has_arrow then
            text_x = text_x - math_floor(arrow_size * 0.8 + 0.5)
        end
    end

    text_x = text_x + (value_text_offset_x or 0)
    text_y = text_y + (value_text_offset_y or 0)

    local scratch = _marker_value_text_scratch
    local position = scratch.position
    local size = scratch.size
    local color = scratch.color
    local options = scratch.options

    position[1] = text_x
    position[2] = text_y
    position[3] = math_floor(z0 + 4 + 0.5)

    size[1] = text_box_width
    size[2] = text_box_height

    if value_text_color ~= nil then
        color[1] = value_text_color[1] or 255
        color[2] = value_text_color[2] or 255
        color[3] = value_text_color[3] or 225
        color[4] = value_text_color[4] or 0
    else
        local marker_value_color = _configured_radar_color("marker_value_text", MARKER_VALUE_TEXT_WIDGET_COLOR)

        color[1] = marker_value_color[1]
        color[2] = marker_value_color[2]
        color[3] = marker_value_color[3]
        color[4] = marker_value_color[4]
    end

    if alpha_scale ~= nil then
        color[1] = _scaled_alpha(color[1], alpha_scale)
    end

    table_clear(options)
    UIFonts.get_font_options_by_style(MARKER_VALUE_TEXT_STYLE, options)

    UIRenderer_draw_text(
        ui_renderer,
        value_text,
        math_max(font_size * ui_renderer.scale, 1),
        MARKER_VALUE_TEXT_STYLE.font_type,
        Vector3(position[1], position[2], position[3]),
        size,
        color,
        options
    )

    return text_x, text_y, text_x + text_box_width, text_y + text_box_height
end

--- Returns the overview legend font size for a radar size (14 to 24).
local function _overview_scale_font_size(radar_size)
    local font_size = math_floor((tonumber(radar_size) or 0) * 0.022 + 0.5)

    if font_size < 14 then
        font_size = 14
    elseif font_size > 24 then
        font_size = 24
    end

    return font_size
end

--- Estimates the box a legend text needs.
local function _overview_scale_text_box_size(scale_text, font_size)
    local length = string_len(scale_text or "")
    local width = math_max(font_size + 8, math_floor(font_size * (length * 0.58 + 0.9) + 0.5))
    local height = font_size + 6

    return width, height
end

--- Draws a legend text centred on a point, its font size scaled like a marker's text.
-- treturn: number box width
-- treturn: number box height
local function _draw_overview_scale_text(ui_renderer, scale_text, center_x, center_y, z, font_size, text_color)
    local text_box_width, text_box_height = _overview_scale_text_box_size(scale_text, font_size)
    local scratch = _overview_scale_text_scratch
    local position = scratch.position
    local size = scratch.size
    local color = scratch.color
    local options = scratch.options
    local source_color = text_color or _configured_radar_color("radar_outline", RADAR_OUTLINE_WIDGET_COLOR)

    position[1] = math_floor((center_x or 0) - text_box_width * 0.5 + 0.5)
    position[2] = math_floor((center_y or 0) - text_box_height * 0.5 + 0.5)
    position[3] = math_floor((z or 0) + 0.5)

    size[1] = text_box_width
    size[2] = text_box_height

    color[1] = source_color[1]
    color[2] = source_color[2]
    color[3] = source_color[3]
    color[4] = source_color[4]

    table_clear(options)
    UIFonts.get_font_options_by_style(OVERVIEW_SCALE_TEXT_STYLE, options)

    UIRenderer_draw_text(
        ui_renderer,
        scale_text,
        math_max(font_size * ui_renderer.scale, 1),
        OVERVIEW_SCALE_TEXT_STYLE.font_type,
        Vector3(position[1], position[2], position[3]),
        size,
        color,
        options
    )

    return text_box_width, text_box_height
end

--- Places and rotates one legend arrow icon of the overview scale widget.
local function _apply_overview_scale_icon(style, center_x, center_y, z, icon_size, angle, icon_color)
    local offset = style.offset
    local size = style.size
    local pivot = style.pivot
    local resolved_size = math_max(1, math_floor((tonumber(icon_size) or 0) + 0.5))

    offset[1] = math_floor((tonumber(center_x) or 0) + 0.5) - math_floor(resolved_size * 0.5)
    offset[2] = math_floor((tonumber(center_y) or 0) + 0.5) - math_floor(resolved_size * 0.5)
    offset[3] = math_floor((z or 0) + 0.5)

    size[1] = resolved_size
    size[2] = resolved_size

    pivot[1] = resolved_size * 0.5
    pivot[2] = resolved_size * 0.5
    style.angle = angle or 0
    style.color = icon_color or _configured_radar_color("radar_outline", RADAR_OUTLINE_WIDGET_COLOR)
end

--- Draws the overview scale legends (the range in metres with arrows) below and beside the overview radar.
-- The space each legend takes, its text with both arrows, is noted in the scratch `boxes`.
local function _draw_overview_scale_overlay(self, ui_renderer, x, y, z, radar_size, radar_range)
    if not (mod.is_overview_mode_active and mod:is_overview_mode_active()) or mod:get("show_scale_legends") == false then
        return
    end

    RadarHudWidgets.ensure_overview_scale_widget(self)

    local widget = self._overview_scale_widget
    local content = widget.content
    local scale_text = string_format("%d m", math_max(1, math_floor((tonumber(radar_range) or 0) + 0.5)))
    local font_size = _overview_scale_font_size(radar_size)
    local icon_size = math_max(12, math_floor(font_size * 1.1 + 0.5))
    local gap = math_max(4, math_floor(font_size * 0.35 + 0.5))
    local center_x = x + radar_size * 0.5
    local center_y = y + radar_size * 0.5
    local text_box_width, text_box_height = _overview_scale_text_box_size(scale_text, font_size)
    local outside_gap = math_max(8, math_floor(font_size * 0.45 + 0.5))
    local x_text_center_y = y + radar_size + outside_gap + text_box_height * 0.5
    local y_text_center_x = x - outside_gap - math_max(text_box_width, icon_size) * 0.5
    local legend_color = _overview_scale_text_scratch.color
    local boxes = _overview_scale_text_scratch.boxes
    local arrow_reach = gap + icon_size

    boxes[1] = center_x - text_box_width * 0.5 - arrow_reach - 1
    boxes[2] = x_text_center_y - math_max(text_box_height, icon_size) * 0.5 - 1
    boxes[3] = center_x + text_box_width * 0.5 + arrow_reach + 1
    boxes[4] = x_text_center_y + math_max(text_box_height, icon_size) * 0.5 + 1
    boxes[5] = y_text_center_x - math_max(text_box_width, icon_size) * 0.5 - 1
    boxes[6] = center_y - text_box_height * 0.5 - arrow_reach - 1
    boxes[7] = y_text_center_x + math_max(text_box_width, icon_size) * 0.5 + 1
    boxes[8] = center_y + text_box_height * 0.5 + arrow_reach + 1
    _overview_scale_text_scratch.box_count = 2

    content.normal_zoom_icon = nil

    if _current_radar_style() == "auspex" then
        local zoom_indicator_color = _configured_radar_color("radar_zoom_indicator", RADAR_ZOOM_INDICATOR_WIDGET_COLOR)

        legend_color[1] = zoom_indicator_color[1]
        legend_color[2] = zoom_indicator_color[2]
        legend_color[3] = zoom_indicator_color[3]
        legend_color[4] = zoom_indicator_color[4]
    else
        local legend_indicator_color = _configured_radar_color("radar_legend_indicator",
            RADAR_LEGEND_INDICATOR_WIDGET_COLOR)

        legend_color[1] = legend_indicator_color[1]
        legend_color[2] = legend_indicator_color[2]
        legend_color[3] = legend_indicator_color[3]
        legend_color[4] = legend_indicator_color[4]
    end

    content.overview_scale_x_left_icon = ITEM_VERTICAL_ARROW_UP_ICON
    content.overview_scale_x_right_icon = ITEM_VERTICAL_ARROW_DOWN_ICON
    content.overview_scale_y_top_icon = ITEM_VERTICAL_ARROW_UP_ICON
    content.overview_scale_y_bottom_icon = ITEM_VERTICAL_ARROW_DOWN_ICON

    _apply_overview_scale_icon(
        widget.style.overview_scale_x_left_icon,
        center_x - text_box_width * 0.5 - gap - icon_size * 0.5,
        x_text_center_y,
        z,
        icon_size,
        math_rad(90),
        legend_color
    )
    _apply_overview_scale_icon(
        widget.style.overview_scale_x_right_icon,
        center_x + text_box_width * 0.5 + gap + icon_size * 0.5,
        x_text_center_y,
        z,
        icon_size,
        math_rad(90),
        legend_color
    )
    _apply_overview_scale_icon(
        widget.style.overview_scale_y_top_icon,
        y_text_center_x,
        center_y - text_box_height * 0.5 - gap - icon_size * 0.5,
        z,
        icon_size,
        0,
        legend_color
    )
    _apply_overview_scale_icon(
        widget.style.overview_scale_y_bottom_icon,
        y_text_center_x,
        center_y + text_box_height * 0.5 + gap + icon_size * 0.5,
        z,
        icon_size,
        0,
        legend_color
    )

    UIWidget.draw(widget, ui_renderer)
    _draw_overview_scale_text(ui_renderer, scale_text, center_x, x_text_center_y, z + 1, font_size, legend_color)
    _draw_overview_scale_text(ui_renderer, scale_text, y_text_center_x, center_y, z + 1, font_size, legend_color)
end

--- Converts an ARGB widget colour into an RGBA material colour in 0 to 1.
local function _copy_widget_color_to_material_color(widget_color, material_color)
    material_color[1] = (tonumber(widget_color[2]) or 255) / 255
    material_color[2] = (tonumber(widget_color[3]) or 255) / 255
    material_color[3] = (tonumber(widget_color[4]) or 255) / 255
    material_color[4] = (tonumber(widget_color[1]) or 255) / 255
end

local function _clear_material_color(material_color)
    material_color[1] = 0
    material_color[2] = 0
    material_color[3] = 0
    material_color[4] = 0
end

--- Shows the segmented ring around an Expedition location, one segment per player who marked it.
-- The ring is cleared when no player marked the location. Its opacity is set on every use, so a
-- faded ring never carries over to the next target.
-- tab: widget marker widget
-- ?tab: visual target visual with `marked_player_slots_mask`
-- tab: icon_offset marker icon offset
-- number: icon_size marker size
-- number: icon_z marker icon layer
-- ?number: alpha_scale share of the ring's opacity to draw with, all of it when nil
local function _apply_marker_marked_ring(widget, visual, icon_offset, icon_size, icon_z, alpha_scale)
    local marked_ring_style = widget.style.marked_ring
    local marked_player_slots_mask = tonumber(visual and visual.marked_player_slots_mask)

    if not marked_ring_style or not marked_player_slots_mask or marked_player_slots_mask <= 0 then
        widget.content.marked_ring = nil
        widget.content.marked_ring_slots_mask = nil
        widget.content.marked_ring_size = nil
        return
    end

    local material_values = marked_ring_style.material_values
    local color_field_count = 0

    for player_slot = 1, 4 do
        local slot_mask = PLAYER_SLOT_MASK_BY_SLOT[player_slot]

        if math_floor(marked_player_slots_mask / slot_mask) % 2 == 1 then
            local player_color = PLAYER_BRIGHT_SLOT_COLORS and PLAYER_BRIGHT_SLOT_COLORS[player_slot]

            if player_color then
                color_field_count = color_field_count + 1

                local color_field_name = MARKED_RING_COLOR_FIELD_BY_INDEX[color_field_count]

                _copy_widget_color_to_material_color(player_color, material_values[color_field_name])
            end
        end
    end

    if color_field_count == 0 then
        widget.content.marked_ring = nil
        widget.content.marked_ring_slots_mask = nil
        widget.content.marked_ring_size = nil
        return
    end

    for color_field_index = color_field_count + 1, 4 do
        local color_field_name = MARKED_RING_COLOR_FIELD_BY_INDEX[color_field_index]

        _clear_material_color(material_values[color_field_name])
    end

    local marked_ring_size = math_max(icon_size + 4,
        math_floor(icon_size * EXPEDITION_MARKED_RING_SIZE_RATIO + 0.5))
    local marked_ring_offset = marked_ring_style.offset
    local marked_ring_style_size = marked_ring_style.size

    marked_ring_offset[1] = math_floor(icon_offset[1] + (icon_size - marked_ring_size) * 0.5 + 0.5)
    marked_ring_offset[2] = math_floor(icon_offset[2] + (icon_size - marked_ring_size) * 0.5 + 0.5)
    marked_ring_offset[3] = icon_z - 1
    marked_ring_style_size[1] = marked_ring_size
    marked_ring_style_size[2] = marked_ring_size
    material_values.display_mode = color_field_count
    _style_color_table(marked_ring_style)[1] = _scaled_alpha(255, alpha_scale)

    if widget.content.marked_ring_slots_mask ~= marked_player_slots_mask
        or widget.content.marked_ring_size ~= marked_ring_size then
        widget.dirty = true
    end

    widget.content.marked_ring = EXPEDITION_MARKED_RING_MATERIAL
    widget.content.marked_ring_slots_mask = marked_player_slots_mask
    widget.content.marked_ring_size = marked_ring_size
end

--- Configures a pooled marker widget for one target's visual.
-- Sets every layer's content, and the colour, position and size of each layer the target
-- shows; the base icon or glyph, the backplate, the radius icon, the marked ring, the overlay
-- icon (centred by ratio of the base size, anchored to the bottom right corner, or beside the
-- icon's left edge, vertically centred, in the marker colour when it has none of its own), the
-- title icon and the vertical arrow. A teammate's coherency layers are centred on the icon and drawn
-- below it, by the ratio of their base sizes to the icon's; the flash at the bottom, then the
-- backplate, then the ring, which shares the brackets' layer. An enemy's threat layers are
-- placed the same way, lowered by the visual's `decoration_layer_drop` (its render layer) so they
-- stay below every marker's icon, and a visual's `icon_scale` draws the base icon that much smaller,
-- centred, once every other layer is placed from the full marker box. A visual's fill, which colours
-- what an emblem's art cuts out, is centred on the base icon as it is drawn, by its ratio, one layer
-- below it, so it shrinks with the icon's scale; it takes the share of its opacity the icon is drawn
-- with, so it fades and is pinned with the icon, and is left out under an icon drawn invisible. The
-- flash is only set with the ring; a flash left from an earlier target is never drawn without one,
-- so a marker without a ring skips both. A layer without content keeps its old style, which no
-- draw reads, and is styled again when a target shows it. An enemy pinned by a mastiff is drawn
-- without fill. A target that fades with its height difference draws every
-- layer with that share of its colour's opacity, set on the widget's own colours after they are
-- copied, so the shared colours stay as they are. The widget is marked dirty when its texts or
-- cached sizes change.
-- tab: widget marker widget
-- ?tab: visual target visual
-- number: x marker left edge
-- number: y marker top edge
-- number: z marker icon layer
-- ?tab: target radar target, nil for the centre dot
-- ?number: icon_size drawn marker size
-- ?number: bracket_x bracket left edge, which anchors an enemy's vertical arrow
-- ?number: bracket_y bracket top edge
-- ?number: bracket_size bracket size
-- ?number: radius_icon_size radius icon size
local function _apply_marker_widget(widget, visual, x, y, z, target, icon_size, bracket_x, bracket_y, bracket_size,
                                    radius_icon_size)
    local style = widget.style
    local content = widget.content
    local icon_style = style.icon
    local size = tonumber(icon_size) or _scaled_icon_size(visual and visual.size or 14)
    local radius_icon = visual and visual.radius_icon or nil
    local radius_size = radius_icon and tonumber(radius_icon_size) or nil
    local glyph_icon = visual and visual.glyph or ""
    local plate_icon = visual and visual.plate_icon or nil
    local ring_icon = visual and visual.ring_icon or nil
    local fill_icon = visual and visual.fill_icon or nil
    local overlay_icon = visual and visual.overlay_icon or nil
    local title_icon = visual and visual.title_icon or nil
    local suppress_enemy_fill = target and target.disabled_by_mastiff == true
    local elevation_alpha = target and target.elevation_alpha or nil
    local color = _copy_into_widget_color(_style_color_table(icon_style), visual and visual.color or nil)
    local vertical_state = target and target.vertical_state or nil
    local arrow_icon = nil

    if vertical_state == "up" then
        arrow_icon = ITEM_VERTICAL_ARROW_UP_ICON
    elseif vertical_state == "down" then
        arrow_icon = ITEM_VERTICAL_ARROW_DOWN_ICON
    end

    if suppress_enemy_fill then
        color[1] = 0
    end

    if elevation_alpha ~= nil then
        color[1] = _scaled_alpha(color[1], elevation_alpha)
    end

    if color[1] <= 0 then
        fill_icon = nil
    end

    local value_text = visual and visual.value_text or ""

    if radius_size ~= nil then
        radius_size = math_max(1, math_floor(radius_size + 0.5))
    else
        radius_icon = nil
    end

    if content.radius_icon ~= radius_icon
        or content.radius_icon_size ~= radius_size
        or content.glyph_icon ~= glyph_icon
        or content.value_text ~= value_text then
        widget.dirty = true
    end

    content.radius_icon = radius_icon
    content.radius_icon_size = radius_size
    content.icon = visual and visual.icon or nil
    content.glyph_icon = glyph_icon
    content.plate_icon = plate_icon
    content.ring_icon = ring_icon
    content.fill_icon = fill_icon
    content.overlay_icon = overlay_icon
    content.title_icon = title_icon
    content.arrow_icon = arrow_icon
    content.value_text = value_text

    local icon_offset = icon_style.offset
    local icon_size_tbl = icon_style.size
    local icon_z = math_floor((z or 0) + 0.5)
    local decoration_z = icon_z - (visual and visual.decoration_layer_drop or 0)
    local arrow_anchor_x = nil
    local arrow_anchor_y = nil
    local arrow_anchor_size = nil
    -- Some icon art sits small inside its box, so its presentation raises `size`
    -- to compensate. `arrow_base_size` lets the vertical arrow keep the
    -- proportions it would have at the nominal size instead of scaling with the
    -- inflated box. Nil means the arrow tracks the marker exactly as before.
    local arrow_size_base = visual and tonumber(visual.arrow_base_size) or nil

    icon_offset[1] = math_floor((x or 0) + 0.5)
    icon_offset[2] = math_floor((y or 0) + 0.5)
    icon_offset[3] = icon_z
    icon_size_tbl[1] = size
    icon_size_tbl[2] = size
    icon_style.color = color

    -- An opt-in layer behind the base icon, for markers that want a backplate
    -- under their art. A marker enables it purely by naming a `plate_icon`; kinds
    -- that do not name one -- every enemy marker among them unless its category
    -- shows threat awareness, as an enemy composes its own background into the
    -- base layer instead and moves it here only then -- are drawn exactly as before.
    local plate_icon_style = style.plate_icon

    if plate_icon_style and plate_icon ~= nil and plate_icon ~= "" then
        local plate_base_size = tonumber(visual.plate_base_size)

        if plate_base_size then
            RadarHudWidgets.centre_marker_layer(plate_icon_style, icon_offset[1], icon_offset[2], size,
                plate_base_size, tonumber(visual.background_base_size or visual.size), decoration_z - 2)
        else
            local plate_offset = plate_icon_style.offset
            local plate_size_tbl = plate_icon_style.size

            plate_offset[1] = icon_offset[1]
            plate_offset[2] = icon_offset[2]
            plate_offset[3] = decoration_z - 1
            plate_size_tbl[1] = size
            plate_size_tbl[2] = size
        end

        local plate_color = _copy_into_widget_color(_style_color_table(plate_icon_style), visual.plate_color)

        if elevation_alpha ~= nil then
            plate_color[1] = _scaled_alpha(plate_color[1], elevation_alpha)
        end

        plate_icon_style.color = plate_color
    end

    if ring_icon ~= nil and ring_icon ~= "" then
        local ring_icon_style = style.ring_icon
        local flash_icon = visual.flash_icon
        local layer_base_size = tonumber(visual.background_base_size or visual.size)

        content.flash_icon = flash_icon

        RadarHudWidgets.centre_marker_layer(ring_icon_style, icon_offset[1], icon_offset[2], size,
            tonumber(visual.ring_base_size), layer_base_size, decoration_z - 1)
        local ring_color = _copy_into_widget_color(_style_color_table(ring_icon_style), visual.ring_color)

        if elevation_alpha ~= nil then
            ring_color[1] = _scaled_alpha(ring_color[1], elevation_alpha)
        end

        ring_icon_style.color = ring_color

        if flash_icon ~= nil and flash_icon ~= "" then
            local flash_icon_style = style.flash_icon

            RadarHudWidgets.centre_marker_layer(flash_icon_style, icon_offset[1], icon_offset[2], size,
                tonumber(visual.flash_base_size), layer_base_size, decoration_z - 3)

            local flash_color = _copy_into_widget_color(_style_color_table(flash_icon_style), visual.flash_color)

            if elevation_alpha ~= nil then
                flash_color[1] = _scaled_alpha(flash_color[1], elevation_alpha)
            end

            flash_icon_style.color = flash_color
        end
    end

    local radius_icon_style = style.radius_icon

    if radius_icon_style and radius_icon and radius_size then
        local radius_offset = radius_icon_style.offset
        local radius_size_tbl = radius_icon_style.size

        radius_offset[1] = math_floor(icon_offset[1] + size * 0.5 - radius_size * 0.5 + 0.5)
        radius_offset[2] = math_floor(icon_offset[2] + size * 0.5 - radius_size * 0.5 + 0.5)
        radius_offset[3] = icon_z - 3
        radius_size_tbl[1] = radius_size
        radius_size_tbl[2] = radius_size

        local radius_color = _copy_into_widget_color(
            _style_color_table(radius_icon_style),
            visual and visual.radius_color or visual and visual.color or nil
        )

        if elevation_alpha ~= nil then
            radius_color[1] = _scaled_alpha(radius_color[1], elevation_alpha)
        end

        radius_icon_style.color = radius_color
    end

    local glyph_icon_style = style.glyph_icon

    if glyph_icon_style and glyph_icon ~= "" then
        local glyph_offset = glyph_icon_style.offset
        local glyph_size = glyph_icon_style.size

        glyph_offset[1] = icon_offset[1]
        glyph_offset[2] = icon_offset[2]
        glyph_offset[3] = icon_z
        glyph_size[1] = size
        glyph_size[2] = size
        glyph_icon_style.font_size = size

        local glyph_color = _copy_into_widget_color(glyph_icon_style.text_color, visual.color)

        if elevation_alpha ~= nil then
            glyph_color[1] = _scaled_alpha(glyph_color[1], elevation_alpha)
        end

        glyph_icon_style.text_color = glyph_color
    end

    _apply_marker_marked_ring(widget, visual, icon_offset, size, icon_z, elevation_alpha)

    local arrow_icon_style = arrow_icon and style.arrow_icon or nil
    -- An enemy's vertical arrow sits on its brackets, sized from the overlay when it has one.
    local arrow_follows_enemy = arrow_icon_style ~= nil
        and target ~= nil
        and _is_enemy_kind(target.kind)
        and not _is_boss_enemy_kind(target.kind)

    if arrow_follows_enemy then
        local anchor_size = tonumber(bracket_size)

        if anchor_size and anchor_size > 0 then
            arrow_anchor_x = math_floor((tonumber(bracket_x) or icon_offset[1]) + 0.5)
            arrow_anchor_y = math_floor((tonumber(bracket_y) or icon_offset[2]) + 0.5)
            arrow_anchor_size = math_floor(anchor_size + 0.5)
        end

        arrow_size_base = arrow_size_base or size
    end

    local overlay_icon_style = style.overlay_icon
    local shows_overlay = overlay_icon ~= nil and overlay_icon ~= ""

    if overlay_icon_style and (shows_overlay or arrow_follows_enemy) then
        local overlay_base_size = visual and tonumber(visual.overlay_base_size) or nil
        local background_base_size = visual and tonumber(visual.background_base_size or visual.size) or nil
        -- Kept unrounded: the parity correction below needs to know which way
        -- the rounding went to pick the nearer of the two candidates.
        local exact_overlay_size = nil

        if overlay_base_size and background_base_size and background_base_size > 0 then
            exact_overlay_size = size * (overlay_base_size / background_base_size)
        else
            exact_overlay_size = visual and visual.overlay_size or (size - 2)
        end

        local overlay_size = math_max(4, math_floor(exact_overlay_size + 0.5))

        local overlay_offset = overlay_icon_style.offset
        local overlay_size_tbl = overlay_icon_style.size
        local icon_center_x = icon_offset[1] + math_floor(size * 0.5)
        local icon_center_y = icon_offset[2] + math_floor(size * 0.5)

        if visual and visual.overlay_anchor == "bottom_right" then
            local overlap = math_floor(overlay_size * 0.5 + 1) + 2

            overlay_offset[1] = icon_offset[1] + size - overlap
            overlay_offset[2] = icon_offset[2] + size - overlap
            overlay_offset[3] = icon_z + 3
        else
            -- The frame's centre and the icon's half size are floored
            -- independently, so they only cancel when the two sizes share a
            -- parity: an odd icon inside an even frame -- or the reverse --
            -- lands half a pixel off centre. Nominal sizes that share a parity do
            -- not keep it, because the user's scale is applied to each separately
            -- and about half of the scale values break the match. 120% did (frame 31, icon
            -- 24) while 125% did not (33 and 25), which is what a static offset
            -- could never have fixed.
            --
            -- So the icon is moved to the nearer integer of the frame's own
            -- parity. That costs at most a pixel of size and buys exact centring
            -- at every scale.
            if (overlay_size - size) % 2 ~= 0 then
                -- Whichever of the two neighbours is nearer the exact size,
                -- except at the minimum, where there is only one way to go.
                if exact_overlay_size > overlay_size or overlay_size <= 4 then
                    overlay_size = overlay_size + 1
                else
                    overlay_size = overlay_size - 1
                end
            end

            if visual and visual.overlay_anchor == "center_left" then
                overlay_offset[1] = icon_offset[1] - RadarHudWidgets.marker_side_gap(size, visual.overlay_gap_ratio)
                    - overlay_size
                overlay_offset[2] = icon_center_y - math_floor(overlay_size * 0.5)
                overlay_offset[3] = icon_z + 1
            else
                overlay_offset[1] = icon_center_x - math_floor(overlay_size * 0.5)
                overlay_offset[2] = icon_center_y - math_floor(overlay_size * 0.5)
                overlay_offset[3] = icon_z + 1
            end
        end

        overlay_size_tbl[1] = overlay_size
        overlay_size_tbl[2] = overlay_size

        if shows_overlay then
            local overlay_color = _copy_into_widget_color(_style_color_table(overlay_icon_style), visual.overlay_color,
                visual.overlay_anchor == "center_left" and visual.color or nil)

            if suppress_enemy_fill then
                overlay_color[1] = 0
            end

            if elevation_alpha ~= nil then
                overlay_color[1] = _scaled_alpha(overlay_color[1], elevation_alpha)
            end

            overlay_icon_style.color = overlay_color
        end

        if arrow_follows_enemy and overlay_base_size ~= nil then
            arrow_size_base = overlay_size
        end
    end

    local title_icon_style = style.title_icon

    if title_icon_style and title_icon ~= nil and title_icon ~= "" then
        local title_offset = title_icon_style.offset
        local title_size = title_icon_style.size

        title_offset[1] = icon_offset[1]
        title_offset[2] = icon_offset[2]
        title_offset[3] = icon_z + 2
        title_size[1] = size
        title_size[2] = size

        local title_color = _copy_into_widget_color(_style_color_table(title_icon_style), visual.color)

        if elevation_alpha ~= nil then
            title_color[1] = _scaled_alpha(title_color[1], elevation_alpha)
        end

        title_icon_style.color = title_color
    end

    if arrow_icon_style then
        local arrow_offset = arrow_icon_style.offset
        local arrow_size_tbl = arrow_icon_style.size
        local base_x = arrow_anchor_x or icon_offset[1]
        local base_y = arrow_anchor_y or icon_offset[2]
        local base_size = arrow_anchor_size or size
        local arrow_base = arrow_size_base or base_size
        local arrow_size = math_max(VERTICAL_ARROW_MIN_SIZE,
            math_floor(arrow_base * VERTICAL_ARROW_SIZE_RATIO + 0.5))
        local arrow_centre = arrow_base * VERTICAL_ARROW_CENTRE_RATIO
        -- The arrow anchor box is centred on the marker, so a smaller arrow base
        -- keeps the arrow beside the glyph instead of drifting out to the corner
        -- of an oversized box. With no override this is zero and the placement is
        -- unchanged.
        local inset = (base_size - arrow_base) * 0.5

        arrow_offset[1] = math_floor(base_x + inset + arrow_centre - arrow_size * 0.5 + 0.5)
        arrow_offset[2] = math_floor(base_y + inset + arrow_centre - arrow_size * 0.5 + 0.5)
        arrow_offset[3] = icon_z + 3
        arrow_size_tbl[1] = arrow_size
        arrow_size_tbl[2] = arrow_size

        local arrow_color = _copy_into_widget_color(
            _style_color_table(arrow_icon_style),
            _configured_radar_color("vertical_arrow", VERTICAL_ARROW_WIDGET_COLOR)
        )

        if elevation_alpha ~= nil then
            arrow_color[1] = _scaled_alpha(arrow_color[1], elevation_alpha)
        end

        arrow_icon_style.color = arrow_color
    end

    local icon_scale = visual and visual.icon_scale

    if icon_scale ~= nil then
        local icon_inset = math_floor(size * (1 - icon_scale) * 0.5 + 0.5)

        icon_offset[1] = icon_offset[1] + icon_inset
        icon_offset[2] = icon_offset[2] + icon_inset
        icon_size_tbl[1] = size - icon_inset * 2
        icon_size_tbl[2] = size - icon_inset * 2
    end

    local fill_icon_style = style.fill_icon

    if fill_icon_style and fill_icon ~= nil and fill_icon ~= "" then
        RadarHudWidgets.centre_marker_layer(fill_icon_style, icon_offset[1], icon_offset[2], icon_size_tbl[1],
            tonumber(visual.fill_base_size), tonumber(visual.background_base_size or visual.size), icon_z - 1)

        local fill_color = _copy_into_widget_color(_style_color_table(fill_icon_style), visual.fill_color)

        fill_color[1] = _scaled_alpha(fill_color[1], color[1] / 255)
        fill_icon_style.color = fill_color
    end
end

--- Returns the colour of an Expedition location nobody has marked.
local function _expedition_unmarked_color(target)
    local kind = target and target.kind

    return _configured_marker_color(kind, EXPEDITION_UNMARKED_COLORS[kind] or DEFAULT_EXPEDITION_UNMARKED_COLOR)
end

--- Returns a copy of a visual, one level deep, so per-target changes never touch a shared presentation.
local function _copy_visual(visual)
    if not visual then
        return nil
    end

    local copy = {}

    for key, value in pairs(visual) do
        if type(value) == "table" then
            local value_copy = {}

            for index, item in pairs(value) do
                value_copy[index] = item
            end

            copy[key] = value_copy
        else
            copy[key] = value
        end
    end

    return copy
end

--- Returns whether a kind is a Tech-Remnant pile or a dropped Tech-Remnant.
local function _is_tech_remnant_kind(kind)
    return kind == "material_expeditions_loot" or kind == "material_expeditions_loot_player_drop"
end

--- Returns a Tech-Remnant target's value (a cluster's total when clustered).
local function _tech_remnant_target_value(target)
    local meta = target and target.meta or nil
    local value = meta and tonumber(meta.remnant_cluster_value or meta.remnant_value) or nil

    if value and value > 0 then
        return value
    end

    return nil
end

--- Returns a Tech-Remnant marker size that grows in steps with its value.
local function _tech_remnant_scaled_size(base_size, value)
    local size = tonumber(base_size) or 14
    local amount = tonumber(value) or 0

    if amount <= 10 then
        return size
    elseif amount <= 25 then
        return size + 2
    elseif amount <= 50 then
        return size + 4
    elseif amount <= 75 then
        return size + 6
    elseif amount <= 100 then
        return size + 8
    elseif amount <= 150 then
        return size + 10
    elseif amount <= 200 then
        return size + 12
    end

    return size + 14
end

--- Returns a Tech-Remnant's value as text, when value texts are enabled.
local function _tech_remnant_value_text(target, draw_cache)
    local show_value_text = draw_cache and draw_cache.show_expedition_loot_value_text or
        (mod.get_show_expedition_loot_value_text and mod:get_show_expedition_loot_value_text())

    if not show_value_text then
        return nil
    end

    if not _is_tech_remnant_kind(target and target.kind) then
        return nil
    end

    local value = _tech_remnant_target_value(target)

    if not value or value <= 0 then
        return nil
    end

    return tostring(math_floor(value + 0.5))
end

--- Formats a squared distance as whole metres.
-- ?number: distance_sq_3d squared distance
-- ?string: suffix unit suffix, ` m` when nil
-- treturn: ?string
local function _distance_text_from_squared_distance(distance_sq_3d, suffix)
    distance_sq_3d = tonumber(distance_sq_3d)

    if not distance_sq_3d or distance_sq_3d < 0 then
        return nil
    end

    return math_floor(math_sqrt(distance_sq_3d) + 0.5) .. (suffix or " m")
end

--- Returns a target's unit while it is alive.
local function _target_alive_unit(target)
    local unit = target and target.unit or nil
    local alive = ALIVE

    if unit ~= nil and alive and alive[unit] then
        return unit
    end

    return nil
end

--- Formats a charge count clamped to 0 and its maximum.
local function _clamped_charge_text(charges, max_charges, fallback_max_charges)
    local amount = tonumber(charges)

    if not _is_finite_number(amount) then
        return nil
    end

    local max_amount = tonumber(max_charges)

    if not _is_finite_number(max_amount) then
        max_amount = tonumber(fallback_max_charges) or HEALTH_STATION_MAX_CHARGES
    end

    if max_amount < 0 then
        max_amount = 0
    end

    max_amount = math_floor(max_amount + 0.5)

    if amount < 0 then
        amount = 0
    elseif amount > max_amount then
        amount = max_amount
    end

    return tostring(math_floor(amount + 0.5))
end

--- Reads a medicae station's charges and whether it is unpowered (no charges and no battery).
-- Called through `pcall`.
local function _health_station_charge_state(has_extension, unit)
    local health_station_extension = has_extension(unit, HEALTH_STATION_SYSTEM_NAME)
    local charge_amount = health_station_extension and health_station_extension.charge_amount or nil

    if type(charge_amount) ~= "function" then
        return nil
    end

    local charges = charge_amount(health_station_extension)
    local numeric_charges = tonumber(charges)
    local battery_in_slot = health_station_extension.battery_in_slot
    local is_unpowered = false

    if numeric_charges and numeric_charges <= 0 and type(battery_in_slot) == "function" then
        is_unpowered = battery_in_slot(health_station_extension) == false
    end

    return charges, is_unpowered
end

--- Returns a medicae station's charge text and whether it is unpowered.
local function _health_station_charge_text(target, draw_cache)
    local unit = _target_alive_unit(target)
    local has_extension = draw_cache and draw_cache.script_unit_has_extension or nil

    if not unit or not has_extension then
        return nil
    end

    local ok_charges, charges, is_unpowered = pcall(_health_station_charge_state, has_extension, unit)
    if not ok_charges then
        return nil
    end

    local max_charges = draw_cache and draw_cache.health_station_max_charges or HEALTH_STATION_MAX_CHARGES

    return _clamped_charge_text(charges, max_charges, HEALTH_STATION_MAX_CHARGES), is_unpowered
end

--- Returns a target's lower-case pickup name.
local function _target_pickup_name(target)
    local meta = target and target.meta or nil
    local pickup_name = meta and meta.pickup_name or nil

    if pickup_name ~= nil then
        return string_lower(tostring(pickup_name))
    end

    return nil
end

--- Reads a networked game object field of a unit with the accessors from the draw cache; called through `pcall`.
local function _unit_game_object_field(game_session_manager, unit_spawner_manager, game_session_fn, game_object_id_fn,
                                       game_object_exists, game_object_field, unit, field_name)
    local game_session = game_session_fn(game_session_manager)

    if not game_session then
        return nil
    end

    local game_object_id = game_object_id_fn(unit_spawner_manager, unit)

    if game_object_id == nil then
        return nil
    end

    if game_object_exists and not game_object_exists(game_session, game_object_id) then
        return nil
    end

    return game_object_field(game_session, game_object_id, field_name)
end

--- Reads a networked game object field of a unit, or nil on any failure.
local function _safe_unit_game_object_field(unit, field_name, draw_cache)
    local game_session_manager = draw_cache and draw_cache.game_session_manager or nil
    local unit_spawner_manager = draw_cache and draw_cache.unit_spawner_manager or nil
    local game_session_fn = draw_cache and draw_cache.game_session_fn or nil
    local game_object_id_fn = draw_cache and draw_cache.game_object_id_fn or nil
    local game_object_field = draw_cache and draw_cache.game_object_field or nil
    local game_object_exists = draw_cache and draw_cache.game_object_exists or nil

    if not unit or not field_name or not game_session_fn or not game_object_id_fn or not game_object_field then
        return nil
    end

    local ok_field, value = pcall(_unit_game_object_field, game_session_manager, unit_spawner_manager,
        game_session_fn, game_object_id_fn, game_object_exists, game_object_field, unit, field_name)

    return ok_field and value or nil
end

--- Returns a deployed ammo crate's remaining charges as text.
local function _ammo_cache_deployable_charge_text(target, draw_cache)
    local pickup_name = _target_pickup_name(target)

    if pickup_name ~= nil and pickup_name ~= AMMO_CACHE_DEPLOYABLE_PICKUP_NAME then
        return nil
    end

    local unit = _target_alive_unit(target)
    local charges = unit and _safe_unit_game_object_field(unit, GAME_OBJECT_FIELD_CHARGES, draw_cache) or nil

    return _clamped_charge_text(charges, AMMO_CACHE_DEPLOYABLE_MAX_CHARGES, AMMO_CACHE_DEPLOYABLE_MAX_CHARGES)
end

--- Returns the charge text of a medicae station or deployed ammo crate, when its option is enabled.
-- treturn: ?string charge text
-- treturn: ?bool whether a medicae station is unpowered
local function _resource_charge_text(target, draw_cache)
    local kind = target and target.kind or nil

    if kind == "medicae_station" then
        if draw_cache and draw_cache.show_medicae_station_charges == false then
            return nil
        end

        return _health_station_charge_text(target, draw_cache)
    elseif kind == "pickup_ammo_cache_deployable" then
        if draw_cache and draw_cache.show_ammo_crate_deployable_charges == false then
            return nil
        end

        return _ammo_cache_deployable_charge_text(target, draw_cache)
    end

    return nil
end

--- Returns whether a kind has nearby highlights enabled, cached per kind.
local function _cached_nearby_highlight_enabled(kind, draw_cache)
    if kind == nil then
        return false
    end

    local cache = draw_cache and draw_cache.nearby_highlight_enabled_by_kind or nil

    if cache then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end
    end

    local enabled = mod.is_nearby_highlight_enabled_for_kind and mod:is_nearby_highlight_enabled_for_kind(kind) or false

    if cache then
        cache[kind] = enabled
    end

    return enabled
end

--- Returns whether a kind shows nearby highlight distance text on the radar, cached per kind.
local function _cached_nearby_highlight_distance_text_enabled(kind, draw_cache)
    if kind == nil then
        return false
    end

    local cache = draw_cache and draw_cache.nearby_highlight_distance_text_enabled_by_kind or nil

    if cache then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end
    end

    local enabled = mod.is_nearby_highlight_distance_text_enabled_for_kind and
        mod:is_nearby_highlight_distance_text_enabled_for_kind(kind) or false

    if cache then
        cache[kind] = enabled
    end

    return enabled
end

--- Returns the distance text drawn above an on-screen highlight bracket, within the highlight range.
local function _screen_nearby_highlight_item_distance_text(target, draw_cache)
    local show_distance_text = draw_cache and draw_cache.show_nearby_highlight_distance_text_on_screen or false

    if not show_distance_text then
        return nil
    end

    local kind = target and target.kind or nil

    if not _cached_nearby_highlight_enabled(kind, draw_cache) then
        return nil
    end

    local distance_sq_3d = target and tonumber(target.distance_sq_3d) or nil
    local max_distance_sq = draw_cache and tonumber(draw_cache.nearby_highlight_range_sq) or nil

    if not distance_sq_3d or distance_sq_3d < 0 then
        return nil
    end

    if max_distance_sq and distance_sq_3d > max_distance_sq then
        return nil
    end

    return _distance_text_from_squared_distance(distance_sq_3d, "m")
end

--- Returns the nearby highlight distance text drawn under a radar marker.
local function _radar_nearby_highlight_item_distance_text(target, draw_cache)
    local kind = target and target.kind or nil

    if not _cached_nearby_highlight_distance_text_enabled(kind, draw_cache) then
        return nil
    end

    return _distance_text_from_squared_distance(target and target.distance_sq_3d, "m")
end

--- Returns whether a kind can show the boss distance text.
local function _is_boss_distance_text_kind(kind)
    return kind == "enemy_monstrosity"
        or kind == "enemy_captain"
        or kind == "enemy_karnak_twin"
        or kind == "enemy_rodin_karnak"
end

--- Distance texts of bosses, player tags, Expedition locations and icon/distance markers, each gated by its setting.
local function _boss_distance_text(target, draw_cache)
    local show_distance_text = draw_cache and draw_cache.show_boss_distance_text or
        (mod:get("show_boss_distance_text") == true)

    if not show_distance_text or not _is_boss_distance_text_kind(target and target.kind) then
        return nil
    end

    return _distance_text_from_squared_distance(target and target.distance_sq_3d, " m")
end

local function _player_smart_tag_distance_text(target, draw_cache)
    local show_distance_text = draw_cache and draw_cache.show_player_tag_distance_text or
        (mod:get("show_player_tag_distance_text") == true)
    local kind = target and target.kind or nil

    if not show_distance_text or PLAYER_SMART_TAG_PRESENTATIONS[kind] == nil then
        return nil
    end

    return _distance_text_from_squared_distance(target and target.distance_sq_3d, " m")
end

--- Returns the display mode of an Expedition location kind, cached per kind.
local function _cached_expedition_marker_display_mode(kind, draw_cache)
    if kind == nil then
        return nil
    end

    local cache = draw_cache and draw_cache.expedition_marker_display_mode_by_kind or nil

    if cache then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end
    end

    local get_expedition_marker_display_mode = mod.get_expedition_marker_display_mode
    local mode = get_expedition_marker_display_mode and get_expedition_marker_display_mode(mod, kind) or nil

    if cache then
        cache[kind] = mode or false
    end

    return mode
end

local function _expedition_marker_distance_text(target, draw_cache)
    local kind = target and target.kind or nil

    if not _is_expedition_objective_kind(kind) then
        return nil
    end

    if _cached_expedition_marker_display_mode(kind, draw_cache) ~= "icon_distance" then
        return nil
    end

    return _distance_text_from_squared_distance(target and target.distance_sq_3d, " m")
end

--- Returns the icon/distance display mode of a kind, cached per kind.
local function _cached_icon_distance_marker_display_mode(kind, draw_cache)
    if kind == nil then
        return nil
    end

    local cache = draw_cache and draw_cache.icon_distance_marker_display_mode_by_kind or nil

    if cache then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end
    end

    local get_icon_distance_marker_display_mode = mod.get_icon_distance_marker_display_mode
    local mode = get_icon_distance_marker_display_mode and get_icon_distance_marker_display_mode(mod, kind) or nil

    if cache then
        cache[kind] = mode or false
    end

    return mode
end

--- Returns Respawn Rewind's run-back offset of a target, when it is wanted and available.
-- The offset says how far the team stands from the respawn threshold, which is not the
-- player's distance to the marker, so it replaces that distance rather than joining it.
-- The marker's own dropdown still decides whether it carries any text, so `icon_only` stays
-- icon only; this setting only chooses which number the text is. The `Hold back` fallback label
-- carries no offset, and then the normal distance is drawn.
-- tab: target radar target
-- ?tab: draw_cache draw cache
-- treturn: ?string
local function _respawn_runback_offset_text(target, draw_cache)
    local kind = target and target.kind or nil

    if kind ~= "respawn_runback"
        or _cached_icon_distance_marker_display_mode(kind, draw_cache) ~= "icon_distance" then
        return nil
    end

    -- Defaults to on, so a missing draw cache value may not fall through to the setting: the
    -- cache saying `false` would be overruled by a setting that has never been written.
    local show_offset = draw_cache ~= nil and draw_cache.show_respawn_runback_offset or
        (draw_cache == nil and mod:get("show_respawn_runback_offset") ~= false)

    if not show_offset then
        return nil
    end

    local meta = target.meta

    return meta and meta.respawn_offset_text or nil
end

local function _icon_distance_marker_distance_text(target, draw_cache)
    local kind = target and target.kind or nil

    if _cached_icon_distance_marker_display_mode(kind, draw_cache) ~= "icon_distance" then
        return nil
    end

    return _distance_text_from_squared_distance(target and target.distance_sq_3d, " m")
end

--- Adds the per-target parts of a visual; Tech-Remnant sizes and values, charges, and distance texts.
-- The first applicable override wins. The shared visual is copied before anything is
-- changed and returned unchanged when nothing applies.
-- tab: target radar target
-- ?tab: visual base visual
-- tab: draw_cache draw cache
-- treturn: ?tab visual to draw
local function _apply_target_specific_visual_overrides(target, visual, draw_cache)
    if not visual then
        return nil
    end

    local kind = target and target.kind

    if _is_tech_remnant_kind(kind) then
        local mode = draw_cache and draw_cache.expedition_loot_marker_mode or
            (mod.get_expedition_loot_marker_mode and mod:get_expedition_loot_marker_mode() or "default")
        local meta = target and target.meta or nil
        local base_size = visual.size or 14
        local should_scale = mode == "scaled" or (meta and meta.is_tech_remnant_cluster == true) or false
        local scaled_size = should_scale and _tech_remnant_scaled_size(base_size, _tech_remnant_target_value(target)) or
            base_size
        local value_text = _tech_remnant_value_text(target, draw_cache)
        local radar_distance_text = _radar_nearby_highlight_item_distance_text(target, draw_cache)

        if scaled_size == base_size and value_text == nil and visual.value_text == nil and radar_distance_text == nil then
            return visual
        end

        local result = _copy_visual(visual)

        if should_scale then
            result.size = scaled_size
        end

        result.value_text = value_text
        result.value_text_color = value_text ~= nil and
            _configured_radar_color("marker_value_text", MARKER_VALUE_TEXT_WIDGET_COLOR) or nil

        if radar_distance_text ~= nil then
            result.secondary_value_text = radar_distance_text
            result.secondary_value_text_color = _configured_radar_color("marker_distance_text",
                BOSS_DISTANCE_TEXT_WIDGET_COLOR)
            result.secondary_value_text_anchor = "bottom_center"
            result.secondary_value_text_offset_y = -3
        end

        return result
    end

    local resource_charge_text, resource_unpowered = _resource_charge_text(target, draw_cache)

    if resource_charge_text ~= nil then
        local result = _copy_visual(visual)
        local radar_distance_text = _radar_nearby_highlight_item_distance_text(target, draw_cache)
        local marker_value_text_color = draw_cache and draw_cache.marker_value_text_color or
            _configured_radar_color("marker_value_text", MARKER_VALUE_TEXT_WIDGET_COLOR)
        local marker_distance_text_color = draw_cache and draw_cache.marker_distance_text_color or
            _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)

        if kind == "medicae_station" and resource_unpowered == true then
            result.color = UNPOWERED_MEDICAE_STATION_WIDGET_COLOR

            if radar_distance_text ~= nil then
                result.value_text = radar_distance_text
                result.value_text_color = marker_distance_text_color
                result.value_text_anchor = "bottom_center"
                result.value_text_offset_y = -3
            end

            return result
        end

        result.value_text = resource_charge_text
        result.value_text_color = marker_value_text_color
        result.value_text_anchor = "top_right"

        if radar_distance_text ~= nil then
            result.secondary_value_text = radar_distance_text
            result.secondary_value_text_color = marker_distance_text_color
            result.secondary_value_text_anchor = "bottom_center"
            result.secondary_value_text_offset_y = -3
        end

        return result
    end

    local player_smart_tag_distance_text = _player_smart_tag_distance_text(target, draw_cache)

    if player_smart_tag_distance_text ~= nil then
        local result = _copy_visual(visual)
        result.value_text = player_smart_tag_distance_text
        result.value_text_color = _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)
        result.value_text_anchor = "bottom_center"
        result.value_text_offset_x = 3
        result.value_text_offset_y = -3

        return result
    end

    local boss_distance_text = _boss_distance_text(target, draw_cache)

    if boss_distance_text ~= nil then
        local result = _copy_visual(visual)
        result.value_text = boss_distance_text
        result.value_text_color = _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)
        result.value_text_anchor = "bottom_center"
        result.value_text_offset_x = 3
        result.value_text_offset_y = -3

        return result
    end

    local expedition_marker_distance_text = _expedition_marker_distance_text(target, draw_cache)

    if expedition_marker_distance_text ~= nil then
        local result = _copy_visual(visual)
        result.value_text = expedition_marker_distance_text
        result.value_text_color = _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)
        result.value_text_anchor = "bottom_center"
        result.value_text_offset_x = 3
        result.value_text_offset_y = -3

        return result
    end

    local respawn_runback_offset_text = _respawn_runback_offset_text(target, draw_cache)

    if respawn_runback_offset_text ~= nil then
        local result = _copy_visual(visual)
        result.value_text = respawn_runback_offset_text
        result.value_text_color = _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)
        result.value_text_anchor = "bottom_center"
        result.value_text_offset_x = 3
        result.value_text_offset_y = -3

        return result
    end

    local icon_distance_marker_distance_text = _icon_distance_marker_distance_text(target, draw_cache)

    if icon_distance_marker_distance_text ~= nil then
        local result = _copy_visual(visual)
        result.value_text = icon_distance_marker_distance_text
        result.value_text_color = _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)
        result.value_text_anchor = "bottom_center"
        result.value_text_offset_x = 3
        result.value_text_offset_y = -3

        return result
    end

    if visual.value_text ~= nil then
        return visual
    end

    local nearby_highlight_distance_text = _radar_nearby_highlight_item_distance_text(target, draw_cache)

    if nearby_highlight_distance_text == nil then
        return visual
    end

    local result = _copy_visual(visual)
    result.value_text = nearby_highlight_distance_text
    result.value_text_color = _configured_radar_color("marker_distance_text", BOSS_DISTANCE_TEXT_WIDGET_COLOR)
    result.value_text_anchor = "bottom_center"
    result.value_text_offset_y = -3

    return result
end

--- Returns the configured colour of the backplate behind objective frames.
local function _configured_objective_background_color(fallback)
    local get_color = mod.get_mission_objective_background_color

    return get_color and get_color(mod) or fallback
end

--- Returns the configured colour of the objective frame.
local function _configured_objective_frame_color(fallback)
    local get_color = mod.get_mission_objective_frame_color

    return get_color and get_color(mod) or fallback
end

--- Returns the artwork dropdown mode of a kind, cached per kind.
-- treturn: string|bool mode, or a false/nil value for kinds without the dropdown
local function _artwork_mode(kind, draw_cache)
    local mode = nil

    if draw_cache then
        mode = draw_cache.marker_display_mode_by_kind[kind]

        if mode == nil then
            local get_marker_display_mode = mod.get_marker_display_mode
            mode = get_marker_display_mode and get_marker_display_mode(mod, kind) or false
            draw_cache.marker_display_mode_by_kind[kind] = mode
        end
    else
        local get_marker_display_mode = mod.get_marker_display_mode
        mode = get_marker_display_mode and get_marker_display_mode(mod, kind) or nil
    end

    return mode
end

--- Returns the plain icon presentation of a kind set to `icon`, recoloured with its marker colour.
local function _artwork_mode_icon_visual(kind, draw_cache)
    local mode = _artwork_mode(kind, draw_cache)

    if mode ~= "icon" then
        return nil
    end

    local visual = ARTWORK_MODE_ICON_PRESENTATIONS[kind]

    if visual ~= nil then
        visual.color = _configured_marker_color(kind, visual.color)
    end

    return visual
end

--- Returns the live event artwork of a target's pickup size, or its kind's fallback artwork.
-- tab: artwork entry of `LIVE_EVENT_ARTWORK_BY_KIND`
-- tab: target radar target
-- treturn: tab presentation
local function _live_event_artwork_presentation(artwork, target)
    local meta = target and target.meta or nil
    local pickup_name = meta and meta.pickup_name or nil

    return (pickup_name and artwork.by_pickup_name[pickup_name]) or artwork.fallback
end

--- Builds the visual of an Expedition location.
-- Coloured by the marking player, with the marked ring when several players marked it, or in
-- the kind's unmarked colour.
local function _expedition_objective_visual(target, draw_cache)
    local meta = target and target.meta or nil
    local marked_by_player_slot = meta and meta.marked_by_player_slot or nil
    local marked_player_slots_mask = PLAYER_BRIGHT_SLOT_COLORS and
        tonumber(meta and meta.marked_player_slots_mask or nil) or nil
    local player_slot = tonumber(marked_by_player_slot)
    local slot_colors = draw_cache and draw_cache.slot_colors or (UISettings and UISettings.player_slot_colors)
    local player_color = player_slot and slot_colors and slot_colors[player_slot] or nil
    local default_color = _expedition_unmarked_color(target)
    local widget_color = _any_to_widget_color(player_color, default_color)

    local accent_color = nil
    local icon = nil

    if target and target.kind == "expedition_loot_converter" then
        icon = meta and meta.objective_icon or DEFAULT_INTERACTION_ICON
    else
        local interaction_icon = meta and meta.interaction_icon or nil
        icon = interaction_icon

        if icon == nil or icon == DEFAULT_INTERACTION_ICON then
            icon = meta and meta.objective_icon or DEFAULT_INTERACTION_ICON
        end
    end

    if player_slot and not marked_player_slots_mask then
        accent_color = _with_alpha_widget(player_color or widget_color, 180)
    end

    return {
        icon = icon,
        title_icon = meta and meta.objective_title_icon or nil,
        color = widget_color,
        accent_color = accent_color,
        marked_player_slots_mask = marked_player_slots_mask,
        size = 15,
    }
end

--- Returns whether two colour arrays are equal.
local function _same_widget_color(a, b)
    if a == b then
        return true
    end

    if not a or not b then
        return false
    end

    return a[1] == b[1]
        and a[2] == b[2]
        and a[3] == b[3]
        and a[4] == b[4]
end

--- Builds the visual of an enemy from its radar definition, cached per kind.
-- Enemies with a background compose the background as the base icon and their icon as the
-- overlay; hordes and definitions whose icon and background are identical draw one icon. Enemies
-- with a background also get brackets, in the enemy bracket colour.
-- treturn: ?tab visual, nil for kinds without a definition
local function _enemy_radar_visual(target, draw_cache)
    local kind = target and target.kind
    local cache = draw_cache and draw_cache.enemy_visual_by_kind or nil

    if cache and kind ~= nil then
        local cached = cache[kind]

        if cached ~= nil then
            return cached
        end
    end

    local get_enemy_radar_definition = mod.get_enemy_radar_definition
    local definition = get_enemy_radar_definition and get_enemy_radar_definition(mod, kind)

    if not definition then
        return nil
    end

    local definition_size = tonumber(definition.size)
    local background_size = tonumber(definition.background_size) or definition_size or 10
    local icon_size = tonumber(definition.icon_size) or definition_size or background_size
    local bracket_size = tonumber(definition.bracket_size)
    local icon = definition.icon
    local icon_color = _any_to_widget_color(_configured_enemy_icon_color(kind, definition.icon_color))
    local background_icon = definition.background_icon
    local background_color = definition.background_color and
        _any_to_widget_color(_configured_enemy_background_color(kind, definition.background_color)) or nil
    local configured_bracket_color = background_color and _configured_radar_color("enemy_bracket_marker") or nil
    -- Brackets have a colour of their own, opacity included. Without the colour runtime they keep
    -- the look they had before, the background colour at a fixed opacity.
    local bracket_color = configured_bracket_color and _any_to_widget_color(configured_bracket_color)
        or background_color and _with_alpha_widget(background_color, 180) or nil
    local should_compose = definition.category ~= "horde"
        and background_icon ~= nil
        and background_color ~= nil
        and icon ~= nil
    local visual = nil

    if should_compose
        and background_icon == icon
        and _same_widget_color(background_color, icon_color)
        and background_size == icon_size then
        should_compose = false
    end

    if should_compose then
        visual = {
            icon = background_icon,
            color = background_color,
            overlay_icon = icon,
            overlay_color = icon_color,
            background_base_size = background_size,
            overlay_base_size = icon_size,
            bracket_base_size = bracket_size or background_size,
            accent_color = bracket_color,
            size = background_size,
        }
    else
        visual = {
            icon = icon or background_icon or DEFAULT_INTERACTION_ICON,
            color = icon_color or background_color or WHITE_WIDGET_COLOR,
            accent_color = bracket_color,
            bracket_base_size = bracket_size or icon_size,
            size = icon_size,
        }
    end

    if cache and kind ~= nil then
        cache[kind] = visual
    end

    return visual
end

--- Builds the visual of a player location tag, coloured by the tagging player where the tag uses player colours.
local function _player_smart_tag_visual(target, draw_cache)
    local kind = target and target.kind
    local presentation = kind and PLAYER_SMART_TAG_PRESENTATIONS[kind] or nil

    if not presentation then
        return nil
    end

    local widget_color = presentation.color
    local accent_color = presentation.accent_color

    if presentation.use_player_color then
        local meta = target and target.meta or nil
        local player_slot = tonumber(meta and (meta.marked_by_player_slot or meta.player_slot) or nil)
        local slot_colors = draw_cache and draw_cache.slot_colors or (UISettings and UISettings.player_slot_colors)
        local player_color = player_slot and slot_colors and slot_colors[player_slot] or nil

        widget_color = _any_to_widget_color(player_color, WHITE_WIDGET_COLOR)
        accent_color = _with_alpha_widget(player_color or widget_color, 180)
    else
        widget_color = _any_to_widget_color(widget_color, WHITE_WIDGET_COLOR)
        accent_color = accent_color and _any_to_widget_color(accent_color) or nil
    end

    return {
        icon = presentation.icon,
        color = widget_color,
        accent_color = accent_color,
        size = presentation.size or 14,
    }
end

--- Returns the coherency look of a teammate or mastiff marker, kept and refilled per unit.
-- The marker sits on the coherency backplate in its player colour, lightened where it would not
-- read on it and kept per player slot until the next draw cache refresh, inside a frame in that
-- colour while in coherency and in the configured frame colour while not. A change between
-- frames close together starts a short flash, so a unit seen for the first time, or back on the
-- radar after a while, does not flash. The flash takes the gained colour and grows outward when
-- coherency is gained, and takes the lost colour and shrinks inward when it is lost, so the
-- direction reads without telling the colours apart.
-- tab: target radar target
-- tab: draw_cache draw cache
-- ?string: icon icon material
-- ?string: glyph icon glyph
-- ?tab: player_color player colour
-- number: size icon size
-- bool: in_coherency whether the unit is in coherency with the local player
-- ?tab: color_by_slot readable colour per player slot
-- treturn: tab visual
local function _coherency_marker_visual(target, draw_cache, icon, glyph, player_color, size, in_coherency,
                                        color_by_slot)
    local meta = target.meta or nil
    local backplate_color = draw_cache and draw_cache.teammate_backplate_color
        or _configured_radar_color("player_teammate_backplate")
        or RadarColorSettings.default_color("player_teammate_backplate")
    local frame_color = draw_cache and draw_cache.teammate_frame_color
        or _configured_radar_color("player_teammate_frame")
        or RadarColorSettings.default_color("player_teammate_frame")
    local color_generation = draw_cache and draw_cache.teammate_color_generation or nil
    local player_slot = meta and tonumber(meta.player_slot) or nil
    local slot_key = player_slot or 0
    local readable_entry = color_by_slot and color_by_slot[slot_key] or nil
    local readable_color = readable_entry and readable_entry.color or nil

    if readable_color == nil or readable_entry.generation ~= color_generation then
        readable_color = RadarColorSettings.readable_on(player_color or WHITE_WIDGET_COLOR, backplate_color, 3,
            readable_color)

        if readable_entry ~= nil then
            readable_entry.generation = color_generation
        elseif color_by_slot then
            color_by_slot[slot_key] = {
                color = readable_color,
                generation = color_generation,
            }
        end
    end

    local flash_color = nil
    local flash_base_size = nil
    local now = draw_cache and draw_cache.draw_t or nil
    local state_by_unit = draw_cache and draw_cache.coherency_state_by_unit or nil
    local unit = target.unit
    local state = nil

    if now ~= nil and state_by_unit ~= nil and unit ~= nil then
        state = state_by_unit[unit]

        if state == nil then
            state = {
                in_coherency = in_coherency,
                seen_t = now,
                changed_t = nil,
                flash_color = { 0, 255, 255, 255 },
                accent_color = { 180, 255, 255, 255 },
                visual = {
                    icon = icon,
                    glyph = glyph,
                    color = readable_color,
                    accent_color = nil,
                    size = size,
                    plate_icon = PLAYER_STATE_ICONS.coherency_backplate,
                    plate_color = backplate_color,
                    plate_base_size = size * 2,
                    ring_icon = PLAYER_STATE_ICONS.coherency_ring,
                    ring_color = frame_color,
                    ring_base_size = size * 2,
                    flash_icon = nil,
                    flash_color = nil,
                    flash_base_size = nil,
                },
            }
            state_by_unit[unit] = state
        else
            if state.in_coherency ~= in_coherency and now - state.seen_t < 0.5 then
                state.changed_t = now
            end

            state.in_coherency = in_coherency
            state.seen_t = now
        end

        local changed_t = state.changed_t
        local progress = changed_t and (now - changed_t) / 0.8 or 1

        if progress >= 0 and progress < 1 then
            local configured_flash_color = in_coherency and draw_cache.coherency_gained_flash_color
                or not in_coherency and draw_cache.coherency_lost_flash_color
                or WHITE_WIDGET_COLOR

            flash_color = state.flash_color
            flash_color[1] = math_floor((configured_flash_color[1] or 255) * math.sin(progress * math.pi) + 0.5)
            flash_color[2] = configured_flash_color[2] or 255
            flash_color[3] = configured_flash_color[3] or 255
            flash_color[4] = configured_flash_color[4] or 255

            if in_coherency then
                flash_base_size = size * (2 + 0.5 * progress)
            else
                flash_base_size = size * (2.5 - 0.5 * progress)
            end
        end
    end

    local visual = state and state.visual or {}
    local accent_color = _copy_into_widget_color(state and state.accent_color or {}, player_color)

    accent_color[1] = 180
    visual.icon = icon
    visual.glyph = glyph
    visual.color = readable_color
    visual.accent_color = accent_color
    visual.size = size
    visual.plate_icon = PLAYER_STATE_ICONS.coherency_backplate
    visual.plate_color = backplate_color
    visual.plate_base_size = size * 2
    visual.ring_icon = PLAYER_STATE_ICONS.coherency_ring
    visual.ring_color = in_coherency and readable_color or frame_color
    visual.ring_base_size = size * 2
    visual.flash_icon = flash_color and PLAYER_STATE_ICONS.coherency_flash or nil
    visual.flash_color = flash_color
    visual.flash_base_size = flash_base_size

    return visual
end

--- Returns the threat awareness look of an enemy marker, kept and refilled per unit.
-- The enemy sits on the threat backplate inside the threat frame, both twice the marker's visible
-- size (its bracket size), so the frame wraps the marker inside its brackets and the backplate
-- fills the frame. The visible size, not the marker's box, because an enemy's background disc
-- covers well under half of its texture box. An enemy composed of a background and its icon as
-- the overlay trades that disc for the backplate in its background colour, so its own plate takes
-- the frame's shape; bosses and hordes, which have no background, keep their one icon on the
-- shared backplate colour. The rest of the enemy's look stays as it is. An icon whose art fills
-- its whole box, the emblems of some bosses, is drawn by its presentation's `threat_icon_scale`
-- so it clears the frame as the other icons do. The frame takes the
-- targeting colour while the enemy targets the Radar player, and the neutral colour while it
-- targets someone else, nobody, or a target that cannot be read. An enemy seen targeting someone
-- else or nobody that then targets the Radar player, between frames close together, starts a
-- short flash that grows outward; a unit seen for the first time, back on the radar after a
-- while, coming from a target that could not be read, or seen anew for a new Radar player (whose
-- state table starts empty) does not flash, and a flash ends once the enemy turns away. The three
-- layers sit below every marker's icon, whatever the enemy's render layer. An enemy a Cyber Mastiff
-- pins is left as it is drawn without threat awareness, its fill suppressed for the mastiff drawn
-- over it, so the mastiff's own coherency frame and facing chevron cross nothing; its state is left
-- as it was, so once freed it is seen like an enemy back on the radar. Each frame the fields of
-- the visual it decorates, per-target texts included, are copied by name into the unit's own
-- table, so shared visuals are never changed and drawing allocates nothing.
-- tab: target radar target with a `threat_state`
-- ?tab: draw_cache draw cache
-- tab: base_visual the enemy's visual as it is drawn without threat awareness
-- treturn: tab visual
local function _enemy_threat_visual(target, draw_cache, base_visual)
    if draw_cache == nil or target.disabled_by_mastiff == true then
        return base_visual
    end

    local targeting = target.threat_state == "targeting_source"
    local size = base_visual.size or 14
    local extent = base_visual.bracket_base_size or size
    local own_background = base_visual.overlay_icon ~= nil
    local now = draw_cache.draw_t
    local state_by_unit = draw_cache.threat_state_by_unit
    local unit = target.unit
    local state = nil
    local flash_color = nil
    local flash_base_size = nil

    if now ~= nil and state_by_unit ~= nil and unit ~= nil then
        state = state_by_unit[unit]

        if state == nil then
            state = {
                threat_state = target.threat_state,
                seen_t = now,
                changed_t = nil,
                flash_color = { 0, 255, 255, 255 },
                visual = {
                    icon = nil,
                    color = nil,
                    overlay_icon = nil,
                    overlay_color = nil,
                    fill_icon = nil,
                    fill_color = nil,
                    fill_base_size = nil,
                    background_base_size = nil,
                    overlay_base_size = nil,
                    bracket_base_size = nil,
                    accent_color = nil,
                    size = size,
                    icon_scale = nil,
                    value_text = nil,
                    value_text_color = nil,
                    value_text_anchor = nil,
                    value_text_offset_x = nil,
                    value_text_offset_y = nil,
                    secondary_value_text = nil,
                    secondary_value_text_color = nil,
                    secondary_value_text_anchor = nil,
                    secondary_value_text_offset_x = nil,
                    secondary_value_text_offset_y = nil,
                    plate_icon = nil,
                    plate_color = nil,
                    plate_base_size = nil,
                    ring_icon = ENEMY_THREAT_ICONS.frame,
                    ring_color = nil,
                    ring_base_size = nil,
                    flash_icon = nil,
                    flash_color = nil,
                    flash_base_size = nil,
                    decoration_layer_drop = 0,
                },
            }
            state_by_unit[unit] = state
        else
            if not targeting then
                state.changed_t = nil
            elseif state.threat_state == "not_targeting_source" and now - state.seen_t < 0.5 then
                state.changed_t = now
            end

            state.threat_state = target.threat_state
            state.seen_t = now
        end

        local changed_t = state.changed_t
        local progress = changed_t and (now - changed_t) / 0.8 or 1

        if progress >= 0 and progress < 1 then
            local configured_flash_color = draw_cache.enemy_threat_acquisition_flash_color or WHITE_WIDGET_COLOR

            flash_color = state.flash_color
            flash_color[1] = math_floor((configured_flash_color[1] or 255) * math.sin(progress * math.pi) + 0.5)
            flash_color[2] = configured_flash_color[2] or 255
            flash_color[3] = configured_flash_color[3] or 255
            flash_color[4] = configured_flash_color[4] or 255
            flash_base_size = extent * (2 + 0.5 * progress)
        end
    end

    local visual = state and state.visual or {}

    visual.icon = not own_background and base_visual.icon or nil
    visual.color = base_visual.color
    visual.overlay_icon = base_visual.overlay_icon
    visual.overlay_color = base_visual.overlay_color
    visual.fill_icon = base_visual.fill_icon
    visual.fill_color = base_visual.fill_color
    visual.fill_base_size = base_visual.fill_base_size
    visual.background_base_size = base_visual.background_base_size
    visual.overlay_base_size = base_visual.overlay_base_size
    visual.bracket_base_size = base_visual.bracket_base_size
    visual.accent_color = base_visual.accent_color
    visual.size = size
    visual.icon_scale = base_visual.threat_icon_scale
    visual.value_text = base_visual.value_text
    visual.value_text_color = base_visual.value_text_color
    visual.value_text_anchor = base_visual.value_text_anchor
    visual.value_text_offset_x = base_visual.value_text_offset_x
    visual.value_text_offset_y = base_visual.value_text_offset_y
    visual.secondary_value_text = base_visual.secondary_value_text
    visual.secondary_value_text_color = base_visual.secondary_value_text_color
    visual.secondary_value_text_anchor = base_visual.secondary_value_text_anchor
    visual.secondary_value_text_offset_x = base_visual.secondary_value_text_offset_x
    visual.secondary_value_text_offset_y = base_visual.secondary_value_text_offset_y
    visual.plate_icon = ENEMY_THREAT_ICONS.backplate
    visual.plate_color = own_background and base_visual.color or draw_cache.enemy_threat_backplate_color
    visual.plate_base_size = extent * 2
    visual.ring_icon = ENEMY_THREAT_ICONS.frame
    visual.ring_color = targeting and draw_cache.enemy_threat_targeting_frame_color
        or draw_cache.enemy_threat_neutral_frame_color
    visual.ring_base_size = extent * 2
    visual.flash_icon = flash_color and ENEMY_THREAT_ICONS.flash or nil
    visual.flash_color = flash_color
    visual.flash_base_size = flash_base_size
    visual.decoration_layer_drop = tonumber(target.render_layer) or 0

    return visual
end

--- Builds the visual of a player companion, cached per kind, role and player slot.
-- A companion takes its owner's slot colour, as the game's companion nameplate does, so mods
-- that recolour players recolour their companions too; a cached visual is refilled in place
-- whenever the draw cache reads the colours again. A servo skull shows its role or hacking
-- action as a corner overlay. A mastiff that can count towards coherency takes the coherency
-- look of `_coherency_marker_visual` instead, kept per unit, with its owner's readable colour.
local function _player_companion_visual(target, draw_cache)
    local kind = target and target.kind or nil
    local presentation = kind and PLAYER_COMPANION_PRESENTATIONS[kind] or nil

    if not presentation then
        return nil
    end

    local meta = target.meta or nil
    local player_slot = tonumber(meta and meta.player_slot or nil)
    local companion_in_coherency = meta and meta.companion_in_coherency

    if companion_in_coherency ~= nil then
        local slot_colors = (draw_cache and draw_cache.slot_colors) or (UISettings and UISettings.player_slot_colors)

        return _coherency_marker_visual(target, draw_cache, presentation.icon, presentation.glyph,
            player_slot and slot_colors and slot_colors[player_slot] or nil, presentation.size, companion_in_coherency,
            draw_cache and draw_cache.teammate_color_by_slot or nil)
    end

    local servo_skull_role = meta and meta.servo_skull_role or nil
    local companion_action = meta and meta.companion_action or nil
    local annotation_key = companion_action == "hacking" and "hacking" or servo_skull_role
    local annotation = annotation_key and SERVO_SKULL_ANNOTATIONS[annotation_key] or nil
    local role_key = annotation and annotation_key or "default"
    local kind_cache = PLAYER_COMPANION_VISUAL_CACHE[kind]

    if not kind_cache then
        kind_cache = {}
        PLAYER_COMPANION_VISUAL_CACHE[kind] = kind_cache
    end

    local role_cache = kind_cache[role_key]

    if not role_cache then
        role_cache = {}
        kind_cache[role_key] = role_cache
    end

    local slot_key = player_slot or 0
    local visual = role_cache[slot_key]
    local color_generation = draw_cache and draw_cache.teammate_color_generation or nil

    if visual and visual.color_generation == color_generation then
        return visual
    end

    local slot_colors = (draw_cache and draw_cache.slot_colors) or (UISettings and UISettings.player_slot_colors)
    local player_color = player_slot and slot_colors and slot_colors[player_slot] or nil

    if visual then
        local accent_color = _copy_into_widget_color(visual.accent_color, _copy_into_widget_color(visual.color,
            player_color, WHITE_WIDGET_COLOR))

        accent_color[1] = 180
        visual.color_generation = color_generation

        return visual
    end

    local widget_color = _any_to_widget_color(player_color, WHITE_WIDGET_COLOR)

    visual = {
        icon = presentation.icon,
        glyph = presentation.glyph,
        color = widget_color,
        accent_color = _with_alpha_widget(widget_color, 180),
        size = presentation.size,
        color_generation = color_generation,
    }

    if annotation then
        visual.overlay_icon = annotation.icon
        visual.overlay_color = annotation.color
        visual.overlay_anchor = "bottom_right"
        visual.background_base_size = presentation.size
        visual.overlay_base_size = 8
    end

    role_cache[slot_key] = visual

    return visual
end

--- Picks the visual of a radar target.
-- Tries, in order, the enemy, player tag, companion, teammate and Expedition builders, the
-- artwork icon mode, the kind's presentation, the interaction icon and finally the unknown
-- pickup presentation, then applies the per-target overrides. Presentations are shared
-- tables; their colours are rewritten here for every target (for framed objective markers the
-- frame, icon and backplate colours, for an emblem with a fill also the fill colour) before use.
-- A crate Field Improvisation improves gets or loses its upgrade icon overlay here for every
-- target, and its improved colour in the colour modes, as `mod:get_improved_deployable_look`
-- says; its nearby highlight keeps its kind's colour.
-- While the coherency annotation is on, a teammate takes the coherency look of
-- `_coherency_marker_visual`, and an enemy with a `threat_state` (its category shows threat
-- awareness) takes the look of `_enemy_threat_visual` over its finished visual, bosses included.
-- tab: target radar target
-- tab: draw_cache draw cache
-- treturn: ?tab visual
local function _target_visual(target, draw_cache)
    if not target then
        return nil
    end

    local target_kind = target.kind
    local enemy_visual = _enemy_radar_visual(target, draw_cache)

    if enemy_visual then
        enemy_visual = _apply_target_specific_visual_overrides(target, enemy_visual, draw_cache)

        if target.threat_state ~= nil then
            return _enemy_threat_visual(target, draw_cache, enemy_visual)
        end

        return enemy_visual
    end

    local debug_mode = draw_cache and draw_cache.debug_mode or mod:get("debug_mode")
    local meta = target.meta or nil
    local player_smart_tag_visual = _player_smart_tag_visual(target, draw_cache)

    if player_smart_tag_visual then
        return _apply_target_specific_visual_overrides(target, player_smart_tag_visual, draw_cache)
    end

    local player_companion_visual = _player_companion_visual(target, draw_cache)

    if player_companion_visual then
        return player_companion_visual
    end

    if target_kind == "player_teammate" then
        local archetype_name = meta and meta.archetype_name and string_lower(tostring(meta.archetype_name)) or nil
        local player_slot = meta and tonumber(meta.player_slot) or nil
        local player_radar_state = meta and meta.player_radar_state or nil
        local state_icon = PLAYER_STATE_ICONS[player_radar_state]
        local slot_colors = draw_cache and draw_cache.slot_colors or (UISettings and UISettings.player_slot_colors)
        local player_color = player_slot and slot_colors and slot_colors[player_slot] or nil
        local display_style = draw_cache and draw_cache.player_display_style or mod:get_player_display_style()
        local use_dot = display_style == "dot_only" or display_style == "marked_dot"

        local icon = state_icon or (use_dot and DEFAULT_INTERACTION_ICON or PLAYER_CLASS_ICONS[archetype_name])
        local size = state_icon and PLAYER_STATE_ICON_SIZE or (use_dot and 14 or 15)
        local in_coherency = meta and meta.player_in_coherency

        if debug_mode then
            _log_once(
                LogBuckets.visuals,
                "player:" .. tostring(archetype_name) .. ":" .. tostring(player_slot) .. ":" ..
                tostring(player_radar_state),
                string_format("[Radar] visual player | archetype=%s slot=%s state=%s icon=%s",
                    tostring(archetype_name), tostring(player_slot), tostring(player_radar_state), tostring(icon))
            )
        end

        if in_coherency == nil then
            local widget_color = _any_to_widget_color(player_color)

            return {
                icon = icon,
                color = widget_color,
                accent_color = _with_alpha_widget(widget_color, 180),
                size = size,
            }
        end

        return _coherency_marker_visual(target, draw_cache, icon, nil, player_color, size, in_coherency,
            draw_cache and draw_cache.teammate_color_by_slot or nil)
    end

    if _is_expedition_objective_kind(target_kind) then
        if debug_mode then
            local interaction_icon = meta and meta.interaction_icon or nil
            local objective_icon = meta and meta.objective_icon or nil
            local objective_title_icon = meta and meta.objective_title_icon or nil
            local marked_by_player_slot = meta and meta.marked_by_player_slot or nil

            _log_once(
                LogBuckets.visuals,
                "expedition:" .. tostring(target_kind) .. ":" .. tostring(interaction_icon or objective_icon) .. ":" ..
                tostring(objective_title_icon),
                string_format("[Radar] visual expedition | kind=%s icon=%s title_icon=%s marked_by=%s",
                    tostring(target_kind),
                    tostring(interaction_icon or objective_icon),
                    tostring(objective_title_icon),
                    tostring(marked_by_player_slot))
            )
        end

        return _apply_target_specific_visual_overrides(target, _expedition_objective_visual(target, draw_cache),
            draw_cache)
    end

    local icon_visual = _artwork_mode_icon_visual(target_kind, draw_cache)

    if icon_visual then
        if debug_mode then
            _log_once(
                LogBuckets.visuals,
                "icon_mode:" .. tostring(target_kind),
                string_format("[Radar] visual icon mode | kind=%s icon=%s", tostring(target_kind),
                    tostring(icon_visual.icon or icon_visual.glyph))
            )
        end

        return _apply_target_specific_visual_overrides(target, icon_visual, draw_cache)
    end

    local presentation = rawget(PRESENTATIONS, target_kind)

    if presentation ~= nil then
        local display_mode = _artwork_mode(target_kind, draw_cache)

        if display_mode == "artwork" then
            local artwork = LIVE_EVENT_ARTWORK_BY_KIND[target_kind]

            if artwork ~= nil then
                presentation = _live_event_artwork_presentation(artwork, target)
            end
        end

        if debug_mode then
            _log_once(
                LogBuckets.visuals,
                "kind:" .. tostring(target_kind),
                string_format("[Radar] visual presentation | kind=%s icon=%s", tostring(target_kind),
                    tostring(presentation.icon))
            )
        end

        if display_mode ~= "artwork" then
            local marker_color = _configured_marker_color(_marker_color_kind(target_kind, meta), presentation.color)
            local improved_icon = presentation.improved_icon

            if improved_icon ~= nil then
                local get_improved_deployable_look = mod.get_improved_deployable_look
                local shows_improved_icon, improved_color = false, nil

                if get_improved_deployable_look then
                    shows_improved_icon, improved_color = get_improved_deployable_look(mod, target_kind, target.unit)
                end

                marker_color = improved_color or marker_color
                presentation.overlay_icon = shows_improved_icon and improved_icon or nil
            end

            if presentation.plate_icon ~= nil then
                -- A framed marker's base layer is the frame, which is the family's
                -- identity and has a colour of its own. The marker colour, and
                -- any state colour, belongs to the icon on top of it. A framed
                -- kind outside the objective family, such as SafeRoute's markers,
                -- has a frame and a backplate colour of its own instead of the
                -- objective family's shared ones.
                local get_marker_frame_color = mod.get_marker_frame_color
                local get_marker_plate_color = mod.get_marker_plate_color
                local frame_color = get_marker_frame_color and get_marker_frame_color(mod, target_kind) or nil
                local plate_color = get_marker_plate_color and get_marker_plate_color(mod, target_kind) or nil

                if frame_color ~= nil then
                    presentation.color = frame_color
                else
                    presentation.color = _configured_objective_frame_color(marker_color)
                end

                presentation.overlay_color = marker_color

                if plate_color ~= nil then
                    presentation.plate_color = plate_color
                else
                    presentation.plate_color = _configured_objective_background_color(presentation.plate_color)
                end
            else
                presentation.color = marker_color
            end

            if presentation.fill_icon ~= nil then
                local get_marker_fill_color = mod.get_marker_fill_color

                presentation.fill_color = get_marker_fill_color
                    and get_marker_fill_color(mod, target_kind, presentation.fill_color) or presentation.fill_color
            end
        end

        presentation.accent_color = _configured_marker_background_color(target_kind, presentation.accent_color)

        if target.threat_state ~= nil then
            return _enemy_threat_visual(target, draw_cache,
                _apply_target_specific_visual_overrides(target, presentation, draw_cache))
        end

        return _apply_target_specific_visual_overrides(target, presentation, draw_cache)
    end

    local interaction_icon = meta and meta.interaction_icon or nil

    if interaction_icon and interaction_icon ~= "" then
        if debug_mode then
            _log_once(
                LogBuckets.visuals,
                "interaction:" .. tostring(interaction_icon),
                string_format("[Radar] visual interaction_icon | kind=%s icon=%s", tostring(target_kind),
                    tostring(interaction_icon))
            )
        end

        return _apply_target_specific_visual_overrides(target, {
            icon = interaction_icon,
            size = 14,
        }, draw_cache)
    end

    if debug_mode then
        _log_once(
            LogBuckets.visuals,
            "fallback_kind:" .. tostring(target_kind),
            string_format("[Radar] visual fallback | kind=%s icon=%s", tostring(target_kind),
                tostring(PRESENTATIONS.pickup_unknown.icon))
        )
    end

    return _apply_target_specific_visual_overrides(target, PRESENTATIONS.pickup_unknown, draw_cache)
end

--- Draws the on-screen nearby highlight brackets and their distance texts.
-- A bracket sits on the game's own interaction marker when it draws one, otherwise on the
-- projected fallback position; it is dimmed while level geometry hides the target, or left
-- out together with its distance text while only visible targets are highlighted, unless a
-- tag shows the target through walls (`tag_exempt`). In that mode the nearby highlight outlines
-- are shown and hidden by line of sight here as well, every frame.
-- tab: self HUD element
-- tab: ui_renderer active UI renderer
-- ?tab: snapshot radar snapshot
-- number: z layer offset
-- tab: draw_cache draw cache
local function _draw_screen_highlights(self, ui_renderer, snapshot, z, draw_cache)
    local highlights = snapshot and snapshot.screen_highlights or nil
    local highlight_count = highlights and #highlights or 0
    local highlight_thickness = draw_cache and draw_cache.nearby_highlight_thickness or 0
    local visible_only = draw_cache and draw_cache.nearby_highlight_visible_only or false
    local fallback_camera_position = snapshot and snapshot.player_position or nil

    if visible_only and mod.update_highlight_outline_visibility then
        mod:update_highlight_outline_visibility(self, fallback_camera_position)
    end

    if highlight_count == 0 then
        return
    end

    local fallback_rotation = snapshot and snapshot.player_rotation or nil
    local projection_context = mod.get_hud_projection_context and
        mod:get_hud_projection_context(self, fallback_camera_position, fallback_rotation) or nil

    for i = 1, highlight_count do
        local highlight = highlights[i]
        local world_position = highlight.world_position
        local fallback_world_position = highlight.fallback_world_position or world_position
        local screen_x, screen_y, camera_position, marker_draw_size

        if mod.get_interaction_world_marker_draw_data then
            screen_x, screen_y, marker_draw_size = mod:get_interaction_world_marker_draw_data(highlight.unit)
        end

        if not (screen_x and screen_y) then
            if projection_context then
                screen_x, screen_y, camera_position = mod:project_hud_world_to_screen_with_context(
                    fallback_world_position,
                    projection_context)
            else
                screen_x, screen_y, camera_position = mod:project_hud_world_to_screen(self, fallback_world_position,
                    fallback_camera_position, fallback_rotation)
            end
        else
            camera_position = mod.get_hud_player_camera_position and mod:get_hud_player_camera_position(self)
                or fallback_camera_position
        end

        if screen_x and screen_y then
            local bracket_size = mod.get_screen_highlight_bracket_size and
                mod:get_screen_highlight_bracket_size(highlight.distance_sq_3d) or 24

            if _is_finite_number(marker_draw_size) and marker_draw_size > 0 then
                bracket_size = math_max(bracket_size, math_floor(marker_draw_size + 0.5))
            end

            local draw_x = screen_x - bracket_size * 0.5
            local draw_y = screen_y - bracket_size * 0.5
            local draw_color = highlight.color
            local occlusion_world_position = marker_draw_size ~= nil and world_position or fallback_world_position
            local hidden = false

            if camera_position and occlusion_world_position then
                if visible_only and not highlight.tagged then
                    local ok_hidden, hidden_by_geometry = pcall(mod.is_hud_target_hidden_by_geometry, mod,
                        camera_position, occlusion_world_position, highlight.unit)

                    hidden = ok_hidden and hidden_by_geometry == true
                else
                    local ok_occluded, occluded = pcall(mod.is_hud_world_position_occluded, mod, camera_position,
                        occlusion_world_position)

                    if ok_occluded and occluded == true then
                        draw_color = highlight.occluded_color or highlight.color
                    end
                end
            end

            if not hidden then
                RadarHudRenderer.draw_marker_brackets(ui_renderer, draw_x, draw_y, z, bracket_size, draw_color,
                    highlight_thickness)

                local distance_text = _screen_nearby_highlight_item_distance_text(highlight, draw_cache)

                if distance_text ~= nil then
                    _draw_marker_value_text(
                        ui_renderer,
                        distance_text,
                        draw_x,
                        draw_y,
                        z,
                        bracket_size,
                        false,
                        draw_color,
                        "top_center",
                        0,
                        -4
                    )
                end
            end
        end
    end
end

--- Rounds a marker's centre to a whole pixel.
local function _snap_center(value)
    return math_floor((tonumber(value) or 0) + 0.5)
end

--- Returns the pixel size of a marker's radius icon (such as a medical crate's healing radius).
-- nil when the circle would reach past the radar edge.
-- treturn: ?int
local function _target_radius_icon_size(_target, visual, projection_radius, radar_range, px, py, radar_style)
    if not visual or visual.radius_icon == nil then
        return nil
    end

    local radius_meters = tonumber(visual.radius_meters)
    local range = tonumber(radar_range)
    local projection = tonumber(projection_radius)
    local marker_x = tonumber(px)
    local marker_y = tonumber(py)

    if not radius_meters or radius_meters <= 0
        or not range or range <= 0
        or not projection or projection <= 0
        or not marker_x or not marker_y then
        return nil
    end

    local radius_pixels = radius_meters * projection / range

    if not _is_finite_number(radius_pixels) or radius_pixels <= 0 then
        return nil
    end

    local available_radius = projection - radius_pixels

    if available_radius < 0 then
        return nil
    end

    if radar_style == "circle" then
        if marker_x * marker_x + marker_y * marker_y > available_radius * available_radius then
            return nil
        end
    elseif math_abs(marker_x) > available_radius or math_abs(marker_y) > available_radius then
        return nil
    end

    return math_max(1, math_floor(radius_pixels * 2 + 0.5))
end

--- Draws one radar frame; run inside `pcall` by `HudElementRadar.draw`.
-- Draws the frame with the map geometry layer between its background and foreground when a
-- geometry source is active, the centre dot, every target up to the marker limit (each
-- projected onto the radar, given a visual, brackets, a pooled widget, value texts and, with a
-- heading, a facing chevron), the overview legends, the zoom indicator, the Pox Gas hazard
-- indicator and the screen highlights, and finally clears the widgets left over from the
-- previous frame. Hazard patches, Pox Gas zones and hazard zones are drawn after the map geometry
-- layer, and split the frame the same way while no geometry source is active. A barrel whose fuse
-- runs is drawn with the flashing visual of the hazard layer. The chevron comes last, so
-- it can keep clear of everything its marker drew; the brackets, the coherency or threat frame,
-- the vertical arrow and the texts. When the snapshot's Radar player revision changes, every
-- unit's coherency and threat states start over, so a new source never flashes a change; the
-- threat states are also swept, at each draw cache refresh, of enemies not drawn for more than a
-- second, so dead and departed enemies are not kept for the mission. While profiling, each of
-- those steps is timed through `mod:radar_profiler_lap`; the frame, the map geometry and the
-- hazard patches are timed apart, and each marker's projection, visual, brackets and chevron,
-- widget update, widget draw and texts are added up over all markers through
-- `mod:radar_profiler_accumulate`.
-- tab: self HUD element
-- tab: ui_renderer active UI renderer
-- ?tab: snapshot radar snapshot
-- ?number: t draw time
-- param: profile_mark profiler mark taken earlier in this frame, nil while profiling is off
-- return: profiler mark after the screen highlights, or nil
local function _draw_internal(self, ui_renderer, snapshot, t, profile_mark)
    RadarHudWidgets.ensure_overview_scale_widget(self)
    RadarHudWidgets.ensure_marker_widgets(self)

    local cache_refresh_t = profile_mark and _draw_cache.next_refresh_t
    local draw_cache = _build_draw_cache(t)
    local coherency_state_by_unit = self._radar_coherency_state_by_unit
    local player_revision = snapshot and snapshot.player_revision

    if coherency_state_by_unit == nil or self._radar_coherency_player_revision ~= player_revision then
        coherency_state_by_unit = {}
        self._radar_coherency_state_by_unit = coherency_state_by_unit
        self._radar_coherency_player_revision = player_revision
    end

    local threat_state_by_unit = self._radar_threat_state_by_unit
    local next_refresh_t = draw_cache.next_refresh_t

    if threat_state_by_unit == nil or self._radar_threat_player_revision ~= player_revision then
        threat_state_by_unit = {}
        self._radar_threat_state_by_unit = threat_state_by_unit
        self._radar_threat_player_revision = player_revision
    elseif next_refresh_t ~= self._radar_threat_sweep_refresh_t then
        local forget_before_t = (tonumber(t) or 0) - 1

        for unit, state in pairs(threat_state_by_unit) do
            if state.seen_t < forget_before_t then
                threat_state_by_unit[unit] = nil
            end
        end
    end

    self._radar_threat_sweep_refresh_t = next_refresh_t
    draw_cache.coherency_state_by_unit = coherency_state_by_unit
    draw_cache.threat_state_by_unit = threat_state_by_unit
    draw_cache.draw_t = tonumber(t)

    if profile_mark then
        if draw_cache.next_refresh_t ~= cache_refresh_t then
            mod:radar_profiler_count("draw_cache_refreshes", 1)
        end

        profile_mark = mod:radar_profiler_lap("draw_cache", profile_mark)
    end

    local marker_widgets = self._marker_widgets
    local size = mod:get_radar_size()
    local range = mod:get_radar_range()
    local x, y, z, radius = mod:get_radar_origin(size)
    local center_x = x + radius
    local center_y = y + radius
    local debug_mode = draw_cache.debug_mode
    local draw_marker_widget = RadarHudWidgets.draw_marker_widget
    local apply_marker_widget = _apply_marker_widget
    local target_visual = _target_visual
    local target_marker_sizes = _target_marker_sizes
    local target_radius_icon_size = _target_radius_icon_size
    local should_draw_marker_brackets = _should_draw_marker_brackets
    local draw_marker_brackets = RadarHudRenderer.draw_marker_brackets
    local begin_facing_outline = RadarHudRenderer.begin_facing_outline
    local add_facing_outline_box = RadarHudRenderer.add_facing_outline_box
    local add_facing_outline_frame = RadarHudRenderer.add_facing_outline_frame
    local draw_marker_facing_chevron = RadarHudRenderer.draw_marker_facing_chevron
    local draw_marker_value_text = _draw_marker_value_text
    local snap_center = _snap_center
    local base_icon_z = z + 14
    local projection_radius = radius - 8
    local radar_style = _current_radar_style()
    local live_camera_rotation = mod.get_hud_player_camera_rotation and mod:get_hud_player_camera_rotation(self)
    local projection_rotation = live_camera_rotation or (snapshot and snapshot.player_rotation) or nil

    local strikemap_geometry_active = RadarStrikemapGeometry.is_active(t)
    local navmesh_geometry_active = RadarNavmesh.is_active(strikemap_geometry_active)
    local hazard_patches_active = RadarHazardPatches.is_active()

    if profile_mark then
        profile_mark = mod:radar_profiler_lap("draw_layout", profile_mark)
    end

    if strikemap_geometry_active or navmesh_geometry_active or hazard_patches_active then
        RadarHudRenderer.draw_radar_frame_background(self, ui_renderer, x, y, z + 1, size, projection_rotation)

        if profile_mark then
            profile_mark = mod:radar_profiler_accumulate("draw_frame", profile_mark)
        end

        if strikemap_geometry_active then
            RadarStrikemapGeometry.draw(ui_renderer, snapshot, center_x, center_y, z + 2,
                projection_radius, range, projection_rotation, radar_style, t)
        elseif navmesh_geometry_active then
            RadarNavmesh.draw(ui_renderer, t, snapshot and snapshot.player_position, projection_rotation,
                center_x, center_y, projection_radius, range, z + 2, player_revision)
        end

        if profile_mark and (strikemap_geometry_active or navmesh_geometry_active) then
            profile_mark = mod:radar_profiler_accumulate("draw_geometry", profile_mark)
        end

        if hazard_patches_active then
            RadarHazardPatches.draw(ui_renderer, t, snapshot and snapshot.player_position, projection_rotation,
                center_x, center_y, projection_radius, range, z + 2, radar_style, draw_cache.icon_scale)

            if profile_mark then
                profile_mark = mod:radar_profiler_accumulate("draw_hazards", profile_mark)
            end
        end

        RadarHudRenderer.draw_radar_frame_foreground(self, ui_renderer, x, y, z + 1, size, projection_rotation)
    else
        RadarHudRenderer.draw_radar_frame(self, ui_renderer, x, y, z + 1, size, projection_rotation)
    end

    if profile_mark then
        profile_mark = mod:radar_profiler_accumulate("draw_frame", profile_mark)
    end

    local next_widget_index = 1
    local max_markers = mod:get_max_radar_markers()
    local max_widget_index = math_min(max_markers, MAX_RADAR_MARKERS - 1)
    local collected_marker_count = 0
    local drawn_marker_count = 0
    local center_dot_drawn = false

    if snapshot and snapshot.player_position then
        local player_pos = snapshot.player_position
        local targets = snapshot.targets or {}
        collected_marker_count = #targets
        local project_target_to_radar = mod.project_target_to_radar
        local project_heading_to_radar = mod.project_heading_to_radar
        local forward_x, forward_y = mod:radar_projection_forward(projection_rotation)
        local profiler_accumulate = profile_mark and mod.radar_profiler_accumulate

        if draw_cache.show_player_center_dot then
            local player_slot = tonumber(snapshot.player_slot)
            local slot_colors = draw_cache.slot_colors
            local player_color = player_slot and slot_colors and slot_colors[player_slot] or nil

            local self_visual = _self_visual
            self_visual.color = _any_to_widget_color(player_color, WHITE_WIDGET_COLOR)

            local self_scale = (draw_cache.icon_scale or 1) * _cached_group_icon_scale("player_teammate", draw_cache)
            local self_icon_size = _scaled_icon_size(self_visual.size, self_scale, 10, 40)
            local self_draw_x = center_x - self_icon_size / 2
            local self_draw_y = center_y - self_icon_size / 2
            local self_widget = marker_widgets[MAX_RADAR_MARKERS]

            apply_marker_widget(self_widget, self_visual, self_draw_x, self_draw_y, base_icon_z, nil, self_icon_size)
            draw_marker_widget(self_widget, ui_renderer)

            center_dot_drawn = true
        end

        if debug_mode and collected_marker_count > max_markers then
            _log_once(
                LogBuckets.draws,
                "marker_pool_overflow:" .. tostring(max_markers),
                string_format("[Radar] marker pool overflow | targets=%d configured=%d pool=%d", collected_marker_count,
                    max_markers,
                    max_widget_index)
            )
        end

        local marker_mark = profile_mark and mod:radar_profiler_mark()

        for i = 1, collected_marker_count do
            if next_widget_index > max_widget_index then
                break
            end

            local target = targets[i]
            local px, py = project_target_to_radar(
                mod,
                player_pos,
                forward_x,
                forward_y,
                target.position,
                projection_radius,
                range,
                target.ignore_radar_range
            )

            if marker_mark then
                marker_mark = profiler_accumulate(mod, "draw_marker_project", marker_mark)
            end

            if px and py then
                local visual = target_visual(target, draw_cache)

                if target.hazard_fuse_end_t ~= nil then
                    visual = RadarHazardPatches.flash_marker_visual(visual, target.hazard_fuse_end_t)
                end

                local marker_size, bracket_size = target_marker_sizes(target, visual, draw_cache)
                local radius_icon_size = visual and visual.radius_icon and
                    target_radius_icon_size(target, visual, projection_radius, range, px, py, radar_style) or nil
                local marker_center_x = snap_center(center_x + px)
                local marker_center_y = snap_center(center_y + py)
                local half_marker_size = math_floor(marker_size * 0.5)
                local half_bracket_size = math_floor(bracket_size * 0.5)

                local draw_x = marker_center_x - half_marker_size
                local draw_y = marker_center_y - half_marker_size
                local bracket_x = marker_center_x - half_bracket_size
                local bracket_y = marker_center_y - half_bracket_size

                local widget = marker_widgets[next_widget_index]
                local render_layer = tonumber(target.render_layer) or 0
                local bracket_z = z + 13 + render_layer
                local icon_z = base_icon_z + render_layer
                local bracket_color = _target_bracket_color(target, visual)
                local accent_color = bracket_color or visual and visual.color or nil
                local elevation_alpha = target.elevation_alpha
                local visual_icon = visual and visual.icon or nil
                local visual_title_icon = visual and visual.title_icon or nil
                local value_text = visual and visual.value_text or nil
                local value_text_color = visual and visual.value_text_color or nil
                local value_text_anchor = visual and visual.value_text_anchor or nil
                local value_text_offset_x = visual and visual.value_text_offset_x or nil
                local value_text_offset_y = visual and visual.value_text_offset_y or nil
                local secondary_value_text = visual and visual.secondary_value_text or nil
                local secondary_value_text_color = visual and visual.secondary_value_text_color or nil
                local secondary_value_text_anchor = visual and visual.secondary_value_text_anchor or nil
                local secondary_value_text_offset_x = visual and visual.secondary_value_text_offset_x or nil
                local secondary_value_text_offset_y = visual and visual.secondary_value_text_offset_y or nil
                local has_vertical_state = target.vertical_state ~= nil

                if elevation_alpha ~= nil and accent_color ~= nil then
                    accent_color = _copy_into_widget_color(_marker_value_text_scratch.accent_color, accent_color)
                    accent_color[1] = _scaled_alpha(accent_color[1], elevation_alpha)

                    if bracket_color ~= nil then
                        bracket_color = accent_color
                    end
                end

                if marker_mark then
                    marker_mark = profiler_accumulate(mod, "draw_marker_visual", marker_mark)
                end

                local draws_brackets = bracket_color and should_draw_marker_brackets(target, draw_cache)

                if draws_brackets then
                    draw_marker_brackets(ui_renderer, bracket_x, bracket_y, bracket_z, bracket_size, bracket_color)
                end

                if marker_mark then
                    marker_mark = profiler_accumulate(mod, "draw_marker_brackets", marker_mark)
                end

                apply_marker_widget(widget, visual, draw_x, draw_y, icon_z, target, marker_size,
                    bracket_x, bracket_y, bracket_size, radius_icon_size)

                if marker_mark then
                    marker_mark = profiler_accumulate(mod, "draw_marker_widget", marker_mark)
                end

                if debug_mode then
                    _log_once(
                        LogBuckets.draws,
                        "widget_material:" .. tostring(visual_icon),
                        string_format("[Radar] widget material scheduled | material=%s title_material=%s",
                            tostring(visual_icon),
                            tostring(visual_title_icon))
                    )
                end

                local widget_ok, widget_err = pcall(draw_marker_widget, widget, ui_renderer)

                if not widget_ok then
                    if debug_mode then
                        _log_once(
                            LogBuckets.draws,
                            "widget_draw_fail:" .. tostring(visual_icon),
                            string_format("[Radar] widget draw failed | material=%s err=%s",
                                tostring(visual_icon), tostring(widget_err))
                        )
                    end

                    RadarHudRenderer.draw_box(ui_renderer, draw_x, draw_y, base_icon_z, marker_size, marker_size,
                        RadarHudRenderer.widget_to_color(visual and visual.color or nil))
                end

                if marker_mark then
                    marker_mark = profiler_accumulate(mod, "draw_marker_widget_draw", marker_mark)
                end

                local text_left, text_top, text_right, text_bottom = draw_marker_value_text(
                    ui_renderer,
                    value_text,
                    draw_x,
                    draw_y,
                    base_icon_z,
                    marker_size,
                    has_vertical_state,
                    value_text_color,
                    value_text_anchor,
                    value_text_offset_x,
                    value_text_offset_y,
                    elevation_alpha
                )

                local second_text_left, second_text_top, second_text_right, second_text_bottom = draw_marker_value_text(
                    ui_renderer,
                    secondary_value_text,
                    draw_x,
                    draw_y,
                    base_icon_z,
                    marker_size,
                    has_vertical_state,
                    secondary_value_text_color,
                    secondary_value_text_anchor,
                    secondary_value_text_offset_x,
                    secondary_value_text_offset_y,
                    elevation_alpha
                )

                if marker_mark then
                    marker_mark = profiler_accumulate(mod, "draw_marker_text", marker_mark)
                end

                local heading_x = target.heading_x
                local facing_x, facing_y = nil, nil

                if heading_x ~= nil then
                    facing_x, facing_y = project_heading_to_radar(mod, forward_x, forward_y, heading_x,
                        target.heading_y)
                end

                if facing_x ~= nil then
                    local widget_content = widget.content
                    local widget_style = widget.style

                    begin_facing_outline(bracket_size * 0.5)

                    if draws_brackets then
                        add_facing_outline_box(bracket_x - 1, bracket_y - 1, bracket_x + bracket_size + 1,
                            bracket_y + bracket_size + 1)
                    end

                    if widget_content.ring_icon ~= nil then
                        add_facing_outline_frame(widget_style.ring_icon.size[1])
                    end

                    if widget_content.arrow_icon ~= nil then
                        local arrow_offset = widget_style.arrow_icon.offset
                        local arrow_size = widget_style.arrow_icon.size

                        add_facing_outline_box(arrow_offset[1], arrow_offset[2], arrow_offset[1] + arrow_size[1],
                            arrow_offset[2] + arrow_size[2])
                    end

                    if text_left ~= nil then
                        add_facing_outline_box(text_left, text_top, text_right, text_bottom)
                    end

                    if second_text_left ~= nil then
                        add_facing_outline_box(second_text_left, second_text_top, second_text_right,
                            second_text_bottom)
                    end

                    draw_marker_facing_chevron(ui_renderer, draw_x + marker_size * 0.5, draw_y + marker_size * 0.5,
                        bracket_z, bracket_size, accent_color, facing_x, facing_y)

                    if marker_mark then
                        marker_mark = profiler_accumulate(mod, "draw_marker_brackets", marker_mark)
                    end
                end

                next_widget_index = next_widget_index + 1
                drawn_marker_count = drawn_marker_count + 1
            end
        end
    end

    if debug_mode
        and mod.is_overview_mode_active
        and mod:is_overview_mode_active()
        and mod.log_overview_marker_draw_counts then
        mod:log_overview_marker_draw_counts(
            collected_marker_count,
            drawn_marker_count,
            max_markers,
            MAX_RADAR_MARKERS,
            center_dot_drawn
        )
    end

    if profile_mark then
        mod:radar_profiler_value("draw_markers_drawn", drawn_marker_count)
        profile_mark = mod:radar_profiler_lap("draw_markers", profile_mark)
    end

    _overview_scale_text_scratch.box_count = 0

    _draw_overview_scale_overlay(
        self,
        ui_renderer,
        x,
        y,
        z + 30,
        size,
        (mod.is_overview_mode_active and mod:is_overview_mode_active() and mod.get_overview_zoom_range
            and mod:get_overview_zoom_range()) or range
    )

    local normal_zoom_text, normal_zoom_alpha = nil, nil

    if mod.get_normal_radar_zoom_indicator then
        normal_zoom_text, normal_zoom_alpha = mod:get_normal_radar_zoom_indicator()
    end

    if normal_zoom_text and normal_zoom_alpha and normal_zoom_alpha > 0 then
        local widget = self._overview_scale_widget

        RadarHudWidgets.clear_overview_scale_widget(widget)

        widget.content.normal_zoom_icon = "content/ui/materials/icons/crafting/replace_trait"

        local font_size = _overview_scale_font_size(size)
        local icon_size = math_max(16, math_floor(font_size * 1.3 + 0.5))
        local gap = math_max(5, math_floor(font_size * 0.35 + 0.5))
        local text_width, text_height = _overview_scale_text_box_size(normal_zoom_text, font_size)
        local box_width = icon_size + gap + text_width
        local box_height = math_max(icon_size, text_height)
        local outside_gap = math_max(8, math_floor(font_size * 0.55 + 0.5))
        local ui_width, ui_height = mod:get_ui_space_size()
        local toast_x = center_x - box_width * 0.5
        local toast_y = center_y < ui_height * 0.5
            and y + size + outside_gap
            or y - outside_gap - box_height

        if toast_y < 0 or toast_y + box_height > ui_height then
            toast_x = center_x < ui_width * 0.5
                and x + size + outside_gap
                or x - outside_gap - box_width
            toast_y = center_y - box_height * 0.5
        end

        toast_x = math_clamp(toast_x, 0, math_max(0, ui_width - box_width))
        toast_y = math_clamp(toast_y, 0, math_max(0, ui_height - box_height))

        local boxes = _overview_scale_text_scratch.boxes
        local box_index = _overview_scale_text_scratch.box_count * 4

        boxes[box_index + 1] = toast_x - 1
        boxes[box_index + 2] = toast_y - 1
        boxes[box_index + 3] = toast_x + box_width + 1
        boxes[box_index + 4] = toast_y + box_height + 1
        _overview_scale_text_scratch.box_count = _overview_scale_text_scratch.box_count + 1

        local zoom_color = _overview_scale_text_scratch.color

        if _current_radar_style() == "auspex" then
            local zoom_indicator_color = _configured_radar_color("radar_zoom_indicator", RADAR_ZOOM_INDICATOR_WIDGET_COLOR)

            zoom_color[1] = _scaled_alpha(zoom_indicator_color[1], normal_zoom_alpha)
            zoom_color[2] = zoom_indicator_color[2]
            zoom_color[3] = zoom_indicator_color[3]
            zoom_color[4] = zoom_indicator_color[4]
        else
            local legend_indicator_color = _configured_radar_color("radar_legend_indicator",
                RADAR_LEGEND_INDICATOR_WIDGET_COLOR)

            zoom_color[1] = _scaled_alpha(legend_indicator_color[1], normal_zoom_alpha)
            zoom_color[2] = legend_indicator_color[2]
            zoom_color[3] = legend_indicator_color[3]
            zoom_color[4] = legend_indicator_color[4]
        end

        local icon_style = widget.style.normal_zoom_icon
        local icon_offset = icon_style.offset
        local icon_style_size = icon_style.size
        local icon_color = icon_style.color
        local icon_x = toast_x
        local icon_y = toast_y + (box_height - icon_size) * 0.5
        local text_center_x = toast_x + icon_size + gap + text_width * 0.5
        local toast_center_y = toast_y + box_height * 0.5

        icon_offset[1] = icon_x
        icon_offset[2] = icon_y
        icon_offset[3] = z + 50
        icon_style_size[1] = icon_size
        icon_style_size[2] = icon_size
        icon_color[1] = zoom_color[1]
        icon_color[2] = zoom_color[2]
        icon_color[3] = zoom_color[3]
        icon_color[4] = zoom_color[4]

        UIWidget.draw(widget, ui_renderer)
        _draw_overview_scale_text(ui_renderer, normal_zoom_text, text_center_x, toast_center_y, z + 51, font_size,
            zoom_color)
    end

    RadarHazardPatches.draw_pox_gas_indicator(ui_renderer, t, x, y, size, z + 30, radar_style,
        _overview_scale_text_scratch.boxes, _overview_scale_text_scratch.box_count)

    if profile_mark then
        profile_mark = mod:radar_profiler_lap("draw_overlays", profile_mark)
    end

    _draw_screen_highlights(self, ui_renderer, snapshot, z + 40, draw_cache)

    if profile_mark then
        profile_mark = mod:radar_profiler_lap("draw_highlights", profile_mark)
    end

    local last_active_marker_widget_index = next_widget_index - 1
    local previous_active_marker_widget_index = self._last_active_marker_widget_index or 0

    if not center_dot_drawn then
        RadarHudWidgets.clear_marker_widget(marker_widgets[MAX_RADAR_MARKERS])
    end

    if previous_active_marker_widget_index > last_active_marker_widget_index then
        for i = last_active_marker_widget_index + 1, previous_active_marker_widget_index do
            RadarHudWidgets.clear_marker_widget(marker_widgets[i])
        end
    end

    self._last_active_marker_widget_index = last_active_marker_widget_index

    return profile_mark
end

-- ----------------------------------------------------------------------------
-- HudElementRadar
-- ----------------------------------------------------------------------------

--- Initialises the element and creates its widget pools.
-- tab: parent HUD that owns the element
-- int: draw_layer element draw layer
-- number: start_scale initial UI scale
-- param: optional_context unused
HudElementRadar.init = function(self, parent, draw_layer, start_scale, optional_context)
    HudElementRadar.super.init(self, parent, draw_layer, start_scale, Definitions)
    _sync_screen_scenegraph(self)
    RadarHudWidgets.ensure_frame_widget(self)
    RadarHudWidgets.ensure_overview_scale_widget(self)
    RadarHudWidgets.ensure_marker_widgets(self)
end

--- Does nothing; all state comes from the radar snapshot built by the tracking update.
HudElementRadar.update = function(self, dt, t)
    return
end

--- Draws the radar when the mod is enabled and the radar may be drawn.
-- `mod._hud_draw_scale` holds the scale the game draws the element with until the draw ends, for
-- `mod:get_ui_space_size`. Errors in the draw are caught and reported without breaking the HUD.
-- While profiling, the draw check, the pass setup, each drawing step, the finish and the whole
-- draw are timed, and the steps added up over the draw (frame, geometry, marker steps) are
-- recorded once.
-- number: dt frame delta time
-- number: t time
-- tab: ui_renderer active UI renderer
-- ?tab: render_settings render settings; `start_layer` is set to the element's layer
-- param: input_service input service
HudElementRadar.draw = function(self, dt, t, ui_renderer, render_settings, input_service)
    local profile_start = mod:radar_profiler_mark()

    if not mod:is_enabled() or not mod:should_draw_radar() then
        return
    end

    local profile_mark = profile_start and mod:radar_profiler_lap("draw_gate", profile_start)
    local snapshot = mod:get_radar_snapshot()

    render_settings = render_settings or {}
    render_settings.start_layer = self._draw_layer
    mod._hud_draw_scale = render_settings.scale

    _sync_screen_scenegraph(self)

    UIRenderer_begin_pass(ui_renderer, self._ui_scenegraph, input_service, dt, render_settings)

    if profile_mark then
        profile_mark = mod:radar_profiler_lap("draw_setup", profile_mark)
    end

    local ok, result = pcall(_draw_internal, self, ui_renderer, snapshot, t, profile_mark)

    UIRenderer_end_pass(ui_renderer)
    mod._hud_draw_scale = nil

    if not ok then
        mod:error("HudElementRadar.draw failed: %s", tostring(result))
    elseif profile_mark then
        mod:radar_profiler_lap("draw_finish", result)
        mod:radar_profiler_lap("draw_total", profile_start)
    end

    if profile_mark then
        mod:radar_profiler_commit()
    end
end

return HudElementRadar
