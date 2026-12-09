--- Draws the game's fire, gas and slime patches, the Pox Gas zones, electric floors and shrine areas over the radar's floor.
-- `Radar_hazard_patches.lua` keeps every patch as world rectangles, each with one height, and
-- `Radar_pox_gas.lua` keeps the mission's gas zones, `Radar_electric_floors.lua` the live
-- electric floors and `Radar_events.lua` the areas the Defend the Faithful shrines grant their
-- buff in the same way. This layer projects them onto the same view-aligned basis as the radar
-- markers, north-up without a view direction as they are, and submits each as two triangles
-- through `Radar_triangle_clipper.lua`, in the colour of the patch's family.
--
-- A rectangle is judged by its own height against the Radar player's, with the floor rules of
-- the map geometry layers. Within the current floor band it is drawn in the family's colour.
-- Farther up or down, but within the floor ranges, it is drawn in the faint look, a share of
-- that colour's opacity, so a patch on another deck never reads as one at the player's feet.
-- Beyond the floor ranges it is not drawn. A patch marked faint, the buildup of the Karnak
-- Twins' gas, a Pox Gas zone whose gas only warns and an electric floor while it charges, takes
-- the faint look on every floor. The shrine areas are drawn first, the Pox Gas zones over them,
-- the electric floors over those and the patches over all three, so a fire inside the gas or on a
-- live floor stays readable, and a hazard inside a shrine's area too. Within
-- each, the faint rectangles are drawn first and the full ones over them, in
-- the order the patches appeared, so nothing changes place between frames where patches overlap.
--
-- Over the patches the layer draws the hazard zones of `Radar_hazard_zones.lua`; the Karnak
-- Twins' mines, Voltaic Storm strikes, Dust Vortices, barrel blasts and Rodin Karnak's rings in
-- Spillway. A zone is a filled disc, an outline or both around its centre, each tessellated in the
-- radar's pixels and sent through the same clipper, so a zone is cut at the radar edge instead of
-- vanishing there the way a marker's radius icon does. A fill takes half its colour's opacity and
-- an outline all of it.
-- A mine is filled up to its blast outline, since its blast hurts in full that far, and a vortex's
-- grab zone runs on to its pull outline in a lighter band, so its zones read apart without a gap
-- between them. A zone is drawn in full while it may reach the player, a blast, a mine's, a
-- strike's or a barrel's, while it may hit them, and a vortex while it may pull them in, from as
-- far above the player's feet as its `reach_above` to as far below them as its `reach_below`,
-- beyond the floor ranges too. Farther up or down it is drawn in the faint look within the floor
-- ranges and not at all beyond them. A zone is faint on every floor while it is not dangerous;
-- a mine before it arms, a vortex while it starts up or dies down. A strike's fill grows from its
-- centre as the bolt nears, over a faint disc of its full size. The zones of a mine, a strike and a
-- vortex carry the same warning icon in their middle, in the zone's colour over eight dark copies of
-- itself one pixel off in each direction, which outline it so it reads on its zone, above the frame
-- and below the markers. The icon spans no more than three fifths of its zone's width, down to a
-- smallest size, so a zone zoomed out still shows around it and a strike's fill is seen growing;
-- zoomed out past that size, the icon covers more of its zone, and all of it once the zone is
-- narrower than the smallest size.
-- Rodin Karnak's dance burns everywhere but its safe ring, so it is filled from its middle to the
-- safe ring and from there out to its outermost ring, with the safe ring outlined on both sides
-- and no icon, since the boss dances in its middle. Its middle, which burns all along, takes the
-- zone's look, and the rest of the fill the faint look until the rings burn. Its outlines flash
-- until then, faster as the burn nears. The game measures the rings from the middle in three
-- directions, so each is drawn where it meets the player's height, closer to the middle above or
-- below it, and nothing is drawn where no ring reaches that height.
-- While a mine's or a barrel's fuse runs, its outline and its icon flash in the yellow the Pox Gas
-- indicator blinks with. A barrel's outline takes the colour of its marker, which flashes with it
-- through `flash_marker_visual`, and goes with that marker; it is drawn only while the barrel lies
-- within the radar range, which drops the marker beyond it, and at any range in the centered
-- overview, which keeps it. The zones and the fuses are timed in gameplay time, which the layer asks
-- `mod:get_hazard_time` for; the time the HUD draws with is the game's main clock, which runs
-- since the game started and must not be compared with them.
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
local UIRenderer = require("scripts/managers/ui/ui_renderer")

local Color = Color
local pairs = pairs
local pcall = pcall
local tonumber = tonumber
local tostring = tostring
local type = type
local math_cos = math.cos
local math_floor = math.floor
local math_huge = math.huge
local math_pi = math.pi
local math_sin = math.sin
local math_sqrt = math.sqrt
local string_format = string.format
local Gui_triangle = Gui and Gui.triangle
local _flash_shown = RadarPoxGasIndicator.warning_flash_shown

local table_clear = table.clear or function(t)
    for k in pairs(t) do
        t[k] = nil
    end
end

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- Colour setting prefix of each hazard family, by the family index a patch carries (fire, gas,
-- slime, Tox Flamer fire, Pox Gas zone, electric floor and Defend the Faithful shrine area), and
-- the colours used until the colour runtime is available.
local FAMILY_COLOR_PREFIXES = {
    "radar_hazard_fire",
    "radar_hazard_gas",
    "radar_hazard_slime",
    "radar_hazard_tox_fire",
    "radar_navmesh_pox_gas",
    "radar_hazard_electric_floor",
    "radar_saints_grudge_shrine_area",
}
local FAMILY_FALLBACK_COLORS = {
    { 110, 255, 120, 30 },
    { 100, 150, 215, 70 },
    { 110, 200, 160, 50 },
    { 130, 50, 255, 80 },
    { 90, 130, 220, 40 },
    { 110, 120, 120, 255 },
    { 80, 192, 160, 0 },
}
--- Number of engine colours a draw can need; a full and a faint look per family.
local FRAME_COLOR_SLOTS = 14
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

