## Types shared between common/src/app.nim and the platform modules (`gfx`, `platform`, the window code).

type
  Color* = object
    r*, g*, b*, a*: float32
  Box* = object                ## left/top/right/bottom, in logical pixels
    left*, top*, right*, bottom*: float32

  FontId* = enum
    fnTitle, fnTitleRead, fnBody, fnMeta, fnMetaR, fnHead, fnBrand, fnIcon, fnCenter, fnPill

  UiMsg* = enum                 ## posted to the UI thread (platform.postUi), carries no payload
    umFeedDone, umLoadData, umFeedLink

  Key* = enum
    kNone, kF5, kUp, kDown, kLeft, kRight, kHome, kEnd, kEnter

  CursorKind* = enum
    cuArrow, cuHand, cuResize

const
  TimerStatus* = 1
  TimerRefresh* = 2

proc rgb*(hex: uint32, a: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
        b: float32(hex and 0xFF) / 255, a: a)

proc rect*(x, y, w, h: float32): Box =
  Box(left: x, top: y, right: x + w, bottom: y + h)
