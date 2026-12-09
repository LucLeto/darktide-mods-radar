--- Electrified floors on the radar; the game's electric floors as floor blocks while their current runs.
-- An electric floor is a level unit with the `ElectricFloor` component, as in the rooms of the
-- Expedition opportunity where one player cuts the power at a switch so another can loot the
-- crates on the floor. The component runs on every machine. It is idle, charging for a second or
-- active, and a timed floor cycles through the three on its own. While it is active a
-- `DamageVolume` on the unit hurts what stands in the unit's `damage_volume`, the volume the floor
-- also keeps the crates on it electrified with. The switch's flow runs on a client as on the host,
-- so a client's floor turns off with the host's.
--
-- A floor's footprint is the set of cells of a world-aligned half-metre grid whose centre lies in
-- the volume, asked at the middle of the volume's height. It is sampled a budget of cells per
-- scan, the floors that are live first, row by row, and each row's runs of cells join the
-- rectangles of the row before that they equal, so a floor is a few rectangles. A rectangle
-- carries the height the floor rules of `ui/Radar_hazard_patch_renderer.lua` judge it by. A floor
-- is drawn in full while it is active, faint while it charges and not at all while it is idle;
-- its state is read with `rawget` from the component on every scan, so nothing is hooked.
--
-- A floor without a readable `damage_volume` is left out, and a failing engine call costs that
-- floor alone.
--
-- Installer module, installed with the feature modules into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_scan_electric_floors` and `_reset_electric_floor_state`, the
-- `mod` method `get_electric_floor_patches` for `ui/Radar_hazard_patch_renderer.lua`, the volume
-- reader `_read_volume_footprint` and sampler `_sample_volume_footprint` the shrine areas of
-- `Radar_events.lua` share, and chains `mod.on_disabled`. Relies on `_safe_extension_system`, `_safe_unit_alive` and
-- `_safe_gameplay_time` from `Radar_runtime_helpers.lua`.
-- module: Radar_electric_floors
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pairs = pairs
    local pcall = pcall
    local rawget = rawget
    local tostring = tostring
    local type = type
    local math_floor = math.floor
    local math_huge = math.huge
    local string_format = string.format

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- The component of an electric floor, the one that deals its damage, and the volume both work in.
    local FLOOR_COMPONENT_NAME = "ElectricFloor"
    local DAMAGE_COMPONENT_NAME = "DamageVolume"
    local DAMAGE_VOLUME_NAME = "damage_volume"

    --- The setting that switches the floors, on unless it is switched off.
    local SETTING_ID = "show_hazard_electric_floors"

    --- The floor states that are drawn; the component's own values.
    local STATE_ACTIVE = "active"
    local STATE_CHARGING = "charging"

    --- Footprint sampling.
    -- Cells are `CELL_SIZE` metres square on a world-aligned grid. A volume `MAX_FOOTPRINT_SPAN`
    -- metres wide or wider, or farther than `MAX_COORDINATE` metres from the world's origin, is
    -- left out. A scan samples up to `SAMPLE_BUDGET` cells; the row that reaches it is finished
    -- first.
    local CELL_SIZE = 0.5
    local MAX_FOOTPRINT_SPAN = 128
    local MAX_COORDINATE = 4000
    local SAMPLE_BUDGET = 1024

    --- The patch renderer's current floor band, and the family index it colours an electric floor by.
    local CURRENT_FLOOR_HALF_DZ = 2.5
    local HAZARD_FAMILY_ELECTRIC_FLOOR = 6

    --- Seconds the scan rests after a failure before it tries again.
    local SCAN_FAILURE_COOLDOWN = 5

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Discovered floors in the order they were found, and the component system and unit count
    -- they were read from. A floor is `{ id, unit, component, damage, readable, state, family,
    -- faint, rects, rect_count, min_x, max_x, min_y, max_y, min_z, max_z, height, sample_z, col0,
    -- col1, row1, next_row, footprint_done, open, next_open, open_count, cells, samples }`, shaped like
    -- a hazard patch for the renderer; `rects` holds five numbers per rectangle, its world `x0, y0,
    -- x1, y1` and its height `z`. `_floor_by_unit` maps a floor unit to its floor, so a later
    -- discovery keeps what a floor already knows.
    local _floors = {}
    local _floor_count = 0
    local _floor_by_unit = {}
    local _discovered_system = nil
    local _discovered_unit_count = -1
    local _holds_state = false
    local _next_id = 1

    --- Whether a readable floor may still lack its footprint.
    local _footprints_pending = false

    --- The floors handed to the renderer, those drawn this scan; entries past `_listed_count` are stale.
    local _listed = {}
    local _listed_count = 0

    --- Failure and debug log state; the time the scan may run again and the last failure written.
    local _retry_t = 0
    local _last_logged_failure = nil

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
        mod:info(string_format("[Radar] electric floor %s failed | %s", what, tostring(failure)))
    end

    --- Drops every floor and footprint, unless nothing is held.
    local function _drop_state()
        if not _holds_state then
            return
        end

        table_clear(_floors)
        table_clear(_floor_by_unit)
        table_clear(_listed)
        _floor_count = 0
        _listed_count = 0
        _discovered_system = nil
        _discovered_unit_count = -1
        _footprints_pending = false
        _holds_state = false
    end

    -- ----------------------------------------------------------------------------
    -- Discovery
    -- ----------------------------------------------------------------------------

    --- Reads a floor unit's volume, the floor's `volume_name`, into its floor; run inside `pcall` by `_discover`.
    -- The volume's points are its bottom corners in world space, and it reaches its height above
    -- them. The cells to sample are those whose centre lies within the points' bounds, asked at
    -- the middle of the height. The blocks lie at the volume's base, lifted just enough for the
    -- renderer's current floor band to hold the whole volume.
    -- tab: floor floor record
    -- treturn: bool whether the volume can be read
    local function _read_volume(floor)
        local unit = floor.unit
        local volume_name = floor.volume_name
        local unit_api = Unit

        if type(unit_api) ~= "table" or type(unit_api.has_volume) ~= "function"
            or type(unit_api.is_point_inside_volume) ~= "function" or type(unit_api.volume_points) ~= "function"
            or type(unit_api.volume_height) ~= "function" then
            return false
        end

        if unit_api.has_volume(unit, volume_name) ~= true then
            return false
        end

        local min_x, max_x = math_huge, -math_huge
        local min_y, max_y = math_huge, -math_huge
        local min_z, max_z = math_huge, -math_huge
        local z_sum = 0
        local point_count = 0

        for _, point in pairs(unit_api.volume_points(unit, volume_name)) do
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

        local height = unit_api.volume_height(unit, volume_name)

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

        floor.min_x = min_x
        floor.max_x = max_x
        floor.min_y = min_y
        floor.max_y = max_y
        floor.min_z = base + lift
        floor.max_z = base + lift
        floor.height = height
        floor.sample_z = base + height * 0.5
        floor.col0 = -math_floor(0.5 - min_x / CELL_SIZE)
        floor.col1 = math_floor(max_x / CELL_SIZE - 0.5)
        floor.next_row = -math_floor(0.5 - min_y / CELL_SIZE)
        floor.row1 = math_floor(max_y / CELL_SIZE - 0.5)

        return true
    end

    --- Returns a new floor record for a unit and its floor component, with every field the module and the renderer read.
    -- param: unit floor unit
    -- tab: component the unit's `ElectricFloor` component
    -- ?tab: damage the unit's `DamageVolume` component, read for debug logs only
    -- treturn: tab floor
    local function _new_floor(unit, component, damage)
        local id = _next_id

        _next_id = id + 1

        return {
            id = id,
            unit = unit,
            volume_name = DAMAGE_VOLUME_NAME,
            component = component,
            damage = damage,
            readable = false,
            state = nil,
            family = HAZARD_FAMILY_ELECTRIC_FLOOR,
            faint = false,
            rects = {},
            rect_count = 0,
            min_x = 0,
            max_x = 0,
            min_y = 0,
            max_y = 0,
            min_z = 0,
            max_z = 0,
            height = 0,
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
            samples = 0,
        }
    end

    --- Reads every electric floor of the level from the component system.
    -- One floor per unit, read through its first floor component. A unit that already has a floor
    -- keeps it, with its footprint. Runs once per level and again when the unit list changes. In
    -- debug mode each new floor is written with its volume.
    -- tab: component_system component system
    -- tab: units units with a floor component
    -- int: unit_count number of those units
    local function _discover(component_system, units, unit_count)
        local floors = _floors
        local floor_by_unit = _floor_by_unit
        local floor_count = 0
        local debug_logs = _debug_logs_on()

        table_clear(floors)
        _holds_state = true

        for i = 1, unit_count do
            local unit = units[i]

            if _safe_unit_alive(unit) then
                local floor = floor_by_unit[unit]
                local component = floor and floor.component

                if floor == nil then
                    component = component_system:get_components(unit, FLOOR_COMPONENT_NAME)[1]

                    if component ~= nil then
                        floor = _new_floor(unit, component,
                            component_system:get_components(unit, DAMAGE_COMPONENT_NAME)[1])

                        local ok, readable = pcall(_read_volume, floor)

                        floor.readable = ok and readable == true

                        if not ok then
                            _log_failure("volume", readable)
                        end

                        if debug_logs then
                            mod:info(string_format(
                                "[Radar] electric floor | id=%d readable=%s x=%.1f..%.1f y=%.1f..%.1f z=%.1f t=%.2f",
                                floor.id, tostring(floor.readable), floor.min_x, floor.max_x, floor.min_y,
                                floor.max_y, floor.min_z, _safe_gameplay_time() or 0))
                        end
                    end
                end

                if floor ~= nil then
                    floor_count = floor_count + 1
                    floors[floor_count] = floor
                end
            end
        end

        table_clear(floor_by_unit)

        for i = 1, floor_count do
            local floor = floors[i]

            floor_by_unit[floor.unit] = floor
        end

        _floor_count = floor_count
        _discovered_system = component_system
        _discovered_unit_count = unit_count
        _footprints_pending = true
    end

    -- ----------------------------------------------------------------------------
    -- Footprints
    -- ----------------------------------------------------------------------------

    --- Samples a floor's footprint a budget of cells further; run inside `pcall` by `_footprint_step`.
    -- Every cell of a row is asked at its centre and at the middle of the volume's height. A record
    -- with a `nav_world` keeps only the cells inside that also hold navmesh within `nav_above` and
    -- `nav_below` of that point, each such test counting as a cell of the budget. Each stretch of
    -- cells kept becomes a run, which makes a rectangle of the row before that spans the same
    -- columns a row deeper, or else starts a rectangle of its own. Raises when the engine refuses a
    -- test.
    -- tab: floor floor record
    -- int: budget cells this call may sample before it finishes its row
    -- treturn: int cells sampled
    local function _sample_rows(floor, budget)
        local is_inside = Unit.is_point_inside_volume
        local vector3 = Vector3
        local volume_name = floor.volume_name
        local unit = floor.unit
        local nav_world = floor.nav_world
        local nav_above, nav_below = floor.nav_above, floor.nav_below
        local on_navmesh = nav_world and GwNavQueries.triangle_from_position or nil
        local rects = floor.rects
        local n = floor.rect_count * 5
        local open, next_open = floor.open, floor.next_open
        local open_count = floor.open_count
        local col0, col1 = floor.col0, floor.col1
        local row, row1 = floor.next_row, floor.row1
        local z = floor.sample_z
        local block_z = floor.min_z
        local cells = floor.cells
        local used = 0

        while row <= row1 and used < budget do
            local y = (row + 0.5) * CELL_SIZE
            local next_open_count = 0
            local start = nil

            for col = col0, col1 + 1 do
                local kept = false

                if col <= col1 then
                    local point = vector3((col + 0.5) * CELL_SIZE, y, z)

                    kept = is_inside(unit, volume_name, point) == true

                    if kept and on_navmesh ~= nil then
                        used = used + 1
                        kept = on_navmesh(nav_world, point, nav_above, nav_below) ~= nil
                    end
                end

                if kept then
                    if start == nil then
                        start = col
                    end
                elseif start ~= nil then
                    local x0 = start * CELL_SIZE
                    local x1 = col * CELL_SIZE
                    local offset = nil

                    for o = 1, open_count do
                        local candidate = open[o]

                        if rects[candidate + 1] == x0 and rects[candidate + 3] == x1 then
                            offset = candidate

                            break
                        end
                    end

                    if offset ~= nil then
                        rects[offset + 4] = (row + 1) * CELL_SIZE
                    else
                        offset = n
                        rects[n + 1] = x0
                        rects[n + 2] = row * CELL_SIZE
                        rects[n + 3] = x1
                        rects[n + 4] = (row + 1) * CELL_SIZE
                        rects[n + 5] = block_z
                        n = n + 5
                    end

                    next_open_count = next_open_count + 1
                    next_open[next_open_count] = offset
                    cells = cells + col - start
                    start = nil
                end
            end

            open, next_open = next_open, open
            open_count = next_open_count
            used = used + col1 - col0 + 1
            row = row + 1
        end

        floor.open = open
        floor.next_open = next_open
        floor.open_count = open_count
        floor.rect_count = n / 5
        floor.cells = cells
        floor.next_row = row
        floor.footprint_done = row > row1

        return used
    end

    --- The volume reader and the footprint sampler, shared with the Defend the Faithful shrine areas.
    -- `Radar_events.lua` samples the area a shrine grants its buff in the same way, from a record
    -- shaped like a floor's footprint part, with `unit`, `volume_name`, `rects`, `rect_count`, the bounds,
    -- `height`, `sample_z`, `col0`, `col1`, `row1`, `next_row`, `footprint_done`, `open`, `next_open`,
    -- `open_count` and `cells`, and `nav_world`, `nav_above` and `nav_below` to keep only the cells
    -- that hold navmesh. Both raise when the engine refuses a call, so they run inside `pcall`.
    _read_volume_footprint = _read_volume
    _sample_volume_footprint = _sample_rows

    --- Advances a floor's footprint and returns the cells it sampled.
    -- A failing step switches the floor off for the level and is logged once in debug mode; a
    -- finished footprint is written in debug mode with what it took.
    -- tab: floor floor record
    -- int: budget cells this call may sample
    -- treturn: int cells sampled
    local function _footprint_step(floor, budget)
        if not _safe_unit_alive(floor.unit) then
            return 0
        end

        local ok, used = pcall(_sample_rows, floor, budget)

        if not ok then
            floor.readable = false
            _log_failure("footprint", used)

            return 0
        end

        floor.samples = floor.samples + used

        if floor.footprint_done and _debug_logs_on() then
            mod:info(string_format("[Radar] electric floor footprint | id=%d cells=%d rectangles=%d samples=%d",
                floor.id, floor.cells, floor.rect_count, floor.samples))
        end

        return used
    end

    --- Advances the footprints still missing within the scan's budget; the live floors first, then the rest.
    local function _build_footprints()
        local floors = _floors
        local used = 0

        for pass = 1, 2 do
            for i = 1, _floor_count do
                local floor = floors[i]

                if floor.readable and not floor.footprint_done
                    and (pass == 2 or floor.state == STATE_ACTIVE or floor.state == STATE_CHARGING) then
                    used = used + _footprint_step(floor, SAMPLE_BUDGET - used)

                    if used >= SAMPLE_BUDGET then
                        return
                    end
                end
            end
        end

        _footprints_pending = false
    end

    -- ----------------------------------------------------------------------------
    -- Scan
    -- ----------------------------------------------------------------------------

    --- Reads every floor's state, marks it faint while it charges, and lists the live floors to draw.
    -- In debug mode a changed state is written, with whether the floor's damage volume is enabled.
    -- treturn: bool whether a floor's unit is gone, so the floors are read anew on the next scan
    local function _read_states()
        local floors = _floors
        local listed = _listed
        local listed_count = 0
        local unit_gone = false
        local debug_logs = _debug_logs_on()

        for i = 1, _floor_count do
            local floor = floors[i]
            local state = rawget(floor.component, "_state")

            if state ~= floor.state then
                floor.state = state

                if debug_logs then
                    local damage = floor.damage

                    mod:info(string_format("[Radar] electric floor state | id=%d state=%s damage=%s t=%.2f", floor.id,
                        tostring(state), damage and tostring(rawget(damage, "is_enabled")) or "none",
                        _safe_gameplay_time() or 0))
                end
            end

            if not _safe_unit_alive(floor.unit) then
                unit_gone = true
            elseif floor.readable and floor.rect_count > 0 and (state == STATE_ACTIVE or state == STATE_CHARGING) then
                floor.faint = state == STATE_CHARGING
                listed_count = listed_count + 1
                listed[listed_count] = floor
            end
        end

        _listed_count = listed_count

        return unit_gone
    end

    --- Runs one floor scan; inside `pcall` from `_scan_electric_floors`.
    -- Drops whatever an earlier scan held while the setting is off or the component system cannot
    -- be asked. A footprint is sampled while it is missing, and a floor is listed once its first
    -- rows are known, so a large one fills in over a few scans.
    local function _scan()
        if mod:get(SETTING_ID) == false then
            _drop_state()

            return
        end

        local component_system = _safe_extension_system("component_system")
        local get_units = component_system and component_system.get_units_from_component_name

        if type(get_units) ~= "function" or type(component_system.get_components) ~= "function" then
            _drop_state()

            return
        end

        local units = get_units(component_system, FLOOR_COMPONENT_NAME)
        local unit_count = #units

        if component_system ~= _discovered_system or unit_count ~= _discovered_unit_count then
            _discover(component_system, units, unit_count)
        end

        local unit_gone = _read_states()

        if _footprints_pending then
            _build_footprints()
            _read_states()
        end

        if unit_gone then
            _discovered_unit_count = -1
        end
    end

    --- Reads the level's electric floors; called on every radar scan.
    -- A failure drops the state, rests the scan for `SCAN_FAILURE_COOLDOWN` seconds and is logged
    -- once in debug mode, so a changed game interface costs the feature and nothing else.
    function _scan_electric_floors()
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

    --- Clears every floor, footprint and log state for a new mission.
    function _reset_electric_floor_state()
        _holds_state = true
        _drop_state()
        _next_id = 1
        _retry_t = 0
        _last_logged_failure = nil
    end

    --- Returns the electric floors to draw, for the patch renderer.
    -- Called on every radar draw, and answers nil at once while no floor is live. The list and its
    -- floors belong to this module and are only to be read.
    -- treturn: ?tab the live floors, each with its `family`, `faint`, `rects`, `rect_count` and
    --   bounds, like a hazard patch
    -- treturn: ?int number of floors
    function mod:get_electric_floor_patches()
        if _listed_count <= 0 then
            return nil, nil
        end

        return _listed, _listed_count
    end

    -- ----------------------------------------------------------------------------
    -- DMF callbacks
    -- ----------------------------------------------------------------------------

    local previous_on_disabled = mod.on_disabled

    --- DMF callback, chained after any previously installed handler; drops the floor state.
    -- Radar's update stops while it is disabled, so nothing else would clear floors left behind.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_disabled = function(...)
        if previous_on_disabled then
            previous_on_disabled(...)
        end

        _reset_electric_floor_state()
    end
end