--- The warning icon in the middle of a mine's, a strike's and a vortex's zone, the kinds that carry
-- one. A barrel's zone has none, since its marker is drawn there, and neither has a dance's, whose
-- boss dances in its middle.
local ZONE_ICON = "content/ui/materials/icons/circumstances/placeholder"
local ZONE_ICON_KINDS = { true, true, true, false, false, false }
--- Colour setting prefix of each zone kind with a colour of its own, the marker kind whose colour
-- a barrel's outline takes, and the colours used until the colour runtime is available.
local ZONE_COLOR_PREFIXES = { "radar_hazard_twin_mine", "radar_hazard_voltaic_storm", "radar_hazard_dust_vortex",
    false, false, "radar_hazard_spillway_rings" }
local ZONE_MARKER_KINDS = { false, false, false, "hazard_explosive_barrel", "hazard_fire_barrel", false }
local ZONE_FALLBACK_COLORS = {
    { 220, 255, 45, 35 },
    { 200, 80, 170, 255 },
    { 200, 230, 190, 110 },
    { 255, 205, 156, 77 },
    { 255, 255, 110, 0 },
    { 200, 230, 60, 200 },
}
--- The parts of a zone kind, each in a full and a faint version, by the first of their two colour
-- slots; its fill, the band from its fill out to its outline, its outline and its outline in a flash.
local PART_FILL = 0
local PART_BAND = 2
local PART_RING = 4
local PART_FLASH_RING = 6
--- Number of engine colours a zone draw can need; a full and a faint version of each part per kind.
local ZONE_COLOR_SLOTS = 48
--- Share of a zone colour's opacity its fills keep, and the share of that its bands keep; its
-- outlines and icons keep all of it.
local ZONE_FILL_OPACITY = 0.5
local ZONE_BAND_OPACITY = 0.5
--- How far a zone kind's fill reaches towards its outline; its own radius, up to the outline, up
-- to the outline through a lighter band, or everywhere but between its fill radius and its outline.
-- A mine's blast hurts in full out to its outline, a vortex grabs within its fill and pulls within
-- its outline, and a dance burns everywhere but its safe ring.
local FILL_OWN_RADIUS = 0
local FILL_UP_TO_RING = 1
local FILL_BAND_TO_RING = 2
local FILL_AROUND_RING = 3
local ZONE_FILL_MODES = { FILL_UP_TO_RING, FILL_OWN_RADIUS, FILL_BAND_TO_RING, FILL_OWN_RADIUS, FILL_OWN_RADIUS,
    FILL_AROUND_RING }
--- Width of a zone's outline in UI pixels.
local ZONE_RING_WIDTH = 2
--- Circle tessellation; the longest segment in UI pixels, and the segment counts to choose from.
local ZONE_SEGMENT_LENGTH = 8
local ZONE_SEGMENT_COUNTS = { 12, 16, 24, 32, 48 }
--- A disc or an outline with a smaller radius in UI pixels is left out.
local ZONE_MIN_RADIUS = 1
--- Size of a zone's icon in UI pixels at an icon scale of 1, the limits of its size, and the
-- largest share of its zone's width it spans; the zone's fill or outline, whichever is wider.
local ZONE_ICON_SIZE = 32
local ZONE_ICON_MIN_SIZE = 12
local ZONE_ICON_MAX_SIZE = 96
local ZONE_ICON_SHARE = 0.6
--- Layers the zone icons' dark outlines are drawn above the hazard layer's own, above the frame and
-- below the markers; each icon is drawn one layer above its outline.
local ZONE_ICON_LAYER_OFFSET = 4
--- The dark outline of a zone icon; copies of the icon, one pixel off in each of the eight
-- directions, in black at this opacity for an icon of full opacity and at its share for a fainter one.
local ZONE_ICON_OUTLINE_COPIES = 8
local ZONE_ICON_OUTLINE_X = { -1, 0, 1, -1, 1, -1, 0, 1 }
local ZONE_ICON_OUTLINE_Y = { -1, -1, -1, 0, 0, 1, 1, 1 }
local ZONE_ICON_OUTLINE_ALPHA = 120
--- The red, green and blue of a flash, the yellow of the Pox Gas indicator's potential danger state
-- that the indicator blinks with, which icons, outlines and barrel markers take in each flash. The
-- opacity is that of the zone's or the marker's own colour.
local FLASH_RGB = { 255, 205, 0 }
--- Seconds a barrel's fuse runs, over which its marker's flash speeds up.
local BARREL_FUSE_TIME = 3
local SQRT_2 = math_sqrt(2)

-- ----------------------------------------------------------------------------
-- Mutable state
-- ----------------------------------------------------------------------------

--- Engine colours of the running draw; slot `family * 2 - 1` holds the full look and
-- `family * 2` the faint one. False is a colour not made yet and nil one with no opacity. An
-- engine colour does not outlive its frame, so every draw starts with all slots false.
local _frame_colors = { false, false, false, false, false, false, false, false, false, false, false, false }
--- Draw timing and failure state; a gameplay time lower than the last draw means a new session.
local _last_draw_t = -math_huge
local _failed_until_t = -math_huge
local _last_failure_message = nil
local _next_metrics_log_t = 0

--- Engine colours of the running zone draw; slot `(kind - 1) * 8 + part + 1` holds the full
-- version of a part and the slot after it the faint one, false and nil as for patches.
local _zone_frame_colors = {
    false, false, false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
}
--- Per zone of the running draw; its look (0 not drawn, 1 the full look, 2 the faint one), its
-- centre in radar pixels and whether its flash shows. Entries past the zone count are stale.
local _zone_looks = {}
local _zone_xs = {}
local _zone_ys = {}
local _zone_flashes = {}
--- The projection values of the running draw the zone passes read.
local _basis = {
    origin_x = 0,
    origin_y = 0,
    origin_z = 0,
    right_x = 0,
    right_y = 0,
    down_x = 0,
    down_y = 0,
    scale = 0,
    reach = 0,
    range = 0,
    range_above = 0,
    range_below = 0,
}

