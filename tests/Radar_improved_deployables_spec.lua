-- Improved deployables: Ammo Crates and Medical Crates that Field Improvisation improves, as the HUD
-- asks for them. Installs the real module into a fake shared environment with a side system whose
-- player unit lists carry the game's reverse map, player units whose buff and talent extensions are
-- shaped like the game's classes (destroyed ones included), deployed crates with or without a
-- proximity job, and recording DMF hooks that reach the Medical Crate template's husk_init.

local MODULE_PATH = "Radar/scripts/mods/Radar/Radar_improved_deployables.lua"
local TEMPLATE_PATH = "scripts/extension_systems/unit_templates/medical_crate_deployable_unit_template"

-- Field Improvisation's keywords, and the buff template a talent extension reports for it.
local AMMO_KEYWORD = "improved_ammo_pickups"
local MEDICAL_KEYWORD = "improved_medical_crate"
local TALENT_TEMPLATE = "veteran_better_deployables"

-- The improvable kinds, and a deployable that never is.
local AMMO_CRATE = "pocketable_ammo_crate"
local MEDICAL_CRATE = "pocketable_medical_crate"
local DEPLOYED_AMMO = "pickup_ammo_cache_deployable"
local DEPLOYED_MEDICAL = "medical_crate_deployable"
local STIMM_SUPPLY = "broker_stimm_field_crate_deployable"

-- The improved crates' settings; the look dropdown and two of its sub-settings.
local LOOK = "improved_deployables_look"
local SHOW_ON = "improved_deployables_show_on"
local ESTIMATE = "improved_deployables_estimate"

-- The marker colours the fake mod hands out, by colour kind.
local COLORS = {
    improved_ammo_crate = { 255, 255, 240, 150 },
    improved_medical_crate = { 255, 160, 255, 140 },
    pocketable_ammo_crate = { 255, 220, 180, 60 },
    pickup_ammo_cache_deployable = { 255, 220, 180, 60 },
    pocketable_medical_crate = { 255, 90, 200, 90 },
    medical_crate_deployable = { 255, 90, 200, 90 },
    broker_stimm_field_crate_deployable = { 255, 200, 90, 200 },
}

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the tests that count what
-- a lookup or a scan creates do not count compiled traces.
if jit then
    jit.off()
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

--- The value of a function's upvalue, by name.
local function upvalue(fn, name)
    for i = 1, 255 do
        local upvalue_name, value = debug.getupvalue(fn, i)

        if upvalue_name == nil then
            break
        end

        if upvalue_name == name then
            return value
        end
    end

    error("no upvalue " .. name, 2)
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- ------------------------------------------------------------------------------------------
-- Units and extensions
-- ------------------------------------------------------------------------------------------

local UNIT_METATABLE = {
    __tostring = function(unit)
        return unit.name
    end,
}

--- A destroyed class instance, as the game's `class` leaves it; any read of a field it lacks raises.
local DESTROYED_METATABLE = {
    __index = function(object, key)
        error("destroyed " .. tostring(rawget(object, "__class_name")) .. " read at " .. tostring(key), 2)
    end,
}

local function new_unit(name)
    return setmetatable({ name = name, extensions = {} }, UNIT_METATABLE)
end

--- A class as the game's `class` makes it; instances read their methods and `__class_name` through it.
local function new_class(name)
    local class = { __class_name = name }

    class.__index = class

    return class
end

local function destroyed(class)
    return setmetatable({ __class_name = class.__class_name, __deleted = true }, DESTROYED_METATABLE)
end

local function has_keyword(self, keyword)
    self.keyword_reads = self.keyword_reads + 1

    if self.refuses then
        error("keywords refused")
    end

    return not not self._keywords[keyword]
end

local HuskBuffExtension = new_class("PlayerHuskBuffExtension")
local UnitBuffExtension = new_class("PlayerUnitBuffExtension")
local BareBuffExtension = new_class("PlayerUnitBuffExtension")
local TalentExtension = new_class("PlayerHuskTalentExtension")
local ProximityExtension = new_class("SideRelationProximityExtension")

HuskBuffExtension.has_keyword = has_keyword
UnitBuffExtension.has_keyword = has_keyword

function TalentExtension.buff_template_tier(self, buff_template_name)
    self.tier_reads = self.tier_reads + 1

    if self.refuses then
        error("talents refused")
    end

    return self._buff_template_tiers[buff_template_name]
end

function ProximityExtension.has_job(self)
    self.job_reads = self.job_reads + 1

    if self.refuses then
        error("job refused")
    end

    local logic = self._job_logic

    return not not logic, logic
end

--- Builds a player unit with a buff extension holding keywords and a talent extension.
-- ?tab: options `husk` (another player's unit on a client), `keywords` (a list), `tier` (whether its
-- talents give Field Improvisation's buff template), `buff` and `talent` (false for none, `destroyed`
-- or `refusing`, and `bare` for a buff extension without `has_keyword`)
local function new_player(name, options)
    options = options or {}

    local unit = new_unit(name)
    local keywords = {}

    for _, keyword in ipairs(options.keywords or {}) do
        keywords[keyword] = true
    end

    if options.buff ~= false then
        local class = options.husk and HuskBuffExtension or UnitBuffExtension

        if options.buff == "destroyed" then
            unit.buff = destroyed(class)
        else
            unit.buff = setmetatable({ _keywords = keywords, keyword_reads = 0, refuses = options.buff == "refusing" },
                options.buff == "bare" and BareBuffExtension or class)
        end

        unit.extensions.buff_system = unit.buff
    end

    if options.talent ~= false then
        if options.talent == "destroyed" then
            unit.talent = destroyed(TalentExtension)
        else
            local tiers = { veteran_combat_ability_stagger_nearby_enemies = 1 }

            if options.tier then
                tiers[TALENT_TEMPLATE] = 1
            end

            unit.talent = setmetatable({ _buff_template_tiers = tiers, tier_reads = 0,
                refuses = options.talent == "refusing" }, TalentExtension)
        end

        unit.extensions.talent_system = unit.talent
    end

    return unit
end

--- Builds a deployed crate; a husk, or with `stored` a proximity job as wherever the game runs its heal.
-- ?bool|string: stored the improvement its job holds, `missing` for a job without it, `none` for an
-- extension without a job and `refusing` for one that raises
local function new_crate(name, stored)
    local unit = new_unit(name)

    if stored ~= nil then
        local logic = nil

        if stored == true or stored == false then
            logic = { _players_have_improved_keyword = stored }
        elseif stored == "missing" then
            logic = { _heal_reserve = 100 }
        end

        unit.proximity = setmetatable({ _job_logic = logic, job_reads = 0, refuses = stored == "refusing" },
            ProximityExtension)
        unit.extensions.proximity_system = unit.proximity
    end

    return unit
end

--- A side as the game keeps it; its player units in an array part that also maps each unit to its index.
local function new_side(units)
    local player_units = {}

    for i = 1, #units do
        player_units[i] = units[i]
        player_units[units[i]] = i
    end

    return { player_units = player_units }
end

-- ------------------------------------------------------------------------------------------
-- Module harness
-- ------------------------------------------------------------------------------------------

