## Smoke tests of the real window: start the debug build (tests/feedmatrix_smoke.exe, built by `nimble test`) on a throw-away
## APPDATA with a seeded store, drive it like a user, check that it stays alive, draws, saves its state and quits on `:q`.
## Needs a desktop session; the window is briefly visible. The feed daemon is off ("never"); feeds point to a closed local
## port or to a tiny server in this test, so nothing leaves the machine.
##
## Input:  tests/feedmatrix_smoke.exe, a throw-away APPDATA with a seeded database, keys sent to the window.
## Output: the test results.
import std/[os, osproc, times, net, atomics, strutils, json]
import unittest2
import winim/lean
import store/store, queries/queries

const Closed = "http://127.0.0.1:9/rss"
let exe = currentSourcePath().parentDir / "feedmatrix_smoke.exe"

# ------------------------------------------------------------------ a tiny feed server
var
  serverSocket: net.Socket
  served: Atomic[int]
  serverStop: Atomic[bool]
  serverThread: Thread[net.Socket]

const Rss = """<?xml version="1.0"?><rss version="2.0"><channel><title>Served</title><link>http://127.0.0.1/</link>
<item><title>first served</title><link>http://127.0.0.1/1</link><guid>s1</guid><pubDate>Mon, 02 Nov 2026 10:00:00 GMT</pubDate><description>one</description></item>
<item><title>second served</title><link>http://127.0.0.1/2</link><guid>s2</guid><pubDate>Mon, 02 Nov 2026 11:00:00 GMT</pubDate><description>two</description></item>
<item><title>third served</title><link>http://127.0.0.1/3</link><guid>s3</guid><pubDate>Mon, 02 Nov 2026 12:00:00 GMT</pubDate><description>three</description></item>
</channel></rss>"""

proc serve(listener: net.Socket) {.thread.} =
  ## The thread of the test server: answers every request with the feed.
  ## Input:  listener: the listening socket
  ## Output: the answers, counted in `served`, until serverStop is set
  while not serverStop.load():
    var client: net.Socket
    try:
      listener.accept(client)
      while true:                                    # request headers
        let line = client.recvLine(timeout = 2000)
        if line.len == 0 or line == "\r\n": break
      client.send("HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml\r\nContent-Length: " & $Rss.len &
                  "\r\nConnection: close\r\n\r\n" & Rss)
      served.atomicInc
    except CatchableError: discard
    finally:
      try: client.close() except CatchableError: discard

proc startServer(): int =
  ## Starts the test server.
  ## Input:  none
  ## Output: its port on 127.0.0.1
  serverSocket = newSocket()
  serverSocket.setSockOpt(OptReuseAddr, true)
  serverSocket.bindAddr(Port(0), "127.0.0.1")
  serverSocket.listen()
  createThread(serverThread, serve, serverSocket)
  int(serverSocket.getLocalAddr()[1])

proc stopServer() =
  ## Stops the test server and waits for its thread.
  ## Input:  none
  ## Output: thread ended, socket closed
  serverStop.store(true)
  try:
    let wake = newSocket()                  # unblocks accept
    wake.connect("127.0.0.1", Port(int(serverSocket.getLocalAddr()[1])), timeout = 500)
    wake.close()
  except CatchableError: discard
  joinThread(serverThread)
  serverSocket.close()

# ------------------------------------------------------------------ driving the window
proc windowOf(pid: int): HWND =
  ## The visible main window of a process.
  ## Input:  pid: the process id
  ## Output: its handle, 0 = none
  while true:
    result = FindWindowExW(0, result, L"FeedMatrixGridWnd", nil)
    if result == 0: return
    var owner: DWORD
    discard GetWindowThreadProcessId(result, addr owner)
    if owner == DWORD(pid) and IsWindowVisible(result) != 0: return

proc post(h: HWND, text: string) =
  ## Types a text into a window.
  ## Input:  h: the window; text: the characters
  ## Output: the messages posted
  for c in text:
    discard PostMessageW(h, WM_CHAR, WPARAM(ord(c)), 0)
    sleep(15)

