-- Who tagged a unit, from the game's smart tag system to the tagged-only filters.
-- Installs the real runtime helpers, players and tracking modules into a fake shared environment
-- with a fake smart tag system shaped like the game's since 1.14, where a unit keeps the ids of its
-- tags in the order they were placed, an enemy up to four, and the system names each tag's tagger
-- by id until the tagger's unit is gone. An untagged, unknown or dead unit and a missing system
-- give no slot; one tag gives its tagger's slot; of several the earliest that still has a tagger
-- decides; nothing the system returns or raises escapes; the single tag of game versions before
-- 1.14 is read only without the tag list; a lookup creates no garbage; and, through the real
-- collection, "Tagged enemies only" and "Tagged items only" keep a far tagged target at the
-- radar's edge and leave an untagged one out.

local HELPERS_PATH = "Radar/scripts/mods/Radar/Radar_runtime_helpers.lua"
local PLAYERS_PATH = "Radar/scripts/mods/Radar/Radar_players.lua"
local TRACKING_PATH = "Radar/scripts/mods/Radar/Radar_tracking.lua"
local RANGE = 40
local GUNNER = "enemy_renegade_gunner"
local AMMO = "pickup_ammo_small"

-- The game runs LuaJIT with the JIT compiler off. Off here as well, so the test that counts what
-- a lookup creates does not count compiled traces.
if jit then
    jit.off()
end

table.clear = table.clear or function(t)
    for key in pairs(t) do
        t[key] = nil
    end
end

local function assert_true(value, message)
    if value ~= true then
        error(message or "expected true", 2)
    end
end

local function assert_nil(value, message)
    if value ~= nil then
        error((message or "expected nil") .. ": got " .. tostring(value), 2)
    end
end

