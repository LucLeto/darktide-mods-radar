-- The game's HUD scale. Installs the real runtime helpers and tracking modules against a fake
-- resolution table and the game's `Hud.hud_scale`, and turns what they return back into screen
-- pixels: at every HUD scale the UI space covers the whole screen, the overview is centred on it and
-- fills it, a radar anchored to a corner sits in that corner, the position limits end at the screen's
-- edges and a point straight ahead is projected onto the screen's middle. A scale changed in the
-- options counts at once, a missing or failing scale falls back to the resolution's own, and during a
-- draw the scale the game draws with is used without asking for it. With the real HUD element against
-- a fake UI stack: that scale is known from the draw's first to its last step only, marker texts, overview legends and the zoom indicator are
-- drawn with a font size that follows the render scale like their boxes, and the zoom indicator and
-- the full-screen node use the same UI space.

local HELPERS_PATH = "Radar/scripts/mods/Radar/Radar_runtime_helpers.lua"
local TRACKING_PATH = "Radar/scripts/mods/Radar/Radar_tracking.lua"
local HUD_PATH = "Radar/scripts/mods/Radar/ui/Radar_hud_element.lua"
local HUD_MODULE_PATH = "scripts/utilities/ui/hud"
local OVERVIEW_PADDING = 80

table.clear = table.clear or function(t)
    for key in pairs(t) do
        t[key] = nil
    end
end

local function assert_true(value, message)
    if value ~= true then
        error((message or "expected true") .. ": got " .. tostring(value), 2)
    end
end

