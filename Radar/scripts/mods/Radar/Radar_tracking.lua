--- Category-agnostic tracking and radar target collection layer.
-- Owns what the radar knows about the world and when it looks. It keeps the registry of
-- tracked units and positions, schedules the scans in three rates, dispatches interactees
-- to the feature classifiers, filters tracked entries into radar targets (enablement,
-- range, floor, tags, marker limit) around the Radar player from the runtime helpers, starts
-- over when that source changes, and publishes the snapshot the HUD element draws. It
-- also owns overview mode, radar zoom and position, the input capture for zoom keys, the
-- settings getters the HUD reads, the mission reset, the hooks and DMF callbacks and the
-- opt-in performance profiler, and registers the HUD element. Feature modules decide what a
-- unit is; this module decides whether and where it is shown.
--
-- Installer module, installed third into Radar's shared runtime environment (see
-- `Radar.lua`). Contributes `_track_unit`, `_clear_tracked_unit_from_source`, `_track_point`,
-- `_kind_enabled`, the range predicates and distance helpers, and most of the radar `mod`
-- API. Relies on the registries from `Radar_enemy_definitions.lua`, the runtime helpers,
-- and at call time on the feature modules installed after it (players, pickups, mission
-- objectives, expeditions, events, Pox Gas, liquid areas, hazard patches, hazard zones,
-- electric floors and improved deployables), whose scans and resets it drives.
-- module: Radar_tracking
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pcall = pcall
    local pairs = pairs
    local rawget = rawget
    local tonumber = tonumber
    local tostring = tostring
    local type = type
    local math_abs = math.abs
    local math_floor = math.floor
    local math_huge = math.huge
    local math_max = math.max
    local math_min = math.min
    local math_sqrt = math.sqrt
    local string_find = string.find
    local string_format = string.format
    local string_gmatch = string.gmatch
    local string_gsub = string.gsub
    local string_lower = string.lower
    local string_sub = string.sub
    local table_concat = table.concat
    local table_sort = table.sort

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    local os_clock = os and os.clock or nil

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- Scan tiers.
    -- Self-moving targets (enemies, teammates, companions) are scanned at the configurable
    -- rate. Interactees, droppable items, smart tags and tracked points rescan at
    -- `DROPPABLE_SCAN_INTERVAL`, and fully static props (chests, destructibles, hazards) at the
    -- slower `STATIC_SCAN_INTERVAL`, since they never move.
    local STATIC_SCAN_INTERVAL = SCAN_INTERVAL * 2

    --- Scan interval of each `radar_scan_rate` setting value.
    local SCAN_INTERVAL_BY_RATE = {
        low = SCAN_INTERVAL,
        medium = 0.1,
        high = 0.05,
    }
    local DROPPABLE_SCAN_INTERVAL = SCAN_INTERVAL
    --- Seconds between two reads of which drawn enemies target the Radar player, at every scan rate.
    -- The game's perception picks a minion's target again about once a second, so this keeps a
    -- change prompt without reading every enemy every frame.
    local ENEMY_THREAT_REFRESH_INTERVAL = 0.15
    --- The enemy threat awareness checkboxes; toggling one reads the threat states again at once.
    local ENEMY_THREAT_SETTING_IDS = {
        show_enemy_boss_threat = true,
        show_enemy_horde_threat = true,
        show_enemy_common_threat = true,
        show_enemy_shooter_threat = true,
        show_enemy_elite_threat = true,
        show_enemy_special_threat = true,
    }
    --- Overview mode and normal radar zoom limits in metres, transition timing and marker limit.
    -- Overview zoom moves in steps of `OVERVIEW_MIN_ZOOM_RANGE`. A zoom modifier press stays
    -- active for `NORMAL_RADAR_ZOOM_MODIFIER_GRACE` seconds, and the zoom factor indicator is
    -- shown for `NORMAL_RADAR_ZOOM_INDICATOR_DURATION` seconds.
    local OVERVIEW_MIN_ZOOM_RANGE = 25
    local OVERVIEW_MAX_ZOOM_RANGE = 500
    local OVERVIEW_DEFAULT_ZOOM_RANGE = OVERVIEW_MAX_ZOOM_RANGE
    local OVERVIEW_SCREEN_PADDING = 80
    local OVERVIEW_RANGE_TRANSITION_DURATION = 0.28
    local OVERVIEW_RANGE_TRANSITION_SCAN_INTERVAL = 0.05
    local OVERVIEW_RESET_FIT_EDGE_FRACTION = 0.9
    local OVERVIEW_RADAR_MARKER_LIMIT = 300
    local NORMAL_RADAR_MIN_ZOOM_RANGE = 10
    local NORMAL_RADAR_MAX_ZOOM_RANGE = 200
    local NORMAL_RADAR_DEFAULT_ZOOM_RANGE = NORMAL_RADAR_MAX_ZOOM_RANGE
    local NORMAL_RADAR_RESET_ZOOM_RANGE = NORMAL_RADAR_MIN_ZOOM_RANGE
    local NORMAL_RADAR_ZOOM_MODIFIER_GRACE = 0.12
    local NORMAL_RADAR_ZOOM_INDICATOR_DURATION = 1
    --- Game input actions swallowed while mouse wheel zoom is in use, by wheel direction.
    local OVERVIEW_CAPTURED_ACTIONS_BY_DIRECTION = {
        up = {
            tactical_overlay_scroll_up = true,
            wield_scroll_up = true,
        },
        down = {
            tactical_overlay_scroll_down = true,
            wield_scroll_down = true,
        },
    }
    --- Render layer of a companion that is acting on a target, drawn above the target's marker.
    local COMPANION_ACTION_RENDER_LAYER = 6

    --- Sources whose units move on their own every frame (enemies, teammates, companions).
    -- Units from any other source only get their stored position refreshed on droppable scan
    -- ticks, since props never move and droppables move rarely.
    local MOVING_TRACK_SOURCES = {
        unit_data_system = true,
        player_manager = true,
        player_companion = true,
    }

    --- Kinds that move under their own power even though they are tracked from a slower scan tier.
    -- Their positions refresh at the configurable scan rate, so a flying servo skull does not
    -- lag a quarter of a second behind.
    local MOVING_TRACK_KINDS = {
        mission_objective_servo_skull = true,
    }
    --- Height difference in metres from which a vertical arrow shows a target is on another floor.
    ITEM_VERTICAL_ARROW_Z_DEADZONE = 2

    --- Per-kind overrides of the vertical arrow height difference.
    -- The flying servo skull hovers well above head height and bobs as it moves, so the shared
    -- 2 m deadzone reads it as being on another floor; a larger deadzone keeps the arrow for
    -- genuine floor changes. Only the height at which an arrow appears changes; the "show
    -- vertical arrows within range" distance setting still applies.
    local VERTICAL_ARROW_Z_DEADZONE_BY_KIND = {
        mission_objective_servo_skull = 6,
    }

    --- Kinds that are never hidden for being too far above or below the player.
    -- Every mission objective marker qualifies as well; an objective a floor up is exactly
    -- what the player needs to see, and losing the marker is worse than an imprecise one.
    -- Objective kinds are matched by predicate in `_is_vertical_hide_exempt`, so a new
    -- objective category is covered without an edit here.
    local VERTICAL_HIDE_EXEMPT_KINDS = {
        pickup_heretic_idol = true,
        respawn_active = true,
        respawn_runback = true,
        respawn_practice_beacon = true,
        respawn_practice_line = true,
        saferoute_safe = true,
        saferoute_wrong = true,
    }

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Tracking state shared with the other modules and the HUD element.
    -- `_tracked_units` maps a unit to its entry (`kind`, `source`, `position`, `meta`,
    -- `last_seen_t`) and `_tracked_points` an id to a position-only entry. `_radar_targets` are
    -- the targets to draw after clustering, sorting and the marker limit;
    -- `_unclustered_radar_targets` and `_highlight_source_radar_targets` keep the list before
    -- clustering for highlights. `_radar_snapshot` is what the HUD element reads each frame, and
    -- `_radar_player_revision` the Radar player revision the tracked units were found for.
    mod._next_scan_t = 0
    mod._tracked_units = {}
    mod._tracked_points = {}
    mod._logged_units = {}
    mod._radar_targets = {}
    mod._radar_snapshot = nil
    mod._radar_player_revision = nil
    mod._gameplay_run = false
    mod._last_update_t = nil
    mod._last_scan_signature = nil
    mod._last_block_signature = nil
    mod._screen_highlight_targets = {}
    mod._unclustered_radar_targets = {}
    mod._highlight_source_radar_targets = {}

    --- Per-pass caches of kind lookups, cleared at the start of each target collection.
    local _scratch_kind_enabled_cache = {}
    local _scratch_ignore_range_cache = {}
    local _scratch_infinite_range_cache = {}
    local _scratch_supports_vertical_cache = {}
    local _scratch_render_layer_cache = {}
    local _scratch_selection_priority_cache = {}
    local _scratch_priority_target_cache = {}
    local _scratch_facing_kind_cache = {}
    local _scratch_elevation_fade_cache = {}
    local _scratch_threat_kind_cache = {}
    local _scratch_seen_interactees = {}

    --- Threat state of every drawn enemy whose category shows threat awareness, by unit, the game
    -- object id of the Radar player's unit it was read against, and whether any category shows
    -- threat awareness (nil until read again after a change). The states are rebuilt by every
    -- threat pass from the drawn targets alone, and emptied whenever the Radar player changes or
    -- the radar stops.
    local _enemy_threat_state_by_unit = {}
    local _enemy_threat_source_id = nil
    local _enemy_threat_enabled = nil

    -- ----------------------------------------------------------------------------
    -- Generic helpers
    -- ----------------------------------------------------------------------------

    --- Empties and returns an existing table, or returns a new one, avoiding a per-scan allocation.
    -- ?tab: t table to reuse
    -- treturn: tab
    local function _reuse_or_new_table(t)
        if t then
            table_clear(t)
            return t
        end

        return {}
    end

    --- Clears the published outputs (points, targets, threat states, highlights, outlines, snapshot) while tracked units are kept.
    local function _reset_runtime_output_tables()
        mod._tracked_points = _reuse_or_new_table(mod._tracked_points)
        mod._radar_targets = _reuse_or_new_table(mod._radar_targets)
        mod._screen_highlight_targets = _reuse_or_new_table(mod._screen_highlight_targets)
        mod._unclustered_radar_targets = _reuse_or_new_table(mod._unclustered_radar_targets)
        mod._highlight_source_radar_targets = _reuse_or_new_table(mod._highlight_source_radar_targets)
        mod._radar_snapshot = nil
        table_clear(_enemy_threat_state_by_unit)
        _clear_highlight_outlines()
    end

    --- Clears every tracked unit and the per-player unit map.
    local function _reset_tracked_units_table()
        mod._tracked_units = _reuse_or_new_table(mod._tracked_units)
        mod._radar_player_unit_by_player = _reuse_or_new_table(mod._radar_player_unit_by_player)
    end

    --- Clears the per-pass kind lookup caches.
    local function _clear_scratch_radar_caches()
        table_clear(_scratch_kind_enabled_cache)
        table_clear(_scratch_ignore_range_cache)
        table_clear(_scratch_infinite_range_cache)
        table_clear(_scratch_supports_vertical_cache)
        table_clear(_scratch_render_layer_cache)
        table_clear(_scratch_selection_priority_cache)
        table_clear(_scratch_priority_target_cache)
        table_clear(_scratch_facing_kind_cache)
        table_clear(_scratch_elevation_fade_cache)
        table_clear(_scratch_threat_kind_cache)
    end

    --- Grows the pool of reusable radar target tables to at least the given size.
    -- Targets are written into pooled tables every scan instead of allocating new ones.
    -- ?number: min_size pool size to reach
    -- treturn: tab pool
    local function _warm_radar_target_pool(min_size)
        local pool = mod._radar_target_pool or {}
        local target_size = math_floor(tonumber(min_size) or 0)
        mod._radar_target_pool = pool

        for i = #pool + 1, target_size do
            pool[i] = {}
        end

        return pool
    end

    --- Returns the squared horizontal distance between two positions, `math.huge` when either is invalid.
    -- ?tab: a first position
    -- ?tab: b second position
    -- treturn: number
    function _distance_squared_horizontal(a, b)
        if not a or not b then
            return math_huge
        end

        local ax, ay = a.x, a.y
        local bx, by = b.x, b.y

        if not _is_finite_number(ax) or not _is_finite_number(ay) then
            return math_huge
        end

        if not _is_finite_number(bx) or not _is_finite_number(by) then
            return math_huge
        end

        local dx = ax - bx
        local dy = ay - by

        return dx * dx + dy * dy
    end

    --- Returns how far `b` lies above `a` in metres.
    -- ?tab: a reference position
    -- ?tab: b other position
    -- treturn: ?number nil when either height is invalid
    function _vertical_delta(a, b)
        if not a or not b then
            return nil
        end

        local az = a.z
        local bz = b.z

        if not _is_finite_number(az) or not _is_finite_number(bz) then
            return nil
        end

        return bz - az
    end

    --- Formats a position as `x,y,z` with three decimals for debug output.
    -- treturn: string `nil` for an invalid position
    function _debug_position_text(position)
        local x, y, z = _vector3_components(position)

        if not _is_finite_number(x) or not _is_finite_number(y) or not _is_finite_number(z) then
            return "nil"
        end

        return string_format("%.3f,%.3f,%.3f", x, y, z)
    end

    --- Formats a unit's position for debug output.
    -- treturn: string
    function _debug_unit_position_text(unit)
        return _debug_position_text(_safe_unit_position(unit))
    end

    -- ----------------------------------------------------------------------------
    -- Unit and point tracking
    -- ----------------------------------------------------------------------------

    --- Records or refreshes a unit on the radar.
    -- Units that are no longer trackable are ignored, and Expedition items outside the current
    -- section are removed instead. The stored position comes from `meta.position` when given,
    -- otherwise from the unit. An existing entry keeps its meta unless new meta is passed.
    -- Entries not refreshed by any scan for 2.5 seconds are pruned.
    -- param: unit unit handle
    -- ?string: kind marker kind; nothing is tracked when nil
    -- ?string: source scan source, such as `interactee_system` or `unit_data_system`
    -- ?tab: meta kind-specific data carried to the HUD element
    function _track_unit(unit, kind, source, meta)
        if not kind or not _is_trackable_unit_alive(unit, kind) then
            return
        end

        local tracked_units = mod._tracked_units

        if not _is_valid_expedition_item_for_current_section(kind, unit) then
            tracked_units[unit] = nil
            return
        end

        local existing = tracked_units[unit]
        local now = _safe_gameplay_time() or 0
        local position = meta and _copy_vector3(meta.position) or nil

        position = position or _safe_unit_position(unit)

        if existing then
            existing.kind = kind
            existing.source = source or existing.source
            existing.last_seen_t = now
            existing.position = position or existing.position

            if meta ~= nil then
                existing.meta = meta
            end
        else
            tracked_units[unit] = {
                kind = kind,
                source = source,
                last_seen_t = now,
                position = position,
                meta = meta,
            }
        end
    end

    --- Stops tracking a unit, but only if the given source tracked it.
    -- One scan cannot drop a unit another source has claimed.
    -- param: unit unit handle
    -- string: source scan source
    function _clear_tracked_unit_from_source(unit, source)
        local tracked_units = mod._tracked_units
        local tracked = tracked_units and tracked_units[unit]

        if tracked and tracked.source == source then
            tracked_units[unit] = nil
        end
    end

    --- Records a radar target that has a position but no unit, such as a tag point or Expedition location.
    -- Points are rebuilt from scratch on every droppable scan.
    -- param: id stable point id
    -- string: kind marker kind
    -- tab: position world position
    -- ?string: source scan source
    -- ?tab: meta kind-specific data
    function _track_point(id, kind, position, source, meta)
        if not id or not kind or not position then
            return
        end

        mod._tracked_points[id] = {
            kind = kind,
            source = source,
            position = position,
            meta = meta,
        }
    end

    -- ----------------------------------------------------------------------------
    -- Marker kind enablement and range
    -- ----------------------------------------------------------------------------

    --- Returns whether a kind follows the boss marker range setting.
    -- Monstrosities, captains, Karnak twins and Rodin Karnak do.
    -- treturn: bool
    function _is_boss_marker_kind(kind)
        return kind == "enemy_monstrosity"
            or kind == "enemy_captain"
            or kind == "enemy_karnak_twin"
            or kind == "enemy_rodin_karnak"
    end

    --- Returns whether a kind is shown at any distance and on any floor.
    -- True for dropped Tech-Remnants, and for teammates, player companions and bosses when their
    -- range setting is `infinite`.
    -- treturn: bool
    function _has_infinite_radar_range_for_kind(kind)
        if kind == "material_expeditions_loot_player_drop" then
            return true
        end

        if kind == "player_teammate" and mod:get_player_marker_range_mode() == "infinite" then
            return true
        end

        if (kind == "player_companion_dog" or kind == "player_companion_servo_skull")
            and mod:get_companion_marker_range_mode() == "infinite" then
            return true
        end

        if _is_boss_marker_kind(kind) and mod:get_boss_marker_range_mode() == "infinite" then
            return true
        end

        return false
    end

    --- Returns whether a kind is shown beyond the radar's range.
    -- True for player smart tags, the active respawn and the run-back line, kinds with infinite
    -- range and, when enabled, Expedition location markers other than loot converters.
    -- treturn: bool
    function _ignore_radar_range_for_kind(kind)
        if kind == "expedition_loot_converter" then
            return false
        end

        if _is_player_smart_tag_kind(kind) then
            return true
        end

        if kind == "respawn_active" or kind == "respawn_runback" then
            return true
        end

        if _has_infinite_radar_range_for_kind(kind) then
            return true
        end

        return _is_expedition_marker_kind(kind) and mod:get("ignore_radar_range_for_expedition_markers") == true
    end

    --- Returns whether the settings show a marker kind at all.
    -- Resolves the kind through the first setting that covers it; the player and companion
    -- settings, the enemy dropdown, the icon/distance dropdown, the Expedition dropdown, the
    -- artwork dropdown, and finally its plain visibility setting. Kinds without any setting
    -- are enabled.
    -- ?string: kind marker kind
    -- treturn: bool
    function _kind_enabled(kind)
        local get_enemy_marker_mode = mod.get_enemy_marker_mode
        local get_icon_distance_marker_display_mode = mod.get_icon_distance_marker_display_mode
        local get_expedition_marker_display_mode = mod.get_expedition_marker_display_mode
        local get_marker_display_mode = mod.get_marker_display_mode
        local get_setting = mod.get
        local enemy_display_mode = get_enemy_marker_mode(mod, kind)

        if kind == "player_teammate" then
            if mod.get_show_players then
                return mod:get_show_players()
            end

            local show_players = get_setting(mod, "show_players")

            return show_players ~= false and show_players ~= "off"
        end

        if kind == "player_companion_dog" or kind == "player_companion_servo_skull" then
            local companion_setting_id = KIND_TO_SETTING[kind]
            local companion_setting = companion_setting_id and get_setting(mod, companion_setting_id)

            return companion_setting ~= false and companion_setting ~= "off"
        end

        if enemy_display_mode ~= nil then
            return enemy_display_mode ~= "off"
        end

        local icon_distance_display_mode = get_icon_distance_marker_display_mode and
            get_icon_distance_marker_display_mode(mod, kind) or nil
        if icon_distance_display_mode ~= nil then
            return icon_distance_display_mode ~= "off"
        end

        local expedition_display_mode = get_expedition_marker_display_mode and
            get_expedition_marker_display_mode(mod, kind) or nil
        if expedition_display_mode ~= nil then
            return expedition_display_mode ~= "off"
        end

        local display_mode = get_marker_display_mode(mod, kind)
        if display_mode ~= nil then
            return display_mode ~= "off"
        end

        local setting_id = KIND_TO_SETTING[kind]
        if not setting_id then
            return true
        end

        local value = get_setting(mod, setting_id)

        return value ~= false and value ~= "off"
    end

    -- ----------------------------------------------------------------------------
    -- Input and keybind helpers
    -- ----------------------------------------------------------------------------

    --- Normalises a key name for comparison (lower case, underscores as spaces, trimmed).
    local function _normalized_keybind_entry(value)
        if value == nil then
            return nil
        end

        local normalized = string_lower(tostring(value))
        normalized = string_gsub(normalized, "_", " ")
        normalized = string_gsub(normalized, "%s+", " ")
        normalized = string_gsub(normalized, "^%s+", "")
        normalized = string_gsub(normalized, "%s+$", "")

        return normalized
    end

    --- Returns whether a DMF keybind uses the mouse wheel in a direction.
    -- ?tab: binding keybind setting value
    -- string: direction `up` or `down`
    -- treturn: bool
    local function _keybind_uses_wheel_direction(binding, direction)
        if type(binding) ~= "table" then
            return false
        end

        for i = 1, #binding do
            local entry = _normalized_keybind_entry(binding[i])

            if entry and string_find(entry, "wheel", 1, true) and string_find(entry, direction, 1, true) then
                return true
            end
        end

        return false
    end

    --- Returns whether a button of a raw input device is held, trying the name with underscores and with spaces.
    local function _raw_device_button_held(device, local_name)
        if not device or not local_name then
            return false
        end

        local button_index = device.button_index
        local button = device.button

        if not button_index or not button then
            return false
        end

        local ok_index, index = pcall(button_index, local_name)

        if (not ok_index or not index) and string_find(local_name, "_", 1, true) then
            ok_index, index = pcall(button_index, string_gsub(local_name, "_", " "))
        end

        if not ok_index or not index then
            return false
        end

        local ok_value, value = pcall(button, index)

        return ok_value and (tonumber(value) or 0) > 0.5
    end

    --- Returns whether either side of a modifier key (`shift`, `ctrl`, `alt`) is held.
    local function _keyboard_modifier_alias_held(name)
        local keyboard = Keyboard

        if name == "shift" then
            return _raw_device_button_held(keyboard, "left shift")
                or _raw_device_button_held(keyboard, "right shift")
        elseif name == "ctrl" or name == "control" then
            return _raw_device_button_held(keyboard, "left ctrl")
                or _raw_device_button_held(keyboard, "right ctrl")
        elseif name == "alt" then
            return _raw_device_button_held(keyboard, "left alt")
                or _raw_device_button_held(keyboard, "right alt")
        end

        return false
    end

    --- Returns whether a key named in a keybind is held on the keyboard or mouse.
    local function _raw_input_button_held(name)
        local normalized = _normalized_keybind_entry(name)

        if not normalized or normalized == "" then
            return false
        end

        if _keyboard_modifier_alias_held(normalized) then
            return true
        end

        local raw_name = string_lower(tostring(name))
        raw_name = string_gsub(raw_name, "^%s+", "")
        raw_name = string_gsub(raw_name, "%s+$", "")

        local keyboard = Keyboard
        local mouse = Mouse

        if string_find(raw_name, "keyboard_", 1, true) == 1 then
            return _raw_device_button_held(keyboard, string_sub(raw_name, 10))
        elseif string_find(raw_name, "mouse_", 1, true) == 1 then
            return _raw_device_button_held(mouse, string_sub(raw_name, 7))
        end

        return _raw_device_button_held(keyboard, raw_name)
            or _raw_device_button_held(keyboard, normalized)
            or _raw_device_button_held(mouse, raw_name)
            or _raw_device_button_held(mouse, normalized)
    end

    --- Returns whether a keybind combination is held.
    -- Keys joined by `+` must all be held; keys after a `-` must not be.
    -- param: binding_entry keybind entry
    -- treturn: bool
    local function _raw_input_combo_held(binding_entry)
        if binding_entry == nil then
            return false
        end

        local entry = tostring(binding_entry)
        local has_required_input = false

        for enabled_part in string_gmatch(entry, "([^+]+)") do
            local first = true

            for disabled_part in string_gmatch(enabled_part, "([^-]+)") do
                if first then
                    first = false
                    has_required_input = true

                    if not _raw_input_button_held(disabled_part) then
                        return false
                    end
                elseif _raw_input_button_held(disabled_part) then
                    return false
                end
            end
        end

        return has_required_input
    end

    --- Returns whether the radar zoom modifier keybind is currently held.
    -- DMF keybind callbacks only report the press, so the held state is read from the raw devices.
    -- treturn: bool
    local function _radar_zoom_modifier_binding_held()
        local binding = mod:get("radar_zoom_modifier_key")

        if type(binding) ~= "table" then
            return _raw_input_combo_held(binding)
        end

        for i = 1, #binding do
            if _raw_input_combo_held(binding[i]) then
                return true
            end
        end

        return false
    end

    --- Rebuilds the set of game input actions to swallow from the zoom keybinds.
    -- Scroll actions are only captured when a zoom keybind uses the mouse wheel in that direction.
    local function _refresh_overview_input_capture()
        local capture_actions = mod._overview_capture_actions or {}
        local zoom_in_binding = mod:get("overview_zoom_in_key")
        local zoom_out_binding = mod:get("overview_zoom_out_key")
        local capture_wheel_up = _keybind_uses_wheel_direction(zoom_in_binding, "up")
            or _keybind_uses_wheel_direction(zoom_out_binding, "up")
        local capture_wheel_down = _keybind_uses_wheel_direction(zoom_in_binding, "down")
            or _keybind_uses_wheel_direction(zoom_out_binding, "down")

        table_clear(capture_actions)

        if capture_wheel_up then
            for action_name, _ in pairs(OVERVIEW_CAPTURED_ACTIONS_BY_DIRECTION.up) do
                capture_actions[action_name] = true
            end
        end

        if capture_wheel_down then
            for action_name, _ in pairs(OVERVIEW_CAPTURED_ACTIONS_BY_DIRECTION.down) do
                capture_actions[action_name] = true
            end
        end

        mod._overview_capture_actions = capture_actions
    end

    -- ----------------------------------------------------------------------------
    -- Radar geometry and zoom helpers
    -- ----------------------------------------------------------------------------

    --- Returns the top-left position of the radar from the configured anchor and offsets.
    -- ?number: size radar size, the configured size when nil
    -- treturn: int x
    -- treturn: int y
    local function _configured_radar_origin(size)
        local radar_size = tonumber(size) or mod:get_configured_radar_size()
        local anchor = mod:get_radar_anchor()
        local offset_x = mod:get_radar_offset_x(radar_size)
        local offset_y = mod:get_radar_offset_y(radar_size)
        local x, y = _get_radar_origin_from_offsets(anchor, offset_x, offset_y, radar_size)

        return math_floor(x + 0.5), math_floor(y + 0.5)
    end

    --- Returns the top-left position that centres the overview radar on screen.
    -- treturn: int x
    -- treturn: int y
    local function _overview_radar_origin(size)
        local radar_size = tonumber(size) or mod:get_radar_size()
        local ui_width, ui_height = _get_ui_space_size()
        local x = math_floor((ui_width - radar_size) * 0.5 + 0.5)
        local y = math_floor((ui_height - radar_size) * 0.5 + 0.5)

        return x, y
    end

    --- Returns the overview radar size; the shorter screen side minus padding, at least 100.
    -- treturn: int
    local function _overview_max_radar_size()
        local ui_width, ui_height = _get_ui_space_size()
        local max_size = math_min(ui_width, ui_height) - OVERVIEW_SCREEN_PADDING

        if max_size < 100 then
            max_size = 100
        end

        return math_floor(max_size + 0.5)
    end

    --- Clamps an overview zoom range to its limits and rounds it to whole metres.
    -- treturn: int
    local function _normalize_overview_zoom_range(value)
        local normalized = tonumber(value) or OVERVIEW_DEFAULT_ZOOM_RANGE

        if normalized < OVERVIEW_MIN_ZOOM_RANGE then
            normalized = OVERVIEW_MIN_ZOOM_RANGE
        elseif normalized > OVERVIEW_MAX_ZOOM_RANGE then
            normalized = OVERVIEW_MAX_ZOOM_RANGE
        end

        return math_floor(normalized + 0.5)
    end

    --- Clamps a normal radar range to its limits and rounds it to whole metres.
    -- treturn: int
    local function _normalize_normal_radar_zoom_range(value)
        local normalized = tonumber(value) or NORMAL_RADAR_DEFAULT_ZOOM_RANGE

        if normalized < NORMAL_RADAR_MIN_ZOOM_RANGE then
            normalized = NORMAL_RADAR_MIN_ZOOM_RANGE
        elseif normalized > NORMAL_RADAR_MAX_ZOOM_RANGE then
            normalized = NORMAL_RADAR_MAX_ZOOM_RANGE
        end

        return math_floor(normalized + 0.5)
    end

    --- Returns the next normal radar range step (10, 25, 50, 75, 100, 150 or 200 m) in a zoom direction.
    -- param: current_range current range
    -- ?string: direction `in` or `out`; the normalised current range otherwise
    -- treturn: int
    local function _next_normal_radar_zoom_range(current_range, direction)
        local current = _normalize_normal_radar_zoom_range(current_range)

        if direction == "in" then
            if current > 150 then
                return 150
            elseif current > 100 then
                return 100
            elseif current > 75 then
                return 75
            elseif current > 50 then
                return 50
            elseif current > 25 then
                return 25
            end

            return 10
        elseif direction == "out" then
            if current < 25 then
                return 25
            elseif current < 50 then
                return 50
            elseif current < 75 then
                return 75
            elseif current < 100 then
                return 100
            elseif current < 150 then
                return 150
            end

            return 200
        end

        return current
    end

    --- Maps a normal radar range to the zoom factor shown to the player, in hundredths.
    -- 10 m reads as 2.00x, 100 m as 1.00x and 200 m as 0.25x, interpolated between the steps.
    -- treturn: int
    local function _normal_radar_zoom_factor_hundredths(range)
        local normalized = _normalize_normal_radar_zoom_range(range)

        if normalized <= 10 then
            return 200
        elseif normalized <= 25 then
            return math_floor(200 - (normalized - 10) * 25 / 15 + 0.5)
        elseif normalized <= 50 then
            return math_floor(175 - (normalized - 25) + 0.5)
        elseif normalized <= 75 then
            return math_floor(150 - (normalized - 50) + 0.5)
        elseif normalized <= 100 then
            return math_floor(125 - (normalized - 75) + 0.5)
        elseif normalized <= 150 then
            return math_floor(100 - (normalized - 100) + 0.5)
        end

        return math_floor(50 - (normalized - 150) * 25 / 50 + 0.5)
    end

    --- Smoothstep easing of a zoom transition's progress, clamped to 0 to 1.
    local function _ease_overview_range_transition(progress)
        if progress <= 0 then
            return 0
        elseif progress >= 1 then
            return 1
        end

        return progress * progress * (3 - 2 * progress)
    end

    --- Returns the eased range of the running overview zoom transition, ending it when complete.
    -- treturn: ?number range in metres, nil when no transition is running
    local function _current_overview_range_transition()
        if not mod._overview_range_transition_active then
            return nil
        end

        local start_t = mod._overview_range_transition_start_t
        local from_range = tonumber(mod._overview_range_transition_from)
        local to_range = tonumber(mod._overview_range_transition_to)

        if not start_t or not from_range or not to_range then
            mod._overview_range_transition_active = false

            return nil
        end

        local now = _safe_gameplay_time() or start_t
        local duration = mod._overview_range_transition_duration or OVERVIEW_RANGE_TRANSITION_DURATION
        local progress = duration > 0 and (now - start_t) / duration or 1

        if progress >= 1 then
            mod._overview_range_transition_active = false
            mod._overview_range_transition_start_t = nil
            mod._overview_range_transition_from = nil
            mod._overview_range_transition_to = nil

            return nil
        end

        local eased = _ease_overview_range_transition(progress)

        return from_range + (to_range - from_range) * eased
    end

    --- Starts an animated overview zoom from one range to another and requests an immediate scan.
    -- Changes under half a metre end any transition instead.
    local function _start_overview_range_transition(from_range, to_range)
        local from = tonumber(from_range) or OVERVIEW_DEFAULT_ZOOM_RANGE
        local to = tonumber(to_range) or from

        if math_abs(from - to) < 0.5 then
            mod._overview_range_transition_active = false
            mod._overview_range_transition_start_t = nil
            mod._overview_range_transition_from = nil
            mod._overview_range_transition_to = nil

            return
        end

        mod._overview_range_transition_active = true
        mod._overview_range_transition_start_t = _safe_gameplay_time() or 0
        mod._overview_range_transition_duration = OVERVIEW_RANGE_TRANSITION_DURATION
        mod._overview_range_transition_from = from
        mod._overview_range_transition_to = to
        mod._next_scan_t = 0
    end

    --- Returns the overview range that fits every range-limited target, for the zoom reset key.
    -- The farthest target is kept within 90% of the radar edge and the range is rounded up to
    -- a zoom step.
    -- treturn: int
    local function _overview_reset_zoom_range()
        local targets = mod._radar_targets or {}
        local max_distance_sq = 0

        for i = 1, #targets do
            local target = targets[i]

            if target and not target.ignore_radar_range then
                local distance_sq = tonumber(target.distance_sq)

                if distance_sq and _is_finite_number(distance_sq) and distance_sq > max_distance_sq then
                    max_distance_sq = distance_sq
                end
            end
        end

        if max_distance_sq <= 0 then
            return OVERVIEW_MIN_ZOOM_RANGE
        end

        local required_range = math_sqrt(max_distance_sq) / OVERVIEW_RESET_FIT_EDGE_FRACTION
        local step = OVERVIEW_MIN_ZOOM_RANGE
        local stepped_range = math_floor((required_range + step - 0.0001) / step) * step

        return _normalize_overview_zoom_range(stepped_range)
    end

    -- ----------------------------------------------------------------------------
    -- Unit scans
    -- ----------------------------------------------------------------------------

    --- Scans the interactee system and tracks the interactables and pickups the radar shows.
    -- Reads each interactee's active, used and prompt state, the prompt as the Radar player
    -- would get it, feeds the mission objective lifecycle, classifies usable interactees
    -- through the feature modules and drops units that stopped being interactees. Hidden
    -- objective and Martyr's Skull riddle interactables are classified even before the game
    -- shows their prompt. Finishes with the mission objective target scan.
    local function _scan_interactees()
        local interactee_map = _safe_unit_to_extension_map("interactee_system")
        if not interactee_map then
            return
        end

        local player_unit = _radar_player().unit
        local tracked_units = mod._tracked_units
        local seen_interactees = _scratch_seen_interactees
        local martyr_skull_riddle_fallback_mission_name = _martyr_skull_riddle_fallback_mission_name()
        local force_hidden_martyr_skull_riddle_interactables = _kind_enabled("martyr_skull_riddle_interactable")
            and _should_scan_hidden_martyr_skull_riddle_interactables()
        table_clear(seen_interactees)

        local scan_hidden_mission_objectives = _refresh_mission_objective_markers()

        for unit, extension in pairs(interactee_map) do
            if _safe_unit_alive(unit) and extension then
                seen_interactees[unit] = true

                local is_active = true
                local is_used = false
                local show_marker = true
                local active_state = nil
                local used_state = nil
                local show_marker_state = nil

                local active = extension.active
                if active then
                    local ok_active, value = pcall(active, extension)
                    if ok_active and (value == true or value == false) then
                        active_state = value
                    end

                    if not ok_active or value ~= true then
                        is_active = false
                    end
                end

                local used = extension.used
                if used then
                    local ok_used, value = pcall(used, extension)
                    if ok_used and (value == true or value == false) then
                        used_state = value
                    end

                    if not ok_used or value == true then
                        is_used = true
                    end
                end

                local show_marker_fn = extension.show_marker
                if show_marker_fn then
                    if player_unit then
                        local ok_show, value = pcall(show_marker_fn, extension, player_unit)
                        if ok_show and (value == true or value == false) then
                            show_marker_state = value
                        end

                        if not ok_show or value ~= true then
                            show_marker = false
                        end
                    else
                        show_marker = false
                    end
                end

                local kind = nil
                local meta = nil

                -- Fed before classification so a step that has just gone
                -- inactive is already retired by the time it is classified.
                _update_mission_objective_lifecycle(unit, active_state, used_state)

                if is_active and not is_used then
                    if show_marker then
                        kind, meta = _classify_interactee(extension, unit)
                    else
                        -- Mission objective interactables have to be visible
                        -- before the game draws their own prompt, so they are
                        -- classified while `show_marker` is still false. The
                        -- pre-check is a table lookup plus at most one extension
                        -- call, so full classification stays limited to units
                        -- that are actually objective-bound.
                        local hidden_objective = scan_hidden_mission_objectives
                            and _hidden_mission_objective_kind(extension, unit) ~= nil

                        if hidden_objective or force_hidden_martyr_skull_riddle_interactables then
                            kind, meta = _classify_interactee(extension, unit, true, true)

                            local keep = (hidden_objective and _is_mission_objective_marker_kind(kind))
                                or (force_hidden_martyr_skull_riddle_interactables
                                    and kind == "martyr_skull_riddle_interactable")

                            if not keep then
                                kind = nil
                                meta = nil
                            end
                        end
                    end

                    if kind
                        and not _should_hide_expedition_store_product_in_open_zone(unit)
                        and (kind ~= "expedition_loot_converter" or _is_in_expedition_safe_zone()) then
                        _track_unit(unit, kind, "interactee_system", meta)
                    else
                        _clear_tracked_unit_from_source(unit, "interactee_system")
                    end
                else
                    -- An interactee that reports itself inactive is not part of
                    -- the current step. Missions place several copies of the same
                    -- device and arm one at a time, so marking inactive ones puts
                    -- every copy on the radar at once. `show_marker` is bypassed
                    -- above so a marker still appears before the prompt does;
                    -- `active` is not, because it is what distinguishes the live
                    -- device from its siblings.
                    _clear_tracked_unit_from_source(unit, "interactee_system")
                end

                if martyr_skull_riddle_fallback_mission_name then
                    _update_martyr_skull_riddle_fallback_state(
                        extension,
                        unit,
                        active_state,
                        used_state,
                        show_marker_state,
                        kind == "martyr_skull_riddle_interactable",
                        martyr_skull_riddle_fallback_mission_name
                    )
                end
            else
                _clear_tracked_unit_from_source(unit, "interactee_system")
            end
        end

        for unit, data in pairs(tracked_units) do
            if data and data.source == "interactee_system" and not seen_interactees[unit] then
                tracked_units[unit] = nil
            end
        end

        -- Runs last: objective zones and targets are often not interactees at
        -- all, so this is the only path that can reach them.
        _scan_mission_objective_targets(interactee_map)
    end

    --- Drops dead and stale tracked units and refreshes stored positions.
    -- Moving sources and kinds refresh every scan; everything else only when
    -- `refresh_item_positions` is set. A unit whose position can no longer be read is dropped.
    -- bool: refresh_item_positions whether this is a droppable scan tick
    local function _prune_units(refresh_item_positions)
        local now = _safe_gameplay_time() or 0
        local tracked_units = mod._tracked_units

        for unit, data in pairs(tracked_units) do
            if not _is_trackable_unit_alive(unit, data and data.kind) then
                tracked_units[unit] = nil
            else
                local last_seen_t = data.last_seen_t

                if last_seen_t and now - last_seen_t > 2.5 then
                    tracked_units[unit] = nil
                elseif refresh_item_positions or MOVING_TRACK_SOURCES[data.source]
                    or MOVING_TRACK_KINDS[data.kind] then
                    local meta = data and data.meta
                    local position = meta and _copy_vector3(meta.position) or nil

                    position = position or _safe_unit_position(unit) or data.position

                    if position then
                        data.position = position
                    else
                        tracked_units[unit] = nil
                    end
                end
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Target filtering
    -- ----------------------------------------------------------------------------

    --- Returns whether a kind is never hidden for its height difference.
    -- treturn: bool
    local function _is_vertical_hide_exempt(kind)
        return VERTICAL_HIDE_EXEMPT_KINDS[kind] == true or _is_mission_objective_marker_kind(kind)
    end

    --- Returns whether a kind counts as an item for the tagged-items filter and vertical arrows.
    -- Everything except players, companions, smart tags, enemies and Expedition locations.
    -- treturn: bool
    local function _is_item_kind(kind)
        if not kind then
            return false
        end

        if kind == "player_teammate"
            or kind == "player_companion_dog"
            or kind == "player_companion_servo_skull" then
            return false
        end

        if _is_player_smart_tag_kind(kind) then
            return false
        end

        if _is_enemy_kind(kind) then
            return false
        end

        if _is_expedition_marker_kind(kind) then
            return false
        end

        if SAFEROUTE_MARKER_KINDS[kind] then
            return false
        end

        if RESPAWN_MARKER_KINDS[kind] then
            return false
        end

        return true
    end

    --- Returns whether a player has tagged a target, read from the tagging player its scan recorded.
    -- A deployed crate found through the smart tag system is no tag in itself; its scan records
    -- the tagging player like any other.
    -- treturn: bool
    local function _target_has_explicit_tag(meta)
        return meta ~= nil and meta.marked_by_player_slot ~= nil
    end

    --- Returns whether an enemy is outlined by a supported ability in the Radar player's context.
    -- treturn: bool
    local function _target_has_ability_outline_mark(meta)
        return meta ~= nil and meta.ability_marked == true
    end

    --- Returns whether a kind's facing direction setting shows the chevron that points where it looks.
    -- Teammates and the Cyber Mastiff have a setting each, on unless switched off; enemies have one
    -- per category, off unless switched on.
    -- treturn: bool
    local function _kind_shows_facing(kind)
        if kind == "player_teammate" then
            return mod:get("show_player_facing") ~= false
        end

        if kind == "player_companion_dog" then
            return mod:get("show_cyber_mastiff_facing") ~= false
        end

        if not _is_enemy_kind(kind) then
            return false
        end

        local show_enemy_facing = mod.show_enemy_facing

        return show_enemy_facing ~= nil and show_enemy_facing(mod, kind) == true
    end

    --- Returns whether a kind's category shows threat awareness; enemies have one setting per category, off unless switched on.
    -- treturn: bool
    local function _kind_shows_threat(kind)
        if not _is_enemy_kind(kind) then
            return false
        end

        local show_enemy_threat = mod.show_enemy_threat

        return show_enemy_threat ~= nil and show_enemy_threat(mod, kind) == true
    end

    --- Returns whether a kind's category fades its markers with their height difference from the player.
    -- Every category's toggle is on unless switched off; kinds outside every category never fade.
    -- treturn: bool
    local function _kind_fades_with_elevation(kind)
        local get_elevation_fade_setting = mod.get_elevation_fade_setting
        local setting_id = get_elevation_fade_setting ~= nil and get_elevation_fade_setting(mod, kind) or nil

        return setting_id ~= nil and mod:get(setting_id) ~= false
    end

    --- Returns the share of a marker's opacity kept at a height difference from the player.
    -- Full opacity up to `fade_start`, then a straight line down to `min_alpha` at `fade_end` and
    -- beyond. A `fade_end` at or below `fade_start` makes the fade a step at `fade_start`, so the
    -- line's division only runs while `fade_end` is above `fade_start`.
    -- number: height absolute height difference in metres
    -- number: fade_start height kept at full opacity
    -- number: fade_end height from which the minimum applies
    -- number: min_alpha share kept from `fade_end` on, 0 to 1
    -- treturn: ?number share below 1, nil for full opacity
    local function _elevation_fade_alpha(height, fade_start, fade_end, min_alpha)
        if height <= fade_start or min_alpha >= 1 then
            return nil
        end

        if height >= fade_end then
            return min_alpha
        end

        return 1 - (height - fade_start) / (fade_end - fade_start) * (1 - min_alpha)
    end

    --- Applies the "only tagged enemies" and "only tagged items" options to a target.
    -- Ability-outlined enemies pass the enemy filter too.
    -- treturn: bool
    local function _passes_tag_visibility_filter(kind, meta, only_tagged_enemies, only_tagged_items)
        if only_tagged_enemies and _is_enemy_kind(kind) then
            return _target_has_explicit_tag(meta) or _target_has_ability_outline_mark(meta)
        end

        if only_tagged_items and _is_item_kind(kind) then
            return _target_has_explicit_tag(meta)
        end

        return true
    end

    --- Returns whether a kind gets vertical arrows and floor hiding; items always, enemies when enabled.
    -- treturn: bool
    local function _supports_vertical_marker(kind)
        if _is_item_kind(kind) then
            return true
        end

        if RESPAWN_MARKER_KINDS[kind] then
            return true
        end

        if SAFEROUTE_MARKER_KINDS[kind] then
            return true
        end

        if not _is_enemy_kind(kind) then
            return false
        end

        local show_enemy_vertical_arrows = mod.show_enemy_vertical_arrows

        return show_enemy_vertical_arrows ~= nil and show_enemy_vertical_arrows(mod, kind) == true
    end

    -- ----------------------------------------------------------------------------
    -- Performance profiling
    -- ----------------------------------------------------------------------------

    --- Opt-in profiler behind the `debug_profiling` setting.
    -- Times the input hook, the tracking update with its scan tiers and, through the
    -- `radar_profiler_*` methods, the HUD draw, and writes one summary to the log every
    -- `PROFILE_REPORT_INTERVAL` seconds of frame time. A timing keeps its count, total and
    -- maximum exactly, and its last `PROFILE_SAMPLE_CAPACITY` samples for the 95th percentile.
    -- Every timing starts from a mark of its own, a fresh engine counter handle read within the
    -- frame it was taken in, the way the game uses them; no handle is kept across frames. While
    -- profiling is off, the hot paths only test `_profiling_enabled`.
    local PROFILE_REPORT_INTERVAL = 5
    local PROFILE_SAMPLE_CAPACITY = 1024
    local PROFILE_TIMER_CALIBRATION_READS = 1000
    --- Timings and values the profiler records, and the events it counts.
    local PROFILE_METRIC_NAMES = {
        "input_other",
        "input_candidate",
        "update_runtime",
        "update_scan",
        "update_threat",
        "scan_moving",
        "scan_droppable",
        "scan_static",
        "scan_collect",
        "scan_targets",
        "scan_active",
        "scan_highlights",
        "scan_tracked",
        "draw_total",
        "draw_gate",
        "draw_setup",
        "draw_cache",
        "draw_layout",
        "draw_frame",
        "draw_geometry",
        "draw_hazards",
        "draw_markers",
        "draw_marker_project",
        "draw_marker_visual",
        "draw_marker_brackets",
        "draw_marker_widget",
        "draw_marker_widget_draw",
        "draw_marker_text",
        "draw_overlays",
        "draw_highlights",
        "draw_finish",
        "draw_markers_drawn",
        "draw_geometry_selected",
        "draw_geometry_in_shape",
        "draw_geometry_triangles",
        "draw_hazard_triangles",
    }
    --- Timings the HUD adds up over several stretches of one draw and records once per draw.
    -- The radar frame is drawn before and after the map geometry, and each marker step runs
    -- once per marker.
    local PROFILE_ACCUMULATED_NAMES = {
        "draw_frame",
        "draw_geometry",
        "draw_hazards",
        "draw_marker_project",
        "draw_marker_visual",
        "draw_marker_brackets",
        "draw_marker_widget",
        "draw_marker_widget_draw",
        "draw_marker_text",
    }
    local PROFILE_COUNTER_NAMES = {
        "input_calls",
        "input_suppressed",
        "update_duplicate",
        "update_blocked",
        "update_disabled",
        "draw_cache_refreshes",
    }

    --- Profiler state. The records are built on the first start and reset in place after that.
    -- `_profile_phase_ms` adds up the time of each scan tier within one scan, since the tiers
    -- take turns in the scan order. `_profile_accumulated` holds the sums of the current draw
    -- for each name in `PROFILE_ACCUMULATED_NAMES`. `_profile_mark` returns a new mark and
    -- `_profile_elapsed_ms` the milliseconds since one; both are picked when profiling starts.
    local _profiling_enabled = false
    local _profile_metrics = {}
    local _profile_counters = {}
    local _profile_accumulated = {}
    local _profile_phase_ms = {
        moving = 0,
        droppable = 0,
        static = 0,
    }
    local _profile_sort_scratch = {}
    local _profile_mark = nil
    local _profile_elapsed_ms = nil
    local _profile_state = {
        timer_name = "none",
        timer_resolution_us = 0,
        timer_overhead_us = 0,
        window_frames = 0,
        window_frame_dt = 0,
    }

    --- Returns the milliseconds since an `os.clock` mark; the profiler clock when the engine counter is missing.
    -- number: mark `os.clock` value
    -- treturn: number
    local function _os_clock_elapsed_ms(mark)
        return (os_clock() - mark) * 1000
    end

    --- Builds an empty timing record with its sample ring.
    -- treturn: tab
    local function _new_profile_record()
        local script = Script
        local new_array = script and script.new_array

        return {
            count = 0,
            total = 0,
            max = 0,
            sample_count = 0,
            next_sample = 1,
            samples = new_array and new_array(PROFILE_SAMPLE_CAPACITY) or {},
        }
    end

    --- Adds one sample to a record, overwriting the oldest once the ring is full.
    -- tab: record timing record
    -- number: value sample
    local function _profile_record(record, value)
        local next_sample = record.next_sample
        local sample_count = record.sample_count

        record.count = record.count + 1
        record.total = record.total + value

        if value > record.max then
            record.max = value
        end

        record.samples[next_sample] = value
        record.next_sample = next_sample < PROFILE_SAMPLE_CAPACITY and next_sample + 1 or 1

        if sample_count < PROFILE_SAMPLE_CAPACITY then
            record.sample_count = sample_count + 1
        end
    end

    --- Records the time since a mark under a metric and returns a new mark.
    -- Unknown metric names are ignored. The bookkeeping falls between the two marks, so it
    -- counts towards the totals but not towards any single step.
    -- string: name metric name
    -- param: since mark taken earlier in the same frame
    -- return: new mark
    local function _profile_lap(name, since)
        local elapsed = _profile_elapsed_ms(since)
        local record = _profile_metrics[name]

        if record then
            _profile_record(record, elapsed)
        end

        return _profile_mark()
    end

    --- Adds one to an event counter.
    -- string: name counter name
    local function _profile_count(name)
        _profile_counters[name] = _profile_counters[name] + 1
    end

    --- Adds the time since a mark to a scan tier of the running scan and returns a new mark.
    -- string: phase `moving`, `droppable` or `static`
    -- param: since mark taken earlier in the same frame
    -- return: new mark
    local function _profile_phase(phase, since)
        _profile_phase_ms[phase] = _profile_phase_ms[phase] + _profile_elapsed_ms(since)

        return _profile_mark()
    end

    --- Records a finished scan; its total, the time of each tier that ran, the collection
    -- after the scans, and how many targets and highlights it produced.
    -- param: scan_start mark taken when the update started
    -- param: collect_start mark taken when the collection after the scans started
    -- bool: droppable_scan_due whether the droppable tier ran
    -- bool: static_scan_due whether the static tier ran
    local function _profile_finish_scan(scan_start, collect_start, droppable_scan_due, static_scan_due)
        local metrics = _profile_metrics
        local phase_ms = _profile_phase_ms
        local highlights = mod._screen_highlight_targets
        local collect_ms = _profile_elapsed_ms(collect_start)
        local scan_ms = _profile_elapsed_ms(scan_start)

        _profile_record(metrics.update_scan, scan_ms)
        _profile_record(metrics.scan_collect, collect_ms)
        _profile_record(metrics.scan_moving, phase_ms.moving)

        if droppable_scan_due then
            _profile_record(metrics.scan_droppable, phase_ms.droppable)
        end

        if static_scan_due then
            _profile_record(metrics.scan_static, phase_ms.static)
        end

        phase_ms.moving = 0
        phase_ms.droppable = 0
        phase_ms.static = 0

        _profile_record(metrics.scan_targets, tonumber(mod._last_radar_unclustered_marker_count) or 0)
        _profile_record(metrics.scan_active, tonumber(mod._last_radar_active_marker_count) or 0)
        _profile_record(metrics.scan_highlights, highlights and #highlights or 0)
        _profile_record(metrics.scan_tracked, _table_size(mod._tracked_units))
    end

    --- Records one read of the input hook.
    -- The time of the capture check counts as `input_candidate` for an action a zoom key may
    -- swallow, and as `input_other` for every other action.
    -- param: start mark taken before the capture check
    -- ?string: action_name input action that was read
    -- bool: captured whether the value was swallowed
    local function _profile_input_action(start, action_name, captured)
        local elapsed = _profile_elapsed_ms(start)
        local counters = _profile_counters
        local capture_actions = mod._overview_capture_actions
        local candidate = capture_actions ~= nil and capture_actions[action_name] == true

        counters.input_calls = counters.input_calls + 1

        if captured then
            counters.input_suppressed = counters.input_suppressed + 1
        end

        _profile_record(candidate and _profile_metrics.input_candidate or _profile_metrics.input_other, elapsed)
    end

    --- Empties every record, counter and tier sum and starts a new report window.
    local function _reset_profile_window()
        for _, record in pairs(_profile_metrics) do
            record.count = 0
            record.total = 0
            record.max = 0
            record.sample_count = 0
            record.next_sample = 1
        end

        for name in pairs(_profile_counters) do
            _profile_counters[name] = 0
        end

        for _, accumulated in pairs(_profile_accumulated) do
            accumulated.ms = 0
            accumulated.active = false
        end

        _profile_phase_ms.moving = 0
        _profile_phase_ms.droppable = 0
        _profile_phase_ms.static = 0

        _profile_state.window_frames = 0
        _profile_state.window_frame_dt = 0
    end

    --- Measures what one clock read costs and the smallest step the clock reports.
    -- All reads are against one mark, all within this call.
    local function _calibrate_profile_timer()
        local start = _profile_mark()
        local previous = 0
        local resolution = math_huge

        for _ = 1, PROFILE_TIMER_CALIBRATION_READS do
            local elapsed = _profile_elapsed_ms(start)
            local step = elapsed - previous

            if step > 0 and step < resolution then
                resolution = step
            end

            previous = elapsed
        end

        _profile_state.timer_overhead_us = previous * 1000 / PROFILE_TIMER_CALIBRATION_READS
        _profile_state.timer_resolution_us = resolution < math_huge and resolution * 1000 or 0
    end

    --- Starts or stops profiling, and says so in the log.
    -- A start picks the engine's performance counter, or `os.clock` when it is missing, measures
    -- the clock once and opens a new report window.
    -- bool: enabled whether to profile
    local function _set_profiling_enabled(enabled)
        if enabled ~= true then
            if _profiling_enabled then
                _profiling_enabled = false
                mod:info("[Radar] profile | stopped")
            end

            return
        end

        local application = Application
        local query_performance_counter = application and application.query_performance_counter
        local time_since_query = application and application.time_since_query

        if query_performance_counter and time_since_query then
            _profile_mark = query_performance_counter
            _profile_elapsed_ms = time_since_query
            _profile_state.timer_name = "performance_counter"
        elseif os_clock then
            _profile_mark = os_clock
            _profile_elapsed_ms = _os_clock_elapsed_ms
            _profile_state.timer_name = "os_clock"
        else
            _profiling_enabled = false
            mod:info("[Radar] profile | no clock available, profiling stays off")
            return
        end

        for i = 1, #PROFILE_METRIC_NAMES do
            local name = PROFILE_METRIC_NAMES[i]

            _profile_metrics[name] = _profile_metrics[name] or _new_profile_record()
        end

        for i = 1, #PROFILE_COUNTER_NAMES do
            _profile_counters[PROFILE_COUNTER_NAMES[i]] = 0
        end

        for i = 1, #PROFILE_ACCUMULATED_NAMES do
            local name = PROFILE_ACCUMULATED_NAMES[i]

            _profile_accumulated[name] = _profile_accumulated[name] or {
                ms = 0,
                active = false,
            }
        end

        _calibrate_profile_timer()
        _reset_profile_window()
        _profiling_enabled = true

        mod:info(string_format(
            "[Radar] profile | started timer=%s resolution_us=%.3f overhead_us=%.3f interval_s=%d",
            _profile_state.timer_name,
            _profile_state.timer_resolution_us,
            _profile_state.timer_overhead_us,
            PROFILE_REPORT_INTERVAL
        ))
    end

    --- Formats a timing as `avg/p95/max`, or `-` without samples.
    -- tab: record timing record
    -- number: scale unit factor, 1 for milliseconds and 1000 for microseconds
    -- treturn: string
    local function _profile_timing_text(record, scale)
        local count = record.count

        if count == 0 then
            return "-"
        end

        local sample_count = record.sample_count
        local samples = record.samples
        local sorted = _profile_sort_scratch

        table_clear(sorted)

        for i = 1, sample_count do
            sorted[i] = samples[i]
        end

        table_sort(sorted)

        return string_format(
            "%.3f/%.3f/%.3f",
            record.total / count * scale,
            sorted[math_floor((sample_count - 1) * 0.95) + 1] * scale,
            record.max * scale
        )
    end

    --- Formats a recorded value as `avg/max`, or `-` without samples.
    -- tab: record value record
    -- treturn: string
    local function _profile_value_text(record)
        local count = record.count

        if count == 0 then
            return "-"
        end

        return string_format("%.1f/%.0f", record.total / count, record.max)
    end

    --- Formats a timing's total as microseconds per drawn marker, or `-` without samples or markers.
    -- tab: record timing record
    -- number: drawn markers drawn in the window
    -- treturn: string
    local function _profile_per_marker_text(record, drawn)
        if record.count == 0 or drawn <= 0 then
            return "-"
        end

        return string_format("%.2f", record.total / drawn * 1000)
    end

    --- Writes the summary of the current window to the log and starts the next window.
    -- The window length is the frame time `mod.update` added up. A window without input reads,
    -- updates or draws is dropped silently.
    local function _report_profile_window()
        local metrics = _profile_metrics
        local counters = _profile_counters
        local state = _profile_state
        local window_s = state.window_frame_dt

        if window_s <= 0
            or (counters.input_calls == 0
                and counters.update_duplicate == 0
                and counters.update_blocked == 0
                and counters.update_disabled == 0
                and metrics.update_runtime.count == 0
                and metrics.draw_total.count == 0) then
            _reset_profile_window()
            return
        end

        local frames = state.window_frames

        mod:info(string_format(
            "[Radar] profile | window_s=%.2f timer=%s resolution_us=%.3f overhead_us=%.3f fps=%.1f frame_ms=%.2f radar=%s overview=%s scan_rate=%s geometry=%s highlights=%s max_markers=%s",
            window_s,
            state.timer_name,
            state.timer_resolution_us,
            state.timer_overhead_us,
            frames / window_s,
            frames > 0 and window_s / frames * 1000 or 0,
            tostring(mod:get("enable_radar") ~= false),
            tostring(mod:is_overview_mode_active()),
            tostring(mod:get("radar_scan_rate")),
            tostring(mod:get("map_geometry_source")),
            tostring(mod.has_any_nearby_highlight_enabled and mod:has_any_nearby_highlight_enabled()),
            tostring(mod.get_max_radar_markers and mod:get_max_radar_markers())
        ))
        mod:info(string_format(
            "[Radar] profile input | calls/s=%.0f candidates/s=%.1f suppressed/s=%.1f other_us=%s candidate_us=%s",
            counters.input_calls / window_s,
            metrics.input_candidate.count / window_s,
            counters.input_suppressed / window_s,
            _profile_timing_text(metrics.input_other, 1000),
            _profile_timing_text(metrics.input_candidate, 1000)
        ))
        mod:info(string_format(
            "[Radar] profile update | updates/s=%.1f duplicates/s=%.1f blocked/s=%.1f disabled/s=%.1f runtime_ms=%s scan_ms=%s scans/s=%.2f droppable/s=%.2f static/s=%.2f threat_ms=%s threats/s=%.2f",
            metrics.update_runtime.count / window_s,
            counters.update_duplicate / window_s,
            counters.update_blocked / window_s,
            counters.update_disabled / window_s,
            _profile_timing_text(metrics.update_runtime, 1),
            _profile_timing_text(metrics.update_scan, 1),
            metrics.update_scan.count / window_s,
            metrics.scan_droppable.count / window_s,
            metrics.scan_static.count / window_s,
            _profile_timing_text(metrics.update_threat, 1),
            metrics.update_threat.count / window_s
        ))
        mod:info(string_format(
            "[Radar] profile scan | moving_ms=%s droppable_ms=%s static_ms=%s collect_ms=%s targets=%s active=%s highlights=%s tracked=%s",
            _profile_timing_text(metrics.scan_moving, 1),
            _profile_timing_text(metrics.scan_droppable, 1),
            _profile_timing_text(metrics.scan_static, 1),
            _profile_timing_text(metrics.scan_collect, 1),
            _profile_value_text(metrics.scan_targets),
            _profile_value_text(metrics.scan_active),
            _profile_value_text(metrics.scan_highlights),
            _profile_value_text(metrics.scan_tracked)
        ))
        mod:info(string_format(
            "[Radar] profile draw | draws/s=%.1f total_ms=%s gate_ms=%s setup_ms=%s cache_ms=%s cache_refreshes/s=%.2f layout_ms=%s frame_ms=%s geometry_ms=%s markers_ms=%s overlays_ms=%s highlights_ms=%s finish_ms=%s drawn=%s geometry_selected=%s geometry_in_shape=%s geometry_triangles=%s hazards_ms=%s hazard_triangles=%s",
            metrics.draw_total.count / window_s,
            _profile_timing_text(metrics.draw_total, 1),
            _profile_timing_text(metrics.draw_gate, 1),
            _profile_timing_text(metrics.draw_setup, 1),
            _profile_timing_text(metrics.draw_cache, 1),
            counters.draw_cache_refreshes / window_s,
            _profile_timing_text(metrics.draw_layout, 1),
            _profile_timing_text(metrics.draw_frame, 1),
            _profile_timing_text(metrics.draw_geometry, 1),
            _profile_timing_text(metrics.draw_markers, 1),
            _profile_timing_text(metrics.draw_overlays, 1),
            _profile_timing_text(metrics.draw_highlights, 1),
            _profile_timing_text(metrics.draw_finish, 1),
            _profile_value_text(metrics.draw_markers_drawn),
            _profile_value_text(metrics.draw_geometry_selected),
            _profile_value_text(metrics.draw_geometry_in_shape),
            _profile_value_text(metrics.draw_geometry_triangles),
            _profile_timing_text(metrics.draw_hazards, 1),
            _profile_value_text(metrics.draw_hazard_triangles)
        ))

        local drawn = metrics.draw_markers_drawn.total

        mod:info(string_format(
            "[Radar] profile markers | project_ms=%s visual_ms=%s brackets_ms=%s widget_ms=%s widget_draw_ms=%s text_ms=%s per_marker_us=%s/%s/%s/%s/%s/%s",
            _profile_timing_text(metrics.draw_marker_project, 1),
            _profile_timing_text(metrics.draw_marker_visual, 1),
            _profile_timing_text(metrics.draw_marker_brackets, 1),
            _profile_timing_text(metrics.draw_marker_widget, 1),
            _profile_timing_text(metrics.draw_marker_widget_draw, 1),
            _profile_timing_text(metrics.draw_marker_text, 1),
            _profile_per_marker_text(metrics.draw_marker_project, drawn),
            _profile_per_marker_text(metrics.draw_marker_visual, drawn),
            _profile_per_marker_text(metrics.draw_marker_brackets, drawn),
            _profile_per_marker_text(metrics.draw_marker_widget, drawn),
            _profile_per_marker_text(metrics.draw_marker_widget_draw, drawn),
            _profile_per_marker_text(metrics.draw_marker_text, drawn)
        ))

        _reset_profile_window()
    end

    --- Counts a frame and its time, and writes the summary once the report interval has passed.
    -- ?number: dt frame delta time in seconds
    local function _profile_update(dt)
        local state = _profile_state
        local window_frame_dt = state.window_frame_dt + (tonumber(dt) or 0)

        state.window_frames = state.window_frames + 1
        state.window_frame_dt = window_frame_dt

        if window_frame_dt >= PROFILE_REPORT_INTERVAL then
            _report_profile_window()
        end
    end

    --- Returns a profiler mark while profiling is enabled.
    -- The HUD element marks its draw phases with it and `radar_profiler_lap`. A mark is only
    -- read within the frame it was taken in.
    -- return: mark, or nil while profiling is off
    function mod:radar_profiler_mark()
        if not _profiling_enabled then
            return nil
        end

        return _profile_mark()
    end

    --- Returns the milliseconds since a profiler mark, for a timing logged on its own.
    -- param: since mark from `radar_profiler_mark` taken in the same frame
    -- treturn: ?number milliseconds, or nil while profiling is off or without a mark
    function mod:radar_profiler_elapsed_ms(since)
        if not _profiling_enabled or since == nil then
            return nil
        end

        return _profile_elapsed_ms(since)
    end

    --- Records the time since a mark under a profiler metric and returns a new mark.
    -- Unknown metric names are ignored.
    -- string: name metric name, such as `draw_markers`
    -- param: since mark from `radar_profiler_mark` or an earlier lap in the same frame
    -- return: new mark, or nil while profiling is off or without a mark
    function mod:radar_profiler_lap(name, since)
        if not _profiling_enabled or since == nil then
            return nil
        end

        return _profile_lap(name, since)
    end

    --- Adds the time since a mark to a profiler sum of the current draw and returns a new mark.
    -- For timings that run in several stretches of one draw, listed in `PROFILE_ACCUMULATED_NAMES`;
    -- `radar_profiler_commit` records each sum once. Unknown names are ignored.
    -- string: name metric name, such as `draw_marker_widget`
    -- param: since mark from `radar_profiler_mark` or an earlier lap in the same frame
    -- return: new mark, or nil while profiling is off or without a mark
    function mod:radar_profiler_accumulate(name, since)
        if not _profiling_enabled or since == nil then
            return nil
        end

        local accumulated = _profile_accumulated[name]
        local elapsed = _profile_elapsed_ms(since)

        if accumulated then
            accumulated.ms = accumulated.ms + elapsed
            accumulated.active = true
        end

        return _profile_mark()
    end

    --- Records every sum added up since the last commit as one sample and empties it.
    -- The HUD element commits once per draw, so a sum that ran in several stretches counts as one draw.
    function mod:radar_profiler_commit()
        if not _profiling_enabled then
            return
        end

        for name, accumulated in pairs(_profile_accumulated) do
            if accumulated.active then
                _profile_record(_profile_metrics[name], accumulated.ms)
                accumulated.ms = 0
                accumulated.active = false
            end
        end
    end

    --- Records a value, such as a marker count, under a profiler metric; unknown names are ignored.
    -- string: name metric name
    -- number: value value to record
    function mod:radar_profiler_value(name, value)
        local record = _profiling_enabled and _profile_metrics[name]

        if record then
            _profile_record(record, tonumber(value) or 0)
        end
    end

    --- Adds to a profiler event counter; unknown names are ignored.
    -- string: name counter name
    -- ?number: amount amount to add, 1 when nil
    function mod:radar_profiler_count(name, amount)
        local count = _profiling_enabled and _profile_counters[name]

        if count then
            _profile_counters[name] = count + (tonumber(amount) or 1)
        end
    end

    -- ----------------------------------------------------------------------------
    -- Radar target collection and update
    -- ----------------------------------------------------------------------------

    --- Sort order of radar targets; higher selection priority first, then nearer, then by kind name.
    -- Targets beyond the marker limit are cut from the end of this order.
    local function _compare_radar_targets_for_display(a, b)
        local a_priority = a and a.selection_priority or 0
        local b_priority = b and b.selection_priority or 0

        if a_priority ~= b_priority then
            return a_priority > b_priority
        end

        local a_distance = a and a.distance_sq or math_huge
        local b_distance = b and b.distance_sq or math_huge

        if a_distance ~= b_distance then
            return a_distance < b_distance
        end

        return tostring(a.kind) < tostring(b.kind)
    end

    --- Returns whether any enemy category shows threat awareness.
    -- treturn: bool
    local function _any_enemy_threat_setting_on()
        for setting_id in pairs(ENEMY_THREAT_SETTING_IDS) do
            if mod:get(setting_id) == true then
                return true
            end
        end

        return false
    end

    --- Returns the game object id of the Radar player's unit, which enemy targets are compared with.
    -- treturn: ?number nil without a usable Radar player or without a game object
    local function _enemy_threat_source_game_object_id()
        local radar_player = _radar_player()

        return radar_player.usable and _safe_unit_game_object_id(radar_player.unit) or nil
    end

    --- Returns an enemy's threat state against the Radar player whose game object id was looked up last.
    -- param: unit enemy unit
    -- param: game_session game session from `_safe_game_object_access`
    -- ?tab: unit_spawner_manager unit spawner manager from the same call
    -- treturn: string `not_targeting_source` for another target or none, `targeting_source`, or
    --   `unknown` while the enemy's target or the Radar player's game object id cannot be read
    local function _read_enemy_threat_state(unit, game_session, unit_spawner_manager)
        local targets_source = _safe_minion_targets_game_object_id(unit, _enemy_threat_source_id, game_session,
            unit_spawner_manager)

        if targets_source == false then
            return "not_targeting_source"
        elseif targets_source == true then
            return "targeting_source"
        end

        return "unknown"
    end

    --- Reads again, for every drawn enemy whose category shows threat awareness, whether it targets the Radar player.
    -- Runs every `ENEMY_THREAT_REFRESH_INTERVAL` seconds, between scans too, over the published
    -- radar targets alone, and stops at once while no category shows threat awareness. The game
    -- session and the Radar player's game object id are looked up once per pass, an enemy of an
    -- enabled category then costs one read of its replicated target, and a category that is off
    -- costs none. Each state is written into its target and into `_enemy_threat_state_by_unit`,
    -- which every pass rebuilds from the drawn targets, so an enemy that left the radar or died is
    -- forgotten by the next pass.
    local function _refresh_enemy_threat_states()
        local states = _enemy_threat_state_by_unit

        table_clear(states)

        if _enemy_threat_enabled == nil then
            _enemy_threat_enabled = _any_enemy_threat_setting_on()
        end

        if not _enemy_threat_enabled then
            return
        end

        local shows_threat_cache = _scratch_threat_kind_cache
        local targets = mod._radar_targets
        local target_count = targets and mod._last_radar_active_marker_count or 0
        local game_session, unit_spawner_manager = _safe_game_object_access()

        _enemy_threat_source_id = _enemy_threat_source_game_object_id()
        table_clear(shows_threat_cache)

        for i = 1, target_count do
            local target = targets[i]

            if target == nil then
                break
            end

            local kind = target.kind
            local shows_threat = shows_threat_cache[kind]

            if shows_threat == nil then
                shows_threat = _kind_shows_threat(kind)
                shows_threat_cache[kind] = shows_threat
            end

            if shows_threat then
                local unit = target.unit
                local threat_state = _read_enemy_threat_state(unit, game_session, unit_spawner_manager)

                states[unit] = threat_state
                target.threat_state = threat_state
            end
        end
    end

    --- Builds the list of radar targets to draw from the tracked units and points.
    -- Every entry passes kind enablement, the companion and tag filters, the container filter,
    -- the range rules (with the exemptions for tags, ability marks, a Cyber Mastiff on its target,
    -- objectives the game points at and sockets while the Radar player carries a luggable) and the
    -- floor rules, and is written into a pooled target table with its distances and height
    -- difference from the Radar player, vertical arrow state, render layer and selection
    -- priority. A target whose facing setting is on also takes its heading, unless it is an enemy
    -- a Cyber Mastiff pins or the mastiff pinning it. An enemy whose category shows threat
    -- awareness also takes its `threat_state` from the last threat pass. The unclustered list is
    -- kept for highlights; Tech-Remnants are then clustered, the list sorted and cut to the marker
    -- limit. Each target left then gets the share of its opacity its category's elevation fade
    -- keeps, `elevation_alpha`, nil for all of it, and an enemy the threat pass has not seen yet
    -- reads its threat state at once, so a new enemy shows its frame right away and one the marker
    -- limit cuts is never read. Last, the targets left are handed to
    -- `_sync_hazard_barrel_outlines`, so a barrel's blast outline is drawn only while its marker
    -- is among them. Without a usable Radar player the list is empty.
    -- treturn: tab radar targets
    local function _collect_radar_targets()
        local radar_player = _radar_player()

        if not radar_player.usable then
            return _reuse_or_new_table(mod._radar_targets)
        end

        local player_unit = radar_player.unit
        local player_pos = radar_player.position

        local max_range = mod:get_radar_collection_range()
        local max_range_sq = max_range * max_range
        local max_markers = mod:get_max_radar_markers()
        local item_vertical_arrow_threshold = mod:get_item_vertical_arrow_threshold()
        local item_vertical_hide_threshold = mod:get_item_vertical_hide_threshold()
        local item_vertical_arrow_threshold_sq = item_vertical_arrow_threshold * item_vertical_arrow_threshold
        local elevation_fade_start, elevation_fade_end, elevation_fade_min_alpha = mod:get_elevation_fade_curve()
        local only_tagged_enemies = mod:get_show_only_tagged_enemies()
        local only_tagged_items = mod:get_show_only_tagged_items()
        local show_ability_marked_enemies = mod:get_show_ability_marked_enemies()
        local tracked_units = mod._tracked_units
        local tracked_points = mod._tracked_points
        local targets = _reuse_or_new_table(mod._radar_targets)
        local target_pool = _warm_radar_target_pool(max_markers)
        local target_count = 0
        -- Whether the player is carrying a luggable: read once per pass, and only
        -- once a socket asks.
        local carrying_luggable = nil

        _clear_scratch_radar_caches()

        local kind_enabled_cache = _scratch_kind_enabled_cache
        local ignore_range_cache = _scratch_ignore_range_cache
        local infinite_range_cache = _scratch_infinite_range_cache
        local supports_vertical_cache = _scratch_supports_vertical_cache
        local render_layer_cache = _scratch_render_layer_cache
        local selection_priority_cache = _scratch_selection_priority_cache
        local priority_target_cache = _scratch_priority_target_cache
        local facing_kind_cache = _scratch_facing_kind_cache
        local elevation_fade_cache = _scratch_elevation_fade_cache
        local threat_kind_cache = _scratch_threat_kind_cache
        local enemy_threat_state_by_unit = _enemy_threat_state_by_unit
        local get_target_render_layer = mod.get_target_render_layer
        local get_target_selection_priority = mod.get_target_selection_priority
        local is_event_marker_kind = mod.is_event_marker_kind
        local distance_squared_horizontal = _distance_squared_horizontal
        local get_vertical_delta = _vertical_delta
        local mastiff_disabled_enemy_units = _mastiff_disabled_enemy_units()

        --- Per-pass memoised lookups of the kind predicates, render layer and selection priority.
        local function _cached_kind_enabled(kind)
            local enabled = kind_enabled_cache[kind]

            if enabled == nil then
                enabled = _kind_enabled(kind)
                kind_enabled_cache[kind] = enabled
            end

            return enabled
        end

        local function _cached_ignore_radar_range(kind)
            local ignore_range = ignore_range_cache[kind]

            if ignore_range == nil then
                ignore_range = _ignore_radar_range_for_kind(kind)
                ignore_range_cache[kind] = ignore_range
            end

            return ignore_range
        end

        local function _cached_infinite_radar_range(kind)
            local infinite_range = infinite_range_cache[kind]

            if infinite_range == nil then
                infinite_range = _has_infinite_radar_range_for_kind(kind)
                infinite_range_cache[kind] = infinite_range
            end

            return infinite_range
        end

        local function _cached_supports_vertical_marker(kind)
            local supports_vertical = supports_vertical_cache[kind]

            if supports_vertical == nil then
                supports_vertical = _supports_vertical_marker(kind)
                supports_vertical_cache[kind] = supports_vertical
            end

            return supports_vertical
        end

        local function _cached_priority_target(kind)
            local is_priority_target = priority_target_cache[kind]

            if is_priority_target == nil then
                is_priority_target = kind == "enemy_daemonhost" or _is_boss_marker_kind(kind) or
                    ENEMY_RADAR_DEFINITION_BY_KIND[kind] ~= nil or
                    (is_event_marker_kind and is_event_marker_kind(mod, kind) == true) or
                    kind == "player_teammate" or
                    kind == "material_expeditions_loot_player_drop" or
                    kind == "martyr_skull_riddle_interactable" or
                    _is_mission_objective_marker_kind(kind) or
                    kind == "location_attention" or
                    kind == "location_ping" or
                    kind == "location_threat" or
                    SAFEROUTE_MARKER_KINDS[kind] == true or
                    RESPAWN_MARKER_KINDS[kind] == true
                priority_target_cache[kind] = is_priority_target
            end

            return is_priority_target
        end

        local function _cached_render_layer(kind)
            local render_layer = render_layer_cache[kind]

            if render_layer == nil then
                render_layer = get_target_render_layer(mod, kind)
                render_layer_cache[kind] = render_layer
            end

            return render_layer
        end

        local function _cached_selection_priority(kind)
            local selection_priority = selection_priority_cache[kind]

            if selection_priority == nil then
                selection_priority = get_target_selection_priority(mod, kind)
                selection_priority_cache[kind] = selection_priority
            end

            return selection_priority
        end

        local function _cached_shows_facing(kind)
            local shows_facing = facing_kind_cache[kind]

            if shows_facing == nil then
                shows_facing = _kind_shows_facing(kind)
                facing_kind_cache[kind] = shows_facing
            end

            return shows_facing
        end

        local function _cached_fades_with_elevation(kind)
            local fades = elevation_fade_cache[kind]

            if fades == nil then
                fades = _kind_fades_with_elevation(kind)
                elevation_fade_cache[kind] = fades
            end

            return fades
        end

        local function _cached_shows_threat(kind)
            local shows_threat = threat_kind_cache[kind]

            if shows_threat == nil then
                shows_threat = _kind_shows_threat(kind)
                threat_kind_cache[kind] = shows_threat
            end

            return shows_threat
        end

        --- Filters one tracked unit or point and appends it as a radar target.
        -- A target whose facing direction setting is on also takes the direction its unit looks or
        -- faces, except a teammate who is dead, waiting for rescue or captured, and a Cyber Mastiff
        -- pinning an enemy and the enemy it pins; every other target, reusing a pooled table, has
        -- its heading cleared. Likewise an enemy whose category shows threat awareness takes the
        -- threat state the last pass read for it, if any, and every other target none, and a
        -- barrel takes the end of its running fuse, which makes its marker flash. `tag_exempt`
        -- says whether a tag keeps the target at the edge and highlighted behind walls.
        -- param: unit unit handle, or the point id
        -- tab: data tracked entry
        local function append_target(unit, data)
            local position = data and data.position
            local kind = data and data.kind
            local source = data and data.source
            local meta = data and data.meta
            local explicitly_tagged_target = _target_has_explicit_tag(meta)
            local ability_marked_enemy = show_ability_marked_enemies
                and _is_enemy_kind(kind)
                and _target_has_ability_outline_mark(meta)
            local companion_action_active = _player_companion_action_active(kind, position, meta)
            -- A socket is drawn as what goes into it: one fed mission cargo
            -- rather than a power cell is an objective step, shown, coloured and
            -- switched with the other steps. It is still a socket to the range
            -- rule below.
            local is_socket = kind == "luggable_socket"

            if is_socket and _luggable_socket_display_kind ~= nil then
                kind = _luggable_socket_display_kind(unit)
            end

            if not position or not kind or (not _cached_kind_enabled(kind) and not ability_marked_enemy) then
                return
            end

            if kind == "player_companion_servo_skull" and _is_servo_skull_hidden_by_owner(position, meta) then
                return
            end

            if not _passes_tag_visibility_filter(kind, meta, only_tagged_enemies, only_tagged_items) then
                return
            end

            -- A luggable still shut in a container the radar is drawing sits
            -- under that container's marker; it comes back when the container
            -- is opened. One a player has tagged is always shown.
            if source == "interactee_system"
                and not explicitly_tagged_target
                and _luggable_hidden_in_container ~= nil
                and _luggable_hidden_in_container(unit) then
                return
            end

            if kind == "pickup_heretic_idol" and source == "destructible_system" then
                if not meta or meta.collectible_id == nil then
                    return
                end
            end

            local distance_sq_horizontal = distance_squared_horizontal(player_pos, position)
            local infinite_range = _cached_infinite_radar_range(kind)
            local ignore_range = infinite_range or _cached_ignore_radar_range(kind)

            if ability_marked_enemy then
                ignore_range = true
            end

            -- A mastiff on its target stays on the radar however far away, so the enemy it pins,
            -- often kept at the edge by its attack order's tag or outline, never shows the marker it
            -- cleared for the mastiff without the mastiff drawn over it.
            if companion_action_active and kind == "player_companion_dog" then
                ignore_range = true
            end

            -- A tag keeps its target at the radar's edge, and highlighted behind walls, only while
            -- the "Tagged ... only" filter of its kind is on. A player's mark on a kind no such
            -- filter covers, such as an Expedition point of interest, keeps it at the edge always.
            local tag_exempt = explicitly_tagged_target
                and ((only_tagged_enemies and _is_enemy_kind(kind)) or (only_tagged_items and _is_item_kind(kind)))
                or false

            if tag_exempt then
                ignore_range = true
            elseif explicitly_tagged_target and not _is_enemy_kind(kind) and not _is_item_kind(kind) then
                ignore_range = true
            end

            -- An objective the game is itself pointing at stays on the radar
            -- however far away it is: the radar's range is there to keep the
            -- display readable, not to hide the step the mission is asking for.
            -- Every objective system answers "is the HUD showing this" its own
            -- way, and they all arrive here as one question, so a new objective
            -- type is a new answer rather than a new case in this decision.
            -- Objectives only; enemies, pickups and luggables are unaffected.
            if not ignore_range
                and _is_mission_objective_marker_kind(kind)
                and _objective_ignores_radar_range ~= nil
                and _objective_ignores_radar_range(unit) then
                ignore_range = true
            end

            -- Carrying a luggable, the sockets are where the mission is sending
            -- the player: like an objective the game points at, they stay on the
            -- radar however far away, and on whatever floor.
            local socket_while_carrying = false

            if is_socket then
                if carrying_luggable == nil then
                    local script_unit = ScriptUnit

                    carrying_luggable = _unit_carries_luggable(player_unit, script_unit and script_unit.has_extension)
                end

                socket_while_carrying = carrying_luggable

                if socket_while_carrying then
                    ignore_range = true
                end
            end

            if distance_sq_horizontal > max_range_sq and not ignore_range then
                return
            end

            local vertical_delta = get_vertical_delta(player_pos, position)
            local vertical_state = nil

            if _cached_supports_vertical_marker(kind) then
                if vertical_delta ~= nil then
                    local abs_vertical_delta = math_abs(vertical_delta)

                    if not infinite_range
                        and not _is_vertical_hide_exempt(kind)
                        and not socket_while_carrying
                        and abs_vertical_delta >= item_vertical_hide_threshold then
                        return
                    end

                    if abs_vertical_delta >= (VERTICAL_ARROW_Z_DEADZONE_BY_KIND[kind]
                            or ITEM_VERTICAL_ARROW_Z_DEADZONE)
                        and distance_sq_horizontal <= item_vertical_arrow_threshold_sq then
                        if vertical_delta > 0 then
                            vertical_state = "up"
                        elseif vertical_delta < 0 then
                            vertical_state = "down"
                        end
                    end
                end
            end

            local render_layer = 0
            local selection_priority = 0

            if companion_action_active then
                render_layer = COMPANION_ACTION_RENDER_LAYER
            elseif _cached_priority_target(kind) then
                render_layer = _cached_render_layer(kind)
                selection_priority = _cached_selection_priority(kind)
            end

            local heading_x = nil
            local heading_y = nil
            local player_radar_state = meta and meta.player_radar_state or nil
            local disabled_by_mastiff = mastiff_disabled_enemy_units[unit] == true and _is_enemy_kind(kind)

            if _cached_shows_facing(kind)
                and not disabled_by_mastiff
                and not (companion_action_active and mastiff_disabled_enemy_units[meta.companion_action_target])
                and (player_radar_state == nil or player_radar_state == "luggable") then
                heading_x, heading_y = _safe_target_heading_xy(unit, kind)
            end

            local threat_state = nil

            if _cached_shows_threat(kind) then
                threat_state = enemy_threat_state_by_unit[unit]
            end

            target_count = target_count + 1
            local target = target_pool[target_count] or {}
            target_pool[target_count] = target

            target.unit = unit
            target.kind = kind
            target.position = position
            target.source = source
            target.meta = meta
            target.distance_sq = distance_sq_horizontal
            target.distance_sq_3d = _distance_squared(player_pos, position)
            target.vertical_delta = vertical_delta
            target.vertical_state = vertical_state
            target.ignore_radar_range = ignore_range
            target.tag_exempt = tag_exempt
            target.render_layer = render_layer
            target.selection_priority = selection_priority
            target.disabled_by_mastiff = disabled_by_mastiff
            target.heading_x = heading_x
            target.heading_y = heading_y
            target.threat_state = threat_state
            target.hazard_fuse_end_t = (kind == "hazard_explosive_barrel" or kind == "hazard_fire_barrel")
                and _hazard_barrel_fuse_end_t(unit) or nil

            targets[target_count] = target
        end

        for unit, data in pairs(tracked_units) do
            if _is_trackable_unit_alive(unit, data and data.kind) then
                append_target(unit, data)
            end
        end

        for id, data in pairs(tracked_points) do
            append_target(id, data)
        end

        mod._unclustered_radar_targets = targets

        if mod:has_any_nearby_highlight_enabled() then
            mod._highlight_source_radar_targets = _copy_target_list(targets, mod._highlight_source_radar_targets)
        else
            mod._highlight_source_radar_targets = _reuse_or_new_table(mod._highlight_source_radar_targets)
        end

        local unclustered_total = #targets

        targets = _cluster_expedition_loot_targets(targets, player_pos, item_vertical_arrow_threshold_sq,
            item_vertical_hide_threshold)

        table_sort(targets, _compare_radar_targets_for_display)

        local target_total = #targets
        local was_capped = target_total > max_markers

        if was_capped then
            for i = target_total, max_markers + 1, -1 do
                targets[i] = nil
            end
        end

        local threat_access_read = false
        local threat_game_session = nil
        local threat_unit_spawner_manager = nil

        for i = 1, was_capped and max_markers or target_total do
            local target = targets[i]
            local vertical_delta = target.vertical_delta
            local elevation_alpha = nil

            if vertical_delta ~= nil and _cached_fades_with_elevation(target.kind) then
                elevation_alpha = _elevation_fade_alpha(math_abs(vertical_delta), elevation_fade_start,
                    elevation_fade_end, elevation_fade_min_alpha)
            end

            target.elevation_alpha = elevation_alpha

            if target.threat_state == nil and _cached_shows_threat(target.kind) then
                if not threat_access_read then
                    threat_access_read = true
                    threat_game_session, threat_unit_spawner_manager = _safe_game_object_access()
                    _enemy_threat_source_id = _enemy_threat_source_id or _enemy_threat_source_game_object_id()
                end

                local unit = target.unit
                local threat_state = _read_enemy_threat_state(unit, threat_game_session, threat_unit_spawner_manager)

                enemy_threat_state_by_unit[unit] = threat_state
                target.threat_state = threat_state
            end
        end

        _sync_hazard_barrel_outlines(targets, was_capped and max_markers or target_total)

        mod._last_radar_unclustered_marker_count = unclustered_total
        mod._last_radar_candidate_marker_count = target_total
        mod._last_radar_active_marker_count = #targets
        mod._last_radar_marker_capped = was_capped

        return targets
    end

    --- Refreshes the reused radar snapshot with the Radar player and the current targets.
    -- The player fields are the Radar player's, the camera basis as `player_rotation`, and
    -- `player_revision` tells the HUD when the source changed.
    -- treturn: tab snapshot (`player_unit`, `player_position`, `player_rotation`, `player_slot`,
    --   `player_revision`, `targets`, `screen_highlights`)
    local function _write_radar_snapshot()
        local radar_player = _radar_player()
        local snapshot = mod._radar_snapshot or {}

        snapshot.player_unit = radar_player.unit
        snapshot.player_position = radar_player.position
        snapshot.player_rotation = radar_player.view_rotation
        snapshot.player_slot = radar_player.slot
        snapshot.player_revision = radar_player.revision
        snapshot.targets = mod._radar_targets
        snapshot.screen_highlights = mod._screen_highlight_targets

        return snapshot
    end

    --- Logs tracked counts, scan cost and runtime context in debug mode whenever they change.
    -- The context includes the Radar player's mode and slot, so a switch to spectating or to
    -- another spectated teammate shows up.
    local function _debug_log_scan()
        if mod:get("debug_mode") ~= true then
            return
        end

        local radar_player = _radar_player()
        local counts = {
            enemies = 0,
            players = 0,
            ammo = 0,
            crates = 0,
            pocketables = 0,
            materials = 0,
            generic = 0,
        }

        for unit, data in pairs(mod._tracked_units) do
            if _safe_unit_alive(unit) and data.kind then
                local kind = data.kind

                if _string_starts_with(kind, "enemy_") then
                    counts.enemies = counts.enemies + 1
                elseif kind == "player_teammate" then
                    counts.players = counts.players + 1
                elseif kind == "crate_unknown" then
                    counts.crates = counts.crates + 1
                elseif _string_starts_with(kind, "pocketable_") then
                    counts.pocketables = counts.pocketables + 1
                elseif _string_starts_with(kind, "material_") then
                    counts.materials = counts.materials + 1
                elseif string_find(kind, "ammo", 1, true) then
                    counts.ammo = counts.ammo + 1
                else
                    counts.generic = counts.generic + 1
                end
            end
        end

        local signature = table_concat({
            tostring(counts.enemies),
            tostring(counts.players),
            tostring(counts.ammo),
            tostring(counts.crates),
            tostring(counts.pocketables),
            tostring(counts.materials),
            tostring(counts.generic),
            tostring(#mod._radar_targets),
            tostring(_safe_mission_name()),
            tostring(_safe_presence_activity()),
            tostring(_safe_mechanism_name()),
            tostring(_safe_player_character_state_name(_player_unit())),
            tostring(radar_player.mode),
            tostring(radar_player.slot),
        }, "|")

        if signature == mod._last_scan_signature then
            return
        end

        mod._last_scan_signature = signature

        mod:info(string_format(
            "Radar scan | enemies=%d players=%d ammo=%d crates=%d pocketables=%d materials=%d generic=%d tracked=%d radar_targets=%d scan_ms=%.2f mission=%s activity=%s mechanism=%s player_state=%s source=%s source_slot=%s",
            counts.enemies,
            counts.players,
            counts.ammo,
            counts.crates,
            counts.pocketables,
            counts.materials,
            counts.generic,
            _table_size(mod._tracked_units),
            #mod._radar_targets,
            tonumber(mod._last_scan_cost_ms) or -1,
            tostring(_safe_mission_name()),
            tostring(_safe_presence_activity()),
            tostring(_safe_mechanism_name()),
            tostring(_safe_player_character_state_name(_player_unit())),
            tostring(radar_player.mode),
            tostring(radar_player.slot)
        ))
    end

    --- Logs why the radar is not running in debug mode, once per distinct reason and context.
    local function _debug_log_block(reason, gameplay_t, mission_name, activity, mechanism_name)
        if mod:get("debug_mode") ~= true then
            return
        end

        local player_unit = _player_unit()
        local player_state = _safe_player_character_state_name(player_unit)

        local signature = string_format(
            "%s|%s|%s|%s|%s",
            tostring(reason),
            tostring(mission_name),
            tostring(activity),
            tostring(mechanism_name),
            tostring(player_state)
        )

        if signature == mod._last_block_signature then
            return
        end

        mod._last_block_signature = signature
        mod:info(string_format(
            "Radar blocked | reason=%s mission=%s activity=%s mechanism=%s gameplay_t=%s player_state=%s",
            tostring(reason),
            tostring(mission_name),
            tostring(activity),
            tostring(mechanism_name),
            tostring(gameplay_t),
            tostring(player_state)
        ))
    end

    --- Returns whether a UI view currently owns the input, such as a menu or the chat.
    local function _is_ui_input_active()
        local managers = Managers
        local ui_manager = managers and managers.ui
        local using_input = ui_manager and ui_manager.using_input

        return using_input and using_input(ui_manager, true) == true
    end

    --- Returns whether radar keybinds may act; not while UI input is active or outside an allowed mission.
    local function _is_radar_keybind_runtime_allowed()
        return not _is_ui_input_active()
            and mod.is_radar_runtime_game_mode_allowed
            and mod:is_radar_runtime_game_mode_allowed()
    end

    --- Runs one radar update; the entry point of every scan.
    -- Called from the `StateGameplay.update` hook and from `mod.update`, and runs at most once
    -- per gameplay time. With the radar disabled (and overview off) it clears the outputs and
    -- returns. While the runtime is not allowed, which includes having no usable Radar player,
    -- it also drops the tracked units and closes overview. When the Radar player's source
    -- changes (another player, unit or mode) the tracked units and the enemy threat states are
    -- dropped and every scan tier runs in this update, so nothing found around the previous source
    -- is kept, and the collection reads every drawn enemy's threat against the new source; overview
    -- stays open. Otherwise the snapshot is refreshed every frame, the drawn enemies' threat states
    -- are read again when that pass is due, and when the scan is due the scans run in a fixed order
    -- for their tier, followed by pruning, target collection, highlight collection, the outline
    -- sync and the final snapshot.
    -- While profiling, the update, the threat pass and each scan tier are timed without changing
    -- the scan order.
    -- ?number: t time passed by the caller, used when no gameplay time is available
    local function _update_internal(t)
        local profile_start = _profiling_enabled and _profile_mark() or nil

        if mod:get("enable_radar") == false and not mod:is_overview_mode_active() then
            _reset_runtime_output_tables()

            if profile_start then
                _profile_count("update_disabled")
            end

            return
        end

        local allowed, reason, gameplay_t, mission_name, activity, mechanism_name = _get_runtime_state()
        local scan_clock = gameplay_t or t or 0

        if mod._last_update_t and scan_clock and scan_clock == mod._last_update_t then
            if profile_start then
                _profile_count("update_duplicate")
            end

            return
        end
        mod._last_update_t = scan_clock

        if not allowed then
            _reset_tracked_units_table()

            if mod:is_overview_mode_active() then
                mod:set_overview_mode_active(false)
            end

            _reset_runtime_output_tables()
            _debug_log_block(reason, gameplay_t, mission_name, activity, mechanism_name)

            if profile_start then
                _profile_count("update_blocked")
            end

            return
        end

        local radar_player_revision = _radar_player().revision

        if radar_player_revision ~= mod._radar_player_revision then
            mod._radar_player_revision = radar_player_revision
            _reset_tracked_units_table()
            table_clear(_enemy_threat_state_by_unit)
            _enemy_threat_source_id = nil
            mod._next_scan_t = 0
            mod._next_droppable_scan_t = 0
            mod._next_static_scan_t = 0
            mod._next_enemy_threat_t = scan_clock + ENEMY_THREAT_REFRESH_INTERVAL
        end

        mod._last_block_signature = nil
        mod._radar_snapshot = _write_radar_snapshot()

        local profile_mark = profile_start and _profile_lap("update_runtime", profile_start)

        if scan_clock >= (mod._next_enemy_threat_t or 0) then
            mod._next_enemy_threat_t = scan_clock + ENEMY_THREAT_REFRESH_INTERVAL
            _refresh_enemy_threat_states()

            if profile_mark then
                profile_mark = _profile_lap("update_threat", profile_mark)
            end
        end

        if scan_clock < (mod._next_scan_t or 0) then
            return
        end

        _current_overview_range_transition()

        local scan_interval = mod._overview_range_transition_active
            and OVERVIEW_RANGE_TRANSITION_SCAN_INTERVAL
            or SCAN_INTERVAL_BY_RATE[mod:get("radar_scan_rate")]
            or SCAN_INTERVAL

        mod._next_scan_t = scan_clock + scan_interval

        local droppable_scan_due = scan_clock >= (mod._next_droppable_scan_t or 0)

        if droppable_scan_due then
            mod._next_droppable_scan_t = scan_clock + DROPPABLE_SCAN_INTERVAL
        end

        local static_scan_due = scan_clock >= (mod._next_static_scan_t or 0)

        if static_scan_due then
            mod._next_static_scan_t = scan_clock + STATIC_SCAN_INTERVAL
        end

        local scan_start_time = mod:get("debug_mode") == true and os_clock and os_clock() or nil

        if droppable_scan_due then
            _sync_expedition_item_state()
            _scan_interactees()
        end

        if profile_mark then
            profile_mark = _profile_phase("droppable", profile_mark)
        end

        if static_scan_due then
            _scan_chests()
        end

        if profile_mark then
            profile_mark = _profile_phase("static", profile_mark)
        end

        _scan_minions()

        if profile_mark then
            profile_mark = _profile_phase("moving", profile_mark)
        end

        if static_scan_due then
            _scan_destructibles()
            _scan_hazard_props()
        end

        if profile_mark then
            profile_mark = _profile_phase("static", profile_mark)
        end

        if droppable_scan_due then
            _scan_smart_tag_targets()
            _sync_martyr_skull_riddle_solve_state()
            _debug_log_martyr_skull_door_candidates()
        end

        if profile_mark then
            profile_mark = _profile_phase("droppable", profile_mark)
        end

        _refresh_player_units()

        if profile_mark then
            profile_mark = _profile_phase("moving", profile_mark)
        end

        if droppable_scan_due then
            mod._tracked_points = {}
            _scan_expedition_objectives()
            _scan_martyr_skull_riddle_coordinate_fallbacks()
            _scan_player_tag_points()
            _scan_respawn_rewind_markers()
            _scan_safe_route_markers()
            _scan_saints_grudge_shrines()
            _scan_pox_gas()
            _scan_hazard_patches()
        end

        _scan_hazard_zones(droppable_scan_due)
        _scan_electric_floors()

        if profile_mark then
            profile_mark = _profile_phase("droppable", profile_mark)
        end

        _prune_units(droppable_scan_due)

        mod._radar_targets = _collect_radar_targets()
        _scan_improved_deployables(mod._radar_targets, droppable_scan_due)
        mod._screen_highlight_targets = _collect_screen_highlight_targets()
        _sync_highlight_outlines()
        mod._radar_snapshot = _write_radar_snapshot()

        if scan_start_time then
            mod._last_scan_cost_ms = (os_clock() - scan_start_time) * 1000
        end

        if profile_mark then
            _profile_finish_scan(profile_start, profile_mark, droppable_scan_due, static_scan_due)
        end

        _debug_log_scan()
        _capture_liquid_areas()
    end

    -- ----------------------------------------------------------------------------
    -- Mission lifecycle
    -- ----------------------------------------------------------------------------

    --- Resets all tracking, scan scheduling, overview and feature module state for a new mission.
    -- Also clears the Radar player, resets the Strikemap integration and rebuilds the input
    -- capture.
    local function _reset_runtime_state()
        mod._screen_highlight_targets = {}
        mod._unclustered_radar_targets = {}
        mod._highlight_source_radar_targets = {}
        mod._next_scan_t = 0
        mod._next_droppable_scan_t = 0
        mod._next_static_scan_t = 0
        mod._next_enemy_threat_t = 0
        mod._last_scan_cost_ms = nil
        _invalidate_runtime_state_cache()
        _reset_radar_player()
        mod._radar_player_revision = nil
        table_clear(_enemy_threat_state_by_unit)
        _enemy_threat_source_id = nil
        _enemy_threat_enabled = nil
        mod._tracked_units = {}
        mod._tracked_points = {}
        mod._logged_units = {}
        mod._radar_targets = {}
        mod._radar_snapshot = nil
        mod._radar_target_pool = {}
        mod._radar_player_unit_by_player = {}
        mod._last_update_t = nil
        mod._last_scan_signature = nil
        mod._last_block_signature = nil
        mod._last_state_gameplay = nil
        _reset_dark_rites_marker_scan_cache()
        _reset_saints_grudge_shrine_state()
        _reset_destroyed_idol_state()
        _reset_martyr_skull_riddle_state()
        _reset_mission_objective_marker_state()
        _reset_expedition_runtime_state()
        _reset_respawn_rewind_state()
        _reset_safe_route_state()
        _reset_pox_gas_state()
        _reset_liquid_area_state()
        _reset_hazard_patch_state()
        _reset_hazard_zone_state()
        _reset_electric_floor_state()
        _reset_improved_deployable_state()
        _reset_highlight_outlines()
        mod._overview_mode_active = false
        mod._overview_zoom_range = _normalize_overview_zoom_range(mod:get("overview_zoom_range"))
        mod._overview_capture_actions = mod._overview_capture_actions or {}
        mod._overview_range_transition_active = false
        mod._overview_range_transition_start_t = nil
        mod._overview_range_transition_from = nil
        mod._overview_range_transition_to = nil
        mod._normal_radar_zoom_modifier_t = nil
        mod._normal_radar_zoom_indicator_t = nil
        mod._last_radar_unclustered_marker_count = 0
        mod._last_radar_candidate_marker_count = 0
        mod._last_radar_active_marker_count = 0
        mod._last_radar_marker_capped = false
        mod._overview_marker_high_raw = 0
        mod._overview_marker_high_candidates = 0
        mod._overview_marker_high_active = 0
        mod._overview_marker_high_drawn = 0
        mod._last_overview_marker_debug_signature = nil

        if mod.reset_strikemap_integration then
            mod:reset_strikemap_integration()
        end

        _refresh_overview_input_capture()
    end

    --- DMF callback for game state changes.
    -- Entering `GameplayStateRun` starts the radar with an immediate scan, a warm target pool
    -- and, while profiling, a new profile window. Leaving it, or entering a loading, menu, title
    -- or gameplay init state, resets all runtime state so nothing carries into the next mission.
    -- string: status `enter` or `exit`
    -- string: state_name game state class name
    mod.on_game_state_changed = function(status, state_name)
        if status == "enter" and state_name == "GameplayStateRun" then
            mod._gameplay_run = true
            _warm_radar_target_pool(512)
            mod._next_scan_t = 0
            mod._next_droppable_scan_t = 0
            mod._next_static_scan_t = 0
            mod._next_enemy_threat_t = 0
            mod._last_update_t = nil
            _invalidate_runtime_state_cache()

            if _profiling_enabled then
                _reset_profile_window()
            end

            return
        end

        if status == "exit" and state_name == "GameplayStateRun" then
            mod._gameplay_run = false
            _reset_runtime_state()
            return
        end

        if status == "enter" and (
                state_name == "StateLoading" or
                state_name == "StateMainMenu" or
                state_name == "StateTitle" or
                state_name == "StateGameplay" or
                state_name == "GameplayStateInit"
            ) then
            mod._gameplay_run = false
            _reset_runtime_state()
        end
    end

    -- ----------------------------------------------------------------------------
    -- Public interface
    -- ----------------------------------------------------------------------------

    --- Returns whether the centred overview radar is open.
    -- treturn: bool
    function mod:is_overview_mode_active()
        return self._overview_mode_active == true
    end

    --- Returns the overview zoom range in metres, read from the setting on first use.
    -- treturn: int
    function mod:get_overview_zoom_range()
        local value = self._overview_zoom_range

        if value == nil then
            value = _normalize_overview_zoom_range(self:get("overview_zoom_range"))
            self._overview_zoom_range = value
        end

        return _normalize_overview_zoom_range(value)
    end

    --- Sets the overview zoom range, animating the change while overview mode is open.
    -- param: value range in metres
    -- ?bool: persist save the range to the setting unless false
    -- treturn: int normalised range
    function mod:set_overview_zoom_range(value, persist)
        local normalized = _normalize_overview_zoom_range(value)
        local previous_range = self:get_overview_zoom_range()
        local transition_range = _current_overview_range_transition()

        self._overview_zoom_range = normalized

        if persist ~= false then
            self:set("overview_zoom_range", normalized)
        end

        if self:is_overview_mode_active() then
            _start_overview_range_transition(transition_range or previous_range, normalized)
        end

        return normalized
    end

    --- Returns whether the zoom modifier is held (or was pressed within the grace period) for the normal radar.
    -- The key is checked before whether radar keybinds may act, which reads the game mode; the
    -- input hook asks this for every scroll read, and the key is rarely held.
    -- treturn: bool
    function mod:is_normal_radar_zoom_modifier_active()
        if self:is_overview_mode_active() then
            return false
        end

        if not _radar_zoom_modifier_binding_held() then
            local last_t = self._normal_radar_zoom_modifier_t

            if not last_t then
                return false
            end

            local now = _safe_gameplay_time() or 0

            if now - last_t > NORMAL_RADAR_ZOOM_MODIFIER_GRACE then
                return false
            end
        end

        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        return true
    end

    --- Saves a normal radar range, shows the zoom factor indicator and requests an immediate scan.
    -- param: value range in metres
    -- treturn: int normalised range
    function mod:set_normal_radar_zoom_range(value)
        local normalized = _normalize_normal_radar_zoom_range(value)

        self:set("radar_range", normalized)
        self._normal_radar_zoom_indicator_t = _safe_gameplay_time() or 0
        self._next_scan_t = 0

        return normalized
    end

    --- Handles the zoom reset key.
    -- In overview mode zooms to fit the targets; on the normal radar, while the modifier is
    -- held, zooms to the closest range.
    -- treturn: int|bool new range, or false when nothing was done
    function mod:reset_radar_zoom()
        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        if self:is_overview_mode_active() then
            return self:set_overview_zoom_range(_overview_reset_zoom_range())
        end

        if not self:is_normal_radar_zoom_modifier_active() then
            return false
        end

        return self:set_normal_radar_zoom_range(NORMAL_RADAR_RESET_ZOOM_RANGE)
    end

    --- Opens or closes overview mode, animating between the normal and overview ranges.
    -- Opening is refused while radar keybinds are not allowed.
    -- bool: active whether overview mode should be open
    -- treturn: bool resulting state
    function mod:set_overview_mode_active(active)
        local is_active = active == true

        if is_active and not _is_radar_keybind_runtime_allowed() then
            return false
        end

        if self._overview_mode_active == is_active then
            return is_active
        end

        local transition_range = _current_overview_range_transition()
        local current_range = transition_range
            or (self._overview_mode_active and self:get_overview_zoom_range() or self:get_configured_radar_range())
        local target_range = is_active and self:get_overview_zoom_range() or self:get_configured_radar_range()

        self._overview_mode_active = is_active
        self._overview_zoom_range = self:get_overview_zoom_range()

        if is_active then
            self._overview_marker_high_raw = 0
            self._overview_marker_high_candidates = 0
            self._overview_marker_high_active = 0
            self._overview_marker_high_drawn = 0
            self._last_overview_marker_debug_signature = nil
            _start_overview_range_transition(current_range, target_range)
        else
            self._overview_range_transition_active = false
            self._overview_range_transition_start_t = nil
            self._overview_range_transition_from = nil
            self._overview_range_transition_to = nil
            self._next_scan_t = 0
        end

        _refresh_overview_input_capture()

        if self:get("debug_mode") == true then
            self:notify(
                "Radar overview %s (%dm)",
                is_active and "enabled" or "disabled",
                self:get_overview_zoom_range()
            )
        end

        return is_active
    end

    --- Zooms the overview radar one step in or out.
    -- ?string: direction `in` or `out`
    -- treturn: int|bool new range, or false when overview mode is closed or keybinds are not allowed
    function mod:adjust_overview_zoom(direction)
        if not self:is_overview_mode_active() then
            return false
        end

        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        local current_range = self:get_overview_zoom_range()
        local new_range = current_range

        if direction == "in" then
            new_range = current_range - OVERVIEW_MIN_ZOOM_RANGE
        elseif direction == "out" then
            new_range = current_range + OVERVIEW_MIN_ZOOM_RANGE
        end

        return self:set_overview_zoom_range(new_range)
    end

    --- Zooms the normal radar one range step in or out while the zoom modifier is held.
    -- ?string: direction `in` or `out`
    -- treturn: int|bool new range, or false when nothing was done
    function mod:adjust_normal_radar_zoom(direction)
        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        if not self:is_normal_radar_zoom_modifier_active() then
            return false
        end

        local current_range = self:get_configured_radar_range()
        local new_range = _next_normal_radar_zoom_range(current_range, direction)

        return self:set_normal_radar_zoom_range(new_range)
    end

    --- Zooms whichever radar is showing.
    -- ?string: direction `in` or `out`
    -- treturn: int|bool new range, or false when nothing was done
    function mod:adjust_radar_zoom(direction)
        if self:is_overview_mode_active() then
            return self:adjust_overview_zoom(direction)
        end

        return self:adjust_normal_radar_zoom(direction)
    end

    --- Returns whether a game input action must be swallowed because a zoom key uses it.
    -- Only scroll actions bound to a zoom keybind are captured, and only while overview mode is
    -- open or the zoom modifier is held.
    -- ?string: action_name game input action
    -- treturn: bool
    function mod:should_capture_overview_input_action(action_name)
        if action_name == nil then
            return false
        end

        local capture_actions = self._overview_capture_actions

        if capture_actions == nil then
            _refresh_overview_input_capture()
            capture_actions = self._overview_capture_actions
        end

        if capture_actions[tostring(action_name)] ~= true then
            return false
        end

        if not (self:is_overview_mode_active() or self:is_normal_radar_zoom_modifier_active()) then
            return false
        end

        return _is_radar_keybind_runtime_allowed()
    end

    --- Returns the radar snapshot the HUD element draws this frame.
    -- treturn: ?tab
    function mod:get_radar_snapshot()
        return self._radar_snapshot
    end

    --- Returns whether only enemies a player tagged are shown.
    -- treturn: bool
    function mod:get_show_only_tagged_enemies()
        return self:get("show_only_tagged_enemies") == true
    end

    --- Returns whether enemies outlined by a supported ability are shown regardless of the tag filter and range.
    -- treturn: bool
    function mod:get_show_ability_marked_enemies()
        return self:get("show_ability_marked_enemies") == true
    end

    --- Returns whether only items a player tagged are shown.
    -- treturn: bool
    function mod:get_show_only_tagged_items()
        return self:get("show_only_tagged_items") == true
    end

    --- Returns whether the HUD element should draw the radar this frame.
    -- Only the radar's own switch and the runtime state decide; the runtime state includes
    -- whether the Radar player is usable, so a usable spectated teammate is drawn too.
    -- treturn: bool
    function mod:should_draw_radar()
        if self:get("enable_radar") == false and not self:is_overview_mode_active() then
            return false
        end

        return _is_allowed_runtime()
    end

    --- Returns the configured radar size in UI pixels, clamped to 100 to 1200.
    -- treturn: int
    function mod:get_configured_radar_size()
        local value = tonumber(self:get("radar_size")) or 220

        if value < 100 then
            value = 100
        elseif value > 1200 then
            value = 1200
        end

        return math_floor(value + 0.5)
    end

    --- Returns the size of the radar currently shown, the overview size while overview mode is open.
    -- treturn: int
    function mod:get_radar_size()
        if self:is_overview_mode_active() then
            return _overview_max_radar_size()
        end

        return self:get_configured_radar_size()
    end

    --- Returns the configured normal radar range in metres.
    -- treturn: int
    function mod:get_configured_radar_range()
        return _normalize_normal_radar_zoom_range(self:get("radar_range") or 40)
    end

    --- Returns the range the radar is drawn at, following a running overview zoom transition.
    -- treturn: number
    function mod:get_radar_range()
        if self:is_overview_mode_active() then
            return _current_overview_range_transition() or self:get_overview_zoom_range()
        end

        return self:get_configured_radar_range()
    end

    --- Returns the range targets are collected within.
    -- Overview mode collects every target except during a zoom transition. Also advances the
    -- transition state.
    -- treturn: number
    function mod:get_radar_collection_range()
        if self:is_overview_mode_active() then
            local transition_range = _current_overview_range_transition()

            if transition_range then
                return transition_range
            end

            return math_huge
        end

        _current_overview_range_transition()

        return self:get_radar_range()
    end

    --- Formats the zoom factor of a normal radar range, such as `1.0x` or `1.75x`.
    -- treturn: string
    function mod:get_normal_radar_zoom_factor_text(range)
        local hundredths = _normal_radar_zoom_factor_hundredths(range)
        local factor = hundredths / 100

        if hundredths % 10 == 0 then
            return string_format("%.1fx", factor)
        end

        return string_format("%.2fx", factor)
    end

    --- Returns the zoom factor indicator to show after a normal radar zoom, fading out towards the end.
    -- treturn: ?string zoom factor text, nil when no indicator is showing
    -- treturn: ?number alpha scale
    function mod:get_normal_radar_zoom_indicator()
        if self:is_overview_mode_active() then
            return nil, nil
        end

        local start_t = self._normal_radar_zoom_indicator_t

        if not start_t then
            return nil, nil
        end

        local now = _safe_gameplay_time() or start_t
        local elapsed = now - start_t

        if elapsed < 0 or elapsed > NORMAL_RADAR_ZOOM_INDICATOR_DURATION then
            self._normal_radar_zoom_indicator_t = nil

            return nil, nil
        end

        local fade_start = NORMAL_RADAR_ZOOM_INDICATOR_DURATION * 0.7
        local alpha_scale = 1

        if elapsed > fade_start then
            alpha_scale = (NORMAL_RADAR_ZOOM_INDICATOR_DURATION - elapsed)
                / (NORMAL_RADAR_ZOOM_INDICATOR_DURATION - fade_start)
        end

        return self:get_normal_radar_zoom_factor_text(self:get_configured_radar_range()), alpha_scale
    end

    --- Logs overview marker counts and their highs in debug mode whenever they change, to verify the marker limits.
    function mod:log_overview_marker_draw_counts(collected_count, drawn_count, configured_cap, widget_cap, center_dot_drawn)
        if self:get("debug_mode") ~= true or not self:is_overview_mode_active() then
            return
        end

        local raw_count = tonumber(self._last_radar_unclustered_marker_count) or tonumber(collected_count) or 0
        local candidate_count = tonumber(self._last_radar_candidate_marker_count) or tonumber(collected_count) or 0
        local active_count = tonumber(self._last_radar_active_marker_count) or tonumber(collected_count) or 0
        local draw_count = tonumber(drawn_count) or 0
        local marker_cap = tonumber(configured_cap) or self:get_max_radar_markers()
        local pool_cap = tonumber(widget_cap) or marker_cap
        local capped = self._last_radar_marker_capped == true
        local center_dot = center_dot_drawn == true
        local widget_count = draw_count + (center_dot and 1 or 0)
        local limit_ok = active_count <= marker_cap and widget_count <= pool_cap

        self._overview_marker_high_raw = math_max(tonumber(self._overview_marker_high_raw) or 0, raw_count)
        self._overview_marker_high_candidates = math_max(tonumber(self._overview_marker_high_candidates) or 0,
            candidate_count)
        self._overview_marker_high_active = math_max(tonumber(self._overview_marker_high_active) or 0, active_count)
        self._overview_marker_high_drawn = math_max(tonumber(self._overview_marker_high_drawn) or 0, draw_count)

        local signature = table_concat({
            tostring(raw_count),
            tostring(candidate_count),
            tostring(active_count),
            tostring(draw_count),
            tostring(marker_cap),
            tostring(pool_cap),
            tostring(capped),
            tostring(center_dot),
            tostring(widget_count),
            tostring(limit_ok),
            tostring(self._overview_marker_high_raw),
            tostring(self._overview_marker_high_candidates),
            tostring(self._overview_marker_high_active),
            tostring(self._overview_marker_high_drawn),
        }, "|")

        if signature == self._last_overview_marker_debug_signature then
            return
        end

        self._last_overview_marker_debug_signature = signature
        self:info(string_format(
            "Radar overview markers | raw=%d candidates=%d active=%d drawn=%d widgets=%d cap=%d widget_cap=%d capped=%s center_dot=%s limit_ok=%s high_raw=%d high_candidates=%d high_active=%d high_drawn=%d",
            raw_count,
            candidate_count,
            active_count,
            draw_count,
            widget_count,
            marker_cap,
            pool_cap,
            tostring(capped),
            tostring(center_dot),
            tostring(limit_ok),
            self._overview_marker_high_raw,
            self._overview_marker_high_candidates,
            self._overview_marker_high_active,
            self._overview_marker_high_drawn
        ))
    end

    --- Returns the marker limit of the radar currently shown (10 to 200, or the overview limit).
    -- treturn: int
    function mod:get_max_radar_markers()
        if self:is_overview_mode_active() then
            return self:get_overview_max_radar_markers()
        end

        local value = tonumber(self:get("max_radar_markers")) or 64

        if value < 10 then
            value = 10
        elseif value > 200 then
            value = 200
        end

        return math_floor(value)
    end

    --- Returns the overview marker limit, clamped to 100 to `OVERVIEW_RADAR_MARKER_LIMIT`.
    -- treturn: int
    function mod:get_overview_max_radar_markers()
        local value = tonumber(self:get("overview_max_radar_markers")) or OVERVIEW_RADAR_MARKER_LIMIT

        if value < 100 then
            value = 100
        elseif value > OVERVIEW_RADAR_MARKER_LIMIT then
            value = OVERVIEW_RADAR_MARKER_LIMIT
        end

        return math_floor(value)
    end

    --- Returns the boss marker range mode.
    -- treturn: string `normal` or `infinite`
    function mod:get_boss_marker_range_mode()
        local value = tostring(self:get("boss_marker_range_mode") or "normal")

        if value ~= "infinite" then
            value = "normal"
        end

        return value
    end

    --- Returns the horizontal distance in metres within which vertical arrows are shown (25 to 100).
    -- treturn: number
    function mod:get_item_vertical_arrow_threshold()
        local value = tonumber(self:get("item_vertical_arrow_threshold")) or 25

        if value < 25 then
            value = 25
        elseif value > 100 then
            value = 100
        end

        return value
    end

    --- Returns the height difference in metres from which targets are hidden as being on another floor (8 to 50).
    -- treturn: number
    function mod:get_item_vertical_hide_threshold()
        local value = tonumber(self:get("item_vertical_hide_threshold")) or 12

        if value < 8 then
            value = 8
        elseif value > 50 then
            value = 50
        end

        return value
    end

    --- Returns the shared elevation fade curve.
    -- Heights are metres of height difference, clamped to 0 to 50, and the minimum opacity is a
    -- percentage clamped to 0 to 100; a missing or non-finite value takes its default (2 m, 8 m,
    -- 35 %). A fade end at or below the fade start is kept as it is, which makes the fade a step.
    -- treturn: number fade start, the height up to which markers keep their opacity
    -- treturn: number fade end, the height from which the minimum applies
    -- treturn: number minimum share of the opacity, 0 to 1
    function mod:get_elevation_fade_curve()
        local fade_start = tonumber(self:get("elevation_fade_start"))
        local fade_end = tonumber(self:get("elevation_fade_end"))
        local min_opacity = tonumber(self:get("elevation_fade_min_percent"))

        if not _is_finite_number(fade_start) then
            fade_start = 2
        else
            fade_start = math_max(0, math_min(50, fade_start))
        end

        if not _is_finite_number(fade_end) then
            fade_end = 8
        else
            fade_end = math_max(0, math_min(50, fade_end))
        end

        if not _is_finite_number(min_opacity) then
            min_opacity = 35
        else
            min_opacity = math_max(0, math_min(100, min_opacity))
        end

        return fade_start, fade_end, min_opacity / 100
    end

    --- Returns the radar style.
    -- treturn: string `square`, `circle` or `auspex`
    function mod:get_radar_style()
        local value = tostring(self:get("radar_style") or "square")

        if value ~= "circle" and value ~= "auspex" then
            value = "square"
        end

        return value
    end

    --- Returns the radar outline style.
    -- treturn: string `solid`, `dotted` or `off`
    function mod:get_radar_outline()
        local value = tostring(self:get("radar_outline") or "solid")

        if value ~= "solid" and value ~= "dotted" and value ~= "off" then
            value = "solid"
        end

        return value
    end

    --- Returns the map geometry source, honouring the two toggles it replaced when it is unset.
    -- treturn: string `off`, `live`, `strikemap` or `auto`
    function mod:get_map_geometry_source()
        local value = self:get("map_geometry_source")

        if value == nil then
            if self:get("use_strikemap_geometry") == true then
                value = "strikemap"
            elseif self:get("show_navmesh") == true then
                value = "live"
            end
        end

        if value ~= "live" and value ~= "strikemap" and value ~= "auto" then
            value = "off"
        end

        return value
    end

    --- Returns the radar guide style.
    -- treturn: string `crosshair`, `view_guides`, `range_rings`, `auspex_background` or `off`
    function mod:get_radar_guides()
        local value = tostring(self:get("radar_guides") or "crosshair")

        if value ~= "crosshair" and value ~= "view_guides" and value ~= "range_rings"
            and value ~= "auspex_background" and value ~= "off" then
            value = "crosshair"
        end

        return value
    end

    --- Returns how many UI pixels one radar move keypress nudges the radar (1 to 200).
    -- treturn: int
    function mod:get_radar_move_step()
        local value = tonumber(self:get("radar_move_step")) or DEFAULT_RADAR_MOVE_STEP

        if value < 1 then
            value = 1
        elseif value > 200 then
            value = 200
        end

        return math_floor(value)
    end

    --- Returns the screen corner the radar position is measured from.
    -- treturn: string `top_left`, `top_right`, `bottom_left` or `bottom_right`
    function mod:get_radar_anchor()
        return _normalize_radar_anchor(self:get("radar_anchor"))
    end

    --- Returns whether the radar may be placed partly off screen.
    -- treturn: bool
    function mod:is_radar_position_unrestricted()
        return self:get("unrestricted_radar_position") == true
    end

    --- Returns the saved horizontal offset from the anchor corner, clamped to the screen unless unrestricted.
    -- ?number: size radar size, the configured size when nil
    -- treturn: int
    function mod:get_radar_offset_x(size)
        local radar_size = tonumber(size) or self:get_configured_radar_size()
        local max_x = _get_radar_position_bounds(radar_size)
        local value = self:get("radar_pos_x")

        return _resolve_radar_position_value(
            value,
            DEFAULT_RADAR_POS_X,
            0,
            max_x,
            self:is_radar_position_unrestricted()
        )
    end

    --- Returns the saved vertical offset from the anchor corner, clamped to the screen unless unrestricted.
    -- ?number: size radar size, the configured size when nil
    -- treturn: int
    function mod:get_radar_offset_y(size)
        local radar_size = tonumber(size) or self:get_configured_radar_size()
        local _, max_y = _get_radar_position_bounds(radar_size)
        local value = self:get("radar_pos_y")

        return _resolve_radar_position_value(
            value,
            DEFAULT_RADAR_POS_Y,
            0,
            max_y,
            self:is_radar_position_unrestricted()
        )
    end

    --- Returns the left edge of the radar currently shown.
    -- ?number: size radar size, the current size when nil
    -- treturn: int
    function mod:get_radar_pos_x(size)
        local radar_size = tonumber(size) or self:get_radar_size()

        if self:is_overview_mode_active() then
            local x = _overview_radar_origin(radar_size)

            return x
        end

        local x = _configured_radar_origin(radar_size)

        return x
    end

    --- Returns the top edge of the radar currently shown.
    -- ?number: size radar size, the current size when nil
    -- treturn: int
    function mod:get_radar_pos_y(size)
        local radar_size = tonumber(size) or self:get_radar_size()

        if self:is_overview_mode_active() then
            local _, y = _overview_radar_origin(radar_size)

            return y
        end

        local _, y = _configured_radar_origin(radar_size)

        return y
    end

    --- Returns whether nearby highlight markers or outlines are enabled for any settings group.
    -- treturn: bool
    function mod:has_any_nearby_highlight_enabled()
        for _, setting_id in pairs(NEARBY_HIGHLIGHT_SETTING_BY_GROUP) do
            local mode = self:get(setting_id)

            if mode == "highlight" or mode == "outline" then
                return true
            end
        end

        return false
    end

    --- Returns whether nearby highlights are hidden instead of dimmed while level geometry hides their target.
    -- treturn: bool
    function mod:is_nearby_highlight_visible_only()
        return self:get("nearby_highlight_visible_only") == true
    end

    --- Returns the distance in metres within which nearby highlights are drawn (5 to 20).
    -- treturn: number
    function mod:get_nearby_highlight_range()
        local value = tonumber(self:get("highlight_distance")) or 10

        if value < 5 then
            value = 5
        elseif value > 20 then
            value = 20
        end

        return value
    end

    --- Returns whether nearby highlight distance text is drawn on screen.
    -- treturn: bool
    function mod:show_nearby_highlight_distance_text_on_screen()
        local value = self:get("nearby_highlight_distance_text")

        return value == true or value == "screen" or value == "both"
    end

    --- Returns the nearby highlight bracket thickness override in pixels, 0 for the default.
    -- treturn: int
    function mod:get_nearby_highlight_thickness()
        local value = tonumber(self:get("nearby_highlight_thickness")) or 0

        if value < 0 then
            value = 0
        elseif value > 6 then
            value = 6
        end

        return math_floor(value + 0.5)
    end

    --- Returns the nearby highlight colour of a kind, or its default before the colour runtime exists.
    -- treturn: tab ARGB colour array
    function mod:get_nearby_highlight_color(kind)
        if self.get_highlight_color then
            return self:get_highlight_color(kind)
        end

        return _copy_color_array(NEARBY_OUTLINE_COLOR_BY_KIND[kind]) or DEFAULT_COLOR_ARRAY_WHITE
    end

    --- Returns whether an enabled kind shows distance text with its nearby highlight on the radar.
    -- treturn: bool
    function mod:is_nearby_highlight_distance_text_enabled_for_kind(kind)
        if not kind or not _kind_enabled(kind) then
            return false
        end

        local group_name = self:get_marker_scale_group(kind)
        local setting_id = group_name and NEARBY_HIGHLIGHT_DISTANCE_TEXT_SETTING_BY_GROUP[group_name] or nil

        if not setting_id then
            return false
        end

        return self:get(setting_id) == true
    end

    --- Returns whether an enabled, non-excluded kind gets a nearby highlight marker or outline.
    -- treturn: bool
    function mod:is_nearby_highlight_enabled_for_kind(kind)
        if not kind or not _kind_enabled(kind) then
            return false
        end

        if NEARBY_HIGHLIGHT_EXCLUDED_KINDS[kind] then
            return false
        end

        local group_name = self:get_marker_scale_group(kind)
        local setting_id = group_name and NEARBY_HIGHLIGHT_SETTING_BY_GROUP[group_name] or nil

        if not setting_id then
            return false
        end

        local mode = self:get(setting_id)

        return mode == "highlight" or mode == "outline"
    end

    --- Saves radar offsets from the anchor corner; either may be nil to keep it.
    -- param: x horizontal offset
    -- param: y vertical offset
    -- treturn: int resulting left edge
    -- treturn: int resulting top edge
    function mod:set_radar_position(x, y)
        local radar_size = self:get_configured_radar_size()
        local max_x, max_y = _get_radar_position_bounds(radar_size)
        local unrestricted = self:is_radar_position_unrestricted()
        local offset_x = self:get_radar_offset_x(radar_size)
        local offset_y = self:get_radar_offset_y(radar_size)

        if x ~= nil then
            offset_x = _resolve_radar_position_value(x, DEFAULT_RADAR_POS_X, 0, max_x, unrestricted)
            self:set("radar_pos_x", offset_x)
        end

        if y ~= nil then
            offset_y = _resolve_radar_position_value(y, DEFAULT_RADAR_POS_Y, 0, max_y, unrestricted)
            self:set("radar_pos_y", offset_y)
        end

        local anchor = self:get_radar_anchor()
        local resolved_x, resolved_y = _get_radar_origin_from_offsets(anchor, offset_x, offset_y, radar_size)

        local debug_mode = mod:get("debug_mode") == true

        if debug_mode then
            self:notify(
                "Radar anchor %s | offset X %d | offset Y %d | origin X %d | origin Y %d",
                anchor,
                offset_x,
                offset_y,
                resolved_x,
                resolved_y
            )
        end

        return resolved_x, resolved_y
    end

    --- Places the radar's top-left corner at a screen position, saved as offsets from the anchor corner.
    -- param: x left edge
    -- param: y top edge
    -- treturn: int resulting left edge
    -- treturn: int resulting top edge
    function mod:set_radar_origin(x, y)
        local radar_size = self:get_configured_radar_size()
        local anchor = self:get_radar_anchor()
        local max_x, max_y = _get_radar_position_bounds(radar_size)
        local unrestricted = self:is_radar_position_unrestricted()

        local resolved_x = _resolve_radar_position_value(x, DEFAULT_RADAR_POS_X, 0, max_x, unrestricted)
        local resolved_y = _resolve_radar_position_value(y, DEFAULT_RADAR_POS_Y, 0, max_y, unrestricted)
        local offset_x, offset_y = _get_radar_offsets_from_origin(anchor, resolved_x, resolved_y, radar_size)

        offset_x = _resolve_radar_position_value(offset_x, DEFAULT_RADAR_POS_X, 0, max_x, unrestricted)
        offset_y = _resolve_radar_position_value(offset_y, DEFAULT_RADAR_POS_Y, 0, max_y, unrestricted)

        self:set("radar_pos_x", offset_x)
        self:set("radar_pos_y", offset_y)

        local debug_mode = mod:get("debug_mode") == true

        if debug_mode then
            self:notify(
                "Radar anchor %s | offset X %d | offset Y %d | origin X %d | origin Y %d",
                anchor,
                self:get_radar_offset_x(radar_size),
                self:get_radar_offset_y(radar_size),
                resolved_x,
                resolved_y
            )
        end

        return resolved_x, resolved_y
    end

    --- Changes the anchor corner.
    -- param: anchor new anchor, normalised
    -- ?bool: preserve_visual_position keep the radar where it is on screen instead of keeping the offsets
    -- treturn: int resulting left edge
    -- treturn: int resulting top edge
    function mod:set_radar_anchor(anchor, preserve_visual_position)
        local radar_size = self:get_configured_radar_size()
        local current_x, current_y = _configured_radar_origin(radar_size)
        local normalized_anchor = _normalize_radar_anchor(anchor)

        self:set("radar_anchor", normalized_anchor)

        if preserve_visual_position then
            return self:set_radar_origin(current_x, current_y)
        end

        return self:set_radar_position(self:get("radar_pos_x"), self:get("radar_pos_y"))
    end

    --- Moves the normal radar by a pixel offset; not while overview mode is open or keybinds are not allowed.
    -- treturn: int|bool resulting left edge, or false
    -- treturn: ?int resulting top edge
    function mod:nudge_radar(dx, dy)
        if self:is_overview_mode_active() then
            return false
        end

        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        local x, y = _configured_radar_origin()

        return self:set_radar_origin(x + (tonumber(dx) or 0), y + (tonumber(dy) or 0))
    end

    --- Saves whether the radar is enabled, clearing the published targets when it is disabled.
    -- bool: enabled
    -- treturn: bool
    function mod:set_radar_enabled(enabled)
        local is_enabled = enabled == true

        self:set("enable_radar", is_enabled)

        if not is_enabled then
            self._radar_targets = _reuse_or_new_table(self._radar_targets)
            self._screen_highlight_targets = _reuse_or_new_table(self._screen_highlight_targets)
            self._highlight_source_radar_targets = _reuse_or_new_table(self._highlight_source_radar_targets)
            self._unclustered_radar_targets = _reuse_or_new_table(self._unclustered_radar_targets)
            self._radar_snapshot = nil
        end

        local debug_mode = mod:get("debug_mode") == true

        if debug_mode then
            self:notify("Radar %s", is_enabled and "enabled" or "disabled")
        end

        return is_enabled
    end

    --- DMF keybind callback that toggles the radar.
    -- Like every keybind callback below, it does nothing and returns false while radar keybinds
    -- are not allowed (a UI view owns the input, or no allowed mission is running).
    function mod.toggle_radar_keybind(_)
        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        local current_value = mod:get("enable_radar") ~= false

        return mod:set_radar_enabled(not current_value)
    end

    --- DMF keybind callback that opens or closes overview mode.
    function mod.toggle_overview_keybind(_)
        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        return mod:set_overview_mode_active(not mod:is_overview_mode_active())
    end

    --- DMF keybind callback that records a zoom modifier press, which stays active for a short grace period.
    function mod.radar_zoom_modifier_keybind(_)
        if not _is_radar_keybind_runtime_allowed() then
            return false
        end

        mod._normal_radar_zoom_modifier_t = _safe_gameplay_time() or 0

        return true
    end

    --- DMF keybind callback that zooms the radar in.
    function mod.overview_zoom_in_keybind(_)
        return mod:adjust_radar_zoom("in")
    end

    --- DMF keybind callback that zooms the radar out.
    function mod.overview_zoom_out_keybind(_)
        return mod:adjust_radar_zoom("out")
    end

    --- DMF keybind callback that resets the radar zoom.
    function mod.radar_zoom_reset_keybind(_)
        return mod:reset_radar_zoom()
    end

    --- DMF keybind callback that nudges the radar left by the move step.
    function mod.move_radar_left(_)
        return mod:nudge_radar(-mod:get_radar_move_step(), 0)
    end

    --- DMF keybind callback that nudges the radar right.
    function mod.move_radar_right(_)
        return mod:nudge_radar(mod:get_radar_move_step(), 0)
    end

    --- DMF keybind callback that nudges the radar up.
    function mod.move_radar_up(_)
        return mod:nudge_radar(0, -mod:get_radar_move_step())
    end

    --- DMF keybind callback that nudges the radar down.
    function mod.move_radar_down(_)
        return mod:nudge_radar(0, mod:get_radar_move_step())
    end

    --- Returns the radar's top-left position, draw layer and radius.
    -- ?number: size radar size, the current size when nil
    -- treturn: int x
    -- treturn: int y
    -- treturn: int z
    -- treturn: number radius
    function mod:get_radar_origin(size)
        local radar_size = tonumber(size) or self:get_radar_size()
        local x = self:get_radar_pos_x(radar_size)
        local y = self:get_radar_pos_y(radar_size)
        local z = 200
        local radius = radar_size / 2

        return x, y, z, radius
    end

    --- Returns the horizontal direction a radar aligned to a rotation faces, for `project_target_to_radar`.
    -- It is the same for every marker of a draw, so the HUD reads it once per draw.
    -- param: player_rot rotation the radar is aligned to
    -- treturn: ?number x, nil when the rotation gives no direction (the radar is then north-up)
    -- treturn: ?number y
    function mod:radar_projection_forward(player_rot)
        return _safe_forward_xy(player_rot)
    end

    --- Projects a world position onto the radar, relative to the player and aligned to the view.
    -- Targets outside the range are dropped unless they ignore the range or overview mode is
    -- open, in which case they are pinned to the radar edge (circle or square).
    -- tab: player_pos player position
    -- ?number: forward_x x of the direction from `radar_projection_forward`; north-up when nil
    -- ?number: forward_y y of that direction
    -- tab: target_pos target position
    -- number: max_radius radar radius in UI pixels
    -- number: range radar range in metres
    -- ?bool: ignore_radar_range pin out-of-range targets to the edge instead of dropping them
    -- treturn: ?number x offset from the radar centre
    -- treturn: ?number y offset from the radar centre
    function mod:project_target_to_radar(player_pos, forward_x, forward_y, target_pos, max_radius, range,
                                         ignore_radar_range)
        if not player_pos or not target_pos then
            return nil, nil
        end

        range = tonumber(range) or 40
        max_radius = tonumber(max_radius) or 0
        if range <= 0 or max_radius <= 0 then
            return nil, nil
        end

        local dx = target_pos.x - player_pos.x
        local dy = target_pos.y - player_pos.y
        if not _is_finite_number(dx) or not _is_finite_number(dy) then
            return nil, nil
        end

        local distance_sq_horizontal = dx * dx + dy * dy
        if not _is_finite_number(distance_sq_horizontal) then
            return nil, nil
        end

        local outside_range = distance_sq_horizontal > range * range
        if outside_range and not ignore_radar_range and not self:is_overview_mode_active() then
            return nil, nil
        end

        local local_x = dx
        local local_y = dy

        if forward_x and forward_y then
            local right_x = forward_y
            local right_y = -forward_x

            local_x = dx * right_x + dy * right_y
            local_y = dx * forward_x + dy * forward_y
        end

        local radar_scale = max_radius / range
        local px = local_x * radar_scale
        local py = -local_y * radar_scale
        if not _is_finite_number(px) or not _is_finite_number(py) then
            return nil, nil
        end

        if outside_range then
            local radar_style = self.get_radar_style and self:get_radar_style() or "square"

            if radar_style == "circle" then
                local projected_distance = math_sqrt(px * px + py * py)
                if projected_distance > 0 then
                    local circle_scale = max_radius / projected_distance
                    px = px * circle_scale
                    py = py * circle_scale
                end
            else
                local max_component = math_max(math_abs(px), math_abs(py))
                if max_component > 0 then
                    local square_scale = max_radius / max_component
                    px = px * square_scale
                    py = py * square_scale
                end
            end
        end

        return px, py
    end

    --- Turns a target's horizontal heading into a direction on the radar.
    -- Uses the same view-aligned basis as `project_target_to_radar`, so a target moving along
    -- its heading moves on the radar along the returned direction; screen y grows downward.
    -- ?number: forward_x x of the direction from `radar_projection_forward`; north-up when nil
    -- ?number: forward_y y of that direction
    -- ?number: heading_x x of the target's normalised world heading
    -- ?number: heading_y y of that heading
    -- treturn: ?number x of the unit direction on the radar, nil without a heading
    -- treturn: ?number y of that direction
    function mod:project_heading_to_radar(forward_x, forward_y, heading_x, heading_y)
        if not _is_finite_number(heading_x) or not _is_finite_number(heading_y) then
            return nil, nil
        end

        if forward_x and forward_y then
            return heading_x * forward_y - heading_y * forward_x, -(heading_x * forward_x + heading_y * forward_y)
        end

        return heading_x, -heading_y
    end

    -- ----------------------------------------------------------------------------
    -- Hooks
    -- ----------------------------------------------------------------------------

    --- Returns the neutral value of an input action result (false, 0 or a zero vector).
    local function _neutralize_input_value(value)
        local value_type = type(value)

        if value_type == "boolean" then
            return false
        end

        if value_type == "number" then
            return 0
        end

        if value_type == "userdata" and Vector3 then
            return Vector3(0, 0, 0)
        end

        return value
    end

    --- Hook on `InputService` action reads that swallows scroll actions used by the zoom keys.
    -- Without it, scrolling to zoom would also switch weapons or scroll the tactical overlay.
    -- The game reads dozens of actions a frame through it, so an action outside the capture map
    -- returns before the capture check. Until the map is built, every read takes the check,
    -- which builds it. While profiling, every read is counted and each capture check timed.
    -- func: func original method
    -- tab: self input service
    -- string: action_name input action being read
    -- param: ... remaining arguments
    -- return: the original value, or its neutral value when the action is captured
    local function _overview_input_action_hook(func, self, action_name, ...)
        local value = func(self, action_name, ...)
        local capture_actions = mod._overview_capture_actions

        if capture_actions ~= nil and capture_actions[action_name] ~= true then
            if _profiling_enabled then
                _profile_count("input_calls")
            end

            return value
        end

        local profile_start = _profiling_enabled and _profile_mark() or nil
        local captured = mod:should_capture_overview_input_action(action_name)

        if profile_start then
            _profile_input_action(profile_start, action_name, captured)
        end

        if not captured then
            return value
        end

        return _neutralize_input_value(value)
    end

    mod:hook(CLASS.InputService, "_get", _overview_input_action_hook)

    mod:hook(CLASS.InputService, "_get_simulate", _overview_input_action_hook)

    -- Drives the radar from the gameplay state's update and remembers the state, whose shared
    -- state the runtime helpers read the mission and circumstance from.
    mod:hook_safe("StateGameplay", "update", function(self, dt, t, ...)
        mod._last_state_gameplay = self
        _update_internal(t)
    end)

    -- ----------------------------------------------------------------------------
    -- DMF callbacks and initialization
    -- ----------------------------------------------------------------------------

    --- DMF update callback; runs the radar update while gameplay is running (at most once per gameplay time).
    -- While profiling, it also counts the frame and writes the profile summary when it is due.
    -- ?number: dt frame delta time in seconds
    mod.update = function(dt)
        if _profiling_enabled then
            _profile_update(dt)
        end

        if not mod._gameplay_run then
            return
        end

        _update_internal(_safe_gameplay_time())
    end

    local previous_on_setting_changed = mod.on_setting_changed

    --- DMF callback, chained after any previously installed handler.
    -- Rebuilds the input capture when a zoom key changes, rescans when player state icons, the
    -- coherency annotation, mastiff coherency or an enemy category's threat awareness are toggled
    -- (threat awareness also reads the threat states again at once) and starts or stops the
    -- profiler. DMF saves a menu value
    -- as it is, so the radar position, anchor and size settings are resolved here the way the
    -- menu used to; a new anchor keeps the radar where it is on screen, offsets are clamped to
    -- the screen and a new size re-clamps them. A chosen teammate marker style is also kept as
    -- the player marker style.
    -- string: setting_id changed setting
    -- param: ... further DMF arguments, forwarded to the previous handler
    mod.on_setting_changed = function(setting_id, ...)
        if previous_on_setting_changed then
            previous_on_setting_changed(setting_id, ...)
        end

        if setting_id == "overview_zoom_in_key" or setting_id == "overview_zoom_out_key" then
            _refresh_overview_input_capture()
        elseif setting_id == "show_player_state_icons" or setting_id == "show_player_coherency_annotation"
            or setting_id == "show_cyber_mastiff_coherency" then
            mod._next_scan_t = 0
        elseif ENEMY_THREAT_SETTING_IDS[setting_id] then
            _enemy_threat_enabled = nil
            mod._next_scan_t = 0
            mod._next_enemy_threat_t = 0
        elseif setting_id == "debug_profiling" then
            _set_profiling_enabled(mod:get("debug_profiling") == true)
        elseif setting_id == "radar_anchor" then
            local anchor = mod:get("radar_anchor")
            local previous_anchor = mod._radar_settings_anchor

            -- The new corner is already saved, and keeping the on-screen position needs the old one.
            if previous_anchor ~= anchor then
                mod:set("radar_anchor", previous_anchor)
                mod:set_radar_anchor(anchor, true)
            end

            mod._radar_settings_anchor = mod:get("radar_anchor")
        elseif setting_id == "radar_pos_x" then
            mod:set_radar_position(mod:get("radar_pos_x"), nil)
        elseif setting_id == "radar_pos_y" then
            mod:set_radar_position(nil, mod:get("radar_pos_y"))
        elseif setting_id == "radar_size" then
            mod:set_radar_position(mod:get_radar_offset_x(), mod:get_radar_offset_y())
        elseif setting_id == "show_players" then
            mod:set("player_display_style", mod:get_player_display_style())
        end
    end

    -- The saved anchor as the radar last applied it, raw; `set_radar_anchor` normalises it.
    mod._radar_settings_anchor = mod:get("radar_anchor")

    _set_profiling_enabled(mod:get("debug_profiling") == true)

    local previous_on_settings_reset = mod.on_settings_reset

    --- DMF callback run after the Radar settings were reset, chained after any previously installed handler.
    -- The reset saves every default one by one in no fixed order, and an anchor reset keeps the
    -- radar where it was on screen, so the default corner and offsets are applied once more.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_settings_reset = function(...)
        if previous_on_settings_reset then
            previous_on_settings_reset(...)
        end

        mod:set("radar_anchor", DEFAULT_RADAR_ANCHOR)
        mod._radar_settings_anchor = DEFAULT_RADAR_ANCHOR
        mod:set_radar_position(DEFAULT_RADAR_POS_X, DEFAULT_RADAR_POS_Y)
    end

    -- The radar HUD element, loaded by DMF from `ui/Radar_hud_element.lua` and scaled with the HUD.
    mod:register_hud_element({
        class_name = "HudElementRadar",
        filename = "Radar/scripts/mods/Radar/ui/Radar_hud_element",
        visibility_groups = {
            "communication_wheel",
            "emote_wheel",
            "player_in_danger_zone",
            "alive",
        },
        use_hud_scale = true,
    })

end
