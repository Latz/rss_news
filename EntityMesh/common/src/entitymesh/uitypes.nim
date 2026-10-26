## Types shared between app.nim, the worker thread and the platform modules (`platform`, `gfx`, `settingsdlg`, the
## window code of Windows/src and Linux/src).

type
  Color* = object
    r*, g*, b*, a*: float32
  Box* = object                ## left/top/right/bottom, in logical pixels
    left*, top*, right*, bottom*: float32

  FontId* = enum
    fTitle, fHead, fBody, fSmall, fLabel, fLabelB, fRight

  Key* = enum
    kNone, kEscape, kBackspace, kHome, kSpace, kF5, kR, kN, kG, kC, kHelp, kT, kEnter, kV, kK, kD, kL, kE, kM, kPlus, kMinus, kType1, kType2, kType3, kType4, kType5,
    kType6, kUp, kDown, kPgUp, kPgDn, kA, kW

  WakeKind* = enum            ## why the worker's sleep (platform.workerSleep) ended
    wkOther                   ## a command, the timeout, a spurious wake-up
    wkDir                     ## the folder of the matrix database changed
    wkPush                    ## the feeddaemon delivered something

const
  TimerHour* = 2              ## once an hour: the edge weights keep decaying, so the window repaints
  TimerSave* = 3              ## settings.json write after a glass change

proc rgb*(hex: uint32, alpha: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
        b: float32(hex and 0xFF) / 255, a: alpha)

proc rect*(x, y, w, h: float32): Box =
  Box(left: x, top: y, right: x + w, bottom: y + h)