proc press(h: HWND, virtualKeys: varargs[int]) =
  ## Presses keys in a window.
  ## Input:  h: the window; virtualKeys: the VK_ codes
  ## Output: the messages posted
  for k in virtualKeys:
    discard PostMessageW(h, WM_KEYDOWN, WPARAM(k), 0)
    discard PostMessageW(h, WM_KEYUP, WPARAM(k), 0)
    sleep(20)

proc wipe(root: string) =
  ## The process may still be letting go of its files for a moment after it exited.
  ## Input:  root: the folder to delete
  ## Output: the folder gone, or left after 3 s
  for _ in 1 .. 30:
    try:
      removeDir(root)
      return
    except OSError: sleep(100)

proc seed(root, feedUrl: string, stories: int) =
  ## Makes a data folder with one feed.
  ## Input:  root: the folder, emptied first; feedUrl: the feed's address; stories: how many it has
  ## Output: store and settings.json below `root`
  wipe(root)
  createDir(root / "feedmatrix")
  let database = openStore(root / "feedmatrix" / "feedmatrix.db")
  defer: close(database)
  let feed = database.addFeed(feedUrl, "Local")
  database.exec("BEGIN")
  for i in 1 .. stories:
    database.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", 'g" & $i &
            "', 'story " & $i & "', " & $(1000 + i) & ", 'text " & $i & "')")
  database.exec("COMMIT")
  writeFile(root / "feedmatrix" / "settings.json", """{"feedDaemon": "never"}""")

type App = tuple[p: Process, h: HWND]

proc launch(root: string): App =
  ## Starts the program with its data folder below `root` and waits for its window.
  ## Input:  root: used as %APPDATA%
  ## Output: process and window; the test fails without a window after 30 s
  putEnv("APPDATA", root)
  let started = epochTime()
  require fileExists(exe)
  result.p = startProcess(exe, options = {poParentStreams})
  let deadline = epochTime() + 30
  while result.h == 0 and epochTime() < deadline:
    sleep(100)
    result.h = windowOf(result.p.processID)
  require result.h != 0
  sleep(500)

proc stop(app: App) =
  ## Ends the program at once if it still runs.
  ## Input:  app: process and window
  ## Output: the process ended
  if app.p.running: app.p.kill()
  app.p.close()

proc quitApp(app: App) =
  ## Closes the program with `:q` and checks that it ends properly.
  ## Input:  app: process and window
  ## Output: the checks
  post(app.h, ":q\r")
  let t = epochTime()
  while windowOf(app.p.processID) != 0 and epochTime() - t < 5: sleep(50)
  check windowOf(app.p.processID) == 0         # the window goes at once ...
  check app.p.waitForExit(45_000) == 0         # ... the process may linger while a fetch is in flight (feed timeout: 20 s)

proc countStories(root: string): int =
  ## How many stories the program's store holds.
  ## Input:  root: the data folder's parent
  ## Output: the number
  let database = openStore(root / "feedmatrix" / "feedmatrix.db")
  defer: close(database)
  let st = database.prepare("SELECT count(*) FROM story")
  defer: finalize(st)
  discard st.step()
  int(st.colInt(0))

