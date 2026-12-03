--- Draws the game's hostile fire, gas and slime patches and the Pox Gas zones over the radar's floor.
-- `Radar_hazard_patches.lua` keeps every patch as world rectangles, each with one height, and
-- `Radar_pox_gas.lua` keeps the mission's gas zones the same way. This layer projects them onto
-- the same view-aligned basis as the radar markers, north-up without a view direction as they
-- are, and submits each as two triangles through `Radar_triangle_clipper.lua`, in the colour of
-- the patch's family.
--
-- A rectangle is judged by its own height against the Radar player's, with the floor rules of
-- the map geometry layers. Within the current floor band it is drawn in the family's colour.
-- Farther up or down, but within the floor ranges, it is drawn in the faint look, a share of
-- that colour's opacity, so a patch on another deck never reads as one at the player's feet.
-- Beyond the floor ranges it is not drawn. A patch marked faint, the buildup of the Karnak
-- Twins' gas and a Pox Gas zone whose gas only warns, takes the faint look on every floor. The
-- Pox Gas zones are drawn first and the patches over them, so a fire inside the gas stays
-- readable. Within each, the faint rectangles are drawn first and the full ones over them, in
-- the order the patches appeared, so nothing changes place between frames where patches overlap.
--
-- Explicit module loaded by `ui/Radar_hud_element.lua` through `mod:io_dofile`; the chunk
-- returns `RadarHazardPatches`. The HUD element draws it on the map geometry layer, after the
-- floor plan when one is drawn and with every map geometry source, off included. It keeps no
-- patch data of its own, and a failing draw pauses the layer for a few seconds instead of
-- interrupting the marker draw. The chunk also loads `ui/Radar_pox_gas_indicator.lua` and hands
-- its draw on as `draw_pox_gas_indicator`, because the HUD element's main chunk has no room for
-- another module local.
-- module: Radar_hazard_patch_renderer
-- alias: RadarHazardPatches
-- author: LucLeto
local mod = get_mod("Radar")
local _clip_and_emit = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_triangle_clipper")
local RadarPoxGasIndicator = mod:io_dofile("Radar/scripts/mods/Radar/ui/Radar_pox_gas_indicator")

local Color = Color
local pcall = pcall
local tonumber = tonumber
local tostring = tostring
local type = type
local math_floor = math.floor
local math_huge = math.huge
local string_format = string.format
local Gui_triangle = Gui and Gui.triangle

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- Colour setting prefix of each hazard family, by the family index a patch carries (fire, gas,
-- slime, Tox Flamer fire and Pox Gas zone), and the colours used until the colour runtime is
-- available.
local FAMILY_COLOR_PREFIXES = {
    "radar_hazard_fire",
    "radar_hazard_gas",
    "radar_hazard_slime",
    "radar_hazard_tox_fire",
    "radar_navmesh_pox_gas",
}
local FAMILY_FALLBACK_COLORS = {
    { 110, 255, 120, 30 },
    { 100, 150, 215, 70 },
    { 110, 200, 160, 50 },
    { 130, 50, 255, 80 },
    { 90, 130, 220, 40 },
}
--- Number of engine colours a draw can need; a full and a faint look per family.
local FRAME_COLOR_SLOTS = 10
--- Share of a colour's opacity the faint look keeps.
local FAINT_OPACITY = 0.4
--- Floor rules of the map geometry layers; the half height of the current floor band around the
-- player, the default floor ranges in metres and the floor range of overview mode.
local CURRENT_FLOOR_HALF_DZ = 2.5
local DEFAULT_RANGE_ABOVE = 7
local DEFAULT_RANGE_BELOW = 7
local OVERVIEW_RANGE = 30
--- Seconds the layer stays paused after a draw error, and between debug count log lines.
local DRAW_FAILURE_COOLDOWN = 5
local METRICS_LOG_INTERVAL = 5

-- ----------------------------------------------------------------------------
-- Mutable state
-- ----------------------------------------------------------------------------

