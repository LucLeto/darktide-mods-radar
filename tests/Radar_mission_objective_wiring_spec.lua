-- Installs the real definition modules and asserts every mission objective kind
-- is registered everywhere a marker kind has to be registered, and that the
-- shared presentation rules hold.
local KINDS = {
    "mission_objective_growth",
    "mission_objective_destroy",
    "mission_objective_scanner",
    "mission_objective_hacking",
    "mission_objective_servo_skull",
    "mission_objective_other",
}

local SETTING_BY_KIND = {
    mission_objective_growth = "show_mission_objective_growth",
    mission_objective_destroy = "show_mission_objective_destroy",
    mission_objective_scanner = "show_mission_objective_scanner",
    mission_objective_hacking = "show_mission_objective_hacking",
    mission_objective_servo_skull = "show_mission_objective_servo_skull",
    mission_objective_other = "show_mission_objective_other",
}

local settings_store = {
    show_mission_objective_growth = "icon_only",
    show_mission_objective_destroy = "icon_only",
    show_mission_objective_scanner = "icon_only",
    show_mission_objective_hacking = "icon_distance",
    show_mission_objective_servo_skull = "off",
    show_mission_objective_other = "icon_only",
    nearby_highlight_mission_objective = "highlight",
    nearby_highlight_distance_text_mission_objective = true,
    mission_objective_icon_scale = 150,
}

local mod = {}

function mod:get(setting_id)
    return settings_store[setting_id]
end

function mod:set(setting_id, value)
    settings_store[setting_id] = value
end

function mod:localize(key)
    return tostring(key)
end

function mod:io_dofile(path)
    return assert(loadfile(path .. ".lua"))()
end

function mod:hook_safe() end
function mod:hook() end
function mod:info() end
function mod:error() end
function mod:notify() end

_G.get_mod = function()
    return mod
end
_G.Localize = function(key)
    return tostring(key)
end
table.clear = table.clear or function(t)
    for k in pairs(t) do
        t[k] = nil
    end
end

local env = { mod = mod, Pickups = { by_name = {} } }
setmetatable(env, { __index = _G })

assert(loadfile("Radar/scripts/mods/Radar/Radar_enemy_definitions.lua"))()(env)
assert(loadfile("Radar/scripts/mods/Radar/Radar_runtime_helpers.lua"))()(env)

local color_settings = assert(loadfile("Radar/scripts/mods/Radar/Radar_color_settings.lua"))()
local hud_source = assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hud_element.lua")):read("*a")
local data_source = assert(io.open("Radar/scripts/mods/Radar/Radar_data.lua")):read("*a")
local localization_source = assert(io.open("Radar/scripts/mods/Radar/Radar_localization.lua")):read("*a")
local tracking_source = assert(io.open("Radar/scripts/mods/Radar/Radar_tracking.lua")):read("*a")
local expeditions_source = assert(io.open("Radar/scripts/mods/Radar/Radar_expeditions.lua")):read("*a")
local objectives_source = assert(io.open("Radar/scripts/mods/Radar/Radar_mission_objectives.lua")):read("*a")
local players_source = assert(io.open("Radar/scripts/mods/Radar/Radar_players.lua")):read("*a")
local pickups_source = assert(io.open("Radar/scripts/mods/Radar/Radar_pickups.lua")):read("*a")
local events_source = assert(io.open("Radar/scripts/mods/Radar/Radar_events.lua")):read("*a")
local pox_gas_source = assert(io.open("Radar/scripts/mods/Radar/Radar_pox_gas.lua")):read("*a")
local respawn_rewind_source =
    assert(io.open("Radar/scripts/mods/Radar/compatibility/Radar_respawn_rewind.lua")):read("*a")
local safe_route_source =
    assert(io.open("Radar/scripts/mods/Radar/compatibility/Radar_safe_route.lua")):read("*a")
local highlight_outlines_source =
    assert(io.open("Radar/scripts/mods/Radar/Radar_highlight_outlines.lua")):read("*a")
local strikemap_source =
    assert(io.open("Radar/scripts/mods/Radar/compatibility/Radar_strikemap.lua")):read("*a")
local strikemap_geometry_source =
    assert(io.open("Radar/scripts/mods/Radar/ui/Radar_strikemap_geometry.lua")):read("*a")
local definitions_source = assert(io.open("Radar/scripts/mods/Radar/Radar_enemy_definitions.lua")):read("*a")

local problems = {}