--- Builds a fake shared environment with the real module installed.
-- ?tab: options `players` (the default player side's units, the first one the Radar player's),
-- `settings`, `template` (the table `hook_require` hands over, false to never call back) and
-- `previous_handlers` (false for a mod without earlier DMF handlers)
local function new_harness(options)
    options = options or {}

    local players = options.players or {}
    local settings = options.settings or {}
    local calls = { get = 0, side_system = 0, alive = 0, husk_init = 0 }
    local harness = {
        settings = settings,
        calls = calls,
        lines = {},
        clock = { t = 0 },
        targets = {},
        alive = {},
        bad_units = 0,
        overview = false,
        color_asks = {},
        hook_requires = {},
        hook_safes = {},
        previous_on_disabled = {},
        previous_on_setting_changed = {},
    }
    local mod = {}

    harness.template = {
        husk_init = function()
            calls.husk_init = calls.husk_init + 1
        end,
    }

    local template = options.template

    if template == nil then
        template = harness.template
    end

    function mod:get(setting_id)
        calls.get = calls.get + 1

        return settings[setting_id]
    end

    function mod:info(message)
        harness.lines[#harness.lines + 1] = message
    end

    function mod:is_overview_mode_active()
        return harness.overview
    end

    function mod:get_marker_color(kind)
        harness.color_asks[kind] = (harness.color_asks[kind] or 0) + 1

        return COLORS[kind]
    end

    -- DMF hooks a file the game has already loaded at once.
    function mod:hook_require(path, callback)
        harness.hook_requires[#harness.hook_requires + 1] = { path = path, callback = callback }

        if template ~= false then
            callback(template)
        end
    end

    -- DMF runs a safe hook after the original, with its arguments.
    function mod:hook_safe(object, method, handler)
        local original = object[method]

        harness.hook_safes[#harness.hook_safes + 1] = { object = object, method = method, handler = handler }
        object[method] = function(...)
            original(...)
            handler(...)
        end
    end

    if options.previous_handlers ~= false then
        mod.on_disabled = function(...)
            harness.previous_on_disabled[#harness.previous_on_disabled + 1] = { ... }
        end

        mod.on_setting_changed = function(...)
            harness.previous_on_setting_changed[#harness.previous_on_setting_changed + 1] = { ... }
        end
    end

    local default_side = new_side(players)

    harness.side_system = {
        side_by_unit = {},
        _default_player_side_name = "heroes",
        _side_lookup = { heroes = default_side },
        get_default_player_side_name = function(self)
            if self.refuses then
                error("side name refused")
            end

            return self._default_player_side_name
        end,
        get_side_from_name = function(self, name)
            return self._side_lookup[name]
        end,
    }

    for i = 1, #players do
        harness.side_system.side_by_unit[players[i]] = default_side
    end

    harness.radar_player = { usable = true, unit = players[1], mode = "local" }
    harness.unit_spawner = {
        _is_hot_join_sync_complete = true,
        is_hot_join_sync_complete = function(self)
            if self.refuses then
                error("sync state refused")
            end

            return self._is_hot_join_sync_complete
        end,
    }

    local env = {
        mod = mod,
        ScriptUnit = {
            has_extension = function(unit, system)
                if type(unit) ~= "table" then
                    harness.bad_units = harness.bad_units + 1
                    error("an extension asked of " .. tostring(unit))
                end

                return unit.extensions[system]
            end,
        },
        Managers = { state = { unit_spawner = harness.unit_spawner } },
    }

    setmetatable(env, { __index = _G })

    env._safe_extension_system = function(name)
        calls.side_system = calls.side_system + 1

        if harness.fail_side_system then
            error(harness.fail_side_system)
        end

        return name == "side_system" and harness.side_system or nil
    end

    env._radar_player = function()
        return harness.radar_player
    end

    env._safe_unit_alive = function(unit)
        calls.alive = calls.alive + 1

        return unit ~= nil and harness.alive[unit] == true
    end

    env._safe_gameplay_time = function()
        return harness.clock.t
    end

    assert(loadfile(MODULE_PATH))()(env)

    harness.env = env
    harness.mod = mod

    --- Runs one scan over the targets, at a gameplay time where one is given.
    function harness.scan(t, droppable_scan_due)
        if t then
            harness.clock.t = t
        end

        env._scan_improved_deployables(harness.targets, droppable_scan_due)
    end

    --- Adds a crate to the radar targets of the next scans, as a deployed Medical Crate unless told otherwise.
    function harness.show(unit, kind)
        harness.alive[unit] = true
        harness.targets[#harness.targets + 1] = { kind = kind or DEPLOYED_MEDICAL, unit = unit }
    end

    --- Spawns a Medical Crate's husk, as the unit spawner does on a client.
    function harness.husk_init(unit)
        if unit ~= nil then
            harness.alive[unit] = true
        end

        harness.template.husk_init(unit, {}, {}, nil, 1, 1)
    end

    --- Changes a setting, as DMF does.
    function harness.set(setting_id, value)
        settings[setting_id] = value
        mod.on_setting_changed(setting_id)
    end

    --- Whether the collectible crates are marked; the team's Ammo Crate and Medical Crate states as the HUD sees them.
    function harness.team()
        local ammo_icon, ammo_color = mod:get_improved_deployable_look(AMMO_CRATE, nil)
        local medical_icon, medical_color = mod:get_improved_deployable_look(MEDICAL_CRATE, nil)

        return ammo_icon or ammo_color ~= nil, medical_icon or medical_color ~= nil
    end

    function harness.crate(unit)
        return mod:get_deployed_medical_crate_improvement(unit)
    end

    --- The number of crates the module keeps a state for.
    function harness.crate_count()
        return upvalue(upvalue(env._scan_improved_deployables, "_scan"), "_medical_count")
    end

    --- Adds a side holding the given player units.
    function harness.add_side(name, units)
        local side = new_side(units)

        harness.side_system._side_lookup[name] = side

        for i = 1, #units do
            harness.side_system.side_by_unit[units[i]] = side
        end

        return side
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

local function assert_team(harness, ammo, medical, message)
    local actual_ammo, actual_medical = harness.team()

    assert_equal(ammo, actual_ammo, message .. ": Ammo Crates improved")
    assert_equal(medical, actual_medical, message .. ": Medical Crates improved")
end

--- Asserts what the HUD is told for a marker; whether it draws the upgrade icon and which colour it takes.
local function assert_look(harness, kind, unit, icon, color, message)
    local actual_icon, actual_color = harness.mod:get_improved_deployable_look(kind, unit)

    assert_equal(icon, actual_icon, message .. ": the upgrade icon")
    assert_equal(color, actual_color, message .. ": the colour")
end

local function assert_crate(harness, unit, improved, source, message)
    local actual_improved, actual_source = harness.crate(unit)

    assert_equal(improved, actual_improved, message .. ": improved")
    assert_equal(source, actual_source, message .. ": source")
end

local function veteran(name)
    return new_player(name, { husk = true, keywords = { AMMO_KEYWORD }, tier = true })
end

local function own_veteran(name)
    return new_player(name, { keywords = { AMMO_KEYWORD, MEDICAL_KEYWORD } })
end

-- ------------------------------------------------------------------------------------------
-- The team
-- ------------------------------------------------------------------------------------------

test("nobody with Field Improvisation leaves every crate plain, and every player unit is read once", function()
    local own = new_player("own")
    local teammate = new_player("teammate", { husk = true })
    local bot = new_player("bot", { husk = true, talent = false })
    local harness = new_harness({ players = { own, teammate, bot } })

    harness.scan(1)
    assert_team(harness, false, false, "a team without the talent")
    assert_look(harness, DEPLOYED_AMMO, nil, false, nil, "a deployed Ammo Crate")

    -- The own unit is asked for both keywords, another player's for the synced ammo keyword alone.
    assert_equal(2, own.buff.keyword_reads, "keywords asked of the own unit")
    assert_equal(1, teammate.buff.keyword_reads, "keywords asked of a teammate")
    assert_equal(1, bot.buff.keyword_reads, "keywords asked of a bot")
    assert_equal(0, teammate.talent.tier_reads, "talents asked of a teammate without the ammo keyword")
    assert_equal(0, harness.bad_units, "extensions asked of the player list's reverse map")
end)

test("one Veteran with Field Improvisation improves both kinds of crate", function()
    local own = own_veteran("own")
    local harness = new_harness({ players = { own, new_player("teammate", { husk = true }) },
        settings = { [LOOK] = "icon" } })

    harness.scan(1)
    assert_team(harness, true, true, "the own Veteran")
    assert_look(harness, DEPLOYED_AMMO, nil, true, nil, "a deployed Ammo Crate beside the own Veteran")
    assert_equal(0, own.talent.tier_reads, "talents asked of the own unit")

    local remote = veteran("remote")

    harness = new_harness({ players = { new_player("own"), remote }, settings = { [LOOK] = "icon" } })
    harness.scan(1)
    assert_team(harness, true, true, "another player's Veteran")
    assert_look(harness, DEPLOYED_AMMO, nil, true, nil, "a deployed Ammo Crate beside another player's Veteran")
    assert_equal(1, remote.talent.tier_reads, "talents asked of another player's Veteran")

    -- On the server every buff extension holds its own keywords.
    harness = new_harness({ players = { new_player("host"), own_veteran("client") } })
    harness.scan(1)
    assert_team(harness, true, true, "a Veteran on the server")
    assert_equal(0, harness.bad_units, "extensions asked of the player list's reverse map")
end)

test("the team is read until both crates are known to be improved, and no further", function()
    local event = new_player("event", { husk = true, keywords = { AMMO_KEYWORD } })
    local remote = veteran("remote")
    local own = own_veteran("own")
    local harness = new_harness({ players = { event, remote, own } })

    harness.scan(1)
    assert_team(harness, true, true, "two providers")
    assert_equal(1, event.buff.keyword_reads, "keywords asked of the ammo provider")
    assert_equal(1, event.talent.tier_reads, "talents asked of the ammo provider")
    assert_equal(1, remote.buff.keyword_reads, "keywords asked of the Veteran")
    assert_equal(1, remote.talent.tier_reads, "talents asked of the Veteran")
    assert_equal(0, own.buff.keyword_reads, "keywords asked once both crates were known")

    -- A first unit that improves both crates ends the read at once.
    local first = own_veteran("first")
    local later = veteran("later")

    harness = new_harness({ players = { first, later } })
    harness.scan(1)
    assert_team(harness, true, true, "a Veteran first")
    assert_equal(2, first.buff.keyword_reads, "keywords asked of the first Veteran")
    assert_equal(0, later.buff.keyword_reads, "keywords asked of a Veteran after it")

    -- Ammo alone never ends it.
    local a = new_player("a", { husk = true, keywords = { AMMO_KEYWORD } })
    local b = new_player("b", { husk = true, keywords = { AMMO_KEYWORD } })

    harness = new_harness({ players = { a, b } })
    harness.scan(1)
    assert_team(harness, true, false, "two ammo providers")
    assert_equal(1, b.buff.keyword_reads, "keywords asked of the second ammo provider")
end)

test("another player counts for Medical Crates only with the ammo keyword and the talent on the same unit", function()
    local cases = {
        { name = "the ammo keyword and the talent", players = { { keywords = { AMMO_KEYWORD }, tier = true } },
            ammo = true, medical = true },
        { name = "the talent alone", players = { { tier = true } }, ammo = false, medical = false },
        { name = "the ammo keyword alone", players = { { keywords = { AMMO_KEYWORD } } }, ammo = true, medical = false },
        { name = "the ammo keyword on one player and the talent on another",
            players = { { keywords = { AMMO_KEYWORD } }, { tier = true } }, ammo = true, medical = false },
        { name = "both keywords without the talent", players = { { keywords = { AMMO_KEYWORD, MEDICAL_KEYWORD } } },
            ammo = true, medical = false },
    }

    for _, case in ipairs(cases) do
        local players = { new_player("own") }

        for i, options in ipairs(case.players) do
            options.husk = true
            players[#players + 1] = new_player("remote " .. i, options)
        end

        local harness = new_harness({ players = players })

        harness.scan(1)
        assert_team(harness, case.ammo, case.medical, case.name)
    end
end)

test("the live event's ammo buff marks Ammo Crates and never Medical Crates", function()
    for _, husk in ipairs({ false, true }) do
        local name = husk and "on another player" or "on the own unit"
        local event = new_player("event", { husk = husk, keywords = { AMMO_KEYWORD } })
        local harness = new_harness({ players = husk and { new_player("own"), event } or { event },
            settings = { [LOOK] = "icon", [ESTIMATE] = true } })
        local crate = new_crate("placed")

        harness.scan(1)
        harness.husk_init(crate)
        assert_team(harness, true, false, name)
        assert_look(harness, DEPLOYED_AMMO, nil, true, nil, name .. ", a deployed Ammo Crate")
        assert_crate(harness, crate, false, "estimated", name .. ", a Medical Crate placed meanwhile")
        assert_look(harness, DEPLOYED_MEDICAL, crate, false, nil, name .. ", a Medical Crate placed meanwhile")
    end
end)

test("the client's own unit answers for itself, talents or not", function()
    local medic = new_player("own", { keywords = { MEDICAL_KEYWORD }, talent = false })
    local harness = new_harness({ players = { medic } })

    harness.scan(1)
    assert_team(harness, false, true, "the own unit with the medical keyword and no talent extension")

    local talented = new_player("own", { keywords = { AMMO_KEYWORD }, tier = true })

    harness = new_harness({ players = { talented } })
    harness.scan(1)
    assert_team(harness, true, false, "the own unit with the ammo keyword and the talent but no medical keyword")
    assert_equal(0, talented.talent.tier_reads, "talents asked of the own unit")
end)

test("missing, refusing or destroyed extensions count nothing and stop no other unit", function()
    local cases = {
        { name = "no buff extension", options = { buff = false, keywords = { AMMO_KEYWORD, MEDICAL_KEYWORD } } },
        { name = "a buff extension without keywords", options = { buff = "bare" } },
        { name = "a refusing buff extension", options = { buff = "refusing", keywords = { AMMO_KEYWORD, MEDICAL_KEYWORD } } },
        { name = "a destroyed buff extension", options = { husk = true, buff = "destroyed" } },
        { name = "a refusing talent extension", options = { husk = true, keywords = { AMMO_KEYWORD }, talent = "refusing" } },
        { name = "a destroyed talent extension", options = { husk = true, keywords = { AMMO_KEYWORD }, talent = "destroyed" } },
        { name = "no talent extension", options = { husk = true, keywords = { AMMO_KEYWORD }, talent = false }, ammo = true },
    }

    for _, case in ipairs(cases) do
        local broken = new_player("broken", case.options)
        local harness = new_harness({ players = { broken }, settings = { debug_mode = true } })

        harness.scan(1)
        assert_team(harness, case.ammo == true, false, case.name)

        harness = new_harness({ players = { broken, veteran("veteran") }, settings = { debug_mode = true } })
        harness.scan(1)
        assert_team(harness, true, true, case.name .. ", then a Veteran")
        assert_equal(0, #harness.lines_with("failed"), case.name .. ": failures written")
    end
end)

test("the team is read on the Radar player's side, else on the default player side", function()
    local own = new_player("own")
    local teammate = veteran("teammate")
    local harness = new_harness({ players = { new_player("stranger") } })

    harness.add_side("allies", { own, teammate })
    harness.radar_player = { usable = true, unit = own, mode = "local" }
    harness.scan(1)
    assert_team(harness, true, true, "the local player's side")

    harness.radar_player = { usable = true, unit = teammate, mode = "spectating" }
    harness.scan(2)
    assert_team(harness, true, true, "a spectated teammate's side")

    -- Without a usable Radar player, a unit no side holds or a map of units to sides, the default player side.
    local plain = new_player("plain")
    local fallback = new_harness({ players = { veteran("veteran") } })

    fallback.add_side("allies", { plain })
    fallback.radar_player = { usable = false, unit = plain, mode = "unavailable" }
    fallback.scan(1)
    assert_team(fallback, true, true, "an unusable Radar player")

    fallback.radar_player = { usable = true, unit = new_player("unknown"), mode = "local" }
    fallback.scan(2)
    assert_team(fallback, true, true, "a Radar player no side holds")

    fallback.side_system.side_by_unit = nil
    fallback.radar_player = { usable = true, unit = plain, mode = "local" }
    fallback.scan(3)
    assert_team(fallback, true, true, "a side system without its unit map")

    -- Without a side system, or with a refusing one, nobody improves anything and nothing fails.
    local missing = new_harness({ players = { veteran("veteran") }, settings = { debug_mode = true } })

    missing.side_system = nil
    missing.scan(1)
    assert_team(missing, false, false, "no side system")

    local refusing = new_harness({ players = { veteran("veteran") }, settings = { debug_mode = true } })

    refusing.side_system.refuses = true
    refusing.radar_player = { usable = false, mode = "unavailable" }
    refusing.scan(1)
    assert_team(refusing, false, false, "a refusing side system")

    local sideless = new_harness({ players = { veteran("veteran") }, settings = { debug_mode = true } })

    sideless.side_system.get_side_from_name = function()
        error("side refused")
    end
    sideless.radar_player = { usable = false, mode = "unavailable" }
    sideless.scan(1)
    assert_team(sideless, false, false, "a side system that refuses the default side")
    assert_equal(0, #missing.lines_with("failed") + #refusing.lines_with("failed") + #sideless.lines_with("failed"),
        "failures written")
end)

test("the team is read on droppable scans only, and a scan that does not say counts as one", function()
    local own = own_veteran("own")
    local harness = new_harness({ players = { own } })

    harness.scan(1, true)
    assert_team(harness, true, true, "the team on a droppable scan")

    own.buff._keywords = {}
    own.buff.keyword_reads = 0
    harness.scan(1.1, false)
    assert_team(harness, true, true, "the team after a scan that is not droppable")
    assert_equal(0, own.buff.keyword_reads, "keywords asked on a scan that is not droppable")

    harness.scan(1.2)
    assert_team(harness, false, false, "the team after a scan without the flag")
end)

-- ------------------------------------------------------------------------------------------
-- Deployed Medical Crates
-- ------------------------------------------------------------------------------------------

test("a deployed Medical Crate takes the state the game stored in its proximity job, true or false", function()
    local harness = new_harness({ players = { own_veteran("own") },
        settings = { [LOOK] = "icon", [ESTIMATE] = true, debug_mode = true } })
    local refusing = new_crate("refusing", "refusing")
    local improved = new_crate("improved", true)
    local plain = new_crate("plain", false)
    local fieldless = new_crate("fieldless", "missing")
    local jobless = new_crate("jobless", "none")
    local husk = new_crate("husk")

    for _, crate in ipairs({ refusing, improved, plain, fieldless, jobless, husk }) do
        harness.show(crate)
    end

    harness.scan(1)
    assert_crate(harness, improved, true, "authoritative", "a crate stored as improved")
    assert_crate(harness, plain, false, "authoritative", "a crate stored as not improved")
    assert_crate(harness, fieldless, nil, nil, "a job without the stored state")
    assert_crate(harness, jobless, nil, nil, "a proximity extension without a job")
    assert_crate(harness, refusing, nil, nil, "a refusing job")
    assert_crate(harness, husk, nil, nil, "a husk")
    assert_look(harness, DEPLOYED_MEDICAL, improved, true, nil, "a crate stored as improved")
    assert_look(harness, DEPLOYED_MEDICAL, plain, false, nil, "a crate stored as not improved, beside a Veteran")
    assert_look(harness, DEPLOYED_MEDICAL, fieldless, false, nil, "a job without the stored state")
    assert_equal(1, refusing.proximity.job_reads, "jobs asked of the refusing crate")
    assert_equal(0, #harness.lines_with("failed"), "failures written")

    -- The game's state counts without the estimate setting and is read on every scan, droppable or not.
    local later = new_crate("later", true)

    harness.set(ESTIMATE, false)
    harness.show(later)
    harness.scan(1.1, false)
    assert_crate(harness, later, true, "authoritative", "a crate first seen on a scan that is not droppable")
    assert_look(harness, DEPLOYED_MEDICAL, improved, true, nil, "a stored crate without the estimate setting")
    assert_equal(2, improved.proximity.job_reads, "jobs asked of a stored crate in two scans")

    improved.proximity._job_logic._players_have_improved_keyword = false
    harness.scan(1.2, false)
    assert_crate(harness, improved, false, "authoritative", "a stored state that changed")

    -- A crate listed as another kind is not asked, and a scan without targets reads the team alone.
    local listed = new_crate("listed", true)

    harness.show(listed, DEPLOYED_AMMO)
    harness.scan(1.3)
    assert_crate(harness, listed, nil, nil, "a crate listed as a deployed Ammo Crate")
    assert_equal(0, listed.proximity.job_reads, "jobs asked of a crate listed as another kind")
    harness.env._scan_improved_deployables(nil, true)
    assert_team(harness, true, true, "the team after a scan without targets")
    assert_equal(0, #harness.lines_with("failed"), "failures written")
end)

test("the game's stored state replaces an estimate", function()
    local own = own_veteran("own")
    local harness = new_harness({ players = { own }, settings = { [LOOK] = "icon", [ESTIMATE] = true } })
    local estimated = new_crate("estimated")
    local stored = new_crate("stored")

    harness.husk_init(estimated)
    own.buff._keywords = {}
    harness.husk_init(stored)
    assert_crate(harness, estimated, true, "estimated", "the first crate's estimate")
    assert_crate(harness, stored, false, "estimated", "the second crate's estimate")

    estimated.proximity = setmetatable({ _job_logic = { _players_have_improved_keyword = false }, job_reads = 0 },
        ProximityExtension)
    estimated.extensions.proximity_system = estimated.proximity
    stored.proximity = setmetatable({ _job_logic = { _players_have_improved_keyword = true }, job_reads = 0 },
        ProximityExtension)
    stored.extensions.proximity_system = stored.proximity
    harness.show(estimated)
    harness.show(stored)
    harness.scan(1)
    assert_crate(harness, estimated, false, "authoritative", "an estimated crate whose job was read")
    assert_look(harness, DEPLOYED_MEDICAL, estimated, false, nil, "an estimated crate whose job was read")
    assert_crate(harness, stored, true, "authoritative", "a crate estimated plain whose job was read")
    assert_look(harness, DEPLOYED_MEDICAL, stored, true, nil, "a crate estimated plain whose job was read")
    assert_equal(2, harness.crate_count(), "crates known")
end)

test("Stimm Supply and every other kind are never decorated", function()
    local harness = new_harness({ players = { own_veteran("own") },
        settings = { [LOOK] = "icon_and_color", [ESTIMATE] = true } })
    local stimm = new_crate("stimm", true)

    harness.show(stimm, STIMM_SUPPLY)
    harness.scan(1)
    assert_team(harness, true, true, "the team")
    assert_crate(harness, stimm, nil, nil, "Stimm Supply with a stored improvement")
    assert_equal(0, stimm.proximity.job_reads, "jobs asked of Stimm Supply")

    local asks = 0

    harness.color_asks = {}

    -- Not even with a unit whose job says it is improved.
    for _, kind in ipairs({ STIMM_SUPPLY, "pickup_ammo_small", "pickup_large_ammunition_crate" }) do
        assert_look(harness, kind, stimm, false, nil, kind)
    end

    assert_look(harness, nil, stimm, false, nil, "no kind")
    assert_look(harness, DEPLOYED_MEDICAL, stimm, false, nil, "Stimm Supply's unit as a Medical Crate")
    assert_look(harness, DEPLOYED_MEDICAL, nil, false, nil, "a deployed Medical Crate without a unit")

    for _, count in pairs(harness.color_asks) do
        asks = asks + count
    end

    assert_equal(0, asks, "colours asked for")
end)

-- ------------------------------------------------------------------------------------------
-- Estimates
-- ------------------------------------------------------------------------------------------

test("a Medical Crate placed while the radar runs takes the team's medical state of that moment", function()
    local remote = veteran("remote")
    local harness = new_harness({ players = { new_player("own"), remote },
        settings = { [LOOK] = "icon", [ESTIMATE] = false } })
    local crate = new_crate("placed")

    harness.husk_init(crate)
    assert_equal(1, harness.calls.husk_init, "the template's own husk_init")
    assert_crate(harness, crate, true, "estimated", "a crate placed beside a Veteran")
    assert_look(harness, DEPLOYED_MEDICAL, crate, false, nil, "an estimated crate with the estimate setting off")

    harness.set(ESTIMATE, true)
    assert_look(harness, DEPLOYED_MEDICAL, crate, true, nil, "an estimated crate with the estimate setting on")
    harness.set(ESTIMATE, false)
    assert_look(harness, DEPLOYED_MEDICAL, crate, false, nil, "an estimated crate with the estimate setting off again")

    -- The team as it is when the crate appears, not as the last scan saw it.
    local second = new_crate("second")

    harness.set(ESTIMATE, true)
    harness.scan(1)
    remote.buff._keywords = {}
    harness.husk_init(second)
    assert_team(harness, true, true, "the team as the last scan saw it")
    assert_crate(harness, second, false, "estimated", "a crate placed once the Veteran had lost the talent")
    assert_look(harness, DEPLOYED_MEDICAL, second, false, nil, "a crate estimated plain")
end)

test("a crate is estimated only after the hot-join sync and while the radar runs", function()
    local function place(setup)
        local harness = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = true, debug_mode = true } })
        local crate = new_crate("crate")

        setup(harness)
        harness.husk_init(crate)

        return harness, crate
    end

    local cases = {
        { name = "before the hot-join sync", reason = "hot_join_sync", setup = function(h)
            h.unit_spawner._is_hot_join_sync_complete = false
        end },
        { name = "a refusing unit spawner", reason = "hot_join_sync", setup = function(h)
            h.unit_spawner.refuses = true
        end },
        { name = "no unit spawner", reason = "no_unit_spawner", setup = function(h)
            h.env.Managers.state.unit_spawner = nil
        end },
        { name = "no managers", reason = "no_unit_spawner", setup = function(h)
            h.env.Managers = nil
        end },
        { name = "an unusable Radar player", reason = "no_radar_player", setup = function(h)
            h.radar_player = { usable = false, mode = "unavailable" }
        end },
        { name = "the radar switched off", reason = "radar_disabled", setup = function(h)
            h.settings.enable_radar = false
        end },
    }

    for _, case in ipairs(cases) do
        local harness, crate = place(case.setup)

        assert_crate(harness, crate, nil, nil, case.name)
        assert_look(harness, DEPLOYED_MEDICAL, crate, false, nil, case.name)
        assert_equal(1, #harness.lines_with("source=unknown reason=" .. case.reason .. " unit=crate"), case.name .. ": the reason")
    end

    -- The overview runs while the radar is switched off.
    local harness, crate = place(function(h)
        h.settings.enable_radar = false
        h.overview = true
    end)

    assert_crate(harness, crate, true, "estimated", "the overview with the radar switched off")

    harness, crate = place(function() end)
    assert_crate(harness, crate, true, "estimated", "every condition met")

    local lines = #harness.lines

    harness.husk_init(nil)
    assert_equal(lines, #harness.lines, "lines of a husk without a unit")
end)

test("crates placed before the hot-join sync, or before a reload, stay unknown", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = true } })
    local early = new_crate("early")
    local unseen = new_crate("unseen")
    local placed = new_crate("placed")

    harness.unit_spawner._is_hot_join_sync_complete = false
    harness.husk_init(early)
    harness.unit_spawner._is_hot_join_sync_complete = true
    harness.show(early)
    harness.show(unseen)
    harness.husk_init(placed)
    harness.show(placed)
    harness.scan(1)
    harness.scan(2)

    assert_crate(harness, early, nil, nil, "a crate placed before the sync")
    assert_look(harness, DEPLOYED_MEDICAL, early, false, nil, "a crate placed before the sync")
    assert_crate(harness, unseen, nil, nil, "a crate the hook never saw")
    assert_look(harness, DEPLOYED_MEDICAL, unseen, false, nil, "a crate the hook never saw")
    assert_crate(harness, placed, true, "estimated", "a crate placed after the sync")

    -- A reload installs the module anew, which knows none of the crates already placed.
    local reloaded = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = true } })

    reloaded.show(placed)
    reloaded.scan(1)
    assert_crate(reloaded, placed, nil, nil, "a crate placed before the reload")
    assert_look(reloaded, DEPLOYED_MEDICAL, placed, false, nil, "a crate placed before the reload")
    assert_team(reloaded, true, true, "the team after the reload")
end)

test("an estimate stays fixed when the team changes afterwards", function()
    local remote = veteran("remote")
    local harness = new_harness({ players = { new_player("own"), remote },
        settings = { [LOOK] = "icon", [ESTIMATE] = true } })
    local improved = new_crate("improved")
    local plain = new_crate("plain")

    harness.husk_init(improved)
    harness.show(improved)
    remote.buff._keywords = {}
    harness.husk_init(plain)
    harness.show(plain)
    harness.scan(1)
    assert_team(harness, false, false, "the team once the Veteran lost the talent")
    assert_crate(harness, improved, true, "estimated", "a crate placed while the Veteran had the talent")
    assert_look(harness, DEPLOYED_MEDICAL, improved, true, nil, "a crate placed while the Veteran had the talent")

    remote.buff._keywords = { [AMMO_KEYWORD] = true }
    harness.scan(2)
    assert_team(harness, true, true, "the team once the Veteran had the talent again")
    assert_crate(harness, plain, false, "estimated", "a crate placed while nobody had the talent")
    assert_look(harness, DEPLOYED_MEDICAL, plain, false, nil, "a crate placed while nobody had the talent")
    assert_crate(harness, improved, true, "estimated", "the first crate after both changes")
end)

test("a new husk on a known crate's unit handle replaces what the handle held", function()
    local own = own_veteran("own")
    local harness = new_harness({ players = { own }, settings = { [ESTIMATE] = true } })
    local reused = new_crate("reused")
    local stored = new_crate("stored", true)

    harness.husk_init(reused)
    harness.show(stored)
    harness.scan(1)
    assert_equal(2, harness.crate_count(), "crates known")

    -- The handle comes back as a crate placed before the sync, which is unknown.
    harness.unit_spawner._is_hot_join_sync_complete = false
    harness.husk_init(reused)
    assert_crate(harness, reused, nil, nil, "a reused handle before the sync")
    assert_look(harness, DEPLOYED_MEDICAL, reused, false, nil, "a reused handle before the sync")
    assert_equal(1, harness.crate_count(), "crates known after a reused handle was forgotten")

    harness.unit_spawner._is_hot_join_sync_complete = true
    harness.husk_init(reused)
    assert_crate(harness, reused, true, "estimated", "a reused handle placed beside a Veteran")
    own.buff._keywords = {}
    harness.husk_init(reused)
    assert_crate(harness, reused, false, "estimated", "a reused handle placed while nobody had the talent")
    assert_equal(2, harness.crate_count(), "crates known after a handle was estimated three times")

    -- A stored crate's handle that comes back as a husk loses the game's state.
    stored.extensions.proximity_system = nil
    harness.unit_spawner._is_hot_join_sync_complete = false
    harness.husk_init(stored)
    harness.scan(2)
    assert_crate(harness, stored, nil, nil, "a stored crate's handle reused by a husk")
    assert_equal(1, harness.crate_count(), "crates known at the end")
end)

test("a crate whose unit is gone is forgotten on the next scan, also while the look is Off", function()
    local harness = new_harness({ players = { own_veteran("own") } })
    local placed = new_crate("placed")
    local stored = new_crate("stored", true)

    harness.husk_init(placed)
    harness.show(stored)
    harness.scan(1)
    assert_equal(2, harness.crate_count(), "crates known")

    harness.alive[placed] = nil
    harness.set(LOOK, "off")
    harness.scan(2)
    assert_crate(harness, placed, nil, nil, "a destroyed crate after a scan with the look off")
    assert_crate(harness, stored, true, "authoritative", "a live crate after a scan with the look off")
    assert_equal(1, harness.crate_count(), "crates known after the first crate was destroyed")

    harness.set(LOOK, "icon")
    harness.alive[stored] = nil
    harness.targets = {}
    harness.scan(3)
    assert_crate(harness, stored, nil, nil, "the second destroyed crate")
    assert_equal(0, harness.crate_count(), "crates known after both were destroyed")

    harness.calls.alive = 0
    harness.scan(4)
    harness.scan(5)
    assert_equal(0, harness.calls.alive, "units asked after while no crate is known")
end)

-- ------------------------------------------------------------------------------------------
-- Settings
-- ------------------------------------------------------------------------------------------

test("the look draws the upgrade icon, the improved colour or both, and Off leaves every crate plain and unread", function()
    local own = own_veteran("own")
    local harness = new_harness({ players = { own } })
    local stored = new_crate("stored", true)
    local marked = {
        { kind = AMMO_CRATE, color = COLORS.improved_ammo_crate },
        { kind = DEPLOYED_AMMO, color = COLORS.improved_ammo_crate },
        { kind = MEDICAL_CRATE, color = COLORS.improved_medical_crate },
        { kind = DEPLOYED_MEDICAL, unit = stored, color = COLORS.improved_medical_crate },
    }
    local looks = {
        { look = "icon", icon = true, colored = false },
        { look = "color", icon = false, colored = true },
        { look = "icon_and_color", icon = true, colored = true },
    }

    harness.show(stored)

    for i, look in ipairs(looks) do
        harness.set(LOOK, look.look)
        harness.scan(i)

        for _, entry in ipairs(marked) do
            assert_look(harness, entry.kind, entry.unit, look.icon, look.colored and entry.color or nil,
                look.look .. ", " .. entry.kind)
        end
    end

    assert_equal(nil, harness.color_asks[AMMO_CRATE], "the plain Ammo Crate colour asked for")
    assert_equal(nil, harness.color_asks[DEPLOYED_MEDICAL], "the plain Medical Crate colour asked for")

    harness.set(LOOK, "off")
    own.buff.keyword_reads = 0
    stored.proximity.job_reads = 0
    harness.scan(10)

    for _, entry in ipairs(marked) do
        assert_look(harness, entry.kind, entry.unit, false, nil, "off, " .. entry.kind)
    end

    assert_equal(0, own.buff.keyword_reads, "keywords asked with the look off")
    assert_equal(0, stored.proximity.job_reads, "jobs asked with the look off")

    -- Off drops the team, so turning the look on again marks the crates from the next droppable scan.
    harness.set(LOOK, "icon")
    assert_team(harness, false, false, "the team before it is read again")
    harness.scan(11, false)
    assert_team(harness, false, false, "the team after a scan that is not droppable")
    harness.scan(12)
    assert_team(harness, true, true, "the team after a droppable scan")
end)

test("Show on limits the marks to collectible crates or to deployed ones", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [LOOK] = "icon" } })
    local stored = new_crate("stored", true)
    local cases = {
        { show_on = "all", collectible = true, deployed = true },
        { show_on = "collectible", collectible = true, deployed = false },
        { show_on = "deployed", collectible = false, deployed = true },
    }

    harness.show(stored)

    for i, case in ipairs(cases) do
        harness.set(SHOW_ON, case.show_on)
        harness.scan(i)
        assert_look(harness, AMMO_CRATE, nil, case.collectible, nil, case.show_on .. ", a collectible Ammo Crate")
        assert_look(harness, MEDICAL_CRATE, nil, case.collectible, nil, case.show_on .. ", a collectible Medical Crate")
        assert_look(harness, DEPLOYED_AMMO, nil, case.deployed, nil, case.show_on .. ", a deployed Ammo Crate")
        assert_look(harness, DEPLOYED_MEDICAL, stored, case.deployed, nil, case.show_on .. ", a deployed Medical Crate")
    end

    -- Collectible crates alone read no deployed crate.
    local later = new_crate("later", true)

    harness.set(SHOW_ON, "collectible")
    harness.show(later)
    harness.scan(10)
    assert_crate(harness, later, nil, nil, "a deployed crate while only collectible crates are marked")
    assert_equal(0, later.proximity.job_reads, "jobs asked while only collectible crates are marked")
end)

