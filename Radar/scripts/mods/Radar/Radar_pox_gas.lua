--- Pox Gas on the radar; Nurgle coral markers and the gassed part of the Live scan floor.
-- Covers the mission gas run by the `mutator_toxic_gas_volumes` mutator, which is the Pox Gas
-- condition and every condition combined with it. That mutator's lookup is the scope gate, so
-- the gas of the Karnak Twins and of Expedition events, which place the same fog units, and a
-- Tox Bomber's gas stay out.
--
-- The server alone runs the gas timers. A client reads what the game mirrors to it; each
-- `ToxicGasFog` component's visibility (`_volume_enabled`, also replayed to a joining player) and
-- low gas warning (`_low_gas_created`, never replayed), and each `ToxicGasCorals` component's
-- warning. The fields are read with `rawget` on every droppable scan, so a destroyed component
-- is safe to ask, a mod reload loses nothing and no component is hooked. A coral is tracked as a
-- radar point whose kind tells its phase; active while a fog of its group is visible, warning
-- while its own or its group's low gas runs, and the plain kind otherwise, which is a dormant
-- coral as much as one whose warning a late join missed.
--
-- The floor cover says which Live scan triangles lie in active gas. Gas only acts through the
-- `BuffVolume` on a fog unit, which tests a unit's position 0.1 m up against the unit's `volume`.
-- A cloud's footprint asks the engine that same question at the corners of every navmesh
-- triangle near the volume, splits triangles the boundary crosses, and keeps the inside part of
-- the last split as small triangles. It is built a budget of samples at a time while the Live
-- scan draws, from the moment a cloud warns, and kept per geometry revision. The cover is the
-- union of the finished footprints of the visible clouds, rebuilt only when one of them changes.
-- A fog without a `BuffVolume`, with an inverted one or without the volume is never tinted, and a
-- failing engine call switches off that cloud's tint alone.
--
-- Installer module, installed with the feature modules into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_scan_pox_gas` and `_reset_pox_gas_state`, the `mod` method
-- `get_pox_gas_floor_cover` for `ui/Radar_navmesh_renderer.lua`, and chains `mod.on_disabled`.
-- Relies on `_safe_extension_system`, `_safe_unit_alive`, `_safe_unit_position`,
-- `_safe_gameplay_time` and `_radar_player` from `Radar_runtime_helpers.lua`, on `_track_point`
-- and `_kind_enabled` from `Radar_tracking.lua`, and on `mod:get_navmesh_nearby_buckets` from
-- `Radar_navmesh.lua`.
-- module: Radar_pox_gas
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pairs = pairs
    local pcall = pcall
    local rawget = rawget
    local tonumber = tonumber
    local tostring = tostring
    local type = type
    local math_huge = math.huge
    local math_sqrt = math.sqrt
    local string_format = string.format

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- The mutator that runs the mission's Pox Gas, and the components and volume it works through.
    local POX_GAS_MUTATOR_NAME = "mutator_toxic_gas_volumes"
    local FOG_COMPONENT_NAME = "ToxicGasFog"
    local CORAL_COMPONENT_NAME = "ToxicGasCorals"
    local BUFF_VOLUME_COMPONENT_NAME = "BuffVolume"
    local GAS_VOLUME_NAME = "volume"

    --- Scan source and point id prefix of every coral point, and the coral kind of each phase.
    local POX_GAS_SOURCE = "pox_gas"
    local CORAL_POINT_ID_PREFIX = "pox_gas_coral:"
    local CORAL_KIND = "hazard_pox_gas_coral"
    local CORAL_WARNING_KIND = "hazard_pox_gas_coral_warning"
    local CORAL_ACTIVE_KIND = "hazard_pox_gas_coral_active"

    --- Setting that switches the floor tint, on unless it is switched off.
    local FLOOR_SETTING_ID = "show_pox_gas_floor"

    --- A cloud group's key is its section times this plus its id; ids stay below 1000.
    local GROUP_KEY_STRIDE = 1000

    --- Seconds the scan rests after a failure before it tries again.
    local SCAN_FAILURE_COOLDOWN = 5

    --- Footprint sampling.
    -- A floor point is tested `SAMPLE_HEIGHT` metres up, as the game tests a unit's position. A
    -- triangle with an edge over the square root of `LEAF_EDGE_SQ` metres is split at its edge
    -- midpoints, `MAX_SPLIT_DEPTH` times at most, and an edge the boundary crosses is halved
    -- `BISECT_STEPS` times to find where. A piece under `MIN_PIECE_DOUBLE_AREA`, twice its area in
    -- square metres, is left out. One call of the floor cover takes about `SAMPLE_BUDGET` samples;
    -- the triangle that reaches the budget is finished first.
    local SAMPLE_HEIGHT = 0.1
    local LEAF_EDGE_SQ = 2 * 2
    local MAX_SPLIT_DEPTH = 3
    local BISECT_STEPS = 5
    local MIN_PIECE_DOUBLE_AREA = 0.0001
    local SAMPLE_BUDGET = 256

    --- How much of a triangle lies in a volume.
    local COVER_NONE = 0
    local COVER_SOME = 1
    local COVER_ALL = 2

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Discovered fog clouds and corals, and the component system and unit counts they were read from.
    -- A cloud is `{ unit, component, text, tintable, active, warning, phase, footprint }` and a
    -- coral `{ unit, components, component_count, clouds, cloud_count, position, point_id }`.
    -- `_clouds_by_key` lists the clouds of each group key while a discovery runs.
    local _clouds = {}
    local _cloud_count = 0
    local _corals = {}
    local _coral_count = 0
    local _clouds_by_key = {}
    local _discovered_system = nil
    local _discovered_fog_count = -1
    local _discovered_coral_count = -1
    local _holds_state = false

    --- Whether a tintable cloud warns or is visible while the floor tint is on, the only time the cover works.
    local _floor_wanted = false

    --- Floor cover; a navmesh triangle index maps to true or to the list of its inside pieces.
    -- The revision grows with every rebuild, and the geometry and its revision are the ones the
    -- footprints index into.
    local _cover = {}
    local _cover_revision = 0
    local _cover_dirty = false
    local _cover_filled = false
    local _footprint_geometry = nil
    local _footprint_revision = nil

    --- Scratch state of the footprint build; the bucket list of a query, the volume test and its
    -- unit, the samples taken in the current call, and the pieces of the current triangle with
    -- twice their area.
    local _scratch_buckets = {}
    local _scratch_pieces = {}
    local _piece_count = 0
    local _piece_double_area = 0
    local _sample_volume = nil
    local _sample_vector = nil
    local _sample_unit = nil
    local _sample_count = 0

    --- Failure and debug log state; the time the scan may run again, the last failure and exposure
    -- written, and whether the discovery was written.
    local _retry_t = 0
    local _last_logged_failure = nil
    local _logged_discovery = false
    local _logged_exposure = nil

    -- ----------------------------------------------------------------------------
    -- Helpers
    -- ----------------------------------------------------------------------------

    --- Returns whether debug logs are on.
    -- treturn: bool
    local function _debug_logs_on()
        return mod:get("debug_mode") == true
    end

    --- Logs a failure once per distinct message, and only in debug mode.
    -- string: what the step that failed
    -- param: failure error value
    local function _log_failure(what, failure)
        if not _debug_logs_on() then
            return
        end

        local message = what .. " " .. tostring(failure)

        if message == _last_logged_failure then
            return
        end

        _last_logged_failure = message
        mod:info(string_format("[Radar] pox gas %s failed | %s", what, tostring(failure)))
    end

    --- Returns whether the current mission runs the Pox Gas mutator.
    -- Asked on every scan; the lookup is one table read on the game's side.
    -- treturn: bool
    local function _mission_has_pox_gas()
        local managers = Managers
        local state_managers = managers and managers.state
        local mutator_manager = state_managers and state_managers.mutator

        if type(mutator_manager) ~= "table" then
            return false
        end

        local mutator = mutator_manager.mutator

        if type(mutator) ~= "function" then
            return false
        end

        return mutator(mutator_manager, POX_GAS_MUTATOR_NAME) ~= nil
    end

    --- Drops every cloud, coral, footprint and the cover, unless nothing is held.
    local function _drop_state()
        if not _holds_state then
            return
        end

        table_clear(_clouds)
        table_clear(_corals)
        table_clear(_clouds_by_key)
        table_clear(_cover)
        table_clear(_scratch_buckets)
        _cloud_count = 0
        _coral_count = 0
        _discovered_system = nil
        _discovered_fog_count = -1
        _discovered_coral_count = -1
        _floor_wanted = false
        _cover_revision = _cover_revision + 1
        _cover_dirty = false
        _cover_filled = false
        _footprint_geometry = nil
        _footprint_revision = nil
        _sample_unit = nil
        _logged_discovery = false
        _logged_exposure = nil
        _holds_state = false
    end

    -- ----------------------------------------------------------------------------
    -- Discovery
    -- ----------------------------------------------------------------------------

    --- Returns the group key of a fog or coral component from its section and id data.
    -- tab: component component
    -- param: unit unit handle
    -- string: section_field name of the section data field
    -- treturn: ?number key, nil when either value is missing
    local function _group_key(component, unit, section_field)
        local section = tonumber(component:get_data(unit, section_field))
        local id = tonumber(component:get_data(unit, "id"))

        if section == nil or id == nil then
            return nil
        end

        return section * GROUP_KEY_STRIDE + id
    end

    --- Returns whether a fog unit carries gas the floor cover can read.
    -- The game applies gas through the unit's last `BuffVolume`, inside the unit's volume; without
    -- that component, with an inverted one or without the volume there is no footprint to read.
    -- tab: component_system component system
    -- param: unit fog unit
    -- treturn: bool
    local function _fog_is_tintable(component_system, unit)
        local unit_api = Unit
        local has_volume = unit_api and unit_api.has_volume

        if type(has_volume) ~= "function" or type(unit_api.is_point_inside_volume) ~= "function"
            or type(unit_api.volume_points) ~= "function" then
            return false
        end

        local buff_volumes = component_system:get_components(unit, BUFF_VOLUME_COMPONENT_NAME)
        local buff_volume = buff_volumes[#buff_volumes]

        if buff_volume == nil or buff_volume:get_data(unit, "inverse") == true then
            return false
        end

        return has_volume(unit, GAS_VOLUME_NAME) == true
    end

    --- Reads every fog cloud and coral of the mission from the component system.
    -- One cloud per fog unit, read through its last fog component as the mutator drives it, and
    -- one coral per coral unit. A coral is linked to the clouds that share a group key with any of
    -- its components. Runs once per mission and again when the unit lists change.
    -- tab: component_system component system
    -- tab: fog_units units with a fog component
    -- int: fog_count number of fog units
    -- tab: coral_units units with a coral component
    -- int: coral_count number of coral units
    local function _discover(component_system, fog_units, fog_count, coral_units, coral_count)
        local clouds = _clouds
        local corals = _corals
        local clouds_by_key = _clouds_by_key
        local cloud_count = 0
        local coral_count_found = 0

        table_clear(clouds)
        table_clear(corals)
        table_clear(clouds_by_key)
        table_clear(_cover)
        _cover_revision = _cover_revision + 1
        _cover_dirty = false
        _cover_filled = false
        _floor_wanted = false
        _holds_state = true

        for i = 1, fog_count do
            local unit = fog_units[i]

            if _safe_unit_alive(unit) then
                local components = component_system:get_components(unit, FOG_COMPONENT_NAME)
                local component_count = #components
                local component = components[component_count]

                if component ~= nil then
                    local cloud = {
                        unit = unit,
                        component = component,
                        text = "-",
                        tintable = _fog_is_tintable(component_system, unit),
                        active = false,
                        warning = false,
                        phase = "dormant",
                        footprint = nil,
                    }

                    cloud_count = cloud_count + 1
                    clouds[cloud_count] = cloud

                    for c = 1, component_count do
                        local key = _group_key(components[c], unit, "section")

                        if key ~= nil then
                            local group = clouds_by_key[key]

                            if group == nil then
                                group = {}
                                clouds_by_key[key] = group
                            end

                            group[#group + 1] = cloud

                            if c == component_count then
                                cloud.text = string_format("%d/%d", (key - key % GROUP_KEY_STRIDE) / GROUP_KEY_STRIDE,
                                    key % GROUP_KEY_STRIDE)
                            end
                        end
                    end
                end
            end
        end

        for i = 1, coral_count do
            local unit = coral_units[i]
            local position = _safe_unit_position(unit)

            if position ~= nil then
                local components = component_system:get_components(unit, CORAL_COMPONENT_NAME)
                local component_count = #components

                if component_count > 0 then
                    local linked = {}
                    local linked_count = 0

                    for c = 1, component_count do
                        local key = _group_key(components[c], unit, "section_id")
                        local group = key ~= nil and clouds_by_key[key] or nil

                        for g = 1, group and #group or 0 do
                            linked_count = linked_count + 1
                            linked[linked_count] = group[g]
                        end
                    end

                    coral_count_found = coral_count_found + 1
                    corals[coral_count_found] = {
                        unit = unit,
                        components = components,
                        component_count = component_count,
                        clouds = linked,
                        cloud_count = linked_count,
                        position = position,
                        point_id = CORAL_POINT_ID_PREFIX .. tostring(coral_count_found),
                    }
                end
            end
        end

        _cloud_count = cloud_count
        _coral_count = coral_count_found
        _discovered_system = component_system
        _discovered_fog_count = fog_count
        _discovered_coral_count = coral_count
        _logged_discovery = false
    end

    --- Writes what the discovery found; a summary, then one line per cloud with its volume and buff data.
    -- Debug mode only, once per discovery. A cloud whose data cannot be read is written without it.
    local function _log_discovery()
        local tintable_count = 0
        local unlinked_count = 0

        for i = 1, _cloud_count do
            if _clouds[i].tintable then
                tintable_count = tintable_count + 1
            end
        end

        for i = 1, _coral_count do
            if _corals[i].cloud_count == 0 then
                unlinked_count = unlinked_count + 1
            end
        end

        mod:info(string_format(
            "[Radar] pox gas discovery | fog_units=%d clouds=%d tintable=%d coral_units=%d corals=%d unlinked_corals=%d",
            _discovered_fog_count,
            _cloud_count,
            tintable_count,
            _discovered_coral_count,
            _coral_count,
            unlinked_count
        ))

        local unit_api = Unit
        local component_system = _discovered_system

        for i = 1, _cloud_count do
            local cloud = _clouds[i]
            local unit = cloud.unit
            local position = _safe_unit_position(unit)
            local volume_text = "volume=false"
            local buff_text = "buff_volume=false"

            pcall(function()
                if unit_api.has_volume(unit, GAS_VOLUME_NAME) == true then
                    local point_count = 0

                    for _ in pairs(unit_api.volume_points(unit, GAS_VOLUME_NAME)) do
                        point_count = point_count + 1
                    end

                    volume_text = string_format("volume=true points=%d height=%s", point_count,
                        tostring(unit_api.volume_height and unit_api.volume_height(unit, GAS_VOLUME_NAME)))
                end

                local buff_volumes = component_system:get_components(unit, BUFF_VOLUME_COMPONENT_NAME)
                local buff_volume = buff_volumes[#buff_volumes]

                if buff_volume ~= nil then
                    buff_text = string_format("buff_volume=true buff=%s heroes=%s villains=%s side=%s inverse=%s",
                        tostring(buff_volume:get_data(unit, "buff_template_name")),
                        tostring(buff_volume:get_data(unit, "heroes_buff_template_name")),
                        tostring(buff_volume:get_data(unit, "villains_buff_template_name")),
                        tostring(buff_volume:get_data(unit, "affected_side_name")),
                        tostring(buff_volume:get_data(unit, "inverse")))
                end
            end)

            mod:info(string_format(
                "[Radar] pox gas cloud | cloud=%s index=%d pos=%s tintable=%s phase=%s %s %s",
                cloud.text,
                i,
                position and string_format("%.1f,%.1f,%.1f", position.x, position.y, position.z) or "-",
                tostring(cloud.tintable),
                cloud.phase,
                volume_text,
                buff_text
            ))
        end
    end

    -- ----------------------------------------------------------------------------
    -- Phases and coral markers
    -- ----------------------------------------------------------------------------

    --- Reads every cloud's phase from its fog component and returns whether the floor cover has work.
    -- A cloud is active while the game shows its fog, through its fade as well, and warns while
    -- its low gas runs. A change of any active flag makes the cover rebuild. In debug mode each
    -- phase change is written with the gameplay time.
    -- bool: debug_logs whether debug logs are on
    -- treturn: bool whether a tintable cloud warns or is active
    -- treturn: bool whether a cloud's unit is gone, so the discovery has to run again
    local function _read_phases(debug_logs)
        local clouds = _clouds
        local floor_work = false
        local unit_gone = false

        for i = 1, _cloud_count do
            local cloud = clouds[i]
            local component = cloud.component
            local active = false
            local warning = false

            if _safe_unit_alive(cloud.unit) then
                active = rawget(component, "_volume_enabled") == true
                warning = not active and rawget(component, "_low_gas_created") == true
            else
                unit_gone = true
            end

            if active ~= cloud.active then
                cloud.active = active
                _cover_dirty = true
            end

            cloud.warning = warning

            if cloud.tintable and (active or warning) then
                floor_work = true
            end

            if debug_logs then
                local phase = "dormant"

                if active then
                    phase = rawget(component, "_fade_time") ~= nil and "fading" or "active"
                elseif warning then
                    phase = "warning"
                end

                if phase ~= cloud.phase then
                    cloud.phase = phase
                    mod:info(string_format("[Radar] pox gas phase | cloud=%s index=%d phase=%s t=%.2f", cloud.text, i,
                        phase, _safe_gameplay_time() or 0))
                end
            end
        end

        return floor_work, unit_gone
    end

    --- Tracks every coral as a radar point of the kind its phase gives.
    -- Active while a cloud of its group is, warning while a cloud of its group or one of its own
    -- components warns, and the plain kind otherwise. A coral whose unit is gone is left out.
    local function _track_corals()
        local corals = _corals

        for i = 1, _coral_count do
            local coral = corals[i]

            if _safe_unit_alive(coral.unit) then
                local kind = CORAL_KIND
                local clouds = coral.clouds
                local warning = false

                for c = 1, coral.cloud_count do
                    local cloud = clouds[c]

                    if cloud.active then
                        kind = CORAL_ACTIVE_KIND

                        break
                    end

                    warning = warning or cloud.warning
                end

                if kind == CORAL_KIND then
                    local components = coral.components

                    for c = 1, coral.component_count do
                        warning = warning or rawget(components[c], "_low_gas_created") == true
                    end

                    if warning then
                        kind = CORAL_WARNING_KIND
                    end
                end

                _track_point(coral.point_id, kind, coral.position, POX_GAS_SOURCE)
            end
        end
    end

    --- Writes whether the game's own gas test holds at the Radar player's feet, whenever that changes.
    -- Debug mode only. The test is the one the game runs for a unit, its position 0.1 m up against
    -- the volume of every active cloud, so the line can be set against the gas effect on screen.
    -- A test the engine refuses reads as outside, so the capture never costs the scan.
    local function _log_exposure()
        local radar_player = _radar_player()
        local position = radar_player.usable and radar_player.position or nil
        local unit_api = Unit
        local vector3 = Vector3
        local exposure = "none"

        if position ~= nil and unit_api and vector3 then
            for i = 1, _cloud_count do
                local cloud = _clouds[i]

                if cloud.active and cloud.tintable and _safe_unit_alive(cloud.unit) then
                    local ok, inside = pcall(unit_api.is_point_inside_volume, cloud.unit, GAS_VOLUME_NAME,
                        vector3(position.x, position.y, position.z + SAMPLE_HEIGHT))

                    if ok and inside == true then
                        exposure = cloud.text

                        break
                    end
                end
            end
        end

        if exposure ~= _logged_exposure then
            _logged_exposure = exposure
            mod:info(string_format("[Radar] pox gas exposure | inside=%s t=%.2f", exposure, _safe_gameplay_time() or 0))
        end
    end

    --- Runs one Pox Gas scan; inside `pcall` from `_scan_pox_gas`.
    -- Stops before any discovery outside a Pox Gas mission and while both the coral markers and
    -- the floor tint are off, dropping whatever an earlier scan held.
    local function _scan()
        if not _mission_has_pox_gas() then
            _drop_state()

            return
        end

        local corals_enabled = _kind_enabled(CORAL_KIND)
        local floor_enabled = mod:get(FLOOR_SETTING_ID) ~= false

        if not corals_enabled and not floor_enabled then
            _drop_state()

            return
        end

        local component_system = _safe_extension_system("component_system")
        local get_units = component_system and component_system.get_units_from_component_name

        if type(get_units) ~= "function" or type(component_system.get_components) ~= "function" then
            _drop_state()

            return
        end

        local fog_units = get_units(component_system, FOG_COMPONENT_NAME)
        local coral_units = get_units(component_system, CORAL_COMPONENT_NAME)
        local fog_count = #fog_units
        local coral_count = #coral_units

        if component_system ~= _discovered_system or fog_count ~= _discovered_fog_count
            or coral_count ~= _discovered_coral_count then
            _discover(component_system, fog_units, fog_count, coral_units, coral_count)
        end

        local debug_logs = _debug_logs_on()

        if debug_logs and not _logged_discovery then
            _logged_discovery = true
            _log_discovery()
        end

        local floor_work, unit_gone = _read_phases(debug_logs)

        _floor_wanted = floor_enabled and floor_work

        if corals_enabled then
            _track_corals()
        end

        if debug_logs then
            _log_exposure()
        end

        if unit_gone then
            _discovered_fog_count = -1
        end
    end

    --- Reads the mission's Pox Gas and tracks its corals; called on the droppable scan tick.
    -- A failure drops the state, rests the scan for `SCAN_FAILURE_COOLDOWN` seconds and is logged
    -- once in debug mode, so a changed game interface costs the feature and nothing else.
    function _scan_pox_gas()
        local now = _safe_gameplay_time() or 0

        if now < _retry_t and _retry_t - now <= SCAN_FAILURE_COOLDOWN then
            return
        end

        local ok, failure = pcall(_scan)

        if not ok then
            _retry_t = now + SCAN_FAILURE_COOLDOWN
            _holds_state = true
            _drop_state()
            _log_failure("scan", failure)
        end
    end

    --- Clears every cloud, coral, footprint and log state for a new mission.
    function _reset_pox_gas_state()
        _holds_state = true
        _drop_state()
        _retry_t = 0
        _last_logged_failure = nil
    end

    -- ----------------------------------------------------------------------------
    -- Footprints
    -- ----------------------------------------------------------------------------

    --- Returns whether a floor point lies in the gas volume being sampled, tested as the game tests a unit.
    -- treturn: bool
    local function _inside(x, y, z)
        _sample_count = _sample_count + 1

        return _sample_volume(_sample_unit, GAS_VOLUME_NAME, _sample_vector(x, y, z + SAMPLE_HEIGHT)) == true
    end

    --- Appends one inside piece, a triangle seen from above, to the pieces of the current triangle.
    -- A piece without area to speak of, such as the sliver left where the boundary runs through a
    -- corner, is dropped.
    local function _add_piece(x1, y1, x2, y2, x3, y3)
        local double_area = (x2 - x1) * (y3 - y1) - (x3 - x1) * (y2 - y1)

        if double_area < 0 then
            double_area = -double_area
        end

        if double_area < MIN_PIECE_DOUBLE_AREA then
            return
        end

        local pieces = _scratch_pieces
        local n = _piece_count

        pieces[n + 1] = x1
        pieces[n + 2] = y1
        pieces[n + 3] = x2
        pieces[n + 4] = y2
        pieces[n + 5] = x3
        pieces[n + 6] = y3
        _piece_count = n + 6
        _piece_double_area = _piece_double_area + double_area
    end

    --- Returns where the volume's boundary crosses the edge from an inside point to an outside point.
    -- Halves the edge `BISECT_STEPS` times, sampling along it at the edge's own height, and
    -- answers the middle of what is left. When no sample past the inside point lies inside, the
    -- boundary runs through that point, and the point itself is the crossing.
    -- treturn: number x of the crossing
    -- treturn: number y of the crossing
    local function _crossing(inside_x, inside_y, inside_z, outside_x, outside_y, outside_z)
        local low = 0
        local high = 1

        for _ = 1, BISECT_STEPS do
            local middle = (low + high) * 0.5

            if _inside(inside_x + (outside_x - inside_x) * middle, inside_y + (outside_y - inside_y) * middle,
                    inside_z + (outside_z - inside_z) * middle) then
                low = middle
            else
                high = middle
            end
        end

        if low == 0 then
            return inside_x, inside_y
        end

        local f = (low + high) * 0.5

        return inside_x + (outside_x - inside_x) * f, inside_y + (outside_y - inside_y) * f
    end

    --- Adds the inside part of a triangle with one corner inside; the corner and its two crossings.
    local function _add_corner_piece(inside_x, inside_y, inside_z, x2, y2, z2, x3, y3, z3)
        local cross2_x, cross2_y = _crossing(inside_x, inside_y, inside_z, x2, y2, z2)
        local cross3_x, cross3_y = _crossing(inside_x, inside_y, inside_z, x3, y3, z3)

        _add_piece(inside_x, inside_y, cross2_x, cross2_y, cross3_x, cross3_y)
    end

    --- Adds the inside part of a triangle with one corner outside; the two inside corners and their crossings.
    local function _add_edge_pieces(outside_x, outside_y, outside_z, x2, y2, z2, x3, y3, z3)
        local cross2_x, cross2_y = _crossing(x2, y2, z2, outside_x, outside_y, outside_z)
        local cross3_x, cross3_y = _crossing(x3, y3, z3, outside_x, outside_y, outside_z)

        _add_piece(x2, y2, x3, y3, cross3_x, cross3_y)
        _add_piece(x2, y2, cross3_x, cross3_y, cross2_x, cross2_y)
    end

    --- Classifies one triangle against the gas volume and collects its inside pieces.
    -- A triangle with an edge over the leaf length is split into four at its edge midpoints and
    -- each part classified in turn; four whole parts make a whole triangle again. A leaf is whole
    -- or empty by its corners, and with mixed corners its inside part is cut off along the two
    -- crossings. A whole triangle adds no piece; its caller does when a sibling is not whole.
    -- treturn: int `COVER_ALL`, `COVER_SOME` or `COVER_NONE`
    local function _classify(x1, y1, z1, in1, x2, y2, z2, in2, x3, y3, z3, in3, depth)
        local dx = x2 - x1
        local dy = y2 - y1
        local dz = z2 - z1
        local longest = dx * dx + dy * dy + dz * dz

        dx = x3 - x2
        dy = y3 - y2
        dz = z3 - z2

        local edge = dx * dx + dy * dy + dz * dz

        if edge > longest then
            longest = edge
        end

        dx = x1 - x3
        dy = y1 - y3
        dz = z1 - z3
        edge = dx * dx + dy * dy + dz * dz

        if edge > longest then
            longest = edge
        end

        if longest > LEAF_EDGE_SQ and depth < MAX_SPLIT_DEPTH then
            local x12, y12, z12 = (x1 + x2) * 0.5, (y1 + y2) * 0.5, (z1 + z2) * 0.5
            local x23, y23, z23 = (x2 + x3) * 0.5, (y2 + y3) * 0.5, (z2 + z3) * 0.5
            local x31, y31, z31 = (x3 + x1) * 0.5, (y3 + y1) * 0.5, (z3 + z1) * 0.5
            local in12 = _inside(x12, y12, z12)
            local in23 = _inside(x23, y23, z23)
            local in31 = _inside(x31, y31, z31)
            local next_depth = depth + 1
            local part1 = _classify(x1, y1, z1, in1, x12, y12, z12, in12, x31, y31, z31, in31, next_depth)
            local part2 = _classify(x12, y12, z12, in12, x2, y2, z2, in2, x23, y23, z23, in23, next_depth)
            local part3 = _classify(x31, y31, z31, in31, x23, y23, z23, in23, x3, y3, z3, in3, next_depth)
            local part4 = _classify(x12, y12, z12, in12, x23, y23, z23, in23, x31, y31, z31, in31, next_depth)

            if part1 == COVER_ALL and part2 == COVER_ALL and part3 == COVER_ALL and part4 == COVER_ALL then
                return COVER_ALL
            end

            if part1 == COVER_NONE and part2 == COVER_NONE and part3 == COVER_NONE and part4 == COVER_NONE then
                return COVER_NONE
            end

            if part1 == COVER_ALL then
                _add_piece(x1, y1, x12, y12, x31, y31)
            end

            if part2 == COVER_ALL then
                _add_piece(x12, y12, x2, y2, x23, y23)
            end

            if part3 == COVER_ALL then
                _add_piece(x31, y31, x23, y23, x3, y3)
            end

            if part4 == COVER_ALL then
                _add_piece(x12, y12, x23, y23, x31, y31)
            end

            return COVER_SOME
        end

        if in1 then
            if in2 then
                if in3 then
                    return COVER_ALL
                end

                _add_edge_pieces(x3, y3, z3, x1, y1, z1, x2, y2, z2)
            elseif in3 then
                _add_edge_pieces(x2, y2, z2, x3, y3, z3, x1, y1, z1)
            else
                _add_corner_piece(x1, y1, z1, x2, y2, z2, x3, y3, z3)
            end
        elseif in2 then
            if in3 then
                _add_edge_pieces(x1, y1, z1, x2, y2, z2, x3, y3, z3)
            else
                _add_corner_piece(x2, y2, z2, x3, y3, z3, x1, y1, z1)
            end
        elseif in3 then
            _add_corner_piece(x3, y3, z3, x1, y1, z1, x2, y2, z2)
        else
            return COVER_NONE
        end

        return COVER_SOME
    end

    --- Lists the navmesh triangles that can touch a cloud's volume, seen from above.
    -- The volume's points give its horizontal bounds, and a triangle is a candidate when its
    -- bounding circle reaches into them at any height; the samples decide the height. Raises when
    -- the unit or its volume points are gone.
    -- tab: cloud cloud record
    -- tab: geometry navmesh geometry buffers
    -- tab: footprint footprint being built
    local function _collect_candidates(cloud, geometry, footprint)
        local unit = cloud.unit

        if not _safe_unit_alive(unit) then
            error("the fog unit is gone")
        end

        local min_x, max_x = math_huge, -math_huge
        local min_y, max_y = math_huge, -math_huge

        for _, point in pairs(Unit.volume_points(unit, GAS_VOLUME_NAME)) do
            local x, y = point.x, point.y

            if x < min_x then
                min_x = x
            end

            if x > max_x then
                max_x = x
            end

            if y < min_y then
                min_y = y
            end

            if y > max_y then
                max_y = y
            end
        end

        if min_x > max_x then
            error("the gas volume has no points")
        end

        local half_x = (max_x - min_x) * 0.5
        local half_y = (max_y - min_y) * 0.5
        local bucket_count = mod:get_navmesh_nearby_buckets(min_x + half_x, min_y + half_y,
            math_sqrt(half_x * half_x + half_y * half_y) + geometry.max_radius, _scratch_buckets)
        local mid_x, mid_y, radius = geometry.mid_x, geometry.mid_y, geometry.radius
        local candidates = footprint.candidates
        local count = 0

        for b = 1, bucket_count do
            local bucket = _scratch_buckets[b]

            for j = 1, #bucket do
                local i = bucket[j]
                local x = mid_x[i]
                local y = mid_y[i]
                local reach = radius[i]

                if x + reach >= min_x and x - reach <= max_x and y + reach >= min_y and y - reach <= max_y then
                    count = count + 1
                    candidates[count] = i
                end
            end
        end

        footprint.candidate_count = count
    end

    --- Classifies a cloud's candidate triangles until the sample budget is used up or none are left.
    -- Whole triangles go into the footprint's `full` list and cut ones into `partial` with their
    -- pieces. Raises when the unit is gone or the engine refuses the test.
    -- tab: cloud cloud record
    -- tab: geometry navmesh geometry buffers
    -- tab: footprint footprint being built
    -- int: budget samples this call may still take
    local function _classify_candidates(cloud, geometry, footprint, budget)
        local unit = cloud.unit

        if not _safe_unit_alive(unit) then
            error("the fog unit is gone")
        end

        _sample_volume = Unit.is_point_inside_volume
        _sample_vector = Vector3
        _sample_unit = unit

        local ax, ay, az = geometry.ax, geometry.ay, geometry.az
        local bx, by, bz = geometry.bx, geometry.by, geometry.bz
        local cx, cy, cz = geometry.cx, geometry.cy, geometry.cz
        local candidates = footprint.candidates
        local candidate_count = footprint.candidate_count
        local cursor = footprint.cursor
        local limit = _sample_count + budget

        while cursor < candidate_count and _sample_count < limit do
            cursor = cursor + 1

            local i = candidates[cursor]
            local x1, y1, z1 = ax[i], ay[i], az[i]
            local x2, y2, z2 = bx[i], by[i], bz[i]
            local x3, y3, z3 = cx[i], cy[i], cz[i]

            _piece_count = 0
            _piece_double_area = 0

            local covered = _classify(x1, y1, z1, _inside(x1, y1, z1), x2, y2, z2, _inside(x2, y2, z2),
                x3, y3, z3, _inside(x3, y3, z3), 0)

            if covered == COVER_ALL then
                local full_count = footprint.full_count + 1

                footprint.full_count = full_count
                footprint.full[full_count] = i
            elseif covered == COVER_SOME and _piece_count > 0 then
                local pieces = { n = _piece_count, area = _piece_double_area * 0.5 }
                local partial_count = footprint.partial_count + 1

                for p = 1, _piece_count do
                    pieces[p] = _scratch_pieces[p]
                end

                footprint.partial_count = partial_count
                footprint.partial_index[partial_count] = i
                footprint.partial_pieces[partial_count] = pieces
            end
        end

        footprint.cursor = cursor
        footprint.done = cursor >= candidate_count
    end

    --- Builds a cloud's footprint a budget of samples further and returns the samples left over.
    -- The first call lists the candidates. A failing step switches the cloud's tint off for the
    -- mission and is logged once in debug mode; a finished footprint makes the cover rebuild and,
    -- in debug mode, writes what it took.
    -- tab: cloud cloud record
    -- tab: geometry navmesh geometry buffers
    -- int: budget samples this call may take
    -- treturn: int samples left
    local function _build_step(cloud, geometry, budget)
        local footprint = cloud.footprint
        local ok, failure = true, nil

        if footprint == nil then
            footprint = {
                done = false,
                candidates = {},
                candidate_count = 0,
                cursor = 0,
                full = {},
                full_count = 0,
                partial_index = {},
                partial_pieces = {},
                partial_count = 0,
                samples = 0,
                steps = 0,
            }
            cloud.footprint = footprint
            ok, failure = pcall(_collect_candidates, cloud, geometry, footprint)
        end

        local samples_before = _sample_count

        if ok then
            ok, failure = pcall(_classify_candidates, cloud, geometry, footprint, budget)
        end

        local used = _sample_count - samples_before

        _sample_unit = nil

        if not ok then
            cloud.tintable = false
            cloud.footprint = nil
            _cover_dirty = true
            _log_failure("footprint", failure)

            return budget - used
        end

        footprint.samples = footprint.samples + used
        footprint.steps = footprint.steps + 1

        if footprint.done then
            _cover_dirty = true

            if _debug_logs_on() then
                mod:info(string_format(
                    "[Radar] pox gas footprint | cloud=%s candidates=%d full=%d partial=%d samples=%d steps=%d",
                    cloud.text,
                    footprint.candidate_count,
                    footprint.full_count,
                    footprint.partial_count,
                    footprint.samples,
                    footprint.steps
                ))
            end
        end

        return budget - used
    end

    --- Rebuilds the cover as the union of the finished footprints of the active clouds.
    -- A triangle whole in any footprint is whole. A triangle cut by one footprint takes that
    -- footprint's pieces, and one cut by several takes the pieces that cover the most of it, so
    -- no part is tinted twice and clouds that end on one line, as neighbouring volumes do, tint
    -- up to that line. Where two clouds cut one triangle from different sides, the smaller part
    -- stays untinted, less than a triangle.
    local function _rebuild_cover()
        local cover = _cover
        local clouds = _clouds
        local filled = false

        table_clear(cover)

        for i = 1, _cloud_count do
            local cloud = clouds[i]
            local footprint = cloud.footprint

            if cloud.active and cloud.tintable and footprint ~= nil and footprint.done then
                local full = footprint.full

                for k = 1, footprint.full_count do
                    cover[full[k]] = true
                end

                filled = filled or footprint.full_count > 0 or footprint.partial_count > 0
            end
        end

        for i = 1, _cloud_count do
            local cloud = clouds[i]
            local footprint = cloud.footprint

            if cloud.active and cloud.tintable and footprint ~= nil and footprint.done then
                local partial_index = footprint.partial_index
                local partial_pieces = footprint.partial_pieces

                for k = 1, footprint.partial_count do
                    local index = partial_index[k]
                    local covered = cover[index]

                    if covered == nil or covered ~= true and partial_pieces[k].area > covered.area then
                        cover[index] = partial_pieces[k]
                    end
                end
            end
        end

        _cover_filled = filled
        _cover_dirty = false
        _cover_revision = _cover_revision + 1
    end

    --- Advances the footprints of the clouds that need one, the active ones before the warning ones.
    -- tab: geometry navmesh geometry buffers
    local function _build_footprints(geometry)
        local clouds = _clouds
        local budget = SAMPLE_BUDGET

        for pass = 1, 2 do
            for i = 1, _cloud_count do
                local cloud = clouds[i]

                if cloud.tintable and (pass == 1 and cloud.active or pass == 2 and cloud.warning) then
                    local footprint = cloud.footprint

                    if footprint == nil or not footprint.done then
                        budget = _build_step(cloud, geometry, budget)

                        if budget <= 0 then
                            return
                        end
                    end
                end
            end
        end
    end

    --- Returns which Live scan triangles lie in active Pox Gas, for the navmesh renderer's tint.
    -- Called on every Live scan draw, and answers nil at once unless the floor tint is on and a
    -- tintable cloud warns or is active. Otherwise it drops the footprints of another geometry
    -- revision, advances the footprints still being built by one budget of samples and, when a
    -- cloud switched or a footprint finished, rebuilds the cover.
    -- tab: geometry navmesh geometry buffers the triangle indices refer to
    -- treturn: ?tab map from triangle index to true, for a whole triangle, or to its inside
    --   pieces, a flat list of `n` numbers, six per piece (x and y of three corners in world
    --   space), with their `area`; nil while no floor is covered
    -- treturn: ?int cover revision, which grows whenever the map changes
    function mod:get_pox_gas_floor_cover(geometry)
        if not _floor_wanted then
            return nil, nil
        end

        local revision = geometry.revision

        if geometry ~= _footprint_geometry or revision ~= _footprint_revision then
            for i = 1, _cloud_count do
                _clouds[i].footprint = nil
            end

            _footprint_geometry = geometry
            _footprint_revision = revision
            _cover_dirty = true
        end

        _build_footprints(geometry)

        if _cover_dirty then
            _rebuild_cover()
        end

        if not _cover_filled then
            return nil, nil
        end

        return _cover, _cover_revision
    end

    -- ----------------------------------------------------------------------------
    -- DMF callbacks
    -- ----------------------------------------------------------------------------

    local previous_on_disabled = mod.on_disabled

    --- DMF callback, chained after any previously installed handler; drops the gas state.
    -- Radar's update stops while it is disabled, so nothing else would clear a cover left behind.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_disabled = function(...)
        if previous_on_disabled then
            previous_on_disabled(...)
        end

        _reset_pox_gas_state()
    end
end
