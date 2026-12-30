-- Hazard patches: the game's hostile fire, gas and slime patches as rectangles on the radar floor.
-- Installs the real module into a fake shared environment with a fake liquid area system whose
-- client and host extensions hold their cells as the game's classes do, loads the real patch
-- renderer and the clipper against a recording `Gui.triangle`, with Pox Gas zones in the shape
-- `Radar_pox_gas.lua` hands them over, and runs the real HUD element's frame draw around
-- stand-ins for the map geometry layers.

local MODULE_PATH = "Radar/scripts/mods/Radar/Radar_hazard_patches.lua"
local RENDERER_PATH = "Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua"
local CLIPPER_PATH = "Radar/scripts/mods/Radar/ui/Radar_triangle_clipper.lua"
local DEFINITIONS_PATH = "Radar/scripts/mods/Radar/Radar_enemy_definitions.lua"
local HUD_PATH = "Radar/scripts/mods/Radar/ui/Radar_hud_element.lua"
local TEMPLATES_PATH = "scripts/settings/liquid_area/liquid_area_templates"

-- Depth of a grid row in cell sizes, the step a client receives a cell's offset in, and the limits
-- the module works within.
local ROW_PER_CELL = math.sqrt(3) * 0.5
local NETWORK_STEP = 0.1231
local SCAN_FAILURE_COOLDOWN = 5

local FIRE, GAS, SLIME, TOX_FIRE, POX_GAS = 1, 2, 3, 4, 5
local FAMILY_SETTINGS = { "show_hazard_fire_patches", "show_hazard_gas_patches", "show_hazard_slime_patches" }

-- The game's liquid area templates of 1.14.0 with their cell sizes; the ones Radar draws by family,
-- then the ones it leaves alone.
local DRAWN_TEMPLATES = {
    renegade_grenadier_fire_grenade = { FIRE, 1.1 },
    prop_fire = { FIRE, 0.75 },
    renegade_flamer_liquid_paint = { FIRE, 0.8 },
    cultist_flamer_liquid_paint = { TOX_FIRE, 0.8 },
    renegade_flamer_backpack = { FIRE, 0.85 },
    interrupted_renegade_flamer_backpack = { FIRE, 0.85 },
    cultist_flamer_backpack = { TOX_FIRE, 0.7 },
    interrupted_cultist_flamer_backpack = { TOX_FIRE, 0.7 },
    grudge_mark_combustion_fire = { FIRE, 0.8 },
    cultist_grenadier_gas = { GAS, 1.5 },
    rotten_armor = { GAS, 1 },
    twin_toxic_gas = { GAS, 3 },
    twin_gas_phase_toxic_gas = { GAS, 3 },
    buildup_twin_toxic_gas = { GAS, 3 },
    buildup_twin_toxic_gas_slow = { GAS, 3 },
    grudge_mark_fuming_gas = { GAS, 1.5 },
    beast_of_nurgle_slime = { SLIME, 1 },
    havoc_enemy_corruption_liquid = { SLIME, 1 },
    prop_corruptor = { SLIME, 0.65 },
    nurgle_slime_world = { SLIME, 1 },
    chaos_poxwalker_spewer_vomit = { SLIME, 0.75 },
}
local FAINT_TEMPLATES = { buildup_twin_toxic_gas = true, buildup_twin_toxic_gas_slow = true }
local OTHER_TEMPLATES = {
    fire_grenade = 0.75,
    broker_tox_grenade = 1.2,
    fire_trap = 0.75,
    shock_trap = 0.75,
    promethium = 0.75,
    ambush_disappear_toxic_gas = 3,
    prop_druglab_tank = 0.4,
    prop_filtration_tank = 0.8,
    twin_grenade_gas = 1,
    toxic_gas = 1,
}

local BARREL_FIRE = "prop_fire"
local TOX_FLAMER_FIRE = "cultist_flamer_liquid_paint"
local BOMBER_FIRE = "renegade_grenadier_fire_grenade"
local BOMBER_GAS = "cultist_grenadier_gas"
local BEAST_SLIME = "beast_of_nurgle_slime"
local TWINS_GAS = "twin_gas_phase_toxic_gas"
local TWINS_BUILDUP = "buildup_twin_toxic_gas"

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the test that counts what
-- a resting scan creates does not count compiled traces.
if jit then
    jit.off()
end

table.clear = table.clear or function(t)
    for key in pairs(t) do
        t[key] = nil
    end
end

