-- Checks the shrines of the Defend the Faithful live event: the scan that finds them among the level
-- instances the game has spawned, how it reaches the radar, and the game's own names for them.
local EVENTS_PATH = "Radar/scripts/mods/Radar/Radar_events.lua"
local FLOORS_PATH = "Radar/scripts/mods/Radar/Radar_electric_floors.lua"
local LF = "\n"

local SHRINE_LEVEL = "content/levels/live_events/saints_grudge/live_event_saints_grudge_shrine_01"
local SHRINE_KIND = "saints_grudge_shrine"
local SHRINE_SETTING = "show_saints_grudge_shrine"
local SHRINE_ICON = "content/ui/materials/icons/mission_types/mission_type_horde"
local SHRINE_DESCRIPTION = "loc_saints_shrine_interaction_description"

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
        error((message or "condition failed") .. ": got " .. tostring(value), 2)
    end
end

local function assert_nil(actual, message)
    if actual ~= nil then
        error((message or "value is not nil") .. ": got " .. tostring(actual), 2)
    end
end

local function read_source(path)
    local file = assert(io.open(path, "rb"))
    local source = file:read("*a")

    file:close()

    return (source:gsub("\r\n", "\n"))
end

-- ------------------------------------------------------------------------------------------
-- Harness
-- ------------------------------------------------------------------------------------------

--- Builds a level instance's data the way the game's `LevelInstanceManager` keeps it.
-- The position sits in a box like the game's `Vector3Box`; `unboxes` counts how often it is read.
-- The level lists its units, which the fake `Level.units` hands back.
-- string: name level name
-- tab: position spawn position
-- ?tab: units the level's units
local function level_instance(name, position, units)
    local instance = {
        name = name,
        unboxes = 0,
        level = { units = units or {} },
    }

    instance.position_boxed = {
        unbox = function()
            instance.unboxes = instance.unboxes + 1

            return { x = position.x, y = position.y, z = position.z }
        end,
    }

    return instance
end

--- The game's `LevelInstanceManager`, reduced to the list the module reads.
-- `reads` counts how often the list was requested.
local function level_instance_manager(instances)
    local manager = {
        _spawned_level_instances = instances,
        reads = 0,
    }

    manager.spawned_level_instances = function(self)
        self.reads = self.reads + 1

        return self._spawned_level_instances
    end

    return manager
end

--- The interactee extension of a unit, reduced to what the scan asks, its description and state.
-- The state follows the game's `InteracteeExtension`, where using it once also makes it inactive.
-- string: description interaction description
local function interactee(description)
    local extension = {
        _description = description,
        _active = true,
        _used = false,
    }

    extension.description = function(self)
        return self._description
    end
    extension.active = function(self)
        return self._active
    end
    extension.used = function(self)
        return self._used
    end
    extension.set_used = function(self)
        self._used = true
        self._active = false
    end

    return extension
end

