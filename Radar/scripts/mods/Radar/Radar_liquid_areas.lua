--- Liquid areas, the game's burning and gassed floor patches; a debug capture of what Radar can read of them.
-- A Scab Bomber's fire, a Tox Bomber's gas and a burning barrel's fire are liquid areas, each a
-- unit whose extension keeps the patch as cells on a hex grid. The host's extension spreads the
-- cells and applies the patch's buff. A client's extension holds what the host sends it, a cell
-- when it is created and its filled state a moment later. Both keep `_flow`, a map from a
-- cell's grid index to `{ position, full }`, and `_area_template_name`, and the liquid area
-- system maps every such unit to its extension.
--
-- The game applies a patch to a unit whose position falls into a filled cell. Its grid makes
-- that region a rectangle around the cell's centre; one cell size wide along world X and
-- `ROW_PER_CELL` cell sizes deep along world Y, each row shifted by half a cell.
--
-- This module watches and writes, and only while debug logs are on. On every scan it reads the
-- system's units and their cells through plain field reads; it hooks nothing and changes
-- nothing. It writes each template of the game once, each patch when it appears, every change
-- of its cell counts, its extent and cell spacing once the counts have rested, the cells of the
-- first patches of a template, and its end. It also writes whenever the cell under the Radar
-- player's feet or a patch buff on that player changes, so the cells can be set against the
-- game's effect. Nothing is drawn.
--
-- Installer module, installed with the feature modules into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_capture_liquid_areas` and `_reset_liquid_area_state`. Relies
-- on `_safe_extension_system`, `_safe_unit_position`, `_safe_gameplay_time`,
-- `_safe_unit_has_buff_template`, `_vector3_components` and `_radar_player` from
-- `Radar_runtime_helpers.lua`, and on `_debug_position_text` from `Radar_tracking.lua`.
-- module: Radar_liquid_areas
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pairs = pairs
    local pcall = pcall
    local rawget = rawget
    local require = require
    local tonumber = tonumber
    local tostring = tostring
    local type = type
    local math_ceil = math.ceil
    local math_huge = math.huge
    local math_sqrt = math.sqrt
    local string_format = string.format
    local table_concat = table.concat
    local table_sort = table.sort

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- The extension system that holds every liquid area, and the game module with their templates.
    local LIQUID_AREA_SYSTEM_NAME = "liquid_area_system"
    local TEMPLATES_PATH = "scripts/settings/liquid_area/liquid_area_templates"

    --- Depth of a cell's rectangle along world Y in cell sizes; the row distance of the game's hex grid.
    local ROW_PER_CELL = math_sqrt(3) * 0.5

    --- Capture limits.
    -- At most `MAX_PATCHES` patches are followed at once, and a patch writes at most
    -- `MAX_CHANGE_LINES` changes of its cell counts. Its extent is written once the counts have
    -- rested for `SETTLE_SECONDS`, with the cell spacing as long as it has no more than
    -- `MAX_SPACING_CELLS` cells, since the spacing compares every pair. The cells themselves are
    -- written for the first `DUMPS_PER_TEMPLATE` patches of a template, `DUMP_CELLS_PER_LINE` to
    -- a line.
    local MAX_PATCHES = 48
    local MAX_CHANGE_LINES = 80
    local SETTLE_SECONDS = 1
    local MAX_SPACING_CELLS = 128
    local DUMPS_PER_TEMPLATE = 3
    local DUMP_CELLS_PER_LINE = 10

    --- Seconds the capture rests after a failure before it tries again.
    local FAILURE_COOLDOWN = 5

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Followed patches by liquid area unit, how many there are, and the id the next one gets.
    -- A patch is `{ id, extension, template_name, template, half_x, half_y, first_t, change_t,
    -- cells, full, peak_cells, peak_full, changes, shaped, pass, xs, ys, zs }`. `xs`, `ys` and
    -- `zs` keep each cell's position by grid index, and `pass` is the capture that last saw the
    -- patch's unit.
    local _patches = {}
    local _patch_count = 0
    local _next_id = 1
    local _pass = 0
    local _holds_state = false

    --- The game's templates, false once they could not be read, and how many patches of each were written cell by cell.
    local _templates = nil
    local _dumps_by_template = {}

    --- The patch buffs looked for on the Radar player; the in-liquid buff of every template met so far.
    local _buff_names = {}
    local _buff_known = {}
    local _buff_present = {}
    local _buff_count = 0

    --- The cell under the Radar player's feet in the running capture; its patch, whether it is
    -- filled, the feet's height above it and that height's size.
    local _feet_patch = nil
    local _feet_full = false
    local _feet_dz = 0
    local _feet_distance = math_huge

    --- What the last feet line said; the patch id, whether its cell was filled and the buffs as a bit set.
    local _logged_feet_id = 0
    local _logged_feet_full = false
    local _logged_feet_mask = 0

    --- Scratch lists of a patch's cells for the extent and the cell lines, and of the parts of one line.
    local _scratch_x = {}
    local _scratch_y = {}
    local _scratch_z = {}
    local _scratch_full = {}
    local _scratch_parts = {}

    --- Failure and log state; the time the capture may run again, the last failure written, and
    -- whether the templates, the start of the capture and the patch limit were written.
    local _retry_t = 0
    local _last_logged_failure = nil
    local _logged_templates = false
    local _logged_start = false
    local _logged_limit = false

    -- ----------------------------------------------------------------------------
    -- Helpers
    -- ----------------------------------------------------------------------------

    --- Logs a failure once per distinct message.
    -- string: what the step that failed
    -- param: failure error value
    local function _log_failure(what, failure)
        local message = what .. " " .. tostring(failure)

        if message == _last_logged_failure then
            return
        end

        _last_logged_failure = message
        mod:info(string_format("[Radar] liquid area %s failed | %s", what, tostring(failure)))
    end

    --- Returns the game's liquid area templates by name, or nil when the game module cannot be read.
    -- The game has loaded the module long before a mission runs, so this is a lookup; it is asked
    -- for once.
    -- treturn: ?tab
    local function _liquid_area_templates()
        local templates = _templates

        if templates == nil then
            local ok, result = pcall(require, TEMPLATES_PATH)

            templates = ok and type(result) == "table" and result or false
            _templates = templates
        end

        return templates or nil
    end

    --- Returns the class name of a game object, or `?` when it has none.
    -- tab: object extension
    -- treturn: string
    local function _class_name(object)
        local name = object.__class_name

        return type(name) == "string" and name or "?"
    end

    --- Drops every followed patch and the feet state, unless nothing is held.
    -- The patch ids and what was written once per mission are kept, so switching the debug logs
    -- off and on within a mission neither repeats a line nor reuses an id.
    local function _drop_state()
        if not _holds_state then
            return
        end

        table_clear(_patches)
        table_clear(_buff_names)
        table_clear(_buff_known)
        table_clear(_buff_present)
        _patch_count = 0
        _buff_count = 0
        _feet_patch = nil
        _feet_full = false
        _feet_dz = 0
        _feet_distance = math_huge
        _logged_feet_id = 0
        _logged_feet_full = false
        _logged_feet_mask = 0
        _holds_state = false
    end

    -- ----------------------------------------------------------------------------
    -- Log lines
    -- ----------------------------------------------------------------------------

    --- Writes every liquid area template of the game with the values a footprint depends on, by name.
    -- tab: templates the game's templates by name
    local function _log_templates(templates)
        local names = {}
        local count = 0

        for name, template in pairs(templates) do
            if type(name) == "string" and type(template) == "table" then
                count = count + 1
                names[count] = name
            end
        end

        table_sort(names)

        for i = 1, count do
            local name = names[i]
            local template = templates[name]

            mod:info(string_format(
                "[Radar] liquid area template | name=%s life=%s max=%s cell=%s z_cell=%s buff=%s leaving=%s side=%s",
                name,
                tostring(template.life_time),
                tostring(template.max_liquid),
                tostring(template.cell_size),
                tostring(template.z_cell_size),
                tostring(template.in_liquid_buff_template_name),
                tostring(template.leaving_liquid_buff_template_name),
                tostring(template.buff_target_side_relation)
            ))
        end
    end

    --- Writes a patch's first sight; its template and class, its first counts and what the template says of it.
    -- The time left and the cell limit come from the extension where it has them, which is on the
    -- host alone.
    -- tab: patch followed patch
    -- param: unit liquid area unit
    -- number: now gameplay time
    local function _log_new(patch, unit, now)
        local extension = patch.extension
        local template = patch.template
        local time_to_remove = rawget(extension, "_time_to_remove")

        mod:info(string_format(
            "[Radar] liquid area new | id=%d template=%s class=%s t=%.2f cells=%d full=%d pos=%s cell=%s z_cell=%s life=%s max=%s buff=%s left=%s",
            patch.id,
            patch.template_name,
            _class_name(extension),
            now,
            patch.cells,
            patch.full,
            _debug_position_text(_safe_unit_position(unit)),
            tostring(template and template.cell_size),
            tostring(template and template.z_cell_size),
            tostring(template and template.life_time),
            tostring(rawget(extension, "_max_filled_liquid") or template and template.max_liquid),
            tostring(template and template.in_liquid_buff_template_name),
            type(time_to_remove) == "number" and string_format("%.2f", time_to_remove - now) or "-"
        ))
    end

    --- Writes a patch's end; how long it was seen, its last and its highest counts.
    -- tab: patch followed patch
    -- number: now gameplay time
    local function _log_gone(patch, now)
        mod:info(string_format(
            "[Radar] liquid area gone | id=%d template=%s t=%.2f seen=%.2f cells=%d full=%d peak_cells=%d peak_full=%d changes=%d",
            patch.id,
            patch.template_name,
            now,
            now - patch.first_t,
            patch.cells,
            patch.full,
            patch.peak_cells,
            patch.peak_full,
            patch.changes
        ))
    end

    --- Writes a rested patch's extent and cell spacing, and for the first patches of a template its cells.
    -- The spacing is the distance from a cell to its nearest neighbour seen from above, smallest
    -- to largest, which on the game's grid is the cell size for every cell that has a neighbour.
    -- A cell line holds `x,y,z,filled` per cell.
    -- tab: patch followed patch
    -- tab: flow the extension's cells by grid index
    -- number: now gameplay time
    local function _log_shape(patch, flow, now)
        local xs, ys, zs = patch.xs, patch.ys, patch.zs
        local cell_x, cell_y, cell_z, cell_full = _scratch_x, _scratch_y, _scratch_z, _scratch_full
        local count = 0
        local min_x, max_x = math_huge, -math_huge
        local min_y, max_y = math_huge, -math_huge
        local min_z, max_z = math_huge, -math_huge

        for index, liquid in pairs(flow) do
            local x = xs[index]

            if x ~= nil then
                local y = ys[index]
                local z = zs[index]

                count = count + 1
                cell_x[count] = x
                cell_y[count] = y
                cell_z[count] = z
                cell_full[count] = liquid.full == true and 1 or 0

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
            end
        end

        if count == 0 then
            return
        end

        local spacing = "-"

        if count > 1 and count <= MAX_SPACING_CELLS then
            local smallest = math_huge
            local largest = 0

            for i = 1, count do
                local x = cell_x[i]
                local y = cell_y[i]
                local nearest = math_huge

                for j = 1, count do
                    if j ~= i then
                        local dx = cell_x[j] - x
                        local dy = cell_y[j] - y
                        local distance_sq = dx * dx + dy * dy

                        if distance_sq < nearest then
                            nearest = distance_sq
                        end
                    end
                end

                if nearest < smallest then
                    smallest = nearest
                end

                if nearest > largest then
                    largest = nearest
                end
            end

            spacing = string_format("%.3f..%.3f", math_sqrt(smallest), math_sqrt(largest))
        end

        mod:info(string_format(
            "[Radar] liquid area shape | id=%d t=%.2f age=%.2f cells=%d full=%d x=%.2f..%.2f y=%.2f..%.2f z=%.2f..%.2f spacing=%s",
            patch.id,
            now,
            now - patch.first_t,
            patch.cells,
            patch.full,
            min_x,
            max_x,
            min_y,
            max_y,
            min_z,
            max_z,
            spacing
        ))

        local template_name = patch.template_name
        local dumps = _dumps_by_template[template_name] or 0

        if dumps >= DUMPS_PER_TEMPLATE then
            return
        end

        _dumps_by_template[template_name] = dumps + 1

        local parts = _scratch_parts
        local part_count = math_ceil(count / DUMP_CELLS_PER_LINE)
        local part = 0

        for first = 1, count, DUMP_CELLS_PER_LINE do
            local last = first + DUMP_CELLS_PER_LINE - 1
            local part_cells = 0

            if last > count then
                last = count
            end

            for i = first, last do
                part_cells = part_cells + 1
                parts[part_cells] = string_format("%.2f,%.2f,%.2f,%d", cell_x[i], cell_y[i], cell_z[i], cell_full[i])
            end

            part = part + 1
            mod:info(string_format("[Radar] liquid area dump | id=%d part=%d/%d %s", patch.id, part, part_count,
                table_concat(parts, ";", 1, part_cells)))
        end
    end

    --- Writes the cell under the Radar player's feet and the patch buffs on that player, whenever either changes.
    -- The buffs are the in-liquid buffs of the templates met so far. The game shows them on the
    -- player's own unit alone, so a spectated teammate reads as carrying none.
    -- tab: radar_player the Radar player
    -- number: now gameplay time
    local function _log_feet(radar_player, now)
        local unit = radar_player.usable and radar_player.unit or nil
        local present = _buff_present
        local mask = 0
        local bit = 1

        for i = 1, _buff_count do
            local has_buff = _safe_unit_has_buff_template(unit, _buff_names[i]) == true

            present[i] = has_buff

            if has_buff then
                mask = mask + bit
            end

            bit = bit * 2
        end

        local patch = _feet_patch
        local id = patch and patch.id or 0
        local full = _feet_full

        if id == _logged_feet_id and full == _logged_feet_full and mask == _logged_feet_mask then
            return
        end

        _logged_feet_id = id
        _logged_feet_full = full
        _logged_feet_mask = mask

        local buffs = "none"

        if mask > 0 then
            local parts = _scratch_parts
            local part_count = 0

            for i = 1, _buff_count do
                if present[i] then
                    part_count = part_count + 1
                    parts[part_count] = _buff_names[i]
                end
            end

            buffs = table_concat(parts, ",", 1, part_count)
        end

        mod:info(string_format(
            "[Radar] liquid area feet | t=%.2f inside=%s template=%s cell=%s dz=%s buffs=%s mode=%s",
            now,
            patch and tostring(id) or "none",
            patch and patch.template_name or "-",
            patch and (full and "full" or "rim") or "-",
            patch and string_format("%+.2f", _feet_dz) or "-",
            buffs,
            tostring(radar_player.mode)
        ))
    end

    -- ----------------------------------------------------------------------------
    -- Capture
    -- ----------------------------------------------------------------------------

    --- Starts following a liquid area and returns its patch.
    -- The template gives the cell size the feet are tested with and the buff to look for; a
    -- patch of a template the game's table does not hold is still counted.
    -- tab: extension liquid area extension
    -- ?tab: templates the game's templates by name
    -- treturn: tab patch
    local function _new_patch(extension, templates)
        local template_name = rawget(extension, "_area_template_name")
        local template = templates and template_name ~= nil and templates[template_name] or nil
        local cell_size = type(template) == "table" and tonumber(template.cell_size) or nil
        local buff_name = type(template) == "table" and template.in_liquid_buff_template_name or nil
        local id = _next_id

        _next_id = id + 1

        if type(buff_name) == "string" and not _buff_known[buff_name] then
            _buff_known[buff_name] = true
            _buff_count = _buff_count + 1
            _buff_names[_buff_count] = buff_name
        end

        return {
            id = id,
            extension = extension,
            template_name = tostring(template_name),
            template = type(template) == "table" and template or nil,
            half_x = cell_size and cell_size * 0.5 or nil,
            half_y = cell_size and cell_size * ROW_PER_CELL * 0.5 or nil,
            first_t = 0,
            change_t = 0,
            cells = -1,
            full = 0,
            peak_cells = 0,
            peak_full = 0,
            changes = 0,
            shaped = false,
            pass = 0,
            xs = {},
            ys = {},
            zs = {},
        }
    end

    --- Reads a patch's cells; counts them, keeps the position of each new one and tests the feet.
    -- A cell never moves, so its position is unboxed once and kept by grid index. The feet lie in
    -- a cell while they are within half a cell of its centre along X and half a row along Y. A
    -- filled cell wins over a rim cell, and between two of a kind the one nearer in height.
    -- tab: patch followed patch
    -- tab: flow the extension's cells by grid index
    -- ?number: feet_x Radar player position, nil without a usable player
    -- ?number: feet_y
    -- ?number: feet_z
    -- treturn: int number of cells
    -- treturn: int number of filled cells
    local function _read_patch(patch, flow, feet_x, feet_y, feet_z)
        local xs, ys, zs = patch.xs, patch.ys, patch.zs
        local half_x = patch.half_x
        local half_y = patch.half_y
        local test_feet = feet_x ~= nil and half_x ~= nil
        local cells = 0
        local full = 0

        for index, liquid in pairs(flow) do
            local x = xs[index]
            local y, z

            if x == nil then
                x, y, z = _vector3_components(liquid.position:unbox())

                if x ~= nil and y ~= nil and z ~= nil then
                    xs[index] = x
                    ys[index] = y
                    zs[index] = z
                else
                    x = nil
                end
            else
                y = ys[index]
                z = zs[index]
            end

            local is_full = liquid.full == true

            cells = cells + 1

            if is_full then
                full = full + 1
            end

            if test_feet and x ~= nil then
                local dx = feet_x - x
                local dy = feet_y - y

                if dx < 0 then
                    dx = -dx
                end

                if dy < 0 then
                    dy = -dy
                end

                if dx <= half_x and dy <= half_y then
                    local dz = feet_z - z
                    local distance = dz < 0 and -dz or dz

                    if _feet_patch == nil or (is_full and not _feet_full)
                        or (is_full == _feet_full and distance < _feet_distance) then
                        _feet_patch = patch
                        _feet_full = is_full
                        _feet_dz = dz
                        _feet_distance = distance
                    end
                end
            end
        end

        return cells, full
    end

    --- Runs one capture; inside `pcall` from `_capture_liquid_areas`.
    -- Every unit of the liquid area system is read, a new one up to the patch limit is followed,
    -- and a followed one whose unit has left the system is written as gone.
    local function _capture()
        local system = _safe_extension_system(LIQUID_AREA_SYSTEM_NAME)
        local map_getter = system and system.unit_to_extension_map

        if type(map_getter) ~= "function" then
            _drop_state()

            return
        end

        local map = map_getter(system)

        if type(map) ~= "table" then
            _drop_state()

            return
        end

        local now = _safe_gameplay_time() or 0
        local templates = _liquid_area_templates()

        _holds_state = true

        if templates and not _logged_templates then
            _logged_templates = true
            _log_templates(templates)
        end

        if not _logged_start then
            local unit_count = 0

            for _ in pairs(map) do
                unit_count = unit_count + 1
            end

            _logged_start = true
            mod:info(string_format("[Radar] liquid area capture | t=%.2f units=%d server=%s templates=%s scan_rate=%s",
                now, unit_count, tostring(rawget(system, "_is_server")), tostring(templates ~= nil),
                tostring(mod:get("radar_scan_rate"))))
        end

        local radar_player = _radar_player()
        local feet = radar_player.usable and radar_player.position or nil
        local feet_x, feet_y, feet_z

        if feet then
            feet_x, feet_y, feet_z = feet.x, feet.y, feet.z
        end

        local patches = _patches
        local pass = _pass + 1
        local seen = 0
        local unit_count = 0

        _pass = pass
        _feet_patch = nil
        _feet_full = false
        _feet_dz = 0
        _feet_distance = math_huge

        for unit, extension in pairs(map) do
            local patch = patches[unit]
            local flow = rawget(extension, "_flow")

            unit_count = unit_count + 1

            if patch ~= nil and patch.extension ~= extension then
                _log_gone(patch, now)
                patches[unit] = nil
                _patch_count = _patch_count - 1
                patch = nil
            end

            if type(flow) ~= "table" then
                _log_failure("read", "no cell table on " .. _class_name(extension))
            else
                if patch == nil and _patch_count < MAX_PATCHES then
                    patch = _new_patch(extension, templates)
                    patches[unit] = patch
                    _patch_count = _patch_count + 1
                end

                if patch ~= nil then
                    local cells, full = _read_patch(patch, flow, feet_x, feet_y, feet_z)

                    seen = seen + 1
                    patch.pass = pass

                    if patch.cells < 0 then
                        patch.first_t = now
                        patch.change_t = now
                        patch.cells = cells
                        patch.full = full
                        _log_new(patch, unit, now)
                    elseif cells ~= patch.cells or full ~= patch.full then
                        patch.change_t = now
                        patch.cells = cells
                        patch.full = full
                        patch.changes = patch.changes + 1

                        if patch.changes <= MAX_CHANGE_LINES then
                            mod:info(string_format("[Radar] liquid area cells | id=%d t=%.2f age=%.2f cells=%d full=%d",
                                patch.id, now, now - patch.first_t, cells, full))
                        end
                    elseif not patch.shaped and now - patch.change_t >= SETTLE_SECONDS then
                        patch.shaped = true
                        _log_shape(patch, flow, now)
                    end

                    if cells > patch.peak_cells then
                        patch.peak_cells = cells
                    end

                    if full > patch.peak_full then
                        patch.peak_full = full
                    end
                end
            end
        end

        if seen < _patch_count then
            for unit, patch in pairs(patches) do
                if patch.pass ~= pass then
                    _log_gone(patch, now)
                    patches[unit] = nil
                    _patch_count = _patch_count - 1
                end
            end
        end

        if unit_count > _patch_count and _patch_count >= MAX_PATCHES and not _logged_limit then
            _logged_limit = true
            mod:info(string_format("[Radar] liquid area limit | t=%.2f followed=%d units=%d", now, _patch_count,
                unit_count))
        end

        _log_feet(radar_player, now)
    end

    --- Writes what the game's liquid areas hold; called on every scan, and at work only while debug logs are on.
    -- A failure drops the followed patches, rests the capture for `FAILURE_COOLDOWN` seconds and
    -- is logged once, so a changed game interface costs the capture and nothing else.
    function _capture_liquid_areas()
        if mod:get("debug_mode") ~= true then
            _drop_state()

            return
        end

        local now = _safe_gameplay_time() or 0

        if now < _retry_t and _retry_t - now <= FAILURE_COOLDOWN then
            return
        end

        local ok, failure = pcall(_capture)

        if not ok then
            _retry_t = now + FAILURE_COOLDOWN
            _holds_state = true
            _drop_state()
            _log_failure("capture", failure)
        end
    end

    --- Clears every followed patch and what was written once, for a new mission.
    -- The game's templates are kept and not written again; they do not change between missions.
    function _reset_liquid_area_state()
        _holds_state = true
        _drop_state()
        table_clear(_dumps_by_template)
        _next_id = 1
        _retry_t = 0
        _last_logged_failure = nil
        _logged_start = false
        _logged_limit = false
    end
end