local function check(condition, message)
    if not condition then
        problems[#problems + 1] = message
    end
end

for i = 1, #KINDS do
    local kind = KINDS[i]
    local setting_id = SETTING_BY_KIND[kind]

    -- Reported rather than crashed on: a kind swept here without a setting is a
    -- half-registered kind, which is the defect, not a broken spec.
    if setting_id == nil then
        check(false, kind .. ": swept as a marker kind but has no setting")
        setting_id = "<missing>"
    end

    check(env.NEARBY_OUTLINE_COLOR_BY_KIND[kind] ~= nil,
        kind .. ": missing NEARBY_OUTLINE_COLOR_BY_KIND entry")

    check(env.SCREEN_HIGHLIGHT_Z_OFFSET_BY_KIND[kind] ~= nil,
        kind .. ": missing SCREEN_HIGHLIGHT_Z_OFFSET_BY_KIND entry")

    local group = mod:get_marker_scale_group(kind)
    check(group == "mission_objective_group", kind .. ": marker scale group is " .. tostring(group))

    check(mod:get_icon_distance_marker_display_mode(kind) == settings_store[setting_id],
        kind .. ": display mode does not follow its dropdown setting")

    -- Against its own dropdown alone. The store above gives several dropdowns
    -- the same value, so a kind mapped to the wrong one of those still passed:
    -- with every dropdown on one value and its own on another, it cannot.
    do
        local saved = {}

        for _, other_setting in pairs(SETTING_BY_KIND) do
            saved[other_setting] = settings_store[other_setting]
            settings_store[other_setting] = "icon_only"
        end

        settings_store[setting_id] = "off"

        check(mod:get_icon_distance_marker_display_mode(kind) == "off",
            kind .. ": display mode follows another category's dropdown")

        for other_setting, value in pairs(saved) do
            settings_store[other_setting] = value
        end
    end

    check(env.NEARBY_HIGHLIGHT_SETTING_BY_GROUP[group] == "nearby_highlight_mission_objective",
        kind .. ": nearby highlight setting not mapped")

    check(env.NEARBY_HIGHLIGHT_DISTANCE_TEXT_SETTING_BY_GROUP[group]
        == "nearby_highlight_distance_text_mission_objective",
        kind .. ": nearby highlight distance text setting not mapped")

    check(mod:get_marker_scale_factor(group) == 1.5, kind .. ": icon scale slider not wired")

    local color = mod:get_marker_color(kind)
    check(type(color) == "table" and #color == 4, kind .. ": marker color not resolvable")

    check(hud_source:find("    " .. kind .. " = {", 1, true) ~= nil,
        kind .. ": missing PRESENTATIONS entry")

    check(data_source:find("    " .. setting_id .. " = {", 1, true) ~= nil,
        kind .. ": missing MARKER_DROPDOWN_PRESENTATIONS entry")

    check(data_source:find('_icon_distance_off_dropdown("' .. setting_id .. '"', 1, true) ~= nil,
        kind .. ": missing settings dropdown widget")

    -- A dropdown without text shows its raw setting id in the menu.
    check(localization_source:find("    " .. setting_id .. " = {", 1, true) ~= nil
        and localization_source:find("    " .. setting_id .. "_tooltip = {", 1, true) ~= nil,
        kind .. ": its dropdown has no label or tooltip text")

    check(mod:is_event_marker_kind(kind) ~= true, kind .. ": must not be treated as an event marker")

    -- The family shares the vanilla objective tint so the radar reads as the same
    -- family as the on-screen HUD marker. Daemonic growth is the exception: it is
    -- its own configurable category with a colour of its own.
    local expected = kind == "mission_objective_growth"
        and color_settings.mission_objective_growth_color
        or color_settings.vanilla_objective_color
    local outline = env.NEARBY_OUTLINE_COLOR_BY_KIND[kind]

    check(type(expected) == "table", kind .. ": expected color is not exported")

    if type(expected) == "table" and type(outline) == "table" then
        for channel = 1, 4 do
            check(outline[channel] == expected[channel],
                kind .. ": outline color channel " .. channel .. " is not the vanilla tint")
        end

        for channel = 1, 4 do
            check(color[channel] == expected[channel],
                kind .. ": marker color channel " .. channel .. " is not the vanilla tint")
        end
    end
end

-- Its own configurable category: dropdown, colour and defaults of its own,
-- rather than borrowing the generic objective category's.
local growth_default = color_settings.mission_objective_growth_color

check(type(growth_default) == "table"
    and growth_default[2] == 186 and growth_default[3] == 124 and growth_default[4] == 0,
    "the daemonic growth default colour is not the requested one")
check(data_source:find('_icon_distance_off_dropdown("show_mission_objective_growth"', 1, true) ~= nil,
    "daemonic growth has no display mode dropdown")
check(color_settings.anchored_color_settings
    and color_settings.anchored_color_settings.show_mission_objective_growth ~= nil,
    "daemonic growth has no colour sliders of its own")
-- Targets to destroy likewise: a dropdown and icon and highlight colours of
-- their own, defaulting to the objective tint of the category they came from.
check(data_source:find('_icon_distance_off_dropdown("show_mission_objective_destroy"', 1, true) ~= nil,
    "targets to destroy have no display mode dropdown")
check(color_settings.anchored_color_settings
    and color_settings.anchored_color_settings.show_mission_objective_destroy ~= nil,
    "targets to destroy have no colour sliders of their own")

-- Puzzle devices change only which colour they are looked up under. These two
-- are colour kinds and nothing else: no presentation, no dropdown, no scale
-- group, so a puzzle keeps its category's icon and settings.
local MINIGAME_COLOR_KINDS = {
    mission_objective_minigame_waiting = "waiting",
    mission_objective_minigame_active = "active",
}

local runtime_source = assert(io.open("Radar/scripts/mods/Radar/Radar_runtime_helpers.lua")):read("*a")
local minigame_colors = {}

for color_kind, state in pairs(MINIGAME_COLOR_KINDS) do
    local color = mod:get_marker_color(color_kind)

    check(type(color) == "table" and #color == 4, color_kind .. ": colour is not configurable")
    check(mod:get_marker_color_kind("mission_objective_hacking", { minigame_state = state }) == color_kind,
        state .. ": does not map to its colour kind")
    check(hud_source:find("    " .. color_kind .. " = {", 1, true) == nil,
        color_kind .. ": must not have a presentation, it is a colour key only")

    if type(color) == "table" then
        minigame_colors[state] = color
    end
end

-- A device with no puzzle, and one whose state is unknown, keep their own kind.
check(mod:get_marker_color_kind("mission_objective_hacking", nil) == "mission_objective_hacking",
    "a marker without a puzzle must keep its own colour")
check(mod:get_marker_color_kind("mission_objective_other", { minigame_state = "complete" })
    == "mission_objective_other",
    "an unknown puzzle state must fall back to the marker's own colour")

-- Red for wanting a player, yellow for having one: they have to be told apart at
-- a glance, and neither may be the shared objective tint.
local waiting_color = minigame_colors.waiting
local active_color = minigame_colors.active
local vanilla = color_settings.vanilla_objective_color

if type(waiting_color) == "table" and type(active_color) == "table" then
    local same_as_each_other = true
    local waiting_is_vanilla = true

    for channel = 1, 4 do
        if waiting_color[channel] ~= active_color[channel] then
            same_as_each_other = false
        end

        if type(vanilla) == "table" and waiting_color[channel] ~= vanilla[channel] then
            waiting_is_vanilla = false
        end
    end

    check(not same_as_each_other, "the two puzzle states default to the same colour")
    check(not waiting_is_vanilla, "a waiting puzzle is not distinguishable from a plain objective marker")
    check(waiting_color[2] > waiting_color[3] and waiting_color[2] > waiting_color[4],
        "a waiting puzzle should default to red")
    check(active_color[2] > 200 and active_color[3] > 150 and active_color[4] < 150,
        "a puzzle being solved should default to yellow")
end

-- Both sit under the hacking terminal option, where every puzzle device is
-- configured, so the sliders are reachable in the settings menu.
local anchored = color_settings.anchored_color_settings
    and color_settings.anchored_color_settings.show_mission_objective_hacking or nil
local anchored_prefixes = {}

for i = 1, (anchored and #anchored or 0) do
    anchored_prefixes[anchored[i].prefix] = true
end

check(anchored_prefixes.mission_objective_minigame_waiting_marker == true,
    "the waiting colour has no sliders under the hacking terminal option")
check(anchored_prefixes.mission_objective_minigame_active_marker == true,
    "the in-progress colour has no sliders under the hacking terminal option")

-- Both the radar marker and its screen bracket have to follow the state, or a
-- puzzle's dot and its outline disagree.
check(hud_source:find("_marker_color_kind(target_kind, meta)", 1, true) ~= nil,
    "the radar marker does not follow the puzzle state")
check(runtime_source:find("marker_color_kind(mod, kind, target.meta)", 1, true) ~= nil,
    "the screen highlight does not follow the puzzle state")

-- Every objective kind wears the frame the game draws around its own objective
-- markers, at one shared size, so the family reads as one group. The icon rides
-- the overlay layer and is sized as a ratio of the frame, which is what keeps
-- the fit through the icon-scale slider.
local LF = string.char(10)
local OBJECTIVE_FRAME_SIZE = tonumber(hud_source:match("local OBJECTIVE_FRAME_SIZE = (%d+)"))
-- Read out of the table the renderer uses, not repeated here: the point of the
-- table is that a category can be retuned on its own, so the spec has to check
-- the properties every entry must hold rather than the numbers themselves.
local ICON_SIZE_BLOCK = hud_source:match("local OBJECTIVE_ICON_SIZE_BY_KIND = {(.-)" .. LF .. "}")
local ICON_SIZE_BY_KIND = {}

if ICON_SIZE_BLOCK ~= nil then
    for kind, size in ICON_SIZE_BLOCK:gmatch("([%a_]+) = (%d+),") do
        ICON_SIZE_BY_KIND[kind] = tonumber(size)
    end
end

check(ICON_SIZE_BLOCK ~= nil, "the per-category icon sizes are missing")

-- These numbers are tuned by eye against the game's own marker and are expected
-- to change. Pinning them here would turn every deliberate adjustment into a
-- test failure, which is the opposite of what the table is for, so what is
-- checked is that each category has a size of its own and that the size is one
-- the renderer can actually draw.
--
-- Parity is deliberately not checked. The renderer moves the icon to the nearer
-- integer of the frame's parity at every scale, so an odd nominal size is
-- centred exactly like an even one -- verified across sizes 10 to 72 below. An
-- earlier version of this spec required even sizes, which was left over from
-- before that correction existed and rejected a perfectly good hand-tuned value.
for _, kind in ipairs(KINDS) do
    local icon_size = ICON_SIZE_BY_KIND[kind]

    check(icon_size ~= nil, kind .. " has no icon size of its own")

    -- Guarded, so a missing entry is one reported defect rather than a crash
    -- that hides every check after it.
    if icon_size ~= nil then
        check(icon_size >= 4, kind .. " has an icon size of " .. icon_size
            .. ", below the minimum the renderer will draw")
        -- Inside the frame, or it is not an icon in a diamond any more.
        check(icon_size < OBJECTIVE_FRAME_SIZE,
            kind .. " fills its whole frame, which draws it larger than the game's marker")
    end
end

-- Independently tunable is the whole point: sharing one number is what made
-- tuning the scanner move the servo skull.
check(ICON_SIZE_BLOCK ~= nil and ICON_SIZE_BLOCK:find("OBJECTIVE_ICON_SIZE", 1, true) == nil,
    "the categories share a size symbol again, so one cannot be tuned alone")

check(hud_source:find('local OBJECTIVE_FRAME_ICON = "content/ui/materials/hud/interactions/frames/point_of_interest_top"',
    1, true) ~= nil, "the objective frame material is missing")
check(OBJECTIVE_FRAME_SIZE ~= nil, "the shared objective frame size is missing")

for i = 1, #KINDS do
    local kind = KINDS[i]
    local block = hud_source:match(LF .. "    " .. kind .. " = {(.-)" .. LF .. "    },")

    check(block ~= nil, kind .. ": presentation block not found")

    if block then
        check(block:find("icon = OBJECTIVE_FRAME_ICON", 1, true) ~= nil,
            kind .. ": does not wear the objective frame")
        check(block:find('overlay_icon = "content/ui/materials/', 1, true) ~= nil,
            kind .. ": has no icon on the overlay layer")
        check(block:find("size = OBJECTIVE_FRAME_SIZE", 1, true) ~= nil,
            kind .. ": does not share the family frame size")
        check(block:find("background_base_size = OBJECTIVE_FRAME_SIZE", 1, true) ~= nil,
            kind .. ": has no frame size to scale its icon against")
        -- The arrow derives from the final rendered marker size, so it scales
        -- with the frame and sits against it the way every other marker's does.
        -- An override would pin it to a fixed size and detach it.
        check(block:find("arrow_base_size", 1, true) == nil,
            kind .. ": pins its arrow to a fixed size instead of the rendered frame")

        -- The renderer sizes the icon as `size * (overlay_base / background_base)`,
        -- and both bases are the frame size here, so the nominal size is what
        -- gets drawn: each icon must keep the size it had before the frame was
        -- added, so adding the frame changes nothing but the frame. Retuning the
        -- frame size deliberately does not fail this -- it is the knob for how
        -- much room the diamond leaves.
        -- The sizes are named constants now, so the symbol is resolved rather
        -- than read as a literal.
        -- Each presentation names its own entry in the size table, so the
        -- symbol is resolved through it rather than read as a literal.
        local overlay_kind = block:match("overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND%.([%a_]+)")
        local overlay_base = overlay_kind and ICON_SIZE_BY_KIND[overlay_kind]
            or tonumber(block:match("overlay_base_size = (%d+)"))

        check(overlay_kind == kind,
            kind .. ": takes its icon size from " .. tostring(overlay_kind) .. " rather than its own entry")
        check(overlay_base ~= nil, kind .. ": its icon size does not resolve to a number")

    end
end

-- The backplate is an opt-in layer drawn before the base icon. Enemy markers
-- compose their own coloured background into the base layer and must keep doing
-- so, since the radar background is itself configurable and they need contrast.
local widgets_source = assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hud_widgets.lua")):read("*a")
local plate_pass_at = widgets_source:find('value_id = "plate_icon"', 1, true)
local icon_pass_at = widgets_source:find('value_id = "icon"', 1, true)

check(plate_pass_at ~= nil, "the backplate pass is missing")
check(plate_pass_at ~= nil and icon_pass_at ~= nil and plate_pass_at < icon_pass_at,
    "the backplate is not drawn before the base icon")
-- The gate has to be on the pass itself, not merely defined somewhere: without
-- it the plate would draw behind every marker in the game.
-- A window after the pass starts, rather than a non-greedy match: the pass
-- contains a nested `style = { ... },` that any lazy pattern stops at first.
local plate_pass_block = plate_pass_at and widgets_source:sub(plate_pass_at, plate_pass_at + 600) or nil

check(plate_pass_block ~= nil
    and plate_pass_block:find("visibility_function = WidgetVisibility.has_plate_icon", 1, true) ~= nil,
    "the backplate pass has no visibility gate, so it would draw on every marker")
check(widgets_source:find("has_plate_icon = function(content)", 1, true) ~= nil,
    "the backplate visibility function is missing")
check(widgets_source:find("widget.content.plate_icon = nil", 1, true) ~= nil,
    "the backplate is not cleared when a pooled widget is reused")
check(hud_source:find("local plate_icon = visual and visual.plate_icon or nil", 1, true) ~= nil
    and hud_source:find("content.plate_icon = plate_icon", 1, true) ~= nil,
    "the backplate is not driven by an explicit marker property")

-- An enemy's own visual, shared by its kind, never names a plate; only threat awareness gives an
-- enemy one, per unit.
local enemy_visual_block = hud_source:match("local function _enemy_radar_visual(.-)" .. LF .. "local function ")

check(enemy_visual_block ~= nil and enemy_visual_block:find("plate_icon", 1, true) == nil,
    "the enemy visual shared by a kind must not use the backplate layer")

for i = 1, #KINDS do
    local kind = KINDS[i]
    local block = hud_source:match(LF .. "    " .. kind .. " = {(.-)" .. LF .. "    },")

    check(block ~= nil and block:find("plate_icon = OBJECTIVE_PLATE_ICON", 1, true) ~= nil,
        kind .. ": does not opt into the backplate")
end

-- A daemonic growth is recognised by its objective's own type, `demolition`.
-- The objective name differs on every mission running the event, so a name list
-- only ever covered the missions written into it; and the targets'
-- `_ui_target_type=demolition` is only the game's marker style for "destroy
-- this", which ice, tanks and cogitators carry under other objectives.
check(objectives_source:find('or rawget(objective, "_objective_type") ~= "demolition" then', 1, true) ~= nil
    and objectives_source:find("                _note_growth_objective(name, objective)", 1, true) ~= nil,
    "growth objectives are not recognised by their objective's own type")
check(expeditions_source:find("_note_growth_objective_target", 1, true) == nil
    and objectives_source:find("_note_growth_objective_target", 1, true) == nil,
    "growth objectives are recognised by their targets' marker style again")
check(objectives_source:find('return "mission_objective_destroy"', 1, true) ~= nil,
    "targets to destroy are not classified as their own kind")
check(expeditions_source:find('_corruptor_event"', 1, true) == nil
    and objectives_source:find('_corruptor_event"', 1, true) == nil
    and expeditions_source:find("string_sub(objective_name, -#suffix)", 1, true) == nil
    and objectives_source:find("string_sub(objective_name, -#suffix)", 1, true) == nil,
    "growth objectives are matched on their name again")
-- Remembered per objective name, which the next mission may reuse.
check(objectives_source:find("        table_clear(_growth_objective_by_name)", 1, true) ~= nil,
    "a growth recognised in one mission carries into the next")
-- The game marks a growth's demolition targets only to hang its pointers off
-- them, under a metre from the centre eye. Its marker must not override the
-- start-marker filter for them, or four markers stack on one spot.
-- And a growth's alone: under any other objective those targets are the things
-- to destroy, and the override stands for them.
check(objectives_source:find("                    and (not game_marks_unit" .. LF
    .. "                        or (_is_growth_objective_name(objective_name)" .. LF
    .. '                            and _safe_objective_target_field(extension, "_ui_target_type") == "demolition")) then',
    1, true) ~= nil,
    "the growth exception to the game's marker is missing, or reaches other objectives")
-- Only the icon changes for a daemonic growth step, and the shared presentation
-- table means an override has to be reset on every marker or it leaks.
-- Growth is a marker kind of its own, so its icon, size and position live in its
-- own presentation. Carried as an override on another kind's presentation, any
-- per-icon property set for that kind reached the growth marker too.
check(hud_source:find('overlay_icon = "content/ui/materials/icons/circumstances/havoc/havoc_mutator_parasite"',
    1, true) ~= nil,
    "the growth icon is missing from its own presentation")
check(objectives_source:find('return "mission_objective_growth"', 1, true) ~= nil,
    "growth units are not classified as their own kind")
check(hud_source:find("objective_overlay_icon", 1, true) == nil
    and expeditions_source:find("objective_overlay_icon", 1, true) == nil
    and objectives_source:find("objective_overlay_icon", 1, true) == nil,
    "the icon override machinery is still present alongside the growth kind")

-- Its own kind purely for its visuals: it shares the generic category's
-- dropdown, colour and scale group, so it needs no settings of its own.
check(mod:get_marker_scale_group("mission_objective_growth") == "mission_objective_group",
    "the growth kind is not in the mission objective scale group")
check(mod:get_icon_distance_marker_display_mode("mission_objective_growth")
    == settings_store.show_mission_objective_other,
    "the growth kind does not follow the generic objective dropdown")

local growth_color = mod:get_marker_color("mission_objective_growth")

check(type(growth_color) == "table" and #growth_color == 4,
    "the growth kind has no resolvable colour")
check(env.NEARBY_OUTLINE_COLOR_BY_KIND.mission_objective_growth ~= nil,
    "the growth kind has no outline colour")
check(env.SCREEN_HIGHLIGHT_Z_OFFSET_BY_KIND.mission_objective_growth ~= nil,
    "the growth kind has no screen highlight offset")

-- The plate defaults to the near-black the game uses behind its own objective
-- markers, and is configurable. One colour for the family, since they share the
-- frame.
local background_color = mod:get_configurable_color("mission_objective_background_marker")

check(type(background_color) == "table" and #background_color == 4,
    "the objective background colour is not configurable")

if type(background_color) == "table" then
    check(background_color[2] < 60 and background_color[3] < 60 and background_color[4] < 60,
        "the objective background does not default to near-black")
end

check(color_settings.anchored_color_settings
    and color_settings.anchored_color_settings.mission_objective_icon_scale ~= nil,
    "the objective background colour has no sliders in the mission objective group")
check(hud_source:find("presentation.plate_color = _configured_objective_background_color", 1, true) ~= nil,
    "the backplate does not use the configured colour")

-- This module body sits near LuaJIT's ceiling of 200 locals in one function.
-- Crossing it is a load-time error, not a subtle one, but it is worth catching
-- here rather than in game.
local expeditions_locals = 0

for _ in expeditions_source:gmatch(LF .. "    local [_%a]") do
    expeditions_locals = expeditions_locals + 1
end

check(expeditions_locals < 200,
    "Radar_expeditions.lua declares " .. expeditions_locals .. " top level locals; LuaJIT allows 200")

local objectives_locals = 0

for _ in objectives_source:gmatch(LF .. "    local [_%a]") do
    objectives_locals = objectives_locals + 1
end

check(objectives_locals < 200,
    "Radar_mission_objectives.lua declares " .. objectives_locals .. " top level locals; LuaJIT allows 200")

-- The feature modules split out of those two share the same ceiling.
for label, source in pairs({
    ["Radar_players.lua"] = players_source,
    ["Radar_pickups.lua"] = pickups_source,
    ["Radar_events.lua"] = events_source,
    ["Radar_pox_gas.lua"] = pox_gas_source,
    ["compatibility/Radar_respawn_rewind.lua"] = respawn_rewind_source,
    ["compatibility/Radar_safe_route.lua"] = safe_route_source,
    ["Radar_highlight_outlines.lua"] = highlight_outlines_source,
}) do
    local count = 0

    for _ in source:gmatch(LF .. "    local [_%a]") do
        count = count + 1
    end

    check(count < 200, label .. " declares " .. count .. " top level locals; LuaJIT allows 200")
end

-- The same ceiling applies to a file's main chunk, and the HUD element declares
-- its constants there. It has less room left than the line count suggests.
local hud_locals = 0

for _ in hud_source:gmatch(LF .. "local [_%a]") do
    hud_locals = hud_locals + 1
end

check(hud_locals < 200,
    "Radar_hud_element.lua declares " .. hud_locals .. " file level locals; LuaJIT allows 200")

for label, source in pairs({
    ["compatibility/Radar_strikemap.lua"] = strikemap_source,
    ["ui/Radar_strikemap_geometry.lua"] = strikemap_geometry_source,
}) do
    local count = 0

    for _ in source:gmatch(LF .. "local [_%a]") do
        count = count + 1
    end

    check(count < 200, label .. " declares " .. count .. " file level locals; LuaJIT allows 200")
end

-- The frame is the base layer and carries the family's identity, so it has a
-- colour of its own; the marker colour, and any puzzle state colour, belongs to
-- the icon drawn on top of it.
check(hud_source:find("presentation.overlay_color = marker_color", 1, true) ~= nil,
    "the icon does not follow the marker colour")
check(hud_source:find("presentation.color = _configured_objective_frame_color(marker_color)", 1, true) ~= nil,
    "the frame does not take its own colour")

local frame_color = mod:get_configurable_color("mission_objective_frame_marker")
local vanilla = color_settings.vanilla_objective_color

check(type(frame_color) == "table" and #frame_color == 4, "the frame colour is not configurable")

if type(frame_color) == "table" and type(vanilla) == "table" then
    for channel = 1, 4 do
        check(frame_color[channel] == vanilla[channel],
            "the frame colour does not default to the vanilla objective tint")
    end
end

-- The servo skull already carries a vanilla on-screen objective marker, so a
-- second screen-space highlight bracket around the same object is redundant.
check(env.NEARBY_HIGHLIGHT_EXCLUDED_KINDS ~= nil, "NEARBY_HIGHLIGHT_EXCLUDED_KINDS is missing")
check(env.NEARBY_HIGHLIGHT_EXCLUDED_KINDS
    and env.NEARBY_HIGHLIGHT_EXCLUDED_KINDS.mission_objective_servo_skull == true,
    "the servo skull is not excluded from nearby highlights")
check(env.NEARBY_HIGHLIGHT_EXCLUDED_KINDS
    and env.NEARBY_HIGHLIGHT_EXCLUDED_KINDS.mission_objective_scanner == nil,
    "only the servo skull should be excluded from nearby highlights")
check(tracking_source:find("NEARBY_HIGHLIGHT_EXCLUDED_KINDS[kind]", 1, true) ~= nil,
    "the highlight exclusion set is never consulted")
-- The radar highlight and the screen-space bracket are two separate gates, and
-- the bracket one used to skip the exclusion list, so an excluded kind still got
-- a bracket drawn around it in the world.
check(runtime_source:find("NEARBY_HIGHLIGHT_EXCLUDED_KINDS[kind]", 1, true) ~= nil,
    "the screen highlight bracket does not honour the exclusion set")

-- The flying skull bobs constantly, so the shared deadzone reads it as a floor
-- change, and it must never be hidden for being above or below the player.
check(tracking_source:find("VERTICAL_ARROW_Z_DEADZONE_BY_KIND", 1, true) ~= nil,
    "per-kind vertical arrow deadzone is missing")
check(tracking_source:find("mission_objective_servo_skull = 6", 1, true) ~= nil,
    "the servo skull has no raised vertical arrow deadzone")
check(tracking_source:find("_is_vertical_hide_exempt(kind)", 1, true) ~= nil,
    "the vertical hide exemption is never consulted")
-- Every objective kind is exempt, matched by predicate rather than listed.
check(tracking_source:find("_is_mission_objective_marker_kind(kind)", 1, true) ~= nil
    and tracking_source:find("VERTICAL_HIDE_EXEMPT_KINDS[kind] == true or _is_mission_objective_marker_kind(kind)",
        1, true) ~= nil,
    "objective kinds are not covered by the vertical hide exemption")
check(tracking_source:find("MOVING_TRACK_KINDS", 1, true) ~= nil,
    "the servo skull position refresh is missing")

-- Presence, not visibility: filtering bare objective steps on whether the game
-- is currently drawing their marker would make them blink with distance.
check(runtime_source:find("function _refresh_world_marker_units", 1, true) ~= nil,
    "the world marker unit set is missing")
check(runtime_source:find("marker.draw", 1, true) ~= nil
    and objectives_source:find("_refresh_world_marker_units(_scratch_world_marker_units)", 1, true) ~= nil,
    "the objective scan does not build the world marker set")
check(objectives_source:find("_objective_world_marker_seen[objective_name] == true", 1, true) ~= nil,
    "the world marker filter is not guarded by whether the list covers the objective")
-- The guard is a mission-long latch: rebuilt per scan, an objective whose last
-- unit is finished looks the same as one the list never described, and the
-- filter switches itself off exactly when it is needed.
check(objectives_source:find("table_clear(_objective_world_marker_seen)", 1, true) ~= nil
    and select(2, objectives_source:gsub("table_clear%(_objective_world_marker_seen%)", "")) == 1,
    "the world marker coverage latch must be cleared once per mission, not once per scan")

-- No positional offsets: the sizes above are even and the renderer corrects the
-- parity everywhere else, so nothing is nudged by hand.
check(OBJECTIVE_FRAME_SIZE ~= nil and OBJECTIVE_FRAME_SIZE % 2 == 0,
    "an odd frame size needs a parity correction at 100%, where none should be needed")
check(hud_source:find("overlay_offset_x", 1, true) == nil
    and hud_source:find("overlay_offset_base_size", 1, true) == nil,
    "per-icon positional offsets are back; link the icon to the frame size instead")

-- The vertical arrow. Where it sits and how big it is are two separate
-- proportions of the marker, so that its size can be tuned without walking it
-- across the marker -- which is what an overlap-based placement did, because
-- shrinking the arrow shrank the overlap and pushed the arrow outwards.
--
-- The constants are read out of the source rather than repeated here: a mirror
-- of the formula written from memory compares the spec against itself and
-- passes whatever the code does.
local ARROW_CENTRE_RATIO = tonumber(hud_source:match("local VERTICAL_ARROW_CENTRE_RATIO = ([%d.]+)"))
local ARROW_SIZE_RATIO = tonumber(hud_source:match("local VERTICAL_ARROW_SIZE_RATIO = ([%d.]+)"))
local ARROW_MIN_SIZE = tonumber(hud_source:match("local VERTICAL_ARROW_MIN_SIZE = (%d+)"))

check(ARROW_CENTRE_RATIO ~= nil and ARROW_SIZE_RATIO ~= nil and ARROW_MIN_SIZE ~= nil,
    "the arrow proportions are missing")

-- Both halves of the geometry must actually use them, or the constants are
-- decoration and the formula is still whatever it was.
check(hud_source:find("math_floor(arrow_base * VERTICAL_ARROW_SIZE_RATIO + 0.5)", 1, true) ~= nil,
    "the arrow size is not derived from its ratio")
check(hud_source:find("local arrow_centre = arrow_base * VERTICAL_ARROW_CENTRE_RATIO", 1, true) ~= nil,
    "the arrow placement is not derived from its centre ratio")
check(hud_source:find("arrow_centre - arrow_size * 0.5", 1, true) ~= nil,
    "the arrow is not centred on its anchor")
-- What this replaced, in both of its forms. The pixel sums held only at the
-- default size; the overlap tied placement to size.
check(hud_source:find("arrow_base * 0.45 + 1", 1, true) == nil
    and hud_source:find("math_floor(arrow_size * 0.5 + 1) + 2", 1, true) == nil
    and hud_source:find("VERTICAL_ARROW_OVERLAP_RATIO", 1, true) == nil,
    "the arrow placement is tied to its size again")

check(hud_source:find("local arrow_base = arrow_size_base or base_size", 1, true) ~= nil,
    "the arrow no longer sizes off the override")
check(hud_source:find("arrow_base_size", 1, true) ~= nil, "the arrow size override is missing")

local function arrow_geometry(base_size, arrow_base_size, size_ratio)
    local arrow_base = arrow_base_size or base_size
    local arrow_size = math.max(ARROW_MIN_SIZE,
        math.floor(arrow_base * (size_ratio or ARROW_SIZE_RATIO) + 0.5))
    local inset = (base_size - arrow_base) * 0.5
    local offset = math.floor(inset + arrow_base * ARROW_CENTRE_RATIO - arrow_size * 0.5 + 0.5)

    return arrow_size, offset - base_size * 0.5, offset + arrow_size - base_size, offset + arrow_size * 0.5
end

-- The point of splitting the two proportions: resizing the arrow must leave it
-- where it was. Under the old overlap this was false by construction -- a
-- quarter of the size change moved the arrow every time.
for _, base in ipairs({ OBJECTIVE_FRAME_SIZE, 25, 14 }) do
    for percent = 50, 200, 10 do
        local size = math.floor(base * percent / 100 + 0.5)
        local _, _, _, small_centre = arrow_geometry(size, nil, ARROW_SIZE_RATIO * 0.6)
        local _, _, _, large_centre = arrow_geometry(size, nil, ARROW_SIZE_RATIO * 1.4)

        check(math.abs(small_centre - large_centre) <= 1,
            "resizing the arrow moves it by " .. (large_centre - small_centre)
                .. "px on a " .. size .. "px marker, so size and placement are still coupled")
    end
end

-- The arrow is a secondary indicator. It reading as a second marker beside the
-- first is the thing being guarded against here.
-- What the user sees as the arrow drifting away is the part of it hanging past
-- the marker's corner. Under the old pixel sums that ran from nothing at half
-- scale to a sixth of the marker at double; it has to stay inside a narrow band.
for _, base in ipairs({ OBJECTIVE_FRAME_SIZE, 25, 14 }) do
    local lowest_ratio, highest_ratio = math.huge, -math.huge

    for percent = 50, 200 do
        local size = math.floor(base * percent / 100 + 0.5)
        local arrow_size, _, overhang, centre = arrow_geometry(size, nil)

        -- The placement guarantee, stated exactly: the arrow's centre never
        -- lands more than a pixel from its nominal anchor, at any scale. This is
        -- what the old pixel sums broke -- they put the centre at a fraction of
        -- the marker that moved with the marker's size.
        check(math.abs(centre - size * ARROW_CENTRE_RATIO) <= 1,
            "the arrow centre on a " .. size .. "px marker sits "
                .. string.format("%.1f", centre - size * ARROW_CENTRE_RATIO)
                .. "px from its anchor")
        -- And it stays attached: at least half of it overlaps the marker.
        check(overhang <= arrow_size * 0.5,
            "the arrow hangs " .. overhang .. "px past a " .. size
                .. "px marker, which is more than half of its own " .. arrow_size .. "px")

        -- Below the legibility floor the arrow stops being a proportion of
        -- anything on purpose, so those sizes are not part of the band. The
        -- floor only ever makes the arrow larger, never smaller, which is what
        -- keeps a tiny marker's arrow readable.
        if size * ARROW_SIZE_RATIO >= ARROW_MIN_SIZE then
            lowest_ratio = math.min(lowest_ratio, arrow_size / size)
            highest_ratio = math.max(highest_ratio, arrow_size / size)
        else
            check(arrow_size == ARROW_MIN_SIZE,
                "a " .. size .. "px marker's arrow is not held at the legibility floor")
        end
    end

    check(highest_ratio - lowest_ratio < 0.1,
        "the arrow size on a " .. base .. "px marker swings from "
            .. string.format("%.2f to %.2f", lowest_ratio, highest_ratio)
            .. " of the marker across the scale range")
    check(highest_ratio <= 0.4,
        "the arrow reaches " .. string.format("%.2f", highest_ratio) .. " of a " .. base
            .. "px marker, which reads as a second marker rather than an elevation hint")
end

-- The placement was calibrated by eye and is being kept; only the size changed.
-- The frame is 26px with a 12px icon inside it, so an arrow larger than the icon
-- is the complaint this is guarding against.
local default_arrow_size, _, _, default_centre = arrow_geometry(OBJECTIVE_FRAME_SIZE, nil)

-- Bounded against the frame, which is shared and fixed, rather than against the
-- icon sizes, which are hand-tuned per category: an arrow the size of the whole
-- marker is a defect, an arrow larger than one deliberately small icon is a
-- judgement call and not this spec's to make.
check(default_arrow_size < OBJECTIVE_FRAME_SIZE * 0.5,
    "the arrow is " .. default_arrow_size .. "px on a " .. OBJECTIVE_FRAME_SIZE
        .. "px frame, so it reads as a second marker rather than an elevation hint")
check(math.abs(default_centre - 23.5) <= 1,
    "the arrow centre on the default objective frame moved to " .. default_centre
        .. "px; the calibrated placement is 23px from the marker's corner")

-- One arrow formula for every marker type: the frame is the objective marker's
-- box, so the standard placement already anchors the arrow to it and scales with
-- it. A special case here would be a second thing to keep in step.
check(hud_source:find("local inset = (base_size - arrow_base) * 0.5", 1, true) ~= nil,
    "the arrow placement has diverged from the shared formula")

-- The oversized objective marker must end up with the same arrow as the others.
local nominal_size, nominal_from_centre = arrow_geometry(16, nil)
local override_size, override_from_centre = arrow_geometry(28, 16)

check(override_size == nominal_size, "the overridden arrow is not the size of a nominal marker arrow")
check(override_from_centre == nominal_from_centre, "the overridden arrow does not sit where a nominal one does")

-- Centring. The frame's centre and the icon's half size are floored
-- independently, so they cancel only when the two sizes share a parity. Both
-- nominal sizes are even, but the icon scale is applied to each separately and
-- about half the scale values break the match -- 120% did while 125% did not,
-- which is why no static offset could ever have fixed it. The renderer moves the
-- icon to the nearer integer of the frame's parity instead.
check(hud_source:find("if (overlay_size - size) % 2 ~= 0 then", 1, true) ~= nil,
    "the overlay parity correction is missing, so the icon sits half a pixel off at some scales")
check(hud_source:find("local exact_overlay_size = nil", 1, true) ~= nil,
    "the unrounded overlay size is gone, so the correction cannot pick the nearer candidate")
-- Which way it corrects matters as much as that it corrects: always shrinking
-- would centre the icon and quietly bias it a pixel small at every scale that
-- needs a correction. Checked against the source, because a mirror of the rule
-- written here would only ever agree with itself.
check(hud_source:find("if exact_overlay_size > overlay_size or overlay_size <= 4 then", 1, true) ~= nil,
    "the parity correction no longer picks the nearer of the two candidates")

local function overlay_geometry(size, overlay_base, frame_base)
    local exact = size * (overlay_base / frame_base)
    local overlay_size = math.max(4, math.floor(exact + 0.5))

    if (overlay_size - size) % 2 ~= 0 then
        if exact > overlay_size or overlay_size <= 4 then
            overlay_size = overlay_size + 1
        else
            overlay_size = overlay_size - 1
        end
    end

    return overlay_size
end

-- Exact centring at every size the scale slider can produce, for every objective
-- icon, and at a size cost of no more than a pixel.
local grew = 0
local shrank = 0

-- Over the sizes actually in the source, so a hand-tuned value is verified
-- rather than assumed: this is what says an odd nominal size is centred too.
for kind, icon_base in pairs(ICON_SIZE_BY_KIND) do
    for size = 10, 72 do
        local overlay_size = overlay_geometry(size, icon_base, OBJECTIVE_FRAME_SIZE)
        local drawn_left = math.floor(size * 0.5) - math.floor(overlay_size * 0.5)
        local centred_left = (size - overlay_size) / 2
        local uncorrected = math.max(4, math.floor(size * (icon_base / OBJECTIVE_FRAME_SIZE) + 0.5))

        check(drawn_left == centred_left,
            kind .. " sits " .. (drawn_left - centred_left) .. "px off centre in a " .. size .. "px frame")
        check(math.abs(overlay_size - uncorrected) <= 1,
            kind .. " changes size by more than a pixel to stay centred in a " .. size .. "px frame")

        if overlay_size > uncorrected then
            grew = grew + 1
        elseif overlay_size < uncorrected then
            shrank = shrank + 1
        end
    end
end

-- Both directions have to occur. A rule that only ever shrinks is centred but
-- biased, and would leave every corrected icon a pixel smaller than intended.
check(grew > 0 and shrank > 0,
    "the parity correction only ever " .. (grew > 0 and "grows" or "shrinks")
        .. " the icon, so it is biased rather than choosing the nearer size")

-- The corner-anchored overlay is not centred on anything, so it must be left
-- exactly as it was.
local bottom_right_block = hud_source:match('if visual and visual%.overlay_anchor == "bottom_right" then(.-)else')

check(bottom_right_block ~= nil and bottom_right_block:find("overlay_size", 1, true) ~= nil
    and bottom_right_block:find("% 2", 1, true) == nil,
    "the parity correction has leaked into the corner-anchored overlay")


-- Lua locals are invisible above their declaration, so a function written
-- earlier in the file that touches one silently reads nil and writes a global.
-- This has shipped a runtime error once and two dead resets, so it is checked
-- mechanically rather than by eye.
local NEWLINE = string.char(10)
local LINE_PATTERN = "([^" .. NEWLINE .. "]*)" .. NEWLINE .. "?"

local function check_local_use_before_declaration(source, label)
    local declared_at = {}
    local line_number = 0

    for line in source:gmatch(LINE_PATTERN) do
        line_number = line_number + 1

        local name = line:match("^%s*local%s+([_%a][_%w]*)%s*=")
            or line:match("^%s*local%s+function%s+([_%a][_%w]*)")

        if name and declared_at[name] == nil then
            declared_at[name] = line_number
        end
    end

    line_number = 0

    for line in source:gmatch(LINE_PATTERN) do
        line_number = line_number + 1

        -- Only underscore-prefixed file locals; those are the ones this codebase
        -- uses for module state.
        -- Underscore-prefixed names, and ALL-CAPS ones. The lint used to check
        -- only the first, so a reset that touched the upper-case `PROBE` table
        -- from above its declaration wrote a global and read nil at runtime --
        -- caught by a spec, but only after it shipped into a build. Table fields
        -- are rarely upper-case, so this widening costs no false positives here.
        for name in line:gmatch("([_%u][_%w]*)") do
            local declared = declared_at[name]

            if declared and declared > line_number and not line:match("^%s*%-%-") then
                check(false, label .. ": `" .. name .. "` used on line " .. line_number
                    .. " but declared as a local on line " .. declared)
            end
        end
    end
end

-- The growth tentacles are the one marker the mod finds by shape rather than by
-- name, so the numbers that shape is measured against are checked here: they
-- came off a run and a comfortable guess would quietly widen or narrow them.
local growth_eye_link = objectives_source:match("link_squared = ([%d.]+),")

check(growth_eye_link ~= nil, "the tentacle shape has no link distance")

if growth_eye_link ~= nil then
    local link = tonumber(growth_eye_link)

    -- The prefab's widest pair measured 0.407 m, so the link must clear it.
    check(link > 0.407 * 0.407,
        "the tentacle link distance of " .. growth_eye_link .. " m^2 is under the prefab's own 0.407 m pair")
    -- The level's own breakables near an event stood metres apart. A link this
    -- wide would start joining them.
    check(link < 1, "the tentacle link distance of " .. growth_eye_link .. " m^2 is wide enough to join scenery")
end

check(objectives_source:find("cluster_size = 3,", 1, true) ~= nil,
    "a tentacle carries three eyes")

-- A tentacle outlives its own eyes. The shape can only be matched while all
-- three are standing, because a destroyed one leaves the destructible system
-- entirely, so the tentacle has to be remembered by the units it was made of
-- instead of re-derived every scan from whatever is left.
check(objectives_source:find("group_of[units[i]] == nil", 1, true) ~= nil
    and objectives_source:find("group_of[member] = group", 1, true) ~= nil,
    "tentacle eyes are not registered to a tentacle, so the marker dies with the first eye")
-- Both ends of the match, or a new tentacle at a cleared spawn point could
-- absorb the remains of its predecessor.
check(objectives_source:find("if j ~= i and group_of[units[j]] == nil then", 1, true) ~= nil,
    "an eye already belonging to a tentacle can be matched into another one")
-- Presence in the destructible system is the liveness signal, since that is how
-- the game retires an eye.
check(objectives_source:find("if extension_map[member] ~= nil", 1, true) ~= nil,
    "a tentacle's eyes are not checked against the destructible system itself")
-- The marker rides the first eye still standing in registration order, so it
-- moves only when the eye carrying it is destroyed. Checked against the source:
-- registration order is hash order, so a rule taking the last standing eye
-- instead agrees with this one whenever the carrier happens to be last, and a
-- behavioural test cannot be relied on to tell them apart.
check(objectives_source:find("if carrier[group] == nil then", 1, true) ~= nil,
    "the tentacle marker hops to another eye whenever any of them is destroyed")

-- Through the shared claim, so the retirement, liveness and health gates that
-- every other objective marker passes apply to these too -- a growth's
-- tentacles and a Martyr's Skull riddle's alike.
check(objectives_source:find("_claim_mission_objective_unit(member, kind, enabled_by_kind, seen_units, true)", 1, true)
    ~= nil
    and objectives_source:find("_claim_mission_objective_unit(member, kind, GROWTH_EYE.riddle_kind, seen_units, true)",
        1, true) ~= nil,
    "tentacle eyes must be claimed through the shared choke point, not tracked directly")

-- Last of the passes: these units are in no objective system, so they must not
-- take a classification away from one that is.
local tentacle_call = objectives_source:find(LF .. "            _track_growth_tentacle_units(", 1, true)
local target_pass_call = objectives_source:find("_track_mission_objective_units(MISSION_OBJECTIVE_TARGET_SYSTEM", 1, true)

check(tentacle_call ~= nil, "the objective scan never looks for growth tentacles")
check(tentacle_call ~= nil and target_pass_call ~= nil and tentacle_call > target_pass_call,
    "the tentacle pass must run after the objective system's own passes")

-- Quadratic in what the range test lets through, so it needs a ceiling.
check(objectives_source:find("candidate_limit", 1, true) ~= nil,
    "the tentacle pairwise pass is unbounded")

-- An objective the game is itself marking is drawn however far away it is. The
-- signal is the vanilla marker list, which is where the HUD gets its own
-- markers, so the exemption lasts exactly as long as the marker the player can
-- see and no approximation of it has to be maintained alongside.
check(objectives_source:find("function _objective_ignores_radar_range(unit)", 1, true) ~= nil,
    "the range exemption has no accessor")
-- One decision. Each objective system answers "is the HUD showing this" its own
-- way and writes what it knows into one set, so a new objective type adds an
-- answer rather than another branch here.
check(select(2, objectives_source:gsub("function _objective_ignores_radar_range", "")) == 1,
    "the range exemption is decided in more than one place")
-- Without the availability guard, a mission where the list cannot be read would
-- fall back on a stale table from the previous one. And only while the game is
-- drawing its marker: Mortis Trials marks arenas beyond an objective marker's
-- reach. The second line's indentation is the exemption's own; the tentacles'
-- guard shares the first.
check(objectives_source:find(
    "if _world_marker_units_available and _scratch_world_marker_units[unit] == true" .. LF
        .. "            and (_game_draws_marker_on == nil or _game_draws_marker_on(unit)) then", 1, true) ~= nil,
    "the exemption does not check that the marker list was readable")
-- Neither a tentacle nor a scan target reaches the game's marker list, so both
-- need their own system to answer for them, into the shared set.
check(objectives_source:find("return _scratch_objective_range_exempt[unit] == true", 1, true) ~= nil,
    "the systems that never reach the marker list have no way to exempt anything")
check(objectives_source:find("if growth_marked then", 1, true) ~= nil
    and objectives_source:find("_scratch_objective_range_exempt[member] = true", 1, true) ~= nil,
    "tentacles are exempted without checking that the game is marking their growth")
-- A scan target the zone has selected and not yet had scanned is what the
-- vanilla HUD draws its own marker from. Both claim paths, since the fallback
-- one runs whenever the selection cannot be read.
check(select(2, objectives_source:gsub("_scratch_objective_range_exempt%[unit%] = true", "")) == 2,
    "only one of the two scan target paths exempts what it claims")
-- Rebuilt from nothing every scan and before any pass can write to it, so an
-- exemption cannot outlive the state that earned it.
check(objectives_source:find("table_clear(_scratch_inactive_objective_units)", 1, true) ~= nil
    and objectives_source:find("table_clear(_scratch_objective_range_exempt)", 1, true)
        < objectives_source:find(LF .. "            _track_mission_objective_scan_zones(", 1, true),
    "the range exemption set is not cleared ahead of the passes that fill it")

local bypass = tracking_source:find("_objective_ignores_radar_range(unit) then", 1, true)
local range_test = tracking_source:find("if distance_sq_horizontal > max_range_sq and not ignore_range then", 1, true)

check(bypass ~= nil, "the radar target build never consults the game's own markers")
check(bypass ~= nil and range_test ~= nil and bypass < range_test,
    "the exemption is decided after the range test, where it can no longer let anything through")

-- Objectives only. Enemies, pickups and luggables keep their own range rules.
local bypass_block = tracking_source:match("if not ignore_range" .. LF .. "(.-)ignore_range = true")

check(bypass_block ~= nil and bypass_block:find("_is_mission_objective_marker_kind(kind)", 1, true) ~= nil,
    "the range exemption is not restricted to mission objective markers")

-- A kind that is registered everywhere but that no detection path can ever
-- assign costs a settings dropdown, a colour picker and a tooltip in twelve
-- languages for a marker that cannot appear. `mission_objective_console` was
-- exactly that from the first commit of this feature until it was removed, so
-- registration alone is no longer taken as evidence that a kind is real.
--
-- Every kind the scan can produce names itself as a quoted string somewhere in
-- the detection module -- a claim, a dedicated system's kind, an interaction
-- type's mapping, or the resolver's own fallback. The registry uses bare table
-- keys, so being registered does not satisfy this.
for _, kind in ipairs(KINDS) do
    check(objectives_source:find('"' .. kind .. '"', 1, true) ~= nil,
        kind .. " is registered as a marker kind but no detection path can produce it")
end

-- And the reverse: nothing may be registered that is not in this spec's list,
-- so a new kind cannot be added to the settings without being swept here.
local registry = objectives_source:match("local MISSION_OBJECTIVE_MARKER_KINDS = {(.-)" .. LF .. "    }")

check(registry ~= nil, "the marker kind registry is missing")

if registry ~= nil then
    local registered = 0

    for _ in registry:gmatch("mission_objective_[%a_]+ = true") do
        registered = registered + 1
    end

    check(registered == #KINDS,
        "the detection module registers " .. registered .. " marker kinds but this spec sweeps " .. #KINDS)
end

-- The standing rule for this whole family: an objective the game is currently
-- pointing at is represented on the radar. Two of the objective filters are
-- guesses about which of an objective's units is the live one, and the game's
-- marker is not a guess, so it overrides both. Power Matrix filed an elevator's
-- call point and the platform it takes you to under one objective, and only the
-- call point claimed the start-marker flag, so the platform was dropped as an
-- unused alternative while the game was drawing an objective marker on it.
-- The one exception, a growth's demolition targets, is pinned where the stacking
-- it prevents is described; the override itself must stay for everything else.
-- A container still holding its objective's luggable is exempt too, on the
-- line just before the override.
local start_marker_filter_head = objectives_source:find(
    "if keep" .. LF
        .. "                    and _scratch_objective_has_start_marker[objective_name] == true" .. LF
        .. "                    and _scratch_start_marker_by_unit[unit] ~= true" .. LF, 1, true)
local start_marker_filter_tail = start_marker_filter_head and objectives_source:find(
    "                    and LUGGABLE_HOLDER.holds[unit] ~= true" .. LF
        .. "                    and (not game_marks_unit" .. LF, start_marker_filter_head, true)
local start_marker_filter = start_marker_filter_tail ~= nil
    and start_marker_filter_tail - start_marker_filter_head < 600
    or nil
local actionable_filter = objectives_source:find(
    "if keep and not game_marks_unit" .. LF
        .. "                    and has_actionable", 1, true)

check(start_marker_filter ~= nil,
    "the unused-alternative filter can drop a unit the game is pointing at")
check(actionable_filter ~= nil,
    "the position-hint filter can drop a unit the game is pointing at")

-- Read per scan from the game's own list, so the override lasts exactly as long
-- as the marker does. A latch here would keep a unit on the radar for the rest
-- of the mission after one frame of being marked.
check(objectives_source:find("local game_marks_unit = _world_marker_units_available" .. LF
    .. "                    and _scratch_world_marker_units[unit] ~= nil", 1, true) ~= nil,
    "the marker override is not read per unit per scan from the game's own list")

-- A probe key must identify a thing, not a moment: a timestamp for a door that
-- cycles mints a new key forever, and one door wrote 609 of a run's 1629 door
-- lines. Checked at the source: a spec cannot easily reach the door probe.
local door_key = objectives_source:match(
    'local key = string_format%("martyr_skull_door_debug:(.-)' .. LF .. "                %)")

check(door_key ~= nil, "the door probe key is missing")
check(door_key ~= nil and door_key:find("last_state_change", 1, true) == nil,
    "the door probe keys on when the door last changed, so every cycle writes another line")

-- The screen highlight bracket takes its anchor from one of three places, best
-- first: the game's own interaction marker for the unit, the unit's
-- `ui_interaction_marker` node, and failing both the unit's origin -- which on a
-- large prop is its pivot, usually on the floor rather than on the part being
-- aimed at.
local helpers_source = assert(io.open("Radar/scripts/mods/Radar/Radar_runtime_helpers.lua")):read("*a")

check(helpers_source:find("node_position = _safe_unit_node_position(unit, \"ui_interaction_marker\")", 1, true) ~= nil
    and helpers_source:find("anchor_position = node_position or _safe_unit_position(unit)", 1, true) ~= nil,
    "the bracket no longer falls back from the interaction node to the unit's origin")

-- Every `math_`/`table_`/`string_` alias a file uses must also be declared in
-- that file. An undeclared one is a nil call at runtime, and only on the path
-- that uses it -- a probe added `math_min` to a module that had never aliased
-- it, which no test would have reached until it ran in a mission.
--
-- The frontier pattern keeps `_table_size(` from reading as `table_size(`.
local function check_declared_aliases(source, label)
    local declared = {}

    for name in source:gmatch("local ([a-z]+_[a-z]+) = [a-z]+%.[a-z]+") do
        declared[name] = true
    end

    local reported = {}

    for name in source:gmatch("%f[%w_]([a-z]+_[a-z]+)%(") do
        local prefix = name:match("^([a-z]+)_")

        if (prefix == "math" or prefix == "table" or prefix == "string")
            and not declared[name] and not reported[name] then
            reported[name] = true
            check(false, label .. ": uses `" .. name .. "` without declaring it, which is a nil call at runtime")
        end
    end
end

check_declared_aliases(helpers_source, "Radar_runtime_helpers.lua")
check_declared_aliases(expeditions_source, "Radar_expeditions.lua")
check_declared_aliases(objectives_source, "Radar_mission_objectives.lua")
check_declared_aliases(tracking_source, "Radar_tracking.lua")
check_declared_aliases(players_source, "Radar_players.lua")
check_declared_aliases(pickups_source, "Radar_pickups.lua")
check_declared_aliases(events_source, "Radar_events.lua")
check_declared_aliases(pox_gas_source, "Radar_pox_gas.lua")
check_declared_aliases(respawn_rewind_source, "compatibility/Radar_respawn_rewind.lua")
check_declared_aliases(safe_route_source, "compatibility/Radar_safe_route.lua")
check_declared_aliases(definitions_source, "Radar_enemy_definitions.lua")
check_declared_aliases(highlight_outlines_source, "Radar_highlight_outlines.lua")
check_declared_aliases(strikemap_source, "compatibility/Radar_strikemap.lua")
check_declared_aliases(strikemap_geometry_source, "ui/Radar_strikemap_geometry.lua")

-- With no interaction marker from the game -- always the case for a scan target
-- -- the bracket is placed on the fallback position, not the anchor. Objectives
-- are framed on the centre of their box; everything else but the hazard barrels
-- keeps the origin that #103 chose for pickups, whose node floats above them
-- where the prompt goes.
check(helpers_source:find("function _safe_unit_box_center(unit)", 1, true) ~= nil,
    "the box centre helper is missing")
check(helpers_source:find("local ok_box, pose = pcall(box, unit)", 1, true) ~= nil
    and helpers_source:find("local ok_center, center = pcall(translation, pose)", 1, true) ~= nil,
    "the box centre calls engine functions without pcall")
check(helpers_source:find('if type(kind) == "string" and kind:sub(1, 18) == "mission_objective_" then' .. LF
    .. "                position = _safe_unit_box_center(unit)", 1, true) ~= nil,
    "the box centre is not restricted to objectives, so pickups lose the placement #103 gave them")
check(helpers_source:find("            position = position or _safe_unit_position(unit)", 1, true) ~= nil,
    "an objective with no usable box no longer falls back to its origin")

check_local_use_before_declaration(helpers_source, "Radar_runtime_helpers.lua")

-- A tentacle is three destructibles of one prefab. The level's own breakables
-- near a growth can stand as close together as the eyes do, but not as three of
-- one kind.
check(objectives_source:find("if _growth_eye_prefab(units[found[k]]) == prefab then", 1, true) ~= nil,
    "a tentacle can be made of different prefabs, so decoration near a growth is drawn as one")
check(objectives_source:find("        table_clear(GROWTH_EYE.prefab_of)", 1, true) ~= nil,
    "the prefab cache keeps unit references into the next mission")
-- Compared for equality, so a per-unit stand-in would make every unit its own
-- prefab and no tentacle could ever be found.
check(helpers_source:find("function _safe_unit_prefab_name(unit)", 1, true) ~= nil
    and (helpers_source:match("function _safe_unit_prefab_name%(unit%)(.-)" .. LF .. "    end" .. LF) or "")
        :find("tostring(unit)", 1, true) == nil,
    "the prefab read falls back to a per-unit stand-in")

-- Of a bank of identical containers under a luggable objective only those
-- holding a luggable are drawn, and only containers of a prefab found holding
-- one are ever dropped, so the objective's other steps are untouched.
check(objectives_source:find('if rawget(objective, "_objective_type") == "luggable" then', 1, true) ~= nil,
    "luggable objectives are not recognised by their own type")
check(objectives_source:find("if prefab ~= nil and containers ~= nil and containers[prefab] == true then", 1, true)
    ~= nil,
    "containers are dropped without a prefab found holding a luggable")
check(objectives_source:find('and kind ~= "luggable_socket"', 1, true) ~= nil,
    "a socket is taken for a luggable")
check(objectives_source:find("        table_clear(LUGGABLE_HOLDER.prefab_of)", 1, true) ~= nil,
    "the container state keeps unit references into the next mission")

-- Decided where every radar target is built, so the screen highlight follows:
-- a luggable shut in a container the radar is drawing is hidden under it, and
-- while the player carries a luggable the sockets ignore the radar's range and
-- floor, as an objective the game points at does.
check(tracking_source:find("and _luggable_hidden_in_container(unit) then", 1, true) ~= nil,
    "a luggable shut in a drawn container is still drawn under it")
check(tracking_source:find(
    "carrying_luggable = _unit_carries_luggable(player_unit, script_unit and script_unit.has_extension)", 1, true) ~= nil
    and tracking_source:find("if socket_while_carrying then", 1, true) ~= nil,
    "the sockets do not ignore the radar's range while a luggable is carried")
check(tracking_source:find("and not socket_while_carrying", 1, true) ~= nil,
    "the sockets are hidden on another floor while a luggable is carried")
-- A luggable is inside a container only while it is still where it was first
-- seen: a carried one made a valve a container on lm_rails.
check(objectives_source:find("if x ~= nil and _luggable_unmoved(unit, x, y, z) then", 1, true) ~= nil,
    "a carried or dropped luggable makes whatever it is next to a container")
check(objectives_source:find("        table_clear(LUGGABLE_HOLDER.origin)", 1, true) ~= nil,
    "where the luggables were first seen is kept into the next mission")
-- A generic interactable the game has marked as an objective follows that
-- marker, and only an objective marker counts, never the prompt.
check(objectives_source:find(
    'if kind == "mission_objective_other" and interactee_map ~= nil and interactee_map[unit] ~= nil', 1, true) ~= nil,
    "the game's objective marker is followed beyond generic interactables")
check(helpers_source:find('if marker.type == "objective" then', 1, true) ~= nil,
    "the prompt a player gets next to something counts as the game marking an objective")
-- One reading of "carrying a luggable", for the teammates' state and the player.
check(players_source:find("if _unit_carries_luggable(unit, has_extension) then", 1, true) ~= nil,
    "the teammates' luggable state reads the wielded slot its own way")
-- A socket is drawn as what goes into it, decided before its setting is read,
-- and is still a socket to the range rule while a luggable is carried.
local socket_kind_at = tracking_source:find("kind = _luggable_socket_display_kind(unit)", 1, true)
local kind_enabled_at = tracking_source:find("(not _cached_kind_enabled(kind) and not ability_marked_enemy)", 1, true)

check(socket_kind_at ~= nil and kind_enabled_at ~= nil and socket_kind_at < kind_enabled_at,
    "a socket's setting is read before it is drawn as what goes into it")
check(tracking_source:find("if is_socket then", 1, true) ~= nil,
    "a socket drawn as an objective step lost the range rule while a luggable is carried")
check(objectives_source:find("        table_clear(LUGGABLE_HOLDER.socket_objective)", 1, true) ~= nil,
    "the sockets' objectives keep unit references into the next mission")

check_local_use_before_declaration(expeditions_source, "Radar_expeditions.lua")
check_local_use_before_declaration(objectives_source, "Radar_mission_objectives.lua")
check_local_use_before_declaration(tracking_source, "Radar_tracking.lua")
check_local_use_before_declaration(players_source, "Radar_players.lua")
check_local_use_before_declaration(pickups_source, "Radar_pickups.lua")
check_local_use_before_declaration(events_source, "Radar_events.lua")
check_local_use_before_declaration(pox_gas_source, "Radar_pox_gas.lua")
check_local_use_before_declaration(respawn_rewind_source, "compatibility/Radar_respawn_rewind.lua")
check_local_use_before_declaration(safe_route_source, "compatibility/Radar_safe_route.lua")
check_local_use_before_declaration(highlight_outlines_source, "Radar_highlight_outlines.lua")
check_local_use_before_declaration(strikemap_source, "compatibility/Radar_strikemap.lua")
check_local_use_before_declaration(strikemap_geometry_source, "ui/Radar_strikemap_geometry.lua")

-- --------------------------------------------------------------------------------------------
-- Respawn awareness, mirrored from the Respawn Rewind mod's world markers.
-- --------------------------------------------------------------------------------------------

local RESPAWN_KINDS = {
    "respawn_active",
    "respawn_runback",
    "respawn_practice_beacon",
    "respawn_practice_line",
}

local RESPAWN_DEFAULT_BY_KIND = {
    respawn_active = "icon_distance",
    respawn_runback = "icon_distance",
    -- Radar mirrors the markers Respawn Rewind has made; it never asks for its practice mode.
    respawn_practice_beacon = "off",
    respawn_practice_line = "off",
}

for i = 1, #RESPAWN_KINDS do
    local kind = RESPAWN_KINDS[i]
    local setting_id = "show_" .. kind

    check(env.RESPAWN_MARKER_KINDS[kind] == true, kind .. ": missing from RESPAWN_MARKER_KINDS")
    check(mod:get_marker_scale_group(kind) == "respawn_group",
        kind .. ": is in the " .. tostring(mod:get_marker_scale_group(kind)) .. " scale group")
    check(mod:get_icon_distance_marker_display_mode(kind) == RESPAWN_DEFAULT_BY_KIND[kind],
        kind .. ": defaults to " .. tostring(mod:get_icon_distance_marker_display_mode(kind)))

    -- Each dropdown drives its own kind and no other.
    mod:set(setting_id, "icon_only")
    check(mod:get_icon_distance_marker_display_mode(kind) == "icon_only",
        kind .. ": does not follow its own dropdown")

    for j = 1, #RESPAWN_KINDS do
        if j ~= i then
            check(mod:get_icon_distance_marker_display_mode(RESPAWN_KINDS[j]) ==
                RESPAWN_DEFAULT_BY_KIND[RESPAWN_KINDS[j]],
                kind .. ": its dropdown also changed " .. RESPAWN_KINDS[j])
        end
    end

    mod:set(setting_id, nil)

    check(#mod:get_marker_color(kind) == 4, kind .. ": has no marker colour")

    check(hud_source:find("    " .. kind .. " = {", 1, true) ~= nil,
        kind .. ": missing PRESENTATIONS entry")
    check(data_source:find("    " .. setting_id .. " = {", 1, true) ~= nil,
        kind .. ": missing MARKER_DROPDOWN_PRESENTATIONS entry")
    check(localization_source:find("    " .. setting_id .. " = {", 1, true) ~= nil
        and localization_source:find("    " .. setting_id .. "_tooltip = {", 1, true) ~= nil,
        kind .. ": its dropdown has no label or tooltip text")
end

settings_store.respawn_icon_scale = 150
check(mod:get_marker_scale_factor("respawn_group") == 1.5, "the respawn icon size slider is not read")
settings_store.respawn_icon_scale = nil

-- The active respawn and the run-back line matter most when the radar is fullest, so both have to
-- outrank the marker limit, above even the live event markers. The practice set does not.
check(mod:get_target_selection_priority("respawn_active") > 600
    and mod:get_target_selection_priority("respawn_runback") > 600,
    "the live respawn markers do not outrank the live event markers under the marker limit")
check(mod:get_target_selection_priority("respawn_active")
    > mod:get_target_selection_priority("respawn_runback"),
    "the run-back line is not ranked below the active respawn")
check(mod:get_target_selection_priority("respawn_practice_beacon") == 0
    and mod:get_target_selection_priority("respawn_practice_line") == 0,
    "a practice marker competes with the live markers under the marker limit")
check(mod:get_target_render_layer("respawn_active") > mod:get_target_render_layer("respawn_runback"),
    "the active respawn does not draw above the run-back line")

-- A respawn marker is neither an item nor an enemy. The item tag filter must not hide it, but a
-- beacon on another floor is still worth an arrow, and it is never dropped for being up or down.
check(tracking_source:find("        if RESPAWN_MARKER_KINDS[kind] then" .. LF
    .. "            return false" .. LF
    .. "        end" .. LF .. LF
    .. "        return true", 1, true) ~= nil,
    "a respawn marker is still treated as an item by the tag filter")
check(tracking_source:find("        if RESPAWN_MARKER_KINDS[kind] then" .. LF
    .. "            return true" .. LF
    .. "        end", 1, true) ~= nil,
    "respawn markers lost their vertical arrows")

-- The active respawn and the run-back line are where a dead teammate comes back and the line the
-- team has to hold, so beyond the radar range they are pinned to its edge rather than dropped.
local ignore_range_body = tracking_source:match("function _ignore_radar_range_for_kind%(kind%)(.-)" .. LF .. "    end")
check(ignore_range_body ~= nil
    and ignore_range_body:find('if kind == "respawn_active" or kind == "respawn_runback" then' .. LF
        .. "            return true", 1, true) ~= nil,
    "the active respawn and the run-back line are dropped beyond the radar range")
check(tracking_source:find("RESPAWN_MARKER_KINDS[kind] == true" .. LF
    .. "                priority_target_cache[kind] = is_priority_target", 1, true) ~= nil,
    "respawn markers never reach the priority and render layer lookup")

for i = 1, #RESPAWN_KINDS do
    check(tracking_source:find("        " .. RESPAWN_KINDS[i] .. " = true,", 1, true) ~= nil,
        RESPAWN_KINDS[i] .. ": is not exempt from the vertical hide threshold")
end

-- The scan has to run in the block that rebuilds the tracked points, or its points are wiped
-- again on the same tick. The 12 space indent is that block; the declaration near the top has 4.
local respawn_droppable_block =
    tracking_source:match(LF .. "            mod%._tracked_points = {}(.-)" .. LF .. "        end")
check(respawn_droppable_block ~= nil
    and respawn_droppable_block:find("_scan_respawn_rewind_markers()", 1, true) ~= nil,
    "the respawn scan does not run in the droppable block that rebuilds the tracked points")
check(tracking_source:find("_reset_respawn_rewind_state()", 1, true) ~= nil,
    "the mission reset does not clear the respawn integration")

-- No fixed load order: the module resolves Respawn Rewind itself, and no HUD element is hooked.
check(respawn_rewind_source:find("HudElementWorldMarkers", 1, true) == nil
    and respawn_rewind_source:find(":hook", 1, true) == nil,
    "the respawn integration hooks the world marker HUD element instead of reading its list")
check(respawn_rewind_source:find("_safe_world_markers_list()", 1, true) ~= nil,
    "the respawn integration does not read the world marker list through the shared helper")

local radar_source = assert(io.open("Radar/scripts/mods/Radar/Radar.lua")):read("*a")

check(radar_source:find('_install("Radar/scripts/mods/Radar/compatibility/Radar_respawn_rewind", shared_env)',
    1, true) ~= nil, "the respawn integration is not installed")

check(localization_source:find("    tab_respawn = {", 1, true) ~= nil,
    "the Respawn tab has no name")

for _, setting_id in ipairs({ "show_respawn_runback_offset", "respawn_practice_overview_only" }) do
    check(localization_source:find("    " .. setting_id .. " = {", 1, true) ~= nil
        and localization_source:find("    " .. setting_id .. "_tooltip = {", 1, true) ~= nil,
        setting_id .. ": has no label or tooltip text")
end

check(localization_source:find("    respawn_icon_scale_tooltip = {", 1, true) ~= nil,
    "the respawn icon size slider has no tooltip text")

-- The run-back number is the team's offset from the threshold, not anybody's distance to the
-- marker, so it takes the place of the distance rather than being drawn next to it. Its own
-- dropdown still decides whether the marker carries text at all.
check(hud_source:find("local respawn_runback_offset_text = _respawn_runback_offset_text(target, draw_cache)", 1, true)
    ~= nil, "the run-back offset never reaches the marker text")
local respawn_offset_at = hud_source:find("local respawn_runback_offset_text =", 1, true)
local icon_distance_at = hud_source:find("local icon_distance_marker_distance_text =", 1, true)
check(respawn_offset_at ~= nil and icon_distance_at ~= nil and respawn_offset_at < icon_distance_at,
    "the ordinary distance text is applied before the run-back offset, so the offset never shows")
check(hud_source:find('or _cached_icon_distance_marker_display_mode(kind, draw_cache) ~= "icon_distance" then',
    1, true) ~= nil, "the run-back offset ignores its marker's icon only setting")

-- The respawn markers draw Darktide's own glyphs, paired the way the markers are: both respawn
-- points share one, both thresholds the other. Their dropdowns preview the same glyph, since a
-- native option icon is a material and cannot draw one.
local RESPAWN_GLYPH_BY_KIND = {
    respawn_active = "\238\128\133", -- U+E005
    respawn_practice_beacon = "\238\128\133",
    respawn_runback = "\238\128\135", -- U+E007
    respawn_practice_line = "\238\128\135",
}

--- Spells a glyph the way the source does, as Lua decimal escapes of its UTF-8 bytes.
local function lua_escape_of(glyph)
    return (glyph:gsub(".", function(byte)
        return string.char(92) .. string.byte(byte)
    end))
end

for kind, glyph in pairs(RESPAWN_GLYPH_BY_KIND) do
    local escape = lua_escape_of(glyph)

    check(hud_source:find("    " .. kind .. " = {" .. LF .. '        glyph = "' .. escape .. '"', 1, true) ~= nil,
        kind .. ": does not draw its Darktide glyph")
    check(data_source:find("    show_" .. kind .. " = {" .. LF .. '        icon_glyph = "' .. escape .. '"', 1, true)
        ~= nil, kind .. ": its dropdown does not preview the glyph the marker draws")
end

-- Nothing on the Respawn tab works without Respawn Rewind, and DMF draws no tooltip on a tab or
-- group header, so its title is the only place a player sees that without hovering. Every
-- marker tooltip names it as well, in every language.
local localization = assert(loadfile("Radar/scripts/mods/Radar/Radar_localization.lua"))()
local LOCALIZATION_LANGUAGES = { "en", "fr", "de", "it", "es", "pl", "pt-br", "ru", "ja", "ko", "zh-cn", "zh-tw" }

for _, key in ipairs({
    "tab_respawn",
    "show_respawn_active_tooltip",
    "show_respawn_runback_tooltip",
    "show_respawn_runback_offset_tooltip",
    "show_respawn_practice_beacon_tooltip",
    "show_respawn_practice_line_tooltip",
}) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local text = localization[key] and localization[key][language]

        check(type(text) == "string" and text:find("Respawn Rewind", 1, true) ~= nil,
            key .. " (" .. language .. "): does not say the Respawn tab needs Respawn Rewind")
    end
end

-- --------------------------------------------------------------------------------------------
-- SafeRoute route markers, mirrored from the SafeRoute mod's world markers.
-- --------------------------------------------------------------------------------------------

local SAFEROUTE_KINDS = { "saferoute_safe", "saferoute_wrong" }

-- SafeRoute's own icons and colours, so a player who knows its markers recognises them.
local SAFEROUTE_ICON_BY_KIND = {
    saferoute_safe = "content/ui/materials/hud/interactions/icons/location",
    saferoute_wrong = "content/ui/materials/hud/interactions/icons/attention",
}
local SAFEROUTE_COLOR_BY_KIND = {
    saferoute_safe = { 255, 90, 230, 110 },
    saferoute_wrong = { 255, 235, 80, 60 },
}

for i = 1, #SAFEROUTE_KINDS do
    local kind = SAFEROUTE_KINDS[i]
    local setting_id = "show_" .. kind
    local icon = SAFEROUTE_ICON_BY_KIND[kind]

    check(env.SAFEROUTE_MARKER_KINDS[kind] == true, kind .. ": missing from SAFEROUTE_MARKER_KINDS")
    check(env.RESPAWN_MARKER_KINDS[kind] == nil, kind .. ": is registered as a respawn kind")
    check(mod:get_marker_scale_group(kind) == "saferoute_group",
        kind .. ": is in the " .. tostring(mod:get_marker_scale_group(kind)) .. " scale group")
    check(mod:get_icon_distance_marker_display_mode(kind) == "icon_only",
        kind .. ": defaults to " .. tostring(mod:get_icon_distance_marker_display_mode(kind)))

    -- Each dropdown drives its own kind and no other.
    mod:set(setting_id, "icon_distance")
    check(mod:get_icon_distance_marker_display_mode(kind) == "icon_distance",
        kind .. ": does not follow its own dropdown")

    for j = 1, #SAFEROUTE_KINDS do
        if j ~= i then
            check(mod:get_icon_distance_marker_display_mode(SAFEROUTE_KINDS[j]) == "icon_only",
                kind .. ": its dropdown also changed " .. SAFEROUTE_KINDS[j])
        end
    end

    mod:set(setting_id, nil)

    local color = mod:get_marker_color(kind)
    local expected_color = SAFEROUTE_COLOR_BY_KIND[kind]

    check(#color == 4 and color[1] == expected_color[1] and color[2] == expected_color[2]
        and color[3] == expected_color[3] and color[4] == expected_color[4],
        kind .. ": does not default to SafeRoute's own colour")

    local presentation = hud_source:match(LF .. "    " .. kind .. " = {(.-)" .. LF .. "    },") or ""

    -- SafeRoute's own marker in the world: its icon inside the objective frame, on the plate.
    check(presentation:find('overlay_icon = "' .. icon .. '"', 1, true) ~= nil,
        kind .. ": does not draw SafeRoute's own icon inside the frame")
    check(presentation:find("        icon = OBJECTIVE_FRAME_ICON,", 1, true) ~= nil
        and presentation:find("plate_icon = OBJECTIVE_PLATE_ICON,", 1, true) ~= nil,
        kind .. ": does not wear the objective frame on its backplate")
    check(presentation:find("        size = OBJECTIVE_FRAME_SIZE,", 1, true) ~= nil
        and presentation:find("background_base_size = OBJECTIVE_FRAME_SIZE,", 1, true) ~= nil,
        kind .. ": does not share the objective frame size")
    check(presentation:find("overlay_base_size = OBJECTIVE_ICON_SIZE_BY_KIND." .. kind .. ",", 1, true) ~= nil
        and ICON_SIZE_BY_KIND[kind] ~= nil and ICON_SIZE_BY_KIND[kind] >= 4
        and ICON_SIZE_BY_KIND[kind] < OBJECTIVE_FRAME_SIZE,
        kind .. ": has no icon size of its own inside the frame")

    -- A frame and a backplate colour of its own, under its own dropdown. The frame starts in the
    -- marker colour, as SafeRoute draws it, and the backplate in the objective backplate's default.
    local frame_color = mod:get_marker_frame_color(kind)
    local plate_color = mod:get_marker_plate_color(kind)
    local objective_plate_default = color_settings.default_color("mission_objective_background_marker")

    check(color_settings.marker_frame_prefix_by_kind[kind] == kind .. "_frame"
        and color_settings.marker_plate_prefix_by_kind[kind] == kind .. "_plate",
        kind .. ": has no frame and backplate colour of its own")
    check(type(frame_color) == "table" and frame_color[1] == expected_color[1] and frame_color[2] == expected_color[2]
        and frame_color[3] == expected_color[3] and frame_color[4] == expected_color[4],
        kind .. ": its frame does not default to the marker colour")
    check(type(plate_color) == "table" and type(objective_plate_default) == "table"
        and plate_color[1] == objective_plate_default[1] and plate_color[2] == objective_plate_default[2]
        and plate_color[3] == objective_plate_default[3] and plate_color[4] == objective_plate_default[4],
        kind .. ": its backplate does not default to the objective backplate colour")

    local frame_widget_found = false
    local plate_widget_found = false

    for _, descriptor in ipairs(color_settings.anchored_color_settings[setting_id] or {}) do
        frame_widget_found = frame_widget_found or (descriptor.prefix == kind .. "_frame"
            and descriptor.label_role == "frame")
        plate_widget_found = plate_widget_found or (descriptor.prefix == kind .. "_plate"
            and descriptor.label_role == "plate")
    end

    check(frame_widget_found and plate_widget_found,
        kind .. ": its frame and backplate colours are not under its own dropdown")
    check(data_source:find("    " .. setting_id .. " = {" .. LF .. '        icon = "' .. icon .. '"', 1, true) ~= nil,
        kind .. ": its dropdown does not preview the icon the marker draws")
    check(localization_source:find("    " .. setting_id .. " = {", 1, true) ~= nil
        and localization_source:find("    " .. setting_id .. "_tooltip = {", 1, true) ~= nil,
        kind .. ": its dropdown has no label or tooltip text")
    check(tracking_source:find("        " .. kind .. " = true,", 1, true) ~= nil,
        kind .. ": is not exempt from the vertical hide threshold")
end

settings_store.saferoute_icon_scale = 150
check(mod:get_marker_scale_factor("saferoute_group") == 1.5, "the SafeRoute icon size slider is not read")
settings_store.saferoute_icon_scale = nil

-- A framed kind with colours of its own wears them; every other framed kind keeps the objective
-- family's shared frame and backplate colours, so the family still reads as one group.
check(hud_source:find("                if frame_color ~= nil then" .. LF
    .. "                    presentation.color = frame_color" .. LF
    .. "                else" .. LF
    .. "                    presentation.color = _configured_objective_frame_color(marker_color)", 1, true) ~= nil,
    "a framed marker cannot wear a frame colour of its own")
check(hud_source:find("                if plate_color ~= nil then" .. LF
    .. "                    presentation.plate_color = plate_color" .. LF
    .. "                else" .. LF
    .. "                    presentation.plate_color = _configured_objective_background_color(presentation.plate_color)",
    1, true) ~= nil,
    "a framed marker cannot wear a backplate colour of its own")
check(hud_source:find("get_marker_frame_color(mod, target_kind)", 1, true) ~= nil
    and hud_source:find("get_marker_plate_color(mod, target_kind)", 1, true) ~= nil,
    "the frame and backplate colours are not looked up by the target's kind")

for i = 1, #KINDS do
    check(color_settings.marker_frame_prefix_by_kind[KINDS[i]] == nil
        and color_settings.marker_plate_prefix_by_kind[KINDS[i]] == nil,
        KINDS[i] .. ": its frame or backplate left the objective family's shared colour")
    check(mod:get_marker_frame_color(KINDS[i]) == nil and mod:get_marker_plate_color(KINDS[i]) == nil,
        KINDS[i] .. ": has a frame or backplate colour of its own")
end

-- Each colour is its own setting: retinting a SafeRoute frame or backplate leaves the objective
-- family and the other SafeRoute marker alone.
settings_store.saferoute_safe_frame_color = { 255, 1, 2, 3 }
settings_store.saferoute_safe_plate_color = { 128, 4, 5, 6 }
mod:invalidate_radar_color_cache()

check(mod:get_marker_frame_color("saferoute_safe")[2] == 1 and mod:get_marker_plate_color("saferoute_safe")[2] == 4,
    "the SafeRoute frame and backplate do not follow their own settings")
check(mod:get_marker_frame_color("saferoute_wrong")[2] == 235
    and mod:get_mission_objective_frame_color()[2] ~= 1
    and mod:get_mission_objective_background_color()[2] ~= 4,
    "a SafeRoute frame or backplate setting changed another marker's colour")

settings_store.saferoute_safe_frame_color = nil
settings_store.saferoute_safe_plate_color = nil
mod:invalidate_radar_color_cache()

for _, key in ipairs({
    "color_option_frame_suffix",
    "color_option_plate_suffix",
    "marker_frame_color",
    "marker_plate_color",
    "marker_frame_color_slider_tooltip",
    "marker_plate_color_slider_tooltip",
}) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        check(type(localization[key] and localization[key][language]) == "string",
            key .. " (" .. language .. "): has no text")
    end
end

-- The route markers outrank enemies and pickups under the marker limit, so a horde at a fork
-- cannot push them off, but stay below the live event and respawn markers. The kept road ranks
-- and draws above the roads to avoid.
local saferoute_safe_priority = mod:get_target_selection_priority("saferoute_safe")
local saferoute_wrong_priority = mod:get_target_selection_priority("saferoute_wrong")

check(saferoute_safe_priority == 590 and saferoute_wrong_priority == 580,
    "the SafeRoute priorities are " .. tostring(saferoute_safe_priority) .. " and "
    .. tostring(saferoute_wrong_priority))
check(saferoute_safe_priority < mod:get_target_selection_priority("pickup_saints")
    and saferoute_safe_priority < mod:get_target_selection_priority("respawn_runback"),
    "a SafeRoute marker outranks the live event or respawn markers")
check(saferoute_wrong_priority > mod:get_target_selection_priority("enemy_monstrosity"),
    "a boss pushes the SafeRoute markers off the radar under the marker limit")
check(mod:get_target_render_layer("saferoute_safe") > mod:get_target_render_layer("saferoute_wrong")
    and mod:get_target_render_layer("saferoute_wrong") > 0,
    "the SafeRoute markers do not draw above ordinary markers, the kept road on top")

-- A route marker is neither an item nor an enemy. The item tag filter must not hide it, but a
-- road on another floor is still worth an arrow.
local item_kind_body = tracking_source:match("local function _is_item_kind%(kind%)(.-)" .. LF .. "    end")
local vertical_marker_body =
    tracking_source:match("local function _supports_vertical_marker%(kind%)(.-)" .. LF .. "    end")

check(item_kind_body ~= nil
    and item_kind_body:find("        if SAFEROUTE_MARKER_KINDS[kind] then" .. LF
        .. "            return false", 1, true) ~= nil,
    "a SafeRoute marker is still treated as an item by the tag filter")
check(vertical_marker_body ~= nil
    and vertical_marker_body:find("        if SAFEROUTE_MARKER_KINDS[kind] then" .. LF
        .. "            return true", 1, true) ~= nil,
    "SafeRoute markers lost their vertical arrows")
check(tracking_source:find("SAFEROUTE_MARKER_KINDS[kind] == true or" .. LF
    .. "                    RESPAWN_MARKER_KINDS[kind] == true", 1, true) ~= nil,
    "SafeRoute markers never reach the priority and render layer lookup")

-- Both kinds follow the normal radar range.
check(ignore_range_body ~= nil and ignore_range_body:find("saferoute", 1, true) == nil
    and ignore_range_body:find("SAFEROUTE", 1, true) == nil,
    "a SafeRoute marker ignores the radar range")

check(respawn_droppable_block ~= nil
    and respawn_droppable_block:find("_scan_safe_route_markers()", 1, true) ~= nil,
    "the SafeRoute scan does not run in the droppable block that rebuilds the tracked points")
check(tracking_source:find("_reset_safe_route_state()", 1, true) ~= nil,
    "the mission reset does not clear the SafeRoute integration")

-- A consumer only: no hook, no marker of its own, none of SafeRoute's files or state.
check(safe_route_source:find("HudElementWorldMarkers", 1, true) == nil
    and safe_route_source:find(":hook", 1, true) == nil,
    "the SafeRoute integration hooks the world marker HUD element instead of reading its list")
check(safe_route_source:find("_safe_world_markers_list()", 1, true) ~= nil,
    "the SafeRoute integration does not read the world marker list through the shared helper")

-- SafeRoute marks only missions whose main path has branching roads, so on every other mission the
-- scan stops before it requests the world marker list. The gate is the game's crossroads, not a
-- list of mission names, so a mission with forks other than Spillway is still covered.
local safe_route_scan_body =
    safe_route_source:match("function _scan_safe_route_markers%(%)(.-)" .. LF .. "    end") or ""
local branching_gate_at = safe_route_scan_body:find("_mission_has_branching_roads()", 1, true)
local marker_list_at = safe_route_scan_body:find("_safe_world_markers_list()", 1, true)

check(branching_gate_at ~= nil and marker_list_at ~= nil and branching_gate_at < marker_list_at,
    "the SafeRoute scan requests the world marker list on missions without branching roads")
check(safe_route_source:find('rawget(main_path, "_chosen_crossroads")', 1, true) ~= nil,
    "the SafeRoute gate is not the game's crossroads")
check(safe_route_source:find("        _branching_roads_main_path = nil", 1, true) ~= nil,
    "the mission reset keeps the last mission's main path manager")
check(safe_route_source:find("add_world_marker", 1, true) == nil
    and safe_route_source:find("remove_world_marker", 1, true) == nil
    and safe_route_source:find("io_dofile", 1, true) == nil
    and safe_route_source:find("recorded_routes", 1, true) == nil,
    "the SafeRoute integration changes SafeRoute's markers or loads its files")

local safe_route_install_at =
    radar_source:find('_install("Radar/scripts/mods/Radar/compatibility/Radar_safe_route", shared_env)', 1, true)
local respawn_rewind_install_at =
    radar_source:find('_install("Radar/scripts/mods/Radar/compatibility/Radar_respawn_rewind", shared_env)', 1, true)

check(safe_route_install_at ~= nil and respawn_rewind_install_at ~= nil
    and safe_route_install_at > respawn_rewind_install_at,
    "the SafeRoute integration is not installed after the Respawn Rewind integration")
check(radar_source:find('_install("Radar/scripts/mods/Radar/Radar_highlight_outlines", shared_env)', 1, true) ~= nil,
    "the highlight outline module is not installed, so tracking calls nil outline functions")

-- Nothing on the SafeRoute tab works without SafeRoute, and the tab title is the only place a
-- player sees that without hovering.
for _, key in ipairs({ "tab_saferoute", "show_saferoute_safe_tooltip", "show_saferoute_wrong_tooltip" }) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local text = localization[key] and localization[key][language]

        check(type(text) == "string" and text:find("SafeRoute", 1, true) ~= nil,
            key .. " (" .. language .. "): does not say the SafeRoute tab needs SafeRoute")
    end
end

for _, key in ipairs({ "show_saferoute_safe", "show_saferoute_wrong", "saferoute_icon_scale_tooltip" }) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        check(type(localization[key] and localization[key][language]) == "string",
            key .. " (" .. language .. "): has no text")
    end
end

-- --------------------------------------------------------------------------------------------
-- The Hive Scum's Stimm Supply, tagged like a medical crate but drawn as a marker of its own.
-- --------------------------------------------------------------------------------------------

local STIMM_KIND = "broker_stimm_field_crate_deployable"
local STIMM_SETTING_ID = "show_stimm_supply_deployable"
local STIMM_UNIT_NAME = "content/pickups/pocketables/broker_medical_crate/broker_deployable_medical_crate"
local MEDICAL_CRATE_UNIT_NAME = "content/pickups/pocketables/medical_crate/deployable_medical_crate"

check(env.KIND_TO_SETTING[STIMM_KIND] == STIMM_SETTING_ID,
    STIMM_KIND .. ": is shown by " .. tostring(env.KIND_TO_SETTING[STIMM_KIND]))
check(env.KIND_TO_SETTING.medical_crate_deployable == "show_medical_crate_deployable",
    "the Medical Crate no longer follows its own setting")
check(mod:get_marker_scale_group(STIMM_KIND) == "deployables_group",
    STIMM_KIND .. ": is in the " .. tostring(mod:get_marker_scale_group(STIMM_KIND)) .. " scale group")

local stimm_color = mod:get_marker_color(STIMM_KIND)

check(color_settings.marker_prefix_by_kind[STIMM_KIND] ~= nil
    and color_settings.marker_prefix_by_kind[STIMM_KIND] ~= color_settings.marker_prefix_by_kind.medical_crate_deployable,
    STIMM_KIND .. ": has no marker colour of its own")
check(#stimm_color == 4 and stimm_color[2] > stimm_color[3] and stimm_color[4] > stimm_color[3],
    STIMM_KIND .. ": does not default to purple")

local stimm_presentation_start = hud_source:find("    " .. STIMM_KIND .. " = {" .. LF, 1, true)
local stimm_presentation_end = stimm_presentation_start and hud_source:find(LF .. "    },", stimm_presentation_start, true)
local stimm_presentation = stimm_presentation_end and hud_source:sub(stimm_presentation_start, stimm_presentation_end)
    or ""

check(stimm_presentation:find("/havoc_mutator_stimmed_minions\"", 1, true) ~= nil,
    STIMM_KIND .. ": does not draw the stimmed minions icon")
check(stimm_presentation:find("radius_icon = ", 1, true) ~= nil
    and stimm_presentation:find("radius_meters = 4,", 1, true) ~= nil,
    STIMM_KIND .. ": does not draw its 4 m effect radius")
check(data_source:find("    " .. STIMM_SETTING_ID .. " = {", 1, true) ~= nil,
    STIMM_KIND .. ": missing MARKER_DROPDOWN_PRESENTATIONS entry")

for _, key in ipairs({ STIMM_SETTING_ID, STIMM_SETTING_ID .. "_tooltip" }) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        check(type(localization[key] and localization[key][language]) == "string",
            key .. " (" .. language .. "): has no text")
    end
end

-- Every crate carries the medical crate tag target type; only the resource it was spawned from
-- tells a Stimm Supply apart, and a crate whose resource cannot be read stays a medical crate.
-- While Tagged items only is on, each crate records the player who tagged it, like any item.
local stimm_unit_data_by_unit = {
    stimm_supply = { smart_tag_target_type = "medical_crate_deployable", unit_name = STIMM_UNIT_NAME },
    medical_crate = { smart_tag_target_type = "medical_crate_deployable", unit_name = MEDICAL_CRATE_UNIT_NAME },
    unnamed_crate = { smart_tag_target_type = "medical_crate_deployable" },
    tagged_enemy = { smart_tag_target_type = "breed", unit_name = STIMM_UNIT_NAME },
}
local stimm_tracked_kind_by_unit = {}
local stimm_tracked_tagger_by_unit = {}
local pickups_env = setmetatable({ mod = mod }, { __index = env })

assert(loadfile("Radar/scripts/mods/Radar/Radar_pickups.lua"))()(pickups_env)

pickups_env._safe_unit_to_extension_map = function(system_name)
    if system_name ~= "smart_tag_system" then
        return nil
    end

    return { stimm_supply = {}, medical_crate = {}, unnamed_crate = {}, tagged_enemy = {} }
end
pickups_env._safe_unit_alive = function()
    return true
end
pickups_env._track_unit = function(unit, kind, source, meta)
    stimm_tracked_kind_by_unit[unit] = kind
    stimm_tracked_tagger_by_unit[unit] = meta and meta.marked_by_player_slot or false
end
pickups_env._marked_by_player_slot_for_unit = function(unit)
    return unit == "medical_crate" and 3 or nil
end
local stimm_only_tagged_items = true

function mod:get_show_only_tagged_items()
    return stimm_only_tagged_items
end
env.Unit = {
    has_data = function(unit, field_name)
        return stimm_unit_data_by_unit[unit][field_name] ~= nil
    end,
    get_data = function(unit, field_name)
        return stimm_unit_data_by_unit[unit][field_name]
    end,
}

pickups_env._scan_smart_tag_targets()

local stimm_tagger_with_filter = stimm_tracked_tagger_by_unit.medical_crate

stimm_only_tagged_items = false
pickups_env._scan_smart_tag_targets()
env.Unit = nil
mod.get_show_only_tagged_items = nil

check(stimm_tracked_kind_by_unit.stimm_supply == STIMM_KIND,
    "a Stimm Supply crate is tracked as " .. tostring(stimm_tracked_kind_by_unit.stimm_supply))
check(stimm_tagger_with_filter == 3 and stimm_tracked_tagger_by_unit.stimm_supply == false,
    "a deployed crate does not record the player who tagged it under Tagged items only")
check(stimm_tracked_tagger_by_unit.medical_crate == false,
    "a deployed crate looks up its tagger while Tagged items only is off")
check(stimm_tracked_kind_by_unit.medical_crate == "medical_crate_deployable",
    "a Medical Crate is tracked as " .. tostring(stimm_tracked_kind_by_unit.medical_crate))
check(stimm_tracked_kind_by_unit.unnamed_crate == "medical_crate_deployable",
    "a crate without a readable resource is tracked as " .. tostring(stimm_tracked_kind_by_unit.unnamed_crate))
check(stimm_tracked_kind_by_unit.tagged_enemy == nil, "a unit with another tag target type is tracked as a crate")

-- --------------------------------------------------------------------------------------------
-- Icon materials Darktide 1.14 removed, which draw as a white square.
-- --------------------------------------------------------------------------------------------

do
    local REMOVED_MATERIALS = {
        "content/ui/materials/icons/abilities/throwables/default",
        "content/ui/materials/icons/abilities/combat/default",
        "content/ui/materials/icons/abilities/ultimate/default",
    }
    local MATERIAL_FILES = {
        "Radar_enemy_definitions.lua",
        "Radar_data.lua",
        "Radar_pickups.lua",
        "Radar_expeditions.lua",
        "Radar_mission_objectives.lua",
        "compatibility/Radar_safe_route.lua",
        "ui/Radar_hud_element.lua",
        "ui/Radar_hud_renderer.lua",
        "ui/Radar_hazard_patch_renderer.lua",
        "ui/Radar_pox_gas_indicator.lua",
    }

    for f = 1, #MATERIAL_FILES do
        local source = assert(io.open("Radar/scripts/mods/Radar/" .. MATERIAL_FILES[f])):read("*a")

        for m = 1, #REMOVED_MATERIALS do
            check(source:find(REMOVED_MATERIALS[m], 1, true) == nil,
                MATERIAL_FILES[f] .. ": still draws " .. REMOVED_MATERIALS[m])
        end
    end

    for _, kind in ipairs({ "enemy_renegade_grenadier", "enemy_cultist_grenadier", "enemy_chaos_poxwalker_spewer" }) do
        local definition = env.ENEMY_RADAR_DEFINITION_BY_KIND[kind] or {}

        check(definition.icon ~= nil and data_source:find("    " .. tostring(definition.setting_id) .. " = {" .. LF
            .. '        icon = "' .. definition.icon .. '"', 1, true) ~= nil,
            kind .. ": its dropdown does not preview the icon its marker draws")
    end

    for _, kind in ipairs({ "enemy_renegade_grenadier", "enemy_cultist_grenadier" }) do
        check((env.ENEMY_RADAR_DEFINITION_BY_KIND[kind] or {}).icon
            == "content/ui/materials/icons/throwables/hud/small/party_grenade",
            kind .. ": does not draw the grenade icon of the game's team panel")
    end
end

-- --------------------------------------------------------------------------------------------
-- The Expedition logic object Darktide 1.14.0 removed. Its handlers are reached through the
-- getters of the game mode and of the Expedition mechanism.
-- --------------------------------------------------------------------------------------------

do
    local EXPEDITION_FILES = {
        "Radar_expeditions.lua",
        "Radar_hazard_zones.lua",
        "Radar_navmesh.lua",
    }

    for f = 1, #EXPEDITION_FILES do
        local source = assert(io.open("Radar/scripts/mods/Radar/" .. EXPEDITION_FILES[f])):read("*a")

        check(source:find("_game_mode_logic", 1, true) == nil,
            EXPEDITION_FILES[f] .. " reads the Expedition logic object Darktide 1.14.0 removed")
    end
end

-- --------------------------------------------------------------------------------------------
-- The Poxwalker Spewer, a Specialist with a setting and a colour of its own, ranked and faded like the Poxburster.
-- --------------------------------------------------------------------------------------------

do
    local SPEWER_KIND = "enemy_chaos_poxwalker_spewer"
    local SPEWER_SETTING_ID = "show_enemy_chaos_poxwalker_spewer"
    local POXBURSTER_KIND = "enemy_chaos_poxwalker_bomber"
    local SPEWER_NAME_KEY = "loc_breed_display_name_poxwalker_spewer"
    local spewer = env.ENEMY_RADAR_DEFINITION_BY_KIND[SPEWER_KIND] or {}
    local poxburster = env.ENEMY_RADAR_DEFINITION_BY_KIND[POXBURSTER_KIND] or {}
    local spewer_kind = env._classify_enemy_from_breed("chaos_poxwalker_spewer")

    check(spewer_kind == SPEWER_KIND, "the Poxwalker Spewer's breed is classified as " .. tostring(spewer_kind))
    check(spewer.category == "special" and spewer.setting_id == SPEWER_SETTING_ID
        and env.KIND_TO_SETTING[SPEWER_KIND] == SPEWER_SETTING_ID,
        "the Poxwalker Spewer is not a Specialist with a setting of its own")
    check(spewer.icon == "content/ui/materials/icons/circumstances/havoc/havoc_mutator_nurgle"
        and spewer.background_icon ~= nil and spewer.background_icon == poxburster.background_icon
        and spewer.icon_size == poxburster.icon_size and spewer.background_size == poxburster.background_size
        and spewer.bracket_size == poxburster.bracket_size,
        "the Poxwalker Spewer is not the Nurgle emblem on a Specialist's background at the Poxburster's size")
    check(mod:get_target_selection_priority(SPEWER_KIND) == mod:get_target_selection_priority(POXBURSTER_KIND)
        and mod:get_target_render_layer(SPEWER_KIND) == mod:get_target_render_layer(POXBURSTER_KIND)
        and mod:get_elevation_fade_setting(SPEWER_KIND) == "elevation_fade_enemy_special",
        "the Poxwalker Spewer is not ranked, layered and faded like the Poxburster")

    -- Every Specialist setting reaches it, and only its own dropdown hides it.
    local specialist_settings = {
        show_enemy_special_threat = true,
        show_enemy_special_facing = true,
        show_enemy_special_vertical_arrows = true,
        enemy_special_icon_scale = 150,
        [SPEWER_SETTING_ID] = "off",
    }
    local saved = {}

    for setting_id, value in pairs(specialist_settings) do
        saved[setting_id] = settings_store[setting_id]
        settings_store[setting_id] = value
    end

    check(mod:show_enemy_threat(SPEWER_KIND) and mod:show_enemy_facing(SPEWER_KIND)
        and mod:show_enemy_vertical_arrows(SPEWER_KIND)
        and mod:get_enemy_category_scale_factor(SPEWER_KIND) == 1.5,
        "the Poxwalker Spewer does not follow the Specialist settings")
    check(mod:get_enemy_marker_mode(SPEWER_KIND) == "off" and mod:get_enemy_marker_mode(POXBURSTER_KIND) ~= "off",
        "the Poxwalker Spewer does not follow its own dropdown alone")

    for setting_id in pairs(specialist_settings) do
        settings_store[setting_id] = saved[setting_id]
    end

    -- The label and tooltip name it as the game does; the colour title has a text of its own in every language.
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local label = (localization[SPEWER_SETTING_ID] or {})[language]
        local tooltip = (localization[SPEWER_SETTING_ID .. "_tooltip"] or {})[language]
        local color_title = (localization.enemy_poxwalker_spewer_color or {})[language]

        check(label == SPEWER_NAME_KEY and type(tooltip) == "string"
            and tooltip:find(SPEWER_NAME_KEY, 1, true) ~= nil,
            SPEWER_SETTING_ID .. " (" .. language .. "): does not name the Spewer as the game does")
        check(type(color_title) == "string" and color_title ~= "" and color_title ~= "enemy_poxwalker_spewer",
            "enemy_poxwalker_spewer_color (" .. language .. "): has no text")
    end
end

-- --------------------------------------------------------------------------------------------
-- Rodin Karnak, Prophet of Decay, a boss with a setting of his own and every shared boss setting.
-- --------------------------------------------------------------------------------------------

do
    local KARNAK_KIND = "enemy_rodin_karnak"
    local KARNAK_SETTING_ID = "show_rodin_karnak"
    local KARNAK_NAME_KEY = "loc_breed_display_name_renegade_wizard_spillway"
    local KARNAK_ICON = "content/ui/materials/icons/circumstances/six_one_01"
    local TWINS_KIND = "enemy_karnak_twin"
    local karnak_kind = env._classify_enemy_from_breed("renegade_wizard")

    check(karnak_kind == KARNAK_KIND and env.MONSTROSITY_BREEDS.renegade_wizard == nil,
        "Rodin Karnak's breed is classified as " .. tostring(karnak_kind))
    check(env._classify_enemy_from_breed("chaos_beast_of_nurgle") == "enemy_monstrosity"
        and env._classify_enemy_from_breed("chaos_daemonhost") == "enemy_daemonhost"
        and env._classify_enemy_from_breed("renegade_captain") == "enemy_captain"
        and env._classify_enemy_from_breed("renegade_twin_captain") == TWINS_KIND,
        "giving Rodin Karnak a kind of his own moved another boss")
    check(env.KIND_TO_SETTING[KARNAK_KIND] == KARNAK_SETTING_ID,
        KARNAK_KIND .. ": is shown by " .. tostring(env.KIND_TO_SETTING[KARNAK_KIND]))
    check(mod:get_target_selection_priority(KARNAK_KIND) == mod:get_target_selection_priority(TWINS_KIND)
        and mod:get_target_render_layer(KARNAK_KIND) == mod:get_target_render_layer(TWINS_KIND)
        and mod:get_elevation_fade_setting(KARNAK_KIND) == "elevation_fade_enemy_boss"
        and mod:get_marker_scale_group(KARNAK_KIND) == "enemies_group",
        "Rodin Karnak is not ranked, layered, grouped and faded like the other bosses")
    check(color_settings.marker_prefix_by_kind[KARNAK_KIND] == "enemy_boss_marker"
        and color_settings.marker_background_prefix_by_kind[KARNAK_KIND] == "enemy_boss_background",
        "Rodin Karnak does not take the boss colours")
    check((color_settings.marker_fill_prefix_by_kind or {})[KARNAK_KIND] == "enemy_rodin_karnak_skull"
        and color_settings.marker_frame_prefix_by_kind[KARNAK_KIND] == nil
        and color_settings.marker_plate_prefix_by_kind[KARNAK_KIND] == nil,
        "Rodin Karnak's skull has no colour of its own, or his emblem left the boss colour")

    -- The runtime reads his skull from its own setting, white until it is saved, and no other kind's.
    local skull = mod.get_marker_fill_color and mod:get_marker_fill_color(KARNAK_KIND) or {}
    local skull_default = { skull[1], skull[2], skull[3], skull[4] }

    settings_store.enemy_rodin_karnak_skull_color = { 255, 7, 8, 9 }
    mod:invalidate_radar_color_cache()

    local skull_saved = mod.get_marker_fill_color and mod:get_marker_fill_color(KARNAK_KIND) or {}

    check(skull_default[1] == 255 and skull_default[2] == 255 and skull_default[3] == 255 and skull_default[4] == 255
        and skull_saved[2] == 7 and skull_saved[4] == 9
        and mod.get_marker_fill_color ~= nil and mod:get_marker_fill_color(TWINS_KIND) == nil and (mod:get_marker_color(KARNAK_KIND) or {})[2] ~= 7,
        "Rodin Karnak's skull does not follow its own setting, white until saved")

    settings_store.enemy_rodin_karnak_skull_color = nil
    mod:invalidate_radar_color_cache()

    -- Every shared boss setting reaches him.
    local boss_settings = {
        show_enemy_boss_threat = true,
        show_enemy_boss_facing = true,
        show_enemy_boss_vertical_arrows = true,
        enemy_boss_icon_scale = 150,
    }
    local saved = {}

    for setting_id, value in pairs(boss_settings) do
        saved[setting_id] = settings_store[setting_id]
        settings_store[setting_id] = value
    end

    check(mod:show_enemy_threat(KARNAK_KIND) and mod:show_enemy_facing(KARNAK_KIND)
        and mod:show_enemy_vertical_arrows(KARNAK_KIND)
        and mod:get_enemy_category_scale_factor(KARNAK_KIND) == 1.5,
        "Rodin Karnak does not follow the boss settings")

    for setting_id in pairs(boss_settings) do
        settings_store[setting_id] = saved[setting_id]
    end

    -- The HUD's boss checks name him, it draws him by his kind alone, and his dropdown previews his emblem.
    for _, name in ipairs({ "_is_boss_enemy_kind", "_is_boss_distance_text_kind" }) do
        local body = hud_source:match("local function " .. name .. "%(kind%)(.-)" .. LF .. "end" .. LF) or ""

        check(body:find('kind == "' .. KARNAK_KIND .. '"', 1, true) ~= nil, name .. " leaves out Rodin Karnak")
    end

    local preview = LF .. '        icon = "' .. KARNAK_ICON .. '"'

    check(hud_source:find("    renegade_wizard = {", 1, true) == nil,
        "the HUD still keys a presentation by breed")
    check(hud_source:find("    " .. KARNAK_KIND .. " = {" .. preview, 1, true) ~= nil
        and data_source:find("    " .. KARNAK_SETTING_ID .. " = {" .. preview, 1, true) ~= nil,
        "Rodin Karnak's dropdown does not preview the emblem his marker draws")

    -- His skull is filled with the disc every enemy background draws, so the disc is loaded
    -- wherever enemies are drawn.
    local disc = definitions_source:match('local ENEMY_RADAR_BACKGROUND_ICON = "([^"]+)"')
    local presentation = hud_source:match(LF .. "    " .. KARNAK_KIND .. " = {(.-)" .. LF .. "    },") or ""

    check(disc ~= nil and presentation:find('fill_icon = "' .. disc .. '"', 1, true) ~= nil,
        "Rodin Karnak's skull is not filled with the disc of the enemy backgrounds")

    -- His surname as each language writes it in his tooltip, which names him as the game does.
    local surnames = {
        en = "Karnak", fr = "Karnak", de = "Karnak", it = "Karnak", es = "Karnak", pl = "Karnaka",
        ["pt-br"] = "Karnak", ru = "Карнака", ja = "カルナック", ko = "카르낙", ["zh-cn"] = "卡纳克",
        ["zh-tw"] = "卡納克",
    }

    local text_names = { KARNAK_SETTING_ID .. "_tooltip", "enemy_rodin_karnak_skull_color",
        "enemy_rodin_karnak_skull_color_slider_tooltip" }

    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local label = (localization[KARNAK_SETTING_ID] or {})[language]
        local tooltip = (localization[KARNAK_SETTING_ID .. "_tooltip"] or {})[language]
        local skull_title = (localization.enemy_rodin_karnak_skull_color or {})[language]
        local skull_tooltip = (localization.enemy_rodin_karnak_skull_color_slider_tooltip or {})[language]
        local surname = surnames[language]

        check(label == KARNAK_NAME_KEY,
            KARNAK_SETTING_ID .. " (" .. language .. "): does not name him as the game does")
        check(type(tooltip) == "string" and tooltip ~= "" and tooltip ~= KARNAK_SETTING_ID .. "_tooltip",
            KARNAK_SETTING_ID .. "_tooltip (" .. language .. "): has no text")

        -- Indexed, not by pairs, so a text missing in one language is checked too.
        local texts = { tooltip, skull_title, skull_tooltip }

        for i = 1, 3 do
            local text = texts[i]

            check(surname ~= nil and type(text) == "string" and text:find(surname, 1, true) ~= nil,
                text_names[i] .. " (" .. language .. "): does not contain " .. tostring(surname))
        end

        -- The skull colour's tooltip names the Scab colour it starts as and the boss colour the emblem
        -- keeps by their titles, past their first letter.
        for _, color_id in ipairs({ "enemy_scab_color", "enemy_boss_marker_color" }) do
            local title = (localization[color_id] or {})[language] or ""
            local first_byte = title:byte(1) or 0
            local rest = title:sub((first_byte >= 240 and 4 or first_byte >= 224 and 3
                or first_byte >= 192 and 2 or 1) + 1)

            check(type(skull_tooltip) == "string" and rest ~= "" and skull_tooltip:find(rest, 1, true) ~= nil,
                "enemy_rodin_karnak_skull_color_slider_tooltip (" .. language .. "): does not name " .. color_id)
        end
    end
end

-- --------------------------------------------------------------------------------------------
-- Pox Gas: a hazard indicator beside the radar and zones on its floor, and no marker kind.
-- --------------------------------------------------------------------------------------------

do
    local POX_GAS_ICON = "content/ui/materials/icons/circumstances/nurgle_manifestation_01"
    local INDICATOR_STATES = { "safe", "potential", "imminent", "active" }
    local indicator_source = assert(io.open("Radar/scripts/mods/Radar/ui/Radar_pox_gas_indicator.lua")):read("*a")
    local layer_source = assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua")):read("*a")
    local locals = 0

    for _ in indicator_source:gmatch(LF .. "local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200, "ui/Radar_pox_gas_indicator.lua declares " .. locals .. " file level locals; LuaJIT allows 200")
    check_declared_aliases(indicator_source, "ui/Radar_pox_gas_indicator.lua")
    check_local_use_before_declaration(indicator_source, "ui/Radar_pox_gas_indicator.lua")

    -- The Nurgle coral markers gave way to the indicator. Nothing of them is left that would
    -- register a kind without a setting, a setting without a widget or a text without a use.
    for label, source in pairs({
        ["Radar_enemy_definitions.lua"] = definitions_source,
        ["Radar_tracking.lua"] = tracking_source,
        ["Radar_pox_gas.lua"] = pox_gas_source,
        ["Radar_data.lua"] = data_source,
        ["Radar_localization.lua"] = localization_source,
        ["ui/Radar_hud_element.lua"] = hud_source,
    }) do
        check(source:find("pox_gas_coral", 1, true) == nil and source:find("POX_GAS_MARKER_KINDS", 1, true) == nil,
            label .. ": still knows the Nurgle coral markers")
    end

    check(color_settings.anchored_color_settings.show_pox_gas_corals == nil
        and color_settings.default_color("hazard_pox_gas_coral_marker") == nil,
        "the colour settings still list the Nurgle coral markers")

    -- The indicator draws the coral art the markers drew. The hazard patch layer loads it and
    -- hands its draw on under its own name, which the HUD element already holds.
    check(indicator_source:find('local CORAL_MATERIAL = "' .. POX_GAS_ICON .. '"' .. LF, 1, true) ~= nil,
        "the Pox Gas indicator does not draw the coral art of the Pox Gas condition")
    check(layer_source:find(
        'local RadarPoxGasIndicator = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_pox_gas_indicator")' .. LF,
        1, true) ~= nil
        and layer_source:find("RadarHazardPatches.draw_pox_gas_indicator = RadarPoxGasIndicator.draw" .. LF, 1, true)
            ~= nil,
        "the hazard patch layer does not load the Pox Gas indicator and hand its draw on")

    -- Asked last among the overlays, for the legends' boxes: their count starts at zero in every
    -- frame, the overview legends and the zoom indicator add theirs, and the indicator gets the
    -- radar's own corner, size and style on the legends' layer.
    local reset_at = hud_source:find("    _overview_scale_text_scratch.box_count = 0" .. LF, 1, true)
    local legends_at = hud_source:find("    _draw_overview_scale_overlay(" .. LF, 1, true)
    local zoom_at = hud_source:find(
        "        _overview_scale_text_scratch.box_count = _overview_scale_text_scratch.box_count + 1" .. LF, 1, true)
    local indicator_at = hud_source:find(
        "    RadarHazardPatches.draw_pox_gas_indicator(ui_renderer, t, x, y, size, z + 30, radar_style," .. LF
        .. "        _overview_scale_text_scratch.boxes, _overview_scale_text_scratch.box_count)" .. LF, 1, true)

    check(reset_at ~= nil and legends_at ~= nil and zoom_at ~= nil and indicator_at ~= nil
        and reset_at < legends_at and legends_at < zoom_at and zoom_at < indicator_at,
        "the Pox Gas indicator is not drawn after the legends it keeps clear of, or not with their boxes")

    -- A reader only: the Pox Gas module says where the player stands and the indicator shows it.
    check(indicator_source:find("    local get_pox_gas_indicator = mod.get_pox_gas_indicator" .. LF, 1, true) ~= nil
        and pox_gas_source:find("    function mod:get_pox_gas_indicator()" .. LF, 1, true) ~= nil,
        "the indicator does not ask the Pox Gas module for the player's state")
    check(indicator_source:find(":hook", 1, true) == nil, "the Pox Gas indicator hooks the game")

    -- Its place is a slider of whole degrees under its toggle, and both share one default.
    check(indicator_source:find('local ANGLE_SETTING_ID = "pox_gas_indicator_angle"' .. LF
        .. "local DEFAULT_ANGLE = 135" .. LF, 1, true) ~= nil
        and data_source:find('setting_id = "pox_gas_indicator_angle",' .. LF
            .. '                                    type = "numeric",' .. LF
            .. "                                    default_value = 135," .. LF
            .. "                                    range = { 0, 359 }," .. LF
            .. "                                    decimals_number = 0," .. LF
            .. "                                    step_size_value = 1,", 1, true) ~= nil,
        "the indicator's place is not a slider of 0 to 359 whole degrees that shares the indicator's default of 135")

    -- A colour per state under the indicator's toggle, in the order of the states; the indicator
    -- asks for the same four in that order and falls back to their defaults.
    local listed_prefixes = {}
    local expected_prefixes = {}
    local asked_prefixes = ""
    local fallbacks = ""
    local colors = {}

    for _, descriptor in ipairs(color_settings.anchored_color_settings.show_pox_gas_indicator or {}) do
        listed_prefixes[#listed_prefixes + 1] = descriptor.prefix
    end

    for index, state in ipairs(INDICATOR_STATES) do
        local prefix = "pox_gas_indicator_" .. state
        local color = color_settings.default_color(prefix) or { 0, 0, 0, 0 }

        colors[index] = color
        expected_prefixes[index] = prefix
        asked_prefixes = asked_prefixes .. LF .. '    "' .. prefix .. '",'
        fallbacks = fallbacks .. LF .. string.format("    { %d, %d, %d, %d },", color[1], color[2], color[3], color[4])
        check(color[1] == 255, "the indicator's " .. state .. " colour is not opaque")
    end

    check(table.concat(listed_prefixes, ",") == table.concat(expected_prefixes, ","),
        "the indicator's toggle lists the colours " .. table.concat(listed_prefixes, ","))
    check(indicator_source:match("local STATE_COLOR_PREFIXES = {(.-)" .. LF .. "}") == asked_prefixes
        and indicator_source:match("local STATE_FALLBACK_COLORS = {(.-)" .. LF .. "}") == fallbacks,
        "the indicator's colours and fallbacks are not the four colour settings and their defaults, in state order")

    -- A warm white, a yellow, a red and the green of the Pox Gas zones.
    local safe, potential, imminent, active = colors[1], colors[2], colors[3], colors[4]
    local zone = color_settings.default_color("radar_navmesh_pox_gas") or { 0, 0, 0, 0 }

    check(safe[2] >= 200 and safe[3] >= 200 and safe[4] >= 200 and safe[3] >= safe[4],
        "the safe state does not default to a warm white")
    check(potential[2] >= 230 and potential[3] >= 180 and potential[4] <= 60,
        "the potential danger state does not default to a yellow")
    check(imminent[2] >= 230 and imminent[3] <= 80 and imminent[4] <= 80,
        "the imminent danger state does not default to a red")
    check(active[2] == zone[2] and active[3] == zone[3] and active[4] == zone[4],
        "the active danger state does not default to the green of the Pox Gas zones")
end

check(respawn_droppable_block ~= nil and respawn_droppable_block:find("_scan_pox_gas()", 1, true) ~= nil,
    "the Pox Gas scan does not run in the droppable block that rebuilds the tracked points")
check(tracking_source:find("_reset_pox_gas_state()", 1, true) ~= nil,
    "the mission reset does not clear the Pox Gas state")

local pox_gas_install_at = radar_source:find('_install("Radar/scripts/mods/Radar/Radar_pox_gas", shared_env)', 1, true)
local navmesh_install_at = radar_source:find('_install("Radar/scripts/mods/Radar/Radar_navmesh", shared_env)', 1, true)

check(pox_gas_install_at ~= nil and navmesh_install_at ~= nil and pox_gas_install_at < navmesh_install_at,
    "the Pox Gas module is not installed with the feature modules")

-- A reader only: the scope gate comes before anything else is asked, the game's state is read
-- from the components' own fields, and nothing of the game is hooked or called to change it.
local pox_gas_scan_body = pox_gas_source:match("local function _scan%(%)(.-)" .. LF .. "    end") or ""
local pox_gas_gate_at = pox_gas_scan_body:find("_pox_gas_mutator()", 1, true)
local pox_gas_settings_at = pox_gas_scan_body:find("mod:get(FLOOR_SETTING_ID) ~= false", 1, true)
local pox_gas_all_off_at = pox_gas_scan_body:find("if not floor_enabled and not indicator_enabled then", 1, true)
local pox_gas_system_at = pox_gas_scan_body:find('_safe_extension_system("component_system")', 1, true)

check(pox_gas_gate_at ~= nil and pox_gas_settings_at ~= nil and pox_gas_all_off_at ~= nil
    and pox_gas_system_at ~= nil and pox_gas_gate_at < pox_gas_settings_at
    and pox_gas_scan_body:find("mod:get(INDICATOR_SETTING_ID) ~= false", 1, true) ~= nil
    and pox_gas_settings_at < pox_gas_all_off_at and pox_gas_all_off_at < pox_gas_system_at,
    "the Pox Gas scan reads settings before its mission gate, or components before its two options")
check(pox_gas_source:find('local FLOOR_SETTING_ID = "show_pox_gas_floor"' .. LF
    .. '    local INDICATOR_SETTING_ID = "show_pox_gas_indicator"' .. LF, 1, true) ~= nil,
    "the two options of the Pox Gas scan are not the zones and the indicator")
check(pox_gas_source:find('local POX_GAS_MUTATOR_NAME = "mutator_toxic_gas_volumes"', 1, true) ~= nil,
    "the scope gate is not the mission gas mutator")
check(pox_gas_source:find(":hook", 1, true) == nil and pox_gas_source:find("set_volume_enabled", 1, true) == nil
    and pox_gas_source:find("trigger_event", 1, true) == nil,
    "the Pox Gas module hooks or drives the game's gas")
check(pox_gas_source:find('rawget(component, "_volume_enabled") == true', 1, true) ~= nil
    and pox_gas_source:find('rawget(component, "_low_gas_created") == true', 1, true) ~= nil,
    "a cloud's phase is not read from its component's own fields")
check(pox_gas_source:find("local SAMPLE_HEIGHT = 0.1", 1, true) ~= nil,
    "the floor is not sampled at the height the game tests a unit at")

-- The zones have their own setting with their own colour, apart from the three floor bands.
local pox_gas_zone_color = color_settings.default_color("radar_navmesh_pox_gas")
local pox_gas_zone_anchored = false

for _, descriptor in ipairs(color_settings.anchored_color_settings.show_pox_gas_floor or {}) do
    pox_gas_zone_anchored = pox_gas_zone_anchored or descriptor.prefix == "radar_navmesh_pox_gas"
end

check(pox_gas_zone_anchored, "the Pox Gas zone colour is not under its own toggle")
check(type(pox_gas_zone_color) == "table" and pox_gas_zone_color[1] >= 40 and pox_gas_zone_color[1] <= 160
    and pox_gas_zone_color[3] > pox_gas_zone_color[2] and pox_gas_zone_color[3] > pox_gas_zone_color[4],
    "the Pox Gas zones do not default to a translucent green")

-- Every text exists in every language, and the game's own word for Pox Gas names the indicator
-- and the zones.
local POX_GAS_TERM_BY_LANGUAGE = {
    en = "Pox Gas",
    fr = "Gaz vérolé",
    de = "Seuchengas",
    it = "Gas pestifero",
    es = "Gas de plaga",
    pl = "wysypkow",
    ["pt-br"] = "Gás Pustulante",
    ru = "чумн",
    ja = "ポックスガス",
    ko = "폭스 가스",
    ["zh-cn"] = "瘟疫毒气",
    ["zh-tw"] = "瘟疫毒氣",
}

for _, key in ipairs({
    "tab_hazards",
    "show_pox_gas_indicator",
    "show_pox_gas_indicator_tooltip",
    "pox_gas_indicator_angle",
    "pox_gas_indicator_angle_tooltip",
    "pox_gas_indicator_safe_color",
    "pox_gas_indicator_potential_color",
    "pox_gas_indicator_imminent_color",
    "pox_gas_indicator_active_color",
    "pox_gas_indicator_color_slider_tooltip",
    "show_pox_gas_floor",
    "show_pox_gas_floor_tooltip",
    "radar_navmesh_pox_gas_color",
}) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local text = localization[key] and localization[key][language]

        check(type(text) == "string" and text ~= "" and text ~= key, key .. " (" .. language .. "): has no text")
    end
end

for _, key in ipairs({
    "show_pox_gas_indicator",
    "show_pox_gas_indicator_tooltip",
    "show_pox_gas_floor",
    "show_pox_gas_floor_tooltip",
    "radar_navmesh_pox_gas_color",
}) do
    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local text = localization[key] and localization[key][language] or ""
        local term = POX_GAS_TERM_BY_LANGUAGE[language]

        check(text:find(term, 1, true) ~= nil or text:lower():find(term:lower(), 1, true) ~= nil,
            key .. " (" .. language .. "): does not use the game's word for Pox Gas")
    end
end

-- The liquid area capture is installed with the feature modules, runs at the end of every scan
-- once the scan's cost is taken, is cleared by the mission reset and is held to the lints above.
do
    local liquid_areas_source = assert(io.open("Radar/scripts/mods/Radar/Radar_liquid_areas.lua")):read("*a")
    local install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_liquid_areas", shared_env)', 1, true)
    local locals = 0

    for _ in liquid_areas_source:gmatch(LF .. "    local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200, "Radar_liquid_areas.lua declares " .. locals .. " top level locals; LuaJIT allows 200")
    check_declared_aliases(liquid_areas_source, "Radar_liquid_areas.lua")
    check_local_use_before_declaration(liquid_areas_source, "Radar_liquid_areas.lua")

    check(install_at ~= nil and pox_gas_install_at ~= nil and navmesh_install_at ~= nil
        and pox_gas_install_at < install_at and install_at < navmesh_install_at,
        "the liquid area capture is not installed with the feature modules")
    check(tracking_source:find("        _debug_log_scan()" .. LF .. "        _capture_liquid_areas()" .. LF .. "    end",
        1, true) ~= nil,
        "the liquid area capture does not run at the end of every scan, once the scan's cost is taken")
    check(tracking_source:find("        _reset_liquid_area_state()" .. LF, 1, true) ~= nil,
        "the mission reset does not clear the liquid area capture")

    -- Debug logs gate everything; the setting is asked first and the game is read last.
    local capture_body = liquid_areas_source:match("function _capture_liquid_areas%(%)(.-)" .. LF .. "    end") or ""
    local gate_at = capture_body:find('if mod:get("debug_mode") ~= true then', 1, true)
    local clock_at = capture_body:find("_safe_gameplay_time()", 1, true)
    local run_at = capture_body:find("pcall(_capture)", 1, true)

    check(gate_at ~= nil and clock_at ~= nil and run_at ~= nil and gate_at < clock_at and clock_at < run_at,
        "the liquid area capture reads the game before it asks for the debug logs")

    -- A reader only; nothing of the game is hooked, deleted or cleared, and the host's own
    -- query, which a client's extension lacks, is not what the cells are read through.
    check(liquid_areas_source:find(":hook", 1, true) == nil
        and liquid_areas_source:find("mark_for_deletion", 1, true) == nil
        and liquid_areas_source:find("remove_any_cell", 1, true) == nil
        and liquid_areas_source:find("is_position_inside", 1, true) == nil,
        "the liquid area capture hooks or drives the game's liquid areas, or asks the host's own query")
    check(liquid_areas_source:find('rawget(extension, "_flow")', 1, true) ~= nil
        and liquid_areas_source:find('rawget(extension, "_area_template_name")', 1, true) ~= nil,
        "a patch's cells and template are not read from the extension's own fields")
    check(liquid_areas_source:find("local ROW_PER_CELL = math_sqrt(3) * 0.5", 1, true) ~= nil,
        "a cell's depth is not the row distance of the game's hex grid")
end

-- The hazard patches are a feature module of their own: installed after the liquid area capture,
-- scanned on the droppable tick after Pox Gas, cleared by the mission reset, drawn by their own
-- renderer on the map geometry layer, and held to the lints above.
do
    local hazard_source = assert(io.open("Radar/scripts/mods/Radar/Radar_hazard_patches.lua")):read("*a")
    local hazard_renderer_source =
        assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua")):read("*a")
    local navmesh_renderer_source =
        assert(io.open("Radar/scripts/mods/Radar/ui/Radar_navmesh_renderer.lua")):read("*a")
    local install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_hazard_patches", shared_env)', 1, true)
    local liquid_areas_install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_liquid_areas", shared_env)', 1, true)
    local locals = 0

    for _ in hazard_source:gmatch(LF .. "    local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200, "Radar_hazard_patches.lua declares " .. locals .. " top level locals; LuaJIT allows 200")
    locals = 0

    for _ in hazard_renderer_source:gmatch(LF .. "local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200,
        "ui/Radar_hazard_patch_renderer.lua declares " .. locals .. " file level locals; LuaJIT allows 200")
    check_declared_aliases(hazard_source, "Radar_hazard_patches.lua")
    check_declared_aliases(hazard_renderer_source, "ui/Radar_hazard_patch_renderer.lua")
    check_local_use_before_declaration(hazard_source, "Radar_hazard_patches.lua")
    check_local_use_before_declaration(hazard_renderer_source, "ui/Radar_hazard_patch_renderer.lua")

    check(install_at ~= nil and liquid_areas_install_at ~= nil and navmesh_install_at ~= nil
        and liquid_areas_install_at < install_at and install_at < navmesh_install_at,
        "the hazard patch module is not installed with the feature modules")
    check(tracking_source:find("            _scan_pox_gas()" .. LF .. "            _scan_hazard_patches()" .. LF
        .. "        end", 1, true) ~= nil,
        "the hazard patch scan does not close the droppable block, after the Pox Gas scan")
    check(respawn_droppable_block ~= nil and respawn_droppable_block:find("_scan_hazard_patches()", 1, true) ~= nil,
        "the hazard patch scan does not run on the droppable tick")
    check(tracking_source:find("        _reset_hazard_patch_state()" .. LF, 1, true) ~= nil,
        "the mission reset does not clear the hazard patches")

    -- The three options are read before anything of the game, so with all of them off the scan is skipped.
    local scan_body = hazard_source:match("local function _scan%(%)(.-)" .. LF .. "    end") or ""
    local options_at = scan_body:find('mod:get("show_hazard_slime_patches") ~= false', 1, true)
    local all_off_at = scan_body:find("if not fire and not gas and not slime then", 1, true)
    local system_at = scan_body:find("_safe_extension_system(LIQUID_AREA_SYSTEM_NAME)", 1, true)

    check(scan_body:find('mod:get("show_hazard_fire_patches") ~= false', 1, true) ~= nil
        and scan_body:find('mod:get("show_hazard_gas_patches") ~= false', 1, true) ~= nil
        and options_at ~= nil and all_off_at ~= nil and system_at ~= nil
        and options_at < all_off_at and all_off_at < system_at,
        "the hazard patch scan asks the game before its three options")
    check(hazard_source:find('local LIQUID_AREA_SYSTEM_NAME = "liquid_area_system"', 1, true) ~= nil,
        "the hazard patches are not read from the liquid area system")

    -- A reader only; nothing of the game is hooked, deleted or cleared, and the host's own
    -- query, which a client's extension lacks, is not what the cells are read through.
    check(hazard_source:find(":hook", 1, true) == nil
        and hazard_source:find("mark_for_deletion", 1, true) == nil
        and hazard_source:find("remove_any_cell", 1, true) == nil
        and hazard_source:find("is_position_inside", 1, true) == nil
        and hazard_source:find("is_position_in_liquid", 1, true) == nil,
        "the hazard patch module hooks or drives the game's liquid areas, or asks the host's own query")
    check(hazard_source:find('rawget(patch.extension, "_flow")', 1, true) ~= nil
        and hazard_source:find('rawget(extension, "_area_template_name")', 1, true) ~= nil,
        "a patch's cells and template are not read from the extension's own fields")
    check(hazard_source:find("local ROW_PER_CELL = math_sqrt(3) * 0.5", 1, true) ~= nil,
        "a cell's depth is not the row distance of the game's hex grid")
    check(hazard_source:find("local j = math_floor(dy / row + 0.5)", 1, true) ~= nil
        and hazard_source:find("local i = math_floor(dx / cell - j * 0.5 + 0.5)", 1, true) ~= nil,
        "a cell is not snapped onto the grid as the game rounds a position, the row first")
    check(hazard_source:find("local GRID_TOLERANCE = 0.125", 1, true) ~= nil,
        "a cell may lie more than a network step off its grid point and still be drawn")

    -- The allow-list holds what a capture has shown to hurt players, and the three hostile patches
    -- Darktide 1.14.0 added, which its source shows to hurt or slow them, and nothing else.
    local DRAWN = {
        renegade_grenadier_fire_grenade = "FIRE",
        prop_fire = "FIRE",
        renegade_flamer_liquid_paint = "FIRE",
        cultist_flamer_liquid_paint = "TOX_FIRE",
        renegade_flamer_backpack = "FIRE",
        interrupted_renegade_flamer_backpack = "FIRE",
        cultist_flamer_backpack = "TOX_FIRE",
        interrupted_cultist_flamer_backpack = "TOX_FIRE",
        grudge_mark_combustion_fire = "FIRE",
        cultist_grenadier_gas = "GAS",
        rotten_armor = "GAS",
        twin_toxic_gas = "GAS",
        twin_gas_phase_toxic_gas = "GAS",
        buildup_twin_toxic_gas = "GAS",
        buildup_twin_toxic_gas_slow = "GAS",
        grudge_mark_fuming_gas = "GAS",
        beast_of_nurgle_slime = "SLIME",
        havoc_enemy_corruption_liquid = "SLIME",
        prop_corruptor = "SLIME",
        nurgle_slime_world = "SLIME",
        chaos_poxwalker_spewer_vomit = "SLIME",
    }
    local allow_list = hazard_source:match("local FAMILY_BY_TEMPLATE = {(.-)" .. LF .. "    }") or ""
    local listed = 0

    for name, family in allow_list:gmatch(LF .. "        ([%w_]+) = FAMILY_([%u_]+),") do
        listed = listed + 1
        check(DRAWN[name] == family, name .. " is on the allow-list as " .. family)
    end

    check(listed == 21, "the allow-list holds " .. listed .. " templates instead of the 21 hostile ones")

    for _, name in ipairs({
        "fire_grenade", "broker_tox_grenade", "fire_trap", "shock_trap", "promethium",
        "ambush_disappear_toxic_gas", "prop_druglab_tank", "prop_filtration_tank",
        "twin_grenade_gas", "toxic_gas",
    }) do
        check(allow_list:find(LF .. "        " .. name .. " = ", 1, true) == nil,
            name .. " is on the allow-list, friendly or without a capture")
    end

    local faint_list = hazard_source:match("local FAINT_TEMPLATES = {(.-)" .. LF .. "    }") or ""

    check(faint_list == LF .. "        buildup_twin_toxic_gas = true," .. LF .. "        buildup_twin_toxic_gas_slow = true,",
        "the faint look is not that of the two buildup templates alone")

    -- The HUD element loads the layer and draws it after whichever floor plan is drawn, on the map
    -- geometry's layer, before the frame's foreground.
    local navmesh_draw_at = hud_source:find("            RadarNavmesh.draw(ui_renderer, t,", 1, true)
    local hazard_draw_at = hud_source:find("            RadarHazardPatches.draw(ui_renderer, t,", 1, true)
    local foreground_at = hud_source:find("        RadarHudRenderer.draw_radar_frame_foreground(self,", 1, true)

    check(hud_source:find('local RadarHazardPatches = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer")',
        1, true) ~= nil, "the HUD element does not load the hazard patch layer")
    check(hud_source:find("    local hazard_patches_active = RadarHazardPatches.is_active()" .. LF, 1, true) ~= nil
        and hud_source:find("    if strikemap_geometry_active or navmesh_geometry_active or hazard_patches_active then"
            .. LF, 1, true) ~= nil,
        "a hazard patch does not split the frame while no map geometry is drawn")
    check(hud_source:find("        elseif navmesh_geometry_active then" .. LF, 1, true) ~= nil,
        "the live scan is drawn for a hazard patch while it is not the map geometry")
    check(navmesh_draw_at ~= nil and hazard_draw_at ~= nil and foreground_at ~= nil
        and navmesh_draw_at < hazard_draw_at and hazard_draw_at < foreground_at,
        "the hazard patches are not drawn between the floor plan and the frame's foreground")
    check(hud_source:find("                center_x, center_y, projection_radius, range, z + 2, radar_style, draw_cache.icon_scale)"
        .. LF
        .. LF .. "            if profile_mark then" .. LF
        .. '                profile_mark = mod:radar_profiler_accumulate("draw_hazards", profile_mark)', 1, true) ~= nil,
        "the hazard patches are not drawn on the map geometry's layer, or not timed on their own")

    -- The profiler knows the layer's timing and its triangle count.
    check(tracking_source:find('        "draw_hazards",' .. LF .. '        "draw_markers",', 1, true) ~= nil
        and tracking_source:find('        "draw_geometry",' .. LF .. '        "draw_hazards",' .. LF
            .. '        "draw_marker_project",', 1, true) ~= nil
        and tracking_source:find('        "draw_hazard_triangles",' .. LF, 1, true) ~= nil
        and tracking_source:find("geometry_triangles=%s hazards_ms=%s hazard_triangles=%s\",", 1, true) ~= nil,
        "the profiler does not record the hazard patch layer")

    -- The layer shares the floor plan's current floor band and floor ranges.
    check(hazard_renderer_source:find("local CURRENT_FLOOR_HALF_DZ = 2.5", 1, true) ~= nil
        and navmesh_renderer_source:find("local NAVMESH_CURRENT_FLOOR_HALF_DZ = 2.5", 1, true) ~= nil
        and strikemap_geometry_source:find("local CURRENT_FLOOR_HALF_HEIGHT = 2.5", 1, true) ~= nil,
        "the hazard patches and the floor plans disagree on the current floor band")
    check(hazard_renderer_source:find('_clamp_range(mod:get("navmesh_range_above"), DEFAULT_RANGE_ABOVE)', 1, true) ~= nil
        and hazard_renderer_source:find('_clamp_range(mod:get("navmesh_range_below"), DEFAULT_RANGE_BELOW)', 1, true)
            ~= nil
        and hazard_renderer_source:find("local OVERVIEW_RANGE = 30", 1, true) ~= nil,
        "the hazard patches do not follow the floor ranges of the map geometry")
    check(hazard_renderer_source:find("local FAINT_OPACITY = 0.4", 1, true) ~= nil,
        "the faint look is not two fifths of a colour's opacity")
    check(hazard_renderer_source:find(":hook", 1, true) == nil, "the hazard patch layer hooks the game")

    -- One colour per family under that family's toggle; fire an orange, gas a green close to the Pox
    -- Gas zones, slime an ochre between them, all translucent.
    local FAMILIES = { "fire", "gas", "slime" }
    local family_colors = {}

    for index, family in ipairs(FAMILIES) do
        local prefix = "radar_hazard_" .. family
        local setting_id = "show_hazard_" .. family .. "_patches"
        local color = color_settings.default_color(prefix)
        local anchored = false

        for _, descriptor in ipairs(color_settings.anchored_color_settings[setting_id] or {}) do
            anchored = anchored or descriptor.prefix == prefix
        end

        family_colors[index] = color or { 0, 0, 0, 0 }
        check(anchored, "the " .. family .. " patch colour is not under its own toggle")
        check(type(color) == "table" and color[1] >= 40 and color[1] <= 160,
            "the " .. family .. " patch colour is not translucent")
        check(data_source:find('setting_id = "' .. setting_id .. '",' .. LF
            .. '                            type = "checkbox",' .. LF
            .. "                            default_value = true,", 1, true) ~= nil,
            setting_id .. " is not a checkbox that is on by default")

        for _, key in ipairs({ setting_id, setting_id .. "_tooltip", prefix .. "_color" }) do
            for _, language in ipairs(LOCALIZATION_LANGUAGES) do
                local text = localization[key] and localization[key][language]

                check(type(text) == "string" and text ~= "" and text ~= key, key .. " (" .. language .. "): has no text")
            end
        end
    end

    local fire, gas, slime = family_colors[1], family_colors[2], family_colors[3]
    local pox_gas = color_settings.default_color("radar_navmesh_pox_gas")

    check(fire[2] > fire[3] * 1.8 and fire[3] > fire[4], "the fire patches do not default to an orange")
    check(gas[3] > gas[2] and gas[3] > gas[4], "the gas patches do not default to a green")
    check(math.abs(gas[2] - pox_gas[2]) <= 40 and math.abs(gas[3] - pox_gas[3]) <= 40
        and math.abs(gas[4] - pox_gas[4]) <= 40, "the gas patches do not default to a green close to the Pox Gas zones")
    check(slime[2] > slime[3] and slime[3] > slime[4] and slime[2] < slime[3] * 1.5,
        "the slime patches do not default to an ochre")

    -- The Dreg Tox Flamer's fire is a second colour under the fire toggle: a green at the top of
    -- its channel, at least as opaque as other fire and well apart from the two gas greens.
    local tox_fire = color_settings.default_color("radar_hazard_tox_fire") or { 0, 0, 0, 0 }
    local fire_prefixes = {}

    for _, descriptor in ipairs(color_settings.anchored_color_settings.show_hazard_fire_patches or {}) do
        fire_prefixes[#fire_prefixes + 1] = descriptor.prefix
    end

    check(table.concat(fire_prefixes, ",") == "radar_hazard_fire,radar_hazard_tox_fire",
        "the fire patch toggle lists the colours " .. table.concat(fire_prefixes, ","))
    check(tox_fire[3] == 255 and tox_fire[2] <= 80 and tox_fire[4] <= 100 and tox_fire[1] >= fire[1]
        and tox_fire[1] <= 160,
        "the fire of the Dreg Tox Flamer does not default to a bright, translucent green")
    check(gas[2] - tox_fire[2] >= 60 and pox_gas[2] - tox_fire[2] >= 60 and tox_fire[3] - gas[3] >= 30
        and tox_fire[3] - pox_gas[3] >= 30,
        "the fire of the Dreg Tox Flamer does not default to a green well apart from the gas greens")

    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local text = localization.radar_hazard_tox_fire_color and localization.radar_hazard_tox_fire_color[language]

        check(type(text) == "string" and text ~= "" and text ~= "radar_hazard_tox_fire_color"
            and text ~= localization.radar_hazard_fire_color[language],
            "radar_hazard_tox_fire_color (" .. language .. "): has no text of its own")
    end

    -- A patch carries its family as an index, and the layer colours it by that index: the three
    -- families, the Dreg Tox Flamer's fire, the Pox Gas zones, the electrified floors and the areas of
    -- the Defend the Faithful shrines, with the defaults as fallbacks.
    local LAYER_PREFIXES = {
        "radar_hazard_fire",
        "radar_hazard_gas",
        "radar_hazard_slime",
        "radar_hazard_tox_fire",
        "radar_navmesh_pox_gas",
        "radar_hazard_electric_floor",
        "radar_saints_grudge_shrine_area",
    }
    local asked_prefixes = ""
    local fallbacks = ""

    for index = 1, #LAYER_PREFIXES do
        local color = color_settings.default_color(LAYER_PREFIXES[index]) or { 0, 0, 0, 0 }

        asked_prefixes = asked_prefixes .. LF .. '    "' .. LAYER_PREFIXES[index] .. '",'
        fallbacks = fallbacks .. LF .. string.format("    { %d, %d, %d, %d },", color[1], color[2], color[3], color[4])
    end

    check(hazard_renderer_source:match("local FAMILY_COLOR_PREFIXES = {(.-)" .. LF .. "}") == asked_prefixes
        and hazard_renderer_source:match("local FAMILY_FALLBACK_COLORS = {(.-)" .. LF .. "}") == fallbacks,
        "the hazard patch layer's colours and fallbacks are not the seven colour settings and their defaults")
    check(hazard_source:find("    local FAMILY_FIRE = 1" .. LF .. "    local FAMILY_GAS = 2" .. LF
        .. "    local FAMILY_SLIME = 3" .. LF .. "    local FAMILY_TOX_FIRE = 4" .. LF, 1, true) ~= nil
        and pox_gas_source:find("    local HAZARD_FAMILY_POX_GAS = 5" .. LF, 1, true) ~= nil
        and assert(io.open("Radar/scripts/mods/Radar/Radar_electric_floors.lua")):read("*a"):find(
            "    local HAZARD_FAMILY_ELECTRIC_FLOOR = 6" .. LF, 1, true) ~= nil
        and events_source:find("    local SAINTS_GRUDGE_SHRINE_AREA_FAMILY = 7" .. LF, 1, true) ~= nil,
        "a family index does not point at its colour in the hazard patch layer")
    check(hazard_renderer_source:find("    local get_pox_gas_patches = mod.get_pox_gas_patches" .. LF, 1, true) ~= nil
        and pox_gas_source:find("    function mod:get_pox_gas_patches()" .. LF, 1, true) ~= nil
        and navmesh_renderer_source:find("pox_gas", 1, true) == nil
        and strikemap_geometry_source:find("pox_gas", 1, true) == nil,
        "the Pox Gas zones are not drawn by the hazard patch layer alone, apart from the map geometry")
    check(pox_gas_source:find("    local CURRENT_FLOOR_HALF_DZ = 2.5" .. LF, 1, true) ~= nil,
        "the Pox Gas zones and the hazard patch layer disagree on the current floor band")

    -- Each tooltip names its sources as the game names them, and the gas one points to the Pox Gas
    -- option with the game's own word.
    local SOURCE_KEYS = {
        show_hazard_fire_patches_tooltip = {
            "loc_breed_display_name_renegade_grenadier",
            "loc_breed_display_name_renegade_flamer",
            "loc_breed_display_name_cultist_flamer",
            "loc_breed_display_name_chaos_plage_ogryn",
            "loc_grudge_marks_combustion",
        },
        show_hazard_gas_patches_tooltip = {
            "loc_breed_display_name_cultist_grenadier",
            "loc_havoc_rotten_armor_name",
            "loc_breed_display_name_chaos_plage_ogryn",
            "loc_grudge_marks_fuming",
        },
        show_hazard_slime_patches_tooltip = {
            "loc_breed_display_name_chaos_beast_of_nurgle",
            "loc_havoc_enemies_corrupted_name",
            "loc_mission_name_cm_habs",
            "loc_breed_display_name_poxwalker_spewer",
        },
    }

    for key, source_keys in pairs(SOURCE_KEYS) do
        for _, language in ipairs(LOCALIZATION_LANGUAGES) do
            local text = localization[key] and localization[key][language] or ""

            for _, source_key in ipairs(source_keys) do
                check(text:find(source_key, 1, true) ~= nil, key .. " (" .. language .. "): does not name " .. source_key)
            end
        end
    end

    -- A Plague Ogryn is a source only with its Blight Mark, named as the enemy with the mark in
    -- brackets, full width in Japanese and Chinese, and without the full stop a game name may end with.
    local previous_localize = _G.Localize

    _G.Localize = function(key)
        return tostring(key) .. "."
    end

    local stopped_localization = assert(loadfile("Radar/scripts/mods/Radar/Radar_localization.lua"))()

    _G.Localize = previous_localize

    for _, pair in ipairs({
        { "show_hazard_fire_patches_tooltip", "loc_grudge_marks_combustion" },
        { "show_hazard_gas_patches_tooltip", "loc_grudge_marks_fuming" },
    }) do
        for _, language in ipairs(LOCALIZATION_LANGUAGES) do
            local wide = language == "ja" or language == "zh-cn" or language == "zh-tw"
            local name = "loc_breed_display_name_chaos_plage_ogryn" .. (wide and "（" or " (") .. pair[2]
                .. (wide and "）" or ")")
            local text = localization[pair[1]][language] or ""
            local stopped = stopped_localization[pair[1]][language] or ""

            check(text:find(name, 1, true) ~= nil and stopped:find(name, 1, true) ~= nil,
                pair[1] .. " (" .. language .. "): does not name the Plague Ogryn with its Blight Mark in brackets")
            check(select(2, text:gsub("loc_breed_display_name_chaos_plage_ogryn", "")) == 1,
                pair[1] .. " (" .. language .. "): names the Plague Ogryn apart from its Blight Mark")
        end
    end

    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local fire_text = localization.show_hazard_fire_patches_tooltip[language] or ""
        local gas_text = localization.show_hazard_gas_patches_tooltip[language] or ""
        local slime_text = localization.show_hazard_slime_patches_tooltip[language] or ""
        local term = POX_GAS_TERM_BY_LANGUAGE[language]

        check(fire_text:find(localization.show_fire_barrels[language], 1, true) ~= nil,
            "show_hazard_fire_patches_tooltip (" .. language .. "): does not name the fire barrels as their option does")
        check(gas_text:find(localization.show_karnak_twins[language], 1, true) ~= nil,
            "show_hazard_gas_patches_tooltip (" .. language .. "): does not name the Karnak Twins as their option does")
        check(gas_text:find(term, 1, true) ~= nil or gas_text:lower():find(term:lower(), 1, true) ~= nil,
            "show_hazard_gas_patches_tooltip (" .. language .. "): does not use the game's word for Pox Gas")
        check(slime_text:sub(-1) ~= " " and fire_text:sub(-1) ~= " " and gas_text:sub(-1) ~= " ",
            "a hazard patch tooltip (" .. language .. ") ends without its list of sources")

        -- The Pox Gas tint's tooltip sends the reader to the gas patches by their own title.
        check((localization.show_pox_gas_floor_tooltip[language] or ""):find(
            localization.show_hazard_gas_patches[language], 1, true) ~= nil,
            "show_pox_gas_floor_tooltip (" .. language .. "): does not name the gas patch option")
    end
end

-- The hazard zones are a feature module of their own: installed after the hazard patches, scanned
-- on every scan right after the droppable block, cleared by the mission reset, drawn by the hazard
-- patch layer, and held to the lints above. One safe hook records the Karnak Twins' mines, and a
-- barrel's running fuse reaches its marker through the radar target.
do
    local zones_source = assert(io.open("Radar/scripts/mods/Radar/Radar_hazard_zones.lua")):read("*a")
    local hazard_renderer_source =
        assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua")):read("*a")
    local indicator_source = assert(io.open("Radar/scripts/mods/Radar/ui/Radar_pox_gas_indicator.lua")):read("*a")
    local install_at = radar_source:find('_install("Radar/scripts/mods/Radar/Radar_hazard_zones", shared_env)', 1, true)
    local patches_install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_hazard_patches", shared_env)', 1, true)
    local locals = 0

    for _ in zones_source:gmatch(LF .. "    local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200, "Radar_hazard_zones.lua declares " .. locals .. " top level locals; LuaJIT allows 200")
    check_declared_aliases(zones_source, "Radar_hazard_zones.lua")
    check_local_use_before_declaration(zones_source, "Radar_hazard_zones.lua")

    check(install_at ~= nil and patches_install_at ~= nil and navmesh_install_at ~= nil
        and patches_install_at < install_at and install_at < navmesh_install_at,
        "the hazard zone module is not installed after the hazard patches, with the feature modules")
    check(tracking_source:find("            _scan_hazard_patches()" .. LF .. "        end" .. LF .. LF
        .. "        _scan_hazard_zones(droppable_scan_due)" .. LF, 1, true) ~= nil,
        "the hazard zone scan does not run on every scan, right after the droppable block")
    check(tracking_source:find("        _reset_hazard_zone_state()" .. LF, 1, true) ~= nil,
        "the mission reset does not clear the hazard zones")

    -- One safe hook on the projectile effects records the mines, and nothing drives the game.
    local hooks = 0

    for _ in zones_source:gmatch("mod:hook") do
        hooks = hooks + 1
    end

    check(hooks == 1 and zones_source:find('    mod:hook_safe("ProjectileFxExtension", "start_fx", function(self, effect_type)'
        .. LF, 1, true) ~= nil,
        "the hazard zones do not record the mines through one safe hook on the projectile effects")
    check(zones_source:find(":start_fx", 1, true) == nil and zones_source:find(":mark_for_deletion", 1, true) == nil
        and zones_source:find("set_current_state", 1, true) == nil and zones_source:find(":is_active(", 1, true) == nil
        and zones_source:find(":current_state(", 1, true) == nil,
        "the hazard zone module calls into the game's hazards")
    check(zones_source:match("local MINE_TEMPLATES = {(.-)" .. LF .. "    }")
        == LF .. "        twin_grenade = true," .. LF .. "        mutator_pestilent_bauble_projectile = true,",
        "the mines are not the Karnak Twins' and the Havoc mutator's")

    -- Each hazard is read where the game keeps it, on the host and on a client.
    for _, read in ipairs({
        'rawget(extension, "_projectile_template")',
        'rawget(fuse, "proximity_radius")',
        'rawget(explosion, "radius")',
        'rawget(fuse, "arm_time")',
        'rawget(fuse, "fuse_time")',
        'rawget(damage, "_arm_time")',
        'rawget(damage, "_fuse_started")',
        'rawget(damage, "_life_time")',
        'rawget(damage, "_marked_for_deletion")',
        "game_mode.get_environmental_modifiers_handler",
        'rawget(handler, "_active_environmental_modifiers")',
        'rawget(data, "dynamic_unit_spawning")',
        'rawget(entry, "deal_damage")',
        'rawget(entry, "start_time")',
        'rawget(entry, "delayed_spawn_time")',
        'rawget(entry, "initial_delayed_spawn_time")',
        'rawget(settings, "impact_radius")',
        'rawget(extension, "_vfx_pos")',
        'rawget(extension, "_inner_radius")',
        'rawget(extension, "_outer_radius")',
        'rawget(extension, "_vortex_height")',
        'rawget(template, "movement_speed_debuff_radius")',
        'rawget(extension, "_current_state")',
        'rawget(extension, "_content")',
        'rawget(extension, "_trigger_timer")',
        'local HAZARD_PROP_SETTINGS_PATH = "scripts/settings/hazard_prop/hazard_prop_settings"',
        'local BOSS_SYSTEM_NAME = "boss_system"',
        'local DANCE_BREED_NAME = "renegade_wizard"',
        'local DANCE_FIELD_SAFE_RING = "safe_zone"',
        'local DANCE_FIELD_CENTER = "center_position"',
        'local DANCE_FIELD_BURNING = "should_play_damage_vfx"',
        'local DANCE_FIELD_STOPPING = "dance_is_stopping"',
        'local DANCE_ACTIONS_PATH = "scripts/settings/breed/breed_actions/renegade/renegade_wizard_actions"',
        "dance.circle_settings",
        "ring.inner_radius",
        "ring.outer_radius",
        "dance.anim_damage_timings",
        "dance.anim_duration",
        "dance.delay",
    }) do
        check(zones_source:find(read, 1, true) ~= nil, "the hazard zones do not read " .. read)
    end

    check(zones_source:find("    local DEFAULT_MINE_TRIGGER_RADIUS = 2" .. LF .. "    local DEFAULT_MINE_BLAST_RADIUS = 3" .. LF
        .. "    local DEFAULT_MINE_ARM_TIME = 3" .. LF .. "    local DEFAULT_MINE_FUSE_TIME = 1" .. LF
        .. "    local DEFAULT_STRIKE_RADIUS = 5" .. LF .. "    local DEFAULT_VORTEX_GRAB_RADIUS = 3" .. LF
        .. "    local DEFAULT_VORTEX_PULL_RADIUS = 8" .. LF .. "    local DEFAULT_VORTEX_SLOW_RADIUS = 14" .. LF
        .. "    local DEFAULT_VORTEX_HEIGHT = 13" .. LF
        .. "    local DEFAULT_EXPLOSIVE_BARREL_RADIUS = 6" .. LF .. "    local DEFAULT_FIRE_BARREL_RADIUS = 5" .. LF,
        1, true) ~= nil and zones_source:find("    local BARREL_FUSE_TIME = 3" .. LF, 1, true) ~= nil
        and hazard_renderer_source:find("local BARREL_FUSE_TIME = 3" .. LF, 1, true) ~= nil,
        "the hazard zones' fallbacks are not the game's values of 1.13.4")
    check(zones_source:find("    local DEFAULT_DANCE_RING_EDGES = { 3, 8, 13.5, 19, 24.5 }" .. LF, 1, true) ~= nil
        and zones_source:find("    local DEFAULT_DANCE_BURN_TIME = 4.8333" .. LF
            .. "    local DEFAULT_DANCE_WAVE_TIME = 8" .. LF, 1, true) ~= nil,
        "Rodin Karnak's dance falls back to other rings or times than the game's of 1.14.0")

    -- A barrel's fuse reaches its marker through the radar target, and the HUD draws the flash the
    -- hazard layer makes; the outline sits where the marker does.
    check(tracking_source:find('            target.hazard_fuse_end_t = (kind == "hazard_explosive_barrel" or kind == '
        .. '"hazard_fire_barrel")' .. LF .. "                and _hazard_barrel_fuse_end_t(unit) or nil" .. LF, 1, true)
        ~= nil, "a barrel's radar target does not carry its running fuse")
    check(hud_source:find("                local visual = target_visual(target, draw_cache)" .. LF .. LF
        .. "                if target.hazard_fuse_end_t ~= nil then" .. LF
        .. "                    visual = RadarHazardPatches.flash_marker_visual(visual, target.hazard_fuse_end_t)"
        .. LF .. "                end" .. LF, 1, true) ~= nil,
        "the HUD does not flash a triggered barrel's marker")

    -- The HUD draws with the game's main clock; the zones and fuses are gameplay times, so the layer
    -- asks the zone module for its time and never compares them with the time it is drawn with.
    check(zones_source:find("    function mod:get_hazard_time()" .. LF .. "        return _safe_gameplay_time()" .. LF, 1,
        true) ~= nil
        and hazard_renderer_source:find("    local get_hazard_time = mod.get_hazard_time" .. LF, 1, true) ~= nil
        and hazard_renderer_source:find("_draw_zones(ui_renderer, gui, layer, hazard_t, basis,", 1, true) ~= nil,
        "the hazard zones are not timed in the zone module's gameplay time")
    check(pickups_source:find("    function _hazard_prop_position(unit, extension)" .. LF, 1, true) ~= nil
        and zones_source:find("_hazard_prop_position(barrel.unit, extension)", 1, true) ~= nil,
        "a barrel's blast outline does not sit where its marker does")

    -- The layer flashes with the Pox Gas indicator's blink curve and cuts the zones with the shared
    -- clipper; a fill keeps half of its colour's opacity.
    check(indicator_source:find("RadarPoxGasIndicator.warning_flash_shown = _imminent_color_shown" .. LF, 1, true) ~= nil
        and hazard_renderer_source:find("local _flash_shown = RadarPoxGasIndicator.warning_flash_shown" .. LF, 1, true)
            ~= nil,
        "the hazard layer does not flash with the Pox Gas indicator's blink curve")
    check(hazard_renderer_source:find("local ZONE_FILL_OPACITY = 0.5" .. LF, 1, true) ~= nil
        and hazard_renderer_source:find("local ZONE_ICON_LAYER_OFFSET = 4" .. LF, 1, true) ~= nil,
        "a zone's fill is not half of its colour's opacity, or its icon not above the frame")
    -- A flash takes the yellow the indicator blinks with, the default of its potential danger state.
    -- A mine is filled up to its blast outline, which its blast hurts in full out to, and a vortex's
    -- grab zone runs on to its pull outline in a lighter band.
    local indicator_fallbacks = indicator_source:match("local STATE_FALLBACK_COLORS = {(.-)" .. LF .. "}") or ""
    local potential_default = indicator_fallbacks:match("{ 255, %d+, %d+, %d+ },.-{ 255, (%d+, %d+, %d+) },")

    check(potential_default ~= nil
        and hazard_renderer_source:find("local FLASH_RGB = { " .. potential_default .. " }" .. LF, 1, true) ~= nil,
        "a flash is not the yellow of the Pox Gas indicator")
    check(hazard_renderer_source:find("local ZONE_FILL_MODES = { FILL_UP_TO_RING, FILL_OWN_RADIUS, FILL_BAND_TO_RING, "
        .. "FILL_OWN_RADIUS, FILL_OWN_RADIUS," .. LF .. "    FILL_AROUND_RING }" .. LF, 1, true) ~= nil,
        "a mine is not filled up to its blast outline, a vortex's grab zone does not run on to its pull outline, "
            .. "or a dance is not filled around its safe ring")
    check(hazard_renderer_source:find("local ZONE_ICON_KINDS = { true, true, true, false, false, false }" .. LF, 1,
        true) ~= nil, "the zone icons are not on the mines, the strikes and the vortices alone")
    check(hazard_renderer_source:find('local ZONE_ICON = "content/ui/materials/icons/circumstances/placeholder"' .. LF,
        1, true) ~= nil and hazard_renderer_source:find("local ZONE_ICONS", 1, true) == nil,
        "the mine, strike and vortex zones do not share the warning icon")

    -- One colour per hazard under its own toggle, with the layer's fallbacks equal to the defaults;
    -- a barrel's outline takes its marker's colour.
    local ZONE_SETTINGS = {
        { "show_hazard_twin_mines", "radar_hazard_twin_mine" },
        { "show_hazard_voltaic_storm", "radar_hazard_voltaic_storm" },
        { "show_hazard_dust_vortex", "radar_hazard_dust_vortex" },
        { "show_hazard_spillway_rings", "radar_hazard_spillway_rings", true },
    }
    local fallbacks = ""
    local late_fallbacks = ""

    for _, pair in ipairs(ZONE_SETTINGS) do
        local setting_id, prefix = pair[1], pair[2]
        local color = color_settings.default_color(prefix) or { 0, 0, 0, 0 }
        local anchored = false

        for _, descriptor in ipairs(color_settings.anchored_color_settings[setting_id] or {}) do
            anchored = anchored or descriptor.prefix == prefix
        end

        check(anchored, "the " .. prefix .. " colour is not under its own toggle")
        check(data_source:find('setting_id = "' .. setting_id .. '",' .. LF
            .. '                            type = "checkbox",' .. LF
            .. "                            default_value = true,", 1, true) ~= nil,
            setting_id .. " is not a checkbox that is on by default")
        check(zones_source:find('mod:get("' .. setting_id .. '") ~= false', 1, true) ~= nil,
            "the hazard zones do not read " .. setting_id)

        for _, key in ipairs({ setting_id .. "_tooltip", prefix .. "_color" }) do
            for _, language in ipairs(LOCALIZATION_LANGUAGES) do
                local text = localization[key] and localization[key][language]

                check(type(text) == "string" and text ~= "" and text ~= key, key .. " (" .. language .. "): has no text")
            end
        end

        local fallback = LF .. string.format("    { %d, %d, %d, %d },", color[1], color[2], color[3], color[4])

        if pair[3] then
            late_fallbacks = late_fallbacks .. fallback
        else
            fallbacks = fallbacks .. fallback
        end
    end

    for _, kind in ipairs({ "hazard_explosive_barrel", "hazard_fire_barrel" }) do
        local color = color_settings.default_marker_color(kind) or { 0, 0, 0, 0 }

        fallbacks = fallbacks .. LF .. string.format("    { %d, %d, %d, %d },", color[1], color[2], color[3], color[4])
    end

    check(hazard_renderer_source:match("local ZONE_FALLBACK_COLORS = {(.-)" .. LF .. "}")
        == fallbacks .. late_fallbacks,
        "the hazard layer's zone fallbacks are not the three zone colours, the two barrel marker colours and the "
            .. "colour of Rodin Karnak's rings")
    check(hazard_renderer_source:find('local ZONE_MARKER_KINDS = { false, false, false, "hazard_explosive_barrel", '
        .. '"hazard_fire_barrel", false }', 1, true) ~= nil,
        "a barrel's outline does not take its marker's colour")

    -- The storm and the vortex are titled with the game's own names, and the mine option names the
    -- Karnak Twins as their own option does.
    check(localization.show_hazard_voltaic_storm.en == "loc_expeditions_modifier_environment_lightning_storm"
        and localization.show_hazard_dust_vortex.en == "loc_expeditions_modifier_environment_sand_vortex",
        "the storm and the vortex options are not titled with the game's own names")

    for _, key in ipairs({
        "show_hazard_twin_mines",
        "show_hazard_spillway_rings",
        "explosive_barrel_blast_zone",
        "explosive_barrel_blast_zone_tooltip",
        "fire_barrel_blast_zone",
        "fire_barrel_blast_zone_tooltip",
        "barrel_blast_zone_triggered",
        "barrel_blast_zone_always",
        "hazard_zone_color_slider_tooltip",
    }) do
        for _, language in ipairs(LOCALIZATION_LANGUAGES) do
            local text = localization[key] and localization[key][language]

            check(type(text) == "string" and text ~= "" and text ~= key, key .. " (" .. language .. "): has no text")
        end
    end

    check(localization.hazard_barrel_blast_outline == nil, "the barrel blast outline still has texts in the Hazards tab")

    -- The blast zone hangs off each barrel marker, and tracking hands every target collection to the
    -- zone module, so an outline follows its marker onto and off the radar.
    check(data_source:find('_barrel_dropdown("show_explosive_barrels", "explosive_barrel_blast_zone"),', 1, true) ~= nil
        and data_source:find('_barrel_dropdown("show_fire_barrels", "fire_barrel_blast_zone"),', 1, true) ~= nil
        and data_source:find("hazard_barrel_blast_outline", 1, true) == nil,
        "the blast zones do not hang off the barrel markers")
    check(zones_source:find('    local EXPLOSIVE_BLAST_SETTING_ID = "explosive_barrel_blast_zone"' .. LF, 1, true) ~= nil
        and zones_source:find('    local FIRE_BLAST_SETTING_ID = "fire_barrel_blast_zone"' .. LF, 1, true) ~= nil
        and zones_source:find("    function _sync_hazard_barrel_outlines(targets, count)" .. LF, 1, true) ~= nil
        and tracking_source:find("        _sync_hazard_barrel_outlines(targets, was_capped and max_markers or target_total)"
            .. LF, 1, true) ~= nil,
        "a barrel's outline does not follow its marker onto and off the radar")

    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        check((localization.show_hazard_twin_mines_tooltip[language] or ""):find(
            localization.show_karnak_twins[language], 1, true) ~= nil,
            "show_hazard_twin_mines_tooltip (" .. language .. "): does not name the Karnak Twins as their option does")

        for _, key in ipairs({ "explosive_barrel_blast_zone_tooltip", "fire_barrel_blast_zone_tooltip" }) do
            local text = localization[key] and localization[key][language] or ""

            check(text:find(localization.barrel_blast_zone_triggered[language], 1, true) ~= nil
                and text:find(localization.barrel_blast_zone_always[language], 1, true) ~= nil
                and text:find(localization.show_only_tagged_items[language], 1, true) ~= nil,
                key .. " (" .. language .. "): does not name its two options and the tagged-items filter by their titles")
        end

        check((localization.fire_barrel_blast_zone_tooltip[language] or ""):find(
            localization.show_hazard_fire_patches[language], 1, true) ~= nil,
            "fire_barrel_blast_zone_tooltip (" .. language .. "): does not name the fire patch option by its title")
    end
end

-- The electrified floors are a feature module of their own: installed after the hazard zones,
-- scanned on every scan right after them, cleared by the mission reset, drawn by the hazard patch
-- layer as a family of its own, and held to the lints above. The module reads the floor's own
-- state and asks the engine about its damage volume, hooks nothing and drives nothing.
do
    local floors_source = assert(io.open("Radar/scripts/mods/Radar/Radar_electric_floors.lua")):read("*a")
    local hazard_renderer_source =
        assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua")):read("*a")
    local install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_electric_floors", shared_env)', 1, true)
    local zones_install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_hazard_zones", shared_env)', 1, true)
    local locals = 0

    for _ in floors_source:gmatch(LF .. "    local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200, "Radar_electric_floors.lua declares " .. locals .. " top level locals; LuaJIT allows 200")
    check_declared_aliases(floors_source, "Radar_electric_floors.lua")
    check_local_use_before_declaration(floors_source, "Radar_electric_floors.lua")

    check(install_at ~= nil and zones_install_at ~= nil and navmesh_install_at ~= nil
        and zones_install_at < install_at and install_at < navmesh_install_at,
        "the electric floor module is not installed after the hazard zones, with the feature modules")
    check(tracking_source:find("        _scan_hazard_zones(droppable_scan_due)" .. LF
        .. "        _scan_electric_floors()" .. LF, 1, true) ~= nil,
        "the electric floor scan does not run on every scan, right after the hazard zones")
    check(tracking_source:find("        _reset_electric_floor_state()" .. LF, 1, true) ~= nil,
        "the mission reset does not clear the electric floors")

    -- The game's own names; the floor component, its damage volume and the volume both work in,
    -- and the floor's states. Nothing is hooked and no method of the game's floor is called.
    check(floors_source:find('    local FLOOR_COMPONENT_NAME = "ElectricFloor"' .. LF, 1, true) ~= nil
        and floors_source:find('    local DAMAGE_COMPONENT_NAME = "DamageVolume"' .. LF, 1, true) ~= nil
        and floors_source:find('    local DAMAGE_VOLUME_NAME = "damage_volume"' .. LF, 1, true) ~= nil
        and floors_source:find('    local STATE_ACTIVE = "active"' .. LF, 1, true) ~= nil
        and floors_source:find('    local STATE_CHARGING = "charging"' .. LF, 1, true) ~= nil
        and floors_source:find('rawget(floor.component, "_state")', 1, true) ~= nil,
        "the electric floors are not read from the game's floor component and damage volume")
    check(floors_source:find("mod:hook", 1, true) == nil and floors_source:find(":electric_floor_", 1, true) == nil
        and floors_source:find(":_set_state", 1, true) == nil and floors_source:find("set_electrified", 1, true) == nil,
        "the electric floor module hooks or drives the game's floors")
    check(hazard_renderer_source:find("    local get_electric_floor_patches = mod.get_electric_floor_patches" .. LF, 1,
        true) ~= nil and floors_source:find("    function mod:get_electric_floor_patches()" .. LF, 1, true) ~= nil,
        "the hazard patch layer does not draw the electric floors")

    -- One checkbox in the Hazards tab, on by default, with its colour, and texts in every language.
    local color = color_settings.default_color("radar_hazard_electric_floor") or { 0, 0, 0, 0 }
    local anchored = false

    for _, descriptor in ipairs(color_settings.anchored_color_settings.show_hazard_electric_floors or {}) do
        anchored = anchored or descriptor.prefix == "radar_hazard_electric_floor"
    end

    check(anchored, "the electric floor colour is not under its own toggle")
    check(color[1] > 0 and color[1] < 255 and color[4] > color[2] and color[4] > color[3],
        "the electric floors do not default to a translucent blue")
    check(data_source:find('setting_id = "show_hazard_electric_floors",' .. LF
        .. '                            type = "checkbox",' .. LF
        .. "                            default_value = true,", 1, true) ~= nil
        and floors_source:find('    local SETTING_ID = "show_hazard_electric_floors"' .. LF, 1, true) ~= nil,
        "the electric floors are not a checkbox that is on by default, read by the module")

    for _, key in ipairs({ "show_hazard_electric_floors", "show_hazard_electric_floors_tooltip",
        "radar_hazard_electric_floor_color" }) do
        for _, language in ipairs(LOCALIZATION_LANGUAGES) do
            local text = localization[key] and localization[key][language]

            check(type(text) == "string" and text ~= "" and text ~= key, key .. " (" .. language .. "): has no text")
        end
    end
end

-- The improved Ammo Crates and Medical Crates are a feature module of their own: installed after the
-- electric floors, scanned on every scan right after the radar targets are collected, cleared by the
-- mission reset, and held to the lints above. It reads the game's keywords and its crates' own state
-- under the game's names, hooks only the husk init of the Medical Crate unit template and drives
-- nothing. The HUD decorates the four improvable kinds alone through the module's accessor, beside
-- their icons, and brings the upgrade icon closer to the deployed crates' icons, whose art sits inside
-- wider transparent margins.
do
    local improved_source =
        assert(io.open("Radar/scripts/mods/Radar/Radar_improved_deployables.lua")):read("*a")
    local color_settings_source = assert(io.open("Radar/scripts/mods/Radar/Radar_color_settings.lua")):read("*a")
    local install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_improved_deployables", shared_env)', 1, true)
    local floors_install_at =
        radar_source:find('_install("Radar/scripts/mods/Radar/Radar_electric_floors", shared_env)', 1, true)
    local IMPROVABLE_KINDS = {
        "pocketable_ammo_crate",
        "pocketable_medical_crate",
        "pickup_ammo_cache_deployable",
        "medical_crate_deployable",
    }
    local UPGRADE_ICON = "content/ui/materials/icons/crafting/upgrade_item"
    local locals = 0

    for _ in improved_source:gmatch(LF .. "    local [_%a]") do
        locals = locals + 1
    end

    check(locals < 200, "Radar_improved_deployables.lua declares " .. locals .. " top level locals; LuaJIT allows 200")
    check_declared_aliases(improved_source, "Radar_improved_deployables.lua")
    check_local_use_before_declaration(improved_source, "Radar_improved_deployables.lua")

    check(install_at ~= nil and floors_install_at ~= nil and navmesh_install_at ~= nil
        and floors_install_at < install_at and install_at < navmesh_install_at,
        "the improved deployable module is not installed after the electric floors, with the feature modules")
    check(tracking_source:find("        mod._radar_targets = _collect_radar_targets()" .. LF
        .. "        _scan_improved_deployables(mod._radar_targets, droppable_scan_due)" .. LF, 1, true) ~= nil,
        "the improved deployable scan does not run on every scan, right after the radar targets are collected")
    check(tracking_source:find("        _reset_improved_deployable_state()" .. LF, 1, true) ~= nil,
        "the mission reset does not clear the improved deployables")

    -- The game's own names; Field Improvisation's keywords and buff template, the buff extension class
    -- of another player on a client, the Medical Crate unit template and the field its heal keeps.
    for _, line in ipairs({
        '    local AMMO_KEYWORD = "improved_ammo_pickups"',
        '    local MEDICAL_KEYWORD = "improved_medical_crate"',
        '    local TALENT_BUFF_TEMPLATE_NAME = "veteran_better_deployables"',
        '    local HUSK_BUFF_EXTENSION_CLASS = "PlayerHuskBuffExtension"',
        '    local MEDICAL_CRATE_TEMPLATE_PATH = '
            .. '"scripts/extension_systems/unit_templates/medical_crate_deployable_unit_template"',
    }) do
        check(improved_source:find(LF .. line .. LF, 1, true) ~= nil, "the improved deployables do not name " .. line)
    end

    check(improved_source:find('rawget(logic, "_players_have_improved_keyword")', 1, true) ~= nil,
        "a deployed Medical Crate is not read from the state its heal keeps")

    -- One safe hook on the husk init, placed through the unit template's require, and nothing driven.
    local hooks = 0
    local hook_require_at = improved_source:find("mod:hook_require(MEDICAL_CRATE_TEMPLATE_PATH, function(", 1, true)
    local hook_safe_at = improved_source:find('mod:hook_safe(medical_crate_template, "husk_init", ', 1, true)

    for _ in improved_source:gmatch("mod:hook") do
        hooks = hooks + 1
    end

    check(hooks == 2 and hook_require_at ~= nil and hook_safe_at ~= nil and hook_require_at < hook_safe_at,
        "the improved deployables do not hook the Medical Crate husk init once, through the template's require")
    check(improved_source:find("ProximityHeal", 1, true) == nil and improved_source:find(":add_buff", 1, true) == nil
        and improved_source:find(":set_", 1, true) == nil,
        "the improved deployable module reaches into the crates' heal or drives the game")

    -- The HUD asks the module, inside the draw, how each of the four kinds is marked; the Consecrate
    -- icon sits beside the icon on their presentations alone, by a gap ratio of their own on the
    -- deployed crates.
    check(hud_source:find("local get_improved_deployable_look = mod.get_improved_deployable_look" .. LF, 1, true) ~= nil
        and hud_source:find(LF .. "local get_improved_deployable_look", 1, true) == nil
        and improved_source:find("    function mod:get_improved_deployable_look(kind, unit)" .. LF, 1, true) ~= nil,
        "the HUD does not read the improved deployable look from the module while it draws")

    local upgrade_icons = 0
    local upgrade_icon_at = hud_source:find(UPGRADE_ICON, 1, true)

    while upgrade_icon_at ~= nil do
        upgrade_icons = upgrade_icons + 1
        upgrade_icon_at = hud_source:find(UPGRADE_ICON, upgrade_icon_at + 1, true)
    end

    check(upgrade_icons == #IMPROVABLE_KINDS,
        "the HUD names the upgrade icon " .. upgrade_icons .. " times instead of once per improvable kind")

    -- The deployed crates' icon art sits inside wider transparent margins than the pickups', so their
    -- upgrade icon's box comes closer to, or overlaps, their icon's; the collectible crates keep the
    -- default gap.
    local GAP_RATIOS = {
        pickup_ammo_cache_deployable = "-0.22",
        medical_crate_deployable = "-0.05",
    }
    local gap_ratios = 0

    for _ in hud_source:gmatch(LF .. "        overlay_gap_ratio = ") do
        gap_ratios = gap_ratios + 1
    end

    check(gap_ratios == 2,
        "the HUD gives " .. gap_ratios .. " presentations a gap ratio instead of the two deployed crates")

    for _, kind in ipairs(IMPROVABLE_KINDS) do
        local presentation = hud_source:match(LF .. "    " .. kind .. " = {(.-)" .. LF .. "    },") or ""
        local gap_ratio = GAP_RATIOS[kind]

        check(presentation:find(LF .. '        improved_icon = "' .. UPGRADE_ICON .. '",', 1, true) ~= nil
            and presentation:find(LF .. '        overlay_anchor = "center_left",', 1, true) ~= nil,
            kind .. ": its presentation does not take the upgrade icon beside its icon")

        if gap_ratio ~= nil then
            check(presentation:find(LF .. "        overlay_gap_ratio = " .. gap_ratio .. ",", 1, true) ~= nil,
                kind .. ": its upgrade icon does not keep a gap of " .. gap_ratio .. " of its icon size")
        else
            check(presentation:find("overlay_gap_ratio", 1, true) == nil,
                kind .. ": its upgrade icon does not keep the default gap of the pickups")
        end
    end

    local stimm_presentation = hud_source:match(LF .. "    broker_stimm_field_crate_deployable = {(.-)" .. LF .. "    },")

    check(stimm_presentation ~= nil and stimm_presentation:find("upgrade_item", 1, true) == nil
        and stimm_presentation:find("improved_icon", 1, true) == nil
        and stimm_presentation:find("overlay_gap_ratio", 1, true) == nil,
        "the Stimm Supply takes the improved crates' upgrade icon or its gap")
    check(hud_source:find('            if visual and visual.overlay_anchor == "center_left" then' .. LF
        .. "                overlay_offset[1] = icon_offset[1] - "
        .. "RadarHudWidgets.marker_side_gap(size, visual.overlay_gap_ratio)" .. LF
        .. "                    - overlay_size" .. LF, 1, true) ~= nil
        and hud_source:find('visual.overlay_anchor == "center_left" and visual.color or nil', 1, true) ~= nil
        and widgets_source:find(LF .. "    marker_side_gap = _marker_side_gap," .. LF, 1, true) ~= nil,
        "the HUD does not place a left overlay beside the icon by its marker's own gap ratio, in the marker colour")

    -- The deployed Medical Crate has no ring accent of its own any more; "ring_accent" covers its
    -- presentation field, widget content, fit helper and draw_marker_ring_accent alike.
    local renderer_source = assert(io.open("Radar/scripts/mods/Radar/ui/Radar_hud_renderer.lua")):read("*a")

    for _, entry in ipairs({
        { "ui/Radar_hud_element.lua", hud_source },
        { "ui/Radar_hud_widgets.lua", widgets_source },
        { "ui/Radar_hud_renderer.lua", renderer_source },
    }) do
        check(entry[2]:find("ring_accent", 1, true) == nil, entry[1] .. " still mentions the ring accent")
    end

    -- An improved crate changes its marker colour in the HUD alone: its colour kind, and so its
    -- nearby highlight, stays the kind's own. The two improved colours are colour kinds only, under
    -- the indicator and shown in its colour modes, and they are the ones the module looks up.
    local color_kind_body =
        color_settings_source:match("    function mod:get_marker_color_kind%(kind, meta%)(.-)" .. LF .. "    end" .. LF)

    check(color_kind_body ~= nil and color_kind_body:find("improved", 1, true) == nil,
        "the colour kind of an improved crate changes, so its nearby highlight would too")

    for _, kind in ipairs(IMPROVABLE_KINDS) do
        check(mod:get_marker_color_kind(kind, nil) == kind, kind .. ": is not coloured under its own kind")
    end

    local improved_prefixes = {}

    for i, descriptor in ipairs(color_settings.anchored_color_settings.improved_deployables_look or {}) do
        improved_prefixes[i] = descriptor.prefix
        check(descriptor.label_role == "improved_state" and type(descriptor.show_in_mode) == "table"
            and table.concat(descriptor.show_in_mode, ",") == "color,icon_and_color",
            tostring(descriptor.prefix) .. " is not an improved state colour shown in the indicator's colour modes")
    end

    check(table.concat(improved_prefixes, ",") == "improved_ammo_crate_marker,improved_medical_crate_marker",
        "the indicator holds the colours " .. table.concat(improved_prefixes, ","))

    local color_kinds = improved_source:match("    local COLOR_KIND_BY_KIND = {(.-)" .. LF .. "    }") or ""
    local color_kind_count = 0

    for kind, color_kind in color_kinds:gmatch('([%a_]+) = "([%a_]+)"') do
        color_kind_count = color_kind_count + 1
        check(hud_source:match(LF .. "    " .. kind .. " = {(.-)" .. LF .. "    },") ~= nil
            and color_settings.default_marker_color(color_kind) ~= nil,
            kind .. ": the module looks up the colour " .. color_kind .. ", which is not registered")
    end

    check(color_kind_count == #IMPROVABLE_KINDS,
        "the module gives " .. color_kind_count .. " kinds an improved colour instead of the four improvable ones")

    -- Every text of the improved crates' settings in every language; the indicator and the estimate
    -- name Field Improvisation by the game's own name, and the estimate the Psykhanium as well. Their
    -- group is gone, and its title with it.
    check(localization.improved_deployables_group == nil, "the removed improved deployables group keeps its text")

    for _, key in ipairs({
        "improved_deployables_look",
        "improved_deployables_look_icon",
        "improved_deployables_look_color",
        "improved_deployables_look_icon_and_color",
        "improved_deployables_show_on",
        "improved_deployables_show_on_all",
        "improved_deployables_show_on_collectible",
        "improved_deployables_show_on_deployed",
        "improved_deployables_estimate",
        "improved_ammo_crate_color_title",
        "improved_medical_crate_color_title",
        "improved_deployables_look_tooltip",
        "improved_deployables_show_on_tooltip",
        "improved_deployables_estimate_tooltip",
        "improved_deployable_color_slider_tooltip",
    }) do
        for _, language in ipairs(LOCALIZATION_LANGUAGES) do
            local text = localization[key] and localization[key][language]

            check(type(text) == "string" and text ~= "" and text ~= key and not text:match("^[%l%d_]+$"),
                key .. " (" .. language .. "): has no text")
        end
    end

    for _, language in ipairs(LOCALIZATION_LANGUAGES) do
        local look_text = (localization.improved_deployables_look_tooltip or {})[language] or ""
        local estimate_text = (localization.improved_deployables_estimate_tooltip or {})[language] or ""

        check(look_text:find("loc_talent_veteran_better_deployables", 1, true) ~= nil,
            "improved_deployables_look_tooltip (" .. language .. "): does not name Field Improvisation")
        check(estimate_text:find("loc_talent_veteran_better_deployables", 1, true) ~= nil
            and estimate_text:find("loc_training_ground_view", 1, true) ~= nil,
            "improved_deployables_estimate_tooltip (" .. language .. "): does not name Field Improvisation and the "
                .. "Psykhanium")
    end
end

if #problems > 0 then
    for i = 1, #problems do
        io.write("FAIL ", problems[i], "\n")
    end

    io.write("\n", tostring(#problems), " problems\n")
    os.exit(1)
end

io.write("all wiring checks passed for ", tostring(#KINDS), " kinds\n")
