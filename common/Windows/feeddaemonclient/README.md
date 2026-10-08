# feeddaemonclient

Lets a desktop news app use the feeddaemon (`feeddaemon/Windows`) **and** keep its own fetching.
The daemon is an optimisation, never a requirement: at start the app looks for it, uses it when it is there and
otherwise runs its own feedcore fetch cycle, and it shows which way is active.

| module | what |
|---|---|
| `daemonclient.nim` | `daemonCall(req)`: one JSON request over `\.\pipe\FeedDaemonPipe` (`FEEDDAEMON_PIPE` overrides). Only `winim/lean` + `std/json`. Blocks up to 2 s: background thread only. |
| `feedbackend.nim` | `FeedBackend` (start, addFeed, removeFeed, setFeeds, listFeeds, refreshNow, pollForNew, acknowledge, shutdown) with `DaemonBackend`, `BuiltinBackend` (the app's own fetch cycle behind four hooks) and `AutoBackend`: picks at start (ping, register), re-pings every 5 min while builtin, falls back after two "daemon not reachable", polls `status` every 60 s, keeps the own feed list as a cache, and produces the status text (`Feed-Daemon aktiv · ...` / `Eingebauter Abruf (...)`). |
| `feedlink.nim` | Runs an `AutoBackend` on its own thread for apps without a worker thread (newsboard, MidashiGawa): commands in, events out, one `PostMessage` per batch. `linkBuiltinActive()` tells the UI thread whether its own fetching may run. |
| `feedsdb.nim` | Read-only reader of the daemon's generic `feeds.db` through `winsqlite3.dll` (ships with Windows 10+). |

Push: `AutoBackend` registers with `"notify": true`; a daemon that knows the field returns an event name, which the
backend opens (`wakeHandle()`). `feedlink` and the EchoChamber/EntityMesh workers wait on it next to their own handles and
call `pollSoon()` when it fires, so new articles show up right after the delivery instead of at the next 60 s status poll.
The timed poll stays as the safety net; with an older daemon (no `notify_event`) `wakeHandle()` is 0 and nothing changes.

Daemon mode: the app only **reads** the articles from its DB and calls `ack` with `delivered_up_to` once they are in its
own state. Builtin mode: unchanged, the app writes them itself. The `UNIQUE url` column / the app's own seen-keys
make a switch in either direction safe. Setting `"feedDaemon": "never"` in the app's settings skips the ping entirely.

`app_id`s: `echochamber`, `newsboard`, `midashigawa`. EchoChamber's delivery goes to `matrix.db`, the others to `feeds.db`.

Tests (`tests/`, need a built `feeddaemon.exe`, see `daemonharness.nim`): `test_selection.nim` (mode choice, fallback,
switching both ways, texts), `test_link.nim` (thread runner, feeds.db reader), `test_push.nim` (delivery event wakes the link thread).
    cd tests; nim c -r --app:console test_selection.nim
