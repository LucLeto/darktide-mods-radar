--- Draws the Pox Gas hazard indicator; a coral icon beside the radar that shows the Radar player's gas state.
-- `Radar_pox_gas.lua` says where the Radar player stands, and this module shows it like a traffic
-- light, in the frame the game draws around its objective markers and with the coral art of the
-- Pox Gas condition. Outside every gas volume the frame and the coral are drawn in the safe
-- colour on a dark plate. Inside a volume the plate itself is filled and the coral turns dark;
-- in the potential colour while the gas is off, changing between the imminent and the potential
-- colour while it warns, and in the active colour while it hurts. The change starts slowly and
-- gets faster over the game's warning time, counted from the time the warning has left.
--
-- The icon sits just outside the radar border, at the configured angle; clockwise from the top
-- centre, on a circle around a circular radar and around the box of the other styles, whose
-- corners it nestles against as the diamond it is. Where a legend drawn beside the radar is in
-- its way it moves outward along its angle until it is clear of it. Where that place does not
-- fit on the screen, the nearest angle that fits is taken instead, and when none does, the
-- configured place is moved onto the screen.
--
-- Explicit module loaded by `ui/Radar_hazard_patch_renderer.lua` through `mod:io_dofile`, which
-- hands `draw` on to `ui/Radar_hud_element.lua`; the chunk returns `RadarPoxGasIndicator`. A
-- failing draw pauses the indicator for a few seconds instead of interrupting the radar.
-- module: Radar_pox_gas_indicator
-- alias: RadarPoxGasIndicator
-- author: LucLeto
local mod = get_mod("Radar")
local UIRenderer = require("scripts/managers/ui/ui_renderer")

local pcall = pcall
local tonumber = tonumber
local tostring = tostring
local math_cos = math.cos
local math_floor = math.floor
local math_huge = math.huge
local math_sin = math.sin
local string_format = string.format

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- Setting of the indicator's place on the radar border, in degrees, and its default.
local ANGLE_SETTING_ID = "pox_gas_indicator_angle"
local DEFAULT_ANGLE = 135
--- Draws between two reads of that setting.
local SETTINGS_REFRESH_DRAWS = 30

--- The coral art of the Pox Gas condition, and the frame and plate of the game's objective markers.
local CORAL_MATERIAL = "content/ui/materials/icons/circumstances/nurgle_manifestation_01"
local FRAME_MATERIAL = "content/ui/materials/hud/interactions/frames/point_of_interest_top"
local PLATE_MATERIAL = "content/ui/materials/hud/interactions/frames/point_of_interest_back"

--- Size of the indicator in UI pixels; a share of the radar size within limits, and even.
-- The coral takes the share of the frame it took in the coral markers, 10 of 26 pixels.
local SIZE_PER_RADAR_SIZE = 0.2
local MIN_SIZE = 36
local MAX_SIZE = 56
local CORAL_SHARE = 10 / 26
--- Distance between the radar border and the indicator, and between a legend and the indicator.
local BORDER_GAP = 6
local LEGEND_GAP = 4
--- Step and reach of the search for an angle that fits on the screen, in degrees.
local ANGLE_SEARCH_STEP = 5
local ANGLE_SEARCH_STEPS = 36

--- Indicator states of `mod:get_pox_gas_indicator`.
local STATE_SAFE = 1
local STATE_POTENTIAL = 2
local STATE_IMMINENT = 3

--- Colour setting prefix and fallback colour of each state; safe, potential, imminent and active.
local STATE_COLOR_PREFIXES = {
    "pox_gas_indicator_safe",
    "pox_gas_indicator_potential",
    "pox_gas_indicator_imminent",
    "pox_gas_indicator_active",
}
local STATE_FALLBACK_COLORS = {
    { 255, 223, 229, 207 },
    { 255, 255, 205, 0 },
    { 255, 255, 40, 30 },
    { 255, 130, 220, 40 },
}
--- The plate behind the safe look, and the coral on a filled plate.
local DARK_PLATE_COLOR = { 170, 0, 0, 0 }
local DARK_CORAL_COLOR = { 255, 16, 18, 20 }

