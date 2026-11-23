# feeddaemonclient

Lets a desktop news app use the feeddaemon (Linux and Windows, protocol: `feeddaemon/API.md`) **and** keep its own fetching.
One source tree for both platforms: the platform parts are `when defined(windows)` branches. Put
`common/feeddaemonclient/src` on the path (plus feedcore and its HTTP backend when you use `feedremote`).
The daemon is an optimisation, never a requirement: at start the app looks for it, uses it when it is there and
otherwise runs its own feedcore fetch cycle, and it shows which way is active.

| module | what |
|---|---|
| `daemonclient.nim` | `daemonCall(req)`: one JSON request to the local daemon. Linux: Unix socket `$XDG_RUNTIME_DIR/feeddaemon.sock` (`FEEDDAEMON_SOCKET` overrides). Windows: `\.\pipe\FeedDaemonPipe` (`FEEDDAEMON_PIPE` overrides). `isOk`, `errorText`, `errorCode` (API v1 `code`). Blocks up to 2 s: background thread only. |
| `feedremote.nim` | An external daemon over HTTP: `remoteCall` (fits `RemoteCall` / `PairCall`), `remoteCallTimeout`, `checkRemote` ("Test connection": "" or a reason for the user). Needs `feedcore/http`. |
| `feedproto.nim` | Constants and `normalizeDaemonUrl` ("host:8766" -> "http://host:8766", drops a pasted "/rpc"). Pure std. |
| `feedpair.nim` | Pairing: `pairStart` / `pairCheck` (ask a remote daemon for a token instead of copying one). |
| `feedbackend.nim` | `FeedBackend` (start, addFeed, removeFeed, setFeeds, listFeeds, refreshNow, pollForNew, acknowledge, shutdown) with `DaemonBackend`, `BuiltinBackend` (the app's own fetch cycle behind four hooks) and `AutoBackend`: picks at start (ping, register), re-pings every 5 min while builtin, falls back after two "daemon not reachable", polls `status` every 60 s, keeps the own feed list as a cache, and produces the status text (`Feed-Daemon aktiv · ...` / `Eingebauter Abruf (...)`). |
| `feedlink.nim` | Runs an `AutoBackend` on its own thread for apps without a worker thread (newsboard, MidashiGawa): commands in, events out, one `PostMessage` per batch. `linkBuiltinActive()` tells the UI thread whether its own fetching may run. |
| `feedsdb.nim` | `DbArticle`; Windows: read-only reader of the daemon's generic `feeds.db` through `winsqlite3.dll` (ships with Windows 10+). Linux: no feeds.db, articles are pulled with `articles` (`DaemonBackend.pullArticles`). |

Push (Linux, `feedpush.nim`): once the daemon is in use, `DaemonBackend` keeps one connection open, `watch` on the
local socket or SSE `GET /events` on an external daemon (http or https), and reconnects with a backoff (5 s .. 5 min).
`wakeHandle()` is that connection's file descriptor: `feedlink` and the EchoChamber/EntityMesh workers poll it next to their
own descriptors and call `pollSoon()`, which reads it and asks the daemon only if it announced new articles (a heartbeat
is not news). While the connection is open the status poll runs every 10 min instead of every 60 s, as a safety net.

Push (Windows, external daemon): `feedpush.nim` runs one thread that keeps SSE `GET /events` open through WinHTTP
(reconnecting with the same backoff) and signals an auto-reset event when articles are announced; `wakeHandle()` is that
event, so the waits below work unchanged. `scanEvents` (the line reader) is tested against the live Linux daemon.

Push (Windows, local daemon): `AutoBackend` registers with `"notify": true`; a daemon that knows the field returns an event name, which the
backend opens (`wakeHandle()`). `feedlink` and the EchoChamber/EntityMesh workers wait on it next to their own handles and
call `pollSoon()` when it fires, so new articles show up right after the delivery instead of at the next 60 s status poll.
The timed poll stays as the safety net; with an older daemon (no `notify_event`) `wakeHandle()` is 0 and nothing changes.

Daemon mode: the app only **reads** the articles from its DB and calls `ack` with `delivered_up_to` once they are in its
own state. Builtin mode: unchanged, the app writes them itself. The `UNIQUE url` column / the app's own seen-keys
make a switch in either direction safe. Setting `"feedDaemon": "never"` in the app's settings skips the ping entirely.

`app_id`s: `echochamber`, `newsboard`, `midashigawa`. EchoChamber's delivery goes to `matrix.db`, the others to `feeds.db`.

Linux tests: `test_socket.nim` (socket client against a fake daemon), `test_remote_live.nim` (feedremote + pairing against a
real daemon it builds from `feeddaemon/Linux`); both run in `nimble test` of `newsboard/Linux`.

Windows tests (`tests/`, need a built `feeddaemon.exe`, see `daemonharness.nim`): `test_selection.nim` (mode choice, fallback,
switching both ways, texts), `test_link.nim` (thread runner, feeds.db reader), `test_push.nim` (delivery event wakes the link thread).
    cd tests; nim c -r --app:console test_selection.nim