test("unknown saved values fall back to the upgrade icon and the improved colour on every crate, with estimates on", function()
    local improved_colors = {
        [AMMO_CRATE] = COLORS.improved_ammo_crate,
        [MEDICAL_CRATE] = COLORS.improved_medical_crate,
        [DEPLOYED_AMMO] = COLORS.improved_ammo_crate,
        [DEPLOYED_MEDICAL] = COLORS.improved_medical_crate,
    }
    local saved_values = {
        {},
        { [LOOK] = "sparkles", [SHOW_ON] = "nowhere", [ESTIMATE] = "sometimes" },
        { [LOOK] = true, [SHOW_ON] = 3, [ESTIMATE] = 0 },
    }

    for i, settings in ipairs(saved_values) do
        local harness = new_harness({ players = { own_veteran("own") }, settings = settings })
        local stored = new_crate("stored", true)
        local placed = new_crate("placed")

        harness.show(stored)
        harness.husk_init(placed)
        harness.scan(1)

        for _, kind in ipairs({ AMMO_CRATE, MEDICAL_CRATE, DEPLOYED_AMMO, DEPLOYED_MEDICAL }) do
            assert_look(harness, kind, stored, true, improved_colors[kind], "saved values " .. i .. ", " .. kind)
        end

        assert_crate(harness, placed, true, "estimated", "saved values " .. i .. ", a crate placed beside a Veteran")
        assert_look(harness, DEPLOYED_MEDICAL, placed, true, COLORS.improved_medical_crate,
            "saved values " .. i .. ", an estimated crate")
    end

    -- Only an estimate saved as off hides the estimated crates; the game's own state still shows.
    local hidden = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = false } })
    local stored = new_crate("stored", true)
    local placed = new_crate("placed")

    hidden.show(stored)
    hidden.husk_init(placed)
    hidden.scan(1)
    assert_crate(hidden, placed, true, "estimated", "a crate placed with the estimate saved as off")
    assert_look(hidden, DEPLOYED_MEDICAL, placed, false, nil, "an estimated crate with the estimate saved as off")
    assert_look(hidden, DEPLOYED_MEDICAL, stored, true, COLORS.improved_medical_crate,
        "a stored crate with the estimate saved as off")

    -- The saved values are read at install.
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [LOOK] = "color", [SHOW_ON] = "deployed" } })

    harness.scan(1)
    assert_look(harness, AMMO_CRATE, nil, false, nil, "a collectible crate with deployed crates saved")
    assert_look(harness, DEPLOYED_AMMO, nil, false, COLORS.improved_ammo_crate, "a deployed crate with the colour saved")
