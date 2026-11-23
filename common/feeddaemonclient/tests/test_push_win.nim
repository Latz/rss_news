## Windows push from an external daemon (feedpush, WinHTTP thread) against a tiny local SSE server:
## connect with token and after_id, an announced event signals newsEvent, a dropped stream reconnects from the
## last `id:`, and close() returns at once while the thread is blocked in WinHttpQueryDataAvailable.
## (https with a self-signed certificate is not covered here.)
import std/[net, os, strutils, atomics, monotimes, times, locks]
from winim/lean import WaitForSingleObject, WAIT_TIMEOUT, WAIT_OBJECT_0
import feedpush

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

const
  CmdNone = 0
  CmdEvent = 1
  CmdDrop = 2

var
  command: Atomic[int]
  requestCount: Atomic[int]
  requestLock: Lock
  lastRequest {.guard: requestLock.}: string
  server: Thread[Port]
  listener = newSocket()

proc lastReq(): string =
  withLock requestLock: result = lastRequest

proc serve(port: Port) {.thread.} =
  {.cast(gcsafe).}:
    while true:
      var client: Socket
      try: listener.accept(client)
      except CatchableError: return
      var head = ""
      try:
        while not head.endsWith("\r\n\r\n"):
          let c = client.recv(1, timeout = 5000)
          if c.len == 0: break
          head.add c
        withLock requestLock: lastRequest = head
        requestCount.atomicInc
        client.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\r\n: ping\n\n")
        while true:
          case command.exchange(CmdNone)
          of CmdEvent: client.send("id: 7\ndata: {\"event\":\"new_articles\"}\n\n")
          of CmdDrop: break
          else: sleep(20)
      except CatchableError: discard
      client.close()

proc waitUntil(ms: int, cond: proc(): bool): bool =
  let deadline = getMonoTime() + initDuration(milliseconds = ms)
  while getMonoTime() < deadline:
    if cond(): return true
    sleep(20)
  cond()

initLock(requestLock)
listener.setSockOpt(OptReuseAddr, true)
listener.bindAddr(Port(0), "127.0.0.1")
listener.listen()
let port = listener.getLocalAddr()[1]
createThread(server, serve, port)

var link: PushLink
link.connectRemote("127.0.0.1:" & $port.int, "tok", false, 5)
check waitUntil(3000, proc(): bool = link.isConnected), "connects to the SSE stream"
check "GET /events?after_id=5 " in lastReq(), "asks for /events after the cursor: " & lastReq()
check "Authorization: Bearer tok" in lastReq(), "sends the bearer token"
check WaitForSingleObject(link.newsEvent, 300) == WAIT_TIMEOUT, "a heartbeat does not signal"

command.store(CmdEvent)
check WaitForSingleObject(link.newsEvent, 3000) == WAIT_OBJECT_0, "an announced event signals newsEvent"

command.store(CmdDrop)
check waitUntil(3000, proc(): bool = not link.isConnected), "notices the dropped stream"
check waitUntil(9000, proc(): bool = requestCount.load == 2 and link.isConnected), "reconnects after the 5 s backoff"
check "GET /events?after_id=7 " in lastReq(), "resumes after the last id: " & lastReq()

let t0 = getMonoTime()
link.close()
let closeMs = (getMonoTime() - t0).inMilliseconds
check closeMs < 1500, "close cancels the blocking read at once (took " & $closeMs & " ms; 2000 = gave up, thread leaked)"

if failures == 0: echo "all ok"
quit(if failures == 0: 0 else: 1)
