## X11-only window handling for GlanceNews: read and set the window position, "always on top", the work area.
## GTK 4 gives a client none of this (and Wayland not at all), so under X11 the few calls are made through Xlib.
## Everything is loaded at run time (libX11, and gdk_x11_* from libgtk-4): there is no X11 link or header dependency,
## and on Wayland every call is a no-op (`x11Active()` is false).
import std/[dynlib, strutils]
import gtk4

{.pragma: gtkc, importc, cdecl, header: "<gtk/gtk.h>".}
proc gdk_display_get_monitor_at_surface(display, surface: pointer): pointer {.gtkc.}
proc gdk_monitor_get_geometry(monitor: pointer, geometry: ptr GdkRectangle) {.gtkc.}
proc gdk_monitor_get_scale_factor(monitor: pointer): cint {.gtkc.}

type
  XClientMessage = object          # XClientMessageEvent padded to sizeof(XEvent) (192 bytes on 64-bit)
    kind: cint
    serial: culong
    sendEvent: cint
    display: pointer
    window: culong
    messageType: culong
    format: cint
    data: array[5, clong]
    pad: array[192 - 96, byte]

  Area* = tuple[left, top, right, bottom: int]   ## X pixels

var
  xlib, gtkLib, gobjLib: LibHandle
  xDisplay: pointer
  xWindow: culong
  loaded, failed: bool
  gdkWindow: pointer

  pXTranslate: proc (d: pointer, src, dst: culong, sx, sy: cint, dx, dy: ptr cint, child: ptr culong): cint {.cdecl.}
  pXMove: proc (d: pointer, w: culong, x, y: cint): cint {.cdecl.}
  pXMoveResize: proc (d: pointer, w: culong, x, y: cint, width, height: cuint): cint {.cdecl.}
  pXIntern: proc (d: pointer, name: cstring, onlyIfExists: cint): culong {.cdecl.}
  pXSend: proc (d: pointer, w: culong, propagate: cint, mask: clong, ev: pointer): cint {.cdecl.}
  pXFlush: proc (d: pointer): cint {.cdecl.}
  pXRoot: proc (d: pointer): culong {.cdecl.}
  pXGetProp: proc (d: pointer, w, prop: culong, off, len: clong, del: cint, reqType: culong,
                   actType: ptr culong, actFmt: ptr cint, nItems, bytesAfter: ptr culong,
                   data: ptr pointer): cint {.cdecl.}
  pXFree: proc (p: pointer): cint {.cdecl.}
  pGetDisplay: proc (display: pointer): pointer {.cdecl.}
  pGetXid: proc (surface: pointer): culong {.cdecl.}
  pTypeName: proc (instance: pointer): cstring {.cdecl.}

proc sym[T](lib: LibHandle, name: string, p: var T): bool =
  let a = lib.symAddr(name)
  if a == nil: return false
  p = cast[T](a)
  true

proc x11Setup(win: pointer): bool =
  ## Called until the window has a surface; false for good when the session is not X11.
  if failed: return false
  if xDisplay != nil: return true
  if not loaded:
    loaded = true
    xlib = loadLib("libX11.so.6")
    gtkLib = loadLib("libgtk-4.so.1")
    gobjLib = loadLib("libgobject-2.0.so.0")
    if xlib == nil or gtkLib == nil or gobjLib == nil or
       not (sym(xlib, "XTranslateCoordinates", pXTranslate) and sym(xlib, "XMoveWindow", pXMove) and sym(xlib, "XMoveResizeWindow", pXMoveResize) and
            sym(xlib, "XInternAtom", pXIntern) and sym(xlib, "XSendEvent", pXSend) and
            sym(xlib, "XFlush", pXFlush) and sym(xlib, "XDefaultRootWindow", pXRoot) and
            sym(xlib, "XGetWindowProperty", pXGetProp) and sym(xlib, "XFree", pXFree) and
            sym(gtkLib, "gdk_x11_display_get_xdisplay", pGetDisplay) and
            sym(gtkLib, "gdk_x11_surface_get_xid", pGetXid) and sym(gobjLib, "g_type_name_from_instance", pTypeName)):
      failed = true
      return false
  let display = gdk_display_get_default()
  if display == nil or $pTypeName(display) != "GdkX11Display":
    failed = true            # Wayland (or anything else): no position handling
    return false
  let surface = gtk_native_get_surface(gtk_widget_get_native(win))
  if surface == nil or not ($pTypeName(surface)).startsWith("GdkX11"): return false   # not realized yet
  gdkWindow = win
  xDisplay = pGetDisplay(display)
  xWindow = pGetXid(surface)
  xDisplay != nil and xWindow != 0

