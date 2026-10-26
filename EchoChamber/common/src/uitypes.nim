## Types shared between common/src/app.nim, the worker threads and the platform modules (`gfx`, `platform`, the window code).

type
  Color* = object
    r*, g*, b*, a*: float32
  Box* = object                ## left/top/right/bottom, in logical pixels
    left*, top*, right*, bottom*: float32

  FontId* = enum
    fTitle, fBody, fSmall, fAxisL, fTitleC, fAxisC, fAxisR, fQuad, fBig, fHead, fRow, fRowN

  UiEvent* = enum               ## posted to the UI thread (platform.postUi) by the worker and helper threads, carries no payload
    ueNewData                   ## the ingest worker has messages for the UI (worker.pollUi)
    ueModels                    ## AI "Test connection" answered
    ueTitles                    ## AI story titles arrived
    ueFeedCheck                 ## "Add feed" check answered
    ueDaemonTest                ## external FeedDaemon "Test connection" answered

  Key* = enum
    kNone, kEscape, kUp, kDown, kPageUp, kPageDown, kHome, kEnd, kEnter, kBackspace, kF5, kS, kG, kH

  CursorKind* = enum
    cuArrow, cuHand

const
  TimerSave* = 3                ## settings.json write after a glass change

proc rgb*(hex: uint32, alpha: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
        b: float32(hex and 0xFF) / 255, a: alpha)

proc rect*(x, y, w, h: float32): Box =
  Box(left: x, top: y, right: x + w, bottom: y + h)
