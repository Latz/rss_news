## NewsRiver (Linux) - the GTK 4 window around the shared application in ../common/src/app.nim.
## One GtkDrawingArea painted with Cairo/Pango (gfx.nim). Frames are driven by the widget's frame clock only while
## something animates or changed (0% CPU when idle); input controllers feed the app's mouse/key entry points.
import std/[os, strutils, math]
import gtk4, gtkextra
import uitypes, platform, gfx, app, sysdark

const
  KeyReturn = 0xff0d'u32
  KeyKpEnter = 0xff8d'u32
  KeyEscape = 0xff1b'u32
  KeyBackSpace = 0xff08'u32
  KeyHome = 0xff50'u32
  KeyLeft = 0xff51'u32
  KeyUp = 0xff52'u32
  KeyRight = 0xff53'u32
  KeyDown = 0xff54'u32
  KeyEnd = 0xff57'u32
  KeyF5 = 0xffc2'u32

var
  window, area: pointer
  tickId: cuint
  lastW, lastH: cint
  cursor = cuArrow
  quit = false
  themeDark = true

# ---- frame scheduling ---------------------------------------------------------------------------
proc tick(widget, frameClock, data: pointer): gboolean {.cdecl.} =
  if not (animating or needsRender):
    tickId = 0
    return FalseC
  appAnimate()
  gtk_widget_queue_draw(area)
  TrueC

proc pump() =
  ## Called after every event: make sure frames run while there is something to show.
  appEventDone()
  if (needsRender or animating) and tickId == 0:
    tickId = gtk_widget_add_tick_callback(area, cast[pointer](tick), nil, nil)

proc updateCursor() =
  let c = appCursor()
  if c != cursor:
    cursor = c
    gtk_widget_set_cursor_from_name(area, case c
      of cuHand: "pointer".cstring
      of cuResize: "ew-resize".cstring
      of cuArrow: "default".cstring)

proc drawCallback(widget, cr: pointer, width, height: cint, data: pointer) {.cdecl.} =
  if width != lastW or height != lastH:
    lastW = width
    lastH = height
    appResize(width.float32, height.float32)
  gfxSetContext(cr)
  appRender()
  updateCursor()

# ---- input --------------------------------------------------------------------------------------
proc isCtrl(controller: pointer): bool =
  (gtk_event_controller_get_current_event_state(controller) and GdkControlMask) != 0