--- Builds a fake shared environment with the events module and the electric floor module installed.
-- Only the helpers the shrine scan reaches are stubbed; the area's volume reader and footprint sampler
-- are the electric floor module's own. Units are tables, alive while `alive` holds them. A unit's
-- volumes are boxes the fake `Unit` answers for, its points the bottom corners as the engine gives
-- them, and `samples` counts every inside test. With a `nav` option the nav mesh manager holds a
-- nav world whose floor height at a point `nav.floor(x, y)` gives (nil for none), and `nav_asks`
-- counts the game's `GwNavQueries.triangle_from_position` calls, which answer like the game's, with
-- the floor's height when it lies from `below` under the point to `above` over it. The local player's
-- unit carries a buff extension that reads `player.stacks` for the shrine's done buff.
-- ?tab: options `settings`, `manager` (false for no level instance manager), `no_interactee_system`,
--   `nav` (`floor` and `refuse`)
local function new_harness(options)
    options = options or {}

    local settings = options.settings or {}
    local tracked_points = {}
    local tracked_units = {}
    local instances = {}
    local alive = {}
    local interactee_map = {}
    local tags = {}
    local volumes = {}
    local level_reads = { count = 0 }
    local engine = { samples = 0, volume_asks = 0, nav_asks = 0 }
    local lines = {}
    local manager = options.manager
    local nav = options.nav
    local player = { unit = {}, buffs = true, stacks = 0, stack_reads = 0 }

    if manager == nil then
        manager = level_instance_manager(instances)
    end

    local mod = {}

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:info(text)
        lines[#lines + 1] = text
    end

    local state_managers = {}

    if manager then
        state_managers.level_instance = manager
    end

    local env = { mod = mod, Managers = { state = state_managers } }

    setmetatable(env, { __index = _G })

    env.Vector3 = function(x, y, z)
        return { x = x, y = y, z = z }
    end

    if nav then
        local nav_world = {}

        state_managers.nav_mesh = { _nav_world = nav_world }
        env.GwNavQueries = {
            triangle_from_position = function(world, point, above, below)
                assert_true(world == nav_world, "another nav world was asked")
                engine.nav_asks = engine.nav_asks + 1

                if nav.refuse then
                    error("the nav world refused the query")
                end

                local altitude = nav.floor(point.x, point.y)

                if altitude ~= nil and altitude >= point.z - below and altitude <= point.z + above then
                    return altitude
                end

                return nil
            end,
        }
    end

    local buff_extension = {
        current_stacks = function(_, buff_name)
            assert_equal("live_event_saints_grudge_shrine_buff", buff_name, "the stacks of another buff were read")
            player.stack_reads = player.stack_reads + 1

            return player.stacks
        end,
    }

    env._player_unit = function()
        return player.unit
    end

    env.ScriptUnit = {
        has_extension = function(unit, system_name)
            assert_equal("buff_system", system_name, "the player's other extension was read")

            if unit == nil or unit ~= player.unit or not player.buffs then
                return nil
            end

            return buff_extension
        end,
    }

    local function volume_of(unit, volume_name)
        local volume = volumes[unit]

        return volume ~= nil and volume_name == "volume" and volume or nil
    end

    env.Unit = {
        has_volume = function(unit, volume_name)
            engine.volume_asks = engine.volume_asks + 1

            return volume_of(unit, volume_name) ~= nil
        end,
        volume_points = function(unit, volume_name)
            local volume = assert(volume_of(unit, volume_name), "points of a missing volume")

            return {
                { x = volume.x0, y = volume.y0, z = volume.base },
                { x = volume.x1, y = volume.y0, z = volume.base },
                { x = volume.x1, y = volume.y1, z = volume.base },
                { x = volume.x0, y = volume.y1, z = volume.base },
            }
        end,
        volume_height = function(unit, volume_name)
            local volume = assert(volume_of(unit, volume_name), "height of a missing volume")

            if volume.refuse_height then
                error("the volume's height was refused")
            end

            return volume.height
        end,
        is_point_inside_volume = function(unit, volume_name, point)
            local volume = assert(volume_of(unit, volume_name), "inside test of a missing volume")

            engine.samples = engine.samples + 1

            if volume.refuse_inside then
                error("the inside test was refused")
            end

            return point.x >= volume.x0 and point.x <= volume.x1 and point.y >= volume.y0 and point.y <= volume.y1
                and point.z >= volume.base and point.z <= volume.base + volume.height
        end,
    }

    env._copy_vector3 = function(vec)
        if type(vec) ~= "table" then
            return nil
        end

        if type(vec.x) ~= "number" or type(vec.y) ~= "number" or type(vec.z) ~= "number" then
            return nil
        end

        return { x = vec.x, y = vec.y, z = vec.z }
    end

    env._kind_enabled = function(kind)
        assert_equal(SHRINE_KIND, kind, "the scan asked about another kind")

        local value = settings[SHRINE_SETTING]

        return value ~= false and value ~= "off"
    end

    env._track_point = function(id, kind, position, source, meta)
        tracked_points[id] = {
            kind = kind,
            position = position,
            source = source,
            meta = meta,
        }
    end

    -- Tracked units outlive a scan, as in the tracking layer, until the harness forgets them.
    env._track_unit = function(unit, kind, source, meta)
        tracked_units[unit] = {
            kind = kind,
            source = source,
            meta = meta,
        }
    end

    env._clear_tracked_unit_from_source = function(unit, source)
        local tracked = tracked_units[unit]

        if tracked ~= nil and tracked.source == source then
            tracked_units[unit] = nil
        end
    end

    env._safe_unit_alive = function(unit)
        return unit ~= nil and alive[unit] == true
    end

    env._safe_unit_to_extension_map = function(system_name)
        assert_equal("interactee_system", system_name, "the scan read another extension system")

        if options.no_interactee_system then
            return nil
        end

        return interactee_map
    end

    env._marked_by_player_slot_for_unit = function(unit)
        return tags[unit]
    end

    env.Level = {
        units = function(level, include_nested)
            level_reads.count = level_reads.count + 1
            level_reads.include_nested = include_nested

            if level.refuse then
                error("the level is gone")
            end

            return level.units
        end,
    }

    local chunk = assert(loadfile(EVENTS_PATH))

    chunk()(env)
    assert(loadfile(FLOORS_PATH))()(env)

    local harness = {
        env = env,
        mod = mod,
        settings = settings,
        tracked_points = tracked_points,
        tracked_units = tracked_units,
        instances = instances,
        manager = manager,
        alive = alive,
        interactee_map = interactee_map,
        tags = tags,
        volumes = volumes,
        level_reads = level_reads,
        engine = engine,
        lines = lines,
        player = player,
    }

    --- Makes a live unit carrying a box volume named `volume`, as the level's `BuffVolume` unit does.
    -- tab: box `x0`, `y0`, `x1`, `y1`, `base` and `height` in world metres
    -- treturn: tab unit
    function harness.area_unit(box)
        local unit = {}

        alive[unit] = true
        volumes[unit] = box

        return unit
    end

    --- Returns the areas the scan listed for the patch renderer, and how many.
    function harness.areas()
        local areas, count = mod:get_saints_grudge_shrine_area_patches()

        return areas, count or 0
    end

    --- Makes a live unit, with an interactee extension of the given description when one is given.
    -- ?string: description interaction description
    -- treturn: tab unit, ?tab interactee extension
    function harness.unit(description)
        local unit = {}
        local extension = description and interactee(description) or nil

        alive[unit] = true
        interactee_map[unit] = extension

        return unit, extension
    end

    --- Builds a shrine level holding the shrine's own unit and its two torches, and its buff volume when given one.
    -- tab: position spawn position
    -- ?tab: box the buff volume's box, as for `area_unit`
    -- treturn: tab level instance, tab shrine unit, tab its interactee extension, ?tab the buff volume's unit
    function harness.shrine_level(position, box)
        local shrine, extension = harness.unit(SHRINE_DESCRIPTION)
        local left_torch = harness.unit()
        local right_torch = harness.unit()
        local units = { left_torch, shrine, right_torch }
        local area_unit = nil

        if box then
            area_unit = harness.area_unit(box)
            units[#units + 1] = area_unit
        end

        return level_instance(SHRINE_LEVEL, position, units), shrine, extension, area_unit
    end

    --- Lets the interactee system be read again, for a harness made without one.
    function harness.enable_interactee_system()
        options.no_interactee_system = nil
    end

    --- Runs one droppable scan, after the wipe the real update loop does first.
    function harness.scan()
        for id in pairs(tracked_points) do
            tracked_points[id] = nil
        end

        env._scan_saints_grudge_shrines()
    end

    --- Returns the tracked points of the shrine kind, and how many there are.
    function harness.shrines()
        local shrines = {}
        local count = 0

        for id, point in pairs(tracked_points) do
            if point.kind == SHRINE_KIND then
                shrines[id] = point
                count = count + 1
            end
        end

        return shrines, count
    end

    return harness
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- The scan
-- ------------------------------------------------------------------------------------------

test("a shrine's level instance is tracked as a shrine point where the game spawned it", function()
    local harness = new_harness()

    harness.instances[7] = level_instance(SHRINE_LEVEL, { x = 12.5, y = -40, z = 3.25 })
    harness.scan()

    local point = harness.tracked_points["saints_grudge_shrine:7"]

    assert_true(point ~= nil, "the shrine was not tracked under its level id")
    assert_equal(SHRINE_KIND, point.kind, "the shrine point has the wrong kind")
    assert_equal("level_instance_manager", point.source, "the shrine point has the wrong scan source")
    assert_equal(12.5, point.position.x, "the shrine's x")
    assert_equal(-40, point.position.y, "the shrine's y")
    assert_equal(3.25, point.position.z, "the shrine's z")
    assert_nil(point.meta, "the shrine point carries meta it does not need")
end)

test("only the shrine level counts, not the other live event levels or the older Saints shrine", function()
    local harness = new_harness()

    harness.instances[2] = level_instance("content/levels/live_events/saints/live_event_saints_shrine_01",
        { x = 1, y = 1, z = 0 })
    harness.instances[3] = level_instance("content/levels/live_events/stolen_rations/stolen_rations_01_props_01",
        { x = 2, y = 2, z = 0 })
    harness.instances[4] = level_instance(SHRINE_LEVEL, { x = 3, y = 3, z = 0 })
    harness.scan()

    local _, count = harness.shrines()

    assert_equal(1, count, "shrine points")
    assert_true(harness.tracked_points["saints_grudge_shrine:4"] ~= nil, "the shrine was not tracked")
    assert_equal(0, harness.instances[2].unboxes, "the older Saints shrine's position was read")
    assert_equal(0, harness.instances[3].unboxes, "another live event level's position was read")
end)

test("every shrine gets a point of its own, and one spawned later appears on the next scan", function()
    local harness = new_harness()

    harness.instances[5] = level_instance(SHRINE_LEVEL, { x = 10, y = 0, z = 0 })
    harness.scan()

    local _, count = harness.shrines()

    assert_equal(1, count, "shrine points before the team nears the second shrine")

    harness.instances[9] = level_instance(SHRINE_LEVEL, { x = 90, y = 5, z = -2 })
    harness.scan()

    local shrines
    shrines, count = harness.shrines()

    assert_equal(2, count, "shrine points once the second shrine has spawned")
    assert_equal(10, shrines["saints_grudge_shrine:5"].position.x, "the first shrine moved")
    assert_equal(90, shrines["saints_grudge_shrine:9"].position.x, "the second shrine is not where it spawned")
end)

test("a shrine's position is read once and its point is kept for every later scan", function()
    local harness = new_harness()
    local shrine = level_instance(SHRINE_LEVEL, { x = 4, y = 5, z = 6 })

    harness.instances[3] = shrine
    harness.scan()

    local first = harness.tracked_points["saints_grudge_shrine:3"]

    harness.scan()
    harness.scan()

    local later = harness.tracked_points["saints_grudge_shrine:3"]

    assert_equal(1, shrine.unboxes, "the shrine's position was read on every scan")
    assert_true(first ~= nil and later ~= nil and first.position == later.position,
        "a later scan made the shrine a new position table")
end)

test("a position that cannot be read tracks nothing and is read again on the next scan", function()
    local harness = new_harness()
    local shrine = level_instance(SHRINE_LEVEL, { x = 1, y = 2, z = 3 })
    local unbox = shrine.position_boxed.unbox

    shrine.position_boxed.unbox = function()
        error("the box is not readable yet")
    end
    harness.instances[6] = shrine
    harness.scan()

    local _, count = harness.shrines()

    assert_equal(0, count, "a shrine without a readable position was tracked")

    shrine.position_boxed = nil
    harness.scan()
    _, count = harness.shrines()
    assert_equal(0, count, "a shrine without a position box was tracked")

    shrine.position_boxed = { unbox = unbox }
    harness.scan()
    _, count = harness.shrines()
    assert_equal(1, count, "the shrine was not tracked once its position could be read")
end)

test("with the shrines off the scan tracks nothing and leaves the game's list alone", function()
    local harness = new_harness({ settings = { [SHRINE_SETTING] = "off" } })

    harness.instances[3] = level_instance(SHRINE_LEVEL, { x = 1, y = 1, z = 1 })
    harness.scan()

    assert_nil(next(harness.tracked_points), "a shrine was tracked while the shrines are off")
    assert_equal(0, harness.manager.reads, "the level instance list was read while the shrines are off")

    harness.settings[SHRINE_SETTING] = "icon"
    harness.scan()

    local _, count = harness.shrines()

    assert_equal(1, count, "the shrine was not tracked once the shrines were on")
end)

test("a missing or failing level instance manager tracks nothing without an error", function()
    local without = new_harness({ manager = false })

    without.scan()
    assert_nil(next(without.tracked_points), "a point was tracked without a level instance manager")

    local failing = new_harness({
        manager = {
            spawned_level_instances = function()
                error("the manager is gone")
            end,
        },
    })

    failing.scan()
    assert_nil(next(failing.tracked_points), "a point was tracked from a failing level instance manager")

    local renamed = new_harness({ manager = { _spawned_level_instances = {} } })

    renamed.scan()
    assert_nil(next(renamed.tracked_points), "a point was tracked from a manager without the list method")
end)

test("the mission reset forgets the shrines, whose level ids the next mission reuses", function()
    local harness = new_harness()

    harness.instances[4] = level_instance(SHRINE_LEVEL, { x = 10, y = 10, z = 0 })
    harness.scan()
    assert_equal(10, harness.tracked_points["saints_grudge_shrine:4"].position.x, "the first mission's shrine")

    harness.env._reset_saints_grudge_shrine_state()
    harness.instances[4] = level_instance(SHRINE_LEVEL, { x = -30, y = 8, z = 1 })
    harness.scan()

    assert_equal(-30, harness.tracked_points["saints_grudge_shrine:4"].position.x,
        "the next mission's shrine kept the last mission's position")
end)

-- ------------------------------------------------------------------------------------------
-- The shrine's own unit
-- ------------------------------------------------------------------------------------------

test("a shrine whose level holds its own unit is tracked as that unit, not as a point", function()
    local harness = new_harness()
    local instance, shrine = harness.shrine_level({ x = 5, y = 6, z = 7 })

    harness.instances[3] = instance
    harness.scan()

    local tracked = harness.tracked_units[shrine]

    assert_true(tracked ~= nil, "the shrine's unit was not tracked")
    assert_equal(SHRINE_KIND, tracked.kind, "the shrine's unit has the wrong kind")
    assert_equal("level_instance_manager", tracked.source, "the shrine's unit has the wrong scan source")
    assert_nil(next(harness.tracked_points), "the shrine was tracked as a point as well")
    assert_equal(true, harness.level_reads.include_nested, "the level's units were read without its nested levels")

    local tracked_count = 0

    for _ in pairs(harness.tracked_units) do
        tracked_count = tracked_count + 1
    end

    assert_equal(1, tracked_count, "a torch was tracked as well")
end)

test("the shrine's meta says whether a player can still pray there, on every scan", function()
    local harness = new_harness()
    local instance, shrine, extension = harness.shrine_level({ x = 0, y = 0, z = 0 })

    harness.instances[3] = instance
    harness.scan()
    assert_equal(true, harness.tracked_units[shrine].meta.interactable, "a usable shrine is not interactable")

    extension._active = false
    harness.scan()
    assert_equal(false, harness.tracked_units[shrine].meta.interactable, "an inactive shrine is interactable")

    extension._active = true
    harness.scan()
    assert_equal(true, harness.tracked_units[shrine].meta.interactable, "a shrine active again is not interactable")

    extension:set_used()
    harness.scan()
    assert_equal(false, harness.tracked_units[shrine].meta.interactable, "a shrine prayed at is interactable")
    assert_equal(SHRINE_KIND, harness.tracked_units[shrine].kind, "the shrine's marker left once it was prayed at")

    extension.active = function()
        error("the extension is gone")
    end
    extension._used = false
    harness.scan()
    assert_equal(false, harness.tracked_units[shrine].meta.interactable,
        "a shrine whose state cannot be read is interactable")
end)

test("the shrine's meta follows who has tagged it", function()
    local harness = new_harness()
    local instance, shrine = harness.shrine_level({ x = 0, y = 0, z = 0 })

    harness.instances[3] = instance
    harness.scan()
    assert_nil(harness.tracked_units[shrine].meta.marked_by_player_slot, "an untagged shrine has a tagger")

    harness.tags[shrine] = 2
    harness.scan()
    assert_equal(2, harness.tracked_units[shrine].meta.marked_by_player_slot, "the tagger's slot")

    harness.tags[shrine] = nil
    harness.scan()
    assert_nil(harness.tracked_units[shrine].meta.marked_by_player_slot, "a removed tag kept its tagger")
end)

test("a shrine level's units are read once, and an interactable of another kind is not the shrine", function()
    local harness = new_harness()
    local lever = harness.unit("loc_interactable_lever")
    local instance = level_instance(SHRINE_LEVEL, { x = 0, y = 0, z = 0 }, { lever })

    harness.instances[3] = instance
    harness.scan()
    harness.scan()

    assert_equal(1, harness.level_reads.count, "the level's units were read on every scan")
    assert_nil(harness.tracked_units[lever], "an interactable of another kind was taken for the shrine")
    assert_true(harness.tracked_points["saints_grudge_shrine:3"] ~= nil,
        "a shrine level without the shrine's unit lost its point")
end)

test("the search waits for the interactee system, and a level that cannot be read keeps the point", function()
    local harness = new_harness({ no_interactee_system = true })
    local instance, shrine = harness.shrine_level({ x = 0, y = 0, z = 0 })

    harness.instances[3] = instance
    harness.scan()
    assert_equal(0, harness.level_reads.count, "the level's units were read without the interactee system")
    assert_true(harness.tracked_points["saints_grudge_shrine:3"] ~= nil, "the shrine has no point meanwhile")

    harness.enable_interactee_system()
    harness.scan()
    assert_true(harness.tracked_units[shrine] ~= nil, "the shrine's unit was not found once it could be")

    local broken = new_harness()
    local broken_instance = broken.shrine_level({ x = 0, y = 0, z = 0 })

    broken_instance.level.refuse = true
    broken.instances[4] = broken_instance
    broken.scan()
    broken.scan()
    assert_equal(1, broken.level_reads.count, "a level that cannot be read was asked again")
    assert_true(broken.tracked_points["saints_grudge_shrine:4"] ~= nil, "a level that cannot be read lost its point")
end)

test("a shrine whose unit is gone falls back to its point", function()
    local harness = new_harness()
    local instance, shrine = harness.shrine_level({ x = 8, y = 9, z = 1 })

    harness.instances[3] = instance
    harness.scan()
    harness.alive[shrine] = nil
    harness.tracked_units[shrine] = nil
    harness.scan()

    assert_nil(harness.tracked_units[shrine], "a dead shrine unit was tracked")
    assert_equal(8, harness.tracked_points["saints_grudge_shrine:3"].position.x, "the shrine's point")
end)

test("a shrine is highlightable only while a player can still pray there", function()
    local highlightable = new_harness().env._saints_grudge_shrine_highlightable

    assert_equal(true, highlightable({ kind = SHRINE_KIND, meta = { interactable = true } }), "a usable shrine")
    assert_equal(false, highlightable({ kind = SHRINE_KIND, meta = { interactable = false } }), "a used shrine")
    assert_equal(false, highlightable({ kind = SHRINE_KIND }), "a shrine point without meta")
    assert_equal(false, highlightable(nil), "no target")
end)

-- ------------------------------------------------------------------------------------------
-- The area of Zeal Of The Faithful
-- ------------------------------------------------------------------------------------------

--- The shrine level's buff volume as the level holds it, 21 m across and 1 m below to 5 m above the
-- shrine's floor, for a shrine spawned at (100, 200, 10).
local AREA_BOX = { x0 = 89, y0 = 189, x1 = 110, y1 = 210, base = 9, height = 6 }
local AREA_CELLS = 42 * 42

test("the buff volume becomes an area, listed for the renderer as its rows are sampled over a few scans", function()
    local harness = new_harness()
    local instance = harness.shrine_level({ x = 100, y = 200, z = 10 }, AREA_BOX)

    harness.instances[3] = instance
    harness.scan()

    local areas, count = harness.areas()

    assert_equal(1, count, "the area was not listed once its first rows were known")

    local area = areas[1]

    assert_equal(7, area.family, "the area's family")
    assert_equal(false, area.faint, "the area is faint")
    assert_equal(false, area.footprint_done, "the whole area was sampled in one scan")
    assert_true(harness.engine.samples <= 512 + 41, "one scan sampled more than its budget and the row it reached it in")

    local scans = 1

    while not area.footprint_done and scans < 10 do
        harness.scan()
        scans = scans + 1
    end

    assert_equal(true, area.footprint_done, "the area's footprint was never finished")
    assert_equal(4, scans, "scans the footprint took")
    assert_equal(AREA_CELLS, area.cells, "cells inside the area")
    assert_equal(AREA_CELLS, harness.engine.samples, "cells sampled")
    assert_equal(1, area.rect_count, "the square area's rectangles")
    assert_equal(89, area.rects[1], "the area's west edge")
    assert_equal(189, area.rects[2], "the area's south edge")
    assert_equal(110, area.rects[3], "the area's east edge")
    assert_equal(210, area.rects[4], "the area's north edge")
    -- Lifted to the middle of its 6 m, so the current floor band holds a player anywhere in it.
    assert_equal(12, area.rects[5], "the area's height")

    harness.scan()
    assert_equal(AREA_CELLS, harness.engine.samples, "a finished area was sampled again")
    assert_equal(1, harness.level_reads.count, "the level's units were read again")
end)

test("the area follows its own setting and the shrines', sampling nothing while either is off", function()
    local harness = new_harness({ settings = { show_saints_grudge_shrine_area = false } })

    harness.instances[3] = harness.shrine_level({ x = 100, y = 200, z = 10 }, AREA_BOX)
    harness.scan()
    assert_equal(0, select(2, harness.areas()), "an area was listed with its setting off")
    assert_equal(0, harness.engine.samples, "the area was sampled with its setting off")
    assert_nil(harness.areas(), "the renderer was handed an area list with its setting off")

    harness.settings.show_saints_grudge_shrine_area = true
    harness.scan()
    assert_equal(1, select(2, harness.areas()), "the area was not listed once its setting was on")

    harness.settings[SHRINE_SETTING] = "off"
    harness.scan()
    assert_equal(0, select(2, harness.areas()), "an area was listed with the shrines off")
end)

test("a level without the buff volume, or with one that cannot be read, draws no area", function()
    local without = new_harness()

    without.instances[3] = without.shrine_level({ x = 0, y = 0, z = 0 })
    without.scan()
    assert_equal(0, select(2, without.areas()), "an area was listed without a buff volume")

    local refused = new_harness()
    local box = { x0 = 0, y0 = 0, x1 = 4, y1 = 4, base = 0, height = 6, refuse_height = true }

    refused.instances[3] = refused.shrine_level({ x = 2, y = 2, z = 0 }, box)
    refused.scan()
    refused.scan()
    assert_equal(0, select(2, refused.areas()), "an area was listed with a volume that cannot be read")
    assert_equal(0, refused.engine.samples, "a volume that cannot be read was sampled")
end)

test("an area whose inside test fails is left out for the rest of the mission", function()
    local harness = new_harness()
    local box = { x0 = 0, y0 = 0, x1 = 4, y1 = 4, base = 0, height = 6, refuse_inside = true }

    harness.instances[3] = harness.shrine_level({ x = 2, y = 2, z = 0 }, box)
    harness.scan()
    assert_equal(0, select(2, harness.areas()), "an area was listed after its inside test failed")

    local samples = harness.engine.samples

    box.refuse_inside = nil
    harness.scan()
    assert_equal(samples, harness.engine.samples, "a failed area was sampled again")
    assert_equal(0, select(2, harness.areas()), "a failed area came back")
end)

test("the mission reset forgets the listed areas", function()
    local harness = new_harness()

    harness.instances[3] = harness.shrine_level({ x = 100, y = 200, z = 10 }, AREA_BOX)
    harness.scan()
    assert_equal(1, select(2, harness.areas()), "the area was not listed")

    harness.env._reset_saints_grudge_shrine_state()
    assert_nil(harness.areas(), "the reset kept the area")
end)

test("in debug mode the area and its finished footprint are written once", function()
    local harness = new_harness({ settings = { debug_mode = true } })

    harness.instances[3] = harness.shrine_level({ x = 100, y = 200, z = 10 }, AREA_BOX)

    for _ = 1, 5 do
        harness.scan()
    end

    assert_equal(2, #harness.lines, "lines written")
    assert_equal("[Radar] shrine area | readable=true floor=false x=89.0..110.0 y=189.0..210.0 z=12.0",
        harness.lines[1], "the area line")
    assert_equal("[Radar] shrine area footprint | cells=1764 rectangles=1", harness.lines[2], "the footprint line")
end)

-- ------------------------------------------------------------------------------------------
-- The floor the area is cut to
-- ------------------------------------------------------------------------------------------

--- The floor under `AREA_BOX`, whose volume a player's feet, lifted 0.1 m, are inside from 8.9 m to
-- 14.9 m. It holds the shrine's floor at 10 m to x = 95, a step down to 8.95 m (still in) and one to 8.85 m
-- (below), a ledge at 14.85 m (in) and one at 14.95 m (above), and a wall from x = 100.
local function area_floor(x)
    if x < 95 then
        return 10
    elseif x < 96 then
        return 8.95
    elseif x < 97 then
        return 8.85
    elseif x < 98 then
        return 14.85
    elseif x < 100 then
        return 14.95
    end

    return nil
end

--- Samples a harness's one area to the end and returns it, with the scans that took.
local function sample_area(harness)
    harness.scan()

    local areas = harness.areas()
    local area = assert(areas and areas[1], "no area was listed")
    local scans = 1

    while not area.footprint_done and scans < 20 do
        harness.scan()
        scans = scans + 1
    end

    return area, scans
end

test("the area keeps only the cells whose floor holds a player's feet inside the volume", function()
    local harness = new_harness({ nav = { floor = area_floor } })

    harness.instances[3] = harness.shrine_level({ x = 92, y = 200, z = 10 }, AREA_BOX)

    local area, scans = sample_area(harness)

    assert_equal(true, area.footprint_done, "the area's footprint was never finished")
    assert_equal(16 * 42, area.cells, "cells on the floor")
    assert_equal(2, area.rect_count, "the area's rectangles")
    assert_equal(89, area.rects[1], "the shrine floor's west edge")
    assert_equal(96, area.rects[3], "the shrine floor's east edge, before the step out of the volume")
    assert_equal(189, area.rects[2], "the shrine floor's south edge")
    assert_equal(210, area.rects[4], "the shrine floor's north edge")
    assert_equal(97, area.rects[6], "the ledge's west edge")
    assert_equal(98, area.rects[8], "the ledge's east edge")
    assert_equal(12, area.rects[10], "the ledge's height, the area's own")
    assert_equal(AREA_CELLS, harness.engine.samples, "cells sampled")
    -- The probe at the shrine, then one floor test for every cell inside the volume.
    assert_equal(1 + AREA_CELLS, harness.engine.nav_asks, "floor tests")
    -- A floor test counts as a cell, so a scan does no more engine calls than before.
    assert_equal(6, scans, "scans the footprint took")
end)

test("in debug mode the area says it is cut to the floor", function()
    local harness = new_harness({ settings = { debug_mode = true }, nav = { floor = area_floor } })

    harness.instances[3] = harness.shrine_level({ x = 92, y = 200, z = 10 }, AREA_BOX)
    sample_area(harness)

    assert_equal("[Radar] shrine area | readable=true floor=true x=89.0..110.0 y=189.0..210.0 z=12.0",
        harness.lines[1], "the area line")
    assert_equal("[Radar] shrine area footprint | cells=672 rectangles=2", harness.lines[2], "the footprint line")
end)

test("without navmesh at the shrine, or one that cannot be asked, the area is drawn uncut", function()
    local away = new_harness({ nav = { floor = area_floor } })

    away.instances[3] = away.shrine_level({ x = 105, y = 200, z = 10 }, AREA_BOX)

    local area = sample_area(away)

    assert_equal(AREA_CELLS, area.cells, "cells of an area without navmesh at its shrine")
    assert_equal(1, away.engine.nav_asks, "floor tests beyond the probe")

    local refusing = new_harness({ nav = { floor = area_floor, refuse = true } })

    refusing.instances[3] = refusing.shrine_level({ x = 92, y = 200, z = 10 }, AREA_BOX)
    area = sample_area(refusing)
    assert_equal(AREA_CELLS, area.cells, "cells of an area whose nav world refused the probe")
    assert_equal(true, area.readable, "a refused probe made the area unreadable")

    local missing = new_harness()

    missing.instances[3] = missing.shrine_level({ x = 92, y = 200, z = 10 }, AREA_BOX)
    area = sample_area(missing)
    assert_equal(AREA_CELLS, area.cells, "cells of an area without a nav mesh manager")
end)

-- ------------------------------------------------------------------------------------------
-- When a shrine's boss dies
-- ------------------------------------------------------------------------------------------

test("a prayed shrine stays through its fight and leaves with its area once the done buff's stack comes", function()
    local harness = new_harness()
    local instance, shrine, extension = harness.shrine_level({ x = 100, y = 200, z = 10 }, AREA_BOX)

    harness.instances[3] = instance
    harness.scan()
    assert_equal(0, harness.player.stack_reads, "the done buff was read before any prayer")

    extension:set_used()
    harness.scan()
    assert_true(harness.tracked_units[shrine] ~= nil, "the shrine left during its fight")
    assert_equal(1, select(2, harness.areas()), "the area left during the fight")
    assert_equal(1, harness.player.stack_reads, "the done buff was not read during the fight")

    harness.player.stacks = 1
    harness.scan()
    assert_nil(harness.tracked_units[shrine], "the shrine stayed once its boss died")
    assert_nil(harness.areas(), "the area stayed once its boss died")
    assert_nil(next(harness.tracked_points), "the shrine came back as a point")

    local reads = harness.player.stack_reads

    harness.scan()
    harness.scan()
    assert_nil(harness.tracked_units[shrine], "a closed shrine came back")
    assert_equal(reads, harness.player.stack_reads, "the done buff was read with no prayed shrine open")
end)

test("the stacks close the shrines in the order they were prayed at", function()
    local harness = new_harness()
    local first_instance, first, first_extension = harness.shrine_level({ x = 0, y = 0, z = 0 })
    local second_instance, second, second_extension = harness.shrine_level({ x = 80, y = 0, z = 0 })

    harness.instances[3] = first_instance
    harness.instances[8] = second_instance
    harness.scan()

    second_extension:set_used()
    harness.scan()
    first_extension:set_used()
    harness.scan()

    harness.player.stacks = 1
    harness.scan()
    assert_nil(harness.tracked_units[second], "the shrine prayed at first stayed")
    assert_true(harness.tracked_units[first] ~= nil, "the shrine prayed at later left with the first boss")

    harness.player.stacks = 2
    harness.scan()
    assert_nil(harness.tracked_units[first], "the shrine prayed at later stayed after its boss died")
end)

test("a usable shrine is never closed, and a stack without a prayed shrine still counts", function()
    local harness = new_harness()
    local first_instance, first, first_extension = harness.shrine_level({ x = 0, y = 0, z = 0 })
    local second_instance, second, second_extension = harness.shrine_level({ x = 80, y = 0, z = 0 })

    harness.instances[3] = first_instance
    harness.instances[8] = second_instance
    first_extension:set_used()
    -- A player respawning after two bosses died gets both stacks at once.
    harness.player.stacks = 2
    harness.scan()
    assert_nil(harness.tracked_units[first], "the prayed shrine stayed")
    assert_true(harness.tracked_units[second] ~= nil, "a shrine nobody prayed at was closed")

    second_extension:set_used()
    harness.scan()
    assert_true(harness.tracked_units[second] ~= nil, "the second shrine left on a stack already counted")

    harness.player.stacks = 3
    harness.scan()
    assert_nil(harness.tracked_units[second], "the second shrine stayed after its boss died")
end)

test("a shrine active only later is numbered by the prayer, not by when it was first seen inactive", function()
    local harness = new_harness()
    local first_instance, first, first_extension = harness.shrine_level({ x = 0, y = 0, z = 0 })
    local second_instance, second, second_extension = harness.shrine_level({ x = 80, y = 0, z = 0 })

    first_extension._active = false
    harness.instances[3] = first_instance
    harness.instances[8] = second_instance
    harness.scan()

    first_extension._active = true
    harness.scan()
    second_extension:set_used()
    harness.scan()
    first_extension:set_used()
    harness.scan()

    harness.player.stacks = 1
    harness.scan()
    assert_nil(harness.tracked_units[second], "the shrine prayed at first stayed")
    assert_true(harness.tracked_units[first] ~= nil, "the shrine first seen inactive was closed first")
end)

test("without the player's unit or buffs no shrine is closed until they can be read", function()
    local harness = new_harness()
    local instance, shrine, extension = harness.shrine_level({ x = 0, y = 0, z = 0 })
    local unit = harness.player.unit

    harness.instances[3] = instance
    extension:set_used()
    harness.player.stacks = 1
    harness.player.unit = nil
    harness.scan()
    assert_true(harness.tracked_units[shrine] ~= nil, "a shrine was closed without the player's unit")

    harness.player.unit = unit
    harness.player.buffs = false
    harness.scan()
    assert_true(harness.tracked_units[shrine] ~= nil, "a shrine was closed without the player's buffs")

    harness.player.buffs = true
    harness.scan()
    assert_nil(harness.tracked_units[shrine], "the shrine stayed once the stacks could be read")
end)

test("in debug mode a closed shrine is written once", function()
    local harness = new_harness({ settings = { debug_mode = true } })
    local instance, _, extension = harness.shrine_level({ x = 0, y = 0, z = 0 })

    harness.instances[5] = instance
    extension:set_used()
    harness.scan()
    harness.player.stacks = 1
    harness.scan()
    harness.scan()

    assert_equal(1, #harness.lines, "lines written")
    assert_equal("[Radar] shrine done | id=saints_grudge_shrine:5 prayer=1 stacks=1", harness.lines[1],
        "the closed shrine's line")
end)

test("the mission reset forgets the prayers and the stacks counted", function()
    local harness = new_harness()
    local instance, _, extension = harness.shrine_level({ x = 0, y = 0, z = 0 })

    harness.instances[3] = instance
    extension:set_used()
    harness.player.stacks = 1
    harness.scan()

    harness.env._reset_saints_grudge_shrine_state()
    harness.player.stacks = 0

    local next_instance, next_shrine, next_extension = harness.shrine_level({ x = 0, y = 0, z = 0 })

    harness.instances[3] = next_instance
    next_extension:set_used()
    harness.scan()
    assert_true(harness.tracked_units[next_shrine] ~= nil, "the next mission's prayed shrine was closed")

    harness.player.stacks = 1
    harness.scan()
    assert_nil(harness.tracked_units[next_shrine], "the next mission's first stack did not close its shrine")
end)

-- ------------------------------------------------------------------------------------------
-- Wiring
-- ------------------------------------------------------------------------------------------

test("the shrine scan rebuilds its points on the droppable tick and the mission reset clears it", function()
    local tracking_source = read_source("Radar/scripts/mods/Radar/Radar_tracking.lua")

    assert_true(tracking_source:find("            _scan_safe_route_markers()" .. LF
        .. "            _scan_saints_grudge_shrines()" .. LF
        .. "            _scan_pox_gas()" .. LF, 1, true) ~= nil,
        "the shrine scan does not run in the droppable block that rebuilds the tracked points")
    assert_true(tracking_source:find("        _reset_saints_grudge_shrine_state()" .. LF, 1, true) ~= nil,
        "the mission reset does not clear the shrines")
end)

test("the shrine kind is an Event marker shown by its own setting, in its own colour and highlight", function()
    local definitions_source = read_source("Radar/scripts/mods/Radar/Radar_enemy_definitions.lua")
    local color_settings = assert(loadfile("Radar/scripts/mods/Radar/Radar_color_settings.lua"))()

    assert_true(definitions_source:find("        saints_grudge_shrine = \"show_saints_grudge_shrine\"," .. LF, 1, true)
        ~= nil, "the shrine kind has no setting")
    assert_true(definitions_source:find("        saints_grudge_shrine = \"event_group\"," .. LF, 1, true) ~= nil,
        "the shrine kind is not in the Event group")
    assert_true(definitions_source:find("        \"saints_grudge_shrine\"," .. LF, 1, true) ~= nil,
        "the shrine kind has no highlight colour")
    assert_equal("saints_grudge_shrine_marker", color_settings.marker_prefix_by_kind.saints_grudge_shrine,
        "the shrine kind has no marker colour of its own")
    assert_equal("saints_grudge_shrine_highlight", color_settings.marker_highlight_prefix_by_kind.saints_grudge_shrine,
        "the shrine kind has no highlight colour of its own")
end)

test("the shrine is drawn with the game's horde mission icon at 28, from a package Radar loads", function()
    local hud_source = read_source("Radar/scripts/mods/Radar/ui/Radar_hud_element.lua")
    local mod_source = read_source("Radar/Radar.mod")
    local presentation = hud_source:match(LF .. "    saints_grudge_shrine = {" .. LF .. "(.-)" .. LF .. "    },")

    assert_true(presentation ~= nil, "the shrine kind has no presentation")
    assert_true(presentation:find('icon = "' .. SHRINE_ICON .. '",', 1, true) ~= nil,
        "the shrine is not drawn with the horde mission icon")
    assert_true(presentation:find("size = 28,", 1, true) ~= nil, "the shrine is not drawn at size 28")
    -- The icon ships in the mission board's package as well as the HUD's objective feed.
    assert_true(mod_source:find('"packages/ui/views/mission_board_view/mission_board_view",', 1, true) ~= nil,
        "Radar.mod no longer loads the package the shrine icon comes from")
end)

-- ------------------------------------------------------------------------------------------
-- The game's names
-- ------------------------------------------------------------------------------------------

--- The game's name for the shrines (from `loc_saints_grudge_condition_community`, "Defend the Shrines
-- of Saint Messelina") and for the event (`loc_saints_grudge_name`), in every language, as the
-- 1.14.1 localization export has them.
local GAME_NAMES = {
    en = { "Shrines of Saint Messelina", "Defend the Faithful" },
    fr = { "anctuaires de Sainte Messelina", "Défense des fidèles" },
    de = { "Schreine der Heiligen Messelina", "Verteidige die Gläubigen" },
    it = { "antuari di Santa Messelina", "Difendi i fedeli" },
    es = { "emplos de santa Messelina", "Defiende a los fieles" },
    pl = { "apliczki świętej Messeliny", "Obrona wiernych" },
    ["pt-br"] = { "antuários de Santa Messelina", "Defenda os Fiéis" },
    ru = { "вятилища святой Месселины", "Защита праведных" },
    ja = { "聖メッセリナの神殿", "信徒を守れ" },
    ko = { "성 메셀리나의 성소", "믿음을 수호하라" },
    ["zh-cn"] = { "圣梅塞莉娜的神龛", "守护信众" },
    ["zh-tw"] = { "聖梅塞利娜的聖壇", "守護信眾" },
}

test("the label names the shrines and the tooltip the event as the game does, in every language", function()
    -- Some tooltips name game terms through the game's own Localize, which only the game has.
    local previous_localize = _G.Localize

    _G.Localize = function(key)
        return key
    end

    local localization = assert(loadfile("Radar/scripts/mods/Radar/Radar_localization.lua"))()

    _G.Localize = previous_localize

    local label = localization[SHRINE_SETTING] or {}
    local tooltip = localization[SHRINE_SETTING .. "_tooltip"] or {}
    local languages = 0

    for language, names in pairs(GAME_NAMES) do
        local label_text = label[language]
        local tooltip_text = tooltip[language]

        languages = languages + 1
        assert_true(type(label_text) == "string" and label_text:find(names[1], 1, true) ~= nil,
            "the " .. language .. " label does not name the shrines as the game does")
        assert_true(type(tooltip_text) == "string" and tooltip_text:find(names[1], 1, true) ~= nil
            and tooltip_text:find(names[2], 1, true) ~= nil,
            "the " .. language .. " tooltip does not name the shrines and the event as the game does")
        assert_true(label_text:find("%", 1, true) == nil and tooltip_text:find("%", 1, true) == nil,
            "the " .. language .. " texts hold a % that DMF's string.format would read")
    end

    assert_equal(12, languages, "languages checked")
end)

-- ------------------------------------------------------------------------------------------
-- Runner
-- ------------------------------------------------------------------------------------------

local failures = {}

for i = 1, #tests do
    local current = tests[i]
    local ok, failure = xpcall(current.fn, debug.traceback)

    if ok then
        io.write("PASS ", current.name, "\n")
    else
        failures[#failures + 1] = current.name .. "\n" .. tostring(failure)
        io.write("FAIL ", current.name, "\n")
    end
end

io.write("\n")

if #failures > 0 then
    for i = 1, #failures do
        io.write(failures[i], "\n\n")
    end

    io.write(tostring(#failures), " of ", tostring(#tests), " tests failed\n")
    os.exit(1)
end

io.write(tostring(#tests), " tests passed\n")
