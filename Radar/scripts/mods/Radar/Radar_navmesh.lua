--- Live map geometry source that extracts the mission's navigation mesh at runtime.
-- Reads every triangle of the active `GwNavWorld` database into a reused structure of arrays
-- (full 3D vertices, centre and horizontal bounding radius per triangle) and buckets the
-- triangles in a fixed 16 m horizontal grid, so the navmesh renderer only visits nearby
-- buckets each frame instead of the whole mesh.
--
-- Every `GwNavWorld` call is existence-checked and runs inside `pcall`, coordinates are
-- validated, and the engine's temporary allocator is rewound after each triangle. The
-- geometry is cleared and rebuilt whenever the nav world changes, and in an Expedition whenever
-- a section's navmesh replaces the previous one inside the same nav world, so an earlier
-- mission's or section's layout never persists, and a failed build is retried after a short
-- cooldown. With the `live` source the build runs as the mission state starts, not on the
-- first radar draw, so the frame it stalls is the one the loading screen closes on.
--
-- Installer module, installed last into Radar's shared runtime environment (see
-- `Radar.lua`). It shares nothing through `shared_env`; its interface is a set of `mod`
-- methods, `ensure_navmesh_geometry`, `get_navmesh_nearby_buckets` and
-- `clear_navmesh_geometry`, all used by `ui/Radar_navmesh_renderer.lua`.
-- module: Radar_navmesh
-- author: dreams
local mod = get_mod("Radar")