--- The unit circles the zones are tessellated with, one per segment count, each `{ n, x, y }`
-- with `n + 1` points, the last one the first again.
local _unit_circles = {}

for c = 1, #ZONE_SEGMENT_COUNTS do
    local n = ZONE_SEGMENT_COUNTS[c]
    local xs, ys = {}, {}

    for i = 1, n do
        local angle = (i - 1) * 2 * math_pi / n

        xs[i] = math_cos(angle)
        ys[i] = math_sin(angle)
    end

    xs[n + 1] = xs[1]
    ys[n + 1] = ys[1]
    _unit_circles[c] = { n = n, x = xs, y = ys }
end

--- Scratch position, size and colour of a zone icon's texture draws, and the colour of its outline.
local _icon_position = { 0, 0, 0 }
local _icon_size = { 0, 0 }
local _icon_color = { 255, 255, 255, 255 }
local _icon_outline_color = { 0, 0, 0, 0 }

--- The flashing copy of a marker's visual and its colour in `FLASH_RGB`, reused by every flash.
local _flash_visual = {}
local _flash_color = { 255, FLASH_RGB[1], FLASH_RGB[2], FLASH_RGB[3] }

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

--- Returns how far above and below the player patches are drawn, and whether the overview is open.
-- The floor ranges are those of the map geometry, and 30 m each in the centered overview.
-- treturn: number range above in metres
-- treturn: number range below in metres
-- treturn: bool whether the centered overview is open
local function _configured_ranges()
    if mod:is_overview_mode_active() then
        return OVERVIEW_RANGE, OVERVIEW_RANGE, true
    end

    return _clamp_range(mod:get("navmesh_range_above"), DEFAULT_RANGE_ABOVE),
        _clamp_range(mod:get("navmesh_range_below"), DEFAULT_RANGE_BELOW), false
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

-- ----------------------------------------------------------------------------
-- Hazard zones
-- ----------------------------------------------------------------------------

--- Returns the time the hazard zones and the barrel fuses are timed in; see `mod:get_hazard_time`.
-- treturn: ?number gameplay time, nil without the zone module or before the gameplay timer exists
local function _hazard_time()
    local get_hazard_time = mod.get_hazard_time
    local now = get_hazard_time and get_hazard_time(mod)

    return type(now) == "number" and now or nil
end

--- Returns the configured colour of a zone kind; its own colour, or a barrel's marker colour.
-- int: kind zone kind
-- treturn: tab ARGB colour, shared and only to be read
local function _zone_widget_color(kind)
    local fallback = ZONE_FALLBACK_COLORS[kind]
    local prefix = ZONE_COLOR_PREFIXES[kind]

    if prefix then
        local get_radar_color = mod.get_radar_color

        return get_radar_color and get_radar_color(mod, prefix, fallback) or fallback
    end

    local get_marker_color = mod.get_marker_color

    return get_marker_color and get_marker_color(mod, ZONE_MARKER_KINDS[kind], fallback) or fallback
end

--- Returns the engine colour of a part of a zone kind in the running draw, made on first use.
-- A fill keeps `ZONE_FILL_OPACITY` of the colour's opacity, a band `ZONE_BAND_OPACITY` of that
-- and an outline all of it, in `FLASH_RGB` while it flashes; the faint version keeps
-- `FAINT_OPACITY` of that.
-- int: kind zone kind
-- int: part `PART_FILL`, `PART_BAND`, `PART_RING` or `PART_FLASH_RING`
-- bool: faint whether the faint version is asked for
-- treturn: ?Color nil when the part has no opacity and is not drawn
local function _zone_frame_color(kind, part, faint)
    local slot = (kind - 1) * 8 + part + (faint and 2 or 1)
    local color = _zone_frame_colors[slot]

    if color == false then
        local widget_color = _zone_widget_color(kind)
        local alpha = tonumber(widget_color[1]) or 0
        local r, g, b = widget_color[2] or 255, widget_color[3] or 255, widget_color[4] or 255

        if part == PART_FILL then
            alpha = alpha * ZONE_FILL_OPACITY
        elseif part == PART_BAND then
            alpha = alpha * ZONE_FILL_OPACITY * ZONE_BAND_OPACITY
        elseif part == PART_FLASH_RING then
            r, g, b = FLASH_RGB[1], FLASH_RGB[2], FLASH_RGB[3]
        end

        if faint then
            alpha = alpha * FAINT_OPACITY
        end

        alpha = math_floor(alpha + 0.5)
        color = alpha > 0 and Color(alpha, r, g, b) or nil
        _zone_frame_colors[slot] = color
    end

    return color
end

--- Returns the unit circle a circle of a radius is tessellated with; segments no longer than `ZONE_SEGMENT_LENGTH`.
-- number: radius radius in UI pixels
-- treturn: tab unit circle `{ n, x, y }`
local function _circle_for(radius)
    local wanted = 2 * math_pi * radius / ZONE_SEGMENT_LENGTH
    local circles = _unit_circles
    local last = #ZONE_SEGMENT_COUNTS

    for c = 1, last - 1 do
        local circle = circles[c]

        if circle.n >= wanted then
            return circle
        end
    end

    return circles[last]
end

--- Returns whether a circle around a radar-local point reaches into the radar's shape.
-- number: cx circle centre x offset from the radar centre
-- number: cy circle centre y offset from the radar centre
-- number: radius radius in UI pixels
-- bool: is_circle whether the radar is a circle, otherwise a square
-- number: limit radar radius or half side
-- treturn: bool
local function _circle_reaches_radar(cx, cy, radius, is_circle, limit)
    if is_circle then
        local reach = limit + radius

        return cx * cx + cy * cy <= reach * reach
    end

    return cx - radius <= limit and cx + radius >= -limit and cy - radius <= limit and cy + radius >= -limit
end

