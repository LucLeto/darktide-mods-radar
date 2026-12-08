--- Hazard patches on the radar; the game's hostile fire, gas and slime patches as floor rectangles.
-- A Scab Bomber's fire, a Tox Bomber's gas, a Flamer's burning floor, a Beast of Nurgle's slime
-- and the like are liquid areas, each a unit whose extension keeps the patch as cells on a hex
-- grid around the unit's position. The host's and a client's extension both keep `_flow`, a map
-- from a cell's grid index to `{ position, full }`, and `_area_template_name`, and the liquid
-- area system maps every such unit to its extension. The game applies a patch to a unit whose
-- position falls into a filled cell. Its grid makes that region a rectangle around the cell's
-- centre; one cell size wide along world X and `ROW_PER_CELL` cell sizes deep along world Y,
-- each row shifted by half a cell.
--
-- The scan reads those fields on the droppable tick with plain guarded reads. It hooks nothing
-- and never asks the host's own position query, which a client's extension lacks. A template on
-- the allow-list `FAMILY_BY_TEMPLATE` names the family a patch is drawn as; every other liquid
-- area, a player's grenade and the Expedition items among them, is left alone, and so is a family
-- whose setting is off. A Dreg Tox Flamer's green fire is a family of its own, which the fire
-- setting switches with the other fire.
--
-- A client receives a cell's position as an offset from its unit in steps of about 0.12 m, so
-- the read centres lie a little off the grid. The unit's own position is a grid point. Each
-- filled cell is therefore snapped onto the grid by its offset from the unit, a grid position is
-- counted once, and every row's run of filled cells becomes one rectangle that carries the mean
-- height of its cells. A patch is rebuilt only when its cell count or its filled count changes,
-- is followed for its whole life, since a painted patch can grow until it ends and a Sanctification
-- Grenade can clear the cells of a fire before it ends, and is dropped when its unit leaves the
-- system. A patch with a filled cell that does not land on the grid is
-- not drawn at all, so a footprint is never guessed.
--
-- Installer module, installed with the feature modules into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_scan_hazard_patches` and `_reset_hazard_patch_state`, the
-- `mod` method `get_hazard_patches` for `ui/Radar_hazard_patch_renderer.lua`, and chains
-- `mod.on_disabled`. Relies on `_safe_extension_system`, `_safe_unit_position`,
-- `_safe_gameplay_time` and `_vector3_components` from `Radar_runtime_helpers.lua`.
-- module: Radar_hazard_patches
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pairs = pairs
    local pcall = pcall
    local rawget = rawget
    local require = require
    local tostring = tostring
    local type = type
    local math_floor = math.floor
    local math_huge = math.huge
    local math_sqrt = math.sqrt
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

    --- The extension system that holds every liquid area, and the game module with their templates.
    local LIQUID_AREA_SYSTEM_NAME = "liquid_area_system"
    local TEMPLATES_PATH = "scripts/settings/liquid_area/liquid_area_templates"

    --- Depth of a cell's rectangle along world Y in cell sizes; the row distance of the game's hex grid.
    local ROW_PER_CELL = math_sqrt(3) * 0.5

    --- Hazard families; the index a patch carries, which the renderer turns into a colour.
    -- The renderer keeps a fifth index for the Pox Gas zones of `Radar_pox_gas.lua`.
    local FAMILY_FIRE = 1
    local FAMILY_GAS = 2
    local FAMILY_SLIME = 3
    local FAMILY_TOX_FIRE = 4
    local FAMILY_NAMES = { "fire", "gas", "slime", "tox_fire" }

    --- The liquid area templates that are drawn, by family; the allow-list.
    -- Every entry hurts or slows players whoever made it. The fire of a Scab Bomber's grenade, of a
    -- barrel, of a Scab Flamer's stream and of its exploding backpack; the green fire of a Dreg Tox
    -- Flamer's stream and of its backpack; the gas of a Tox Bomber's grenade, of Rotten Armour and
    -- of the Karnak Twins with its buildup; the slime of a Beast of Nurgle, of The Blight Spreads,
    -- of a dying Corruptor and the slime Hab Dreyko itself pours out in bursts, which hurts as The
    -- Blight Spreads' does. Each of these was seen in an in-game capture. Darktide 1.14.0 added
    -- three, listed from the game's source; the fire and the gas a Plague Ogryn with the Blight Mark
    -- Combustion or Fuming trails, and the vomit of a Poxwalker Spewer, which slows rather than
    -- hurts. A template that only affects the players' enemies is not listed, and neither, until a
    -- capture shows it, is a hostile one from before 1.14.0, the gas a fleeing Twin leaves and the
    -- tank spills some levels place among them.
    local FAMILY_BY_TEMPLATE = {
        renegade_grenadier_fire_grenade = FAMILY_FIRE,
        prop_fire = FAMILY_FIRE,
        renegade_flamer_liquid_paint = FAMILY_FIRE,
        cultist_flamer_liquid_paint = FAMILY_TOX_FIRE,
        renegade_flamer_backpack = FAMILY_FIRE,
        interrupted_renegade_flamer_backpack = FAMILY_FIRE,
        cultist_flamer_backpack = FAMILY_TOX_FIRE,
        interrupted_cultist_flamer_backpack = FAMILY_TOX_FIRE,
        grudge_mark_combustion_fire = FAMILY_FIRE,
        cultist_grenadier_gas = FAMILY_GAS,
        rotten_armor = FAMILY_GAS,
        twin_toxic_gas = FAMILY_GAS,
        twin_gas_phase_toxic_gas = FAMILY_GAS,
        buildup_twin_toxic_gas = FAMILY_GAS,
        buildup_twin_toxic_gas_slow = FAMILY_GAS,
        grudge_mark_fuming_gas = FAMILY_GAS,
        beast_of_nurgle_slime = FAMILY_SLIME,
        havoc_enemy_corruption_liquid = FAMILY_SLIME,
        prop_corruptor = FAMILY_SLIME,
        nurgle_slime_world = FAMILY_SLIME,
        chaos_poxwalker_spewer_vomit = FAMILY_SLIME,
    }

    --- Templates drawn in the faint look on every floor.
    -- The buildup of the Karnak Twins' gas marks the cells of the gas that follows and hurts an
    -- eighth as often.
    local FAINT_TEMPLATES = {
        buildup_twin_toxic_gas = true,
        buildup_twin_toxic_gas_slow = true,
    }

    --- Limits of a rebuild.
    -- A filled cell has to lie within `GRID_TOLERANCE` metres of its grid point on both axes,
    -- about one step of the offsets a client receives, within `MAX_GRID_INDEX` cells of its unit
    -- and within `MAX_HEIGHT_OFFSET` metres of its height; a patch with a cell beyond any of them
    -- is refused. A row's run of cells ends where a cell's height leaves `RUN_HEIGHT_STEP`
    -- centimetres around the height of the run's first cell, and two cells at one grid position
    -- that close in height count once.
    local GRID_TOLERANCE = 0.125
    local MAX_GRID_INDEX = 500
    local MAX_HEIGHT_OFFSET = 500
    local RUN_HEIGHT_STEP = 50

    --- Packing of a cell into one sortable number; its row, then its column, then its height.
    -- The row and the column are offset by `COLUMN_OFFSET`, and the height is centimetres above
    -- the unit offset by `HEIGHT_OFFSET`.
    local COLUMN_OFFSET = 512
    local COLUMN_STRIDE = 1024
    local HEIGHT_OFFSET = 65536
    local HEIGHT_STRIDE = 131072

    --- Seconds the scan rests after a failure before it tries again.
    local SCAN_FAILURE_COOLDOWN = 5

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- Followed liquid areas.
    -- `_patch_by_unit` maps a unit to its patch, and `_patches` lists the patches in the order
    -- they appeared, the order they are drawn in. A patch is `{ id, unit, extension,
    -- template_name, family, faint, cell_size, x, y, z, cells, full, refused, rects, rect_count,
    -- min_x, max_x, min_y, max_y, min_z, max_z }`. `rects` holds five numbers per rectangle, its
    -- world `x0, y0, x1, y1` and its height `z`; entries past `rect_count` rectangles are stale.
    -- `_ignored` maps every other unit of the system to its extension, so the template of a unit
    -- that is not drawn is asked for once. `_rect_total` counts the rectangles of all patches.
    local _patch_by_unit = {}
    local _patches = {}
    local _patch_count = 0
    local _ignored = {}
    local _ignored_count = 0
    local _rect_total = 0
    local _next_id = 1
    local _holds_state = false

    --- Which families the followed patches were picked for; fire, gas, slime and Tox Flamer fire.
    local _family_enabled = { false, false, false, false }

    --- The game's templates, false once they could not be read, and each template's cell size, false without one.
    local _templates = nil
    local _cell_size_by_template = {}

    --- Scratch list of the packed cells of one rebuild, and how many entries its last use left.
    local _scratch_keys = {}
    local _scratch_key_count = 0

    --- Failure and debug log state; the time the scan may run again, the last failure written and
    -- the templates whose refusal was written.
    local _retry_t = 0
    local _last_logged_failure = nil
    local _logged_refusals = {}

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
        mod:info(string_format("[Radar] hazard patch %s failed | %s", what, tostring(failure)))
    end

    --- Logs once per template why none of its patches can be followed, and only in debug mode.
    -- string: template_name liquid area template
    -- string: reason what could not be read
    local function _log_template_refusal(template_name, reason)
        if _logged_refusals[template_name] or not _debug_logs_on() then
            return
        end

        _logged_refusals[template_name] = true
        mod:info(string_format("[Radar] hazard patch refused | template=%s reason=%s", template_name, reason))
    end

    --- Drops every followed patch and every ignored unit, unless nothing is held.
    local function _drop_state()
        if not _holds_state then
            return
        end

        table_clear(_patch_by_unit)
        table_clear(_patches)
        table_clear(_ignored)
        _patch_count = 0
        _ignored_count = 0
        _rect_total = 0
        _holds_state = false
    end

    --- Returns a template's cell size from the game's own template table, or nil when it cannot be read.
    -- The game has loaded that module long before a mission runs, so asking for it is a lookup;
    -- each template is asked for once per mission.
    -- string: template_name liquid area template
    -- treturn: ?number cell size in metres
    local function _template_cell_size(template_name)
        local cell_size = _cell_size_by_template[template_name]

        if cell_size == nil then
            local templates = _templates

            if templates == nil then
                local ok, result = pcall(require, TEMPLATES_PATH)

                templates = ok and type(result) == "table" and result or false
                _templates = templates
            end

            local template = templates and templates[template_name]
            local size = type(template) == "table" and template.cell_size

            cell_size = type(size) == "number" and size > 0 and size < math_huge and size or false
            _cell_size_by_template[template_name] = cell_size
        end

        return cell_size or nil
    end

    -- ----------------------------------------------------------------------------
    -- Footprints
    -- ----------------------------------------------------------------------------

    --- Sets a patch's rectangle count and keeps the total in step.
    -- tab: patch followed patch
    -- int: rect_count number of rectangles in its `rects`
    local function _set_rect_count(patch, rect_count)
        _rect_total = _rect_total - patch.rect_count + rect_count
        patch.rect_count = rect_count
    end

    --- Rebuilds a patch's rectangles from its filled cells.
    -- Every filled cell is snapped onto the grid by its offset from the unit and packed into one
    -- number. Sorted, the cells of a row follow each other by column and then by height, so one
    -- walk drops a second cell at a grid position and merges each run of neighbours of one height
    -- into a rectangle. A second cell at a position on another level starts a run of its own. A
    -- cell that cannot be read or does not land on the grid refuses the whole patch, which then
    -- draws nothing until its counts change again.
    -- tab: patch followed patch
    -- tab: flow the extension's cells by grid index
    -- treturn: ?string why the patch was refused, nil when it was built
    local function _rebuild_patch(patch, flow)
        local keys = _scratch_keys
        local vector3_components = _vector3_components
        local cell = patch.cell_size
        local row = cell * ROW_PER_CELL
        local unit_x, unit_y, unit_z = patch.x, patch.y, patch.z
        local count = 0
        local refusal = nil

        for _, liquid in pairs(flow) do
            if liquid.full == true then
                local x, y, z = vector3_components(liquid.position:unbox())

                if x == nil or y == nil or z == nil then
                    refusal = "a cell without a position"

                    break
                end

                local dx = x - unit_x
                local dy = y - unit_y
                local dz = z - unit_z
                local j = math_floor(dy / row + 0.5)
                local i = math_floor(dx / cell - j * 0.5 + 0.5)
                local off_x = dx - (i + j * 0.5) * cell
                local off_y = dy - j * row

                if not (off_x <= GRID_TOLERANCE and off_x >= -GRID_TOLERANCE
                        and off_y <= GRID_TOLERANCE and off_y >= -GRID_TOLERANCE
                        and i <= MAX_GRID_INDEX and i >= -MAX_GRID_INDEX
                        and j <= MAX_GRID_INDEX and j >= -MAX_GRID_INDEX
                        and dz <= MAX_HEIGHT_OFFSET and dz >= -MAX_HEIGHT_OFFSET) then
                    refusal = "a cell off the grid"

                    break
                end

                count = count + 1
                keys[count] = ((j + COLUMN_OFFSET) * COLUMN_STRIDE + i + COLUMN_OFFSET) * HEIGHT_STRIDE
                    + math_floor(dz * 100 + 0.5) + HEIGHT_OFFSET
            end
        end

        for k = count + 1, _scratch_key_count do
            keys[k] = nil
        end

        _scratch_key_count = count

        if refusal ~= nil then
            _set_rect_count(patch, 0)

            return refusal
        end

        if count > 1 then
            table_sort(keys)
        end

        local rects = patch.rects
        local n = 0
        local min_x, max_x = math_huge, -math_huge
        local min_y, max_y = math_huge, -math_huge
        local min_z, max_z = math_huge, -math_huge
        local run_cells = 0
        local run_first = 0
        local run_last = 0
        local run_first_height = 0
        local run_height_sum = 0
        local last_column = nil
        local last_height = 0

        for k = 1, count + 1 do
            local key = keys[k]
            local column = nil
            local height = 0

            if key ~= nil then
                height = key % HEIGHT_STRIDE
                column = (key - height) / HEIGHT_STRIDE
            end

            if column ~= nil and column == last_column and height - last_height <= RUN_HEIGHT_STEP then
                last_height = height
            else
                if run_cells > 0 and column == run_last + 1 and height - run_first_height <= RUN_HEIGHT_STEP
                    and run_first_height - height <= RUN_HEIGHT_STEP then
                    run_last = column
                    run_height_sum = run_height_sum + height
                    run_cells = run_cells + 1
                else
                    if run_cells > 0 then
                        local first_i = run_first % COLUMN_STRIDE
                        local j = (run_first - first_i) / COLUMN_STRIDE - COLUMN_OFFSET
                        local x0 = unit_x + (first_i - COLUMN_OFFSET + j * 0.5 - 0.5) * cell
                        local x1 = x0 + (run_last - run_first + 1) * cell
                        local y0 = unit_y + (j - 0.5) * row
                        local y1 = y0 + row
                        local z = unit_z + (run_height_sum / run_cells - HEIGHT_OFFSET) * 0.01

                        rects[n + 1] = x0
                        rects[n + 2] = y0
                        rects[n + 3] = x1
                        rects[n + 4] = y1
                        rects[n + 5] = z
                        n = n + 5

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

                    if column ~= nil then
                        run_first = column
                        run_last = column
                        run_first_height = height
                        run_height_sum = height
                        run_cells = 1
                    else
                        run_cells = 0
                    end
                end

                last_column = column
                last_height = height
            end
        end

        _set_rect_count(patch, n / 5)
        patch.min_x = min_x
        patch.max_x = max_x
        patch.min_y = min_y
        patch.max_y = max_y
        patch.min_z = min_z
        patch.max_z = max_z

        return nil
    end

    --- Counts a patch's cells and rebuilds its rectangles when a count changed.
    -- In debug mode a rebuild is written with what it made of the cells, and a refusal once per
    -- cause. Raises when the extension no longer holds its cells as a table.
    -- tab: patch followed patch
    local function _update_patch(patch)
        local flow = rawget(patch.extension, "_flow")

        if type(flow) ~= "table" then
            error("a liquid area without its cell table")
        end

        local cells = 0
        local full = 0

        for _, liquid in pairs(flow) do
            cells = cells + 1

            if liquid.full == true then
                full = full + 1
            end
        end

        if cells == patch.cells and full == patch.full then
            return
        end

        patch.cells = cells
        patch.full = full

        local refusal = _rebuild_patch(patch, flow)

        if not _debug_logs_on() then
            patch.refused = refusal

            return
        end

        if refusal == nil then
            mod:info(string_format(
                "[Radar] hazard patch | id=%d template=%s family=%s cells=%d filled=%d rectangles=%d t=%.2f",
                patch.id,
                patch.template_name,
                FAMILY_NAMES[patch.family],
                cells,
                full,
                patch.rect_count,
                _safe_gameplay_time() or 0
            ))
        elseif refusal ~= patch.refused then
            mod:info(string_format("[Radar] hazard patch refused | id=%d template=%s reason=%s", patch.id,
                patch.template_name, refusal))
        end

        patch.refused = refusal
    end

    --- Starts following a liquid area when its template is on the allow-list and its family is on.
    -- A patch needs its template's cell size and its unit's position, the grid point every cell is
    -- snapped against. Without the cell size it is never drawn, and without the position it is
    -- asked for again on the next scan.
    -- param: unit liquid area unit
    -- tab: extension liquid area extension
    -- treturn: ?tab patch, nil for a unit to leave alone
    -- treturn: bool whether the unit is to be asked again on the next scan
    local function _follow(unit, extension)
        local template_name = rawget(extension, "_area_template_name")
        local family = type(template_name) == "string" and FAMILY_BY_TEMPLATE[template_name] or nil

        if family == nil or not _family_enabled[family] then
            return nil, false
        end

        local cell_size = _template_cell_size(template_name)

        if cell_size == nil then
            _log_template_refusal(template_name, "no cell size")

            return nil, false
        end

        local position = _safe_unit_position(unit)

        if position == nil then
            _log_template_refusal(template_name, "no unit position")

            return nil, true
        end

        local id = _next_id

        _next_id = id + 1

        return {
            id = id,
            unit = unit,
            extension = extension,
            template_name = template_name,
            family = family,
            faint = FAINT_TEMPLATES[template_name] == true,
            cell_size = cell_size,
            x = position.x,
            y = position.y,
            z = position.z,
            cells = -1,
            full = -1,
            refused = nil,
            rects = {},
            rect_count = 0,
            min_x = 0,
            max_x = 0,
            min_y = 0,
            max_y = 0,
            min_z = 0,
            max_z = 0,
        }, false
    end

    -- ----------------------------------------------------------------------------
    -- Scan
    -- ----------------------------------------------------------------------------

    --- Runs one scan; inside `pcall` from `_scan_hazard_patches`.
    -- Reads the three family settings before anything of the game; with all of them off nothing
    -- is held and the liquid area system is not asked. The fire setting stands for both fire
    -- families. A changed setting drops what is held, so this scan picks the units again. Then
    -- every unit of the system is visited once; a followed
    -- one has its cells counted, a new one is followed or remembered as ignored, and what has
    -- left the system, or has another extension now, is dropped.
    local function _scan()
        local family_enabled = _family_enabled
        local fire = mod:get("show_hazard_fire_patches") ~= false
        local gas = mod:get("show_hazard_gas_patches") ~= false
        local slime = mod:get("show_hazard_slime_patches") ~= false

        if fire ~= family_enabled[1] or gas ~= family_enabled[2] or slime ~= family_enabled[3] then
            family_enabled[1] = fire
            family_enabled[2] = gas
            family_enabled[3] = slime
            family_enabled[4] = fire
            _drop_state()
        end

        if not fire and not gas and not slime then
            return
        end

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

        local patch_by_unit = _patch_by_unit
        local patches = _patches
        local ignored = _ignored
        local seen = 0
        local seen_ignored = 0

        _holds_state = true

        for unit, extension in pairs(map) do
            local patch = patch_by_unit[unit]

            if patch ~= nil and patch.extension ~= extension then
                patch_by_unit[unit] = nil
                patch = nil
            end

            if patch == nil and ignored[unit] ~= extension then
                if ignored[unit] ~= nil then
                    ignored[unit] = nil
                    _ignored_count = _ignored_count - 1
                end

                local ask_again

                patch, ask_again = _follow(unit, extension)

                if patch ~= nil then
                    _patch_count = _patch_count + 1
                    patches[_patch_count] = patch
                    patch_by_unit[unit] = patch
                elseif not ask_again then
                    ignored[unit] = extension
                    _ignored_count = _ignored_count + 1
                    seen_ignored = seen_ignored + 1
                end
            elseif patch == nil then
                seen_ignored = seen_ignored + 1
            end

            if patch ~= nil then
                seen = seen + 1
                _update_patch(patch)
            end
        end

        if seen < _patch_count then
            local debug_logs = _debug_logs_on()
            local kept = 0

            for k = 1, _patch_count do
                local patch = patches[k]
                local unit = patch.unit

                if patch_by_unit[unit] == patch and map[unit] == patch.extension then
                    kept = kept + 1
                    patches[kept] = patch
                else
                    if patch_by_unit[unit] == patch then
                        patch_by_unit[unit] = nil
                    end

                    _set_rect_count(patch, 0)

                    if debug_logs then
                        mod:info(string_format("[Radar] hazard patch gone | id=%d template=%s t=%.2f", patch.id,
                            patch.template_name, _safe_gameplay_time() or 0))
                    end
                end
            end

            for k = kept + 1, _patch_count do
                patches[k] = nil
            end

            _patch_count = kept
        end

        if seen_ignored < _ignored_count then
            for unit, extension in pairs(ignored) do
                if map[unit] ~= extension then
                    ignored[unit] = nil
                    _ignored_count = _ignored_count - 1
                end
            end
        end
    end

    --- Reads the game's hazard patches; called on the droppable scan tick.
    -- A failure drops the state, rests the scan for `SCAN_FAILURE_COOLDOWN` seconds and is logged
    -- once in debug mode, so a changed game interface costs the feature and nothing else.
    function _scan_hazard_patches()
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

    --- Clears every followed patch and the log state for a new mission.
    -- The game's templates are asked for again, so a table that could not be read is not kept.
    function _reset_hazard_patch_state()
        _holds_state = true
        _drop_state()
        table_clear(_cell_size_by_template)
        table_clear(_logged_refusals)
        _templates = nil
        _next_id = 1
        _retry_t = 0
        _last_logged_failure = nil
    end

    --- Returns the hazard patches to draw, for the patch renderer.
    -- Called on every radar draw, and answers nil at once while no patch has a rectangle. The
    -- list and its patches belong to this module and are only to be read.
    -- treturn: ?tab patches in the order they are drawn in, each with its `family` (1 fire, 2
    --   gas, 3 slime, 4 Tox Flamer fire), `faint`, `rects`, `rect_count` and bounds
    -- treturn: ?int number of patches
    function mod:get_hazard_patches()
        if _rect_total <= 0 then
            return nil, nil
        end

        return _patches, _patch_count
    end

    -- ----------------------------------------------------------------------------
    -- DMF callbacks
    -- ----------------------------------------------------------------------------

    local previous_on_disabled = mod.on_disabled

    --- DMF callback, chained after any previously installed handler; drops the followed patches.
    -- Radar's update stops while it is disabled, so nothing else would clear patches left behind.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_disabled = function(...)
        if previous_on_disabled then
            previous_on_disabled(...)
        end

        _reset_hazard_patch_state()
    end
end