--- Blinks per second at the start and at the end of a warning; a blink is the imminent colour
-- followed by the potential colour. The end rate stays at the three flashes a second that
-- accessibility guidelines allow flashing content.
local BLINK_START_RATE = 1
local BLINK_END_RATE = 3

--- Seconds the indicator stays paused after a draw error.
local DRAW_FAILURE_COOLDOWN = 5

local DEGREES_TO_RADIANS = math.pi / 180
local SQRT_2 = math.sqrt(2)

-- ----------------------------------------------------------------------------
-- Mutable state
-- ----------------------------------------------------------------------------

--- The configured angle and the draws left until it is read again.
local _angle = DEFAULT_ANGLE
local _settings_countdown = 0

--- The last placement and what it was made for; the legend boxes it avoided are in `boxes`.
local _placement = {
    x = nil,
    y = nil,
    size = nil,
    is_circle = nil,
    angle = nil,
    half = nil,
    ui_width = nil,
    ui_height = nil,
    box_count = 0,
    boxes = {},
    left = 0,
    top = 0,
}

--- Scratch position and size of a texture draw.
local _draw_position = { 0, 0, 0 }
local _draw_size = { 0, 0 }

--- Draw timing and failure state; a time lower than the last draw means a new session.
local _last_draw_t = -math_huge
local _failed_until_t = -math_huge
local _last_failure_message = nil

-- ----------------------------------------------------------------------------
-- Placement
-- ----------------------------------------------------------------------------

--- Returns the size of the UI coordinate space for the current resolution.
-- treturn: number width
-- treturn: number height
local function _ui_space_size()
    local resolution_lookup = RESOLUTION_LOOKUP
    local width = resolution_lookup and resolution_lookup.width
    local height = resolution_lookup and resolution_lookup.height

    if not width or not height then
        return 1920, 1080
    end

    local inverse_scale = resolution_lookup.inverse_scale or 1

    return width * inverse_scale, height * inverse_scale
end

--- Returns the indicator size for a radar size.
-- number: radar_size radar size in UI pixels
-- treturn: int even size in UI pixels
local function _indicator_size(radar_size)
    local size = math_floor(radar_size * SIZE_PER_RADAR_SIZE * 0.5 + 0.5) * 2

    if size < MIN_SIZE then
        size = MIN_SIZE
    elseif size > MAX_SIZE then
        size = MAX_SIZE
    end

    return size
end

--- Returns the indicator's centre at one angle, clear of the radar border and of every legend.
-- The indicator is a diamond that reaches `half` pixels from its centre along both axes. Around
-- a circular radar its nearest point is `BORDER_GAP` pixels outside the circle. Around a box it
-- is that far off the side it faces, or off the corner where the angle points past one, so it
-- nestles against the corner. A legend box is avoided as a square of the indicator's size; while
-- the centre lies within reach of one, it moves outward along the angle to where it leaves it.
-- number: center_x radar centre x
-- number: center_y radar centre y
-- number: radius half the radar size
-- bool: is_circle whether the radar border is a circle
-- number: angle degrees clockwise from the top centre
-- number: half half the indicator size
-- tab: boxes legend boxes, four numbers each (`x0, y0, x1, y1`)
-- int: box_count number of legend boxes
-- treturn: number centre x
-- treturn: number centre y
local function _center_at_angle(center_x, center_y, radius, is_circle, angle, half, boxes, box_count)
    local radians = angle * DEGREES_TO_RADIANS
    local dx = math_sin(radians)
    local dy = -math_cos(radians)
    local ax = dx < 0 and -dx or dx
    local ay = dy < 0 and -dy or dy
    local reach

    if is_circle then
        reach = radius + BORDER_GAP + half * (ax > ay and ax or ay)
    else
        local side = (radius + BORDER_GAP + half) / (ax > ay and ax or ay)
        local corner = (radius * 2 + half + BORDER_GAP * SQRT_2) / (ax + ay)

        reach = side < corner and side or corner
    end

    local keep_off = half + LEGEND_GAP

    for _ = 1, box_count do
        local moved = false
        local x = center_x + dx * reach
        local y = center_y + dy * reach

        for b = 0, box_count * 4 - 4, 4 do
            local x0 = boxes[b + 1] - keep_off
            local y0 = boxes[b + 2] - keep_off
            local x1 = boxes[b + 3] + keep_off
            local y1 = boxes[b + 4] + keep_off

            if x > x0 and x < x1 and y > y0 and y < y1 then
                local leave = math_huge

                if dx > 0 then
                    leave = (x1 - center_x) / dx
                elseif dx < 0 then
                    leave = (x0 - center_x) / dx
                end

                if dy > 0 and (y1 - center_y) / dy < leave then
                    leave = (y1 - center_y) / dy
                elseif dy < 0 and (y0 - center_y) / dy < leave then
                    leave = (y0 - center_y) / dy
                end

                if leave < math_huge and leave > reach then
                    reach = leave + 0.5
                    moved = true
                    x = center_x + dx * reach
                    y = center_y + dy * reach
                end
            end
        end

        if not moved then
            break
        end
    end

    return center_x + dx * reach, center_y + dy * reach