--- Draws a filled disc through the clipper; a fan of triangles around its centre.
-- tab: gui GUI to draw into
-- int: layer GUI draw layer
-- param: color engine colour
-- bool: is_circle whether the radar is a circle
-- number: limit radar radius or half side in UI pixels
-- number: limit_sq `limit` squared
-- number: ui_scale UI scale of the screen positions
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: cx disc centre x offset from the radar centre
-- number: cy disc centre y offset from the radar centre
-- number: radius disc radius in UI pixels
-- ?tab: circle unit circle to tessellate with, by default the one `_circle_for` gives the radius
-- treturn: int number of `Gui.triangle` calls made
local function _draw_disc(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y, cx, cy, radius,
                          circle)
    if radius < ZONE_MIN_RADIUS or not _circle_reaches_radar(cx, cy, radius, is_circle, limit) then
        return 0
    end

    circle = circle or _circle_for(radius)

    local xs, ys = circle.x, circle.y
    local clip_and_emit = _clip_and_emit
    local prev_x = cx + radius
    local prev_y = cy
    local drawn = 0

    for i = 2, circle.n + 1 do
        local x = cx + xs[i] * radius
        local y = cy + ys[i] * radius

        drawn = drawn + clip_and_emit(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y, cx,
            cy, prev_x, prev_y, x, y)
        prev_x = x
        prev_y = y
    end

    return drawn
end

--- Draws a band between two radii through the clipper; two triangles per segment of its circle.
-- A band that lies wholly outside the radar, or wholly around it, draws nothing, and so does a
-- segment that lies past one side of the radar's square.
-- tab: gui GUI to draw into
-- int: layer GUI draw layer
-- param: color engine colour
-- bool: is_circle whether the radar is a circle
-- number: limit radar radius or half side in UI pixels
-- number: limit_sq `limit` squared
-- number: ui_scale UI scale of the screen positions
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: cx band centre x offset from the radar centre
-- number: cy band centre y offset from the radar centre
-- number: inner inner radius in UI pixels
-- number: outer outer radius in UI pixels
-- ?tab: circle unit circle to tessellate with, by default the one `_circle_for` gives the outer radius
-- treturn: int number of `Gui.triangle` calls made
local function _draw_band(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y, cx, cy, inner,
                          outer, circle)
    if not _circle_reaches_radar(cx, cy, outer, is_circle, limit) then
        return 0
    end

    if inner < 0 then
        inner = 0
    end

    local corner = is_circle and limit or limit * SQRT_2
    local hole = inner - corner

    if hole > 0 and cx * cx + cy * cy < hole * hole then
        return 0
    end

    circle = circle or _circle_for(outer)

    local xs, ys = circle.x, circle.y
    local clip_and_emit = _clip_and_emit
    local prev_ix, prev_iy = cx + inner, cy
    local prev_ox, prev_oy = cx + outer, cy
    local drawn = 0

    for i = 2, circle.n + 1 do
        local ux = xs[i]
        local uy = ys[i]
        local ix, iy = cx + ux * inner, cy + uy * inner
        local ox, oy = cx + ux * outer, cy + uy * outer

        if not (prev_ix > limit and ix > limit and prev_ox > limit and ox > limit)
            and not (prev_ix < -limit and ix < -limit and prev_ox < -limit and ox < -limit)
            and not (prev_iy > limit and iy > limit and prev_oy > limit and oy > limit)
            and not (prev_iy < -limit and iy < -limit and prev_oy < -limit and oy < -limit) then
            drawn = drawn + clip_and_emit(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y,
                prev_ix, prev_iy, prev_ox, prev_oy, ox, oy)
            drawn = drawn + clip_and_emit(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y,
                prev_ix, prev_iy, ox, oy, ix, iy)
        end

        prev_ix, prev_iy = ix, iy
        prev_ox, prev_oy = ox, oy
    end

    return drawn
end

--- Draws an outline through the clipper; a band of `ZONE_RING_WIDTH` pixels centred on the radius.
-- tab: gui GUI to draw into
-- int: layer GUI draw layer
-- param: color engine colour
-- bool: is_circle whether the radar is a circle
-- number: limit radar radius or half side in UI pixels
-- number: limit_sq `limit` squared
-- number: ui_scale UI scale of the screen positions
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: cx outline centre x offset from the radar centre
-- number: cy outline centre y offset from the radar centre
-- number: radius outline radius in UI pixels
-- ?tab: circle unit circle to tessellate with, by default the one `_circle_for` gives the outline's outer edge
-- treturn: int number of `Gui.triangle` calls made
local function _draw_ring(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y, cx, cy, radius,
                          circle)
    if radius < ZONE_MIN_RADIUS then
        return 0
    end

    local half = ZONE_RING_WIDTH * 0.5

    return _draw_band(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y, cx, cy,
        radius - half, radius + half, circle)
end

--- Returns where a circle around a dance's centre meets the player's height, in UI pixels; 0 where it does not.
-- The game measures a dance's rings from its centre in all three directions, so at a height `dz`
-- above or below the centre a ring of radius `r` lies at the square root of `r * r - dz * dz`.
-- number: radius radius in metres
-- number: dz_sq the height between the player's feet and the centre, squared
-- number: scale UI pixels per metre
-- treturn: number radius in UI pixels
local function _cut_radius(radius, dz_sq, scale)
    local cut = radius * radius - dz_sq

    return cut > 0 and math_sqrt(cut) * scale or 0
end

