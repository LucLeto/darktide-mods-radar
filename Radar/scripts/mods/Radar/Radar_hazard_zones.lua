--- Hazard zones on the radar; Twins' mines, Voltaic Storm strikes, Dust Vortices, barrel blasts, Rodin Karnak's rings.
-- Each of these hazards hurts, throws or slows a player within a circle around a point. This
-- module finds them and keeps one zone per hazard, with its centre, its radii and its timings;
-- `ui/Radar_hazard_patch_renderer.lua` draws every zone as filled discs and outlines on the radar
-- floor, cut to the radar's shape, with an icon in its middle.
--
-- A Karnak Twins' mine is a projectile. It arms a few seconds after it lands, then waits for a
-- player within its trigger radius and blasts a short fuse later. A client holds only the mine's
-- effect extension, which keeps nothing of either step, so one hook on the projectile effects
-- records a mine's impact and fuse as the game plays them, on the host and on a client alike. On
-- the host the mine's own damage extension then gives the exact arming and fuse times. Radii and
-- times come from the mine's projectile template.
--
-- A Voltaic Storm strike is an entry of one of the Expedition's environmental modifiers, events
-- every machine runs from the same seed. Only the strikes the game warns of with its own decal are
-- drawn, from the moment the decal shows until the bolt lands, with the decal's radius from the
-- event's settings.
--
-- A Dust Vortex is a minion whose vortex extension, on the host and on a client, keeps its
-- position, its grab and pull radii, its height and whether it is active; its slow radius is in
-- its template.
--
-- A barrel's state and content are kept by its hazard prop extension on every machine. Its blast
-- radius is the radius of the game's explosion template for its content. Its fuse runs on the host
-- only, so a client counts it from the moment it sees the barrel triggered. A barrel's marker
-- reads the end of that fuse through `_hazard_barrel_fuse_end_t`, and its outline flashes over the
-- fuse with the marker, as a mine's does over its own. The blast outline belongs to the
-- marker; each barrel kind has its own blast zone option under its marker option, and an outline
-- that option wants is drawn only while the barrel's marker is on the radar. Tracking hands over
-- the targets of each collection through `_sync_hazard_barrel_outlines`, so whatever leaves a
-- barrel's marker out, the radar range, the marker filters or the marker limit, leaves its
-- outline out too.
--
-- Rodin Karnak, Prophet of Decay, the boss of Spillway, dances on four rings around the middle of
-- his arena. In each wave of his dance one ring is safe, and a few seconds later the floor burns
-- everywhere else; the middle burns for the whole dance. The host runs the dance and syncs which
-- ring is safe, where the middle is, whether the rings burn and whether the dance ends as fields
-- of the boss's game object, which this module reads like the game's own ring effect does. The
-- radii and the times are in his action data.
--
-- A blast and a vortex's pull reach only so far up and down. The game finds the players a blast can
-- hit by their feet, within its radius and 1 m more, before it checks their hips, and a mine blasts
-- half a metre above where it lies. A vortex pulls in and grabs a player whose feet lie from half
-- its height below it to its height above it. So every zone carries how far its centre may lie above
-- and below a player's feet while it may still reach them, and the renderer draws it in full within
-- that span.
--
-- The scan reads plain fields on every radar scan, the mines and the barrels on the droppable tick
-- only, and creates a table only for a hazard it sees for the first time.
--
-- Installer module, installed with the feature modules into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_scan_hazard_zones`, `_reset_hazard_zone_state`,
-- `_hazard_barrel_fuse_end_t` and `_sync_hazard_barrel_outlines`, the `mod` method
-- `get_hazard_zones` for the patch renderer, the hook on `ProjectileFxExtension.start_fx`, and
-- chains `mod.on_disabled`. Relies on `_safe_extension_system`, `_safe_unit_alive`,
-- `_safe_unit_position`, `_safe_gameplay_time`, `_safe_game_mode`, `_safe_game_mode_name`,
-- `_safe_unit_data_breed_name`, `_safe_unit_game_object_field` and `_vector3_components` from
-- `Radar_runtime_helpers.lua` and on `_hazard_prop_position` from `Radar_pickups.lua`.
-- module: Radar_hazard_zones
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
    local math_huge = math.huge
    local string_format = string.format

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- Zone kinds; the index a zone carries, which the patch renderer turns into its shapes, icon and colour.
    -- A barrel whose content is not known yet, or holds no blast, carries `KIND_NO_BLAST` and is
    -- never handed to the renderer.
    local KIND_NO_BLAST = 0
    local KIND_MINE = 1
    local KIND_STRIKE = 2
    local KIND_VORTEX = 3
    local KIND_EXPLOSIVE_BARREL = 4
    local KIND_FIRE_BARREL = 5
    local KIND_DANCE = 6
    local KIND_NAMES = { "mine", "strike", "vortex", "explosive_barrel", "fire_barrel", "dance" }

    --- The projectile templates of the Karnak Twins' mines; the Twins' own and the same mine a Havoc mutator drops.
    local MINE_TEMPLATES = {
        twin_grenade = true,
        mutator_pestilent_bauble_projectile = true,
    }

    --- The game's values of 1.13.4, used where a template cannot be read.
    -- A mine triggers for a player whose feet come within 2 m and 1 m more, arms 3 s after its first
    -- impact, blasts 1 s after its trigger and hurts within 3 m. A strike hurts within 5 m. A vortex
    -- grabs within 3 m, pulls within 8 m, slows within 14 m and is 13 m tall. An explosive barrel
    -- blasts within 6 m, a fire barrel 5 m.
    local DEFAULT_MINE_TRIGGER_RADIUS = 2
    local DEFAULT_MINE_BLAST_RADIUS = 3
    local DEFAULT_MINE_ARM_TIME = 3
    local DEFAULT_MINE_FUSE_TIME = 1
    local DEFAULT_STRIKE_RADIUS = 5
    local DEFAULT_VORTEX_GRAB_RADIUS = 3
    local DEFAULT_VORTEX_PULL_RADIUS = 8
    local DEFAULT_VORTEX_SLOW_RADIUS = 14
    local DEFAULT_VORTEX_HEIGHT = 13
    local DEFAULT_EXPLOSIVE_BARREL_RADIUS = 6
    local DEFAULT_FIRE_BARREL_RADIUS = 5

    --- How far past its radius a blast may reach a player's feet, and how high above where it lies a mine blasts.
    -- The game finds the players a blast can hit by their feet, within its radius and 1 m more, the
    -- broadphase radius of a player, and then hurts those whose hips lie within the radius and half a
    -- metre more. A hit needs both, so the first bounds the reach above and below in every pose, also
    -- below a player hanging from a ledge, whose unit the game keeps at the hands. A mine's template
    -- keeps its height as `explosion_z_offset`, half a metre in 1.13.4.
    local BLAST_REACH = 1
    local DEFAULT_MINE_BLAST_HEIGHT = 0.5

    --- The rings of Rodin Karnak's dance in Spillway, of 1.14.0; the edges of the four rings, each
    -- ring from one edge to the next, measured from the dance's centre. Within the first edge the
    -- floor burns for the whole dance.
    local DEFAULT_DANCE_RING_EDGES = { 3, 8, 13.5, 19, 24.5 }

    --- Seconds from the start of a dance wave to its first burn, and to its end; the game's `delay`
    -- plus the damage timing and the length of the boss's `tap_floor` animation, in 1.14.0.
    local DEFAULT_DANCE_BURN_TIME = 4.8333
    local DEFAULT_DANCE_WAVE_TIME = 8

    --- Seconds before its first burn the game's burn flag is trusted in a wave, and seconds past its
    -- end a wave is kept while no new one starts. The flag can stay on from the end of an earlier
    -- dance, and a dance whose end is not seen leaves with its last wave.
    local DANCE_BURN_GUARD = 0.5
    local DANCE_WAVE_GRACE = 2

    --- Seconds without a read after which a change of the safe ring is not taken as a wave's start.
    -- Radar does not scan while its player is dead or captured or the radar is switched off, and
    -- a wave whose start fell in such a pause would be timed from its late sight.
    local DANCE_READ_GAP = 1

    --- The boss whose dance is drawn, the synced fields of its game object, and where the game keeps its dance.
    -- `safe_zone` is the safe ring's number, written at the start of each wave and never the number
    -- it held before; `center_position` the dance's centre, written once when the boss spawns;
    -- `should_play_damage_vfx` whether the rings burn and `dance_is_stopping` whether a dance ends.
    local DANCE_BREED_NAME = "renegade_wizard"
    local DANCE_FIELD_SAFE_RING = "safe_zone"
    local DANCE_FIELD_CENTER = "center_position"
    local DANCE_FIELD_BURNING = "should_play_damage_vfx"
    local DANCE_FIELD_STOPPING = "dance_is_stopping"
    local DANCE_ACTIONS_PATH = "scripts/settings/breed/breed_actions/renegade/renegade_wizard_actions"

    --- Seconds from a barrel's trigger to its blast; the game keeps the value in a local of the barrel's extension.
    local BARREL_FUSE_TIME = 3

    --- Seconds a mine stays drawn past the end of its fuse, so a client's late count never hides it before it blasts.
    local MINE_BLAST_GRACE = 0.25

    --- The extension systems read, and the game module with the barrels' explosion templates.
    local PROJECTILE_DAMAGE_SYSTEM_NAME = "projectile_damage_system"
    local VORTEX_SYSTEM_NAME = "minion_vortex_system"
    local HAZARD_PROP_SYSTEM_NAME = "hazard_prop_system"
    local BOSS_SYSTEM_NAME = "boss_system"
    local HAZARD_PROP_SETTINGS_PATH = "scripts/settings/hazard_prop/hazard_prop_settings"

    --- The marker kind and the blast zone option of each barrel kind, and the option's values for
    -- no outline and for one around every barrel. Every other value, the default among them, wants
    -- the outline while a barrel's fuse runs.
    local EXPLOSIVE_BARREL_MARKER_KIND = "hazard_explosive_barrel"
    local FIRE_BARREL_MARKER_KIND = "hazard_fire_barrel"
    local EXPLOSIVE_BLAST_SETTING_ID = "explosive_barrel_blast_zone"
    local FIRE_BLAST_SETTING_ID = "fire_barrel_blast_zone"
    local BARREL_OUTLINE_OFF = "off"
    local BARREL_OUTLINE_ALWAYS = "always"

    --- Seconds the scan rests after a failure before it tries again.
    local SCAN_FAILURE_COOLDOWN = 5

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- The zones handed to the renderer, in the order they appeared, the order they are drawn in.
    -- A zone is `{ id, kind, x, y, z, fill_radius, ring_radius, faint_ring_radius, outer_radius,
    -- core_radius, reach_radius, reach_above, reach_below, show_t, end_t, faint_until_t, grow,
    -- duration, flash_end_t, burning, visible, listed, pass, unit, extension, entry, damage,
    -- impact_t, fuse_t, arm_time, readable, wanted, on_radar, safe_ring, wave_t, read_t }`. A zone is drawn
    -- while `visible` and from `show_t` until `end_t`, in the faint look before `faint_until_t`,
    -- with a fill that grows over `duration` seconds until `end_t` when `grow` is set, and with an
    -- outline and an icon that flash over `duration` seconds until `flash_end_t`, the end of a
    -- mine's or a barrel's fuse or of a dance wave's warning, false while none runs. A zone's
    -- `reach_above` and `reach_below` say how far its centre may lie above and below a player's
    -- feet while it may still reach them, a blast or a vortex's pull. A dance burns everywhere but
    -- its safe ring, from `fill_radius` to `ring_radius`, out to `outer_radius`, the rest of it
    -- only while `burning`, and within `core_radius` all along. A barrel's zone is visible while
    -- its blast zone option wants its outline (`wanted`) and its marker was among the targets of
    -- the last collection (`on_radar`, that collection's number). The fields from `listed` on
    -- belong to this module. `_visible_count` counts the visible zones.
    local _zones = {}
    local _zone_count = 0
    local _visible_count = 0
    local _next_id = 1

    --- The zone of each hazard by what the game keeps it as; a mine by its unit, a strike by its
    -- event entry, a vortex by its unit and every hazard prop by its unit, the props without a
    -- blast too. `_barrel_count` counts the hazard props.
    local _mine_by_unit = {}
    local _strike_by_entry = {}
    local _vortex_by_unit = {}
    local _barrel_by_unit = {}
    local _barrel_count = 0

    --- The dance zone of each Rodin Karnak by his unit, and for every boss extension whether its unit is him.
    local _dance_by_unit = {}
    local _dancer_by_boss = {}

    --- The edges of the dance's rings, read once per mission; see `DEFAULT_DANCE_RING_EDGES`.
    local _dance_rings = nil

    --- The number of the last target collection tracking handed over; see `_sync_hazard_barrel_outlines`.
    local _radar_collection = 0

    --- The number of the running scan, which every zone seen in it carries as `pass`.
    local _pass = 0

    --- The game mode's environmental modifier handler the strikes are read from; nil until known, false
    -- outside an Expedition.
    local _modifiers_handler = nil

    --- The blast radii of an explosive and of a fire barrel, read once per mission.
    local _barrel_radii = nil

    --- Failure and debug log state; the time the scan may run again and the last failure written.
    local _retry_t = 0
    local _last_logged_failure = nil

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
        mod:info(string_format("[Radar] hazard zone %s failed | %s", what, tostring(failure)))
    end

    --- Returns a value when it is a positive finite number, otherwise the fallback.
    -- param: value value read from the game
    -- number: fallback the game's value of 1.13.4
    -- treturn: number
    local function _positive(value, fallback)
        if type(value) == "number" and value > 0 and value < math_huge then
            return value
        end

        return fallback
    end

    --- Returns a value when it is a finite number, otherwise the fallback.
    -- param: value value read from the game
    -- number: fallback value used instead
    -- treturn: number
    local function _finite(value, fallback)
        if type(value) == "number" and value == value and value > -math_huge and value < math_huge then
            return value
        end

        return fallback
    end

    --- Returns whether three values are finite numbers.
    -- treturn: bool
    local function _finite_point(x, y, z)
        return type(x) == "number" and x == x and x > -math_huge and x < math_huge
            and type(y) == "number" and y == y and y > -math_huge and y < math_huge
            and type(z) == "number" and z == z and z > -math_huge and z < math_huge
    end

    --- Returns a new zone of a kind, with every field the module and the renderer read.
    -- int: kind zone kind
    -- treturn: tab zone
    local function _new_zone(kind)
        local id = _next_id

        _next_id = id + 1

        return {
            id = id,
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
            reach_above = 0,
            reach_below = 0,
            show_t = -math_huge,
            end_t = math_huge,
            faint_until_t = -math_huge,
            grow = false,
            duration = 0,
            flash_end_t = false,
            burning = false,
            visible = false,
            listed = false,
            pass = 0,
            unit = false,
            extension = false,
            entry = false,
            damage = nil,
            impact_t = false,
            fuse_t = false,
            arm_time = 0,
            readable = false,
            wanted = false,
            on_radar = false,
            safe_ring = false,
            wave_t = false,
            read_t = false,
        }
    end

    --- Sets how far a blast zone's centre may lie above and below a player's feet while its blast may still reach them.
    -- tab: zone blast zone
    -- number: radius blast radius in metres
    -- number: height how far above the zone's centre the blast goes off, in metres
    local function _set_blast_reach(zone, radius, height)
        zone.reach_above = radius + BLAST_REACH - height
        zone.reach_below = radius + BLAST_REACH + height
    end

    --- Appends a zone to the list the renderer is handed, and writes it in debug mode.
    -- tab: zone zone not listed yet
    -- number: now gameplay time
    local function _list_zone(zone, now)
        _zone_count = _zone_count + 1
        _zones[_zone_count] = zone
        zone.listed = true

        if _debug_logs_on() then
            mod:info(string_format(
                "[Radar] hazard zone | id=%d kind=%s x=%.1f y=%.1f z=%.1f fill=%.1f ring=%.1f faint_ring=%.1f t=%.2f",
                zone.id, KIND_NAMES[zone.kind] or tostring(zone.kind), zone.x, zone.y, zone.z, zone.fill_radius,
                zone.ring_radius, zone.faint_ring_radius, now or 0))
        end
    end

    --- Marks a zone for removal from the list at the end of the scan, and writes it in debug mode.
    -- tab: zone listed zone
    -- number: now gameplay time
    local function _unlist_zone(zone, now)
        if not zone.listed then
            return
        end

        zone.listed = false

        if _debug_logs_on() then
            mod:info(string_format("[Radar] hazard zone gone | id=%d kind=%s t=%.2f", zone.id,
                KIND_NAMES[zone.kind] or tostring(zone.kind), now or 0))
        end
    end

    --- Drops every zone and every hazard followed.
    local function _drop_state()
        table_clear(_zones)
        table_clear(_mine_by_unit)
        table_clear(_strike_by_entry)
        table_clear(_vortex_by_unit)
        table_clear(_barrel_by_unit)
        table_clear(_dance_by_unit)
        table_clear(_dancer_by_boss)
        _zone_count = 0
        _visible_count = 0
        _barrel_count = 0
    end

    -- ----------------------------------------------------------------------------
    -- Karnak Twins' mines
    -- ----------------------------------------------------------------------------

    --- Reads a mine's radii and times from its projectile template.
    -- The trigger radius becomes the fill radius and the blast radius of its explosion template
    -- the outline, up to which the renderer fills a mine; the template's arming and fuse times
    -- follow, and the height the mine blasts at gives its blast's reach above and below. A fuse
    -- without that height blasts where the mine lies, as the game does.
    -- tab: mine mine zone
    -- tab: template the mine's projectile template
    local function _apply_mine_template(mine, template)
        local damage = rawget(template, "damage")
        local fuse = type(damage) == "table" and rawget(damage, "fuse") or nil
        local explosion = type(fuse) == "table" and rawget(fuse, "explosion_template") or nil
        local has_fuse = type(fuse) == "table"

        mine.fill_radius = _positive(has_fuse and rawget(fuse, "proximity_radius"), DEFAULT_MINE_TRIGGER_RADIUS)
        mine.ring_radius = _positive(type(explosion) == "table" and rawget(explosion, "radius"),
            DEFAULT_MINE_BLAST_RADIUS)
        mine.arm_time = _positive(has_fuse and rawget(fuse, "arm_time"), DEFAULT_MINE_ARM_TIME)
        mine.duration = _positive(has_fuse and rawget(fuse, "fuse_time"), DEFAULT_MINE_FUSE_TIME)
        mine.reach_radius = mine.ring_radius > mine.fill_radius and mine.ring_radius or mine.fill_radius
        _set_blast_reach(mine, mine.ring_radius,
            has_fuse and _finite(rawget(fuse, "explosion_z_offset"), 0) or DEFAULT_MINE_BLAST_HEIGHT)
    end

    --- Starts a mine's fuse; armed, flashing until the blast and drawn a little past it.
    -- tab: mine mine zone
    -- number: fuse_t gameplay time the fuse started
    local function _start_mine_fuse(mine, fuse_t)
        mine.fuse_t = fuse_t
        mine.faint_until_t = -math_huge
        mine.flash_end_t = fuse_t + mine.duration
        mine.end_t = fuse_t + mine.duration + MINE_BLAST_GRACE
    end

    --- Records a Karnak Twins' mine's impact or fuse when the game plays its effect.
    -- A mine is followed from its first impact, which starts its arming time, and the fuse starts
    -- its flash and the time left until the blast. A mine first seen by its fuse counts as armed.
    -- For each mine the game plays a joining player its fuse if it was set off and then its impact
    -- if it landed, so a mine set off before the join flashes at once and one that lies waiting is
    -- faint for its arming time from the join. Runs inside the game's effect call, so it reads
    -- plain fields and changes nothing of the game.
    -- tab: extension projectile effect extension
    -- string: effect_type `impact` or `fuse`
    local function _record_mine_effect(extension, effect_type)
        local template = rawget(extension, "_projectile_template")
        local template_name = type(template) == "table" and rawget(template, "name") or nil

        if template_name == nil or MINE_TEMPLATES[template_name] == nil then
            return
        end

        local unit = rawget(extension, "_unit")

        if unit == nil then
            return
        end

        local now = _safe_gameplay_time() or 0
        local mine = _mine_by_unit[unit]

        if mine == nil then
            mine = _new_zone(KIND_MINE)
            mine.unit = unit
            _apply_mine_template(mine, template)

            local position = _safe_unit_position(unit)

            if position ~= nil and _finite_point(position.x, position.y, position.z) then
                mine.x = position.x
                mine.y = position.y
                mine.z = position.z
                mine.readable = true
            end

            _mine_by_unit[unit] = mine
            _list_zone(mine, now)
        end

        if effect_type == "impact" then
            if mine.impact_t == false then
                mine.impact_t = now

                if mine.fuse_t == false then
                    mine.faint_until_t = now + mine.arm_time
                end
            end
        elseif mine.fuse_t == false then
            _start_mine_fuse(mine, now)
        end

        if _debug_logs_on() then
            mod:info(string_format("[Radar] hazard zone mine %s | id=%d t=%.2f", effect_type, mine.id, now))
        end
    end

    --- Follows the mines the effect hook recorded; their place, the host's own times and their end.
    -- A mine whose unit is gone leaves. Its place is read until it is armed, by when it has come to
    -- rest, and while it cannot be read. On the host the mine's damage extension says when it arms,
    -- when its fuse started and when it has blasted; a mine that has blasted is drawn no more.
    -- number: now gameplay time
    -- bool: shown whether the mines option is on
    local function _scan_mines(now, shown)
        local zones = _zones
        local script_unit = ScriptUnit
        local has_extension = script_unit and script_unit.has_extension

        for k = 1, _zone_count do
            local mine = zones[k]

            if mine.kind == KIND_MINE and mine.listed then
                local unit = mine.unit

                if not _safe_unit_alive(unit) then
                    if _mine_by_unit[unit] == mine then
                        _mine_by_unit[unit] = nil
                    end

                    _unlist_zone(mine, now)
                else
                    if not mine.readable or now < mine.faint_until_t then
                        local position = _safe_unit_position(unit)

                        if position ~= nil and _finite_point(position.x, position.y, position.z) then
                            mine.x = position.x
                            mine.y = position.y
                            mine.z = position.z
                            mine.readable = true
                        end
                    end

                    local damage = mine.damage

                    if damage == nil then
                        damage = has_extension and has_extension(unit, PROJECTILE_DAMAGE_SYSTEM_NAME) or false
                        mine.damage = damage
                    end

                    if damage then
                        if rawget(damage, "_marked_for_deletion") == true then
                            mine.end_t = now
                        elseif rawget(damage, "_fuse_started") == true then
                            local life_time = rawget(damage, "_life_time")

                            if type(life_time) == "number" then
                                _start_mine_fuse(mine, now - life_time)
                            end
                        elseif rawget(damage, "_proximity_check_started") == true then
                            local arm_t = rawget(damage, "_arm_time")

                            if type(arm_t) == "number" then
                                mine.faint_until_t = arm_t
                            end
                        end
                    end

                    mine.visible = shown and mine.readable
                end
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Voltaic Storm strikes
    -- ----------------------------------------------------------------------------

    --- Returns the Expedition's running environmental modifiers, or nil outside an Expedition.
    -- The game mode's environmental modifier handler is asked for once a mission and kept.
    -- treturn: ?tab the game's list of running environmental modifiers
    local function _expedition_events()
        local handler = _modifiers_handler

        if handler == nil then
            local game_mode_name = _safe_game_mode_name()

            if game_mode_name == nil then
                return nil
            end

            if game_mode_name ~= "expedition" then
                _modifiers_handler = false

                return nil
            end

            local game_mode = _safe_game_mode()
            local get_handler = type(game_mode) == "table" and game_mode.get_environmental_modifiers_handler or nil

            if type(get_handler) ~= "function" then
                return nil
            end

            local ok, value = pcall(get_handler, game_mode)

            if not ok or type(value) ~= "table" then
                return nil
            end

            handler = value
            _modifiers_handler = value
        elseif handler == false then
            return nil
        end

        local events = rawget(handler, "_active_environmental_modifiers")

        return type(events) == "table" and events or nil
    end

    --- Returns the radius of an event's strikes from its settings; the radius of the game's own warning decal.
    -- tab: event running event
    -- treturn: number radius in metres
    local function _event_strike_radius(event)
        local template = rawget(event, "template")
        local settings = type(template) == "table" and rawget(template, "settings") or nil

        return _positive(type(settings) == "table" and rawget(settings, "impact_radius"), DEFAULT_STRIKE_RADIUS)
    end

    --- Starts following one strike the game warns of, at the place its bolt lands.
    -- tab: entry the event's strike entry
    -- number: radius strike radius in metres
    -- number: now gameplay time
    -- treturn: tab strike zone
    local function _new_strike(entry, radius, now)
        local strike = _new_zone(KIND_STRIKE)
        local box = rawget(entry, "hit_position")
        local unbox = box ~= nil and box.unbox or nil

        strike.entry = entry
        strike.fill_radius = radius
        strike.reach_radius = radius
        strike.grow = true
        _set_blast_reach(strike, radius, 0)

        if type(unbox) == "function" then
            local x, y, z = _vector3_components(unbox(box))

            if _finite_point(x, y, z) then
                strike.x = x
                strike.y = y
                strike.z = z
                strike.readable = true
            end
        end

        _strike_by_entry[entry] = strike
        _list_zone(strike, now)

        return strike
    end

    --- Follows the strikes of the running Expedition events that the game warns of.
    -- A strike is drawn from the time its warning starts until its bolt lands, and its fill grows
    -- as the game's decal charges; the share of the wind-up that has passed. Its time left counts
    -- down only once its warning has started. A strike the game no longer lists has landed.
    -- number: now gameplay time
    -- bool: shown whether the Voltaic Storm option is on
    local function _scan_strikes(now, shown)
        if not shown then
            return
        end

        local events = _expedition_events()

        if events == nil then
            return
        end

        local pass = _pass
        local e = 1
        local event = events[1]

        while event ~= nil do
            local data = type(event) == "table" and rawget(event, "data") or nil
            local entries = type(data) == "table" and rawget(data, "dynamic_unit_spawning") or nil

            if type(entries) == "table" then
                local radius = nil
                local s = 1
                local entry = entries[1]

                while entry ~= nil do
                    if type(entry) == "table" and rawget(entry, "deal_damage") then
                        local strike = _strike_by_entry[entry]

                        if strike == nil then
                            radius = radius or _event_strike_radius(event)
                            strike = _new_strike(entry, radius, now)
                        end

                        local start_t = rawget(entry, "start_time")
                        local delay = rawget(entry, "delayed_spawn_time")
                        local wind_up = rawget(entry, "initial_delayed_spawn_time")

                        strike.pass = pass

                        if type(start_t) == "number" and type(delay) == "number" and type(wind_up) == "number"
                            and wind_up > 0 then
                            strike.show_t = start_t
                            strike.end_t = (start_t > now and start_t or now) + (delay > 0 and delay or 0)
                            strike.duration = wind_up
                            strike.visible = strike.readable
                        else
                            strike.visible = false
                        end
                    end

                    s = s + 1
                    entry = entries[s]
                end
            end

            e = e + 1
            event = events[e]
        end
    end

    -- ----------------------------------------------------------------------------
    -- Dust Vortices
    -- ----------------------------------------------------------------------------

    --- Starts following a Dust Vortex with the radii and the height its extension and template hold.
    -- The game pulls in and grabs a player whose feet lie from half the vortex's height below it to
    -- its height above it, so the vortex reaches a player while it lies up to half its height above
    -- their feet and up to its height below them. The scan lists the zone after reading its place, so
    -- its debug line shows where it is; a vortex whose place cannot be read is listed hidden.
    -- param: unit vortex unit
    -- tab: extension vortex extension
    -- treturn: tab vortex zone
    local function _new_vortex(unit, extension)
        local vortex = _new_zone(KIND_VORTEX)
        local template = rawget(extension, "_vortex_template")

        local slow_radius = type(template) == "table" and rawget(template, "movement_speed_debuff_radius") or nil
        local height = _positive(rawget(extension, "_vortex_height"), DEFAULT_VORTEX_HEIGHT)

        vortex.unit = unit
        vortex.extension = extension
        vortex.fill_radius = _positive(rawget(extension, "_inner_radius"), DEFAULT_VORTEX_GRAB_RADIUS)
        vortex.ring_radius = _positive(rawget(extension, "_outer_radius"), DEFAULT_VORTEX_PULL_RADIUS)
        vortex.faint_ring_radius = _positive(slow_radius, DEFAULT_VORTEX_SLOW_RADIUS)
        vortex.reach_radius = vortex.faint_ring_radius
        vortex.reach_above = height * 0.5
        vortex.reach_below = height

        if vortex.ring_radius > vortex.reach_radius then
            vortex.reach_radius = vortex.ring_radius
        end

        _vortex_by_unit[unit] = vortex

        return vortex
    end

    --- Follows every Dust Vortex; where it is and whether it grabs, pulls and slows yet or still.
    -- A vortex is active once its startup has passed and until it dissipates, and drawn faint while
    -- it is not. Its place is the one its effects follow, which the game measures the grab, the pull
    -- and the start of the slow from. The game keeps a slow only while the player stays within the
    -- slow radius of the vortex unit itself, which that place trails by up to about 5 m while the
    -- vortex is active. Once it dissipates, that place stays where it is while the unit may walk on
    -- to the end of its path, so a slow may last farther past it.
    -- number: now gameplay time
    -- bool: shown whether the Dust Vortex option is on
    local function _scan_vortices(now, shown)
        if not shown then
            return
        end

        local system = _safe_extension_system(VORTEX_SYSTEM_NAME)
        local map_getter = system and system.unit_to_extension_map

        if type(map_getter) ~= "function" then
            return
        end

        local map = map_getter(system)

        if type(map) ~= "table" then
            return
        end

        local pass = _pass

        for unit, extension in pairs(map) do
            local vortex = _vortex_by_unit[unit]

            if vortex ~= nil and vortex.extension ~= extension then
                _vortex_by_unit[unit] = nil
                _unlist_zone(vortex, now)
                vortex = nil
            end

            local new = vortex == nil

            if new then
                vortex = _new_vortex(unit, extension)
            end

            local box = rawget(extension, "_vfx_pos")
            local unbox = box ~= nil and box.unbox or nil
            local x, y, z = nil, nil, nil

            if type(unbox) == "function" then
                x, y, z = _vector3_components(unbox(box))
            end

            vortex.pass = pass

            if _finite_point(x, y, z) then
                vortex.x = x
                vortex.y = y
                vortex.z = z
                vortex.visible = true
            else
                vortex.visible = false
            end

            if rawget(extension, "_dissipate_t") ~= nil and rawget(extension, "_startup_t") == nil
                and rawget(extension, "_lifetime_end") == nil then
                vortex.faint_until_t = -math_huge
            else
                vortex.faint_until_t = math_huge
            end

            if new then
                _list_zone(vortex, now)
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Rodin Karnak's dance
    -- ----------------------------------------------------------------------------

    --- Returns the dance's rings and times from the boss's own action data, read once per mission.
    -- The game keeps each ring as its inner and outer radius, and a wave's times as the delay before
    -- the boss's animation and that animation's damage timing and length. Rings that do not follow
    -- on from one another, or anything that cannot be read, give the game's values of 1.14.0.
    -- treturn: tab `{ edges, ring_count, burn_time, wave_time }`; ring `r` spans `edges[r]` to `edges[r + 1]`
    local function _dance_settings()
        local settings = _dance_rings

        if settings ~= nil then
            return settings
        end

        local ok, actions = pcall(require, DANCE_ACTIONS_PATH)
        local dance = ok and type(actions) == "table" and actions.dance or nil
        local circles = type(dance) == "table" and dance.circle_settings or nil
        local edges = nil
        local ring_count = 0

        if type(circles) == "table" then
            edges = {}

            local ring = circles[1]

            while ring ~= nil do
                local inner = type(ring) == "table" and _positive(ring.inner_radius, nil) or nil
                local outer = type(ring) == "table" and _positive(ring.outer_radius, nil) or nil

                if inner == nil or outer == nil or outer <= inner
                    or ring_count > 0 and inner ~= edges[ring_count + 1] then
                    edges = nil

                    break
                end

                edges[ring_count + 1] = inner
                edges[ring_count + 2] = outer
                ring_count = ring_count + 1
                ring = circles[ring_count + 1]
            end
        end

        if edges == nil or ring_count == 0 then
            edges = {}
            ring_count = #DEFAULT_DANCE_RING_EDGES - 1

            for e = 1, ring_count + 1 do
                edges[e] = DEFAULT_DANCE_RING_EDGES[e]
            end
        end

        local burn_time, wave_time = nil, nil

        if type(dance) == "table" then
            local events = dance.anim_event
            local event = type(events) == "table" and events[1] or nil
            local timings = dance.anim_damage_timings
            local lengths = dance.anim_duration
            local delay = _finite(dance.delay, -1)

            if event ~= nil and delay >= 0 and type(timings) == "table" and type(lengths) == "table" then
                local timing = _positive(timings[event], nil)
                local length = _positive(lengths[event], nil)

                if timing ~= nil and length ~= nil and length > timing then
                    burn_time = delay + timing
                    wave_time = delay + length
                end
            end
        end

        settings = {
            edges = edges,
            ring_count = ring_count,
            burn_time = burn_time or DEFAULT_DANCE_BURN_TIME,
            wave_time = wave_time or DEFAULT_DANCE_WAVE_TIME,
        }
        _dance_rings = settings

        return settings
    end

    --- Starts following Rodin Karnak's dance, at the centre the game draws its rings around.
    -- The game burns every player outside the safe ring by their distance from the centre in all
    -- three directions, at any height. Farther above or below the centre than the outermost ring is
    -- wide no ring is safe, so the zone reaches a player only within that height, where the renderer
    -- draws each ring where it meets them. The zone is listed at once, after the read of its centre,
    -- and stays hidden while that centre cannot be read.
    -- param: unit the boss's unit
    -- tab: extension the boss's boss extension
    -- number: now gameplay time
    -- treturn: tab dance zone
    local function _new_dance(unit, extension, now)
        local dance = _new_zone(KIND_DANCE)
        local settings = _dance_settings()
        local edges = settings.edges
        local outer = edges[settings.ring_count + 1]

        dance.unit = unit
        dance.extension = extension
        dance.core_radius = edges[1]
        dance.outer_radius = outer
        dance.reach_radius = outer
        dance.reach_above = outer
        dance.reach_below = outer

        local x, y, z = _vector3_components(_safe_unit_game_object_field(unit, DANCE_FIELD_CENTER))

        if _finite_point(x, y, z) then
            dance.x = x
            dance.y = y
            dance.z = z
            dance.readable = true
        end

        _dance_by_unit[unit] = dance
        _list_zone(dance, now)

        return dance
    end

    --- Follows one dance through its waves; which ring is safe, whether it burns, and when the dance ends.
    -- A wave starts when the safe ring's number changes, which the game makes it do at the start of
    -- every wave, and its rings burn from the game's damage timing until its end, while the game's
    -- burn flag is on. The flag is trusted only from shortly before that timing, since it can stay on
    -- from an earlier dance. Until the burn the safe ring's outlines flash, faster as it nears. A
    -- number the zone had not seen a change to yet, the one at its first sight among them, starts no
    -- wave, so a player who joins during a dance sees it from its next wave. Nor does a change read
    -- after `DANCE_READ_GAP` seconds without a read, which ends the wave before it; a number that did
    -- not change in such a pause still belongs to the running wave, since the game never sets the
    -- number it held, and a pause long enough for two changes outlasts the wave. The dance ends when
    -- the game says so, or when no new wave starts within `DANCE_WAVE_GRACE` seconds of the last one's
    -- end.
    -- tab: dance dance zone
    -- number: now gameplay time
    local function _update_dance(dance, now)
        local unit = dance.unit
        local settings = _dance_rings
        local wave_t = dance.wave_t
        local read_t = dance.read_t
        local gap = read_t ~= false and now - read_t > DANCE_READ_GAP
        local started = false
        local end_reason = nil

        dance.read_t = now

        if not dance.readable then
            local x, y, z = _vector3_components(_safe_unit_game_object_field(unit, DANCE_FIELD_CENTER))

            if _finite_point(x, y, z) then
                dance.x = x
                dance.y = y
                dance.z = z
                dance.readable = true
            end
        end

        local safe_ring = _safe_unit_game_object_field(unit, DANCE_FIELD_SAFE_RING)

        if type(safe_ring) == "number" and safe_ring ~= dance.safe_ring then
            local first = dance.safe_ring == false or gap
            local edges = settings.edges
            local inner = edges[safe_ring]
            local outer = safe_ring <= settings.ring_count and edges[safe_ring + 1] or nil

            dance.safe_ring = safe_ring

            if gap then
                end_reason = "gap"
            end

            if not first and inner ~= nil and outer ~= nil then
                wave_t = now
                started = true
                dance.fill_radius = inner
                dance.ring_radius = outer
                dance.flash_end_t = now + settings.burn_time
                dance.duration = settings.burn_time
                dance.burning = false

                if _debug_logs_on() then
                    mod:info(string_format(
                        "[Radar] hazard zone dance wave | id=%d safe=%d inner=%.1f outer=%.1f t=%.2f", dance.id,
                        safe_ring, inner, outer, now))
                end
            end
        end

        local stopping = _safe_unit_game_object_field(unit, DANCE_FIELD_STOPPING) == true

        if wave_t ~= false and not started then
            if end_reason == nil then
                if stopping then
                    end_reason = "stopping"
                elseif now > wave_t + settings.wave_time + DANCE_WAVE_GRACE then
                    end_reason = "no_wave"
                end
            end

            if end_reason ~= nil then
                if _debug_logs_on() then
                    mod:info(string_format("[Radar] hazard zone dance end | id=%d reason=%s t=%.2f", dance.id,
                        end_reason, now))
                end

                wave_t = false
            end
        end

        local burning = false

        if wave_t ~= false and now >= wave_t + settings.burn_time - DANCE_BURN_GUARD then
            burning = _safe_unit_game_object_field(unit, DANCE_FIELD_BURNING) == true

            if burning and not dance.burning and _debug_logs_on() then
                mod:info(string_format("[Radar] hazard zone dance burn | id=%d after=%.2f t=%.2f", dance.id,
                    now - wave_t, now))
            end
        end

        if burning then
            dance.flash_end_t = false
        end

        dance.wave_t = wave_t
        dance.burning = burning
        dance.visible = dance.readable and wave_t ~= false and not stopping
    end

    --- Follows Rodin Karnak, the boss of Spillway, and draws his dance while it runs.
    -- He is found among the game's bosses once, by his breed, and his dance is read from the fields
    -- the game syncs on his game object to every machine, which its own rings are drawn from. A
    -- dance whose boss leaves leaves with it.
    -- number: now gameplay time
    -- bool: shown whether the option of his rings is on
    local function _scan_dances(now, shown)
        if not shown then
            return
        end

        local system = _safe_extension_system(BOSS_SYSTEM_NAME)
        local map_getter = system and system.unit_to_extension_map

        if type(map_getter) ~= "function" then
            return
        end

        local map = map_getter(system)

        if type(map) ~= "table" then
            return
        end

        local pass = _pass

        for unit, extension in pairs(map) do
            local dancer = _dancer_by_boss[extension]

            if dancer == nil then
                local breed_name = _safe_unit_data_breed_name(unit)

                if breed_name ~= nil then
                    dancer = breed_name == DANCE_BREED_NAME
                    _dancer_by_boss[extension] = dancer
                end
            end

            if dancer then
                local dance = _dance_by_unit[unit]

                if dance ~= nil and dance.extension ~= extension then
                    _dance_by_unit[unit] = nil
                    _unlist_zone(dance, now)
                    dance = nil
                end

                if dance == nil then
                    dance = _new_dance(unit, extension, now)
                end

                dance.pass = pass
                _update_dance(dance, now)
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Barrels
    -- ----------------------------------------------------------------------------

    --- Returns a barrel kind's blast radius from the game's explosion templates, read once per mission.
    -- int: kind `KIND_EXPLOSIVE_BARREL` or `KIND_FIRE_BARREL`
    -- treturn: number radius in metres
    local function _barrel_radius(kind)
        local radii = _barrel_radii

        if radii == nil then
            local ok, settings = pcall(require, HAZARD_PROP_SETTINGS_PATH)
            local explosive, fire = nil, nil

            if ok and type(settings) == "table" then
                local explosion = settings.explosion_settings
                local fire_settings = settings.fire_settings
                local explosion_template = type(explosion) == "table" and explosion.explosion_template or nil
                local fire_template = type(fire_settings) == "table" and fire_settings.explosion_template or nil

                explosive = type(explosion_template) == "table" and explosion_template.radius or nil
                fire = type(fire_template) == "table" and fire_template.radius or nil
            end

            radii = {
                _positive(explosive, DEFAULT_EXPLOSIVE_BARREL_RADIUS),
                _positive(fire, DEFAULT_FIRE_BARREL_RADIUS),
            }
            _barrel_radii = radii
        end

        return kind == KIND_EXPLOSIVE_BARREL and radii[1] or radii[2]
    end

    --- Gives a barrel its blast kind, place and radius and lists it, once it holds a blast and its place is known.
    -- Until then it keeps `KIND_NO_BLAST` and is asked again on the next tick.
    -- tab: barrel barrel zone without a blast kind
    -- tab: extension hazard prop extension
    -- number: now gameplay time
    local function _resolve_barrel(barrel, extension, now)
        local content = rawget(extension, "_content")
        local kind = content == "explosion" and KIND_EXPLOSIVE_BARREL or content == "fire" and KIND_FIRE_BARREL or nil

        if kind == nil then
            return
        end

        local position = _hazard_prop_position(barrel.unit, extension)

        if position == nil or not _finite_point(position.x, position.y, position.z) then
            return
        end

        barrel.kind = kind
        barrel.x = position.x
        barrel.y = position.y
        barrel.z = position.z
        barrel.ring_radius = _barrel_radius(kind)
        barrel.reach_radius = barrel.ring_radius
        _set_blast_reach(barrel, barrel.ring_radius, 0)
        _list_zone(barrel, now)
    end

    --- Follows every barrel; its content, its fuse and whether its blast outline is wanted.
    -- A barrel is followed once its content holds a blast. Its fuse runs while it is triggered or
    -- exploding; the host's own timer says how long, and a client counts the game's fuse time from
    -- its first sight of it. A broken barrel has no fuse and no outline any more. The blast zone
    -- option of the barrel's kind wants the outline while the fuse runs, around every barrel that
    -- can still blast, or never; it is drawn while the barrel's marker was on the radar in the
    -- last target collection as well, see `_sync_hazard_barrel_outlines`.
    -- number: now gameplay time
    -- ?string: explosive_mode blast zone option of the explosive barrels
    -- ?string: fire_mode blast zone option of the fire barrels
    local function _scan_barrels(now, explosive_mode, fire_mode)
        local system = _safe_extension_system(HAZARD_PROP_SYSTEM_NAME)
        local map_getter = system and system.unit_to_extension_map

        if type(map_getter) ~= "function" then
            return
        end

        local map = map_getter(system)

        if type(map) ~= "table" then
            return
        end

        local pass = _pass
        local barrel_by_unit = _barrel_by_unit
        local seen = 0

        for unit, extension in pairs(map) do
            local barrel = barrel_by_unit[unit]

            if barrel ~= nil and barrel.extension ~= extension then
                _unlist_zone(barrel, now)
                barrel = nil
                _barrel_count = _barrel_count - 1
            end

            if barrel == nil then
                barrel = _new_zone(KIND_NO_BLAST)
                barrel.duration = BARREL_FUSE_TIME
                barrel.unit = unit
                barrel.extension = extension
                barrel_by_unit[unit] = barrel
                _barrel_count = _barrel_count + 1
            end

            barrel.pass = pass
            seen = seen + 1

            local state = rawget(extension, "_current_state")

            if state == "broken" then
                barrel.flash_end_t = false
                barrel.wanted = false
                barrel.visible = false
                _unlist_zone(barrel, now)
            else
                if barrel.kind == KIND_NO_BLAST and not barrel.listed then
                    _resolve_barrel(barrel, extension, now)
                end

                if state == "triggered" or state == "exploding" then
                    local timer = rawget(extension, "_trigger_timer")
                    local started = barrel.flash_end_t == false

                    if rawget(extension, "_is_server") == true and type(timer) == "number" then
                        barrel.flash_end_t = now + (timer > 0 and timer or 0)
                    elseif started then
                        barrel.flash_end_t = now + BARREL_FUSE_TIME
                    end

                    if started and _debug_logs_on() then
                        mod:info(string_format("[Radar] hazard zone barrel triggered | id=%d left=%.2f t=%.2f",
                            barrel.id, barrel.flash_end_t - now, now))
                    end
                else
                    barrel.flash_end_t = false
                end

                local mode = explosive_mode

                if barrel.kind == KIND_FIRE_BARREL then
                    mode = fire_mode
                end

                local wanted = barrel.listed and mode ~= BARREL_OUTLINE_OFF
                    and (mode == BARREL_OUTLINE_ALWAYS or barrel.flash_end_t ~= false)

                barrel.wanted = wanted
                barrel.visible = wanted and barrel.on_radar == _radar_collection
            end
        end

        if seen < _barrel_count then
            for unit, barrel in pairs(barrel_by_unit) do
                if barrel.pass ~= pass then
                    barrel_by_unit[unit] = nil
                    _barrel_count = _barrel_count - 1
                    _unlist_zone(barrel, now)
                end
            end
        end
    end

    -- ----------------------------------------------------------------------------
    -- Scan
    -- ----------------------------------------------------------------------------

    --- Removes the zones that left in this scan from the list and counts the visible ones.
    -- The others keep their order. A strike, a vortex or a dance not seen in this scan has left;
    -- every other zone leaves when its own scan unlisted it. In debug mode a strike's end also
    -- writes when its warning showed and when its bolt landed.
    -- number: now gameplay time
    local function _finish_pass(now)
        local zones = _zones
        local pass = _pass
        local kept = 0
        local visible = 0

        for k = 1, _zone_count do
            local zone = zones[k]
            local kind = zone.kind

            if zone.listed and (kind == KIND_STRIKE or kind == KIND_VORTEX or kind == KIND_DANCE)
                and zone.pass ~= pass then
                zone.listed = false

                if kind == KIND_STRIKE then
                    _strike_by_entry[zone.entry] = nil
                elseif kind == KIND_VORTEX then
                    if _vortex_by_unit[zone.unit] == zone then
                        _vortex_by_unit[zone.unit] = nil
                    end
                elseif _dance_by_unit[zone.unit] == zone then
                    _dance_by_unit[zone.unit] = nil
                end

                if _debug_logs_on() then
                    if kind == KIND_STRIKE then
                        mod:info(string_format("[Radar] hazard zone gone | id=%d kind=strike t=%.2f show=%.2f end=%.2f",
                            zone.id, now, zone.show_t, zone.end_t))
                    else
                        mod:info(string_format("[Radar] hazard zone gone | id=%d kind=%s t=%.2f", zone.id,
                            KIND_NAMES[kind], now))
                    end
                end
            end

            if zone.listed then
                kept = kept + 1
                zones[kept] = zone

                if zone.visible then
                    visible = visible + 1
                end
            end
        end

        for k = kept + 1, _zone_count do
            zones[k] = nil
        end

        _zone_count = kept
        _visible_count = visible
    end

    --- Runs one scan; inside `pcall` from `_scan_hazard_zones`.
    -- Reads the four options, then the mines and the barrels on the droppable tick, and the strikes,
    -- the vortices and the dances on every scan, since they move, end or change within a second. A
    -- strike, a vortex or a dance whose option is off is not read and so leaves; a mine whose option
    -- is off is still followed, hidden, so it shows at once when the option is switched on. The
    -- barrels are always read, with their blast zone options, since their markers flash by their
    -- fuse whatever those options are.
    -- number: now gameplay time
    -- bool: full whether the droppable tick is due
    local function _scan(now, full)
        _pass = _pass + 1

        local mines_shown = mod:get("show_hazard_twin_mines") ~= false
        local storm_shown = mod:get("show_hazard_voltaic_storm") ~= false
        local vortex_shown = mod:get("show_hazard_dust_vortex") ~= false
        local dance_shown = mod:get("show_hazard_spillway_rings") ~= false

        if full then
            _scan_mines(now, mines_shown)
            _scan_barrels(now, mod:get(EXPLOSIVE_BLAST_SETTING_ID), mod:get(FIRE_BLAST_SETTING_ID))
        end

        _scan_strikes(now, storm_shown)
        _scan_vortices(now, vortex_shown)
        _scan_dances(now, dance_shown)
        _finish_pass(now)
    end

    --- Reads the game's hazard zones; called on every radar scan.
    -- A failure drops the state, rests the scan for `SCAN_FAILURE_COOLDOWN` seconds and is logged
    -- once in debug mode, so a changed game interface costs the feature and nothing else.
    -- ?bool: droppable_scan_due whether the droppable tick is due, which reads the mines and the barrels
    function _scan_hazard_zones(droppable_scan_due)
        local now = _safe_gameplay_time() or 0

        if now < _retry_t and _retry_t - now <= SCAN_FAILURE_COOLDOWN then
            return
        end

        local ok, failure = pcall(_scan, now, droppable_scan_due == true)

        if not ok then
            _retry_t = now + SCAN_FAILURE_COOLDOWN
            _drop_state()
            _log_failure("scan", failure)
        end
    end

    --- Clears every zone, the caches and the log state for a new mission.
    function _reset_hazard_zone_state()
        _drop_state()
        _modifiers_handler = nil
        _barrel_radii = nil
        _dance_rings = nil
        _next_id = 1
        _retry_t = 0
        _last_logged_failure = nil
    end

    --- Returns the gameplay time a barrel's fuse ends, while it runs, for the barrel's marker.
    -- param: unit hazard prop unit
    -- treturn: ?number gameplay time of the blast, nil while the barrel is not triggered
    function _hazard_barrel_fuse_end_t(unit)
        local barrel = _barrel_by_unit[unit]
        local fuse_end_t = barrel and barrel.flash_end_t

        return fuse_end_t or nil
    end

    --- Shows a barrel's wanted blast outline only while its marker is on the radar; after each target collection.
    -- Tracking hands over the targets that survived the radar range, the marker filters and the
    -- marker limit. Each barrel among them is marked with this collection's number, and every
    -- listed barrel zone is visible while its outline is wanted and it carries that number, so its
    -- outline comes and goes with its marker between droppable ticks too. Creates nothing.
    -- tab: targets radar targets of the collection
    -- int: count number of those targets drawn, the first ones
    function _sync_hazard_barrel_outlines(targets, count)
        if _barrel_count <= 0 then
            return
        end

        local collection = _radar_collection + 1
        local barrel_by_unit = _barrel_by_unit

        _radar_collection = collection

        for i = 1, count do
            local target = targets[i]
            local kind = target.kind

            if kind == EXPLOSIVE_BARREL_MARKER_KIND or kind == FIRE_BARREL_MARKER_KIND then
                local barrel = barrel_by_unit[target.unit]

                if barrel ~= nil then
                    barrel.on_radar = collection
                end
            end
        end

        local zones = _zones
        local visible_count = _visible_count

        for k = 1, _zone_count do
            local zone = zones[k]
            local kind = zone.kind

            if kind == KIND_EXPLOSIVE_BARREL or kind == KIND_FIRE_BARREL then
                local visible = zone.wanted and zone.on_radar == collection

                if visible ~= zone.visible then
                    zone.visible = visible
                    visible_count = visible and visible_count + 1 or visible_count - 1
                end
            end
        end

        _visible_count = visible_count
    end

    --- Returns the time the hazard zones and the barrel fuses are timed in, for the patch renderer.
    -- The zones carry gameplay times, as do the game's fixed frames their strikes and arming come
    -- from. The HUD draws with the game's main clock, which runs since the game started, so the
    -- renderer asks for this time instead of using the one it is drawn with.
    -- treturn: ?number gameplay time, nil before the gameplay timer exists
    function mod:get_hazard_time()
        return _safe_gameplay_time()
    end

    --- Returns the hazard zones to draw, for the patch renderer.
    -- Called on every radar draw, and answers nil at once while no zone is visible. The list and its
    -- zones belong to this module and are only to be read; a zone whose `visible` is false is skipped.
    -- treturn: ?tab zones in the order they are drawn in, each with its `kind` (1 mine, 2 strike, 3
    --   vortex, 4 explosive barrel, 5 fire barrel, 6 dance), centre, radii and timings
    -- treturn: ?int number of zones
    function mod:get_hazard_zones()
        if _visible_count <= 0 then
            return nil, nil
        end

        return _zones, _zone_count
    end

    -- ----------------------------------------------------------------------------
    -- Hooks and DMF callbacks
    -- ----------------------------------------------------------------------------

    --- Records the Karnak Twins' mines as the game plays their impact and fuse; see `_record_mine_effect`.
    -- Every other effect and every other projectile returns after one comparison, and a failure is
    -- logged once in debug mode instead of reaching the game.
    mod:hook_safe("ProjectileFxExtension", "start_fx", function(self, effect_type)
        if effect_type == "impact" or effect_type == "fuse" then
            local ok, failure = pcall(_record_mine_effect, self, effect_type)

            if not ok then
                _log_failure("mine effect", failure)
            end
        end
    end)

    local previous_on_disabled = mod.on_disabled

    --- DMF callback, chained after any previously installed handler; drops the zones.
    -- Radar's update stops while it is disabled, so nothing else would clear zones left behind.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_disabled = function(...)
        if previous_on_disabled then
            previous_on_disabled(...)
        end

        _reset_hazard_zone_state()
    end
end
