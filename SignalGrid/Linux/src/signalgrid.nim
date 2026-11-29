## SignalGrid - keyboard-first, ultra-dense RSS/Atom terminal. Linux shell: GTK 4 window with one drawing area,
## drawn with Cairo/Pango (gfx.nim). The application itself is common/src/app.nim.
import std/[strutils, os]
import gtk4, gtkextra, gfx, uitypes, platform, app

const
  KeyUp = 0xff52'u32
  KeyDown = 0xff54'u32
  KeyLeft = 0xff51'u32
  KeyRight = 0xff53'u32
  KeyPageUp = 0xff55'u32
  KeyPageDown = 0xff56'u32
  KeyHome = 0xff50'u32
  KeyEnd = 0xff57'u32
  KeyReturn = 0xff0d'u32
  KeyKpEnter = 0xff8d'u32
  KeyEscape = 0xff1b'u32
  KeyTab = 0xff09'u32
  KeyIsoLeftTab = 0xfe20'u32
  KeyF1 = 0xffbe'u32
  KeySpace = 0x20'u32
  KeyBackSpace = 0xff08'u32

var
  quit = false
  lastX, lastY = 0.0

proc keyOf(keyval: uint32): Key =
  case keyval
  of KeyDown: kDown
  of KeyUp: kUp
  of KeyPageDown: kPageDown
  of KeyPageUp: kPageUp
  of KeyHome: kHome
  of KeyEnd: kEnd
  of KeyReturn, KeyKpEnter: kEnter
  of KeyEscape: kEsc
  of KeyTab, KeyIsoLeftTab: kTab
  of KeyF1: kF1
  of KeyLeft: kLeft
  of KeyRight: kRight
  of KeySpace: kSpace
  else: kNone

proc drawCallback(area: pointer, cairoContext: pointer, width, height: cint, data: pointer) {.cdecl.} =
  discard area; discard width; discard height; discard data
  gfxSetContext(cairoContext)
  appRender()
  gfxSetContext(nil)

proc keyPressed(controller: pointer, keyval, keycode, state: cuint, data: pointer): gboolean {.cdecl.} =
  discard controller; discard keycode; discard data
  gMods = state
  var key = keyOf(keyval)
  var letter = '\0'
  let ctrl = ctrlDown()
  if key == kNone and ctrl and keyval < 0x7f:
    let character = chr(keyval.int)
    if character in {'a' .. 'z', 'A' .. 'Z'}:
      key = kLetter
      letter = character.toUpperAscii
  if appKey(key, letter): return TrueC     # also with kNone: closes the help screen
  var ch = 0
  case keyval
  of KeyEscape: ch = 27
  of KeyReturn, KeyKpEnter: ch = 13
  of KeyBackSpace: ch = 8
  else:
    if not ctrl and (state and GdkAltMask) == 0: ch = int(gdk_keyval_to_unicode(keyval))
  if ch > 0:
    appChar(ch)
    return TrueC
  FalseC

proc keyReleased(controller: pointer, keyval, keycode, state: cuint, data: pointer) {.cdecl.} =
  discard controller; discard keyval; discard keycode; discard data
  gMods = state

proc scrolled(controller: pointer, dx, dy: cdouble, data: pointer): gboolean {.cdecl.} =
  discard dx; discard data
  gMods = gtk_event_controller_get_current_event_state(controller)
  if dy != 0:
    let notches = if dy < 0: 1 else: -1       # GTK: negative = up
    appWheel(notches * max(1, int(abs(dy))), ctrlDown(), float32(lastX))
  TrueC

proc motion(controller: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  discard controller; discard data
  lastX = x
  lastY = y
  appMouseMove(float32(x), float32(y))

proc leave(controller: pointer, data: pointer) {.cdecl.} =
  discard controller; discard data
  appMouseLeave()

proc pressed(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard data
  if gtk_gesture_single_get_current_button(gesture) != 1: return
  appClick(float32(x), float32(y), presses >= 2)

proc closeRequested(window: pointer, data: pointer): gboolean {.cdecl.} =
  discard window; discard data
  appShutdown()
  quit = true
  FalseC      # let GTK destroy the window

proc windowStyle() =
  ## Dark title bar.
  let settings = gtk_settings_get_default()
  if settings != nil:
    g_object_set(settings, "gtk-application-prefer-dark-theme", 1.cint, nil)

proc main() =
  mark("main")
  g_set_prgname("de.latz.signalgrid")
  g_set_application_name("SignalGrid")
  # The window content is drawn by the program itself (Cairo, no GL): the built-in Adwaita theme is enough
  # (GTK 3 themes such as Greybird make GTK 4 print hundreds of CSS parser warnings) and GL is not needed
  # (avoids the EGL/DRI3 warnings). An explicit setting of the user wins.
  if getEnv("GTK_THEME").len == 0: putEnv("GTK_THEME", "Adwaita")
  if getEnv("GSK_RENDERER").len == 0: putEnv("GSK_RENDERER", "cairo")
  if getEnv("GDK_DISABLE").len == 0: putEnv("GDK_DISABLE", "gl")
  gtk_init()
  windowStyle()
  appInit()
  let (fontName, fontPx) = appFont(1.0)       # GTK scales the cairo context itself (HiDPI)
  discard gfxInit(fontName, fontPx)
  mark("gfx-ready")
  gUiHandler = appUiMsg
  gTimerHandler = appTimer

  gWindow = gtk_window_new()
  gtk_window_set_title(gWindow, "SignalGrid")
  gtk_window_set_icon_name(gWindow, "de.latz.signalgrid")
  gtk_window_set_default_size(gWindow, 1500, 900)
  gArea = gtk_drawing_area_new()
  gtk_widget_set_hexpand(gArea, TrueC)
  gtk_widget_set_vexpand(gArea, TrueC)
  gtk_widget_set_size_request(gArea, 480, 240)
  gtk_drawing_area_set_draw_func(gArea, cast[pointer](drawCallback), nil, nil)
  gtk_window_set_child(gWindow, gArea)

  let keys = gtk_event_controller_key_new()
  connect(keys, "key-pressed", keyPressed)
  connect(keys, "key-released", keyReleased)
  gtk_widget_add_controller(gWindow, keys)
  let wheel = gtk_event_controller_scroll_new(GtkScrollVertical)
  connect(wheel, "scroll", scrolled)
  gtk_widget_add_controller(gArea, wheel)
  let mouse = gtk_event_controller_motion_new()
  connect(mouse, "motion", motion)
  connect(mouse, "leave", leave)
  gtk_widget_add_controller(gArea, mouse)
  let click = gtk_gesture_click_new()
  gtk_gesture_single_set_button(click, 0)
  connect(click, "pressed", pressed)
  gtk_widget_add_controller(gArea, click)
  connect(gWindow, "close-request", closeRequested)

  gtk_window_present(gWindow)
  mark("shown")
  appShown()
  while not quit:
    discard g_main_context_iteration(nil, TrueC)

main()