--- Draws the fill of a zone that hurts everywhere but between its fill radius and its outline; a dance's.
-- The fill runs from the centre to the inner edge of the outline drawn at the fill radius, and from
-- the outer edge of the outline out to the zone's outer radius, all on the circle of the outer
-- radius, which the outlines take too, so they meet without a seam. The core within the core radius
-- takes the zone's look and the rest of the fill takes it only while the zone burns, the faint
-- look before; where both take the same look the inner disc is one piece. Each radius is the one
-- `_cut_radius` gives at the player's height, so where the outline's circle does not reach that
-- height, everything out to the outer radius is filled.
-- tab: gui GUI to draw into
-- int: layer GUI draw layer
-- int: kind zone kind
-- bool: burning whether the zone burns
-- bool: faint whether the zone takes the faint look
-- bool: want_faint whether this pass draws the faint parts
-- bool: is_circle whether the radar is a circle
-- number: limit radar radius or half side in UI pixels
-- number: limit_sq `limit` squared
-- number: ui_scale UI scale of the screen positions
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: cx zone centre x offset from the radar centre
-- number: cy zone centre y offset from the radar centre
-- number: fill fill radius in UI pixels, the inner edge of the safe ring
-- number: ring outline radius in UI pixels, the outer edge of the safe ring
-- number: core core radius in UI pixels
-- number: outer outer radius in UI pixels
-- tab: circle unit circle to tessellate with
-- treturn: int number of `Gui.triangle` calls made
local function _draw_gap_fill(gui, layer, kind, burning, faint, want_faint, is_circle, limit, limit_sq, ui_scale,
                              center_x, center_y, cx, cy, fill, ring, core, outer, circle)
    local half = ZONE_RING_WIDTH * 0.5
    local inner = fill - half
    local outer_edge = ring > 0 and ring + half or 0
    local rest_faint = faint or not burning
    local drawn = 0

    if core > inner or rest_faint == faint then
        core = inner
    end

    if want_faint == faint and core > 0 then
        local color = _zone_frame_color(kind, PART_FILL, faint)

        if color then
            drawn = drawn + _draw_disc(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y, cx,
                cy, core, circle)
        end
    end

    if want_faint == rest_faint then
        local color = _zone_frame_color(kind, PART_FILL, rest_faint)

        if color then
            if inner > core then
                drawn = drawn + _draw_band(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y,
                    cx, cy, core, inner, circle)
            end

            if outer > outer_edge then
                drawn = drawn + _draw_band(gui, layer, color, is_circle, limit, limit_sq, ui_scale, center_x, center_y,
                    cx, cy, outer_edge, outer, circle)
            end
        end
    end

    return drawn
end

--- Draws a zone's icon on its centre, over its dark outline.
-- The icon takes the zone's colour, or `FLASH_RGB` while it flashes, at the full opacity of the
-- zone's colour, and at the faint share of that opacity in the faint look. Its outline is
-- `ZONE_ICON_OUTLINE_COPIES` black copies of it one pixel off, one layer below, whose opacity
-- takes the icon's share of `ZONE_ICON_OUTLINE_ALPHA`. Without opacity neither is drawn.
-- tab: ui_renderer active UI renderer
-- tab: widget_color zone colour, only read
-- bool: faint whether the faint look is drawn
-- bool: flash whether the icon shows its flash
-- number: x icon centre x in unscaled UI pixels
-- number: y icon centre y in unscaled UI pixels
-- number: z layer offset of the outline above the pass start layer; the icon is one layer above
-- number: size icon size in UI pixels
local function _draw_zone_icon(ui_renderer, widget_color, faint, flash, x, y, z, size)
    local alpha = tonumber(widget_color[1]) or 0

    if faint then
        alpha = alpha * FAINT_OPACITY
    end

    if alpha < 1 then
        return
    end

    local draw_texture = UIRenderer.draw_texture
    local position = _icon_position
    local draw_size = _icon_size
    local left = math_floor(x - size * 0.5 + 0.5)
    local top = math_floor(y - size * 0.5 + 0.5)
    local outline_alpha = math_floor(ZONE_ICON_OUTLINE_ALPHA * alpha / 255 + 0.5)

    draw_size[1] = size
    draw_size[2] = size

    if outline_alpha > 0 then
        local outline = _icon_outline_color
        local offsets_x, offsets_y = ZONE_ICON_OUTLINE_X, ZONE_ICON_OUTLINE_Y

        outline[1] = outline_alpha
        position[3] = z

        for i = 1, ZONE_ICON_OUTLINE_COPIES do
            position[1] = left + offsets_x[i]
            position[2] = top + offsets_y[i]
            draw_texture(ui_renderer, ZONE_ICON, position, draw_size, outline)
        end
    end

    local color = _icon_color

    color[1] = math_floor(alpha + 0.5)

    if flash then
        color[2] = FLASH_RGB[1]
        color[3] = FLASH_RGB[2]
        color[4] = FLASH_RGB[3]
    else
        color[2] = widget_color[2] or 255
        color[3] = widget_color[3] or 255
        color[4] = widget_color[4] or 255
    end

    position[1] = left
    position[2] = top
    position[3] = z + 1

    return draw_texture(ui_renderer, ZONE_ICON, position, draw_size, color)
end