proc picture(h: HWND): tuple[w, h, colors, lit: int] =
  ## Window content via PrintWindow: size, number of distinct colours (up to 64), share of pixels (per mille) that are
  ## not the background.
  ## Input:  h: the window
  ## Output: as above; w and h in pixels
  var rect: RECT
  discard GetClientRect(h, addr rect)
  let (w, ht) = (int(rect.right), int(rect.bottom))
  let screen = GetDC(0)
  let dc = CreateCompatibleDC(screen)
  let bmp = CreateCompatibleBitmap(screen, int32(w), int32(ht))
  discard SelectObject(dc, bmp)
  discard PrintWindow(h, dc, 2)                 # PW_RENDERFULLCONTENT: also what DWM / Direct2D composes
  var info: BITMAPINFO
  info.bmiHeader.biSize = DWORD(sizeof(BITMAPINFOHEADER))
  info.bmiHeader.biWidth = int32(w)
  info.bmiHeader.biHeight = -int32(ht)
  info.bmiHeader.biPlanes = 1
  info.bmiHeader.biBitCount = 32
  info.bmiHeader.biCompression = BI_RGB
  var pixels = newSeq[uint32](max(1, w * ht))
  discard GetDIBits(dc, bmp, 0, UINT(ht), addr pixels[0], addr info, DIB_RGB_COLORS)
  var lit = 0
  var kinds: seq[uint32]
  for px in pixels:
    let rgb = px and 0xFFFFFF'u32
    if rgb != 0x0d0e11'u32: inc lit
    if kinds.len < 64 and rgb notin kinds: kinds.add rgb
  discard DeleteObject(bmp)
  discard DeleteDC(dc)
  discard ReleaseDC(0, screen)
  (w, ht, kinds.len, lit * 1000 div pixels.len)

