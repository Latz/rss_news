## "Add feed": checks an address (reachable, valid RSS/Atom, the feed's own title) on a helper thread, so the window keeps
## repainting. The answer comes through `feedChan` + WM_FEEDCHECK_READY.
import winim/lean
import feedcore/fetcher

const
  WM_FEEDCHECK_READY* = WM_APP + 4
  CheckTimeoutSec = 10

type FeedCheckResult* = object
  url*, status*, title*: string     ## status as in feedcore's checkFeed: "OK", "404 Not Found", "Not a valid feed", ...

var
  feedChan*: Channel[FeedCheckResult]
  feedThread: Thread[(int, string)]

feedChan.open()

proc runCheck(a: (int, string)) {.thread.} =
  {.cast(gcsafe).}:
    let r = checkFeed(a[1], CheckTimeoutSec, "EchoChamber/0.1", "")
    feedChan.send FeedCheckResult(url: a[1], status: r.status, title: r.title)
    discard PostMessageW(HWND(a[0]), WM_FEEDCHECK_READY, 0, 0)

proc startFeedCheck*(hwnd: HWND, url: string) =
  ## One check at a time: the caller waits for WM_FEEDCHECK_READY and calls `finishFeedCheck` before the next.
  createThread(feedThread, runCheck, (int(hwnd), url))

proc finishFeedCheck*(): FeedCheckResult =
  result = feedChan.recv()
  joinThread(feedThread)