end)

test("the lookup reads the settings it cached and never asks the mod", function()
    local harness = new_harness({ players = { own_veteran("own") },
        settings = { [LOOK] = "icon_and_color", [ESTIMATE] = true } })
    local stored = new_crate("stored", true)
    local placed = new_crate("placed")

    harness.show(stored)
    harness.husk_init(placed)
    harness.scan(1)
    harness.calls.get = 0

    for _ = 1, 100 do
        for _, kind in ipairs({ AMMO_CRATE, MEDICAL_CRATE, DEPLOYED_AMMO, STIMM_SUPPLY }) do
            harness.mod:get_improved_deployable_look(kind, nil)
        end

        harness.mod:get_improved_deployable_look(DEPLOYED_MEDICAL, stored)
        harness.mod:get_improved_deployable_look(DEPLOYED_MEDICAL, placed)
    end

    assert_equal(0, harness.calls.get, "settings asked for by 600 lookups")
    assert_look(harness, DEPLOYED_MEDICAL, placed, true, COLORS.improved_medical_crate, "the estimated crate")
end)

test("a change of the improved crates' settings is read at once and starts a scan, other settings are left alone", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [LOOK] = "icon", [ESTIMATE] = false } })
    local mod = harness.mod
    local placed = new_crate("placed")

    harness.husk_init(placed)
    harness.scan(1)

    -- Another setting changes nothing here and asks for no setting.
    mod._next_scan_t = 42
    harness.settings[LOOK] = "color"
    harness.settings[SHOW_ON] = "deployed"
    harness.settings[ESTIMATE] = true
    harness.calls.get = 0

    for _, setting_id in ipairs({ "improved_ammo_crate_marker_color", "debug_mode", "show_pocketable_ammo_crate" }) do
        mod.on_setting_changed(setting_id, "argument")
    end

    assert_equal(0, harness.calls.get, "settings asked for after other settings changed")
    assert_equal(42, mod._next_scan_t, "the next scan after other settings changed")
    assert_look(harness, AMMO_CRATE, nil, true, nil, "a collectible crate after other settings changed")
    assert_look(harness, DEPLOYED_MEDICAL, placed, false, nil, "an estimated crate after other settings changed")

    -- Each of the improved crates' settings is read at once.
    mod.on_setting_changed(LOOK, "argument")
    assert_equal(0, mod._next_scan_t, "the next scan after the look changed")
    assert_look(harness, AMMO_CRATE, nil, false, nil, "a collectible crate after the settings were read")
    assert_look(harness, DEPLOYED_AMMO, nil, false, COLORS.improved_ammo_crate,
        "a deployed crate after the settings were read")
    assert_look(harness, DEPLOYED_MEDICAL, placed, false, COLORS.improved_medical_crate,
        "an estimated crate after the settings were read")

    for _, change in ipairs({ { SHOW_ON, "collectible" }, { ESTIMATE, false } }) do
        mod._next_scan_t = 42
        harness.set(change[1], change[2])
        assert_equal(0, mod._next_scan_t, "the next scan after " .. change[1] .. " changed")
    end

    assert_look(harness, AMMO_CRATE, nil, false, COLORS.improved_ammo_crate, "a collectible crate at the end")
    assert_look(harness, DEPLOYED_AMMO, nil, false, nil, "a deployed crate at the end")

    -- The handler installed before runs for every change, with its arguments.
    local previous = harness.previous_on_setting_changed

    assert_equal(6, #previous, "changes handed to the previous handler")
    assert_equal("debug_mode", previous[2][1], "a setting handed to the previous handler")
    assert_equal("argument", previous[4][2], "an argument handed to the previous handler")
    assert_equal(ESTIMATE, previous[6][1], "the last setting handed to the previous handler")
end)