suite "smoke":
  discard SetProcessDPIAware()
  let root = getTempDir() / ("feedmatrix_smoke_" & $getCurrentProcessId())

  test "starts, takes keys, saves what it read, quits on :q":
    seed(root, Closed, 40)
    defer: wipe(root)                       # runs after the store below is closed
    let app = launch(root)
    defer: stop(app)
    post(app.h, "5jkgG")                         # moves, marks read, jumps
    post(app.h, "/stor"); post(app.h, "\x1B")    # live search and Esc
    post(app.h, "sr")                            # star, toggle read
    post(app.h, "?"); post(app.h, "q")           # help on and off
    for _ in 1 .. 30: post(app.h, "j")
    sleep(300)
    check app.p.running
    quitApp(app)
    let database = openStore(root / "feedmatrix" / "feedmatrix.db")
    defer: close(database)
    check database.feedInfos()[0].unread < 40          # the stories it showed count as read
    check database.stories(starredOnly = true).len == 1

  test "draws something: the window is not blank":
    seed(root, Closed, 40)
    let app = launch(root)
    defer: stop(app)
    var shot = picture(app.h)
    let until = epochTime() + 5
    while shot.lit <= 20 and epochTime() < until:   # the first frame may still be on its way
      sleep(200)
      shot = picture(app.h)
    check shot.w > 400 and shot.h > 300
    check shot.colors >= 8                       # text, rows, accent colours
    check shot.lit > 20                          # more than 2 % of the pixels are not background
    quitApp(app)
    wipe(root)

  test "survives resizing, the real key path, odd commands and the font limits":
    seed(root, Closed, 60)
    let app = launch(root)
    defer: stop(app)
    for (w, h) in [(300, 200), (140, 90), (700, 500), (1100, 700), (2400, 1400), (900, 600)]:   # no SOURCES / no READ / both
      discard SetWindowPos(app.h, 0, 20, 20, int32(w), int32(h), SWP_NOZORDER or SWP_NOACTIVATE)
      sleep(200)
      check app.p.running
    press(app.h, VK_DOWN.int, VK_DOWN.int, VK_UP.int, VK_NEXT.int, VK_PRIOR.int, VK_END.int, VK_HOME.int, VK_TAB.int,
          VK_TAB.int, VK_TAB.int, VK_RIGHT.int, VK_LEFT.int, VK_SPACE.int, VK_RETURN.int, VK_ESCAPE.int, VK_F1.int,
          VK_ESCAPE.int)
    for cmd in [":add\r", ":add notaurl\r", ":folder\r", ":import\r", ":import C:\\no\\such\\file.opml\r",
                ":view maybe\r", ":font Nonexistent 20\r", ":font 99\r", ":nonsense\r", ":del\r", "\x1B"]:
      post(app.h, cmd)
    post(app.h, "+".repeat(40))                  # both font limits
    post(app.h, "-".repeat(40))
    post(app.h, "/" & "x".repeat(300) & "\x1B")  # a very long search line
    sleep(300)
    check app.p.running
    let shot = picture(app.h)
    check shot.lit > 10                          # still drawing after all of it
    quitApp(app)
    wipe(root)

  test "fetches a feed from a local server, shows it, and a second refresh adds no duplicates":
    let port = startServer()
    defer: stopServer()
    seed(root, "http://127.0.0.1:" & $port & "/rss", 0)
    let app = launch(root)
    defer: stop(app)
    var deadline = epochTime() + 20
    while countStories(root) < 3 and epochTime() < deadline:
      post(app.h, "jk")                          # the window stays responsive while it fetches
      sleep(200)
    check countStories(root) == 3
    check served.load() >= 1
    press(app.h, VK_F5.int)                     # a second fetch of the same items
    deadline = epochTime() + 3
    while epochTime() < deadline:
      post(app.h, "j")
      sleep(100)
    check countStories(root) == 3
    check app.p.running
    quitApp(app)
    wipe(root)

  test "settings.json and feeds.json follow the running program, and the program follows them":
    seed(root, Closed, 5)
    let app = launch(root)
    defer: stop(app)
    defer: wipe(root)
    let feedsFile = root / "feedmatrix" / "feeds.json"
    let prefsFile = root / "feedmatrix" / "settings.json"
    proc waitFor(what: string, check: proc (): bool): bool =
      ## Waits up to 15 s for something.
      ## Input:  what: its name, for the message; check: says whether it has happened
      ## Output: true: it has
      let until = epochTime() + 15
      while epochTime() < until:
        if check(): return true
        sleep(100)
      echo "  timed out: ", what
      false
    proc readJson(path: string): JsonNode =
      ## Reads a JSON file the program may be writing.
      ## Input:  path: the file
      ## Output: the content, an empty object when it cannot be read
      try: parseJson(readFile(path)) except CatchableError: newJObject()
    proc feedCount(): int =
      ## How many feeds the program's store holds.
      ## Input:  none (root)
      ## Output: the number
      let database = openStore(root / "feedmatrix" / "feedmatrix.db")
      defer: close(database)
      database.feedInfos().len
    # at start: both files are complete, the daemon setting stays
    check waitFor("files at start", proc (): bool = fileExists(feedsFile) and fileExists(prefsFile))
    check readJson(prefsFile){"feedDaemon"}.getStr == "never"
    check readJson(feedsFile)["feeds"].len == 1
    # file -> program: a feed added to feeds.json arrives in the store
    var feeds = readJson(feedsFile)
    feeds["feeds"].add %*{"url": "http://127.0.0.1:9/two", "title": "Two", "folder": ["Added"]}
    writeFile(feedsFile, feeds.pretty())
    check waitFor("feed added from the file", proc (): bool = feedCount() == 2)
    # program -> file: a folder made with a command shows up in feeds.json
    post(app.h, ":folder FromApp\r")
    check waitFor("folder written to the file", proc (): bool = "FromApp" in readFile(feedsFile))
    # file -> program, then program -> file again: a font size from the file is the base of the next `+`
    var prefs = readJson(prefsFile)
    prefs["fontSize"] = %16
    writeFile(prefsFile, prefs.pretty())
    sleep(1000)                                  # the program reads it after a short settling time
    post(app.h, "+")
    check waitFor("font size 17 written back", proc (): bool = readJson(prefsFile){"fontSize"}.getInt == 17)
    # a broken file is ignored; the program keeps running and overwrites it with its own state on the next change
    writeFile(feedsFile, "{ broken")
    sleep(800)
    check app.p.running and feedCount() == 2
    post(app.h, ":folder Again\r")
    check waitFor("file repaired by the program", proc (): bool = "Again" in readJson(feedsFile).pretty())
    quitApp(app)
