-- Pox Gas on the radar: Nurgle coral markers by phase and the tint of Live scan floor in active gas.
-- Installs the real Pox Gas module into a fake shared environment with a fake mutator manager,
-- component system, fog and coral components and gas volumes, and draws its floor cover with the
-- real navmesh renderer and triangle clipper against a recording GUI.

local POX_GAS_PATH = "Radar/scripts/mods/Radar/Radar_pox_gas.lua"
local RENDERER_PATH = "Radar/scripts/mods/Radar/ui/Radar_navmesh_renderer.lua"
local CLIPPER_PATH = "Radar/scripts/mods/Radar/ui/Radar_triangle_clipper.lua"

local CORAL_KIND = "hazard_pox_gas_coral"
local CORAL_WARNING_KIND = "hazard_pox_gas_coral_warning"
local CORAL_ACTIVE_KIND = "hazard_pox_gas_coral_active"

-- What the module may sample in one call of the floor cover, plus the triangle that reaches the
-- budget, which is finished first.
local SAMPLE_BUDGET = 256
local SAMPLE_BUDGET_SLACK = 64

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
    if actual == nil or math.abs(expected - actual) > tolerance then
        error(string.format("%s: expected %.4f within %.4f, got %s", message or "values differ", expected, tolerance,
            tostring(actual)), 2)
    end
end

-- ------------------------------------------------------------------------------------------
-- Geometry helpers
-- ------------------------------------------------------------------------------------------