end

--- Returns the indicator's top left corner for a radar, in whole pixels and kept on the screen.
-- The configured angle is tried first, then the angles next to it, nearest first and clockwise
-- before anticlockwise, until the indicator fits on the screen whole. When no angle fits, the
-- radar leaving no room beside it, the configured place is moved onto the screen.
-- number: x radar left edge
-- number: y radar top edge
-- number: size radar size
-- bool: is_circle whether the radar border is a circle
-- number: angle configured angle in degrees clockwise from the top centre
-- number: half half the indicator size
-- number: ui_width width of the UI space
-- number: ui_height height of the UI space
-- tab: boxes legend boxes, four numbers each
-- int: box_count number of legend boxes
-- treturn: int left edge
-- treturn: int top edge
local function _place(x, y, size, is_circle, angle, half, ui_width, ui_height, boxes, box_count)
    local radius = size * 0.5
    local center_x = x + radius
    local center_y = y + radius
    local indicator_size = half * 2

    for step = 0, ANGLE_SEARCH_STEPS do
        for side = 1, step == 0 and 1 or 2 do
            local cx, cy = _center_at_angle(center_x, center_y, radius, is_circle,
                angle + (side == 1 and step or -step) * ANGLE_SEARCH_STEP, half, boxes, box_count)
            local left = math_floor(cx - half + 0.5)
            local top = math_floor(cy - half + 0.5)

            if left >= 0 and left + indicator_size <= ui_width and top >= 0 and top + indicator_size <= ui_height then
                return left, top
            end
        end
    end

    local cx, cy = _center_at_angle(center_x, center_y, radius, is_circle, angle, half, boxes, box_count)
    local left = math_floor(cx - half + 0.5)
    local top = math_floor(cy - half + 0.5)

    if left > ui_width - indicator_size then
        left = math_floor(ui_width - indicator_size)
    end

    if left < 0 then
        left = 0
    end

    if top > ui_height - indicator_size then
        top = math_floor(ui_height - indicator_size)
    end

    if top < 0 then
        top = 0
    end

    return left, top
end

--- Returns the indicator's top left corner, placing it again only when something it depends on changed.
-- number: x radar left edge
-- number: y radar top edge
-- number: size radar size
-- bool: is_circle whether the radar border is a circle
-- number: angle configured angle in degrees
-- number: half half the indicator size
-- tab: boxes legend boxes, four numbers each
-- int: box_count number of legend boxes
-- treturn: int left edge in UI pixels
-- treturn: int top edge in UI pixels
local function _placed_corner(x, y, size, is_circle, angle, half, boxes, box_count)
    local placement = _placement
    local kept_boxes = placement.boxes
    local ui_width, ui_height = _ui_space_size()
    local same = placement.x == x and placement.y == y and placement.size == size
        and placement.is_circle == is_circle and placement.angle == angle and placement.half == half
        and placement.ui_width == ui_width and placement.ui_height == ui_height
        and placement.box_count == box_count

    for b = 1, same and box_count * 4 or 0 do
        if kept_boxes[b] ~= boxes[b] then
            same = false

            break
        end
    end

    if not same then
        placement.left, placement.top = _place(x, y, size, is_circle, angle, half, ui_width, ui_height, boxes,
            box_count)
        placement.x = x
        placement.y = y
        placement.size = size
        placement.is_circle = is_circle
        placement.angle = angle
        placement.half = half
        placement.ui_width = ui_width
        placement.ui_height = ui_height
        placement.box_count = box_count

        for b = 1, box_count * 4 do
            kept_boxes[b] = boxes[b]
        end
    end

    return placement.left, placement.top
