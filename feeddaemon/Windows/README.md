# feeddaemon

One background Windows service that keeps the feeds of the desktop news apps (EchoChamber, Newsboard, ...) up to
date, whether or not any of the apps is running. Parsing/fetching is `feedcore` (the shared loader MidashiGawa uses).
See `usage.md` for the design and how an app uses it.

    feeddaemon.exe install      # elevated prompt; auto-start service "FeedDaemon" (LocalSystem)
    sc start FeedDaemon
    feeddaemon.exe run          # foreground, Ctrl+C to stop (debugging)
    feeddaemon.exe uninstall

`feeddaemonctl.exe` is the control window: service state, Start/Stop/Install/Uninstall (UAC prompt; keep it next to
`feeddaemon.exe`), the programs registered at the daemon with their delivery status, the feeds of the selected one,
"Refresh now", and shortcuts to the log and data folder. It shows the apps of the user it runs as (`status` is per user).
One tab per daemon: "Local" plus one per external daemon (the Linux feeddaemon over HTTP; "Add daemon..." asks for name, URL, token, optional untrusted-certificate flag; stored in `%APPDATA%/FeedDaemon/feeddaemonctl.json`). An external tab shows the program of its token (all programs with a monitor token, `feeddaemon token create --all`), its feeds and "Refresh now"; the retention field is read-only there.

Build: `nimble build`. Test: `nimble test` (starts the daemon in console mode on a private pipe, restarts it twice).
Everything the daemon owns lives in `%ProgramData%\FeedDaemon`: `store.db`, `registry.json`, `feedstate.json`,
`feeddaemon.log`, optional `config.json` (`{"retention_days": 30, "contact": "https://example.org/you", "allow_private_hosts": false}`; retention 0 (keep forever) .. 3650; `contact` is appended to the User-Agent as `(+contact)` so feed hosts can reach you). Feed URLs that point at localhost or a private/link-local IP address are refused unless `allow_private_hosts` is `true` (your own RSS-Bridge or home server). The value can be changed in feeddaemonctl ("Keep headlines (days, 0=forever)") or over the pipe with `get_config` / `set_config` (`{"action":"set_config","retention_days":N}`; `set_config` is accepted only from an elevated administrator, feeddaemonctl asks for it through the UAC prompt).

## Pipe protocol

`\\.\pipe\FeedDaemonPipe`, message mode: one JSON request in, one JSON response out per connection (use a reply
buffer of 256 KB). Responses are `{"ok":true,...}` or `{"ok":false,"error":"..."}`. After `register`, an `app_id`
can only be used by the user who registered it.

| action | fields | |
|---|---|---|
| `register` | `app_id` (`[a-z][a-z0-9_-]{0,31}`), `work_dir` (absolute local path), `interval_minutes` (1..1440), optional `feeds_file`, `max_age_days` | `feeds_file` is a one-time import, used only while the app has no subscriptions |
| `unregister` | | drops the app and its subscriptions |
| `subscribe` | `url`, optional `name`, `interval_minutes` | add one feed (http/https); max 500 per app |
| `unsubscribe` | `url` | remove one feed |
| `set_feeds` | `feeds`: `[ "url" \| {url, name, enabled, interval_minutes} ]` | make the list exactly this |
| `list_feeds` | | subscriptions with `last_fetch`, `articles`, `http_status`, `consecutive_errors`, `disabled` |
| `ack` | `up_to_id` | "I have taken every article up to this id" (use `delivered_up_to`) |
| `refresh` | | fetch the app's feeds now, ignoring backoff |
| `status` | optional `app_id` | the caller's apps: `authorized`, `last_status`, `delivered_up_to`, `acked_up_to`, `unacked`, `feeds` |
| `ping` | | |

## How data flows

1. **Fetch** (no user identity needed): each subscribed URL is fetched once per its smallest subscriber interval,
   whoever asked, and stored in `store.db`. This keeps running while apps are closed or the service just restarted.
2. **Deliver** (needs the app's identity): new articles of the app's feeds are copied into its own database in `work_dir` —
   `app_id` `echochamber` -> `matrix.db` (EchoChamber's schema and scoring, imported from the app), any other app ->
   `feeds.db` (`articles(id, feed_url, feed_title, title, url UNIQUE, guid, summary, content, image_url, published_at, fetched_at)`).
   Both WAL. An app that registers (again) gets the backlog.
3. **Ack and retention** (as in the Linux daemon): `ack` only moves the app's cursor and deletes nothing. Articles
   stay in `store.db` for `retention_days` (default 30, 0 = keep forever, max 3650) and are then deleted, so the store cannot grow without
   bound and an app that registers later still finds the backlog. A feed nobody subscribes to keeps its articles 7 days.
   A `seen` list prevents deleted articles from being fetched back in.

## Security model

The service runs as LocalSystem but requests come from unprivileged users. `register` captures the caller's
impersonation token from the pipe; the work-dir check, `feeds_file`, `settings.json` and the delivery into the app's
database are all done while impersonating that user. The registering user's SID owns the `app_id`. Fetching itself only
touches the network and `%ProgramData%\FeedDaemon`. Tokens die with the logon session, so apps must re-register at
start; until then the app shows `"authorized": false`, fetching continues and delivery waits.

## Planned: self-healing feeds (important)
When a feed stays broken (404/410, parse error, no feed; ≥ 3 fetches and ≥ 24 h, not for timeouts/5xx), the daemon
looks for a replacement itself, at most once a day per feed:
1. `common/feedseeker` (`seekFeeds`) searches the feed's website; only same-site candidates that pass `validFeedUrl`.
2. Each candidate is fetched and compared with the stored items of the old feed (same link, GUID or title,
   only items not newer than the old feed's newest one). With ≥ 75 % overlap the best candidate wins.
3. The daemon records `old → new` in a `feed_moves` table and switches every app's subscription. `set_feeds` /
   `subscribe` with the old URL are mapped to the new one, so a client's old list does not undo the move.
4. It adds an item "Feed address changed" (old/new URL, GUID `feedmove:<old>`) to the new feed, delivered like any item.
5. `list_feeds` and the error query report `moved_to`. Clients (reader, …) write the new URL into their own feed list.

Done once per URL for all apps, which is why it lives in the daemon and not in each client. Apps without the daemon
(feedcore only) do not get it.
