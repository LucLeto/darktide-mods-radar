-- How a pooled marker widget is styled for a target.
-- Loads the real HUD element and widget modules against a fake UI stack, takes
-- `_apply_marker_widget` from the HUD draw's upvalues, and draws through the real
-- `draw_marker_widget`. Each layer a target shows is drawn in that target's colour, faded by the
-- share of its opacity a target's height keeps, a widget the pool hands from target to target
-- draws exactly what a fresh widget draws, and a layer the target does not show is left untouched.
-- An emblem's fill is centred on its icon as the icon is drawn, by its ratio, one layer below it and
-- above threat layers lowered by a render layer, and takes the share of its opacity the icon is drawn with.
-- An overlay beside the icon sits a gap left of it, centred on its row, in the marker colour unless it has
-- one of its own; the gap is a tenth of the icon, at least a pixel, or the visual's own share of the icon,
-- which has no minimum and below zero lays the overlay over the icon's box. `_target_visual` gives a crate
-- that Field Improvisation improves the upgrade icon beside it and its improved colour, as the mod says, and
-- leaves every other crate as before.

local HUD_PATH = "Radar/scripts/mods/Radar/ui/Radar_hud_element.lua"
local UI_SCALE = 4 / 3
local WHITE = { 255, 255, 255, 255 }
local ARROW_COLOR = { 200, 10, 20, 30 }
local ENEMY_KIND = "enemy_poxwalker"
local BOSS_KIND = "enemy_captain"
local ITEM_KIND = "pickup_ammo_small"
local ARROW_UP = "content/ui/materials/icons/circumstances/more_resistance_01"
local MARKED_RING = "content/ui/materials/backgrounds/scanner/scanner_map_marker"
local ARROW_SIZE_RATIO = 0.34
local ARROW_CENTRE_RATIO = 0.885
local ARROW_MIN_SIZE = 6
local LAYERS = { "radius_icon", "flash_icon", "marked_ring", "plate_icon", "ring_icon", "fill_icon", "icon",
    "glyph_icon", "overlay_icon", "title_icon", "arrow_icon" }
local UPGRADE_ICON = "content/ui/materials/icons/crafting/upgrade_item"
local IMPROVED_KINDS = { "pocketable_ammo_crate", "pocketable_medical_crate", "pickup_ammo_cache_deployable",
    "medical_crate_deployable" }
local STIMM_KIND = "broker_stimm_field_crate_deployable"
local IMPROVED_COLOR_KIND_BY_KIND = {
    pocketable_ammo_crate = "improved_ammo_crate",
    pickup_ammo_cache_deployable = "improved_ammo_crate",
    pocketable_medical_crate = "improved_medical_crate",
    medical_crate_deployable = "improved_medical_crate",
}
local OVERLAY_GAP_RATIO_BY_KIND = {
    pickup_ammo_cache_deployable = -0.22,
    medical_crate_deployable = -0.05,
}
local IMPROVED_STATIC_FIELDS = { "improved_icon", "overlay_anchor", "overlay_base_size", "overlay_gap_ratio" }