end

-- ----------------------------------------------------------------------------
-- Look
-- ----------------------------------------------------------------------------

--- Returns whether a warning shows its imminent colour at this moment, its potential colour otherwise.
-- The indicator blinks `BLINK_START_RATE` times a second when the warning starts and
-- `BLINK_END_RATE` times when it ends, the rate rising evenly between, so the count of blinks
-- is a smooth curve of the time passed and never jumps. Each blink starts on the imminent
-- colour. Past the end of the warning, as on a client whose count runs out early, the last rate
-- is kept.
-- number: remaining seconds until the gas turns harmful
-- number: duration the full warning time in seconds
-- treturn: bool
local function _imminent_color_shown(remaining, duration)
    local elapsed = duration - remaining

    if elapsed < 0 then
        elapsed = 0
    end

    local cycles

    if elapsed <= duration then
        cycles = BLINK_START_RATE * elapsed + (BLINK_END_RATE - BLINK_START_RATE) * elapsed * elapsed / (duration * 2)
    else
        cycles = (BLINK_START_RATE + BLINK_END_RATE) * 0.5 * duration + BLINK_END_RATE * (elapsed - duration)
    end

    return cycles - math_floor(cycles) < 0.5
end

--- Returns the configured colour of a state.
-- int: state indicator state
-- treturn: tab ARGB colour, shared and only to be read
local function _state_color(state)
    local get_radar_color = mod.get_radar_color
    local fallback = STATE_FALLBACK_COLORS[state]

    return get_radar_color and get_radar_color(mod, STATE_COLOR_PREFIXES[state], fallback) or fallback
end

--- Draws one square texture of the indicator.
-- tab: ui_renderer active UI renderer
-- string: material material path
-- number: left left edge in unscaled UI pixels
-- number: top top edge in unscaled UI pixels
-- number: z layer offset above the pass start layer
-- number: size width and height in unscaled UI pixels
-- tab: color ARGB colour, only read
local function _draw_texture(ui_renderer, material, left, top, z, size, color)
    local position = _draw_position
    local draw_size = _draw_size

    position[1] = left
    position[2] = top
    position[3] = z
    draw_size[1] = size
    draw_size[2] = size

    UIRenderer.draw_texture(ui_renderer, material, position, draw_size, color)
end

