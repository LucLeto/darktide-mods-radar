--- Live event marker classification (Dark Rites skulls, saints, leftovers, stolen rations and
-- the Defend the Faithful shrines).
-- Maps live event pickups, interactables and totems to Radar marker kinds, decides
-- whether the Dark Rites (skulls) event can be running from the mission's circumstance, so
-- its markers are only produced where the event exists, and finds the shrines of Defend the
-- Faithful among the level instances the game has spawned.
--
-- Installer module, installed after the other feature modules into Radar's shared runtime
-- environment (see `Radar.lua`). Contributes the classifiers
-- `_live_event_item_kind_for_pickup_name`, `_live_event_interactable_kind`,
-- `_is_live_event_skulls_totem_unit` and `_is_live_event_pickup_kind_allowed`, the
-- circumstance gate `_is_dark_rites_marker_scan_allowed` with its reset
-- `_reset_dark_rites_marker_scan_cache`, and the shrine scan `_scan_saints_grudge_shrines`
-- with its highlight gate `_saints_grudge_shrine_highlightable`, its reset
-- `_reset_saints_grudge_shrine_state` and the `mod` method `get_saints_grudge_shrine_area_patches`
-- for `ui/Radar_hazard_patch_renderer.lua`. Relies on `_safe_lower_string`, `_string_starts_with`,
-- `_safe_mission_name`, `_copy_vector3`, `_safe_unit_alive` and `_safe_unit_to_extension_map`
-- from `Radar_runtime_helpers.lua`, on `_kind_enabled`, `_track_unit` and `_track_point` from
-- `Radar_tracking.lua`, on `_marked_by_player_slot_for_unit` from `Radar_players.lua`, and on
-- `_read_volume_footprint` and `_sample_volume_footprint` from `Radar_electric_floors.lua`.
-- module: Radar_events
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pairs = pairs
    local pcall = pcall
    local tostring = tostring
    local type = type
    local string_format = string.format

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- Circumstance names of the skulls live event (current and legacy, with their variants).
    -- The Psykhanium mission also allows the event's markers.
    local DARK_RITES_CIRCUMSTANCE_PREFIX = "skulls_guns"
    local LEGACY_SKULLS_CIRCUMSTANCE_PREFIX = "skulls_event_01"
    local DARK_RITES_CIRCUMSTANCE_VARIANT_PREFIX = DARK_RITES_CIRCUMSTANCE_PREFIX .. "_"
    local LEGACY_SKULLS_CIRCUMSTANCE_VARIANT_PREFIX = LEGACY_SKULLS_CIRCUMSTANCE_PREFIX .. "_"
    local PSYKHANIUM_MISSION_NAME = "tg_shooting_range"

    --- Marker kind of each live event pickup, by pickup name.
    local LIVE_EVENT_ITEM_KIND_BY_PICKUP_NAME = {
        skulls_01_pickup = "pickup_tainted_skull",
        communications_hack_device = "pocketable_corrupted_auspex_scanner",
        live_event_leftover_01_pickup_small = "pickup_leftover",
        live_event_leftover_01_pickup_medium = "pickup_leftover",
        live_event_leftover_01_pickup_large = "pickup_leftover",
        stolen_rations_01_pickup_small = "pickup_stolen_rations",
        stolen_rations_01_pickup_medium = "pickup_stolen_rations",
    }

    --- Pickup names of the saints event, all drawn as `pickup_saints`.
    local SAINTS_PICKUP_NAMES = {
        live_event_saints_01_pickup_small = true,
        live_event_saints_01_pickup_medium = true,
        live_event_saints_01_pickup_large = true,
        consumable = true,
    }

    --- The level Defend the Faithful spawns for each of its shrines, and the shrine's marker kind.
    -- The mission's spawner places the shrines one by one as the team nears them, each as an
    -- instance of this level, and every client spawns the same instance on the server's word, so
    -- a shrine's place is known wherever the radar runs. The level holds the shrine's own unit,
    -- the one a player prays at, which carries the interaction named by its description, and two
    -- torches.
    local SAINTS_GRUDGE_SHRINE_LEVEL_NAME = "content/levels/live_events/saints_grudge/live_event_saints_grudge_shrine_01"
    local SAINTS_GRUDGE_SHRINE_INTERACTION_DESCRIPTION = "loc_saints_shrine_interaction_description"
    local SAINTS_GRUDGE_SHRINE_KIND = "saints_grudge_shrine"
    local SAINTS_GRUDGE_SHRINE_SOURCE = "level_instance_manager"
    local SAINTS_GRUDGE_SHRINE_POINT_ID_PREFIX = "saints_grudge_shrine:"

    --- The area a shrine grants Zeal Of The Faithful in.
    -- The shrine's level holds a unit with the game's `BuffVolume` component, which on the server
    -- gives the buff to every hero whose feet are inside the unit's volume named `volume`. The
    -- volume belongs to the unit, so a client can read it too. Its footprint is sampled like an
    -- electric floor's, a budget of cells per scan, and drawn by the patch renderer in the family
    -- its setting's colour belongs to.
    local SAINTS_GRUDGE_SHRINE_AREA_VOLUME_NAME = "volume"
    local SAINTS_GRUDGE_SHRINE_AREA_SETTING_ID = "show_saints_grudge_shrine_area"
    local SAINTS_GRUDGE_SHRINE_AREA_FAMILY = 7
    local SAINTS_GRUDGE_SHRINE_AREA_SAMPLE_BUDGET = 512

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Each Defend the Faithful shrine found this mission, by level id.
    -- A record holds the point id and position of the shrine's level (`id`, `position`), whether its
    -- units were searched (`searched`), the shrine's own unit and its interactee extension (`unit`,
    -- `interactee`), the meta its marker carries (`meta`) and the area of its buff (`area`), shaped
    -- like an electric floor for the patch renderer. A shrine never moves, so its position is read
    -- once.
    local _saints_grudge_shrine_by_level_id = {}

    --- The shrine areas to draw, listed by every scan for the patch renderer; entries past the count are stale.
    local _saints_grudge_shrine_areas = {}
    local _saints_grudge_shrine_area_count = 0

    --- Cached Dark Rites gate, valid while the circumstance and mission name are unchanged.
    mod._dark_rites_marker_scan_cache_valid = false
    mod._dark_rites_marker_scan_allowed = true
    mod._dark_rites_marker_cached_circumstance_name = nil
    mod._dark_rites_marker_cached_mission_name = nil

    -- ----------------------------------------------------------------------------
    -- Circumstance detection
    -- ----------------------------------------------------------------------------

    --- Normalises a circumstance name to lower case, treating an empty name as none.
    -- param: value circumstance name
    -- treturn: ?string
    local function _safe_circumstance_value(value)
        if value ~= nil and value ~= "" then
            return _safe_lower_string(value)
        end

        return nil
    end

    --- Returns the circumstance of the current mission, from the first source that knows it.
    -- Tries the last gameplay state's shared state, the game mode manager, the gameplay state
    -- manager, the package synchronizer and the mechanism data in turn and returns the first
    -- name found; manager calls run through `pcall`.
    -- treturn: ?string lower-case circumstance name, or nil when none can be read
    local function _safe_circumstance_name()
        local state_gameplay = mod._last_state_gameplay
        if state_gameplay then
            local shared_state = state_gameplay._shared_state
            local circumstance_name = _safe_circumstance_value(shared_state and shared_state.circumstance_name)

            if circumstance_name ~= nil then
                return circumstance_name
            end
        end

        local state_manager = Managers and Managers.state
        local game_mode_manager = state_manager and state_manager.game_mode
        if game_mode_manager and game_mode_manager.circumstance_name then
            local ok, circumstance_name = pcall(game_mode_manager.circumstance_name, game_mode_manager)
            circumstance_name = ok and _safe_circumstance_value(circumstance_name) or nil

            if circumstance_name ~= nil then
                return circumstance_name
            end
        end

        local gameplay = state_manager and state_manager.gameplay
        local shared_state = gameplay and gameplay._shared_state
        local circumstance_name = _safe_circumstance_value(shared_state and shared_state.circumstance_name)
        if circumstance_name ~= nil then
            return circumstance_name
        end

        local package_synchronizer_client = Managers and Managers.package_synchronizer_client
        circumstance_name = _safe_circumstance_value(package_synchronizer_client and package_synchronizer_client._circumstance_name)
        if circumstance_name ~= nil then
            return circumstance_name
        end

        local mechanism_manager = Managers and Managers.mechanism
        if mechanism_manager and mechanism_manager.mechanism_data then
            local ok, mechanism_data = pcall(mechanism_manager.mechanism_data, mechanism_manager)
            circumstance_name = ok and _safe_circumstance_value(mechanism_data and mechanism_data.circumstance_name) or nil

            if circumstance_name ~= nil then
                return circumstance_name
            end
        end

        local mechanism = mechanism_manager and mechanism_manager._mechanism
        local mechanism_data = mechanism and mechanism._mechanism_data
        circumstance_name = _safe_circumstance_value(mechanism_data and mechanism_data.circumstance_name)
            or _safe_circumstance_value(mechanism and mechanism._circumstance_name)

        if circumstance_name ~= nil then
            return circumstance_name
        end

        return nil
    end

    --- Returns whether a circumstance belongs to the skulls live event.
    -- string: circumstance_name lower-case circumstance name
    -- treturn: bool
    local function _is_skulls_live_event_circumstance(circumstance_name)
        return circumstance_name == DARK_RITES_CIRCUMSTANCE_PREFIX
            or circumstance_name == LEGACY_SKULLS_CIRCUMSTANCE_PREFIX
            or _string_starts_with(circumstance_name, DARK_RITES_CIRCUMSTANCE_VARIANT_PREFIX)
            or _string_starts_with(circumstance_name, LEGACY_SKULLS_CIRCUMSTANCE_VARIANT_PREFIX)
    end

    --- Returns whether the mission is the Psykhanium.
    -- treturn: bool
    local function _is_psykhanium_mission(mission_name)
        return mission_name == PSYKHANIUM_MISSION_NAME
    end

    --- Invalidates the cached Dark Rites gate, so the next check reads the circumstance again.
    function _reset_dark_rites_marker_scan_cache()
        mod._dark_rites_marker_scan_cache_valid = false
        mod._dark_rites_marker_scan_allowed = true
        mod._dark_rites_marker_cached_circumstance_name = nil
        mod._dark_rites_marker_cached_mission_name = nil
    end

    --- Returns whether Dark Rites markers may be produced in the current mission.
    -- True for a skulls event circumstance, the Psykhanium, or when no circumstance can be read
    -- at all, so an unreadable circumstance never hides the event. The answer is cached until
    -- the circumstance or mission name changes.
    -- treturn: bool
    function _is_dark_rites_marker_scan_allowed()
        local circumstance_name = _safe_circumstance_name()
        local mission_name = _safe_lower_string(_safe_mission_name())

        if mod._dark_rites_marker_scan_cache_valid == true
            and mod._dark_rites_marker_cached_circumstance_name == circumstance_name
            and mod._dark_rites_marker_cached_mission_name == mission_name then
            return mod._dark_rites_marker_scan_allowed == true
        end

        local scan_allowed = circumstance_name == nil
            or _is_skulls_live_event_circumstance(circumstance_name)
            or _is_psykhanium_mission(mission_name)

        mod._dark_rites_marker_scan_cache_valid = true
        mod._dark_rites_marker_scan_allowed = scan_allowed
        mod._dark_rites_marker_cached_circumstance_name = circumstance_name
        mod._dark_rites_marker_cached_mission_name = mission_name

        return scan_allowed
    end

    -- ----------------------------------------------------------------------------
    -- Event marker classification
    -- ----------------------------------------------------------------------------

    --- Returns whether a live event pickup kind may be classified in the current mission.
    -- Tainted Skulls only exist while the skulls event runs; outside it the pickup stays
    -- unclassified. Every other kind is always allowed.
    -- ?string: kind marker kind
    -- treturn: bool
    function _is_live_event_pickup_kind_allowed(kind)
        return kind ~= "pickup_tainted_skull" or _is_dark_rites_marker_scan_allowed()
    end

    --- Returns the marker kind of a live event pickup.
    -- ?string: pickup_name pickup name
    -- treturn: ?string marker kind, or nil for pickups that belong to no live event
    function _live_event_item_kind_for_pickup_name(pickup_name)
        local kind = LIVE_EVENT_ITEM_KIND_BY_PICKUP_NAME[pickup_name]

        if kind then
            return kind
        end

        if SAINTS_PICKUP_NAMES[pickup_name] then
            return "pickup_saints"
        end

        return nil
    end

    --- Returns the marker kind of a live event interactable, identified by its interaction description.
    -- Only the Dark Rites servo skull is recognised, and only while the event is allowed.
    -- ?string: description interaction description localization id
    -- treturn: ?string marker kind
    function _live_event_interactable_kind(description)
        if description == "loc_skulls_guns_servo_skull_interact_description"
            and _is_dark_rites_marker_scan_allowed() then
            return "dark_rites_servo_skull"
        end

        return nil
    end

    --- Returns whether a unit is a Nurgle totem of the skulls event, by its breed name.
    -- The unit data extension of a totem reports its prop data entry, `nurgle_totem`, as the
    -- breed. Its prop data name and collectible type are component data that unit data reads
    -- cannot reach, and a totem's collectible type is `none` anyway.
    -- ?string: unit_data_breed_name breed name from the unit data extension
    -- treturn: bool
    function _is_live_event_skulls_totem_unit(unit_data_breed_name)
        return unit_data_breed_name == "nurgle_totem"
    end

    -- ----------------------------------------------------------------------------
    -- Defend the Faithful shrines
    -- ----------------------------------------------------------------------------

    --- Returns the level instances the game has spawned this mission.
    -- The level instance manager lists every one it has spawned, by level id, including those a
    -- client spawned on the server's word or when it joined, until the mission is cleaned up.
    -- treturn: ?tab instance data (`name`, `position_boxed` and more) by level id, nil when unreadable
    local function _spawned_level_instances()
        local state_managers = Managers and Managers.state
        local level_instance_manager = state_managers and state_managers.level_instance
        local spawned_level_instances = level_instance_manager and level_instance_manager.spawned_level_instances

        if type(spawned_level_instances) ~= "function" then
            return nil
        end

        local ok, instances = pcall(spawned_level_instances, level_instance_manager)

        if not ok or type(instances) ~= "table" then
            return nil
        end

        return instances
    end

    --- Returns the record of a shrine, made the first time the shrine is seen.
    -- Its point stands where the game spawned the shrine's level, on the floor below the shrine.
    -- param: level_id level id of the shrine's level instance
    -- tab: instance_data the level instance's data
    -- treturn: ?tab shrine record, nil while its position cannot be read
    local function _saints_grudge_shrine(level_id, instance_data)
        local shrine = _saints_grudge_shrine_by_level_id[level_id]

        if shrine then
            return shrine
        end

        local box = instance_data.position_boxed
        local unbox = box ~= nil and box.unbox or nil

        if type(unbox) ~= "function" then
            return nil
        end

        local ok, position = pcall(unbox, box)

        position = ok and _copy_vector3(position) or nil

        if not position then
            return nil
        end

        shrine = {
            id = SAINTS_GRUDGE_SHRINE_POINT_ID_PREFIX .. tostring(level_id),
            position = position,
            searched = false,
            unit = nil,
            interactee = nil,
            meta = {
                interactable = false,
                marked_by_player_slot = nil,
            },
            area = nil,
        }
        _saints_grudge_shrine_by_level_id[level_id] = shrine

        return shrine
    end

    --- Returns a new area record for the unit whose volume a shrine grants its buff in, its volume read.
    -- The record is shaped like an electric floor for the volume reader, the footprint sampler and
    -- the patch renderer. A volume that cannot be read leaves the area unreadable, never drawn.
    -- param: unit the level's `BuffVolume` unit
    -- treturn: tab area
    local function _new_saints_grudge_shrine_area(unit)
        local area = {
            unit = unit,
            volume_name = SAINTS_GRUDGE_SHRINE_AREA_VOLUME_NAME,
            readable = false,
            family = SAINTS_GRUDGE_SHRINE_AREA_FAMILY,
            faint = false,
            rects = {},
            rect_count = 0,
            min_x = 0,
            max_x = 0,
            min_y = 0,
            max_y = 0,
            min_z = 0,
            max_z = 0,
            sample_z = 0,
            col0 = 0,
            col1 = -1,
            row1 = -1,
            next_row = 0,
            footprint_done = false,
            open = {},
            next_open = {},
            open_count = 0,
            cells = 0,
        }
        local ok, readable = pcall(_read_volume_footprint, area)

        area.readable = ok and readable == true

        if mod:get("debug_mode") == true then
            mod:info(string_format("[Radar] shrine area | readable=%s x=%.1f..%.1f y=%.1f..%.1f z=%.1f",
                tostring(area.readable), area.min_x, area.max_x, area.min_y, area.max_y, area.min_z))
        end

        return area
    end

    --- Finds the shrine's own unit and the unit of its buff area among the units of its level.
    -- The shrine's unit carries the shrine's interaction, told apart by its description, and the
    -- area's unit the volume the buff is granted in. The level's units are read once. Until the
    -- interactee system can be read, the search is left for the next scan; a level without the
    -- shrine's unit keeps its shrine a point, and one without the volume draws no area.
    -- tab: shrine shrine record
    -- tab: instance_data the level instance's data
    local function _find_saints_grudge_shrine_units(shrine, instance_data)
        local interactee_map = _safe_unit_to_extension_map("interactee_system")
        local level_api = Level
        local level_units = level_api and level_api.units
        local level = instance_data.level

        if not interactee_map or type(level_units) ~= "function" or level == nil then
            return
        end

        shrine.searched = true

        local ok, units = pcall(level_units, level, true)

        if not ok or type(units) ~= "table" then
            return
        end

        local unit_api = Unit
        local has_volume = unit_api and unit_api.has_volume

        for i = 1, #units do
            local unit = units[i]
            local interactee = interactee_map[unit]
            local description = interactee and interactee.description

            if shrine.unit == nil and type(description) == "function" then
                local ok_description, value = pcall(description, interactee)

                if ok_description and value == SAINTS_GRUDGE_SHRINE_INTERACTION_DESCRIPTION then
                    shrine.unit = unit
                    shrine.interactee = interactee
                end
            end

            if shrine.area == nil and type(has_volume) == "function" then
                local ok_volume, found = pcall(has_volume, unit, SAINTS_GRUDGE_SHRINE_AREA_VOLUME_NAME)

                if ok_volume and found == true then
                    shrine.area = _new_saints_grudge_shrine_area(unit)
                end
            end
        end
    end

    --- Samples a shrine area's footprint a budget of cells further and returns the cells it sampled.
    -- A failing step makes the area unreadable for the mission. In debug mode a finished footprint
    -- is written with its size.
    -- tab: area area record
    -- int: budget cells this call may sample
    -- treturn: int cells sampled
    local function _sample_saints_grudge_shrine_area(area, budget)
        if not _safe_unit_alive(area.unit) then
            return 0
        end

        local ok, used = pcall(_sample_volume_footprint, area, budget)

        if not ok then
            area.readable = false

            return 0
        end

        if area.footprint_done and mod:get("debug_mode") == true then
            mod:info(string_format("[Radar] shrine area footprint | cells=%d rectangles=%d", area.cells,
                area.rect_count))
        end

        return used
    end

    --- Returns whether a player can pray at a shrine, which the game tells every client.
    -- A shrine is used once; the prayer starts the Heretic attack and the shrine stops being usable.
    -- tab: interactee the shrine unit's interactee extension
    -- treturn: bool
    local function _is_saints_grudge_shrine_usable(interactee)
        local active = interactee.active
        local used = interactee.used

        if type(active) ~= "function" or type(used) ~= "function" then
            return false
        end

        local ok_active, is_active = pcall(active, interactee)
        local ok_used, is_used = pcall(used, interactee)

        return ok_active and is_active == true and ok_used and is_used == false
    end

    --- Tracks every Defend the Faithful shrine the game has spawned, and lists the areas of their buff.
    -- A shrine stays where it was spawned for the rest of the mission. Its marker sits on the
    -- shrine's own unit, so a nearby highlight can outline the shrine, and its meta says whether a
    -- player can still pray there and who has tagged it. A shrine whose unit cannot be found is a
    -- point at its level's position instead. While the area setting is on, each shrine's area is
    -- sampled within the scan's budget and listed for the patch renderer once its first rows are
    -- known; with the shrines off, no area is listed either.
    function _scan_saints_grudge_shrines()
        _saints_grudge_shrine_area_count = 0

        if not _kind_enabled(SAINTS_GRUDGE_SHRINE_KIND) then
            return
        end

        local instances = _spawned_level_instances()

        if not instances then
            return
        end

        local show_areas = mod:get(SAINTS_GRUDGE_SHRINE_AREA_SETTING_ID) ~= false
        local areas = _saints_grudge_shrine_areas
        local area_count = 0
        local budget = SAINTS_GRUDGE_SHRINE_AREA_SAMPLE_BUDGET

        for level_id, instance_data in pairs(instances) do
            if type(instance_data) == "table" and instance_data.name == SAINTS_GRUDGE_SHRINE_LEVEL_NAME then
                local shrine = _saints_grudge_shrine(level_id, instance_data)

                if shrine then
                    if not shrine.searched then
                        _find_saints_grudge_shrine_units(shrine, instance_data)
                    end

                    local unit = shrine.unit

                    if unit ~= nil and _safe_unit_alive(unit) then
                        local meta = shrine.meta

                        meta.interactable = _is_saints_grudge_shrine_usable(shrine.interactee)
                        meta.marked_by_player_slot = _marked_by_player_slot_for_unit(unit)
                        _track_unit(unit, SAINTS_GRUDGE_SHRINE_KIND, SAINTS_GRUDGE_SHRINE_SOURCE, meta)
                    else
                        _track_point(shrine.id, SAINTS_GRUDGE_SHRINE_KIND, shrine.position,
                            SAINTS_GRUDGE_SHRINE_SOURCE)
                    end

                    local area = shrine.area

                    if show_areas and area ~= nil and area.readable then
                        if not area.footprint_done and budget > 0 then
                            budget = budget - _sample_saints_grudge_shrine_area(area, budget)
                        end

                        if area.readable and area.rect_count > 0 then
                            area_count = area_count + 1
                            areas[area_count] = area
                        end
                    end
                end
            end
        end

        _saints_grudge_shrine_area_count = area_count
    end

    --- Returns the shrine areas to draw, for the patch renderer.
    -- Called on every radar draw, and answers nil at once while no area is listed. The list and its
    -- areas belong to this module and are only to be read.
    -- treturn: ?tab the listed areas, each with its `family`, `faint`, `rects`, `rect_count` and
    --   bounds, like a hazard patch
    -- treturn: ?int number of areas
    function mod:get_saints_grudge_shrine_area_patches()
        if _saints_grudge_shrine_area_count <= 0 then
            return nil, nil
        end

        return _saints_grudge_shrine_areas, _saints_grudge_shrine_area_count
    end

    --- Returns whether a shrine target can get a nearby highlight: only while a player can pray there.
    -- tab: target radar target of the shrine kind
    -- treturn: bool
    function _saints_grudge_shrine_highlightable(target)
        local meta = target and target.meta

        return meta ~= nil and meta.interactable == true
    end

    --- Forgets the shrines and areas of the last mission, whose level ids the next mission reuses.
    function _reset_saints_grudge_shrine_state()
        table_clear(_saints_grudge_shrine_by_level_id)
        table_clear(_saints_grudge_shrine_areas)
        _saints_grudge_shrine_area_count = 0
    end

end