-- ------------------------------------------------------------------------------------------
-- Cost, failures and lifecycle
-- ------------------------------------------------------------------------------------------

test("1000 rounds of lookups and 1000 resting scans create nothing with debug logs off", function()
    local players = {
        new_player("own"),
        new_player("event", { husk = true, keywords = { AMMO_KEYWORD } }),
        veteran("remote"),
    }
    local harness = new_harness({ players = players, settings = { [LOOK] = "icon_and_color", [ESTIMATE] = true } })
    local stored = new_crate("stored", true)
    local placed = new_crate("placed")
    local stimm = new_crate("stimm", true)
    local mod = harness.mod

    harness.show(stored)
    harness.show(placed)
    harness.show(stimm, STIMM_SUPPLY)
    harness.husk_init(placed)
    harness.scan(1)

    local lookups = {
        { AMMO_CRATE }, { MEDICAL_CRATE }, { DEPLOYED_AMMO }, { DEPLOYED_MEDICAL, stored },
        { DEPLOYED_MEDICAL, placed }, { STIMM_SUPPLY, stimm }, { "pickup_ammo_small" },
    }
    local lookup_count = #lookups

    assert_equal(0, created_kilobytes(1000, function()
        for i = 1, lookup_count do
            local lookup = lookups[i]

            mod:get_improved_deployable_look(lookup[1], lookup[2])
        end
    end), "kilobytes 1000 rounds of lookups created")

    local t = 1

    assert_equal(0, created_kilobytes(1000, function()
        t = t + 0.25
        harness.scan(t)
    end), "kilobytes 1000 resting scans created")

    assert_team(harness, true, true, "the team after the scans")
    assert_crate(harness, stored, true, "authoritative", "the stored crate after the scans")
    assert_crate(harness, placed, true, "estimated", "the estimated crate after the scans")
    assert_equal(0, #harness.lines, "lines without debug mode")
end)

test("a failing scan drops the team, rests five seconds, is written once in debug mode and tries again", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { debug_mode = true } })

    harness.scan(10)
    assert_team(harness, true, true, "the team before the failure")

    harness.fail_side_system = "side system refused"
    harness.scan(11)
    assert_team(harness, false, false, "the team after a failing scan")

    local failures = harness.lines_with("[Radar] improved deployables scan failed | ")

    assert_equal(1, #failures, "the failure's line")
    assert_true(failures[1]:find("side system refused", 1, true) ~= nil, "the failure's line names the error")

    harness.fail_side_system = nil
    harness.calls.side_system = 0
    harness.scan(15.9)
    assert_equal(0, harness.calls.side_system, "side systems asked for while resting")
    assert_team(harness, false, false, "the team while resting")
    harness.scan(16)
    assert_team(harness, true, true, "the team after the rest")

    harness.fail_side_system = "side system refused"
    harness.scan(16.25)
    assert_equal(1, #harness.lines_with("scan failed"), "lines of the same failure again")

    -- A gameplay clock that went back, as in the next mission, does not keep the scan resting.
    harness.fail_side_system = nil
    harness.scan(2)
    assert_team(harness, true, true, "the team on a clock that went back")

    -- Without a gameplay time the scan runs as at time zero.
    local timeless = new_harness({ players = { own_veteran("own") } })

    timeless.clock.t = nil
    timeless.scan()
    assert_team(timeless, true, true, "the team without a gameplay time")

    local quiet = new_harness({ players = { own_veteran("own") } })

    quiet.fail_side_system = "side system refused"
    quiet.scan(1)
    assert_equal(0, #quiet.lines, "lines of a failure without debug mode")
end)

test("a failing estimate leaves the crate unknown and is written once in debug mode", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = true, debug_mode = true } })
    local first = new_crate("first")
    local second = new_crate("second")
    local third = new_crate("third")

    harness.fail_side_system = "side system refused"
    harness.husk_init(first)
    harness.husk_init(second)
    assert_crate(harness, first, nil, nil, "a crate whose estimate failed")
    assert_crate(harness, second, nil, nil, "a second crate whose estimate failed")
    assert_equal(1, #harness.lines_with("[Radar] improved deployables estimate failed | "), "lines of two failures")

    harness.fail_side_system = nil
    harness.husk_init(third)
    assert_crate(harness, third, true, "estimated", "a crate placed after the failures")
end)

