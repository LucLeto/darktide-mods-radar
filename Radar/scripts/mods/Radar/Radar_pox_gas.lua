--- Pox Gas on the radar; the mission's gas zones as floor blocks and the state of the hazard indicator.
-- Covers the mission gas run by the `mutator_toxic_gas_volumes` mutator, which is the Pox Gas
-- condition and every condition combined with it. That mutator's lookup is the scope gate, so
-- the gas of the Karnak Twins and of Expedition events, which place the same fog units, and a
-- Tox Bomber's gas stay out.
--
-- The server alone runs the gas timers. A client reads what the game mirrors to it; each
-- `ToxicGasFog` component's visibility (`_volume_enabled`, also replayed to a joining player) and
-- low gas warning (`_low_gas_created`, never replayed). The fields are read with `rawget` on
-- every droppable scan, so a destroyed component is safe to ask, a mod reload loses nothing and
-- no component is hooked. A cloud is active while the game shows its fog, which is as long as
-- its gas hurts, and warns while its low gas runs, the game's 8.5 seconds before that.
--
-- Gas only acts through the `BuffVolume` on a fog unit, which tests a unit's position 0.1 m up
-- against the unit's `volume`. Both parts of this module ask the engine that same question.
--
-- A cloud's footprint is the set of cells of a world-aligned one metre grid whose centre lies in
-- the volume, asked at the middle of the volume's height and kept as runs of cells per row. It
-- is sampled a budget of cells per scan, the clouds that warn or are active first and the rest
-- of the mission's clouds after them, so a zone is usually known before its gas starts. A gas
-- zone is the union of the finished footprints of the clouds in one phase; the warning zone,
-- which is drawn faint, and the active zone. Within a zone no cell is covered twice, each row's
-- cells become runs and equal runs of neighbouring rows one rectangle, and a zone is rebuilt
-- only when a cloud of its phase changes. A rectangle carries the height the floor rules of
-- `ui/Radar_hazard_patch_renderer.lua` judge it by, which draws the zones with every map
-- geometry source.
--
-- The indicator state says where the Radar player stands; outside every gas volume, inside one
-- whose gas is off, inside one that warns, or inside active gas. The time a warning has left
-- comes from the game's own timer where this machine runs it, the host, and from the first
-- sight of the low gas plus the game's warning time on a client.
--
-- A fog without a `BuffVolume`, with an inverted one or without a readable volume is left out of
-- both parts, and a failing engine call costs that cloud alone.
--
-- Installer module, installed with the feature modules into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_scan_pox_gas` and `_reset_pox_gas_state`, the `mod` methods
-- `get_pox_gas_patches` for `ui/Radar_hazard_patch_renderer.lua` and `get_pox_gas_indicator` for
-- `ui/Radar_pox_gas_indicator.lua`, and chains `mod.on_disabled`. Relies on
-- `_safe_extension_system`, `_safe_unit_alive`, `_safe_unit_position`, `_safe_gameplay_time` and
-- `_radar_player` from `Radar_runtime_helpers.lua`.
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
    local math_floor = math.floor
    local math_huge = math.huge
    local string_format = string.format
    local table_sort = table.sort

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
    local BUFF_VOLUME_COMPONENT_NAME = "BuffVolume"
    local GAS_VOLUME_NAME = "volume"

    --- Settings that switch the floor zones and the hazard indicator, each on unless it is switched off.
    local FLOOR_SETTING_ID = "show_pox_gas_floor"
    local INDICATOR_SETTING_ID = "show_pox_gas_indicator"

    --- Seconds the scan rests after a failure before it tries again.
    local SCAN_FAILURE_COOLDOWN = 5

    --- Seconds from a cloud's low gas to its harmful gas; the mutator's own activating time.
    local WARNING_DURATION = 8.5

    --- Indicator states; hidden, then the four the indicator shows.
    -- Safe outside every gas volume, potential inside one whose gas is off, imminent inside one
    -- that warns and active inside harmful gas.
    local INDICATOR_HIDDEN = 0
    local INDICATOR_SAFE = 1
    local INDICATOR_POTENTIAL = 2
    local INDICATOR_IMMINENT = 3
    local INDICATOR_ACTIVE = 4
    local INDICATOR_STATE_NAMES = { "safe", "potential", "imminent", "active" }

    --- Footprint sampling.
    -- The Radar player's position is tested `SAMPLE_HEIGHT` metres up, as the game tests a unit.
    -- A volume `MAX_FOOTPRINT_SPAN` metres wide or wider, or farther than `MAX_COORDINATE` metres
    -- from the world's origin, is left out. A scan samples up to `NEEDED_SAMPLE_BUDGET` cells
    -- while a cloud that warns or is active lacks its footprint and `IDLE_SAMPLE_BUDGET` cells
    -- otherwise; the row that reaches the budget is finished first.
    local SAMPLE_HEIGHT = 0.1
    local MAX_FOOTPRINT_SPAN = 256
    local MAX_COORDINATE = 4000
    local NEEDED_SAMPLE_BUDGET = 1024
    local IDLE_SAMPLE_BUDGET = 256

    --- Packing of a run of cells into one sortable number; its row, its first column, its length
    -- less one, then its cloud's place in the cloud list. Rows and columns are offset by
    -- `COORDINATE_OFFSET`.
    local COORDINATE_OFFSET = 4096
    local COORDINATE_STRIDE = 8192
    local LENGTH_STRIDE = 256
    local SLOT_STRIDE = 4096

    --- Zone building.
    -- Runs that touch within a row join while their heights differ by `ZONE_HEIGHT_STEP` metres
    -- at most; where two levels overlap, a cell belongs to the run that starts first.
    -- `CURRENT_FLOOR_HALF_DZ` is the patch renderer's current floor band, and
    -- `HAZARD_FAMILY_POX_GAS` the family index it colours a Pox Gas zone by.
    local ZONE_HEIGHT_STEP = 0.5
    local CURRENT_FLOOR_HALF_DZ = 2.5
    local HAZARD_FAMILY_POX_GAS = 5

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Discovered fog clouds, and the component system and unit count they were read from.
    -- A cloud is `{ unit, component, text, slot, readable, active, warning, warning_t, phase,
    -- host_entry, min_x, max_x, min_y, max_y, min_z, max_z, sample_z, block_z, col0, col1, row0,
    -- row1, next_row, footprint_done, runs, run_count, cells, samples, steps }`. `runs` holds
    -- three numbers per run of cells, its row, first column and last column. `_cloud_by_unit`
    -- maps a fog unit to its cloud, so a later discovery keeps what a cloud already knows.
    local _clouds = {}
    local _cloud_count = 0
    local _cloud_by_unit = {}
    local _discovered_system = nil
    local _discovered_fog_count = -1
    local _holds_state = false

    --- The host's own cloud list the clouds are linked to; nil on a client and false before the first look.
    local _host_list = false

    --- Whether a readable cloud may still lack its footprint.
    local _footprints_pending = false

    --- The two gas zones, shaped like hazard patches, and what they hold.
    -- `_zones` lists the warning zone and the active zone in the order they are drawn in. A zone
    -- is `{ family, faint, rects, rect_count, min_x, max_x, min_y, max_y, min_z, max_z }`;
    -- `rects` holds five numbers per rectangle, its world `x0, y0, x1, y1` and its height `z`,
    -- and entries past `rect_count` rectangles are stale. A dirty zone is rebuilt on the next
    -- scan, and `_zone_rect_total` counts the rectangles of both.
    local _warning_zone = {
        family = HAZARD_FAMILY_POX_GAS,
        faint = true,
        rects = {},
        rect_count = 0,
        min_x = 0,
        max_x = 0,
        min_y = 0,
        max_y = 0,
        min_z = 0,
        max_z = 0,
    }
    local _active_zone = {
        family = HAZARD_FAMILY_POX_GAS,
        faint = false,
        rects = {},
        rect_count = 0,
        min_x = 0,
        max_x = 0,
        min_y = 0,
        max_y = 0,
        min_z = 0,
        max_z = 0,
    }
    local _zones = { _warning_zone, _active_zone }
    local _warning_dirty = false
    local _active_dirty = false
    local _zone_rect_total = 0

    --- Scratch state of a zone rebuild; the packed runs with the number of entries the last use
    -- left, and the rectangles the previous and the current row touched.
    local _scratch_keys = {}
    local _scratch_key_count = 0
    local _scratch_open = {}
    local _scratch_next_open = {}

    --- Indicator state of the last scan, and the gameplay time the gas around the player turns harmful.
    local _indicator_state = INDICATOR_HIDDEN
    local _indicator_activate_t = 0

    --- Failure and debug log state; the time the scan may run again, the last failure and
    -- indicator line written, and whether the discovery was written.
    local _retry_t = 0
    local _last_logged_failure = nil
    local _logged_discovery = false
    local _logged_indicator = nil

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

    --- Returns the mission's Pox Gas mutator, or nil when the mission runs none.
    -- Asked on every scan; the lookup is one table read on the game's side.
    -- treturn: ?tab mutator
    local function _pox_gas_mutator()
        local managers = Managers
        local state_managers = managers and managers.state
        local mutator_manager = state_managers and state_managers.mutator

        if type(mutator_manager) ~= "table" then
            return nil
        end

        local mutator = mutator_manager.mutator

        if type(mutator) ~= "function" then
            return nil
        end

        return mutator(mutator_manager, POX_GAS_MUTATOR_NAME)
    end

    --- Empties both gas zones.
    local function _clear_zones()
        _warning_zone.rect_count = 0
        _active_zone.rect_count = 0
        _zone_rect_total = 0
    end

    --- Drops every cloud, footprint and zone and hides the indicator, unless nothing is held.
    local function _drop_state()
        if not _holds_state then
            return
        end

        table_clear(_clouds)
        table_clear(_cloud_by_unit)
        _cloud_count = 0
        _discovered_system = nil
        _discovered_fog_count = -1
        _host_list = false
        _footprints_pending = false
        _clear_zones()
        _warning_dirty = false
        _active_dirty = false
        _indicator_state = INDICATOR_HIDDEN
        _indicator_activate_t = 0
        _logged_discovery = false
        _logged_indicator = nil
        _holds_state = false
    end

    -- ----------------------------------------------------------------------------
    -- Discovery
    -- ----------------------------------------------------------------------------

    --- Returns a fog component's group as text, its section and its id.
    -- tab: component fog component
    -- param: unit fog unit
    -- treturn: string `section/id`, or `-` when either value is missing
    local function _group_text(component, unit)
        local section = tonumber(component:get_data(unit, "section"))
        local id = tonumber(component:get_data(unit, "id"))

        if section == nil or id == nil then
            return "-"
        end

        return string_format("%d/%d", section, id)
    end

    --- Reads a fog unit's gas volume into its cloud; run inside `pcall` by `_discover`.
    -- The game applies gas through the unit's last `BuffVolume`, inside the unit's volume; without
    -- that component, with an inverted one or without the volume there is nothing to read. The
    -- volume's points are its bottom corners in world space, and it reaches its height above
    -- them. The cells to sample are those whose centre lies within the points' bounds. The block
    -- height is the base lifted just enough for the renderer's current floor band to hold the
    -- whole volume, so a player anywhere inside it sees its blocks in the full look.
    -- tab: component_system component system
    -- tab: cloud cloud record
    -- treturn: bool whether the volume can be read
    local function _read_volume(component_system, cloud)
        local unit = cloud.unit
        local unit_api = Unit

        if type(unit_api) ~= "table" or type(unit_api.has_volume) ~= "function"
            or type(unit_api.is_point_inside_volume) ~= "function" or type(unit_api.volume_points) ~= "function"
            or type(unit_api.volume_height) ~= "function" then
            return false
        end

        local buff_volumes = component_system:get_components(unit, BUFF_VOLUME_COMPONENT_NAME)
        local buff_volume = buff_volumes[#buff_volumes]

        if buff_volume == nil or buff_volume:get_data(unit, "inverse") == true
            or unit_api.has_volume(unit, GAS_VOLUME_NAME) ~= true then
            return false
        end

        local min_x, max_x = math_huge, -math_huge
        local min_y, max_y = math_huge, -math_huge
        local min_z, max_z = math_huge, -math_huge
        local z_sum = 0
        local point_count = 0

        for _, point in pairs(unit_api.volume_points(unit, GAS_VOLUME_NAME)) do
            local x, y, z = point.x, point.y, point.z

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

            if z < min_z then
                min_z = z
            end

            if z > max_z then
                max_z = z
            end

            z_sum = z_sum + z
            point_count = point_count + 1
        end

        local height = unit_api.volume_height(unit, GAS_VOLUME_NAME)

        if not (point_count >= 3 and type(height) == "number" and height > 0 and height < math_huge
                and max_x - min_x < MAX_FOOTPRINT_SPAN and max_y - min_y < MAX_FOOTPRINT_SPAN
                and min_x >= -MAX_COORDINATE and max_x <= MAX_COORDINATE
                and min_y >= -MAX_COORDINATE and max_y <= MAX_COORDINATE
                and min_z >= -MAX_COORDINATE and max_z <= MAX_COORDINATE) then
            return false
        end

        local base = z_sum / point_count
        local lift = height - CURRENT_FLOOR_HALF_DZ

        if lift > height * 0.5 then
            lift = height * 0.5
        end

        if lift < 0 then
            lift = 0
        end

        cloud.min_x = min_x
        cloud.max_x = max_x
        cloud.min_y = min_y
        cloud.max_y = max_y
        cloud.min_z = min_z
        cloud.max_z = max_z + height
        cloud.sample_z = base + height * 0.5
        cloud.block_z = base + lift
        cloud.col0 = -math_floor(0.5 - min_x)
        cloud.col1 = math_floor(max_x - 0.5)
        cloud.row0 = -math_floor(0.5 - min_y)
        cloud.row1 = math_floor(max_y - 0.5)
        cloud.next_row = cloud.row0

        return true
    end

    --- Reads every fog cloud of the mission from the component system.
    -- One cloud per fog unit, read through its last fog component as the mutator drives it. A
    -- unit that already has a cloud keeps it, with its footprint and the time its warning was
    -- first seen. Runs once per mission and again when the unit list changes.
    -- tab: component_system component system
    -- tab: fog_units units with a fog component
    -- int: fog_count number of fog units
    local function _discover(component_system, fog_units, fog_count)
        local clouds = _clouds
        local cloud_by_unit = _cloud_by_unit
        local cloud_count = 0

        table_clear(clouds)
        _holds_state = true

        for i = 1, fog_count do
            local unit = fog_units[i]

            if _safe_unit_alive(unit) then
                local components = component_system:get_components(unit, FOG_COMPONENT_NAME)
                local component = components[#components]

                if component ~= nil then
                    local cloud = cloud_by_unit[unit]

                    if cloud == nil or cloud.component ~= component then
                        cloud = {
                            unit = unit,
                            component = component,
                            text = "-",
                            slot = 0,
                            readable = false,
                            active = false,
                            warning = false,
                            warning_t = nil,
                            phase = "dormant",
                            host_entry = nil,
                            min_x = 0,
                            max_x = 0,
                            min_y = 0,
                            max_y = 0,
                            min_z = 0,
                            max_z = 0,
                            sample_z = 0,
                            block_z = 0,
                            col0 = 0,
                            col1 = -1,
                            row0 = 0,
                            row1 = -1,
                            next_row = 0,
                            footprint_done = false,
                            runs = {},
                            run_count = 0,
                            cells = 0,
                            samples = 0,
                            steps = 0,
                        }

                        local ok, readable = pcall(_read_volume, component_system, cloud)

                        cloud.readable = ok and readable == true

                        if not ok then
                            _log_failure("volume", readable)
                        end
                    end

                    cloud.text = _group_text(component, unit)
                    cloud_count = cloud_count + 1
                    cloud.slot = cloud_count
                    clouds[cloud_count] = cloud
                end
            end
        end

        table_clear(cloud_by_unit)

        for i = 1, cloud_count do
            local cloud = clouds[i]

            cloud_by_unit[cloud.unit] = cloud
        end

        _cloud_count = cloud_count
        _discovered_system = component_system
        _discovered_fog_count = fog_count
        _host_list = false
        _footprints_pending = true
        _warning_dirty = true
        _active_dirty = true
        _logged_discovery = false
    end

    --- Writes what the discovery found; a summary, then one line per cloud with its volume and buff data.
    -- Debug mode only, once per discovery. A cloud whose buff data cannot be read is written without it.
    local function _log_discovery()
        local readable_count = 0

        for i = 1, _cloud_count do
            if _clouds[i].readable then
                readable_count = readable_count + 1
            end
        end

        mod:info(string_format("[Radar] pox gas discovery | fog_units=%d clouds=%d readable=%d", _discovered_fog_count,
            _cloud_count, readable_count))

        local component_system = _discovered_system

        for i = 1, _cloud_count do
            local cloud = _clouds[i]
            local unit = cloud.unit
            local position = _safe_unit_position(unit)
            local volume_text = "volume=false"
            local buff_text = "buff_volume=false"

            if cloud.readable then
                volume_text = string_format("volume=true size=%.1fx%.1f base=%.1f height=%.1f",
                    cloud.max_x - cloud.min_x, cloud.max_y - cloud.min_y, cloud.min_z, cloud.max_z - cloud.min_z)
            end

            pcall(function()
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
                "[Radar] pox gas cloud | cloud=%s index=%d pos=%s readable=%s phase=%s %s %s",
                cloud.text,
                i,
                position and string_format("%.1f,%.1f,%.1f", position.x, position.y, position.z) or "-",
                tostring(cloud.readable),
                cloud.phase,
                volume_text,
                buff_text
            ))
        end
    end

    --- Links every cloud to the host's own record of it, where this machine runs the gas.
    -- The mutator builds its cloud list once, on the host alone, and leaves out a cloud it found
    -- no floor for, which then never starts. A cloud's record holds the warning's own timer. The
    -- list is looked at again only when it is another table than the one linked, as after a
    -- discovery.
    -- tab: mutator the mission's Pox Gas mutator
    local function _link_host(mutator)
        local list = type(mutator) == "table" and rawget(mutator, "_alternating_gas_clouds") or nil

        if type(list) ~= "table" then
            list = nil
        end

        if list == _host_list then
            return
        end

        _host_list = list

        local clouds = _clouds

        for i = 1, _cloud_count do
            clouds[i].host_entry = nil
        end

        if list == nil then
            return
        end

        local cloud_by_unit = _cloud_by_unit

        for i = 1, #list do
            local entry = list[i]
            local unit = type(entry) == "table" and entry.cloud_unit or nil
            local cloud = unit ~= nil and cloud_by_unit[unit] or nil

            if cloud ~= nil then
                cloud.host_entry = entry
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Phases
    -- ----------------------------------------------------------------------------

    --- Reads every cloud's phase from its fog component.
    -- A cloud is active while the game shows its fog, through its fade as well, and warns while
    -- its low gas runs. A changed flag makes the zone of that phase rebuild, and the time a
    -- warning is first seen is kept for the indicator. In debug mode each phase change is written
    -- with the gameplay time.
    -- number: now gameplay time
    -- bool: debug_logs whether debug logs are on
    -- treturn: bool whether a cloud's unit is gone, so the discovery has to run again
    local function _read_phases(now, debug_logs)
        local clouds = _clouds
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
                cloud.readable = false
            end

            if active ~= cloud.active then
                cloud.active = active
                _active_dirty = true
            end

            if warning ~= cloud.warning then
                cloud.warning = warning
                cloud.warning_t = warning and now or nil
                _warning_dirty = true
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
                        phase, now))
                end
            end
        end

        return unit_gone
    end

    -- ----------------------------------------------------------------------------
    -- Footprints
    -- ----------------------------------------------------------------------------

    --- Samples a cloud's footprint a budget of cells further; run inside `pcall` by `_footprint_step`.
    -- Every cell of a row is asked at its centre and at the middle of the volume's height, and
    -- each stretch of cells inside becomes a run. Raises when the engine refuses the test.
    -- tab: cloud cloud record
    -- int: budget cells this call may sample before it finishes its row
    -- treturn: int cells sampled
    local function _sample_rows(cloud, budget)
        local is_inside = Unit.is_point_inside_volume
        local vector3 = Vector3
        local unit = cloud.unit
        local runs = cloud.runs
        local n = cloud.run_count * 3
        local cells = cloud.cells
        local col0, col1 = cloud.col0, cloud.col1
        local row, row1 = cloud.next_row, cloud.row1
        local z = cloud.sample_z
        local used = 0

        while row <= row1 and used < budget do
            local y = row + 0.5
            local start = nil

            for col = col0, col1 do
                if is_inside(unit, GAS_VOLUME_NAME, vector3(col + 0.5, y, z)) == true then
                    if start == nil then
                        start = col
                    end
                elseif start ~= nil then
                    runs[n + 1] = row
                    runs[n + 2] = start
                    runs[n + 3] = col - 1
                    n = n + 3
                    cells = cells + col - start
                    start = nil
                end
            end

            if start ~= nil then
                runs[n + 1] = row
                runs[n + 2] = start
                runs[n + 3] = col1
                n = n + 3
                cells = cells + col1 - start + 1
            end

            used = used + col1 - col0 + 1
            row = row + 1
        end

        cloud.run_count = n / 3
        cloud.cells = cells
        cloud.next_row = row
        cloud.footprint_done = row > row1

        return used
    end

    --- Advances a cloud's footprint and returns the cells it sampled.
    -- A failing step switches the cloud off for the mission and is logged once in debug mode; a
    -- finished footprint makes the zone of the cloud's phase rebuild and, in debug mode, writes
    -- what it took.
    -- tab: cloud cloud record
    -- int: budget cells this call may sample
    -- treturn: int cells sampled
    local function _footprint_step(cloud, budget)
        local ok, used = pcall(_sample_rows, cloud, budget)

        if not ok then
            cloud.readable = false
            _log_failure("footprint", used)

            return 0
        end

        cloud.samples = cloud.samples + used
        cloud.steps = cloud.steps + 1

        if cloud.footprint_done then
            if cloud.warning then
                _warning_dirty = true
            end

            if cloud.active then
                _active_dirty = true
            end

            if _debug_logs_on() then
                mod:info(string_format(
                    "[Radar] pox gas footprint | cloud=%s index=%d cells=%d runs=%d samples=%d steps=%d",
                    cloud.text, cloud.slot, cloud.cells, cloud.run_count, cloud.samples, cloud.steps))
            end
        end

        return used
    end

    --- Advances the footprints still missing; the active clouds first, then the warning ones, then the rest.
    -- The first two passes may use the larger budget, so a zone that is about to matter is known
    -- within a scan or two, and the last pass the idle one.
    local function _build_footprints()
        local clouds = _clouds
        local used = 0

        for pass = 1, 3 do
            local limit = pass == 3 and IDLE_SAMPLE_BUDGET or NEEDED_SAMPLE_BUDGET

            if used >= limit then
                return
            end

            for i = 1, _cloud_count do
                local cloud = clouds[i]

                if cloud.readable and not cloud.footprint_done
                    and (pass == 3 or pass == 1 and cloud.active or pass == 2 and cloud.warning) then
                    used = used + _footprint_step(cloud, limit - used)

                    if used >= limit then
                        return
                    end
                end
            end
        end

        _footprints_pending = false
    end

    -- ----------------------------------------------------------------------------
    -- Zones
    -- ----------------------------------------------------------------------------

    --- Rebuilds a zone as the union of the finished footprints of the clouds in its phase.
    -- Every run of every such cloud is packed into one number. Sorted, the runs of a row follow
    -- each other by their first column, so one walk joins those that touch on one level, cuts a
    -- run that overlaps another level down to the cells past it, and turns each joined run into
    -- a rectangle one row deep. A run that equals one of the row before, in columns and level,
    -- makes that rectangle a row deeper instead. In debug mode a rebuild is written with what it
    -- made.
    -- tab: zone zone record
    -- bool: want_warning whether the zone is the warning zone, of the clouds that warn
    local function _rebuild_zone(zone, want_warning)
        local clouds = _clouds
        local keys = _scratch_keys
        local count = 0
        local cloud_total = 0

        for slot = 1, _cloud_count < SLOT_STRIDE and _cloud_count or SLOT_STRIDE - 1 do
            local cloud = clouds[slot]

            if cloud.footprint_done and cloud.readable and (want_warning and cloud.warning
                    or not want_warning and cloud.active) then
                local runs = cloud.runs

                cloud_total = cloud_total + 1

                for r = 0, cloud.run_count * 3 - 3, 3 do
                    local first = runs[r + 2]

                    count = count + 1
                    keys[count] = (((runs[r + 1] + COORDINATE_OFFSET) * COORDINATE_STRIDE + first + COORDINATE_OFFSET)
                        * LENGTH_STRIDE + runs[r + 3] - first) * SLOT_STRIDE + slot
                end
            end
        end

        for k = count + 1, _scratch_key_count do
            keys[k] = nil
        end

        _scratch_key_count = count

        if count > 1 then
            table_sort(keys)
        end

        local rects = zone.rects
        local open = _scratch_open
        local next_open = _scratch_next_open
        local open_count = 0
        local next_open_count = 0
        local open_row = nil
        local n = 0
        local run_row = nil
        local run_first = 0
        local run_last = 0
        local run_z = 0

        for k = 1, count + 1 do
            local key = keys[k]
            local row = nil
            local first = 0
            local last = 0
            local z = 0

            if key ~= nil then
                local slot = key % SLOT_STRIDE
                local rest = (key - slot) / SLOT_STRIDE
                local length = rest % LENGTH_STRIDE

                rest = (rest - length) / LENGTH_STRIDE
                first = rest % COORDINATE_STRIDE
                row = (rest - first) / COORDINATE_STRIDE - COORDINATE_OFFSET
                first = first - COORDINATE_OFFSET
                last = first + length
                z = clouds[slot].block_z
            end

            if row ~= nil and row == run_row and first <= run_last + 1
                and z - run_z <= ZONE_HEIGHT_STEP and run_z - z <= ZONE_HEIGHT_STEP then
                if last > run_last then
                    run_last = last
                end
            elseif row == nil or row ~= run_row or last > run_last then
                if run_row ~= nil then
                    if run_row ~= open_row then
                        if run_row - 1 == open_row then
                            open, next_open = next_open, open
                            open_count = next_open_count
                        else
                            open_count = 0
                        end

                        next_open_count = 0
                        open_row = run_row
                    end

                    local x1 = run_last + 1
                    local offset = nil

                    for o = 1, open_count do
                        local candidate = open[o]
                        local dz = rects[candidate + 5] - run_z

                        if rects[candidate + 1] == run_first and rects[candidate + 3] == x1
                            and dz <= ZONE_HEIGHT_STEP and dz >= -ZONE_HEIGHT_STEP then
                            offset = candidate

                            break
                        end
                    end

                    if offset ~= nil then
                        rects[offset + 4] = run_row + 1
                    else
                        offset = n
                        rects[n + 1] = run_first
                        rects[n + 2] = run_row
                        rects[n + 3] = x1
                        rects[n + 4] = run_row + 1
                        rects[n + 5] = run_z
                        n = n + 5
                    end

                    next_open_count = next_open_count + 1
                    next_open[next_open_count] = offset
                end

                if row ~= nil and row == run_row and first <= run_last then
                    first = run_last + 1
                end

                run_row = row
                run_first = first
                run_last = last
                run_z = z
            end
        end

        local min_x, max_x = math_huge, -math_huge
        local min_y, max_y = math_huge, -math_huge
        local min_z, max_z = math_huge, -math_huge

        for r = 0, n - 5, 5 do
            local x0 = rects[r + 1]
            local y0 = rects[r + 2]
            local x1 = rects[r + 3]
            local y1 = rects[r + 4]
            local z = rects[r + 5]

            if x0 < min_x then
                min_x = x0
            end

            if x1 > max_x then
                max_x = x1
            end

            if y0 < min_y then
                min_y = y0
            end

            if y1 > max_y then
                max_y = y1
            end

            if z < min_z then
                min_z = z
            end

            if z > max_z then
                max_z = z
            end
        end

        _zone_rect_total = _zone_rect_total - zone.rect_count + n / 5
        zone.rect_count = n / 5
        zone.min_x = min_x
        zone.max_x = max_x
        zone.min_y = min_y
        zone.max_y = max_y
        zone.min_z = min_z
        zone.max_z = max_z

        if _debug_logs_on() then
            mod:info(string_format("[Radar] pox gas zone | phase=%s clouds=%d runs=%d rectangles=%d t=%.2f",
                want_warning and "warning" or "active", cloud_total, count, n / 5, _safe_gameplay_time() or 0))
        end
    end

    -- ----------------------------------------------------------------------------
    -- Indicator
    -- ----------------------------------------------------------------------------

    --- Reads where the Radar player stands for the hazard indicator.
    -- Only a cloud whose bounds hold the player is asked the game's own question, the player's
    -- position `SAMPLE_HEIGHT` metres up against the volume, and only while it could raise the
    -- state. Active gas ends the search. Inside warning gas the earliest end of a warning counts;
    -- the host's own timer where a cloud has one, the first sight of the warning plus the game's
    -- warning time otherwise. A dormant cloud the host never starts is not a hazard. Without a
    -- usable Radar player the indicator hides, and a test the engine refuses switches that cloud
    -- off. In debug mode a changed state is written.
    -- number: now gameplay time
    -- bool: debug_logs whether debug logs are on
    local function _read_indicator(now, debug_logs)
        local radar_player = _radar_player()
        local position = radar_player.usable and radar_player.position or nil
        local state = INDICATOR_HIDDEN
        local activate_t = nil
        local inside_text = "-"
        local timer_text = "-"

        if position ~= nil then
            local clouds = _clouds
            local host_linked = _host_list ~= nil and _host_list ~= false
            local x, y = position.x, position.y
            local z = position.z + SAMPLE_HEIGHT
            local point = nil

            state = INDICATOR_SAFE

            for i = 1, _cloud_count do
                local cloud = clouds[i]

                if cloud.readable and x >= cloud.min_x and x <= cloud.max_x and y >= cloud.min_y and y <= cloud.max_y
                    and z >= cloud.min_z and z <= cloud.max_z then
                    local level = cloud.active and INDICATOR_ACTIVE or cloud.warning and INDICATOR_IMMINENT
                        or (cloud.host_entry ~= nil or not host_linked) and INDICATOR_POTENTIAL or INDICATOR_HIDDEN

                    if level > state or level == INDICATOR_IMMINENT and state == INDICATOR_IMMINENT then
                        point = point or Vector3(x, y, z)

                        local ok, inside = pcall(Unit.is_point_inside_volume, cloud.unit, GAS_VOLUME_NAME, point)

                        if not ok then
                            cloud.readable = false
                            _warning_dirty = true
                            _active_dirty = true
                            _log_failure("exposure", inside)
                        elseif inside == true then
                            if level == INDICATOR_IMMINENT then
                                local entry = cloud.host_entry
                                local remaining = entry ~= nil and entry.phase == "activating"
                                    and entry.activating_timer or nil
                                local cloud_t = (cloud.warning_t or now) + WARNING_DURATION
                                local cloud_timer = "sight"

                                if type(remaining) == "number" and remaining >= 0 then
                                    cloud_t = now + remaining
                                    cloud_timer = "host"
                                end

                                if activate_t == nil or cloud_t < activate_t then
                                    activate_t = cloud_t
                                    timer_text = cloud_timer
                                    inside_text = cloud.text
                                end
                            else
                                inside_text = cloud.text
                            end

                            state = level

                            if level == INDICATOR_ACTIVE then
                                break
                            end
                        end
                    end
                end
            end
        end

        _indicator_state = state
        _indicator_activate_t = state == INDICATOR_IMMINENT and activate_t or 0

        if debug_logs then
            local line = state == INDICATOR_HIDDEN and "hidden" or INDICATOR_STATE_NAMES[state]

            if state > INDICATOR_SAFE then
                line = line .. " cloud=" .. inside_text
            end

            if line ~= _logged_indicator then
                _logged_indicator = line
                mod:info(string_format("[Radar] pox gas indicator | state=%s remaining=%s timer=%s t=%.2f", line,
                    state == INDICATOR_IMMINENT and string_format("%.2f", activate_t - now) or "-",
                    state == INDICATOR_IMMINENT and timer_text or "-", now))
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Scan
    -- ----------------------------------------------------------------------------

    --- Runs one Pox Gas scan; inside `pcall` from `_scan_pox_gas`.
    -- Stops before any discovery outside a Pox Gas mission and while both the floor zones and
    -- the indicator are off, dropping whatever an earlier scan held. With the floor zones off no
    -- footprint is sampled and the zones stay empty, and with the indicator off the player is
    -- not tested.
    local function _scan()
        local mutator = _pox_gas_mutator()

        if mutator == nil then
            _drop_state()

            return
        end

        local floor_enabled = mod:get(FLOOR_SETTING_ID) ~= false
        local indicator_enabled = mod:get(INDICATOR_SETTING_ID) ~= false

        if not floor_enabled and not indicator_enabled then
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
        local fog_count = #fog_units

        if component_system ~= _discovered_system or fog_count ~= _discovered_fog_count then
            _discover(component_system, fog_units, fog_count)
        end

        local debug_logs = _debug_logs_on()

        if debug_logs and not _logged_discovery then
            _logged_discovery = true
            _log_discovery()
        end

        local now = _safe_gameplay_time() or 0
        local unit_gone = _read_phases(now, debug_logs)

        _link_host(mutator)

        if floor_enabled then
            if _footprints_pending then
                _build_footprints()
            end

            if _warning_dirty then
                _warning_dirty = false
                _rebuild_zone(_warning_zone, true)
            end

            if _active_dirty then
                _active_dirty = false
                _rebuild_zone(_active_zone, false)
            end
        elseif _zone_rect_total > 0 then
            _clear_zones()
            _warning_dirty = true
            _active_dirty = true
        end

        if indicator_enabled then
            _read_indicator(now, debug_logs)
        else
            _indicator_state = INDICATOR_HIDDEN
        end

        if unit_gone then
            _discovered_fog_count = -1
        end
    end

    --- Reads the mission's Pox Gas; called on the droppable scan tick.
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

    --- Clears every cloud, footprint, zone and log state for a new mission.
    function _reset_pox_gas_state()
        _holds_state = true
        _drop_state()
        _retry_t = 0
        _last_logged_failure = nil
    end

    --- Returns the Pox Gas zones to draw, for the patch renderer.
    -- Called on every radar draw, and answers nil at once while neither zone has a rectangle.
    -- The list and its zones belong to this module and are only to be read.
    -- treturn: ?tab the warning zone and the active zone, each with its `family`, `faint`,
    --   `rects`, `rect_count` and bounds, like a hazard patch
    -- treturn: ?int number of zones
    function mod:get_pox_gas_patches()
        if _zone_rect_total <= 0 then
            return nil, nil
        end

        return _zones, 2
    end

    --- Returns the state of the Pox Gas hazard indicator, for the indicator's draw.
    -- Called on every radar draw, and answers nil at once outside a Pox Gas mission, with the
    -- indicator switched off and without a usable Radar player. The gameplay clock is only asked
    -- while a warning runs.
    -- treturn: ?int state; 1 safe, 2 inside a zone whose gas is off, 3 inside a zone that warns,
    --   4 inside active gas
    -- treturn: ?number seconds until the gas around the player turns harmful, in state 3; it
    --   can pass zero on a client, where the time is counted from the first sight of the warning
    -- treturn: ?number the game's full warning time in seconds
    function mod:get_pox_gas_indicator()
        local state = _indicator_state

        if state == INDICATOR_HIDDEN then
            return nil, nil, nil
        end

        if state ~= INDICATOR_IMMINENT then
            return state, 0, WARNING_DURATION
        end

        return state, _indicator_activate_t - (_safe_gameplay_time() or _indicator_activate_t), WARNING_DURATION
    end

    -- ----------------------------------------------------------------------------
    -- DMF callbacks
    -- ----------------------------------------------------------------------------

    local previous_on_disabled = mod.on_disabled

    --- DMF callback, chained after any previously installed handler; drops the gas state.
    -- Radar's update stops while it is disabled, so nothing else would clear zones left behind.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_disabled = function(...)
        if previous_on_disabled then
            previous_on_disabled(...)
        end

        _reset_pox_gas_state()
    end
end
