## "Add feed": checks an address (reachable, valid RSS/Atom, the feed's own title) on a helper thread, so the window keeps
## repainting. The answer comes through `feedChan` + ueFeedCheck.
import feedcore/fetcher
import ./uitypes
import platform

const CheckTimeoutSec = 10

type FeedCheckResult* = object
  url*, status*, title*: string     ## status as in feedcore's checkFeed: "OK", "404 Not Found", "Not a valid feed", ...

var
  feedChan*: Channel[FeedCheckResult]
  feedThread: Thread[string]

feedChan.open()

proc runCheck(url: string) {.thread.} =
  {.cast(gcsafe).}:
    let checked = checkFeed(url, CheckTimeoutSec, "EchoChamber/0.1", "")
    feedChan.send FeedCheckResult(url: url, status: checked.status, title: checked.title)
    postUi(ueFeedCheck)

proc startFeedCheck*(url: string) =
  ## One check at a time: the caller waits for ueFeedCheck and calls `finishFeedCheck` before the next.
  createThread(feedThread, runCheck, url)

proc finishFeedCheck*(): FeedCheckResult =
  result = feedChan.recv()
  joinThread(feedThread)
