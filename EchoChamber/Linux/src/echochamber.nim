## EchoChamber (Linux) - the GTK 4 window around the shared application in ../common/src/app.nim.
## One GtkDrawingArea painted with Cairo/Pango (gfx.nim). A frame is drawn only when something changed
## (`platform.requestRedraw`), so an idle window costs no CPU; input controllers feed the app's entry points.
import std/os
import gtk4, gtkextra
import uitypes, platform, gfx, app, sysdark, settingsdlg

const
  KeyReturn = 0xff0d'u32
  KeyKpEnter = 0xff8d'u32
  KeyEscape = 0xff1b'u32
  KeyHome = 0xff50'u32
  KeyUp = 0xff52'u32
  KeyDown = 0xff54'u32
  KeyPageUp = 0xff55'u32
  KeyPageDown = 0xff56'u32
  KeyEnd = 0xff57'u32
  KeyF5 = 0xffc2'u32

var
  window, area: pointer
  lastW, lastH: cint
  cursor = cuArrow
  quit = false
  themeDark = true

proc drawCallback(widget, cairoContext: pointer, width, height: cint, data: pointer) {.cdecl.} =
  discard data
  if width != lastW or height != lastH:
    lastW = width
    lastH = height
    appResize(width.float32, height.float32)
  gfxSetContext(cairoContext)
  appRender()
  let mouseCursor = appCursor()
  if mouseCursor != cursor:
    cursor = mouseCursor
    gtk_widget_set_cursor_from_name(area, if mouseCursor == cuHand: "pointer".cstring else: "default".cstring)

# ---- input --------------------------------------------------------------------------------------
proc ctrlHeld(controller: pointer): bool =
  (gtk_event_controller_get_current_event_state(controller) and GdkControlMask) != 0

proc pressed(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard presses; discard data
  if gtk_gesture_single_get_current_button(gesture) == 1:
    appMouseDown(x.float32, y.float32)

proc released(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard presses; discard data
  if gtk_gesture_single_get_current_button(gesture) == 3:
    appMouseMove(x.float32, y.float32)
    appRightUp()

proc motion(controller: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  discard controller; discard data
  appMouseMove(x.float32, y.float32)

proc leave(controller: pointer, data: pointer) {.cdecl.} =
  discard controller; discard data
  appMouseLeave()

proc scrolled(controller: pointer, dx, dy: cdouble, data: pointer): gboolean {.cdecl.} =
  discard dx; discard data
  if dy != 0: appWheel(-dy.float32, ctrlHeld(controller))
  TrueC

proc keyPressed(controller: pointer, keyval, keycode, state: cuint, data: pointer): gboolean {.cdecl.} =
  discard controller; discard keycode; discard data
  if (state and (GdkControlMask or GdkAltMask)) != 0: return FalseC     # leave shortcuts to the desktop
  let k = case keyval
    of KeyEscape: kEscape
    of KeyUp: kUp
    of KeyDown: kDown
    of KeyPageUp: kPageUp
    of KeyPageDown: kPageDown
    of KeyHome: kHome
    of KeyEnd: kEnd
    of KeyReturn, KeyKpEnter: kEnter
    of KeyF5: kF5
    of 's'.ord.cuint, 'S'.ord.cuint: kS
    of 'g'.ord.cuint, 'G'.ord.cuint: kG
    of 'h'.ord.cuint, 'H'.ord.cuint: kH
    else: kNone
  if k == kNone: return FalseC
  appKey(k)
  TrueC

proc closeRequested(win: pointer, data: pointer): gboolean {.cdecl.} =
  discard win; discard data
  appShutdown()
  quit = true
  FalseC      # let GTK destroy the window

# ---- startup ------------------------------------------------------------------------------------
proc themeTimer(data: pointer): gboolean {.cdecl.} =
  ## Follows the desktop's light/dark choice (polled: the desktops announce it in different ways).
  discard data
  let dark = systemDark()
  if dark != themeDark:
    themeDark = dark
    appSetDark(dark)
  TrueC

proc main() =
  g_set_prgname("de.latz.echochamber")
  g_set_application_name("EchoChamber")
  # The window content is drawn by the program itself (Cairo, no GL): the built-in Adwaita theme is enough (GTK 3
  # themes such as Greybird make GTK 4 print hundreds of CSS parser warnings) and the software renderer avoids the
  # EGL/DRI3 warnings. An explicit setting of the user wins.
  if getEnv("GTK_THEME").len == 0: putEnv("GTK_THEME", "Adwaita")
  if getEnv("GSK_RENDERER").len == 0: putEnv("GSK_RENDERER", "cairo")
  if getEnv("GDK_DISABLE").len == 0: putEnv("GDK_DISABLE", "gl")
  gtk_init()
  themeDark = systemDark()
  appSetDark(themeDark)
  window = gtk_window_new()
  gTimerHandler = appTimer
  gUiHandler = appUiMsg
  gQuit = proc () = gtk_window_close(window)
  gOpenSettings = proc () = openSettingsDialog(window)
  area = gtk_drawing_area_new()
  gRedraw = proc () = gtk_widget_queue_draw(area)
  appInit()

  gtk_window_set_title(window, "EchoChamber")
  gtk_window_set_icon_name(window, "de.latz.echochamber")
  gtk_window_set_default_size(window, 1280, 820)
  gtk_widget_set_hexpand(area, TrueC)
  gtk_widget_set_vexpand(area, TrueC)
  gtk_widget_set_size_request(area, 900, 520)
  gtk_drawing_area_set_draw_func(area, cast[pointer](drawCallback), nil, nil)
  gtk_window_set_child(window, area)

  let keys = gtk_event_controller_key_new()
  connect(keys, "key-pressed", keyPressed)
  gtk_widget_add_controller(window, keys)
  let wheel = gtk_event_controller_scroll_new(GtkScrollVertical)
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
  discard g_timeout_add(2000, themeTimer, nil)
  while not quit:
    discard g_main_context_iteration(nil, TrueC)

main()
