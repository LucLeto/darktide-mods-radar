-- Hazard zones: the Karnak Twins' mines, Voltaic Storm strikes, Dust Vortices and barrel blasts as
-- circles on the radar floor. Installs the real module into a fake shared environment with game
-- objects shaped like the game's (a mine's projectile effect and damage extensions, an Expedition's
-- running environmental modifiers, vortex and hazard prop extensions), loads the real hazard layer
-- and the clipper against a recording `Gui.triangle` and `UIRenderer.draw_texture`, and runs both
-- together.

local MODULE_PATH = "Radar/scripts/mods/Radar/Radar_hazard_zones.lua"
local RENDERER_PATH = "Radar/scripts/mods/Radar/ui/Radar_hazard_patch_renderer.lua"
local HAZARD_PROP_SETTINGS_PATH = "scripts/settings/hazard_prop/hazard_prop_settings"
local DANCE_ACTIONS_PATH = "scripts/settings/breed/breed_actions/renegade/renegade_wizard_actions"

-- Zone kinds as the module hands them to the layer.
local MINE = 1
local STRIKE = 2
local VORTEX = 3
local EXPLOSIVE_BARREL = 4
local FIRE_BARREL = 5
local DANCE = 6

-- The mine template the tests use; every value differs from the game's, so a value that is read
-- shows apart from the module's fallback.
local TWINS_FUSE = { proximity_radius = 2.5, arm_time = 4, fuse_time = 1.5, explosion_z_offset = 0.75,
    explosion_template = { radius = 3.5 } }

-- The radar the layer draws on.
local CENTER_X = 400
local CENTER_Y = 300
local PROJECTION_RADIUS = 100
local UI_SCALE = 1.5
local START_LAYER = 100
local Z = 2

-- The HUD draws with the game's main clock, which runs since the game started, while the zones
-- are timed in gameplay time, which starts with each mission. The layer harness draws with a main
-- clock this far ahead of the gameplay time the zone module gives, as in the game.
local MAIN_CLOCK_AHEAD = 5000

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the tests that count what a
-- resting scan or a draw creates do not count compiled traces.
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

--- Kilobytes that `count` calls of `step` create while the collector is stopped; the smaller of two batches.
-- `collectgarbage("count")` also counts Lua's own stack, which a full collection can halve and the
-- first deep call grows back once; what the calls themselves create shows in every batch.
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

--- A stand-in for the game's `Vector3Box`; `unbox` hands back the box itself, so it creates nothing.
local function box(x, y, z)
    return {
        x = x,
        y = y,
        z = z,
        unbox = function(self)
            return self
        end,
    }
