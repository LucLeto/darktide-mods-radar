-- Pox Gas on the radar: the mission's gas zones as floor blocks, and the hazard indicator.
-- Installs the real Pox Gas module into a fake shared environment with a fake mutator manager,
-- component system, fog components and gas volumes. Its zones are drawn with the real patch
-- renderer and triangle clipper against a recording GUI, and its indicator state with the real
-- indicator against a recording UI renderer.

local POX_GAS_PATH = "Radar/scripts/mods/Radar/Radar_pox_gas.lua"
local RENDERER_PATH = "Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua"
local INDICATOR_PATH = "Radar/scripts/mods/Radar/ui/Radar_pox_gas_indicator.lua"

-- The game's warning time, and the cells the module may sample in one scan; the row that reaches
-- a budget is finished first.
local WARNING_DURATION = 8.5
local IDLE_SAMPLE_BUDGET = 256
local NEEDED_SAMPLE_BUDGET = 1024

-- The indicator states, and the family a zone is coloured by.
local SAFE, POTENTIAL, IMMINENT, ACTIVE = 1, 2, 3, 4
local POX_GAS_FAMILY = 5

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the tests that count what
-- a scan or a draw creates do not count compiled traces.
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

--- The game's component class, reduced to the data read the module uses.
-- Instances keep the game's private fields (`_volume_enabled`, `_low_gas_created`, `_fade_time`)
-- as plain fields, as the game's components do.
local Component = {}

Component.__index = Component

function Component:get_data(_, field)
    return self.data[field]
end

local function new_component(name, data)
    return setmetatable({ name = name, data = data or {} }, Component)
end

--- A gas volume as the engine answers for it; a box, narrowed by `inside(x, y)` where given.
local function box_volume(x0, y0, x1, y1, bottom, top, inside)
    return {
        x0 = x0,
        y0 = y0,
        x1 = x1,
        y1 = y1,
        bottom = bottom,
        top = top,
        inside = inside,
        height = top - bottom,
        points = {
            { x = x0, y = y0, z = bottom },
            { x = x1, y = y0, z = bottom },
            { x = x1, y = y1, z = bottom },
            { x = x0, y = y1, z = bottom },
        },
    }
end

--- Whether a point lies in a volume, as the fake engine answers.
local function volume_holds(volume, x, y, z)
    return x >= volume.x0 and x <= volume.x1 and y >= volume.y0 and y <= volume.y1
        and z >= volume.bottom and z <= volume.top
        and (volume.inside == nil or volume.inside(x, y) == true)
end

--- Builds a fog unit with its fog component and, unless told otherwise, a `BuffVolume` and a volume.
-- ?tab: options `section`, `id` (false for a fog without one), `position`, `volume` (false for
-- none) and `buff_volume` (false for none, "inverse" for an inverted one)
local function new_fog(options)
    options = options or {}

    local data = { section = options.section or 1, id = options.id or 1 }

    if options.id == false then
        data.id = nil
    end

    local fog = new_component("ToxicGasFog", data)
    local unit = {
        position = options.position or { x = 0, y = 0, z = 0 },
        components = { fog },
        fog = fog,
        samples = 0,
    }

    if options.volume ~= false then
        unit.volume = options.volume or box_volume(0, 0, 10, 10, -1, 3)
    end

    if options.buff_volume ~= false then
        unit.components[#unit.components + 1] = new_component("BuffVolume", {
            buff_template_name = "in_toxic_gas",
            affected_side_name = "both",
            inverse = options.buff_volume == "inverse",
        })
    end

    return unit
end

--- What the game does to a cloud; its low gas, its harmful gas, which leaves the low gas flag as
-- it is, and the end of both.
local function warn(unit)
    unit.fog._low_gas_created = true
end

local function activate(unit)
    unit.fog._volume_enabled = true
end

local function switch_off(unit)
    unit.fog._volume_enabled = false
    unit.fog._low_gas_created = false
    unit.fog._fade_time = nil
end

--- A Radar player standing at a place.
local function player_at(x, y, z)
    return { usable = true, position = { x = x, y = y, z = z } }
