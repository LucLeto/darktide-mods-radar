-- Liquid area capture: what Radar writes about the game's fire and gas patches while debug logs are on.
-- Installs the real module into a fake shared environment with a fake liquid area system, client
-- and host extensions that hold their cells as the game's classes do, the game's template table
-- and a Radar player.

local LIQUID_AREAS_PATH = "Radar/scripts/mods/Radar/Radar_liquid_areas.lua"

-- Depth of a grid row in cell sizes, and the limits the module works within.
local ROW_PER_CELL = math.sqrt(3) * 0.5
local MAX_PATCHES = 48
local MAX_CHANGE_LINES = 80
local MAX_SPACING_CELLS = 128
local DUMPS_PER_TEMPLATE = 3
local DUMP_CELLS_PER_LINE = 10
local FAILURE_COOLDOWN = 5

local FIRE_GRENADE = "renegade_grenadier_fire_grenade"
local FIRE_GRENADE_BUFF = "renegade_grenadier_in_fire_liquid"
local GAS_GRENADE = "cultist_grenadier_gas"
local GAS_GRENADE_BUFF = "in_cultist_grenadier_gas"
local BARREL_FIRE = "prop_fire"

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the test that counts what
-- a rested capture creates does not count compiled traces.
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

-- ------------------------------------------------------------------------------------------
-- Module harness
-- ------------------------------------------------------------------------------------------

--- The game's two extension classes, reduced to the class name an instance answers with.
local HuskLiquidAreaExtension = { __class_name = "HuskLiquidAreaExtension" }

HuskLiquidAreaExtension.__index = HuskLiquidAreaExtension

local LiquidAreaExtension = { __class_name = "LiquidAreaExtension" }

LiquidAreaExtension.__index = LiquidAreaExtension

--- The game's templates, reduced to the fields the capture reads.
local function default_templates()
    return {
        [FIRE_GRENADE] = {
            cell_size = 1.1,
            z_cell_size = 3,
            life_time = 8,
            max_liquid = 55,
            in_liquid_buff_template_name = FIRE_GRENADE_BUFF,
            leaving_liquid_buff_template_name = "renegade_grenadier_leaving_liquid_fire_spread_increase",
        },
        [GAS_GRENADE] = {
            cell_size = 1.5,
            z_cell_size = 5,
            life_time = 16,
            max_liquid = 80,
            in_liquid_buff_template_name = GAS_GRENADE_BUFF,
        },
        [BARREL_FIRE] = {
            cell_size = 0.75,
            life_time = 15,
            max_liquid = 85,
            in_liquid_buff_template_name = "prop_in_liquid_fire_burning_movement_slow",
            leaving_liquid_buff_template_name = "leaving_liquid_fire_spread_increase",
        },
        fire_grenade = {
            cell_size = 0.75,
            life_time = 15,
            max_liquid = 150,
            buff_target_side_relation = "enemy",
            in_liquid_buff_template_name = "flame_grenade_liquid_area",
        },
    }
end

--- Returns the value of a `name=value` field of a log line.
local function field(line, name)
    return (" " .. line):match(" " .. name .. "=([^ ]+)")
end