proc pressed(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  if gtk_gesture_single_get_current_button(gesture) != 1: return
  if presses == 2: appDoubleClick(x.float32, y.float32)
  elif presses == 1: appMouseDown(x.float32, y.float32)
  pump()

proc released(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  if gtk_gesture_single_get_current_button(gesture) != 1: return
  appMouseUp(x.float32, y.float32, isCtrl(gesture))
  pump()

proc motion(controller: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  appMouseMove(x.float32, y.float32)
  pump()

proc leave(controller: pointer, data: pointer) {.cdecl.} =
  appMouseLeave()
  pump()

proc scrolled(controller: pointer, dx, dy: cdouble, data: pointer): gboolean {.cdecl.} =
  let shift = (gtk_event_controller_get_current_event_state(controller) and GdkShiftMask) != 0
  let v = int(round(-dy * 120))
  let h = int(round(-dx * 120))
  if v != 0: appWheel(v, shift)
  if h != 0: appWheel(h, true)
  pump()
  TrueC

proc clipboardRead(source, res, data: pointer) {.cdecl.} =
  let text = gdk_clipboard_read_text_finish(source, res, nil)
  if text != nil:
    appPaste($text)
    g_free(text)
    pump()

proc keyPressed(controller: pointer, keyval, keycode, state: cuint, data: pointer): gboolean {.cdecl.} =
  let ctrl = (state and GdkControlMask) != 0
  if appPromptOpen():
    case keyval
    of KeyReturn, KeyKpEnter: appChar(13)
    of KeyEscape: appChar(27)
    of KeyBackSpace: appChar(8)
    else:
      if ctrl and (keyval == 'v'.ord.cuint or keyval == 'V'.ord.cuint):
        gdk_clipboard_read_text_async(gtk_widget_get_clipboard(window), nil, cast[pointer](clipboardRead), nil)
      elif not ctrl:
        let cp = gdk_keyval_to_unicode(keyval)
        if cp > 0: appChar(int(cp))
        else: return FalseC
      else: return FalseC
    pump()
    return TrueC
  let k = case keyval
    of KeyF5: kF5
    of KeyUp: kUp
    of KeyDown: kDown
    of KeyLeft: kLeft
    of KeyRight: kRight
    of KeyHome: kHome
    of KeyEnd: kEnd
    of KeyReturn, KeyKpEnter: kEnter
    else: kNone
  if k == kNone: return FalseC
  appKey(k)
  pump()
  TrueC

proc closeRequested(win: pointer, data: pointer): gboolean {.cdecl.} =
  appShutdown()
  quit = true
  FalseC      # let GTK destroy the window

# ---- startup ------------------------------------------------------------------------------------
proc themeTimer(data: pointer): gboolean {.cdecl.} =
  ## Follows the desktop's light/dark choice (polled: the desktops announce it in different ways).
  let d = systemDark()
  if d != themeDark:
    themeDark = d
    appSetDark(d)
    pump()
  TrueC

proc startup(data: pointer): gboolean {.cdecl.} =
  appShown()        # fetch workers, timers and the deferred data load, after the first frame is up
  pump()
  FalseC

proc main() =
  g_set_prgname("de.latz.newsriver")
  g_set_application_name("NewsRiver")
  # The window content is drawn by the program itself (Cairo, no GL): the built-in Adwaita theme is enough (GTK 3
  # themes such as Greybird make GTK 4 print hundreds of CSS parser warnings) and the software renderer avoids the
  # EGL/DRI3 warnings. An explicit setting of the user wins.
  if getEnv("GTK_THEME").len == 0: putEnv("GTK_THEME", "Adwaita")
  if getEnv("GSK_RENDERER").len == 0: putEnv("GSK_RENDERER", "cairo")
  if getEnv("GDK_DISABLE").len == 0: putEnv("GDK_DISABLE", "gl")
  gtk_init()
  themeDark = systemDark()
  appSetDark(themeDark)
  appInit()
  gUiHandler = appUiMsg
  gTimerHandler = appTimer
  gAfterEvent = pump

  window = gtk_window_new()
  gtk_window_set_title(window, "NewsRiver")
  gtk_window_set_icon_name(window, "de.latz.newsriver")
  gtk_window_set_default_size(window, 1500, 900)
  area = gtk_drawing_area_new()
  gtk_widget_set_hexpand(area, TrueC)
  gtk_widget_set_vexpand(area, TrueC)
  gtk_widget_set_size_request(area, 640, 420)
  gtk_drawing_area_set_draw_func(area, cast[pointer](drawCallback), nil, nil)
  gtk_window_set_child(window, area)

  let keys = gtk_event_controller_key_new()
  connect(keys, "key-pressed", keyPressed)
  gtk_widget_add_controller(window, keys)
  let wheel = gtk_event_controller_scroll_new(GtkScrollBothAxes)
  connect(wheel, "scroll", scrolled)
  gtk_widget_add_controller(area, wheel)
  let mouse = gtk_event_controller_motion_new()
  connect(mouse, "motion", motion)
  connect(mouse, "leave", leave)
  gtk_widget_add_controller(area, mouse)
  let click = gtk_gesture_click_new()
  gtk_gesture_single_set_button(click, 0)
  connect(click, "pressed", pressed)
  connect(click, "released", released)
  gtk_widget_add_controller(area, click)
  connect(window, "close-request", closeRequested)

  gtk_window_present(window)
  discard g_timeout_add(30, startup, nil)
  discard g_timeout_add(2000, themeTimer, nil)
  while not quit:
    discard g_main_context_iteration(nil, TrueC)

main()
