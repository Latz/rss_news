## Story clustering off the UI thread: one worker thread waits for article snapshots, clusters them and posts `msg`
## to the window when a result is ready. The UI thread keeps drawing its current arts / stories meanwhile.
import winim/lean
import std/algorithm
import model, cluster, store

type ClusterResult* = object
  arts*: seq[Article]      ## the snapshot (newest MaxStored), sorted by time and annotated (story, parent, sub, ...)
  stories*: seq[Story]

var
  jobs: Channel[seq[Article]]
  results: Channel[ClusterResult]
  worker: Thread[tuple[hwnd: int, msg: uint32]]
  started = false
  clusterBusy* = false     ## a snapshot is being clustered (UI thread only)

proc body(target: tuple[hwnd: int, msg: uint32]) {.thread.} =
  while true:
    var snapshot = jobs.recv()
    if snapshot.len > MaxStored:
      # only the newest MaxStored stay, as in articles.tsv: arts would otherwise grow for as long as the program runs
      snapshot.sort(proc(x, y: Article): int = cmp(x.ts, y.ts))
      snapshot = snapshot[snapshot.len - MaxStored .. ^1]
    let stories = cluster(snapshot)
    results.send ClusterResult(arts: move snapshot, stories: stories)
    if target.hwnd != 0: discard PostMessageW(cast[HWND](target.hwnd), UINT(target.msg), 0, 0)

proc startClusterWorker*(hwnd: HWND, msg: uint32) =
  ## Once; the thread lives as long as the process.
  if started: return
  jobs.open()
  results.open()
  createThread(worker, body, (int(hwnd), msg))
  started = true

proc requestCluster*(snapshot: seq[Article]) =
  clusterBusy = true
  jobs.send snapshot

proc pollCluster*(): tuple[ok: bool, res: ClusterResult] =
  let received = results.tryRecv()
  if received.dataAvailable: clusterBusy = false
  (received.dataAvailable, received.msg)
