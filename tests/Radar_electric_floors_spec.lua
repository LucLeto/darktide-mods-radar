-- Electrified floors: the game's electric floors as floor blocks while their current runs.
-- Installs the real module into a fake shared environment with a fake component system, floor and
-- damage components and damage volumes shaped like the engine's, a polygon with a height. Its
-- floors are drawn with the real patch renderer and triangle clipper against a recording GUI.

local MODULE_PATH = "Radar/scripts/mods/Radar/Radar_electric_floors.lua"
local RENDERER_PATH = "Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua"

-- The cells the module may sample in one scan, the grid it samples on, and the family a floor is
-- coloured by.
local SAMPLE_BUDGET = 1024
local CELL = 0.5
local ELECTRIC_FAMILY = 6

-- The layer's colours as their fallbacks give them; a Pox Gas zone, a live floor, a fire patch.
local POX_GAS_COLOR = { 90, 130, 220, 40 }
local FLOOR_COLOR = { 110, 120, 120, 255 }
local FIRE_COLOR = { 110, 255, 120, 30 }
local FAINT_OPACITY = 0.4

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the tests that count what
-- a scan creates do not count compiled traces.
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
        error((message or "value is not nil") .. ": got " .. tostring(actual), 2)
    end
end

--- Kilobytes that `count` calls of `step` create while the collector is stopped.
-- `collectgarbage("count")` also counts Lua's own stack, which the first deep call grows once, so
-- the smaller of two batches is returned.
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

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- Module harness
-- ------------------------------------------------------------------------------------------

--- Whether a point lies in a polygon of `{ x, y }` corners; the even-odd rule.
local function polygon_holds(corners, x, y)
    local inside = false
    local count = #corners
    local j = count

    for i = 1, count do
        local xi, yi = corners[i][1], corners[i][2]
        local xj, yj = corners[j][1], corners[j][2]

        if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then
            inside = not inside
        end

        j = i
    end

    return inside
end

--- A damage volume as the engine answers for it; a prism of a height over a polygon of corners.
local function polygon_volume(corners, bottom, height)
    local points = {}

    for i, corner in ipairs(corners) do
        points[i] = { x = corner[1], y = corner[2], z = bottom }
    end

    return { corners = corners, points = points, bottom = bottom, height = height }
end

--- Whether a point lies in a volume, as the fake engine answers.
local function volume_holds(volume, x, y, z)
    return z >= volume.bottom and z <= volume.bottom + volume.height and polygon_holds(volume.corners, x, y)
end

--- A component as the game keeps it; its name and its plain fields, which the module reads.
local function new_component(name, fields)
    local component = { name = name }

    for key, value in pairs(fields or {}) do
        component[key] = value
    end

    return component
end