proc x11Active*(win: pointer): bool = x11Setup(win)
proc x11Unavailable*(): bool = failed   ## not X11 (Wayland ...): nothing to wait for

proc x11Pos*(win: pointer): tuple[ok: bool, x, y: int] =
  ## Top-left corner of the window on the screen, in X pixels.
  if not x11Setup(win): return
  var x, y: cint
  var child: culong
  if pXTranslate(xDisplay, xWindow, pXRoot(xDisplay), 0, 0, addr x, addr y, addr child) != 0:
    result = (true, x.int, y.int)

proc x11Move*(win: pointer, x, y: int) =
  if x11Setup(win):
    discard pXMove(xDisplay, xWindow, x.cint, y.cint)
    discard pXFlush(xDisplay)

proc x11MoveResize*(win: pointer, x, y, width, height: int) =
  ## Position and size in one request, so a window that grows upwards never shows the two steps apart.
  if x11Setup(win):
    discard pXMoveResize(xDisplay, xWindow, x.cint, y.cint, width.cuint, height.cuint)
    discard pXFlush(xDisplay)

proc cairo_region_create_rectangle(rect: ptr GdkRectangle): pointer {.importc, cdecl, header: "<cairo.h>".}
proc cairo_region_destroy(region: pointer) {.importc, cdecl, header: "<cairo.h>".}
proc gdk_surface_set_input_region(surface, region: pointer) {.gtkc.}

proc x11SetInputRect*(win: pointer, x, y, w, h, scale: int) =
  ## Only this rectangle (window pixels / scale = logical units) takes pointer input; the rest passes through.
  let surface = gtk_native_get_surface(gtk_widget_get_native(win))
  if surface == nil: return
  var r = GdkRectangle(x: cint(x div scale), y: cint(y div scale), width: cint((w + scale - 1) div scale),
                       height: cint((h + scale - 1) div scale))
  let region = cairo_region_create_rectangle(addr r)
  gdk_surface_set_input_region(surface, region)
  cairo_region_destroy(region)

proc x11SetAbove*(win: pointer, on: bool) =
  ## _NET_WM_STATE_ABOVE through the window manager (EWMH), the way every toolkit does it.
  if not x11Setup(win): return
  let root = pXRoot(xDisplay)
  var ev = XClientMessage(kind: 33, display: xDisplay, window: xWindow, format: 32,   # ClientMessage
                          messageType: pXIntern(xDisplay, "_NET_WM_STATE", 0))
  ev.data[0] = if on: 1 else: 0                                   # _NET_WM_STATE_ADD / _REMOVE
  ev.data[1] = clong(pXIntern(xDisplay, "_NET_WM_STATE_ABOVE", 0))
  ev.data[3] = 1                                                  # source: normal application
  discard pXSend(xDisplay, root, 0, clong((1 shl 20) or (1 shl 19)), addr ev)   # SubstructureRedirect|Notify
  discard pXFlush(xDisplay)

proc x11WorkArea*(win: pointer): tuple[ok: bool, area: Area, scale: int] =
  ## Usable area (panels excluded) of the monitor the window is on, in X pixels, and that monitor's scale factor.
  if not x11Setup(win): return
  let surface = gtk_native_get_surface(gtk_widget_get_native(win))
  let mon = gdk_display_get_monitor_at_surface(gdk_display_get_default(), surface)
  if mon == nil: return
  var g: GdkRectangle
  gdk_monitor_get_geometry(mon, addr g)
  let sf = max(1, gdk_monitor_get_scale_factor(mon).int)
  var a: Area = (g.x.int * sf, g.y.int * sf, (g.x.int + g.width.int) * sf, (g.y.int + g.height.int) * sf)
  # the window manager's work area (_NET_WORKAREA: x, y, w, h per desktop) removes panels; it spans all monitors
  var actType: culong
  var actFmt: cint
  var nItems, after: culong
  var data: pointer
  let prop = pXIntern(xDisplay, "_NET_WORKAREA", 1)
  if prop != 0 and pXGetProp(xDisplay, pXRoot(xDisplay), prop, 0, 4, 0, 6, addr actType, addr actFmt,
                             addr nItems, addr after, addr data) == 0 and data != nil:
    if actFmt == 32 and nItems >= 4:
      let v = cast[ptr UncheckedArray[clong]](data)
      a.left = max(a.left, v[0].int)
      a.top = max(a.top, v[1].int)
      a.right = min(a.right, (v[0] + v[2]).int)
      a.bottom = min(a.bottom, (v[1] + v[3]).int)
    discard pXFree(data)
  (true, a, sf)