test("a failing estimate's line names the error", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { debug_mode = true } })

    harness.fail_side_system = "side system refused"
    harness.husk_init(new_crate("crate"))

    local line = harness.lines_with("[Radar] improved deployables estimate failed | ")[1]

    assert_true(line ~= nil and line:find("side system refused", 1, true) ~= nil,
        "the estimate failure's line names the error: " .. tostring(line))
end)

test("the mission reset clears the team, every crate and the logs, and the next scan reads them again", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = true, debug_mode = true } })
    local stored = new_crate("stored", true)
    local placed = new_crate("placed")

    harness.show(stored)
    harness.husk_init(placed)
    harness.scan(1)

    harness.env._reset_improved_deployable_state()
    assert_team(harness, false, false, "the team after the mission reset")
    assert_crate(harness, stored, nil, nil, "a stored crate after the mission reset")
    assert_crate(harness, placed, nil, nil, "an estimated crate after the mission reset")
    assert_equal(0, harness.crate_count(), "crates known after the mission reset")

    -- The game's state comes back with the next scan, an estimate does not; the unchanged team is written anew.
    harness.scan(2)
    assert_team(harness, true, true, "the team after the next scan")
    assert_crate(harness, stored, true, "authoritative", "a stored crate after the next scan")
    assert_crate(harness, placed, nil, nil, "an estimated crate after the next scan")
    assert_equal(2, #harness.lines_with("[Radar] improved deployables team | ammo=true medical=true"), "team lines")
    assert_equal(2, #harness.lines_with("source=authoritative improved=true unit=stored"), "stored crate lines")

    -- A scan resting after a failure runs again, and the same failure is written again.
    harness.fail_side_system = "side system refused"
    harness.scan(3)
    harness.env._reset_improved_deployable_state()
    harness.scan(4)
    assert_equal(2, #harness.lines_with("scan failed"), "failure lines after the reset")
    harness.fail_side_system = nil
    harness.env._reset_improved_deployable_state()
    harness.scan(5)
    assert_team(harness, true, true, "the team after a failure and the reset")
end)

test("disabling the mod clears the team and every crate, and the disable handler is chained", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [ESTIMATE] = true } })
    local stored = new_crate("stored", true)
    local placed = new_crate("placed")

    harness.show(stored)
    harness.husk_init(placed)
    harness.scan(1)

    harness.mod.on_disabled("reason")
    assert_team(harness, false, false, "the team after the mod was disabled")
    assert_crate(harness, stored, nil, nil, "a stored crate after the mod was disabled")
    assert_crate(harness, placed, nil, nil, "an estimated crate after the mod was disabled")
    assert_equal(0, harness.crate_count(), "crates known after the mod was disabled")
    assert_equal(1, #harness.previous_on_disabled, "calls of the previous disable handler")
    assert_equal("reason", harness.previous_on_disabled[1][1], "the previous handler's argument")
end)

