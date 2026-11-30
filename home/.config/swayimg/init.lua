-- GoOSe / Ember — Swayimg 5.6.
-- Install as ~/.config/swayimg/init.lua. Only documented v5.6 Lua APIs.
-- Keep upstream bindings except the deliberate navigation/zoom overrides below.

local c = {
  background = 0xff0b0c0d,
  surface = 0xff121416,
  foreground = 0xffeeeae4,
  muted = 0xffa4a4a0,
  ember = 0xffd98b5f,
}

swayimg.overlay = false
swayimg.antialiasing = true
swayimg.exif_orientation = true
swayimg.imagelist.order = "numeric"
swayimg.imagelist.adjacent = true
swayimg.imagelist.recursive = false

-- Photo browsing should not decode video storyboards or font previews nearby.
swayimg.format_conf = {
  video = { enable = false },
  ttf = { enable = false },
}

swayimg.text.font = "Adwaita Mono"
swayimg.text.size = 14
swayimg.text.spacing = 4
swayimg.text.padding = 18
swayimg.text.color = c.foreground
swayimg.text.background = c.background
swayimg.text.shadow = 0x00000000
swayimg.text.timeout = 5
swayimg.text.status_timeout = 3

local photo_text = {
  topleft = { "{name}" },
  topright = { "{list.index} / {list.total}" },
  bottomleft = { "{frame.width} × {frame.height}   {scale}" },
  bottomright = { "GoOSe · Images    F1 Help" },
}
local gallery_text = {
  topleft = { "{name}" },
  topright = { "{list.index} / {list.total}" },
  bottomright = { "GoOSe · Gallery    F1 Help" },
}
local photo_help = {
  topleft = {
    "GoOSe · Images",
    "Left / Right\tPrevious / next image",
    "+ / − or wheel\tZoom (wheel follows pointer)",
    "Left mouse drag\tPan the image",
    "Backspace\tReset view",
    "1\tActual size (100%)",
    "g or Enter\tThumbnail gallery",
    "f\tFullscreen",
    "Space\tPause / resume animation",
    "[ / ]\tRotate view left / right",
    "t\tToggle image information",
    "s\tToggle slideshow",
    "F1 / ? / Escape\tClose this help",
    "q\tQuit viewer",
  },
}
local gallery_help = {
  topleft = {
    "GoOSe · Gallery",
    "Arrows / wheel\tSelect a thumbnail",
    "Click / Enter / g\tOpen selected image",
    "+ / −\tResize thumbnails",
    "Ctrl + wheel\tResize thumbnails",
    "Page Up / Down\tPrevious / next page",
    "Home / End\tFirst / last image",
    "f\tFullscreen",
    "t\tToggle image information",
    "F1 / ? / Escape\tClose this help",
    "q\tQuit viewer",
  },
}

local help_visible = false
local function show_help(show)
  help_visible = show
  swayimg.viewer.text = show and photo_help or photo_text
  swayimg.slideshow.text = show and photo_help or photo_text
  swayimg.gallery.text = show and gallery_help or gallery_text
  swayimg.text.timeout = show and 0 or 5
  swayimg.text.visible = true
end

-- One next image and one previous image keep browsing responsive with bounded
-- cache counts. Images are never recursively scanned and no daemon is added.
for _, mode in ipairs({ swayimg.viewer, swayimg.slideshow }) do
  mode.default_scale = "optimal" -- shrink large images; do not upscale small ones
  mode.default_position = "center"
  mode.drag_button = "MouseLeft"
  mode.preload = 1
  mode.history = 1
  mode.mark_color = c.ember
  mode.text = photo_text
  mode.set_window_background(c.background)
  mode.set_image_chessboard(12, c.background, c.surface)

  mode.on_key("Left", function() mode.open("prev") end)
  mode.on_key("Right", function() mode.open("next") end)
  mode.on_key("1", function() mode.set_fix_scale("real") end)
  mode.on_key("space", function()
    mode.animation = not mode.animation
    swayimg.text.status = mode.animation and "Animation playing" or "Animation paused"
  end)

  local function zoom(factor, at_pointer)
    local scale = math.max(0.01, math.min(100, mode.scale * factor))
    if at_pointer then
      local mouse = swayimg.get_mouse_pos()
      mode.set_abs_scale(scale, mouse.x, mouse.y)
    else
      mode.set_abs_scale(scale)
    end
  end
  mode.on_key({ "equal", "plus" }, function() zoom(1.1, false) end)
  mode.on_key("minus", function() zoom(1 / 1.1, false) end)
  mode.on_mouse("ScrollUp", function() zoom(1.1, true) end)
  mode.on_mouse("ScrollDown", function() zoom(1 / 1.1, true) end)
  mode.on_mouse("Ctrl+ScrollUp", function() zoom(1.1, true) end)
  mode.on_mouse("Ctrl+ScrollDown", function() zoom(1 / 1.1, true) end)
end
swayimg.slideshow.history = 0
swayimg.slideshow.timeout = 5

swayimg.gallery.window_color = c.background
swayimg.gallery.unselected_color = c.surface
swayimg.gallery.selected_color = c.surface
swayimg.gallery.border_color = c.ember
swayimg.gallery.mark_color = c.ember
swayimg.gallery.border_size = 2
swayimg.gallery.padding_size = 12
swayimg.gallery.thumb_size = 180
swayimg.gallery.aspect = "fit"
swayimg.gallery.selected_scale = 1.0
swayimg.gallery.cache = 64
swayimg.gallery.preload = false
swayimg.gallery.pstore = false
swayimg.gallery.embedded_thumb = true
swayimg.gallery.text = gallery_text

-- Avoid changing upstream gallery arrow, click, and wheel selection behavior.
swayimg.gallery.on_key({ "equal", "plus" }, function()
  swayimg.gallery.thumb_size = math.min(600, swayimg.gallery.thumb_size + 20)
end)
swayimg.gallery.on_key("minus", function()
  swayimg.gallery.thumb_size = math.max(60, swayimg.gallery.thumb_size - 20)
end)

for _, mode in ipairs({ swayimg.viewer, swayimg.slideshow, swayimg.gallery }) do
  mode.on_key({ "F1", "question" }, function() show_help(not help_visible) end)
  mode.on_key("Escape", function()
    if help_visible then show_help(false) else swayimg.exit() end
  end)
  mode.on_key("q", function() swayimg.exit() end)
  mode.on_key("f", function() swayimg.fullscreen = not swayimg.fullscreen end)
  mode.on_key("g", function()
    swayimg.mode = swayimg.mode == "gallery" and "viewer" or "gallery"
  end)
  mode.on_key("t", function()
    if help_visible then
      show_help(false)
      swayimg.text.visible = false
    else
      swayimg.text.visible = not swayimg.text.visible
    end
  end)
end