--- Geometry in the shape `Radar_navmesh.lua` builds, with one bucket per 16 m cell.
local function new_geometry(triangles, revision)
    local geometry = {
        ax = {}, ay = {}, az = {},
        bx = {}, by = {}, bz = {},
        cx = {}, cy = {}, cz = {},
        mid_x = {}, mid_y = {}, mid_z = {},
        radius = {},
        count = #triangles,
        max_radius = 0,
        cell_size = 16,
        buckets = {},
        revision = revision or 1,
    }

    for i = 1, #triangles do
        local t = triangles[i]
        local mid_x = (t[1] + t[4] + t[7]) / 3
        local mid_y = (t[2] + t[5] + t[8]) / 3
        local radius = 0

        geometry.ax[i], geometry.ay[i], geometry.az[i] = t[1], t[2], t[3]
        geometry.bx[i], geometry.by[i], geometry.bz[i] = t[4], t[5], t[6]
        geometry.cx[i], geometry.cy[i], geometry.cz[i] = t[7], t[8], t[9]
        geometry.mid_x[i], geometry.mid_y[i] = mid_x, mid_y
        geometry.mid_z[i] = (t[3] + t[6] + t[9]) / 3

        for v = 0, 2 do
            local dx, dy = t[v * 3 + 1] - mid_x, t[v * 3 + 2] - mid_y

            radius = math.max(radius, math.sqrt(dx * dx + dy * dy))
        end

        geometry.radius[i] = radius
        geometry.max_radius = math.max(geometry.max_radius, radius)

        local key = math.floor(mid_x / 16) .. ":" .. math.floor(mid_y / 16)
        local bucket = geometry.buckets[key]

        if not bucket then
            bucket = {}
            geometry.buckets[key] = bucket
        end

        bucket[#bucket + 1] = i
    end

    return geometry
end

--- A flat floor of square cells cut into two triangles each.
local function grid_floor(x0, y0, x1, y1, step, z, triangles)
    triangles = triangles or {}

    local x = x0

    while x < x1 - 1e-9 do
        local y = y0

        while y < y1 - 1e-9 do
            triangles[#triangles + 1] = { x, y, z, x + step, y, z, x + step, y + step, z }
            triangles[#triangles + 1] = { x, y, z, x + step, y + step, z, x, y + step, z }
            y = y + step
        end

        x = x + step
    end

    return triangles
end

local function polygon_area(points)
    local area = 0
    local n = #points / 2

    for i = 1, n do
        local j = i % n + 1

        area = area + points[i * 2 - 1] * points[j * 2] - points[j * 2 - 1] * points[i * 2]
    end

    return math.abs(area) * 0.5
end

--- Clips a convex polygon to one side of an axis-aligned line (Sutherland-Hodgman step).
local function clip_axis(points, axis, limit, keep_below)
    local out = {}
    local n = #points / 2

    for i = 1, n do
        local j = i % n + 1
        local px, py = points[i * 2 - 1], points[i * 2]
        local qx, qy = points[j * 2 - 1], points[j * 2]
        local pd = (axis == 1 and px or py) - limit
        local qd = (axis == 1 and qx or qy) - limit

        if not keep_below then
            pd, qd = -pd, -qd
        end

        if pd <= 0 then
            out[#out + 1] = px
            out[#out + 1] = py
        end

        if (pd <= 0) ~= (qd <= 0) then
            local f = pd / (pd - qd)

            out[#out + 1] = px + (qx - px) * f
            out[#out + 1] = py + (qy - py) * f
        end
    end

    return out
end

--- Area of a triangle's part inside a rectangle, seen from above.
local function area_in_rect(x1, y1, x2, y2, x3, y3, rect)
    local points = { x1, y1, x2, y2, x3, y3 }

    points = clip_axis(points, 1, rect.x1, true)
    points = #points >= 6 and clip_axis(points, 1, rect.x0, false) or points
    points = #points >= 6 and clip_axis(points, 2, rect.y1, true) or points
    points = #points >= 6 and clip_axis(points, 2, rect.y0, false) or points

    return #points >= 6 and polygon_area(points) or 0
end

--- Area a cover entry tints of its triangle.
local function covered_area(geometry, i, entry)
    if entry == nil then
        return 0
    end

    if entry == true then
        return polygon_area({ geometry.ax[i], geometry.ay[i], geometry.bx[i], geometry.by[i], geometry.cx[i],
            geometry.cy[i] })
    end

    local area = 0

    assert_true(type(entry) == "table" and type(entry.n) == "number" and entry.n % 6 == 0 and entry.n > 0,
        "a cut triangle's pieces are not a flat list of six numbers per piece")

    for p = 1, entry.n, 6 do
        area = area + polygon_area({ entry[p], entry[p + 1], entry[p + 2], entry[p + 3], entry[p + 4], entry[p + 5] })
    end

    return area
end

local function total_covered_area(geometry, cover)
    local area = 0

    for i, entry in pairs(cover or {}) do
        area = area + covered_area(geometry, i, entry)
    end

    return area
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

--- Builds a fog unit with its fog component and, unless told otherwise, a `BuffVolume` and a volume.
-- tab: options `section`, `id`, `position`, `volume` (`x0`, `y0`, `x1`, `y1`, `bottom`, `top`; false for
-- none) and `buff_volume` (false for none, "inverse" for an inverted one)
local function new_fog(options)
    local fog = new_component("ToxicGasFog", { section = options.section or 1, id = options.id or 1 })
    local unit = {
        label = "fog",
        position = options.position or { x = 0, y = 0, z = 0 },
        components = { fog },
        fog = fog,
        samples = 0,
    }

    if options.volume ~= false then
        unit.volume = options.volume or { x0 = 0, y0 = 0, x1 = 10, y1 = 10, bottom = -1, top = 3 }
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

local function new_coral(options)
    local coral = new_component("ToxicGasCorals", { section_id = options.section or 1, id = options.id or 1 })

    return {
        label = "coral",
        position = options.position or { x = 1, y = 2, z = 0 },
        components = { coral },
        coral = coral,
    }
end

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `settings`, `mutators` (names of the mission's mutators; Pox Gas by default), `fogs`,
-- `corals`, `triangles` and `player`
local function new_harness(options)
    options = options or {}

    local settings = options.settings or {}
    local calls = { get_units = 0, get_components = 0, samples = 0, volume_points = 0, kind_enabled = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        tracked_points = {},
        lines = {},
        clock = { t = 0 },
        fogs = options.fogs or {},
        corals = options.corals or {},
        alive = {},
        player = options.player or { usable = true, position = { x = 0, y = 0, z = 0 } },
        geometry = new_geometry(options.triangles or {}),
        previous_on_disabled_calls = 0,
    }
    local mod = {}
    local mutators = {}

    for _, name in ipairs(options.mutators or { "mutator_toxic_gas_volumes" }) do
        mutators[name] = {}
    end

    harness.mutator_manager = {
        _mutators = mutators,
        mutator = function(self, name)
            return self._mutators[name]
        end,
    }

    for _, unit in ipairs(harness.fogs) do
        harness.alive[unit] = true
    end

    for _, unit in ipairs(harness.corals) do
        harness.alive[unit] = true
    end

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    function mod:get_navmesh_nearby_buckets(x, y, range, out_buckets)
        local n = 0

        harness.bucket_query = { x = x, y = y, range = range }

        for _, bucket in pairs(harness.geometry.buckets) do
            n = n + 1
            out_buckets[n] = bucket
        end

        return n
    end

    mod.on_disabled = function()
        harness.previous_on_disabled_calls = harness.previous_on_disabled_calls + 1
    end

    harness.component_system = {
        get_units_from_component_name = function(_, name)
            calls.get_units = calls.get_units + 1

            if harness.fail_get_units then
                error("component system refused")
            end

            return name == "ToxicGasFog" and harness.fogs or name == "ToxicGasCorals" and harness.corals or {}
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

    local env = {
        mod = mod,
        Managers = { state = { mutator = harness.mutator_manager } },
        ALIVE = harness.alive,
        Vector3 = function(x, y, z)
            return { x = x, y = y, z = z }
        end,
        Unit = {
            has_volume = function(unit, name)
                return name == "volume" and unit.volume ~= nil
            end,
            volume_points = function(unit, name)
                local volume = unit.volume

                assert(name == "volume", "another volume was asked for")
                calls.volume_points = calls.volume_points + 1

                return {
                    { x = volume.x0, y = volume.y0, z = volume.bottom },
                    { x = volume.x1, y = volume.y0, z = volume.bottom },
                    { x = volume.x1, y = volume.y1, z = volume.bottom },
                    { x = volume.x0, y = volume.y1, z = volume.bottom },
                }
            end,
            volume_height = function(unit)
                return unit.volume.top - unit.volume.bottom
            end,
            is_point_inside_volume = function(unit, name, point)
                local volume = unit.volume

                assert(name == "volume", "another volume was asked for")
                calls.samples = calls.samples + 1
                unit.samples = unit.samples + 1

                if volume.refuses then
                    error("volume test refused")
                end

                return point.x >= volume.x0 and point.x <= volume.x1 and point.y >= volume.y0 and point.y <= volume.y1
                    and point.z >= volume.bottom and point.z <= volume.top
            end,
        },
    }

    setmetatable(env, { __index = _G })

    env._safe_extension_system = function(name)
        return name == "component_system" and harness.component_system or nil
    end

    env._safe_unit_alive = function(unit)
        return unit and harness.alive[unit]
    end

    env._safe_unit_position = function(unit)
        if not (unit and harness.alive[unit]) then
            return nil
        end

        return { x = unit.position.x, y = unit.position.y, z = unit.position.z }
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    env._radar_player = function()
        return harness.player
    end

    env._kind_enabled = function(kind)
        calls.kind_enabled = calls.kind_enabled + 1
        assert(kind == CORAL_KIND, "the coral setting was asked for another kind")

        return settings.show_pox_gas_corals ~= "off"
    end

    env._track_point = function(id, kind, position, source, meta)
        harness.tracked_points[id] = { kind = kind, position = position, source = source, meta = meta }
    end

    assert(loadfile(POX_GAS_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Runs one droppable scan, after the wipe the real update loop does first.
    function harness.scan(t)
        if t then
            harness.clock.t = t
        end

        for id in pairs(harness.tracked_points) do
            harness.tracked_points[id] = nil
        end

        env._scan_pox_gas()
    end

    --- Asks for the floor cover once, as one Live scan draw does.
    function harness.cover()
        return mod:get_pox_gas_floor_cover(harness.geometry)
    end

    --- Asks for the floor cover until no call takes another sample, and returns the last answer.
    function harness.settle()
        local cover, revision

        for _ = 1, 400 do
            local before = calls.samples

            cover, revision = harness.cover()

            if calls.samples == before then
                return cover, revision
            end
        end

        error("the footprints never finished", 2)
    end

    function harness.point_of(unit)
        for _, point in pairs(harness.tracked_points) do
            if point.position.x == unit.position.x and point.position.y == unit.position.y then
                return point
            end
        end

        return nil
    end

    function harness.point_count()
        local count = 0

        for _ in pairs(harness.tracked_points) do
            count = count + 1
        end

        return count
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

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- The scope gate and the two options
-- ------------------------------------------------------------------------------------------

test("outside a Pox Gas mission nothing is read, the Twins' and Expedition gas included", function()
    for _, mutators in ipairs({ {}, { "mutator_toxic_gas_twins" }, { "mutator_add_resistance" } }) do
        local fog = new_fog({})
        local harness = new_harness({ mutators = mutators, fogs = { fog }, corals = { new_coral({}) } })

        fog.fog._volume_enabled = true
        harness.scan(1)
        harness.scan(2)

        assert_equal(0, harness.calls.get_units, "the component system was asked")
        assert_equal(0, harness.calls.kind_enabled, "a setting was read before the gate")
        assert_equal(0, harness.point_count(), "a coral was tracked")
        assert_nil(harness.cover(), "a cover was reported")
        assert_equal(0, harness.calls.samples, "a volume was sampled")
    end

    local harness = new_harness({ fogs = { new_fog({}) } })

    harness.env.Managers.state.mutator = nil
    harness.scan(1)
    assert_equal(0, harness.calls.get_units, "the component system was asked without a mutator manager")
end)

test("a Pox Gas combination is in scope through the same mutator", function()
    local coral = new_coral({})
    local harness = new_harness({
        mutators = { "mutator_toxic_gas_volumes", "mutator_cultist_grenadier" },
        fogs = { new_fog({}) },
        corals = { coral },
    })

    harness.scan(1)
    assert_equal(1, harness.point_count(), "the coral of a combined condition is missing")
end)

test("with both options off nothing is discovered or drawn", function()
    local fog = new_fog({})
    local harness = new_harness({
        settings = { show_pox_gas_corals = "off", show_pox_gas_floor = false },
        fogs = { fog },
        corals = { new_coral({}) },
        triangles = grid_floor(0, 0, 4, 4, 1, 0),
    })

    fog.fog._volume_enabled = true
    harness.scan(1)

    assert_equal(0, harness.calls.get_units, "the component system was asked")
    assert_equal(0, harness.point_count(), "a coral was tracked")
    assert_nil(harness.cover(), "a cover was reported")
    assert_equal(0, harness.calls.samples, "a volume was sampled")

    -- Switching one on reads the mission on the next scan, and switching both off drops it again.
    harness.settings.show_pox_gas_corals = "icon_only"
    harness.scan(2)
    assert_equal(1, harness.point_count(), "the coral did not appear with its option")
    assert_nil(harness.cover(), "the floor was covered with the tint off")
    assert_equal(0, harness.calls.samples, "a volume was sampled with the tint off")

    harness.settings.show_pox_gas_corals = "off"

    local asked = harness.calls.get_units

    harness.scan(3)
    assert_equal(asked, harness.calls.get_units, "the component system was asked with both options off again")
    assert_equal(0, harness.point_count(), "a coral stayed with both options off")
end)

test("each option works without the other", function()
    local fog = new_fog({})
    local coral = new_coral({})
    local triangles = grid_floor(0, 0, 4, 4, 1, 0)
    local markers_only = new_harness({ settings = { show_pox_gas_floor = false }, fogs = { fog }, corals = { coral },
        triangles = triangles })

    fog.fog._volume_enabled = true
    markers_only.scan(1)
    assert_equal(CORAL_ACTIVE_KIND, markers_only.point_of(coral).kind, "the coral without the tint")
    assert_nil(markers_only.settle(), "the tint with its option off")
    assert_equal(0, markers_only.calls.samples, "a volume was sampled with the tint off")

    local tint_only = new_harness({ settings = { show_pox_gas_corals = "off" }, fogs = { fog }, corals = { coral },
        triangles = triangles })

    tint_only.scan(1)
    assert_equal(0, tint_only.point_count(), "a coral was tracked with its option off")
    assert_true(tint_only.settle() ~= nil, "the tint without the corals")
end)

-- ------------------------------------------------------------------------------------------
-- Coral markers
-- ------------------------------------------------------------------------------------------

test("a coral's kind follows the phase of its gas through a whole cycle", function()
    local fog = new_fog({ section = 2, id = 3 })
    local coral = new_coral({ section = 2, id = 3, position = { x = 7, y = -4, z = 1.5 } })
    local harness = new_harness({ fogs = { fog }, corals = { coral } })

    harness.scan(1)

    local point = harness.point_of(coral)

    assert_equal(CORAL_KIND, point.kind, "a dormant coral")
    assert_equal("pox_gas", point.source, "the scan source")
    assert_equal(7, point.position.x, "position x")
    assert_equal(-4, point.position.y, "position y")
    assert_equal(1.5, point.position.z, "position z")
    assert_nil(point.meta, "a coral point needs no meta")

    -- The server starts the low gas on the fog and on its corals.
    fog.fog._low_gas_created = true
    coral.coral._low_gas_created = true
    harness.scan(2)
    assert_equal(CORAL_WARNING_KIND, harness.point_of(coral).kind, "a warning coral")

    -- The cloud turns on; both warnings end in the same step.
    fog.fog._volume_enabled = true
    fog.fog._low_gas_created = nil
    coral.coral._low_gas_created = nil
    harness.scan(3)
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, "an active coral")

    -- A fading cloud is still on until the game switches it off.
    fog.fog._fade_time = 3.2
    harness.scan(4)
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, "a fading cloud's coral")

    fog.fog._fade_time = nil
    fog.fog._volume_enabled = false
    harness.scan(5)
    assert_equal(CORAL_KIND, harness.point_of(coral).kind, "a coral whose gas was switched off")

    local first_id, second_id

    for id in pairs(harness.tracked_points) do
        first_id = id
    end

    harness.scan(6)

    for id in pairs(harness.tracked_points) do
        second_id = id
    end

    assert_equal(first_id, second_id, "the point id changed between scans")
end)

test("either warning is enough, and a join in progress reads what the game replays", function()
    local fog = new_fog({})
    local coral = new_coral({})
    local harness = new_harness({ fogs = { fog }, corals = { coral } })

    fog.fog._low_gas_created = true
    harness.scan(1)
    assert_equal(CORAL_WARNING_KIND, harness.point_of(coral).kind, "the fog's warning alone")

    fog.fog._low_gas_created = nil
    coral.coral._low_gas_created = true
    harness.scan(2)
    assert_equal(CORAL_WARNING_KIND, harness.point_of(coral).kind, "the coral's warning alone")

    -- Joining during a warning, neither flag was ever set here; the coral stays plain.
    coral.coral._low_gas_created = nil
    harness.scan(3)
    assert_equal(CORAL_KIND, harness.point_of(coral).kind, "a warning the join missed")

    -- Joining during active gas, the game replays the fog's visibility and nothing else.
    fog.fog._volume_enabled = true
    harness.scan(4)
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, "active gas after a join")
end)

test("corals follow their own group, and one without a cloud stays plain", function()
    local fog_a = new_fog({ section = 1, id = 1 })
    local fog_a2 = new_fog({ section = 1, id = 1, position = { x = 20, y = 0, z = 0 } })
    local fog_b = new_fog({ section = 1, id = 2, position = { x = 40, y = 0, z = 0 } })
    local coral_a = new_coral({ section = 1, id = 1, position = { x = 1, y = 1, z = 0 } })
    local coral_b = new_coral({ section = 1, id = 2, position = { x = 41, y = 1, z = 0 } })
    local coral_alone = new_coral({ section = 9, id = 9, position = { x = 90, y = 1, z = 0 } })
    local harness = new_harness({ fogs = { fog_a, fog_a2, fog_b }, corals = { coral_a, coral_b, coral_alone } })

    -- The second fog of group 1/1 is the one that is on.
    fog_a2.fog._volume_enabled = true
    fog_b.fog._low_gas_created = true
    harness.scan(1)

    assert_equal(3, harness.point_count(), "every coral is tracked")
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral_a).kind, "a coral with one fog of its group on")
    assert_equal(CORAL_WARNING_KIND, harness.point_of(coral_b).kind, "a coral of the warning group")
    assert_equal(CORAL_KIND, harness.point_of(coral_alone).kind, "a coral without a cloud")

    -- Its own warning still shows on a coral no cloud is linked to.
    coral_alone.coral._low_gas_created = true
    harness.scan(2)
    assert_equal(CORAL_WARNING_KIND, harness.point_of(coral_alone).kind, "an unlinked coral's own warning")
end)

test("the mission is discovered once, and again when its units change", function()
    local fog = new_fog({})
    local coral = new_coral({})
    local harness = new_harness({ fogs = { fog }, corals = { coral } })

    harness.scan(1)

    local discovered = harness.calls.get_components

    assert_true(discovered > 0, "nothing was discovered")

    for t = 2, 6 do
        harness.scan(t)
    end

    assert_equal(discovered, harness.calls.get_components, "a later scan read the components again")

    -- A coral that arrives later is picked up.
    local late_coral = new_coral({ position = { x = 30, y = 30, z = 0 } })

    harness.corals[#harness.corals + 1] = late_coral
    harness.alive[late_coral] = true
    harness.scan(7)

    assert_equal(2, harness.point_count(), "a coral that arrived later is missing")
    assert_true(harness.calls.get_components > discovered, "the new unit list was not read")
end)

test("destroyed components, dead units and missing data are left alone", function()
    local fog = new_fog({})
    local coral = new_coral({})
    local dead_coral = new_coral({ position = { x = 50, y = 50, z = 0 } })
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { fog }, corals = { coral, dead_coral } })

    fog.fog._volume_enabled = true
    harness.scan(1)
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, "before anything is destroyed")

    -- The game swaps a deleted component's metatable for one that raises on every read.
    local destroyed = { __index = function(_, key)
        error("Tried accessing " .. tostring(key) .. " on destroyed component")
    end }

    setmetatable(fog.fog, destroyed)
    setmetatable(coral.coral, destroyed)
    fog.fog._volume_enabled = nil
    harness.alive[dead_coral] = nil
    harness.scan(2)

    assert_equal(0, harness.lines_with("failed"), "reading a destroyed component failed")
    assert_equal(CORAL_KIND, harness.point_of(coral).kind, "a coral of a destroyed fog")
    assert_nil(harness.point_of(dead_coral), "a coral whose unit is gone was tracked")

    -- A fog unit that is gone counts as off and makes the next scan discover again.
    setmetatable(fog.fog, Component)
    fog.fog._volume_enabled = true
    harness.alive[fog] = nil

    local discovered = harness.calls.get_components

    harness.scan(3)
    assert_equal(CORAL_KIND, harness.point_of(coral).kind, "a coral of a fog whose unit is gone")
    harness.scan(4)
    assert_true(harness.calls.get_components > discovered, "a gone unit did not trigger a new discovery")

    -- Components without ids are discovered without a group.
    local nameless_fog = new_fog({ position = { x = 70, y = 0, z = 0 } })
    local nameless_coral = new_coral({ position = { x = 71, y = 0, z = 0 } })

    nameless_fog.fog.data = {}
    nameless_coral.coral.data = {}

    local nameless = new_harness({ settings = { debug_mode = true }, fogs = { nameless_fog },
        corals = { nameless_coral } })

    nameless_fog.fog._volume_enabled = true
    nameless.scan(1)
    assert_equal(CORAL_KIND, nameless.point_of(nameless_coral).kind, "a coral without ids")
    assert_equal(0, nameless.lines_with("failed"), "components without ids failed the scan")
end)

test("a failing scan drops what it held, rests and tries again", function()
    local fog = new_fog({})
    local coral = new_coral({})
    local harness = new_harness({ settings = { debug_mode = true }, fogs = { fog }, corals = { coral },
        triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    fog.fog._volume_enabled = true
    harness.scan(1)
    assert_true(harness.settle() ~= nil, "the floor is covered before the failure")

    harness.fail_get_units = true
    harness.scan(2)
    assert_equal(0, harness.point_count(), "a coral was tracked by a failing scan")
    assert_nil(harness.cover(), "the cover outlived the failure")
    assert_equal(1, harness.lines_with("[Radar] pox gas scan failed"), "the failure was not logged")

    local asked = harness.calls.get_units

    harness.scan(4)
    harness.scan(6.9)
    assert_equal(asked, harness.calls.get_units, "the scan did not rest after failing")

    harness.scan(7.1)
    assert_true(harness.calls.get_units > asked, "the scan never tried again")
    assert_equal(1, harness.lines_with("[Radar] pox gas scan failed"), "the same failure was logged twice")

    harness.fail_get_units = false
    harness.scan(12.2)
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, "the scan did not recover")
    assert_true(harness.settle() ~= nil, "the cover did not come back")
end)

-- ------------------------------------------------------------------------------------------
-- The floor cover
-- ------------------------------------------------------------------------------------------

local GAS_RECT = { x0 = 4.3, y0 = 5.2, x1 = 14.6, y1 = 13.7 }

local function gas_volume(rect, bottom, top)
    return { x0 = rect.x0, y0 = rect.y0, x1 = rect.x1, y1 = rect.y1, bottom = bottom or -1, top = top or 3 }
end

test("the floor in active gas is covered: whole triangles inside, cut ones along the boundary", function()
    local fog = new_fog({ volume = gas_volume(GAS_RECT) })
    local harness = new_harness({ fogs = { fog }, triangles = grid_floor(0, 0, 20, 20, 1, 0) })
    local geometry = harness.geometry

    fog.fog._volume_enabled = true
    harness.scan(1)

    local cover, revision = harness.settle()

    assert_true(type(cover) == "table" and type(revision) == "number", "no cover for an active cloud")

    local whole, cut, corner_error = 0, 0, 0

    for i = 1, geometry.count do
        local exact = area_in_rect(geometry.ax[i], geometry.ay[i], geometry.bx[i], geometry.by[i], geometry.cx[i],
            geometry.cy[i], GAS_RECT)
        local entry = cover[i]
        local area = covered_area(geometry, i, entry)

        if exact == 0 then
            assert_nil(entry, "a triangle outside the gas is covered")
        elseif math.abs(exact - 0.5) < 1e-9 then
            assert_equal(true, entry, "a triangle inside the gas is not covered whole")
            whole = whole + 1
        else
            cut = cut + 1

            -- A triangle holding one of the volume's corners is cut along one chord, so only
            -- those four may be off by more than the bisection leaves.
            if math.abs(area - exact) > 0.03 then
                corner_error = corner_error + 1
                assert_true(math.abs(area - exact) < 0.3, "a cut triangle is far off the boundary")
            end
        end
    end

    assert_true(whole > 50 and cut > 20, "the floor did not cross the boundary")
    assert_true(corner_error <= 8, corner_error .. " cut triangles are off the boundary")
    assert_near((GAS_RECT.x1 - GAS_RECT.x0) * (GAS_RECT.y1 - GAS_RECT.y0), total_covered_area(geometry, cover), 1,
        "the covered area")

    -- The candidates come from the volume's own bounds.
    assert_near((GAS_RECT.x0 + GAS_RECT.x1) / 2, harness.bucket_query.x, 1e-9, "the bucket query's x")
    assert_near((GAS_RECT.y0 + GAS_RECT.y1) / 2, harness.bucket_query.y, 1e-9, "the bucket query's y")
    assert_true(harness.bucket_query.range >= 6.6, "the bucket query does not reach the volume's corners")
end)

test("a point is sampled a tenth of a metre above the floor, as the game tests a unit", function()
    -- The volume's bottom lies just above the floor, within the sample height.
    local fog = new_fog({ volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }, 0.05, 3) })
    local harness = new_harness({ fogs = { fog }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    fog.fog._volume_enabled = true
    harness.scan(1)
    assert_near(16, total_covered_area(harness.geometry, harness.settle()), 1e-6, "floor 0.05 m under the volume")

    local too_low = new_fog({ volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }, 0.2, 3) })
    local lower = new_harness({ fogs = { too_low }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    too_low.fog._volume_enabled = true
    lower.scan(1)
    assert_nil(lower.settle(), "floor 0.2 m under the volume")
end)

test("a warning covers nothing but builds ahead, so the tint is there when the gas starts", function()
    local fog = new_fog({ volume = gas_volume(GAS_RECT) })
    local harness = new_harness({ fogs = { fog }, triangles = grid_floor(0, 0, 20, 20, 1, 0) })

    harness.scan(1)
    assert_nil(harness.cover(), "a dormant cloud")
    assert_equal(0, harness.calls.samples, "a dormant cloud was sampled")

    fog.fog._low_gas_created = true
    harness.scan(2)
    assert_nil(harness.settle(), "a warning cloud tints the floor")

    local built = harness.calls.samples

    assert_true(built > 0, "the warning did not build the footprint")

    fog.fog._low_gas_created = nil
    fog.fog._volume_enabled = true
    harness.scan(3)

    local cover = harness.cover()

    assert_true(cover ~= nil, "the tint was not ready when the gas started")
    assert_equal(built, harness.calls.samples, "the footprint was sampled again on activation")

    -- Through the fade the floor stays covered, and it clears when the game switches the gas off.
    fog.fog._fade_time = 4
    harness.scan(4)
    assert_true(harness.cover() == cover, "the cover changed during the fade")

    fog.fog._fade_time = nil
    fog.fog._volume_enabled = false
    harness.scan(5)
    assert_nil(harness.cover(), "the tint outlived the gas")

    -- The next round of the same cloud reuses its footprint.
    fog.fog._volume_enabled = true
    harness.scan(6)
    assert_true(harness.cover() ~= nil, "the second round is not covered")
    assert_equal(built, harness.calls.samples, "the second round sampled the volume again")
end)

test("the build keeps to its budget per draw and picks up where it stopped", function()
    local fog = new_fog({ volume = gas_volume(GAS_RECT) })
    local harness = new_harness({ fogs = { fog }, triangles = grid_floor(0, 0, 20, 20, 1, 0) })

    fog.fog._volume_enabled = true
    harness.scan(1)

    local draws = 0
    local cover = nil

    repeat
        local before = harness.calls.samples

        cover = harness.cover()
        draws = draws + 1

        local used = harness.calls.samples - before

        assert_true(used <= SAMPLE_BUDGET + SAMPLE_BUDGET_SLACK, "one draw took " .. used .. " samples")

        if cover == nil then
            assert_true(used >= SAMPLE_BUDGET, "a draw stopped early with work left")
        end
    until cover ~= nil or draws > 400

    assert_true(draws >= 4, "the whole footprint was built in " .. draws .. " draws")
    assert_near(87.55, total_covered_area(harness.geometry, cover), 1, "the area after a budgeted build")
    assert_equal(1, harness.calls.volume_points, "the volume's bounds were read more than once")

    -- With the footprint done, a draw costs nothing.
    local samples = harness.calls.samples

    for _ = 1, 10 do
        harness.cover()
    end

    assert_equal(samples, harness.calls.samples, "a finished footprint was sampled again")
end)

test("stacked floors and slopes are decided at their own height", function()
    local triangles = grid_floor(0, 0, 8, 8, 1, 0)

    grid_floor(0, 0, 8, 8, 1, 6, triangles)

    -- A ramp from the lower floor up to the upper one, leaving the volume at 2.9 m.
    local ramp_first = #triangles + 1

    triangles[#triangles + 1] = { 8, 0, 0, 14, 0, 6, 14, 2, 6 }
    triangles[#triangles + 1] = { 8, 0, 0, 14, 2, 6, 8, 2, 0 }

    local fog = new_fog({ volume = gas_volume({ x0 = -1, y0 = -1, x1 = 20, y1 = 9 }, -1, 3) })
    local harness = new_harness({ fogs = { fog }, triangles = triangles })
    local geometry = harness.geometry

    fog.fog._volume_enabled = true
    harness.scan(1)

    local cover = harness.settle()

    for i = 1, ramp_first - 1 do
        if geometry.az[i] == 0 then
            assert_equal(true, cover[i], "a triangle of the gassed lower floor")
        else
            assert_nil(cover[i], "a triangle of the floor above the gas, on the same spot")
        end
    end

    -- The volume's top (3 m) minus the sample height (0.1 m) meets the ramp 2.9 m along its 6 m.
    local ramp_area = covered_area(geometry, ramp_first, cover[ramp_first])
        + covered_area(geometry, ramp_first + 1, cover[ramp_first + 1])

    assert_true(cover[ramp_first] ~= true and cover[ramp_first + 1] ~= true, "the whole ramp is covered")
    assert_near(2.9 * 2, ramp_area, 0.5, "the covered part of the ramp")

    for _, i in ipairs({ ramp_first, ramp_first + 1 }) do
        local entry = cover[i]

        for p = 1, entry.n, 2 do
            assert_true(entry[p] <= 8 + 2.9 + 0.2, "a ramp piece reaches above the gas")
        end
    end
end)

test("a large triangle is split, also when the gas lies inside it without touching a corner", function()
    -- All three corners are outside; only the split finds the gas.
    local triangles = { { 0, 0, 0, 16, 0, 0, 0, 16, 0 } }
    local rect = { x0 = 3, y0 = 3, x1 = 7, y1 = 7 }
    local fog = new_fog({ volume = gas_volume(rect) })
    local harness = new_harness({ fogs = { fog }, triangles = triangles })

    fog.fog._volume_enabled = true
    harness.scan(1)

    local cover = harness.settle()

    assert_true(cover ~= nil and type(cover[1]) == "table", "the gas inside a large triangle was missed")
    assert_near(16, covered_area(harness.geometry, 1, cover[1]), 3.2, "the covered part of the large triangle")

    for p = 1, cover[1].n, 2 do
        assert_true(cover[1][p] >= rect.x0 - 0.2 and cover[1][p] <= rect.x1 + 0.2
            and cover[1][p + 1] >= rect.y0 - 0.2 and cover[1][p + 1] <= rect.y1 + 0.2,
            "a piece lies outside the gas")
    end

    -- A large triangle wholly inside comes back as one whole triangle, with no pieces kept.
    local inside = new_fog({ volume = gas_volume({ x0 = -5, y0 = -5, x1 = 30, y1 = 30 }) })
    local whole = new_harness({ fogs = { inside }, triangles = triangles })

    inside.fog._volume_enabled = true
    whole.scan(1)
    assert_equal(true, whole.settle()[1], "a large triangle inside the gas")
end)

test("overlapping clouds are covered once, and the overlap stays while one of them is on", function()
    -- Two clouds side by side that overlap from 5.5 to 10.5 and end on the same line at 0.5.
    local fog_a = new_fog({ section = 1, id = 1, volume = gas_volume({ x0 = 0.5, y0 = 0.5, x1 = 10.5, y1 = 10 }) })
    local fog_b = new_fog({ section = 1, id = 2, volume = gas_volume({ x0 = 5.5, y0 = 0.5, x1 = 15.5, y1 = 10 }) })
    local triangles = grid_floor(0, 0, 16, 8, 1, 0)

    -- One triangle that the two clouds cut from different sides, A's right edge and B's left edge.
    triangles[#triangles + 1] = { 4, 9, 0, 12, 9, 0, 8, 9.5, 0 }

    local harness = new_harness({ fogs = { fog_a, fog_b }, triangles = triangles })
    local geometry = harness.geometry
    local both_cut = geometry.count

    fog_a.fog._volume_enabled = true
    fog_b.fog._volume_enabled = true
    harness.scan(1)

    local cover, revision = harness.settle()
    local floor_area = 0

    for i = 1, both_cut - 1 do
        floor_area = floor_area + covered_area(geometry, i, cover[i])
    end

    -- 15 m wide from 0.5 to 8 m up, since the floor ends at 8. Along the shared line at 0.5 both
    -- clouds cut the same triangles the same way, and those keep that cut.
    assert_near(15 * 7.5, floor_area, 1, "the union of both clouds")

    for i = 1, both_cut - 1 do
        local entry = cover[i]

        if type(entry) == "table" then
            assert_true(covered_area(geometry, i, entry) <= 0.5 + 1e-9, "a triangle is covered more than once")
        end

        if geometry.mid_y[i] < 0.4 and geometry.mid_x[i] > 6 and geometry.mid_x[i] < 10 then
            assert_true(entry ~= true, "floor below the line both clouds end on is tinted")
        end
    end

    -- Cut from two sides, it takes the larger of the two parts; each is the 2 m2 triangle less a tip.
    assert_true(type(cover[both_cut]) == "table", "a triangle cut by two clouds from different sides")
    assert_near(1.86, covered_area(geometry, both_cut, cover[both_cut]), 0.08, "the part of that triangle")

    -- A turns off; its own part clears and the overlap stays with B.
    fog_a.fog._volume_enabled = false
    harness.scan(2)

    local samples = harness.calls.samples
    local after, after_revision = harness.cover()

    assert_true(after_revision ~= revision, "the cover revision did not change")
    assert_equal(samples, harness.calls.samples, "switching a cloud off sampled a volume")

    floor_area = 0

    for i = 1, both_cut - 1 do
        floor_area = floor_area + covered_area(geometry, i, after[i])

        local mid_x = geometry.mid_x[i]

        if mid_x < 5 then
            assert_nil(after[i], "floor only cloud A covered is still tinted")
        elseif mid_x > 6 and mid_x < 15 and geometry.mid_y[i] > 1 and geometry.mid_y[i] < 7 then
            assert_equal(true, after[i], "the overlap or cloud B's floor lost its tint")
        end
    end

    assert_near(10 * 7.5, floor_area, 1, "cloud B alone")
    assert_near(1.86, covered_area(geometry, both_cut, after[both_cut]), 0.08, "cloud B's part of the cut triangle")
end)

test("a new geometry revision rebuilds the footprints for the new triangles", function()
    local fog = new_fog({ volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }) })
    local harness = new_harness({ fogs = { fog }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    fog.fog._volume_enabled = true
    harness.scan(1)

    local cover, revision = harness.settle()

    assert_near(16, total_covered_area(harness.geometry, cover), 1e-6, "the first floor")

    -- An Expedition section: other triangles under the same indices.
    harness.geometry = new_geometry(grid_floor(2, 2, 12, 12, 1, 0), 2)

    local rebuilt, rebuilt_revision = harness.settle()

    assert_true(rebuilt_revision ~= revision, "the cover revision did not change with the geometry")
    assert_near(4, total_covered_area(harness.geometry, rebuilt), 1e-6, "the second floor")
    assert_equal(2, harness.calls.volume_points, "the candidates were not listed again")

    -- The same table with a new revision counts as new too, as the navmesh module reuses its table.
    local samples = harness.calls.samples

    harness.geometry.revision = 3
    harness.settle()
    assert_true(harness.calls.samples > samples, "a new revision of the same table kept the old footprint")
end)

test("a fog whose gas cannot be read is never tinted, and its corals still show", function()
    for label, options in pairs({
        ["no BuffVolume"] = { buff_volume = false },
        ["an inverted BuffVolume"] = { buff_volume = "inverse" },
        ["no volume"] = { volume = false },
    }) do
        local fog = new_fog(options)
        local coral = new_coral({})
        local harness = new_harness({ fogs = { fog }, corals = { coral }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

        fog.fog._volume_enabled = true
        harness.scan(1)

        assert_nil(harness.settle(), label .. ": the floor is tinted")
        assert_equal(0, harness.calls.samples, label .. ": a volume was sampled")
        assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, label .. ": the coral")
    end

    -- A cloud needs no coral to be covered.
    local lone_fog = new_fog({ volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }) })
    local lone = new_harness({ fogs = { lone_fog }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    lone_fog.fog._volume_enabled = true
    lone.scan(1)
    assert_true(lone.settle() ~= nil, "a cloud without a coral is not covered")
end)

test("an engine failure switches off that cloud's tint alone", function()
    local broken = new_fog({ section = 1, id = 1, volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }) })
    local sound = new_fog({ section = 1, id = 2, volume = gas_volume({ x0 = 6, y0 = 0, x1 = 10, y1 = 4 }) })
    local coral = new_coral({ section = 1, id = 1 })
    local harness = new_harness({
        settings = { debug_mode = true },
        fogs = { broken, sound },
        corals = { coral },
        triangles = grid_floor(0, 0, 10, 4, 1, 0),
    })

    broken.volume.refuses = true
    broken.fog._volume_enabled = true
    sound.fog._volume_enabled = true
    harness.scan(1)

    local cover = harness.settle()

    assert_near(16, total_covered_area(harness.geometry, cover), 1e-6, "the sound cloud's floor")

    for i = 1, harness.geometry.count do
        if harness.geometry.mid_x[i] < 5 then
            assert_nil(cover[i], "floor of the cloud whose volume failed is tinted")
        end
    end

    assert_equal(1, harness.lines_with("[Radar] pox gas footprint failed"), "the failure was not logged once")
    assert_equal(CORAL_ACTIVE_KIND, harness.point_of(coral).kind, "the failing cloud's coral")

    local samples = broken.samples

    for t = 2, 5 do
        harness.scan(t)
        harness.cover()
    end

    assert_equal(samples, broken.samples, "the failing volume was asked again")
    assert_equal(1, harness.lines_with("[Radar] pox gas footprint failed"), "the failure was logged again")

    -- A fog unit that goes away mid-build fails the same way, without an engine call on it.
    local leaving = new_fog({ volume = gas_volume(GAS_RECT) })
    local left = new_harness({ fogs = { leaving }, triangles = grid_floor(0, 0, 20, 20, 1, 0) })

    leaving.fog._volume_enabled = true
    left.scan(1)
    left.cover()
    left.alive[leaving] = nil

    local asked = leaving.samples

    assert_nil(left.settle(), "a cloud whose unit left is tinted")
    assert_equal(asked, leaving.samples, "a dead unit's volume was sampled")
end)

test("the mission reset and disabling the mod clear everything", function()
    local fog = new_fog({ volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }) })
    local coral = new_coral({})
    local harness = new_harness({ fogs = { fog }, corals = { coral }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    fog.fog._volume_enabled = true
    harness.scan(1)

    local _, revision = harness.settle()
    local discovered = harness.calls.get_components

    harness.env._reset_pox_gas_state()
    assert_nil(harness.cover(), "the cover outlived the reset")

    harness.scan(2)
    assert_true(harness.calls.get_components > discovered, "the next mission was not discovered")

    local _, next_revision = harness.settle()

    assert_true(next_revision ~= revision, "the new mission reuses a cover revision")

    harness.mod.on_disabled("a", "b")
    assert_equal(1, harness.previous_on_disabled_calls, "the earlier disable handler was not called")
    assert_nil(harness.cover(), "the cover outlived disabling the mod")
end)

-- ------------------------------------------------------------------------------------------
-- The debug capture
-- ------------------------------------------------------------------------------------------

test("debug logs write the capture once per change, and nothing without debug mode", function()
    local fog = new_fog({ section = 2, id = 3, position = { x = 5, y = 6, z = 0 },
        volume = gas_volume({ x0 = 0, y0 = 0, x1 = 4, y1 = 4 }) })
    local coral = new_coral({ section = 2, id = 3 })
    local quiet = new_harness({ fogs = { fog }, corals = { coral }, triangles = grid_floor(0, 0, 4, 4, 1, 0) })

    fog.fog._volume_enabled = true
    quiet.scan(1)
    quiet.settle()
    assert_equal(0, #quiet.lines, "something was logged without debug mode")
    assert_equal(1, quiet.calls.volume_points, "the volume was read for a log nobody asked for")

    fog.fog._volume_enabled = nil

    local harness = new_harness({
        settings = { debug_mode = true },
        fogs = { fog },
        corals = { coral },
        triangles = grid_floor(0, 0, 4, 4, 1, 0),
        player = { usable = true, position = { x = 20, y = 20, z = 0 } },
    })

    harness.scan(1)
    harness.scan(2)

    assert_equal(1, harness.lines_with("[Radar] pox gas discovery | fog_units=1 clouds=1 tintable=1 coral_units=1 "
        .. "corals=1 unlinked_corals=0"), "the discovery summary")
    assert_equal(1, harness.lines_with("[Radar] pox gas cloud | cloud=2/3 index=1 pos=5.0,6.0,0.0 tintable=true "
        .. "phase=dormant volume=true points=4 height=4 buff_volume=true buff=in_toxic_gas"), "the cloud line")
    assert_equal(0, harness.lines_with("[Radar] pox gas phase"), "a phase line without a change")
    assert_equal(1, harness.lines_with("[Radar] pox gas exposure | inside=none"), "the first exposure line")

    fog.fog._low_gas_created = true
    harness.scan(3)
    harness.scan(3.25)
    assert_equal(1, harness.lines_with("[Radar] pox gas phase | cloud=2/3 index=1 phase=warning t=3.00"),
        "the warning line")

    fog.fog._low_gas_created = nil
    fog.fog._volume_enabled = true
    harness.scan(11.5)
    harness.settle()
    assert_equal(1, harness.lines_with("phase=active t=11.50"), "the active line")
    assert_equal(1, harness.lines_with("[Radar] pox gas footprint | cloud=2/3 candidates=32 full=32 partial=0"),
        "the footprint line")

    -- The Radar player walks into the gas; the game's own test at their feet says so once.
    harness.player.position = { x = 2, y = 2, z = 0 }
    harness.scan(12)
    harness.scan(12.25)
    assert_equal(1, harness.lines_with("[Radar] pox gas exposure | inside=2/3 t=12.00"), "the exposure line")

    fog.fog._fade_time = 3
    harness.scan(27)
    assert_equal(1, harness.lines_with("phase=fading t=27.00"), "the fading line")

    fog.fog._fade_time = nil
    fog.fog._volume_enabled = false
    harness.scan(32)
    assert_equal(1, harness.lines_with("phase=dormant t=32.00"), "the dormant line")
    assert_equal(2, harness.lines_with("[Radar] pox gas exposure | inside=none"), "leaving the gas")
    assert_equal(0, harness.lines_with("failed"), "a failure was logged")
end)

-- ------------------------------------------------------------------------------------------
-- The renderer's tint pass
-- ------------------------------------------------------------------------------------------

local CENTER_X, CENTER_Y = 110, 310
local UI_SCALE = 4 / 3
local PROJECTION_RADIUS = 142
local LAYER = 103
local BELOW_COLOR = { 55, 120, 98, 76 }
local CURRENT_COLOR = { 80, 101, 133, 96 }
local ABOVE_COLOR = { 32, 120, 150, 185 }
local GAS_COLOR = { 90, 130, 220, 40 }

--- Loads a fresh renderer and clipper for a geometry and radar style.
-- The fake `Color` stamps the frame it was made in, and the fake `Gui.triangle` refuses a colour
-- from another frame, since the engine's colours do not outlive theirs.
-- ?tab: options `style`, `colors` (colour by prefix) and `cover` (a function, or false for a mod
-- without the Pox Gas method)
local function new_renderer(geometry, options)
    options = options or {}

    local harness = { emitted = {}, geometry = geometry, frame = 0, colors = options.colors or {},
        cover_calls = 0, selections = 0 }
    local mod = {}
    local previous_get_mod = rawget(_G, "get_mod")
    local previous = { Gui = rawget(_G, "Gui"), Vector3 = rawget(_G, "Vector3"), Color = rawget(_G, "Color"),
        Quaternion = rawget(_G, "Quaternion") }
    local forward = { x = 0, y = 1 }

    harness.forward = forward
    harness.mod = mod

    function mod:get(id)
        if id == "radar_style" then
            return options.style or "circle"
        end

        return nil
    end

    function mod:info()
    end

    function mod:is_overview_mode_active()
        return false
    end

    function mod:get_map_geometry_source()
        return "live"
    end

    function mod:get_radar_color(prefix, fallback)
        return harness.colors[prefix] or fallback
    end

    function mod:ensure_navmesh_geometry()
        return harness.geometry
    end

    function mod:radar_profiler_value(name, value)
        harness[name] = value
    end

    function mod:get_navmesh_nearby_buckets(_, _, _, out_buckets)
        local n = 0

        harness.selections = harness.selections + 1

        for _, bucket in pairs(harness.geometry.buckets) do
            n = n + 1
            out_buckets[n] = bucket
        end

        return n
    end

    function mod:io_dofile(path)
        return assert(loadfile(path .. ".lua"))()
    end

    if options.cover ~= false then
        function mod:get_pox_gas_floor_cover(asked_geometry)
            harness.cover_calls = harness.cover_calls + 1
            assert(asked_geometry == harness.geometry, "the cover was asked for another geometry")

            if harness.cover == nil then
                return nil, nil
            end

            return harness.cover, harness.cover_revision
        end
    end

    rawset(_G, "get_mod", function()
        return mod
    end)
    rawset(_G, "Vector3", function(x, _, z)
        return { x, z }
    end)
    rawset(_G, "Color", function(a, r, g, b)
        return { a, r, g, b, frame = harness.frame }
    end)
    rawset(_G, "Quaternion", {
        forward = function()
            return forward
        end,
    })
    rawset(_G, "Gui", {
        triangle = function(_, a, b, c, layer, color)
            assert(color.frame == harness.frame, "a colour from another frame was drawn")
            harness.emitted[#harness.emitted + 1] = { a[1], a[2], b[1], b[2], c[1], c[2], layer, color }
        end,
    })

    harness.renderer = assert(loadfile(RENDERER_PATH))()
    harness.clip_and_emit = assert(loadfile(CLIPPER_PATH))()

    for name, value in pairs(previous) do
        rawset(_G, name, value)
    end

    rawset(_G, "get_mod", previous_get_mod)

    function harness.draw(t, player, range)
        harness.frame = harness.frame + 1
        harness.emitted = {}
        harness.renderer.draw({ gui = {}, scale = UI_SCALE, render_settings = { start_layer = 100 } }, t, player, {},
            CENTER_X, CENTER_Y, PROJECTION_RADIUS, range, 3, 1)

        return harness.emitted
    end

    --- What clipping a world triangle to the radar draws, in the given colour.
    function harness.clipped(points, player, range, is_circle, color)
        local scale = PROJECTION_RADIUS / range
        local projected = {}
        local saved = harness.emitted
        local expected = {}

        for v = 1, 5, 2 do
            local dx, dy = points[v] - player.x, points[v + 1] - player.y

            projected[#projected + 1] = (dx * forward.y - dy * forward.x) * scale
            projected[#projected + 1] = -(dx * forward.x + dy * forward.y) * scale
        end

        harness.emitted = expected
        harness.clip_and_emit({}, LAYER, { color[1], color[2], color[3], color[4], frame = harness.frame },
            is_circle, PROJECTION_RADIUS, PROJECTION_RADIUS * PROJECTION_RADIUS, UI_SCALE, CENTER_X, CENTER_Y,
            projected[1], projected[2], projected[3], projected[4], projected[5], projected[6])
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

local function world_points(geometry, i)
    return { geometry.ax[i], geometry.ay[i], geometry.bx[i], geometry.by[i], geometry.cx[i], geometry.cy[i] }
end

--- Three small floors around the player: two triangles below, two on the player's floor, two above.
-- All six lie in one 16 m cell, so the renderer visits them in this order.
local function banded_triangles()
    return {
        { 2, 2, -5, 4, 2, -5, 2, 4, -5 },
        { 6, 2, -5, 8, 2, -5, 6, 4, -5 },
        { 2, 6, 0, 4, 6, 0, 2, 8, 0 },
        { 6, 6, 0, 8, 6, 0, 6, 8, 0 },
        { 2, 10, 5, 4, 10, 5, 2, 12, 5 },
        { 6, 10, 5, 8, 10, 5, 6, 12, 5 },
    }
end

test("without floor in gas the draw is the one of a radar without the feature", function()
    local player = { x = 0.5, y = -0.25, z = 0 }

    for _, style in ipairs({ "circle", "square" }) do
        local plain = new_renderer(new_geometry(banded_triangles()), { style = style, cover = false })
        local hooked = new_renderer(new_geometry(banded_triangles()), { style = style })
        local expected = plain.draw(1, player, 25)
        local actual = hooked.draw(1, player, 25)

        assert_equal(6, #expected, style .. ": the floor was not drawn")
        assert_equal(#expected, #actual, style .. ": triangle count without a cover")

        for i = 1, #expected do
            for j = 1, 7 do
                assert_equal(expected[i][j], actual[i][j], style .. ": triangle " .. i .. " field " .. j)
            end

            assert_true(same_color(actual[i][8], expected[i][8]), style .. ": triangle " .. i .. " colour")
        end

        assert_equal(1, hooked.cover_calls, style .. ": the cover was not asked once per draw")
        assert_equal(6, hooked.draw_geometry_triangles, style .. ": the triangle count")
    end
end)

test("each band's covered floor is tinted after its fill and before the next band", function()
    local player = { x = 0, y = 0, z = 0 }

    for _, style in ipairs({ "circle", "square", "auspex" }) do
        local harness = new_renderer(new_geometry(banded_triangles()), { style = style })
        local geometry = harness.geometry

        harness.cover = { [1] = true, [3] = true, [5] = true, [6] = true }
        harness.cover_revision = 1

        local emitted = harness.draw(1, player, 25)
        local is_circle = style == "circle"
        local order = {
            { 1, BELOW_COLOR }, { 2, BELOW_COLOR }, { 1, GAS_COLOR },
            { 3, CURRENT_COLOR }, { 4, CURRENT_COLOR }, { 3, GAS_COLOR },
            { 5, ABOVE_COLOR }, { 6, ABOVE_COLOR }, { 5, GAS_COLOR }, { 6, GAS_COLOR },
        }

        assert_equal(#order, #emitted, style .. ": triangles drawn")

        for k = 1, #order do
            local expected = harness.clipped(world_points(geometry, order[k][1]), player, 25, is_circle, order[k][2])

            assert_equal(1, #expected, style .. ": a test triangle was clipped")
            assert_same_triangles(expected, emitted, k, style .. " draw " .. k)
            assert_equal(LAYER, emitted[k][7], style .. ": draw " .. k .. " left the geometry layer")
        end

        assert_equal(10, harness.draw_geometry_triangles, style .. ": the triangle count with the tint")
    end
end)

test("a cut triangle draws only its inside pieces, clipped to the radar like the floor", function()
    local player = { x = 0, y = 0, z = 0 }

    for _, style in ipairs({ "circle", "square" }) do
        -- One triangle well inside the radar, and one large triangle crossing its edge, both in
        -- one 16 m cell so the renderer visits them in this order.
        local harness = new_renderer(new_geometry({
            { 2, 2, 0, 6, 2, 0, 2, 6, 0 },
            { 4, 8, 0, 30, 8, 0, 4, 20, 0 },
        }), { style = style })
        local is_circle = style == "circle"
        local inside_piece = { 2, 2, 4, 2, 2, 4 }
        local crossing_pieces = { 4, 8, 30, 8, 4, 14, 30, 8, 17, 14, 4, 14 }

        harness.cover = {
            [1] = { n = 6, inside_piece[1], inside_piece[2], inside_piece[3], inside_piece[4], inside_piece[5],
                inside_piece[6] },
            [2] = { n = 12, 4, 8, 30, 8, 4, 14, 30, 8, 17, 14, 4, 14 },
        }
        harness.cover_revision = 1

        local emitted = harness.draw(1, player, 25)
        local expected = {}

        for _, points in ipairs({
            world_points(harness.geometry, 1),
            world_points(harness.geometry, 2),
        }) do
            for _, triangle in ipairs(harness.clipped(points, player, 25, is_circle, CURRENT_COLOR)) do
                expected[#expected + 1] = triangle
            end
        end

        local fills = #expected

        for _, points in ipairs({
            inside_piece,
            { crossing_pieces[1], crossing_pieces[2], crossing_pieces[3], crossing_pieces[4], crossing_pieces[5],
                crossing_pieces[6] },
            { crossing_pieces[7], crossing_pieces[8], crossing_pieces[9], crossing_pieces[10], crossing_pieces[11],
                crossing_pieces[12] },
        }) do
            for _, triangle in ipairs(harness.clipped(points, player, 25, is_circle, GAS_COLOR)) do
                expected[#expected + 1] = triangle
            end
        end

        assert_true(#expected > fills + 3, style .. ": the crossing pieces were not clipped")
        assert_equal(#expected, #emitted, style .. ": triangles drawn")
        assert_same_triangles(expected, emitted, 1, style)

        -- Nothing of the tint leaves the radar shape.
        for k = fills + 1, #emitted do
            for v = 1, 5, 2 do
                local x = emitted[k][v] / UI_SCALE - CENTER_X
                local y = emitted[k][v + 1] / UI_SCALE - CENTER_Y

                if is_circle then
                    assert_true(x * x + y * y <= PROJECTION_RADIUS * PROJECTION_RADIUS + 1e-6,
                        style .. ": the tint leaves the circle")
                else
                    assert_true(math.abs(x) <= PROJECTION_RADIUS + 1e-6 and math.abs(y) <= PROJECTION_RADIUS + 1e-6,
                        style .. ": the tint leaves the square")
                end
            end
        end
    end
end)

test("a hidden band hides its tint, a clear tint draws nothing, and the tint follows its colour setting", function()
    local player = { x = 0, y = 0, z = 0 }
    local cover = { [1] = true, [3] = true, [5] = true }
    local hidden = new_renderer(new_geometry(banded_triangles()), {
        colors = { radar_navmesh_below = { 0, 120, 98, 76 } },
    })

    hidden.cover = cover
    hidden.cover_revision = 1

    local emitted = hidden.draw(1, player, 25)
    local tints = 0

    for k = 1, #emitted do
        assert_true(not same_color(emitted[k][8], BELOW_COLOR), "a hidden band was drawn")

        if same_color(emitted[k][8], GAS_COLOR) then
            tints = tints + 1
        end
    end

    assert_equal(2, tints, "the tint of the hidden band was drawn, or another band's was not")

    local clear = new_renderer(new_geometry(banded_triangles()), {
        colors = { radar_navmesh_pox_gas = { 0, 130, 220, 40 } },
    })

    clear.cover = cover
    clear.cover_revision = 1
    assert_equal(6, #clear.draw(1, player, 25), "a tint with no opacity was drawn")

    local custom_color = { 200, 1, 2, 3 }
    local custom = new_renderer(new_geometry(banded_triangles()), {
        colors = { radar_navmesh_pox_gas = custom_color },
    })

    custom.cover = cover
    custom.cover_revision = 1
    emitted = custom.draw(1, player, 25)
    tints = 0

    for k = 1, #emitted do
        if same_color(emitted[k][8], custom_color) then
            tints = tints + 1
        end
    end

    assert_equal(3, tints, "the tint does not use its configured colour")
end)

test("the tint follows the cover's revision and the selection, with a colour made in each frame", function()
    local player = { x = 0, y = 0, z = 0 }
    local harness = new_renderer(new_geometry(banded_triangles()))

    local function tints(emitted)
        local count = 0

        for k = 1, #emitted do
            if same_color(emitted[k][8], GAS_COLOR) then
                count = count + 1
            end
        end

        return count
    end

    assert_equal(0, tints(harness.draw(1, player, 25)), "a tint without a cover")

    -- The gas starts: a cover arrives and is drawn in the same frame, without a new selection.
    harness.cover = { [3] = true }
    harness.cover_revision = 4

    local selections = harness.selections

    assert_equal(1, tints(harness.draw(1.02, player, 25)), "the cover's first frame")
    assert_equal(selections, harness.selections, "a new cover selected the floor again")

    -- A second cloud starts; the same table comes back with a new revision.
    harness.cover[4] = true
    assert_equal(1, tints(harness.draw(1.04, player, 25)), "the covered list was rebuilt without a new revision")
    harness.cover_revision = 5
    assert_equal(2, tints(harness.draw(1.06, player, 25)), "a new revision did not reach the tint")

    -- Every frame draws with a colour of its own; the fake GUI refuses one from another frame.
    for frame = 1, 5 do
        assert_equal(2, tints(harness.draw(1.06 + frame * 0.016, player, 25)), "a later frame")
    end

    -- Walking on selects again, and covered floor that comes into range is tinted at once.
    local far_geometry = new_geometry({
        { 2, -6, 0, 4, -6, 0, 2, -4, 0 },
        { 62, -6, 0, 64, -6, 0, 62, -4, 0 },
    })
    local walking = new_renderer(far_geometry)

    local arrived = { x = 50, y = 0, z = 0 }

    walking.cover = { [1] = true, [2] = true }
    walking.cover_revision = 1
    assert_equal(1, tints(walking.draw(1, player, 25)), "covered floor beyond the radar was tinted")

    local emitted = walking.draw(2, arrived, 25)

    assert_equal(1, tints(emitted), "covered floor that came into range")
    assert_same_triangles(walking.clipped(world_points(far_geometry, 2), arrived, 25, true, GAS_COLOR), emitted, 2,
        "the tint of the floor that came into range")

    -- The gas ends.
    walking.cover = nil
    assert_equal(0, tints(walking.draw(2.02, arrived, 25)), "the tint outlived its cover")
end)

-- ------------------------------------------------------------------------------------------
-- Module and renderer together
-- ------------------------------------------------------------------------------------------

test("the module's cover reaches the radar as tint over the gassed floor only", function()
    local rect = { x0 = -6.4, y0 = -3.3, x1 = 5.7, y1 = 8.2 }
    local fog = new_fog({ volume = gas_volume(rect) })
    local harness = new_harness({ fogs = { fog }, triangles = grid_floor(-12, -12, 12, 12, 1, 0) })
    local renderer = new_renderer(harness.geometry, { cover = false })
    local player = { x = 0, y = 0, z = 0 }
    local scale = PROJECTION_RADIUS / 25

    function renderer.mod:get_pox_gas_floor_cover(geometry)
        return harness.mod:get_pox_gas_floor_cover(geometry)
    end

    local function tint_area(emitted)
        local area = 0

        for k = 1, #emitted do
            if same_color(emitted[k][8], GAS_COLOR) then
                local points = {}

                for v = 1, 5, 2 do
                    points[#points + 1] = (emitted[k][v] / UI_SCALE - CENTER_X) / scale
                    points[#points + 1] = -(emitted[k][v + 1] / UI_SCALE - CENTER_Y) / scale

                    assert_true(points[#points - 1] >= rect.x0 - 0.1 and points[#points - 1] <= rect.x1 + 0.1
                        and points[#points] >= rect.y0 - 0.1 and points[#points] <= rect.y1 + 0.1,
                        "tint outside the gas")
                end

                area = area + polygon_area(points)
            end
        end

        return area
    end

    harness.scan(1)
    assert_equal(0, tint_area(renderer.draw(1, player, 25)), "tint without gas")

    -- The warning builds the footprint over the next draws without tinting anything.
    fog.fog._low_gas_created = true
    harness.scan(2)

    for frame = 1, 40 do
        assert_equal(0, tint_area(renderer.draw(2 + frame * 0.016, player, 25)), "tint during the warning")
    end

    fog.fog._low_gas_created = nil
    fog.fog._volume_enabled = true
    harness.scan(10.5)
    assert_near((rect.x1 - rect.x0) * (rect.y1 - rect.y0), tint_area(renderer.draw(10.5, player, 25)), 1.5,
        "the tinted area when the gas starts")

    fog.fog._volume_enabled = false
    harness.scan(30)
    assert_equal(0, tint_area(renderer.draw(30, player, 25)), "tint after the gas was switched off")
end)

-- ------------------------------------------------------------------------------------------
-- The coral marker
-- ------------------------------------------------------------------------------------------

local DEFINITIONS_PATH = "Radar/scripts/mods/Radar/Radar_enemy_definitions.lua"
local HUD_PATH = "Radar/scripts/mods/Radar/ui/Radar_hud_element.lua"
local CORAL_ICON = "content/ui/materials/icons/circumstances/nurgle_manifestation_01"
local FRAME_ICON = "content/ui/materials/hud/interactions/frames/point_of_interest_top"
local PLATE_ICON = "content/ui/materials/hud/interactions/frames/point_of_interest_back"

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

--- Layer the fake radar starts on, and the highest layer above it that the frame and the map
-- geometry draw on (the frame renderer goes four above the +1 it is handed, the Strikemap lines
-- two above the map's +2).
local RADAR_LAYER = 200
local MAP_TOP_LAYER = RADAR_LAYER + 5
local CENTRE_DOT = "centre dot"

--- Loads the real enemy definitions, with the colour runtime they install, and the real HUD
-- element and marker widgets against a fake UI stack. Returns the HUD's `_target_visual` and draw
-- cache builder, the definitions' shared environment, and `draw`, which runs one radar frame
-- through the real marker loop and returns, per target, every layer its marker was drawn on
-- (brackets, widget layers and facing chevron; the centre dot under `CENTRE_DOT`).
local function load_hud(settings)
    local mod = {}
    local env
    local layers_by_target = nil
    local current_layers = nil
    local pending_bracket_layer = nil

    local function record(layer)
        if current_layers ~= nil then
            current_layers[#current_layers + 1] = layer
        end
    end

    local function noop()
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

    -- What the marker loop asks of the tracking module. Every marker lands on the radar's centre.
    function mod:get_radar_size()
        return 300
    end

    function mod:get_radar_range()
        return 25
    end

    function mod:get_radar_origin()
        return 0, 0, RADAR_LAYER, 150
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

    -- The game's widget draw, as far as the layers go: every visible pass draws on its style's layer.
    function UIWidget.draw(widget)
        for i = 1, #widget.passes do
            local pass = widget.passes[i]
            local style = widget.style[pass.style_id]
            local visibility_function = pass.visibility_function

            if visibility_function == nil or visibility_function(widget.content, style) then
                record(style.offset[3])
            end
        end
    end

    local modules = {
        ["scripts/managers/ui/ui_font_settings"] = { body_small = {}, hud_body = {} },
        ["scripts/managers/ui/ui_fonts"] = {},
        ["scripts/managers/ui/ui_renderer"] = {
            script_draw_bitmap = function(_, _, position)
                record(position[3])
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
    local apply_marker_widget = named_upvalue(draw_internal, "_apply_marker_widget")
    local renderer = named_upvalue(draw_internal, "RadarHudRenderer")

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

    -- The marker loop keeps the real visuals, widget styling and widget draw. Only what needs the
    -- engine is replaced: the frame, the map geometry, texts and overlays draw nothing, and the
    -- brackets and the chevron record the layer they are handed.
    replace("RadarHudRenderer", setmetatable({
        draw_radar_frame = noop,
        draw_radar_frame_background = noop,
        draw_radar_frame_foreground = noop,
        draw_box = noop,
        begin_facing_outline = noop,
        add_facing_outline_box = noop,
        add_facing_outline_frame = noop,
        draw_marker_brackets = function(_, _, _, layer)
            pending_bracket_layer = layer
        end,
        draw_marker_facing_chevron = function(_, _, _, layer)
            record(layer)
        end,
    }, { __index = renderer }))
    replace("RadarStrikemapGeometry", {
        is_active = function()
            return false
        end,
    })
    replace("RadarNavmesh", {
        is_active = function()
            return false
        end,
    })
    replace("_draw_marker_value_text", noop)
    replace("_draw_overview_scale_overlay", noop)
    replace("_draw_screen_highlights", noop)
    replace("_apply_marker_widget", function(widget, visual, x, y, z, target, ...)
        current_layers = {}
        layers_by_target[target or CENTRE_DOT] = current_layers

        if target ~= nil and pending_bracket_layer ~= nil then
            record(pending_bracket_layer)
        end

        pending_bracket_layer = nil

        return apply_marker_widget(widget, visual, x, y, z, target, ...)
    end)

    local element = {}
    local ui_renderer = {
        scale = 1,
        render_settings = {},
        ui_scenegraph = { screen = { world_position = { 0, 0, 0 } } },
    }

    local function draw(targets, t)
        layers_by_target = {}
        current_layers = nil
        pending_bracket_layer = nil
        draw_internal(element, ui_renderer, { player_position = { x = 0, y = 0, z = 0 }, targets = targets }, t, nil)
        current_layers = nil

        return layers_by_target
    end

    return {
        mod = mod,
        definitions = definitions,
        draw = draw,
        target_visual = named_upvalue(draw_internal, "_target_visual"),
        build_draw_cache = named_upvalue(draw_internal, "_build_draw_cache"),
        target_marker_sizes = named_upvalue(draw_internal, "_target_marker_sizes"),
    }
end

local function coral_target(kind)
    return {
        kind = kind,
        unit = "pox_gas_coral:1",
        source = "pox_gas",
        position = { x = 3, y = 4, z = 0 },
        distance_sq = 25,
        distance_sq_3d = 144,
        render_layer = 0,
    }
end

local function same_channels(expected, color)
    return type(color) == "table" and color[1] == expected[1] and color[2] == expected[2] and color[3] == expected[3]
        and color[4] == expected[4]
end

test("a coral's marker tells its phase by shape: plain, hollow frame, filled plate", function()
    local settings = {}
    local hud = load_hud(settings)
    local draw_cache = hud.build_draw_cache(10)
    local plain_color = { 255, 150, 190, 60 }
    local warning_color = { 255, 255, 190, 40 }
    local active_color = { 255, 130, 220, 40 }

    local plain = clone(hud.target_visual(coral_target(CORAL_KIND), draw_cache))

    assert_equal(CORAL_ICON, plain.icon, "a plain coral's icon")
    assert_true(same_channels(plain_color, plain.color), "a plain coral's colour")
    assert_nil(plain.plate_icon, "a plain coral has a backplate")
    assert_nil(plain.overlay_icon, "a plain coral has a frame")
    assert_nil(plain.accent_color, "a plain coral has brackets")
    assert_nil(plain.value_text, "a plain coral has a text in icon only mode")

    local warning = clone(hud.target_visual(coral_target(CORAL_WARNING_KIND), draw_cache))

    assert_equal(FRAME_ICON, warning.icon, "a warning coral's frame")
    assert_equal(PLATE_ICON, warning.plate_icon, "a warning coral's backplate layer")
    assert_equal(CORAL_ICON, warning.overlay_icon, "a warning coral's icon")
    assert_true(same_channels(warning_color, warning.color), "a warning coral's frame colour")
    assert_true(same_channels(warning_color, warning.overlay_color), "a warning coral's icon colour")
    assert_equal(0, warning.plate_color[1], "a warning coral's backplate is not clear")

    local active = clone(hud.target_visual(coral_target(CORAL_ACTIVE_KIND), draw_cache))

    assert_equal(FRAME_ICON, active.icon, "an active coral's frame")
    assert_equal(PLATE_ICON, active.plate_icon, "an active coral's backplate")
    assert_equal(CORAL_ICON, active.overlay_icon, "an active coral's icon")
    assert_true(same_channels(active_color, active.color), "an active coral's frame colour")
    assert_true(same_channels(active_color, active.plate_color), "an active coral's backplate colour")
    assert_true(active.overlay_color[1] == 255 and active.overlay_color[2] < 60 and active.overlay_color[3] < 60
        and active.overlay_color[4] < 60, "an active coral's icon is not dark on its backplate")

    -- The framed phases are drawn at the frame's size, a plain coral at an item's.
    local plain_size = hud.target_marker_sizes(coral_target(CORAL_KIND), plain, draw_cache)
    local warning_size = hud.target_marker_sizes(coral_target(CORAL_WARNING_KIND), warning, draw_cache)
    local active_size = hud.target_marker_sizes(coral_target(CORAL_ACTIVE_KIND), active, draw_cache)

    assert_true(warning_size > plain_size and active_size == warning_size, "the frame is not larger than a plain coral")

    -- Nothing of one phase stays on the shared presentation of another.
    plain = hud.target_visual(coral_target(CORAL_KIND), draw_cache)
    assert_nil(plain.plate_icon, "a plain coral took a phase's backplate")
    assert_true(same_channels(plain_color, plain.color), "a plain coral took a phase's colour")
end)

test("the coral dropdown adds the distance, and each phase follows its own colour setting", function()
    local settings = { show_pox_gas_corals = "icon_distance" }
    local hud = load_hud(settings)
    local draw_cache = hud.build_draw_cache(10)

    for _, kind in ipairs({ CORAL_KIND, CORAL_WARNING_KIND, CORAL_ACTIVE_KIND }) do
        local visual = hud.target_visual(coral_target(kind), draw_cache)

        assert_equal("12 m", visual.value_text, kind .. " distance text")
    end

    settings.hazard_pox_gas_coral_marker_color = { 200, 1, 2, 3 }
    settings.hazard_pox_gas_coral_warning_marker_color = { 210, 4, 5, 6 }
    settings.hazard_pox_gas_coral_active_plate_color = { 220, 7, 8, 9 }
    hud.mod:invalidate_radar_color_cache()

    local plain = clone(hud.target_visual(coral_target(CORAL_KIND), draw_cache))
    local warning = clone(hud.target_visual(coral_target(CORAL_WARNING_KIND), draw_cache))
    local active = clone(hud.target_visual(coral_target(CORAL_ACTIVE_KIND), draw_cache))

    assert_true(same_channels({ 200, 1, 2, 3 }, plain.color), "the plain colour setting")
    assert_true(same_channels({ 210, 4, 5, 6 }, warning.color) and same_channels({ 210, 4, 5, 6 }, warning.overlay_color),
        "the warning colour setting")
    assert_equal(0, warning.plate_color[1], "the warning colour reached the clear backplate")
    assert_true(same_channels({ 220, 7, 8, 9 }, active.color) and same_channels({ 220, 7, 8, 9 }, active.plate_color),
        "the active colour setting")
    assert_true(active.overlay_color[2] < 60, "the active colour reached the dark icon")
end)

--- A radar target as the collection hands it to the HUD, on the render layer its kind is given.
local function layered_target(hud, kind, unit, fields)
    local target = {
        kind = kind,
        unit = unit,
        source = "test",
        position = { x = 3, y = 4, z = 0 },
        distance_sq = 25,
        distance_sq_3d = 144,
        render_layer = hud.mod:get_target_render_layer(kind),
    }

    for key, value in pairs(fields or {}) do
        target[key] = value
    end

    return target
end

test("a coral is drawn above the map and below every layer of every other marker", function()
    local hud = load_hud({ enemy_display_style = "marked_icon" })
    local enemy_kinds = { boss = "enemy_monstrosity" }

    -- One enemy kind per priority group, the first by name, beside the boss.
    for kind, definition in pairs(hud.definitions.ENEMY_RADAR_DEFINITION_BY_KIND) do
        local group = definition.priority_group

        if enemy_kinds[group] == nil or kind < enemy_kinds[group] then
            enemy_kinds[group] = kind
        end
    end

    for _, group in ipairs({ "horde", "common", "shooter", "elite", "special", "misc" }) do
        assert_true(enemy_kinds[group] ~= nil, "no enemy kind in the priority group " .. group)
    end

    -- Each coral with a vertical arrow, the highest layer its marker draws on.
    local corals = {
        layered_target(hud, CORAL_KIND, "plain coral", { vertical_state = "up" }),
        layered_target(hud, CORAL_WARNING_KIND, "warning coral", { vertical_state = "down" }),
        layered_target(hud, CORAL_ACTIVE_KIND, "active coral", { vertical_state = "up" }),
    }
    -- Every enemy class as it is and in its threat look, with brackets, arrow and facing chevron,
    -- and the markers that reach lowest on the layer every item shares: a healing radius, an item
    -- and a teammate.
    local others = {}
    local threat_targets = {}

    for group, kind in pairs(enemy_kinds) do
        local threat_target = layered_target(hud, kind, group .. " enemy in its threat look",
            { threat_state = "not_targeting_source", vertical_state = "down", heading_x = 1, heading_y = 0 })

        others[#others + 1] = layered_target(hud, kind, group .. " enemy", { heading_x = 0, heading_y = -1 })
        others[#others + 1] = threat_target
        threat_targets[#threat_targets + 1] = threat_target
    end

    others[#others + 1] = layered_target(hud, "medical_crate_deployable", "medical crate")
    others[#others + 1] = layered_target(hud, "pickup_ammo_small", "ammo pickup", { vertical_state = "up" })
    others[#others + 1] = layered_target(hud, "player_teammate", "teammate",
        { meta = { player_slot = 2, archetype_name = "veteran" } })

    local targets = {}

    for i = 1, #others do
        targets[#targets + 1] = others[i]
    end

    for i = 1, #corals do
        targets[#targets + 1] = corals[i]
    end

    -- An enemy that turns to the Radar player between two frames flashes, on its lowest layer.
    hud.draw(targets, 10)

    for i = 1, #threat_targets do
        threat_targets[i].threat_state = "targeting_source"
    end

    local drawn = hud.draw(targets, 10.2)
    local coral_top, coral_bottom = -math.huge, math.huge

    for i = 1, #corals do
        local layers = drawn[corals[i]]

        assert_true(layers ~= nil and #layers > 0, "the " .. corals[i].unit .. " was not drawn")

        for l = 1, #layers do
            coral_top = math.max(coral_top, layers[l])
            coral_bottom = math.min(coral_bottom, layers[l])
        end
    end

    -- An active coral is its backplate, frame, icon and arrow, each on a layer of its own.
    local active_layers = {}

    for _, layer in ipairs(drawn[corals[3]]) do
        assert_nil(active_layers[layer], "two layers of an active coral share the layer " .. layer)
        active_layers[layer] = true
    end

    assert_equal(4, #drawn[corals[3]], "layers of an active coral with an arrow")
    assert_true(coral_bottom > MAP_TOP_LAYER,
        "a coral draws on the layer " .. coral_bottom .. ", which the frame and the map geometry use")

    local lowest_other = math.huge

    for i = 1, #others do
        local layers = drawn[others[i]]

        assert_true(layers ~= nil and #layers > 0, "the " .. others[i].unit .. " was not drawn")

        for l = 1, #layers do
            assert_true(layers[l] > coral_top, "the " .. others[i].unit .. " draws on the layer " .. layers[l]
                .. ", not above a coral's highest layer " .. coral_top)
            lowest_other = math.min(lowest_other, layers[l])
        end
    end

    for _, layer in ipairs(drawn[CENTRE_DOT]) do
        assert_true(layer > coral_top, "the centre dot draws on the layer " .. layer .. ", not above a coral")
    end

    -- The check saw what it is about: the threat look adds a backplate, a frame and the flash under
    -- an enemy's own marker, its brackets and chevron were drawn, and the flash is the lowest of all.
    for i = 1, #threat_targets do
        local threat_layers = drawn[threat_targets[i]]
        local lowest = math.huge

        for l = 1, #threat_layers do
            lowest = math.min(lowest, threat_layers[l])
        end

        assert_true(#threat_layers >= 6, "the " .. threat_targets[i].unit .. " drew only " .. #threat_layers
            .. " layers")
        assert_equal(lowest_other, lowest, "the lowest layer of the " .. threat_targets[i].unit)
    end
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