local function assert_equal(expected, actual, message)
    if expected ~= actual then
        error((message or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function assert_true(value, message)
    if value ~= true then
        error(message or "expected true", 2)
    end
end

local function assert_nil(actual, message)
    if actual ~= nil then
        error((message or "expected nil") .. ": got " .. tostring(actual), 2)
    end
end

local function assert_near(expected, actual, tolerance, message)
    if type(actual) ~= "number" or math.abs(expected - actual) > tolerance then
        error((message or "values differ") .. ": expected " .. tostring(expected) .. " within " .. tostring(tolerance)
            .. ", got " .. tostring(actual), 2)
    end
end

--- Kilobytes that `count` calls of `step` create while the collector is stopped.
-- `collectgarbage("count")` also counts Lua's own stack. A full collection can halve that stack, and
-- the first call deep enough grows it back once, which is nothing the code under test creates. What
-- the calls themselves create shows in every batch, so the smaller of two batches is returned.
local function created_kilobytes(count, step)
    local created = math.huge

    collectgarbage("collect")
    collectgarbage("stop")

    for _ = 1, 2 do
        local kilobytes = collectgarbage("count")

        for _ = 1, count do
            step()
        end

        created = math.min(created, collectgarbage("count") - kilobytes)
    end

    collectgarbage("restart")

    return created
end

-- ------------------------------------------------------------------------------------------
-- Module harness
-- ------------------------------------------------------------------------------------------

--- The game's two extension classes, reduced to the class name an instance answers with.
local HuskLiquidAreaExtension = { __class_name = "HuskLiquidAreaExtension" }

HuskLiquidAreaExtension.__index = HuskLiquidAreaExtension

local LiquidAreaExtension = { __class_name = "LiquidAreaExtension" }

LiquidAreaExtension.__index = LiquidAreaExtension

--- The game's template table, reduced to the field the module reads.
local function default_templates()
    local templates = {}

    for name, entry in pairs(DRAWN_TEMPLATES) do
        templates[name] = { name = name, cell_size = entry[2] }
    end

    for name, cell_size in pairs(OTHER_TEMPLATES) do
        templates[name] = { name = name, cell_size = cell_size }
    end

    return templates
end

--- An offset as a client receives it, rounded to the network step.
local function client_offset(value)
    return math.floor(value / NETWORK_STEP + 0.5) * NETWORK_STEP
end

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `settings`, `templates` (false for a template module that cannot be read),
-- `on_disabled` (a handler installed before the module) and `quiet` (the harness records no order)
local function new_harness(options)
    options = options or {}

    local settings = options.settings or {}
    local calls = { system = 0, map = 0, require = 0, unbox = 0, position = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        lines = {},
        order = {},
        clock = { t = 0 },
        map = {},
        templates = options.templates == nil and default_templates() or options.templates,
    }
    local record_order = options.quiet ~= true
    local mod = { on_disabled = options.on_disabled }

    function mod:get(setting_id)
        if record_order then
            harness.order[#harness.order + 1] = "get " .. setting_id
        end

        return settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    harness.system = {
        _unit_to_extension_map = harness.map,
        unit_to_extension_map = function(self)
            calls.map = calls.map + 1

            if harness.fail_map then
                error("the map was refused")
            end

            return self._unit_to_extension_map
        end,
    }

    local env = {
        mod = mod,
        require = function(path)
            calls.require = calls.require + 1
            assert(path == TEMPLATES_PATH, "another game module was asked for")

            if harness.templates == false then
                error("module not found")
            end

            return harness.templates
        end,
    }

    setmetatable(env, { __index = _G })

    env._safe_extension_system = function(name)
        calls.system = calls.system + 1
        assert(name == "liquid_area_system", "another extension system was asked for")

        if record_order then
            harness.order[#harness.order + 1] = "system"
        end

        return harness.system
    end

    env._safe_unit_position = function(unit)
        calls.position = calls.position + 1

        local position = unit.position

        return position and { x = position.x, y = position.y, z = position.z } or nil
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    env._vector3_components = function(vector)
        if not vector then
            return nil, nil, nil
        end

        return vector.x, vector.y, vector.z
    end

    assert(loadfile(MODULE_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Adds a liquid area as a client holds it, or as the host does with `host`.
    -- ?tab: patch_options `position`, `host`, `unit` (to reuse a unit) and `cell_size`
    function harness.add_patch(template_name, patch_options)
        patch_options = patch_options or {}

        local unit = patch_options.unit or { position = patch_options.position or { x = 0, y = 0, z = 0 } }
        local extension = { _flow = {}, _area_template_name = template_name }
        local template = harness.templates and harness.templates[template_name]
        local patch = {
            unit = unit,
            extension = extension,
            host = patch_options.host == true,
            cell_size = patch_options.cell_size or template and template.cell_size,
            cells = {},
            count = 0,
        }

        setmetatable(extension, patch.host and LiquidAreaExtension or HuskLiquidAreaExtension)
        harness.map[unit] = extension

        --- Adds the cell at grid position `i`, `j` from the unit, `dz` metres above it.
        -- The host's cell lies on the grid point. A client's lies at the unit's position plus the
        -- offset rounded to the network step. `shift` moves the read position off that place.
        function patch.cell(i, j, full, dz, shift)
            local cell = patch.cell_size
            local offset_x = (i + j * 0.5) * cell
            local offset_y = j * cell * ROW_PER_CELL
            local offset_z = dz or 0

            if not patch.host then
                offset_x = client_offset(offset_x)
                offset_y = client_offset(offset_y)
                offset_z = client_offset(offset_z)
            end

            if shift then
                offset_x = offset_x + (shift.x or 0)
                offset_y = offset_y + (shift.y or 0)
            end

            local index = patch.count + 1

            patch.count = index
            patch.cells[index] = { i = i, j = j, dz = dz or 0, full = full == true }
            extension._flow[index] = {
                full = full == true,
                position = {
                    unbox = function()
                        calls.unbox = calls.unbox + 1

                        if harness.fail_unbox then
                            error("unbox refused")
                        end

                        if patch.cells[index].unreadable then
                            return nil
                        end

                        return { x = unit.position.x + offset_x, y = unit.position.y + offset_y,
                            z = unit.position.z + offset_z }
                    end,
                },
            }

            return index
        end

        --- Adds a block of cells, `columns` wide and `rows` deep, starting at grid position `i`, `j`.
        function patch.block(i, j, columns, rows, full, dz)
            for row = 0, rows - 1 do
                for column = 0, columns - 1 do
                    patch.cell(i + column, j + row, full, dz)
                end
            end
        end

        function patch.fill(index)
            extension._flow[index].full = true
            patch.cells[index].full = true
        end

        function patch.remove(index)
            extension._flow[index] = nil
            patch.cells[index] = nil
        end

        function patch.delete()
            harness.map[unit] = nil
        end

        --- Whether the game's own rounding puts a point into one of the patch's filled cells.
        function patch.game_says_filled(x, y)
            local cell = patch.cell_size
            local row = cell * ROW_PER_CELL
            local j = math.floor((y - unit.position.y) / row + 0.5)
            local i = math.floor(((x - unit.position.x) - j * 0.5 * cell) / cell + 0.5)

            for _, entry in pairs(patch.cells) do
                if entry.full and entry.i == i and entry.j == j then
                    return true
                end
            end

            return false
        end

        return patch
    end

    --- Runs one scan, as the droppable tick does.
    function harness.scan(t)
        if t then
            harness.clock.t = t
        end

        env._scan_hazard_patches()
    end

    --- The patches the renderer is handed, as a list, or nil.
    function harness.patches()
        local patches, count = mod:get_hazard_patches()

        if patches == nil then
            return nil
        end

        local list = {}

        for i = 1, count do
            list[i] = patches[i]
        end

        return list
    end

    --- The record the module keeps for a patch of the harness.
    function harness.record_of(patch)
        for _, record in ipairs(harness.patches() or {}) do
            if record.unit == patch.unit then
                return record
            end
        end
    end

    function harness.lines_with(text)
        local count = 0

        for _, line in ipairs(harness.lines) do
            if line:find(text, 1, true) then
                count = count + 1
            end
        end

        return count
    end

    return harness
end

--- A patch record's rectangles as a list of `{ x0, y0, x1, y1, z }`.
local function rectangles(record)
    local list = {}

    for r = 0, record.rect_count * 5 - 5, 5 do
        list[#list + 1] = { record.rects[r + 1], record.rects[r + 2], record.rects[r + 3], record.rects[r + 4],
            record.rects[r + 5] }
    end

    return list
end

--- How many of the rectangles hold a point, seen from above.
local function covering(list, x, y)
    local count = 0

    for i = 1, #list do
        local rect = list[i]

        if x >= rect[1] and x < rect[3] and y >= rect[2] and y < rect[4] then
            count = count + 1
        end
    end

    return count
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- The three options
-- ------------------------------------------------------------------------------------------

test("with all three options off nothing of the game is read", function()
    local harness = new_harness({ settings = {
        show_hazard_fire_patches = false,
        show_hazard_gas_patches = false,
        show_hazard_slime_patches = false,
    } })

    harness.add_patch(BARREL_FIRE).cell(0, 0, true)
    harness.add_patch(BOMBER_GAS).cell(0, 0, true)
    harness.add_patch(BEAST_SLIME).cell(0, 0, true)
    harness.scan(1)
    harness.scan(1.25)

    assert_equal(0, harness.calls.system, "the liquid area system was asked")
    assert_equal(0, harness.calls.require, "the templates were asked for")
    assert_equal(0, harness.calls.unbox, "a cell was read")
    assert_nil(harness.patches(), "a patch was handed to the renderer")
end)

test("the options are read before the game, and each family follows its own", function()
    local harness = new_harness()
    local fire = harness.add_patch(BARREL_FIRE)
    local gas = harness.add_patch(BOMBER_GAS, { position = { x = 40, y = 0, z = 0 } })
    local slime = harness.add_patch(BEAST_SLIME, { position = { x = 80, y = 0, z = 0 } })
    local tox_fire = harness.add_patch(TOX_FLAMER_FIRE, { position = { x = 120, y = 0, z = 0 } })

    fire.cell(0, 0, true)
    gas.cell(0, 0, true)
    slime.cell(0, 0, true)
    tox_fire.cell(0, 0, true)
    harness.scan(1)

    local function families_drawn()
        local families = {}

        for _, record in ipairs(harness.patches() or {}) do
            families[#families + 1] = record.family
        end

        table.sort(families)

        return table.concat(families, " ")
    end

    -- Unset options count as on, and the three of them are asked before the system.
    assert_equal("get show_hazard_fire_patches", harness.order[1], "the first read")
    assert_equal("get show_hazard_gas_patches", harness.order[2], "the second read")
    assert_equal("get show_hazard_slime_patches", harness.order[3], "the third read")
    assert_equal("system", harness.order[4], "the system was not asked after the options")
    assert_equal("1 2 3 4", families_drawn(), "families with every option unset")

    -- A Dreg Tox Flamer's fire is a family of its own, for its colour, and follows the fire option.
    for family, setting_id in ipairs(FAMILY_SETTINGS) do
        for other = 1, 3 do
            harness.settings[FAMILY_SETTINGS[other]] = other == family
        end

        harness.scan(1 + family)
        assert_equal(family == FIRE and "1 4" or tostring(family), families_drawn(), setting_id .. " alone")
    end

    -- Switching a family off takes its patches away on the next scan, and on again brings them back.
    for other = 1, 3 do
        harness.settings[FAMILY_SETTINGS[other]] = true
    end

    harness.scan(5)
    assert_equal("1 2 3 4", families_drawn(), "every family on again")

    local unboxed = harness.calls.unbox

    harness.settings.show_hazard_gas_patches = false
    harness.scan(5.25)

    local families = {}

    for _, record in ipairs(harness.patches()) do
        families[record.family] = true
    end

    assert_true(families[FIRE] == true and families[SLIME] == true and families[TOX_FIRE] == true
        and families[GAS] == nil, "the gas patch stayed after its option was switched off")

    -- A family that is off has its cells left unread.
    gas.cell(1, 0, true)
    harness.calls.unbox = 0
    harness.scan(5.5)
    harness.scan(5.75)
    assert_equal(0, harness.calls.unbox, "cells were read while nothing changed, or of a family that is off")
    assert_true(unboxed > 0, "the patches were never built")
end)

-- ------------------------------------------------------------------------------------------
-- The allow-list
-- ------------------------------------------------------------------------------------------

test("only the templates on the allow-list are drawn, each as its family", function()
    local harness = new_harness()
    local expected = {}
    local x = 0

    for name, entry in pairs(DRAWN_TEMPLATES) do
        x = x + 100
        harness.add_patch(name, { position = { x = x, y = 0, z = 0 } }).cell(0, 0, true)
        expected[name] = entry[1]
    end

    -- A cell of a liquid area that is not drawn raises when it is read.
    local function untouchable(name)
        local patch = harness.add_patch(name, { position = { x = -100, y = 0, z = 0 }, cell_size = 1 })

        patch.extension._flow[1] = setmetatable({}, { __index = function()
            error("a cell of " .. tostring(name) .. " was read")
        end })

        return patch
    end

    for name in pairs(OTHER_TEMPLATES) do
        untouchable(name)
    end

    untouchable("a_template_of_a_later_patch")
    untouchable(nil)
    untouchable(42)

    harness.settings.debug_mode = true
    harness.scan(1)
    harness.scan(1.25)

    local patches = harness.patches()
    local seen = 0

    for _, record in ipairs(patches) do
        assert_equal(expected[record.template_name], record.family, record.template_name .. " has another family")
        assert_equal(FAINT_TEMPLATES[record.template_name] == true, record.faint,
            record.template_name .. " faint look")
        assert_equal(1, record.rect_count, record.template_name .. " rectangles")
        seen = seen + 1
    end

    local drawn = 0

    for _ in pairs(DRAWN_TEMPLATES) do
        drawn = drawn + 1
    end

    assert_equal(21, drawn, "templates on the spec's list")
    assert_equal(drawn, seen, "templates drawn")
    assert_equal(0, harness.lines_with("failed"), "a liquid area that is not drawn was read")
end)

-- ------------------------------------------------------------------------------------------
-- Footprints
-- ------------------------------------------------------------------------------------------

--- A pool of Hab Dreyko's own slime from a client capture on 2026-12-06; its unit's position and
-- its 87 cells as the client read them, `{ x, y, z, filled }`, 60 of them filled.
local HAB_DREYKO_SLIME_UNIT = { x = 168.178, y = -328.963, z = 10.187 }
local HAB_DREYKO_SLIME_CELLS = {
    { 168.72, -331.50, 9.62, 1 }, { 167.24, -330.64, 9.49, 1 }, { 172.66, -331.50, 9.37, 0 },
    { 168.72, -329.78, 10.11, 1 }, { 171.18, -330.64, 9.49, 1 }, { 167.24, -328.92, 9.99, 1 },
    { 165.64, -328.06, 9.99, 1 }, { 171.18, -328.92, 9.74, 1 }, { 169.70, -328.06, 10.23, 1 },
    { 173.64, -329.78, 9.37, 0 }, { 168.22, -334.21, 9.12, 0 }, { 172.16, -328.92, 9.62, 1 },
    { 166.62, -333.35, 9.25, 1 }, { 163.67, -326.33, 9.12, 0 }, { 165.15, -332.49, 9.37, 1 },
    { 170.69, -333.35, 9.37, 0 }, { 163.67, -331.50, 9.37, 0 }, { 169.21, -332.49, 9.49, 1 },
    { 167.73, -331.50, 9.49, 1 }, { 171.67, -326.33, 9.62, 0 }, { 166.13, -330.64, 9.49, 1 },
    { 171.67, -331.50, 9.49, 1 }, { 167.73, -329.78, 9.74, 1 }, { 170.19, -330.64, 9.62, 1 },
    { 166.13, -328.92, 9.86, 1 }, { 164.65, -328.06, 9.74, 1 }, { 170.19, -328.92, 9.99, 1 },
    { 168.72, -328.06, 10.48, 1 }, { 172.66, -329.78, 9.49, 1 }, { 167.24, -334.21, 9.12, 0 },
    { 164.16, -327.19, 9.49, 1 }, { 165.64, -333.35, 9.37, 1 }, { 164.16, -332.49, 9.37, 0 },
    { 169.70, -333.35, 9.37, 1 }, { 172.16, -327.19, 9.62, 0 }, { 166.62, -331.50, 9.37, 1 },
    { 172.16, -332.49, 9.25, 0 }, { 165.15, -330.64, 9.37, 1 }, { 170.69, -331.50, 9.49, 1 },
    { 165.15, -328.92, 9.74, 1 }, { 173.15, -330.64, 9.37, 0 }, { 169.21, -328.92, 10.23, 1 },
    { 167.73, -328.06, 10.36, 1 }, { 171.67, -329.78, 9.62, 1 }, { 166.13, -334.21, 9.25, 0 },
    { 171.67, -328.06, 9.74, 1 }, { 164.65, -333.35, 9.37, 0 }, { 170.19, -334.21, 9.25, 0 },
    { 168.72, -333.35, 9.37, 1 }, { 172.66, -328.06, 9.62, 0 }, { 167.24, -332.49, 9.25, 1 },
    { 165.15, -334.21, 9.37, 0 }, { 165.64, -331.50, 9.37, 1 }, { 168.22, -332.49, 9.37, 1 },
    { 171.18, -332.49, 9.37, 1 }, { 164.16, -330.64, 9.25, 1 }, { 169.70, -331.50, 9.62, 1 },
    { 170.69, -326.33, 9.99, 0 }, { 170.19, -327.19, 10.23, 0 }, { 168.22, -330.64, 9.74, 1 },
    { 171.18, -327.19, 9.86, 1 }, { 162.68, -329.78, 9.49, 0 }, { 169.70, -329.78, 9.86, 1 },
    { 172.16, -330.64, 9.49, 1 }, { 165.15, -325.47, 9.49, 0 }, { 166.62, -329.78, 9.62, 1 },
    { 164.16, -325.47, 9.49, 0 }, { 168.22, -328.92, 10.23, 1 }, { 166.62, -328.06, 10.11, 1 },
    { 170.69, -329.78, 9.62, 1 }, { 165.15, -327.19, 9.74, 1 }, { 163.67, -328.06, 9.25, 0 },
    { 170.69, -328.06, 9.99, 1 }, { 163.67, -329.78, 9.25, 1 }, { 165.64, -329.78, 9.62, 1 },
    { 169.21, -334.21, 9.25, 0 }, { 173.15, -328.92, 9.49, 0 }, { 169.21, -330.64, 9.74, 1 },
    { 167.73, -333.35, 9.25, 1 }, { 164.65, -329.78, 9.37, 1 }, { 164.65, -326.33, 9.49, 1 },
    { 166.13, -332.49, 9.37, 1 }, { 171.67, -333.35, 9.37, 0 }, { 164.65, -331.50, 9.37, 1 },
    { 164.16, -328.92, 9.49, 1 }, { 170.19, -332.49, 9.49, 1 }, { 163.18, -330.64, 9.49, 0 },
}

--- Adds the same irregular patch to a harness; a blob with a hole, a rim and a second arm.
local function add_blob(harness, template_name, patch_options)
    local patch = harness.add_patch(template_name, patch_options)

    patch.block(-3, -2, 6, 4, true)
    patch.block(4, 0, 3, 1, true)
    patch.block(-4, 3, 2, 2, true)
    patch.block(-5, -3, 9, 1, false)
    patch.cell(3, 0, false)
    patch.cell(-1, 4, true)

    return patch
end

test("a client's rounded cells give the rectangles of the host's exact ones", function()
    for name, entry in pairs(DRAWN_TEMPLATES) do
        local position = { x = 123.4567, y = -78.9012, z = 12.345 }
        local client = new_harness()
        local host = new_harness()

        add_blob(client, name, { position = position })
        add_blob(host, name, { position = position, host = true })
        client.scan(1)
        host.scan(1)

        local client_rects = rectangles(client.patches()[1])
        local host_rects = rectangles(host.patches()[1])

        assert_true(#host_rects > 3, name .. ": the blob made too few rectangles")
        assert_equal(#host_rects, #client_rects, name .. ": rectangle count")

        for i = 1, #host_rects do
            for field = 1, 5 do
                assert_near(host_rects[i][field], client_rects[i][field], 1e-9,
                    name .. ": rectangle " .. i .. " field " .. field)
            end
        end

        -- The client's read positions really were off the grid, up to half a network step.
        local cell = entry[2]
        local off = math.abs(client_offset(0.5 * cell) - 0.5 * cell) + math.abs(client_offset(cell) - cell)
            + math.abs(client_offset(cell * ROW_PER_CELL) - cell * ROW_PER_CELL)

        assert_true(off > 1e-6, name .. ": the client cells were not rounded")
    end
end)

test("Hab Dreyko's slime as a client received it is drawn where it fills, and only there", function()
    local harness = new_harness()
    local patch = harness.add_patch("nurgle_slime_world", { position = HAB_DREYKO_SLIME_UNIT })

    for k, cell in ipairs(HAB_DREYKO_SLIME_CELLS) do
        patch.extension._flow[k] = {
            full = cell[4] == 1,
            position = { unbox = function() return { x = cell[1], y = cell[2], z = cell[3] } end },
        }
    end

    harness.scan(1)

    local record = harness.patches()[1]

    assert_true(record ~= nil, "the pool was not drawn")
    assert_equal(SLIME, record.family, "the family")
    assert_true(record.refused == nil, "a cell of the pool lay off the grid")
    assert_equal(60, record.full, "filled cells")

    local list = rectangles(record)

    for k, cell in ipairs(HAB_DREYKO_SLIME_CELLS) do
        assert_equal(cell[4] == 1 and 1 or 0, covering(list, cell[1], cell[2]),
            "cell " .. k .. (cell[4] == 1 and ", filled," or ", on the rim,") .. " under the rectangles")
    end
end)

test("the rectangles cover exactly what the game treats as a filled cell, once", function()
    math.randomseed(216)

    for name in pairs(DRAWN_TEMPLATES) do
        for _, host in ipairs({ false, true }) do
            local harness = new_harness()
            local position = { x = -310.25 + math.random() * 50, y = 97.5 + math.random() * 50, z = 3 }
            local patch = harness.add_patch(name, { position = position, host = host })
            local taken = {}
            local i, j = 0, 0
            local filled = 0

            -- A random walk over the grid's six neighbours; three cells in four fill.
            for _ = 1, 90 do
                local key = i * 1000 + j

                if not taken[key] then
                    taken[key] = true

                    local full = math.random() < 0.75

                    patch.cell(i, j, full)
                    filled = filled + (full and 1 or 0)
                end

                local step = math.random(6)

                if step == 1 then
                    i = i + 1
                elseif step == 2 then
                    i = i - 1
                elseif step == 3 then
                    j = j + 1
                elseif step == 4 then
                    j = j - 1
                elseif step == 5 then
                    i, j = i + 1, j - 1
                else
                    i, j = i - 1, j + 1
                end
            end

            harness.scan(1)

            local record = harness.patches()[1]
            local list = rectangles(record)
            local cell = patch.cell_size
            local label = name .. (host and " (host)" or " (client)")

            assert_true(#list > 0 and #list <= filled, label .. ": rectangle count " .. #list .. " for " .. filled)

            for _ = 1, 1500 do
                local x = record.min_x - cell + math.random() * (record.max_x - record.min_x + 2 * cell)
                local y = record.min_y - cell + math.random() * (record.max_y - record.min_y + 2 * cell)

                assert_equal(patch.game_says_filled(x, y) and 1 or 0, covering(list, x, y),
                    string.format("%s: rectangles over %.4f, %.4f", label, x, y))
            end

            -- The rectangles' area is the filled cells' area.
            local area = 0

            for r = 1, #list do
                area = area + (list[r][3] - list[r][1]) * (list[r][4] - list[r][2])
            end

            assert_near(filled * cell * cell * ROW_PER_CELL, area, 1e-6, label .. ": covered area")
        end
    end
end)

test("the rim is not drawn, and a cell is once it fills", function()
    local harness = new_harness()
    local patch = harness.add_patch(BOMBER_FIRE, { position = { x = 10, y = 20, z = 0 } })
    local rim = {}

    patch.cell(0, 0, true)

    for i = 1, 4 do
        rim[i] = patch.cell(i, 0, false)
    end

    harness.scan(1)

    local record = harness.patches()[1]
    local cell = 1.1

    assert_equal(1, record.rect_count, "rectangles with one filled cell")
    assert_near(10 - cell * 0.5, record.rects[1], 1e-9, "left edge")
    assert_near(10 + cell * 0.5, record.rects[3], 1e-9, "right edge")
    assert_near(20 - cell * ROW_PER_CELL * 0.5, record.rects[2], 1e-9, "lower edge")
    assert_near(20 + cell * ROW_PER_CELL * 0.5, record.rects[4], 1e-9, "upper edge")

    patch.fill(rim[1])
    patch.fill(rim[2])
    harness.scan(1.25)
    assert_equal(1, record.rect_count, "the filled neighbours did not join the run")
    assert_near(10 + cell * 2.5, record.rects[3], 1e-9, "the run's right edge after two cells filled")

    -- A patch that has no filled cell yet is followed without a rectangle.
    local empty = new_harness()

    empty.add_patch(BOMBER_FIRE).cell(0, 0, false)
    empty.scan(1)
    assert_nil(empty.patches(), "a patch without a filled cell was handed to the renderer")
end)

test("a row's run of filled cells is one rectangle, and rows lie half a cell apart", function()
    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE, { position = { x = 5, y = -3, z = 1 } })
    local cell = 0.75
    local row = cell * ROW_PER_CELL

    -- Row 0 holds a run of five and, after a gap, a run of two. Row 1 holds a run of three.
    patch.block(-2, 0, 5, 1, true)
    patch.block(4, 0, 2, 1, true)
    patch.block(0, 1, 3, 1, true)
    harness.scan(1)

    local list = rectangles(harness.patches()[1])

    assert_equal(3, #list, "rectangles")

    -- Sorted by row and then by column.
    assert_near(5 + (-2 - 0.5) * cell, list[1][1], 1e-9, "the first run's left edge")
    assert_near(5 + (2 + 0.5) * cell, list[1][3], 1e-9, "the first run's right edge")
    assert_near(5 + (4 - 0.5) * cell, list[2][1], 1e-9, "the second run's left edge")
    assert_near(5 + (5 + 0.5) * cell, list[2][3], 1e-9, "the second run's right edge")
    assert_near(-3 - row * 0.5, list[1][2], 1e-9, "row 0 lower edge")
    assert_near(-3 + row * 0.5, list[1][4], 1e-9, "row 0 upper edge")

    -- The next row starts where the first ends and lies half a cell further along X.
    assert_near(list[1][4], list[3][2], 1e-9, "row 1 does not start where row 0 ends")
    assert_near(5 + (0 + 0.5 - 0.5) * cell, list[3][1], 1e-9, "row 1 left edge")
    assert_near(5 + (2 + 0.5 + 0.5) * cell, list[3][3], 1e-9, "row 1 right edge")
    assert_near(1, list[3][5], 1e-9, "a flat patch's height")

    -- A row below the unit is shifted the other way.
    patch.cell(0, -1, true)
    harness.scan(1.25)
    list = rectangles(harness.patches()[1])
    assert_equal(4, #list, "rectangles with a row below")
    assert_near(5 + (0 - 0.5 - 0.5) * cell, list[1][1], 1e-9, "row -1 left edge")
    assert_near(-3 - row * 1.5, list[1][2], 1e-9, "row -1 lower edge")

    -- Bounds are those of the rectangles.
    local record = harness.patches()[1]

    assert_near(5 + (-2 - 0.5) * cell, record.min_x, 1e-9, "bounds: min x")
    assert_near(5 + (5 + 0.5) * cell, record.max_x, 1e-9, "bounds: max x")
    assert_near(-3 - row * 1.5, record.min_y, 1e-9, "bounds: min y")
    assert_near(-3 + row * 1.5, record.max_y, 1e-9, "bounds: max y")
    assert_near(1, record.min_z, 1e-9, "bounds: min z")
    assert_near(1, record.max_z, 1e-9, "bounds: max z")
end)

test("a grid position is drawn once, and a second level at that position on its own", function()
    for _, host in ipairs({ false, true }) do
        local harness = new_harness()
        local patch = harness.add_patch(TWINS_GAS, { position = { x = 0, y = 0, z = 10 }, host = host })
        local label = host and "host" or "client"

        patch.block(0, 0, 4, 1, true)

        -- The same position again at the same height, and once more a few centimetres up.
        patch.cell(1, 0, true)
        patch.cell(2, 0, true, 0.3)
        harness.scan(1)

        local list = rectangles(harness.patches()[1])

        assert_equal(1, #list, label .. ": cells at one position and height were drawn twice")
        assert_near(4 * 3, list[1][3] - list[1][1], 1e-9, label .. ": the run's width")

        -- A cell on a level three metres up shares the position; it is a rectangle of its own.
        patch.cell(1, 0, true, 3)
        harness.scan(1.25)
        list = rectangles(harness.patches()[1])

        local upper = 0
        local lower_width = 0

        for i = 1, #list do
            if list[i][5] > 12 then
                upper = upper + 1
                assert_near(3, list[i][3] - list[i][1], 1e-9, label .. ": the upper cell's width")
                assert_near(13, list[i][5], 0.07, label .. ": the upper cell's height")
            else
                lower_width = lower_width + list[i][3] - list[i][1]
                assert_near(10, list[i][5], 0.2, label .. ": the lower run's height")
            end
        end

        assert_equal(1, upper, label .. ": rectangles on the upper level")
        assert_near(4 * 3, lower_width, 1e-9, label .. ": the lower level lost or doubled a cell")
    end
end)

test("a run ends where the height leaves half a metre, and a rectangle carries its cells' mean height", function()
    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE, { position = { x = 0, y = 0, z = 0 }, host = true })
    local cell = 0.75

    -- Fire running down stairs along X: 0.2 m lower with every cell.
    for i = 0, 9 do
        patch.cell(i, 0, true, -0.2 * i)
    end

    harness.scan(1)

    local list = rectangles(harness.patches()[1])

    -- Heights 0, -0.2 and -0.4 stay within half a metre of the first; the fourth cell starts anew.
    assert_equal(4, #list, "runs down the stairs")
    assert_near(3 * cell, list[1][3] - list[1][1], 1e-9, "the first run's width")
    assert_near(-0.2, list[1][5], 1e-9, "the first run's mean height")
    assert_near(-0.8, list[2][5], 1e-9, "the second run's mean height")
    assert_near(1 * cell, list[4][3] - list[4][1], 1e-9, "the last run's width")
    assert_near(-1.8, list[4][5], 1e-9, "the last run's height")

    local record = harness.patches()[1]

    assert_near(-1.8, record.min_z, 1e-9, "the patch's lowest rectangle")
    assert_near(-0.2, record.max_z, 1e-9, "the patch's highest rectangle")

    -- A step of exactly half a metre still joins, a larger one does not.
    local step = new_harness()
    local stepped = step.add_patch(BARREL_FIRE, { host = true })

    stepped.cell(0, 0, true, 0)
    stepped.cell(1, 0, true, 0.5)
    stepped.cell(2, 0, true, -0.51)
    step.scan(1)
    assert_equal(2, step.patches()[1].rect_count, "runs around a half metre step")
end)

-- ------------------------------------------------------------------------------------------
-- A patch's life
-- ------------------------------------------------------------------------------------------

test("a patch is rebuilt only when its counts change, and a resting scan creates nothing", function()
    local harness = new_harness({ quiet = true })
    local fire = harness.add_patch(BARREL_FIRE)
    local gas = harness.add_patch(BOMBER_GAS, { position = { x = 60, y = 0, z = 0 } })

    fire.block(-5, -3, 11, 6, true)
    gas.block(-4, -4, 8, 8, true)

    local rim = fire.cell(6, 0, false)

    harness.scan(1)

    local built = harness.calls.unbox

    assert_equal(11 * 6 + 8 * 8, built, "cells read by the first build")

    for step = 1, 8 do
        harness.scan(1 + step * 0.25)
    end

    assert_equal(built, harness.calls.unbox, "resting patches were read again")
    assert_equal(2, harness.calls.position, "a unit's position was not read once per patch")

    -- One more filled cell rebuilds that patch alone.
    fire.fill(rim)
    harness.scan(4)
    assert_equal(built + 11 * 6 + 1, harness.calls.unbox, "cells read after one cell filled")

    -- One more rim cell is a new count as well, though the rectangles stay.
    local before = rectangles(harness.record_of(gas))

    gas.cell(4, 0, false)
    harness.scan(4.25)
    assert_equal(built + 11 * 6 + 1 + 8 * 8, harness.calls.unbox, "cells read after a rim cell was added")
    assert_equal(#before, harness.record_of(gas).rect_count, "a rim cell changed the rectangles")

    assert_equal(0, created_kilobytes(2000, harness.env._scan_hazard_patches), "kilobytes 2000 resting scans created")

    -- The renderer's question creates nothing either.
    local mod = harness.mod

    assert_equal(0, created_kilobytes(2000, function()
        mod:get_hazard_patches()
    end), "kilobytes 2000 questions of the renderer created")
end)

test("a painted patch is followed for its whole life", function()
    local harness = new_harness()
    local patch = harness.add_patch(BEAST_SLIME, { position = { x = 7, y = 7, z = 0 } })

    -- It starts as a cell and the ring around it, and is still painted into shortly before its end.
    patch.cell(0, 0, true)

    for _, neighbour in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, -1 }, { -1, 1 } }) do
        patch.cell(neighbour[1], neighbour[2], true)
    end

    harness.scan(0.2)

    local record = harness.patches()[1]

    assert_equal(3, record.rect_count, "rectangles of the first seven cells")

    local filled = 7

    for step = 1, 19 do
        patch.block(2 + step, 0, 1, 2, true)
        filled = filled + 2
        harness.scan(0.2 + step)

        local area = 0

        for _, rect in ipairs(rectangles(record)) do
            area = area + (rect[3] - rect[1]) * (rect[4] - rect[2])
        end

        assert_near(filled * ROW_PER_CELL, area, 1e-9, "the covered area " .. step .. " s into the patch's life")
    end

    assert_true(record == harness.patches()[1], "the patch was followed anew while it grew")

    -- The game deletes the unit at the end of its life, and the patch goes with it.
    patch.delete()
    harness.scan(20.2)
    assert_nil(harness.patches(), "the patch outlived its unit")
end)

test("cells the game clears from a patch during its life leave the drawing with them", function()
    local harness = new_harness()
    local patch = harness.add_patch("grudge_mark_combustion_fire", { position = { x = -4, y = 9, z = 0 } })
    local first = patch.count + 1

    patch.block(-3, -2, 7, 5, true)

    local last = patch.count

    patch.cell(5, 0, false)
    harness.scan(0.2)

    local record = harness.patches()[1]

    assert_equal(5, record.rect_count, "rectangles of the burning trail")

    -- A Sanctification Grenade clears the cells within its reach, here the three rows in the middle.
    local cleared = 0

    for index = first, last do
        local cell = patch.cells[index]

        if cell.j >= -1 and cell.j <= 1 then
            patch.remove(index)
            cleared = cleared + 1
        end
    end

    harness.scan(0.4)

    local after = rectangles(record)

    assert_equal(21, cleared, "cells cleared")
    assert_equal(2, #after, "rectangles left after the clearing")

    for index = first, last do
        local kept = patch.cells[index]

        if kept ~= nil then
            local x = -4 + (kept.i + kept.j * 0.5) * 0.8
            local y = 9 + kept.j * 0.8 * ROW_PER_CELL

            assert_equal(1, covering(after, x, y), "a cell the grenade left")
        end
    end

    assert_equal(0, covering(after, -4, 9), "the cleared middle")

    -- Once every cell is cleared, nothing of the patch is drawn, and the game then deletes its unit.
    for index = first, patch.count do
        if patch.cells[index] ~= nil then
            patch.remove(index)
        end
    end

    harness.scan(0.6)
    assert_equal(0, record.rect_count, "rectangles of a patch without a cell")
    assert_nil(harness.mod:get_hazard_patches(), "a patch without a cell handed to the layer")
end)

test("a patch leaves when its unit leaves the system, and the others keep their order", function()
    local harness = new_harness()
    local patches = {}

    for index = 1, 5 do
        patches[index] = harness.add_patch(BARREL_FIRE, { position = { x = index * 30, y = 0, z = 0 } })
        patches[index].cell(0, 0, true)
        harness.scan(index)
    end

    local records = harness.patches()

    for index = 1, 5 do
        assert_true(records[index].unit == patches[index].unit, "patch " .. index .. " is not listed as it appeared")
    end

    patches[2].delete()
    patches[4].delete()
    harness.scan(6)
    records = harness.patches()
    assert_equal(3, #records, "patches after two units left")
    assert_true(records[1].unit == patches[1].unit and records[2].unit == patches[3].unit
        and records[3].unit == patches[5].unit, "the remaining patches changed their order")

    local _, count = harness.mod:get_hazard_patches()

    assert_equal(3, count, "the count handed to the renderer")

    -- A unit of a liquid area that is not drawn leaves without a trace as well.
    local grenade = harness.add_patch("fire_grenade", { position = { x = 500, y = 0, z = 0 } })

    grenade.cell(0, 0, true)
    harness.scan(7)
    grenade.delete()
    harness.scan(8)
    assert_equal(3, #harness.patches(), "an ignored unit changed the patches")

    for index = 1, 5 do
        patches[index].delete()
    end

    harness.scan(9)
    assert_nil(harness.patches(), "patches after every unit left")
    assert_equal(0, harness.lines_with("failed"), "a failure was logged")
end)

test("a unit that gets another extension is followed anew", function()
    local harness = new_harness()
    local first = harness.add_patch(BARREL_FIRE, { position = { x = 0, y = 0, z = 0 } })

    first.block(0, 0, 3, 1, true)
    harness.scan(1)
    assert_equal(FIRE, harness.patches()[1].family, "the first patch")

    -- The engine hands the unit's handle to a new liquid area, here a gas cloud with other cells.
    local second = harness.add_patch(BOMBER_GAS, { unit = first.unit })

    second.block(0, 0, 1, 2, true)
    harness.scan(1.25)

    local patches = harness.patches()

    assert_equal(1, #patches, "patches for one unit")
    assert_equal(GAS, patches[1].family, "the unit kept its old patch")
    assert_equal(2, patches[1].rect_count, "the new extension's cells were not read")
    assert_true(patches[1].extension == second.extension, "the patch holds the old extension")

    -- The same holds when the new liquid area is one that is not drawn, and the other way round.
    harness.add_patch("fire_grenade", { unit = first.unit }).cell(0, 0, true)
    harness.scan(1.5)
    assert_nil(harness.patches(), "a patch stayed for an extension that is not drawn")

    harness.add_patch(BEAST_SLIME, { unit = first.unit }).cell(0, 0, true)
    harness.scan(1.75)
    assert_equal(SLIME, harness.patches()[1].family, "an ignored unit's new extension was not looked at")
end)

test("a unit whose position cannot be read is asked again, and a template without a cell size never drawn", function()
    local harness = new_harness({ settings = { debug_mode = true } })
    local patch = harness.add_patch(BARREL_FIRE)
    local position = patch.unit.position

    patch.cell(0, 0, true)
    patch.unit.position = nil
    harness.scan(1)
    harness.scan(1.25)
    assert_nil(harness.patches(), "a patch without a unit position was drawn")
    assert_equal(2, harness.calls.position, "the unit's position was not asked for again")
    assert_equal(0, harness.calls.unbox, "cells were read without the grid's anchor")
    assert_equal(1, harness.lines_with("[Radar] hazard patch refused | template=prop_fire reason=no unit position"),
        "the refusal line")

    patch.unit.position = position
    harness.scan(1.5)
    assert_equal(1, #harness.patches(), "the patch was not followed once its position could be read")

    -- The cell size comes from the game's own table; without it nothing is guessed.
    for _, templates in ipairs({
        false,
        {},
        { [BARREL_FIRE] = {} },
        { [BARREL_FIRE] = { cell_size = 0 } },
        { [BARREL_FIRE] = { cell_size = "0.75" } },
        { [BARREL_FIRE] = { cell_size = math.huge } },
        { [BARREL_FIRE] = "a template" },
    }) do
        local broken = new_harness({ templates = templates, settings = { debug_mode = true } })

        broken.add_patch(BARREL_FIRE, { cell_size = 0.75 }).cell(0, 0, true)
        broken.add_patch(BARREL_FIRE, { cell_size = 0.75, position = { x = 9, y = 9, z = 0 } }).cell(0, 0, true)
        broken.scan(1)
        broken.scan(1.25)
        assert_nil(broken.patches(), "a patch was drawn with a guessed cell size")
        assert_equal(0, broken.calls.unbox, "cells were read without a cell size")
        assert_equal(1, broken.calls.require, "the templates were asked for more than once")
        assert_equal(1, broken.lines_with("[Radar] hazard patch refused | template=prop_fire reason=no cell size"),
            "the refusal was not written once per template")
        assert_equal(0, broken.lines_with("failed"), "a missing cell size failed the scan")
    end
end)

test("a cell off the grid refuses its patch alone", function()
    local harness = new_harness({ settings = { debug_mode = true } })
    local good = harness.add_patch(BARREL_FIRE)
    local bad = harness.add_patch(BOMBER_GAS, { position = { x = 50, y = 0, z = 0 } })

    good.block(0, 0, 3, 2, true)
    bad.block(0, 0, 3, 2, true)

    -- A filled cell a quarter of a metre from its grid point, more than the rounding ever moves one.
    local stray = bad.cell(5, 0, true, 0, { x = 0.25 })

    harness.scan(1)

    local patches = harness.patches()

    assert_equal(2, #patches, "followed patches")
    assert_equal(2, harness.record_of(good).rect_count, "the patch on the grid")
    assert_equal(0, harness.record_of(bad).rect_count, "a patch with a cell off the grid was drawn")
    assert_equal(1, harness.lines_with("template=cultist_grenadier_gas reason=a cell off the grid"),
        "the refusal line")
    assert_equal(1, harness.lines_with("[Radar] hazard patch refused | id="), "refusal lines")

    -- It stays refused while it rests and while the stray cell is there, and is drawn without it.
    bad.cell(3, 0, true)
    harness.scan(1.25)
    harness.scan(1.5)
    assert_equal(0, harness.record_of(bad).rect_count, "a refused patch was drawn while the stray cell was there")
    assert_equal(1, harness.lines_with("refused | id="), "the refusal was written again")

    bad.remove(stray)
    harness.scan(1.75)
    assert_equal(2, harness.record_of(bad).rect_count, "the patch was not drawn once every cell lay on the grid")

    -- Half a network step off is what a client reads, and is drawn. So is the rim wherever it lies.
    local edge = new_harness()
    local patch = edge.add_patch(BARREL_FIRE, { host = true })

    patch.cell(0, 0, true, 0, { x = NETWORK_STEP * 0.5, y = -NETWORK_STEP * 0.5 })
    patch.cell(1, 0, false, 0, { x = 0.3 })
    edge.scan(1)
    assert_equal(1, edge.patches()[1].rect_count, "a cell half a network step off its grid point was refused")

    -- The same on the other axis, far from the unit and far above it.
    for _, case in ipairs({
        { shift = { y = -0.2 }, label = "off along Y" },
        { i = 600, label = "beyond the grid" },
        { dz = 600, label = "far above the unit" },
    }) do
        local other = new_harness()
        local refused = other.add_patch(BARREL_FIRE, { host = true })

        refused.cell(0, 0, true)
        refused.cell(case.i or 1, 0, true, case.dz, case.shift)
        other.scan(1)
        assert_nil(other.patches(), "a patch with a cell " .. case.label .. " was drawn")
    end

    -- A filled cell whose position cannot be read refuses the patch as well.
    local unreadable = new_harness()
    local blind = unreadable.add_patch(BARREL_FIRE)

    blind.cell(0, 0, true)
    blind.cells[blind.cell(1, 0, true)].unreadable = true
    unreadable.scan(1)
    assert_nil(unreadable.patches(), "a patch with an unreadable cell was drawn")
end)

test("a failing scan drops what it held, rests and tries again", function()
    local harness = new_harness({ settings = { debug_mode = true } })

    harness.add_patch(BARREL_FIRE).cell(0, 0, true)
    harness.scan(10)
    assert_equal(1, #harness.patches(), "the patch before the failure")

    harness.fail_map = true
    harness.scan(10.25)
    assert_nil(harness.patches(), "a failed scan kept its patches")
    assert_equal(1, harness.lines_with("[Radar] hazard patch scan failed |"), "the failure line")

    local asked = harness.calls.system

    harness.scan(12)
    harness.scan(15.2)
    assert_equal(asked, harness.calls.system, "the scan did not rest after its failure")

    harness.scan(10.25 + SCAN_FAILURE_COOLDOWN)
    assert_equal(asked + 1, harness.calls.system, "the scan did not try again after its rest")
    assert_equal(1, harness.lines_with("scan failed"), "the same failure was logged twice")

    harness.fail_map = false
    harness.scan(21)
    assert_equal(1, #harness.patches(), "the patch after the failure")

    -- A cell that raises, and an extension that lost its cell table, fail the scan the same way.
    harness.fail_unbox = true
    harness.add_patch(BOMBER_GAS, { position = { x = 30, y = 0, z = 0 } }).cell(0, 0, true)
    harness.scan(22)
    assert_nil(harness.patches(), "a raising cell left patches behind")
    harness.fail_unbox = false
    harness.scan(27.5)
    assert_equal(2, #harness.patches(), "both patches after the rest")

    harness.add_patch(BEAST_SLIME, { position = { x = 60, y = 0, z = 0 } }).extension._flow = nil
    harness.scan(28)
    assert_nil(harness.patches(), "an extension without its cells left patches behind")
    assert_equal(1, harness.lines_with("a liquid area without its cell table"), "the cause was not logged")

    -- A mission whose time starts over is not held up by the old rest.
    harness.scan(0.5)
    assert_true(harness.calls.system > asked + 3, "a new mission waited for the old rest")

    -- Without debug mode a failure writes nothing.
    local quiet = new_harness()

    quiet.fail_map = true
    quiet.scan(1)
    assert_equal(0, #quiet.lines, "a failure was logged without debug mode")

    -- A system that is not there yet, or that hands out no map, is no failure.
    local missing = new_harness({ settings = { debug_mode = true } })

    missing.add_patch(BARREL_FIRE).cell(0, 0, true)
    missing.scan(1)
    missing.system.unit_to_extension_map = nil
    missing.scan(1.25)
    assert_nil(missing.patches(), "patches without a system map")
    assert_equal(0, missing.lines_with("failed"), "a missing map was logged as a failure")
end)

test("the mission reset and disabling the mod clear everything", function()
    local previous_calls = 0
    local harness = new_harness({
        settings = { debug_mode = true },
        on_disabled = function(initial_call)
            previous_calls = previous_calls + (initial_call == "argument" and 1 or 0)
        end,
    })

    harness.add_patch(BARREL_FIRE).cell(0, 0, true)
    harness.scan(100)
    assert_equal(1, #harness.patches(), "the patch before the reset")
    assert_equal(1, harness.lines_with("[Radar] hazard patch | id=1 "), "the first patch id")

    harness.env._reset_hazard_patch_state()
    assert_nil(harness.patches(), "the reset kept a patch")

    -- The next mission starts its ids over and asks for the templates again.
    harness.scan(1)
    assert_equal(1, #harness.patches(), "the patch after the reset")
    assert_equal(2, harness.lines_with("[Radar] hazard patch | id=1 "), "the patch id after the reset")
    assert_equal(2, harness.calls.require, "the templates were not asked for again")

    harness.mod.on_disabled("argument")
    assert_nil(harness.patches(), "disabling the mod kept a patch")
    assert_equal(1, previous_calls, "the handler installed before was not called with the arguments")

    -- A failure's rest ends with the reset.
    harness.fail_map = true
    harness.scan(2)
    harness.fail_map = false
    harness.env._reset_hazard_patch_state()
    harness.scan(2.25)
    assert_equal(1, #harness.patches(), "the reset did not end the rest after a failure")
end)

test("debug logs write each rebuild and each end, and nothing without debug mode", function()
    local harness = new_harness({ settings = { debug_mode = true } })
    local patch = harness.add_patch(BARREL_FIRE)

    patch.block(0, 0, 2, 1, true)

    local rim = patch.cell(2, 0, false)

    harness.scan(4)
    assert_equal("[Radar] hazard patch | id=1 template=prop_fire family=fire cells=3 filled=2 rectangles=1 t=4.00",
        harness.lines[1], "the first line")

    harness.scan(4.25)
    assert_equal(1, #harness.lines, "a resting patch wrote a line")

    patch.fill(rim)
    harness.scan(4.5)
    assert_equal("[Radar] hazard patch | id=1 template=prop_fire family=fire cells=3 filled=3 rectangles=1 t=4.50",
        harness.lines[2], "the rebuild line")

    local gas = harness.add_patch(TWINS_BUILDUP, { position = { x = 90, y = 0, z = 0 } })

    gas.cell(0, 0, true)
    harness.scan(5)
    assert_equal("[Radar] hazard patch | id=2 template=buildup_twin_toxic_gas family=gas cells=1 filled=1"
        .. " rectangles=1 t=5.00", harness.lines[3], "a second patch's line")

    patch.delete()
    harness.scan(9)
    assert_equal("[Radar] hazard patch gone | id=1 template=prop_fire t=9.00", harness.lines[4], "the end line")
    assert_equal(4, #harness.lines, "lines written")

    local quiet = new_harness()
    local silent = quiet.add_patch(BARREL_FIRE)

    silent.cell(0, 0, true)
    quiet.scan(1)
    silent.cell(1, 0, true, 0, { x = 0.3 })
    quiet.scan(2)
    silent.delete()
    quiet.scan(3)
    assert_equal(0, #quiet.lines, "a line was written without debug mode")
end)

-- ------------------------------------------------------------------------------------------
-- The renderer
-- ------------------------------------------------------------------------------------------

local CENTER_X, CENTER_Y = 110, 310
local UI_SCALE = 4 / 3
local PROJECTION_RADIUS = 142
local LAYER = 102
local FAMILY_COLORS = {
    { 110, 255, 120, 30 },
    { 100, 150, 215, 70 },
    { 110, 200, 160, 50 },
    { 130, 50, 255, 80 },
    { 90, 130, 220, 40 },
}
local FAMILY_PREFIXES = {
    "radar_hazard_fire", "radar_hazard_gas", "radar_hazard_slime", "radar_hazard_tox_fire", "radar_navmesh_pox_gas",
}
local FAINT_OPACITY = 0.4

--- A colour's faint look.
local function faint(color)
    return { math.floor(color[1] * FAINT_OPACITY + 0.5), color[2], color[3], color[4] }
end

--- A patch as the module hands it to the renderer, from a list of `{ x0, y0, x1, y1, z }`.
local function fake_patch(family, list, is_faint)
    local patch = { family = family, faint = is_faint == true, rects = {}, rect_count = #list,
        min_x = math.huge, max_x = -math.huge, min_y = math.huge, max_y = -math.huge, min_z = math.huge,
        max_z = -math.huge }

    for i = 1, #list do
        local rect = list[i]

        for field = 1, 5 do
            patch.rects[(i - 1) * 5 + field] = rect[field]
        end

        patch.min_x = math.min(patch.min_x, rect[1])
        patch.max_x = math.max(patch.max_x, rect[3])
        patch.min_y = math.min(patch.min_y, rect[2])
        patch.max_y = math.max(patch.max_y, rect[4])
        patch.min_z = math.min(patch.min_z, rect[5])
        patch.max_z = math.max(patch.max_z, rect[5])
    end

    return patch
end

--- Loads a fresh renderer and clipper.
-- The fake `Color` stamps the frame it was made in, and the fake `Gui.triangle` refuses a colour
-- from another frame, since the engine's colours do not outlive theirs. The renderer loads the Pox
-- Gas indicator, which asks for the game's UI renderer; a stand-in answers while the chunk loads.
-- ?tab: options `colors` (colour by prefix), `settings`, `forward` (the view direction, north-up
-- without), `gui` (false for a game without `Gui.triangle`), `patches` (false for a mod without
-- the module's method), `zones` (false for a mod without the Pox Gas module's method), `areas` (false
-- for a mod without the shrine areas' method) and `plain`
-- (engine stand-ins that create nothing and only count triangles)
local function new_renderer(options)
    options = options or {}

    local harness = { emitted = {}, frame = 0, colors = options.colors or {}, settings = options.settings or {},
        lines = {}, values = {}, asked = 0, zones_asked = 0, color_calls = 0, overview = false,
        forward = options.forward or false, plain_triangles = 0 }
    local mod = {}
    local previous = { get_mod = rawget(_G, "get_mod"), Gui = rawget(_G, "Gui"), Vector3 = rawget(_G, "Vector3"),
        Color = rawget(_G, "Color"), require = rawget(_G, "require") }

    harness.mod = mod

    function mod:get(id)
        return harness.settings[id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    function mod:is_overview_mode_active()
        return harness.overview
    end

    function mod:get_radar_color(prefix, fallback)
        harness.color_calls = harness.color_calls + 1

        return harness.colors[prefix] or fallback
    end

    function mod:radar_profiler_value(name, value)
        harness.values[name] = value
    end

    function mod:radar_projection_forward(rotation)
        assert(rotation == harness.rotation, "another rotation was projected")

        if harness.forward then
            return harness.forward.x, harness.forward.y
        end

        return nil, nil
    end

    function mod:io_dofile(path)
        return assert(loadfile(path .. ".lua"))()
    end

    if options.patches ~= false then
        function mod:get_hazard_patches()
            harness.asked = harness.asked + 1

            if harness.patches == nil then
                return nil, nil
            end

            return harness.patches, #harness.patches
        end
    end

    if options.zones ~= false then
        function mod:get_pox_gas_patches()
            harness.zones_asked = harness.zones_asked + 1

            if harness.zones == nil then
                return nil, nil
            end

            return harness.zones, #harness.zones
        end
    end

    if options.areas ~= false then
        function mod:get_saints_grudge_shrine_area_patches()
            if harness.areas == nil then
                return nil, nil
            end

            return harness.areas, #harness.areas
        end
    end

    rawset(_G, "get_mod", function()
        return mod
    end)
    rawset(_G, "require", function(name)
        assert(name == "scripts/managers/ui/ui_renderer", "unexpected require of " .. tostring(name))

        return {}
    end)
    rawset(_G, "Vector3", options.plain and function()
        return nil
    end or function(x, _, z)
        return { x, z }
    end)
    rawset(_G, "Color", options.plain and function()
        return true
    end or function(a, r, g, b)
        return { a, r, g, b, frame = harness.frame }
    end)
    rawset(_G, "Gui", options.gui ~= false and {
        triangle = options.plain and function()
            harness.plain_triangles = harness.plain_triangles + 1
        end or function(_, a, b, c, layer, color)
            if harness.fail_triangle then
                error("the triangle was refused")
            end

            assert(color.frame == harness.frame, "a colour from another frame was drawn")
            harness.emitted[#harness.emitted + 1] = { a[1], a[2], b[1], b[2], c[1], c[2], layer, color }
        end,
    } or nil)

    harness.renderer = assert(loadfile(RENDERER_PATH))()
    harness.clip_and_emit = assert(loadfile(CLIPPER_PATH))()

    for name, value in pairs(previous) do
        rawset(_G, name, value)
    end

    rawset(_G, "get_mod", previous.get_mod)
    rawset(_G, "Gui", previous.Gui)

    harness.rotation = {}

    function harness.draw(t, player, range, style)
        harness.frame = harness.frame + 1
        harness.emitted = {}
        harness.renderer.draw({ gui = {}, scale = UI_SCALE, render_settings = { start_layer = 100 } }, t, player,
            harness.rotation, CENTER_X, CENTER_Y, PROJECTION_RADIUS, range, 2, style or "circle")

        return harness.emitted
    end

    --- Where the radar puts a world point, as the marker projection does.
    function harness.project(x, y, player, range)
        local scale = PROJECTION_RADIUS / range
        local dx, dy = x - player.x, y - player.y
        local forward = harness.forward

        if forward then
            return (dx * forward.y - dy * forward.x) * scale, -(dx * forward.x + dy * forward.y) * scale
        end

        return dx * scale, -dy * scale
    end

    --- What clipping a rectangle's two triangles to the radar draws, in the given colour.
    function harness.clipped(rect, player, range, is_circle, color)
        local saved = harness.emitted
        local expected = {}
        local ax, ay = harness.project(rect[1], rect[2], player, range)
        local bx, by = harness.project(rect[3], rect[2], player, range)
        local cx, cy = harness.project(rect[3], rect[4], player, range)
        local dx, dy = harness.project(rect[1], rect[4], player, range)
        local stamped = { color[1], color[2], color[3], color[4], frame = harness.frame }

        harness.emitted = expected
        harness.clip_and_emit({}, LAYER, stamped, is_circle, PROJECTION_RADIUS, PROJECTION_RADIUS * PROJECTION_RADIUS,
            UI_SCALE, CENTER_X, CENTER_Y, ax, ay, bx, by, cx, cy)
        harness.clip_and_emit({}, LAYER, stamped, is_circle, PROJECTION_RADIUS, PROJECTION_RADIUS * PROJECTION_RADIUS,
            UI_SCALE, CENTER_X, CENTER_Y, ax, ay, cx, cy, dx, dy)
        harness.emitted = saved

        return expected
    end

    return harness
end

local function same_color(color, expected)
    return color[1] == expected[1] and color[2] == expected[2] and color[3] == expected[3] and color[4] == expected[4]
end

local function assert_same_triangles(expected, actual, first, label)
    for i = 1, #expected do
        local got = actual[first + i - 1]

        assert_true(got ~= nil, label .. ": triangle " .. i .. " is missing")

        for j = 1, 7 do
            if math.abs(expected[i][j] - got[j]) > 1e-6 then
                error(string.format("%s: triangle %d field %d: expected %.6f, got %.6f", label, i, j, expected[i][j],
                    got[j]), 2)
            end
        end

        assert_true(same_color(got[8], expected[i][8]), label .. ": triangle " .. i .. " has another colour")
    end
end

--- How many of the emitted triangles carry a colour.
local function count_color(emitted, color)
    local count = 0

    for k = 1, #emitted do
        if same_color(emitted[k][8], color) then
            count = count + 1
        end
    end

    return count
end

test("the layer is active only while a patch has a rectangle to draw", function()
    local harness = new_renderer()

    assert_equal(false, harness.renderer.is_active(), "active without a patch")

    harness.patches = { fake_patch(FIRE, { { 1, 1, 2, 2, 0 } }) }
    assert_equal(true, harness.renderer.is_active(), "inactive with a patch")
    assert_equal(2, harness.asked, "the module was not asked once per question")
    assert_equal(1, harness.zones_asked, "the Pox Gas module was asked although a patch had answered")

    -- A Pox Gas zone makes the layer active on its own, and is drawn without any patch.
    harness.patches = nil
    harness.zones = { fake_patch(POX_GAS, { { 1, 1, 2, 2, 0 } }) }
    assert_equal(true, harness.renderer.is_active(), "inactive with a Pox Gas zone")
    assert_equal(2, #harness.draw(1, { x = 0, y = 0, z = 0 }, 25), "a zone drawn without any patch")

    local unsupported = new_renderer({ gui = false })

    unsupported.patches = { fake_patch(FIRE, { { 1, 1, 2, 2, 0 } }) }
    assert_equal(false, unsupported.renderer.is_active(), "active without Gui.triangle")
    unsupported.renderer.draw({ gui = {}, scale = 1 }, 1, { x = 0, y = 0, z = 0 }, {}, 0, 0, 100, 25, 2, "circle")

    local older = new_renderer({ patches = false, zones = false })

    assert_equal(false, older.renderer.is_active(), "active without the module's method")
    assert_equal(0, #older.draw(1, { x = 0, y = 0, z = 0 }, 25), "a draw without the module's method")
end)

-- The area a Defend the Faithful shrine grants its buff in is family 7, in the shrine's gold. It
-- makes the layer active on its own and lies under everything else, so a hazard inside it reads.
test("a shrine area is drawn first, under the gas zones and the patches, in the shrine gold", function()
    local SHRINE_AREA = 7
    local AREA_GOLD = { 80, 192, 160, 0 }
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    harness.areas = { fake_patch(SHRINE_AREA, { { -3, -3, 3, 3, 0 } }) }
    assert_equal(true, harness.renderer.is_active(), "inactive with a shrine area alone")

    local alone = harness.draw(1, player, 25)
    local area_triangles = #alone

    assert_true(area_triangles >= 2, "the shrine area was not drawn")

    for i = 1, area_triangles do
        assert_true(same_color(alone[i][8], AREA_GOLD), "the shrine area is not drawn in the shrine gold")
    end

    harness.zones = { fake_patch(POX_GAS, { { 1, 1, 2, 2, 0 } }) }
    harness.patches = { fake_patch(FIRE, { { 1, 1, 2, 2, 0 } }) }

    local all = harness.draw(2, player, 25)

    assert_equal(area_triangles + 4, #all, "the gas zone and the patch were not drawn with the area")

    for i = 1, area_triangles do
        assert_true(same_color(all[i][8], AREA_GOLD), "something was drawn before the shrine area")
    end

    for i = area_triangles + 1, #all do
        assert_true(not same_color(all[i][8], AREA_GOLD), "the shrine area was drawn over the gas or the patch")
    end
end)

test("a rectangle on the player's floor is two triangles in its family's colour", function()
    local player = { x = 3, y = -2, z = 10 }

    for _, style in ipairs({ "circle", "square", "auspex" }) do
        local harness = new_renderer()
        local rects = { { 5, 1, 9, 2.3, 10 }, { -6, -4, -1, -3.35, 11.5 }, { 0, 6, 4.5, 6.65, 8 },
            { -8, 3, -5, 4.4, 9 }, { 2, -9, 7, -6, 12 } }

        harness.patches = {
            fake_patch(FIRE, { rects[1] }),
            fake_patch(GAS, { rects[2] }),
            fake_patch(SLIME, { rects[3] }),
            fake_patch(TOX_FIRE, { rects[4] }),
        }
        harness.zones = { fake_patch(POX_GAS, {}, true), fake_patch(POX_GAS, { rects[5] }) }

        local emitted = harness.draw(1, player, 25, style)

        assert_equal(10, #emitted, style .. ": triangles drawn")

        -- The zone comes first, then the patches in their order.
        for family = 1, 5 do
            local expected = harness.clipped(rects[family], player, 25, style == "circle", FAMILY_COLORS[family])

            assert_equal(2, #expected, style .. ": a test rectangle was clipped")
            assert_same_triangles(expected, emitted, family == POX_GAS and 1 or family * 2 + 1,
                style .. " family " .. family)
        end

        for k = 1, #emitted do
            assert_equal(LAYER, emitted[k][7], style .. ": triangle " .. k .. " left the layer it was handed")
        end

        assert_equal(10, harness.values.draw_hazard_triangles, style .. ": the profiler's triangle count")
    end
end)

test("another floor is drawn faint, and nothing beyond the floor ranges", function()
    local harness = new_renderer({ settings = { navmesh_range_above = 9, navmesh_range_below = 4 } })
    local player = { x = 0, y = 0, z = 100 }

    local function drawn_as(dz)
        harness.patches = { fake_patch(FIRE, { { 2, 2, 4, 3, 100 + dz } }) }

        local emitted = harness.draw(1, player, 25)

        if #emitted == 0 then
            return "hidden"
        end

        assert_equal(2, #emitted, "triangles for one rectangle")

        if count_color(emitted, FAMILY_COLORS[FIRE]) == 2 then
            return "full"
        end

        assert_equal(2, count_color(emitted, faint(FAMILY_COLORS[FIRE])), "the faint look's colour at " .. dz)

        return "faint"
    end

    -- The current floor band reaches 2.5 m up and down, as the floor plan's does.
    assert_equal("full", drawn_as(0), "at the player's height")
    assert_equal("full", drawn_as(2.5), "2.5 m up")
    assert_equal("full", drawn_as(-2.5), "2.5 m down")
    assert_equal("faint", drawn_as(2.51), "just above the band")
    assert_equal("faint", drawn_as(-2.51), "just below the band")
    assert_equal("faint", drawn_as(9), "at the range above")
    assert_equal("hidden", drawn_as(9.01), "beyond the range above")
    assert_equal("faint", drawn_as(-4), "at the range below")
    assert_equal("hidden", drawn_as(-4.01), "beyond the range below")

    -- The faint look keeps two fifths of the colour's opacity.
    assert_equal(44, faint(FAMILY_COLORS[FIRE])[1], "the faint fire alpha")

    -- Unset ranges are 7 m, and they are clamped like the sliders.
    harness.settings.navmesh_range_above = nil
    harness.settings.navmesh_range_below = nil
    assert_equal("faint", drawn_as(7), "7 m up with the default range")
    assert_equal("hidden", drawn_as(7.01), "beyond the default range above")
    assert_equal("hidden", drawn_as(-7.01), "beyond the default range below")
    harness.settings.navmesh_range_above = 500
    harness.settings.navmesh_range_below = 0
    assert_equal("faint", drawn_as(30), "at the largest range above")
    assert_equal("hidden", drawn_as(30.01), "beyond the largest range above")
    assert_equal("hidden", drawn_as(-2.9), "beyond the current floor with the smallest range below")
    assert_equal("full", drawn_as(-0.5), "half a metre down with the smallest range below")
    assert_equal("hidden", drawn_as(-1.01), "beyond the smallest range below")

    -- The centered overview shows 30 m up and down whatever the sliders say.
    harness.settings.navmesh_range_above = 3
    harness.settings.navmesh_range_below = 3
    harness.overview = true
    assert_equal("faint", drawn_as(29), "29 m up in the overview")
    assert_equal("faint", drawn_as(-30), "30 m down in the overview")
    assert_equal("hidden", drawn_as(30.01), "beyond the overview's range")

    -- A patch that spans floors is judged rectangle by rectangle.
    harness.overview = false
    harness.settings.navmesh_range_above = 7
    harness.settings.navmesh_range_below = 7
    harness.patches = { fake_patch(GAS, {
        { 1, 1, 2, 2, 100 }, { 1, 2, 2, 3, 96 }, { 1, 3, 2, 4, 92 }, { 1, 4, 2, 5, 104 },
    }) }

    local emitted = harness.draw(2, player, 25)

    assert_equal(6, #emitted, "triangles of a patch on three floors and one out of range")
    assert_equal(2, count_color(emitted, FAMILY_COLORS[GAS]), "full triangles")
    assert_equal(4, count_color(emitted, faint(FAMILY_COLORS[GAS])), "faint triangles")
end)

test("a faint patch is faint on every floor", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    harness.patches = { fake_patch(GAS, { { 1, 1, 4, 3.6, 0 }, { 1, 3.6, 4, 6.2, 5 }, { 1, 6.2, 4, 8.8, 20 } }, true) }

    local emitted = harness.draw(1, player, 25)

    assert_equal(4, #emitted, "triangles of a buildup on the player's floor, a floor above and out of range")
    assert_equal(4, count_color(emitted, faint(FAMILY_COLORS[GAS])), "a buildup was not drawn faint")
    assert_equal(40, emitted[1][8][1], "the faint gas alpha")
end)

test("the Pox Gas zones lie under the patches, a warning zone faint on every floor", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local pox = FAMILY_COLORS[POX_GAS]

    -- The zones as the module hands them over: the warning zone, marked faint, then the active
    -- one. Each has a rectangle on the player's floor, one a floor down and one out of range.
    harness.zones = {
        fake_patch(POX_GAS, { { 1, 1, 3, 2, 0 }, { 1, 2, 3, 3, -5 }, { 1, 3, 3, 4, -20 } }, true),
        fake_patch(POX_GAS, { { 4, 1, 6, 2, 0 }, { 4, 2, 6, 3, -5 }, { 4, 3, 6, 4, 20 } }),
    }
    harness.patches = {
        fake_patch(FIRE, { { 1, 1, 3, 2, 0 }, { 4, 2, 6, 3, -5 } }),
        fake_patch(GAS, { { 4, 1, 6, 2, 0 } }, true),
    }

    local emitted = harness.draw(1, player, 25, "square")
    local order = {
        faint(pox), faint(pox), faint(pox), pox,
        faint(FAMILY_COLORS[FIRE]), faint(FAMILY_COLORS[GAS]), FAMILY_COLORS[FIRE],
    }

    assert_equal(#order * 2, #emitted, "triangles drawn")

    for k = 1, #order do
        assert_true(same_color(emitted[k * 2 - 1][8], order[k]) and same_color(emitted[k * 2][8], order[k]),
            "rectangle " .. k .. " was not drawn in its place")
    end

    assert_equal(36, faint(pox)[1], "the faint Pox Gas alpha")

    -- The zone colour follows its setting, and a zone list alone is drawn the same way.
    local custom = new_renderer({ colors = { radar_navmesh_pox_gas = { 200, 9, 8, 7 } } })

    custom.zones = harness.zones
    emitted = custom.draw(1, player, 25, "circle")
    assert_equal(8, #emitted, "triangles of the zones alone")
    assert_equal(6, count_color(emitted, { 80, 9, 8, 7 }), "the faint look of the zone colour setting")
    assert_equal(2, count_color(emitted, { 200, 9, 8, 7 }), "the zone colour setting")
end)

test("faint rectangles are drawn first and full ones over them, in patch order", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    -- Three patches that overlap; each has a rectangle on the player's floor and one a floor down.
    harness.patches = {
        fake_patch(FIRE, { { 1, 1, 3, 2, 0 }, { 1, 2, 3, 3, -5 } }),
        fake_patch(GAS, { { 2, 1, 4, 2, -5 }, { 2, 2, 4, 3, 0 } }, false),
        fake_patch(GAS, { { 0, 0, 5, 1, 0 } }, true),
        fake_patch(SLIME, { { 1, 1, 3, 2, 0 }, { 1, 2, 3, 3, -5 } }),
    }

    local emitted = harness.draw(1, player, 25, "square")
    local order = {
        faint(FAMILY_COLORS[FIRE]), faint(FAMILY_COLORS[GAS]), faint(FAMILY_COLORS[GAS]), faint(FAMILY_COLORS[SLIME]),
        FAMILY_COLORS[FIRE], FAMILY_COLORS[GAS], FAMILY_COLORS[SLIME],
    }

    assert_equal(#order * 2, #emitted, "triangles drawn")

    for k = 1, #order do
        assert_true(same_color(emitted[k * 2 - 1][8], order[k]) and same_color(emitted[k * 2][8], order[k]),
            "rectangle " .. k .. " was not drawn in its place")
    end

    -- The order is the same in every frame.
    for frame = 1, 3 do
        local again = harness.draw(1 + frame * 0.016, player, 25, "square")

        for k = 1, #emitted do
            for field = 1, 7 do
                assert_equal(emitted[k][field], again[k][field], "frame " .. frame .. " moved triangle " .. k)
            end
        end
    end
end)

test("the colours follow their settings and are made in each frame", function()
    local player = { x = 0, y = 0, z = 0 }
    local custom = { 200, 1, 2, 3 }
    local harness = new_renderer({ colors = { radar_hazard_gas = custom } })

    harness.patches = {
        fake_patch(FIRE, { { 1, 1, 2, 2, 0 } }),
        fake_patch(GAS, { { 3, 1, 4, 2, 0 }, { 3, 2, 4, 3, 5 } }),
        fake_patch(FIRE, { { 5, 1, 6, 2, 0 } }),
    }

    local emitted = harness.draw(1, player, 25)

    assert_equal(2, count_color(emitted, custom), "the gas colour setting")
    assert_equal(2, count_color(emitted, { 80, 1, 2, 3 }), "the faint look of the gas colour setting")
    assert_equal(4, count_color(emitted, FAMILY_COLORS[FIRE]), "the fire default")
    assert_equal(3, harness.color_calls, "a colour was asked for more than once per look in a draw")

    -- Every frame draws with colours of its own; the fake GUI refuses one from another frame.
    for frame = 1, 5 do
        assert_equal(8, #harness.draw(1 + frame * 0.016, player, 25), "a later frame")
    end

    -- A family that is not drawn is not asked for its colour.
    harness.patches = { fake_patch(SLIME, { { 1, 1, 2, 2, 0 } }) }
    harness.color_calls = 0
    harness.draw(2, player, 25)
    assert_equal(1, harness.color_calls, "colours asked for with one slime rectangle")

    -- A Dreg Tox Flamer's fire has a colour of its own, apart from the fire colour.
    local tox = new_renderer({ colors = { radar_hazard_tox_fire = { 150, 4, 5, 6 } } })

    tox.patches = {
        fake_patch(FIRE, { { 1, 1, 2, 2, 0 } }),
        fake_patch(TOX_FIRE, { { 3, 1, 4, 2, 0 }, { 3, 2, 4, 3, 5 } }),
    }
    emitted = tox.draw(1, player, 25)
    assert_equal(2, count_color(emitted, FAMILY_COLORS[FIRE]), "the fire default beside Tox Flamer fire")
    assert_equal(2, count_color(emitted, { 150, 4, 5, 6 }), "the Tox Flamer fire colour setting")
    assert_equal(2, count_color(emitted, { 60, 4, 5, 6 }), "the faint look of the Tox Flamer fire colour setting")

    -- Every family asks for the colour of its own setting.
    local asked = {}
    local every = new_renderer()

    function every.mod:get_radar_color(prefix, fallback)
        asked[#asked + 1] = prefix

        return fallback
    end

    every.zones = { fake_patch(POX_GAS, { { 1, 1, 2, 2, 0 } }) }
    every.patches = {}

    for family = FIRE, TOX_FIRE do
        every.patches[family] = fake_patch(family, { { family * 2, 3, family * 2 + 1, 4, 0 } })
    end

    every.draw(1, player, 25)
    assert_equal(table.concat({ FAMILY_PREFIXES[POX_GAS], FAMILY_PREFIXES[FIRE], FAMILY_PREFIXES[GAS],
        FAMILY_PREFIXES[SLIME], FAMILY_PREFIXES[TOX_FIRE] }, " "), table.concat(asked, " "),
        "the colour settings asked for")

    -- A colour without opacity draws nothing, and a look whose opacity rounds to nothing hides alone.
    local clear = new_renderer({ colors = { radar_hazard_fire = { 0, 255, 120, 30 }, radar_hazard_gas = { 1, 0, 255, 0 } } })

    clear.patches = {
        fake_patch(FIRE, { { 1, 1, 2, 2, 0 }, { 1, 2, 2, 3, 5 } }),
        fake_patch(GAS, { { 3, 1, 4, 2, 0 }, { 3, 2, 4, 3, 5 }, { 3, 3, 4, 4, 5 } }),
    }
    emitted = clear.draw(1, player, 25)
    assert_equal(2, #emitted, "triangles with a clear fire colour and a nearly clear gas colour")
    assert_equal(2, count_color(emitted, { 1, 0, 255, 0 }), "the full gas look")
end)

test("rectangles are clipped to the radar, and those out of reach are left out", function()
    local player = { x = 0, y = 0, z = 0 }

    for _, style in ipairs({ "circle", "square" }) do
        local harness = new_renderer()
        local is_circle = style == "circle"
        local crossing = { 20, -3, 38, -0.4, 0 }
        local corner = { 20, 20, 23, 22.6, 0 }
        local far = { 40, 40, 43, 42.6, 0 }
        local huge = { -60, -50, 60, 50, 0 }

        harness.patches = { fake_patch(GAS, { crossing, corner, far }) }

        local emitted = harness.draw(1, player, 25, style)
        local expected = harness.clipped(crossing, player, 25, is_circle, FAMILY_COLORS[GAS])
        local corner_expected = harness.clipped(corner, player, 25, is_circle, FAMILY_COLORS[GAS])

        assert_true(#expected > 2, style .. ": the crossing rectangle was not clipped")
        assert_equal(is_circle and 0 or 2, #corner_expected, style .. ": the corner rectangle")

        for k = 1, #corner_expected do
            expected[#expected + 1] = corner_expected[k]
        end

        assert_equal(#expected, #emitted, style .. ": triangles drawn")
        assert_same_triangles(expected, emitted, 1, style)

        -- Nothing leaves the radar shape, also for a rectangle that holds the whole radar.
        harness.patches = { fake_patch(SLIME, { crossing, huge }) }
        emitted = harness.draw(2, player, 25, style)
        assert_true(#emitted > 4, style .. ": a rectangle around the radar was not drawn")

        for k = 1, #emitted do
            for v = 1, 5, 2 do
                local x = emitted[k][v] / UI_SCALE - CENTER_X
                local y = emitted[k][v + 1] / UI_SCALE - CENTER_Y

                if is_circle then
                    assert_true(x * x + y * y <= PROJECTION_RADIUS * PROJECTION_RADIUS + 1e-6,
                        style .. ": a patch leaves the circle")
                else
                    assert_true(math.abs(x) <= PROJECTION_RADIUS + 1e-6 and math.abs(y) <= PROJECTION_RADIUS + 1e-6,
                        style .. ": a patch leaves the square")
                end
            end
        end

        -- A patch wholly out of reach hands nothing to the clipper and asks for no colour.
        harness.patches = { fake_patch(FIRE, { far, { 41, -60, 44, -57.4, 0 } }) }
        harness.color_calls = 0
        assert_equal(0, #harness.draw(3, player, 25, style), style .. ": a far patch was drawn")
        assert_equal(0, harness.color_calls, style .. ": a far patch asked for its colour")
    end

    -- A larger range brings the far rectangle in.
    local harness = new_renderer()

    harness.patches = { fake_patch(FIRE, { { 40, 40, 43, 42.6, 0 } }) }
    assert_equal(0, #harness.draw(1, player, 25), "the far rectangle at 25 m")
    assert_equal(2, #harness.draw(2, player, 75), "the far rectangle at 75 m")

    -- No range, no radius, no position, no GUI: nothing is drawn and nothing fails.
    assert_equal(0, #harness.draw(3, player, 0), "a draw without a range")
    assert_equal(0, #harness.draw(4, nil, 25), "a draw without a player position")
    assert_equal(0, #harness.draw(5, { x = 0 / 0, y = 0, z = 0 }, 25), "a draw from a position that is not a number")
    harness.frame = harness.frame + 1
    harness.renderer.draw({ scale = 1 }, 6, player, harness.rotation, 0, 0, 100, 25, 2, "circle")
    harness.renderer.draw(nil, 7, player, harness.rotation, 0, 0, 100, 25, 2, "circle")
    assert_equal(0, #harness.lines, "a skipped draw wrote a line")
end)

test("the layer is aligned to the view like the markers, and north-up without one", function()
    local player = { x = 10, y = 20, z = 0 }
    local rect = { 16, 20, 18, 21.3, 0 }

    --- The middle of everything drawn, in unscaled UI pixels from the radar's centre.
    local function middle(emitted)
        local sum_x, sum_y, points = 0, 0, 0

        for k = 1, #emitted do
            for v = 1, 5, 2 do
                sum_x = sum_x + emitted[k][v] / UI_SCALE - CENTER_X
                sum_y = sum_y + emitted[k][v + 1] / UI_SCALE - CENTER_Y
                points = points + 1
            end
        end

        return sum_x / points, sum_y / points
    end

    local scale = PROJECTION_RADIUS / 25

    -- North-up: east of the player is right of the centre, north is up.
    local north_up = new_renderer()

    north_up.patches = { fake_patch(FIRE, { rect }) }

    local x, y = middle(north_up.draw(1, player, 25))

    assert_near(7 * scale, x, 0.5, "north-up x of a rectangle to the east")
    assert_near(-0.65 * scale, y, 0.5, "north-up y of a rectangle slightly to the north")

    -- Looking east, that rectangle lies ahead, which is up on the radar.
    local east = new_renderer({ forward = { x = 1, y = 0 } })

    east.patches = { fake_patch(FIRE, { rect }) }
    x, y = middle(east.draw(1, player, 25))
    assert_near(-0.65 * scale, x, 0.5, "x of a rectangle ahead while looking east")
    assert_near(-7 * scale, y, 0.5, "y of a rectangle ahead while looking east")

    -- Any direction: the corners land where the marker projection puts those points.
    local turned = new_renderer({ forward = { x = 0.6, y = -0.8 } })

    turned.patches = { fake_patch(GAS, { rect }) }
    assert_same_triangles(turned.clipped(rect, player, 25, true, FAMILY_COLORS[GAS]), turned.draw(1, player, 25), 1,
        "a turned view")
end)

test("a failing draw pauses the layer and tries again", function()
    local harness = new_renderer({ settings = { debug_mode = true } })
    local player = { x = 0, y = 0, z = 0 }

    harness.patches = { fake_patch(FIRE, { { 1, 1, 2, 2, 0 } }) }
    assert_equal(2, #harness.draw(10, player, 25), "the draw before the failure")

    local function failure_lines()
        local found = {}

        for _, line in ipairs(harness.lines) do
            if line:find("draw failed", 1, true) then
                found[#found + 1] = line
            end
        end

        return found
    end

    harness.fail_triangle = true
    harness.draw(10.5, player, 25)
    assert_equal(1, #failure_lines(), "the failure line")
    assert_true(failure_lines()[1]:find("[Radar] hazard layer draw failed (layer paused 5s): ", 1, true) == 1
        and failure_lines()[1]:find("the triangle was refused", 1, true) ~= nil, "the failure line's text")

    harness.fail_triangle = false
    assert_equal(0, #harness.draw(12, player, 25), "a draw during the pause")
    assert_equal(2, #harness.draw(15.5, player, 25), "the draw after the pause")

    harness.fail_triangle = true
    harness.draw(16, player, 25)
    assert_equal(1, #failure_lines(), "the same failure was logged twice")

    -- A time that starts over is a new session; the pause ends with the old one.
    harness.fail_triangle = false
    assert_equal(2, #harness.draw(1, player, 25), "the first draw of a new session")

    local quiet = new_renderer()

    quiet.patches = harness.patches
    quiet.fail_triangle = true
    quiet.draw(1, player, 25)
    assert_equal(0, #quiet.lines, "a failure was logged without debug mode")
end)

test("a draw creates nothing of its own", function()
    local harness = new_renderer({ plain = true, forward = { x = 0.6, y = 0.8 } })
    local player = { x = 0, y = 0, z = 0 }
    local ui_renderer = { gui = {}, scale = UI_SCALE, render_settings = { start_layer = 100 } }
    local draw = harness.renderer.draw
    local rotation = harness.rotation

    -- Every path of a draw: full and faint rectangles, a buildup, rectangles the radar's edge
    -- cuts, one that holds the whole radar, one out of reach and one beyond the floor range.
    harness.patches = {
        fake_patch(FIRE, { { 1, 1, 6, 2, 0 }, { 1, 2, 6, 3, 5 }, { 20, -3, 38, -0.4, 0 }, { 60, 60, 61, 61, 0 } }),
        fake_patch(GAS, { { -9, -9, -3, -6.4, 0 }, { -9, -6.4, -3, -3.8, 1 }, { 17, 17, 23, 22.6, 0 } }, true),
        fake_patch(SLIME, { { -60, -50, 60, 50, -4 }, { 3, 3, 4, 4, 40 } }),
        fake_patch(GAS, { { 200, 200, 203, 202.6, 0 } }),
        fake_patch(TOX_FIRE, { { -4, 2, -2, 3, 0 } }),
    }
    harness.zones = {
        fake_patch(POX_GAS, { { -12, 4, -6, 9, 0 }, { 19, 4, 30, 9, 3 } }, true),
        fake_patch(POX_GAS, { { 6, -12, 14, -5, 0 }, { 6, -5, 14, -1, -6 }, { 6, -1, 14, 2, 90 } }),
    }

    for _, style in ipairs({ "circle", "square" }) do
        draw(ui_renderer, 1, player, rotation, CENTER_X, CENTER_Y, PROJECTION_RADIUS, 25, 2, style)

        local per_draw = harness.plain_triangles
        local t = 1

        harness.plain_triangles = 0

        local created = created_kilobytes(2000, function()
            t = t + 0.016
            draw(ui_renderer, t, player, rotation, CENTER_X, CENTER_Y, PROJECTION_RADIUS, 25, 2, style)
        end)

        assert_true(per_draw > 12, style .. ": the draw took no clipped path")
        assert_equal(per_draw * 4000, harness.plain_triangles, style .. ": triangles of two times 2000 draws")
        assert_equal(0, created, style .. ": kilobytes 2000 draws created")
        harness.plain_triangles = 0
    end
end)

test("debug mode counts a draw at most every five seconds", function()
    local harness = new_renderer({ settings = { debug_mode = true } })
    local player = { x = 0, y = 0, z = 0 }

    -- The fire patch has a rectangle on the player's floor, one a floor up, one beyond the floor
    -- range and one on the player's floor beyond the radar, which is not handed to the clipper.
    harness.patches = {
        fake_patch(FIRE, { { 1, 1, 2, 2, 0 }, { 1, 2, 2, 3, 5 }, { 1, 3, 2, 4, 50 }, { 60, 60, 61, 61, 0 } }),
        fake_patch(GAS, { { 3, 1, 4, 2, 0 } }, true),
    }
    harness.draw(100, player, 25)
    assert_equal("[Radar] hazard layer | patches=2 pox_gas=0 electric=0 full=1 faint=2 triangles=6 floors=+7.0/-7.0 zones=0 shrine_areas=0",
        harness.lines[1], "the count line")

    harness.draw(102, player, 25)
    harness.draw(104.9, player, 25)
    assert_equal(1, #harness.lines, "a count line within five seconds")
    harness.draw(105, player, 25)
    assert_equal(2, #harness.lines, "the count line after five seconds")

    -- Rectangles of the Pox Gas zones are counted on their own, and in the looks they took.
    harness.zones = {
        fake_patch(POX_GAS, { { 5, 1, 6, 2, 0 } }, true),
        fake_patch(POX_GAS, { { 7, 1, 8, 2, 0 }, { 7, 2, 8, 3, 5 }, { 7, 3, 8, 4, 50 } }),
    }
    harness.draw(110, player, 25)
    assert_equal("[Radar] hazard layer | patches=2 pox_gas=3 electric=0 full=2 faint=4 triangles=12 floors=+7.0/-7.0 zones=0 shrine_areas=0",
        harness.lines[3], "the count line with Pox Gas zones")
    harness.patches = nil
    harness.draw(115, player, 25)
    assert_equal("[Radar] hazard layer | patches=0 pox_gas=3 electric=0 full=1 faint=2 triangles=6 floors=+7.0/-7.0 zones=0 shrine_areas=0",
        harness.lines[4], "the count line with zones alone")

    local quiet = new_renderer()

    quiet.patches = harness.patches
    quiet.draw(100, player, 25)
    assert_equal(0, #quiet.lines, "a count line without debug mode")
end)

-- ------------------------------------------------------------------------------------------
-- Module and renderer together
-- ------------------------------------------------------------------------------------------

test("the module's patches reach the radar as the area of their filled cells", function()
    local player = { x = 0, y = 0, z = 0 }
    local scale = PROJECTION_RADIUS / 25

    for _, case in ipairs({
        { template = BOMBER_FIRE, family = FIRE, look = FAMILY_COLORS[FIRE] },
        { template = TOX_FLAMER_FIRE, family = TOX_FIRE, look = FAMILY_COLORS[TOX_FIRE] },
        { template = BOMBER_GAS, family = GAS, look = FAMILY_COLORS[GAS] },
        { template = BEAST_SLIME, family = SLIME, look = FAMILY_COLORS[SLIME] },
        { template = TWINS_BUILDUP, family = GAS, look = faint(FAMILY_COLORS[GAS]), cells = 6 },
        { template = "fire_grenade" },
    }) do
        local harness = new_harness()
        local renderer = new_renderer({ patches = false, zones = false })
        local patch = harness.add_patch(case.template, { position = { x = 2.5, y = -1.5, z = 0.4 } })

        function renderer.mod:get_hazard_patches()
            return harness.mod:get_hazard_patches()
        end

        -- A rim around a filled blob, as a poured patch has; nothing of the rim is drawn.
        if case.cells then
            patch.block(-1, -1, 3, 2, true)
        else
            add_blob(harness, case.template, { unit = patch.unit })
            patch = nil
        end

        harness.scan(1)

        local emitted = renderer.draw(1, player, 25)

        if case.family == nil then
            assert_equal(false, renderer.renderer.is_active(), "a player's fire grenade made the layer active")
            assert_equal(0, #emitted, "a player's fire grenade was drawn")
        else
            local record = harness.patches()[1]
            local cell = record.cell_size
            local filled = case.cells or 6 * 4 + 3 + 2 * 2 + 1
            local area = 0

            for k = 1, #emitted do
                local triangle = emitted[k]
                local x1, y1 = triangle[1] / UI_SCALE, triangle[2] / UI_SCALE
                local x2, y2 = triangle[3] / UI_SCALE, triangle[4] / UI_SCALE
                local x3, y3 = triangle[5] / UI_SCALE, triangle[6] / UI_SCALE

                area = area + math.abs((x2 - x1) * (y3 - y1) - (x3 - x1) * (y2 - y1)) * 0.5
                assert_true(same_color(triangle[8], case.look), case.template .. ": triangle " .. k .. " colour")
            end

            assert_equal(record.rect_count * 2, #emitted, case.template .. ": triangles for its rectangles")
            assert_near(filled * cell * cell * ROW_PER_CELL, area / (scale * scale), 1e-6,
                case.template .. ": the drawn area in square metres")
            assert_equal(case.family, record.family, case.template .. ": family")
        end
    end
end)

-- ------------------------------------------------------------------------------------------
-- The HUD element's frame draw
-- ------------------------------------------------------------------------------------------

local RADAR_LAYER = 200

local function clone(value)
    if type(value) ~= "table" then
        return value
    end

    local copy = {}

    for key, field in pairs(value) do
        copy[key] = clone(field)
    end

    return copy
end

local function named_upvalue(fn, expected_name)
    for index = 1, 255 do
        local name, value = debug.getupvalue(fn, index)

        if name == nil then
            error("missing upvalue `" .. expected_name .. "`", 2)
        elseif name == expected_name then
            return value
        end
    end
end

--- Loads the real enemy definitions and the real HUD element against a fake UI stack, and puts
-- recording stand-ins in place of the frame renderer, the two map geometry layers and the hazard
-- patch layer. The legends and the Pox Gas indicator are the real ones; the indicator is asked
-- through a stand-in that notes what it was handed. `state` says which layers are active, where
-- the radar is (`origin_x`, `origin_y`), whether overview mode is on (`overview`), what the zoom
-- indicator shows (`zoom_text`, `zoom_alpha`) and where the Radar player stands in the Pox Gas
-- (`gas_state`); texts and textures drawn through the UI renderer are added to its `texts` and
-- `textures` lists when it has them. `draw` runs one radar frame without targets and returns
-- what was drawn, in order, with the UI renderer and the HUD element.
local function load_hud(settings, state)
    local mod = {}
    local env
    local drawn = nil

    local function noop()
    end

    local function record(name)
        return function()
            drawn[#drawn + 1] = name
        end
    end

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:set(setting_id, value)
        settings[setting_id] = value
    end

    function mod:localize(key)
        return tostring(key)
    end

    function mod:info() end
    function mod:error() end
    function mod:notify() end
    function mod:hook() end
    function mod:hook_safe() end

    function mod:get_ui_space_size()
        return 1920, 1080
    end

    function mod:get_radar_size()
        return 300
    end

    function mod:get_radar_range()
        return 25
    end

    function mod:get_radar_origin()
        return state.origin_x or 0, state.origin_y or 0, RADAR_LAYER, 150
    end

    function mod:is_overview_mode_active()
        return state.overview == true
    end

    function mod:get_overview_zoom_range()
        return 80
    end

    function mod:get_normal_radar_zoom_indicator()
        return state.zoom_text, state.zoom_alpha
    end

    function mod:get_pox_gas_indicator()
        return state.gas_state, 0, 8.5
    end

    function mod:get_hazard_time()
        return state.hazard_time
    end

    function mod:get_max_radar_markers()
        return 200
    end

    function mod:radar_projection_forward()
        return nil, nil
    end

    function mod:project_target_to_radar()
        return 0, 0
    end

    function mod:project_heading_to_radar(_, _, heading_x, heading_y)
        return heading_x, heading_y
    end

    function mod:io_dofile(path)
        local chunk = assert(loadfile(path .. ".lua"))

        setfenv(chunk, env)

        return chunk()
    end

    local UIWidget = {}

    function UIWidget.create_definition(passes, scenegraph_id)
        local definition = { passes = passes, content = {}, style = {}, scenegraph_id = scenegraph_id }

        for i = 1, #passes do
            local pass = passes[i]

            if pass.value_id then
                definition.content[pass.value_id] = pass.value
            end

            if pass.style_id then
                definition.style[pass.style_id] = pass.style
            end
        end

        return definition
    end

    function UIWidget.init(name, definition)
        return {
            name = name,
            passes = definition.passes,
            content = clone(definition.content),
            style = clone(definition.style),
            scenegraph_id = definition.scenegraph_id,
            offset = { 0, 0, 0 },
        }
    end

    UIWidget.draw = noop

    local modules = {
        ["scripts/managers/ui/ui_font_settings"] = { body_small = {}, hud_body = {} },
        ["scripts/managers/ui/ui_fonts"] = {
            get_font_options_by_style = function(_, font_options)
                return font_options
            end,
        },
        ["scripts/managers/ui/ui_renderer"] = {
            script_draw_bitmap = noop,
            draw_text = function(_, text, _, _, position, size)
                if state.texts then
                    state.texts[#state.texts + 1] =
                        { text = text, position[1], position[2], position[1] + size[1], position[2] + size[2] }
                end
            end,
            draw_texture = function(_, material, position, size)
                if state.textures then
                    state.textures[#state.textures + 1] = {
                        material = material,
                        layer = position[3],
                        position[1],
                        position[2],
                        position[1] + size[1],
                        position[2] + size[2],
                    }
                end
            end,
        },
        ["scripts/managers/ui/ui_scenegraph"] = {
            world_position = function(scenegraph, id)
                return scenegraph[id].world_position
            end,
        },
        ["scripts/managers/ui/ui_widget"] = UIWidget,
        ["scripts/settings/ui/ui_hud_settings"] = {},
        ["scripts/settings/ui/ui_settings"] = {},
    }

    env = setmetatable({
        mod = mod,
        Pickups = { by_name = {} },
        get_mod = function()
            return mod
        end,
        class = function(name)
            return { __class_name = name }
        end,
        require = function(name)
            return assert(modules[name], "unexpected require of " .. name)
        end,
        math = setmetatable({
            clamp = function(value, low, high)
                return math.max(low, math.min(high, value))
            end,
        }, { __index = math }),
        table = setmetatable({
            clone = clone,
            merge_recursive = function(destination, source)
                for key, value in pairs(source) do
                    destination[key] = value
                end

                return destination
            end,
        }, { __index = table }),
        Color = setmetatable({}, {
            __call = function(_, a, r, g, b)
                return { a, r, g, b }
            end,
        }),
        Gui = {
            scale_vector3 = function(vector, scale)
                return { vector[1] * scale, vector[2] * scale, vector[3] }
            end,
        },
        Quaternion = {},
        Vector2 = setmetatable({}, {
            __call = function(_, x, y)
                return { x, y, 0 }
            end,
        }),
        Vector3 = setmetatable({}, {
            __call = function(_, x, y, z)
                return { x, y, z }
            end,
        }),
    }, { __index = _G })

    local definitions = setmetatable({ mod = mod, Pickups = { by_name = {} } }, { __index = env })

    assert(loadfile(DEFINITIONS_PATH))()(definitions)

    local chunk = assert(loadfile(HUD_PATH))

    setfenv(chunk, env)

    local draw_internal = named_upvalue(chunk().draw, "_draw_internal")
    local renderer = named_upvalue(draw_internal, "RadarHudRenderer")
    local real_patch_layer = named_upvalue(draw_internal, "RadarHazardPatches")

    local function replace(name, value)
        for index = 1, 255 do
            local upvalue_name = debug.getupvalue(draw_internal, index)

            if upvalue_name == nil then
                error("missing upvalue `" .. name .. "`", 2)
            elseif upvalue_name == name then
                debug.setupvalue(draw_internal, index, value)

                return
            end
        end
    end

    replace("RadarHudRenderer", setmetatable({
        draw_radar_frame = record("frame"),
        draw_radar_frame_background = record("background"),
        draw_radar_frame_foreground = record("foreground"),
        draw_box = noop,
        begin_facing_outline = noop,
        add_facing_outline_box = noop,
        add_facing_outline_frame = noop,
        draw_marker_brackets = noop,
        draw_marker_facing_chevron = noop,
    }, { __index = renderer }))
    replace("RadarStrikemapGeometry", {
        is_active = function()
            return state.strikemap == true
        end,
        draw = record("strikemap"),
    })
    replace("RadarNavmesh", {
        is_active = function(suppressed)
            return state.navmesh == true and not suppressed
        end,
        draw = record("navmesh"),
    })
    replace("RadarHazardPatches", {
        is_active = function()
            return state.hazards == true
        end,
        draw = function(...)
            drawn[#drawn + 1] = "hazards"
            state.hazard_arguments = { n = select("#", ...), ... }
        end,
        draw_pox_gas_indicator = function(...)
            state.indicator_draws = (state.indicator_draws or 0) + 1
            state.indicator_arguments = { n = select("#", ...), ... }

            return real_patch_layer.draw_pox_gas_indicator(...)
        end,
        flash_marker_visual = real_patch_layer.flash_marker_visual,
    })
    replace("_draw_marker_value_text", noop)
    replace("_draw_screen_highlights", noop)

    local element = {}
    local ui_renderer = {
        scale = 1,
        render_settings = {},
        ui_scenegraph = { screen = { world_position = { 0, 0, 0 } } },
    }

    local function draw(snapshot, t)
        drawn = {}
        draw_internal(element, ui_renderer, snapshot, t, nil)

        return drawn, ui_renderer, element
    end

    return { draw = draw, patch_layer = real_patch_layer, mod = mod }
end

test("the HUD hands the radar's place and its legends to the Pox Gas indicator in every frame", function()
    local state = {}
    local hud = load_hud({ radar_style = "square" }, state)

    -- The real layer hands on the indicator's own draw.
    assert_equal("function", type(hud.patch_layer.draw_pox_gas_indicator), "the patch layer hands on no indicator")

    local _, ui_renderer = hud.draw({ player_position = { x = 0, y = 0, z = 0 }, targets = {} }, 12.5)
    local arguments = state.indicator_arguments

    assert_equal(1, state.indicator_draws, "indicator draws in one frame")
    assert_equal(9, arguments.n, "arguments handed to the indicator")
    assert_true(arguments[1] == ui_renderer, "the UI renderer")
    assert_equal(12.5, arguments[2], "the draw time")
    assert_equal(0, arguments[3], "the radar's left edge")
    assert_equal(0, arguments[4], "the radar's top edge")
    assert_equal(300, arguments[5], "the radar size")
    assert_equal(RADAR_LAYER + 30, arguments[6], "the indicator is not on the legends' layer")
    assert_equal("square", arguments[7], "the radar style")
    assert_equal("table", type(arguments[8]), "the legend boxes")
    assert_equal(0, arguments[9], "legend boxes without a legend")

    -- It is asked in every frame, with or without a snapshot or a hazard patch; whether there is
    -- anything to show is the indicator's own question.
    state.hazards = true
    hud.draw(nil, 13)
    assert_equal(2, state.indicator_draws, "the indicator was not asked without a snapshot")
    assert_equal(13, state.indicator_arguments[2], "the draw time of the second frame")
end)

--- Returns how far two boxes (left, top, right, bottom) are apart; negative while they overlap.
local function box_gap(a, b)
    return math.max(a[1] - b[3], b[1] - a[3], a[2] - b[4], b[2] - a[4])
end

--- Returns how far the diamond that fills a square box is from another box; negative while they overlap.
local function diamond_gap(square, box)
    local half = (square[3] - square[1]) * 0.5
    local dx = math.max(box[1] - square[1] - half, 0, square[1] + half - box[3])
    local dy = math.max(box[2] - square[2] - half, 0, square[2] + half - box[4])
    local reach = dx + dy - half

    return dx > 0 and dy > 0 and reach / math.sqrt(2) or reach
end

test("the HUD's own legends push the Pox Gas indicator outward, and it returns when they leave", function()
    local ICON_STYLES = {
        "overview_scale_x_left_icon",
        "overview_scale_x_right_icon",
        "overview_scale_y_top_icon",
        "overview_scale_y_bottom_icon",
    }
    local RADAR = { 800, 300, 1100, 600 }
    local PLATE = "content/ui/materials/hud/interactions/frames/point_of_interest_back"

    --- Runs one frame and returns the indicator's box, what the legends drew and the boxes the HUD noted.
    local function frame(hud, state, t)
        state.texts = {}
        state.textures = {}

        local _, _, element = hud.draw(nil, t)
        local arguments = state.indicator_arguments
        local widget = element._overview_scale_widget
        local parts = {}
        local noted = {}
        local indicator = nil

        for i = 1, #state.texts do
            parts[#parts + 1] = state.texts[i]
        end

        for i = 1, #ICON_STYLES do
            if widget.content[ICON_STYLES[i]] ~= nil then
                local style = widget.style[ICON_STYLES[i]]

                parts[#parts + 1] = { style.offset[1], style.offset[2], style.offset[1] + style.size[1],
                    style.offset[2] + style.size[2] }
            end
        end

        if widget.content.normal_zoom_icon ~= nil then
            local style = widget.style.normal_zoom_icon

            parts[#parts + 1] = { style.offset[1], style.offset[2], style.offset[1] + style.size[1],
                style.offset[2] + style.size[2] }
        end

        for b = 1, arguments[9] do
            noted[b] = { arguments[8][b * 4 - 3], arguments[8][b * 4 - 2], arguments[8][b * 4 - 1], arguments[8][b * 4] }
        end

        for i = 1, #state.textures do
            if state.textures[i].material == PLATE then
                indicator = state.textures[i]
            end
        end

        assert_equal(3, #state.textures, "textures the indicator drew")
        assert_equal(RADAR_LAYER + 30, indicator.layer, "the indicator's layer")

        return indicator, parts, noted
    end

    --- Asserts that every part a legend drew lies in a noted box and that the indicator is clear of all of them.
    local function assert_clear(indicator, parts, noted, label)
        for i = 1, #parts do
            local held = false

            for b = 1, #noted do
                held = held or (parts[i][1] >= noted[b][1] and parts[i][2] >= noted[b][2]
                    and parts[i][3] <= noted[b][3] and parts[i][4] <= noted[b][4])
            end

            assert_true(held, label .. ": part " .. i .. " of a legend lies outside the boxes the HUD noted")
            assert_true(box_gap(indicator, parts[i]) >= 3, label .. ": the indicator is " .. box_gap(indicator, parts[i])
                .. " px from part " .. i .. " of a legend")
        end

        -- The indicator's frame is a diamond, which is what the radar's corner is kept clear of.
        assert_true(diamond_gap(indicator, RADAR) >= 5, label .. ": the indicator is "
            .. diamond_gap(indicator, RADAR) .. " px from the radar")
    end

    for _, case in ipairs({
        { angle = 180, axis = 2, pushed = "overview", label = "below the radar" },
        { angle = 270, axis = 1, pushed = "overview", sign = -1, label = "left of the radar" },
        { angle = 135, axis = 2, label = "at the default place" },
    }) do
        local state = { origin_x = RADAR[1], origin_y = RADAR[2], gas_state = 1 }
        local hud = load_hud({ radar_style = "square", pox_gas_indicator_angle = case.angle }, state)
        local sign = case.sign or 1

        -- No legend: the place just outside the border.
        local free, parts, noted = frame(hud, state, 1)

        assert_equal(0, #noted, case.label .. ": boxes without a legend")
        assert_equal(0, #parts, case.label .. ": legend parts without a legend")
        assert_clear(free, parts, noted, case.label .. ", no legend")

        -- Overview mode draws its two legends, each a text between two arrows.
        state.overview = true

        local beside_legends

        beside_legends, parts, noted = frame(hud, state, 2)
        assert_equal(2, #noted, case.label .. ": boxes of the overview legends")
        assert_equal(6, #parts, case.label .. ": parts of the overview legends")
        assert_clear(beside_legends, parts, noted, case.label .. ", overview legends")

        if case.pushed == "overview" then
            assert_true((beside_legends[case.axis] - free[case.axis]) * sign > 10,
                case.label .. ": the legend did not push the indicator outward")
        else
            assert_equal(free[1] .. " " .. free[2], beside_legends[1] .. " " .. beside_legends[2],
                case.label .. ": a legend elsewhere moved the indicator")
        end

        -- The zoom indicator adds its box to theirs, an icon and a text below this radar.
        state.zoom_text = "50 m"
        state.zoom_alpha = 1

        local beside_all

        beside_all, parts, noted = frame(hud, state, 3)
        assert_equal(3, #noted, case.label .. ": boxes with the zoom indicator")
        assert_true(#parts >= 2, case.label .. ": parts of the zoom indicator")
        assert_clear(beside_all, parts, noted, case.label .. ", zoom indicator")

        -- On its own it is the first box of the frame.
        state.overview = false

        local beside_zoom

        beside_zoom, parts, noted = frame(hud, state, 4)
        assert_equal(1, #noted, case.label .. ": boxes of the zoom indicator alone")
        assert_equal(2, #parts, case.label .. ": parts of the zoom indicator alone")
        assert_clear(beside_zoom, parts, noted, case.label .. ", zoom indicator alone")

        if case.angle == 180 then
            assert_true(beside_zoom[2] - free[2] > 10, "the zoom indicator below the radar did not push the indicator down")
        end

        -- The boxes are counted anew in every frame, so the indicator returns when the legends leave.
        state.zoom_text = nil

        local back

        back, parts, noted = frame(hud, state, 5)
        assert_equal(0, #noted, case.label .. ": boxes after the legends left")
        assert_equal(free[1] .. " " .. free[2], back[1] .. " " .. back[2],
            case.label .. ": the indicator did not return to its place")
    end
end)

test("the HUD draws the patches after the floor plan with every map geometry source", function()
    local state = {}
    local hud = load_hud({ radar_style = "circle" }, state)
    local position = { x = 4, y = 5, z = 6 }
    local rotation = {}
    local snapshot = { player_position = position, player_rotation = rotation, targets = {} }

    -- The real layer is what the HUD element loads, and it is idle without the module's patches.
    assert_equal("function", type(hud.patch_layer.is_active), "the HUD element did not load the patch layer")
    assert_equal(false, hud.patch_layer.is_active(), "the patch layer is active in a HUD without patches")

    local function sequence()
        return table.concat((hud.draw(snapshot, 12.5)), " ")
    end

    -- Without a patch the frame is drawn as before, in one piece without a map geometry source.
    assert_equal("frame", sequence(), "no patch, geometry off")
    state.navmesh = true
    assert_equal("background navmesh foreground", sequence(), "no patch, live scan")
    state.strikemap = true
    assert_equal("background strikemap foreground", sequence(), "no patch, Strikemap")

    -- With a patch the frame is split around it, also without a map geometry source, and the
    -- patches follow whichever floor plan is drawn.
    state.hazards = true
    state.navmesh = false
    state.strikemap = false
    assert_equal("background hazards foreground", sequence(), "a patch, geometry off")
    state.navmesh = true
    assert_equal("background navmesh hazards foreground", sequence(), "a patch, live scan")
    state.strikemap = true
    assert_equal("background strikemap hazards foreground", sequence(), "a patch, Strikemap")

    -- The layer is handed the frame's own projection and the map geometry's layer.
    local arguments = state.hazard_arguments
    local _, ui_renderer = hud.draw(snapshot, 12.5)

    assert_equal(11, arguments.n, "arguments handed to the patch layer")
    assert_true(arguments[1] == ui_renderer, "the UI renderer")
    assert_equal(12.5, arguments[2], "the draw time")
    assert_true(arguments[3] == position, "the Radar player's position")
    assert_true(arguments[4] == rotation, "the rotation the radar is aligned to")
    assert_equal(150, arguments[5], "the radar centre x")
    assert_equal(150, arguments[6], "the radar centre y")
    assert_equal(142, arguments[7], "the projection radius")
    assert_equal(25, arguments[8], "the radar range")
    assert_equal(RADAR_LAYER + 2, arguments[9], "the patches are not on the map geometry's layer")
    assert_equal("circle", arguments[10], "the radar style")
    assert_equal(1, arguments[11], "the markers' icon scale for the zone icons")

    -- Without a snapshot the layer is still asked, and draws nothing of its own accord.
    state.navmesh = false
    state.strikemap = false
    assert_equal("background hazards foreground", table.concat((hud.draw(nil, 12.5)), " "),
        "a patch without a snapshot")
    assert_nil(state.hazard_arguments[3], "a position without a snapshot")
end)

test("the HUD flashes a triggered barrel's marker in yellow over its fuse, and only its icon", function()
    local state = {}
    local hud = load_hud({ radar_style = "circle" }, state)
    local barrel = {
        kind = "hazard_explosive_barrel",
        unit = {},
        position = { x = 3, y = 4, z = 0 },
        meta = {},
        distance_sq = 25,
        distance_sq_3d = 25,
        render_layer = 0,
        selection_priority = 0,
        hazard_fuse_end_t = 13,
    }
    local snapshot = { player_position = { x = 0, y = 0, z = 0 }, player_rotation = {}, targets = { barrel } }

    -- The fuse is timed in gameplay time, which the zone module gives; the HUD draws with the game's
    -- main clock, which runs since the game started.
    local function icon_color(t)
        state.hazard_time = t

        local _, _, element = hud.draw(snapshot, t + 5000)
        local color = element._marker_widgets[1].style.icon.color

        return { color[1], color[2], color[3], color[4] }
    end

    local resting = icon_color(10.6)

    assert_true(not (resting[2] == 255 and resting[3] == 205 and resting[4] == 0),
        "the marker is in the flash colour between two flashes")

    local flashing = icon_color(10)

    assert_true(flashing[1] == resting[1] and flashing[2] == 255 and flashing[3] == 205 and flashing[4] == 0,
        "the marker is not in the flash's yellow, at its own opacity, at the start of the fuse")
    assert_true(same_color(icon_color(10.9), flashing), "the marker is not in the flash's yellow in the second flash")

    -- A barrel whose fuse does not run keeps its colour.
    barrel.hazard_fuse_end_t = nil
    assert_true(same_color(icon_color(10), resting), "a barrel at rest flashes")
end)

local failures = {}

for i = 1, #tests do
    local current = tests[i]
    local ok, failure = xpcall(current.fn, debug.traceback)

    if ok then
        io.write("PASS ", current.name, "\n")
    else
        failures[#failures + 1] = current.name .. "\n" .. failure
        io.write("FAIL ", current.name, "\n")
    end
end

if #failures > 0 then
    io.write("\n")

    for i = 1, #failures do
        io.write(failures[i], "\n")
    end

    io.write("\n", tostring(#failures), " of ", tostring(#tests), " tests failed\n")
    os.exit(1)
end

io.write("\n", tostring(#tests), " tests passed\n")
