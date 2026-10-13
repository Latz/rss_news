## Windows side of the platform interface that common/src/app.nim imports by name: data directory, UI-thread messages
## (posted to the window), timers, URL opening and the few process helpers.
import winim/lean
import winim/inc/shellapi
import std/[os, strutils]
import feedlink, feedsdb, feedadapter
import uitypes

const
  daemonReadsDb* = true         ## the daemon delivers into feeds.db, which the first daemon event reads
  uiMsgBase = WM_APP + 1        ## umFeedDone, umLoadData, umFeedLink = WM_APP + 1 .. + 3

var gHwnd*: HWND

proc dataDir*(): string =
  result = getEnv("NEWSRIVER_DATA", getEnv("APPDATA", getTempDir()) / "NewsRiver")
  createDir(result)

proc uiMsgId*(m: UiMsg): UINT = UINT(uiMsgBase + ord(m))

proc uiMsgOf*(msg: UINT): (bool, UiMsg) =
  let k = int(msg) - uiMsgBase
  if k >= ord(UiMsg.low) and k <= ord(UiMsg.high): (true, UiMsg(k)) else: (false, umFeedDone)

proc postUi*(m: UiMsg) =
  ## Callable from any thread.
  discard PostMessageW(gHwnd, uiMsgId(m), 0, 0)

proc setTimer*(id, ms: int) = discard SetTimer(gHwnd, UINT_PTR(id), UINT(ms), nil)
proc killTimer*(id: int) = discard KillTimer(gHwnd, UINT_PTR(id))

proc openUrl*(url: string) =
  if url.startsWith("https://") or url.startsWith("http://"):
    discard ShellExecuteW(0, L"open", url, nil, nil, SW_SHOWNORMAL)

proc trimMemory*() =
  ## Return freed heap to the OS and drop untouched pages from the working set.
  GC_fullCollect()
  discard SetProcessWorkingSetSize(GetCurrentProcess(), SIZE_T(-1), SIZE_T(-1))

proc linkTarget*(cfg: var LinkConfig) =
  ## The feedlink thread wakes the window with umFeedLink.
  cfg.hwnd = int(gHwnd)
  cfg.msg = uint32(uiMsgId(umFeedLink))

proc daemonRows*(ev: LinkEvent, lastRowid: var int64): seq[DbArticle] =
  ## What the daemon delivered since `lastRowid` (read from its feeds.db).
  let (rows, last) = drainDaemonRows(dataDir() / "feeds.db", lastRowid)
  lastRowid = last
  rows