--- Engine colours of the running draw; slot `family * 2 - 1` holds the full look and
-- `family * 2` the faint one. False is a colour not made yet and nil one with no opacity. An
-- engine colour does not outlive its frame, so every draw starts with all slots false.
local _frame_colors = { false, false, false, false, false, false, false, false, false, false }
--- Draw timing and failure state; a gameplay time lower than the last draw means a new session.
local _last_draw_t = -math_huge
local _failed_until_t = -math_huge
local _last_failure_message = nil
local _next_metrics_log_t = 0

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

local function _is_finite(v)
    return type(v) == "number" and v == v and v ~= math_huge and v ~= -math_huge
end

--- Clamps a configured floor range to 1 to 30 metres, the range of its settings slider.
-- The map geometry layers clamp the same settings the same way.
-- param: value setting value
-- number: fallback value used when the setting is not a number
-- treturn: number
local function _clamp_range(value, fallback)
    value = tonumber(value) or fallback

    if value < 1 then
        value = 1
    elseif value > 30 then
        value = 30
    end

    return value
end

--- Returns how far above and below the player patches are drawn; the floor ranges of the map geometry.
-- treturn: number range above in metres
-- treturn: number range below in metres
local function _configured_ranges()
    if mod:is_overview_mode_active() then
        return OVERVIEW_RANGE, OVERVIEW_RANGE
    end

    return _clamp_range(mod:get("navmesh_range_above"), DEFAULT_RANGE_ABOVE),
        _clamp_range(mod:get("navmesh_range_below"), DEFAULT_RANGE_BELOW)
end

--- Returns the engine colour of a family's look in the running draw, made on first use.
-- int: family family index of a patch
-- bool: faint whether the faint look is asked for
-- treturn: ?Color nil when the look has no opacity and is not drawn
local function _frame_color(family, faint)
    local slot = faint and family * 2 or family * 2 - 1
    local color = _frame_colors[slot]

    if color == false then
        local get_radar_color = mod.get_radar_color
        local fallback = FAMILY_FALLBACK_COLORS[family]
        local widget_color = get_radar_color and get_radar_color(mod, FAMILY_COLOR_PREFIXES[family], fallback)
            or fallback
        local alpha = tonumber(widget_color[1]) or 0

        if faint then
            alpha = math_floor(alpha * FAINT_OPACITY + 0.5)
        end

        color = alpha > 0 and Color(alpha, widget_color[2] or 255, widget_color[3] or 255, widget_color[4] or 255)
            or nil
        _frame_colors[slot] = color
    end

    return color
end