local function assert_equal(expected, actual, message)
    if expected ~= actual then
        error((message or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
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

local function named_upvalue(fn, expected_name)
    for index = 1, 255 do
        local name, value = debug.getupvalue(fn, index)

        if name == nil then
            error("missing upvalue `" .. expected_name .. "`", 2)
        elseif name == expected_name then
            return value
        end
    end
end

local function color_text(color)
    return table.concat({ tostring(color[1]), tostring(color[2]), tostring(color[3]), tostring(color[4]) }, ",")
end

local function same_values(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then
        return a == b
    end

    for key, value in pairs(a) do
        if not same_values(value, b[key]) then
            return false
        end
    end

    for key in pairs(b) do
        if a[key] == nil then
            return false
        end
    end

    return true
end

--- Loads the HUD element against a fake UI stack and returns what the specs need from it.
local function new_harness()
    local harness = {}
    local records = nil
    local mod = {}
    local env

    function mod:get()
        return nil
    end

    function mod:info()
    end

    function mod:get_radar_color(prefix, fallback)
        if prefix == "vertical_arrow" then
            return ARROW_COLOR
        end

        return fallback
    end

    function mod:io_dofile(path)
        local chunk = assert(loadfile(path .. ".lua"))

        setfenv(chunk, env)

        return chunk()
    end

    local UIWidget = {}

    function UIWidget.create_definition(passes, scenegraph_id)
        local definition = { passes = {}, content = {}, style = {}, scenegraph_id = scenegraph_id }

        for i = 1, #passes do
            local pass = passes[i]

            definition.passes[i] = pass

            if pass.value_id then
                definition.content[pass.value_id] = pass.value
            end

            if pass.style_id then
                definition.style[pass.style_id] = pass.style
            end
        end

        return definition
    end

    function UIWidget.init(name, definition)
        return {
            name = name,
            visible = true,
            passes = definition.passes,
            content = clone(definition.content),
            style = clone(definition.style),
            scenegraph_id = definition.scenegraph_id,
            offset = { 0, 0, 0 },
        }
    end

    -- The game's widget draw, as far as a marker needs it: every visible pass in order, with
    -- the content and style it reads.
    function UIWidget.draw(widget)
        for i = 1, #widget.passes do
            local pass = widget.passes[i]
            local style = widget.style[pass.style_id]
            local visibility_function = pass.visibility_function

            if visibility_function == nil or visibility_function(widget.content, style) then
                local parts = { pass.pass_type, tostring(widget.content[pass.value_id]),
                    "at", color_text(style.offset), "size", color_text(style.size) }

                if pass.pass_type == "text" then
                    parts[#parts + 1] = "font " .. tostring(style.font_size) .. " colour " .. color_text(style.text_color)
                else
                    parts[#parts + 1] = "colour " .. color_text(style.color)
                end

                local material_values = style.material_values

                if material_values then
                    for part = 1, 4 do
                        parts[#parts + 1] = color_text(material_values["part_" .. part .. "_color"])
                    end

                    parts[#parts + 1] = tostring(material_values.display_mode)
                end

                records[#records + 1] = table.concat(parts, " ")
            end
        end
    end

    local UIRenderer = {}

    function UIRenderer.script_draw_bitmap(_, material, position, size, color)
        records[#records + 1] = string.format("bitmap %s at %s,%s,%s size %s,%s colour %s", tostring(material),
            tostring(position[1]), tostring(position[2]), tostring(position[3]), tostring(size[1]),
            tostring(size[2]), color_text(color))
    end

    local modules = {
        ["scripts/managers/ui/ui_font_settings"] = { body_small = {}, hud_body = {} },
        ["scripts/managers/ui/ui_fonts"] = {},
        ["scripts/managers/ui/ui_renderer"] = UIRenderer,
        ["scripts/managers/ui/ui_scenegraph"] = {
            world_position = function(scenegraph, id)
                return scenegraph[id].world_position
            end,
        },
        ["scripts/managers/ui/ui_widget"] = UIWidget,
        ["scripts/settings/ui/ui_hud_settings"] = {},
        ["scripts/settings/ui/ui_settings"] = {
            player_bright_slot_colors = {
                { 255, 1, 2, 3 },
                { 255, 4, 5, 6 },
                { 255, 7, 8, 9 },
                { 255, 10, 11, 12 },
            },
        },
    }
    local game_table = setmetatable({
        clone = clone,
        merge_recursive = function(destination, source)
            for key, value in pairs(source) do
                destination[key] = value
            end

            return destination
        end,
    }, { __index = table })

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
        table = game_table,
        Color = setmetatable({}, {
            __call = function(_, a, r, g, b)
                return { a, r, g, b }
            end,
        }),
        Gui = {
            scale_vector3 = function(vector, scale)
                return { vector[1] * scale, vector[2] * scale, vector[3] }
            end,
        },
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
    local widgets = named_upvalue(draw_internal, "RadarHudWidgets")
    local ui_renderer = {
        scale = UI_SCALE,
        render_settings = {},
        ui_scenegraph = { screen = { world_position = { 3, 5, 7 } } },
    }

    harness.mod = mod
    harness.env = env
    harness.apply = named_upvalue(draw_internal, "_apply_marker_widget")
    harness.new_widget = named_upvalue(widgets.ensure_marker_widgets, "_create_marker_widget")
    harness.target_visual = named_upvalue(draw_internal, "_target_visual")
    harness.build_draw_cache = named_upvalue(draw_internal, "_build_draw_cache")
    harness.presentations = named_upvalue(harness.target_visual, "PRESENTATIONS")

    --- Draws a widget and returns what was drawn, one line per bitmap or pass.
    function harness.draw(widget)
        records = {}
        widgets.draw_marker_widget(widget, ui_renderer)

        return records
    end

    return harness
end

local tests = {}

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

--- A visual and target showing every layer, each in a colour of its own.
local function full_case()
    return {
        visual = {
            icon = "icon",
            color = { 255, 11, 12, 13 },
            plate_icon = "plate",
            plate_color = { 254, 21, 22, 23 },
            fill_icon = "fill",
            fill_color = { 251, 51, 52, 53 },
            overlay_icon = "overlay",
            overlay_color = { 253, 31, 32, 33 },
            title_icon = "title",
            radius_icon = "radius",
            radius_color = { 252, 41, 42, 43 },
        },
        target = { kind = ITEM_KIND, vertical_state = "up" },
        icon_size = 20,
        radius_icon_size = 50,
    }
end

local function apply(harness, widget, case)
    harness.apply(widget, case.visual, case.x or 100, case.y or 200, case.z or 10, case.target, case.icon_size,
        case.bracket_x, case.bracket_y, case.bracket_size, case.radius_icon_size)
end

--- The colour each layer is drawn in, by the marker's own rules.
-- A target that fades with its height difference keeps that share of every layer's opacity,
-- rounded to a whole alpha, after a mastiff pin has taken the fill. An emblem's fill takes the share of
-- its opacity the icon is drawn with. An overlay beside the icon without a colour of its own takes the
-- marker colour; every other overlay without one stays white.
local function expected_colors(visual, target)
    local pinned = target ~= nil and target.disabled_by_mastiff == true
    local elevation_alpha = target ~= nil and target.elevation_alpha or nil
    local function scaled(color)
        local copy = clone(color)

        if elevation_alpha ~= nil then
            copy[1] = math.max(0, math.min(255, math.floor(copy[1] * elevation_alpha + 0.5)))
        end

        return copy
    end
    local function faded(color)
        local copy = clone(color)

        if pinned then
            copy[1] = 0
        end

        return scaled(copy)
    end

    local icon = faded(visual.color or WHITE)
    local fill = clone(visual.fill_color or WHITE)

    fill[1] = math.max(0, math.min(255, math.floor((fill[1] or 255) * icon[1] / 255 + 0.5)))

    return {
        icon = icon,
        plate = scaled(visual.plate_color or WHITE),
        ring = scaled(visual.ring_color or WHITE),
        flash = scaled(visual.flash_color or WHITE),
        fill = fill,
        overlay = faded(visual.overlay_color or (visual.overlay_anchor == "center_left" and visual.color) or WHITE),
        title = scaled(visual.color or WHITE),
        radius = scaled(visual.radius_color or visual.color or WHITE),
        G = scaled(visual.color or WHITE),
        [MARKED_RING] = scaled(WHITE),
        [ARROW_UP] = scaled(ARROW_COLOR),
        ["content/ui/materials/icons/circumstances/less_resistance_01"] = scaled(ARROW_COLOR),
    }
end

--- The colour a layer was drawn in, by its material or text, whether drawn as a bitmap or as a
-- pass of the game's widget draw.
local function drawn_color(records, material)
    for i = 1, #records do
        local record = records[i]

        if record:match("^%S+ (%S+)") == material then
            return record:match(" colour (%S+)")
        end
    end

    return nil
end

test("each layer a target shows is drawn in its own colour, in pass order", function()
    local harness = new_harness()
    local case = full_case()
    local widget = harness.new_widget(1)

    apply(harness, widget, case)

    local records = harness.draw(widget)
    local colors = expected_colors(case.visual, case.target)
    local order = { "radius", "plate", "fill", "icon", "overlay", "title", ARROW_UP }

    assert_equal(#order, #records, "bitmap count")

    for i = 1, #order do
        local material = records[i]:match("^bitmap (%S+)")

        assert_equal(order[i], material, "layer " .. i)
        assert_equal(color_text(colors[material]), drawn_color(records, material), material .. " colour")
    end

    -- A glyph is text, drawn by the game's widget draw in the marker colour.
    case.visual.glyph = "G"
    apply(harness, widget, case)
    records = harness.draw(widget)

    assert_equal("255,11,12,13", drawn_color(records, "G"), "glyph colour")
end)

test("an enemy pinned by a mastiff is drawn without fill", function()
    local harness = new_harness()
    local case = full_case()
    local widget = harness.new_widget(1)

    case.target = { kind = ENEMY_KIND, disabled_by_mastiff = true }
    apply(harness, widget, case)

    local records = harness.draw(widget)

    assert_equal("0,11,12,13", drawn_color(records, "icon"), "icon")
    assert_equal("0,31,32,33", drawn_color(records, "overlay"), "overlay")
    assert_equal(nil, drawn_color(records, "fill"), "an emblem's fill under a pinned icon")
    assert_equal("254,21,22,23", drawn_color(records, "plate"), "plate keeps its fill")
    assert_equal("255,11,12,13", drawn_color(records, "title"), "title keeps its fill")
end)

test("a target that fades with its height draws every layer with that share of its opacity", function()
    local harness = new_harness()
    local case = full_case()
    local widget = harness.new_widget(1)

    case.visual.plate_color = { 0, 21, 22, 23 }
    case.target.elevation_alpha = 0.675

    local shared_visual = clone(case.visual)

    apply(harness, widget, case)

    local records = harness.draw(widget)

    assert_equal("172,11,12,13", drawn_color(records, "icon"), "icon")
    assert_equal("0,21,22,23", drawn_color(records, "plate"), "a transparent plate stays transparent")
    assert_equal("171,31,32,33", drawn_color(records, "overlay"), "overlay")
    assert_equal("169,51,52,53", drawn_color(records, "fill"), "an emblem's fill fading with its icon")
    assert_equal("172,11,12,13", drawn_color(records, "title"), "title")
    assert_equal("170,41,42,43", drawn_color(records, "radius"), "radius ring")
    assert_equal("135,10,20,30", drawn_color(records, ARROW_UP), "vertical arrow")
    assert_equal(true, same_values(shared_visual, case.visual), "the shared visual's colours were changed")

    -- The glyph, and the coherency backplate, frame and flash.
    case.visual.glyph = "G"
    apply(harness, widget, case)
    assert_equal("172,11,12,13", drawn_color(harness.draw(widget), "G"), "glyph")

    apply(harness, widget, {
        visual = {
            icon = "icon",
            color = { 255, 4, 5, 6 },
            size = 15,
            plate_icon = "plate",
            plate_color = { 200, 0, 0, 0 },
            ring_icon = "ring",
            ring_color = { 255, 4, 5, 6 },
            flash_icon = "flash",
            flash_color = { 120, 255, 255, 255 },
        },
        target = { kind = "player_teammate", elevation_alpha = 0.5 },
        icon_size = 20,
    })
    records = harness.draw(widget)

    assert_equal("100,0,0,0", drawn_color(records, "plate"), "coherency backplate")
    assert_equal("128,4,5,6", drawn_color(records, "ring"), "coherency frame")
    assert_equal("60,255,255,255", drawn_color(records, "flash"), "coherency flash")

    -- A mastiff pin and the fade together leave no fill, and a marked ring fades through its colour.
    case.visual.glyph = nil
    case.visual.marked_player_slots_mask = 3
    case.target = { kind = ENEMY_KIND, disabled_by_mastiff = true, elevation_alpha = 0.5 }
    apply(harness, widget, case)
    records = harness.draw(widget)

    assert_equal("0,11,12,13", drawn_color(records, "icon"), "pinned and faded icon")
    assert_equal("0,31,32,33", drawn_color(records, "overlay"), "pinned and faded overlay")
    assert_equal(nil, drawn_color(records, "fill"), "a fill under a pinned and faded icon")
    assert_equal("128,255,255,255", drawn_color(records, MARKED_RING), "marked ring")

    -- The same widget, handed to a target at the player's height, draws at full opacity again.
    case.target = { kind = ITEM_KIND, vertical_state = "up" }
    apply(harness, widget, case)
    records = harness.draw(widget)

    assert_equal("255,11,12,13", drawn_color(records, "icon"), "icon after the fade")
    assert_equal("251,51,52,53", drawn_color(records, "fill"), "fill after the fade")
    assert_equal("252,41,42,43", drawn_color(records, "radius"), "radius ring after the fade")
    assert_equal("200,10,20,30", drawn_color(records, ARROW_UP), "vertical arrow after the fade")
    assert_equal("255,255,255,255", drawn_color(records, MARKED_RING), "marked ring after the fade")
end)

test("a layer the target does not show is left untouched", function()
    local harness = new_harness()
    local widget = harness.new_widget(1)

    apply(harness, widget, full_case())

    local before = clone(widget.style)

    apply(harness, widget, {
        visual = { icon = "icon", color = { 255, 1, 2, 3 }, plate_icon = "", fill_icon = "", overlay_icon = "",
            title_icon = "" },
        target = { kind = ITEM_KIND },
        icon_size = 30,
        x = 40,
        y = 60,
    })

    local untouched = { "radius_icon", "plate_icon", "fill_icon", "glyph_icon", "overlay_icon", "title_icon",
        "arrow_icon" }

    for i = 1, #untouched do
        local layer = untouched[i]

        assert_equal(true, same_values(before[layer], widget.style[layer]), layer .. " was restyled")
    end

    assert_equal(false, same_values(before.icon, widget.style.icon), "the icon was not restyled")

    local records = harness.draw(widget)

    assert_equal(1, #records, "only the icon is drawn")
    assert_equal("255,1,2,3", drawn_color(records, "icon"), "icon")

    -- An enemy's vertical arrow is sized from the overlay, which stays uncoloured while hidden.
    local overlay_color = clone(widget.style.overlay_icon.color)

    apply(harness, widget, {
        visual = { icon = "icon", overlay_color = { 255, 9, 9, 9 }, overlay_base_size = 10, background_base_size = 20 },
        target = { kind = ENEMY_KIND, vertical_state = "up" },
        icon_size = 24,
        bracket_size = 40,
    })

    assert_equal(true, same_values(overlay_color, widget.style.overlay_icon.color), "the hidden overlay was coloured")
end)

--- The arrow's top left and size for a base box and size.
local function expected_arrow(base_x, base_y, base_size, arrow_base)
    local arrow_size = math.max(ARROW_MIN_SIZE, math.floor(arrow_base * ARROW_SIZE_RATIO + 0.5))
    local inset = (base_size - arrow_base) * 0.5
    local centre = arrow_base * ARROW_CENTRE_RATIO

    return math.floor(base_x + inset + centre - arrow_size * 0.5 + 0.5),
        math.floor(base_y + inset + centre - arrow_size * 0.5 + 0.5), arrow_size
end

test("an enemy's vertical arrow sits on its brackets, sized from its overlay whether shown or not", function()
    local harness = new_harness()

    for _, overlay_icon in ipairs({ "overlay", "" }) do
        local widget = harness.new_widget(1)

        apply(harness, widget, {
            visual = {
                icon = "icon",
                overlay_icon = overlay_icon,
                overlay_base_size = 10,
                background_base_size = 20,
            },
            target = { kind = ENEMY_KIND, vertical_state = "up" },
            icon_size = 24,
            bracket_x = 90,
            bracket_y = 190,
            bracket_size = 40,
        })

        local x, y, size = expected_arrow(90, 190, 40, 12)
        local arrow_style = widget.style.arrow_icon

        assert_equal(x, arrow_style.offset[1], "arrow x with overlay `" .. overlay_icon .. "`")
        assert_equal(y, arrow_style.offset[2], "arrow y with overlay `" .. overlay_icon .. "`")
        assert_equal(size, arrow_style.size[1], "arrow size with overlay `" .. overlay_icon .. "`")
    end

    -- A boss's and an item's arrow keep to the icon box instead.
    for _, kind in ipairs({ BOSS_KIND, ITEM_KIND }) do
        local widget = harness.new_widget(1)

        apply(harness, widget, {
            visual = { icon = "icon", overlay_icon = "overlay", overlay_base_size = 10, background_base_size = 20 },
            target = { kind = kind, vertical_state = "up" },
            icon_size = 24,
            bracket_x = 90,
            bracket_y = 190,
            bracket_size = 40,
        })

        local x, y, size = expected_arrow(100, 200, 24, 24)
        local arrow_style = widget.style.arrow_icon

        assert_equal(x, arrow_style.offset[1], kind .. " arrow x")
        assert_equal(y, arrow_style.offset[2], kind .. " arrow y")
        assert_equal(size, arrow_style.size[1], kind .. " arrow size")
    end
end)

test("a teammate's coherency layers are centred on the icon, by their ratio, below it", function()
    local harness = new_harness()

    for _, icon_size in ipairs({ 10, 15, 19, 30, 48 }) do
        local widget = harness.new_widget(1)
        local label = "size " .. icon_size

        apply(harness, widget, {
            visual = {
                icon = "icon",
                color = { 255, 4, 5, 6 },
                size = 15,
                plate_icon = "plate",
                plate_color = { 200, 0, 0, 0 },
                plate_base_size = 30,
                ring_icon = "ring",
                ring_color = { 255, 4, 5, 6 },
                ring_base_size = 30,
                flash_icon = "flash",
                flash_color = { 120, 255, 255, 255 },
                flash_base_size = 36,
            },
            target = { kind = "player_teammate" },
            icon_size = icon_size,
        })

        local centre = 100 * 2 + icon_size

        for layer, base_size in pairs({ plate_icon = 30, ring_icon = 30, flash_icon = 36 }) do
            local layer_style = widget.style[layer]
            local margin = math.floor(icon_size * (base_size / 15 - 1) * 0.5 + 0.5)

            assert_equal(icon_size + margin * 2, layer_style.size[1], label .. " " .. layer .. " width")
            assert_equal(layer_style.size[1], layer_style.size[2], label .. " " .. layer .. " is not square")
            assert_equal(centre, layer_style.offset[1] * 2 + layer_style.size[1], label .. " " .. layer .. " is off centre")
            assert_equal(200 * 2 + icon_size, layer_style.offset[2] * 2 + layer_style.size[2],
                label .. " " .. layer .. " is off centre vertically")
        end

        -- Bottom to top; flash, backplate, ring (on the brackets' layer), icon.
        assert_equal(7, widget.style.flash_icon.offset[3], label .. " flash layer")
        assert_equal(8, widget.style.plate_icon.offset[3], label .. " backplate layer")
        assert_equal(9, widget.style.ring_icon.offset[3], label .. " ring layer")
        assert_equal(10, widget.style.icon.offset[3], label .. " icon layer")

        local records = harness.draw(widget)
        local order = { "flash", "plate", "ring", "icon" }

        assert_equal(#order, #records, label .. " bitmap count")

        for i = 1, #order do
            assert_equal(order[i], records[i]:match("^bitmap (%S+)"), label .. " layer " .. i)
        end

        assert_equal("120,255,255,255", drawn_color(records, "flash"), label .. " flash colour")
        assert_equal("200,0,0,0", drawn_color(records, "plate"), label .. " backplate colour")
        assert_equal("255,4,5,6", drawn_color(records, "ring"), label .. " ring colour")
    end

    -- A ring or flash without a base size takes the icon's box, and a target without them draws neither.
    local widget = harness.new_widget(1)

    apply(harness, widget, {
        visual = { icon = "icon", size = 15, ring_icon = "ring", flash_icon = "flash" },
        target = { kind = "player_teammate" },
        icon_size = 20,
    })

    assert_equal(20, widget.style.ring_icon.size[1], "ring without a base size")
    assert_equal(100, widget.style.ring_icon.offset[1], "ring without a base size is not on the icon")
    assert_equal(20, widget.style.flash_icon.size[1], "flash without a base size")

    apply(harness, widget, { visual = { icon = "icon", size = 15 }, target = { kind = ITEM_KIND }, icon_size = 20 })

    local records = harness.draw(widget)

    assert_equal(1, #records, "a reused widget kept its ring or flash")

    -- The flash belongs to the frame, so a flash without one is not drawn.
    apply(harness, widget, {
        visual = { icon = "icon", size = 15, flash_icon = "flash", flash_base_size = 30 },
        target = { kind = "player_teammate" },
        icon_size = 20,
    })

    assert_equal(1, #harness.draw(widget), "a flash without its frame was drawn")
end)

test("an enemy's threat layers are centred on its icon by their ratio, below every marker's icon", function()
    local harness = new_harness()

    for _, render_layer in ipairs({ 0, 1, 4, 5 }) do
        for _, icon_size in ipairs({ 6, 10, 17, 40 }) do
            local widget = harness.new_widget(1)
            local label = "render layer " .. render_layer .. ", size " .. icon_size
            local case = {
                visual = {
                    icon = "icon",
                    color = { 220, 255, 0, 0 },
                    overlay_icon = "overlay",
                    overlay_color = { 255, 1, 2, 3 },
                    background_base_size = 12,
                    overlay_base_size = 8,
                    size = 12,
                    plate_icon = "plate",
                    plate_color = { 200, 120, 5, 6 },
                    plate_base_size = 21,
                    ring_icon = "ring",
                    ring_color = { 255, 216, 229, 207 },
                    ring_base_size = 24,
                    flash_icon = "flash",
                    flash_color = { 120, 255, 40, 30 },
                    flash_base_size = 27,
                    decoration_layer_drop = render_layer,
                },
                target = { kind = ENEMY_KIND, render_layer = render_layer },
                icon_size = icon_size,
                z = 10 + render_layer,
            }

            apply(harness, widget, case)

            for layer, base_size in pairs({ plate_icon = 21, ring_icon = 24, flash_icon = 27 }) do
                local layer_style = widget.style[layer]
                local margin = math.floor(icon_size * (base_size / 12 - 1) * 0.5 + 0.5)

                assert_equal(icon_size + margin * 2, layer_style.size[1], label .. " " .. layer .. " width")
                assert_equal(layer_style.size[1], layer_style.size[2], label .. " " .. layer .. " is not square")
                assert_equal(100 * 2 + icon_size, layer_style.offset[1] * 2 + layer_style.size[1],
                    label .. " " .. layer .. " is off centre")
                assert_equal(200 * 2 + icon_size, layer_style.offset[2] * 2 + layer_style.size[2],
                    label .. " " .. layer .. " is off centre vertically")
            end

            -- The threat layers keep the layers of an enemy without a render layer, under every icon.
            assert_equal(7, widget.style.flash_icon.offset[3], label .. " flash layer")
            assert_equal(8, widget.style.plate_icon.offset[3], label .. " backplate layer")
            assert_equal(9, widget.style.ring_icon.offset[3], label .. " frame layer")
            assert_equal(10 + render_layer, widget.style.icon.offset[3], label .. " icon layer")
            assert_equal(11 + render_layer, widget.style.overlay_icon.offset[3], label .. " overlay layer")

            local records = harness.draw(widget)
            local order = { "flash", "plate", "ring", "icon", "overlay" }

            assert_equal(#order, #records, label .. " bitmap count")

            for i = 1, #order do
                assert_equal(order[i], records[i]:match("^bitmap (%S+)"), label .. " layer " .. i)
            end

            assert_equal("120,255,40,30", drawn_color(records, "flash"), label .. " flash colour")
            assert_equal("200,120,5,6", drawn_color(records, "plate"), label .. " backplate colour")
            assert_equal("255,216,229,207", drawn_color(records, "ring"), label .. " frame colour")
            assert_equal("220,255,0,0", drawn_color(records, "icon"), label .. " background colour")
            assert_equal("255,1,2,3", drawn_color(records, "overlay"), label .. " icon colour")

            -- An enemy whose background became the backplate draws no disc, and everything else where it was.
            local traded = harness.new_widget(1)

            case.visual.icon = nil
            case.visual.plate_color = case.visual.color
            apply(harness, traded, case)

            local traded_records = harness.draw(traded)
            local traded_order = { "flash", "plate", "ring", "overlay" }

            assert_equal(#traded_order, #traded_records, label .. " bitmap count without the disc")

            for i = 1, #traded_order do
                assert_equal(traded_order[i], traded_records[i]:match("^bitmap (%S+)"),
                    label .. " layer " .. i .. " without the disc")
            end

            assert_equal("220,255,0,0", drawn_color(traded_records, "plate"), label .. " backplate colour without the disc")
            assert_equal(records[2]:gsub(" colour %S+", ""), traded_records[2]:gsub(" colour %S+", ""),
                label .. " backplate moved without the disc")

            for _, i in ipairs({ 1, 3 }) do
                assert_equal(records[i], traded_records[i], label .. " " .. traded_order[i] .. " moved without the disc")
            end

            assert_equal(records[5], traded_records[4], label .. " icon moved without the disc")
        end
    end

    -- The same widget handed on to the enemy without threat awareness draws its own two layers again.
    local widget = harness.new_widget(1)

    apply(harness, widget, {
        visual = {
            icon = "icon",
            size = 12,
            ring_icon = "ring",
            ring_base_size = 24,
            plate_icon = "plate",
            plate_base_size = 21,
            decoration_layer_drop = 4,
        },
        target = { kind = ENEMY_KIND, render_layer = 4 },
        icon_size = 12,
        z = 14,
    })
    apply(harness, widget, {
        visual = { icon = "icon", overlay_icon = "overlay", size = 12, background_base_size = 12, overlay_base_size = 8 },
        target = { kind = ENEMY_KIND, render_layer = 4 },
        icon_size = 12,
        z = 14,
    })

    local records = harness.draw(widget)

    assert_equal(2, #records, "a reused widget kept the threat layers")
    assert_equal("icon", records[1]:match("^bitmap (%S+)"), "the icon")
    assert_equal("overlay", records[2]:match("^bitmap (%S+)"), "the overlay")
end)

test("an icon scale draws the base icon smaller and centred, every other layer on the full marker box", function()
    local harness = new_harness()

    for _, icon_size in ipairs({ 10, 17, 25, 40 }) do
        local label = "size " .. icon_size
        local plain = harness.new_widget(1)
        local scaled = harness.new_widget(1)
        local visual = {
            icon = "icon",
            color = { 255, 255, 64, 64 },
            size = 16,
            plate_icon = "plate",
            plate_color = { 235, 16, 18, 20 },
            plate_base_size = 32,
            ring_icon = "ring",
            ring_color = { 255, 216, 229, 207 },
            ring_base_size = 32,
            decoration_layer_drop = 5,
        }
        local target = { kind = BOSS_KIND, render_layer = 5 }

        apply(harness, plain, { visual = visual, target = target, icon_size = icon_size, z = 15 })
        visual.icon_scale = 0.75
        apply(harness, scaled, { visual = visual, target = target, icon_size = icon_size, z = 15 })

        local inset = math.floor(icon_size * 0.25 * 0.5 + 0.5)

        assert_equal(icon_size - inset * 2, scaled.style.icon.size[1], label .. " icon width")
        assert_equal(scaled.style.icon.size[1], scaled.style.icon.size[2], label .. " icon is not square")
        assert_equal(100 + inset, scaled.style.icon.offset[1], label .. " icon left edge")
        assert_equal(200 + inset, scaled.style.icon.offset[2], label .. " icon top edge")
        assert_equal(plain.style.icon.offset[3], scaled.style.icon.offset[3], label .. " icon layer")

        for _, layer in ipairs({ "plate_icon", "ring_icon" }) do
            for i = 1, 3 do
                assert_equal(plain.style[layer].offset[i], scaled.style[layer].offset[i], label .. " " .. layer .. " moved")
            end

            assert_equal(plain.style[layer].size[1], scaled.style[layer].size[1], label .. " " .. layer .. " resized")
        end
    end

    -- A widget handed on to a visual without the scale draws its icon on the whole box again.
    local widget = harness.new_widget(1)

    apply(harness, widget, { visual = { icon = "icon", size = 16, icon_scale = 0.75 }, target = { kind = BOSS_KIND },
        icon_size = 24 })
    apply(harness, widget, { visual = { icon = "icon", size = 16 }, target = { kind = BOSS_KIND }, icon_size = 24 })
    assert_equal(24, widget.style.icon.size[1], "a reused widget kept the smaller icon")
    assert_equal(100, widget.style.icon.offset[1], "a reused widget kept the icon's inset")
end)

test("an emblem's fill is centred on its icon as drawn, by its ratio, one layer below it, fading with it", function()
    local harness = new_harness()

    for _, icon_size in ipairs({ 6, 10, 13, 17, 24, 25, 40 }) do
        for _, icon_scale in ipairs({ false, 0.75 }) do
            local label = "size " .. icon_size .. (icon_scale and " at three quarters" or "")
            local widget = harness.new_widget(1)
            local visual = {
                icon = "icon",
                color = { 255, 255, 64, 64 },
                size = 16,
                fill_icon = "fill",
                fill_color = { 255, 255, 255, 255 },
                fill_base_size = 29,
                icon_scale = icon_scale or nil,
            }

            apply(harness, widget, { visual = visual, target = { kind = BOSS_KIND }, icon_size = icon_size, z = 15 })

            local icon_style = widget.style.icon
            local fill_style = widget.style.fill_icon
            local drawn = icon_style.size[1]
            local margin = math.floor(drawn * (29 / 16 - 1) * 0.5 + 0.5)

            assert_equal(drawn + margin * 2, fill_style.size[1], label .. " fill width")
            assert_equal(fill_style.size[1], fill_style.size[2], label .. " fill is not square")
            assert_equal(icon_style.offset[1] - margin, fill_style.offset[1], label .. " fill left edge")
            assert_equal(icon_style.offset[2] - margin, fill_style.offset[2], label .. " fill top edge")
            assert_equal(icon_style.offset[3] - 1, fill_style.offset[3], label .. " fill layer")
            assert_equal("255,255,255,255", color_text(fill_style.color), label .. " fill colour")

            local records = harness.draw(widget)

            assert_equal("bitmap fill", records[1]:match("^%S+ %S+"), label .. " the fill is not drawn first")
            assert_equal("bitmap icon", records[2]:match("^%S+ %S+"), label .. " the icon is not drawn over the fill")
        end
    end

    -- Without a base size of its own the fill takes the icon's box; a widget handed on draws none.
    local widget = harness.new_widget(1)

    apply(harness, widget, { visual = { icon = "icon", size = 16, fill_icon = "fill" }, target = { kind = BOSS_KIND },
        icon_size = 24 })
    assert_equal(24, widget.style.fill_icon.size[1], "a fill without a base size is not the icon's size")
    assert_equal(100, widget.style.fill_icon.offset[1], "a fill without a base size is not on the icon")

    apply(harness, widget, { visual = { icon = "icon", size = 16 }, target = { kind = BOSS_KIND }, icon_size = 24 })
    assert_equal(1, #harness.draw(widget), "a reused widget kept the fill")

    -- The fill takes the share of its opacity the icon is drawn with, and is left out under an invisible icon.
    for _, case in ipairs({
        { label = "a see-through icon colour", color = { 200, 255, 64, 64 }, fill = "200,255,255,255" },
        { label = "a height fade", color = { 255, 255, 64, 64 }, target = { elevation_alpha = 0.99 },
            fill = "252,255,255,255" },
        { label = "a see-through fill under a height fade", color = { 255, 255, 64, 64 },
            fill_color = { 128, 255, 255, 255 }, target = { elevation_alpha = 0.5 }, fill = "64,255,255,255" },
        { label = "a mastiff pin", color = { 255, 255, 64, 64 }, target = { disabled_by_mastiff = true } },
    }) do
        local target = case.target or {}

        target.kind = BOSS_KIND
        apply(harness, widget, { visual = { icon = "icon", color = case.color, size = 16, fill_icon = "fill",
            fill_color = case.fill_color or { 255, 255, 255, 255 }, fill_base_size = 29 }, target = target,
            icon_size = 24 })

        local records = harness.draw(widget)

        assert_equal(case.fill, drawn_color(records, "fill"), case.label .. " fill colour")
        assert_equal(case.fill and 2 or 1, #records, case.label .. " bitmap count")
    end

    -- Under threat layers lowered by a boss's render layer the fill keeps the layer below its icon.
    local framed = harness.new_widget(1)

    apply(harness, framed, {
        visual = { icon = "icon", size = 16, fill_icon = "fill", fill_base_size = 29, icon_scale = 0.75,
            plate_icon = "plate", plate_base_size = 32, ring_icon = "ring", ring_base_size = 32,
            decoration_layer_drop = 5 },
        target = { kind = BOSS_KIND, render_layer = 5 },
        icon_size = 24,
        z = 15,
    })

    local framed_style = framed.style

    assert_equal(14, framed_style.fill_icon.offset[3], "the fill under threat layers left the layer below its icon")
    assert_equal(true, framed_style.fill_icon.offset[3] > framed_style.ring_icon.offset[3],
        "the fill is not above the threat frame")
    assert_equal(true, framed_style.fill_icon.offset[3] > framed_style.plate_icon.offset[3],
        "the fill is not above the threat backplate")
end)

--- The size of an overlay drawn by its ratio to the marker's base size, at least 4 pixels, moved to
-- the nearer size of the icon's parity unless it sits on the bottom right corner.
local function expected_overlay_size(icon_size, overlay_base_size, background_base_size, keeps_parity)
    local exact = icon_size * (overlay_base_size / background_base_size)
    local size = math.max(4, math.floor(exact + 0.5))

    if keeps_parity and (size - icon_size) % 2 ~= 0 then
        if exact > size or size <= 4 then
            size = size + 1
        else
            size = size - 1
        end
    end

    return size
end

--- The gap between an icon and an overlay beside it, a tenth of the icon, at least a pixel.
local function side_gap(icon_size)
    return math.max(1, math.floor(icon_size * 0.1 + 0.5))
end

--- The gap a visual's own `overlay_gap_ratio` keeps between an icon and an overlay beside it, that share
-- of the icon rounded to a whole pixel, without a minimum; below zero the overlay lies over the icon's box.
local function own_side_gap(icon_size, gap_ratio)
    return math.floor(icon_size * gap_ratio + 0.5)
end

--- A crate's visual with the upgrade icon beside it, at a gap ratio of its own when given one.
local function upgrade_visual(overlay_base_size, size, gap_ratio)
    return {
        icon = "icon",
        color = { 255, 61, 62, 63 },
        overlay_icon = "upgrade",
        overlay_anchor = "center_left",
        overlay_base_size = overlay_base_size,
        overlay_gap_ratio = gap_ratio,
        size = size,
    }
end

test("an overlay beside the icon sits a gap left of it, centred on its row, in the marker colour", function()
    local harness = new_harness()

    for _, base in ipairs({ { overlay = 10, background = 18 }, { overlay = 8, background = 14 } }) do
        for _, through_background in ipairs({ false, true }) do
            for icon_size = 1, 48 do
                local label = base.overlay .. " over " .. base.background .. (through_background and
                    " as background base size" or "") .. ", size " .. icon_size
                local widget = harness.new_widget(1)
                local visual = upgrade_visual(base.overlay, base.background)

                if through_background then
                    visual.background_base_size = base.background
                    visual.size = 30
                end

                local shared_visual = clone(visual)

                apply(harness, widget, { visual = visual, target = { kind = ITEM_KIND, elevation_alpha = 0.675 },
                    icon_size = icon_size })

                local icon_style = widget.style.icon
                local overlay_style = widget.style.overlay_icon
                local overlay_size = expected_overlay_size(icon_size, base.overlay, base.background, true)

                assert_equal(overlay_size, overlay_style.size[1], label .. " overlay width")
                assert_equal(overlay_size, overlay_style.size[2], label .. " overlay height")
                assert_equal(0, (icon_size - overlay_size) % 2, label .. " overlay parity")
                assert_equal(100 - side_gap(icon_size) - overlay_size, overlay_style.offset[1], label .. " left edge")
                assert_equal(200 + (icon_size - overlay_size) / 2, overlay_style.offset[2], label .. " top edge")
                assert_equal(icon_style.offset[3] + 1, overlay_style.offset[3], label .. " layer")
                assert_equal("172,61,62,63", color_text(overlay_style.color), label .. " colour")
                assert_equal("upgrade", widget.content.overlay_icon, label .. " overlay")
                assert_equal(true, same_values(shared_visual, visual), label .. " the visual was changed")

                local records = harness.draw(widget)

                assert_equal("172,61,62,63", drawn_color(records, "upgrade"), label .. " drawn colour")
                assert_equal("172,61,62,63", drawn_color(records, "icon"), label .. " icon colour")
            end
        end
    end

    -- An overlay colour of its own wins, a marker without a colour leaves it white, and a target at the
    -- player's height draws it at full opacity.
    local widget = harness.new_widget(1)
    local visual = upgrade_visual(10, 18)

    visual.overlay_color = { 200, 81, 82, 83 }
    apply(harness, widget, { visual = visual, target = { kind = ITEM_KIND, elevation_alpha = 0.675 },
        icon_size = 18 })
    assert_equal("135,81,82,83", drawn_color(harness.draw(widget), "upgrade"), "an overlay colour of its own")

    visual.overlay_color = nil
    visual.color = nil
    apply(harness, widget, { visual = visual, target = { kind = ITEM_KIND, elevation_alpha = 0.675 },
        icon_size = 18 })
    assert_equal("172,255,255,255", drawn_color(harness.draw(widget), "upgrade"), "a marker without a colour")

    apply(harness, widget, { visual = upgrade_visual(10, 18), target = { kind = ITEM_KIND }, icon_size = 18 })
    assert_equal("255,61,62,63", drawn_color(harness.draw(widget), "upgrade"), "a target at the player's height")
end)

test("an overlay's own gap ratio keeps that share of the icon from it, with no minimum, over the icon below zero",
    function()
        local harness = new_harness()
        local over_icon, touching = 0, 0

        for _, gap_ratio in ipairs({ 0, -0.05, -0.22 }) do
            for icon_size = 1, 48 do
                local label = "ratio " .. gap_ratio .. ", size " .. icon_size
                local widget = harness.new_widget(1)
                local plain = harness.new_widget(1)
                local visual = upgrade_visual(10, 18, gap_ratio)
                local shared_visual = clone(visual)

                apply(harness, widget, { visual = visual, target = { kind = ITEM_KIND, elevation_alpha = 0.675 },
                    icon_size = icon_size })
                apply(harness, plain, { visual = upgrade_visual(10, 18),
                    target = { kind = ITEM_KIND, elevation_alpha = 0.675 }, icon_size = icon_size })

                local icon_left = widget.style.icon.offset[1]
                local overlay_style = widget.style.overlay_icon
                local plain_style = plain.style.overlay_icon
                local overlay_size = expected_overlay_size(icon_size, 10, 18, true)
                local gap = own_side_gap(icon_size, gap_ratio)
                local right = overlay_style.offset[1] + overlay_style.size[1]

                assert_equal(overlay_size, overlay_style.size[1], label .. " overlay width")
                assert_equal(overlay_size, overlay_style.size[2], label .. " overlay height")
                assert_equal(100 - gap - overlay_size, overlay_style.offset[1], label .. " left edge")
                assert_equal(200 + (icon_size - overlay_size) / 2, overlay_style.offset[2], label .. " top edge")
                assert_equal(widget.style.icon.offset[3] + 1, overlay_style.offset[3], label .. " layer")
                assert_equal(true, same_values(shared_visual, visual), label .. " the visual was changed")
                assert_equal("172,61,62,63", drawn_color(harness.draw(widget), "upgrade"), label .. " drawn colour")

                -- Without a ratio of its own the same overlay keeps a tenth of the icon, at least a pixel; the
                -- ratio moves its left edge only.
                assert_equal(100 - side_gap(icon_size) - overlay_size, plain_style.offset[1],
                    label .. " left edge without a ratio of its own")
                assert_equal(overlay_style.offset[2], plain_style.offset[2], label .. " top edge without a ratio")
                assert_equal(overlay_style.offset[3], plain_style.offset[3], label .. " layer without a ratio")
                assert_equal(overlay_size, plain_style.size[1], label .. " overlay size without a ratio")

                if gap < 0 then
                    over_icon = over_icon + 1

                    assert_equal(true, right > icon_left, label .. " the overlay is not over the icon's box")
                elseif gap == 0 then
                    touching = touching + 1

                    assert_equal(icon_left, right, label .. " the overlay does not touch the icon's box")
                    assert_equal(true, plain_style.offset[1] + overlay_size < icon_left,
                        label .. " the overlay without a ratio touches the icon's box")
                end
            end
        end

        assert_equal(true, over_icon > 40, "too few overlays lay over the icon's box: " .. over_icon)
        assert_equal(true, touching > 48, "too few overlays touched the icon's box: " .. touching)

        -- Halves round up, so a 10 px icon at -0.05 touches its overlay and a 30 px one has it a pixel over its box.
        for _, pinned in ipairs({ { 10, -0.05, 0 }, { 30, -0.05, -1 }, { 31, -0.05, -2 }, { 2, -0.22, 0 },
            { 18, -0.22, -4 }, { 24, -0.22, -5 } }) do
            local label = "ratio " .. pinned[2] .. ", size " .. pinned[1]
            local widget = harness.new_widget(1)

            apply(harness, widget, { visual = upgrade_visual(10, 18, pinned[2]), target = { kind = ITEM_KIND },
                icon_size = pinned[1] })

            local overlay_style = widget.style.overlay_icon

            assert_equal(pinned[3], 100 - overlay_style.offset[1] - overlay_style.size[1], label .. " gap")
        end
    end)

test("a bottom right or centred overlay keeps its place and stays white without a colour of its own", function()
    local harness = new_harness()

    for _, icon_size in ipairs({ 6, 9, 13, 18, 24, 31, 48 }) do
        for _, anchor in ipairs({ "bottom_right", false }) do
            local label = (anchor or "centred") .. ", size " .. icon_size
            local widget = harness.new_widget(1)
            local visual = upgrade_visual(10, 18)

            visual.overlay_anchor = anchor or nil
            apply(harness, widget, { visual = visual, target = { kind = ITEM_KIND, elevation_alpha = 0.675 },
                icon_size = icon_size })

            local overlay_style = widget.style.overlay_icon
            local overlay_size = expected_overlay_size(icon_size, 10, 18, not anchor)
            local x, y, z

            if anchor then
                local overlap = math.floor(overlay_size * 0.5 + 1) + 2

                x, y, z = 100 + icon_size - overlap, 200 + icon_size - overlap, 13
            else
                local half = math.floor(icon_size * 0.5) - math.floor(overlay_size * 0.5)

                x, y, z = 100 + half, 200 + half, 11
            end

            assert_equal(overlay_size, overlay_style.size[1], label .. " overlay size")
            assert_equal(x, overlay_style.offset[1], label .. " left edge")
            assert_equal(y, overlay_style.offset[2], label .. " top edge")
            assert_equal(z, overlay_style.offset[3], label .. " layer")
            assert_equal("172,255,255,255", drawn_color(harness.draw(widget), "upgrade"), label .. " colour")
        end
    end
end)

test("a widget handed from target to target draws what a fresh widget draws", function()
    local harness = new_harness()
    local reused = harness.new_widget(1)
    local seed = 4242

    local function random()
        seed = (seed * 1103515245 + 12345) % 2147483648

        return seed / 2147483648
    end

    local function chance(probability)
        return random() < probability
    end

    local function random_int(low, high)
        return low + math.floor(random() * (high - low + 1))
    end

    local function random_color()
        return { random_int(0, 255), random_int(0, 255), random_int(0, 255), random_int(0, 255) }
    end

    local kinds = { ENEMY_KIND, BOSS_KIND, ITEM_KIND, false }
    local verticals = { "up", "down", false, false }
    local left_overlays, own_gaps = 0, 0

    for i = 1, 600 do
        local kind = kinds[random_int(1, #kinds)]
        local vertical = verticals[random_int(1, #verticals)]
        local visual = {
            icon = chance(0.9) and "icon" or nil,
            color = chance(0.9) and random_color() or nil,
            plate_icon = chance(0.4) and "plate" or (chance(0.2) and "" or nil),
            plate_color = chance(0.7) and random_color() or nil,
            plate_base_size = chance(0.2) and random_int(8, 40) or nil,
            ring_icon = chance(0.3) and "ring" or (chance(0.2) and "" or nil),
            ring_color = chance(0.7) and random_color() or nil,
            ring_base_size = chance(0.5) and random_int(8, 40) or nil,
            flash_icon = chance(0.3) and "flash" or (chance(0.2) and "" or nil),
            flash_color = chance(0.7) and random_color() or nil,
            flash_base_size = chance(0.5) and random_int(8, 48) or nil,
            fill_icon = chance(0.3) and "fill" or (chance(0.2) and "" or nil),
            fill_color = chance(0.7) and random_color() or nil,
            fill_base_size = chance(0.5) and random_int(8, 48) or nil,
            icon_scale = chance(0.2) and 0.75 or nil,
            decoration_layer_drop = chance(0.3) and random_int(0, 6) or nil,
            overlay_icon = chance(0.4) and "overlay" or (chance(0.2) and "" or nil),
            overlay_color = chance(0.7) and random_color() or nil,
            overlay_base_size = chance(0.4) and random_int(4, 30) or nil,
            background_base_size = chance(0.5) and random_int(10, 40) or nil,
            overlay_size = chance(0.2) and random_int(4, 30) or nil,
            overlay_anchor = chance(0.3) and "bottom_right" or (chance(0.3) and "center_left" or nil),
            overlay_gap_ratio = chance(0.4) and random_int(-30, 20) / 100 or nil,
            title_icon = chance(0.3) and "title" or nil,
            radius_icon = chance(0.3) and "radius" or nil,
            radius_color = chance(0.5) and random_color() or nil,
            glyph = chance(0.15) and "G" or nil,
            marked_player_slots_mask = chance(0.15) and random_int(1, 15) or nil,
            value_text = chance(0.3) and tostring(random_int(1, 99)) or nil,
            arrow_base_size = chance(0.2) and random_int(8, 30) or nil,
        }
        local case = {
            visual = visual,
            target = kind and {
                kind = kind,
                vertical_state = vertical or nil,
                disabled_by_mastiff = chance(0.2),
                elevation_alpha = chance(0.4) and (chance(0.1) and 0 or random()) or nil,
            } or nil,
            x = random() * 400,
            y = random() * 400,
            z = random_int(0, 20),
            icon_size = random_int(6, 48),
            bracket_x = chance(0.7) and random() * 400 or nil,
            bracket_y = random() * 400,
            bracket_size = chance(0.8) and random_int(8, 60) or nil,
            radius_icon_size = chance(0.8) and random() * 120 or nil,
        }
        local fresh = harness.new_widget(1)

        apply(harness, reused, case)
        apply(harness, fresh, case)

        local reused_records = harness.draw(reused)
        local fresh_records = harness.draw(fresh)

        assert_equal(#fresh_records, #reused_records, "case " .. i .. " draw count")

        for j = 1, #fresh_records do
            assert_equal(fresh_records[j], reused_records[j], "case " .. i .. " draw " .. j)
        end

        local colors = expected_colors(visual, case.target)

        -- An overlay beside the icon sits its gap left of the icon as placed, before an icon scale insets it,
        -- centred on its row.
        if visual.overlay_anchor == "center_left" and drawn_color(reused_records, "overlay") ~= nil then
            local overlay_style = reused.style.overlay_icon
            local overlay_size = overlay_style.size[1]
            local gap_ratio = visual.overlay_gap_ratio
            local gap = gap_ratio and own_side_gap(case.icon_size, gap_ratio) or side_gap(case.icon_size)

            left_overlays = left_overlays + 1
            own_gaps = own_gaps + (gap_ratio and 1 or 0)

            assert_equal(0, (case.icon_size - overlay_size) % 2, "case " .. i .. " overlay parity")
            assert_equal(math.floor(case.x + 0.5) - gap - overlay_size, overlay_style.offset[1],
                "case " .. i .. " overlay left edge")
            assert_equal(math.floor(case.y + 0.5) + (case.icon_size - overlay_size) / 2, overlay_style.offset[2],
                "case " .. i .. " overlay top edge")
        end

        local drawn_icon = drawn_color(reused_records, "icon")

        if drawn_icon ~= nil and tonumber(drawn_icon:match("^(%d+)")) == 0 then
            assert_equal(nil, drawn_color(reused_records, "fill"), "case " .. i .. " a fill under an invisible icon")
        end

        for material, color in pairs(colors) do
            local drawn = drawn_color(reused_records, material)

            if drawn ~= nil then
                assert_equal(color_text(color), drawn, "case " .. i .. " " .. material .. " colour")
            end
        end
    end

    assert_equal(true, own_gaps > 0, "no case drew an overlay beside the icon at a gap ratio of its own")
    assert_equal(true, left_overlays > own_gaps, "no case drew an overlay beside the icon at the default gap")
end)

--- A harness whose mod says per unit whether a crate is improved, gives every crate kind and both
-- improved colour kinds a marker colour of their own, and records which kinds the HUD asked about.
-- A unit's look is `icon` and `color` flags; a unit without one is not improved.
local function new_crate_harness()
    local harness = new_harness()
    local mod = harness.mod
    local marker_colors = {
        pocketable_ammo_crate = { 255, 101, 102, 103 },
        pocketable_medical_crate = { 255, 111, 112, 113 },
        pickup_ammo_cache_deployable = { 255, 121, 122, 123 },
        medical_crate_deployable = { 255, 131, 132, 133 },
        [STIMM_KIND] = { 255, 141, 142, 143 },
        improved_ammo_crate = { 255, 251, 241, 151 },
        improved_medical_crate = { 255, 161, 251, 141 },
    }
    local looks = {}
    local calls = { look = {}, look_unit = {}, color = {}, color_kind = {} }

    function mod:get_marker_color(kind, fallback)
        calls.color[#calls.color + 1] = kind

        return marker_colors[kind] or fallback
    end

    function mod:get_marker_color_kind(kind)
        calls.color_kind[#calls.color_kind + 1] = kind

        return kind
    end

    function mod:get_improved_deployable_look(kind, unit)
        local look = looks[unit]

        calls.look[#calls.look + 1] = kind
        calls.look_unit[#calls.look_unit + 1] = unit

        if look == nil then
            return false, nil
        end

        return look.icon == true, look.color and marker_colors[IMPROVED_COLOR_KIND_BY_KIND[kind]] or nil
    end

    harness.marker_colors = marker_colors
    harness.looks = looks
    harness.calls = calls
    harness.draw_cache = harness.build_draw_cache(1)

    return harness
end

local function crate_target(kind, unit, distance_sq_3d)
    return { kind = kind, unit = unit, meta = {}, distance_sq_3d = distance_sq_3d or 400 }
end

--- Draws a visual on a fresh widget as a crate at its height fade, and returns the records and the widget.
local function draw_crate(harness, visual, kind)
    local widget = harness.new_widget(1)

    apply(harness, widget, { visual = visual, target = { kind = kind, elevation_alpha = 0.675, vertical_state = "up" },
        icon_size = 24, radius_icon_size = visual.radius_icon and 90 or nil })

    return harness.draw(widget), widget
end

--- A colour with the height fade of `draw_crate` applied to its alpha.
local function faded_text(color)
    return table.concat({ math.floor(color[1] * 0.675 + 0.5), color[2], color[3], color[4] }, ",")
end

test("an improved crate takes the upgrade icon beside it, and its improved colour in the colour modes", function()
    local harness = new_crate_harness()
    local marker_colors = harness.marker_colors
    local shared_colors = clone(marker_colors)

    for _, kind in ipairs(IMPROVED_KINDS) do
        local improved_color = marker_colors[IMPROVED_COLOR_KIND_BY_KIND[kind]]
        local plain_color = marker_colors[kind]

        for _, look in ipairs({ { icon = true }, { icon = true, color = true }, { color = true }, false }) do
            local label = kind .. (look and ((look.icon and " icon" or "") .. (look.color and " colour" or ""))
                or " plain")
            local unit = {}

            harness.looks[unit] = look or nil

            local visual = harness.target_visual(crate_target(kind, unit), harness.draw_cache)
            local color = look and look.color and improved_color or plain_color

            assert_equal(look and look.icon and UPGRADE_ICON or nil, visual.overlay_icon, label .. " overlay")
            assert_equal("center_left", visual.overlay_anchor, label .. " overlay anchor")
            assert_equal(OVERLAY_GAP_RATIO_BY_KIND[kind], visual.overlay_gap_ratio, label .. " overlay gap ratio")
            assert_equal(nil, visual.overlay_color, label .. " overlay colour of its own")
            assert_equal(color_text(color), color_text(visual.color), label .. " marker colour")

            local records, widget = draw_crate(harness, visual, kind)
            local shows_icon = look and look.icon or false

            assert_equal(faded_text(color), drawn_color(records, visual.icon), label .. " icon colour")
            assert_equal(shows_icon and faded_text(color) or nil, drawn_color(records, UPGRADE_ICON),
                label .. " upgrade icon colour")

            -- Beside a 24 px icon the upgrade icon is 14 px, by its base size to the icon's (10 of 18 for a
            -- deployed crate, 8 of 14 for a collectible one), centred on its row. A collectible crate keeps a
            -- tenth of the icon from it; a deployed crate's own gap ratio lays it over its icon's wider
            -- transparent margin, the deployed Medical Crate's in its ring too.
            if shows_icon then
                local overlay_style = widget.style.overlay_icon
                local gap_ratio = OVERLAY_GAP_RATIO_BY_KIND[kind]
                local gap = gap_ratio and own_side_gap(24, gap_ratio) or side_gap(24)

                assert_equal((100 - gap - 14) .. ",205,11 size 14,14", table.concat(overlay_style.offset, ",") ..
                    " size " .. table.concat(overlay_style.size, ","), label .. " upgrade icon box")
                assert_equal(gap_ratio ~= nil, overlay_style.offset[1] + overlay_style.size[1]
                    > widget.style.icon.offset[1], label .. " upgrade icon over the icon's box")
            end
        end
    end

    -- A deployed Medical Crate keeps the upgrade icon beside its icon in a ring of any size, or without one,
    -- and draws nothing but its ring, its icon and the upgrade icon.
    local medical_unit = {}

    harness.looks[medical_unit] = { icon = true }

    local medical_visual = harness.target_visual(crate_target("medical_crate_deployable", medical_unit),
        harness.draw_cache)
    local medical_gap = own_side_gap(18, OVERLAY_GAP_RATIO_BY_KIND.medical_crate_deployable)

    for _, ring_size in ipairs({ false, 1, 8, 16, 24, 33.5, 48, 90, 160 }) do
        local label = "a deployed Medical Crate " ..
            (ring_size and "in a " .. ring_size .. " px ring" or "without a ring")
        local widget = harness.new_widget(1)

        apply(harness, widget, { visual = medical_visual, target = { kind = "medical_crate_deployable" },
            icon_size = 18, radius_icon_size = ring_size or nil })

        local overlay_style = widget.style.overlay_icon
        local records = harness.draw(widget)
        local drawn = {}

        for i = 1, #records do
            drawn[i] = records[i]:match("^%S+ (%S+)")
        end

        assert_equal((ring_size and medical_visual.radius_icon .. " " or "") .. medical_visual.icon .. " " ..
            UPGRADE_ICON, table.concat(drawn, " "), label .. " draws")
        assert_equal(color_text(harness.marker_colors.medical_crate_deployable),
            drawn_color(records, UPGRADE_ICON), label .. " upgrade icon colour")
        assert_equal((100 - medical_gap - 10) .. ",204,11 size 10,10", table.concat(overlay_style.offset, ",") ..
            " size " .. table.concat(overlay_style.size, ","), label .. " upgrade icon box")
    end

    assert_equal(true, same_values(shared_colors, marker_colors), "the shared marker colours were changed")

    for i = 1, #harness.calls.color_kind do
        assert_equal(nil, harness.calls.color_kind[i]:match("^improved_"), "a colour kind was looked up as improved")
    end

    for i = 1, #harness.calls.color do
        assert_equal(nil, harness.calls.color[i]:match("^improved_"), "the HUD looked up an improved colour")
    end
end)

test("after an improved crate a plain crate of its kind draws as it did before the improvement", function()
    local harness = new_crate_harness()

    for _, kind in ipairs(IMPROVED_KINDS) do
        local improved, plain = {}, {}

        harness.looks[improved] = { icon = true, color = true }
        harness.target_visual(crate_target(kind, improved), harness.draw_cache)

        local visual = harness.target_visual(crate_target(kind, plain), harness.draw_cache)
        local before = clone(visual)

        for i = 1, #IMPROVED_STATIC_FIELDS do
            before[IMPROVED_STATIC_FIELDS[i]] = nil
        end

        assert_equal(nil, visual.overlay_icon, kind .. " kept the upgrade icon")
        assert_equal(color_text(harness.marker_colors[kind]), color_text(visual.color),
            kind .. " kept the improved colour")

        local records = draw_crate(harness, visual, kind)
        local before_records = draw_crate(harness, before, kind)

        assert_equal(#before_records, #records, kind .. " draw count")

        for i = 1, #before_records do
            assert_equal(before_records[i], records[i], kind .. " draw " .. i)
        end
    end

    -- With the improvement off every crate draws so, and without the mod's look too.
    for _, without_look in ipairs({ false, true }) do
        local off = new_crate_harness()

        if without_look then
            off.mod.get_improved_deployable_look = nil
        end

        for _, kind in ipairs(IMPROVED_KINDS) do
            local label = kind .. (without_look and " without the mod's look" or " with the improvement off")
            local visual = off.target_visual(crate_target(kind, {}), off.draw_cache)
            local before = clone(visual)

            for i = 1, #IMPROVED_STATIC_FIELDS do
                before[IMPROVED_STATIC_FIELDS[i]] = nil
            end

            assert_equal(nil, visual.overlay_icon, label .. " has the upgrade icon")
            assert_equal(color_text(off.marker_colors[kind]), color_text(visual.color), label .. " marker colour")

            local records = draw_crate(off, visual, kind)
            local before_records = draw_crate(off, before, kind)

            assert_equal(#before_records, #records, label .. " draw count")

            for i = 1, #before_records do
                assert_equal(before_records[i], records[i], label .. " draw " .. i)
            end
        end
    end
end)

test("an improved crate's upgrade icon joins its charges and its distance text", function()
    -- A deployed Ammo Crate with charges left keeps them at its top right corner.
    local harness = new_crate_harness()
    local kind = "pickup_ammo_cache_deployable"
    local unit = {}
    local draw_cache = harness.draw_cache

    harness.env.ALIVE = { [unit] = true }
    harness.looks[unit] = { icon = true, color = true }
    draw_cache.game_session_fn = function()
        return "session"
    end
    draw_cache.game_object_id_fn = function(_, object_unit)
        return object_unit == unit and 7 or nil
    end
    draw_cache.game_object_field = function(session, id, field)
        return session == "session" and id == 7 and field == "charges" and 3 or nil
    end

    local visual = harness.target_visual(crate_target(kind, unit), draw_cache)

    assert_equal(true, visual ~= harness.presentations[kind], "charges were written into the shared presentation")
    assert_equal("3", visual.value_text, "charges")
    assert_equal("top_right", visual.value_text_anchor, "charges anchor")
    assert_equal(UPGRADE_ICON, visual.overlay_icon, "upgrade icon beside the charges")
    assert_equal("center_left", visual.overlay_anchor, "upgrade icon anchor beside the charges")
    assert_equal(color_text(harness.marker_colors.improved_ammo_crate), color_text(visual.color),
        "improved colour with charges")
    assert_equal(nil, harness.presentations[kind].value_text, "the shared presentation took the charges")

    local records = draw_crate(harness, visual, kind)

    assert_equal(faded_text(harness.marker_colors.improved_ammo_crate), drawn_color(records, UPGRADE_ICON),
        "upgrade icon drawn beside the charges")

    -- With its nearby distance text as well, the distance goes under it.
    local distance = new_crate_harness()

    function distance.mod:is_nearby_highlight_distance_text_enabled_for_kind()
        return true
    end

    distance.env.ALIVE = { [unit] = true }
    distance.looks[unit] = { icon = true }
    distance.draw_cache.game_session_fn = draw_cache.game_session_fn
    distance.draw_cache.game_object_id_fn = draw_cache.game_object_id_fn
    distance.draw_cache.game_object_field = draw_cache.game_object_field
    visual = distance.target_visual(crate_target(kind, unit, 25), distance.draw_cache)

    assert_equal("3", visual.value_text, "charges with a distance")
    assert_equal("top_right", visual.value_text_anchor, "charges anchor with a distance")
    assert_equal("5m", visual.secondary_value_text, "distance under the charges")
    assert_equal("bottom_center", visual.secondary_value_text_anchor, "distance anchor under the charges")
    assert_equal(UPGRADE_ICON, visual.overlay_icon, "upgrade icon beside charges and distance")

    -- A collectible crate's nearby distance text stays under it.
    local collectible = {}

    distance.looks[collectible] = { icon = true }
    visual = distance.target_visual(crate_target("pocketable_medical_crate", collectible, 25), distance.draw_cache)

    assert_equal("5m", visual.value_text, "distance under a collectible crate")
    assert_equal("bottom_center", visual.value_text_anchor, "distance anchor under a collectible crate")
    assert_equal(UPGRADE_ICON, visual.overlay_icon, "upgrade icon beside the distance")
    assert_equal("center_left", visual.overlay_anchor, "upgrade icon anchor beside the distance")
    assert_equal(nil, distance.presentations.pocketable_medical_crate.value_text,
        "the shared presentation took the distance")
end)

test("Stimm Supply is never asked about or marked as improved", function()
    local harness = new_crate_harness()
    local unit = {}

    harness.looks[unit] = { icon = true, color = true }

    local visual = harness.target_visual(crate_target(STIMM_KIND, unit), harness.draw_cache)

    assert_equal(0, #harness.calls.look, "Stimm Supply's look was asked for")
    assert_equal(nil, visual.overlay_icon, "Stimm Supply has an upgrade icon")
    assert_equal(color_text(harness.marker_colors[STIMM_KIND]), color_text(visual.color), "Stimm Supply's colour")

    for i = 1, #IMPROVED_STATIC_FIELDS do
        assert_equal(nil, harness.presentations[STIMM_KIND][IMPROVED_STATIC_FIELDS[i]],
            "Stimm Supply's presentation has " .. IMPROVED_STATIC_FIELDS[i])
    end

    local records = draw_crate(harness, visual, STIMM_KIND)

    assert_equal(nil, drawn_color(records, UPGRADE_ICON), "Stimm Supply drew an upgrade icon")

    -- The four crates are asked about with their own kind and unit, once each.
    for _, kind in ipairs(IMPROVED_KINDS) do
        local before = #harness.calls.look

        harness.target_visual(crate_target(kind, unit), harness.draw_cache)
        assert_equal(before + 1, #harness.calls.look, kind .. " was not asked about once")
        assert_equal(kind, harness.calls.look[before + 1], kind .. " was asked about as another kind")
        assert_equal(unit, harness.calls.look_unit[before + 1], kind .. " was asked about for another unit")
    end

    for i = 1, #harness.calls.color_kind do
        assert_equal(nil, harness.calls.color_kind[i]:match("^improved_"), "a colour kind was looked up as improved")
    end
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
