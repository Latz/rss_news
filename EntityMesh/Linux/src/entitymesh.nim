## EntityMesh (Linux) - the GTK 4 window around the shared application in ../../common/src/entitymesh/app.nim.
## One GtkDrawingArea painted with Cairo/Pango (entitymesh/gfx.nim). A frame is drawn only when something moves or
## changed (`platform.requestRedraw`), so an idle window costs no CPU; input controllers feed the app's entry points.
import std/os
import gtk4
import entitymesh/[gtkextra, uitypes, platform, gfx, app, sysdark, settingsdlg]

const
  KeyBackspace = 0xff08'u32
  KeyEscape = 0xff1b'u32
  KeyHome = 0xff50'u32
  KeyLeft = 0xff51'u32
  KeyUp = 0xff52'u32
  KeyDown = 0xff54'u32
  KeyPgUp = 0xff55'u32
  KeyPgDn = 0xff56'u32
  KeyF5 = 0xffc2'u32
  KeyF1 = 0xffbe'u32
  KeyKpAdd = 0xffab'u32
  KeyKpSubtract = 0xffad'u32
  ButtonPrimary = 1'u32
  ButtonBack = 8'u32                 # the "back" button of the mouse

var
  window, area: pointer
  lastW, lastH: cint
  quit = false
  themeDark = true
  mouseX, mouseY = 0'f32
  inDraw = false                     # the draw callback is running
  tickPending = false

proc tickCallback(widget, clock, data: pointer): gboolean {.cdecl.} =
  discard clock; discard data
  tickPending = false
  gtk_widget_queue_draw(area)
  FalseC                             # one shot

proc requestRedraw() =
  ## A frame asking for the next one (the layout is moving) must not queue the draw from inside the draw callback, GTK
  ## ignores that: it waits for the next tick of the frame clock instead, which also paces the animation to the display.
  if inDraw:
    if not tickPending:
      tickPending = true
      discard gtk_widget_add_tick_callback(area, cast[pointer](tickCallback), nil, nil)
  else: gtk_widget_queue_draw(area)

proc drawCallback(widget, cairoContext: pointer, width, height: cint, data: pointer) {.cdecl.} =
  discard widget; discard data
  inDraw = true
  if width != lastW or height != lastH:
    lastW = width
    lastH = height
    appResize(width.float32, height.float32)
  gfxSetContext(cairoContext)
  appRender()
  inDraw = false

