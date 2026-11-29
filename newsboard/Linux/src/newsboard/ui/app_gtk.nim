## The Newsboard window on Linux: a frameless GTK 4 window with one drawing area. What the window shows and how it
## reacts is the shared board view (common/ui/boardview.nim) drawn on a Cairo canvas; this file is the window, its
## timers, the pointer plumbing (hover, click, long-press and edge dragging through the compositor) and the
## context menu. Works on Wayland and X11 alike: moving and resizing are requested from the compositor.

import std/strutils
import gtk4
import ./canvas_cairo
import config, model, i18n, platform
import ui/boardview
export boardview

const
  HoldMs = 500      # a press held this long (without moving) turns into a window drag
  HoldSlop = 4.0    # pixels the pointer may wander during that time
  WindowCss = """
window.newsboard, window.newsboard.csd, window.newsboard > *, window.newsboard drawingarea {
  background: transparent; box-shadow: none; border: none; outline: none; border-radius: 0; }
popover.newsboard-menu > contents { padding: 4px; }
popover.newsboard-menu button { padding: 4px 10px; min-height: 0; }
"""

type
  GtkWin = object
    window, area, menu: pointer
    canvas: CairoCanvas
    themeGen: int
    pressing: bool
    pressX, pressY: float
    pressDevice: pointer
    pressTime: uint32
    tickTimer, skeletonTimer, tipTimer, holdTimer, fadeTimer, rowAnimTimer: cuint
    quit: bool
    menuTarget: int

var gWin: GtkWin

template gApp*: untyped = gBoard   ## the board state the controller talks to

proc windowWidget*(): pointer = gWin.window

proc requestDraw() =
  if gWin.area != nil: gtk_widget_queue_draw(gWin.area)

proc pumpFrame*() =
  ## Draws one frame right now. The start-up code calls it between its blocking load steps so the
  ## placeholder animation keeps moving although the main loop is not running yet.
  requestDraw()
  var guard = 0
  while g_main_context_pending(nil) != 0 and guard < 200:
    discard g_main_context_iteration(nil, FalseC)
    inc guard

proc windowRect*(): tuple[x, y, w, h: int] =
  ## Only the size is known: a Wayland client cannot read its own position.
  if gWin.window == nil: return (0, 0, 0, 0)
  (0, 0, gtk_widget_get_width(gWin.area).int, gtk_widget_get_height(gWin.area).int)

proc setAlwaysOnTop*(enabled: bool) =
  ## A Wayland client cannot raise itself above other windows, and X11 needs the window manager's cooperation:
  ## the choice is stored, the stacking stays with the desktop (use the window menu of the desktop instead).
  gBoard.alwaysOnTop = enabled

proc openUri(uri: string) =
  gtk_show_uri(gWin.window, uri.cstring, 0)

proc openUrl*(url: string) =
  if url.len > 0: openUri(url)

proc openPath*(path: string) =
  openUri("file://" & path)

proc quitLoop*() =
  gWin.quit = true
  if gWin.window != nil: gtk_window_destroy(gWin.window)
  gWin.window = nil

proc runLoop*() =
  while not gWin.quit:
    discard g_main_context_iteration(nil, TrueC)

# ---------------------------------------------------------------- drawing

proc drawCallback(area: pointer, cairoContext: pointer, width, height: cint, data: pointer) {.cdecl.} =
  discard area; discard data
  gWin.canvas.cr = cairoContext
  if gWin.themeGen != gBoard.themeGen:
    gWin.canvas.colors = brushSpecs(gBoard.palette)
    gWin.themeGen = gBoard.themeGen
  cairo_save(cairoContext)
  gWin.canvas.clipWindow(width.float32, height.float32, WindowRadius)
  drawFrame(gWin.canvas, gBoard)
  cairo_restore(cairoContext)

proc resizeCallback(area: pointer, width, height: cint, data: pointer) {.cdecl.} =
  discard area; discard data
  onSize(gBoard, width, height)

# ---------------------------------------------------------------- pointer