--- Draws the hazard zones for one frame; run by `_draw_patches` inside its `pcall`.
-- A zone that is not visible, outside its time or out of the radar's reach is left out, and so
-- is one beyond the floor ranges that cannot reach the player there, and a barrel's outline whose
-- centre lies beyond the radar range, where its marker is left out; the centered overview keeps
-- barrels at any range. A zone within its `reach_above` above the player's feet and its
-- `reach_below` below them is drawn in full, the others in the faint look. They are drawn in five
-- passes; the faint fills, the full fills, the faint outlines, the full outlines and then the
-- icons, each pass in the order the zones appeared.
-- A fill whose kind reaches its outline runs up to it, in the fill's colour or through a lighter
-- band, the fill, the band and the outline tessellated with one circle so they meet without a
-- seam. A dance is filled around its safe ring by `_draw_gap_fill` and outlined at both of the
-- ring's edges, on one circle as well, each of its circles where `_cut_radius` says it meets the
-- player's height. While a zone's flash shows, its outlines and its icon take
-- the flash colour. An icon, on the kinds that carry one, takes the size the icon scale gives,
-- but spans no more than `ZONE_ICON_SHARE` of its zone's width and no less than `ZONE_ICON_MIN_SIZE`.
-- tab: ui_renderer active UI renderer
-- tab: gui GUI to draw into
-- int: layer GUI draw layer
-- number: t the time the zones are timed in, from `mod:get_hazard_time`
-- tab: basis the frame's projection values; `origin_x`, `origin_y`, `origin_z`, `right_x`,
--   `right_y`, `down_x`, `down_y`, `scale`, `reach`, `range`, `range_above` and `range_below`
-- bool: is_circle whether the radar is a circle
-- number: limit radar radius or half side in UI pixels
-- number: ui_scale UI scale of the screen positions
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: z layer offset of the hazard layer above the pass start layer
-- ?number: icon_scale the markers' icon scale
-- tab: zones zones from `mod:get_hazard_zones`
-- int: zone_count number of zones
-- treturn: int number of `Gui.triangle` calls made
-- treturn: int number of zones drawn
local function _draw_zones(ui_renderer, gui, layer, t, basis, is_circle, limit, ui_scale, center_x, center_y, z,
                           icon_scale, zones, zone_count)
    local origin_x, origin_y, origin_z = basis.origin_x, basis.origin_y, basis.origin_z
    local right_x, right_y, down_x, down_y = basis.right_x, basis.right_y, basis.down_x, basis.down_y
    local scale = basis.scale
    local reach = basis.reach
    local marker_range_sq = basis.range * basis.range
    local range_above, range_below = basis.range_above, basis.range_below
    local looks, xs, ys, flashes = _zone_looks, _zone_xs, _zone_ys, _zone_flashes
    local limit_sq = limit * limit
    local half_ring = ZONE_RING_WIDTH * 0.5
    local drawn = 0
    local shown = 0

    for slot = 1, ZONE_COLOR_SLOTS do
        _zone_frame_colors[slot] = false
    end

    for k = 1, zone_count do
        local zone = zones[k]
        local look = 0

        if zone.visible and t >= zone.show_t and t < zone.end_t then
            local dz = zone.z - origin_z
            local reached = dz <= zone.reach_above and dz >= -zone.reach_below

            if reached or dz <= range_above and dz >= -range_below then
                local dx = zone.x - origin_x
                local dy = zone.y - origin_y
                local distance_sq = dx * dx + dy * dy
                local max_distance = reach + zone.reach_radius

                if distance_sq <= max_distance * max_distance
                    and (distance_sq <= marker_range_sq or not ZONE_MARKER_KINDS[zone.kind]) then
                    local flash_end_t = zone.flash_end_t

                    look = reached and 1 or 2
                    xs[k] = dx * right_x + dy * right_y
                    ys[k] = dx * down_x + dy * down_y
                    flashes[k] = flash_end_t ~= false and _flash_shown(flash_end_t - t, zone.duration)
                    shown = shown + 1
                end
            end
        end

        looks[k] = look
    end

    if shown == 0 then
        return 0, 0
    end

    for pass = 1, 4 do
        local ring = pass > 2
        local want_faint = pass == 1 or pass == 3

        for k = 1, zone_count do
            local look = looks[k]

            if look ~= 0 then
                local zone = zones[k]
                local kind = zone.kind
                local faint = look == 2 or t < zone.faint_until_t
                local cx, cy = xs[k], ys[k]
                local mode = ZONE_FILL_MODES[kind]
                local gap_circle, gap_fill, gap_ring = nil, 0, 0

                if mode == FILL_AROUND_RING then
                    local dz = zone.z - origin_z
                    local dz_sq = dz * dz
                    local outer = _cut_radius(zone.outer_radius, dz_sq, scale)

                    gap_fill = _cut_radius(zone.fill_radius, dz_sq, scale)
                    gap_ring = _cut_radius(zone.ring_radius, dz_sq, scale)
                    gap_circle = _circle_for(outer > gap_ring + half_ring and outer or gap_ring + half_ring)

                    if not ring then
                        drawn = drawn + _draw_gap_fill(gui, layer, kind, zone.burning, faint, want_faint, is_circle,
                            limit, limit_sq, ui_scale, center_x, center_y, cx, cy, gap_fill, gap_ring,
                            _cut_radius(zone.core_radius, dz_sq, scale), outer, gap_circle)
                    end
                end

                if not ring and not gap_circle then
                    local radius = zone.fill_radius * scale

                    if zone.grow then
                        if want_faint then
                            local color = _zone_frame_color(kind, PART_FILL, true)

                            if color then
                                drawn = drawn + _draw_disc(gui, layer, color, is_circle, limit, limit_sq, ui_scale,
                                    center_x, center_y, cx, cy, radius)
                            end
                        end

                        local progress = 1 - (zone.end_t - t) / zone.duration

                        radius = radius * (progress < 0 and 0 or progress > 1 and 1 or progress)
                    end

                    if faint == want_faint and radius > 0 then
                        local ring_radius = mode ~= FILL_OWN_RADIUS and zone.ring_radius * scale or 0
                        local edge = ring_radius - half_ring
                        local circle = nil

                        if edge > radius then
                            circle = _circle_for(ring_radius + half_ring)

                            if mode == FILL_UP_TO_RING then
                                radius = edge
                            end
                        end

                        local color = _zone_frame_color(kind, PART_FILL, faint)

                        if color then
                            drawn = drawn + _draw_disc(gui, layer, color, is_circle, limit, limit_sq, ui_scale,
                                center_x, center_y, cx, cy, radius, circle)
                        end

                        if circle and mode == FILL_BAND_TO_RING then
                            local band = _zone_frame_color(kind, PART_BAND, faint)

                            if band then
                                drawn = drawn + _draw_band(gui, layer, band, is_circle, limit, limit_sq, ui_scale,
                                    center_x, center_y, cx, cy, radius, edge, circle)
                            end
                        end
                    end
                elseif ring then
                    if faint == want_faint and zone.ring_radius > 0 then
                        local color = _zone_frame_color(kind, flashes[k] and PART_FLASH_RING or PART_RING, faint)

                        if color then
                            drawn = drawn + _draw_ring(gui, layer, color, is_circle, limit, limit_sq, ui_scale,
                                center_x, center_y, cx, cy, gap_circle and gap_ring or zone.ring_radius * scale,
                                gap_circle)

                            if gap_circle then
                                drawn = drawn + _draw_ring(gui, layer, color, is_circle, limit, limit_sq, ui_scale,
                                    center_x, center_y, cx, cy, gap_fill, gap_circle)
                            end
                        end
                    end

                    if want_faint and zone.faint_ring_radius > 0 then
                        local color = _zone_frame_color(kind, PART_RING, true)

                        if color then
                            drawn = drawn + _draw_ring(gui, layer, color, is_circle, limit, limit_sq, ui_scale,
                                center_x, center_y, cx, cy, zone.faint_ring_radius * scale)
                        end
                    end
                end
            end
        end
    end

    local icon_size = math_floor(ZONE_ICON_SIZE * (tonumber(icon_scale) or 1) + 0.5)

    if icon_size < ZONE_ICON_MIN_SIZE then
        icon_size = ZONE_ICON_MIN_SIZE
    elseif icon_size > ZONE_ICON_MAX_SIZE then
        icon_size = ZONE_ICON_MAX_SIZE
    end

    local icon_per_metre = scale * 2 * ZONE_ICON_SHARE
    local render_settings = ui_renderer.render_settings

    if render_settings then
        render_settings.material_flags = render_settings.material_flags or 0
    end

    for k = 1, zone_count do
        local look = looks[k]

        if look ~= 0 then
            local zone = zones[k]
            local kind = zone.kind
            local cx, cy = xs[k], ys[k]
            local inside = is_circle and cx * cx + cy * cy <= limit_sq
                or not is_circle and cx <= limit and cx >= -limit and cy <= limit and cy >= -limit

            if inside and ZONE_ICON_KINDS[kind] then
                local zone_radius = zone.fill_radius
                local ring_radius = zone.ring_radius

                if ring_radius > zone_radius then
                    zone_radius = ring_radius
                end

                local size = math_floor(zone_radius * icon_per_metre + 0.5)

                if size > icon_size then
                    size = icon_size
                elseif size < ZONE_ICON_MIN_SIZE then
                    size = ZONE_ICON_MIN_SIZE
                end

                _draw_zone_icon(ui_renderer, _zone_widget_color(kind), look == 2 or t < zone.faint_until_t,
                    flashes[k], center_x + cx, center_y + cy, z + ZONE_ICON_LAYER_OFFSET, size)
            end
        end
    end

    return drawn, shown