local function assert_equal(expected, actual, message)
    if expected ~= actual then
        error((message or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function named_upvalue(fn, expected_name)
    for index = 1, 255 do
        local name, value = debug.getupvalue(fn, index)

        if name == nil then
            error("missing upvalue `" .. expected_name .. "`", 2)
        end

        if name == expected_name then
            return value
        end
    end
end

local function install(path, env)
    local chunk, load_error = loadfile(path)

    assert(chunk, load_error)
    chunk()(env)
end

local function noop()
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

local function new_player(slot)
    local player = {}

    function player:slot()
        return slot
    end

    return player
end

--- A smart tag of a player, as the game's `SmartTag` names its tagger.
local function new_tag(player)
    local tag = { _tagger_player = player }

    function tag:tagger_player()
        return self._tagger_player
    end

    return tag
end

--- A smart tag system shaped like the game's since 1.14, counting the reads of a unit's tag ids.
local function new_smart_tag_system()
    local system = { _all_tags = {}, _unit_extension_data = {}, tag_id_reads = 0 }

    function system:unit_tag_ids(unit)
        self.tag_id_reads = self.tag_id_reads + 1

        local extension = self._unit_extension_data[unit]

        return extension and extension:tag_ids()
    end

    function system:tagger_player_by_tag_id(tag_id)
        local tag = self._all_tags[tag_id]

        if not tag then
            return
        end

        return tag:tagger_player()
    end

    return system
end

--- A smart tag system shaped like the game's before 1.14, with one tag per unit.
local function new_single_tag_system()
    local system = { tag_by_unit = {} }

    function system:unit_tag(unit)
        return self.tag_by_unit[unit]
    end

    return system
end

local function new_harness()
    local captured = {}
    local alive = {}
    local systems = {}
    local settings = {
        enable_radar = true,
        debug_mode = false,
        debug_profiling = false,
        radar_style = "square",
        radar_range = RANGE,
        max_radar_markers = 64,
        overview_zoom_in_key = { "wheel_down" },
        overview_zoom_out_key = { "wheel_up" },
        radar_zoom_modifier_key = {},
    }
    local mod = {
        _tracked_units = {},
        _tracked_points = {},
    }

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:set(setting_id, value)
        settings[setting_id] = value
    end

    function mod:get_target_render_layer()
        return 0
    end

    function mod:get_target_selection_priority()
        return 0
    end

    function mod:hook_safe(class_or_name, method_name, callback)
        if class_or_name == "StateGameplay" and method_name == "update" then
            captured.state_gameplay_update = callback
        end
    end

    mod.hook = noop
    mod.register_hud_element = noop
    mod.info = noop
    mod.error = noop
    mod.notify = noop

    local env = {
        mod = mod,
        ALIVE = alive,
        POSITION_LOOKUP = {},
        SCAN_INTERVAL = 0.25,
        KIND_TO_SETTING = {},
        RESPAWN_MARKER_KINDS = {},
        SAFEROUTE_MARKER_KINDS = {},
        ENEMY_RADAR_DEFINITION_BY_KIND = {},
        NEARBY_HIGHLIGHT_SETTING_BY_GROUP = {},
        CLASS = { InputService = {} },
        CompanionServoSkullSettings = { STATES = {} },
        Managers = {
            state = {
                extension = {
                    system = function(_, system_name)
                        return systems[system_name]
                    end,
                },
            },
        },
    }

    -- Shared functions from modules this harness does not install only need to exist.
    setmetatable(env, {
        __index = function(_, key)
            local value = _G[key]

            if value ~= nil then
                return value
            end

            if type(key) == "string" and key:sub(1, 1) == "_" then
                return noop
            end

            return nil
        end,
    })

    install(HELPERS_PATH, env)
    install(PLAYERS_PATH, env)
    install(TRACKING_PATH, env)

    local player_unit = { position = { x = 0, y = 0, z = 0 } }
    local radar_player = {
        unit = player_unit,
        position = player_unit.position,
        mode = "local",
        usable = true,
        reason = "ok",
        revision = 1,
    }

    alive[player_unit] = true

    -- What the scans around the collection would decide; every kind is enabled and every unit
    -- still alive is trackable.
    env._radar_player = function()
        return radar_player
    end
    env._safe_unit_position = function(unit)
        return type(unit) == "table" and unit.position or nil
    end
    env._is_trackable_unit_alive = function(unit)
        return alive[unit] == true
    end
    env._kind_enabled = function()
        return true
    end
    env._mastiff_disabled_enemy_units = function()
        return {}
    end
    env._cluster_expedition_loot_targets = function(targets)
        return targets
    end

    local update_internal = named_upvalue(captured.state_gameplay_update, "_update_internal")
    local collect_radar_targets = named_upvalue(update_internal, "_collect_radar_targets")
    local smart_tag_system = new_smart_tag_system()
    local harness = {
        env = env,
        mod = mod,
        alive = alive,
        systems = systems,
        smart_tag_system = smart_tag_system,
        next_tag_id = 0,
    }

    systems.smart_tag_system = smart_tag_system

    --- Makes a live unit `x` metres east of the Radar player that the game can tag, with no tag yet.
    function harness:unit(x)
        local unit = { position = { x = x or 5, y = 0, z = 0 } }
        local extension = { _tag_ids = {} }

        function extension:tag_ids()
            return self._tag_ids
        end

        alive[unit] = true
        smart_tag_system._unit_extension_data[unit] = extension

        return unit
    end

    --- Places a tag of `player` on a unit, after the tags already on it, and returns its id.
    function harness:tag(unit, player)
        local tag_ids = smart_tag_system._unit_extension_data[unit]._tag_ids

        self.next_tag_id = self.next_tag_id + 1
        smart_tag_system._all_tags[self.next_tag_id] = new_tag(player)
        tag_ids[#tag_ids + 1] = self.next_tag_id

        return self.next_tag_id
    end

    --- Removes a tag from a unit, as the game does when it is cancelled or expires.
    function harness:untag(unit, tag_id)
        local tag_ids = smart_tag_system._unit_extension_data[unit]._tag_ids

        smart_tag_system._all_tags[tag_id] = nil

        for i = #tag_ids, 1, -1 do
            if tag_ids[i] == tag_id then
                table.remove(tag_ids, i)
            end
        end
    end

    --- Forgets a tag's tagger, as the game does once the tagger's unit is gone.
    function harness:forget_tagger(tag_id)
        smart_tag_system._all_tags[tag_id]._tagger_player = nil
    end

    function harness:slot(unit)
        return env._marked_by_player_slot_for_unit(unit)
    end

    --- Tracks a unit as a radar target of a kind with the slot that tagged it, as the scans do.
    function harness:track(unit, kind, source)
        mod._tracked_units[unit] = {
            kind = kind,
            source = source,
            position = unit.position,
            meta = { marked_by_player_slot = self:slot(unit) },
            last_seen_t = 0,
        }
    end

    --- Builds the radar targets and returns them by unit.
    function harness:collect()
        local targets = collect_radar_targets()
        local by_unit = {}

        for i = 1, #targets do
            by_unit[targets[i].unit] = targets[i]
        end

        return by_unit
    end

    return harness
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

test("an untagged, unknown or dead unit and a missing smart tag system give no slot", function()
    local harness = new_harness()
    local system = harness.smart_tag_system
    local unit = harness:unit()
    local unknown = { position = { x = 1, y = 0, z = 0 } }

    assert_nil(harness:slot(unit), "an untagged unit")

    harness.alive[unknown] = true
    assert_nil(harness:slot(unknown), "a unit the smart tag system keeps no tags for")

    harness:tag(unit, new_player(2))
    harness.alive[unit] = nil

    local reads = system.tag_id_reads

    assert_nil(harness:slot(unit), "a dead unit")
    assert_equal(reads, system.tag_id_reads, "a dead unit's tags were read")

    harness.alive[unit] = true
    harness.systems.smart_tag_system = nil
    assert_nil(harness:slot(unit), "without a smart tag system")

    harness.systems.smart_tag_system = {}
    assert_nil(harness:slot(unit), "a smart tag system without either query")
end)

test("one tag gives its tagger's slot", function()
    local harness = new_harness()
    local unit = harness:unit()

    harness:tag(unit, new_player(3))
    assert_equal(3, harness:slot(unit), "the tagger's slot")
end)

test("of several tags the earliest decides, while teammates add theirs and until it goes", function()
    local harness = new_harness()
    local unit = harness:unit()
    local first = harness:tag(unit, new_player(2))

    harness:tag(unit, new_player(4))
    assert_equal(2, harness:slot(unit), "a second tag took over")

    harness:tag(unit, new_player(1))
    harness:tag(unit, new_player(3))
    assert_equal(2, harness:slot(unit), "four tags, the most an enemy carries")

    harness:untag(unit, first)
    assert_equal(4, harness:slot(unit), "the next tag did not take over from a removed one")
end)

test("a tag whose tagger is gone is passed over, and alone leaves the unit untagged", function()
    local harness = new_harness()
    local unit = harness:unit()
    local orphan = harness:tag(unit, new_player(2))

    harness:tag(unit, new_player(3))
    harness:forget_tagger(orphan)
    assert_equal(3, harness:slot(unit), "the tag after one without a tagger")

    local alone = harness:unit()

    harness:forget_tagger(harness:tag(alone, new_player(1)))
    assert_nil(harness:slot(alone), "a unit whose only tag lost its tagger")
end)

test("nothing the smart tag system returns or raises escapes the lookup", function()
    local harness = new_harness()
    local system = harness.smart_tag_system
    local unit = harness:unit()
    local raising_player = {
        slot = function()
            error("no slot")
        end,
    }

    harness:tag(unit, raising_player)
    harness:tag(unit, new_player(nil))
    harness:tag(unit, new_player(1))
    assert_equal(1, harness:slot(unit), "the tag after taggers without a slot")

    local stale = harness:unit()

    system._unit_extension_data[stale]._tag_ids[1] = 999
    harness:tag(stale, new_player(2))
    assert_equal(2, harness:slot(stale), "the tag after an id the system no longer knows")

    local unit_tag_ids = system.unit_tag_ids

    system.unit_tag_ids = function()
        error("no tag ids")
    end
    assert_nil(harness:slot(unit), "a raising tag id list")

    system.unit_tag_ids = function()
        return 1
    end
    assert_nil(harness:slot(unit), "a tag id list that is no table")

    system.unit_tag_ids = unit_tag_ids
    system.tagger_player_by_tag_id = function()
        error("no tagger")
    end
    assert_nil(harness:slot(unit), "a raising tagger query")

    system.tagger_player_by_tag_id = nil
    assert_nil(harness:slot(unit), "without a tagger query")
end)

test("before 1.14 the unit's single tag decides, and only without the tag id list", function()
    local harness = new_harness()
    local unit = harness:unit()
    local single = new_single_tag_system()

    harness.systems.smart_tag_system = single
    assert_nil(harness:slot(unit), "an untagged unit")

    single.tag_by_unit[unit] = new_tag(new_player(4))
    assert_equal(4, harness:slot(unit), "the single tag's tagger")

    single.tag_by_unit[unit] = new_tag(nil)
    assert_nil(harness:slot(unit), "a single tag without a tagger")

    local system = harness.smart_tag_system
    local single_tag_calls = 0

    system.unit_tag = function()
        single_tag_calls = single_tag_calls + 1
    end
    harness.systems.smart_tag_system = system
    harness:tag(unit, new_player(3))
    assert_equal(3, harness:slot(unit), "the tag id list")
    assert_equal(0, single_tag_calls, "the single tag query was called beside the tag id list")
end)

test("a lookup creates no garbage", function()
    local harness = new_harness()
    local untagged = harness:unit()
    local tagged = harness:unit()
    local orphaned = harness:unit()

    harness:tag(tagged, new_player(2))
    harness:forget_tagger(harness:tag(orphaned, new_player(1)))
    harness:tag(orphaned, new_player(3))

    assert_equal(0, created_kilobytes(1000, function()
        harness:slot(untagged)
        harness:slot(tagged)
        harness:slot(orphaned)
    end), "kilobytes 3000 lookups created")
end)

test("tagged only, a far tagged target stays at the radar's edge and an untagged one is left out", function()
    local harness = new_harness()
    local mod = harness.mod
    local tagged_enemy = harness:unit(RANGE + 60)
    local untagged_enemy = harness:unit(5)
    local tagged_item = harness:unit(RANGE + 30)
    local untagged_item = harness:unit(3)

    harness:tag(tagged_enemy, new_player(2))
    harness:tag(tagged_enemy, new_player(4))
    harness:tag(tagged_item, new_player(1))
    harness:track(tagged_enemy, GUNNER, "unit_data_system")
    harness:track(untagged_enemy, GUNNER, "unit_data_system")
    harness:track(tagged_item, AMMO, "interactee_system")
    harness:track(untagged_item, AMMO, "interactee_system")

    mod:set("show_only_tagged_enemies", true)
    mod:set("show_only_tagged_items", true)

    local by_unit = harness:collect()

    assert_true(by_unit[tagged_enemy] ~= nil, "a tagged enemy beyond the range left the radar")
    assert_equal(true, by_unit[tagged_enemy].ignore_radar_range, "a tagged enemy is not kept at the edge")
    assert_nil(by_unit[untagged_enemy], "an untagged enemy is shown")
    assert_true(by_unit[tagged_item] ~= nil, "a tagged item beyond the range left the radar")
    assert_equal(true, by_unit[tagged_item].ignore_radar_range, "a tagged item is not kept at the edge")
    assert_nil(by_unit[untagged_item], "an untagged item is shown")

    mod:set("show_only_tagged_enemies", false)
    mod:set("show_only_tagged_items", false)
    by_unit = harness:collect()

    assert_true(by_unit[untagged_enemy] ~= nil and by_unit[untagged_item] ~= nil,
        "an untagged target is left out with both filters off")
end)

-- In game, turning Tagged items only off changed nothing for a tagged pickup: it stayed at the
-- radar's edge and highlighted behind walls, as if the filter were still on.
test("a tag keeps its target at the edge and highlighted behind walls only while its filter is on", function()
    local harness = new_harness()
    local mod = harness.mod
    local tagged_enemy = harness:unit(RANGE + 60)
    local far_tagged_item = harness:unit(RANGE + 30)
    local near_tagged_item = harness:unit(3)

    harness:tag(tagged_enemy, new_player(2))
    harness:tag(far_tagged_item, new_player(1))
    harness:tag(near_tagged_item, new_player(3))
    harness:track(tagged_enemy, GUNNER, "unit_data_system")
    harness:track(far_tagged_item, AMMO, "interactee_system")
    harness:track(near_tagged_item, AMMO, "interactee_system")

    mod:set("show_only_tagged_enemies", false)
    mod:set("show_only_tagged_items", false)

    local by_unit = harness:collect()

    assert_nil(by_unit[tagged_enemy], "a far tagged enemy stayed at the edge with its filter off")
    assert_nil(by_unit[far_tagged_item], "a far tagged item stayed at the edge with its filter off")
    assert_equal(false, by_unit[near_tagged_item].tag_exempt,
        "a tagged item is highlighted behind walls with its filter off")

    mod:set("show_only_tagged_items", true)
    by_unit = harness:collect()

    assert_equal(true, by_unit[far_tagged_item] and by_unit[far_tagged_item].ignore_radar_range,
        "turning the filter on did not keep the far tagged item at the edge")
    assert_equal(true, by_unit[near_tagged_item].tag_exempt,
        "turning the filter on did not highlight the tagged item behind walls")
    assert_nil(by_unit[tagged_enemy], "the item filter kept a tagged enemy at the edge")

    mod:set("show_only_tagged_items", false)
    by_unit = harness:collect()

    assert_nil(by_unit[far_tagged_item], "turning the filter off left the far tagged item at the edge")
    assert_equal(false, by_unit[near_tagged_item].tag_exempt,
        "turning the filter off left the tagged item highlighted behind walls")
end)

-- A deployed Medical Crate is found through the smart tag system, which once counted as a tag in
-- itself: every crate passed Tagged items only and stayed at the edge until it was gone.
test("a deployed crate counts as tagged only while a player has tagged it", function()
    local harness = new_harness()
    local mod = harness.mod
    local crate = harness:unit(RANGE + 20)
    local near_crate = harness:unit(5)

    for _, unit in ipairs({ crate, near_crate }) do
        mod._tracked_units[unit] = {
            kind = "medical_crate_deployable",
            source = "smart_tag_system",
            position = unit.position,
            meta = { smart_tag_target_type = "medical_crate_deployable" },
            last_seen_t = 0,
        }
    end

    mod:set("show_only_tagged_items", false)

    local near_target = harness:collect()[near_crate]

    assert_true(near_target ~= nil and not near_target.ignore_radar_range and not near_target.tag_exempt,
        "an untagged deployed crate is not shown like any item with the filter off")

    mod:set("show_only_tagged_items", true)

    local by_unit = harness:collect()

    assert_nil(by_unit[near_crate], "an untagged deployed crate inside the range passed Tagged items only")
    assert_nil(by_unit[crate], "an untagged deployed crate passed Tagged items only")

    harness:tag(crate, new_player(2))
    harness:track(crate, "medical_crate_deployable", "smart_tag_system")

    local target = harness:collect()[crate]

    assert_equal(true, target and target.ignore_radar_range, "a tagged deployed crate is not kept at the edge")
    assert_equal(true, target.tag_exempt, "a tagged deployed crate is not highlighted behind walls")
end)

-- No tag filter covers the Expedition's loot converter, which a player can tag as an
-- interactable, nor a point of interest marked on the Expedition map; their mark keeps them at
-- the edge whatever the filters say, as before.
test("a mark on a kind no tag filter covers keeps it at the edge with both filters off", function()
    local harness = new_harness()
    local mod = harness.mod
    local converter = harness:unit(RANGE + 25)

    -- As the Expedition module answers it.
    harness.env._is_expedition_marker_kind = function(kind)
        return kind == "expedition_loot_converter"
    end
    harness:tag(converter, new_player(2))
    harness:track(converter, "expedition_loot_converter", "interactee_system")
    mod:set("show_only_tagged_enemies", false)
    mod:set("show_only_tagged_items", false)

    local target = harness:collect()[converter]

    assert_equal(true, target and target.ignore_radar_range, "a tagged loot converter left the radar's edge")
    assert_equal(false, target.tag_exempt, "a mark no filter covers shows its target through walls")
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

io.write(tostring(#tests), " tests passed\n")
