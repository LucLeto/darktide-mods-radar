-- Builds Radar's settings menu the way DMF loads it and checks it against what the native DMF
-- options need: one top-level group per tab, native colour widgets instead of channel sliders,
-- dropdown `show_widgets` that hide a marker's settings while it is off, no Alf-only fields, and
-- colours saved by older versions surviving the move to native colour settings.
local DATA_PATH = "Radar/scripts/mods/Radar/Radar_data.lua"
local COLOR_SETTINGS_PATH = "Radar/scripts/mods/Radar/Radar_color_settings.lua"

local problems = {}

local function check(condition, message)
    if not condition then
        problems[#problems + 1] = message
    end
end

local function copy(value)
    if type(value) ~= "table" then
        return value
    end

    local result = {}

    for key, entry in pairs(value) do
        result[key] = copy(entry)
    end

    return result
end

local function same_color(a, b)
    return type(a) == "table" and type(b) == "table"
        and a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4]
end

local function color_text(color)
    if type(color) ~= "table" then
        return tostring(color)
    end

    return "{" .. tostring(color[1]) .. ", " .. tostring(color[2]) .. ", " .. tostring(color[3]) .. ", "
        .. tostring(color[4]) .. "}"
end

-- A mod object that stores settings like DMF does: tables are copied on the way in and out, and
-- `set` only notifies the mod when asked to.
local function new_mod(store)
    local mod = {}

    function mod:get(setting_id)
        return copy(store[setting_id])
    end

    function mod:set(setting_id, value, notify)
        store[setting_id] = copy(value)

        if notify and self.on_setting_changed then
            self.on_setting_changed(setting_id)
        end
    end

    function mod:localize(key)
        return tostring(key)
    end

    function mod:io_dofile(path)
        return assert(loadfile(path .. ".lua"))()
    end

    return mod
end

local function load_data(store)
    local mod = new_mod(store)

    _G.get_mod = function()
        return mod
    end

    return assert(loadfile(DATA_PATH))(), mod
end

-- --------------------------------------------------------------------------------------------
-- Radar.mod declares its packages natively and no longer loads after Alf's extensions.
-- --------------------------------------------------------------------------------------------

local mod_file = assert(loadfile("Radar/Radar.mod"))()
local load_after = {}

-- `load_after` is optional; the mod loader always loads dmf first, and Radar resolves Strikemap
-- lazily. What must not come back is a dependency on Alf's extensions.
for i = 1, #(mod_file.load_after or {}) do
    load_after[mod_file.load_after[i]] = true
end

check(load_after.Alfs_DMF_Extensions == nil, "Radar.mod still loads after Alf's DMF Extensions")

local packages = mod_file.packages
local seen_packages = {}

