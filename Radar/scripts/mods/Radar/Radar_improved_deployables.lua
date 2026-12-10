--- Improved deployables; Ammo Crates and Medical Crates that Field Improvisation improves, marked on their own markers.
-- The Veteran talent Field Improvisation gives its owner the buff `veteran_better_deployables`, whose
-- keywords `improved_ammo_pickups` and `improved_medical_crate` improve the crates of the whole team.
-- The game asks every player unit of the team's side, bots included. A deployed Ammo Crate refills
-- grenades while one of them has the ammo keyword, read on every use, and a deployed Medical Crate
-- heals faster, cleanses corruption and restores toughness when one of them had the medical keyword
-- at the moment it was placed, a state the crate keeps for its life. A collectible crate is marked
-- when deploying it now would give an improved crate.
--
-- The team is read on droppable scans over the Radar player's side, else the default player side.
-- A client's buff extension of another player knows only the synced keywords, which hold the ammo
-- keyword and not the medical one, so another player counts for Medical Crates only when the same
-- unit has the ammo keyword and its talent extension reports the talent's buff template. Every other
-- buff extension, the client's own and all of them on the server, answers for itself.
--
-- A deployed Medical Crate takes the state the game stored in its proximity job wherever the game
-- runs it, in solo play, the Psykhanium and on the host, read on every scan. A client keeps no such
-- state. A crate whose husk appears after the client's hot-join sync, while the radar runs with a
-- usable Radar player, takes the team's medical state of that moment as an estimate, kept apart from
-- the game's own and shown only while the estimate setting is on. Any other crate is unknown and
-- drawn as before. Nothing is tracked, no marker is added and the game is never driven.
--
-- Installer module, installed after `Radar_electric_floors` into Radar's shared runtime environment
-- (see `Radar.lua`). Contributes `_scan_improved_deployables` and `_reset_improved_deployable_state`,
-- the `mod` methods `get_improved_deployable_look` for `ui/Radar_hud_element.lua` and
-- `get_deployed_medical_crate_improvement`, one `hook_safe` on the medical crate unit template's
-- `husk_init`, and chains `mod.on_setting_changed` and `mod.on_disabled`. Relies on
-- `_safe_extension_system`, `_safe_unit_alive`, `_safe_gameplay_time` and `_radar_player` from
-- `Radar_runtime_helpers.lua`, `mod:is_overview_mode_active` from `Radar_tracking.lua` and
-- `mod:get_marker_color` from `Radar_color_settings.lua`.
-- module: Radar_improved_deployables
-- author: LucLeto
return function(env)
    setfenv(1, env)

    local mod = mod
    local pairs = pairs
    local pcall = pcall
    local rawget = rawget
    local tostring = tostring
    local type = type
    local string_format = string.format

    local table_clear = table.clear or function(t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

    -- ----------------------------------------------------------------------------
    -- Constants
    -- ----------------------------------------------------------------------------

    --- The keywords of Field Improvisation, and the buff template a talent extension reports for it.
    local AMMO_KEYWORD = "improved_ammo_pickups"
    local MEDICAL_KEYWORD = "improved_medical_crate"
    local TALENT_BUFF_TEMPLATE_NAME = "veteran_better_deployables"

    --- The buff extension class of another player's unit on a client, which knows only the synced keywords.
    local HUSK_BUFF_EXTENSION_CLASS = "PlayerHuskBuffExtension"

    --- The deployed Medical Crate's kind and the unit template its husks are made by.
    local MEDICAL_CRATE_KIND = "medical_crate_deployable"
    local MEDICAL_CRATE_TEMPLATE_PATH = "scripts/extension_systems/unit_templates/medical_crate_deployable_unit_template"

    --- The settings of the improved crates, under Deployed Items.
    local LOOK_SETTING_ID = "improved_deployables_look"
    local SHOW_ON_SETTING_ID = "improved_deployables_show_on"
    local ESTIMATE_SETTING_ID = "improved_deployables_estimate"
    local SETTING_IDS = {
        [LOOK_SETTING_ID] = true,
        [SHOW_ON_SETTING_ID] = true,
        [ESTIMATE_SETTING_ID] = true,
    }

    --- Where a deployed Medical Crate's state came from.
    local SOURCE_AUTHORITATIVE = "authoritative"
    local SOURCE_ESTIMATED = "estimated"

    --- The state each improvable kind follows; the team's `ammo` or `medical` state, or the crate's own `placed` state.
    local STATE_BY_KIND = {
        pocketable_ammo_crate = "ammo",
        pickup_ammo_cache_deployable = "ammo",
        pocketable_medical_crate = "medical",
        medical_crate_deployable = "placed",
    }

    --- The improvable kinds a player can pick up, as opposed to the deployed ones.
    local COLLECTIBLE_KINDS = {
        pocketable_ammo_crate = true,
        pocketable_medical_crate = true,
    }

    --- The colour kind each improvable kind takes in the colour modes, registered in `Radar_color_settings.lua`.
    local COLOR_KIND_BY_KIND = {
        pocketable_ammo_crate = "improved_ammo_crate",
        pickup_ammo_cache_deployable = "improved_ammo_crate",
        pocketable_medical_crate = "improved_medical_crate",
        medical_crate_deployable = "improved_medical_crate",
    }

    --- Seconds the scan rests after a failure before it tries again.
    local SCAN_FAILURE_COOLDOWN = 5

    -- ----------------------------------------------------------------------------
    -- Mutable runtime state
    -- ----------------------------------------------------------------------------

    --- The settings as last read; whether the upgrade icon and the colours show, on which crates,
    -- and whether estimated Medical Crates are shown.
    local _shows_icon = true
    local _shows_color = true
    local _shows_collectible = true
    local _shows_deployed = true
    local _estimate_on = true

    --- Whether the team improves Ammo Crates and Medical Crates now.
    local _team_ammo = false
    local _team_medical = false

    --- Deployed Medical Crates with a known state, by unit; whether each is improved and where that
    -- came from, and how many there are.
    local _medical_improved_by_unit = {}
    local _medical_source_by_unit = {}
    local _medical_count = 0

    --- Failure and debug log state; the time the scan may run again, the last failure written and
    -- the team state last written.
    local _retry_t = 0
    local _last_logged_failure = nil
    local _logged_ammo = nil
    local _logged_medical = nil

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
        mod:info(string_format("[Radar] improved deployables %s failed | %s", what, tostring(failure)))
    end

    --- Reads the settings of the improved crates.
    -- An unknown look is the upgrade icon with the improved colour, an unknown choice of crates is
    -- every crate and an unset estimate is on, their defaults.
    local function _read_settings()
        local look = mod:get(LOOK_SETTING_ID)
        local show_on = mod:get(SHOW_ON_SETTING_ID)

        if look ~= "off" and look ~= "icon" and look ~= "color" then
            look = "icon_and_color"
        end

        _shows_icon = look == "icon" or look == "icon_and_color"
        _shows_color = look == "color" or look == "icon_and_color"
        _shows_collectible = look ~= "off" and show_on ~= "deployed"
        _shows_deployed = look ~= "off" and show_on ~= "collectible"
        _estimate_on = mod:get(ESTIMATE_SETTING_ID) ~= false
    end

    --- Returns the side the team is read on; the Radar player's while it is usable, else the default player side.
    -- tab: side_system the game's side system
    -- treturn: ?tab side
    local function _team_side(side_system)
        local radar_player = _radar_player()
        local unit = radar_player.usable and radar_player.unit or nil
        local side_by_unit = rawget(side_system, "side_by_unit")
        local side = unit ~= nil and type(side_by_unit) == "table" and side_by_unit[unit] or nil

        if side ~= nil then
            return side
        end

        local get_default_player_side_name = side_system.get_default_player_side_name
        local get_side_from_name = side_system.get_side_from_name

        if type(get_default_player_side_name) ~= "function" or type(get_side_from_name) ~= "function" then
            return nil
        end

        local ok_name, side_name = pcall(get_default_player_side_name, side_system)

        if not ok_name or side_name == nil then
            return nil
        end

        local ok_side, default_side = pcall(get_side_from_name, side_system, side_name)

        return ok_side and default_side or nil
    end

    --- Reads what one player unit gives the team; run inside `pcall`, since a destroyed extension raises on any read.
    -- A buff extension of another player on a client counts for Medical Crates only when it has the
    -- ammo keyword and the unit's talents give it Field Improvisation's buff template.
    -- param: unit player unit
    -- func: has_extension `ScriptUnit.has_extension`
    -- treturn: bool whether the unit improves Ammo Crates
    -- treturn: bool whether the unit improves Medical Crates
    local function _read_unit_state(unit, has_extension)
        local buff_extension = has_extension(unit, "buff_system")
        local has_keyword = buff_extension and buff_extension.has_keyword

        if type(has_keyword) ~= "function" then
            return false, false
        end

        local ammo = has_keyword(buff_extension, AMMO_KEYWORD) == true

        if buff_extension.__class_name ~= HUSK_BUFF_EXTENSION_CLASS then
            return ammo, has_keyword(buff_extension, MEDICAL_KEYWORD) == true
        end

        if not ammo then
            return false, false
        end

        local talent_extension = has_extension(unit, "talent_system")
        local buff_template_tier = talent_extension and talent_extension.buff_template_tier

        if type(buff_template_tier) ~= "function" then
            return true, false
        end

        return true, buff_template_tier(talent_extension, TALENT_BUFF_TEMPLATE_NAME) ~= nil
    end

    --- Reads whether the team improves Ammo Crates and Medical Crates now.
    -- Walks the array part of the side's player units only; the table also maps each unit to its index.
    -- treturn: bool ammo
    -- treturn: bool medical
    -- treturn: int player units read
    local function _read_team_state()
        local side_system = _safe_extension_system("side_system")
        local script_unit = ScriptUnit
        local has_extension = script_unit and script_unit.has_extension

        if side_system == nil or type(has_extension) ~= "function" then
            return false, false, 0
        end

        local side = _team_side(side_system)
        local units = side and rawget(side, "player_units")

        if type(units) ~= "table" then
            return false, false, 0
        end

        local ammo = false
        local medical = false
        local count = #units

        for i = 1, count do
            local ok, unit_ammo, unit_medical = pcall(_read_unit_state, units[i], has_extension)

            if ok then
                ammo = ammo or unit_ammo
                medical = medical or unit_medical

                if ammo and medical then
                    break
                end
            end
        end

        return ammo, medical, count
    end

    --- Returns the improvement the game stored in a deployed Medical Crate's proximity job.
    -- Only a machine that runs the crate's heal has the job; a client's husk has none.
    -- param: unit crate unit
    -- func: has_extension `ScriptUnit.has_extension`
    -- treturn: ?bool whether the crate is improved, nil where the game keeps no state
    local function _stored_medical_state(unit, has_extension)
        local extension = has_extension(unit, "proximity_system")
        local has_job = extension and extension.has_job

        if type(has_job) ~= "function" then
            return nil
        end

        local has_logic, logic = has_job(extension)

        if not has_logic or type(logic) ~= "table" then
            return nil
        end

        local improved = rawget(logic, "_players_have_improved_keyword")

        if type(improved) ~= "boolean" then
            return nil
        end

        return improved
    end

    --- Records a deployed Medical Crate's state and where it came from.
    -- param: unit crate unit
    -- bool: improved whether the crate is improved
    -- string: source `authoritative` or `estimated`
    local function _remember(unit, improved, source)
        if _medical_source_by_unit[unit] == nil then
            _medical_count = _medical_count + 1
        end

        _medical_improved_by_unit[unit] = improved
        _medical_source_by_unit[unit] = source
    end

    --- Forgets a deployed Medical Crate's state.
    -- param: unit crate unit
    local function _forget(unit)
        if _medical_source_by_unit[unit] == nil then
            return
        end

        _medical_improved_by_unit[unit] = nil
        _medical_source_by_unit[unit] = nil
        _medical_count = _medical_count - 1
    end

    --- Forgets every recorded crate whose unit is gone.
    local function _prune()
        for unit in pairs(_medical_source_by_unit) do
            if not _safe_unit_alive(unit) then
                _forget(unit)
            end
        end
    end

    --- Reads the game's own state of every deployed Medical Crate among the radar targets.
    -- The game's state replaces an estimate.
    -- tab: targets radar targets of this scan
    local function _read_stored_medical_states(targets)
        local script_unit = ScriptUnit
        local has_extension = script_unit and script_unit.has_extension

        if type(has_extension) ~= "function" then
            return
        end

        for i = 1, #targets do
            local target = targets[i]
            local unit = target and target.kind == MEDICAL_CRATE_KIND and target.unit or nil

            if unit ~= nil then
                local ok, improved = pcall(_stored_medical_state, unit, has_extension)

                if ok and improved ~= nil and (_medical_source_by_unit[unit] ~= SOURCE_AUTHORITATIVE
                        or _medical_improved_by_unit[unit] ~= improved) then
                    _remember(unit, improved, SOURCE_AUTHORITATIVE)

                    if _debug_logs_on() then
                        mod:info(string_format("[Radar] improved medical crate | source=%s improved=%s unit=%s",
                            SOURCE_AUTHORITATIVE, tostring(improved), tostring(unit)))
                    end
                end
            end
        end
    end

    --- Reads the team and the deployed Medical Crates; run inside `pcall` by `_scan_improved_deployables`.
    -- tab: targets radar targets of this scan
    -- bool: team_due whether the team is read on this scan
    local function _scan(targets, team_due)
        if _medical_count > 0 then
            _prune()
        end

        if not (_shows_icon or _shows_color) then
            _team_ammo = false
            _team_medical = false

            return
        end

        if team_due then
            local ammo, medical, count = _read_team_state()

            _team_ammo = ammo
            _team_medical = medical

            if _debug_logs_on() and (ammo ~= _logged_ammo or medical ~= _logged_medical) then
                _logged_ammo = ammo
                _logged_medical = medical
                mod:info(string_format("[Radar] improved deployables team | ammo=%s medical=%s units=%d",
                    tostring(ammo), tostring(medical), count))
            end
        end

        if _shows_deployed and type(targets) == "table" then
            _read_stored_medical_states(targets)
        end
    end

    --- Returns whether a Medical Crate husk appearing now may be estimated.
    -- Only after the client's hot-join sync, so the crates already placed when the player joined are
    -- never estimated, and only while the radar runs with a usable Radar player, as the radar's own
    -- update requires. The Radar player is read as the radar's last update published it, so nothing
    -- is resolved from inside the game's unit spawn.
    -- treturn: bool
    -- treturn: ?string the reason it may not, for the debug log
    local function _estimate_ready()
        local state_managers = Managers and Managers.state
        local unit_spawner = state_managers and state_managers.unit_spawner
        local is_hot_join_sync_complete = unit_spawner and unit_spawner.is_hot_join_sync_complete

        if type(is_hot_join_sync_complete) ~= "function" then
            return false, "no_unit_spawner"
        end

        local ok, complete = pcall(is_hot_join_sync_complete, unit_spawner)

        if not ok or complete ~= true then
            return false, "hot_join_sync"
        end

        if mod:get("enable_radar") == false and not mod:is_overview_mode_active() then
            return false, "radar_disabled"
        end

        if not _radar_player().usable then
            return false, "no_radar_player"
        end

        return true, nil
    end

    --- DMF `hook_safe` handler of the medical crate unit template's `husk_init`; estimates a crate placed now.
    -- A new husk replaces whatever its unit handle held before. The estimate is recorded whatever the
    -- estimate setting says, so turning it on shows the crates placed since, and never changes again.
    -- param: unit crate unit
    local function _on_medical_crate_husk_init(unit)
        if unit == nil then
            return
        end

        _forget(unit)

        local ready, reason = _estimate_ready()

        if not ready then
            if _debug_logs_on() then
                mod:info(string_format("[Radar] improved medical crate | source=unknown reason=%s unit=%s",
                    tostring(reason), tostring(unit)))
            end

            return
        end

        local ok, failure, medical = pcall(_read_team_state)

        if not ok then
            _log_failure("estimate", failure)

            return
        end

        _remember(unit, medical == true, SOURCE_ESTIMATED)

        if _debug_logs_on() then
            mod:info(string_format("[Radar] improved medical crate | source=%s improved=%s unit=%s",
                SOURCE_ESTIMATED, tostring(medical == true), tostring(unit)))
        end
    end

    -- ----------------------------------------------------------------------------
    -- Scan entry points
    -- ----------------------------------------------------------------------------

    --- Reads the team's state and the deployed Medical Crates' states; called on every radar scan.
    -- The team is read on droppable scans only, a fixed quarter second, and the game's state of the
    -- crates among the targets on every scan, so a crate's state is known before its first draw. A
    -- failure drops the team state, rests the scan for `SCAN_FAILURE_COOLDOWN` seconds and is logged
    -- once in debug mode.
    -- tab: targets radar targets of this scan
    -- ?bool: droppable_scan_due whether this scan is a droppable scan
    function _scan_improved_deployables(targets, droppable_scan_due)
        local now = _safe_gameplay_time() or 0

        if now < _retry_t and _retry_t - now <= SCAN_FAILURE_COOLDOWN then
            return
        end

        local ok, failure = pcall(_scan, targets, droppable_scan_due ~= false)

        if not ok then
            _retry_t = now + SCAN_FAILURE_COOLDOWN
            _team_ammo = false
            _team_medical = false
            _log_failure("scan", failure)
        end
    end

    --- Clears the team state, every recorded crate and the log state for a new mission.
    function _reset_improved_deployable_state()
        table_clear(_medical_improved_by_unit)
        table_clear(_medical_source_by_unit)
        _medical_count = 0
        _team_ammo = false
        _team_medical = false
        _retry_t = 0
        _last_logged_failure = nil
        _logged_ammo = nil
        _logged_medical = nil
    end

    -- ----------------------------------------------------------------------------
    -- Accessors
    -- ----------------------------------------------------------------------------

    --- Returns how an improvable crate's marker is drawn; with the upgrade icon, a colour of its own, both or neither.
    -- Called by the HUD for every marker of the four improvable kinds on every draw; it reads only
    -- cached state and allocates nothing. A deployed Medical Crate counts only with a known state,
    -- and with an estimated one only while the estimate setting is on.
    -- ?string: kind marker kind
    -- param: unit target unit
    -- treturn: bool whether the upgrade icon is drawn
    -- treturn: ?tab improved colour, shared and only to be read; nil when the marker keeps its colour
    function mod:get_improved_deployable_look(kind, unit)
        local state = kind and STATE_BY_KIND[kind] or nil

        if state == nil then
            return false, nil
        end

        if COLLECTIBLE_KINDS[kind] then
            if not _shows_collectible then
                return false, nil
            end
        elseif not _shows_deployed then
            return false, nil
        end

        local improved = false

        if state == "ammo" then
            improved = _team_ammo
        elseif state == "medical" then
            improved = _team_medical
        elseif unit ~= nil and _medical_improved_by_unit[unit] == true then
            improved = _estimate_on or _medical_source_by_unit[unit] == SOURCE_AUTHORITATIVE
        end

        if not improved then
            return false, nil
        end

        return _shows_icon, _shows_color and self:get_marker_color(COLOR_KIND_BY_KIND[kind]) or nil
    end

    --- Returns what is known of a deployed Medical Crate's improvement and where it came from.
    -- param: unit crate unit
    -- treturn: ?bool whether the crate is improved, nil while unknown
    -- treturn: ?string `authoritative` or `estimated`
    function mod:get_deployed_medical_crate_improvement(unit)
        return _medical_improved_by_unit[unit], _medical_source_by_unit[unit]
    end

    -- ----------------------------------------------------------------------------
    -- Hooks and DMF callbacks
    -- ----------------------------------------------------------------------------

    -- The template table is the one the unit spawner calls `husk_init` on, so the hook sees every
    -- husk. `hook_require` hooks it when the game loads the file, and at once if it already has.
    mod:hook_require(MEDICAL_CRATE_TEMPLATE_PATH, function(medical_crate_template)
        if type(medical_crate_template) == "table" and type(medical_crate_template.husk_init) == "function" then
            mod:hook_safe(medical_crate_template, "husk_init", _on_medical_crate_husk_init)
        end
    end)

    local previous_on_setting_changed = mod.on_setting_changed

    --- DMF callback, chained after any previously installed handler; reads the improved crates' settings again.
    -- string: setting_id changed setting
    -- param: ... further DMF arguments, forwarded to the previous handler
    mod.on_setting_changed = function(setting_id, ...)
        if previous_on_setting_changed then
            previous_on_setting_changed(setting_id, ...)
        end

        if SETTING_IDS[setting_id] then
            _read_settings()
            mod._next_scan_t = 0
        end
    end

    local previous_on_disabled = mod.on_disabled

    --- DMF callback, chained after any previously installed handler; drops the team and crate state.
    -- Radar's update stops while it is disabled, so nothing else would clear state left behind.
    -- param: ... DMF arguments, forwarded to the previous handler
    mod.on_disabled = function(...)
        if previous_on_disabled then
            previous_on_disabled(...)
        end

        _reset_improved_deployable_state()
    end

    _read_settings()
end