end

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `settings`, `mutators` (names of the mission's mutators; Pox Gas by default),
-- `fogs`, `player` (far from every volume by default) and `quiet` (engine stand-ins that create
-- nothing)
local function new_harness(options)
    options = options or {}

    local settings = options.settings or {}
    local calls = { get = 0, get_units = 0, get_components = 0, samples = 0, cell_samples = 0, volume_points = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        lines = {},
        clock = { t = 0 },
        fogs = options.fogs or {},
        alive = {},
        player = options.player or player_at(-500, -500, 0),
        sampled = nil,
        previous_on_disabled = {},
    }
    local mod = {}
    local mutators = {}

    for _, name in ipairs(options.mutators or { "mutator_toxic_gas_volumes" }) do
        mutators[name] = {}
    end

    harness.mutator = mutators.mutator_toxic_gas_volumes
    harness.mutator_manager = {
        _mutators = mutators,
        mutator = function(self, name)
            return self._mutators[name]
        end,
    }

    for _, unit in ipairs(harness.fogs) do
        harness.alive[unit] = true
    end

    function mod:get(setting_id)
        calls.get = calls.get + 1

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

            assert(name == "ToxicGasFog", "the units of another component were asked for")

            return harness.fogs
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
        Managers = { state = { mutator = harness.mutator_manager } },
        Vector3 = options.quiet and function(x, y, z)
            shared_point.x, shared_point.y, shared_point.z = x, y, z

            return shared_point
        end or function(x, y, z)
            return { x = x, y = y, z = z }
        end,
        Unit = {
            has_volume = function(unit, name)
                return name == "volume" and unit.volume ~= nil
            end,
            volume_points = function(unit, name)
                assert(name == "volume", "another volume was asked for")
                calls.volume_points = calls.volume_points + 1

                if unit.volume.refuses_points then
                    error("volume points refused")
                end

                return unit.volume.points
            end,
            volume_height = function(unit, name)
                assert(name == "volume", "another volume was asked for")

                return unit.volume.height
            end,
            is_point_inside_volume = function(unit, name, point)
                local volume = unit.volume

                assert(name == "volume", "another volume was asked for")
                calls.samples = calls.samples + 1
                unit.samples = unit.samples + 1

                -- A footprint asks at cell centres; the players of these tests never stand on one.
                if point.x % 1 == 0.5 and point.y % 1 == 0.5 then
                    calls.cell_samples = calls.cell_samples + 1
                end

                if harness.sampled then
                    harness.sampled[#harness.sampled + 1] = { unit = unit, x = point.x, y = point.y, z = point.z }
                end

                if volume.refuses then
                    error("volume test refused")
                end

                return volume_holds(volume, point.x, point.y, point.z)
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

    env._safe_unit_position = function(unit)
        if not (unit and harness.alive[unit]) then
            return nil
        end

        return unit.position
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    env._radar_player = function()
        return harness.player
    end

    assert(loadfile(POX_GAS_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Runs one droppable scan, at a gameplay time where one is given.
    function harness.scan(t)
        if t then
            harness.clock.t = t
        end

        env._scan_pox_gas()
    end

    --- Scans until a scan samples no cell, for footprints that take several scans.
    function harness.settle(t)
        for _ = 1, 400 do
            local before = calls.cell_samples

            harness.scan(t)

            if calls.cell_samples == before then
                return
            end
        end

        error("the footprints never finished", 2)
    end

    function harness.zones()
        return mod:get_pox_gas_patches()
    end

    function harness.indicator()
        return mod:get_pox_gas_indicator()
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

--- The cells a zone's rectangles cover, as a count per `column:row`, and each cell's height.
-- Raises for a rectangle that is off the metre grid or holds no cell.
local function zone_cells(zone)
    local cells = {}
    local heights = {}
    local total = 0

    for r = 0, zone.rect_count * 5 - 5, 5 do
        local rects = zone.rects
        local x0, y0, x1, y1, z = rects[r + 1], rects[r + 2], rects[r + 3], rects[r + 4], rects[r + 5]

        assert_true(x0 % 1 == 0 and y0 % 1 == 0 and x1 % 1 == 0 and y1 % 1 == 0, "a rectangle is off the metre grid")
        assert_true(x1 > x0 and y1 > y0, "a rectangle holds no cell")

        for col = x0, x1 - 1 do
            for row = y0, y1 - 1 do
                local key = col .. ":" .. row

                cells[key] = (cells[key] or 0) + 1
                heights[key] = z
                total = total + 1
            end
        end
    end

    return cells, total, heights
end

--- The cells whose centre lies in a fog's volume at the middle of its height, by `column:row`.
local function fog_cells(unit, cells)
    cells = cells or {}

    local volume = unit.volume
    local z = (volume.bottom + volume.top) * 0.5

    for col = math.floor(volume.x0) - 2, math.ceil(volume.x1) + 2 do
        for row = math.floor(volume.y0) - 2, math.ceil(volume.y1) + 2 do
            if volume_holds(volume, col + 0.5, row + 0.5, z) then
                cells[col .. ":" .. row] = true
            end
        end
    end

    return cells
end

--- Raises unless a zone covers exactly the given cells, each of them once.
local function assert_covers(expected, zone, label)
    local cells, total = zone_cells(zone)
    local wanted = 0

    for key in pairs(expected) do
        wanted = wanted + 1
        assert_equal(1, cells[key] or 0, label .. ": times cell " .. key .. " is covered")
    end

    assert_equal(wanted, total, label .. ": cells covered")
end

--- A zone's rectangles as sorted `x0,y0,x1,y1@z` texts.
local function rect_texts(zone)
    local texts = {}

    for r = 0, zone.rect_count * 5 - 5, 5 do
        local rects = zone.rects

        texts[#texts + 1] = string.format("%g,%g,%g,%g@%g", rects[r + 1], rects[r + 2], rects[r + 3], rects[r + 4],
            rects[r + 5])
    end

    table.sort(texts)

    return table.concat(texts, " ")
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- The scope gate and the two options
-- ------------------------------------------------------------------------------------------

test("outside a Pox Gas mission nothing is read, the Twins' and Expedition gas included", function()
    for _, mutators in ipairs({ {}, { "mutator_toxic_gas_twins" }, { "mutator_add_resistance" } }) do
        local fog = new_fog()
        local harness = new_harness({ mutators = mutators, fogs = { fog }, player = player_at(5, 5, 0) })

        activate(fog)
        harness.scan(1)
        harness.scan(2)

        assert_equal(0, harness.calls.get_units, "the component system was asked")
        assert_equal(0, harness.calls.get, "a setting was read before the gate")
        assert_equal(0, harness.calls.samples, "a volume was sampled")
        assert_nil(harness.zones(), "zones were reported")
        assert_nil(harness.indicator(), "an indicator state was reported")
    end

    local harness = new_harness({ fogs = { new_fog() } })

    harness.env.Managers.state.mutator = nil
    harness.scan(1)
    assert_equal(0, harness.calls.get_units, "the component system was asked without a mutator manager")
    assert_nil(harness.indicator(), "an indicator state without a mutator manager")
end)

test("a Pox Gas combination is in scope through the same mutator", function()
    local fog = new_fog()
    local harness = new_harness({
        mutators = { "mutator_toxic_gas_volumes", "mutator_cultist_grenadier" },
        fogs = { fog },
    })

    activate(fog)
    harness.settle(1)

    local zones, count = harness.zones()

    assert_equal(2, count, "zones of a combination")
    assert_equal(1, zones[2].rect_count, "rectangles of the active zone")
    assert_equal(SAFE, (harness.indicator()), "the indicator of a combination")
end)

test("with both options off nothing of the game is read, and what was held is dropped", function()
    local fog = new_fog()
    local settings = { show_pox_gas_floor = false, show_pox_gas_indicator = false }
    local harness = new_harness({ settings = settings, fogs = { fog } })

    activate(fog)
    harness.scan(1)
    assert_equal(0, harness.calls.get_units, "the component system was asked with both options off")
    assert_equal(2, harness.calls.get, "settings read with both options off")
    assert_nil(harness.zones(), "zones with both options off")
    assert_nil(harness.indicator(), "an indicator state with both options off")

    -- An option that was never set counts as on.
    settings.show_pox_gas_floor = nil
    settings.show_pox_gas_indicator = nil
    harness.settle(2)
    assert_equal(1, harness.zones()[2].rect_count, "rectangles of the active zone")
    assert_equal(SAFE, (harness.indicator()), "the indicator state")
    assert_equal(1, harness.calls.volume_points, "volumes read by the first discovery")

    settings.show_pox_gas_floor = false
    settings.show_pox_gas_indicator = false
    harness.scan(3)
    assert_nil(harness.zones(), "zones were kept with both options off")
    assert_nil(harness.indicator(), "the indicator state was kept with both options off")

    -- Switched on again, the mission is read anew.
    settings.show_pox_gas_floor = true
    settings.show_pox_gas_indicator = true
    harness.settle(4)
    assert_equal(2, harness.calls.volume_points, "the volume was not read anew after the state was dropped")
    assert_equal(1, harness.zones()[2].rect_count, "rectangles of the active zone after the options returned")

    -- A mission whose Pox Gas ends drops the state as well.
    harness.mutator_manager._mutators = {}
    harness.scan(5)
    assert_nil(harness.zones(), "zones were kept without the mutator")
    assert_nil(harness.indicator(), "the indicator state was kept without the mutator")
end)

test("without a usable component system nothing is held", function()
    for _, case in ipairs({ "no component system", "no unit list", "no component list" }) do
        local fog = new_fog()
        local harness = new_harness({ fogs = { fog }, player = player_at(5, 5, 0) })
        local system = harness.component_system

        activate(fog)
        harness.settle(1)
        assert_equal(ACTIVE, (harness.indicator()), case .. ": the state before the system went")

        if case == "no unit list" then
            harness.component_system = { get_components = system.get_components }
        elseif case == "no component list" then
            harness.component_system = { get_units_from_component_name = system.get_units_from_component_name }
        else
            harness.component_system = nil
        end

        harness.scan(2)
        assert_nil(harness.zones(), case .. ": zones were kept")
        assert_nil(harness.indicator(), case .. ": the indicator state was kept")

        harness.component_system = system
        harness.settle(3)
        assert_equal(ACTIVE, (harness.indicator()), case .. ": the state once the system is back")
        assert_equal(1, harness.zones()[2].rect_count, case .. ": the zone once the system is back")
    end
end)

test("each option works without the other", function()
    local fog = new_fog()
    local settings = { show_pox_gas_indicator = false }
    local harness = new_harness({ settings = settings, fogs = { fog }, player = player_at(3.3, 4.7, 0) })

    -- The zones alone; the player is never tested.
    activate(fog)
    harness.sampled = {}
    harness.scan(1)
    harness.scan(2)
    assert_equal(100, harness.calls.samples, "cells sampled with the indicator off")

    for _, sample in ipairs(harness.sampled) do
        assert_true(sample.x % 1 == 0.5 and sample.y % 1 == 0.5, "the player was tested with the indicator off")
    end

    assert_nil(harness.indicator(), "an indicator state with the indicator off")
    assert_equal(1, harness.zones()[2].rect_count, "rectangles of the active zone with the indicator off")

    -- The indicator alone; the zones are emptied, and a scan asks the player's place and no more.
    settings.show_pox_gas_indicator = true
    settings.show_pox_gas_floor = false
    harness.scan(3)
    assert_nil(harness.zones(), "zones with the floor option off")
    assert_equal(ACTIVE, (harness.indicator()), "the indicator state with the floor option off")
    assert_equal(101, harness.calls.samples, "samples of a scan with the floor option off")

    -- The zones return from the footprint already known.
    settings.show_pox_gas_floor = true
    harness.scan(4)
    assert_equal(102, harness.calls.samples, "a known footprint was sampled again")
    assert_equal(1, harness.zones()[2].rect_count, "rectangles of the active zone after the floor option returned")

    -- The indicator switched off while it shows is gone with the next scan, which tests no player.
    settings.show_pox_gas_indicator = false
    harness.scan(5)
    assert_nil(harness.indicator(), "the indicator state was kept after the indicator was switched off")
    assert_equal(102, harness.calls.samples, "the player was tested after the indicator was switched off")
    assert_equal(1, harness.zones()[2].rect_count, "rectangles of the active zone after the indicator was switched off")

    -- With the floor option off from the start no footprint is sampled until it is switched on.
    local late_fog = new_fog()
    local late = new_harness({ settings = { show_pox_gas_floor = false }, fogs = { late_fog },
        player = player_at(3.3, 4.7, 0) })

    warn(late_fog)
    late.scan(1)
    late.scan(2)
    assert_equal(2, late.calls.samples, "a footprint was sampled with the floor option off")
    assert_nil(late.zones(), "zones with the floor option off from the start")
    assert_equal(IMMINENT, (late.indicator()), "the indicator state with the floor option off from the start")

    late.settings.show_pox_gas_floor = true
    late.scan(3)
    assert_equal(1, late.zones()[1].rect_count, "the warning zone once the floor option is on")
end)

-- ------------------------------------------------------------------------------------------
-- Discovery
-- ------------------------------------------------------------------------------------------

test("the clouds are discovered once and again when the fog units change, keeping what is known", function()
    local first = new_fog({ volume = box_volume(0, 0, 10, 10, 0, 2) })
    local second = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    local harness = new_harness({ fogs = { first }, player = player_at(5, 5, 0) })

    warn(first)
    harness.scan(10)
    harness.scan(10.25)
    assert_equal(2, harness.calls.get_units, "the fog units are asked for on every scan")
    assert_equal(1, harness.calls.volume_points, "a volume was read again without a change")
    assert_equal(102, first.samples, "samples of the footprint and of two player tests")

    -- A second fog unit; the first cloud keeps its footprint and the time its warning was first seen.
    harness.fogs[2] = second
    harness.alive[second] = true
    activate(second)
    harness.scan(12)
    assert_equal(2, harness.calls.volume_points, "volumes read after a unit was added")
    assert_equal(103, first.samples, "the first cloud's footprint was sampled again")
    assert_equal(100, second.samples, "cells of the new cloud")

    local state, remaining = harness.indicator()
    local zones = harness.zones()

    assert_equal(IMMINENT, state, "the indicator state after the rediscovery")
    assert_near(10 + WARNING_DURATION - 12, remaining, 1e-9, "the warning's first sight after the rediscovery")
    assert_equal("0,0,10,10@0", rect_texts(zones[1]), "the warning zone after the rediscovery")
    assert_equal("20,0,30,10@0", rect_texts(zones[2]), "the active zone after the rediscovery")

    -- Another component system with the same units reads no volume again either.
    local system = harness.component_system

    harness.component_system = {
        get_units_from_component_name = system.get_units_from_component_name,
        get_components = system.get_components,
    }
    harness.scan(12.25)
    assert_equal(2, harness.calls.volume_points, "a known cloud's volume was read again")
    assert_equal("0,0,10,10@0", rect_texts(harness.zones()[1]), "the warning zone with another component system")

    -- Another component system with as many units, but other ones, is read anew.
    local third = new_fog({ id = 3, volume = box_volume(40, 0, 50, 10, 0, 2) })
    local fourth = new_fog({ id = 4, volume = box_volume(60, 0, 70, 10, 0, 2) })
    local other_fogs = { third, fourth }

    harness.alive[third] = true
    harness.alive[fourth] = true
    activate(third)
    harness.component_system = {
        get_units_from_component_name = function()
            return other_fogs
        end,
        get_components = system.get_components,
    }
    harness.settle(13)
    assert_equal(4, harness.calls.volume_points, "volumes read of another system's units")
    assert_equal(0, harness.zones()[1].rect_count, "the warning zone kept a cloud of the system before")
    assert_equal("40,0,50,10@0", rect_texts(harness.zones()[2]), "the active zone of another system's units")
end)

test("a unit with several fog components is read through its last", function()
    local fog = new_fog()
    local last = new_component("ToxicGasFog", { section = 3, id = 9 })
    local harness = new_harness({ fogs = { fog } })

    table.insert(fog.components, 2, last)
    activate(fog)
    harness.settle(1)
    assert_nil(harness.zones(), "the flag of a fog component that is not the last was read")

    last._low_gas_created = true
    harness.scan(2)
    assert_equal(1, harness.zones()[1].rect_count, "the warning zone of the last fog component")

    -- A unit that gets another fog component is read through that one from the next discovery on.
    local newest = new_component("ToxicGasFog", { section = 3, id = 10 })
    local other = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })

    fog.components[#fog.components + 1] = newest
    harness.fogs[2] = other
    harness.alive[other] = true
    harness.settle(3)
    assert_nil(harness.zones(), "the flag of a fog component that is no longer the last was read")

    newest._volume_enabled = true
    harness.settle(4)
    assert_equal(1, harness.zones()[2].rect_count, "the active zone of the newest fog component")
end)

test("a fog that cannot hurt or cannot be read is left out of both parts", function()
    local function with(change)
        local volume = box_volume(0, 0, 10, 10, -1, 3)

        change(volume)

        return volume
    end

    local cases = {
        { name = "no BuffVolume", options = { buff_volume = false }, corners = 0 },
        { name = "an inverted BuffVolume", options = { buff_volume = "inverse" }, corners = 0 },
        { name = "no volume", options = { volume = false }, corners = 0 },
        { name = "two corners", options = { volume = with(function(volume)
            volume.points = { volume.points[1], volume.points[3] }
        end) } },
        { name = "no height", options = { volume = with(function(volume)
            volume.height = 0
        end) } },
        { name = "a negative height", options = { volume = with(function(volume)
            volume.height = -2
        end) } },
        { name = "an endless height", options = { volume = with(function(volume)
            volume.height = math.huge
        end) } },
        { name = "a height that is no number", options = { volume = with(function(volume)
            volume.height = "tall"
        end) } },
        { name = "a height given as text", options = { volume = with(function(volume)
            volume.height = "4"
        end) } },
        { name = "256 m wide", options = { volume = box_volume(0, 0, 256, 10, -1, 3) } },
        { name = "256 m deep", options = { volume = box_volume(0, 0, 10, 256, -1, 3) } },
        { name = "beyond 4000 m in x", options = { volume = box_volume(3995, 0, 4000.5, 10, -1, 3) }, x = 3998 },
        { name = "beyond -4000 m in x", options = { volume = box_volume(-4000.5, 0, -3995, 10, -1, 3) }, x = -3998 },
        { name = "beyond 4000 m in y", options = { volume = box_volume(0, 3995, 10, 4000.5, -1, 3) }, y = 3998 },
        { name = "beyond -4000 m in y", options = { volume = box_volume(0, -4000.5, 10, -3995, -1, 3) }, y = -3998 },
        { name = "above 4000 m", options = { volume = box_volume(0, 0, 10, 10, 4001, 4005) }, z = 4003 },
        { name = "below -4000 m", options = { volume = box_volume(0, 0, 10, 10, -4001, -3990) }, z = -3995 },
    }

    -- Each is refused by a check, a volume the unit lacks before its corners are asked for, and
    -- never by an error of the engine.
    for _, case in ipairs(cases) do
        local fog = new_fog(case.options)
        local harness = new_harness({ settings = { debug_mode = true }, fogs = { fog },
            player = player_at(case.x or 5, case.y or 5, case.z or 0) })

        activate(fog)
        harness.scan(1)
        harness.scan(2)
        assert_nil(harness.zones(), case.name .. ": zones")
        assert_equal(SAFE, (harness.indicator()), case.name .. ": the indicator state")
        assert_equal(0, fog.samples, case.name .. ": samples")
        assert_equal(case.corners or 1, harness.calls.volume_points, case.name .. ": times the corners were asked for")
        assert_equal(0, #harness.lines_with(" failed | "), case.name .. ": failures written")
    end

    -- A game without one of the volume functions reads no cloud.
    local fog = new_fog()
    local harness = new_harness({ fogs = { fog }, player = player_at(5, 5, 0) })

    harness.env.Unit.volume_height = nil
    activate(fog)
    harness.scan(1)
    assert_nil(harness.zones(), "zones without a volume function")
    assert_equal(SAFE, (harness.indicator()), "the indicator state without a volume function")

    -- Of several `BuffVolume` components the last one counts, as in the game.
    for _, case in ipairs({ { first = true, last = false, readable = true }, { first = false, last = true } }) do
        local twice = new_fog({ buff_volume = false })

        twice.components[2] = new_component("BuffVolume", { inverse = case.first })
        twice.components[3] = new_component("BuffVolume", { inverse = case.last })

        local both = new_harness({ fogs = { twice }, player = player_at(5, 5, 0) })

        activate(twice)
        both.settle(1)
        assert_equal(case.readable and ACTIVE or SAFE, (both.indicator()), "the state by the last BuffVolume")
    end
end)

test("an engine failure costs that cloud alone", function()
    -- A volume whose corners cannot be read.
    local broken = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2) })
    local sound = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { broken, sound } })

    broken.volume.refuses_points = true
    activate(broken)
    activate(sound)
    harness.settle(1)
    assert_covers(fog_cells(sound), harness.zones()[2], "the zone without the cloud whose corners cannot be read")
    assert_equal(0, broken.samples, "samples of a cloud whose corners cannot be read")
    assert_equal(1, #harness.lines_with("[Radar] pox gas volume failed | "), "lines for the unreadable corners")
    assert_true(harness.lines_with("pox gas volume failed")[1]:find("volume points refused", 1, true) ~= nil,
        "the failure's text")

    -- A volume the engine refuses to test while its footprint is sampled.
    broken = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2) })
    sound = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    harness = new_harness({ settings = { debug_mode = true }, fogs = { broken, sound } })
    broken.volume.refuses = true
    activate(broken)
    activate(sound)
    harness.settle(1)
    harness.scan(2)
    assert_equal(1, broken.samples, "a cloud whose test failed was asked again")
    assert_covers(fog_cells(sound), harness.zones()[2], "the zone without the cloud whose test failed")
    assert_equal(1, #harness.lines_with("[Radar] pox gas footprint failed | "), "lines for the failed footprint")

    -- A volume the engine refuses to test for the player; the cloud leaves its zone on the next scan.
    broken = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2) })
    harness = new_harness({ settings = { debug_mode = true }, fogs = { broken }, player = player_at(5, 5, 0) })
    activate(broken)
    harness.scan(1)
    assert_equal(ACTIVE, (harness.indicator()), "the state before the failure")
    assert_equal(1, harness.zones()[2].rect_count, "the zone before the failure")

    broken.volume.refuses = true
    harness.scan(2)
    assert_equal(SAFE, (harness.indicator()), "the state after the player's test failed")
    harness.scan(3)
    harness.scan(4)
    assert_nil(harness.zones(), "the zone of a cloud whose test failed")
    assert_equal(102, broken.samples, "a cloud whose test failed was asked again for the player")
    assert_equal(1, #harness.lines_with("[Radar] pox gas exposure failed | "), "lines for the failed player test")
end)