check(type(packages) == "table" and #packages > 0, "Radar.mod declares no icon packages")

for i = 1, #(packages or {}) do
    local package_name = packages[i]

    check(type(package_name) == "string" and
        (package_name:sub(1, 9) == "packages/" or package_name:sub(1, 21) == "content/ui/materials/"),
        "Radar.mod package " .. i .. " is not a package path")
    check(seen_packages[package_name] == nil, "Radar.mod lists " .. tostring(package_name) .. " twice")
    seen_packages[package_name] = true
end

-- A few the settings menu's own dropdown icons and the improved crates' upgrade icon come from, so a
-- truncated list is noticed.
local REQUIRED_PACKAGES = {
    "packages/ui/views/inventory_view/inventory_view",
    "packages/ui/material_sets/circumstances",
    "packages/ui/views/expedition_view/expedition_view",
    "packages/content/live_events/saints/live_event_saints_ui_assets",
    "packages/ui/views/mission_board_view/mission_board_view",
    "content/ui/materials/icons/notifications/tech_dropped",
    "packages/ui/views/crafting_view/crafting_view",
}

for i = 1, #REQUIRED_PACKAGES do
    check(seen_packages[REQUIRED_PACKAGES[i]] == true, "Radar.mod no longer declares " .. REQUIRED_PACKAGES[i])
end

-- --------------------------------------------------------------------------------------------
-- A fresh profile.
-- --------------------------------------------------------------------------------------------

local fresh_store = {}
local data = load_data(fresh_store)
local ColorSettings = assert(loadfile(COLOR_SETTINGS_PATH))()

check(type(ColorSettings.setting_id) == "function" and type(ColorSettings.migrate_channel_settings) == "function",
    "the colour settings module does not name or migrate native colour settings")

if type(ColorSettings.setting_id) ~= "function" then
    ColorSettings.setting_id = function(prefix)
        return prefix .. "_color"
    end
end

check(data.required_icon_packages == nil, "the mod data still exposes required_icon_packages")
check(next(fresh_store) == nil, "building the menu for a fresh profile saved settings")

local widgets = data.options and data.options.widgets or {}
local EXPECTED_TABS = {
    { "general_group", "tab_general" },
    { "layout_group", "tab_layout" },
    { "pickups_group", "tab_pickups" },
    { "hazards_group", "tab_hazards" },
    { "objectives_group", "tab_objectives" },
    { "expeditions_group", "tab_expeditions" },
    { "enemies_group", "tab_enemies" },
    { "players_group", "tab_players" },
    { "respawn_group", "tab_respawn" },
    { "saferoute_group", "tab_saferoute" },
    { "debug_group", "tab_debug" },
}

check(#widgets == #EXPECTED_TABS, "the menu has " .. #widgets .. " top-level widgets instead of one per tab")

for i = 1, #EXPECTED_TABS do
    local widget = widgets[i] or {}

    check(widget.setting_id == EXPECTED_TABS[i][1] and widget.title == EXPECTED_TABS[i][2]
        and widget.type == "group",
        "top-level widget " .. i .. " is not the " .. EXPECTED_TABS[i][1] .. " tab")
end

-- Every widget by setting id, with the widget whose sub_widgets hold it.
local widget_by_id = {}
local parent_by_id = {}
local PARENT_TYPES = { group = true, checkbox = true, dropdown = true }
local CHANNEL_SUFFIXES = { "_opacity", "_red", "_green", "_blue" }

local function walk(list, parent)
    for i = 1, #list do
        local widget = list[i]
        local setting_id = widget.setting_id
        local label = tostring(setting_id)

        check(type(setting_id) == "string", "a widget under " .. tostring(parent and parent.setting_id) .. " has no setting id")
        check(widget_by_id[setting_id] == nil, label .. " is declared twice")
        widget_by_id[setting_id] = widget
        parent_by_id[setting_id] = parent

        for _, field in ipairs({ "tab", "tab_overrides", "get", "change", "icon_colour" }) do
            check(widget[field] == nil, label .. " still has the Alf-only field " .. field)
        end

        if widget.localize == false then
            check(type(widget.title) == "string", label .. " turns localization off without a title")
        end

        if widget.sub_widgets then
            check(PARENT_TYPES[widget.type] == true, label .. " is a " .. tostring(widget.type) .. " with sub widgets")
        end

        if widget.type == "group" then
            check(widget.sub_widgets and #widget.sub_widgets > 0, label .. " is an empty group")
        elseif widget.type == "checkbox" then
            check(type(widget.default_value) == "boolean", label .. " has no boolean default")
        elseif widget.type == "numeric" then
            local range = widget.range or {}

            check(type(widget.default_value) == "number" and widget.default_value >= range[1]
                and widget.default_value <= range[2], label .. " has a default outside its range")
            check(widget.step_size_value == nil or widget.step_size_value > 0, label .. " has a bad step size")

            for s = 1, #CHANNEL_SUFFIXES do
                local suffix = CHANNEL_SUFFIXES[s]

                check(setting_id:sub(-#suffix) ~= suffix or setting_id == "radar_move_step",
                    label .. " looks like a leftover colour channel slider")
            end
        elseif widget.type == "color" then
            local prefix = setting_id:match("^(.-)_color$")

            check(prefix ~= nil and ColorSettings.default_by_prefix[prefix] ~= nil,
                label .. " is a colour widget without a registered colour")
            check(widget.has_alpha == true, label .. " hides the alpha channel")
            check(same_color(widget.default_value, ColorSettings.default_color(prefix)),
                label .. " defaults to " .. color_text(widget.default_value) .. " instead of the registered colour")
            check(widget.localize == false and type(widget.tooltip) == "string", label .. " has no localized tooltip")
        elseif widget.type == "dropdown" then
            local options = widget.options or {}
            local values = {}
            local has_default = false
            local sub_count = widget.sub_widgets and #widget.sub_widgets or 0

            check(#options >= 2, label .. " has fewer than two options")

            for o = 1, #options do
                local option = options[o]

                check(values[option.value] == nil, label .. " repeats option " .. tostring(option.value))
                values[option.value] = true
                has_default = has_default or option.value == widget.default_value

                if option.icon then
                    local style = option.icon_style

                    check(type(style) == "table" and style.color ~= nil and style.default_color ~= nil
                        and style.hover_color ~= nil and style.selected_color ~= nil,
                        label .. " option " .. tostring(option.value) .. " has an icon without a tint style")
                end

                if sub_count == 0 then
                    check(option.show_widgets == nil, label .. " lists show_widgets without sub widgets")
                elseif option.value == "off" then
                    check(option.show_widgets == nil, label .. " shows sub widgets while off")
                else
                    local show_widgets = option.show_widgets

                    check(type(show_widgets) == "table", label .. " option " .. tostring(option.value)
                        .. " hides every sub widget")

                    for s = 1, #(show_widgets or {}) do
                        local index = show_widgets[s]

                        check(type(index) == "number" and index >= 1 and index <= sub_count,
                            label .. " option " .. tostring(option.value) .. " shows a missing sub widget")
                    end
                end
            end

            check(has_default, label .. " defaults to a value it does not offer")
        end

        if widget.sub_widgets then
            walk(widget.sub_widgets, widget)
        end
    end
end

walk(widgets, nil)

local function option_of(setting_id, value)
    local widget = widget_by_id[setting_id]

    for i = 1, #(widget and widget.options or {}) do
        if widget.options[i].value == value then
            return widget.options[i]
        end
    end
end

local function shows(setting_id, value, child_id)
    local widget = widget_by_id[setting_id]
    local option = option_of(setting_id, value)

    for i = 1, #(option and option.show_widgets or {}) do
        local child = widget.sub_widgets[option.show_widgets[i]]

        if child and child.setting_id == child_id then
            return true
        end
    end

    return false
end

local function parent_id(setting_id)
    local parent = parent_by_id[setting_id]

    return parent and parent.setting_id or nil
end

-- Every registered colour appears once, owned by its marker unless it serves other markers too.
for anchor, descriptors in pairs(ColorSettings.anchored_color_settings) do
    local anchor_widget = widget_by_id[anchor]

    check(anchor_widget ~= nil, "colours are anchored to the missing widget " .. anchor)

    for i = 1, #descriptors do
        local descriptor = descriptors[i]
        local color_id = ColorSettings.setting_id(descriptor.prefix)
        local owner = parent_id(color_id)

        check(widget_by_id[color_id] ~= nil, color_id .. " has no colour widget")

        if anchor_widget and anchor_widget.type == "group" then
            check(owner == anchor, color_id .. " is not inside the group " .. anchor)
        elseif anchor_widget and (anchor_widget.type == "checkbox" or anchor_widget.type == "dropdown")
            and not descriptor.shared then
            check(owner == anchor, color_id .. " is not hidden with its marker " .. anchor)
        else
            check(owner == parent_id(anchor), color_id .. " is not placed next to " .. anchor)
        end
    end
end

-- Marker colours disappear with their marker; artwork is never tinted, so only its highlight shows.
check(parent_id("pickup_ammo_small_marker_color") == "show_ammo_small", "the ammo tin colour is not under its marker")
check(shows("show_ammo_small", "icon", "pickup_ammo_small_marker_color")
    and shows("show_ammo_small", "icon", "pickup_ammo_small_highlight_color"),
    "the ammo tin colours are hidden while its marker is on")
check(shows("show_crates", "icon", "crate_unknown_icon_marker_color")
    and shows("show_crates", "icon", "crate_unknown_highlight_color"),
    "the crate colours are hidden in icon mode")
check(not shows("show_crates", "artwork", "crate_unknown_icon_marker_color")
    and shows("show_crates", "artwork", "crate_unknown_highlight_color"),
    "artwork mode shows the icon tint, or hides the highlight colour")
check(shows("show_enemy_chaos_armored_hound", "marked_icon", "enemy_armored_hound_marker_color")
    and shows("show_enemy_chaos_armored_hound", "icon_only", "enemy_armored_hound_marker_color"),
    "the armoured hound colour is hidden while the hound is shown")
check(shows("show_enemy_chaos_poxwalker_spewer", "marked_icon", "enemy_poxwalker_spewer_marker_color")
    and shows("show_enemy_chaos_poxwalker_spewer", "icon_only", "enemy_poxwalker_spewer_marker_color"),
    "the Poxwalker Spewer colour is hidden while the Spewer is shown")
check(shows("show_rodin_karnak", "icon", "enemy_rodin_karnak_skull_color")
    and not shows("show_rodin_karnak", "off", "enemy_rodin_karnak_skull_color"),
    "Rodin Karnak's skull colour is not shown only while he is")

-- The Poxwalker Spewer follows the Poxburster among the Specialists, shown as an icon by default,
-- in a colour of its own that starts as the Tox colour.
do
    local specialists = (widget_by_id.enemy_specials_group or {}).sub_widgets or {}
    local follows_poxburster = false

    for i = 2, #specialists do
        if specialists[i].setting_id == "show_enemy_chaos_poxwalker_spewer" then
            follows_poxburster = specialists[i - 1].setting_id == "show_enemy_chaos_poxwalker_bomber"
        end
    end

    check(parent_id("show_enemy_chaos_poxwalker_spewer") == "enemy_specials_group" and follows_poxburster
        and (widget_by_id.show_enemy_chaos_poxwalker_spewer or {}).default_value == "icon_only",
        "the Poxwalker Spewer is not a Specialist after the Poxburster that is shown as an icon by default")
    check(same_color((widget_by_id.enemy_poxwalker_spewer_marker_color or {}).default_value,
        ColorSettings.default_color("enemy_tox_marker")),
        "the Poxwalker Spewer colour does not start as the Tox colour")
end

-- Rodin Karnak follows the Karnak Twins among the Bosses as an Icon / Off dropdown shown by default,
-- his emblem in the boss colour the other bosses share, which he does not own. He owns one colour,
-- his skull's, which starts as the Scab colour's white.
do
    local bosses = (widget_by_id.enemy_bosses_group or {}).sub_widgets or {}
    local follows_twins = false

    for i = 2, #bosses do
        if bosses[i].setting_id == "show_rodin_karnak" then
            follows_twins = bosses[i - 1].setting_id == "show_karnak_twins"
        end
    end

    local karnak = widget_by_id.show_rodin_karnak or {}
    local karnak_icon = option_of("show_rodin_karnak", "icon") or {}

    check(parent_id("show_rodin_karnak") == "enemy_bosses_group" and follows_twins
        and karnak.type == "dropdown" and karnak.default_value == "icon" and #(karnak.options or {}) == 2
        and option_of("show_rodin_karnak", "off") ~= nil and karnak.tooltip == "show_rodin_karnak_tooltip",
        "Rodin Karnak is not an Icon / Off Boss dropdown after the Karnak Twins that is shown by default")

    local skull_color = widget_by_id.enemy_rodin_karnak_skull_color or {}

    check(#(karnak.sub_widgets or {}) == 1 and parent_id("enemy_rodin_karnak_skull_color") == "show_rodin_karnak"
        and skull_color.type == "color"
        and skull_color.title == "enemy_rodin_karnak_skull_color"
        and skull_color.tooltip == "enemy_rodin_karnak_skull_color_slider_tooltip"
        and same_color(skull_color.default_value, ColorSettings.default_color("enemy_scab_marker"))
        and same_color(ColorSettings.default_color("enemy_rodin_karnak_skull"), { 255, 255, 255, 255 }),
        "Rodin Karnak does not own exactly his skull colour, titled as his, starting as the Scab colour's white")
    check(parent_id("enemy_boss_marker_color") ~= "show_rodin_karnak"
        and ColorSettings.marker_prefix_by_kind.enemy_rodin_karnak == "enemy_boss_marker"
        and (ColorSettings.marker_fill_prefix_by_kind or {}).enemy_rodin_karnak == "enemy_rodin_karnak_skull",
        "Rodin Karnak's emblem left the boss colour, or his skull has no colour of its own")
    check(karnak_icon.icon == "content/ui/materials/icons/circumstances/six_one_01"
        and karnak_icon.icon_style ~= nil
        and karnak_icon.icon_style == (option_of("show_karnak_twins", "icon") or {}).icon_style
        and same_color(karnak_icon.icon_style.color, ColorSettings.default_color("enemy_boss_marker")),
        "Rodin Karnak's option does not show his emblem in the boss colour the other bosses share")
end

-- The shrines of Defend the Faithful follow the Stolen Rations among the Event items as an Icon / Off
-- dropdown shown by default. The option shows the game's horde mission icon in the shrine colour, and
-- the shrine's marker and highlight colours hide with it.
do
    local events = (widget_by_id.event_group or {}).sub_widgets or {}
    local follows_rations = false

    for i = 2, #events do
        if events[i].setting_id == "show_saints_grudge_shrine" then
            follows_rations = events[i - 1].setting_id == "show_stolen_rations"
        end
    end

    local shrine = widget_by_id.show_saints_grudge_shrine or {}
    local shrine_icon = option_of("show_saints_grudge_shrine", "icon") or {}

    check(parent_id("show_saints_grudge_shrine") == "event_group" and follows_rations
        and shrine.type == "dropdown" and shrine.default_value == "icon" and #(shrine.options or {}) == 2
        and option_of("show_saints_grudge_shrine", "off") ~= nil
        and shrine.tooltip == "show_saints_grudge_shrine_tooltip",
        "the Defend the Faithful shrines are not an Icon / Off Event dropdown after the Stolen Rations that is "
            .. "shown by default")
    check(shrine_icon.icon == "content/ui/materials/icons/mission_types/mission_type_horde"
        and shrine_icon.icon_style ~= nil
        and same_color(shrine_icon.icon_style.color, ColorSettings.default_color("saints_grudge_shrine_marker")),
        "the shrine option does not show the horde mission icon in the shrine colour")
    check(shows("show_saints_grudge_shrine", "icon", "saints_grudge_shrine_marker_color")
        and shows("show_saints_grudge_shrine", "icon", "saints_grudge_shrine_highlight_color")
        and not shows("show_saints_grudge_shrine", "off", "saints_grudge_shrine_marker_color"),
        "the shrine colours are not shown only while the shrines are")

    -- The area a shrine grants Zeal Of The Faithful in is a checkbox under the shrines, on by default
    -- and shown while they are, with its translucent gold under it.
    local area = widget_by_id.show_saints_grudge_shrine_area or {}
    local area_color = widget_by_id.radar_saints_grudge_shrine_area_color or {}
    local area_default = area_color.default_value or {}

    check(parent_id("show_saints_grudge_shrine_area") == "show_saints_grudge_shrine"
        and area.type == "checkbox" and area.default_value == true
        and area.tooltip == "show_saints_grudge_shrine_area_tooltip"
        and shows("show_saints_grudge_shrine", "icon", "show_saints_grudge_shrine_area")
        and not shows("show_saints_grudge_shrine", "off", "show_saints_grudge_shrine_area"),
        "the shrine area is not a checkbox under the shrines that is on by default and shown while they are")
    check(parent_id("radar_saints_grudge_shrine_area_color") == "show_saints_grudge_shrine_area"
        and area_color.type == "color"
        and (area_default[1] or 255) < 255 and area_default[2] == 192 and area_default[3] == 160
        and area_default[4] == 0,
        "the shrine area colour is not a translucent shrine gold under its checkbox")
end
check(parent_id("enemy_horde_marker_color") == "show_enemy_horde", "the horde colour is not under the horde marker")
check(shows("show_mission_objective_hacking", "icon_distance", "mission_objective_hacking_marker_color"),
    "the hacking terminal colour is hidden in icon and distance mode")
check(shows("show_expedition_objective_arrival", "icon_only", "expedition_objective_arrival_marker_color"),
    "the Expedition arrival colour is hidden while its marker is on")
check(shows("map_geometry_source", "live", "radar_navmesh_color")
    and option_of("map_geometry_source", "off").show_widgets == nil,
    "the map geometry colours do not follow the geometry source")

-- Colours serving several toggles, and category-wide settings, stay where every marker sees them.
check(parent_id("pickup_martyr_skull_marker_color") == "martyr_s_skull_group",
    "the Martyr's Skull colour hides with the skull although the riddle interactables use it")
check(parent_id("mission_objective_minigame_waiting_marker_color") == "mission_objective_group",
    "the puzzle state colours hide with the hacking terminal")
check(parent_id("enemy_boss_marker_color") == "enemy_bosses_group", "the boss colours hide with one boss toggle")
check(parent_id("enemy_scab_marker_color") == "enemy_global_settings_group", "the shared enemy colours moved")
check(parent_id("common_pickups_icon_scale") == "common_pickups_group", "an icon scale hides with a marker")
check(parent_id("nearby_highlight_common_pickups") == "common_pickups_group",
    "the nearby highlight toggle hides with a marker")
check(parent_id("nearby_highlight_distance_text_common_pickups") == "common_pickups_group",
    "the radar distance text works without highlights but is nested under them")

-- Every group's highlight toggle chooses between highlight markers and outlines, outlines by default.
for _, setting_id in ipairs({
    "nearby_highlight_common_pickups",
    "nearby_highlight_materials",
    "nearby_highlight_environment",
    "nearby_highlight_deployables",
    "nearby_highlight_mission_objective",
    "nearby_highlight_primary_objective",
    "nearby_highlight_secondary_objective",
    "nearby_highlight_martyr_s_skull",
    "nearby_highlight_event",
    "nearby_highlight_expeditions_specific",
}) do
    local widget = widget_by_id[setting_id] or {}

    check(widget.type == "dropdown" and widget.default_value == "outline" and #(widget.options or {}) == 3
        and option_of(setting_id, "highlight") ~= nil and option_of(setting_id, "outline") ~= nil
        and option_of(setting_id, "off") ~= nil,
        setting_id .. " is not a highlight markers / outlines / off dropdown that outlines by default")
end

check(parent_id("nearby_highlight_visible_only") == "nearby_highlight_group"
    and (widget_by_id.nearby_highlight_visible_only or {}).default_value == false,
    "the visible targets only option is not a nearby highlight setting that is off by default")
check(parent_id("mission_objective_background_marker_color") == "mission_objective_group",
    "the objective frame colours hide with one objective marker")

-- Settings that only affect one marker disappear with it.
check(parent_id("show_medicae_station_charges") == "show_medicae_station"
    and shows("show_medicae_station", "icon", "show_medicae_station_charges"),
    "the Medicae charges setting does not follow the Medicae marker")
check(parent_id("show_ammo_crate_deployable_charges") == "show_ammo_crate_deployable",
    "the ammo crate charges setting does not follow the ammo crate marker")
check(parent_id("show_stimm_supply_deployable") == "deployables_group"
    and widget_by_id.show_stimm_supply_deployable.default_value == "icon",
    "the Stimm Supply is not a deployed item shown by default")
check(parent_id("pickup_ammo_cache_deployable_highlight_color") == "show_ammo_crate_deployable"
    and parent_id("medical_crate_deployable_highlight_color") == "show_medical_crate_deployable"
    and shows("show_stimm_supply_deployable", "icon", "broker_stimm_field_crate_deployable_highlight_color"),
    "the deployed items have no highlight colour under their marker")
check(parent_id("broker_stimm_field_crate_deployable_marker_color") == "show_stimm_supply_deployable"
    and parent_id("medical_crate_deployable_marker_color") == "show_medical_crate_deployable",
    "the Stimm Supply and the Medical Crate do not have a colour each")

-- How an improved Ammo Crate or Medical Crate is marked closes the deployed items, after the Stimm
-- Supply: one dropdown that shows the upgrade icon and the improved colour by default, with the two
-- improved colours, on which crates, and whether deployed Medical Crates are estimated under it. The
-- colours show only in its colour modes; they are colour kinds alone, without a highlight colour, so
-- a nearby highlight keeps the colour of its item.
do
    local function joined(list, field)
        local values = {}

        for i = 1, #(list or {}) do
            values[i] = tostring(list[i][field])
        end

        return table.concat(values, ",")
    end

    local function shown_widgets(value)
        local show_widgets = (option_of("improved_deployables_look", value) or {}).show_widgets

        return show_widgets and table.concat(show_widgets, ",") or "nil"
    end

    local deployables = (widget_by_id.deployables_group or {}).sub_widgets or {}
    local look = widget_by_id.improved_deployables_look or {}
    local show_on = widget_by_id.improved_deployables_show_on or {}
    local estimate = widget_by_id.improved_deployables_estimate or {}
    local LOOK_COLORS = {
        { "improved_ammo_crate_marker_color", { 255, 255, 240, 150 }, "improved_ammo_crate_color_title" },
        { "improved_medical_crate_marker_color", { 255, 160, 255, 140 }, "improved_medical_crate_color_title" },
    }

    check(widget_by_id.improved_deployables_group == nil, "the improved deployables are still a group of their own")
    check(parent_id("improved_deployables_look") == "deployables_group"
        and deployables[#deployables] == widget_by_id.improved_deployables_look
        and (deployables[#deployables - 1] or {}).setting_id == "show_stimm_supply_deployable",
        "the improved crates are not the last deployed item setting, after the Stimm Supply")
    check(look.type == "dropdown" and look.default_value == "icon_and_color",
        "the improved crates are not a dropdown that shows the upgrade icon and the improved colour by default")
    check(joined(look.sub_widgets, "setting_id") == LOOK_COLORS[1][1] .. "," .. LOOK_COLORS[2][1]
        .. ",improved_deployables_show_on,improved_deployables_estimate"
        and joined(look.sub_widgets, "type") == "color,color,dropdown,checkbox",
        "the improved crates do not hold their two colours, the Show on dropdown and the estimate checkbox")
    check(show_on.default_value == "all" and estimate.default_value == true,
        "the improved crates are not marked on every crate, with estimates, by default")
    check(look.tooltip == "improved_deployables_look_tooltip" and show_on.tooltip == "improved_deployables_show_on_tooltip"
        and estimate.tooltip == "improved_deployables_estimate_tooltip",
        "an improved deployables setting has no tooltip of its own")
    check(show_on.sub_widgets == nil and estimate.sub_widgets == nil,
        "the Show on dropdown or the estimate checkbox holds settings of its own")
    check(joined(look.options, "value") == "off,icon,color,icon_and_color"
        and joined(look.options, "text") == "radar_outline_off,improved_deployables_look_icon,"
            .. "improved_deployables_look_color,improved_deployables_look_icon_and_color",
        "the improved crates do not offer Off, Upgrade icon, Marker color and both")
    check(joined(show_on.options, "value") == "all,collectible,deployed"
        and joined(show_on.options, "text") == "improved_deployables_show_on_all,"
            .. "improved_deployables_show_on_collectible,improved_deployables_show_on_deployed",
        "Show on does not offer every crate, collectible crates and deployed crates")
    check(joined(look.options, "icon") == "nil,nil,nil,nil" and joined(show_on.options, "icon") == "nil,nil,nil",
        "an improved deployables option carries an icon")

    for _, expected in ipairs(LOOK_COLORS) do
        local color_id = expected[1]
        local color = widget_by_id[color_id] or {}

        check(color.type == "color" and same_color(color.default_value, expected[2]) and color.localize == false
            and color.title == expected[3] and color.tooltip == "improved_deployable_color_slider_tooltip",
            color_id .. " is not a colour of " .. color_text(expected[2]) .. " with its own title and tooltip")
        check(not shows("improved_deployables_look", "icon", color_id)
            and shows("improved_deployables_look", "color", color_id)
            and shows("improved_deployables_look", "icon_and_color", color_id),
            color_id .. " is not shown in the improved crates' colour modes alone")
    end

    check(shown_widgets("off") == "nil" and shown_widgets("icon") == "3,4" and shown_widgets("color") == "1,2,3,4"
        and shown_widgets("icon_and_color") == "1,2,3,4",
        "the improved crates do not hide everything while off, and the colours alone with the upgrade icon only")
    check(ColorSettings.marker_highlight_prefix_by_kind.improved_ammo_crate == nil
        and ColorSettings.marker_highlight_prefix_by_kind.improved_medical_crate == nil
        and widget_by_id.improved_ammo_crate_highlight_color == nil
        and widget_by_id.improved_medical_crate_highlight_color == nil,
        "an improved crate has a highlight colour of its own")
end

for _, kind in ipairs({ "saferoute_safe", "saferoute_wrong" }) do
    local setting_id = "show_" .. kind

    check(parent_id(setting_id) == "saferoute_group" and widget_by_id[setting_id]
        and widget_by_id[setting_id].default_value == "icon_only",
        setting_id .. " is not on the SafeRoute tab with an icon only default")
    check(parent_id(kind .. "_marker_color") == setting_id, kind .. " has no colour of its own under its marker")

    -- Icon, frame and backplate, in the order they are drawn on top of each other.
    local sub_widgets = widget_by_id[setting_id] and widget_by_id[setting_id].sub_widgets or {}

    check(sub_widgets[1] and sub_widgets[1].setting_id == kind .. "_marker_color"
        and sub_widgets[2] and sub_widgets[2].setting_id == kind .. "_frame_color"
        and sub_widgets[3] and sub_widgets[3].setting_id == kind .. "_plate_color",
        setting_id .. " does not list its icon, frame and backplate colours in that order")
    check(same_color(widget_by_id[kind .. "_plate_color"] and widget_by_id[kind .. "_plate_color"].default_value,
        ColorSettings.default_color("mission_objective_background_marker")),
        kind .. " backplate does not default to the objective backplate colour")
    check(same_color(widget_by_id[kind .. "_frame_color"] and widget_by_id[kind .. "_frame_color"].default_value,
        ColorSettings.default_color(kind .. "_marker")),
        kind .. " frame does not default to its marker colour")
end

check(parent_id("saferoute_icon_scale") == "saferoute_group", "the SafeRoute markers have no icon size slider")

-- The Hazards tab follows the Items tab and holds what warns of a hazard: the
-- Pox Gas indicator with a colour per state and its place around the radar, the Pox Gas zones,
-- one checkbox per hazard patch family in the order fire, gas, slime, the electrified floors, and
-- one per hazard zone in the order Karnak Twins' mines, Voltaic Storm, Dust Vortex, Rodin Karnak's
-- rings. Each is on by default and owns its colours, and each kept the setting id it had before the
-- tab existed. A barrel's blast zone belongs to its marker in the Items tab's Environment.
do
    local HAZARD_SETTINGS = {
        {
            "show_pox_gas_indicator",
            "pox_gas_indicator_safe_color",
            "pox_gas_indicator_potential_color",
            "pox_gas_indicator_imminent_color",
            "pox_gas_indicator_active_color",
            "pox_gas_indicator_angle",
        },
        { "show_pox_gas_floor", "radar_navmesh_pox_gas_color" },
        { "show_hazard_fire_patches", "radar_hazard_fire_color", "radar_hazard_tox_fire_color" },
        { "show_hazard_gas_patches", "radar_hazard_gas_color" },
        { "show_hazard_slime_patches", "radar_hazard_slime_color" },
        { "show_hazard_electric_floors", "radar_hazard_electric_floor_color" },
        { "show_hazard_twin_mines", "radar_hazard_twin_mine_color" },
        { "show_hazard_voltaic_storm", "radar_hazard_voltaic_storm_color" },
        { "show_hazard_dust_vortex", "radar_hazard_dust_vortex_color" },
        { "show_hazard_spillway_rings", "radar_hazard_spillway_rings_color" },
    }
    local hazards_group = widget_by_id.hazards_group or {}
    local hazard_widgets = hazards_group.sub_widgets or {}

    check(hazards_group.type == "group" and hazards_group.title == "tab_hazards" and parent_id("hazards_group") == nil,
        "the hazards are not a tab of their own")
    check(#hazard_widgets == #HAZARD_SETTINGS,
        "the Hazards tab holds " .. #hazard_widgets .. " settings instead of " .. #HAZARD_SETTINGS)

    -- Each barrel marker owns its marker and highlight colours and then its blast zone, a dropdown
    -- with Off that is drawn while the barrel's fuse runs by default; DMF hides all of them while the
    -- marker is off. An outline takes its marker's colour, so the blast zone has no colour of its own.
    for _, barrel in ipairs({
        {
            "show_explosive_barrels",
            "hazard_explosive_barrel_marker_color,hazard_explosive_barrel_highlight_color",
            "explosive_barrel_blast_zone",
        },
        { "show_fire_barrels", "hazard_fire_barrel_marker_color,hazard_fire_barrel_highlight_color", "fire_barrel_blast_zone" },
    }) do
        local marker_id, color_ids, blast_id = barrel[1], barrel[2], barrel[3]
        local marker = widget_by_id[marker_id] or {}
        local blast = widget_by_id[blast_id] or {}
        local owned_ids, values, texts = {}, {}, {}

        for i = 1, #(marker.sub_widgets or {}) do
            owned_ids[i] = marker.sub_widgets[i].setting_id
        end

        for i = 1, #(blast.options or {}) do
            values[i] = blast.options[i].value
            texts[i] = blast.options[i].text
        end

        check(parent_id(marker_id) == "environment_group" and marker.type == "dropdown",
            marker_id .. " is no Environment dropdown")
        check(table.concat(owned_ids, ",") == color_ids .. "," .. blast_id,
            marker_id .. " owns " .. table.concat(owned_ids, ","))
        check(blast.type == "dropdown" and blast.default_value == "triggered" and blast.tooltip == blast_id .. "_tooltip"
            and blast.sub_widgets == nil,
            blast_id .. " is not a dropdown drawn while triggered by default, without a colour of its own")
        check(table.concat(values, ",") == "off,triggered,always"
            and table.concat(texts, ",") == "radar_outline_off,barrel_blast_zone_triggered,barrel_blast_zone_always",
            blast_id .. " does not offer Off, While triggered and Always")
        check(shows(marker_id, "icon_only", blast_id) and shows(marker_id, "icon_distance", blast_id)
            and option_of(marker_id, "off").show_widgets == nil,
            blast_id .. " is not shown with its marker and hidden while the marker is off")
    end

    check(widget_by_id.hazard_barrel_blast_outline == nil, "the barrel blast outline is still a Hazards setting")

    for index, expected in ipairs(HAZARD_SETTINGS) do
        local setting_id = expected[1]
        local widget = hazard_widgets[index] or {}
        local owned_ids = {}

        for i = 1, #(widget.sub_widgets or {}) do
            owned_ids[i] = widget.sub_widgets[i].setting_id
        end

        check(widget.setting_id == setting_id and widget.type == "checkbox" and widget.default_value == true
            and widget.tooltip == setting_id .. "_tooltip",
            setting_id .. " is not checkbox " .. index .. " of the Hazards tab, on by default")
        check(table.concat(owned_ids, ",") == table.concat(expected, ",", 2),
            setting_id .. " owns " .. table.concat(owned_ids, ","))
    end

    -- The indicator's colours are opaque and explained by a tooltip of their own; what is drawn
    -- on the radar floor is translucent, and the zones are a green.
    for _, state in ipairs({ "safe", "potential", "imminent", "active" }) do
        local color = widget_by_id["pox_gas_indicator_" .. state .. "_color"] or {}

        check((color.default_value or {})[1] == 255 and color.tooltip == "pox_gas_indicator_color_slider_tooltip",
            "the indicator's " .. state .. " colour is not opaque by default, or lacks the tooltip that names the states")
    end

    for _, color_id in ipairs({
        "radar_navmesh_pox_gas_color",
        "radar_hazard_fire_color",
        "radar_hazard_tox_fire_color",
        "radar_hazard_gas_color",
        "radar_hazard_slime_color",
        "radar_hazard_electric_floor_color",
    }) do
        local color_default = (widget_by_id[color_id] or {}).default_value or {}

        check((color_default[1] or 0) > 0 and (color_default[1] or 255) < 255,
            color_id .. " does not default to a translucent colour")
    end

    local zone_default = (widget_by_id.radar_navmesh_pox_gas_color or {}).default_value or {}

    check((zone_default[3] or 0) > (zone_default[2] or 0) and (zone_default[3] or 0) > (zone_default[4] or 0),
        "the Pox Gas zones do not default to a green")

    -- A hazard zone's colour is explained by a tooltip of its own, since its fill takes half of the
    -- opacity; the mines are a red, the storm a blue, the vortex a sand colour and Rodin Karnak's
    -- rings a magenta, all translucent.
    local mine = (widget_by_id.radar_hazard_twin_mine_color or {}).default_value or {}
    local storm = (widget_by_id.radar_hazard_voltaic_storm_color or {}).default_value or {}
    local vortex = (widget_by_id.radar_hazard_dust_vortex_color or {}).default_value or {}
    local rings = (widget_by_id.radar_hazard_spillway_rings_color or {}).default_value or {}

    for _, color_id in ipairs({
        "radar_hazard_twin_mine_color",
        "radar_hazard_voltaic_storm_color",
        "radar_hazard_dust_vortex_color",
        "radar_hazard_spillway_rings_color",
    }) do
        local color = widget_by_id[color_id] or {}
        local color_default = color.default_value or {}

        check(color.tooltip == "hazard_zone_color_slider_tooltip"
            and (color_default[1] or 0) > 0 and (color_default[1] or 255) < 255,
            color_id .. " is not a translucent colour with the hazard zone tooltip")
    end

    check((mine[2] or 0) > (mine[3] or 0) and (mine[2] or 0) > (mine[4] or 0), "the mines do not default to a red")
    check((storm[4] or 0) > (storm[2] or 0) and (storm[4] or 0) > (storm[3] or 0),
        "the Voltaic Storm does not default to a blue")
    check((vortex[2] or 0) > (vortex[4] or 0) and (vortex[3] or 0) > (vortex[4] or 0),
        "the Dust Vortex does not default to a sand colour")
    check((rings[2] or 0) > (rings[3] or 0) * 2 and (rings[4] or 0) > (rings[3] or 0) * 2,
        "Rodin Karnak's rings do not default to a magenta")

    -- The indicator's place: whole degrees clockwise from the top, every angle but the full turn.
    local angle = widget_by_id.pox_gas_indicator_angle or {}
    local angle_range = angle.range or {}

    check(angle.type == "numeric" and angle_range[1] == 0 and angle_range[2] == 359 and angle.default_value == 135
        and angle.decimals_number == 0 and angle.step_size_value == 1
        and angle.tooltip == "pox_gas_indicator_angle_tooltip",
        "the indicator's place is not a slider of 0 to 359 whole degrees that starts at 135")

    -- Nothing of a hazard is left in Map Geometry, whose floor band colours stayed with their
    -- source; the barrels stayed Environment markers, and the Nurgle coral markers are gone.
    for _, sibling in ipairs((widget_by_id.radar_map_geometry_group or {}).sub_widgets or {}) do
        local setting_id = tostring(sibling.setting_id)

        check(setting_id:find("pox_gas", 1, true) == nil and setting_id:find("hazard", 1, true) == nil,
            setting_id .. " is a hazard setting left in Map Geometry")
    end

    for setting_id in pairs(widget_by_id) do
        check(setting_id:find("coral", 1, true) == nil, setting_id .. " is a setting of the removed Nurgle coral markers")
    end

    check(parent_id("radar_navmesh_color") == "map_geometry_source"
        and shows("map_geometry_source", "auto", "radar_navmesh_above_color"),
        "the floor band colours moved with the Pox Gas zones")
    check(parent_id("show_explosive_barrels") == "environment_group"
        and parent_id("show_fire_barrels") == "environment_group",
        "the barrels are no Environment markers any more")

    -- A profile that saved these settings while they sat in Map Geometry keeps every choice.
    local saved_store = {
        show_pox_gas_floor = false,
        show_hazard_fire_patches = false,
        show_hazard_gas_patches = true,
        radar_navmesh_pox_gas_color = { 60, 1, 2, 3 },
        radar_hazard_slime_color = { 70, 4, 5, 6 },
    }
    local saved_before = copy(saved_store)

    load_data(saved_store)

    for key, value in pairs(saved_before) do
        local unchanged = type(value) == "table" and same_color(value, saved_store[key]) or saved_store[key] == value

        check(unchanged, "moving the hazard settings into their group changed the saved " .. key)
    end

    for key in pairs(saved_store) do
        check(saved_before[key] ~= nil, "moving the hazard settings into their group saved " .. key)
    end
end
check(shows("show_players", "dot_only", "show_player_state_icons")
    and shows("show_players", "marked_icon", "player_marker_range_mode")
    and option_of("show_players", "off").show_widgets == nil,
    "the teammate settings do not follow the teammate marker")
check(parent_id("show_player_coherency_annotation") == "show_players"
    and (widget_by_id.show_player_coherency_annotation or {}).type == "checkbox"
    and (widget_by_id.show_player_coherency_annotation or {}).default_value == true
    and (widget_by_id.show_player_coherency_annotation or {}).tooltip == "show_player_coherency_annotation_tooltip",
    "the coherency annotation is not a teammate checkbox that is on by default")
check(parent_id("player_teammate_backplate_color") == "show_player_coherency_annotation"
    and parent_id("player_teammate_frame_color") == "show_player_coherency_annotation"
    and parent_id("player_coherency_gained_flash_color") == "show_player_coherency_annotation"
    and parent_id("player_coherency_lost_flash_color") == "show_player_coherency_annotation",
    "the coherency colours do not follow the coherency annotation")

-- Black is the one colour the game gives no player; gaining coherency flashes green, losing it red.
local teammate_backplate_default = (widget_by_id.player_teammate_backplate_color or {}).default_value or {}
local gained_flash_default = (widget_by_id.player_coherency_gained_flash_color or {}).default_value or {}
local lost_flash_default = (widget_by_id.player_coherency_lost_flash_color or {}).default_value or {}

check(teammate_backplate_default[2] == 0 and teammate_backplate_default[3] == 0 and teammate_backplate_default[4] == 0,
    "the teammate backplate does not default to black")

-- Out of coherency the teammate frame looks like the objective frame.
check(same_color((widget_by_id.player_teammate_frame_color or {}).default_value,
    (widget_by_id.mission_objective_frame_marker_color or {}).default_value),
    "the teammate frame does not default to the objective frame colour")
check((gained_flash_default[3] or 0) > (gained_flash_default[2] or 0)
    and (gained_flash_default[3] or 0) > (gained_flash_default[4] or 0),
    "the gained coherency flash does not default to green")
check((lost_flash_default[2] or 0) > (lost_flash_default[3] or 0)
    and (lost_flash_default[2] or 0) > (lost_flash_default[4] or 0),
    "the lost coherency flash does not default to red")

for _, style in ipairs({ "icon_only", "marked_icon", "dot_only", "marked_dot" }) do
    check(shows("show_players", style, "show_player_coherency_annotation"),
        "the coherency annotation setting is hidden for " .. style .. " teammates")
end

check(parent_id("show_cyber_mastiff_coherency") == "show_cyber_mastiff"
    and (widget_by_id.show_cyber_mastiff_coherency or {}).type == "checkbox"
    and (widget_by_id.show_cyber_mastiff_coherency or {}).default_value == true
    and (widget_by_id.show_cyber_mastiff_coherency or {}).tooltip == "show_cyber_mastiff_coherency_tooltip",
    "mastiff coherency is not a Cyber Mastiff checkbox that is on by default")

-- Companions have a marker range of their own, right after their fade toggle, with the options and
-- default of the teammate one.
local companion_range = widget_by_id.companion_marker_range_mode or {}
local teammate_range = widget_by_id.player_marker_range_mode or {}
local companion_siblings = (parent_by_id.companion_marker_range_mode or {}).sub_widgets or {}
local companion_range_follows_fade = false

for i = 2, #companion_siblings do
    if companion_siblings[i].setting_id == "companion_marker_range_mode" then
        companion_range_follows_fade = companion_siblings[i - 1].setting_id == "elevation_fade_player_companions"
    end
end

check(parent_id("companion_marker_range_mode") == "player_companions_group" and companion_range_follows_fade,
    "the companion marker range does not follow the companions' fade toggle")
check(companion_range.type == "dropdown" and companion_range.type == teammate_range.type
    and companion_range.default_value == "normal"
    and companion_range.default_value == teammate_range.default_value
    and companion_range.tooltip == "companion_marker_range_mode_tooltip",
    "the companion marker range is not a dropdown that defaults to Normal like the teammate one")

local companion_range_options = companion_range.options or {}
local teammate_range_options = teammate_range.options or {}
local same_range_options = #companion_range_options == 2 and #companion_range_options == #teammate_range_options

for i = 1, #companion_range_options do
    local value = companion_range_options[i].value

    same_range_options = same_range_options
        and value == (teammate_range_options[i] or {}).value
        and companion_range_options[i].text == "companion_marker_range_mode_" .. tostring(value)
end

check(same_range_options, "the companion marker range does not offer the teammate range options")

-- Every enemy category but Misc, whose Ritualists never target a player, has a threat awareness
-- checkbox of its own, off by default, right after its fade toggle; the four colours they all share
-- sit together in a group of their own.
local THREAT_TOGGLES = {
    { "show_enemy_boss_threat", "enemy_bosses_group", "elevation_fade_enemy_boss" },
    { "show_enemy_horde_threat", "enemy_horde_group", "elevation_fade_enemy_horde" },
    { "show_enemy_common_threat", "enemy_common_shooters_group", "elevation_fade_enemy_common" },
    { "show_enemy_shooter_threat", "enemy_common_shooters_group", "elevation_fade_enemy_shooter" },
    { "show_enemy_elite_threat", "enemy_elites_group", "elevation_fade_enemy_elite" },
    { "show_enemy_special_threat", "enemy_specials_group", "elevation_fade_enemy_special" },
}
local THREAT_COLORS = {
    "enemy_threat_neutral_frame_color",
    "enemy_threat_targeting_frame_color",
    "enemy_threat_backplate_color",
    "enemy_threat_acquisition_flash_color",
}
local threat_toggle_count = 0
local threat_color_count = 0

for setting_id, widget in pairs(widget_by_id) do
    if widget.type == "checkbox" and setting_id:find("threat", 1, true) then
        threat_toggle_count = threat_toggle_count + 1
    elseif widget.type == "color" and setting_id:find("threat", 1, true) then
        threat_color_count = threat_color_count + 1
    end
end

check(threat_toggle_count == #THREAT_TOGGLES,
    threat_toggle_count .. " threat awareness checkboxes instead of " .. #THREAT_TOGGLES)
check(widget_by_id.show_enemy_misc_threat == nil, "Misc enemies have a threat awareness checkbox")
check(threat_color_count == #THREAT_COLORS, threat_color_count .. " threat awareness colours instead of 4")

for i = 1, #THREAT_TOGGLES do
    local setting_id, group_id, fade_id = THREAT_TOGGLES[i][1], THREAT_TOGGLES[i][2], THREAT_TOGGLES[i][3]
    local widget = widget_by_id[setting_id] or {}
    local siblings = (parent_by_id[setting_id] or {}).sub_widgets or {}
    local position = nil

    for j = 1, #siblings do
        if siblings[j].setting_id == setting_id then
            position = j
        end
    end

    check(widget.type == "checkbox" and widget.default_value == false and widget.tooltip == "show_enemy_threat_tooltip",
        setting_id .. " is not a category checkbox that is off by default")
    check(parent_id(setting_id) == group_id, setting_id .. " is not in " .. group_id)
    check(position ~= nil and position > 1 and siblings[position - 1].setting_id == fade_id,
        setting_id .. " does not follow " .. fade_id)
end

local threat_colors_group = widget_by_id.enemy_threat_colors_group or {}
local threat_color_widgets = threat_colors_group.sub_widgets or {}

check(threat_colors_group.type == "group" and parent_id("enemy_threat_colors_group") == "enemies_group",
    "the threat awareness colours are not a group of the Enemies tab")
check(#threat_color_widgets == #THREAT_COLORS, "the threat awareness colour group holds other settings")

for i = 1, #THREAT_COLORS do
    check((threat_color_widgets[i] or {}).setting_id == THREAT_COLORS[i],
        THREAT_COLORS[i] .. " is not colour " .. i .. " of the threat awareness group")
end

-- The neutral frame and the backplate look like the objective frame and backplate; the targeting
-- frame and the flash start as the enemy background red, each a setting of its own.
check(same_color((widget_by_id.enemy_threat_neutral_frame_color or {}).default_value,
    (widget_by_id.mission_objective_frame_marker_color or {}).default_value),
    "the neutral threat frame does not default to the objective frame colour")
check(same_color((widget_by_id.enemy_threat_backplate_color or {}).default_value,
    (widget_by_id.mission_objective_background_marker_color or {}).default_value),
    "the threat backplate does not default to the objective backplate colour")

for _, setting_id in ipairs({ "enemy_threat_targeting_frame_color", "enemy_threat_acquisition_flash_color" }) do
    check(same_color((widget_by_id[setting_id] or {}).default_value,
        (widget_by_id.enemy_background_marker_color or {}).default_value),
        setting_id .. " does not default to the enemy background colour")
end

check(parent_id("show_player_tag_distance_text") == "show_player_tags"
    and parent_id("player_tag_display_style") == "show_player_tags",
    "the player tag settings do not follow the player tag toggle")

-- Each tab keeps its sections in this order; Nearby Highlights follows Limits & filtering in General.
local ORDER = {
    general_group = { "general_availability_group", "general_input_group", "general_limits_filtering_group", "nearby_highlight_group", "general_scale_group" },
    layout_group = { "position_group", "radar_frame_group", "radar_colors_group", "radar_map_geometry_group" },
    pickups_group = { "common_pickups_group", "materials_group", "environment_group", "deployables_group" },
    objectives_group = { "mission_objective_group", "primary_objective_group", "secondary_objective_group", "martyr_s_skull_group", "event_group" },
    expeditions_group = { "expeditions_location_group", "expeditions_specific_group" },
}

for tab_id, expected in pairs(ORDER) do
    local tab = widget_by_id[tab_id]

    for i = 1, #expected do
        check(tab and tab.sub_widgets[i] and tab.sub_widgets[i].setting_id == expected[i],
            tab_id .. " does not hold " .. expected[i] .. " at position " .. i)
    end
end

-- --------------------------------------------------------------------------------------------
-- A profile saved by the previous release.
-- --------------------------------------------------------------------------------------------

local legacy_store = {
    crate_unknown_icon_marker_opacity = 200,
    crate_unknown_icon_marker_red = 10,
    crate_unknown_icon_marker_green = 20,
    crate_unknown_icon_marker_blue = 300,
    pickup_ammo_small_highlight_red = 1,
    background_opacity = 77,
    radar_outline_opacity = 12,
    radar_outline_color = { 1, 2, 3, 4 },
    show_teammates = false,
    use_strikemap_geometry = true,
    show_crates = false,
    show_explosive_barrels = true,
    show_medical_crate_deployable = false,
    show_monstrosities = false,
    nearby_highlight_common_pickups = true,
    nearby_highlight_materials = false,
    unrelated_setting = "kept",
}
local legacy_data, legacy_mod = load_data(legacy_store)
local crate_default = ColorSettings.default_by_prefix.crate_unknown_icon_marker
local ammo_highlight_default = ColorSettings.default_by_prefix.pickup_ammo_small_highlight
local background_default = ColorSettings.default_by_prefix.radar_background

check(same_color(legacy_store.crate_unknown_icon_marker_color, { 200, 10, 20, 255 }),
    "the crate colour became " .. color_text(legacy_store.crate_unknown_icon_marker_color))
check(legacy_store.crate_unknown_icon_marker_opacity == nil and legacy_store.crate_unknown_icon_marker_red == nil
    and legacy_store.crate_unknown_icon_marker_green == nil and legacy_store.crate_unknown_icon_marker_blue == nil,
    "the crate colour channels were kept after migrating")
check(same_color(legacy_store.pickup_ammo_small_highlight_color,
    { ammo_highlight_default[1], 1, ammo_highlight_default[3], ammo_highlight_default[4] }),
    "a partly saved colour did not keep its defaults")
check(same_color(legacy_store.radar_background_color,
    { 77, background_default[2], background_default[3], background_default[4] }),
    "the old background opacity was lost")
check(legacy_store.background_opacity == nil, "the old background opacity was kept after migrating")
check(same_color(legacy_store.radar_outline_color, { 1, 2, 3, 4 }) and legacy_store.radar_outline_opacity == nil,
    "an existing native colour was overwritten by leftover channels")
check(legacy_store.pickup_ammo_small_marker_color == nil, "a colour without saved channels was written")
check(legacy_store.show_players == "off", "the old hidden teammates setting was lost")
check(legacy_store.map_geometry_source == "strikemap", "the old Strikemap geometry toggle was lost")
check(legacy_store.show_crates == "off" and legacy_store.show_explosive_barrels == "icon_only",
    "display mode dropdowns kept checkbox values")
check(legacy_store.nearby_highlight_common_pickups == "outline" and legacy_store.nearby_highlight_materials == "off",
    "nearby highlight dropdowns kept checkbox values, or a ticked box did not become outlines")
-- Deployed Items had no checkbox to tick, so it stays off like every unticked group.
check(legacy_store.nearby_highlight_deployables == "off",
    "a profile from the checkbox release took the outlines default for Deployed Items")
-- Stimm Supply crates used to be drawn as Medical Crates, so hiding those hid both.
check(legacy_store.show_medical_crate_deployable == "off" and legacy_store.show_stimm_supply_deployable == "off",
    "the Stimm Supply appeared on a profile that hid Medical Crates")
-- Rodin Karnak used to be drawn as a Monstrosity, so hiding those hid him too.
check(legacy_store.show_monstrosities == "off" and legacy_store.show_rodin_karnak == "off",
    "Rodin Karnak appeared on a profile that hid Monstrosities")
check(legacy_store.unrelated_setting == "kept", "an unrelated setting was touched")

local before_reload = copy(legacy_store)

load_data(legacy_store)

for key, value in pairs(before_reload) do
    local unchanged = type(value) == "table" and same_color(value, legacy_store[key]) or legacy_store[key] == value

    check(unchanged, "building the menu again changed " .. key)
end

for key in pairs(legacy_store) do
    check(before_reload[key] ~= nil, "building the menu again saved " .. key)
end

-- Only a never saved Stimm Supply follows a hidden Medical Crate, and only once.
local stimm_saved_store = { show_medical_crate_deployable = "off", show_stimm_supply_deployable = "icon" }
local medical_crate_shown_store = { show_medical_crate_deployable = "icon" }

load_data(stimm_saved_store)
load_data(medical_crate_shown_store)
check(stimm_saved_store.show_stimm_supply_deployable == "icon", "hiding Medical Crates hid a saved Stimm Supply")
check(medical_crate_shown_store.show_stimm_supply_deployable == nil,
    "a shown Medical Crate saved the Stimm Supply setting")

-- Only a never saved Rodin Karnak follows the Monstrosities, and only while they are hidden. Where
-- nothing is saved, DMF saves the dropdown's default next; a saved setting is never touched.
do
    local karnak_default = (widget_by_id.show_rodin_karnak or {}).default_value

    for _, case in ipairs({
        { monstrosities = false, saved = "off", result = "off" },
        { monstrosities = "off", saved = "off", result = "off" },
        { monstrosities = true, result = "icon" },
        { monstrosities = "icon", result = "icon" },
        { result = "icon" },
        { monstrosities = "off", karnak = "icon", saved = "icon", result = "icon" },
        { monstrosities = false, karnak = "icon", saved = "icon", result = "icon" },
        { monstrosities = "icon", karnak = "off", saved = "off", result = "off" },
        { monstrosities = true, karnak = "off", saved = "off", result = "off" },
    }) do
        local store = { show_monstrosities = case.monstrosities, show_rodin_karnak = case.karnak }
        local label = "show_monstrosities = " .. tostring(case.monstrosities) .. " with show_rodin_karnak = "
            .. tostring(case.karnak)

        load_data(store)
        check(store.show_rodin_karnak == case.saved and (store.show_rodin_karnak or karnak_default) == case.result,
            label .. " saved Rodin Karnak as " .. tostring(store.show_rodin_karnak))
    end
end

-- Only a never saved Deployed Items highlight on a profile that still has the checkboxes is switched off.
local deployables_saved_store = { nearby_highlight_event = false, nearby_highlight_deployables = "highlight" }
local dropdown_profile_store = { nearby_highlight_event = "highlight" }

load_data(deployables_saved_store)
load_data(dropdown_profile_store)
check(deployables_saved_store.nearby_highlight_deployables == "highlight"
    and deployables_saved_store.nearby_highlight_event == "off",
    "a saved Deployed Items highlight was overwritten")
check(dropdown_profile_store.nearby_highlight_deployables == nil,
    "a profile without the checkboxes saved the Deployed Items highlight")

-- Dropdown icons follow a colour change without the menu being rebuilt.
local function find_widget(list, setting_id)
    for i = 1, #list do
        local widget = list[i]

        if widget.setting_id == setting_id then
            return widget
        end

        local found = widget.sub_widgets and find_widget(widget.sub_widgets, setting_id)

        if found then
            return found
        end
    end
end

local legacy_crates = find_widget(legacy_data.options.widgets, "show_crates")

local icon_option = legacy_crates and legacy_crates.options[2] or {}
local artwork_option = legacy_crates and legacy_crates.options[1] or {}
local icon_style = icon_option.icon_style
local artwork_style = artwork_option.icon_style

check(icon_style and same_color(icon_style.default_color, { 200, 10, 20, 255 }),
    "the crate icon is not tinted with the saved colour")

legacy_mod:set("unrelated_setting", "changed", true)
check(icon_option.icon_style == icon_style, "an unrelated setting replaced the crate icon style")

legacy_mod:set("crate_unknown_icon_marker_color", { 255, 1, 2, 3 }, true)
check(icon_option.icon_style ~= icon_style and same_color(icon_option.icon_style.color, { 255, 1, 2, 3 }),
    "the crate icon tint does not follow its colour setting")
check(artwork_option.icon_style == artwork_style, "the untinted artwork icon changed with the icon colour")

-- The Poxwalker Spewer's options follow its own colour, the Poxburster's the Tox colour.
do
    local spewer = find_widget(legacy_data.options.widgets, "show_enemy_chaos_poxwalker_spewer")
    local poxburster = find_widget(legacy_data.options.widgets, "show_enemy_chaos_poxwalker_bomber")
    local spewer_option = spewer and spewer.options[1] or {}
    local poxburster_option = poxburster and poxburster.options[1] or {}
    local poxburster_style = poxburster_option.icon_style

    check(spewer_option.icon_style and same_color(spewer_option.icon_style.color,
        ColorSettings.default_color("enemy_tox_marker")),
        "the Poxwalker Spewer icon is not tinted with the Tox colour at first")

    legacy_mod:set("enemy_poxwalker_spewer_marker_color", { 255, 9, 8, 7 }, true)
    check(same_color((spewer_option.icon_style or {}).color, { 255, 9, 8, 7 })
        and poxburster_option.icon_style == poxburster_style,
        "the Poxwalker Spewer icon tint does not follow its own colour, or the Poxburster's followed it")

    local spewer_style = spewer_option.icon_style

    legacy_mod:set("enemy_tox_marker_color", { 255, 4, 5, 6 }, true)
    check(same_color((poxburster_option.icon_style or {}).color, { 255, 4, 5, 6 })
        and spewer_option.icon_style == spewer_style,
        "the Poxburster icon tint does not follow the Tox colour, or the Poxwalker Spewer's followed it")
end

-- Rodin Karnak's option follows the boss colour together with the other bosses, never his skull colour.
do
    local karnak = find_widget(legacy_data.options.widgets, "show_rodin_karnak")
    local twins = find_widget(legacy_data.options.widgets, "show_karnak_twins")
    local karnak_option = karnak and karnak.options[1] or {}

    legacy_mod:set("enemy_boss_marker_color", { 255, 7, 8, 9 }, true)
    check(same_color((karnak_option.icon_style or {}).color, { 255, 7, 8, 9 })
        and karnak_option.icon_style == (twins and twins.options[1] or {}).icon_style,
        "Rodin Karnak's icon tint does not follow the boss colour with the other bosses")

    local karnak_style = karnak_option.icon_style

    legacy_mod:set("enemy_rodin_karnak_skull_color", { 255, 3, 2, 1 }, true)
    check(karnak_style ~= nil and karnak_option.icon_style == karnak_style
        and same_color(karnak_style.color, { 255, 7, 8, 9 }),
        "Rodin Karnak's icon tint followed his skull colour")
end

-- --------------------------------------------------------------------------------------------
-- The runtime reads native colours and migrates old highlight and bracket settings on them.
-- --------------------------------------------------------------------------------------------

local runtime_store = {
    pickup_ammo_small_marker_color = { 10, 300, -5, "x" },
    enemy_background_marker_color = { 220, 0, 128, 255 },
    nearby_highlight_opacity = 100,
    nearby_highlight_use_custom_color = true,
    nearby_highlight_color_red = 1,
    nearby_highlight_color_green = 2,
    nearby_highlight_color_blue = 3,
    pickup_grenade_highlight_color = { 5, 6, 7, 8 },
}
local runtime_mod = new_mod(runtime_store)
local ammo_default = ColorSettings.default_by_prefix.pickup_ammo_small_marker
local bracket_default = ColorSettings.default_by_prefix.enemy_bracket_marker
local ammo_highlight = ColorSettings.default_by_prefix.pickup_ammo_small_highlight

ColorSettings.install_runtime(runtime_mod)

check(same_color(runtime_mod:get_marker_color("pickup_ammo_small"), { 10, 255, 0, ammo_default[4] }),
    "the runtime colour is " .. color_text(runtime_mod:get_marker_color("pickup_ammo_small")))
check(same_color(runtime_mod:get_marker_color("pickup_ammo_big"), ColorSettings.default_by_prefix.pickup_ammo_big_marker),
    "an unsaved colour does not use its default")

runtime_mod:set("pickup_ammo_small_marker_color", { 1, 2, 3, 4 }, true)
check(same_color(runtime_mod:get_marker_color("pickup_ammo_small"), { 1, 2, 3, 4 }),
    "the runtime colour does not follow a changed setting")

runtime_mod:migrate_radar_color_settings()

check(same_color(runtime_store.enemy_bracket_marker_color, { bracket_default[1], 0, 128, 255 }),
    "the brackets did not take the customised background colour: " .. color_text(runtime_store.enemy_bracket_marker_color))
check(runtime_store.enemy_bracket_color_migrated == true, "the bracket migration is not marked done")
check(ammo_highlight[1] ~= 100 and same_color(runtime_store.pickup_ammo_small_highlight_color, { 100, 1, 2, 3 }),
    "a default highlight colour did not take the old highlight settings: "
        .. color_text(runtime_store.pickup_ammo_small_highlight_color))
check(same_color(runtime_store.pickup_grenade_highlight_color, { 5, 6, 7, 8 }),
    "a customised highlight colour was overwritten by the old highlight settings")
check(runtime_store.nearby_highlight_opacity == nil and runtime_store.nearby_highlight_use_custom_color == nil,
    "the old highlight settings were kept after migrating")

-- The Poxwalker Spewer starts in the Tox colour, then follows its own colour and never the Tox colour.
do
    local tox_default = ColorSettings.default_by_prefix.enemy_tox_marker

    check(same_color(runtime_mod:get_enemy_radar_icon_color("enemy_chaos_poxwalker_spewer"), tox_default),
        "the Poxwalker Spewer is not drawn in the Tox colour at first")

    runtime_mod:set("enemy_tox_marker_color", { 255, 1, 2, 3 }, true)
    check(same_color(runtime_mod:get_enemy_radar_icon_color("enemy_chaos_poxwalker_bomber"), { 255, 1, 2, 3 })
        and same_color(runtime_mod:get_enemy_radar_icon_color("enemy_chaos_poxwalker_spewer"), tox_default),
        "a changed Tox colour does not recolour the Poxburster, or recolours the Poxwalker Spewer")

    runtime_mod:set("enemy_poxwalker_spewer_marker_color", { 255, 9, 8, 7 }, true)
    check(same_color(runtime_mod:get_enemy_radar_icon_color("enemy_chaos_poxwalker_spewer"), { 255, 9, 8, 7 })
        and same_color(runtime_mod:get_enemy_radar_icon_color("enemy_chaos_poxwalker_bomber"), { 255, 1, 2, 3 }),
        "a changed Poxwalker Spewer colour does not recolour the Spewer, or recolours the Poxburster")
end

if #problems > 0 then
    for i = 1, #problems do
        io.write("FAIL ", problems[i], "\n")
    end

    io.write("\n", tostring(#problems), " problems\n")
    os.exit(1)
end

local color_widget_count = 0

for _, widget in pairs(widget_by_id) do
    if widget.type == "color" then
        color_widget_count = color_widget_count + 1
    end
end

io.write("all settings menu checks passed for ", tostring(color_widget_count), " colour widgets\n")