# ---- input --------------------------------------------------------------------------------------
proc pressed(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard data
  if gtk_gesture_single_get_current_button(gesture) == ButtonPrimary:
    if presses >= 2: appDblClick(x.float32, y.float32)
    else: appMouseDown(x.float32, y.float32)

proc released(gesture: pointer, presses: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard presses; discard data
  case gtk_gesture_single_get_current_button(gesture)
  of ButtonPrimary:
    let ctrl = (gtk_event_controller_get_current_event_state(gesture) and GdkControlMask) != 0
    appMouseUp(x.float32, y.float32, ctrl)
  of ButtonBack: goBack()
  else: discard

proc motion(controller: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  discard data
  mouseX = x.float32
  mouseY = y.float32
  let down = (gtk_event_controller_get_current_event_state(controller) and GdkButton1Mask) != 0
  appMouseMove(mouseX, mouseY, down)

proc leave(controller: pointer, data: pointer) {.cdecl.} =
  discard controller; discard data
  appMouseLeave()

proc scrolled(controller: pointer, dx, dy: cdouble, data: pointer): gboolean {.cdecl.} =
  discard dx; discard data
  if dy != 0:
    let ctrl = (gtk_event_controller_get_current_event_state(controller) and GdkControlMask) != 0
    appWheel(-dy.float32, mouseX, mouseY, ctrl)
  TrueC

proc keyPressed(controller: pointer, keyval, keycode, state: cuint, data: pointer): gboolean {.cdecl.} =
  discard controller; discard keycode; discard data
  if (state and GdkAltMask) != 0 and keyval == KeyLeft:       # Alt+Left: back
    goBack()
    return TrueC
  if (state and (GdkControlMask or GdkAltMask)) != 0: return FalseC     # leave shortcuts to the desktop
  if appWantsText() or keyval == '/'.ord.cuint:                # text input: the search field of the list
    if keyval in 0x20'u32 .. 0x7E'u32 or keyval in 0xA0'u32 .. 0xFF'u32: appChar(int(keyval))
    elif keyval >= 0x01000100'u32: appChar(int(keyval - 0x01000000'u32))
    elif keyval == 0xff0d'u32 or keyval == 0xff8d'u32: appKey(kEnter)
    elif keyval == KeyEscape: appKey(kEscape)
    elif keyval == KeyBackspace: appKey(kBackspace)
    elif keyval == KeyUp: appKey(kUp)
    elif keyval == KeyDown: appKey(kDown)
    elif keyval == KeyPgUp: appKey(kPgUp)
    elif keyval == KeyPgDn: appKey(kPgDn)
    else: return FalseC
    return TrueC
  let k = case keyval
    of KeyEscape: kEscape
    of KeyBackspace: kBackspace
    of KeyHome: kHome
    of KeyUp: kUp
    of KeyDown: kDown
    of KeyPgUp: kPgUp
    of KeyPgDn: kPgDn
    of KeyF5: kF5
    of ' '.ord.cuint: kSpace
    of 'r'.ord.cuint, 'R'.ord.cuint: kR
    of 'n'.ord.cuint, 'N'.ord.cuint: kN
    of 'g'.ord.cuint, 'G'.ord.cuint: kG
    of 'c'.ord.cuint, 'C'.ord.cuint: kC
    of KeyF1, 'h'.ord.cuint, 'H'.ord.cuint: kHelp
    of 't'.ord.cuint, 'T'.ord.cuint: kT
    of 'v'.ord.cuint, 'V'.ord.cuint: kV
    of 'k'.ord.cuint, 'K'.ord.cuint: kK
    of 'd'.ord.cuint, 'D'.ord.cuint: kD
    of 'l'.ord.cuint, 'L'.ord.cuint: kL
    of 'e'.ord.cuint, 'E'.ord.cuint: kE
    of 'm'.ord.cuint, 'M'.ord.cuint: kM
    of 'a'.ord.cuint, 'A'.ord.cuint: kA
    of 'w'.ord.cuint, 'W'.ord.cuint: kW
    of '+'.ord.cuint, '='.ord.cuint, KeyKpAdd: kPlus
    of '-'.ord.cuint, KeyKpSubtract: kMinus
    of '1'.ord.cuint: kType1
    of '2'.ord.cuint: kType2
    of '3'.ord.cuint: kType3
    of '4'.ord.cuint: kType4
    of '5'.ord.cuint: kType5
    of '6'.ord.cuint: kType6
    else: kNone
  if k == kNone: return FalseC
  appKey(k)
  TrueC

proc activeChanged(win, pspec, data: pointer) {.cdecl.} =
  discard pspec; discard data
  if gtk_window_is_active(win) != 0: appActivate()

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
  g_set_prgname("de.latz.entitymesh")
  g_set_application_name("EntityMesh")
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
  settingsParent = window
  gTimerHandler = appTimer
  gUiHandler = appUiMsg
  area = gtk_drawing_area_new()
  gRedraw = requestRedraw
  gSetHand = proc (hand: bool) {.nimcall.} = gtk_widget_set_cursor_from_name(area, if hand: "pointer" else: "default")
  appInit()

  gtk_window_set_title(window, "EntityMesh")
  gtk_window_set_icon_name(window, "de.latz.entitymesh")
  gtk_window_set_default_size(window, 1360, 860)
  gtk_widget_set_hexpand(area, TrueC)
  gtk_widget_set_vexpand(area, TrueC)
  gtk_widget_set_size_request(area, 640, 420)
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
  connect(window, "notify::is-active", activeChanged)

  gtk_window_present(window)
  discard g_timeout_add(2000, themeTimer, nil)
  while not quit:
    discard g_main_context_iteration(nil, TrueC)

main()