test("a fog unit that dies leaves its zone and the cloud list", function()
    local dying = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2) })
    local staying = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { dying, staying } })

    activate(dying)
    activate(staying)
    harness.settle(1)
    assert_covers(fog_cells(staying, fog_cells(dying)), harness.zones()[2], "the zone of both clouds")
    assert_equal(1, #harness.lines_with("[Radar] pox gas discovery | "), "discoveries before the unit died")

    harness.alive[dying] = nil
    harness.scan(2)
    assert_covers(fog_cells(staying), harness.zones()[2], "the zone without the dead unit's cloud")

    harness.scan(3)

    local discoveries = harness.lines_with("[Radar] pox gas discovery | ")

    assert_equal(2, #discoveries, "discoveries after the unit died")
    assert_equal("[Radar] pox gas discovery | fog_units=2 clouds=1 readable=1", discoveries[2],
        "the discovery without the dead unit")

    harness.scan(4)
    harness.scan(5)
    assert_equal(2, #harness.lines_with("[Radar] pox gas discovery | "), "the discovery ran again without a change")
    assert_covers(fog_cells(staying), harness.zones()[2], "the zone after the rediscovery")

    -- A unit found dead is asked nothing more, in the scan that finds it dead either; neither
    -- for the rest of its footprint nor for the player who stands in it.
    local large = new_fog({ volume = box_volume(0, 0, 40, 40, 0, 2) })

    harness = new_harness({ fogs = { large }, player = player_at(5.2, 5.2, 0) })
    activate(large)
    harness.scan(1)
    assert_equal(1041, large.samples, "cells of half a footprint and the player's test")
    assert_equal(ACTIVE, (harness.indicator()), "the state inside the cloud before its unit died")

    harness.alive[large] = nil
    harness.scan(2)
    assert_equal(SAFE, (harness.indicator()), "the state in the scan that finds the unit dead")
    harness.scan(3)
    assert_equal(1041, large.samples, "a dead unit's volume was asked")
    assert_equal(SAFE, (harness.indicator()), "the state inside a dead unit's volume")
    assert_nil(harness.zones(), "a zone of a dead unit")
end)

-- ------------------------------------------------------------------------------------------
-- Footprints
-- ------------------------------------------------------------------------------------------

test("a footprint holds the cells whose centre lies in the volume, asked at the middle of its height", function()
    local fog = new_fog({ volume = box_volume(0.4, 0.6, 5.3, 3.4, 1, 3) })
    local harness = new_harness({ fogs = { fog } })

    activate(fog)
    harness.sampled = {}
    harness.settle(1)
    assert_equal(10, #harness.sampled, "cells asked")

    for _, sample in ipairs(harness.sampled) do
        assert_true(sample.x % 1 == 0.5 and sample.y % 1 == 0.5, "a cell was not asked at its centre")
        assert_equal(2, sample.z, "the height a cell was asked at")
    end

    assert_equal("0,1,5,3@1", rect_texts(harness.zones()[2]), "the rectangle of a small box")

    -- Left of and below the world's origin.
    local negative = new_fog({ volume = box_volume(-3.6, -2.4, -0.7, -0.2, 0, 2) })

    harness = new_harness({ fogs = { negative } })
    activate(negative)
    harness.settle(1)
    assert_equal("-4,-2,-1,0@0", rect_texts(harness.zones()[2]), "the rectangle of a box at negative coordinates")

    -- A centre on the volume's very edge is asked like any other, and the engine's answer counts.
    local edge = new_fog({ volume = box_volume(0.5, 0.5, 2.5, 1.5, 0, 2) })

    harness = new_harness({ fogs = { edge } })
    activate(edge)
    harness.settle(1)
    assert_equal(6, edge.samples, "cells asked for a box that ends on cell centres")
    assert_equal("0,0,3,2@0", rect_texts(harness.zones()[2]), "the rectangle of a box that ends on cell centres")

    -- A box that starts past a cell's centre leaves that cell unasked, on either axis.
    local inset = new_fog({ volume = box_volume(0.6, 1.7, 5.6, 3.6, 0, 2) })

    harness = new_harness({ fogs = { inset } })
    activate(inset)
    harness.settle(1)
    assert_equal(10, inset.samples, "cells asked for a box that starts past cell centres")
    assert_equal("1,2,6,4@0", rect_texts(harness.zones()[2]), "the rectangle of a box that starts past cell centres")
end)

test("a volume that is no box gives the cells the engine counts inside", function()
    local triangle = new_fog({ volume = box_volume(0, 0, 6, 6, 0, 2, function(x, y)
        return x + y <= 6
    end) })
    local harness = new_harness({ fogs = { triangle } })

    activate(triangle)
    harness.settle(1)

    local zone = harness.zones()[2]

    assert_covers(fog_cells(triangle), zone, "a triangle")
    assert_equal(21, select(2, zone_cells(zone)), "cells of the triangle")
    assert_equal(6, zone.rect_count, "rectangles of the triangle, one per row")
    assert_equal(36, triangle.samples, "cells asked for the triangle")

    -- A ring; the rows through its hole hold two runs each.
    local ring = new_fog({ volume = box_volume(0, 0, 6, 6, 0, 2, function(x, y)
        return not (x >= 2 and x <= 4 and y >= 2 and y <= 4)
    end) })

    harness = new_harness({ fogs = { ring } })
    activate(ring)
    harness.settle(1)
    assert_covers(fog_cells(ring), harness.zones()[2], "a ring")
    assert_equal("0,0,6,2@0 0,2,2,4@0 0,4,6,6@0 4,2,6,4@0", rect_texts(harness.zones()[2]), "rectangles of the ring")
end)

test("a footprint is sampled a budget of cells per scan, without asking a cell twice", function()
    -- A cloud whose gas is off; 40 by 40 cells at 256 a scan, the row that reaches the budget finished.
    local idle = new_fog({ volume = box_volume(0, 0, 40, 40, 0, 2) })
    local harness = new_harness({ fogs = { idle } })
    local before = 0

    for scan, expected in ipairs({ 280, 560, 840, 1120, 1400, 1600, 1600, 1600 }) do
        harness.scan(scan)
        assert_equal(expected, idle.samples, "cells asked after scan " .. scan)
        assert_true(idle.samples - before < IDLE_SAMPLE_BUDGET + 40, "scan " .. scan .. " went past its budget")
        before = idle.samples
    end

    assert_nil(harness.zones(), "a zone of a cloud whose gas is off")

    -- The same cloud while it warns takes the larger budget, and its zone appears once it is whole.
    local needed = new_fog({ volume = box_volume(0, 0, 40, 40, 0, 2) })

    harness = new_harness({ fogs = { needed } })
    warn(needed)
    harness.scan(1)
    assert_equal(1040, needed.samples, "cells asked in the first scan of a warning cloud")
    assert_true(needed.samples < NEEDED_SAMPLE_BUDGET + 40, "the first scan went past the larger budget")
    assert_nil(harness.zones(), "a zone from half a footprint")
    harness.scan(2)
    assert_equal(1600, needed.samples, "cells asked in two scans of a warning cloud")
    assert_equal("0,0,40,40@0", rect_texts(harness.zones()[1]), "the warning zone of the finished footprint")
    harness.scan(3)
    harness.scan(4)
    assert_equal(1600, needed.samples, "a finished footprint was sampled again")

    -- So does a cloud that already hurts, as after a join in progress; its zone appears with the
    -- scan that finishes its footprint.
    local harmful = new_fog({ volume = box_volume(0, 0, 40, 40, 0, 2) })

    harness = new_harness({ fogs = { harmful } })
    activate(harmful)
    harness.scan(1)
    assert_equal(1040, harmful.samples, "cells asked in the first scan of a cloud that hurts")
    assert_nil(harness.zones(), "a zone from half a footprint of a cloud that hurts")
    harness.scan(2)
    assert_equal("0,0,40,40@0", rect_texts(harness.zones()[2]), "the active zone of the finished footprint")
end)

test("the active clouds are sampled first, the warning ones next and the rest last", function()
    local idle = new_fog({ id = 1, volume = box_volume(0, 0, 30, 30, 0, 2) })
    local warning = new_fog({ id = 2, volume = box_volume(40, 0, 70, 30, 0, 2) })
    local active = new_fog({ id = 3, volume = box_volume(80, 0, 110, 30, 0, 2) })
    local harness = new_harness({ fogs = { idle, warning, active } })

    warn(warning)
    activate(active)

    harness.scan(1)
    assert_equal(900, active.samples, "cells of the active cloud after the first scan")
    assert_equal(150, warning.samples, "cells of the warning cloud after the first scan")
    assert_equal(0, idle.samples, "cells of the idle cloud after the first scan")
    assert_equal(1, harness.zones()[2].rect_count, "the active zone after the first scan")
    assert_equal(0, harness.zones()[1].rect_count, "the warning zone after the first scan")

    harness.scan(2)
    assert_equal(900, warning.samples, "cells of the warning cloud after the second scan")
    assert_equal(0, idle.samples, "cells of the idle cloud after the second scan")
    assert_equal(1, harness.zones()[1].rect_count, "the warning zone after the second scan")

    for scan, expected in ipairs({ 270, 540, 810, 900, 900 }) do
        harness.scan(2 + scan)
        assert_equal(expected, idle.samples, "cells of the idle cloud after scan " .. 2 + scan)
    end

    assert_equal(2700, harness.calls.samples, "cells asked for three footprints")
end)

test("a zone is known before its gas starts", function()
    local fog = new_fog({ volume = box_volume(0, 0, 10, 10, 0, 2) })
    local harness = new_harness({ fogs = { fog } })

    harness.scan(1)
    assert_equal(100, fog.samples, "cells asked while the gas is off")
    assert_nil(harness.zones(), "a zone while the gas is off")

    warn(fog)
    harness.scan(2)
    assert_equal(100, fog.samples, "cells asked again when the warning started")
    assert_equal("0,0,10,10@0", rect_texts(harness.zones()[1]), "the warning zone in the scan the warning is seen")
end)

-- ------------------------------------------------------------------------------------------
-- Zones
-- ------------------------------------------------------------------------------------------

test("a cloud that warns makes the faint zone, and one that hurts the full zone", function()
    local fog = new_fog({ volume = box_volume(2, 3, 8, 7, 0, 2) })
    local harness = new_harness({ fogs = { fog } })

    harness.settle(1)
    assert_nil(harness.zones(), "a zone of a cloud whose gas is off")

    warn(fog)
    harness.scan(2)

    local zones, count = harness.zones()

    assert_equal(2, count, "zones")
    assert_equal(POX_GAS_FAMILY, zones[1].family, "the warning zone's family")
    assert_equal(true, zones[1].faint, "the warning zone is faint")
    assert_equal(POX_GAS_FAMILY, zones[2].family, "the active zone's family")
    assert_equal(false, zones[2].faint, "the active zone is not faint")
    assert_equal("2,3,8,7@0", rect_texts(zones[1]), "the warning zone")
    assert_equal(0, zones[2].rect_count, "rectangles of the active zone while the gas warns")
    assert_equal("2 8 3 7 0 0", table.concat({ zones[1].min_x, zones[1].max_x, zones[1].min_y, zones[1].max_y,
        zones[1].min_z, zones[1].max_z }, " "), "the warning zone's bounds")

    -- The gas turns harmful; the game leaves the low gas flag as it is.
    activate(fog)
    harness.scan(10.5)
    assert_true(harness.zones() == zones, "the zone list is another table")
    assert_equal(0, zones[1].rect_count, "rectangles of the warning zone while the gas hurts")
    assert_equal("2,3,8,7@0", rect_texts(zones[2]), "the active zone")
    assert_equal("2 8 3 7 0 0", table.concat({ zones[2].min_x, zones[2].max_x, zones[2].min_y, zones[2].max_y,
        zones[2].min_z, zones[2].max_z }, " "), "the active zone's bounds")

    -- The fog fades while it still hurts.
    fog.fog._fade_time = 2
    harness.scan(40)
    assert_equal("2,3,8,7@0", rect_texts(zones[2]), "the active zone while the fog fades")

    switch_off(fog)
    harness.scan(42)
    assert_nil(harness.zones(), "a zone after the game switched the gas off")
end)

test("equal runs of neighbouring rows are one rectangle", function()
    local corner = new_fog({ volume = box_volume(0, 0, 6, 6, 0, 2, function(x, y)
        return x <= 3 or y <= 2
    end) })
    local harness = new_harness({ fogs = { corner } })

    activate(corner)
    harness.settle(1)
    assert_equal("0,0,6,2@0 0,2,3,6@0", rect_texts(harness.zones()[2]), "an L-shaped footprint")

    -- Equal runs with an empty row between them stay two rectangles.
    local split = new_fog({ volume = box_volume(0, 0, 6, 6, 0, 2, function(_, y)
        return y <= 2 or y >= 3
    end) })

    harness = new_harness({ fogs = { split } })
    activate(split)
    harness.settle(1)
    assert_equal("0,0,6,2@0 0,3,6,6@0", rect_texts(harness.zones()[2]), "a footprint with an empty row")

    -- The widest volume the module reads; its row is one run of 256 cells.
    local wide = new_fog({ volume = box_volume(0, 0, 255.5, 1.2, 0, 2) })

    harness = new_harness({ fogs = { wide } })
    activate(wide)
    harness.settle(1)
    assert_equal("0,0,256,1@0", rect_texts(harness.zones()[2]), "a footprint 256 cells wide")
end)

test("the union of overlapping clouds covers every cell once", function()
    local left = new_fog({ id = 1, volume = box_volume(0, 0, 6, 4, 0, 2) })
    local right = new_fog({ id = 2, volume = box_volume(4, 2, 10, 8, 0, 2) })
    local harness = new_harness({ fogs = { left, right } })

    activate(left)
    activate(right)
    harness.settle(1)
    assert_covers(fog_cells(right, fog_cells(left)), harness.zones()[2], "two overlapping boxes")
    assert_equal("0,0,6,2@0 0,2,10,4@0 4,4,10,8@0", rect_texts(harness.zones()[2]), "rectangles of two overlapping boxes")

    -- Many clouds of every shape, phase and height against a plain count of cells.
    local seed = 20261203

    local function random(n)
        seed = seed * 16807 % 2147483647

        return seed % n
    end

    local levels = { 0, 0, 0.4, 3, 3.3, 9 }

    for round = 1, 6 do
        local fogs = {}
        local phases = {}

        for i = 1, 12 do
            local x0, y0 = random(24), random(24)
            local w, h = 1 + random(9), 1 + random(9)
            local bottom = levels[random(#levels) + 1]
            local inside = nil

            if random(3) == 0 then
                inside = function(x, y)
                    return x - x0 + y - y0 <= (w + h) * 0.5
                end
            end

            fogs[i] = new_fog({ id = i, volume = box_volume(x0 + 0.2, y0 + 0.2, x0 + w + 0.1, y0 + h + 0.1, bottom,
                bottom + 2, inside) })
            phases[i] = random(3)

            if phases[i] == 0 then
                warn(fogs[i])
            elseif phases[i] == 1 then
                activate(fogs[i])
            end
        end

        harness = new_harness({ fogs = fogs })
        harness.settle(1)

        local zones = harness.zones()

        for phase = 0, 1 do
            local label = "round " .. round .. (phase == 0 and " warning" or " active")
            local expected = {}

            for i = 1, #fogs do
                if phases[i] == phase then
                    fog_cells(fogs[i], expected)
                end
            end

            assert_true(zones ~= nil or next(expected) == nil, label .. ": no zones for clouds in a phase")

            if zones ~= nil then
                local zone = zones[phase + 1]
                local _, _, heights = zone_cells(zone)

                assert_covers(expected, zone, label)

                -- Each cell lies at the height of a cloud that holds it; a run takes its first
                -- cloud's height and a rectangle its first run's, half a metre apart at most each.
                for key, z in pairs(heights) do
                    local found = false

                    for i = 1, #fogs do
                        if phases[i] == phase and fog_cells(fogs[i])[key]
                            and math.abs(fogs[i].volume.bottom - z) <= 1 + 1e-9 then
                            found = true

                            break
                        end
                    end

                    assert_true(found, label .. ": cell " .. key .. " lies at the height of no cloud that holds it")
                end
            end
        end
    end
end)

test("levels more than half a metre apart stay apart, and a cell belongs to the run that starts first", function()
    local function active_zone(...)
        local fogs = { ... }
        local harness = new_harness({ fogs = fogs })

        for i = 1, #fogs do
            activate(fogs[i])
        end

        harness.settle(1)

        return rect_texts(harness.zones()[2])
    end

    local function box(x0, y0, x1, y1, bottom)
        return new_fog({ volume = box_volume(x0, y0, x1, y1, bottom, bottom + 2) })
    end

    assert_equal("0,0,10,4@0", active_zone(box(0, 0, 6, 4, 0), box(6, 0, 10, 4, 0)), "side by side on one level")
    assert_equal("0,0,6,4@0 6,0,10,4@0.6", active_zone(box(0, 0, 6, 4, 0), box(6, 0, 10, 4, 0.6)),
        "side by side, more than half a metre apart")
    assert_equal("0,0,10,4@0", active_zone(box(0, 0, 6, 4, 0), box(4, 0, 10, 4, 0.5)), "half a metre apart")
    assert_equal("0,0,6,4@0 6,0,10,4@0.6", active_zone(box(0, 0, 6, 4, 0), box(4, 0, 10, 4, 0.6)),
        "more than half a metre apart")
    assert_equal("0,0,6,4@0 6,0,10,4@0.6", active_zone(box(4, 0, 10, 4, 0.6), box(0, 0, 6, 4, 0)),
        "more than half a metre apart, listed the other way round")
    assert_equal("0,0,6,4@0", active_zone(box(0, 0, 6, 4, 0), box(1, 1, 3, 3, 5)),
        "a cloud above the middle of another's cells")
    assert_equal("0,0,4,3@0 4,0,9,3@1 9,0,11,3@0", active_zone(box(0, 0, 4, 3, 0), box(2, 0, 9, 3, 1),
        box(3, 0, 11, 3, 0)), "three clouds on two levels")

    -- Rows of equal runs join across half a metre and not across more.
    assert_equal("0,0,4,4@0", active_zone(box(0, 0, 4, 2, 0), box(0, 2, 4, 4, 0.5)), "rows half a metre apart")
    assert_equal("0,0,4,2@0 0,2,4,4@0.6", active_zone(box(0, 0, 4, 2, 0), box(0, 2, 4, 4, 0.6)),
        "rows more than half a metre apart")

    -- A zone's bounds reach from its lowest to its highest level.
    local low = box(0, 0, 4, 3, 1)
    local high = box(10, 0, 14, 3, 7)
    local harness = new_harness({ fogs = { low, high } })

    activate(low)
    activate(high)
    harness.settle(1)

    local zone = harness.zones()[2]

    assert_equal("0 14 0 3 1 7", table.concat({ zone.min_x, zone.max_x, zone.min_y, zone.max_y, zone.min_z,
        zone.max_z }, " "), "the bounds of a zone on two levels")
end)

test("a rectangle lies at the height that keeps its whole volume on the player's floor", function()
    for _, case in ipairs({
        { height = 2, lift = 0 },
        { height = 2.5, lift = 0 },
        { height = 4, lift = 1.5 },
        { height = 5, lift = 2.5 },
        { height = 8, lift = 4 },
        { height = 30, lift = 15 },
    }) do
        local fog = new_fog({ volume = box_volume(0, 0, 3, 2, 10, 10 + case.height) })
        local harness = new_harness({ fogs = { fog } })

        activate(fog)
        harness.sampled = {}
        harness.settle(1)

        local zone = harness.zones()[2]

        assert_equal(10 + case.lift, zone.rects[5], "the height of a rectangle of a volume " .. case.height .. " m tall")
        assert_equal(10 + case.height * 0.5, harness.sampled[1].z,
            "the height a volume " .. case.height .. " m tall is asked at")
    end

    -- A volume whose corners lie at several heights starts at their mean.
    local tilted = box_volume(0, 0, 3, 2, 0, 5)

    tilted.points[3].z = 2
    tilted.points[4].z = 2
    tilted.height = 3

    local fog = new_fog({ volume = tilted })
    local harness = new_harness({ fogs = { fog }, player = player_at(1, 1, 4.85) })

    activate(fog)
    harness.sampled = {}
    harness.scan(1)
    assert_equal(1.5, harness.zones()[2].rects[5], "the height of a rectangle of a tilted volume")
    assert_equal(2.5, harness.sampled[1].z, "the height a tilted volume is asked at")

    -- Its bounds reach from the lowest corner to its height above the highest.
    assert_equal(ACTIVE, (harness.indicator()), "the state just below the top of a tilted volume")
    harness.player = player_at(1, 1, 4.95)
    harness.scan(2)
    assert_equal(SAFE, (harness.indicator()), "the state above the top of a tilted volume")
    harness.player = player_at(1, 1, 0.2)
    harness.scan(3)
    assert_equal(ACTIVE, (harness.indicator()), "the state just above the lowest corner of a tilted volume")
    harness.player = player_at(1, 1, -0.2)
    harness.scan(4)
    assert_equal(SAFE, (harness.indicator()), "the state below the lowest corner of a tilted volume")
end)

test("a zone is rebuilt only when a cloud of its phase changes", function()
    local fog = new_fog({ volume = box_volume(0, 0, 10, 10, 0, 2) })
    local other = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { fog, other } })

    local function rebuilds(phase)
        return #harness.lines_with("[Radar] pox gas zone | phase=" .. phase)
    end

    -- The discovery builds both, empty.
    harness.scan(1)
    harness.scan(2)
    harness.scan(3)
    assert_equal(1, rebuilds("warning"), "warning zone builds after the discovery")
    assert_equal(1, rebuilds("active"), "active zone builds after the discovery")

    warn(fog)
    harness.scan(4)
    harness.scan(5)
    assert_equal(2, rebuilds("warning"), "warning zone builds after a warning started")
    assert_equal(1, rebuilds("active"), "the active zone was rebuilt for a warning")

    -- A second warning joins the zone.
    warn(other)
    harness.scan(6)
    assert_equal(3, rebuilds("warning"), "warning zone builds after a second warning")
    assert_equal("0,0,10,10@0 20,0,30,10@0", rect_texts(harness.zones()[1]), "the warning zone of two clouds")

    -- The first turns harmful and moves from one zone to the other.
    activate(fog)
    harness.scan(12.5)
    harness.scan(12.75)
    assert_equal(4, rebuilds("warning"), "warning zone builds after a cloud left it")
    assert_equal(2, rebuilds("active"), "active zone builds after a cloud joined it")
    assert_equal("20,0,30,10@0", rect_texts(harness.zones()[1]), "the warning zone after a cloud left it")
    assert_equal("0,0,10,10@0", rect_texts(harness.zones()[2]), "the active zone after a cloud joined it")

    switch_off(fog)
    harness.scan(40)
    harness.scan(41)
    assert_equal(4, rebuilds("warning"), "the warning zone was rebuilt when harmful gas ended")
    assert_equal(3, rebuilds("active"), "active zone builds after the gas ended")
end)

-- ------------------------------------------------------------------------------------------
-- The indicator state
-- ------------------------------------------------------------------------------------------

test("the indicator state follows where the player stands and what the gas there does", function()
    local fog = new_fog({ volume = box_volume(0, 0, 10, 10, -1, 3) })
    local harness = new_harness({ fogs = { fog } })

    local function state_text()
        return table.concat({ harness.indicator() }, " ")
    end

    harness.scan(1)
    assert_equal("1 0 8.5", state_text(), "outside every volume")

    harness.player = player_at(5, 5, 0)
    harness.scan(2)
    assert_equal("2 0 8.5", state_text(), "inside a volume whose gas is off")

    -- The warning is first seen at 10 s; the time it has left follows the gameplay clock between
    -- the scans as well.
    warn(fog)
    harness.scan(10)
    assert_equal("3 8.5 8.5", state_text(), "inside a volume whose gas starts to warn")
    harness.clock.t = 12.25
    assert_equal("3 6.25 8.5", state_text(), "the time left between two scans")
    harness.scan(12.5)
    assert_equal("3 6 8.5", state_text(), "the time left after the next scan")

    -- A client counts from the first sight, so its count can run out before the gas is seen to start.
    harness.scan(19)
    assert_equal("3 -0.5 8.5", state_text(), "a warning that outlasts its count")

    activate(fog)
    harness.scan(19.25)
    assert_equal("4 0 8.5", state_text(), "inside harmful gas")

    fog.fog._fade_time = 2
    harness.scan(40)
    assert_equal("4 0 8.5", state_text(), "inside gas that fades")

    switch_off(fog)
    harness.scan(42)
    assert_equal("2 0 8.5", state_text(), "inside a volume whose gas was switched off")

    harness.player = player_at(50, 5, 0)
    harness.scan(43)
    assert_equal("1 0 8.5", state_text(), "after leaving the volume")
end)

test("the indicator hides without a usable Radar player", function()
    local fog = new_fog()
    local harness = new_harness({ fogs = { fog }, player = { usable = false, position = { x = 5, y = 5, z = 0 } } })

    activate(fog)
    harness.settle(1)
    assert_nil(harness.indicator(), "a state without a usable Radar player")
    assert_equal(1, harness.zones()[2].rect_count, "the zones without a usable Radar player")

    harness.player = { usable = true }
    harness.scan(2)
    assert_nil(harness.indicator(), "a state without a position")

    harness.player = player_at(5, 5, 0)
    harness.scan(3)
    assert_equal(ACTIVE, (harness.indicator()), "the state once the Radar player is usable")
end)

test("the player is tested a tenth of a metre up, as the game tests a unit", function()
    local fog = new_fog({ volume = box_volume(0, 0, 10, 10, 0, 2) })
    local harness = new_harness({ settings = { show_pox_gas_floor = false }, fogs = { fog },
        player = player_at(3.3, 4.7, -0.05) })

    harness.sampled = {}
    harness.scan(1)
    assert_equal(POTENTIAL, (harness.indicator()), "the state just below the volume's floor")
    assert_equal(1, #harness.sampled, "tests of the player's place")
    assert_equal("3.3 4.7 0.05", string.format("%g %g %g", harness.sampled[1].x, harness.sampled[1].y,
        harness.sampled[1].z), "the place the player was tested at")

    for _, case in ipairs({
        { z = -0.2, state = SAFE, name = "further below the floor" },
        { z = 1.85, state = POTENTIAL, name = "just below the top" },
        { z = 1.95, state = SAFE, name = "with the tested point above the top" },
    }) do
        harness.player = player_at(3.3, 4.7, case.z)
        harness.scan()
        assert_equal(case.state, (harness.indicator()), "the state " .. case.name)
    end
end)

test("only a cloud that holds the player and could raise the state is asked", function()
    local settings = { show_pox_gas_floor = false }
    local corner = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2, function(x, y)
        return x + y <= 10
    end) })
    local harness = new_harness({ settings = settings, fogs = { corner }, player = player_at(50, 50, 0) })

    harness.scan(1)
    assert_equal(0, harness.calls.samples, "a cloud far from the player was asked")
    assert_equal(SAFE, (harness.indicator()), "the state far from every cloud")

    -- Within the corners' bounds and outside the volume.
    harness.player = player_at(8, 8, 0)
    harness.scan(2)
    assert_equal(1, harness.calls.samples, "tests within a cloud's bounds")
    assert_equal(SAFE, (harness.indicator()), "the state within the bounds and outside the volume")

    -- Above and below a cloud's height no question is asked either.
    for _, z in ipairs({ 2.5, -0.5 }) do
        harness.player = player_at(2, 2, z)
        harness.scan()
        assert_equal(1, harness.calls.samples, "a cloud was asked for a player at the height " .. z)
        assert_equal(SAFE, (harness.indicator()), "the state at the height " .. z)
    end

    -- Three clouds around the player, from the least to the most dangerous.
    local idle = new_fog({ id = 1 })
    local second_idle = new_fog({ id = 2 })
    local warning = new_fog({ id = 3 })
    local active = new_fog({ id = 4 })

    warn(warning)
    activate(active)

    for _, case in ipairs({
        { fogs = { idle, second_idle }, state = POTENTIAL, asked = 1, name = "two clouds whose gas is off" },
        { fogs = { idle, warning, active }, state = ACTIVE, asked = 3, name = "rising danger" },
        { fogs = { active, warning, idle }, state = ACTIVE, asked = 1, name = "harmful gas first" },
        { fogs = { warning, idle, second_idle }, state = IMMINENT, asked = 1, name = "a warning first" },
        { fogs = { warning, warning }, state = IMMINENT, asked = 2, name = "two warnings" },
    }) do
        local fogs = {}

        -- A fog unit is listed once, so the second of two equal clouds is a copy.
        for i = 1, #case.fogs do
            fogs[i] = case.fogs[i]

            for j = 1, i - 1 do
                if fogs[j] == fogs[i] then
                    fogs[i] = new_fog({ id = 9 })
                    warn(fogs[i])
                end
            end
        end

        local around = new_harness({ settings = settings, fogs = fogs, player = player_at(5, 5, 0) })

        around.scan(1)
        assert_equal(case.state, (around.indicator()), case.name .. ": the state")
        assert_equal(case.asked, around.calls.samples, case.name .. ": clouds asked")
    end
end)

test("on the host a cloud the mutator never starts is no hazard, and its own timer counts a warning down", function()
    local started = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2) })
    local inert = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    local harness = new_harness({ settings = { show_pox_gas_floor = false, debug_mode = true },
        fogs = { started, inert }, player = player_at(25, 5, 0) })
    local entry = { cloud_unit = started, phase = "inactive", activating_timer = 0 }

    -- A client has no cloud list, so every cloud whose gas is off is a potential danger.
    harness.scan(1)
    assert_equal(POTENTIAL, (harness.indicator()), "a client inside a cloud whose gas is off")

    -- The host's list leaves out the cloud it found no floor for.
    harness.mutator._alternating_gas_clouds = { entry }
    harness.scan(2)
    assert_equal(SAFE, (harness.indicator()), "the host inside a cloud it never starts")
    assert_equal(1, inert.samples, "a cloud the host never starts was asked")

    harness.player = player_at(5, 5, 0)
    harness.scan(3)
    assert_equal(POTENTIAL, (harness.indicator()), "the host inside a cloud it runs")

    -- The game's own timer, however long ago the warning was first seen.
    warn(started)
    entry.phase = "activating"
    entry.activating_timer = 3.2
    harness.scan(10)

    local state, remaining, duration = harness.indicator()

    assert_equal(IMMINENT, state, "the host inside a cloud that warns")
    assert_near(3.2, remaining, 1e-9, "the time left by the host's timer")
    assert_equal(WARNING_DURATION, duration, "the warning time")
    harness.clock.t = 11
    assert_near(2.2, select(2, harness.indicator()), 1e-9, "the time left a second later")
    entry.activating_timer = 1.5
    harness.scan(11.5)
    assert_near(1.5, select(2, harness.indicator()), 1e-9, "the time left after the game's timer moved")
    assert_equal(1, #harness.lines_with("state=imminent cloud=1/1 remaining=3.20 timer=host t=10.00"),
        "the debug line of a warning timed by the host")

    -- Without a timer to read, the first sight counts.
    for _, change in ipairs({
        function()
            entry.phase = "active"
        end,
        function()
            entry.phase = "activating"
            entry.activating_timer = nil
        end,
        function()
            entry.activating_timer = -1
        end,
    }) do
        change()
        harness.scan(12)
        assert_near(10 + WARNING_DURATION - 12, select(2, harness.indicator()), 1e-9, "the time left by first sight")
    end

    -- A list that is replaced is linked again, and a flag the game shows counts with or without one.
    harness.mutator._alternating_gas_clouds = { { cloud_unit = inert, phase = "inactive" } }
    harness.player = player_at(25, 5, 0)
    harness.scan(13)
    assert_equal(POTENTIAL, (harness.indicator()), "the host inside a cloud of a new list")
    harness.mutator._alternating_gas_clouds = {}
    harness.scan(14)
    assert_equal(SAFE, (harness.indicator()), "the host inside a cloud an empty list leaves out")
    activate(inert)
    harness.scan(15)
    assert_equal(ACTIVE, (harness.indicator()), "harmful gas of a cloud the list leaves out")

    -- A cloud discovered later is linked to the list the host already has.
    local known = new_fog({ id = 1, volume = box_volume(0, 0, 10, 10, 0, 2) })
    local later = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, 0, 2) })
    local growing = new_harness({ settings = { show_pox_gas_floor = false }, fogs = { known },
        player = player_at(25, 5, 0) })

    growing.mutator._alternating_gas_clouds = {
        { cloud_unit = known, phase = "inactive" },
        { cloud_unit = later, phase = "inactive" },
    }
    growing.scan(1)
    assert_equal(SAFE, (growing.indicator()), "the host where no cloud is known yet")
    growing.fogs[2] = later
    growing.alive[later] = true
    growing.scan(2)
    assert_equal(POTENTIAL, (growing.indicator()), "the host inside a cloud discovered after its list was linked")
