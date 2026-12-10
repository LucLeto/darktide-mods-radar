--- DMF entry script that builds Radar's shared runtime environment and installs its modules.
-- DMF runs this file as the `mod_script` named in `Radar.mod`; `Radar_data.lua` and
-- `Radar_localization.lua` are loaded by DMF from the same declaration.
--
-- Radar's runtime is split into installer modules. Each returns `function(env)` and runs its
-- body under `setfenv(1, env)` with the `shared_env` built here, so any global it assigns
-- (a `function _name` without `local`, an upper-case table) becomes visible to every other
-- installer. Locals stay private to their module. The install order is
--
-- 1. `Radar_enemy_definitions` (marker kind registries, enemy definitions)
-- 2. `Radar_runtime_helpers` (generic engine, runtime and HUD helpers)
-- 3. `Radar_tracking` (category-agnostic tracking and radar target collection)
-- 4. `Radar_players`, `Radar_pickups`, `Radar_mission_objectives`, `Radar_expeditions`,
--    `Radar_events`, `Radar_pox_gas`, `Radar_liquid_areas`, `Radar_hazard_patches`,
--    `Radar_hazard_zones`, `Radar_electric_floors` and `Radar_improved_deployables` (feature modules)
-- 5. `Radar_navmesh` (live map geometry source)
-- 6. `compatibility/Radar_respawn_rewind` (optional Respawn Rewind marker import)
-- 7. `compatibility/Radar_safe_route` (optional SafeRoute marker import)
-- 8. `Radar_highlight_outlines` (nearby highlight outlines on the target units)
--
-- The order only matters for code that runs while a module installs; shared functions are
-- looked up in `shared_env` when called, so a module may call one installed after it.
-- `Radar_tracking` registers the HUD element (`ui/Radar_hud_element.lua`), which reaches the
-- runtime through `mod` methods only. `compatibility/Radar_strikemap.lua` is loaded last as an
-- explicit module that registers its own callbacks.
-- module: Radar
-- author: LucLeto
local mod = get_mod("Radar")
local Pickups = require("scripts/settings/pickup/pickups")
local PlayerUnitVisualLoadout = require("scripts/extension_systems/visual_loadout/utilities/player_unit_visual_loadout")
local CompanionServoSkullSettings = require("scripts/settings/companion/companion_servo_skull_settings")

--- Runs one runtime installer module inside the shared environment.
-- `mod:io_dofile` executes the file and returns its chunk result, which must be the
-- installer function; anything else is a packaging error and aborts loading the mod.
-- string: resource_path DMF resource path of the installer, without extension
-- tab: env shared runtime environment handed to the installer
local function _install(resource_path, env)
    local installer = mod:io_dofile(resource_path)

    if type(installer) ~= "function" then
        error(string.format("[Radar] Module `%s` did not return an installer function", tostring(resource_path)))
    end

    installer(env)
end

--- Shared runtime environment that every installer module runs in.
-- Globals assigned by installers land here instead of in `_G`, which is how the runtime
-- modules share functions, constants and state. Reads fall back to `_G` through the
-- metatable, so engine and game globals stay reachable. The game modules listed here are
-- required once for all installers.
local shared_env = {
    mod = mod,
    Pickups = Pickups,
    PlayerUnitVisualLoadout = PlayerUnitVisualLoadout,
    CompanionServoSkullSettings = CompanionServoSkullSettings,
}

setmetatable(shared_env, { __index = _G })

_install("Radar/scripts/mods/Radar/Radar_enemy_definitions", shared_env)
_install("Radar/scripts/mods/Radar/Radar_runtime_helpers", shared_env)
_install("Radar/scripts/mods/Radar/Radar_tracking", shared_env)

_install("Radar/scripts/mods/Radar/Radar_players", shared_env)
_install("Radar/scripts/mods/Radar/Radar_pickups", shared_env)
_install("Radar/scripts/mods/Radar/Radar_mission_objectives", shared_env)
_install("Radar/scripts/mods/Radar/Radar_expeditions", shared_env)
_install("Radar/scripts/mods/Radar/Radar_events", shared_env)
_install("Radar/scripts/mods/Radar/Radar_pox_gas", shared_env)
_install("Radar/scripts/mods/Radar/Radar_liquid_areas", shared_env)
_install("Radar/scripts/mods/Radar/Radar_hazard_patches", shared_env)
_install("Radar/scripts/mods/Radar/Radar_hazard_zones", shared_env)
_install("Radar/scripts/mods/Radar/Radar_electric_floors", shared_env)
_install("Radar/scripts/mods/Radar/Radar_improved_deployables", shared_env)

_install("Radar/scripts/mods/Radar/Radar_navmesh", shared_env)

_install("Radar/scripts/mods/Radar/compatibility/Radar_respawn_rewind", shared_env)
_install("Radar/scripts/mods/Radar/compatibility/Radar_safe_route", shared_env)

_install("Radar/scripts/mods/Radar/Radar_highlight_outlines", shared_env)

mod:io_dofile("Radar/scripts/mods/Radar/compatibility/Radar_strikemap")

return mod