--- Projects and draws the patches for one frame; run inside `pcall` by `RadarHazardPatches.draw`.
-- A patch and a rectangle that cannot reach the radar shape or the floor ranges are skipped
-- before anything is projected; the shape test takes the point of the rectangle nearest to the
-- player, against the range for a circle and against the square's diagonal otherwise, and the
-- clipper cuts what remains to the shape. The Pox Gas zones are drawn before the patches, and
-- for each of the two the first pass draws the faint rectangles and the second the full ones.
-- In debug mode the counts of a draw are written at most every `METRICS_LOG_INTERVAL` seconds.
-- tab: ui_renderer active UI renderer
-- number: t gameplay time
-- tab: player_pos Radar player position
-- ?Quaternion: rotation camera rotation the radar is aligned to
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: projection_radius radar radius in unscaled UI pixels
-- number: range radar range in metres
-- ?number: z layer offset above the pass start layer
-- string: radar_style radar style; anything but `circle` is clipped as a square
-- ?tab: zones Pox Gas zones from `mod:get_pox_gas_patches`
-- ?int: zone_count number of zones
-- ?tab: patches patches from `mod:get_hazard_patches`
-- ?int: patch_count number of patches
local function _draw_patches(ui_renderer, t, player_pos, rotation, center_x, center_y, projection_radius, range, z,
                             radar_style, zones, zone_count, patches, patch_count)
    if not player_pos then
        return
    end

    range = tonumber(range) or 0
    projection_radius = tonumber(projection_radius) or 0

    if range <= 0 or projection_radius <= 0 then
        return
    end

    local origin_x = player_pos.x
    local origin_y = player_pos.y
    local origin_z = player_pos.z

    if not _is_finite(origin_x) or not _is_finite(origin_y) or not _is_finite(origin_z) then
        return
    end

    local gui = ui_renderer.gui

    if not gui then
        return
    end

    local radar_scale = projection_radius / range
    local radar_projection_forward = mod.radar_projection_forward
    local forward_x, forward_y = nil, nil

    if radar_projection_forward then
        forward_x, forward_y = radar_projection_forward(mod, rotation)
    end

    local right_x, right_y = radar_scale, 0
    local down_x, down_y = 0, -radar_scale

    if forward_x and forward_y then
        right_x = forward_y * radar_scale
        right_y = -forward_x * radar_scale
        down_x = -forward_x * radar_scale
        down_y = -forward_y * radar_scale
    end

    local is_circle = radar_style == "circle"
    local range_above, range_below = _configured_ranges()
    local reach_sq = is_circle and range * range or range * range * 2
    local render_settings = ui_renderer.render_settings
    local layer = (render_settings and render_settings.start_layer or 0) + (tonumber(z) or 0)
    local ui_scale = ui_renderer.scale or 1
    local limit = projection_radius
    local limit_sq = limit * limit
    local clip_and_emit = _clip_and_emit
    local frame_colors = _frame_colors
    local current_half = CURRENT_FLOOR_HALF_DZ
    local drawn = 0
    local drawn_full = 0
    local drawn_faint = 0
    local drawn_zone_rects = 0

    for slot = 1, FRAME_COLOR_SLOTS do
        frame_colors[slot] = false
    end

    for source = 1, 2 do
        local list, list_count = patches, patch_count

        if source == 1 then
            list, list_count = zones, zone_count
        end

        for pass = 1, list ~= nil and 2 or 0 do
            local want_faint = pass == 1

            for p = 1, list_count do
                local patch = list[p]
                local rect_count = patch.rect_count
                local always_faint = patch.faint

                if rect_count > 0 and (want_faint or not always_faint)
                    and patch.max_z - origin_z >= -range_below and patch.min_z - origin_z <= range_above then
                    local near_x = origin_x < patch.min_x and patch.min_x - origin_x
                        or origin_x > patch.max_x and origin_x - patch.max_x or 0
                    local near_y = origin_y < patch.min_y and patch.min_y - origin_y
                        or origin_y > patch.max_y and origin_y - patch.max_y or 0

                    if near_x * near_x + near_y * near_y <= reach_sq then
                        local rects = patch.rects
                        local color = false

                        for r = 0, rect_count * 5 - 5, 5 do
                            local dz = rects[r + 5] - origin_z

                            if dz <= range_above and dz >= -range_below
                                and (always_faint or dz > current_half or dz < -current_half) == want_faint then
                                local x0 = rects[r + 1]
                                local y0 = rects[r + 2]
                                local x1 = rects[r + 3]
                                local y1 = rects[r + 4]

                                near_x = origin_x < x0 and x0 - origin_x or origin_x > x1 and origin_x - x1 or 0
                                near_y = origin_y < y0 and y0 - origin_y or origin_y > y1 and origin_y - y1 or 0

                                if near_x * near_x + near_y * near_y <= reach_sq then
                                    if color == false then
                                        color = _frame_color(patch.family, want_faint)
                                    end

                                    if color == nil then
                                        break
                                    end

                                    local dx0 = x0 - origin_x
                                    local dy0 = y0 - origin_y
                                    local dx1 = x1 - origin_x
                                    local dy1 = y1 - origin_y
                                    local sx1 = dx0 * right_x + dy0 * right_y
                                    local sy1 = dx0 * down_x + dy0 * down_y
                                    local sx3 = dx1 * right_x + dy1 * right_y
                                    local sy3 = dx1 * down_x + dy1 * down_y

                                    drawn = drawn + clip_and_emit(gui, layer, color, is_circle, limit, limit_sq,
                                        ui_scale, center_x, center_y, sx1, sy1, dx1 * right_x + dy0 * right_y,
                                        dx1 * down_x + dy0 * down_y, sx3, sy3)
                                    drawn = drawn + clip_and_emit(gui, layer, color, is_circle, limit, limit_sq,
                                        ui_scale, center_x, center_y, sx1, sy1, sx3, sy3,
                                        dx0 * right_x + dy1 * right_y, dx0 * down_x + dy1 * down_y)

                                    if want_faint then
                                        drawn_faint = drawn_faint + 1
                                    else
                                        drawn_full = drawn_full + 1
                                    end

                                    if source == 1 then
                                        drawn_zone_rects = drawn_zone_rects + 1
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    mod:radar_profiler_value("draw_hazard_triangles", drawn)

    if mod:get("debug_mode") == true
        and not (t < _next_metrics_log_t and _next_metrics_log_t - t <= METRICS_LOG_INTERVAL) then
        _next_metrics_log_t = t + METRICS_LOG_INTERVAL
        mod:info(string_format(
            "[Radar] hazard layer | patches=%d pox_gas=%d full=%d faint=%d triangles=%d floors=+%.1f/-%.1f",
            patch_count or 0, drawn_zone_rects, drawn_full, drawn_faint, drawn, range_above, range_below))
    end