end

--- Projects and draws the patches for one frame; run inside `pcall` by `RadarHazardPatches.draw`.
-- A patch and a rectangle that cannot reach the radar shape or the floor ranges are skipped
-- before anything is projected; the shape test takes the point of the rectangle nearest to the
-- player, against the range for a circle and against the square's diagonal otherwise, and the
-- clipper cuts what remains to the shape. The Defend the Faithful shrine areas are drawn first,
-- the Pox Gas zones next, then the electric floors and the patches last, and for each of the four
-- the first pass draws the faint rectangles and the second the full ones.
-- The hazard zones follow, over the patches. In debug mode the counts of a draw are written at
-- most every `METRICS_LOG_INTERVAL` seconds.
-- tab: ui_renderer active UI renderer
-- number: t time of the draw, the game's main clock
-- tab: player_pos Radar player position
-- ?Quaternion: rotation camera rotation the radar is aligned to
-- number: center_x radar centre x in unscaled UI pixels
-- number: center_y radar centre y in unscaled UI pixels
-- number: projection_radius radar radius in unscaled UI pixels
-- number: range radar range in metres
-- ?number: z layer offset above the pass start layer
-- string: radar_style radar style; anything but `circle` is clipped as a square
-- ?tab: areas Defend the Faithful shrine areas from `mod:get_saints_grudge_shrine_area_patches`
-- ?int: area_count number of areas
-- ?tab: zones Pox Gas zones from `mod:get_pox_gas_patches`
-- ?int: zone_count number of zones
-- ?tab: floors live electric floors from `mod:get_electric_floor_patches`
-- ?int: floor_count number of floors
-- ?tab: patches patches from `mod:get_hazard_patches`
-- ?int: patch_count number of patches
-- ?tab: hazard_zones hazard zones from `mod:get_hazard_zones`
-- ?int: hazard_zone_count number of hazard zones
-- ?number: icon_scale the markers' icon scale, which the zone icons follow
-- ?number: hazard_t the time the hazard zones are timed in
local function _draw_patches(ui_renderer, t, player_pos, rotation, center_x, center_y, projection_radius, range, z,
                             radar_style, areas, area_count, zones, zone_count, floors, floor_count, patches,
                             patch_count, hazard_zones, hazard_zone_count, icon_scale, hazard_t)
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
    local range_above, range_below, overview = _configured_ranges()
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
    local drawn_floor_rects = 0
    local drawn_area_rects = 0

    for slot = 1, FRAME_COLOR_SLOTS do
        frame_colors[slot] = false
    end

    for source = 1, 4 do
        local list, list_count = patches, patch_count

        if source == 1 then
            list, list_count = areas, area_count
        elseif source == 2 then
            list, list_count = zones, zone_count
        elseif source == 3 then
            list, list_count = floors, floor_count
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
                                        drawn_area_rects = drawn_area_rects + 1
                                    elseif source == 2 then
                                        drawn_zone_rects = drawn_zone_rects + 1
                                    elseif source == 3 then
                                        drawn_floor_rects = drawn_floor_rects + 1
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local drawn_hazard_zones = 0

    if hazard_zones ~= nil then
        local basis = _basis
        local zone_triangles

        basis.origin_x = origin_x
        basis.origin_y = origin_y
        basis.origin_z = origin_z
        basis.right_x = right_x
        basis.right_y = right_y
        basis.down_x = down_x
        basis.down_y = down_y
        basis.scale = radar_scale
        basis.reach = is_circle and range or range * SQRT_2
        basis.range = overview and math_huge or range
        basis.range_above = range_above
        basis.range_below = range_below
        zone_triangles, drawn_hazard_zones = _draw_zones(ui_renderer, gui, layer, hazard_t, basis, is_circle, limit,
            ui_scale,
            center_x, center_y, tonumber(z) or 0, icon_scale, hazard_zones, hazard_zone_count or 0)
        drawn = drawn + zone_triangles
    end

    mod:radar_profiler_value("draw_hazard_triangles", drawn)

    if mod:get("debug_mode") == true
        and not (t < _next_metrics_log_t and _next_metrics_log_t - t <= METRICS_LOG_INTERVAL) then
        _next_metrics_log_t = t + METRICS_LOG_INTERVAL
        mod:info(string_format(
            "[Radar] hazard layer | patches=%d pox_gas=%d electric=%d full=%d faint=%d triangles=%d floors=+%.1f/-%.1f "
                .. "zones=%d shrine_areas=%d", patch_count or 0, drawn_zone_rects, drawn_floor_rects, drawn_full,
            drawn_faint, drawn, range_above, range_below, drawn_hazard_zones, drawn_area_rects))
    end
