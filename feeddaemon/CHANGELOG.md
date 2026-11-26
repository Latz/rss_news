# Changelog - feeddaemon

Generated from the git history (`git log -- feeddaemon`), newest first; the hash is the commit.

## 2026-11-26
- feedcore (all feed paths, so feeddaemon too): an item without a title gets its publish date (UTC, `yyyy-MM-dd HH:mm`) as title, else the local fetch time; one without guid and link also gets a content-derived guid so its dedup key stays stable across fetches `1188a2d`, `98efe40`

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
