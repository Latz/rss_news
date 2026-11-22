## The external feeddaemon over HTTP (POST <url>/rpc with a bearer token) and the checks of the settings window's
## FeedDaemon tab. Ported from newsboard's daemonfeed.nim. Everything here blocks: call it from background threads only
## (the worker, or the helper thread of "Test connection").
import std/[json, strutils]
import feedremote
export feedremote.remoteCall, feedremote.checkRemote
import daemonclient
import ./[config, uitypes]
import platform

const UserAgent = "EchoChamber/0.1"

proc localDaemonFound*(): bool = daemonCall(%*{"action": "ping"}).isOk

# ---- "Test connection" on a helper thread --------------------------------------------------------------------
type DaemonTestArgs = object
  url, token: string
  insecure: bool

var
  testChan: Channel[string]
  testThread: Thread[DaemonTestArgs]

testChan.open()

proc runDaemonTest(args: DaemonTestArgs) {.thread.} =
  {.cast(gcsafe).}:
    testChan.send checkRemote(args.url, args.token, args.insecure)
    postUi(ueDaemonTest)

proc startDaemonTest*(url, token: string, insecure: bool) =
  ## One test at a time: wait for ueDaemonTest and call `finishDaemonTest` before the next.
  createThread(testThread, runDaemonTest, DaemonTestArgs(url: normalizeDaemonUrl(url), token: token, insecure: insecure))

proc finishDaemonTest*(): string =
  ## "" = connection ok, else the reason.
  result = testChan.recv()
  joinThread(testThread)