end

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- Module interface consumed by `ui/Radar_hud_element.lua`.
local RadarHazardPatches = {}

--- Returns whether there is a hazard patch, a Pox Gas zone, an electric floor, a shrine area or a hazard zone to draw this frame.
-- True while `Gui.triangle` exists and a followed patch or a gas zone has a rectangle, an electric
-- floor is live, a Defend the Faithful shrine area is listed or a hazard zone is visible, whatever
-- the map geometry source is. The HUD element then draws the radar frame in two parts around the
-- layer.
-- treturn: bool
function RadarHazardPatches.is_active()
    if Gui_triangle == nil then
        return false
    end

    local get_saints_grudge_shrine_area_patches = mod.get_saints_grudge_shrine_area_patches

    if get_saints_grudge_shrine_area_patches ~= nil and get_saints_grudge_shrine_area_patches(mod) ~= nil then
        return true
    end

    local get_hazard_patches = mod.get_hazard_patches

    if get_hazard_patches ~= nil and get_hazard_patches(mod) ~= nil then
        return true
    end

    local get_pox_gas_patches = mod.get_pox_gas_patches

    if get_pox_gas_patches ~= nil and get_pox_gas_patches(mod) ~= nil then
        return true
    end

    local get_electric_floor_patches = mod.get_electric_floor_patches

    if get_electric_floor_patches ~= nil and get_electric_floor_patches(mod) ~= nil then
        return true
    end

    local get_hazard_zones = mod.get_hazard_zones

    return get_hazard_zones ~= nil and get_hazard_zones(mod) ~= nil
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
-- ?number: icon_scale the markers' icon scale, which the zone icons follow
function RadarHazardPatches.draw(ui_renderer, t, player_pos, rotation, center_x, center_y, projection_radius, range, z,
                                 radar_style, icon_scale)
    if not Gui_triangle or not ui_renderer then
        return
    end

    local get_hazard_patches = mod.get_hazard_patches
    local get_pox_gas_patches = mod.get_pox_gas_patches
    local get_electric_floor_patches = mod.get_electric_floor_patches
    local get_saints_grudge_shrine_area_patches = mod.get_saints_grudge_shrine_area_patches
    local get_hazard_zones = mod.get_hazard_zones
    local patches, patch_count = nil, nil
    local zones, zone_count = nil, nil
    local floors, floor_count = nil, nil
    local areas, area_count = nil, nil
    local hazard_zones, hazard_zone_count = nil, nil
    local hazard_t = nil

    if get_saints_grudge_shrine_area_patches then
        areas, area_count = get_saints_grudge_shrine_area_patches(mod)
    end

    if get_hazard_patches then
        patches, patch_count = get_hazard_patches(mod)
    end

    if get_pox_gas_patches then
        zones, zone_count = get_pox_gas_patches(mod)
    end

    if get_electric_floor_patches then
        floors, floor_count = get_electric_floor_patches(mod)
    end

    if get_hazard_zones then
        hazard_zones, hazard_zone_count = get_hazard_zones(mod)

        if hazard_zones ~= nil then
            hazard_t = _hazard_time()

            if hazard_t == nil then
                hazard_zones = nil
            end
        end
    end

    if patches == nil and zones == nil and floors == nil and areas == nil and hazard_zones == nil then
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
        range, z, radar_style, areas, area_count, zones, zone_count, floors, floor_count, patches, patch_count,
        hazard_zones, hazard_zone_count, icon_scale, hazard_t)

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

--- Returns the visual a triggered barrel's marker is drawn with in this frame; its icon in `FLASH_RGB` in each flash.
-- The flashes follow the Pox Gas indicator's blink curve over the barrel's fuse, from one a
-- second to three, together with the flashes of its blast outline. Between two flashes, and for a
-- visual without a colour, the visual itself is returned; a flash is a copy of it whose icon takes
-- the flash colour at the same opacity, in a table this module reuses, valid until the next call.
-- The fuse is timed in the time `mod:get_hazard_time` gives, and without one nothing flashes.
-- ?tab: visual the marker's visual, only read
-- number: fuse_end_t gameplay time the barrel's fuse ends
-- treturn: ?tab visual to draw
function RadarHazardPatches.flash_marker_visual(visual, fuse_end_t)
    local color = visual and visual.color
    local now = type(color) == "table" and _hazard_time() or nil

    if now == nil or not _flash_shown(fuse_end_t - now, BARREL_FUSE_TIME) then
        return visual
    end

    local flash = _flash_visual
    local flash_color = _flash_color

    table_clear(flash)

    for key, value in pairs(visual) do
        flash[key] = value
    end

    flash_color[1] = color[1] or 255
    flash.color = flash_color

    return flash
end

return RadarHazardPatches