local function assert_equal(expected, actual, message)
    if expected ~= actual then
        error((message or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

local function assert_near(expected, actual, tolerance, message)
    if type(actual) ~= "number" or math.abs(expected - actual) > tolerance then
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
            return value, index
        end
    end
end

local function noop()
end

local function clone(value)
    if type(value) ~= "table" then
        return value
    end

    local copy = {}

    for key, field in pairs(value) do
        copy[key] = clone(field)
    end

    return copy
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

-- --------------------------------------------------------------------------------------------
-- Positions, with the real runtime helpers and tracking modules
-- --------------------------------------------------------------------------------------------

--- The game's own resolution table for a back buffer.
local function resolution(width, height)
    local scale = math.min(width / 1920, height / 1080)

    return { width = width, height = height, scale = scale, inverse_scale = 1 / scale }
end

--- Installs the modules for a screen and a HUD scale in percent; `hud_module` replaces the game's.
local function new_harness(width, height, hud_scale, hud_module)
    local settings = { enable_radar = true, radar_size = 200, radar_anchor = "top_left", radar_pos_x = 0,
        radar_pos_y = 0 }
    local lookup = resolution(width, height)
    local save = { interface_settings = { hud_scale = hud_scale } }
    local mod = {}

    function mod:get(setting_id)
        return settings[setting_id]
    end

    function mod:set(setting_id, value)
        settings[setting_id] = value
    end

    mod.hook = noop
    mod.hook_safe = noop
    mod.register_hud_element = noop
    mod.info = noop
    mod.notify = noop

    if hud_module == nil then
        hud_module = {
            hud_scale = function()
                return lookup.scale * ((save.interface_settings.hud_scale or 100) / 100)
            end,
        }
    end

    local env = setmetatable({
        mod = mod,
        RESOLUTION_LOOKUP = lookup,
        SCAN_INTERVAL = 0.25,
        KIND_TO_SETTING = {},
        NEARBY_HIGHLIGHT_SETTING_BY_GROUP = {},
        CLASS = { InputService = {} },
        CompanionServoSkullSettings = { STATES = {} },
        require = function(path)
            assert(path == HUD_MODULE_PATH, "unexpected require of " .. tostring(path))

            return assert(hud_module, "module not found")
        end,
        Quaternion = {
            right = function()
                return { x = 1, y = 0, z = 0 }
            end,
            forward = function()
                return { x = 0, y = 1, z = 0 }
            end,
            up = function()
                return { x = 0, y = 0, z = 1 }
            end,
        },
    }, {
        -- Shared functions from modules this harness does not install only need to exist.
        __index = function(_, key)
            local value = _G[key]

            if value ~= nil then
                return value
            end

            return type(key) == "string" and key:sub(1, 1) == "_" and noop or nil
        end,
    })

    for _, path in ipairs({ HELPERS_PATH, TRACKING_PATH }) do
        assert(loadfile(path))()(env)
    end

    return {
        mod = mod,
        env = env,
        settings = settings,
        save = save,
        --- Screen pixels per UI unit, as the renderer draws the element.
        pixels = function()
            return lookup.scale * (save.interface_settings.hud_scale or 100) / 100
        end,
    }
end

local SCREENS = {
    { 1280, 720 }, { 1920, 1080 }, { 2560, 1440 }, { 3440, 1440 }, { 3840, 2160 }, { 1920, 1200 },
}
local HUD_SCALES = { 50, 63, 75, 100 }

--- Runs a check for every screen at every HUD scale.
local function for_every_screen(check)
    for _, screen in ipairs(SCREENS) do
        for _, hud_scale in ipairs(HUD_SCALES) do
            local harness = new_harness(screen[1], screen[2], hud_scale)

            check(harness, screen[1], screen[2], harness.pixels(),
                string.format("%dx%d at %d%%", screen[1], screen[2], hud_scale))
        end
    end
end

test("the UI space covers the whole screen at every HUD scale", function()
    for_every_screen(function(harness, width, height, pixels, label)
        local ui_width, ui_height = harness.mod:get_ui_space_size()

        assert_near(width, ui_width * pixels, 1e-6, label .. ": width in pixels")
        assert_near(height, ui_height * pixels, 1e-6, label .. ": height in pixels")
    end)
end)

test("the overview is centred on the screen and fills it at every HUD scale", function()
    for_every_screen(function(harness, width, height, pixels, label)
        harness.mod._overview_mode_active = true

        local size = harness.mod:get_radar_size()
        local x, y, _, radius = harness.mod:get_radar_origin(size)

        assert_near(width * 0.5, (x + radius) * pixels, pixels, label .. ": centre x in pixels")
        assert_near(height * 0.5, (y + radius) * pixels, pixels, label .. ": centre y in pixels")
        assert_near(math.min(width, height), (size + OVERVIEW_PADDING) * pixels, pixels, label .. ": size in pixels")
    end)
end)

test("a radar anchored to a corner keeps its offsets from that corner at every HUD scale", function()
    for_every_screen(function(harness, width, height, pixels, label)
        harness.settings.radar_pos_x = 40
        harness.settings.radar_pos_y = 25

        for anchor, corner in pairs({
            top_left = { 0, 0 }, top_right = { 1, 0 }, bottom_left = { 0, 1 }, bottom_right = { 1, 1 },
        }) do
            harness.settings.radar_anchor = anchor

            local x, y, _, radius = harness.mod:get_radar_origin()
            local gap_x = corner[1] == 0 and x * pixels or width - (x + radius * 2) * pixels
            local gap_y = corner[2] == 0 and y * pixels or height - (y + radius * 2) * pixels

            assert_near(40 * pixels, gap_x, pixels, label .. " " .. anchor .. ": gap at the side in pixels")
            assert_near(25 * pixels, gap_y, pixels, label .. " " .. anchor .. ": gap above or below in pixels")
        end
    end)
end)

test("the position limits end at the screen's edges at every HUD scale", function()
    for_every_screen(function(harness, width, height, pixels, label)
        local x, y = harness.mod:set_radar_position(12000, 12000)

        assert_near(width, (x + 200) * pixels, pixels, label .. ": right edge in pixels")
        assert_near(height, (y + 200) * pixels, pixels, label .. ": bottom edge in pixels")
    end)
end)

test("a point straight ahead is projected onto the screen's middle at every HUD scale", function()
    for_every_screen(function(harness, width, height, pixels, label)
        local context = harness.mod:get_hud_projection_context(nil, { x = 0, y = 0, z = 0 }, {})
        local x, y = harness.mod:project_hud_world_to_screen_with_context({ x = 0, y = 10, z = 0 }, context)

        assert_near(width * 0.5, x * pixels, 1e-6, label .. ": x in pixels")
        assert_near(height * 0.5, y * pixels, 1e-6, label .. ": y in pixels")

        -- The HUD scale does not change what the camera sees.
        assert_near(width / height, context.tan_half_horizontal / context.tan_half_vertical, 1e-9,
            label .. ": aspect ratio")
    end)
end)

test("a HUD scale changed in the options counts at once, without a draw in between", function()
    local harness = new_harness(2560, 1440, 100)

    assert_near(1920, harness.mod:get_ui_space_size(), 1e-6, "width at 100%")
    harness.save.interface_settings.hud_scale = 50
    assert_near(3840, harness.mod:get_ui_space_size(), 1e-6, "width at 50%")
    harness.save.interface_settings.hud_scale = nil
    assert_near(1920, harness.mod:get_ui_space_size(), 1e-6, "width without a saved scale")
end)

test("during a draw the scale the game draws with is used and the game is not asked for it", function()
    local asked = 0
    local harness = new_harness(2560, 1440, 100, {
        hud_scale = function()
            asked = asked + 1

            return 4 / 3
        end,
    })
    local mod = harness.mod

    mod._hud_draw_scale = 2 / 3
    mod._overview_mode_active = true

    local x, y, _, radius = mod:get_radar_origin()

    assert_near(1920, x + radius, 1, "overview centre x")
    assert_near(1080, y + radius, 1, "overview centre y")
    assert_near(3840, mod:get_ui_space_size(), 1e-6, "width during the draw")
    assert_equal(0, asked, "times the game was asked during the draw")

    mod._hud_draw_scale = nil
    assert_near(1920, mod:get_ui_space_size(), 1e-6, "width after the draw")
    assert_equal(1, asked, "times the game was asked after the draw")
end)

test("without a usable HUD scale the resolution's own scale is used, and without a resolution 1920 by 1080", function()
    local broken_scales = {
        raises = function()
            error("no save data yet")
        end,
        none = noop,
        zero = function()
            return 0
        end,
        ["not a number"] = function()
            return 0 / 0
        end,
    }

    for name, hud_scale in pairs(broken_scales) do
        local width, height = new_harness(2560, 1440, 50, { hud_scale = hud_scale }).mod:get_ui_space_size()

        assert_near(1920, width, 1e-6, name .. ": width")
        assert_near(1080, height, 1e-6, name .. ": height")
    end

    for name, hud_module in pairs({ missing = false, empty = {} }) do
        assert_near(1920, new_harness(2560, 1440, 50, hud_module).mod:get_ui_space_size(), 1e-6,
            name .. " module: width")
    end

    -- Save data that is not there yet is asked for again.
    local ready = false
    local late = new_harness(2560, 1440, 50, {
        hud_scale = function()
            return ready and 2 / 3 or error("no save data yet")
        end,
    })

    assert_near(1920, late.mod:get_ui_space_size(), 1e-6, "width before the save data")
    ready = true
    assert_near(3840, late.mod:get_ui_space_size(), 1e-6, "width once the save data is there")

    local harness = new_harness(2560, 1440, 50)

    harness.env.RESOLUTION_LOOKUP = nil

    local width, height = harness.mod:get_ui_space_size()

    assert_equal("1920 1080", width .. " " .. height, "size without a resolution table")
end)

-- --------------------------------------------------------------------------------------------
-- Texts and the full-screen node, with the real HUD element
-- --------------------------------------------------------------------------------------------

--- Loads the real HUD element for a UI space; `state` holds the radar's place and what is shown.
local function load_hud(ui_width, ui_height, state)
    local env
    local texts = {}
    local scales = {}
    local mod = {}

    function mod:get()
        return nil
    end

    function mod:get_radar_color(_, fallback)
        return fallback
    end

    function mod:get_ui_space_size()
        scales[#scales + 1] = self._hud_draw_scale or "none"

        return ui_width, ui_height
    end

    function mod:get_radar_size()
        return state.size
    end

    function mod:get_configured_radar_size()
        return state.size
    end

    function mod:get_radar_range()
        if state.failure then
            error(state.failure)
        end

        return 25
    end

    function mod:get_radar_origin()
        return state.x, state.y, 200, state.size * 0.5
    end

    function mod:is_overview_mode_active()
        return state.overview == true
    end

    function mod:get_overview_zoom_range()
        return 25
    end

    function mod:get_normal_radar_zoom_indicator()
        return state.zoom_text, state.zoom_text and 1 or nil
    end

    function mod:get_max_radar_markers()
        return 200
    end

    mod.radar_projection_forward = noop
    mod.radar_profiler_mark = noop
    mod.error = function(_, message, detail)
        if not state.failure then
            error(string.format(message, detail))
        end
    end
    mod.is_enabled = function()
        return true
    end
    mod.should_draw_radar = mod.is_enabled
    mod.get_radar_snapshot = function()
        return { player_position = { x = 0, y = 0, z = 0 }, targets = {} }
    end

    function mod:io_dofile(path)
        local chunk = assert(loadfile(path .. ".lua"))

        setfenv(chunk, env)

        return chunk()
    end

    local modules = {
        ["scripts/managers/ui/ui_font_settings"] = { body_small = {}, hud_body = {} },
        ["scripts/managers/ui/ui_fonts"] = { get_font_options_by_style = noop },
        ["scripts/managers/ui/ui_renderer"] = {
            draw_text = function(_, text, font_size, _, position, size)
                texts[#texts + 1] = { text = text, font_size = font_size, x = position[1], y = position[2],
                    width = size[1], height = size[2] }
            end,
            begin_pass = function(ui_renderer, scenegraph, _, _, render_settings)
                ui_renderer.scale = render_settings.scale
                ui_renderer.ui_scenegraph = scenegraph
            end,
            end_pass = function(ui_renderer)
                ui_renderer.scale = nil
            end,
        },
        ["scripts/managers/ui/ui_scenegraph"] = {},
        ["scripts/managers/ui/ui_widget"] = {
            create_definition = function(passes)
                local definition = { content = {}, style = {} }

                for i = 1, #passes do
                    local pass = passes[i]

                    if pass.style_id then
                        definition.style[pass.style_id] = clone(pass.style)
                    end
                end

                return definition
            end,
            init = function(_, definition)
                return clone(definition)
            end,
            draw = noop,
        },
        ["scripts/settings/ui/ui_hud_settings"] = {},
        ["scripts/settings/ui/ui_settings"] = { player_bright_slot_colors = {} },
    }

    env = setmetatable({
        get_mod = function()
            return mod
        end,
        class = function(name)
            return { __class_name = name }
        end,
        require = function(name)
            return assert(modules[name], "unexpected require of " .. name)
        end,
        math = setmetatable({
            clamp = function(value, low, high)
                return math.max(low, math.min(high, value))
            end,
        }, { __index = math }),
        table = setmetatable({
            clone = clone,
            merge_recursive = function(destination, source)
                for key, value in pairs(source) do
                    destination[key] = value
                end

                return destination
            end,
        }, { __index = table }),
        Color = setmetatable({}, {
            __call = function(_, a, r, g, b)
                return { a, r, g, b }
            end,
        }),
        Gui = {},
        Quaternion = {},
        Vector2 = setmetatable({}, {
            __call = function(_, x, y)
                return { x, y, 0 }
            end,
        }),
        Vector3 = setmetatable({}, {
            __call = function(_, x, y, z)
                return { x, y, z }
            end,
        }),
    }, { __index = _G })

    local chunk = assert(loadfile(HUD_PATH))

    setfenv(chunk, env)

    local HudElementRadar = chunk()
    local draw_internal = named_upvalue(HudElementRadar.draw, "_draw_internal")
    local draw_marker_value_text = named_upvalue(draw_internal, "_draw_marker_value_text")

    local function replace(name, value)
        local _, index = named_upvalue(draw_internal, name)

        debug.setupvalue(draw_internal, index, value)
    end

    replace("RadarHudRenderer", { draw_radar_frame = noop, draw_box = noop })
    replace("RadarStrikemapGeometry", { is_active = noop })
    replace("RadarNavmesh", { is_active = noop })
    replace("_draw_screen_highlights", noop)

    local element = {
        _draw_layer = 1,
        _ui_scenegraph = { screen = { size = { 1920, 1080 }, position = { 0, 0, 0 } } },
    }

    return {
        element = element,
        mod = mod,
        scales = scales,
        --- Draws one frame through the element's own draw.
        draw = function(scale)
            table.clear(texts)
            HudElementRadar.draw(element, 0.01, 1, {}, { scale = scale }, nil)

            return texts
        end,
        --- Draws one marker's text at a render scale.
        marker_text = function(text, icon_size, scale)
            table.clear(texts)
            draw_marker_value_text({ scale = scale }, text, 100, 100, 1, icon_size, false, nil, "bottom_center")

            return texts[1]
        end,
    }
end

local RENDER_SCALES = { 0.5, 2 / 3, 1, 4 / 3, 2 }

test("a marker's text is drawn with a font size that follows the render scale like its box", function()
    local hud = load_hud(1920, 1080, { size = 300, x = 0, y = 0 })

    for _, sample in ipairs({ { "7", 20 }, { "5 m", 24 }, { "13 m", 32 }, { "120 m", 48 } }) do
        local base = hud.marker_text(sample[1], sample[2], 1)

        for _, scale in ipairs(RENDER_SCALES) do
            local drawn = hud.marker_text(sample[1], sample[2], scale)
            local label = sample[1] .. " at " .. scale

            assert_near(base.font_size * scale, drawn.font_size, 1e-9, label .. ": font size in pixels")
            -- `UIRenderer.draw_text` scales the place and the box itself.
            assert_equal(base.x .. " " .. base.y, drawn.x .. " " .. drawn.y, label .. ": place in UI units")
            assert_equal(base.width .. " " .. base.height, drawn.width .. " " .. drawn.height,
                label .. ": box in UI units")
        end
    end

    assert_equal(1, hud.marker_text("7", 20, 0.01).font_size, "the smallest font size")
end)

test("the overview legends and the zoom indicator follow the render scale", function()
    for _, state in ipairs({
        { overview = true, size = 1000, x = 460, y = 40, count = 2 },
        { zoom_text = "50 m", size = 300, x = 40, y = 220, count = 1 },
    }) do
        local hud = load_hud(1920, 1080, state)
        local base = clone(hud.draw(1))

        assert_equal(state.count, #base, "texts at a render scale of 1")

        for _, scale in ipairs(RENDER_SCALES) do
            local drawn = hud.draw(scale)

            assert_equal(state.count, #drawn, "texts at " .. scale)

            for i = 1, #base do
                assert_near(base[i].font_size * scale, drawn[i].font_size, 1e-9, base[i].text .. " at " .. scale
                    .. ": font size in pixels")
                assert_equal(base[i].width, drawn[i].width, base[i].text .. " at " .. scale .. ": box in UI units")
            end
        end
    end
end)

test("the full-screen node and the zoom indicator use the UI space of the HUD scale", function()
    -- A radar in the lower half of a 3840 by 2160 UI space, which 1920 by 1080 would put off screen.
    local hud = load_hud(3840, 2160, { zoom_text = "50 m", size = 300, x = 3500, y = 1800 })
    local text = hud.draw(2 / 3)[1]
    local size = hud.element._ui_scenegraph.screen.size

    assert_equal("3840 2160", size[1] .. " " .. size[2], "the full-screen node")
    assert_true(text.y + text.height <= 1800 and text.y > 1700, "the zoom indicator is not right above the radar: "
        .. text.y)
    assert_true(text.x > 3500 and text.x + text.width < 3800, "the zoom indicator is not centred above the radar: "
        .. text.x)
end)

test("the HUD element gives the draw's scale to every step of a draw and takes it back afterwards", function()
    local state = { zoom_text = "50 m", size = 300, x = 40, y = 220 }
    local hud = load_hud(1920, 1080, state)

    hud.draw(2 / 3)
    -- The full-screen node before the pass and the zoom indicator within it.
    assert_equal(2, #hud.scales, "reads of the UI space in one draw")
    assert_near(2 / 3, hud.scales[1], 1e-9, "the scale for the full-screen node")
    assert_near(2 / 3, hud.scales[2], 1e-9, "the scale for the zoom indicator")
    assert_equal(nil, hud.mod._hud_draw_scale, "the scale after the draw")

    hud.draw(4 / 3)
    assert_near(4 / 3, hud.scales[4], 1e-9, "the scale of a later draw")

    state.failure = "a broken marker"
    hud.draw(1)
    assert_equal(nil, hud.mod._hud_draw_scale, "the scale after a failed draw")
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
