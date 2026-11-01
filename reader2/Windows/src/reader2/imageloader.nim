## Downloads pictures on one background thread (like textloader); the UI thread decodes the bytes into textures
## (imguilite.createTexture), because a texture belongs to the window's GPU device. Nothing is kept on disk.
import winim/lean
import feedcore/http

const MaxImageBytes = 5_000_000

type
  Loaded* = object
    url*, bytes*: string   # bytes "" = download failed, too big or not 200

var
  inbox: Channel[string]
  outbox: Channel[Loaded]
  worker: Thread[int]
  running = false

proc work(hwnd: int) {.thread.} =
  let session = openSession("Mozilla/5.0 (Windows NT 10.0; Win64; x64) reader2/0.1")   # some image hosts refuse bare agents
  while true:
    let url = inbox.recv()
    if url.len == 0: break
    var done = Loaded(url: url)
    try:
      let res = httpGet(session, url, 15_000)
      if res.statusCode == 200 and res.body.len <= MaxImageBytes: done.bytes = res.body
    except CatchableError: discard
    outbox.send(done)
    discard InvalidateRect(HWND(hwnd), nil, FALSE)
  closeSession(session)

proc queueImage*(hwnd: HWND, url: string) =
  if url.len == 0: return
  if not running:
    inbox.open(); outbox.open()
    createThread(worker, work, int(hwnd))
    running = true
  inbox.send(url)

proc pollImages*(): seq[Loaded] =
  if not running: return
  while true:
    let got = outbox.tryRecv()
    if not got.dataAvailable: break
    result.add got.msg