return function(env)
    setfenv(1, env)

    local next = next
    local pcall = pcall
    local tonumber = tonumber
    local tostring = tostring
    local type = type
    local math_floor = math.floor
    local math_sqrt = math.sqrt
    local string_format = string.format
    local os_clock = os and os.clock or nil

    --- Build and bucketing parameters.
    -- A failed or pending rebuild is retried at most every `NAVMESH_REGEN_COOLDOWN` seconds.
    -- Bucket keys pack signed cell coordinates as `(cx + OFFSET) * STRIDE + (cy + OFFSET)`.
    -- Vertices beyond `MAX_VALID_COORDINATE` are treated as corrupt, and bucket queries reach
    -- at most `MAX_QUERY_CELL_REACH` rings of cells.
    local NAVMESH_REGEN_COOLDOWN = 0.5
    local NAVMESH_BUCKET_CELL_SIZE = 16
    local BUCKET_KEY_OFFSET = 32768
    local BUCKET_KEY_STRIDE = 65536
    local MAX_VALID_COORDINATE = 100000
    local MAX_QUERY_CELL_REACH = 64

    --- Extracted navmesh geometry shared with the renderer.
    -- Triangle `i` is stored across the parallel arrays `ax`..`cz` (vertices), `mid_x`..`mid_z`
    -- (centre) and `radius` (horizontal distance from the centre to the farthest vertex).
    -- `buckets` maps a packed cell key to a list of triangle indices plus the cell coordinates
    -- and height range. Entries past `count` are stale. `revision` increases whenever the
    -- content changes, so consumers can invalidate their caches.
    local geometry = {
        ax = {}, ay = {}, az = {},
        bx = {}, by = {}, bz = {},
        cx = {}, cy = {}, cz = {},
        mid_x = {}, mid_y = {}, mid_z = {},
        radius = {},
        count = 0,
        max_radius = 0,
        cell_size = NAVMESH_BUCKET_CELL_SIZE,
        buckets = {},
        revision = 0,
        tile_count = nil,
        build_ms = nil,
    }

    --- Rebuild state; `dirty` requests a rebuild, and the last nav world, Expedition section navmesh and
    -- failure message are remembered.
    local dirty = true
    local last_gen_t = nil
    local last_nav_world = nil
    local last_nav_data = nil
    local last_logged_failure = nil

    --- Returns whether a vertex coordinate is a number within the plausible world bounds.
    -- param: v coordinate
    -- treturn: bool
    local function _is_valid_coordinate(v)
        return type(v) == "number" and v > -MAX_VALID_COORDINATE and v < MAX_VALID_COORDINATE
    end

    --- Returns the active GwNav world from the nav mesh manager, or nil outside a mission.
    -- return: GwNav world handle, or nil outside a mission
    -- return: nav mesh manager, or nil outside a mission
    local function _current_nav_world()
        local state_manager = Managers and Managers.state
        local nav_mesh = state_manager and state_manager.nav_mesh

        return nav_mesh and nav_mesh._nav_world or nil, nav_mesh
    end

    --- Returns the navmesh the current Expedition section baked, in game modes that spawn their navmesh during the mission.
    -- An Expedition removes a section's navmesh and bakes the next one inside the same nav world,
    -- so the nav world alone does not show that the triangles changed. The handle is read from the
    -- level spawner the Expedition mechanism holds for the whole mission, the one the game mode
    -- builds its sections with, and only counts once its bake has finished.
    -- param: nav_mesh nav mesh manager
    -- return: nil when the navmesh stays the same through the mission or the level spawner cannot be
    --   read, false while no finished section navmesh exists, else the section's nav data handle
    local function _dynamic_nav_data(nav_mesh)
        if not nav_mesh or not nav_mesh._dynamic_mesh_spawning then
            return nil
        end

        local mechanism_manager = Managers and Managers.mechanism
        local current_mechanism = mechanism_manager and mechanism_manager.current_mechanism

        if type(current_mechanism) ~= "function" then
            return nil
        end

        local ok, mechanism = pcall(current_mechanism, mechanism_manager)
        local levels_spawner = ok and type(mechanism) == "table" and mechanism.levels_spawner or nil

        if type(levels_spawner) ~= "function" then
            return nil
        end

        local ok_spawner, spawner = pcall(levels_spawner, mechanism)

        if not ok_spawner or type(spawner) ~= "table" then
            return nil
        end

        if rawget(spawner, "_async_navmesh_generation_job_id") ~= nil then
            return false
        end

        return rawget(spawner, "_nav_data_created") or false
    end

    --- Returns whether a section's navmesh has reached the nav world's database, the game's own check before using it.
    -- Missing engine support or a failing check counts as ready, which builds as before.
    -- param: nav_data nav data handle
    -- treturn: bool
    local function _nav_data_ready(nav_data)
        local gw_nav_data = GwNavData
        local is_alive_in_database = gw_nav_data and gw_nav_data.is_alive_in_database

        if type(is_alive_in_database) ~= "function" then
            return true
        end

        local ok, alive = pcall(is_alive_in_database, nav_data)

        return not ok or alive == true
    end

    --- Empties the geometry and bumps its revision, unless it is already empty.
    local function _reset_geometry()
        if geometry.count == 0 and next(geometry.buckets) == nil then
            return
        end

        geometry.count = 0
        geometry.max_radius = 0
        geometry.buckets = {}
        geometry.revision = geometry.revision + 1
    end

    --- Copies every valid navmesh triangle of a nav world into the geometry arrays.
    -- Builds the database's visual representation first, which the triangle queries need. Each
    -- triangle query allocates engine temporary vectors, so the temp byte count is restored
    -- after every triangle when the engine exposes it. Triangles with an invalid vertex are
    -- skipped. Raises an error for an invalid tile count; runs inside `pcall`.
    -- param: nav_world GwNav world handle
    -- treturn: int number of triangles stored
    -- treturn: number largest triangle radius
    -- treturn: int number of database tiles
    -- treturn: ?number time of the visual representation build in ms, nil while not profiling
    local function _extract(nav_world)
        local profile_mark = mod:radar_profiler_mark()

        GwNavWorld.build_database_visual_representation(nav_world)

        local visual_ms = mod:radar_profiler_elapsed_ms(profile_mark)
        local tile_count = GwNavWorld.database_tile_count(nav_world)

        if type(tile_count) ~= "number" or tile_count ~= tile_count or tile_count < 0 then
            error("invalid nav database tile count: " .. tostring(tile_count))
        end

        local database_tile_triangle_count = GwNavWorld.database_tile_triangle_count
        local database_triangle = GwNavWorld.database_triangle
        local script = Script
        local temp_byte_count = script and script.temp_byte_count
        local set_temp_byte_count = script and script.set_temp_byte_count

        if not set_temp_byte_count then
            temp_byte_count = nil
        end
        local ax, ay, az = geometry.ax, geometry.ay, geometry.az
        local bx, by, bz = geometry.bx, geometry.by, geometry.bz
        local cx, cy, cz = geometry.cx, geometry.cy, geometry.cz
        local mid_x, mid_y, mid_z = geometry.mid_x, geometry.mid_y, geometry.mid_z
        local radius = geometry.radius
        local is_valid = _is_valid_coordinate
        local count = 0
        local max_radius = 0

        for tile_index = 1, tile_count do
            local triangle_count = tonumber(database_tile_triangle_count(nav_world, tile_index)) or 0

            for triangle_index = 1, triangle_count do
                local temp_size = temp_byte_count and temp_byte_count()
                local a, b, c = database_triangle(nav_world, tile_index, triangle_index)

                if a and b and c then
                    local x1, y1, z1 = a.x, a.y, a.z
                    local x2, y2, z2 = b.x, b.y, b.z
                    local x3, y3, z3 = c.x, c.y, c.z

                    if is_valid(x1) and is_valid(y1) and is_valid(z1)
                        and is_valid(x2) and is_valid(y2) and is_valid(z2)
                        and is_valid(x3) and is_valid(y3) and is_valid(z3) then
                        count = count + 1
                        ax[count], ay[count], az[count] = x1, y1, z1
                        bx[count], by[count], bz[count] = x2, y2, z2
                        cx[count], cy[count], cz[count] = x3, y3, z3

                        local center_x = (x1 + x2 + x3) / 3
                        local center_y = (y1 + y2 + y3) / 3

                        mid_x[count] = center_x
                        mid_y[count] = center_y
                        mid_z[count] = (z1 + z2 + z3) / 3

                        local dx = x1 - center_x
                        local dy = y1 - center_y
                        local radius_sq = dx * dx + dy * dy

                        dx = x2 - center_x
                        dy = y2 - center_y
                        local candidate_sq = dx * dx + dy * dy

                        if candidate_sq > radius_sq then
                            radius_sq = candidate_sq
                        end

                        dx = x3 - center_x
                        dy = y3 - center_y
                        candidate_sq = dx * dx + dy * dy

                        if candidate_sq > radius_sq then
                            radius_sq = candidate_sq
                        end

                        local triangle_radius = math_sqrt(radius_sq)

                        radius[count] = triangle_radius

                        if triangle_radius > max_radius then
                            max_radius = triangle_radius
                        end
                    end
                end

                if temp_size then
                    set_temp_byte_count(temp_size)
                end
            end
        end

        return count, max_radius, tile_count, visual_ms
    end

    --- Logs why a navmesh build failed, once per distinct reason and only in debug mode.
    -- param: reason failure reason or error value
    local function _log_build_failure(reason)
        if mod:get("debug_mode") ~= true then
            return
        end

        reason = tostring(reason)

        if reason == last_logged_failure then
            return
        end

        last_logged_failure = reason
        mod:info(string_format("[Radar] navmesh build unavailable: %s", reason))
    end

    --- Extracts the navmesh of a nav world and rebuilds the bucket grid.
    -- The triangle count, buckets and revision are only replaced on success; on failure the
    -- reason is logged and false returned. While profiling, a successful build logs its parts.
    -- param: nav_world GwNav world handle
    -- string: trigger `state_entry` for a build on entering a mission, `draw` for one on a radar draw
    -- treturn: bool true when new geometry was built
    local function _build(nav_world, trigger)
        local gw_nav_world = GwNavWorld

        if not gw_nav_world
            or type(gw_nav_world.build_database_visual_representation) ~= "function"
            or type(gw_nav_world.database_tile_count) ~= "function"
            or type(gw_nav_world.database_tile_triangle_count) ~= "function"
            or type(gw_nav_world.database_triangle) ~= "function" then
            _log_build_failure("GwNavWorld database API not available")

            return false
        end

        local build_start = os_clock and os_clock() or nil
        local profile_mark = mod:radar_profiler_mark()
        local ok, count, max_radius, tile_count, visual_ms = pcall(_extract, nav_world)

        if not ok then
            _log_build_failure(count)

            return false
        end

        if not count or count <= 0 then
            _log_build_failure("nav database returned no triangles")

            return false
        end

        local extract_ms = mod:radar_profiler_elapsed_ms(profile_mark)
        local buckets_mark = mod:radar_profiler_mark()
        local buckets = {}
        local cell_size = NAVMESH_BUCKET_CELL_SIZE
        local mid_x, mid_y, mid_z = geometry.mid_x, geometry.mid_y, geometry.mid_z

        for i = 1, count do
            local cell_x = math_floor(mid_x[i] / cell_size)
            local cell_y = math_floor(mid_y[i] / cell_size)
            local key = (cell_x + BUCKET_KEY_OFFSET) * BUCKET_KEY_STRIDE + (cell_y + BUCKET_KEY_OFFSET)
            local bucket = buckets[key]
            local z = mid_z[i]

            if bucket then
                bucket[#bucket + 1] = i

                if z < bucket.min_z then
                    bucket.min_z = z
                elseif z > bucket.max_z then
                    bucket.max_z = z
                end
            else
                bucket = { i }
                bucket.cell_x = cell_x
                bucket.cell_y = cell_y
                bucket.min_z = z
                bucket.max_z = z
                buckets[key] = bucket
            end
        end

        local buckets_ms = mod:radar_profiler_elapsed_ms(buckets_mark)

        geometry.count = count
        geometry.max_radius = max_radius
        geometry.buckets = buckets
        geometry.tile_count = tile_count
        geometry.build_ms = build_start and (os_clock() - build_start) * 1000 or nil
        geometry.revision = geometry.revision + 1
        last_logged_failure = nil

        if buckets_ms then
            mod:info(string_format(
                "[Radar] profile build | when=%s total_ms=%.2f visual_ms=%.2f triangles_ms=%.2f buckets_ms=%.2f tiles=%d triangles=%d",
                trigger,
                extract_ms + buckets_ms,
                visual_ms,
                extract_ms - visual_ms,
                buckets_ms,
                tile_count,
                count
            ))
        end

        if mod:get("debug_mode") == true then
            mod:info(string_format(
                "[Radar] navmesh build | tiles=%d triangles=%d max_radius=%.1f build_ms=%.2f",
                tile_count,
                count,
                max_radius,
                tonumber(geometry.build_ms) or -1
            ))
        end

        return true
    end

    --- Releases the extracted geometry and forgets the nav world, so the next use rebuilds from scratch.
    -- Called when the navmesh layer turns inactive, so the mesh is not kept in memory.
    function mod:clear_navmesh_geometry()
        _reset_geometry()
        last_nav_world = nil
        last_nav_data = nil
        last_gen_t = nil
        dirty = true
    end

    --- Returns the navmesh geometry for the active nav world, building it when needed.
    -- Clears the geometry outside a mission, whenever the nav world changes and whenever an
    -- Expedition section's navmesh replaces the previous one. Nothing is built while a section's
    -- navmesh is still baking or not yet in the database, so a stale floor is dropped rather than
    -- read again. A pending build is attempted at most once per cooldown; a gameplay time lower
    -- than the last attempt (a new session) allows an immediate retry.
    -- ?number: t gameplay time, nil when building on entering a mission
    -- treturn: tab geometry, possibly empty
    function mod:ensure_navmesh_geometry(t)
        local nav_world, nav_mesh = _current_nav_world()

        if not nav_world then
            _reset_geometry()
            last_nav_world = nil
            last_nav_data = nil
            last_gen_t = nil
            dirty = true

            return geometry
        end

        local nav_data = _dynamic_nav_data(nav_mesh)

        if nav_world ~= last_nav_world or nav_data ~= last_nav_data then
            _reset_geometry()
            last_nav_world = nav_world
            last_nav_data = nav_data
            last_gen_t = nil
            dirty = true
        end

        if dirty and nav_data ~= false and (nav_data == nil or _nav_data_ready(nav_data)) then
            local trigger = t and "draw" or "state_entry"

            t = tonumber(t) or 0

            if last_gen_t and t < last_gen_t then
                last_gen_t = nil
            end

            if not last_gen_t or (t - last_gen_t) >= NAVMESH_REGEN_COOLDOWN then
                if _build(nav_world, trigger) then
                    dirty = false
                end

                last_gen_t = t
            end
        end

        return geometry
    end

    --- Builds the navmesh on entering a mission when the first radar draw would build it anyway.
    -- Applies to the `live` source only, since `auto` may leave the slot to Strikemap, and not to
    -- game modes that spawn their navmesh during the mission (expeditions), whose data may still
    -- be incomplete. Every other case keeps building on the first draw.
    local function _prebuild_geometry()
        if not mod:is_enabled() or mod:get_map_geometry_source() ~= "live" then
            return
        end

        local state_manager = Managers and Managers.state
        local nav_mesh = state_manager and state_manager.nav_mesh

        if not nav_mesh or nav_mesh._dynamic_mesh_spawning or not mod:is_radar_runtime_game_mode_allowed() then
            return
        end

        mod:ensure_navmesh_geometry()
    end

    local previous_on_game_state_changed = mod.on_game_state_changed

    --- Starts the navmesh build as the mission state begins, after the previous handler.
    -- A build stalls its frame for tens of milliseconds. On the first radar draw that frame falls
    -- in the first seconds of play; here it is the one the loading screen closes on. A failed
    -- build stays pending for the radar draw to retry.
    -- string: status `enter` or `exit`
    -- string: state_name game state class name
    mod.on_game_state_changed = function(status, state_name)
        if previous_on_game_state_changed then
            previous_on_game_state_changed(status, state_name)
        end

        if status == "enter" and state_name == "GameplayStateRun" then
            local ok, failure = pcall(_prebuild_geometry)

            if not ok then
                _log_build_failure(failure)
            end
        end
    end

    --- Collects the geometry buckets around a point into a caller-owned list.
    -- Visits the centre cell and then square rings of cells outwards, up to the range (capped
    -- at `MAX_QUERY_CELL_REACH` rings). Entries past the returned count are stale.
    -- number: origin_x query centre x in world space
    -- number: origin_y query centre y in world space
    -- ?number: range query radius in metres
    -- tab: out_buckets list that receives the buckets
    -- treturn: int number of buckets written
    function mod:get_navmesh_nearby_buckets(origin_x, origin_y, range, out_buckets)
        local buckets = geometry.buckets
        local cell_size = geometry.cell_size
        local center_cell_x = math_floor(origin_x / cell_size)
        local center_cell_y = math_floor(origin_y / cell_size)
        local cell_reach = math_floor((tonumber(range) or 0) / cell_size) + 1
        local n = 0

        if cell_reach > MAX_QUERY_CELL_REACH then
            cell_reach = MAX_QUERY_CELL_REACH
        end

        local bucket = buckets[(center_cell_x + BUCKET_KEY_OFFSET) * BUCKET_KEY_STRIDE
            + (center_cell_y + BUCKET_KEY_OFFSET)]

        if bucket then
            n = n + 1
            out_buckets[n] = bucket
        end

        for ring = 1, cell_reach do
            local min_x = center_cell_x - ring
            local max_x = center_cell_x + ring
            local min_y = center_cell_y - ring
            local max_y = center_cell_y + ring
            local min_y_key = min_y + BUCKET_KEY_OFFSET
            local max_y_key = max_y + BUCKET_KEY_OFFSET

            for cell_x = min_x, max_x do
                local column = (cell_x + BUCKET_KEY_OFFSET) * BUCKET_KEY_STRIDE

                bucket = buckets[column + min_y_key]

                if bucket then
                    n = n + 1
                    out_buckets[n] = bucket
                end

                bucket = buckets[column + max_y_key]

                if bucket then
                    n = n + 1
                    out_buckets[n] = bucket
                end
            end

            local min_x_column = (min_x + BUCKET_KEY_OFFSET) * BUCKET_KEY_STRIDE
            local max_x_column = (max_x + BUCKET_KEY_OFFSET) * BUCKET_KEY_STRIDE

            for cell_y = min_y + 1, max_y - 1 do
                local row = cell_y + BUCKET_KEY_OFFSET

                bucket = buckets[min_x_column + row]

                if bucket then
                    n = n + 1
                    out_buckets[n] = bucket
                end

                bucket = buckets[max_x_column + row]

                if bucket then
                    n = n + 1
                    out_buckets[n] = bucket
                end
            end
        end

        return n
    end
end