--- Builds a floor unit with its floor component and, unless told otherwise, a damage component and a volume.
-- ?tab: options `state` (the floor's state, idle by default), `volume` (false for none),
-- `damage` (false for no damage component) and `damage_enabled`
local function new_floor(options)
    options = options or {}

    local floor = new_component("ElectricFloor", { _state = options.state or "idle" })
    local unit = { components = { floor }, floor = floor, samples = 0 }

    if options.damage ~= false then
        local damage = new_component("DamageVolume", { is_enabled = options.damage_enabled ~= false })

        unit.components[#unit.components + 1] = damage
        unit.damage = damage
    end

    if options.volume ~= false then
        unit.volume = options.volume or polygon_volume({ { 0, 0 }, { 4, 0 }, { 4, 3 }, { 0, 3 } }, 10, 2)
    end

    return unit
end

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `settings`, `units` and `quiet` (engine stand-ins that create nothing)
local function new_harness(options)
    options = options or {}

    local settings = options.settings or {}
    local calls = { get_units = 0, get_components = 0, samples = 0, volume_points = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        lines = {},
        clock = { t = 0 },
        units = options.units or {},
        alive = {},
        sampled = nil,
        previous_on_disabled = {},
    }
    local mod = {}

    for _, unit in ipairs(harness.units) do
        harness.alive[unit] = true
    end

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    mod.on_disabled = function(...)
        harness.previous_on_disabled[#harness.previous_on_disabled + 1] = { ... }
    end

    harness.component_system = {
        get_units_from_component_name = function(_, name)
            calls.get_units = calls.get_units + 1

            if harness.fail_get_units then
                error(harness.fail_get_units)
            end

            assert(name == "ElectricFloor", "the units of another component were asked for")

            return harness.units
        end,
        get_components = function(_, unit, name)
            local result = {}

            calls.get_components = calls.get_components + 1

            for _, component in ipairs(unit.components) do
                if component.name == name then
                    result[#result + 1] = component
                end
            end

            return result
        end,
    }

    local shared_point = { x = 0, y = 0, z = 0 }
    local env = {
        mod = mod,
        Vector3 = options.quiet and function(x, y, z)
            shared_point.x, shared_point.y, shared_point.z = x, y, z

            return shared_point
        end or function(x, y, z)
            return { x = x, y = y, z = z }
        end,
        Unit = {
            has_volume = function(unit, name)
                return name == "damage_volume" and unit.volume ~= nil
            end,
            volume_points = function(unit, name)
                assert(name == "damage_volume", "another volume was asked for")
                calls.volume_points = calls.volume_points + 1

                if unit.volume.refuses_points then
                    error("volume points refused")
                end

                return unit.volume.points
            end,
            volume_height = function(unit, name)
                assert(name == "damage_volume", "another volume was asked for")

                return unit.volume.height
            end,
            is_point_inside_volume = function(unit, name, point)
                assert(name == "damage_volume", "another volume was asked for")
                calls.samples = calls.samples + 1
                unit.samples = unit.samples + 1

                if harness.sampled then
                    harness.sampled[#harness.sampled + 1] = { unit = unit, x = point.x, y = point.y, z = point.z }
                end

                if unit.volume.refuses then
                    error("volume test refused")
                end

                return volume_holds(unit.volume, point.x, point.y, point.z)
            end,
        },
    }

    setmetatable(env, { __index = _G })

    env._safe_extension_system = function(name)
        return name == "component_system" and harness.component_system or nil
    end

    env._safe_unit_alive = function(unit)
        return unit ~= nil and harness.alive[unit] == true
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    assert(loadfile(MODULE_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Runs one scan, at a gameplay time where one is given.
    function harness.scan(t)
        if t then
            harness.clock.t = t
        end

        env._scan_electric_floors()
    end

    --- Scans until a scan samples no cell, for footprints that take several scans.
    function harness.settle(t)
        for _ = 1, 400 do
            local before = calls.samples

            harness.scan(t)

            if calls.samples == before then
                return
            end
        end

        error("the footprints never finished", 2)
    end

    function harness.floors()
        return mod:get_electric_floor_patches()
    end

    --- Adds a unit to the floor component's list, as the game does when a level part spawns.
    function harness.add(unit)
        harness.units[#harness.units + 1] = unit
        harness.alive[unit] = true
    end

    function harness.lines_with(text)
        local found = {}

        for _, line in ipairs(harness.lines) do
            if line:find(text, 1, true) then
                found[#found + 1] = line
            end
        end

        return found
    end

    return harness
end

--- The cells a floor's rectangles cover, as a set of `column:row` and a count.
-- Raises for a rectangle off the half-metre grid and for a cell covered twice.
local function covered_cells(floor)
    local cells, count = {}, 0
    local rects = floor.rects

    for r = 0, floor.rect_count * 5 - 5, 5 do
        local c0, c1 = rects[r + 1] / CELL, rects[r + 3] / CELL - 1
        local r0, r1 = rects[r + 2] / CELL, rects[r + 4] / CELL - 1

        assert(c0 % 1 == 0 and c1 % 1 == 0 and r0 % 1 == 0 and r1 % 1 == 0 and c1 >= c0 and r1 >= r0,
            "a rectangle off the grid")

        for column = c0, c1 do
            for row = r0, r1 do
                local key = column .. ":" .. row

                assert(not cells[key], "cell " .. key .. " covered twice")
                cells[key] = true
                count = count + 1
            end
        end
    end

    return cells, count
end

--- The cells whose centre lies in a volume's polygon, as a set of `column:row` and a count.
local function expected_cells(volume)
    local cells, count = {}, 0
    local min_x, max_x, min_y, max_y = math.huge, -math.huge, math.huge, -math.huge

    for _, corner in ipairs(volume.corners) do
        min_x, max_x = math.min(min_x, corner[1]), math.max(max_x, corner[1])
        min_y, max_y = math.min(min_y, corner[2]), math.max(max_y, corner[2])
    end

    for column = math.ceil(min_x / CELL - 0.5), math.floor(max_x / CELL - 0.5) do
        for row = math.ceil(min_y / CELL - 0.5), math.floor(max_y / CELL - 0.5) do
            if polygon_holds(volume.corners, (column + 0.5) * CELL, (row + 0.5) * CELL) then
                cells[column .. ":" .. row] = true
                count = count + 1
            end
        end
    end

    return cells, count
end

local function same_cells(a, b)
    for key in pairs(a) do
        if not b[key] then
            return false
        end
    end

    for key in pairs(b) do
        if not a[key] then
            return false
        end
    end

    return true
end

-- ------------------------------------------------------------------------------------------
-- The module
-- ------------------------------------------------------------------------------------------

test("a live floor is its damage volume on a half-metre grid, asked at the middle of its height", function()
    local unit = new_floor({ state = "active" })
    local harness = new_harness({ units = { unit } })

    harness.sampled = {}
    harness.scan(1)

    local floors, count = harness.floors()

    assert_equal(1, count, "floors drawn")

    local floor = floors[1]

    -- A 4 by 3 m volume is 8 by 6 cells, asked once each at its centre, 1 m up its 2 m height; every
    -- row equals the one before, so the floor is one rectangle at the volume's base.
    assert_equal(ELECTRIC_FAMILY, floor.family, "the family a floor is coloured by")
    assert_equal(false, floor.faint, "a live floor drawn faint")
    assert_equal(48, unit.samples, "cells asked")
    assert_equal(1, floor.rect_count, "rectangles of a box")
    for i, expected in ipairs({ 0, 0, 4, 3, 10 }) do
        assert_equal(expected, floor.rects[i], "the floor's rectangle, value " .. i)
    end
    assert_equal(10, floor.min_z, "the floor's lowest height")
    assert_equal(10, floor.max_z, "the floor's highest height")

    for _, sample in ipairs(harness.sampled) do
        assert_equal(11, sample.z, "a cell asked off the middle of the volume's height")
        assert_true((sample.x / CELL) % 1 == 0.5 and (sample.y / CELL) % 1 == 0.5, "a cell asked off its centre")
    end

    -- A volume taller than the current floor band is lifted so a player inside it sees it in full.
    local tall = new_floor({ state = "active", volume = polygon_volume({ { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } }, 0, 6) })
    local tall_harness = new_harness({ units = { tall } })

    tall_harness.scan(1)
    assert_equal(3, tall_harness.floors()[1].rects[5], "a tall volume's height")
end)

test("a floor is drawn in full while active, faint while charging and not at all while idle", function()
    local unit = new_floor()
    local harness = new_harness({ units = { unit } })

    harness.scan(1)
    assert_nil(harness.floors(), "an idle floor")
    assert_equal(48, unit.samples, "an idle floor's footprint, sampled ahead")

    unit.floor._state = "charging"
    harness.scan(2)

    local floors, count = harness.floors()

    assert_equal(1, count, "a charging floor")
    assert_equal(true, floors[1].faint, "a charging floor in full")

    unit.floor._state = "active"
    harness.scan(3)
    assert_equal(false, harness.floors()[1].faint, "an active floor drawn faint")

    unit.floor._state = "idle"
    harness.scan(4)
    assert_nil(harness.floors(), "a floor whose power is off")

    unit.floor._state = nil
    harness.scan(5)
    assert_nil(harness.floors(), "a floor without a state")
    assert_equal(48, unit.samples, "a known footprint sampled again")
end)

test("a rotated or bent floor keeps its shape on the grid, equal rows joined", function()
    local shapes = {
        { name = "an L", corners = { { 0, 0 }, { 6, 0 }, { 6, 2 }, { 2, 2 }, { 2, 5 }, { 0, 5 } }, rects = 2 },
        { name = "a diamond", corners = { { 10, 7 }, { 13, 10 }, { 10, 13 }, { 7, 10 } } },
        { name = "a slanted strip", corners = { { -3.2, -1.1 }, { 4.7, 1.3 }, { 4.1, 3.4 }, { -3.8, 1.0 } } },
    }

    for _, shape in ipairs(shapes) do
        local volume = polygon_volume(shape.corners, 5, 1.5)
        local unit = new_floor({ state = "active", volume = volume })
        local harness = new_harness({ units = { unit } })

        harness.settle(1)

        local floor = harness.floors()[1]
        local covered, covered_count = covered_cells(floor)
        local expected, expected_count = expected_cells(volume)

        assert_true(expected_count > 0, shape.name .. ": a shape without cells")
        assert_equal(expected_count, covered_count, shape.name .. ": cells covered")
        assert_true(same_cells(covered, expected), shape.name .. ": cells other than those whose centre lies inside")

        if shape.rects then
            assert_equal(shape.rects, floor.rect_count, shape.name .. ": rectangles")
        else
            assert_true(floor.rect_count < covered_count, shape.name .. ": rows not joined")
        end
    end
end)

test("footprints are sampled within a budget per scan, the live floors first", function()
    local large = new_floor({ volume = polygon_volume({ { 0, 0 }, { 40, 0 }, { 40, 40 }, { 0, 40 } }, 0, 2) })
    local small = new_floor({ state = "active", volume = polygon_volume({ { 50, 0 }, { 54, 0 }, { 54, 3 }, { 50, 3 } }, 0, 2) })
    local harness = new_harness({ units = { large, small } })

    -- The live floor is finished first, though found second; the idle one gets the rest of the
    -- budget, finishing the row that reaches it.
    harness.scan(1)
    assert_equal(48, small.samples, "the live floor's cells")
    assert_true(large.samples > 0 and large.samples < SAMPLE_BUDGET + 80, "the idle floor's cells in the first scan")
    assert_equal(0, large.samples % 80, "the idle floor stopped within a row")
    assert_equal(1, select(2, harness.floors()), "floors drawn")

    harness.settle(2)
    assert_equal(80 * 80, large.samples, "the idle floor's cells in the end")

    -- A large live floor is drawn as far as it is known and fills in over the next scans.
    local live = new_floor({ state = "active", volume = polygon_volume({ { 0, 0 }, { 40, 0 }, { 40, 40 }, { 0, 40 } }, 0, 2) })
    local live_harness = new_harness({ units = { live } })

    live_harness.scan(1)

    local floor = live_harness.floors()[1]
    local _, first_cells = covered_cells(floor)

    assert_true(first_cells > 0 and first_cells < 80 * 80, "a part of a large live floor")
    live_harness.settle(2)

    local _, all_cells = covered_cells(live_harness.floors()[1])

    assert_equal(80 * 80, all_cells, "the large live floor in the end")
    assert_equal(1, live_harness.floors()[1].rect_count, "rectangles of the large box")
end)

test("a floor without a readable damage volume is left out, and a failing test costs that floor alone", function()
    local cases = {
        { name = "no volume", unit = new_floor({ state = "active", volume = false }) },
        { name = "points refused", unit = new_floor({ state = "active" }), refuse_points = true },
        { name = "two points", unit = new_floor({ state = "active",
            volume = polygon_volume({ { 0, 0 }, { 4, 3 } }, 0, 2) }) },
        { name = "no height", unit = new_floor({ state = "active",
            volume = polygon_volume({ { 0, 0 }, { 4, 0 }, { 4, 3 } }, 0, 0) }) },
        { name = "too wide", unit = new_floor({ state = "active",
            volume = polygon_volume({ { 0, 0 }, { 200, 0 }, { 200, 3 }, { 0, 3 } }, 0, 2) }) },
        { name = "far away", unit = new_floor({ state = "active",
            volume = polygon_volume({ { 5000, 0 }, { 5004, 0 }, { 5004, 3 }, { 5000, 3 } }, 0, 2) }) },
    }

    for _, case in ipairs(cases) do
        if case.refuse_points then
            case.unit.volume.refuses_points = true
        end

        local good = new_floor({ state = "active", volume = polygon_volume({ { 20, 0 }, { 22, 0 }, { 22, 2 }, { 20, 2 } }, 0, 2) })
        local harness = new_harness({ units = { case.unit, good }, settings = { debug_mode = true } })

        harness.settle(1)

        local floors, count = harness.floors()

        assert_equal(1, count, case.name .. ": floors drawn")
        assert_true(floors[1] ~= nil and floors[1].rects[1] == 20, case.name .. ": the readable floor")
        assert_equal(0, case.unit.samples, case.name .. ": cells asked of an unreadable floor")

        if case.refuse_points then
            assert_equal(1, #harness.lines_with("[Radar] electric floor volume failed | "), case.name .. ": the failure")
        end
    end

    -- A test the engine refuses switches that floor off for the level, and the others stay.
    local refusing = new_floor({ state = "active" })
    local good = new_floor({ state = "active", volume = polygon_volume({ { 20, 0 }, { 22, 0 }, { 22, 2 }, { 20, 2 } }, 0, 2) })
    local harness = new_harness({ units = { refusing, good }, settings = { debug_mode = true } })

    refusing.volume.refuses = true
    harness.settle(1)
    harness.scan(2)
    assert_equal(1, select(2, harness.floors()), "floors drawn beside a refused one")
    assert_equal(1, refusing.samples, "tests asked of a refusing floor")
    assert_equal(1, #harness.lines_with("[Radar] electric floor footprint failed | "), "the failure")
end)

test("the setting off drops the floors and reads nothing, and they are read anew once it is on", function()
    local unit = new_floor({ state = "active" })
    local harness = new_harness({ units = { unit } })

    harness.scan(1)
    assert_equal(1, select(2, harness.floors()), "floors drawn")

    harness.settings.show_hazard_electric_floors = false
    harness.calls.get_units = 0
    harness.scan(2)
    assert_nil(harness.floors(), "floors drawn with the setting off")
    assert_equal(0, harness.calls.get_units, "units asked for with the setting off")

    harness.settings.show_hazard_electric_floors = true
    harness.scan(3)
    assert_equal(1, select(2, harness.floors()), "floors drawn once the setting is on again")
    assert_equal(2, harness.calls.volume_points, "volumes read")
    assert_equal(96, unit.samples, "cells asked")
end)

test("the floors are read anew when the unit list changes, and a known floor keeps its footprint", function()
    local first = new_floor({ state = "active" })
    local harness = new_harness({ units = { first } })

    harness.scan(1)
    harness.scan(2)
    assert_equal(1, harness.calls.volume_points, "volumes read while nothing changed")
    assert_equal(2, harness.calls.get_components, "components asked for while nothing changed")

    local second = new_floor({ state = "active", volume = polygon_volume({ { 10, 0 }, { 12, 0 }, { 12, 2 }, { 10, 2 } }, 0, 2) })

    harness.add(second)
    harness.scan(3)
    assert_equal(2, harness.calls.volume_points, "volumes read after a unit was added")
    assert_equal(48, first.samples, "a known floor sampled again")
    assert_equal(2, select(2, harness.floors()), "floors drawn")

    -- A floor whose unit is gone is not drawn, and the next scan forgets it.
    harness.alive[first] = nil
    harness.scan(4)
    assert_equal(1, select(2, harness.floors()), "floors drawn after a unit was destroyed")
    harness.scan(5)
    assert_equal(1, select(2, harness.floors()), "floors drawn after the floors were read anew")
    assert_true(harness.floors()[1].unit == second, "the remaining floor")

    -- A unit that is gone while another takes its place in the list, so the count stays, makes the
    -- next scan read the floors anew and find the newcomer.
    local third = new_floor({ state = "active", volume = polygon_volume({ { 30, 0 }, { 32, 0 }, { 32, 2 }, { 30, 2 } }, 0, 2) })

    harness.units[2] = third
    harness.alive[third] = true
    harness.alive[second] = nil
    harness.scan(6)
    harness.scan(7)
    assert_equal(1, select(2, harness.floors()), "floors drawn after a unit took a destroyed one's place")
    assert_true(harness.floors()[1].unit == third, "the newcomer")

    -- A footprint still being sampled is not asked further once its unit is gone.
    local large = new_floor({ volume = polygon_volume({ { 0, 0 }, { 40, 0 }, { 40, 40 }, { 0, 40 } }, 0, 2) })
    local large_harness = new_harness({ units = { large } })

    large_harness.scan(1)

    local sampled = large.samples

    assert_true(sampled > 0 and sampled < 80 * 80, "a part of the large footprint")
    large_harness.alive[large] = nil
    large_harness.scan(2)
    assert_equal(sampled, large.samples, "cells asked of a destroyed unit")
end)

test("a resting scan creates nothing", function()
    local units = {
        new_floor({ state = "active" }),
        new_floor({ state = "charging", volume = polygon_volume({ { 10, 0 }, { 14, 0 }, { 14, 3 }, { 10, 3 } }, 0, 2) }),
        new_floor({ volume = polygon_volume({ { 20, 0 }, { 24, 0 }, { 24, 3 }, { 20, 3 } }, 0, 2) }),
    }
    local harness = new_harness({ units = units, quiet = true })

    harness.settle(1)

    local t = 2
    local created = created_kilobytes(200, function()
        t = t + 0.1
        harness.scan(t)
    end)

    assert_equal(2, select(2, harness.floors()), "floors drawn")
    assert_true(created < 0.5, "resting scans created " .. created .. " KB")
end)

test("a failing scan drops what it held, rests five seconds and tries again", function()
    local unit = new_floor({ state = "active" })
    local harness = new_harness({ units = { unit }, settings = { debug_mode = true } })

    harness.scan(1)
    assert_equal(1, select(2, harness.floors()), "floors drawn")

    harness.fail_get_units = "units refused"
    harness.scan(2)
    assert_nil(harness.floors(), "floors drawn after a failure")
    assert_equal(1, #harness.lines_with("[Radar] electric floor scan failed | "), "the failure")

    harness.fail_get_units = nil
    harness.calls.get_units = 0
    harness.scan(6.9)
    assert_equal(0, harness.calls.get_units, "units asked for while resting")
    harness.scan(7)
    assert_equal(1, select(2, harness.floors()), "floors drawn after the rest")
end)

test("the mission reset and disabling the mod clear everything, and the disable handler is chained", function()
    local unit = new_floor({ state = "active" })
    local harness = new_harness({ units = { unit } })

    harness.scan(1)
    harness.env._reset_electric_floor_state()
    assert_nil(harness.floors(), "floors drawn after the mission reset")
    harness.scan(2)
    assert_equal(2, harness.calls.volume_points, "volumes read after the mission reset")

    harness.mod.on_disabled("reason")
    assert_nil(harness.floors(), "floors drawn after the mod was disabled")
    assert_equal(1, #harness.previous_on_disabled, "the previous disable handler")
    assert_equal("reason", harness.previous_on_disabled[1][1], "the previous handler's argument")
end)

test("debug logs write each floor, its footprint and each state change with its damage volume", function()
    local unit = new_floor({ state = "active" })
    local bare = new_floor({ damage = false, volume = polygon_volume({ { 10, 0 }, { 12, 0 }, { 12, 2 }, { 10, 2 } }, 0, 2) })
    local harness = new_harness({ units = { unit, bare }, settings = { debug_mode = true } })

    harness.scan(1)
    assert_equal(1, #harness.lines_with("[Radar] electric floor | id=1 readable=true x=0.0..4.0 y=0.0..3.0 z=10.0 t=1.00"),
        "the floor's line")
    assert_equal(1, #harness.lines_with("[Radar] electric floor footprint | id=1 cells=48 rectangles=1 samples=48"),
        "the footprint's line")
    assert_equal(1, #harness.lines_with("[Radar] electric floor state | id=1 state=active damage=true t=1.00"),
        "the state's line")
    assert_equal(1, #harness.lines_with("[Radar] electric floor state | id=2 state=idle damage=none t=1.00"),
        "the state's line of a floor without a damage volume")

    unit.floor._state = "idle"
    unit.damage.is_enabled = false
    harness.scan(2)
    harness.scan(3)
    assert_equal(1, #harness.lines_with("[Radar] electric floor state | id=1 state=idle damage=false t=2.00"),
        "the changed state's line")
    assert_equal(3, #harness.lines_with("[Radar] electric floor state | "), "state lines")

    local quiet = new_harness({ units = { new_floor({ state = "active" }) } })

    quiet.scan(1)
    assert_equal(0, #quiet.lines, "lines without debug mode")
end)

-- ------------------------------------------------------------------------------------------
-- The hazard layer
-- ------------------------------------------------------------------------------------------

--- A rectangle source as the modules hand them to the layer; one rectangle of a family at a height.
local function fake_patch(family, x0, y0, x1, y1, z, faint)
    return {
        family = family,
        faint = faint == true,
        rects = { x0, y0, x1, y1, z },
        rect_count = 1,
        min_x = x0,
        max_x = x1,
        min_y = y0,
        max_y = y1,
        min_z = z,
        max_z = z,
    }
end

--- Loads the real layer and clipper against recording engine stand-ins, handed the given sources.
-- The fake `Color` stamps the frame it was made in, and the fake `Gui.triangle` refuses a colour
-- from another frame.
-- tab: sources `zones`, `floors` and `patches` lists, or `floors_from` for a module's own
local function new_renderer(sources)
    local harness = { emitted = {}, frame = 0, settings = {} }
    local mod = {}
    local previous = { get_mod = rawget(_G, "get_mod"), Gui = rawget(_G, "Gui"), Vector3 = rawget(_G, "Vector3"),
        Color = rawget(_G, "Color"), require = rawget(_G, "require") }

    local function list(name)
        local value = sources[name]

        if value == nil or #value == 0 then
            return nil, nil
        end

        return value, #value
    end

    function mod:get(id)
        return harness.settings[id]
    end

    function mod:info() end

    function mod:is_overview_mode_active()
        return false
    end

    function mod:get_radar_color(_, fallback)
        return fallback
    end

    function mod:radar_profiler_value() end

    function mod:radar_projection_forward()
        return nil, nil
    end

    function mod:io_dofile(path)
        return assert(loadfile(path .. ".lua"))()
    end

    function mod:get_pox_gas_patches()
        return list("zones")
    end

    function mod:get_hazard_patches()
        return list("patches")
    end

    function mod:get_electric_floor_patches()
        if sources.floors_from then
            return sources.floors_from()
        end

        return list("floors")
    end

    rawset(_G, "get_mod", function()
        return mod
    end)
    rawset(_G, "require", function(name)
        assert(name == "scripts/managers/ui/ui_renderer", "unexpected require of " .. tostring(name))

        return { draw_texture = function() end }
    end)
    rawset(_G, "Vector3", function(x, _, z)
        return { x, z }
    end)
    rawset(_G, "Color", function(a, r, g, b)
        return { a, r, g, b, frame = harness.frame }
    end)
    rawset(_G, "Gui", {
        triangle = function(_, a, b, c, layer, color)
            assert(color.frame == harness.frame, "a colour from another frame was drawn")
            harness.emitted[#harness.emitted + 1] = { color = color, layer = layer }
        end,
    })

    harness.renderer = assert(loadfile(RENDERER_PATH))()

    for name, value in pairs(previous) do
        rawset(_G, name, value)
    end

    local ui_renderer = { gui = {}, scale = 1, render_settings = { start_layer = 100 } }

    --- Draws one frame for a player standing at a place and returns the colours drawn, in order.
    function harness.draw(player)
        harness.frame = harness.frame + 1
        harness.emitted = {}
        harness.renderer.draw(ui_renderer, harness.frame, player, {}, 400, 300, 100, 20, 2, "circle", 1)

        return harness.emitted
    end

    return harness
end

local function same_color(color, expected)
    return color[1] == expected[1] and color[2] == expected[2] and color[3] == expected[3] and color[4] == expected[4]
end

local function faint(color)
    return { math.floor(color[1] * FAINT_OPACITY + 0.5), color[2], color[3], color[4] }
end

--- The order the colours of the triangles first appear in, named.
local function color_order(emitted, names)
    local order = {}

    for _, triangle in ipairs(emitted) do
        for _, entry in ipairs(names) do
            if same_color(triangle.color, entry[1]) and order[#order] ~= entry[2] then
                order[#order + 1] = entry[2]
            end
        end
    end

    return table.concat(order, ",")
end

test("the layer draws live floors in their colour, over the Pox Gas zones and under the patches", function()
    local player = { x = 1, y = 1, z = 0 }
    local renderer = new_renderer({
        zones = { fake_patch(5, -4, -4, 4, 4, 0) },
        floors = { fake_patch(ELECTRIC_FAMILY, -2, -2, 2, 2, 0) },
        patches = { fake_patch(1, -1, -1, 1, 1, 0) },
    })

    assert_equal(true, renderer.renderer.is_active(), "the layer with every source")

    local emitted = renderer.draw(player)

    assert_equal(6, #emitted, "triangles of three rectangles")
    emitted = renderer.draw(player)
    assert_equal(6, #emitted, "triangles of three rectangles in the next frame")
    assert_equal("zone,floor,patch", color_order(emitted, {
        { POX_GAS_COLOR, "zone" },
        { FLOOR_COLOR, "floor" },
        { FIRE_COLOR, "patch" },
    }), "the draw order")

    -- A floor alone keeps the layer active, and one that charges is faint on every floor.
    local alone = new_renderer({ floors = { fake_patch(ELECTRIC_FAMILY, -2, -2, 2, 2, 0, true) } })

    assert_equal(true, alone.renderer.is_active(), "the layer with a floor alone")
    emitted = alone.draw(player)
    assert_equal(2, #emitted, "triangles of a charging floor")
    assert_true(same_color(emitted[1].color, faint(FLOOR_COLOR)), "a charging floor not faint")

    -- A live floor on another floor is faint, and beyond the floor ranges not drawn.
    local above = new_renderer({ floors = { fake_patch(ELECTRIC_FAMILY, -2, -2, 2, 2, 5) } })

    assert_true(same_color(above.draw(player)[1].color, faint(FLOOR_COLOR)), "a floor 5 m up in full")

    local far = new_renderer({ floors = { fake_patch(ELECTRIC_FAMILY, -2, -2, 2, 2, 20) } })

    assert_equal(0, #far.draw(player), "a floor beyond the floor range")
    assert_equal(false, new_renderer({}).renderer.is_active(), "the layer without a source")
end)

test("the module's live floors reach the radar in their colour", function()
    local unit = new_floor({ state = "charging" })
    local module = new_harness({ units = { unit } })
    local renderer = new_renderer({
        floors_from = function()
            return module.mod:get_electric_floor_patches()
        end,
    })
    local player = { x = 2, y = 1.5, z = 10 }

    module.scan(1)

    local emitted = renderer.draw(player)

    assert_equal(2, #emitted, "triangles of the charging floor")
    assert_true(same_color(emitted[1].color, faint(FLOOR_COLOR)), "the charging floor's colour")

    unit.floor._state = "active"
    module.scan(2)
    emitted = renderer.draw(player)
    assert_true(same_color(emitted[1].color, FLOOR_COLOR), "the active floor's colour")

    unit.floor._state = "idle"
    module.scan(3)
    assert_equal(0, #renderer.draw(player), "triangles of a floor whose power is off")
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