--- Returns a table's keys and values as one string, to tell whether anything wrote to it.
local function contents(t)
    local entries = {}

    for key, value in pairs(t) do
        entries[#entries + 1] = tostring(key) .. "=" .. tostring(value)
    end

    table.sort(entries)

    return table.concat(entries, "|")
end

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `settings`, `templates` (false for a template module that cannot be read), `server`
-- and `player`
local function new_harness(options)
    options = options or {}

    local settings = options.settings or { debug_mode = true, radar_scan_rate = "high" }
    local calls = { system = 0, map = 0, require = 0, unbox = 0, buff = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        lines = {},
        clock = { t = 0 },
        map = {},
        templates = options.templates == nil and default_templates() or options.templates,
        player = options.player or {
            usable = true,
            mode = "local",
            unit = { buffs = {} },
            position = { x = 1000, y = 1000, z = 0 },
        },
    }
    local mod = {}

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    harness.system = {
        _is_server = options.server == true,
        _unit_to_extension_map = harness.map,
        unit_to_extension_map = function(self)
            calls.map = calls.map + 1

            return self._unit_to_extension_map
        end,
    }

    local env = {
        mod = mod,
        require = function(path)
            calls.require = calls.require + 1
            assert(path == "scripts/settings/liquid_area/liquid_area_templates", "another game module was asked for")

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

        return harness.system
    end

    env._safe_unit_position = function(unit)
        return unit.position
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    env._safe_unit_has_buff_template = function(unit, name)
        calls.buff = calls.buff + 1

        return unit ~= nil and unit.buffs ~= nil and unit.buffs[name] == true
    end

    env._vector3_components = function(vector)
        if not vector then
            return nil, nil, nil
        end

        return vector.x, vector.y, vector.z
    end

    env._radar_player = function()
        return harness.player
    end

    env._debug_position_text = function(position)
        return position and string.format("%.3f,%.3f,%.3f", position.x, position.y, position.z) or "nil"
    end

    assert(loadfile(LIQUID_AREAS_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Adds a liquid area as a client holds it, or as the host does with `host`.
    -- ?tab: patch_options `position`, `host`, `time_to_remove` and `max_filled`
    function harness.add_patch(template_name, patch_options)
        patch_options = patch_options or {}

        local unit = { position = patch_options.position or { x = 0, y = 0, z = 0 } }
        local extension = { _flow = {}, _area_template_name = template_name, _unit = unit }

        if patch_options.host then
            extension._time_to_remove = patch_options.time_to_remove
            extension._max_filled_liquid = patch_options.max_filled
            setmetatable(extension, LiquidAreaExtension)
        else
            setmetatable(extension, HuskLiquidAreaExtension)
        end

        local patch = { unit = unit, extension = extension, cells = 0 }

        harness.map[unit] = extension

        --- Adds a cell with a boxed position, as both game classes keep it.
        function patch.add(index, x, y, z, full)
            patch.cells = patch.cells + 1
            extension._flow[index] = {
                full = full == true,
                position = {
                    unbox = function()
                        calls.unbox = calls.unbox + 1

                        if harness.fail_unbox then
                            error("unbox refused")
                        end

                        return { x = x, y = y, z = z }
                    end,
                },
            }
        end

        --- Adds the cells of a grid block as the game lays them out, each row half a cell further along X.
        function patch.add_block(cell_size, columns, rows, origin, full)
            local index = patch.cells

            for j = 1, rows do
                for i = 1, columns do
                    index = index + 1
                    patch.add(index, origin.x + (i + 0.5 * (j - 1)) * cell_size, origin.y + j * cell_size * ROW_PER_CELL,
                        origin.z, full)
                end
            end
        end

        function patch.fill(index)
            extension._flow[index].full = true
        end

        function patch.remove(index)
            extension._flow[index] = nil
        end

        function patch.delete()
            harness.map[unit] = nil
        end

        return patch
    end

    --- Runs one capture, as the end of one scan does.
    function harness.capture(t)
        if t then
            harness.clock.t = t
        end

        env._capture_liquid_areas()
    end

    --- The lines of one kind written so far, such as `new` or `cells`.
    function harness.lines_of(kind)
        local prefix = "[Radar] liquid area " .. kind .. " |"
        local found = {}

        for _, line in ipairs(harness.lines) do
            if line:sub(1, #prefix) == prefix then
                found[#found + 1] = line
            end
        end

        return found
    end

    function harness.clear_lines()
        for i = #harness.lines, 1, -1 do
            harness.lines[i] = nil
        end
    end

    function harness.move_player(x, y, z)
        harness.player.position = { x = x, y = y, z = z }
    end

    return harness
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- The debug gate
-- ------------------------------------------------------------------------------------------

test("with debug logs off nothing of the game is read", function()
    for _, value in ipairs({ false, "true", 1 }) do
        local harness = new_harness({ settings = { debug_mode = value } })
        local patch = harness.add_patch(BARREL_FIRE)

        patch.add(1, 1000, 1000, 0, true)
        harness.capture(1)
        harness.capture(2)

        assert_equal(0, harness.calls.system, "the liquid area system was asked")
        assert_equal(0, harness.calls.require, "the templates were asked for")
        assert_equal(0, harness.calls.unbox, "a cell was read")
        assert_equal(0, harness.calls.buff, "a buff was asked for")
        assert_equal(0, #harness.lines, "a line was written")
    end

    local harness = new_harness({ settings = {} })

    harness.add_patch(BARREL_FIRE).add(1, 0, 0, 0, true)
    harness.capture(1)
    assert_equal(0, harness.calls.system, "the liquid area system was asked without the setting")
end)

test("switching the debug logs off drops the patches silently, and on again follows them anew", function()
    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE)

    patch.add(1, 0, 0, 0, true)
    harness.capture(1)
    assert_equal("1", field(harness.lines_of("new")[1], "id"), "the first patch id")

    local asked = harness.calls.system

    harness.settings.debug_mode = false
    harness.clear_lines()
    harness.capture(2)
    harness.capture(3)
    assert_equal(0, #harness.lines, "switching the logs off wrote a line")
    assert_equal(asked, harness.calls.system, "the system was asked with the logs off")

    harness.settings.debug_mode = true
    harness.capture(4)
    assert_equal(1, #harness.lines_of("new"), "the patch was not followed again")
    assert_equal("2", field(harness.lines_of("new")[1], "id"), "a patch id was used twice in one mission")
    assert_equal(0, #harness.lines_of("capture"), "the start of the capture was written twice in one mission")
    assert_equal(0, #harness.lines_of("template"), "the templates were written twice")
    assert_equal(0, #harness.lines_of("gone"), "a dropped patch was written as gone")
end)

-- ------------------------------------------------------------------------------------------
-- Start of the capture and the game's templates
-- ------------------------------------------------------------------------------------------

test("the start of the capture is written once per mission and the templates once", function()
    local harness = new_harness()

    harness.add_patch(BARREL_FIRE).add(1, 0, 0, 0, true)
    harness.add_patch(GAS_GRENADE).add(1, 50, 0, 0, true)
    harness.capture(12.5)
    harness.capture(12.55)

    local starts = harness.lines_of("capture")
    local templates = harness.lines_of("template")

    assert_equal(1, #starts, "start lines")
    assert_equal("[Radar] liquid area capture | t=12.50 units=2 server=false templates=true scan_rate=high", starts[1],
        "the start line")
    assert_equal(4, #templates, "template lines")
    assert_equal("[Radar] liquid area template | name=cultist_grenadier_gas life=16 max=80 cell=1.5 z_cell=5"
        .. " buff=in_cultist_grenadier_gas leaving=nil side=nil", templates[1], "the first template by name")
    assert_equal("[Radar] liquid area template | name=fire_grenade life=15 max=150 cell=0.75 z_cell=nil"
        .. " buff=flame_grenade_liquid_area leaving=nil side=enemy", templates[2], "a player's template")
    assert_equal(BARREL_FIRE, field(templates[3], "name"), "the third template by name")
    assert_equal(FIRE_GRENADE, field(templates[4], "name"), "the fourth template by name")
    assert_equal(1, harness.calls.require, "the templates were asked for on every capture")

    for i = 1, #harness.lines do
        if harness.lines[i] == starts[1] then
            assert_true(i > 4, "the start line came before the templates")
            assert_equal("new", harness.lines[i + 1]:match("^%[Radar%] liquid area (%a+) |"),
                "the start line did not come before the patches")
        end
    end

    harness.clear_lines()
    harness.env._reset_liquid_area_state()
    harness.capture(20)
    assert_equal(1, #harness.lines_of("capture"), "a new mission wrote no start line")
    assert_equal(0, #harness.lines_of("template"), "a new mission wrote the templates again")
    assert_equal(1, harness.calls.require, "a new mission asked for the templates again")
end)

test("the start line tells a host from a client", function()
    local harness = new_harness({ server = true })

    harness.capture(1)
    assert_equal("true", field(harness.lines_of("capture")[1], "server"), "the host")
    assert_equal("0", field(harness.lines_of("capture")[1], "units"), "units without a patch")
end)

test("templates the game does not give leave the patches counted and the feet untested", function()
    local harness = new_harness({ templates = false })
    local patch = harness.add_patch(FIRE_GRENADE)

    patch.add(1, 0, 0, 0, true)
    harness.move_player(0, 0, 0)
    harness.capture(1)
    patch.add(2, 1.1, 0, 0, false)
    harness.capture(1.1)
    harness.capture(1.2)

    assert_equal("false", field(harness.lines_of("capture")[1], "templates"), "the start line")
    assert_equal(0, #harness.lines_of("template"), "template lines")
    assert_equal(1, harness.calls.require, "the templates were asked for again after they failed")
    assert_equal("[Radar] liquid area new | id=1 template=" .. FIRE_GRENADE .. " class=HuskLiquidAreaExtension t=1.00"
        .. " cells=1 full=1 pos=0.000,0.000,0.000 cell=nil z_cell=nil life=nil max=nil buff=nil left=-",
        harness.lines_of("new")[1], "the patch line")
    assert_equal("2", field(harness.lines_of("cells")[1], "cells"), "the growth was not counted")
    assert_equal(0, #harness.lines_of("feet"), "the feet were tested without a cell size")
    assert_equal(0, #harness.lines_of("capture failed"), "the capture failed")
end)

test("a patch of a template the game's table lacks is still counted", function()
    local harness = new_harness()
    local patch = harness.add_patch("something_new")

    patch.add(1, 0, 0, 0, true)
    harness.move_player(0, 0, 0)
    harness.capture(1)

    assert_equal("something_new", field(harness.lines_of("new")[1], "template"), "the template name")
    assert_equal("nil", field(harness.lines_of("new")[1], "cell"), "the cell size")
    assert_equal(0, #harness.lines_of("feet"), "the feet were tested without a cell size")
end)

-- ------------------------------------------------------------------------------------------
-- A patch's life
-- ------------------------------------------------------------------------------------------

test("a client's patch is written when it appears, with what its template says", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE, { position = { x = 10, y = 20, z = 3 } })

    patch.add(7, 10, 20, 3, true)
    patch.add(8, 11.1, 20, 3, false)
    harness.capture(5)

    assert_equal("[Radar] liquid area new | id=1 template=" .. FIRE_GRENADE .. " class=HuskLiquidAreaExtension t=5.00"
        .. " cells=2 full=1 pos=10.000,20.000,3.000 cell=1.1 z_cell=3 life=8 max=55 buff=" .. FIRE_GRENADE_BUFF
        .. " left=-", harness.lines_of("new")[1], "the patch line")
    assert_equal(1, #harness.lines_of("new"), "patch lines")
end)

test("the host's patch adds the time it has left and its own cell limit", function()
    local harness = new_harness({ server = true })
    local patch = harness.add_patch(BARREL_FIRE, { host = true, time_to_remove = 20, max_filled = 30 })

    patch.add(1, 0, 0, 0, true)
    harness.capture(5)

    local line = harness.lines_of("new")[1]

    assert_equal("LiquidAreaExtension", field(line, "class"), "the class")
    assert_equal("30", field(line, "max"), "the cell limit of the extension")
    assert_equal("15.00", field(line, "left"), "the time left")
    assert_equal("15", field(line, "life"), "the template's life time")
end)

test("a change of the cell counts is written, a capture without one is not", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE)

    patch.add(1, 0, 0, 0, true)
    harness.capture(1)
    patch.add(2, 1.1, 0, 0, false)
    patch.add(3, 2.2, 0, 0, false)
    harness.capture(1.05)

    assert_equal(1, #harness.lines_of("cells"), "lines after the first growth")
    assert_equal("[Radar] liquid area cells | id=1 t=1.05 age=0.05 cells=3 full=1", harness.lines_of("cells")[1],
        "the growth line")

    harness.capture(1.1)
    assert_equal(1, #harness.lines_of("cells"), "a capture without a change wrote a line")

    patch.fill(2)
    harness.capture(1.15)
    assert_equal("[Radar] liquid area cells | id=1 t=1.15 age=0.15 cells=3 full=2", harness.lines_of("cells")[2],
        "the fill line")

    patch.remove(3)
    harness.capture(1.2)
    assert_equal("[Radar] liquid area cells | id=1 t=1.20 age=0.20 cells=2 full=2", harness.lines_of("cells")[3],
        "the removal line")
    assert_equal(3, harness.calls.unbox, "a cell's position was read more than once")
end)

test("a patch writes at most " .. MAX_CHANGE_LINES .. " changes of its counts", function()
    local harness = new_harness()
    local patch = harness.add_patch(GAS_GRENADE)
    local changes = MAX_CHANGE_LINES + 5

    patch.add(0, 0, 0, 0, true)
    harness.capture(1)

    for i = 1, changes do
        patch.add(i, i * 1.5, 0, 0, true)
        harness.capture(1 + i * 0.05)
    end

    assert_equal(MAX_CHANGE_LINES, #harness.lines_of("cells"), "change lines")

    patch.delete()
    harness.capture(10)
    assert_equal(tostring(changes), field(harness.lines_of("gone")[1], "changes"), "the changes the end reports")
    assert_equal(tostring(changes + 1), field(harness.lines_of("gone")[1], "cells"), "the cells the end reports")
end)

test("a rested patch writes its extent and cell spacing once", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE)

    patch.add_block(1.1, 3, 3, { x = 10, y = 20, z = 3 }, true)
    patch.add(100, 14.4, 20 + 1.1 * ROW_PER_CELL, 3.4, false)
    harness.capture(1)
    harness.capture(1.5)
    harness.capture(1.95)
    assert_equal(0, #harness.lines_of("shape"), "the extent was written before the counts had rested")

    harness.capture(2)
    assert_equal(1, #harness.lines_of("shape"), "extent lines once rested")
    assert_equal(string.format("[Radar] liquid area shape | id=1 t=2.00 age=1.00 cells=10 full=9 x=11.10..14.40"
        .. " y=%.2f..%.2f z=3.00..3.40 spacing=1.100..1.100", 20 + 1.1 * ROW_PER_CELL, 20 + 3.3 * ROW_PER_CELL),
        harness.lines_of("shape")[1], "the extent line")

    harness.capture(2.05)
    harness.capture(4)
    patch.add(101, 15.5, 20 + 1.1 * ROW_PER_CELL, 3, true)
    harness.capture(4.05)
    harness.capture(6)
    assert_equal(1, #harness.lines_of("shape"), "the extent was written again")
end)

test("a patch that keeps changing writes its extent only once it rests", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE)

    patch.add(1, 0, 0, 0, true)
    harness.capture(1)

    for i = 2, 30 do
        patch.add(i, i * 1.1, 0, 0, true)
        harness.capture(1 + (i - 1) * 0.1)
    end

    assert_equal(0, #harness.lines_of("shape"), "the extent was written while the patch still grew")
    harness.capture(4.8)
    assert_equal(0, #harness.lines_of("shape"), "the extent was written under a second after the last change")
    harness.capture(4.9)
    assert_equal("30", field(harness.lines_of("shape")[1], "cells"), "the cells of the rested patch")
    assert_equal("3.90", field(harness.lines_of("shape")[1], "age"), "the age at rest")
end)

test("the spacing is left out above " .. MAX_SPACING_CELLS .. " cells", function()
    local harness = new_harness()
    local small = harness.add_patch(BARREL_FIRE)
    local large = harness.add_patch(GAS_GRENADE)

    small.add_block(0.75, 32, 4, { x = 0, y = 0, z = 0 }, true)
    large.add_block(1.5, 43, 3, { x = 500, y = 0, z = 0 }, true)
    harness.capture(1)
    harness.capture(2)

    local spacing = {}

    for _, line in ipairs(harness.lines_of("shape")) do
        spacing[field(line, "cells")] = field(line, "spacing")
    end

    assert_equal("0.750..0.750", spacing[tostring(MAX_SPACING_CELLS)], "the spacing at the limit")
    assert_equal("-", spacing[tostring(MAX_SPACING_CELLS + 1)], "the spacing above the limit")
end)

test("the cells of the first " .. DUMPS_PER_TEMPLATE .. " patches of a template are written, "
    .. DUMP_CELLS_PER_LINE .. " to a line", function()
    local harness = new_harness()
    local first = harness.add_patch(BARREL_FIRE)
    local expected = {}

    for i = 1, 23 do
        local x, y, z, full = i * 0.75, -3 + i * 0.01, 2 + i * 0.1, i % 3 ~= 0

        first.add(i, x, y, z, full)
        expected[string.format("%.2f,%.2f,%.2f,%d", x, y, z, full and 1 or 0)] = true
    end

    harness.capture(1)
    harness.capture(2)

    local dumps = harness.lines_of("dump")
    local written = 0

    assert_equal(3, #dumps, "cell lines of 23 cells")

    for part = 1, 3 do
        local id, number, total, payload = dumps[part]:match("^%[Radar%] liquid area dump | id=(%d+) part=(%d+)/(%d+) (.+)$")
        local cells_in_line = 0

        assert_equal("1", id, "the patch id of a cell line")
        assert_equal(tostring(part), number, "the part number")
        assert_equal("3", total, "the part count")

        for cell in payload:gmatch("[^;]+") do
            assert_true(expected[cell] == true, "a cell line holds `" .. cell .. "`, which is no cell of the patch")
            expected[cell] = nil
            cells_in_line = cells_in_line + 1
            written = written + 1
        end

        assert_equal(part < 3 and DUMP_CELLS_PER_LINE or 3, cells_in_line, "the cells of part " .. part)
    end

    assert_equal(23, written, "cells written")
    assert_equal(nil, next(expected), "a cell of the patch was left out")

    -- Two more of the template are written, the fourth is not, and another template has its own count.
    for i = 2, 4 do
        harness.add_patch(BARREL_FIRE).add(1, i * 100, 0, 0, true)
    end

    harness.add_patch(GAS_GRENADE).add(1, 900, 0, 0, true)
    harness.clear_lines()
    harness.capture(3)
    harness.capture(4)

    local dumped = {}

    for _, line in ipairs(harness.lines_of("dump")) do
        dumped[#dumped + 1] = field(line, "id")
    end

    table.sort(dumped)
    assert_equal(4, #harness.lines_of("shape"), "extent lines of the four later patches")
    assert_equal(3, #dumped, "cell lines of the four later patches")

    local dumped_gas = false

    for _, line in ipairs(harness.lines_of("new")) do
        if field(line, "template") == GAS_GRENADE then
            for i = 1, #dumped do
                dumped_gas = dumped_gas or dumped[i] == field(line, "id")
            end
        end
    end

    assert_true(dumped_gas, "the first patch of another template was not written cell by cell")

    -- A new mission counts from the start.
    harness.env._reset_liquid_area_state()
    harness.clear_lines()
    harness.capture(5)
    harness.capture(6)

    local dumped_again = {}
    local dumped_count = 0

    for _, line in ipairs(harness.lines_of("dump")) do
        if not dumped_again[field(line, "id")] then
            dumped_again[field(line, "id")] = true
            dumped_count = dumped_count + 1
        end
    end

    assert_equal(4, dumped_count, "patches written cell by cell in a new mission, three of the barrel and the gas")
end)

test("a patch's end is written with how long it was seen and its highest counts", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE)
    local other = harness.add_patch(GAS_GRENADE)

    other.add(1, 300, 0, 0, true)
    patch.add(1, 0, 0, 0, true)
    harness.capture(1)

    local id = field(harness.lines_of("new")[1], "template") == FIRE_GRENADE and "1" or "2"

    for i = 2, 5 do
        patch.add(i, i * 1.1, 0, 0, i < 5)
    end

    harness.capture(1.5)
    patch.remove(2)
    patch.remove(5)
    harness.capture(6)
    harness.capture(8.95)
    assert_equal(0, #harness.lines_of("gone"), "a patch still in the system was written as gone")

    patch.delete()
    harness.capture(9)
    harness.capture(9.05)

    assert_equal(1, #harness.lines_of("gone"), "end lines")
    assert_equal("[Radar] liquid area gone | id=" .. id .. " template=" .. FIRE_GRENADE
        .. " t=9.00 seen=8.00 cells=3 full=3 peak_cells=5 peak_full=4 changes=2", harness.lines_of("gone")[1],
        "the end line")

    harness.add_patch(BARREL_FIRE).add(1, 600, 0, 0, true)
    harness.capture(10)
    assert_equal("3", field(harness.lines_of("new")[3], "id"), "the id of the next patch")
    assert_equal(1, #harness.lines_of("gone"), "the patch that stayed was written as gone")
end)

test("a unit the game reuses for another patch ends the old one", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE)

    patch.add(1, 0, 0, 0, true)
    harness.capture(1)

    local extension = setmetatable({ _flow = {}, _area_template_name = GAS_GRENADE }, HuskLiquidAreaExtension)

    harness.map[patch.unit] = extension
    harness.capture(2)

    assert_equal(1, #harness.lines_of("gone"), "the old patch did not end")
    assert_equal("1", field(harness.lines_of("gone")[1], "id"), "the patch that ended")
    assert_equal(2, #harness.lines_of("new"), "the new patch was not written")
    assert_equal(GAS_GRENADE, field(harness.lines_of("new")[2], "template"), "the new patch's template")
    assert_equal("0", field(harness.lines_of("new")[2], "cells"), "the new patch's cells")

    harness.capture(3)
    assert_equal(1, #harness.lines_of("gone"), "the new patch was written as gone")
end)

test("at most " .. MAX_PATCHES .. " patches are followed, and the limit is written once", function()
    local harness = new_harness()
    local by_x = {}

    for i = 1, MAX_PATCHES + 2 do
        local patch = harness.add_patch(BARREL_FIRE, { position = { x = i, y = 0, z = 0 } })

        patch.add(1, i * 100, 0, 0, true)
        by_x[string.format("%.3f,0.000,0.000", i)] = patch
    end

    harness.capture(1)
    harness.capture(1.05)

    assert_equal(MAX_PATCHES, #harness.lines_of("new"), "followed patches")
    assert_equal(1, #harness.lines_of("limit"), "limit lines")
    assert_equal("[Radar] liquid area limit | t=1.00 followed=" .. MAX_PATCHES .. " units=" .. (MAX_PATCHES + 2),
        harness.lines_of("limit")[1], "the limit line")

    -- A followed patch that ends makes room for one that waited, from the capture after its end.
    local followed = by_x[field(harness.lines_of("new")[1], "pos")]

    followed.delete()
    harness.capture(2)
    assert_equal(1, #harness.lines_of("gone"), "end lines")
    harness.capture(2.05)
    harness.capture(2.1)
    assert_equal(MAX_PATCHES + 1, #harness.lines_of("new"), "a waiting patch was not followed")
    assert_equal(tostring(MAX_PATCHES + 1), field(harness.lines_of("new")[MAX_PATCHES + 1], "id"), "its id")
    assert_equal(1, #harness.lines_of("limit"), "the limit was written again")
end)

-- ------------------------------------------------------------------------------------------
-- The cell under the Radar player's feet
-- ------------------------------------------------------------------------------------------

test("the cell under the feet is a rectangle one cell wide and one row deep", function()
    local harness = new_harness()
    local patch = harness.add_patch(FIRE_GRENADE)
    local half_row = 1.1 * ROW_PER_CELL * 0.5

    patch.add(1, 0, 0, 0, true)
    patch.add(2, 1.1, 0, 0, false)
    harness.capture(1)
    assert_equal(0, #harness.lines_of("feet"), "a feet line far from every cell")

    harness.move_player(0.54, half_row - 0.01, 0.2)
    harness.capture(1.1)
    assert_equal("[Radar] liquid area feet | t=1.10 inside=1 template=" .. FIRE_GRENADE
        .. " cell=full dz=+0.20 buffs=none mode=local", harness.lines_of("feet")[1], "inside the filled cell")

    harness.capture(1.2)
    assert_equal(1, #harness.lines_of("feet"), "a feet line without a change")

    harness.move_player(0.56, 0, -0.3)
    harness.capture(1.3)
    assert_equal("[Radar] liquid area feet | t=1.30 inside=1 template=" .. FIRE_GRENADE
        .. " cell=rim dz=-0.30 buffs=none mode=local", harness.lines_of("feet")[2], "past the edge, on the rim cell")

    harness.move_player(-0.54, -(half_row - 0.01), 0)
    harness.capture(1.4)
    assert_equal("full", field(harness.lines_of("feet")[3], "cell"), "the opposite corner of the filled cell")

    harness.move_player(0, half_row + 0.01, 0)
    harness.capture(1.5)
    assert_equal("[Radar] liquid area feet | t=1.50 inside=none template=- cell=- dz=- buffs=none mode=local",
        harness.lines_of("feet")[4], "past the row's edge")

    harness.move_player(-0.56, 0, 0)
    harness.capture(1.6)
    assert_equal(4, #harness.lines_of("feet"), "outside on the other side wrote a line")

    -- A cell that fills under the feet is a change too.
    harness.move_player(1.1, 0, 0)
    harness.capture(1.7)
    patch.fill(2)
    harness.capture(1.8)
    assert_equal("rim", field(harness.lines_of("feet")[5], "cell"), "on the rim cell")
    assert_equal("full", field(harness.lines_of("feet")[6], "cell"), "the rim cell filled")
end)

test("a filled cell wins over a rim cell, and the nearer height between two of a kind", function()
    for order = 1, 2 do
        local harness = new_harness()
        local names = order == 1 and { "rim", "full" } or { "full", "rim" }
        local ids = {}

        for i = 1, 2 do
            local patch = harness.add_patch(BARREL_FIRE)

            if names[i] == "rim" then
                patch.add(1, 0, 0, 0, false)
            else
                patch.add(1, 0.2, 0.1, 4, true)
            end
        end

        harness.move_player(0.1, 0, 0.1)
        harness.capture(1)

        for _, line in ipairs(harness.lines_of("new")) do
            ids[field(line, "full")] = field(line, "id")
        end

        assert_equal(ids["1"], field(harness.lines_of("feet")[1], "inside"), "the patch under the feet, order " .. order)
        assert_equal("full", field(harness.lines_of("feet")[1], "cell"), "the cell under the feet, order " .. order)
        assert_equal("-3.90", field(harness.lines_of("feet")[1], "dz"), "the height above it, order " .. order)
    end

    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE)

    patch.add(1, 0, 0, 0, true)
    patch.add(2, 0, 0, 4, true)
    patch.add(3, 0, 0, 8, true)
    harness.move_player(0, 0, 3.5)
    harness.capture(1)
    assert_equal("-0.50", field(harness.lines_of("feet")[1], "dz"), "the nearer of three stacked cells")
end)

test("a patch buff on the Radar player is written with the feet", function()
    local harness = new_harness()
    local buffs = harness.player.unit.buffs

    harness.capture(1)
    assert_equal(0, harness.calls.buff, "a buff was asked for before any patch was met")

    harness.add_patch(FIRE_GRENADE).add(1, 0, 0, 0, true)
    harness.capture(2)
    assert_equal(0, #harness.lines_of("feet"), "a feet line without a buff or a cell")

    buffs[FIRE_GRENADE_BUFF] = true
    harness.capture(3)
    assert_equal("[Radar] liquid area feet | t=3.00 inside=none template=- cell=- dz=- buffs=" .. FIRE_GRENADE_BUFF
        .. " mode=local", harness.lines_of("feet")[1], "the buff away from the cells")

    harness.add_patch(GAS_GRENADE).add(1, 50, 0, 0, true)
    harness.add_patch(GAS_GRENADE).add(1, 80, 0, 0, true)
    buffs[GAS_GRENADE_BUFF] = true
    harness.capture(4)
    assert_equal(FIRE_GRENADE_BUFF .. "," .. GAS_GRENADE_BUFF, field(harness.lines_of("feet")[2], "buffs"),
        "both buffs, in the order their templates were met")

    buffs[FIRE_GRENADE_BUFF] = nil
    harness.capture(5)
    assert_equal(GAS_GRENADE_BUFF, field(harness.lines_of("feet")[3], "buffs"), "the buff that is left")

    buffs[GAS_GRENADE_BUFF] = nil
    harness.capture(6)
    assert_equal("none", field(harness.lines_of("feet")[4], "buffs"), "no buff left")

    local asked = harness.calls.buff

    harness.capture(7)
    assert_equal(asked + 2, harness.calls.buff, "a buff was asked for once per patch instead of once per template")

    -- One buff taking the other's place between two captures is a change as well.
    buffs[FIRE_GRENADE_BUFF] = true
    harness.capture(8)
    buffs[FIRE_GRENADE_BUFF] = nil
    buffs[GAS_GRENADE_BUFF] = true
    harness.capture(9)
    assert_equal(6, #harness.lines_of("feet"), "feet lines after one buff replaced the other")
    assert_equal(GAS_GRENADE_BUFF, field(harness.lines_of("feet")[6], "buffs"), "the buff that took the place")
end)

test("without a usable Radar player neither the feet nor the buffs are read", function()
    local harness = new_harness()
    local unit = harness.player.unit

    harness.add_patch(FIRE_GRENADE).add(1, 0, 0, 0, true)
    harness.move_player(0, 0, 0)
    unit.buffs[FIRE_GRENADE_BUFF] = true
    harness.player.usable = false
    harness.capture(1)
    assert_equal(0, #harness.lines_of("feet"), "a feet line without a usable player")

    harness.player.usable = true
    harness.player.mode = "spectating"
    harness.capture(2)
    assert_equal("spectating", field(harness.lines_of("feet")[1], "mode"), "the Radar player's mode")
    assert_equal("1", field(harness.lines_of("feet")[1], "inside"), "the cell under a spectated teammate")
end)

-- ------------------------------------------------------------------------------------------
-- Failures and the mission lifecycle
-- ------------------------------------------------------------------------------------------

test("an extension without cells is written once and the others are still read", function()
    local harness = new_harness()
    local odd = setmetatable({ _area_template_name = FIRE_GRENADE }, { __index = { __class_name = "OddExtension" } })

    harness.map[{ position = { x = 0, y = 0, z = 0 } }] = odd
    harness.add_patch(BARREL_FIRE).add(1, 0, 0, 0, true)
    harness.capture(1)
    harness.capture(2)
    harness.capture(3)

    assert_equal(1, #harness.lines_of("read failed"), "failure lines")
    assert_equal("[Radar] liquid area read failed | no cell table on OddExtension", harness.lines_of("read failed")[1],
        "the failure line")
    assert_equal(1, #harness.lines_of("new"), "the readable patch was not followed")
    assert_equal(0, #harness.lines_of("gone"), "a patch was written as gone")
    assert_equal(0, #harness.lines_of("limit"), "the unreadable unit counted towards the limit")
end)

test("a failing read rests the capture and costs nothing else", function()
    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE)

    patch.add(1, 0, 0, 0, true)
    harness.fail_unbox = true
    harness.capture(1)

    local failures = harness.lines_of("capture failed")

    assert_equal(1, #failures, "failure lines")
    assert_true(failures[1]:find("unbox refused", 1, true) ~= nil, "the failure line does not carry the error")
    assert_equal(0, #harness.lines_of("new"), "a patch was written by the failed capture")

    local asked = harness.calls.system

    harness.capture(2)
    harness.capture(1 + FAILURE_COOLDOWN - 0.1)
    assert_equal(asked, harness.calls.system, "the capture ran while it rested")

    harness.capture(1 + FAILURE_COOLDOWN)
    assert_equal(asked + 1, harness.calls.system, "the capture did not try again after its rest")
    assert_equal(1, #harness.lines_of("capture failed"), "the same failure was written twice")

    harness.fail_unbox = false
    harness.capture(1 + FAILURE_COOLDOWN * 2)
    assert_equal(1, #harness.lines_of("new"), "the capture did not recover")
    assert_equal("1", field(harness.lines_of("new")[1], "cells"), "the recovered patch's cells")
end)

test("a gameplay clock that starts again does not leave the capture resting", function()
    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE)

    patch.add(1, 0, 0, 0, true)
    harness.fail_unbox = true
    harness.capture(500)
    harness.fail_unbox = false
    harness.capture(3)
    assert_equal(1, #harness.lines_of("new"), "the capture still rested after the clock went back")
end)

test("a new mission ends the capture's rest", function()
    local harness = new_harness()

    harness.add_patch(BARREL_FIRE).add(1, 0, 0, 0, true)
    harness.fail_unbox = true
    harness.capture(2)
    harness.fail_unbox = false
    harness.capture(3)
    assert_equal(0, #harness.lines_of("new"), "the capture did not rest after its failure")

    harness.env._reset_liquid_area_state()
    harness.capture(3.1)
    assert_equal(1, #harness.lines_of("new"), "the capture still rested in the new mission")
end)

test("without the liquid area system nothing is written and nothing is kept", function()
    local harness = new_harness()
    local system = harness.system

    harness.add_patch(BARREL_FIRE).add(1, 0, 0, 0, true)
    harness.capture(1)
    harness.clear_lines()

    for _, missing in ipairs({ false, {}, { unit_to_extension_map = function() return nil end } }) do
        harness.system = missing or nil
        harness.capture(2)
        assert_equal(0, #harness.lines, "a line was written without a usable system")
    end

    harness.system = system
    harness.capture(3)
    assert_equal(1, #harness.lines_of("new"), "the patch was not followed anew once the system was back")
    assert_equal(0, #harness.lines_of("gone"), "a patch dropped with the system was written as gone")
end)

test("a new mission starts the ids, the start line, the limit and the failures again", function()
    local harness = new_harness()

    for i = 1, MAX_PATCHES + 1 do
        harness.add_patch(BARREL_FIRE).add(1, i * 100, 0, 0, true)
    end

    harness.map[{ position = { x = 0, y = 0, z = 0 } }] = setmetatable({}, HuskLiquidAreaExtension)
    harness.capture(1)
    assert_equal(1, #harness.lines_of("limit"), "limit lines in the first mission")
    assert_equal(1, #harness.lines_of("read failed"), "failure lines in the first mission")

    harness.clear_lines()
    harness.env._reset_liquid_area_state()
    assert_equal(0, #harness.lines, "the reset wrote a line")
    harness.capture(1)

    local ids = {}

    for _, line in ipairs(harness.lines_of("new")) do
        ids[tonumber(field(line, "id"))] = true
    end

    assert_equal(1, #harness.lines_of("capture"), "start lines in the second mission")
    assert_equal(MAX_PATCHES, #harness.lines_of("new"), "patches followed in the second mission")
    assert_true(ids[1] == true and ids[MAX_PATCHES] == true and ids[MAX_PATCHES + 1] == nil,
        "the ids did not start again")
    assert_equal(1, #harness.lines_of("limit"), "limit lines in the second mission")
    assert_equal(1, #harness.lines_of("read failed"), "failure lines in the second mission")
    assert_equal(0, #harness.lines_of("gone"), "the reset wrote the old mission's patches as gone")
end)

-- ------------------------------------------------------------------------------------------
-- A reader and nothing else
-- ------------------------------------------------------------------------------------------

test("the capture writes nothing into the game's tables", function()
    local harness = new_harness()
    local client = harness.add_patch(FIRE_GRENADE)
    local host = harness.add_patch(BARREL_FIRE, { host = true, time_to_remove = 30, max_filled = 85 })

    client.add_block(1.1, 4, 3, { x = 0, y = 0, z = 0 }, true)
    host.add_block(0.75, 4, 3, { x = 40, y = 0, z = 0 }, false)
    harness.move_player(1.1, 1.1 * ROW_PER_CELL, 0)
    harness.player.unit.buffs[FIRE_GRENADE_BUFF] = true

    local before = {}

    local function snapshot(into)
        into[#into + 1] = contents(harness.system)
        into[#into + 1] = contents(harness.map)
        into[#into + 1] = contents(harness.templates)
        into[#into + 1] = contents(harness.templates[FIRE_GRENADE])
        into[#into + 1] = contents(harness.player)
        into[#into + 1] = contents(harness.player.unit)

        for _, patch in ipairs({ client, host }) do
            into[#into + 1] = contents(patch.extension)
            into[#into + 1] = contents(patch.extension._flow)
            into[#into + 1] = contents(patch.unit)

            for index = 1, 12 do
                into[#into + 1] = contents(patch.extension._flow[index])
            end
        end
    end

    snapshot(before)
    harness.capture(1)
    host.fill(3)
    harness.capture(1.5)
    harness.capture(3)
    client.delete()
    harness.capture(4)
    client.extension._flow[1].full = true
    host.extension._flow[3].full = false

    local after = {}

    harness.map[client.unit] = client.extension
    snapshot(after)

    for i = 1, #before do
        assert_equal(before[i], after[i], "the capture changed a table of the game (" .. i .. ")")
    end

    assert_true(#harness.lines_of("feet") > 0 and #harness.lines_of("dump") > 0 and #harness.lines_of("gone") > 0,
        "the capture did not reach every kind of line")
end)

test("a rested capture creates nothing", function()
    local harness = new_harness()
    local patch = harness.add_patch(BARREL_FIRE)
    local other = harness.add_patch(GAS_GRENADE)

    patch.add_block(0.75, 11, 5, { x = 0, y = 0, z = 0 }, true)
    other.add_block(1.5, 8, 8, { x = 100, y = 0, z = 0 }, true)
    harness.move_player(0.75 * 3, 0.75 * ROW_PER_CELL, 0)
    harness.player.unit.buffs.prop_in_liquid_fire_burning_movement_slow = true

    for _, t in ipairs({ 1, 1.5, 2, 2.5, 3 }) do
        harness.capture(t)
    end

    assert_equal(2, #harness.lines_of("shape"), "the patches did not rest")
    assert_equal(1, #harness.lines_of("feet"), "the feet line")

    local lines = #harness.lines
    local capture = harness.env._capture_liquid_areas

    collectgarbage("collect")
    collectgarbage("stop")

    local before = collectgarbage("count")

    for _ = 1, 2000 do
        capture()
    end

    local after = collectgarbage("count")

    collectgarbage("restart")

    assert_equal(lines, #harness.lines, "a rested capture wrote a line")
    assert_equal(0, after - before, "kilobytes a rested capture created in 2000 runs")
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