proc edgeAt(x, y: float): cint =
  ## The window edge or corner under the point (resize border), -1 = none.
  let w = gBoard.width.float; let h = gBoard.height.float
  let border = ResizeBorder.float
  let left = x < border; let right = x >= w - border
  let top = y < border; let bottom = y >= h - border
  if top and left: GdkSurfaceEdgeNorthWest
  elif top and right: GdkSurfaceEdgeNorthEast
  elif bottom and left: GdkSurfaceEdgeSouthWest
  elif bottom and right: GdkSurfaceEdgeSouthEast
  elif left: GdkSurfaceEdgeWest
  elif right: GdkSurfaceEdgeEast
  elif top: GdkSurfaceEdgeNorth
  elif bottom: GdkSurfaceEdgeSouth
  else: -1

proc cursorName(edge: cint): cstring =
  case edge
  of GdkSurfaceEdgeNorthWest: "nw-resize"
  of GdkSurfaceEdgeNorth: "n-resize"
  of GdkSurfaceEdgeNorthEast: "ne-resize"
  of GdkSurfaceEdgeWest: "w-resize"
  of GdkSurfaceEdgeEast: "e-resize"
  of GdkSurfaceEdgeSouthWest: "sw-resize"
  of GdkSurfaceEdgeSouth: "s-resize"
  of GdkSurfaceEdgeSouthEast: "se-resize"
  else: "default"

proc toplevel(): pointer =
  gtk_native_get_surface(gtk_widget_get_native(gWin.area))

proc beginMove() =
  gWin.pressing = false
  gBoard.tipVisible = false
  gdk_toplevel_begin_move(toplevel(), gWin.pressDevice, 1, gWin.pressX, gWin.pressY, gWin.pressTime)

proc cancelHold() =
  if gWin.holdTimer != 0:
    discard g_source_remove(gWin.holdTimer)
    gWin.holdTimer = 0

proc holdFired(data: pointer): gboolean {.cdecl.} =
  discard data
  gWin.holdTimer = 0
  if gWin.pressing:   # the button stayed down: switch to moving the window
    beginMove()
    requestRender()
  FalseC

proc hideMenu() =
  if gWin.menu != nil:
    gtk_popover_popdown(gWin.menu)

proc showMenu(x, y: float, target: int) =
  ## The context menu: a popover with one flat button per entry.
  hideMenu()
  if gWin.menu != nil:
    gtk_widget_unparent(gWin.menu)
    gWin.menu = nil
  gWin.menuTarget = target
  let popover = gtk_popover_new()
  gtk_widget_add_css_class(popover, "newsboard-menu")
  gtk_popover_set_has_arrow(popover, FalseC)
  let box = gtk_box_new(GtkOrientationVertical, 0)
  for entry in gBoard.menuEntries(target):
    if entry.separator:
      gtk_box_append(box, gtk_separator_new(GtkOrientationHorizontal))
    else:
      let button = gtk_button_new_with_label(((if entry.checked: "✓ " else: "") & entry.label).cstring)
      gtk_widget_add_css_class(button, "flat")
      gtk_widget_set_halign(button, GtkAlignFill)
      # the command travels in the callback's data pointer (offset by one so that 0 stays unused)
      connect(button, "clicked", proc (button: pointer, data: pointer) {.cdecl.} =
        hideMenu()
        runMenuCommand(gBoard, MenuCommand(cast[int](data) - 1), gWin.menuTarget), cast[pointer](ord(entry.command) + 1))
      gtk_box_append(box, button)
  gtk_popover_set_child(popover, box)
  gtk_widget_set_parent(popover, gWin.area)
  var rect = GdkRectangle(x: x.cint, y: y.cint, width: 1, height: 1)
  gtk_popover_set_pointing_to(popover, addr rect)
  gtk_popover_popup(popover)
  gWin.menu = popover

