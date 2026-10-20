## The seams between the shared newsboard code and a platform (Windows / Linux). The platform's startup code fills
## these hooks once, before any worker thread runs; everything else in common/ stays free of OS calls.

type
  WakeProc* = proc (target: int, msg: uint32) {.nimcall, gcsafe.}
    ## Called from any thread: tell the UI thread that a worker has a result (`msg`) for the window `target`.
  LocaleProc* = proc (): string {.nimcall, gcsafe.}
  DarkProc* = proc (): bool {.nimcall, gcsafe.}

type
  UiEvent* = enum
    ## What a worker thread reports to the UI thread via `wakeUi`; `ord` is the message number (Windows: WM_APP + ord).
    ueNone, ueFetchDone, ueAiDone, ueEmbedDone, ueImageDone, ueTopicsDone, ueFeedLink, ueDaemonRead, ueMergeStep

var
  wakeHook*: WakeProc          ## Windows: PostMessageW; Linux: g_idle_add
  localeHook*: LocaleProc      ## nil = derive the locale from LC_ALL / LC_MESSAGES / LANGUAGE / LANG
  darkHook*: DarkProc          ## nil = light

proc wakeUi*(target: int, msg: uint32) =
  {.cast(gcsafe).}:
    if wakeHook != nil: wakeHook(target, msg)

proc systemDark*(): bool =
  {.cast(gcsafe).}:
    darkHook != nil and darkHook()
