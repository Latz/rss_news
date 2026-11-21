# feeddaemon (Linux)

Linux port of `../Windows`: one background process fetches feeds for all apps (once per URL), stores the
articles durably in `~/.local/share/feeddaemon/store.db` and serves them to local apps (Unix socket) and
remote clients such as the Windows PC (HTTP + push stream).

## Build / run
    nimble release            # needs Nim >= 2.0, libssl.so.3 at runtime
    ./feeddaemon run --verbose
    nimble install_user && systemctl --user enable --now feeddaemon

## How the Windows PC connects
1. Easiest: in the client's FeedDaemon settings enter the address and click "Request access…". The client shows a
   4-digit code; feeddaemonctl on the server pops up the request (program, IP, code) → "Allow". The client collects
   the token itself. Without the GUI: `feeddaemon pair` lists open requests, `feeddaemon pair allow|deny <code>`
   answers them. Requests live in memory for 10 minutes; without a token HTTP answers only `pair_request`/`pair_poll`.
   By hand instead: `feeddaemon token create winpc 15` prints a bearer token (app `winpc`, 15 min default interval).
2. The daemon listens on `127.0.0.1:8765` (plain HTTP) by default. To serve the LAN, use HTTPS:
   `feeddaemon cert create --ip 192.168.0.X` writes a self-signed cert + key to `~/.local/share/feeddaemon/tls/`
   (override with `tls_cert`/`tls_key` in `config.json`) and prints the SHA-256 fingerprint; clients pin that
   cert/fingerprint (`curl --cacert cert.pem https://192.168.0.X:8765/health`). Then set `{"http": "0.0.0.0:8765"}` in
   `~/.local/share/feeddaemon/config.json` (or `--http host:port`). With a cert present the listener is HTTPS;
   binding a non-loopback address without a cert is refused unless `--insecure-http` is given.
   For clients without TLS, `{"http_plain": "0.0.0.0:8766"}` (or `--http-plain host:port`) adds a second, unencrypted
   listener next to HTTPS. Tokens and articles cross the LAN in clear text there.
   Open 8765/tcp to the LAN only. Alternatives: SSH tunnel (`ssh -L 8765:127.0.0.1:8765 linuxhost`), WireGuard/Tailscale.
3. The client sends `Authorization: Bearer <token>`:
   - `POST /rpc` with the JSON actions below
   - `GET /events[?after_id=N]` Server-Sent Events; `event: new_articles` with `{count, latest_id}` is pushed as soon as
     new articles arrive (the Windows client opens this connection itself, so no inbound port is needed on Windows)
   - on a push, call `articles` to pull, then `ack`

## Actions (same names as the Windows pipe protocol)
`ping, register, unregister, subscribe, unsubscribe, set_feeds, list_feeds, articles, ack, refresh, status, get_config, set_config, create_token, revoke_token`.
- `articles {after_id?, limit?}` -> `{articles:[{id,url,feed_url,feed_title,title,guid,summary,content,image_url,published_at,author,thumb_url}], last_id, more}`;
  default `after_id` is the app's acked cursor.
- `ack {up_to_id}` only moves the read cursor; articles are kept for `retention_days` (default 30, `0` = forever).
- Remote clients can only act as the app their token belongs to, and cannot call `set_config`, `create_token` or `revoke_token` (local socket only; `feeddaemonctl` has "Create token" / "Revoke token" buttons).
- A monitor token (`feeddaemon token create --all`) is not bound to an app: it may call `ping`, `get_config`, `status` (every app) and `list_feeds` / `refresh` with an `app_id`, nothing else. Use it in the Windows feeddaemonctl to see all programs of this daemon.

## Local socket
`$XDG_RUNTIME_DIR/feeddaemon.sock` (mode 0600), one JSON line per request. `{"action":"watch","app_id":"x"}` keeps the
connection open and streams `{"event":"new_articles",...}` lines.

## CLI
`feeddaemon token create|revoke <app_id>`, `status`, `refresh [app_id]`, `retention [days]`.

## Differences to the Windows daemon
No service/pipe/impersonation/GUI. No delivery into `matrix.db`/`feeds.db`: every client pulls with `articles`.
Articles are not deleted on ack.

## feeddaemonctl (GNOME)
`src/feeddaemonctl.py` is the control window (GTK4 + libadwaita, needs `python3-gi` and `gir1.2-adw-1`): service state and
start/stop/install/uninstall through `systemctl --user`, registered programs, feeds of the selected one, "Refresh now",
live log window (journal or feeddaemon.log, follows every second) / data folder, retention. Run `python3 src/feeddaemonctl.py`; `nimble install_user` also installs it as
`~/.local/bin/feeddaemonctl` with a launcher. "Install" in the window copies `feeddaemon` and `feeddaemon.service` from next
to the script (or its parent) to `~/.local/bin` and `~/.config/systemd/user`.

## Log
Logging goes to the journal when run by systemd (`journalctl --user -u feeddaemon`, with priorities: failures are `warning`/`err`), otherwise `~/.local/share/feeddaemon/feeddaemon.log` (rotated to `.old` past 2 MB; `feeddaemon run --verbose` also prints it).
It records every fetch cycle with one line per feed (ok / unchanged / FAILED), pushes to clients
(`app@ip: push new_articles ...`, stream opened/closed), deliveries and acks, subscription changes, token
create/revoke (never the token itself), rejected tokens and failed TLS connections (once per client IP per minute).
A closed push stream is noticed on the next heartbeat (up to 30 s later).
At most 256 HTTP connections (push streams included) are open at once; further ones get `503` (logged once per client IP per minute).

## Polling interval
Each app sets a base interval. Per feed, a poll without anything new stretches the next check by 1.5x per poll, up to 8x the
base interval (10 min -> 80 min); a new article resets it. Errors back off 2x per failure up to 6 h (honouring `Retry-After`).
A feed entry may carry its own `interval_minutes` (5..1440, rejected otherwise; omitted = the app's interval).
`refresh` and new subscriptions ignore the backoff. The log shows `next check in ~N min` for every feed.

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
