# Changelog - feeddaemon

Generated from the git history (`git log -- feeddaemon`), newest first; the hash is the commit.

## 2026-12-04
- feedcore writeFileAtomic: the content is synced to disk before the rename, a write that ends short (full disk) raises instead of replacing the target; feeddaemon (Linux) saves registry.json through it (it had been emptied this way) and logs a registry that fails to load

## 2026-11-26
- feedcore (all feed paths, so feeddaemon too): an item without a title gets its publish date (UTC, `yyyy-MM-dd HH:mm`) as title, else the local fetch time; one without guid and link also gets a content-derived guid so its dedup key stays stable across fetches `1188a2d`, `98efe40`

## 2026-11-23
- feeddaemonclient (Linux): feedlink waits in one poll on a wake pipe and the push connection for the full waitMs instead of 100 ms slices (10 wakeups/s per idle app), like wakeEvent on Windows; a command writes one byte to the non-blocking pipe and ends the wait at once; test_remote_live checks that a command is answered within 300 ms during a 10-minute status wait; WINDOWS_TODO.md takes over the service install and the app rebuild from the Linux handoff `fb2d929`
- feeddaemon: storePrune works in 2000-row / 256-page steps and releases the store lock in between, with a 5 s budget per call (the rest goes to the next hourly prune), so status and other requests no longer wait behind a startup prune (longest status wait on a 429 MB Linux store 1274 ms -> 58 ms, on a 390 MB Windows store 18.7 s -> ~2.9 s); orphan feed rows only go once their articles are gone; test_store covers a prune over several steps on both platforms `d4a33ef`
- feeddaemon (Windows): fixes from the first run on Windows - the pipe server sends no reply after a failed read (timeout or oversized request), so FlushFileBuffers cannot block on a client still writing; re-register keeps the existing notify event instead of reopening it by name (the DACL denies that to a non-SYSTEM daemon), test_pipe covers it and expects refresh within 60 s not to ask the feed again; new test_push_win checks the WinHTTP SSE thread against a local server (token, after_id, event, reconnect from the last id, close while blocked); WINDOWS_TODO.md now lists only the live push checks with a real app `98c7059`
- feeddaemon: WINDOWS_TODO.md, the handoff for running the type-checked-only Windows work (pipe API v1, politeness, client library, external-daemon push, check_feed) on a Windows machine `3829748`
- feeddaemon (Windows): check_feed on the pipe like on Linux (only a subscribed feed, not_found otherwise, capability check_feed, the daemon's User-Agent); feeddaemonctl lets the local daemon check with the service's account and proxy and checks from here only when it cannot; test_robust checks the check_feed contract on both platforms, test_pipe covers a check and a refusal; API.md no longer lists check_feed as missing on Windows (type-checked only, not yet run on Windows) `e058e49`
- feeddaemonclient (Linux): push instead of polling - new feedpush keeps a watch connection on the local socket or SSE /events on an external daemon (reconnect with 5 s .. 5 min backoff), wakeHandle is its descriptor, feedlink and the EchoChamber/EntityMesh workers wake on an event, the status poll drops to a 10-minute safety net while push is connected; the daemon wakes the push streams on register with feeds, subscribe and set_feeds, so articles already in the store are announced; test_remote_live covers watch, SSE, a wrong token and feedlink delivery that only push can make in time (Windows with an external daemon still polls) `5ec6ab9`
- feeddaemon (Windows): refresh asks a feed at most once per 60 s and never overrides a 429/503 Retry-After (as on Linux), User-Agent from the version constant, register takes feeds like on Linux; test_robust.py and test_polite.py moved to feeddaemon/common/tests and run against both daemons (daemonproc.py: Unix socket or named pipe, SIGTERM or Ctrl+Break), Windows: nimble testpy (type-checked only, not yet run on Windows) `bbe3412`
- feeddaemon (Windows): API v1 on the pipe - error codes, ping with api, version, platform and capabilities, the articles pull action, register without work_dir makes a pull app (no feeds.db, only the notify event), list_feeds gains next_check and quiet_polls; storeArticles and the article JSON moved to the shared storebase; API.md and the Windows README describe the Windows differences; test_pipe covers the pull app (type-checked only, not yet run on Windows) `bb231c2`
- feeddaemonclient: one library for Linux and Windows (common/feeddaemonclient, platform parts as when defined(windows)) instead of two near-copies; new feedremote (remoteCall, remoteCallTimeout, checkRemote) replaces the HTTP client copied into newsboard, StoryArc, reader2, EchoChamber, EntityMesh, Ambient, mycel, SignalGrid and feeddaemonctl, normalizeDaemonUrl lives in feedproto instead of five settings modules; feedpair and errorCode read the API v1 codes; the Windows pull keeps thumb_url, the Linux socket fallback matches the daemon's temp dir; paths in every build config moved; test_remote_live runs feedremote and pairing against a real Linux daemon (newsboard/Linux nimble test) `901b2db`
- feeddaemon: API v1 for other programs (feeddaemon/API.md): every error carries a stable code (bad_request, unknown_action, unauthorized, forbidden, not_found, limit_exceeded, rate_limited, busy, internal), ping returns api, version, platform and capabilities, unknown actions are refused before the app check; one version constant for the User-Agent; test_robust checks the contract, test_e2e no longer breaks once its fixed pubDate is older than the 30-day retention `2c5c847`

## 2026-11-21
- feeddaemon: README: planned feature self-healing feeds (search replacement via feedseeker, ≥ 75 % item overlap, feed_moves, notice item, moved_to) `cce5d27`

## 2026-11-12
- all: the open work of several programs: Wayland (Qt) ports of Ambient, EntityMesh, mycel, newsboard, PaperSuite (PaperDesk, PaperRadar, common) and reader with common/Linux/qtwayland; EntityMesh remote daemon; StoryArc cluster / save jobs, daemon dialog, remote test; PaperDesk/Windows removed (lives in PaperSuite now); changes in Ambient, EntityMesh, PaperSuite, StoryArc, mycel, newsboard (texts de.po / pot), common/Linux feeddaemonclient and stdhttp; reader: tools, icons, benches, docs pictures; feeddaemon Linux test sources `f9ec567`

## 2026-11-06
- feeddaemon: api/server updates, tests adjusted, Windows ctl extended `824cbf4`

## 2026-11-05
- fetch log: daemon action 'log' (ring of the last 1000 lines, Linux + Windows), client logLines/linkRequestLog, reader log window opened by a Display-tab button `07c0724`

## 2026-11-04
- settings: Feeds tab shows each feed's current check interval (daemon list_feeds check_interval_seconds, glassui FeedEditor.intervals, newsboard wired) `ffe6890`
- feeddaemon/Linux: ignore compiled test binaries `ba1403c`
- feedcore/feeddaemon: client-chosen max_interval_minutes, quiet-feed backoff steps back one level per new article `700259e`
- feeddaemon/Linux: test for max_interval_minutes (smallest non-zero wins, app default applies) `2678b80`
- reader: the feed daemon decides when feeds are fetched (no interval sent) `48131c2`
- feeddaemon: store and feed list shared by the Linux and Windows daemon (common/src), Windows retention 0..3650 like Linux `14990c1`
- feeddaemon (Windows): ack no longer deletes articles, they stay for retention_days like on Linux `cb9129d`
- feeddaemon (Linux): up to 5000 feeds per app (was 500, as on Windows); requests up to 4 MB `923f1a8`
- windows: fix pairing build/test (feeddaemonctl keeps keyboard focus while waiting, Esc closes the dialog) `03f58a3`
- feeddaemon: clients request their token ("Request access…"), the user allows it in feeddaemonctl `d4f96bb`
- feeddaemon (Linux): optional plain HTTP listener next to HTTPS (config http_plain / --http-plain) `ac166b8`
- feeddaemon (Linux): status shows last run, result and new articles per app; feeddaemonctl log window follows the newest line `1ba7959`

## 2026-11-03
- feeddaemon (Windows): 16 fetch workers and a 30-minute cycle limit `92ec45c`
- feeddaemon (Windows): 5000 feeds per app, progress in the log, delivery during long fetch cycles `6d9c995`
- newsboard: category tabs without the AI, from the feed's <category> `e95847e`

## 2026-11-02
- feeddaemonctl (Windows): a missing authorized field counts as authorized (older Linux daemons) `28d694d`
- feeddaemonctl (Linux): live log window instead of opening the journal dump externally `8253822`
- feeddaemonctl (Windows): live log window instead of opening the log file externally `6a5f4b5`
- feeddaemon (Linux), feeddaemonclient: author and thumb_url in store.db and the articles reply `0e69fe8`
- feeddaemon (Windows), feeddaemonclient: thumb_url in store.db and feeds.db `c87436b`

## 2026-11-01
- feeddaemon (Windows): nimble test runs the pipe test again (backslash path for cmd.exe) `2f268a5`
- feeddaemonctl (Windows): no flicker, default port 8765, remembers the last tab `3689808`
- feeddaemon: store code shared by Linux and Windows (feeddaemon/common), common/sqlite binding, http(s)-only item links, no https downgrade on redirects `29c7109`

## 2026-10-27
- Add a CHANGELOG.md per program (newsboard hand-written, the rest generated from git log) `72bbb21`

## 2026-10-26
- feeddaemon (Windows): self-explanatory variable names (no behaviour change) `3a7b25e`

## 2026-10-25
- feeddaemon (Linux): self-explanatory variable names (no behaviour change) `c47b826`
- feeddaemon (Linux): politeness test covers the host gap across fetch cycles `87ebce2`
- feeddaemon (Linux): politeness test (request counts, conditional GET, refresh spam, Retry-After, restart) `1fdbb8d`
- feeddaemon (Linux): be gentler to feed servers (refresh asks a feed at most once a minute and never overrides Retry-After, 10% jitter) `e44d533`
- feeddaemon (Linux): robustness test prints the SIGTERM exit time `a2ec817`
- feeddaemon (Linux): robustness test (hostile socket/HTTP input, broken feeds, connection flood, kill -9, corrupt store) `4621cd6`
- feeddaemon (Windows): build with --opt:speed instead of --opt:size `4e2b68d`
- feeddaemon (Linux): build with --opt:speed instead of --opt:size `7818adb`

## 2026-10-24
- feeddaemon: dedup per feed (the same article under another feed url of the same site is new there), one-time rebuild of seen; Windows hands feedcore its item keys (ckey) so quiet feeds back off `adaf9ac`
- feeddaemon tests: store retention unit tests (acks, orphans, retention_days, seen), Windows and Linux `a3b57e5`
- feeddaemon (Linux): rejected tokens logged once per client IP per minute, at most 256 HTTP connections (503 beyond) `da9f98a`
- feeddaemon: one-time VACUUM for stores from before auto_vacuum, atomic config.json, short retry when the fetcher is busy, faster delivery query `1d25543`

## 2026-10-21
- feeddaemon (Windows) + clients: keep the article byline (author column, added to existing store.db / feeds.db on open) `25d008f`
- feeddaemon (Linux): log to the journal with priorities under systemd (no log file there), feeddaemonctl opens the journal `7554bae`
- feeddaemon (Linux): systemd watchdog - async loop pings, withheld while the scheduler is stuck in one round `98c74c8`
- feeddaemon (Linux): boottime timerfd for long sleeps (correct after suspend), netlink address events retry failed feeds when the network comes up `03fcda6`
- feeddaemon (Linux): eventfd wake-ups instead of polling, glibc arena limit and heap trim, sd_notify readiness, sandboxed notify unit `e72ae0f`
- feeddaemon (Linux): keep the store connection open instead of reopening it per call (closing a WAL db checkpoints and syncs it) `222673a`

## 2026-10-20
- feeddaemon (Windows): performance pass - persistent store connection, stream results per feed, per-feed forced refresh, seen_at index, prepared ingest, cheap ack prune with hourly full prune, buffered log, reused request buffer, bench script; fix EchoChamber import paths after the common/ split `6d8f8a7`
- feeddaemon (Linux): performance pass - stream results per feed, per-feed forced refresh, one-time store setup, seen_at index, prepared ingest, shared TLS context, permanent-redirect detection, response size/time limits, buffered log, bench script `2e2f5c2`
- feeddaemon (Linux): fix build paths after the common/ split (stdhttp backend, Linux sqlite binding) `f4be8e3`

## 2026-10-13
- Commit pending work: SignalGrid nodejs/Windows updates, feedcore OPML tools, feeddaemonctl, mycel notes and aging `3be5950`

## 2026-10-12
- Retry transport failures at the plain interval; optional User-Agent contact `dc91a5a`
- Make the feed fetcher gentler: server hints, size cap, redirects, jitter `ef48c80`

## 2026-10-11
- Update Ambient, EchoChamber, MidashiGawa, feeddaemon and newsboard `63ada18`
- Add remaining untracked files `d6e89d1`

## 2026-10-08
- feeddaemon: validate per-feed interval_minutes (5..1440) `cc13004`
- feeddaemon: detailed log and working adaptive poll interval `9829377`
- Add Linux feeddaemon with HTTPS support `954a4af`