end)

test("of the warnings around the player the one that ends first counts", function()
    local early = new_fog({ id = 1 })
    local late = new_fog({ id = 2 })
    local harness = new_harness({ settings = { show_pox_gas_floor = false, debug_mode = true }, fogs = { late, early },
        player = player_at(5, 5, 0) })

    warn(early)
    harness.scan(10)
    warn(late)
    harness.scan(13)

    local state, remaining = harness.indicator()

    assert_equal(IMMINENT, state, "the state inside two warnings")
    assert_near(10 + WARNING_DURATION - 13, remaining, 1e-9, "the time left of the earlier warning")

    -- The earlier one turns harmful; the state is the more dangerous one.
    activate(early)
    harness.scan(18.5)
    assert_equal(ACTIVE, (harness.indicator()), "the state inside a warning and harmful gas")

    switch_off(early)
    harness.scan(19)
    state, remaining = harness.indicator()
    assert_equal(IMMINENT, state, "the state inside the later warning")
    assert_near(13 + WARNING_DURATION - 19, remaining, 1e-9, "the time left of the later warning")
end)

-- ------------------------------------------------------------------------------------------
-- Failures, resets and logs
-- ------------------------------------------------------------------------------------------

test("a failing scan drops what it held, rests five seconds and tries again", function()
    local fog = new_fog()
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { fog }, player = player_at(5, 5, 0) })

    activate(fog)
    harness.settle(100)
    assert_equal(ACTIVE, (harness.indicator()), "the state before the failure")

    harness.fail_get_units = "component system refused"
    harness.scan(101)
    assert_nil(harness.zones(), "zones were kept after a failed scan")
    assert_nil(harness.indicator(), "the indicator state was kept after a failed scan")

    local asked = harness.calls.get_units
    local failures = harness.lines_with("[Radar] pox gas scan failed | ")

    assert_equal(1, #failures, "lines for the failed scan")
    assert_true(failures[1]:find("component system refused", 1, true) ~= nil, "the failure's text")

    harness.scan(103)
    harness.scan(105.9)
    assert_equal(asked, harness.calls.get_units, "the scan ran during its rest")

    harness.scan(106)
    assert_equal(asked + 1, harness.calls.get_units, "the scan did not try again after its rest")
    assert_equal(1, #harness.lines_with("[Radar] pox gas scan failed | "), "the same failure was logged twice")

    -- A clock that starts over belongs to another mission, and the rest ends with the old one.
    harness.fail_get_units = nil
    harness.scan(111.5)
    harness.fail_get_units = "component system refused again"
    harness.scan(112)
    assert_equal(2, #harness.lines_with("[Radar] pox gas scan failed | "), "another failure was not logged")
    harness.fail_get_units = nil
    asked = harness.calls.get_units
    harness.scan(1)
    assert_equal(asked + 1, harness.calls.get_units, "the scan rested into a new mission")
    harness.settle(2)
    assert_equal(ACTIVE, (harness.indicator()), "the state after the failures")
    assert_equal(1, harness.zones()[2].rect_count, "the zone after the failures")
end)

test("a new mission and disabling the mod start clean", function()
    local fog = new_fog()
    local harness = new_harness({ fogs = { fog }, player = player_at(5, 5, 0) })

    activate(fog)
    harness.settle(1)
    assert_equal(1, harness.zones()[2].rect_count, "the zone before the reset")

    harness.env._reset_pox_gas_state()
    assert_nil(harness.zones(), "zones after the mission reset")
    assert_nil(harness.indicator(), "the indicator state after the mission reset")

    harness.settle(2)
    assert_equal(2, harness.calls.volume_points, "the volume was not read anew after the mission reset")
    assert_equal(1, harness.zones()[2].rect_count, "the zone of the next mission")

    harness.mod.on_disabled("first", "second")
    assert_equal(1, #harness.previous_on_disabled, "calls of the handler installed before")
    assert_equal("first second", table.concat(harness.previous_on_disabled[1], " "), "the handler's arguments")
    assert_nil(harness.zones(), "zones after the mod was disabled")
    assert_nil(harness.indicator(), "the indicator state after the mod was disabled")

    -- A scan's rest after a failure ends with the mission as well.
    harness.fail_get_units = "component system refused"
    harness.scan(10)
    harness.fail_get_units = nil
    harness.env._reset_pox_gas_state()

    local asked = harness.calls.get_units

    harness.scan(11)
    assert_equal(asked + 1, harness.calls.get_units, "the scan rested into the next mission")
end)

test("debug mode writes the discovery, each phase, footprint, zone and indicator state once", function()
    local fog = new_fog({ section = 2, id = 7, position = { x = 5, y = 5, z = 0 } })
    local bare = new_fog({ id = false, position = { x = 20, y = 0, z = 1 }, buff_volume = false })
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { fog, bare }, player = player_at(5, 5, 0) })

    local function new_lines()
        local lines = table.concat(harness.lines, "\n")

        harness.lines = {}

        return lines
    end

    harness.scan(1)
    assert_equal(table.concat({
        "[Radar] pox gas discovery | fog_units=2 clouds=2 readable=1",
        "[Radar] pox gas cloud | cloud=2/7 index=1 pos=5.0,5.0,0.0 readable=true phase=dormant volume=true "
            .. "size=10.0x10.0 base=-1.0 height=4.0 buff_volume=true buff=in_toxic_gas heroes=nil villains=nil "
            .. "side=both inverse=false",
        "[Radar] pox gas cloud | cloud=- index=2 pos=20.0,0.0,1.0 readable=false phase=dormant volume=false "
            .. "buff_volume=false",
        "[Radar] pox gas footprint | cloud=2/7 index=1 cells=100 runs=10 samples=100 steps=1",
        "[Radar] pox gas zone | phase=warning clouds=0 runs=0 rectangles=0 t=1.00",
        "[Radar] pox gas zone | phase=active clouds=0 runs=0 rectangles=0 t=1.00",
        "[Radar] pox gas indicator | state=potential cloud=2/7 remaining=- timer=- t=1.00",
    }, "\n"), new_lines(), "the lines of the first scan")

    harness.scan(2)
    assert_equal("", new_lines(), "the lines of a scan without a change")

    warn(fog)
    harness.scan(3)
    assert_equal(table.concat({
        "[Radar] pox gas phase | cloud=2/7 index=1 phase=warning t=3.00",
        "[Radar] pox gas zone | phase=warning clouds=1 runs=10 rectangles=1 t=3.00",
        "[Radar] pox gas indicator | state=imminent cloud=2/7 remaining=8.50 timer=sight t=3.00",
    }, "\n"), new_lines(), "the lines of a warning")

    activate(fog)
    harness.scan(11.5)
    assert_equal(table.concat({
        "[Radar] pox gas phase | cloud=2/7 index=1 phase=active t=11.50",
        "[Radar] pox gas zone | phase=warning clouds=0 runs=0 rectangles=0 t=11.50",
        "[Radar] pox gas zone | phase=active clouds=1 runs=10 rectangles=1 t=11.50",
        "[Radar] pox gas indicator | state=active cloud=2/7 remaining=- timer=- t=11.50",
    }, "\n"), new_lines(), "the lines of harmful gas")

    fog.fog._fade_time = 2
    harness.scan(40)
    assert_equal("[Radar] pox gas phase | cloud=2/7 index=1 phase=fading t=40.00", new_lines(), "the lines of a fade")

    switch_off(fog)
    harness.scan(42)
    assert_equal(table.concat({
        "[Radar] pox gas phase | cloud=2/7 index=1 phase=dormant t=42.00",
        "[Radar] pox gas zone | phase=active clouds=0 runs=0 rectangles=0 t=42.00",
        "[Radar] pox gas indicator | state=potential cloud=2/7 remaining=- timer=- t=42.00",
    }, "\n"), new_lines(), "the lines of the gas ending")

    harness.player = player_at(50, 50, 0)
    harness.scan(43)
    assert_equal("[Radar] pox gas indicator | state=safe remaining=- timer=- t=43.00", new_lines(),
        "the line of leaving the volume")

    harness.player = { usable = false }
    harness.scan(44)
    assert_equal("[Radar] pox gas indicator | state=hidden remaining=- timer=- t=44.00", new_lines(),
        "the line of losing the Radar player")

    -- Nothing is written without debug mode.
    local quiet_fog = new_fog()
    local quiet = new_harness({ fogs = { quiet_fog }, player = player_at(5, 5, 0) })

    warn(quiet_fog)
    quiet.settle(1)
    activate(quiet_fog)
    quiet.scan(10)
    quiet.fail_get_units = "component system refused"
    quiet.scan(11)
    assert_equal(0, #quiet.lines, "lines without debug mode")
end)

test("a resting scan and the two questions of a draw create nothing", function()
    local warning = new_fog({ id = 1 })
    local active = new_fog({ id = 2, volume = box_volume(20, 0, 30, 10, -1, 3) })
    local idle = new_fog({ id = 3, volume = box_volume(40, 0, 50, 10, -1, 3) })
    local harness = new_harness({ fogs = { idle, warning, active }, player = player_at(5, 5, 0), quiet = true })
    local scan = harness.env._scan_pox_gas
    local clock = harness.clock
    local mod = harness.mod

    warn(warning)
    activate(active)
    harness.scan(1)
    harness.scan(1.25)
    assert_equal(1, harness.zones()[1].rect_count, "the warning zone before the count")
    assert_equal(1, harness.zones()[2].rect_count, "the active zone before the count")
    assert_equal(IMMINENT, (harness.indicator()), "the state before the count")

    local sampled = harness.calls.samples

    assert_equal(0, created_kilobytes(2000, function()
        clock.t = clock.t + 0.25
        scan()
    end), "kilobytes 2000 resting scans created")
    assert_equal(sampled + 4000, harness.calls.samples, "player tests of the counted scans")

    assert_equal(0, created_kilobytes(2000, function()
        mod:get_pox_gas_patches()
    end), "kilobytes 2000 questions of the patch renderer created")
    assert_equal(0, created_kilobytes(2000, function()
        clock.t = clock.t + 0.016
        mod:get_pox_gas_indicator()
    end), "kilobytes 2000 questions of the indicator created")
end)

-- ------------------------------------------------------------------------------------------
-- The zones through the patch renderer
-- ------------------------------------------------------------------------------------------

local CENTER_X, CENTER_Y = 110, 310
local UI_SCALE = 4 / 3
local PROJECTION_RADIUS = 142
local RADAR_RANGE = 25
local POX_GAS_COLOR = { 90, 130, 220, 40 }
local FAINT_OPACITY = 0.4

--- Loads a fresh patch renderer and clipper for a mod whose only hazard is the module's Pox Gas.
-- The fake `Color` stamps the frame it was made in, and the fake `Gui.triangle` refuses a colour
-- from another frame, since the engine's colours do not outlive theirs.
-- ?tab: colors colour by setting prefix
local function new_renderer(module_mod, colors)
    local harness = { emitted = {}, frame = 0 }
    local mod = {}
    local previous = { get_mod = rawget(_G, "get_mod"), Gui = rawget(_G, "Gui"), Vector3 = rawget(_G, "Vector3"),
        Color = rawget(_G, "Color"), require = rawget(_G, "require") }

    function mod:get()
        return nil
    end

    function mod:info()
    end

    function mod:is_overview_mode_active()
        return false
    end

    function mod:get_radar_color(prefix, fallback)
        return colors and colors[prefix] or fallback
    end

    function mod:radar_profiler_value()
    end

    function mod:radar_projection_forward()
        return nil, nil
    end

    function mod:io_dofile(path)
        return assert(loadfile(path .. ".lua"))()
    end

    function mod:get_pox_gas_patches()
        return module_mod:get_pox_gas_patches()
    end

    rawset(_G, "get_mod", function()
        return mod
    end)
    rawset(_G, "require", function(name)
        assert(name == "scripts/managers/ui/ui_renderer", "unexpected require of " .. tostring(name))

        return {}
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
            harness.emitted[#harness.emitted + 1] = { a[1], a[2], b[1], b[2], c[1], c[2], layer, color }
        end,
    })

    harness.renderer = assert(loadfile(RENDERER_PATH))()

    for _, name in ipairs({ "get_mod", "Gui", "Vector3", "Color", "require" }) do
        rawset(_G, name, previous[name])
    end

    --- Draws one frame and returns its triangles with the area they cover in square metres.
    function harness.draw(t, player, style)
        local area = 0

        harness.frame = harness.frame + 1
        harness.emitted = {}
        harness.renderer.draw({ gui = {}, scale = UI_SCALE, render_settings = { start_layer = 100 } }, t, player, {},
            CENTER_X, CENTER_Y, PROJECTION_RADIUS, RADAR_RANGE, 2, style)

        for k = 1, #harness.emitted do
            local triangle = harness.emitted[k]
            local x1, y1 = triangle[1] / UI_SCALE, triangle[2] / UI_SCALE
            local x2, y2 = triangle[3] / UI_SCALE, triangle[4] / UI_SCALE
            local x3, y3 = triangle[5] / UI_SCALE, triangle[6] / UI_SCALE

            area = area + math.abs((x2 - x1) * (y3 - y1) - (x3 - x1) * (y2 - y1)) * 0.5
        end

        return harness.emitted, area / (PROJECTION_RADIUS / RADAR_RANGE) ^ 2
    end

    return harness
end

--- How many of the emitted triangles carry a colour.
local function count_color(emitted, color)
    local count = 0

    for k = 1, #emitted do
        local got = emitted[k][8]

        if got[1] == color[1] and got[2] == color[2] and got[3] == color[3] and got[4] == color[4] then
            count = count + 1
        end
    end

    return count
end

test("the zones reach every radar style as the area of their cells, in the Pox Gas colour", function()
    local warning = new_fog({ id = 1, volume = box_volume(-8, -6, -2, -1, 0, 2, function(x, y)
        return x + y <= -5
    end) })
    local active = new_fog({ id = 2, volume = box_volume(2, 1, 9, 6, 0, 2) })
    local harness = new_harness({ fogs = { warning, active } })
    local renderer = new_renderer(harness.mod)
    local player = { x = 0, y = 0, z = 0 }
    local faint = { math.floor(POX_GAS_COLOR[1] * FAINT_OPACITY + 0.5), POX_GAS_COLOR[2], POX_GAS_COLOR[3],
        POX_GAS_COLOR[4] }

    assert_equal(false, renderer.renderer.is_active(), "the layer is active before a scan")
    warn(warning)
    activate(active)
    harness.settle(1)
    assert_equal(true, renderer.renderer.is_active(), "the layer is not active with a gas zone")

    local zones = harness.zones()
    local warning_cells = select(2, zone_cells(zones[1]))
    local active_cells = select(2, zone_cells(zones[2]))

    assert_equal(35, active_cells, "cells of the active zone")
    assert_true(warning_cells > 0, "the warning zone holds no cell")

    for _, style in ipairs({ "circle", "square", "auspex" }) do
        local emitted, area = renderer.draw(1, player, style)

        assert_equal((zones[1].rect_count + zones[2].rect_count) * 2, #emitted, style .. ": triangles")
        assert_equal(zones[1].rect_count * 2, count_color(emitted, faint), style .. ": faint triangles")
        assert_equal(zones[2].rect_count * 2, count_color(emitted, POX_GAS_COLOR), style .. ": full triangles")
        assert_near(warning_cells + active_cells, area, 1e-6, style .. ": the drawn area in square metres")

        for k = 1, #emitted do
            assert_equal(102, emitted[k][7], style .. ": the layer of triangle " .. k)
        end
    end

    -- A floor up the active zone turns faint as well, and beyond the floor range nothing is drawn.
    local emitted = renderer.draw(2, { x = 0, y = 0, z = 5 }, "circle")

    assert_equal(#emitted, count_color(emitted, faint), "triangles in the faint look a floor up")
    assert_equal((zones[1].rect_count + zones[2].rect_count) * 2, #emitted, "triangles a floor up")
    assert_equal(0, #renderer.draw(3, { x = 0, y = 0, z = 20 }, "circle"), "triangles beyond the floor range")

    -- Far from the zones the radar's edge cuts them off.
    local _, cut = renderer.draw(4, { x = 30, y = 0, z = 0 }, "circle")

    assert_true(cut > 0 and cut < active_cells, "the radar's edge did not cut the active zone")

    -- The zone colour setting is the one the navmesh tint had.
    local tinted = new_renderer(harness.mod, { radar_navmesh_pox_gas = { 200, 1, 2, 3 } })
    local recoloured = tinted.draw(1, player, "circle")

    assert_equal(zones[2].rect_count * 2, count_color(recoloured, { 200, 1, 2, 3 }), "triangles in the set colour")
    assert_equal(zones[1].rect_count * 2, count_color(recoloured, { 80, 1, 2, 3 }), "faint triangles in the set colour")

    switch_off(warning)
    switch_off(active)
    harness.scan(5)
    assert_equal(false, renderer.renderer.is_active(), "the layer is active after the gas ended")
    assert_equal(0, #renderer.draw(5, player, "circle"), "triangles after the gas ended")
end)

-- ------------------------------------------------------------------------------------------
-- The indicator
-- ------------------------------------------------------------------------------------------

local PLATE_MATERIAL = "content/ui/materials/hud/interactions/frames/point_of_interest_back"
local FRAME_MATERIAL = "content/ui/materials/hud/interactions/frames/point_of_interest_top"
local CORAL_MATERIAL = "content/ui/materials/icons/circumstances/nurgle_manifestation_01"
local INDICATOR_LAYER = 230
local BORDER_GAP = 6
local LEGEND_GAP = 4

local SAFE_COLOR = { 255, 223, 229, 207 }
local POTENTIAL_COLOR = { 255, 255, 205, 0 }
local IMMINENT_COLOR = { 255, 255, 40, 30 }
local ACTIVE_COLOR = { 255, 130, 220, 40 }
local DARK_PLATE_COLOR = { 170, 0, 0, 0 }
local DARK_CORAL_COLOR = { 255, 16, 18, 20 }

local function color_text(color)
    return table.concat(color, ",")
end

--- Loads a fresh indicator against a recording UI renderer.
-- `state`, `remaining` and `duration` are what the Pox Gas module answers; `resolution` is the
-- game's resolution table. The chunk's `math.sin` is counted, as one call per placement tried.
-- ?tab: options `settings`, `colors` (colour by setting prefix), `resolution`, `color_method`
-- (false for a mod without colour settings), `state_method` (false for a mod without the Pox Gas
-- module) and `plain` (a UI renderer that records nothing)
local function new_indicator(options)
    options = options or {}

    local calls = { get = 0, angle = 0, state = 0, sin = 0, textures = 0 }
    local harness = {
        settings = options.settings or {},
        colors = options.colors or {},
        calls = calls,
        draws = {},
        lines = {},
        color_asked = {},
        state = SAFE,
        remaining = 0,
        duration = WARNING_DURATION,
        resolution = options.resolution or { width = 1920, height = 1080, inverse_scale = 1 },
        ui_renderer = { render_settings = {} },
    }
    local mod = {}

    function mod:get(setting_id)
        calls.get = calls.get + 1

        if setting_id == "pox_gas_indicator_angle" then
            calls.angle = calls.angle + 1
        end

        return harness.settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    if options.color_method ~= false then
        function mod:get_radar_color(prefix, fallback)
            if not options.plain then
                harness.color_asked[#harness.color_asked + 1] = prefix .. "=" .. color_text(fallback)
            end

            return harness.colors[prefix] or fallback
        end
    end

    if options.state_method ~= false then
        function mod:get_pox_gas_indicator()
            calls.state = calls.state + 1

            return harness.state, harness.remaining, harness.duration
        end
    end

    local UIRenderer = {}

    function UIRenderer.draw_texture(ui_renderer, material, position, size, color, ...)
        calls.textures = calls.textures + 1

        if harness.fail_texture then
            error(harness.fail_texture)
        end

        if options.plain then
            return
        end

        assert(select("#", ...) == 0, "more than the five arguments of a texture draw")
        harness.draws[#harness.draws + 1] = {
            renderer = ui_renderer,
            material = material,
            x = position[1],
            y = position[2],
            z = position[3],
            width = size[1],
            height = size[2],
            color = color_text(color),
            flags = ui_renderer.render_settings and ui_renderer.render_settings.material_flags,
        }
    end

    local env = setmetatable({
        RESOLUTION_LOOKUP = harness.resolution,
        get_mod = function(name)
            assert(name == "Radar", "another mod was asked for")

            return mod
        end,
        require = function(name)
            assert(name == "scripts/managers/ui/ui_renderer", "unexpected require of " .. tostring(name))

            return UIRenderer
        end,
        math = setmetatable({
            sin = function(value)
                calls.sin = calls.sin + 1

                return math.sin(value)
            end,
        }, { __index = math }),
    }, { __index = _G })
    local chunk = assert(loadfile(INDICATOR_PATH))

    setfenv(chunk, env)
    harness.indicator = chunk()
    harness.mod = mod
    harness.env = env

    --- Draws one frame and returns the texture draws it made.
    function harness.draw(t, x, y, size, style, boxes, box_count)
        harness.draws = {}
        harness.indicator.draw(harness.ui_renderer, t, x, y, size, INDICATOR_LAYER, style or "circle", boxes or {},
            box_count or 0)

        return harness.draws
    end

    --- Draws one frame and returns the indicator's left edge, top edge and size.
    function harness.place(x, y, size, style, boxes, box_count)
        local plate = harness.draw(1, x, y, size, style, boxes, box_count)[1]

        return plate.x, plate.y, plate.width
    end

    --- Changes the angle setting and draws until the indicator has read it.
    function harness.set_angle(angle)
        local before = calls.angle

        harness.settings.pox_gas_indicator_angle = angle

        for _ = 1, 40 do
            if calls.angle > before then
                return
            end

            harness.draw(1, 0, 0, 300)
        end

        error("the angle setting was never read again", 2)
    end

    return harness
end

--- Distance from a point to a segment.
local function segment_distance(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local length_sq = dx * dx + dy * dy
    local f = length_sq > 0 and ((px - ax) * dx + (py - ay) * dy) / length_sq or 0

    f = math.max(0, math.min(1, f))

    local qx, qy = ax + dx * f - px, ay + dy * f - py

    return math.sqrt(qx * qx + qy * qy)
end

--- Whether two convex polygons, flat lists of corners, overlap; no edge of either separates them.
local function polygons_overlap(a, b)
    for pass = 1, 2 do
        local polygon = pass == 1 and a or b
        local n = #polygon / 2

        for i = 1, n do
            local j = i % n + 1
            local nx = polygon[j * 2] - polygon[i * 2]
            local ny = polygon[i * 2 - 1] - polygon[j * 2 - 1]
            local min_a, max_a = math.huge, -math.huge
            local min_b, max_b = math.huge, -math.huge

            for k = 1, #a / 2 do
                local d = a[k * 2 - 1] * nx + a[k * 2] * ny

                min_a, max_a = math.min(min_a, d), math.max(max_a, d)
            end

            for k = 1, #b / 2 do
                local d = b[k * 2 - 1] * nx + b[k * 2] * ny

                min_b, max_b = math.min(min_b, d), math.max(max_b, d)
            end

            if max_a <= min_b or max_b <= min_a then
                return false
            end
        end
    end

    return true
end

--- Distance between two convex polygons; zero when they overlap.
local function polygon_distance(a, b)
    if polygons_overlap(a, b) then
        return 0
    end

    local best = math.huge

    for pass = 1, 2 do
        local from, to = a, b

        if pass == 2 then
            from, to = b, a
        end

        local n = #to / 2

        for i = 1, #from / 2 do
            for k = 1, n do
                local l = k % n + 1

                best = math.min(best, segment_distance(from[i * 2 - 1], from[i * 2], to[k * 2 - 1], to[k * 2],
                    to[l * 2 - 1], to[l * 2]))
            end
        end
    end

    return best
end

local function box_polygon(x0, y0, x1, y1)
    return { x0, y0, x1, y0, x1, y1, x0, y1 }
end

--- The diamond the indicator's frame fills in its square.
local function diamond_polygon(left, top, size)
    local half = size * 0.5
    local cx, cy = left + half, top + half

    return { cx, cy - half, cx + half, cy, cx, cy + half, cx - half, cy }
end

--- Distance between the indicator's diamond and the radar outline; zero or less when they overlap.
local function radar_gap(left, top, indicator_size, x, y, size, style)
    local diamond = diamond_polygon(left, top, indicator_size)

    if style ~= "circle" then
        return polygon_distance(diamond, box_polygon(x, y, x + size, y + size))
    end

    local radius = size * 0.5
    local cx, cy = x + radius, y + radius
    local nearest = math.huge

    for k = 1, 4 do
        local l = k % 4 + 1

        nearest = math.min(nearest, segment_distance(cx, cy, diamond[k * 2 - 1], diamond[k * 2], diamond[l * 2 - 1],
            diamond[l * 2]))
    end

    if polygons_overlap(diamond, box_polygon(cx - 1e-6, cy - 1e-6, cx + 1e-6, cy + 1e-6)) then
        return -radius
    end

    return nearest - radius
end

--- Distance between the indicator's square and a legend box; zero when they overlap.
local function legend_gap(left, top, indicator_size, boxes, b)
    return polygon_distance(box_polygon(left, top, left + indicator_size, top + indicator_size),
        box_polygon(boxes[b * 4 - 3], boxes[b * 4 - 2], boxes[b * 4 - 1], boxes[b * 4]))
end

test("the indicator draws nothing without a state", function()
    local harness = new_indicator()

    harness.state = nil
    assert_equal(0, #harness.draw(1, 100, 100, 300), "textures without a state")
    assert_equal(1, harness.calls.state, "questions to the module")
    assert_equal(0, harness.calls.get, "a setting was read without a state")
    assert_equal(0, harness.calls.sin, "a place was looked for without a state")

    -- A frame without a UI renderer asks nothing, and a mod without the module draws nothing.
    harness.state = SAFE
    harness.indicator.draw(nil, 1, 100, 100, 300, INDICATOR_LAYER, "circle", {}, 0)
    assert_equal(1, harness.calls.state, "the module was asked without a UI renderer")
    assert_equal(0, harness.calls.textures, "textures without a UI renderer")

    local bare = new_indicator({ state_method = false })

    assert_equal(0, #bare.draw(1, 100, 100, 300), "textures of a mod without the Pox Gas module")
end)

test("outside the gas the indicator is a white frame and coral on a dark plate", function()
    local harness = new_indicator()
    local draws = harness.draw(12.5, 100, 100, 300)

    assert_equal(3, #draws, "textures of the safe look")

    for i, expected in ipairs({
        { PLATE_MATERIAL, 346, 346, INDICATOR_LAYER, 56, color_text(DARK_PLATE_COLOR) },
        { FRAME_MATERIAL, 346, 346, INDICATOR_LAYER + 1, 56, color_text(SAFE_COLOR) },
        { CORAL_MATERIAL, 363, 363, INDICATOR_LAYER + 2, 22, color_text(SAFE_COLOR) },
    }) do
        local draw = draws[i]

        assert_equal(table.concat(expected, " "), table.concat({ draw.material, draw.x, draw.y, draw.z, draw.width,
            draw.color }, " "), "texture " .. i .. " of the safe look")
        assert_equal(draw.width, draw.height, "texture " .. i .. " is not square")
        assert_true(draw.renderer == harness.ui_renderer, "texture " .. i .. " went to another renderer")
    end

    assert_equal("pox_gas_indicator_safe=255,223,229,207", table.concat(harness.color_asked, " "),
        "the colour setting asked for")
end)

test("inside a zone the plate takes the state's colour and the coral turns dark", function()
    for _, case in ipairs({
        { state = POTENTIAL, color = POTENTIAL_COLOR, asked = "pox_gas_indicator_potential=255,255,205,0" },
        { state = ACTIVE, color = ACTIVE_COLOR, asked = "pox_gas_indicator_active=255,130,220,40" },
    }) do
        local harness = new_indicator()

        harness.state = case.state

        local draws = harness.draw(1, 100, 100, 300)
        local label = "state " .. case.state

        assert_equal(3, #draws, label .. ": textures")
        assert_equal(PLATE_MATERIAL .. " " .. color_text(case.color), draws[1].material .. " " .. draws[1].color,
            label .. ": the plate")
        assert_equal(FRAME_MATERIAL .. " " .. color_text(case.color), draws[2].material .. " " .. draws[2].color,
            label .. ": the frame")
        assert_equal(CORAL_MATERIAL .. " " .. color_text(DARK_CORAL_COLOR), draws[3].material .. " " .. draws[3].color,
            label .. ": the coral")
        assert_equal("346 346 230 56", table.concat({ draws[1].x, draws[1].y, draws[1].z, draws[1].width }, " "),
            label .. ": the plate's place")
        assert_equal("346 346 231 56", table.concat({ draws[2].x, draws[2].y, draws[2].z, draws[2].width }, " "),
            label .. ": the frame's place")
        assert_equal("363 363 232 22", table.concat({ draws[3].x, draws[3].y, draws[3].z, draws[3].width }, " "),
            label .. ": the coral's place")
        assert_equal(case.asked, table.concat(harness.color_asked, " "), label .. ": the colour setting asked for")
    end

    -- The colours follow their settings, and a mod without colour settings draws the defaults.
    local colored = new_indicator({ colors = {
        pox_gas_indicator_safe = { 200, 1, 2, 3 },
        pox_gas_indicator_potential = { 201, 4, 5, 6 },
        pox_gas_indicator_imminent = { 202, 7, 8, 9 },
        pox_gas_indicator_active = { 203, 10, 11, 12 },
    } })

    assert_equal("200,1,2,3", colored.draw(1, 100, 100, 300)[2].color, "the set safe colour")
    colored.state = POTENTIAL
    assert_equal("201,4,5,6", colored.draw(1, 100, 100, 300)[1].color, "the set potential colour")
    colored.state = IMMINENT
    colored.remaining = WARNING_DURATION
    assert_equal("202,7,8,9", colored.draw(1, 100, 100, 300)[1].color, "the set imminent colour")
    colored.state = ACTIVE
    assert_equal("203,10,11,12", colored.draw(1, 100, 100, 300)[1].color, "the set active colour")

    local plain = new_indicator({ color_method = false })

    plain.state = ACTIVE
    assert_equal(color_text(ACTIVE_COLOR), plain.draw(1, 100, 100, 300)[1].color, "the colour without colour settings")
end)

test("a warning blinks red and yellow, red first and faster towards its end", function()
    local harness = new_indicator()

    harness.state = IMMINENT

    local function shows_imminent(elapsed)
        harness.remaining = WARNING_DURATION - elapsed

        local draws = harness.draw(1, 100, 100, 300)
        local color = draws[1].color

        assert_equal(color, draws[2].color, "the frame's colour is not the plate's")
        assert_equal(color_text(DARK_CORAL_COLOR), draws[3].color, "the coral of a warning")

        if color == color_text(IMMINENT_COLOR) then
            return true
        end

        assert_equal(color_text(POTENTIAL_COLOR), color, "a warning's colour")

        return false
    end

    --- The times at which a blink starts, from samples a millisecond apart.
    local function blink_starts(from, to)
        local starts = {}
        local previous = false

        for i = 0, math.floor((to - from) * 1000 + 0.5) - 1 do
            local elapsed = from + i / 1000
            local shown = shows_imminent(elapsed)

            if shown and not previous then
                starts[#starts + 1] = elapsed
            end

            previous = shown
        end

        return starts
    end

    local starts = blink_starts(0, WARNING_DURATION)

    assert_equal(17, #starts, "blinks of a warning")
    assert_equal(0, starts[1], "the first blink starts with the warning, in the imminent colour")

    -- One blink a second at the start and three at the end, rising evenly; blink k starts where
    -- t + t * t / 8.5 = k.
    local before = math.huge

    for k = 1, 16 do
        local expected = (math.sqrt(1 + 4 * k / WARNING_DURATION) - 1) * WARNING_DURATION * 0.5
        local period = starts[k + 1] - starts[k]

        assert_near(expected, starts[k + 1], 0.0011, "the start of blink " .. k + 1)
        assert_true(period < before, "blink " .. k .. " is not shorter than the one before")
        before = period
    end

    assert_near(0.904, starts[2] - starts[1], 0.002, "the first blink's length")
    assert_near(0.347, starts[17] - starts[16], 0.002, "the length of the last blink but one")
    assert_true(WARNING_DURATION - starts[17] < starts[17] - starts[16], "the last blink is not the shortest")

    -- A client's count can run out before the gas starts; the last rate is kept without a jump.
    local late = blink_starts(WARNING_DURATION - 0.0005, WARNING_DURATION + 2.9995)

    assert_equal(9, #late, "blinks in three seconds past the end")

    for k = 1, 9 do
        assert_near(WARNING_DURATION + (k - 1) / 3, late[k], 0.0011, "the start of blink " .. k .. " past the end")
    end

    -- A count above the game's warning time shows the start of the warning, without a blink.
    for tenths = 1, 60 do
        assert_equal(true, shows_imminent(-tenths / 10), "the colour " .. tenths / 10 .. " s before the count starts")
    end
end)

test("the indicator's size follows the radar size, even and within its limits", function()
    local harness = new_indicator()

    for _, case in ipairs({
        { radar = 100, size = 36, coral = 14 },
        { radar = 180, size = 36, coral = 14 },
        { radar = 200, size = 40, coral = 16 },
        { radar = 233, size = 46, coral = 18 },
        { radar = 250, size = 50, coral = 20 },
        { radar = 280, size = 56, coral = 22 },
        { radar = 300, size = 56, coral = 22 },
        { radar = 1200, size = 56, coral = 22 },
    }) do
        local draws = harness.draw(1, 400, 300, case.radar)
        local label = "radar size " .. case.radar

        assert_equal(case.size, draws[1].width, label .. ": the plate's size")
        assert_equal(case.size, draws[2].width, label .. ": the frame's size")
        assert_equal(case.coral, draws[3].width, label .. ": the coral's size")
        assert_equal(draws[1].x + (case.size - case.coral) * 0.5, draws[3].x, label .. ": the coral is not centred")
        assert_equal(draws[1].y + (case.size - case.coral) * 0.5, draws[3].y, label .. ": the coral is not centred")
    end

    for radar = 100, 320 do
        local size = select(3, harness.place(400, 300, radar))

        assert_true(size % 2 == 0 and size >= 36 and size <= 56, "radar size " .. radar .. " gave the size " .. size)
    end
end)

test("the indicator sits just outside the border at its angle, clockwise from the top", function()
    -- A radar of 300 pixels with its centre at 550, 450; the indicator is 56 pixels wide.
    for _, case in ipairs({
        { style = "circle", angle = 0, left = 522, top = 238 },
        { style = "circle", angle = 45, left = 646, top = 298 },
        { style = "circle", angle = 90, left = 706, top = 422 },
        { style = "circle", angle = 135, left = 646, top = 546 },
        { style = "circle", angle = 180, left = 522, top = 606 },
        { style = "circle", angle = 225, left = 398, top = 546 },
        { style = "circle", angle = 270, left = 338, top = 422 },
        { style = "circle", angle = 315, left = 398, top = 298 },
        { style = "square", angle = 0, left = 522, top = 238 },
        { style = "square", angle = 45, left = 690, top = 254 },
        { style = "square", angle = 90, left = 706, top = 422 },
        { style = "square", angle = 135, left = 690, top = 590 },
        { style = "square", angle = 180, left = 522, top = 606 },
        { style = "square", angle = 225, left = 354, top = 590 },
        { style = "square", angle = 270, left = 338, top = 422 },
        { style = "square", angle = 315, left = 354, top = 254 },
        { style = "auspex", angle = 135, left = 690, top = 590 },
        { style = "auspex", angle = 270, left = 338, top = 422 },
    }) do
        local harness = new_indicator({ settings = { pox_gas_indicator_angle = case.angle } })
        local left, top, size = harness.place(400, 300, 300, case.style)
        local label = case.style .. " at " .. case.angle .. " degrees"

        assert_equal(case.left .. " " .. case.top, left .. " " .. top, label .. ": the indicator's corner")
        assert_near(BORDER_GAP, radar_gap(left, top, size, 400, 300, 300, case.style), 0.75,
            label .. ": the gap to the border")
    end

    -- Without the setting the indicator sits at 135 degrees, the lower right.
    local harness = new_indicator()

    assert_equal("646 546", table.concat({ harness.place(400, 300, 300, "circle") }, " ", 1, 2), "the default place")

    -- At every angle the diamond keeps its gap to the border; on a circle it grows a little
    -- between the eight main directions, and around a box it is exact along the sides and corners.
    for _, style in ipairs({ "circle", "square" }) do
        for angle = 0, 359 do
            local swept = new_indicator({ settings = { pox_gas_indicator_angle = angle } })
            local left, top, size = swept.place(400, 300, 300, style)
            local gap = radar_gap(left, top, size, 400, 300, 300, style)
            local label = style .. " at " .. angle .. " degrees"

            assert_true(gap >= BORDER_GAP - 0.75, label .. ": the gap to the border is " .. gap)
            assert_true(gap <= BORDER_GAP + (style == "circle" and 9 or 0.75), label .. ": the gap to the border is "
                .. gap)
        end
    end
end)

test("the angle setting wraps around and is read again every thirty draws", function()
    for _, case in ipairs({
        { angle = 495, same_as = 135 },
        { angle = -90, same_as = 270 },
        { angle = 360, same_as = 0 },
        { angle = "90", same_as = 90 },
        { angle = "east", same_as = 135 },
    }) do
        local harness = new_indicator({ settings = { pox_gas_indicator_angle = case.angle } })
        local reference = new_indicator({ settings = { pox_gas_indicator_angle = case.same_as } })

        assert_equal(table.concat({ reference.place(400, 300, 300, "square") }, " "),
            table.concat({ harness.place(400, 300, 300, "square") }, " "),
            "the place for the angle " .. tostring(case.angle))
    end

    local harness = new_indicator({ settings = { pox_gas_indicator_angle = 0 } })

    assert_equal("522 238", table.concat({ harness.place(400, 300, 300) }, " ", 1, 2), "the place at the top")
    harness.settings.pox_gas_indicator_angle = 90

    for draw = 2, 30 do
        assert_equal("522 238", table.concat({ harness.place(400, 300, 300) }, " ", 1, 2),
            "the place in draw " .. draw)
    end

    assert_equal(1, harness.calls.angle, "reads of the angle setting in thirty draws")
    assert_equal("706 422", table.concat({ harness.place(400, 300, 300) }, " ", 1, 2), "the place in draw 31")
    assert_equal(2, harness.calls.angle, "reads of the angle setting in thirty-one draws")
end)

test("a legend in the indicator's way pushes it outward along its angle", function()
    -- Below a square radar, where the overview's range legend sits.
    local harness = new_indicator({ settings = { pox_gas_indicator_angle = 180 } })
    local legend = { 480, 612, 620, 640 }
    local left, top, size = harness.place(400, 300, 300, "square", legend, 1)

    assert_equal(522, left, "the indicator left its angle")
    assert_equal(645, top, "the indicator's top edge below the legend")
    assert_true(legend_gap(left, top, size, legend, 1) >= LEGEND_GAP, "the gap to the legend")

    -- A legend that is not in the way changes nothing.
    assert_equal("522 606", table.concat({ harness.place(400, 300, 300, "square", { 100, 612, 300, 640 }, 1) }, " ", 1, 2),
        "the place beside a legend out of the way")

    -- On a diagonal the indicator moves along it, past a second legend where the first one's
    -- end lies inside it, whichever of the two is listed first.
    local diagonal = new_indicator()

    assert_equal("690 590", table.concat({ diagonal.place(400, 300, 300, "square") }, " ", 1, 2),
        "the place without a legend")

    for _, boxes in ipairs({
        { 700, 610, 760, 640 },
        { 700, 610, 760, 640, 730, 650, 830, 700 },
        { 730, 650, 830, 700, 700, 610, 760, 640 },
    }) do
        local count = #boxes / 4
        local label = count .. " legends from " .. boxes[1]

        left, top, size = diagonal.place(400, 300, 300, "square", boxes, count)
        assert_equal(count == 1 and "744 644" or "804 704", left .. " " .. top, label .. ": the indicator's corner")
        assert_near(left + size * 0.5 - 550, top + size * 0.5 - 450, 1, label .. ": the indicator left its angle")

        for b = 1, count do
            assert_true(legend_gap(left, top, size, boxes, b) >= LEGEND_GAP - 0.5, label .. ": the gap to legend " .. b)
        end
    end

    -- A legend the indicator only reaches by leaving another is left as well, whichever of the
    -- two is listed first.
    for _, boxes in ipairs({
        { 480, 612, 620, 640, 480, 670, 620, 700 },
        { 480, 670, 620, 700, 480, 612, 620, 640 },
    }) do
        local label = "stacked legends from " .. boxes[2]

        left, top, size = harness.place(400, 300, 300, "square", boxes, 2)
        assert_equal("522 705", left .. " " .. top, label .. ": the indicator's corner")

        for b = 1, 2 do
            assert_true(legend_gap(left, top, size, boxes, b) >= LEGEND_GAP, label .. ": the gap to legend " .. b)
        end
    end

    -- A box the indicator has already passed on its angle is left alone.
    assert_equal("690 590", table.concat({ diagonal.place(400, 300, 300, "square", { 400, 300, 600, 500 }, 1) }, " ", 1,
        2), "the place with a box behind the indicator")
end)

--- The indicator's corner for a radar with room on every side, by angle, as an independent
-- instance of the indicator per angle places it far from every screen edge.
local function new_free_places()
    local by_angle = {}
    local shift = 20000
    local shifted = {}

    return function(x, y, size, style, angle, boxes, box_count)
        local harness = by_angle[angle]

        if harness == nil then
            harness = new_indicator({ settings = { pox_gas_indicator_angle = angle },
                resolution = { width = 60000, height = 60000, inverse_scale = 1 } })
            by_angle[angle] = harness
        end

        for b = 1, (box_count or 0) * 4 do
            shifted[b] = boxes[b] + shift
        end

        local left, top, indicator_size = harness.place(x + shift, y + shift, size, style, shifted, box_count)

        return left - shift, top - shift, indicator_size
    end
end

--- The corner the indicator has to take on a screen; the first angle that fits, the configured
-- one first and then its neighbours in steps of five degrees, clockwise before anticlockwise.
-- Returns nil where no angle fits.
local function expected_place(free_place, x, y, size, style, angle, width, height, boxes, box_count)
    for step = 0, 36 do
        for side = 1, step == 0 and 1 or 2 do
            local left, top, indicator_size = free_place(x, y, size, style,
                (angle + (side == 1 and step or -step) * 5) % 360, boxes, box_count)

            if left >= 0 and top >= 0 and left + indicator_size <= width and top + indicator_size <= height then
                return left, top
            end
        end
    end

    return nil, nil
end

test("at the screen's edge the indicator takes the nearest angle that fits, clockwise first", function()
    local free_place = new_free_places()

    -- A square radar ten pixels from the right and the bottom edge; only its top and its left
    -- have room. Both are 100 degrees away from the lower right, and the clockwise one is taken.
    local harness = new_indicator()
    local left, top, size = harness.place(1610, 770, 300, "square")
    local expected_left, expected_top = expected_place(free_place, 1610, 770, 300, "square", 135, 1920, 1080)

    assert_equal(expected_left .. " " .. expected_top, left .. " " .. top, "the place in the lower right corner")
    assert_equal("1548 1021", table.concat({ free_place(1610, 770, 300, "square", 235) }, " ", 1, 2),
        "the place 100 degrees clockwise")
    assert_equal("1861 708", table.concat({ free_place(1610, 770, 300, "square", 35) }, " ", 1, 2),
        "the place 100 degrees anticlockwise")
    assert_equal("1548 1021", left .. " " .. top, "the place is not the one 100 degrees clockwise")
    assert_true(left >= 0 and top + size <= 1080, "the indicator is off the screen")
    assert_near(BORDER_GAP, radar_gap(left, top, size, 1610, 770, 300, "square"), 0.75, "the gap to the border")

    -- One pixel less room at the bottom, and the anticlockwise one is the nearest that fits.
    left, top = harness.place(1610, 774, 300, "square")
    expected_left, expected_top = expected_place(free_place, 1610, 774, 300, "square", 135, 1920, 1080)
    assert_equal(expected_left .. " " .. expected_top, left .. " " .. top, "the place with less room at the bottom")
    assert_equal("1861 712", left .. " " .. top, "the place is not the one 100 degrees anticlockwise")

    -- With room below only, the clockwise neighbour is taken before the anticlockwise one.
    local below = new_indicator({ settings = { pox_gas_indicator_angle = 90 } })

    left, top = below.place(1610, 400, 300, "circle")
    expected_left, expected_top = expected_place(free_place, 1610, 400, 300, "circle", 90, 1920, 1080)
    assert_equal(expected_left .. " " .. expected_top, left .. " " .. top, "the place at the right edge")
    assert_true(top + 28 > 550, "the indicator did not move clockwise, down the right edge")

    -- A radar that leaves no room on any side; the configured place is moved onto the screen.
    local cramped = new_indicator({ resolution = { width = 640, height = 640, inverse_scale = 1 } })

    assert_nil(expected_place(free_place, 20, 20, 600, "square", 135, 640, 640), "an angle fits a cramped screen")
    assert_equal("584 584", table.concat({ cramped.place(20, 20, 600, "square") }, " ", 1, 2),
        "the place on a cramped screen")
    cramped.set_angle(300)
    assert_equal("0 99", table.concat({ cramped.place(20, 20, 600, "square") }, " ", 1, 2),
        "the place on a cramped screen at 300 degrees")
end)

test("the indicator stays whole on the screen and off the radar for every size, place, style and angle", function()
    local free_place = new_free_places()
    local checked = 0
    local moved = 0
    local clamped = 0

    -- Three screens of the game, the last one a UI space that is no whole number of pixels wide,
    -- and one too small for the larger radars, where no angle fits.
    for _, screen in ipairs({
        { width = 1920, height = 1080, inverse_scale = 1 },
        { width = 3440, height = 1440, inverse_scale = 0.75 },
        { width = 1366, height = 768, inverse_scale = 1.40625 },
        { width = 640, height = 640, inverse_scale = 1 },
    }) do
        local width, height = screen.width * screen.inverse_scale, screen.height * screen.inverse_scale

        for _, size in ipairs({ 100, 180, 300, 520, 900 }) do
            local far_x, far_y = width - size, height - size
            local places = {
                { 0, 0 }, { far_x * 0.5, 0 }, { far_x, 0 },
                { 0, far_y * 0.5 }, { math.floor(far_x * 0.5), math.floor(far_y * 0.5) }, { far_x, far_y * 0.5 },
                { 0, far_y }, { far_x * 0.5, far_y }, { far_x, far_y },
                { 37, 23 }, { far_x - 41, far_y - 29 }, { -30, 200 }, { far_x + 30, far_y + 40 },
            }

            for _, style in ipairs({ "circle", "square", "auspex" }) do
                for angle = 0, 345, 15 do
                    local harness = new_indicator({ settings = { pox_gas_indicator_angle = angle }, resolution = screen })

                    for p = 1, #places do
                        local x, y = places[p][1], places[p][2]

                        -- With and without the overview's two legends, below and left of the radar.
                        for legends = 0, 2, 2 do
                            local boxes = {
                                x + size * 0.5 - 70, y + size + 8, x + size * 0.5 + 70, y + size + 34,
                                x - 68, y + size * 0.5 - 50, x - 8, y + size * 0.5 + 50,
                            }
                            local left, top, indicator_size = harness.place(x, y, size, style, boxes, legends)
                            local label = string.format("%dx%d radar %d at %g,%g %s %d degrees %d legends", screen.width,
                                screen.height, size, x, y, style, angle, legends)
                            local expected_left, expected_top = expected_place(free_place, x, y, size, style, angle,
                                width, height, boxes, legends)

                            checked = checked + 1
                            assert_true(left >= 0 and top >= 0 and left + indicator_size <= width
                                and top + indicator_size <= height, label .. ": the indicator leaves the screen at "
                                .. left .. "," .. top)

                            if expected_left == nil then
                                clamped = clamped + 1
                            else
                                local free_left, free_top = free_place(x, y, size, style, angle, boxes, legends)

                                if free_left ~= left or free_top ~= top then
                                    moved = moved + 1
                                end

                                assert_true(expected_left == left and expected_top == top,
                                    label .. ": expected " .. expected_left .. "," .. expected_top .. ", got " .. left
                                    .. "," .. top)
                                assert_true(radar_gap(left, top, indicator_size, x, y, size, style) >= BORDER_GAP - 1.5,
                                    label .. ": the indicator touches the radar")

                                for b = 1, legends do
                                    assert_true(legend_gap(left, top, indicator_size, boxes, b) >= LEGEND_GAP - 1.5,
                                        label .. ": the indicator touches legend " .. b)
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    assert_equal(37440, checked, "placements checked")
    assert_true(moved > 10000, "placements that had to leave their angle")
    assert_true(clamped > 1000, "placements without a fitting angle")
end)

test("the indicator is placed again only when something its place depends on changes", function()
    local harness = new_indicator()
    local boxes = { 480, 612, 620, 640, 100, 100, 150, 150 }
    local x, y, size, style, count = 400, 300, 300, "circle", 1

    local function place()
        return harness.place(x, y, size, style, boxes, count)
    end

    place()

    local placed = harness.calls.sin

    assert_true(placed > 0, "the first draw placed nothing")

    for _ = 1, 100 do
        place()
    end

    assert_equal(placed, harness.calls.sin, "the indicator was placed again without a change")

    -- The square and the auspex radar share their border.
    style = "square"
    place()
    assert_true(harness.calls.sin > placed, "the indicator was not placed again for another border")
    placed = harness.calls.sin
    style = "auspex"
    place()
    assert_equal(placed, harness.calls.sin, "the indicator was placed again for the same border")

    for _, change in ipairs({
        { name = "the radar's left edge", apply = function()
            x = 410
        end },
        { name = "the radar's top edge", apply = function()
            y = 310
        end },
        { name = "the radar size", apply = function()
            size = 320
        end },
        { name = "the number of legends", apply = function()
            count = 2
        end },
        { name = "a legend's edge", apply = function()
            boxes[7] = 160
        end },
        { name = "the screen's width", apply = function()
            harness.resolution.width = 2560
        end },
        { name = "the screen's height", apply = function()
            harness.resolution.height = 1440
        end },
        { name = "the UI scale", apply = function()
            harness.resolution.inverse_scale = 0.75
        end },
        { name = "the angle", apply = function()
            harness.set_angle(200)
        end },
    }) do
        change.apply()
        place()
        assert_true(harness.calls.sin > placed, "the indicator was not placed again for " .. change.name)
        placed = harness.calls.sin
        place()
        place()
        assert_equal(placed, harness.calls.sin, "the indicator was placed twice for " .. change.name)
    end

    -- A game without a resolution table is taken as 1920 by 1080.
    harness.env.RESOLUTION_LOOKUP = nil
    assert_equal(3, #harness.draw(1, 400, 300, 300), "textures without a resolution table")
end)

test("a failing draw pauses the indicator and tries again", function()
    local harness = new_indicator({ settings = { debug_mode = true } })

    assert_equal(3, #harness.draw(10, 400, 300, 300), "textures before the failure")

    harness.fail_texture = "the texture was refused"
    harness.draw(10.5, 400, 300, 300)

    local attempts = harness.calls.textures

    assert_equal(1, #harness.lines, "lines for the failure")
    assert_true(harness.lines[1]:find("[Radar] pox gas indicator draw failed (paused 5s): ", 1, true) == 1
        and harness.lines[1]:find("the texture was refused", 1, true) ~= nil, "the failure line's text")

    harness.fail_texture = nil
    assert_equal(0, #harness.draw(12, 400, 300, 300), "textures during the pause")
    assert_equal(0, #harness.draw(15.4, 400, 300, 300), "textures at the end of the pause")
    assert_equal(attempts, harness.calls.textures, "a texture was tried during the pause")
    assert_equal(3, #harness.draw(15.5, 400, 300, 300), "textures after the pause")

    harness.fail_texture = "the texture was refused"
    harness.draw(16, 400, 300, 300)
    assert_equal(1, #harness.lines, "the same failure was logged twice")

    -- A time that starts over is a new session; the pause ends with the old one.
    harness.fail_texture = nil
    assert_equal(3, #harness.draw(1, 400, 300, 300), "textures in a new session")

    local quiet = new_indicator()

    quiet.fail_texture = "the texture was refused"
    quiet.draw(1, 400, 300, 300)
    assert_equal(0, #quiet.lines, "a failure was logged without debug mode")
end)

test("the render settings keep their material flags", function()
    local harness = new_indicator()
    local draws = harness.draw(1, 400, 300, 300)

    assert_equal(0, harness.ui_renderer.render_settings.material_flags, "the flags of a renderer without any")
    assert_equal(0, draws[1].flags, "the flags while the plate was drawn")

    harness.ui_renderer.render_settings.material_flags = 4
    assert_equal(4, harness.draw(2, 400, 300, 300)[3].flags, "the flags a renderer already had")

    harness.ui_renderer.render_settings = nil
    assert_equal(3, #harness.draw(3, 400, 300, 300), "textures without render settings")
end)

test("a draw of the indicator creates nothing", function()
    for _, state in ipairs({ SAFE, POTENTIAL, IMMINENT, ACTIVE }) do
        local harness = new_indicator({ plain = true })
        local draw = harness.indicator.draw
        local ui_renderer = harness.ui_renderer
        local boxes = { 480, 612, 620, 640 }
        local t = 1

        harness.state = state
        harness.remaining = WARNING_DURATION
        draw(ui_renderer, t, 400, 300, 300, INDICATOR_LAYER, "square", boxes, 1)

        local textures = harness.calls.textures

        assert_equal(0, created_kilobytes(2000, function()
            t = t + 0.016
            harness.remaining = harness.remaining - 0.004
            draw(ui_renderer, t, 400, 300, 300, INDICATOR_LAYER, "square", boxes, 1)
        end), "state " .. state .. ": kilobytes 2000 draws created")
        assert_equal(textures + 12000, harness.calls.textures, "state " .. state .. ": textures of the counted draws")
    end
end)

-- ------------------------------------------------------------------------------------------
-- Module and indicator together
-- ------------------------------------------------------------------------------------------

test("the indicator shows what the module reads of the game, from safe to harmful gas", function()
    local fog = new_fog({ volume = box_volume(0, 0, 10, 10, -1, 3) })
    local harness = new_harness({ fogs = { fog } })
    local indicator = new_indicator()

    function indicator.mod:get_pox_gas_indicator()
        return harness.mod:get_pox_gas_indicator()
    end

    local function plate_color(t)
        local draws = indicator.draw(t, 400, 300, 300)

        return draws[1] and draws[1].color or "nothing"
    end

    assert_equal("nothing", plate_color(0.5), "before the first scan")

    harness.scan(1)
    assert_equal(color_text(DARK_PLATE_COLOR), plate_color(1), "outside the gas")

    harness.player = player_at(5, 5, 0)
    harness.scan(2)
    assert_equal(color_text(POTENTIAL_COLOR), plate_color(2), "inside a zone whose gas is off")

    -- The warning runs on the gameplay clock; red at its start, yellow half a blink later.
    warn(fog)
    harness.scan(10)
    assert_equal(color_text(IMMINENT_COLOR), plate_color(10), "at the start of the warning")
    harness.clock.t = 10.6
    assert_equal(color_text(POTENTIAL_COLOR), plate_color(10.6), "0.6 seconds into the warning")
    harness.clock.t = 10.95
    assert_equal(color_text(IMMINENT_COLOR), plate_color(10.95), "0.95 seconds into the warning")

    activate(fog)
    harness.scan(18.5)
    assert_equal(color_text(ACTIVE_COLOR), plate_color(18.5), "inside harmful gas")

    harness.mutator_manager._mutators = {}
    harness.scan(19)
    assert_equal("nothing", plate_color(19), "after the mission's Pox Gas ended")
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