end

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `settings`, `on_disabled` (a handler installed before the module), `game_mode_name`
-- (nil while the game mode is unknown), `prop_settings` (false for a module that cannot be read) and
-- `dance_actions` (Rodin Karnak's action data, false for a module that cannot be read)
local function new_harness(options)
    options = options or {}

    local settings = options.settings or {}
    local calls = { system = 0, game_mode = 0, game_mode_name = 0, handler = 0, require = 0, has_extension = 0,
        position = 0, breed = 0, field = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        lines = {},
        clock = { t = 0 },
        hooks = {},
        vortices = {},
        props = {},
        bosses = {},
        events = {},
        off_radar = {},
        game_mode_name = options.game_mode_name,
        prop_settings = options.prop_settings == nil and {
            explosion_settings = { explosion_template = { radius = 6.5 } },
            fire_settings = { explosion_template = { radius = 5.5 } },
        } or options.prop_settings,
        dance_actions = options.dance_actions == nil and {
            name = "renegade_wizard",
            dance = {
                delay = 0.5,
                anim_event = { "tap_floor" },
                anim_damage_timings = { tap_floor = 4.5 },
                anim_duration = { tap_floor = 7.5 },
                circle_settings = {
                    { inner_radius = 2.5, outer_radius = 7 },
                    { inner_radius = 7, outer_radius = 12 },
                    { inner_radius = 12, outer_radius = 18 },
                    { inner_radius = 18, outer_radius = 24 },
                },
            },
        } or options.dance_actions,
    }
    local mod = { on_disabled = options.on_disabled }

    -- The game mode hands out its environmental modifier handler, which keeps the running modifiers.
    harness.modifiers_handler = { _active_environmental_modifiers = harness.events }
    harness.game_mode = {
        get_environmental_modifiers_handler = function(self)
            calls.handler = calls.handler + 1
            assert(self == harness.game_mode, "the handler was asked for without its game mode")

            return harness.modifiers_handler
        end,
    }

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    function mod:hook_safe(class_name, method_name, callback)
        harness.hooks[#harness.hooks + 1] = { class_name = class_name, method_name = method_name, callback = callback }
    end

    harness.vortex_system = {
        unit_to_extension_map = function()
            return harness.vortices
        end,
    }
    harness.prop_system = {
        unit_to_extension_map = function()
            return harness.props
        end,
    }
    harness.boss_system = {
        unit_to_extension_map = function()
            return harness.bosses
        end,
    }

    local env = {
        mod = mod,
        require = function(path)
            calls.require = calls.require + 1

            if path == DANCE_ACTIONS_PATH then
                if harness.dance_actions == false then
                    error("module not found")
                end

                return harness.dance_actions
            end

            assert(path == HAZARD_PROP_SETTINGS_PATH, "another game module was asked for")

            if harness.prop_settings == false then
                error("module not found")
            end

            return harness.prop_settings
        end,
        ScriptUnit = {
            has_extension = function(unit, system_name)
                calls.has_extension = calls.has_extension + 1
                assert(system_name == "projectile_damage_system", "another extension was asked for")

                return unit.damage
            end,
        },
    }

    setmetatable(env, { __index = _G })

    env._safe_extension_system = function(name)
        calls.system = calls.system + 1

        if harness.fail_system then
            error("the system was refused")
        end

        if name == "minion_vortex_system" then
            return harness.vortex_system
        elseif name == "hazard_prop_system" then
            return harness.prop_system
        elseif name == "boss_system" then
            return harness.boss_system
        end

        error("another extension system was asked for: " .. tostring(name))
    end

    env._safe_unit_alive = function(unit)
        return unit ~= nil and unit.alive ~= false
    end

    env._safe_unit_position = function(unit)
        calls.position = calls.position + 1

        return unit.alive ~= false and unit.position or nil
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    env._safe_game_mode_name = function()
        calls.game_mode_name = calls.game_mode_name + 1

        return harness.game_mode_name
    end

    env._safe_game_mode = function()
        calls.game_mode = calls.game_mode + 1

        return harness.game_mode
    end

    env._vector3_components = function(vector)
        if not vector then
            return nil, nil, nil
        end

        return vector.x, vector.y, vector.z
    end

    env._hazard_prop_position = function(unit)
        return unit.explosion_node
    end

    env._safe_unit_data_breed_name = function(unit)
        calls.breed = calls.breed + 1

        return unit.breed
    end

    -- A field of a unit's game object as the game syncs it; a boss's `fields`, false read as nil as
    -- Radar's own helper does.
    env._safe_unit_game_object_field = function(unit, field_name)
        calls.field = calls.field + 1

        local fields = unit.fields

        return fields and fields[field_name] or nil
    end

    assert(loadfile(MODULE_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Plays a projectile effect as the game's `start_fx` does, through the hooks the module installed.
    function harness.effect(projectile, effect_type)
        for i = 1, #harness.hooks do
            local hook = harness.hooks[i]

            if hook.class_name == "ProjectileFxExtension" and hook.method_name == "start_fx" then
                hook.callback(projectile.extension, effect_type, false)
            end
        end
    end

    --- Adds a projectile as a client holds it, or as the host does with a `damage` extension.
    -- ?tab: projectile_options `template_name`, `fuse`, `position` and `damage`
    function harness.add_projectile(projectile_options)
        projectile_options = projectile_options or {}

        local unit = {
            position = projectile_options.position or { x = 0, y = 0, z = 0 },
            damage = projectile_options.damage,
        }
        local template = {
            name = projectile_options.template_name or "twin_grenade",
            damage = { fuse = projectile_options.fuse or TWINS_FUSE },
        }

        return { unit = unit, extension = { _projectile_template = template, _unit = unit } }
    end

    --- Adds a running Expedition environmental modifier with strike entries, and returns its entry list.
    -- ?number: radius the modifier's strike radius, nil for a modifier without settings
    function harness.add_event(radius)
        local entries = {}
        local event = {
            environmental_modifier_name = "lightning_strikes_targeted_random_player",
            data = { dynamic_unit_spawning = entries },
        }

        if radius then
            event.template = { settings = { impact_radius = radius } }
        end

        harness.events[#harness.events + 1] = event

        return entries, event
    end

    --- A strike entry as the game keeps it.
    function harness.strike(x, y, z, start_time, delay, deal_damage)
        return {
            hit_position = box(x, y, z),
            start_time = start_time,
            delayed_spawn_time = delay,
            initial_delayed_spawn_time = delay,
            deal_damage = deal_damage ~= false,
        }
    end

    --- Adds a Dust Vortex as its extension holds it, active unless `starting`.
    function harness.add_vortex(x, y, z, starting)
        local unit = {}
        local extension = {
            _vfx_pos = box(x, y, z),
            _inner_radius = 3.2,
            _outer_radius = 8.4,
            _vortex_height = 12.4,
            _vortex_template = { movement_speed_debuff_radius = 14.6 },
            _dissipate_t = 100,
            _startup_t = starting and 7 or nil,
        }

        harness.vortices[unit] = extension

        return unit, extension
    end

    --- Adds a boss of a breed with the fields its game object syncs; Rodin Karnak by default, at
    -- spawn, with his dance's centre and no dance yet.
    function harness.add_boss(breed, fields)
        local unit = {
            breed = breed or "renegade_wizard",
            fields = fields or { center_position = { x = 10, y = 20, z = 3 }, safe_zone = 21 },
        }
        local extension = {}

        harness.bosses[unit] = extension

        return unit, extension
    end

    --- Adds a hazard prop as its extension holds it, a client's unless `host`.
    function harness.add_barrel(content, x, y, z, host)
        local unit = { explosion_node = { x = x, y = y, z = z } }
        local extension = { _current_state = "idle", _content = content, _trigger_timer = 0, _is_server = host == true }

        harness.props[unit] = extension

        return unit, extension
    end

    -- The lists tracking's stand-in hands over, reused so that a resting scan creates nothing.
    local radar_targets = { { unit = {}, kind = "ammo_small" } }
    local barrel_targets = {}

    --- Runs one radar scan; a droppable tick unless `droppable` is false.
    -- Tracking's stand-in then hands over its targets, one of another kind first and then the
    -- marker of every barrel with a blast content a test did not take off the radar, of the kind
    -- the content gives. With `no_radar` no collection is ever handed over, and a scan with
    -- `collected` false hands none over.
    function harness.scan(t, droppable, collected)
        if t then
            harness.clock.t = t
        end

        env._scan_hazard_zones(droppable ~= false)

        if options.no_radar or collected == false then
            return
        end

        local count = 1

        for unit, extension in pairs(harness.props) do
            local content = extension._content
            local kind = content == "explosion" and "hazard_explosive_barrel" or content == "fire" and "hazard_fire_barrel"
                or nil

            if kind ~= nil and not harness.off_radar[unit] then
                local target = barrel_targets[unit]

                if target == nil then
                    target = { unit = unit }
                    barrel_targets[unit] = target
                end

                target.kind = kind
                count = count + 1
                radar_targets[count] = target
            end
        end

        env._sync_hazard_barrel_outlines(radar_targets, count)
    end

    --- Runs a scan every quarter second up to `t` and the last one at `t`, as the radar does at its
    -- slowest rate; the scans before `t` are not droppable ticks, and the one at `t` is unless
    -- `droppable` is false.
    function harness.scan_to(t, droppable)
        local step_t = harness.clock.t + 0.25

        while step_t < t - 1e-9 do
            harness.scan(step_t, false)
            step_t = step_t + 0.25
        end

        harness.scan(t, droppable)
    end

    --- The zones the layer is handed, as a list, or nil.
    function harness.zones()
        local zones, count = mod:get_hazard_zones()

        if zones == nil then
            return nil
        end

        local list = {}

        for i = 1, count do
            list[i] = zones[i]
        end

        return list
    end

    --- Every zone the module lists, the hidden ones too, through the list it keeps.
    function harness.listed()
        local list = {}

        for index = 1, 255 do
            local name, value = debug.getupvalue(env._scan_hazard_zones, index)

            if name == nil then
                break
            elseif name == "_scan" then
                for inner = 1, 255 do
                    local inner_name, inner_value = debug.getupvalue(value, inner)

                    if inner_name == nil then
                        break
                    elseif inner_name == "_finish_pass" then
                        for deep = 1, 255 do
                            local deep_name, deep_value = debug.getupvalue(inner_value, deep)

                            if deep_name == nil then
                                break
                            elseif deep_name == "_zones" then
                                for i = 1, #deep_value do
                                    list[i] = deep_value[i]
                                end

                                return list
                            end
                        end
                    end
                end
            end
        end

        error("the module's zone list was not found")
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

--- How many zones of a list the layer draws; the visible ones.
local function visible_count(list)
    local count = 0

    for _, zone in ipairs(list or {}) do
        if zone.visible then
            count = count + 1
        end
    end

    return count
end

--- The zone of a kind in a list, the first one when there are several.
local function zone_of(list, kind)
    for _, zone in ipairs(list or {}) do
        if zone.kind == kind then
            return zone
        end
    end
end

-- ------------------------------------------------------------------------------------------
-- The Karnak Twins' mines
-- ------------------------------------------------------------------------------------------

test("one safe hook on the projectile effects records the Twins' mines and nothing else", function()
    local harness = new_harness()

    assert_equal(1, #harness.hooks, "hooks installed")
    assert_equal("ProjectileFxExtension", harness.hooks[1].class_name, "the hooked class")
    assert_equal("start_fx", harness.hooks[1].method_name, "the hooked method")

    -- Another projectile's effects, and a mine's other effects, leave nothing behind.
    local grenade = harness.add_projectile({ template_name = "renegade_grenadier_fire_grenade" })
    local mine = harness.add_projectile({ position = { x = 4, y = 3, z = 1 } })

    harness.effect(grenade, "impact")
    harness.effect(grenade, "fuse")
    harness.effect(mine, "spawn")
    harness.effect(mine, "stick")
    harness.scan(0.5)
    assert_equal(0, #harness.listed(), "zones of other projectiles or effects")
    assert_nil(harness.zones(), "a zone before the mine landed")

    -- The mine lands; it is shown from its impact, with the radii of its template, faint until armed.
    harness.clock.t = 1
    harness.effect(mine, "impact")
    harness.scan(1)

    local zones = harness.zones()

    assert_equal(1, zones and #zones, "zones once the mine landed")

    local zone = zones[1]

    assert_equal(MINE, zone.kind, "the kind")
    assert_equal(4, zone.x, "x")
    assert_equal(3, zone.y, "y")
    assert_equal(1, zone.z, "z")
    assert_equal(2.5, zone.fill_radius, "the trigger radius is the filled zone")
    assert_equal(3.5, zone.ring_radius, "the blast radius is the outline")
    assert_equal(0, zone.faint_ring_radius, "a faint outline")
    assert_equal(3.5, zone.reach_radius, "the reach")
    assert_equal(3.75, zone.reach_above, "the blast's reach above the feet, from the height it goes off at")
    assert_equal(5.25, zone.reach_below, "the blast's reach below the feet, from the height it goes off at")
    assert_equal(-math.huge, zone.show_t, "shown from its impact")
    assert_equal(math.huge, zone.end_t, "an end before its fuse")
    assert_equal(5, zone.faint_until_t, "faint until its arming time has passed")
    assert_equal(false, zone.flash_end_t, "a flash before its fuse")
    assert_equal(false, zone.grow, "a growing fill")
    assert_equal(true, zone.visible, "visible")
    assert_equal(1, harness.mod:get_hazard_time(), "the time the zones are timed in")

    -- The same mine a Havoc mutator drops counts too.
    local bauble = harness.add_projectile({ template_name = "mutator_pestilent_bauble_projectile",
        position = { x = -5, y = 0, z = 0 } })

    harness.effect(bauble, "impact")
    harness.scan(1.25)
    assert_equal(2, #harness.zones(), "the mutator's mine")
end)

test("a mine flashes from its fuse until the blast, and leaves with its unit on the droppable tick", function()
    local harness = new_harness()
    local mine = harness.add_projectile({ position = { x = 1, y = 1, z = 0 } })

    harness.clock.t = 2
    harness.effect(mine, "impact")
    harness.scan(2)

    -- A second impact, a bounce, keeps the first arming time.
    harness.clock.t = 3
    harness.effect(mine, "impact")
    harness.scan(3)

    local zone = harness.zones()[1]

    assert_equal(6, zone.faint_until_t, "the arming time after a bounce")

    -- A player sets it off; armed, flashing until the blast, drawn a quarter second past it.
    harness.clock.t = 7
    harness.effect(mine, "fuse")
    assert_equal(-math.huge, zone.faint_until_t, "faint once set off")
    assert_equal(8.5, zone.flash_end_t, "the flash ends with the fuse")
    assert_equal(1.5, zone.duration, "the fuse time the flash speeds up over")
    assert_equal(8.75, zone.end_t, "drawn until a quarter second past the blast")

    -- A second fuse effect changes nothing.
    harness.clock.t = 7.5
    harness.effect(mine, "fuse")
    assert_equal(8.5, zone.flash_end_t, "the flash after a second fuse effect")

    -- The unit leaves; the mine goes on the next droppable tick, and not on a scan between.
    mine.unit.alive = false
    harness.scan(9, false)
    assert_equal(1, #harness.listed(), "the mine left on a scan between droppable ticks")
    harness.scan(9.25)
    assert_equal(0, #harness.listed(), "the mine stayed after its unit left")
    assert_nil(harness.zones(), "zones after the mine left")

    -- A new unit at the same handle is a new mine.
    mine.unit.alive = true
    harness.clock.t = 10
    harness.effect(mine, "impact")
    harness.scan(10)
    assert_equal(14, harness.zones()[1].faint_until_t, "the new mine's arming time")
end)

test("a mine first seen by its fuse, as a joining player sees it, is armed at once", function()
    local harness = new_harness()
    local mine = harness.add_projectile({ position = { x = 1, y = 2, z = 0 } })

    -- The game syncs the fuse before the impact to a joining player.
    harness.clock.t = 20
    harness.effect(mine, "fuse")
    harness.clock.t = 20.01
    harness.effect(mine, "impact")
    harness.scan(20.01)

    local zone = harness.zones()[1]

    assert_equal(-math.huge, zone.show_t, "shown")
    assert_equal(-math.huge, zone.faint_until_t, "armed")
    assert_equal(21.5, zone.flash_end_t, "flashing from the fuse")
end)

test("the host's own damage extension gives the exact arming, fuse and blast", function()
    local harness = new_harness()
    local damage = { _proximity_check_started = false }
    local host_mine = harness.add_projectile({ position = { x = 1, y = 1, z = 0 }, damage = damage })
    local client_mine = harness.add_projectile({ position = { x = 9, y = 1, z = 0 } })

    harness.clock.t = 1
    harness.effect(host_mine, "impact")
    harness.effect(client_mine, "impact")
    harness.scan(1)

    local host_zone = zone_of(harness.zones(), MINE)

    assert_equal(5, host_zone.faint_until_t, "the arming time before the host counts it")

    -- The host arms the mine on its first update after the impact.
    damage._proximity_check_started = true
    damage._arm_time = 5.03
    harness.scan(1.25)
    assert_equal(5.03, host_zone.faint_until_t, "the host's arming time")

    -- The host's trigger restarts its life time, and the fuse ends a fuse time later.
    damage._fuse_started = true
    damage._life_time = 0.4
    harness.scan(6)
    assert_equal(-math.huge, host_zone.faint_until_t, "armed once the host's fuse runs")
    assert_near(7.1, host_zone.flash_end_t, 1e-9, "the flash from the host's fuse")
    assert_near(7.35, host_zone.end_t, 1e-9, "the end from the host's fuse")

    -- Once the host has blasted it, the mine is drawn no more, though its unit lingers.
    damage._marked_for_deletion = true
    harness.scan(7)
    assert_equal(7, host_zone.end_t, "the end once the host blasted the mine")

    -- The damage extension is asked once per mine; a client's mine has none.
    harness.scan(7.25)
    assert_equal(2, harness.calls.has_extension, "damage extension lookups for two mines over four ticks")
end)

test("the mines option hides the mines and keeps following them", function()
    local harness = new_harness({ settings = { show_hazard_twin_mines = false } })
    local mine = harness.add_projectile({ position = { x = 1, y = 1, z = 0 } })

    harness.clock.t = 1
    harness.effect(mine, "impact")
    harness.scan(1)
    assert_nil(harness.zones(), "a mine drawn with the option off")
    assert_equal(1, #harness.listed(), "the mine was not followed with the option off")

    harness.settings.show_hazard_twin_mines = true
    harness.scan(1.25)
    assert_equal(1, #harness.zones(), "the mine once the option is on")
end)

test("a mine is shown once its place can be read, and its place is read until it is armed", function()
    local harness = new_harness()
    local mine = harness.add_projectile({ position = { x = 1, y = 1, z = 0 } })
    local position = mine.unit.position

    mine.unit.position = nil
    harness.clock.t = 1
    harness.effect(mine, "impact")
    harness.scan(1)
    assert_nil(harness.zones(), "a mine without a place")

    -- It rolls a little before it rests.
    mine.unit.position = position
    harness.scan(1.25)
    assert_equal(1, harness.zones()[1].x, "the place once it can be read")
    mine.unit.position = { x = 1.5, y = 1, z = 0 }
    harness.scan(1.5)
    assert_equal(1.5, harness.zones()[1].x, "the place while arming")

    -- Armed, it is read no more.
    local reads = harness.calls.position

    mine.unit.position = { x = 3, y = 1, z = 0 }
    harness.scan(5.25)
    harness.scan(5.5)
    assert_equal(reads, harness.calls.position, "places read after the mine was armed")
    assert_equal(1.5, harness.zones()[1].x, "the place after the mine was armed")
end)

-- ------------------------------------------------------------------------------------------
-- Voltaic Storm strikes
-- ------------------------------------------------------------------------------------------

test("only the strikes the game warns of are drawn, from the warning until the bolt lands", function()
    local harness = new_harness({ game_mode_name = "expedition" })
    local entries = harness.add_event(6)

    entries[1] = harness.strike(10, 10, 1, 12, 2.5, false)
    entries[2] = harness.strike(-3, 4, 2, 12, 2.5)

    -- A strike whose warning has not started yet keeps its whole delay after its start.
    harness.scan(10, false)

    local zones = harness.zones()

    assert_equal(1, zones and #zones, "zones of one warned and one ambient strike")

    local zone = zones[1]

    assert_equal(STRIKE, zone.kind, "the kind")
    assert_equal(-3, zone.x, "x")
    assert_equal(4, zone.y, "y")
    assert_equal(2, zone.z, "z")
    assert_equal(6, zone.fill_radius, "the radius of the event's settings")
    assert_equal(6, zone.reach_radius, "the reach")
    assert_equal(0, zone.ring_radius, "an outline")
    assert_equal(true, zone.grow, "a growing fill")
    assert_equal(12, zone.show_t, "shown from the warning")
    assert_equal(14.5, zone.end_t, "the bolt lands its delay after the warning")
    assert_equal(2.5, zone.duration, "the wind-up")

    -- Once the warning runs, the game counts the delay down.
    entries[2].delayed_spawn_time = 1.5
    harness.scan(13, false)
    assert_equal(14.5, zone.end_t, "the landing while the delay counts down")

    -- The bolt lands and the game drops the entry; the zone goes with the next scan.
    entries[2] = nil
    harness.scan(14.5, false)
    assert_nil(harness.zones(), "a strike after it landed")
    assert_equal(0, #harness.listed(), "a landed strike left in the list")

    -- An event without settings has the game's radius, and a strike its own wind-up.
    local other = harness.add_event(nil)

    other[1] = harness.strike(0, 0, 0, 15, 3.1)
    harness.scan(15, false)
    assert_equal(5, harness.zones()[1].fill_radius, "the radius of an event without settings")
    assert_equal(3.1, harness.zones()[1].duration, "a strike's own wind-up")
end)

test("outside an Expedition no event is read, and the game mode is asked once", function()
    local harness = new_harness({ game_mode_name = nil })
    local entries = harness.add_event(5)

    entries[1] = harness.strike(0, 0, 0, 1, 2.5)

    -- While the game mode is unknown it is asked again.
    harness.scan(1, false)
    harness.scan(1.1, false)
    assert_equal(2, harness.calls.game_mode_name, "game mode name lookups while unknown")
    assert_nil(harness.zones(), "a strike before the game mode is known")

    harness.game_mode_name = "coop_complete_objective"
    harness.scan(1.2, false)
    harness.scan(1.3, false)
    harness.scan(1.4, false)
    assert_equal(3, harness.calls.game_mode_name, "game mode name lookups outside an Expedition")
    assert_equal(0, harness.calls.game_mode, "game mode lookups outside an Expedition")
    assert_equal(0, harness.calls.handler, "handler lookups outside an Expedition")
    assert_nil(harness.zones(), "a strike outside an Expedition")

    -- In an Expedition the environmental modifier handler is asked for once and kept.
    local expedition = new_harness({ game_mode_name = "expedition" })
    local strikes = expedition.add_event(5)

    strikes[1] = expedition.strike(0, 0, 0, 1, 2.5)
    expedition.scan(1, false)
    expedition.scan(1.1, false)
    expedition.scan(1.2, false)
    assert_equal(1, expedition.calls.game_mode, "game mode lookups in an Expedition")
    assert_equal(1, expedition.calls.handler, "handler lookups in an Expedition")
    assert_equal(1, #expedition.zones(), "the strike in an Expedition")
end)

test("the storm option off drops the strikes, and an unreadable strike is not drawn", function()
    local harness = new_harness({ game_mode_name = "expedition" })
    local entries = harness.add_event(5)

    entries[1] = harness.strike(0, 0, 0, 1, 2.5)
    entries[2] = harness.strike(1, 1, 0, 1, 2.5)
    entries[2].hit_position = nil
    entries[3] = harness.strike(2, 2, 0, 1, 2.5)
    entries[3].initial_delayed_spawn_time = 0
    harness.scan(1, false)
    assert_equal(3, #harness.listed(), "strikes followed")
    assert_equal(1, visible_count(harness.zones()), "strikes drawn of one readable and two unreadable")

    harness.settings.show_hazard_voltaic_storm = false
    harness.scan(1.1, false)
    assert_equal(0, #harness.listed(), "strikes followed with the option off")
    assert_nil(harness.zones(), "strikes drawn with the option off")

    harness.settings.show_hazard_voltaic_storm = true
    harness.scan(1.2, false)
    assert_equal(1, visible_count(harness.zones()), "the strike once the option is on again")
end)

test("strikes are read from the game mode's environmental modifier handler and nowhere else", function()
    local harness = new_harness({ game_mode_name = "expedition", settings = { debug_mode = true } })
    local entries = harness.add_event(5)
    local game_mode = harness.game_mode

    entries[1] = harness.strike(0, 0, 0, 1, 2.5)

    -- The game mode of 1.13.4 kept its running events on a logic object, which 1.14.0 removed.
    harness.game_mode = { _game_mode_logic = { _active_events = harness.events } }
    harness.scan(1, false)
    assert_nil(harness.zones(), "a strike without the handler")

    -- A getter that fails or hands out no handler is asked again on the next scan, and the scan
    -- itself does not fail.
    harness.game_mode = {
        get_environmental_modifiers_handler = function()
            error("no handler")
        end,
    }
    harness.scan(1.1, false)
    assert_nil(harness.zones(), "a strike while the getter fails")

    harness.game_mode = {
        get_environmental_modifiers_handler = function()
            return nil
        end,
    }
    harness.scan(1.2, false)
    assert_nil(harness.zones(), "a strike while the game mode has no handler")
    assert_equal(0, harness.lines_with("[Radar] hazard zone scan failed"), "failed scans")

    harness.game_mode = game_mode
    harness.scan(1.3, false)
    assert_equal(1, harness.zones() and #harness.zones(), "the strike once the game mode hands out its handler")
    assert_equal(4, harness.calls.game_mode, "game mode lookups until the handler was found")
    assert_equal(1, harness.calls.handler, "handler lookups")

    -- The handler's list is read on every scan, so a modifier the game starts later is followed.
    local later = harness.add_event(6)

    later[1] = harness.strike(5, 5, 0, 1.4, 2.5)
    harness.scan(1.4, false)
    assert_equal(2, #harness.zones(), "the strikes of both modifiers")
    assert_equal(6, harness.zones()[2].fill_radius, "the later modifier's radius")
    assert_equal(1, harness.calls.handler, "handler lookups once the handler was found")
end)

-- ------------------------------------------------------------------------------------------
-- Dust Vortices
-- ------------------------------------------------------------------------------------------

test("a vortex has the radii of its extension, is followed on every scan and is faint while not active", function()
    local harness = new_harness()
    local unit, extension = harness.add_vortex(20, 30, 4, true)

    harness.scan(1, false)

    local zone = harness.zones()[1]

    assert_equal(VORTEX, zone.kind, "the kind")
    assert_equal(3.2, zone.fill_radius, "the grab radius is the filled zone")
    assert_equal(8.4, zone.ring_radius, "the pull radius is the outline")
    assert_equal(14.6, zone.faint_ring_radius, "the slow radius is the faint outline")
    assert_equal(14.6, zone.reach_radius, "the reach")
    assert_equal(6.2, zone.reach_above, "how far above the feet it pulls in, half its height")
    assert_equal(12.4, zone.reach_below, "how far below the feet it pulls in, its height")
    assert_equal(20, zone.x, "x")
    assert_equal(30, zone.y, "y")
    assert_equal(4, zone.z, "z")
    assert_equal(math.huge, zone.faint_until_t, "faint while it starts up")

    -- It walks; every scan follows it, not only the droppable tick.
    extension._vfx_pos.x = 21
    harness.scan(1.05, false)
    assert_equal(21, zone.x, "the place on a scan between droppable ticks")

    extension._startup_t = nil
    harness.scan(1.1, false)
    assert_equal(-math.huge, zone.faint_until_t, "faint once active")

    extension._lifetime_end = 60
    harness.scan(1.15, false)
    assert_equal(math.huge, zone.faint_until_t, "full while it dies down")

    extension._lifetime_end = nil
    extension._dissipate_t = nil
    harness.scan(1.2, false)
    assert_equal(math.huge, zone.faint_until_t, "full before its first update")

    -- A unit that gets another extension is followed anew; one that leaves goes.
    harness.vortices[unit] = { _vfx_pos = box(0, 0, 0), _dissipate_t = 1 }
    harness.scan(1.25, false)

    local renewed = harness.zones()[1]

    assert_true(renewed ~= zone, "the vortex was not followed anew")
    assert_equal(3, renewed.fill_radius, "the game's grab radius without one in the extension")
    assert_equal(8, renewed.ring_radius, "the game's pull radius without one in the extension")
    assert_equal(14, renewed.faint_ring_radius, "the game's slow radius without a template")
    assert_equal(6.5, renewed.reach_above, "half the game's height without one in the extension")
    assert_equal(13, renewed.reach_below, "the game's height without one in the extension")

    harness.vortices[unit] = nil
    harness.scan(1.3, false)
    assert_nil(harness.zones(), "a vortex after its unit left")
    assert_equal(0, #harness.listed(), "a vortex left in the list")
end)

test("the vortex option off drops the vortices, and one without a place is not drawn", function()
    local harness = new_harness({ settings = { show_hazard_dust_vortex = false } })
    local _, extension = harness.add_vortex(1, 1, 0)

    harness.scan(1, false)
    assert_equal(0, #harness.listed(), "a vortex followed with the option off")

    harness.settings.show_hazard_dust_vortex = nil
    extension._vfx_pos = nil
    harness.scan(1.1, false)
    assert_equal(1, #harness.listed(), "the vortex was not followed")
    assert_nil(harness.zones(), "a vortex without a place drawn")
end)

test("a vortex without a usable height pulls in as far up and down as the game's", function()
    local harness = new_harness()
    local heights = { 0 / 0, math.huge, -math.huge, -5, 0, "20" }
    local units = {}

    for i, height in ipairs(heights) do
        local unit, extension = harness.add_vortex(i * 2, 0, 0)

        extension._vortex_height = height
        units[unit] = tostring(height)
    end

    harness.scan(1, false)

    local listed = harness.listed()

    assert_equal(#heights, #listed, "the vortices followed")

    for _, zone in ipairs(listed) do
        local name = "a height of " .. units[zone.unit]

        assert_equal(6.5, zone.reach_above, name .. ": the reach above the feet")
        assert_equal(13, zone.reach_below, name .. ": the reach below the feet")
    end
end)

-- ------------------------------------------------------------------------------------------
-- Rodin Karnak's dance
-- ------------------------------------------------------------------------------------------

test("Rodin Karnak is found among the bosses once by his breed, and his dance listed hidden at its centre", function()
    local harness = new_harness()

    harness.add_boss("chaos_beast_of_nurgle", {})
    harness.add_boss()
    harness.scan(1)
    harness.scan(1.2)

    local listed = harness.listed()
    local dance = zone_of(listed, DANCE)

    assert_equal(1, #listed, "zones listed")
    assert_true(dance ~= nil, "the dance is listed")
    assert_equal(false, dance.visible, "a dance before its first wave")
    assert_nil(harness.zones(), "zones handed to the layer before the first wave")
    assert_equal(10, dance.x, "x")
    assert_equal(20, dance.y, "y")
    assert_equal(3, dance.z, "z")
    assert_equal(2.5, dance.core_radius, "the middle that burns all along, the first ring's inner edge")
    assert_equal(24, dance.outer_radius, "the outermost ring")
    assert_equal(24, dance.reach_radius, "how far the dance reaches")
    assert_equal(24, dance.reach_above, "how far above the player's feet the dance reaches them")
    assert_equal(24, dance.reach_below, "how far below the player's feet the dance reaches them")
    assert_equal(2, harness.calls.breed, "breeds read; once for each boss")

    -- A boss whose breed cannot be read yet is asked again.
    local later = harness.add_boss(nil, {})

    later.breed = nil
    harness.scan(1.4)
    later.breed = "renegade_wizard"
    later.fields = { center_position = { x = -5, y = 0, z = 0 }, safe_zone = 21 }
    harness.scan(1.6)
    assert_equal(2, #harness.listed(), "a second Rodin Karnak once his breed is known")
end)

test("a dance wave starts when the safe ring changes and burns from the game's timing while its flag is on", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)

    -- The game starts a wave; the action data says the rings burn 5 s later and the wave lasts 8 s.
    -- The scans between the droppable ticks read the dance too.
    harness.scan_to(9.75)
    boss.fields.safe_zone = 2
    boss.fields.dance_is_stopping = false
    harness.scan(10, false)

    local dance = zone_of(harness.zones(), DANCE)

    assert_true(dance ~= nil and dance.visible, "the dance in its first wave")
    assert_equal(7, dance.fill_radius, "the safe ring's inner edge")
    assert_equal(12, dance.ring_radius, "the safe ring's outer edge")
    assert_equal(15, dance.flash_end_t, "the outlines flash until the burn")
    assert_equal(5, dance.duration, "over the wave's warning")
    assert_equal(false, dance.burning, "the rings before the burn")

    -- A burn flag left on from an earlier dance is not trusted until shortly before the burn.
    boss.fields.should_play_damage_vfx = true
    harness.scan_to(14.4, false)
    assert_equal(false, dance.burning, "a burn flag well before the burn")
    assert_equal(15, dance.flash_end_t, "the flash before the burn")
    harness.scan(14.6, false)
    assert_equal(true, dance.burning, "the rings once they burn")
    assert_equal(false, dance.flash_end_t, "the flash once the rings burn")

    -- The burn ends, and the warning is over until the next wave starts.
    boss.fields.should_play_damage_vfx = false
    harness.scan_to(18)
    assert_equal(false, dance.burning, "the rings after the burn")
    assert_equal(false, dance.flash_end_t, "the flash after the burn")
    assert_true(dance.visible, "the dance between two waves")

    boss.fields.safe_zone = 4
    harness.scan(18.1, false)
    assert_equal(18, dance.fill_radius, "the next safe ring's inner edge")
    assert_equal(24, dance.ring_radius, "the next safe ring's outer edge")
    assert_equal(23.1, dance.flash_end_t, "the next wave's warning")
    assert_equal(1, #harness.zones(), "one dance through its waves")
end)

test("a dance already running at its first sight is drawn from its next wave, and no ring starts none", function()
    local harness = new_harness()
    local boss = harness.add_boss(nil, { center_position = { x = 0, y = 0, z = 0 }, safe_zone = 3,
        dance_is_stopping = false, should_play_damage_vfx = true })

    harness.scan(1)
    harness.scan_to(5)
    assert_nil(harness.zones(), "a dance at its first sight, as a joining player sees it")

    boss.fields.safe_zone = 9
    harness.scan_to(6)
    assert_nil(harness.zones(), "a safe ring the dance does not have")

    boss.fields.safe_zone = 1
    harness.scan_to(7)

    local dance = zone_of(harness.zones(), DANCE)

    assert_true(dance ~= nil and dance.visible, "the dance from its next wave")
    assert_equal(2.5, dance.fill_radius, "the first ring's inner edge")
    assert_equal(7, dance.ring_radius, "the first ring's outer edge")

    -- A dance whose centre cannot be read is not drawn until it can be.
    local blind = harness.add_boss(nil, { safe_zone = 21 })

    harness.scan_to(8)
    blind.fields.safe_zone = 2
    harness.scan_to(9)
    assert_equal(1, visible_count(harness.zones()), "a dance without its centre")
    blind.fields.center_position = { x = 1, y = 2, z = 3 }
    harness.scan_to(9.5)
    assert_equal(2, visible_count(harness.zones()), "a dance once its centre is read")
end)

test("a dance Radar did not read for a while is drawn from its next wave again", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    harness.scan_to(9.75)
    boss.fields.safe_zone = 2
    harness.scan_to(11)
    assert_equal(1, #harness.zones(), "the dance in its wave")

    -- No scan runs while the player is dead or the radar is off; two waves pass meanwhile, and the
    -- first scan back sees a third, already well under way.
    boss.fields.safe_zone = 3
    boss.fields.safe_zone = 1
    boss.fields.should_play_damage_vfx = true
    harness.scan(29)
    assert_nil(harness.zones(), "a wave first seen after the gap")

    local dance = zone_of(harness.listed(), DANCE)

    assert_equal(false, dance.wave_t, "the wave before the gap")
    harness.scan_to(33.75, false)
    assert_nil(harness.zones(), "the rest of that wave")

    -- The next change starts a wave again, timed from the change.
    boss.fields.should_play_damage_vfx = false
    boss.fields.safe_zone = 2
    harness.scan(34, false)
    assert_equal(1, #harness.zones(), "the next wave")
    assert_equal(39, dance.flash_end_t, "the next wave's warning, from the change")

    -- A pause of a second, as a long frame can make, keeps the dance.
    harness.scan(35)
    assert_equal(1, #harness.zones(), "the dance after a scan a second later")
end)

test("a pause without a change of the safe ring keeps the running wave and its burn", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    harness.scan_to(9.75)
    boss.fields.safe_zone = 2
    harness.scan_to(11)

    local dance = zone_of(harness.zones(), DANCE)

    -- The radar is switched off and on again; the game kept the same wave meanwhile.
    harness.scan(13.1)
    assert_true(dance.visible, "the wave after the pause")
    assert_equal(15, dance.flash_end_t, "its warning, still timed from its start")
    boss.fields.should_play_damage_vfx = true
    harness.scan_to(15)
    assert_true(dance.visible and dance.burning, "its burn")
end)

test("a pause across a change of the safe ring during a burn leaves out the wave it hid", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    harness.scan_to(9.75)
    boss.fields.safe_zone = 2
    harness.scan_to(14.75)
    boss.fields.should_play_damage_vfx = true
    harness.scan_to(17.5)

    local dance = zone_of(harness.zones(), DANCE)

    assert_true(dance ~= nil and dance.burning, "the dance burning before the pause")

    -- The player dies in the burn; the next wave starts at 18 while Radar does not scan.
    boss.fields.should_play_damage_vfx = false
    boss.fields.safe_zone = 3
    harness.scan(19)
    assert_nil(harness.zones(), "a wave first seen after a pause of 1.5 s")
    assert_equal(false, dance.wave_t, "the wave before the pause")
    harness.scan_to(25.75)
    assert_nil(harness.zones(), "the rest of that wave")
    boss.fields.safe_zone = 1
    harness.scan(26)
    assert_equal(31, dance.flash_end_t, "the next wave's warning")
end)

test("a dance ends when the game says so, or when no wave follows its last one", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    harness.scan_to(9.75)
    boss.fields.safe_zone = 2
    harness.scan_to(10)
    assert_equal(1, #harness.zones(), "the dance in its wave")

    boss.fields.dance_is_stopping = true
    harness.scan_to(12)
    assert_nil(harness.zones(), "the dance once it stops")

    -- The next dance may change its ring before the stop is lifted; its wave counts from then.
    harness.scan_to(39.75)
    boss.fields.safe_zone = 3
    harness.scan(40)
    assert_nil(harness.zones(), "a wave while the stop is still set")
    boss.fields.dance_is_stopping = false
    harness.scan(40.2)

    local dance = zone_of(harness.zones(), DANCE)

    assert_true(dance ~= nil, "the next dance once the stop is lifted")
    assert_equal(45, dance.flash_end_t, "its wave counts from the ring's change")

    -- Without a new wave the dance leaves 2 s after its wave's end.
    harness.scan_to(49.9)
    assert_equal(1, #harness.zones(), "the dance just before its last wave runs out")
    harness.scan(50.1)
    assert_nil(harness.zones(), "the dance after its last wave ran out")
    assert_equal(1, #harness.listed(), "Rodin Karnak still followed")
end)

test("a dance's rings and times come from the boss's action data, the game's own when it cannot be read", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    boss.fields.safe_zone = 3
    harness.scan(2)

    local requires = harness.calls.require

    boss.fields.safe_zone = 4
    harness.scan(3)
    assert_equal(requires, harness.calls.require, "the action data read again in the mission")

    local broken = {
        false,
        {},
        { dance = {
            circle_settings = { { inner_radius = 3, outer_radius = 8 }, { inner_radius = 9, outer_radius = 13 } },
            delay = -1, anim_event = { "tap_floor" }, anim_damage_timings = { tap_floor = 4 },
            anim_duration = { tap_floor = 7 } } },
        { dance = { circle_settings = { { inner_radius = 0 / 0, outer_radius = 8 } }, delay = 0.5,
            anim_event = { "tap_floor" }, anim_damage_timings = { tap_floor = 8 },
            anim_duration = { tap_floor = 7 } } },
        { dance = { circle_settings = { { inner_radius = 4, outer_radius = 2 } } } },
    }

    for index, actions in ipairs(broken) do
        local fallback = new_harness({ dance_actions = actions })
        local other = fallback.add_boss()

        fallback.scan(1)
        other.fields.safe_zone = 4
        fallback.scan(2)

        local dance = zone_of(fallback.zones(), DANCE)

        assert_true(dance ~= nil, "the dance with broken action data " .. index)
        assert_equal(19, dance.fill_radius, "the game's fourth ring's inner edge " .. index)
        assert_equal(24.5, dance.ring_radius, "the game's fourth ring's outer edge " .. index)
        assert_equal(3, dance.core_radius, "the game's middle " .. index)
        assert_equal(24.5, dance.outer_radius, "the game's outermost ring " .. index)
        assert_near(2 + 4.8333, dance.flash_end_t, 1e-9, "the game's burn timing " .. index)
    end

    -- A new mission reads the action data anew.
    harness.dance_actions.dance.circle_settings[4].outer_radius = 30
    harness.env._reset_hazard_zone_state()
    harness.bosses[boss] = nil
    boss = harness.add_boss()
    harness.scan(10)
    boss.fields.safe_zone = 4
    harness.scan(11)
    assert_equal(30, zone_of(harness.zones(), DANCE).ring_radius, "the outermost ring of the new mission")
end)

test("the rings option off drops the dance unread, and a boss that leaves takes his dance along", function()
    local harness = new_harness({ settings = { show_hazard_spillway_rings = false } })
    local boss = harness.add_boss()

    harness.scan(1)
    boss.fields.safe_zone = 2
    harness.scan(2)
    assert_equal(0, #harness.listed(), "a dance while its option is off")
    assert_equal(0, harness.calls.breed + harness.calls.field, "reads while the option is off")

    harness.settings.show_hazard_spillway_rings = nil
    harness.scan(3)
    assert_equal(1, #harness.listed(), "the dance once the option is on")
    assert_nil(harness.zones(), "a wave the option was off for")
    boss.fields.safe_zone = 3
    harness.scan(4)
    assert_equal(1, #harness.zones(), "the next wave")

    harness.settings.show_hazard_spillway_rings = false
    harness.scan(5)
    assert_equal(0, #harness.listed(), "the dance once the option is off again")

    harness.settings.show_hazard_spillway_rings = true
    harness.scan(6)
    assert_equal(1, #harness.listed(), "the dance once the option is on again")
    boss.fields.safe_zone = 4
    harness.scan(6.5)
    assert_equal(1, #(harness.zones() or {}), "the next wave after the option came back")

    harness.bosses[boss] = nil
    harness.scan(7)
    assert_equal(0, #harness.listed(), "the dance of a boss that left")

    -- A unit that gets another boss extension is followed anew.
    local unit = harness.add_boss()

    harness.scan(8)

    local first = zone_of(harness.listed(), DANCE)

    harness.bosses[unit] = {}
    harness.scan(9)

    local second = zone_of(harness.listed(), DANCE)

    assert_true(first ~= nil and second ~= nil and first ~= second, "a new dance for the new extension")
    assert_equal(1, #harness.listed(), "zones after the extension changed")
end)

test("a failing scan and the mission reset drop the dance, which then returns from its next wave", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    boss.fields.safe_zone = 2
    harness.scan(1.25)
    assert_equal(1, #harness.zones(), "the dance in its wave")

    harness.fail_system = true
    harness.scan(1.5)
    assert_nil(harness.zones(), "the dance after a failing scan")
    harness.fail_system = false
    harness.scan_to(6.75)
    assert_equal(1, #harness.listed(), "the dance followed again after the rest")
    assert_nil(harness.zones(), "the wave the failure cut")
    boss.fields.safe_zone = 3
    harness.scan(7)
    assert_equal(1, #harness.zones(), "the dance from its next wave")

    harness.env._reset_hazard_zone_state()
    assert_nil(harness.zones(), "the dance after the mission reset")
    harness.scan(7.25)
    assert_nil(harness.zones(), "the dance at its first sight in the new mission")
    boss.fields.safe_zone = 1
    harness.scan(7.5)
    assert_equal(1, #harness.zones(), "the dance from its next wave in the new mission")
end)

test("a dance's scans create nothing once it is followed", function()
    local harness = new_harness()
    local boss = harness.add_boss()

    harness.scan(1)
    boss.fields.safe_zone = 2
    harness.scan(1.25)

    local t = 1.25
    local ring = 2
    local created = created_kilobytes(400, function()
        t = t + 0.25
        ring = ring == 2 and 3 or 2
        boss.fields.safe_zone = ring
        boss.fields.should_play_damage_vfx = not boss.fields.should_play_damage_vfx
        harness.scan(t, false)
    end)

    assert_equal(1, #harness.zones(), "the dance through its waves")
    assert_equal(0, created, "kilobytes 400 dance scans created")
end)

test("debug logs write a dance's waves, its burns and its end", function()
    local harness = new_harness({ settings = { debug_mode = true } })
    local boss = harness.add_boss()

    harness.scan(1)
    harness.scan_to(9.75)
    boss.fields.safe_zone = 2
    harness.scan(10)
    harness.scan_to(14.75)
    boss.fields.should_play_damage_vfx = true
    harness.scan(15)
    harness.scan(15.5)
    boss.fields.dance_is_stopping = true
    harness.scan(16)
    boss.fields.dance_is_stopping = false
    boss.fields.safe_zone = 3
    harness.scan(16.25)
    boss.fields.safe_zone = 1
    harness.scan(30)
    boss.fields.safe_zone = 4
    harness.scan(30.25)
    harness.scan_to(40.5)

    assert_equal(1, harness.lines_with("[Radar] hazard zone | id=1 kind=dance x=10.0 y=20.0 z=3.0"), "the listing")
    assert_equal(1, harness.lines_with("[Radar] hazard zone dance wave | id=1 safe=2 inner=7.0 outer=12.0 t=10.00"),
        "the wave")
    assert_equal(1, harness.lines_with("[Radar] hazard zone dance burn | id=1 after=5.00 t=15.00"), "the burn, once")
    assert_equal(1, harness.lines_with("[Radar] hazard zone dance end | id=1 reason=stopping t=16.00"), "the stop")
    assert_equal(1, harness.lines_with("[Radar] hazard zone dance end | id=1 reason=gap t=30.00"), "the gap")
    assert_equal(1, harness.lines_with("[Radar] hazard zone dance end | id=1 reason=no_wave t=40.50"), "no next wave")
    assert_equal(3, harness.lines_with("[Radar] hazard zone dance end"), "ends written")
end)

-- ------------------------------------------------------------------------------------------
-- Barrels
-- ------------------------------------------------------------------------------------------

test("a barrel with a blast has the game's radius, and the setting says when its outline is drawn", function()
    local harness = new_harness()
    local explosive, explosive_extension = harness.add_barrel("explosion", 1, 2, 3)
    local fire, fire_extension = harness.add_barrel("fire", -4, 5, 0)
    local unknown, unknown_extension = harness.add_barrel("undefined", 7, 7, 0)

    harness.add_barrel("gas", 9, 9, 0)
    harness.add_barrel("none", 8, 8, 0)
    harness.scan(1)

    local listed = harness.listed()

    assert_equal(2, #listed, "barrels with a blast")

    local explosive_zone = zone_of(listed, EXPLOSIVE_BARREL)
    local fire_zone = zone_of(listed, FIRE_BARREL)

    assert_equal(6.5, explosive_zone.ring_radius, "the explosive barrel's radius from the game's template")
    assert_equal(5.5, fire_zone.ring_radius, "the fire barrel's radius from the game's template")
    assert_equal(0, explosive_zone.fill_radius, "a barrel's filled zone")
    assert_equal(1, explosive_zone.x, "x at the explosion node")
    assert_equal(3, explosive_zone.z, "z at the explosion node")
    assert_equal(1, harness.calls.require, "the game's settings are read once")

    -- By default the outline is drawn while the fuse runs.
    assert_nil(harness.zones(), "an outline around a barrel at rest")
    explosive_extension._current_state = "triggered"
    harness.scan(1.25)
    assert_equal(true, explosive_zone.visible, "the outline of a triggered barrel")
    assert_equal(false, fire_zone.visible, "the outline of a barrel at rest")
    assert_equal(1, visible_count(harness.zones()), "zones drawn while one barrel is triggered")

    harness.settings.fire_barrel_blast_zone = "always"
    harness.scan(1.5)
    assert_equal(true, fire_zone.visible, "the outline of a fire barrel at rest, always")

    harness.settings.explosive_barrel_blast_zone = "off"
    harness.settings.fire_barrel_blast_zone = "off"
    harness.scan(1.75)
    assert_nil(harness.zones(), "an outline with the setting off")

    -- A barrel whose content arrives later is followed once it holds a blast.
    harness.settings.explosive_barrel_blast_zone = "always"
    harness.settings.fire_barrel_blast_zone = "always"
    unknown_extension._content = "explosion"
    harness.scan(2)
    assert_equal(3, #harness.zones(), "the barrel whose content arrived")

    -- A broken barrel goes, and so does a prop that leaves the system.
    explosive_extension._current_state = "broken"
    harness.props[fire] = nil
    harness.scan(2.25)

    local remaining = harness.listed()

    assert_equal(1, #remaining, "barrels left after one broke and one left")
    assert_true(remaining[1].unit == unknown, "the remaining barrel")
    assert_nil(harness.env._hazard_barrel_fuse_end_t(explosive), "the fuse of a broken barrel")

    -- Without the game's settings the radii are the game's own.
    local fallback = new_harness({ prop_settings = false, settings = { explosive_barrel_blast_zone = "always", fire_barrel_blast_zone = "always" } })

    fallback.add_barrel("explosion", 0, 0, 0)
    fallback.add_barrel("fire", 2, 0, 0)
    fallback.scan(1)
    assert_equal(6, zone_of(fallback.zones(), EXPLOSIVE_BARREL).ring_radius, "the explosive radius without settings")
    assert_equal(5, zone_of(fallback.zones(), FIRE_BARREL).ring_radius, "the fire radius without settings")
end)

test("a barrel's outline follows its kind's option and is drawn only while its marker is on the radar", function()
    local harness = new_harness({ settings = { explosive_barrel_blast_zone = "always" } })
    local explosive = harness.add_barrel("explosion", 0, 0, 0)
    local fire, fire_extension = harness.add_barrel("fire", 8, 0, 0)

    -- Each kind has its own option; the fire barrels keep the default, drawn while triggered.
    harness.scan(1)

    local explosive_zone = zone_of(harness.listed(), EXPLOSIVE_BARREL)
    local fire_zone = zone_of(harness.listed(), FIRE_BARREL)

    assert_equal(true, explosive_zone.visible, "the explosive barrel's outline, always")
    assert_equal(false, fire_zone.visible, "the fire barrel's outline at rest, while triggered")
    fire_extension._current_state = "triggered"
    harness.scan(1.25)
    assert_equal(true, fire_zone.visible, "the fire barrel's outline once triggered")

    -- A barrel whose marker the last target collection left out, beyond the radar range, past the
    -- marker limit, switched off or untagged while only tagged items show, has no outline. It
    -- comes and goes with its marker between droppable ticks too, and the other barrel keeps its own.
    harness.off_radar[explosive] = true
    harness.scan(1.3, false)
    assert_equal(false, explosive_zone.visible, "the outline of a barrel whose marker is off the radar")
    assert_equal(true, fire_zone.visible, "the other barrel's outline")
    assert_true(harness.zones() ~= nil, "zones handed over with one outline drawn")
    harness.off_radar[explosive] = nil
    harness.scan(1.35, false)
    assert_equal(true, explosive_zone.visible, "the outline once the marker is back on the radar")

    -- Only a barrel marker puts its barrel on the radar, and a barrel marker the module does not
    -- follow changes nothing.
    harness.env._sync_hazard_barrel_outlines({ { unit = explosive, kind = "ammo_small" },
        { unit = {}, kind = "hazard_fire_barrel" } }, 2)
    assert_equal(false, explosive_zone.visible, "the outline of a barrel only another kind's target holds")
    assert_equal(false, fire_zone.visible, "the outline of a barrel left out of the collection")
    assert_nil(harness.zones(), "zones handed over with no barrel on the radar")
    harness.env._sync_hazard_barrel_outlines({ { unit = explosive, kind = "hazard_explosive_barrel" } }, 1)
    assert_equal(true, explosive_zone.visible, "the outline of a barrel whose marker heads the list")
    assert_equal(1, visible_count(harness.zones()), "outlines drawn with the first target's barrel")

    -- Once no outline is drawn, the layer is handed no zone, and it is handed them again with a marker.
    harness.off_radar[explosive] = true
    harness.off_radar[fire] = true
    harness.scan(1.4, false)
    assert_nil(harness.zones(), "zones handed over with every barrel marker off the radar")
    harness.off_radar[fire] = nil
    harness.scan(1.45, false)
    assert_equal(1, visible_count(harness.zones()), "outlines drawn with one marker back")
    harness.scan(1.5)
    assert_equal(1, visible_count(harness.zones()), "outlines drawn after a droppable tick")

    -- A marker on the radar draws no outline its option does not want, and the droppable scan
    -- already hides it before the next collection.
    harness.off_radar[explosive] = nil
    harness.scan(1.6)
    assert_equal(true, explosive_zone.visible, "the outline with both markers on the radar")
    harness.settings.explosive_barrel_blast_zone = "off"
    harness.scan(1.75, true, false)
    assert_equal(false, explosive_zone.visible, "the outline of a barrel whose option is off, before a collection")
    harness.scan(1.8)
    assert_equal(false, explosive_zone.visible, "the outline of a barrel whose option is off")
    assert_nil(harness.env._hazard_barrel_fuse_end_t(explosive), "the fuse of a barrel at rest")

    -- Before any collection is handed over, no outline is drawn, however much its option wants it.
    local fresh = new_harness({ settings = { explosive_barrel_blast_zone = "always" }, no_radar = true })

    fresh.add_barrel("explosion", 0, 0, 0)
    fresh.scan(1)
    assert_equal(false, zone_of(fresh.listed(), EXPLOSIVE_BARREL).visible, "an outline before any collection")
    assert_nil(fresh.zones(), "zones handed over before any collection")

    -- Without a barrel, a collection costs nothing and changes nothing.
    local empty = new_harness()

    empty.env._sync_hazard_barrel_outlines({ { unit = {}, kind = "hazard_explosive_barrel" } }, 1)
    assert_nil(empty.zones(), "zones handed over without a barrel")
end)

test("a barrel's fuse runs by the host's own timer, and on a client from its first sight", function()
    local harness = new_harness()
    local client_barrel, client_extension = harness.add_barrel("explosion", 0, 0, 0)
    local host_barrel, host_extension = harness.add_barrel("fire", 5, 0, 0, true)
    local fuse_end_t = harness.env._hazard_barrel_fuse_end_t

    harness.scan(10)
    assert_nil(fuse_end_t(client_barrel), "the fuse of a barrel at rest")

    -- A barrel's outline flashes over the game's fuse time until its fuse ends, as its marker does.
    local client_zone = zone_of(harness.listed(), EXPLOSIVE_BARREL)
    local host_zone = zone_of(harness.listed(), FIRE_BARREL)

    assert_equal(3, client_zone.duration, "the fuse time a barrel's outline flashes over")
    assert_equal(false, client_zone.flash_end_t, "the flash of a barrel at rest")

    client_extension._current_state = "triggered"
    harness.scan(10.25)
    assert_equal(13.25, fuse_end_t(client_barrel), "a client's fuse from its first sight")
    assert_equal(13.25, client_zone.flash_end_t, "a client's outline flashes until its fuse ends")
    harness.scan(10.5)
    assert_equal(13.25, fuse_end_t(client_barrel), "a client's fuse on a later tick")
    client_extension._current_state = "exploding"
    harness.scan(10.75)
    assert_equal(13.25, fuse_end_t(client_barrel), "a client's fuse while exploding")
    client_extension._current_state = "idle"
    harness.scan(11)
    assert_nil(fuse_end_t(client_barrel), "the fuse of a barrel back at rest")
    assert_equal(false, client_zone.flash_end_t, "the flash of a barrel back at rest")

    host_extension._current_state = "triggered"
    host_extension._trigger_timer = 2.2
    harness.scan(20)
    assert_near(22.2, fuse_end_t(host_barrel), 1e-9, "the host's fuse")
    assert_near(22.2, host_zone.flash_end_t, 1e-9, "the host's outline flashes until its fuse ends")
    assert_equal(3, host_zone.duration, "the fuse time the host's outline flashes over")
    host_extension._trigger_timer = 1.1
    harness.scan(21.25)
    assert_near(22.35, fuse_end_t(host_barrel), 1e-9, "the host's fuse on a later tick")
    host_extension._trigger_timer = -0.1
    harness.scan(22.5)
    assert_equal(22.5, fuse_end_t(host_barrel), "the host's fuse once its timer ran out")

    assert_nil(fuse_end_t({}), "the fuse of a unit that is no barrel")
end)

-- ------------------------------------------------------------------------------------------
-- Life of the module
-- ------------------------------------------------------------------------------------------

test("a blast reaches a player's feet within its radius and 1 m more, from where it goes off", function()
    local harness = new_harness({ game_mode_name = "expedition",
        settings = { explosive_barrel_blast_zone = "always", fire_barrel_blast_zone = "always" } })

    -- The test template's mine goes off 0.75 m above where it lies, so its blast reaches that much
    -- less far above a player's feet and that much farther below them. A fuse without that height
    -- goes off where the mine lies, a negative height is applied as the game applies it, one that is
    -- not a finite number counts as none, and a mine without a readable fuse has the game's values of
    -- 1.13.4, a 3 m blast half a metre up.
    local mine = harness.add_projectile({ position = { x = 1, y = 0, z = 0 } })
    local level = harness.add_projectile({ position = { x = 2, y = 0, z = 0 },
        fuse = { proximity_radius = 2, explosion_template = { radius = 3 } } })
    local sunk = harness.add_projectile({ position = { x = 2, y = 1, z = 0 },
        fuse = { proximity_radius = 2, explosion_z_offset = -0.25, explosion_template = { radius = 3 } } })
    local undefined = harness.add_projectile({ position = { x = 2, y = 2, z = 0 },
        fuse = { proximity_radius = 2, explosion_z_offset = 0 / 0, explosion_template = { radius = 3 } } })
    local endless = harness.add_projectile({ position = { x = 2, y = 3, z = 0 },
        fuse = { proximity_radius = 2, explosion_z_offset = math.huge, explosion_template = { radius = 3 } } })
    local bottomless = harness.add_projectile({ position = { x = 2, y = 4, z = 0 },
        fuse = { proximity_radius = 2, explosion_z_offset = -math.huge, explosion_template = { radius = 3 } } })
    local bare = harness.add_projectile({ position = { x = 3, y = 0, z = 0 }, fuse = "none" })
    local entries = harness.add_event(6)

    harness.clock.t = 1

    for _, projectile in ipairs({ mine, level, sunk, undefined, endless, bottomless, bare }) do
        harness.effect(projectile, "impact")
    end

    entries[1] = harness.strike(-3, 4, 2, 1, 2.5)
    harness.add_barrel("explosion", 0, 5, 0)
    harness.add_barrel("fire", 0, -5, 0)
    harness.scan(1)

    local listed = harness.listed()

    local function reach_of(zone, name)
        assert_true(zone ~= nil, name .. " was not listed")

        return { zone.reach_above, zone.reach_below }
    end

    local function mine_of(projectile)
        for _, zone in ipairs(listed) do
            if zone.unit == projectile.unit then
                return zone
            end
        end
    end

    local expected = {
        { reach_of(mine_of(mine), "the mine"), 3.75, 5.25, "the mine going off above where it lies" },
        { reach_of(mine_of(level), "the level mine"), 4, 4, "a mine going off where it lies" },
        { reach_of(mine_of(sunk), "the sunk mine"), 4.25, 3.75, "a mine going off below where it lies" },
        { reach_of(mine_of(undefined), "the mine without a number"), 4, 4, "a mine whose height is not a number" },
        { reach_of(mine_of(endless), "the endless mine"), 4, 4, "a mine whose height is endless" },
        { reach_of(mine_of(bottomless), "the bottomless mine"), 4, 4, "a mine whose height is endless downwards" },
        { reach_of(mine_of(bare), "the bare mine"), 3.5, 4.5, "a mine without a readable fuse" },
        { reach_of(zone_of(listed, STRIKE), "the strike"), 7, 7, "a strike" },
        { reach_of(zone_of(listed, EXPLOSIVE_BARREL), "the explosive barrel"), 7.5, 7.5, "an explosive barrel" },
        { reach_of(zone_of(listed, FIRE_BARREL), "the fire barrel"), 6.5, 6.5, "a fire barrel" },
    }

    for _, entry in ipairs(expected) do
        assert_equal(entry[2], entry[1][1], entry[4] .. ": the reach above the feet")
        assert_equal(entry[3], entry[1][2], entry[4] .. ": the reach below the feet")
    end
end)

test("zones keep the order they appeared in, and a resting scan creates nothing", function()
    local harness = new_harness({ game_mode_name = "expedition", settings = { explosive_barrel_blast_zone = "always", fire_barrel_blast_zone = "always" } })
    local mine = harness.add_projectile({ position = { x = 1, y = 1, z = 0 } })
    local entries = harness.add_event(5)

    harness.clock.t = 1
    harness.effect(mine, "impact")
    harness.scan(1)
    harness.add_vortex(5, 5, 0)
    harness.scan(1.05, false)
    entries[1] = harness.strike(3, 3, 0, 2, 2.5)
    entries[2] = harness.strike(4, 4, 0, 2, 2.5)
    harness.scan(1.1, false)
    harness.add_barrel("explosion", 6, 6, 0)
    harness.scan(1.25)

    local kinds = {}

    for _, zone in ipairs(harness.zones()) do
        kinds[#kinds + 1] = zone.kind
    end

    assert_equal("1,3,2,2,4", table.concat(kinds, ","), "the order the zones appeared in")

    local first_strike = entries[1]

    table.remove(entries, 1)
    harness.scan(1.3, false)
    kinds = {}

    for _, zone in ipairs(harness.zones()) do
        kinds[#kinds + 1] = zone.kind
    end

    assert_equal("1,3,2,4", table.concat(kinds, ","), "the order after a strike landed")
    assert_true(first_strike ~= nil, "the first strike")

    -- Resting scans, droppable ticks and the scans between them, create nothing.
    local t = 6
    local created = created_kilobytes(400, function()
        t = t + 0.05
        harness.scan(t, math.floor(t * 20 + 0.5) % 5 == 0)
    end)

    assert_true(created < 0.5, "resting scans created " .. created .. " KB")
end)

test("a failing scan drops what it held, rests five seconds and tries again", function()
    local harness = new_harness({ settings = { debug_mode = true, explosive_barrel_blast_zone = "always", fire_barrel_blast_zone = "always" } })

    harness.add_barrel("explosion", 0, 0, 0)
    harness.add_vortex(5, 5, 0)
    harness.scan(10)
    assert_equal(2, #harness.zones(), "zones before the failure")

    harness.fail_system = true
    harness.scan(11)
    assert_nil(harness.zones(), "zones after a failure")
    assert_equal(1, harness.lines_with("[Radar] hazard zone scan failed"), "the failure line")

    harness.fail_system = false

    local asked = harness.calls.system

    harness.scan(15.9)
    assert_equal(asked, harness.calls.system, "the game was asked while the scan rests")
    harness.scan(16)
    assert_equal(2, #harness.zones(), "zones once the scan runs again")
end)

test("the mission reset and disabling the mod clear everything, and the disable handler is chained", function()
    local previous_calls = 0
    local harness = new_harness({
        game_mode_name = "expedition",
        settings = { explosive_barrel_blast_zone = "always", fire_barrel_blast_zone = "always" },
        on_disabled = function()
            previous_calls = previous_calls + 1
        end,
    })
    local mine = harness.add_projectile({ position = { x = 1, y = 1, z = 0 } })
    local entries = harness.add_event(5)

    entries[1] = harness.strike(0, 0, 0, 1, 2.5)
    harness.add_barrel("explosion", 0, 0, 0)
    harness.clock.t = 1
    harness.effect(mine, "impact")
    harness.scan(1)
    assert_equal(3, #harness.zones(), "zones before the reset")

    harness.env._reset_hazard_zone_state()
    assert_nil(harness.zones(), "zones after the mission reset")
    assert_equal(0, #harness.listed(), "zones listed after the mission reset")

    -- The new mission asks the game mode and the barrel settings again.
    harness.scan(2)
    assert_equal(2, harness.calls.game_mode, "game mode lookups after the reset")
    assert_equal(2, harness.calls.handler, "handler lookups after the reset")
    assert_equal(2, harness.calls.require, "barrel setting reads after the reset")

    harness.mod.on_disabled("disabled")
    assert_equal(1, previous_calls, "the previous disable handler")
    assert_nil(harness.zones(), "zones after the mod was disabled")
end)

test("debug logs write each new zone, each end, a mine's effects and a barrel's trigger", function()
    local quiet = new_harness({ game_mode_name = "expedition" })
    local quiet_mine = quiet.add_projectile()

    quiet.clock.t = 1
    quiet.effect(quiet_mine, "impact")
    quiet.scan(1)
    assert_equal(0, #quiet.lines, "lines without debug mode")

    local harness = new_harness({ game_mode_name = "expedition", settings = { debug_mode = true } })
    local mine = harness.add_projectile({ position = { x = 1, y = 2, z = 0 } })
    local _, barrel_extension = harness.add_barrel("explosion", 0, 0, 0)
    local entries = harness.add_event(5)

    harness.clock.t = 1
    harness.effect(mine, "impact")
    harness.effect(mine, "fuse")
    entries[1] = harness.strike(0, 0, 0, 1, 2.5)
    barrel_extension._current_state = "triggered"

    local vortex = harness.add_vortex(5, 5, 0)

    harness.scan(1)
    assert_equal(1, harness.lines_with("[Radar] hazard zone | id=1 kind=mine x=1.0 y=2.0 z=0.0 fill=2.5 ring=3.5"),
        "the mine's line")
    assert_equal(1, harness.lines_with("[Radar] hazard zone mine impact | id=1 t=1.00"), "the impact line")
    assert_equal(1, harness.lines_with("[Radar] hazard zone mine fuse | id=1 t=1.00"), "the fuse line")
    assert_equal(1, harness.lines_with("kind=explosive_barrel"), "the barrel's line")
    assert_equal(1, harness.lines_with("[Radar] hazard zone barrel triggered | id=2 left=3.00"), "the trigger line")
    assert_equal(1, harness.lines_with("kind=strike"), "the strike's line")
    assert_equal(1, harness.lines_with("[Radar] hazard zone | id=4 kind=vortex x=5.0 y=5.0 z=0.0 fill=3.2 ring=8.4"),
        "the vortex's line at its place")

    -- A strike's end says when its warning showed and when its bolt landed, and a vortex's end when
    -- it left.
    entries[1] = nil
    harness.vortices[vortex] = nil
    harness.scan(1.1, false)
    assert_equal(1, harness.lines_with("[Radar] hazard zone gone | id=3 kind=strike t=1.10 show=1.00 end=3.50"),
        "the strike's end")
    assert_equal(1, harness.lines_with("[Radar] hazard zone gone | id=4 kind=vortex t=1.10"), "the vortex's end")
end)

-- ------------------------------------------------------------------------------------------
-- The hazard layer
-- ------------------------------------------------------------------------------------------

local COLORS = {
    radar_hazard_twin_mine = { 220, 255, 45, 35 },
    radar_hazard_voltaic_storm = { 200, 80, 170, 255 },
    radar_hazard_dust_vortex = { 200, 230, 190, 110 },
    radar_hazard_spillway_rings = { 200, 230, 60, 200 },
}
local MARKER_COLORS = {
    hazard_explosive_barrel = { 255, 205, 156, 77 },
    hazard_fire_barrel = { 255, 255, 110, 0 },
}
local FILL_OPACITY = 0.5
local BAND_OPACITY = 0.5
local FAINT_OPACITY = 0.4
-- The yellow of a flash, the Pox Gas indicator's, without its opacity.
local FLASH_RGB = { 255, 205, 0 }
-- The layers a zone icon's dark outline and the icon itself are drawn on, above the pass start
-- layer, and the outline's opacity for an icon of full opacity.
local OUTLINE_LAYER = Z + 4
local ICON_LAYER = Z + 5
local OUTLINE_ALPHA = 120

--- A zone as the module hands it to the layer; a blast reaches its radius and 1 m more above and
-- below a player's feet, as the module gives it, a mine's from half a metre above where it lies,
-- a vortex pulls in from half its 13 m height below it to its height above it, and a dance reaches
-- as far up and down as its outermost ring, unless set.
local function fake_zone(kind, fields)
    local zone = {
        kind = kind,
        x = 0,
        y = 0,
        z = 0,
        fill_radius = 0,
        ring_radius = 0,
        faint_ring_radius = 0,
        outer_radius = 0,
        core_radius = 0,
        reach_radius = 0,
        show_t = -math.huge,
        end_t = math.huge,
        faint_until_t = -math.huge,
        grow = false,
        duration = 0,
        flash_end_t = false,
        burning = false,
        visible = true,
    }

    for key, value in pairs(fields or {}) do
        zone[key] = value
    end

    zone.reach_radius = math.max(zone.fill_radius, zone.ring_radius, zone.faint_ring_radius, zone.outer_radius)

    if zone.reach_above == nil then
        if kind == DANCE then
            zone.reach_above, zone.reach_below = zone.outer_radius, zone.outer_radius
        elseif kind == VORTEX then
            zone.reach_above, zone.reach_below = 6.5, 13
        else
            local radius = kind == STRIKE and zone.fill_radius or zone.ring_radius
            local height = kind == MINE and 0.5 or 0

            zone.reach_above = radius + 1 - height
            zone.reach_below = radius + 1 + height
        end
    end

    return zone
end

--- A colour's look; its fill or its outline, faint or full.
local function look(color, fill, faint)
    local alpha = color[1]

    if fill then
        alpha = alpha * FILL_OPACITY
    end

    if faint then
        alpha = alpha * FAINT_OPACITY
    end

    return { math.floor(alpha + 0.5), color[2], color[3], color[4] }
end

--- A colour's band; half of its fill's opacity, faint or full.
local function band_look(color, faint)
    local alpha = color[1] * FILL_OPACITY * BAND_OPACITY

    if faint then
        alpha = alpha * FAINT_OPACITY
    end

    return { math.floor(alpha + 0.5), color[2], color[3], color[4] }
end

--- A colour's opacity on other red, green and blue values; an icon's or a flash's look, faint or full.
local function on_rgb(color, rgb, faint)
    local alpha = color[1]

    if faint then
        alpha = alpha * FAINT_OPACITY
    end

    return { math.floor(alpha + 0.5), rgb[1], rgb[2], rgb[3] }
end

--- Loads a fresh layer and clipper against recording engine stand-ins.
-- The fake `Color` stamps the frame it was made in, and the fake `Gui.triangle` refuses a colour
-- from another frame. `draw_texture` records each icon in `textures` and each copy of an icon's
-- dark outline, on the layer below, in `outlines`. With `plain` the stand-ins create nothing.
-- `draw` hands the layer `MAIN_CLOCK_AHEAD` seconds more than the gameplay time its zones are
-- timed in, which `mod:get_hazard_time` answers with.
-- ?tab: options `settings`, `forward` (the view direction, north-up without), `plain`,
-- `zones_from` (a function asked for the zones instead of the harness's own list), `time_from` (a
-- function asked for the gameplay time) and `no_time` (a mod without `get_hazard_time`)
local function new_renderer(options)
    options = options or {}

    local harness = { emitted = {}, textures = {}, outlines = {}, frame = 0, settings = options.settings or {}, lines = {},
        values = {}, colors = {}, marker_colors = {}, overview = false, forward = options.forward or false,
        plain_triangles = 0, plain_textures = 0, asked = 0, clip_calls = 0 }
    local mod = {}
    local previous = { get_mod = rawget(_G, "get_mod"), Gui = rawget(_G, "Gui"), Vector3 = rawget(_G, "Vector3"),
        Color = rawget(_G, "Color"), require = rawget(_G, "require") }

    for prefix, color in pairs(COLORS) do
        harness.colors[prefix] = color
    end

    for kind, color in pairs(MARKER_COLORS) do
        harness.marker_colors[kind] = color
    end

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
        return harness.colors[prefix] or fallback
    end

    function mod:get_marker_color(kind, fallback)
        return harness.marker_colors[kind] or fallback
    end

    function mod:radar_profiler_value(name, value)
        harness.values[name] = value
    end

    function mod:radar_projection_forward()
        if harness.forward then
            return harness.forward.x, harness.forward.y
        end

        return nil, nil
    end

    function mod:io_dofile(path)
        local result = assert(loadfile(path .. ".lua"))()

        if path:find("Radar_triangle_clipper", 1, true) then
            return function(...)
                harness.clip_calls = harness.clip_calls + 1

                return result(...)
            end
        end

        return result
    end

    if not options.no_time then
        function mod:get_hazard_time()
            if options.time_from then
                return options.time_from()
            end

            return harness.zone_t
        end
    end

    function mod:get_hazard_zones()
        harness.asked = harness.asked + 1

        if options.zones_from then
            return options.zones_from()
        end

        if harness.zones == nil then
            return nil, nil
        end

        return harness.zones, #harness.zones
    end

    local ui_renderer_module = {
        draw_texture = options.plain and function()
            harness.plain_textures = harness.plain_textures + 1
        end or function(_, material, position, size, color)
            local list = position[3] == OUTLINE_LAYER and harness.outlines or harness.textures

            list[#list + 1] = {
                material = material,
                x = position[1],
                y = position[2],
                layer = position[3],
                width = size[1],
                height = size[2],
                color = { color[1], color[2], color[3], color[4] },
            }
        end,
    }

    rawset(_G, "get_mod", function()
        return mod
    end)
    rawset(_G, "require", function(name)
        assert(name == "scripts/managers/ui/ui_renderer", "unexpected require of " .. tostring(name))

        return ui_renderer_module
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
    rawset(_G, "Gui", {
        triangle = options.plain and function()
            harness.plain_triangles = harness.plain_triangles + 1
        end or function(_, a, b, c, layer, color)
            assert(color.frame == harness.frame, "a colour from another frame was drawn")
            harness.emitted[#harness.emitted + 1] = { a[1], a[2], b[1], b[2], c[1], c[2], layer = layer,
                color = color }
        end,
    })

    harness.renderer = assert(loadfile(RENDERER_PATH))()

    for name, value in pairs(previous) do
        rawset(_G, name, value)
    end

    harness.render_settings = { start_layer = START_LAYER }

    local ui_renderer = { gui = {}, scale = UI_SCALE, render_settings = harness.render_settings }
    local rotation = {}

    --- Draws one frame at the gameplay time `t` and returns the triangles drawn; with `plain`, the
    -- lists are not made anew. The layer is handed the main clock, `MAIN_CLOCK_AHEAD` seconds later.
    function harness.draw(t, player, range, style, icon_scale)
        harness.frame = harness.frame + 1
        harness.zone_t = t

        if not options.plain then
            harness.emitted = {}
            harness.textures = {}
            harness.outlines = {}
        end

        harness.renderer.draw(ui_renderer, t + MAIN_CLOCK_AHEAD, player, rotation, CENTER_X, CENTER_Y,
            PROJECTION_RADIUS, range, Z, style or "circle", icon_scale)

        return harness.emitted
    end

    --- Where the radar puts a world point, in UI pixels from the radar centre.
    function harness.project(x, y, player, range)
        local scale = PROJECTION_RADIUS / range
        local dx, dy = x - player.x, y - player.y

        return dx * scale, -dy * scale
    end

    return harness
end

local function same_color(color, expected)
    return color[1] == expected[1] and color[2] == expected[2] and color[3] == expected[3] and color[4] == expected[4]
end

--- The triangles of a colour, with their vertices as offsets from the radar centre in UI pixels.
local function triangles_of(emitted, color)
    local list = {}

    for _, triangle in ipairs(emitted) do
        if same_color(triangle.color, color) then
            local entry = {}

            for v = 0, 2 do
                entry[v * 2 + 1] = triangle[v * 2 + 1] / UI_SCALE - CENTER_X
                entry[v * 2 + 2] = triangle[v * 2 + 2] / UI_SCALE - CENTER_Y
            end

            list[#list + 1] = entry
        end
    end

    return list
end

--- The summed area of triangles, in square UI pixels.
local function area_of(list)
    local area = 0

    for _, t in ipairs(list) do
        area = area + math.abs((t[3] - t[1]) * (t[6] - t[2]) - (t[5] - t[1]) * (t[4] - t[2])) * 0.5
    end

    return area
end

--- The nearest and the farthest distance of the triangles' vertices from a point.
local function distance_range(list, cx, cy)
    local nearest, farthest = math.huge, 0

    for _, t in ipairs(list) do
        for v = 0, 2 do
            local d = math.sqrt((t[v * 2 + 1] - cx) ^ 2 + (t[v * 2 + 2] - cy) ^ 2)

            nearest = math.min(nearest, d)
            farthest = math.max(farthest, d)
        end
    end

    return nearest, farthest
end

--- The area of a regular polygon of `n` corners on a circle.
local function polygon_area(radius, n)
    return n * 0.5 * radius * radius * math.sin(2 * math.pi / n)
end

--- The corners of triangles at a distance from a point, as exact keys, and their count.
local function corners_at(list, cx, cy, radius)
    local keys, count = {}, 0

    for _, t in ipairs(list) do
        for v = 0, 2 do
            local x, y = t[v * 2 + 1], t[v * 2 + 2]

            if math.abs(math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2) - radius) < 1e-6 then
                local key = string.format("%.17g,%.17g", x, y)

                if not keys[key] then
                    keys[key] = true
                    count = count + 1
                end
            end
        end
    end

    return keys, count
end

--- Whether two key sets hold the same keys.
local function same_keys(a, b)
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

test("the layer is active for a visible zone alone, which it draws without any patch", function()
    local harness = new_renderer()

    assert_equal(false, harness.renderer.is_active(), "active without a zone")

    harness.zones = { fake_zone(MINE, { fill_radius = 2, ring_radius = 3 }) }
    assert_equal(true, harness.renderer.is_active(), "inactive with a zone")
    assert_true(#harness.draw(1, { x = 0, y = 0, z = 0 }, 25) > 0, "a zone drawn without any patch")
end)

test("a mine is a fan in half of its colour's opacity up to its outline, a band two pixels wide", function()
    local harness = new_renderer()
    local player = { x = 1, y = -2, z = 0 }
    local range = 20
    local scale = PROJECTION_RADIUS / range

    harness.zones = { fake_zone(MINE, { x = 4, y = 3, z = 0.5, fill_radius = 2, ring_radius = 3 }) }

    local emitted = harness.draw(1, player, range)
    local cx, cy = harness.project(4, 3, player, range)
    local fill = triangles_of(emitted, look(COLORS.radar_hazard_twin_mine, true, false))
    local ring = triangles_of(emitted, look(COLORS.radar_hazard_twin_mine, false, false))

    -- The blast hurts in full out to the outline, so the fill reaches past the 10 pixels of the
    -- trigger zone to the outline's inner edge, 14 pixels out, on the outline's 16 corners.
    assert_equal(16, #fill, "triangles of the filled zone")
    assert_near(polygon_area(3 * scale - 1, 16), area_of(fill), 1e-6, "the filled zone's area")

    for _, t in ipairs(fill) do
        assert_near(cx, t[1], 1e-9, "a fan triangle's first corner x")
        assert_near(cy, t[2], 1e-9, "a fan triangle's first corner y")
    end

    -- The blast outline, 15 pixels across its radius, is a band of 16 segments, two triangles each.
    local nearest, farthest = distance_range(ring, cx, cy)

    assert_equal(32, #ring, "triangles of the outline")
    assert_near(3 * scale - 1, nearest, 1e-6, "the outline's inner edge")
    assert_near(3 * scale + 1, farthest, 1e-6, "the outline's outer edge")
    assert_near(polygon_area(3 * scale + 1, 16) - polygon_area(3 * scale - 1, 16), area_of(ring), 1e-6,
        "the outline's area")

    -- The fill and the outline share their corners, so no floor shows between them and nothing is
    -- drawn twice.
    local fill_edge, fill_corners = corners_at(fill, cx, cy, 3 * scale - 1)

    assert_equal(16, fill_corners, "corners of the fill's edge")
    assert_true(same_keys(fill_edge, corners_at(ring, cx, cy, 3 * scale - 1)),
        "the fill does not end on the outline's corners")
    assert_equal(#fill + #ring, #emitted, "triangles of other colours")
    assert_equal(START_LAYER + Z, emitted[1].layer, "the zones are not on the hazard layer")
    assert_equal(#emitted, harness.values.draw_hazard_triangles, "the profiler's triangle count")
end)

test("a vortex's grab zone runs on to its pull outline in a lighter band, with nothing between them", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local range = 20
    local scale = PROJECTION_RADIUS / range
    local color = COLORS.radar_hazard_dust_vortex

    harness.zones = { fake_zone(VORTEX, { x = 3, y = -2, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14 }) }

    local emitted = harness.draw(1, player, range)
    local cx, cy = harness.project(3, -2, player, range)
    local fill = triangles_of(emitted, look(color, true, false))
    local band = triangles_of(emitted, band_look(color, false))
    local ring = triangles_of(emitted, look(color, false, false))
    local band_near, band_far = distance_range(band, cx, cy)

    -- The band, in half of the fill's opacity, reaches from the grab zone's edge, 15 pixels out, to
    -- the pull outline's inner edge, 39 pixels out, on the outline's 48 corners. The slow zone
    -- beyond keeps its faint outline alone.
    assert_equal(96, #band, "triangles of the band")
    assert_near(3 * scale, band_near, 1e-6, "the band's inner edge")
    assert_near(8 * scale - 1, band_far, 1e-6, "the band's outer edge")
    assert_near(polygon_area(8 * scale - 1, 48) - polygon_area(3 * scale, 48), area_of(band), 1e-6,
        "the band's area")

    -- Where two of them meet they share their corners, so no floor shows between them and nothing
    -- is drawn twice.
    local fill_edge, fill_corners = corners_at(fill, cx, cy, 3 * scale)
    local band_inner = corners_at(band, cx, cy, 3 * scale)
    local band_outer, band_corners = corners_at(band, cx, cy, 8 * scale - 1)
    local ring_inner = corners_at(ring, cx, cy, 8 * scale - 1)

    assert_equal(48, fill_corners, "corners of the grab zone's edge")
    assert_true(same_keys(fill_edge, band_inner), "the band does not start on the grab zone's corners")
    assert_equal(48, band_corners, "corners of the band's outer edge")
    assert_true(same_keys(band_outer, ring_inner), "the band does not end on the pull outline's corners")

    -- While the vortex starts up or dies down, the band is faint with the rest.
    harness.zones[1].faint_until_t = math.huge
    assert_equal(96, #triangles_of(harness.draw(2, player, range), band_look(color, true)), "the faint band")

    -- The band reaches into the radar where the grab zone does not.
    harness.zones[1].faint_until_t = -math.huge
    harness.zones[1].x = 25
    harness.zones[1].y = 0
    emitted = harness.draw(3, player, range)
    assert_equal(0, #triangles_of(emitted, look(color, true, false)), "a grab zone outside the radar")
    assert_true(#triangles_of(emitted, band_look(color, false)) > 0, "the part of the band inside the radar")

    -- An outline no wider than the fill leaves no band, and only a vortex has one.
    harness.zones = { fake_zone(VORTEX, { x = 3, y = -2, fill_radius = 3, ring_radius = 3.1 }) }
    assert_equal(0, #triangles_of(harness.draw(4, player, range), band_look(color, false)), "a band under the outline")
    harness.zones = { fake_zone(MINE, { x = 3, y = -2, fill_radius = 2, ring_radius = 3 }) }
    assert_equal(0, #triangles_of(harness.draw(5, player, range), band_look(COLORS.radar_hazard_twin_mine, false)),
        "a mine's band")
end)

test("a dance is filled everywhere but its safe ring, its middle in full and the rest faint until it burns", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local range = 25
    local scale = PROJECTION_RADIUS / range
    local color = COLORS.radar_hazard_spillway_rings
    local inner, outer_edge, core, outer = 8 * scale - 1, 13.5 * scale + 1, 3 * scale, 24.5 * scale

    harness.zones = { fake_zone(DANCE, { fill_radius = 8, ring_radius = 13.5, core_radius = 3, outer_radius = 24.5,
        flash_end_t = 100, duration = 4.8 }) }

    -- Before the burn the middle is filled in full, and the rest around the safe ring faint, on the
    -- 48 corners of the outermost ring; the safe ring between its two outlines stays empty.
    local emitted = harness.draw(1, player, range)
    local full = triangles_of(emitted, look(color, true, false))
    local faint = triangles_of(emitted, look(color, true, true))
    local outlines = #triangles_of(emitted, look(color, false, false))
        + #triangles_of(emitted, on_rgb(color, FLASH_RGB))

    assert_near(polygon_area(core, 48), area_of(full), 1e-6, "the middle in full")
    assert_near(polygon_area(inner, 48) - polygon_area(core, 48) + polygon_area(outer, 48)
        - polygon_area(outer_edge, 48), area_of(faint), 1e-6, "the rest faint")
    assert_equal(192, outlines, "both edges of the safe ring outlined")
    assert_equal(0, #harness.textures, "an icon on the dance")

    local inner_fill = corners_at(faint, 0, 0, inner)
    local outer_fill = corners_at(faint, 0, 0, outer_edge)
    local ring_triangles = triangles_of(emitted, look(color, false, false))

    for _, triangle in ipairs(triangles_of(emitted, on_rgb(color, FLASH_RGB))) do
        ring_triangles[#ring_triangles + 1] = triangle
    end

    assert_true(same_keys(inner_fill, corners_at(ring_triangles, 0, 0, inner)),
        "the fill does not end on the inner outline's corners")
    assert_true(same_keys(outer_fill, corners_at(ring_triangles, 0, 0, outer_edge)),
        "the fill does not start again on the outer outline's corners")

    -- Both outlines flash together over the wave's warning, faster as the burn nears.
    local flashes, steady = 0, 0

    for step = 0, 47 do
        harness.zones[1].flash_end_t = 1 + 4.8
        emitted = harness.draw(1 + step * 0.1, player, range)

        local flash_count = #triangles_of(emitted, on_rgb(color, FLASH_RGB))
        local steady_count = #triangles_of(emitted, look(color, false, false))

        assert_true(flash_count == 0 and steady_count == 192 or flash_count == 192 and steady_count == 0,
            "the two outlines flash apart")
        flashes = flashes + (flash_count > 0 and 1 or 0)
        steady = steady + (steady_count > 0 and 1 or 0)
    end

    assert_true(flashes > 0 and steady > 0, "the outlines do not flash")

    -- While the rings burn, everything but the safe ring is filled in full.
    harness.zones[1].burning = true
    harness.zones[1].flash_end_t = false
    emitted = harness.draw(10, player, range)
    assert_near(polygon_area(inner, 48) + polygon_area(outer, 48) - polygon_area(outer_edge, 48),
        area_of(triangles_of(emitted, look(color, true, false))), 1e-6, "the burning rings in full")
    assert_equal(0, #triangles_of(emitted, look(color, true, true)), "faint fills while the rings burn")
    assert_equal(192, #triangles_of(emitted, look(color, false, false)), "steady outlines while the rings burn")

    -- The colour follows its setting.
    harness.colors.radar_hazard_spillway_rings = { 200, 10, 20, 30 }
    emitted = harness.draw(11, player, range)
    assert_true(#triangles_of(emitted, look({ 200, 10, 20, 30 }, true, false)) > 0, "the ring colour setting")
end)

test("a dance is drawn where its rings meet the player's height, and not where none does", function()
    local harness = new_renderer()
    local range = 25
    local scale = PROJECTION_RADIUS / range
    local color = COLORS.radar_hazard_spillway_rings

    harness.zones = { fake_zone(DANCE, { fill_radius = 8, ring_radius = 13.5, core_radius = 3, outer_radius = 24.5,
        burning = true }) }

    -- 4 m below the middle, every ring lies closer to it, and the middle no longer reaches the player.
    local function cut(radius, dz)
        return math.sqrt(radius * radius - dz * dz) * scale
    end

    local emitted = harness.draw(1, { x = 0, y = 0, z = -4 }, range)
    local fill = triangles_of(emitted, look(color, true, false))
    local ring = triangles_of(emitted, look(color, false, false))
    local inner, outer_edge, outer = cut(8, 4) - 1, cut(13.5, 4) + 1, cut(24.5, 4)

    assert_near(polygon_area(inner, 48) + polygon_area(outer, 48) - polygon_area(outer_edge, 48), area_of(fill), 1e-6,
        "the burning rings where they meet the player's height")
    assert_equal(48, select(2, corners_at(ring, 0, 0, inner)), "the inner outline where the ring meets that height")
    assert_equal(48, select(2, corners_at(ring, 0, 0, outer_edge)),
        "the outer outline where the ring meets that height")

    -- 10 m above it, the safe ring's inner edge no longer reaches the player, so everything within
    -- its outer edge is safe.
    emitted = harness.draw(2, { x = 0, y = 0, z = 10 }, range)
    fill = triangles_of(emitted, look(color, true, false))

    local near = distance_range(fill, 0, 0)

    assert_near(cut(13.5, 10) + 1, near, 1e-6, "the burn from the safe ring's outer edge out")
    assert_equal(96, #triangles_of(emitted, look(color, false, false)), "the one outline left")

    -- 15 m below it, the safe ring does not reach the player at all, so everything out to the
    -- outermost ring burns, without an outline.
    emitted = harness.draw(2.5, { x = 0, y = 0, z = -15 }, range)

    local burn_near, burn_far = distance_range(triangles_of(emitted, look(color, true, false)), 0, 0)

    assert_near(0, burn_near, 1e-6, "the burn from the middle")
    assert_near(cut(24.5, 15), burn_far, 1e-6, "out to the outermost ring")
    assert_equal(0, #triangles_of(emitted, look(color, false, false)), "outlines of a safe ring out of reach")

    -- Before the burn the middle burns all along; 2 m below it, the middle's own reach is cut too,
    -- and 4 m below it, the middle no longer reaches the player and is faint like the rest.
    harness.zones[1].burning = false
    emitted = harness.draw(2.75, { x = 0, y = 0, z = -2 }, range)
    assert_near(polygon_area(cut(3, 2), 48), area_of(triangles_of(emitted, look(color, true, false))), 1e-6,
        "the middle where it meets the player's height")
    emitted = harness.draw(2.8, { x = 0, y = 0, z = -4 }, range)
    assert_equal(0, #triangles_of(emitted, look(color, true, false)), "a middle out of the player's reach in full")
    harness.zones[1].burning = true

    -- Out of its reach in height no ring is safe and nothing is drawn.
    harness.overview = true
    assert_equal(0, #harness.draw(3, { x = 0, y = 0, z = -26 }, range), "a dance out of its reach")
end)

test("a dance's middle and its outermost ring end where its safe ring begins", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local range = 25
    local scale = PROJECTION_RADIUS / range
    local color = COLORS.radar_hazard_spillway_rings

    -- With the first ring safe, the middle ends at the ring's inner outline, all of it in full.
    harness.zones = { fake_zone(DANCE, { fill_radius = 3, ring_radius = 8, core_radius = 3, outer_radius = 24.5 }) }

    local emitted = harness.draw(1, player, range)
    local _, full_far = distance_range(triangles_of(emitted, look(color, true, false)), 0, 0)
    local faint_near = distance_range(triangles_of(emitted, look(color, true, true)), 0, 0)

    assert_near(3 * scale - 1, full_far, 1e-6, "the middle up to the first ring's inner outline")
    assert_near(8 * scale + 1, faint_near, 1e-6, "the faint rest from the first ring's outer outline")

    -- With the outermost ring safe, nothing is filled beyond it.
    harness.zones = { fake_zone(DANCE, { fill_radius = 19, ring_radius = 24.5, core_radius = 3, outer_radius = 24.5 }) }
    emitted = harness.draw(2, player, range)

    local _, faint_far = distance_range(triangles_of(emitted, look(color, true, true)), 0, 0)

    assert_near(19 * scale - 1, faint_far, 1e-6, "the faint rest up to the last ring's inner outline")

    -- Zoomed out, the fill and both outlines take the outermost ring's circle, whose segments stay short.
    range = 100
    scale = PROJECTION_RADIUS / range
    harness.zones = { fake_zone(DANCE, { fill_radius = 3, ring_radius = 8, core_radius = 3, outer_radius = 24.5 }) }
    emitted = harness.draw(3, player, range)

    local faint = triangles_of(emitted, look(color, true, true))
    local ring = triangles_of(emitted, look(color, false, false))

    assert_near(polygon_area(24.5 * scale, 24) - polygon_area(8 * scale + 1, 24), area_of(faint), 1e-6,
        "the faint rest on the outermost ring's 24 corners")
    assert_true(same_keys(corners_at(faint, 0, 0, 8 * scale + 1), corners_at(ring, 0, 0, 8 * scale + 1)),
        "the fill does not start on the outer outline's corners")
end)

test("a zone across the radar edge is cut there, never hidden", function()
    for _, style in ipairs({ "circle", "square", "auspex" }) do
        local harness = new_renderer()
        local player = { x = 0, y = 0, z = 0 }

        -- A vortex whose centre lies just inside the edge, so a marker's radius icon would hide.
        harness.zones = { fake_zone(VORTEX, { x = 9, y = 0, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14 }) }

        local emitted = harness.draw(1, player, 10, style)
        local fill = triangles_of(emitted, look(COLORS.radar_hazard_dust_vortex, true, false))

        assert_true(#fill > 0, style .. ": nothing of the filled zone drawn")

        for _, triangle in ipairs(emitted) do
            for v = 0, 2 do
                local x = triangle[v * 2 + 1] / UI_SCALE - CENTER_X
                local y = triangle[v * 2 + 2] / UI_SCALE - CENTER_Y

                if style == "circle" then
                    assert_true(x * x + y * y <= PROJECTION_RADIUS * PROJECTION_RADIUS + 1e-6,
                        style .. ": a corner outside the radar")
                else
                    assert_true(math.abs(x) <= PROJECTION_RADIUS + 1e-6 and math.abs(y) <= PROJECTION_RADIUS + 1e-6,
                        style .. ": a corner outside the radar")
                end
            end
        end

        -- The part of the grab zone inside the radar is drawn whole; its centre lies 10 pixels inside
        -- the edge, so about seven tenths of the disc.
        local inside_area = area_of(fill)
        local disc = polygon_area(30, 24)

        assert_true(inside_area > disc * 0.6 and inside_area < disc * 0.8,
            style .. ": the part of the zone inside the radar has the area " .. inside_area)
    end
end)

test("an outline wholly outside the radar, or wholly around it, hands nothing to the clipper", function()
    local harness = new_renderer({ settings = { debug_mode = true } })
    local player = { x = 0, y = 0, z = 0 }

    -- A blast outline 14 m around a barrel at the player's feet lies around the whole radar at 10 m.
    harness.zones = { fake_zone(EXPLOSIVE_BARREL, { x = 0.5, y = 0, ring_radius = 14 }) }
    assert_equal(0, #harness.draw(1, player, 10, "circle"), "an outline around the whole circle")
    assert_equal(0, #harness.draw(1, player, 9, "square"), "an outline around the whole square")
    assert_equal(0, harness.clip_calls, "triangles of an outline around the whole radar clipped")
    assert_true(#harness.draw(1, player, 10, "square") > 0, "an outline crossing the square's corners")

    -- A mine beyond the radar's reach is neither projected nor counted; one in a square radar's
    -- corner is drawn, since the reach of a square is its diagonal.
    harness.clip_calls = 0
    harness.zones = { fake_zone(MINE, { x = 30, y = 0, fill_radius = 2, ring_radius = 3 }) }
    assert_equal(0, #harness.draw(7, player, 25, "circle"), "a zone beyond the radar")
    assert_equal(0, harness.clip_calls, "triangles of a zone beyond the radar clipped")
    assert_true(harness.lines[#harness.lines]:find(" zones=0", 1, true) ~= nil, "a zone beyond the radar counted")

    harness.zones = { fake_zone(MINE, { x = 9, y = 9, fill_radius = 0.5, ring_radius = 0.5 }) }
    assert_equal(0, #harness.draw(8, player, 10, "circle"), "a zone beyond a circle's edge")
    assert_true(#harness.draw(8, player, 10, "square") > 0, "a zone in a square's corner")

    -- A disc within a square's reach but beside its side is not handed to the clipper either.
    harness.clip_calls = 0
    harness.zones = { fake_zone(MINE, { x = 0, y = 12, fill_radius = 0.5 }) }
    assert_equal(0, #harness.draw(9, player, 10, "square"), "a disc beside the square")
    assert_equal(0, harness.clip_calls, "triangles of a disc beside the square clipped")
end)

test("an outline that cannot reach the radar is not clipped, beside one of the same zone that does", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    -- At 10 m a vortex 19.8 m away reaches the radar with its 14 m slow outline only; its 8 m pull
    -- outline passes inside the square around the radar but outside its circle.
    harness.zones = { fake_zone(VORTEX, { x = 14, y = 14, faint_ring_radius = 14 }) }
    harness.draw(1, player, 10)

    local slow_only = harness.clip_calls

    harness.clip_calls = 0
    harness.zones = { fake_zone(VORTEX, { x = 14, y = 14, ring_radius = 8, faint_ring_radius = 14 }) }
    assert_true(#harness.draw(2, player, 10) > 0, "the slow outline")
    assert_true(slow_only > 0, "triangles of the slow outline clipped")
    assert_equal(slow_only, harness.clip_calls, "triangles of an outline that cannot reach the radar clipped")
end)

test("a barrel's outline is drawn only while the barrel lies within the radar range, at any range in the overview", function()
    for _, style in ipairs({ "circle", "square", "auspex" }) do
        local harness = new_renderer({ settings = { debug_mode = true } })
        local player = { x = 0, y = 0, z = 0 }

        -- At 10 m a barrel 10.6 m away, inside a square's corner, reaches well into the radar with
        -- its 6 m outline, but its marker is left out there, so its outline is not drawn. A mine as
        -- far away still reaches in.
        harness.zones = { fake_zone(EXPLOSIVE_BARREL, { x = 7.5, y = 7.5, ring_radius = 6 }) }
        assert_equal(0, #harness.draw(1, player, 10, style), style .. ": the outline of a barrel beyond the range")
        assert_true(harness.lines[#harness.lines]:find(" zones=0", 1, true) ~= nil, style .. ": a barrel beyond the range counted")

        -- On the range itself the marker stands at the barrel's place, as does the outline.
        harness.zones[1].x, harness.zones[1].y = 10, 0
        assert_true(#harness.draw(2, player, 10, style) > 0, style .. ": the outline of a barrel on the range")
        harness.zones[1].x, harness.zones[1].y = 7, 7
        assert_true(#harness.draw(3, player, 10, style) > 0, style .. ": the outline of a barrel within the range")

        -- The centered overview keeps every barrel's marker at any range, so its outline too.
        harness.overview = true
        harness.zones[1].x, harness.zones[1].y = 7.5, 7.5
        assert_true(#harness.draw(4, player, 10, style) > 0, style .. ": the outline of a barrel beyond the range in the overview")
        harness.overview = false

        harness.zones = { fake_zone(MINE, { x = 7.5, y = 7.5, fill_radius = 3, ring_radius = 3 }) }
        assert_true(#harness.draw(5, player, 10, style) > 0, style .. ": a mine beyond the range reaching in")
    end
end)

test("a disc or an outline smaller than a pixel is left out", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    -- At 1000 m a pixel is 10 m; a barrel's 6 m outline and a strike's 5 m disc are smaller.
    harness.zones = {
        fake_zone(EXPLOSIVE_BARREL, { x = 100, y = 100, ring_radius = 6 }),
        fake_zone(STRIKE, { x = -100, y = 100, fill_radius = 5 }),
    }
    assert_equal(0, #harness.draw(1, player, 1000), "zones smaller than a pixel")
    harness.zones[1].ring_radius = 12
    assert_true(#harness.draw(2, player, 1000) > 0, "an outline of a little more than a pixel")
end)

test("a blast or a vortex is drawn in full while it can reach the player's feet, past the floor ranges too", function()
    local player = { x = 0, y = 0, z = 10 }
    local kinds = {
        -- A strike reaches 5 m out, so 6 m above and below the feet. Its fill has grown a quarter of
        -- the way and more in every frame drawn.
        { "a strike", fake_zone(STRIKE, { x = 1, y = 1, fill_radius = 5, grow = true, duration = 4, end_t = 4 }),
            COLORS.radar_hazard_voltaic_storm, true, 6, 6 },
        -- A mine reaches 3 m out from half a metre above where it lies.
        { "a mine", fake_zone(MINE, { x = 1, y = 1, fill_radius = 2, ring_radius = 3 }),
            COLORS.radar_hazard_twin_mine, true, 3.5, 4.5 },
        -- An explosive barrel's outline reaches 6 m out, a fire barrel's 5 m.
        { "an explosive barrel", fake_zone(EXPLOSIVE_BARREL, { x = 1, y = 1, ring_radius = 6 }),
            MARKER_COLORS.hazard_explosive_barrel, false, 7, 7 },
        { "a fire barrel", fake_zone(FIRE_BARREL, { x = 1, y = 1, ring_radius = 5 }),
            MARKER_COLORS.hazard_fire_barrel, false, 6, 6 },
        -- A vortex pulls in feet from half its 13 m height below it to its height above it, so it
        -- reaches the player while it lies up to 6.5 m above their feet and up to 13 m below them.
        -- The game leaves out feet exactly 13 m above it; Radar draws that edge in full, as it does
        -- a blast's.
        { "a vortex", fake_zone(VORTEX, { x = 1, y = 1, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14 }),
            COLORS.radar_hazard_dust_vortex, true, 6.5, 13 },
    }

    for _, entry in ipairs(kinds) do
        local name, zone, color, filled, above, below = entry[1], entry[2], entry[3], entry[4], entry[5], entry[6]
        -- Floor ranges wider than every reach, so the faint look shows past it.
        local harness = new_renderer({ settings = { navmesh_range_above = 15, navmesh_range_below = 15 } })

        -- Its fill, or a barrel's outline, in the full look or the faint one.
        local function drawn_look(t)
            local emitted = harness.draw(t, player, 25)

            if #triangles_of(emitted, look(color, filled, false)) > 0 then
                return "full"
            elseif #triangles_of(emitted, look(color, filled, true)) > 0 then
                return "faint"
            end

            return #emitted > 0 and "other" or "none"
        end

        harness.zones = { zone }

        for _, step in ipairs({
            { above, "full", "at the reach above the feet" },
            { above + 0.1, "faint", "past the reach above the feet" },
            { -below, "full", "at the reach below the feet" },
            { -below - 0.1, "faint", "past the reach below the feet" },
            { 2.6, "full", "on the floor above, within the reach" },
            { -2.6, "full", "on the floor below, within the reach" },
        }) do
            zone.z = player.z + step[1]
            assert_equal(step[2], drawn_look(1), name .. " " .. step[3])
        end

        -- Floor ranges shorter than the reach leave the zone in full where it reaches, and out
        -- beyond both.
        harness.settings.navmesh_range_above = 2
        harness.settings.navmesh_range_below = 2
        zone.z = player.z + above
        assert_equal("full", drawn_look(2), name .. " within the reach above, beyond the floor range")
        zone.z = player.z - below
        assert_equal("full", drawn_look(2), name .. " within the reach below, beyond the floor range")
        zone.z = player.z + above + 0.1
        assert_equal("none", drawn_look(2), name .. " beyond the reach and the floor range above")
        zone.z = player.z - below - 0.1
        assert_equal("none", drawn_look(2), name .. " beyond the reach and the floor range below")

        -- The centered overview draws it faint farther up or down, within its 30 m, and not beyond.
        harness.overview = true
        zone.z = player.z + 20
        assert_equal("faint", drawn_look(3), name .. " far above in the overview")
        zone.z = player.z + above
        assert_equal("full", drawn_look(3), name .. " within the reach in the overview")
        zone.z = player.z + 30.1
        assert_equal("none", drawn_look(3), name .. " beyond the overview's 30 m above")
        zone.z = player.z - 30.1
        assert_equal("none", drawn_look(3), name .. " beyond the overview's 30 m below")
    end

    -- A blast smaller than the current floor band is faint where it cannot reach, inside the band too.
    local small = new_renderer()

    small.zones = { fake_zone(MINE, { x = 1, y = 1, z = 12, fill_radius = 1, ring_radius = 1 }) }
    assert_true(#triangles_of(small.draw(1, player, 25), look(COLORS.radar_hazard_twin_mine, true, true)) > 0,
        "a small blast out of its reach within the current floor band")
end)

test("a zone draws nothing while hidden, before its start or after its end", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local zone = fake_zone(STRIKE, { x = 1, y = 1, fill_radius = 5, grow = true, duration = 2.5, show_t = 12,
        end_t = 14.5 })

    harness.zones = { zone }
    assert_equal(0, #harness.draw(11.9, player, 25), "a strike before its warning")
    assert_true(#harness.draw(12, player, 25) > 0, "a strike at its warning")
    assert_equal(0, #harness.draw(14.5, player, 25), "a strike once its bolt landed")

    zone.visible = false
    assert_equal(0, #harness.draw(13, player, 25), "a hidden strike")
end)

test("a mine is faint until it is armed, and its outline and icon flash while its fuse runs", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local color = COLORS.radar_hazard_twin_mine
    local zone = fake_zone(MINE, { x = 2, y = -3, fill_radius = 2, ring_radius = 3, faint_until_t = 5, duration = 1.5 })

    harness.zones = { zone }

    -- Arming; the fill, the outline and the icon in the faint look, the icon in the zone's colour.
    local emitted = harness.draw(4, player, 25)

    assert_true(#triangles_of(emitted, look(color, true, true)) > 0, "the faint fill while arming")
    assert_true(#triangles_of(emitted, look(color, false, true)) > 0, "the faint outline while arming")
    assert_equal(1, #harness.textures, "icons of one mine")
    assert_equal("content/ui/materials/icons/circumstances/placeholder", harness.textures[1].material, "the mine's icon")
    assert_true(same_color(harness.textures[1].color, { 88, 255, 45, 35 }), "the faint icon")

    -- Armed; everything in full.
    emitted = harness.draw(5, player, 25)
    assert_true(#triangles_of(emitted, look(color, true, false)) > 0, "the fill once armed")
    assert_true(#triangles_of(emitted, look(color, false, false)) > 0, "the outline once armed")
    assert_true(same_color(harness.textures[1].color, color), "the icon once armed")

    -- Set off at 10; the outline and the icon take the flash's yellow at the start of each flash and
    -- their own colours between, faster towards the blast, as the Pox Gas indicator blinks. The
    -- fill stays as it is.
    harness.colors.radar_hazard_twin_mine = { 200, 200, 45, 35 }
    color = harness.colors.radar_hazard_twin_mine
    zone.flash_end_t = 11.5

    local flash = on_rgb(color, FLASH_RGB)
    local icon = color

    for _, step in ipairs({ { 10.1, true }, { 10.4, false }, { 10.8, true } }) do
        local t, flashing = step[1], step[2]
        local name = (flashing and "a flash" or "between two flashes") .. " at " .. t

        emitted = harness.draw(t, player, 25)
        assert_true(same_color(harness.textures[1].color, flashing and flash or icon), name .. ": the icon")
        assert_equal(flashing, #triangles_of(emitted, flash) > 0, name .. ": the outline in the flash")
        assert_equal(not flashing, #triangles_of(emitted, look(color, false, false)) > 0,
            name .. ": the outline in its colour")
        assert_true(#triangles_of(emitted, look(color, true, false)) > 0, name .. ": the fill")
    end

    -- On another floor the flash is faint with the rest.
    zone.z = 5
    emitted = harness.draw(10.1, player, 25)
    assert_true(#triangles_of(emitted, on_rgb(color, FLASH_RGB, true)) > 0, "the faint outline in the flash")
    assert_true(same_color(harness.textures[1].color, on_rgb(color, FLASH_RGB, true)), "the faint icon in the flash")
end)

test("a strike's fill grows from its centre over a faint disc of its full size", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local color = COLORS.radar_hazard_voltaic_storm
    local range = 25
    local scale = PROJECTION_RADIUS / range

    harness.zones = { fake_zone(STRIKE, { x = 3, y = 3, fill_radius = 5, grow = true, duration = 2.5, show_t = 10,
        end_t = 12.5 }) }

    local cx, cy = harness.project(3, 3, player, range)
    local emitted = harness.draw(11.25, player, range)
    local background = triangles_of(emitted, look(color, true, true))
    local grown = triangles_of(emitted, look(color, true, false))
    local _, background_reach = distance_range(background, cx, cy)
    local _, grown_reach = distance_range(grown, cx, cy)

    assert_near(5 * scale, background_reach, 1e-6, "the faint disc's radius")
    assert_near(2.5 * scale, grown_reach, 1e-6, "the grown disc's radius halfway through the wind-up")
    assert_equal(#background + #grown, #emitted, "triangles of other colours")

    -- At its warning only the faint disc is drawn, and its warning icon stays steady.
    emitted = harness.draw(10, player, range)
    assert_equal(0, #triangles_of(emitted, look(color, true, false)), "a grown disc at the warning")
    assert_equal("content/ui/materials/icons/circumstances/placeholder", harness.textures[1].material,
        "the strike's icon")
    assert_true(same_color(harness.textures[1].color, color), "the strike's icon")

    -- Out of its blast's reach, more than 6 m above the feet, both discs are faint.
    harness.zones[1].z = 6.5
    emitted = harness.draw(11.25, player, range)
    assert_equal(0, #triangles_of(emitted, look(color, true, false)), "a full disc out of the blast's reach")
    assert_true(#triangles_of(emitted, look(color, true, true)) > 0, "the faint discs out of the blast's reach")
end)

test("a vortex fills its grab zone, shades and outlines its pull zone and outlines its slow zone faint", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local color = COLORS.radar_hazard_dust_vortex
    local zone = fake_zone(VORTEX, { x = 1, y = 2, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14 })

    harness.zones = { zone }

    local emitted = harness.draw(1, player, 40)

    assert_true(#triangles_of(emitted, look(color, true, false)) > 0, "the grab zone")
    assert_true(#triangles_of(emitted, band_look(color, false)) > 0, "the pull zone's band")
    assert_true(#triangles_of(emitted, look(color, false, false)) > 0, "the pull outline")
    assert_true(#triangles_of(emitted, look(color, false, true)) > 0, "the faint slow outline")
    assert_equal("content/ui/materials/icons/circumstances/placeholder", harness.textures[1].material,
        "the vortex's icon")

    -- While it starts up or dies down, all of it is faint.
    zone.faint_until_t = math.huge
    emitted = harness.draw(2, player, 40)
    assert_equal(0, #triangles_of(emitted, look(color, true, false)), "a full grab zone while not active")
    assert_equal(0, #triangles_of(emitted, look(color, false, false)), "a full outline while not active")
    assert_true(#triangles_of(emitted, look(color, true, true)) > 0, "the faint grab zone while not active")
    assert_true(#triangles_of(emitted, band_look(color, true)) > 0, "the faint band while not active")
end)

test("a barrel's outline takes its marker's colour and carries no icon", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    harness.zones = {
        fake_zone(EXPLOSIVE_BARREL, { x = 2, y = 2, ring_radius = 6 }),
        fake_zone(FIRE_BARREL, { x = -2, y = -2, ring_radius = 5 }),
    }

    local emitted = harness.draw(1, player, 25)

    assert_true(#triangles_of(emitted, MARKER_COLORS.hazard_explosive_barrel) > 0, "the explosive barrel's outline")
    assert_true(#triangles_of(emitted, MARKER_COLORS.hazard_fire_barrel) > 0, "the fire barrel's outline")
    assert_equal(0, #harness.textures, "icons of barrels")

    -- A changed marker colour is taken in the next frame.
    harness.marker_colors.hazard_fire_barrel = { 255, 1, 2, 3 }
    emitted = harness.draw(2, player, 25)
    assert_true(#triangles_of(emitted, { 255, 1, 2, 3 }) > 0, "the fire barrel's new colour")
end)

test("zone icons sit on the zone's centre above the hazard layer in its colour, scaled like markers", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local mine = COLORS.radar_hazard_twin_mine

    -- At 2 m a pixel is 2 cm, so the zone, 200 pixels wide, leaves its icon the size it is given.
    harness.zones = { fake_zone(MINE, { x = 0.5, y = 0.5, fill_radius = 2 }) }

    local emitted = harness.draw(1, player, 2)
    local icon = harness.textures[1]
    local cx, cy = harness.project(0.5, 0.5, player, 2)

    assert_equal(1, #harness.textures, "icons of one zone")
    assert_equal(32, icon.width, "the icon's size at an icon scale of 1")
    assert_equal(32, icon.height, "the icon's height at an icon scale of 1")
    assert_equal(math.floor(CENTER_X + cx - 16 + 0.5), icon.x, "the icon's left edge")
    assert_equal(math.floor(CENTER_Y + cy - 16 + 0.5), icon.y, "the icon's top edge")
    assert_equal(ICON_LAYER, icon.layer, "the icon's layer above the hazard layer")
    assert_equal(0, harness.render_settings.material_flags, "the material flags the game's texture draw reads")

    -- The icon takes the zone's colour; no triangle is drawn behind it.
    assert_true(same_color(icon.color, mine), "the icon's colour")
    assert_equal(#triangles_of(emitted, look(mine, true, false)), #emitted, "triangles besides the zone's fill")
    harness.colors.radar_hazard_twin_mine = { 120, 1, 2, 3 }
    harness.draw(1, player, 25)
    assert_true(same_color(harness.textures[1].color, { 120, 1, 2, 3 }), "the icon in a new zone colour")
    harness.colors.radar_hazard_twin_mine = { 0, 255, 45, 35 }
    harness.draw(1, player, 25)
    assert_equal(0, #harness.textures, "an icon without opacity")
    assert_equal(0, #harness.outlines, "the outline of an icon without opacity")
    harness.colors.radar_hazard_twin_mine = mine

    harness.draw(1, player, 2, "circle", 1.5)
    assert_equal(48, harness.textures[1].width, "the icon's size at an icon scale of 1.5")
    harness.draw(1, player, 2, "circle", 10)
    assert_equal(96, harness.textures[1].width, "the largest icon")
    harness.draw(1, player, 2, "circle", 0.1)
    assert_equal(12, harness.textures[1].width, "the smallest icon")

    -- A zone whose centre lies outside the radar draws its part inside and no icon.
    harness.zones = { fake_zone(MINE, { x = 26, y = 0, fill_radius = 2, ring_radius = 3 }) }
    assert_true(#harness.draw(1, player, 25) > 0, "the part inside the radar")
    assert_equal(0, #harness.textures, "an icon outside the radar")
    assert_equal(0, #harness.outlines, "an icon's outline outside the radar")
end)

test("a zone icon sits on a dark outline of eight copies of itself one pixel off, one layer below", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local mine = COLORS.radar_hazard_twin_mine

    harness.zones = { fake_zone(MINE, { x = 5, y = 5, fill_radius = 2, ring_radius = 3, duration = 1.5 }) }
    harness.draw(1, player, 25)

    local icon = harness.textures[1]
    local directions = {}
    local count = 0

    -- Black at the icon's share of 120, the opacity of the outline at full opacity.
    local function outline_alpha(icon_alpha)
        return math.floor(OUTLINE_ALPHA * icon_alpha / 255 + 0.5)
    end

    assert_equal(8, #harness.outlines, "copies of the outline")

    for _, copy in ipairs(harness.outlines) do
        local dx, dy = copy.x - icon.x, copy.y - icon.y
        local key = dx .. "," .. dy

        assert_equal(icon.material, copy.material, "an outline copy's art")
        assert_equal(icon.width, copy.width, "an outline copy's width")
        assert_equal(icon.height, copy.height, "an outline copy's height")
        assert_equal(OUTLINE_LAYER, copy.layer, "an outline copy's layer")
        assert_true(same_color(copy.color, { outline_alpha(mine[1]), 0, 0, 0 }), "an outline copy's colour")
        assert_true(math.abs(dx) <= 1 and math.abs(dy) <= 1 and (dx ~= 0 or dy ~= 0), "an outline copy at " .. key)

        if not directions[key] then
            directions[key] = true
            count = count + 1
        end
    end

    assert_equal(8, count, "directions of the outline")

    -- The outline fades with the icon, and stays dark while the icon flashes.
    harness.zones[1].faint_until_t = math.huge
    harness.draw(1, player, 25)
    assert_true(same_color(harness.outlines[1].color, { outline_alpha(mine[1] * FAINT_OPACITY), 0, 0, 0 }),
        "the faint outline")
    harness.zones[1].faint_until_t = -math.huge
    harness.zones[1].flash_end_t = 11.5
    harness.draw(10.1, player, 25)
    assert_true(same_color(harness.textures[1].color, on_rgb(mine, FLASH_RGB)), "the icon in its flash")
    assert_true(same_color(harness.outlines[1].color, { outline_alpha(mine[1]), 0, 0, 0 }), "the outline in a flash")

    -- An icon scaled with the radar is outlined at its own size, one pixel off still; at 5 m the
    -- mine is wide enough for it.
    harness.zones[1].flash_end_t = false
    harness.zones[1].x, harness.zones[1].y = 1, 1
    harness.draw(1, player, 5, "circle", 1.5)
    assert_equal(48, harness.textures[1].width, "a scaled icon")
    assert_equal(48, harness.outlines[1].width, "an outline copy of a scaled icon")
    assert_true(math.abs(harness.outlines[1].x - harness.textures[1].x) <= 1, "an outline copy's offset when scaled")

    -- A zone kind without an icon has no outline either.
    harness.zones = { fake_zone(EXPLOSIVE_BARREL, { x = 5, y = 5, ring_radius = 3 }) }
    harness.draw(1, player, 25)
    assert_equal(0, #harness.outlines, "the outline of a zone without an icon")
end)

test("a zone icon spans no more than three fifths of its zone's width, and no less than 12 px", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    -- The icon drawn on a zone at a range, with its dark outline at its size, on the zone's centre.
    local function icon_on(zone, range, icon_scale)
        harness.zones = { zone }
        harness.draw(1, player, range, "circle", icon_scale)
        assert_equal(1, #harness.textures, "icons of one zone")

        local icon = harness.textures[1]
        local cx, cy = harness.project(zone.x, zone.y, player, range)

        assert_equal(icon.width, icon.height, "the icon's height")
        assert_equal(icon.width, harness.outlines[1].width, "the outline's size")
        assert_equal(math.floor(CENTER_X + cx - icon.width * 0.5 + 0.5), icon.x, "the icon's left edge")
        assert_equal(math.floor(CENTER_Y + cy - icon.width * 0.5 + 0.5), icon.y, "the icon's top edge")

        return icon.width
    end

    -- A strike's 5 m disc is 40 pixels wide at 25 m, so its icon 24 pixels; 25 pixels at 40 m and
    -- 20 at 50 m, so 15 and 12; at 100 m the icon keeps its smallest size.
    local strike = fake_zone(STRIKE, { x = 1, y = 1, fill_radius = 5, grow = true, duration = 2.5, end_t = 2 })

    assert_equal(24, icon_on(strike, 25), "a strike's icon at 25 m")
    assert_equal(17, icon_on(strike, 36), "a strike's icon at 36 m, 16.7 pixels rounded")
    assert_equal(15, icon_on(strike, 40), "a strike's icon at 40 m")
    assert_equal(12, icon_on(strike, 50), "a strike's icon at 50 m")
    assert_equal(12, icon_on(strike, 100), "a strike's icon at 100 m")

    -- A mine's icon follows its 3 m outline, not its 2 m trigger zone.
    assert_equal(14, icon_on(fake_zone(MINE, { x = 1, y = 1, fill_radius = 2, ring_radius = 3 }), 25),
        "a mine's icon at 25 m")

    -- A vortex's icon follows its 8 m pull outline, not its faint slow outline, and up close it
    -- keeps the size the icon scale gives.
    local vortex = fake_zone(VORTEX, { x = 1, y = 1, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14 })

    assert_equal(19, icon_on(vortex, 50), "a vortex's icon at 50 m")
    assert_equal(32, icon_on(vortex, 10), "a vortex's icon at 10 m")
    assert_equal(64, icon_on(vortex, 10, 2), "a vortex's icon at 10 m and an icon scale of 2")
end)

test("faint fills come first, then full fills, faint outlines and full outlines, each in zone order", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local mine = COLORS.radar_hazard_twin_mine
    local vortex = COLORS.radar_hazard_dust_vortex

    local storm = COLORS.radar_hazard_voltaic_storm

    harness.zones = {
        fake_zone(MINE, { x = 1, y = 0, fill_radius = 2, ring_radius = 3 }),
        fake_zone(STRIKE, { x = 0, y = 2, fill_radius = 4, grow = true, duration = 2.5, end_t = 2 }),
        fake_zone(VORTEX, { x = -1, y = 0, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14,
            faint_until_t = math.huge }),
    }

    local emitted = harness.draw(1, player, 40)
    local order = {}
    local names = {
        { look(vortex, true, true), "faint fill" },
        { look(storm, true, true), "faint fill" },
        { look(mine, true, false), "full fill" },
        { look(storm, true, false), "full fill" },
        { look(vortex, false, true), "faint outline" },
        { look(mine, false, false), "full outline" },
    }

    for _, triangle in ipairs(emitted) do
        for _, entry in ipairs(names) do
            if same_color(triangle.color, entry[1]) and order[#order] ~= entry[2] then
                order[#order + 1] = entry[2]
            end
        end
    end

    assert_equal("faint fill,full fill,faint outline,full outline", table.concat(order, ","), "the draw order")
end)

test("zone colours follow their settings and are made in each frame", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }

    harness.zones = { fake_zone(STRIKE, { fill_radius = 4, grow = true, duration = 2.5, end_t = 3 }) }
    harness.draw(1, player, 25)
    harness.colors.radar_hazard_voltaic_storm = { 100, 10, 20, 30 }

    local emitted = harness.draw(2, player, 25)

    assert_true(#triangles_of(emitted, look({ 100, 10, 20, 30 }, true, false)) > 0, "the new colour's fill")

    -- A colour without opacity is not drawn.
    harness.colors.radar_hazard_voltaic_storm = { 0, 10, 20, 30 }
    assert_equal(0, #harness.draw(2.5, player, 25), "a colour without opacity")
    assert_equal(0, #harness.textures, "an icon without opacity")
end)

test("a zone draw creates nothing of its own", function()
    local harness = new_renderer({ plain = true })
    local player = { x = 0, y = 0, z = 0 }

    harness.zones = {
        fake_zone(MINE, { x = 1, y = 1, fill_radius = 2, ring_radius = 3, flash_end_t = 100, duration = 1.5 }),
        fake_zone(STRIKE, { x = -3, y = 2, fill_radius = 5, grow = true, duration = 2.5, end_t = 1000 }),
        fake_zone(VORTEX, { x = 6, y = -6, fill_radius = 3, ring_radius = 8, faint_ring_radius = 14 }),
        fake_zone(EXPLOSIVE_BARREL, { x = 20, y = 0, ring_radius = 6 }),
        fake_zone(DANCE, { x = 2, y = 3, fill_radius = 8, ring_radius = 13.5, core_radius = 3, outer_radius = 24.5,
            flash_end_t = 100, duration = 4.8 }),
    }

    local t = 1
    local created = created_kilobytes(200, function()
        t = t + 0.016
        harness.draw(t, player, 25)
    end)

    assert_true(harness.plain_triangles > 0 and harness.plain_textures > 0, "nothing was drawn")
    assert_true(created < 0.5, "zone draws created " .. created .. " KB")
end)

test("a triggered barrel's marker visual flashes in yellow over its fuse, in the zone module's time", function()
    local harness = new_renderer()
    local visual = { icon = "barrel", color = { 200, 205, 156, 77 }, size = 14, accent_color = { 1, 2, 3, 4 } }

    -- The fuse ends at 13 in gameplay time; the flash is asked at a gameplay time `t`.
    local function flash(visual_to_flash, fuse_end_t, t)
        harness.zone_t = t

        return harness.renderer.flash_marker_visual(visual_to_flash, fuse_end_t)
    end

    -- At the start of the fuse; a copy whose icon takes the flash's yellow at its own opacity, the rest
    -- unchanged.
    local flashed = flash(visual, 13, 10)

    assert_true(flashed ~= visual, "no flash at the start of the fuse")
    assert_true(same_color(flashed.color, { 200, 255, 205, 0 }), "the flash's colour")
    assert_equal("barrel", flashed.icon, "the flash's icon")
    assert_equal(14, flashed.size, "the flash's size")
    assert_true(flashed.accent_color == visual.accent_color, "the flash's background")
    assert_true(same_color(visual.color, { 200, 205, 156, 77 }), "the visual itself was changed")

    -- Between two flashes the visual itself; the flashes speed up from one a second to three.
    assert_true(flash(visual, 13, 10.6) == visual, "a flash between two flashes")
    assert_true(flash(visual, 13, 10.9) ~= visual, "the second flash")
    assert_true(flash(visual, 13, 11.1) == visual, "a flash after the second one")
    assert_true(flash(visual, 13, 13.9) ~= visual or flash(visual, 13, 14.05) ~= visual,
        "a flash past the end of the fuse")

    -- The flash is one table, reused.
    assert_true(flash(visual, 13, 10) == flash({ color = { 1, 2, 3, 4 } }, 13, 10), "the flash is not reused")
    assert_true(flash({ icon = "x" }, 13, 10).color == nil, "a visual without a colour")
    assert_nil(flash(nil, 13, 10), "a flash of no visual")

    -- Without the zone module's time nothing flashes.
    local timeless = new_renderer({ no_time = true })

    assert_true(timeless.renderer.flash_marker_visual(visual, 13) == visual, "a flash without the module's time")
end)

test("a triggered barrel's outline flashes together with its marker", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local color = MARKER_COLORS.hazard_explosive_barrel
    local visual = { icon = "barrel", color = color }
    local flash = on_rgb(color, FLASH_RGB)
    local flashes = 0

    harness.zones = { fake_zone(EXPLOSIVE_BARREL, { x = 2, y = 2, ring_radius = 6, flash_end_t = 13, duration = 3 }) }

    for _, t in ipairs({ 10, 10.3, 10.6, 10.9, 11.1, 11.5, 12, 12.4, 12.8, 13.1 }) do
        local emitted = harness.draw(t, player, 25)
        local marker_flashes = harness.renderer.flash_marker_visual(visual, 13) ~= visual
        local outline_flashes = #triangles_of(emitted, flash) > 0

        assert_equal(marker_flashes, outline_flashes, "the outline and the marker apart at " .. t)
        assert_equal(not outline_flashes, #triangles_of(emitted, color) > 0, "the outline in its colour at " .. t)
        flashes = flashes + (outline_flashes and 1 or 0)
    end

    assert_true(flashes > 2 and flashes < 10, "flashes seen " .. flashes)

    -- At rest it keeps its colour.
    harness.zones[1].flash_end_t = false
    assert_equal(0, #triangles_of(harness.draw(14, player, 25), flash), "a flash at rest")
end)

test("zones are timed in the zone module's gameplay time, never in the main clock the HUD draws with", function()
    local harness = new_renderer()
    local player = { x = 0, y = 0, z = 0 }
    local color = COLORS.radar_hazard_twin_mine

    -- A mine set off at gameplay time 100 flashes until 101.5 and is drawn until 101.75, while the
    -- main clock the HUD draws with stands 5000 seconds later.
    harness.zones = { fake_zone(MINE, { x = 2, y = 2, fill_radius = 2, ring_radius = 3, faint_until_t = 98,
        flash_end_t = 101.5, end_t = 101.75, duration = 1.5 }) }

    local emitted = harness.draw(100.05, player, 25)

    assert_true(#triangles_of(emitted, look(color, true, false)) > 0, "a mine during its fuse")
    assert_true(same_color(harness.textures[1].color, { 220, 255, 205, 0 }), "the flash at the start of the fuse")
    assert_equal(0, #harness.draw(101.8, player, 25), "a mine past its fuse")

    -- Arming is judged in the same time: faint before 98, full after.
    harness.zones[1].flash_end_t = false
    harness.zones[1].end_t = math.huge
    assert_true(#triangles_of(harness.draw(97, player, 25), look(color, true, true)) > 0, "a mine while arming")
    assert_true(#triangles_of(harness.draw(99, player, 25), look(color, true, false)) > 0, "a mine once armed")

    -- A strike's warning and wind-up too.
    harness.zones = { fake_zone(STRIKE, { fill_radius = 5, grow = true, duration = 2.5, show_t = 200, end_t = 202.5 }) }
    assert_equal(0, #harness.draw(199, player, 25), "a strike before its warning")
    assert_true(#harness.draw(201, player, 25) > 0, "a strike during its wind-up")

    -- Without the zone module's time no zone is drawn, and the layer draws on without failing.
    local timeless = new_renderer({ no_time = true, settings = { debug_mode = true } })

    timeless.zones = { fake_zone(VORTEX, { fill_radius = 3, ring_radius = 8 }) }
    assert_equal(0, #timeless.draw(1, player, 25), "zones drawn without the module's time")

    for _, line in ipairs(timeless.lines) do
        assert_true(line:find("draw failed", 1, true) == nil, "the layer failed without the module's time: " .. line)
    end
end)

-- ------------------------------------------------------------------------------------------
-- The module and the layer together
-- ------------------------------------------------------------------------------------------

test("the module's zones reach the radar where the game keeps its hazards", function()
    local module = new_harness({ game_mode_name = "expedition", settings = { explosive_barrel_blast_zone = "always", fire_barrel_blast_zone = "always" } })
    local renderer = new_renderer({
        zones_from = function()
            return module.mod:get_hazard_zones()
        end,
        time_from = function()
            return module.mod:get_hazard_time()
        end,
    })
    local player = { x = 0, y = 0, z = 0 }
    local mine = module.add_projectile({ position = { x = 3, y = 4, z = 0 } })
    local entries = module.add_event(5)

    module.clock.t = 1
    module.effect(mine, "impact")
    entries[1] = module.strike(-6, 2, 0, 1, 2.5)
    module.add_vortex(-8, -8, 0)

    local _, fire_extension = module.add_barrel("fire", 8, -2, 0)

    module.scan(1)

    local emitted = renderer.draw(2, player, 25)
    local cx, cy = renderer.project(3, 4, player, 25)
    local mine_fill = triangles_of(emitted, look(COLORS.radar_hazard_twin_mine, true, true))
    local _, reach = distance_range(mine_fill, cx, cy)

    assert_near(3.5 * PROJECTION_RADIUS / 25 - 1, reach, 1e-6, "the arming mine's faint fill up to its outline")
    assert_true(#triangles_of(emitted, look(COLORS.radar_hazard_voltaic_storm, true, true)) > 0, "the strike")
    assert_true(#triangles_of(emitted, look(COLORS.radar_hazard_dust_vortex, true, false)) > 0, "the vortex")
    assert_true(#triangles_of(emitted, MARKER_COLORS.hazard_fire_barrel) > 0, "the barrel")
    assert_equal(3, #renderer.textures, "icons of a mine, a strike and a vortex")

    -- Set off, the mine's outline and icon flash, and so does a triggered barrel's outline; blasted
    -- and gone, nothing of the mine is left.
    module.clock.t = 6
    module.effect(mine, "fuse")
    fire_extension._current_state = "triggered"
    module.scan(6)
    emitted = renderer.draw(6, player, 25)
    assert_true(same_color(renderer.textures[1].color, { 220, 255, 205, 0 }), "the mine's flash")
    assert_true(#triangles_of(emitted, on_rgb(COLORS.radar_hazard_twin_mine, FLASH_RGB)) > 0,
        "the mine's outline in the flash")
    assert_true(#triangles_of(emitted, on_rgb(MARKER_COLORS.hazard_fire_barrel, FLASH_RGB)) > 0,
        "the barrel's outline in the flash")

    mine.unit.alive = false
    entries[1] = nil
    module.scan(7.75)
    emitted = renderer.draw(7.75, player, 25)
    assert_equal(0, #triangles_of(emitted, look(COLORS.radar_hazard_twin_mine, true, false)), "the mine after it blew")
    assert_equal(0, #triangles_of(emitted, look(COLORS.radar_hazard_voltaic_storm, true, true)),
        "the strike after it landed")
    assert_equal(1, #renderer.textures, "icons after the mine blew and the strike landed")
end)

test("Rodin Karnak's dance reaches the radar from the fields the game syncs", function()
    local module = new_harness()
    local renderer = new_renderer({
        zones_from = function()
            return module.mod:get_hazard_zones()
        end,
        time_from = function()
            return module.mod:get_hazard_time()
        end,
    })
    local player = { x = 10, y = 20, z = 3 }
    local color = COLORS.radar_hazard_spillway_rings
    local boss = module.add_boss()

    module.scan(1)
    assert_equal(0, #renderer.draw(1, player, 25), "the dance before its first wave")

    module.scan_to(9.75)
    boss.fields.safe_zone = 2
    module.scan(10)

    local emitted = renderer.draw(10, player, 25)

    assert_true(#triangles_of(emitted, look(color, true, false)) > 0, "the middle in full")
    assert_true(#triangles_of(emitted, look(color, true, true)) > 0, "the rest faint before the burn")

    boss.fields.should_play_damage_vfx = true
    module.scan_to(15)
    emitted = renderer.draw(15, player, 25)
    assert_equal(0, #triangles_of(emitted, look(color, true, true)), "faint fills while the rings burn")

    boss.fields.dance_is_stopping = true
    module.scan(16)
    assert_equal(0, #renderer.draw(16, player, 25), "the dance after it stopped")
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