end

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- Module interface consumed by `ui/Radar_hud_element.lua`.
local RadarHazardPatches = {}

--- Returns whether there is a hazard patch or a Pox Gas zone to draw this frame.
-- True while `Gui.triangle` exists and a followed patch or a gas zone has a rectangle, whatever
-- the map geometry source is. The HUD element then draws the radar frame in two parts around
-- the layer.
-- treturn: bool
function RadarHazardPatches.is_active()
    if Gui_triangle == nil then
        return false
    end

    local get_hazard_patches = mod.get_hazard_patches

    if get_hazard_patches ~= nil and get_hazard_patches(mod) ~= nil then
        return true
    end

    local get_pox_gas_patches = mod.get_pox_gas_patches

    return get_pox_gas_patches ~= nil and get_pox_gas_patches(mod) ~= nil
end

--- Draws the hazard patch layer, isolating failures from the rest of the radar.
-- A gameplay time lower than the previous draw is treated as a new session and resets the
-- failure pause. A draw error pauses the layer for `DRAW_FAILURE_COOLDOWN` seconds and is logged
-- once per distinct message in debug mode.
-- tab: ui_renderer active UI renderer
-- ?number: t gameplay time
-- ?tab: player_pos Radar player position
-- ?Quaternion: rotation camera rotation
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: projection_radius radar radius in unscaled UI pixels
-- number: range radar range in metres
-- ?number: z layer offset above the pass start layer
-- string: radar_style radar style
function RadarHazardPatches.draw(ui_renderer, t, player_pos, rotation, center_x, center_y, projection_radius, range, z,
                                 radar_style)
    if not Gui_triangle or not ui_renderer then
        return
    end

    local get_hazard_patches = mod.get_hazard_patches
    local get_pox_gas_patches = mod.get_pox_gas_patches
    local patches, patch_count = nil, nil
    local zones, zone_count = nil, nil

    if get_hazard_patches then
        patches, patch_count = get_hazard_patches(mod)
    end

    if get_pox_gas_patches then
        zones, zone_count = get_pox_gas_patches(mod)
    end

    if patches == nil and zones == nil then
        return
    end

    t = tonumber(t) or 0

    if t < _last_draw_t then
        _failed_until_t = -math_huge
        _next_metrics_log_t = 0
    end

    _last_draw_t = t

    if t < _failed_until_t then
        return
    end

    local ok, err = pcall(_draw_patches, ui_renderer, t, player_pos, rotation, center_x, center_y, projection_radius,
        range, z, radar_style, zones, zone_count, patches, patch_count)

    if not ok then
        _failed_until_t = t + DRAW_FAILURE_COOLDOWN

        if mod:get("debug_mode") == true then
            local message = tostring(err)

            if message ~= _last_failure_message then
                _last_failure_message = message
                mod:info(string_format("[Radar] hazard layer draw failed (layer paused %ds): %s",
                    DRAW_FAILURE_COOLDOWN, message))
            end
        end
    end
end

--- Draws the Pox Gas hazard indicator beside the radar; see `ui/Radar_pox_gas_indicator.lua`.
RadarHazardPatches.draw_pox_gas_indicator = RadarPoxGasIndicator.draw

return RadarHazardPatches