proc pressedCallback(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard presses; discard data
  let button = gtk_gesture_single_get_current_button(gesture)
  hideMenu()
  if button != 1: return
  gWin.pressX = x; gWin.pressY = y
  gWin.pressDevice = gtk_event_controller_get_current_event_device(gesture)
  gWin.pressTime = gtk_event_controller_get_current_event_time(gesture)
  let edge = edgeAt(x, y)
  if edge >= 0:
    gdk_toplevel_begin_resize(toplevel(), edge, gWin.pressDevice, 1, x, y, gWin.pressTime)
    return
  if gBoard.isDragZone(x.float32, y.float32):   # empty tab-bar space and the status bar drag the window
    beginMove()
    return
  gWin.pressing = true
  cancelHold()
  gWin.holdTimer = g_timeout_add(HoldMs, holdFired, nil)

proc releasedCallback(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard presses; discard data
  let button = gtk_gesture_single_get_current_button(gesture)
  gBoard.tipVisible = false
  cancelHold()
  if button == 3:
    showMenu(x, y, gBoard.articleAt(x.float32, y.float32))
    requestRender()
    return
  if button != 1: return
  if gWin.pressing:
    gWin.pressing = false
    clickAt(gBoard, x.float32, y.float32)

proc motionCallback(controller: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  discard controller; discard data
  if gWin.pressing and (abs(x - gWin.pressX) > HoldSlop or abs(y - gWin.pressY) > HoldSlop):
    cancelHold()   # moved too soon: an ordinary click or a scroll gesture, not a long press
  updateHover(gBoard, x.float32, y.float32)
  let edge = edgeAt(x, y)
  gtk_widget_set_cursor_from_name(gWin.area, if edge >= 0: cursorName(edge) elif gBoard.isHot(): "pointer" else: "default")

proc leaveCallback(controller: pointer, data: pointer) {.cdecl.} =
  discard controller; discard data
  updateHover(gBoard, -1, -1)

# ---------------------------------------------------------------- timers, events from workers

proc tickCallback(data: pointer): gboolean {.cdecl.} =
  discard data
  if not gBoard.onTick.isNil: gBoard.onTick()
  requestRender()   # relative timestamps age
  TrueC

proc skeletonCallback(data: pointer): gboolean {.cdecl.} =
  discard data
  if gBoard.loaded:
    gWin.skeletonTimer = 0
    return FalseC
  requestRender()
  TrueC

proc rowAnimCallback(data: pointer): gboolean {.cdecl.} =
  discard data
  requestRender()
  if gBoard.rowAnimProgress() >= 1:
    gWin.rowAnimTimer = 0
    return FalseC
  TrueC

proc fadeCallback(data: pointer): gboolean {.cdecl.} =
  discard data
  requestRender()
  if gBoard.fadeAlpha() >= 1:
    gWin.fadeTimer = 0
    return FalseC
  TrueC

proc tipCallback(data: pointer): gboolean {.cdecl.} =
  discard data
  gWin.tipTimer = 0
  showTip(gBoard)
  FalseC

proc uiEventCallback(data: pointer): gboolean {.cdecl.} =
  ## Runs on the UI thread: a worker (fetch, AI, picture, ...) has a result.
  let event = cast[int](data)
  if event in 1 .. ord(high(UiEvent)):
    discard handleUiEvent(gBoard, UiEvent(event))
  FalseC

proc postToLoop(target: int, msg: uint32) {.nimcall, gcsafe.} =
  ## Any thread: queue the event for the UI thread's main loop.
  discard target
  discard g_idle_add(uiEventCallback, cast[pointer](int(msg)))

var gDesktopSettings: pointer   ## GSettings of org.gnome.desktop.interface, nil when the schema is not installed

proc desktopSettings(): pointer =
  if gDesktopSettings == nil:
    let source = g_settings_schema_source_get_default()
    if source != nil:
      let schema = g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", TrueC)
      if schema != nil:
        g_settings_schema_unref(schema)
        gDesktopSettings = g_settings_new("org.gnome.desktop.interface")
  gDesktopSettings

proc systemDark(): bool {.nimcall, gcsafe.} =
  ## 1. the desktop's colour-scheme choice (GSettings: prefer-dark / prefer-light / default), 2. GTK's own scheme,
  ## 3. the theme name ("...-dark"). The first one that has an opinion wins.
  {.cast(gcsafe).}:
    let desktop = desktopSettings()
    if desktop != nil:
      let value = g_settings_get_string(desktop, "color-scheme")
      if value != nil:
        let scheme = $value
        g_free(value)
        if scheme == "prefer-dark": return true
        if scheme == "prefer-light": return false
    let settings = gtk_settings_get_default()
    if settings == nil: return false
    var scheme: cint
    g_object_get(settings, "gtk-interface-color-scheme", addr scheme, nil)
    if scheme == GtkInterfaceColorSchemeDark: return true
    if scheme == 3: return false           # explicitly light
    var preferDark: gboolean
    g_object_get(settings, "gtk-application-prefer-dark-theme", addr preferDark, nil)
    if preferDark != 0: return true
    var themeName: cstring
    g_object_get(settings, "gtk-theme-name", addr themeName, nil)
    if themeName != nil:
      result = "dark" in ($themeName).toLowerAscii()
      g_free(themeName)

proc installLoopHooks*() =
  ## Before anything else runs: GTK, the hooks of the shared code, and the application identity.
  g_set_prgname("de.latz.newsboard")
  g_set_application_name("Newsboard")
  gtk_init()
  wakeHook = postToLoop
  darkHook = systemDark

proc closeRequested(window: pointer, data: pointer): gboolean {.cdecl.} =
  discard window; discard data
  if not gBoard.onQuit.isNil: gBoard.onQuit() else: quitLoop()
  TrueC   # the destroy happens in quitLoop

proc themeChanged(settings: pointer, pspec: pointer, data: pointer) {.cdecl.} =
  discard settings; discard pspec; discard data
  refreshPalette(gBoard)

proc createMainWindow*(x, y, width, height: int, onTop: bool, opacityPct: int) =
  initBoard(gBoard, width.int32, height.int32, onTop, opacityPct)
  gBoard.noAlwaysOnTop = true   # not available to a GTK 4 client on Wayland; the desktop's window menu does it
  gBoard.wakeTarget = 1
  gBoard.imageMsg = uint32(ord(ueImageDone))
  gBoard.invalidate = requestDraw
  gBoard.setTipTimer = proc (start: bool) =
    if gWin.tipTimer != 0:
      discard g_source_remove(gWin.tipTimer)
      gWin.tipTimer = 0
    if start: gWin.tipTimer = g_timeout_add(TipDelayMs, tipCallback, nil)
  gBoard.stopSkeleton = proc () =
    if gWin.skeletonTimer != 0:
      discard g_source_remove(gWin.skeletonTimer)
      gWin.skeletonTimer = 0
  gBoard.startFade = proc () =
    if gWin.fadeTimer == 0: gWin.fadeTimer = g_timeout_add(TabFadeFrameMs, fadeCallback, nil)
  gBoard.startRowAnim = proc () =
    if gWin.rowAnimTimer == 0: gWin.rowAnimTimer = g_timeout_add(TabFadeFrameMs, rowAnimCallback, nil)
  gBoard.openUrl = openUrl
  gBoard.decodeImage = decodeImageFile

  let css = gtk_css_provider_new()
  gtk_css_provider_load_from_string(css, WindowCss)
  gtk_style_context_add_provider_for_display(gdk_display_get_default(), css, GtkStyleProviderPriorityApplication)

  gWin.themeGen = -1   # the canvas colours are filled on the first frame
  gWin.canvas.opaque = gdk_display_is_composited(gdk_display_get_default()) == 0
  gWin.window = gtk_window_new()
  gtk_window_set_title(gWin.window, "Newsboard")
  gtk_window_set_icon_name(gWin.window, "application-rss+xml")
  gtk_window_set_decorated(gWin.window, FalseC)
  gtk_window_set_default_size(gWin.window, width.cint, height.cint)
  gtk_widget_add_css_class(gWin.window, "newsboard")
  gWin.area = gtk_drawing_area_new()
  gtk_widget_set_size_request(gWin.area, MinWindowWidth, MinWindowHeight)
  gtk_drawing_area_set_draw_func(gWin.area, cast[pointer](drawCallback), nil, nil)
  connect(gWin.area, "resize", resizeCallback)
  let click = gtk_gesture_click_new()
  gtk_gesture_single_set_button(click, 0)
  connect(click, "pressed", pressedCallback)
  connect(click, "released", releasedCallback)
  gtk_widget_add_controller(gWin.area, click)
  let motion = gtk_event_controller_motion_new()
  connect(motion, "motion", motionCallback)
  connect(motion, "leave", leaveCallback)
  gtk_widget_add_controller(gWin.area, motion)
  gtk_window_set_child(gWin.window, gWin.area)
  connect(gWin.window, "close-request", closeRequested)
  let settings = gtk_settings_get_default()
  connect(settings, "notify::gtk-interface-color-scheme", themeChanged)
  connect(settings, "notify::gtk-theme-name", themeChanged)
  let desktop = desktopSettings()
  if desktop != nil: connect(desktop, "changed::color-scheme", themeChanged)
  gBoard.ready = true
  gWin.tickTimer = g_timeout_add(TickMs, tickCallback, nil)
  gWin.skeletonTimer = g_timeout_add(SkeletonMs, skeletonCallback, nil)
  gtk_window_present(gWin.window)
