# Windows: what is still to be run

Everything below was written in a Linux session without a Windows machine. It was only type-checked with
`nim check --os:windows -u:guiapp`, and **none of it has ever run on Windows**. The task is to run it, then fix what breaks.
Delete this file once everything is green.

## Commits that only exist as type-checked code
- `bb231c2` API v1 on the pipe: error codes, `ping` (api, version, platform, capabilities), `articles` pull,
  `register` without `work_dir` makes a pull app.
- `bbe3412` scheduler politeness (refresh at most once per 60 s, Retry-After of 429/503 kept), `register` takes `feeds`,
  shared Python tests (`feeddaemon/common/tests`, `daemonproc.py`: named pipe, Ctrl+Break).
- `901b2db` merged client library `common/feeddaemonclient` (`when defined(windows)` branches).
- `49a6c05` push from an **external** daemon: `feedpush.nim` Windows branch, a WinHTTP thread on SSE `GET /events`,
  auto-reset event as `wakeHandle`.
- `e058e49` `check_feed` on the pipe; `feeddaemonctl` asks the local daemon first.

## Run, in this order
1. `cd feeddaemon\Windows` and run `nimble test`. This is `test_pipe.nim`, including the API v1, pull-app and `check_feed` blocks.
2. `nimble testpy` (Python 3 as `python`). This is `test_robust.py` and `test_polite.py` over the pipe.
   Likely first failures:
   - opening and reading the pipe in `daemonproc._pipe_send`
   - the Ctrl+Break exit code (the test expects 0)
   - the 20 MB pipe write
3. `cd common\feeddaemonclient\tests` and run `nim c -r test_selection.nim`, then the same for `test_link`, `test_push`,
   `test_remote` and `test_adapters`.
4. Build every app that uses the client library: Ambient, DevFeed, EchoChamber, EntityMesh, MidashiGawa, mycel,
   newsboard, NewsRadar, PaperCut, reader, reader2, ReleaseRadar, SpatialNews and StoryArc.
   On Linux the cross-check of DevFeed, EntityMesh, newsboard, reader and reader2 stopped early at imgui and sqlite paths,
   so their Windows build has never been checked.

## Push from an external daemon (no automated test on Windows yet)
Point an app at an external Linux daemon (setting "external daemon", URL and token), then check:
- A new article in a subscribed feed shows up within seconds, not at the next poll.
- Stop the Linux daemon and start it again. The app reconnects after 5 s to 5 min.
- Close the app while it is connected. It must exit at once.
  `close` cancels the blocking `WinHttpQueryDataAvailable` by closing the request handle. If that does not cancel it,
  `close` gives up after 2 s and leaks the thread (see the `shortcut:` comment in `feedpush.nim`).
- https with a self-signed certificate and "insecure" switched on.

The SSE line reader `scanEvents` is shared with Linux and tested there (`test_remote_live.nim`). Only the WinHTTP part is new.

## Not committed on purpose
`common/Windows/winhttp/*`, `reader/Windows/reader.nimble` and `reader2/common/*` had local changes in the Linux session that
were not part of this work.