test("without earlier DMF handlers a change of the improved crates' settings and disabling the mod still work", function()
    local harness = new_harness({ players = { own_veteran("own") }, previous_handlers = false })
    local stored = new_crate("stored", true)

    harness.show(stored)
    harness.scan(1)
    harness.set(LOOK, "color")
    assert_equal(0, harness.mod._next_scan_t, "the next scan after the look changed")
    assert_look(harness, DEPLOYED_MEDICAL, stored, false, COLORS.improved_medical_crate,
        "a stored crate in the colour look")

    harness.mod.on_disabled()
    assert_team(harness, false, false, "the team after the mod was disabled")
    assert_crate(harness, stored, nil, nil, "a stored crate after the mod was disabled")
end)

test("the estimate hooks the Medical Crate template's husk_init once, through hook_require", function()
    local harness = new_harness()

    assert_equal(1, #harness.hook_requires, "files hooked")
    assert_equal(TEMPLATE_PATH, harness.hook_requires[1].path, "the hooked file")
    assert_equal(1, #harness.hook_safes, "safe hooks")
    assert_true(harness.hook_safes[1].object == harness.template, "the hooked table")
    assert_equal("husk_init", harness.hook_safes[1].method, "the hooked function")

    for _, template in ipairs({ {}, { husk_init = true }, "template" }) do
        local bare = new_harness({ template = template })

        assert_equal(0, #bare.hook_safes, "safe hooks of a template without husk_init")
    end
end)

test("without the template's hook there is no estimate, while the team and the game's own state still work", function()
    local harness = new_harness({ players = { own_veteran("own") }, settings = { [LOOK] = "icon", [ESTIMATE] = true },
        template = false })
    local placed = new_crate("placed")
    local stored = new_crate("stored", true)

    assert_equal(1, #harness.hook_requires, "files hooked")
    assert_equal(0, #harness.hook_safes, "safe hooks")

    harness.husk_init(placed)
    harness.show(placed)
    harness.show(stored)
    harness.scan(1)
    assert_crate(harness, placed, nil, nil, "a crate placed without the hook")
    assert_look(harness, DEPLOYED_MEDICAL, placed, false, nil, "a crate placed without the hook")
    assert_team(harness, true, true, "the team without the hook")
    assert_crate(harness, stored, true, "authoritative", "a stored crate without the hook")
    assert_look(harness, DEPLOYED_MEDICAL, stored, true, nil, "a stored crate without the hook")
end)

test("debug mode writes each team change once and one line per crate state, and nothing without it", function()
    local function run(settings)
        local remote = new_player("remote", { husk = true, keywords = { AMMO_KEYWORD } })
        local harness = new_harness({ players = { new_player("own"), remote }, settings = settings })
        local stored = new_crate("stored", true)

        harness.scan(1)
        harness.scan(1.25)
        remote.talent._buff_template_tiers[TALENT_TEMPLATE] = 1
        harness.scan(1.5)
        harness.scan(1.75)
        remote.buff._keywords[AMMO_KEYWORD] = nil
        harness.scan(1.8, false)

        harness.show(stored)
        harness.scan(2)
        harness.scan(2.25)
        stored.proximity._job_logic._players_have_improved_keyword = false
        harness.scan(2.5)

        remote.buff._keywords[AMMO_KEYWORD] = true
        harness.husk_init(new_crate("placed"))
        harness.unit_spawner._is_hot_join_sync_complete = false
        harness.husk_init(new_crate("late"))

        return harness
    end

    local harness = run({ debug_mode = true })
    local expected = {
        "[Radar] improved deployables team | ammo=true medical=false units=2",
        "[Radar] improved deployables team | ammo=true medical=true units=2",
        "[Radar] improved deployables team | ammo=false medical=false units=2",
        "[Radar] improved medical crate | source=authoritative improved=true unit=stored",
        "[Radar] improved medical crate | source=authoritative improved=false unit=stored",
        "[Radar] improved medical crate | source=estimated improved=true unit=placed",
        "[Radar] improved medical crate | source=unknown reason=hot_join_sync unit=late",
    }

    for i = 1, math.max(#expected, #harness.lines) do
        assert_equal(expected[i], harness.lines[i], "debug line " .. i)
    end

    assert_equal(0, #run({}).lines, "lines without debug mode")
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