--- Places and draws the indicator for one frame; run inside `pcall` by `RadarPoxGasIndicator.draw`.
-- tab: ui_renderer active UI renderer
-- number: x radar left edge in unscaled UI pixels
-- number: y radar top edge in unscaled UI pixels
-- number: size radar size in unscaled UI pixels
-- number: z layer offset above the pass start layer; the indicator uses it and the two above
-- string: radar_style radar style; anything but `circle` has the box as its border
-- tab: boxes legend boxes drawn beside the radar this frame, four numbers each
-- int: box_count number of legend boxes
-- int: state indicator state
-- number: remaining seconds until the gas turns harmful, while it warns
-- number: duration the game's full warning time in seconds
local function _draw(ui_renderer, x, y, size, z, radar_style, boxes, box_count, state, remaining, duration)
    _settings_countdown = _settings_countdown - 1

    if _settings_countdown <= 0 then
        _settings_countdown = SETTINGS_REFRESH_DRAWS
        _angle = (tonumber(mod:get(ANGLE_SETTING_ID)) or DEFAULT_ANGLE) % 360
    end

    local indicator_size = _indicator_size(size)
    local left, top = _placed_corner(x, y, size, radar_style == "circle", _angle, indicator_size * 0.5, boxes,
        box_count)
    local coral_size = math_floor(indicator_size * CORAL_SHARE * 0.5 + 0.5) * 2
    local coral_inset = (indicator_size - coral_size) * 0.5
    local render_settings = ui_renderer.render_settings

    if render_settings then
        render_settings.material_flags = render_settings.material_flags or 0
    end

    if state == STATE_SAFE then
        local color = _state_color(STATE_SAFE)

        _draw_texture(ui_renderer, PLATE_MATERIAL, left, top, z, indicator_size, DARK_PLATE_COLOR)
        _draw_texture(ui_renderer, FRAME_MATERIAL, left, top, z + 1, indicator_size, color)

        return _draw_texture(ui_renderer, CORAL_MATERIAL, left + coral_inset, top + coral_inset, z + 2, coral_size,
            color)
    end

    local color

    if state ~= STATE_IMMINENT then
        color = _state_color(state)
    elseif _imminent_color_shown(remaining, duration) then
        color = _state_color(STATE_IMMINENT)
    else
        color = _state_color(STATE_POTENTIAL)
    end

    _draw_texture(ui_renderer, PLATE_MATERIAL, left, top, z, indicator_size, color)
    _draw_texture(ui_renderer, FRAME_MATERIAL, left, top, z + 1, indicator_size, color)

    return _draw_texture(ui_renderer, CORAL_MATERIAL, left + coral_inset, top + coral_inset, z + 2, coral_size,
        DARK_CORAL_COLOR)
end

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- Module interface consumed through `ui/Radar_hazard_patch_renderer.lua`.
local RadarPoxGasIndicator = {}

--- Returns whether a warning shows its flash colour at this moment; the indicator's blink curve.
-- The hazard layer flashes the icons of the Karnak Twins' mines and the markers of triggered
-- barrels with it, over their fuses. See `_imminent_color_shown`.
-- number: remaining seconds until the warned danger starts
-- number: duration the full warning time in seconds
-- treturn: bool
RadarPoxGasIndicator.warning_flash_shown = _imminent_color_shown

--- Draws the Pox Gas hazard indicator, isolating failures from the rest of the radar.
-- Answers at once unless `mod:get_pox_gas_indicator` gives a state, which it does in a Pox Gas
-- mission with the indicator switched on. A time lower than the previous draw is treated as a
-- new session and resets the failure pause. A draw error pauses the indicator for
-- `DRAW_FAILURE_COOLDOWN` seconds and is logged once per distinct message in debug mode.
-- tab: ui_renderer active UI renderer
-- ?number: t time of the draw
-- number: x radar left edge in unscaled UI pixels
-- number: y radar top edge in unscaled UI pixels
-- number: size radar size in unscaled UI pixels
-- number: z layer offset above the pass start layer
-- string: radar_style radar style
-- tab: boxes legend boxes drawn beside the radar this frame, four numbers each (`x0, y0, x1, y1`)
-- int: box_count number of legend boxes
function RadarPoxGasIndicator.draw(ui_renderer, t, x, y, size, z, radar_style, boxes, box_count)
    local get_pox_gas_indicator = mod.get_pox_gas_indicator

    if not get_pox_gas_indicator or not ui_renderer then
        return
    end

    local state, remaining, duration = get_pox_gas_indicator(mod)

    if state == nil then
        return
    end

    t = tonumber(t) or 0

    if t < _last_draw_t then
        _failed_until_t = -math_huge
    end

    _last_draw_t = t

    if t < _failed_until_t then
        return
    end

    local ok, err = pcall(_draw, ui_renderer, x, y, size, z, radar_style, boxes, box_count or 0, state, remaining,
        duration)

    if not ok then
        _failed_until_t = t + DRAW_FAILURE_COOLDOWN

        if mod:get("debug_mode") == true then
            local message = tostring(err)

            if message ~= _last_failure_message then
                _last_failure_message = message
                mod:info(string_format("[Radar] pox gas indicator draw failed (paused %ds): %s",
                    DRAW_FAILURE_COOLDOWN, message))
            end
        end
    end
end

return RadarPoxGasIndicator
