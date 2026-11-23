# FeedDaemon API v1

The contract for programs that use the feed daemon. One daemon fetches every feed once and
delivers its articles to any number of apps. Each app has its own subscriptions and read cursor.

Reference client in Nim: `common/feeddaemonclient` (local socket or pipe, HTTP, pairing, and a fall back to the app's own fetching).

Status: both daemons speak v1. The Windows pipe daemon lacks a few capabilities (see the last section).

## Stability rules
- `ping` returns `"api": 1`. Within v1, actions and response fields are only **added**.
  Nothing is renamed or removed, and no meaning changes. Ignore fields you do not know.
- Decide features from `ping.capabilities`, never from error texts.
- Branch on `code` in errors. `error` is English text for humans and may change.

## Transports
| | Address | Auth | Framing |
|---|---|---|---|
| Local socket (Linux) | `$XDG_RUNTIME_DIR/feeddaemon.sock` (fallback: temp dir); override with `FEEDDAEMON_SOCKET` | file mode 0600; the request names its `app_id` | one JSON object per line in, one line out, then the connection closes |
| HTTP(S) | default `127.0.0.1:8765`; HTTPS when the daemon has a cert | `Authorization: Bearer <token>`; the token sets the app, and `app_id` in the body is ignored | `POST /rpc` with a JSON body, JSON answer |
| Named pipe (Windows) | `\\.\pipe\FeedDaemonPipe`; override with `FEEDDAEMON_PIPE` | caller's Windows account | one message per connection |

Other HTTP endpoints:
- `GET /health`: no auth. Returns `{"ok":true,"service":"FeedDaemon"}`.
- `GET /events[?after_id=N]`: Server-Sent Events, see **Push**.

HTTP status codes:
- `200`: every answer from an action, including `ok:false`.
- `400`: bad framing.
- `401`: no token or an invalid token.
- `404`: unknown path.
- `429`: `pair_request` sent too often.
- `503`: connection limit reached.

Error bodies carry `code` here too.

## Envelope
```json
→ {"action": "articles", "app_id": "myapp", "after_id": 120, "limit": 200}
← {"ok": true, "articles": [...], "last_id": 137, "more": false}
← {"ok": false, "error": "unknown app_id (register first)", "code": "not_found"}
```

| `code` | meaning |
|---|---|
| `bad_request` | missing or invalid field, invalid JSON, bad URL or interval |
| `unknown_action` | the daemon does not know this action (it may be older than your client) |
| `unauthorized` | HTTP without a valid token |
| `forbidden` | an admin action over the network, or an action a monitor token may not call |
| `not_found` | unknown or unregistered `app_id`, a feed the app has not subscribed to, an expired pairing request |
| `limit_exceeded` | more than the allowed number of feeds per app |
| `rate_limited` | too many pairing requests |
| `busy` | too many connections; retry later |
| `internal` | the daemon failed; see its log |

`app_id`: 1–32 characters of `a-z 0-9 _ -`, starting with a letter.

## Typical app flow
1. `ping`: check `api == 1` and the capabilities you need.
2. `register {feeds?}`: idempotent. Call it on every start.
3. `set_feeds {feeds}` to replace the feed list, or `subscribe` / `unsubscribe` for single feeds.
4. Loop:
   1. `articles {}` returns the articles after your acked cursor, oldest first.
   2. Process them.
   3. `ack {up_to_id: last_id}`.
   4. Repeat while `more` is true.
5. Wait for a push (`watch` or `/events`) instead of polling, then go back to step 4.

Delivery is **at least once**. After a crash before `ack`, the same articles come again. `id` rises
monotonically and is unique per daemon; use it to remove duplicates. Articles are kept for
`retention_days` (default 30), whether or not they are acked.

## Actions for apps

| action | request | response (besides `ok`) |
|---|---|---|
| `ping` | – | `service`, `api`, `version`, `platform`, `capabilities[]` |
| `register` | `interval_minutes?` (5..1440), `max_interval_minutes?` (0 = 1 day), `feeds?` | `app_id`, `interval_minutes`, `max_interval_minutes`, `feeds` (count), `delivered_up_to`, `acked_up_to` |
| `unregister` | – | – (deletes the app's subscriptions, cursor and tokens) |
| `subscribe` | `url`, `name?`, `interval_minutes?`, `max_interval_minutes?` | `new` (bool) |
| `unsubscribe` | `url` | `removed` |
| `set_feeds` | `feeds: [url \| {url, name?, enabled?, interval_minutes?, max_interval_minutes?}]` | `added`, `removed`, `feeds` |
| `list_feeds` | – | `feeds: [Feed]` |
| `check_feed` | `url` (must be subscribed) | `report` (text). Blocks for up to 10 s |
| `articles` | `after_id?` (default: acked cursor), `limit?` (1..1000, default 200) | `articles: [Article]`, `last_id`, `more` |
| `ack` | `up_to_id` | `acked_up_to`, `delivered_up_to` |
| `refresh` | – | – (fetch the app's feeds now) |
| `status` | – | `apps: [{app_id, last_run, last_status, last_new, interval_minutes, feeds, delivered_up_to, acked_up_to, unacked}]` |
| `log` | `since?` | `lines[]`, `last` (pass it as `since` next time) |

Local socket: every request also carries `app_id`.

### Article
`id` (int), `url`, `feed_url`, `feed_title`, `title`, `guid`, `summary`, `content` (HTML, at most 64 KB),
`image_url`, `thumb_url`, `author`, `categories` (string[]), `published_at` (Unix seconds, 0 = unknown).

### Feed (`list_feeds`)
Always present: `url`, `name`, `interval_minutes`, `max_interval_minutes`, `articles` (count), `last_fetch` (ISO 8601 UTC, "" = never).

Present once the feed has been fetched:
- `http_status` (0 = no answer)
- `consecutive_errors`
- `disabled` (gone for good after repeated 404/410)
- `check_interval_seconds`
- `next_check` (ISO)
- `quiet_polls`

## Push
New articles produce the event `{"event":"new_articles","count":N,"latest_id":ID,"after_id":A}`. Two ways to receive it:
- **Local socket.** Send `{"action":"watch","app_id":"x","after_id"?:N}`. The daemon answers `{"ok":true}` and keeps the
  connection open. Each event is one JSON line; an empty line is a heartbeat.
- **HTTP.** `GET /events` with the bearer token. Each event arrives as `event: new_articles`, with `id:` set to `latest_id` and the JSON in `data:`.
  The server honours `Last-Event-ID` and sends a heartbeat every 30 s.

A push is only a hint. Then call `articles`. Subscribing to a feed whose articles the store already holds (another
app reads it too) triggers the event as well.

## Pairing (remote client without a token)
1. `pair_request {app_id, client_name?}` returns `request_id`, `code` (4 digits, show it to the user) and `expires_in`.
2. A human allows the request on the daemon host (`feeddaemonctl`, or `feeddaemon pair allow <code>`).
3. Call `pair_poll {request_id}` until `state` is `approved`. The response then carries `token`.

`state` is also `pending` or `denied`. Over HTTP these two are the only actions that work without a token.

## Admin actions (local socket only, not for apps)
`get_config`, `set_config {retention_days}`, `create_token {app_id \| "*", interval_minutes}`, `revoke_token {app_id}`,
`pair_list`, `pair_answer {code, approve, interval_minutes}`.

A monitor token (`"*"`) may call `ping`, `get_config`, `status`, `list_feeds`, `refresh` and `check_feed`, choosing the app
with `app_id`.

## Capabilities
| name | meaning |
|---|---|
| `articles`, `ack` | pull delivery (see above) |
| `watch` | push on the local socket |
| `events` | push over HTTP SSE |
| `check_feed` | live diagnosis of a feed |
| `pairing` | `pair_request` / `pair_poll` |
| `log` | the `log` action |
| `file_sink` | Windows: `register {work_dir}` copies articles into the app's `feeds.db` |
| `notify_event` | Windows: `register {notify: true}` returns a kernel event to wait on |

## Windows daemon
Same envelope, codes and actions over the named pipe, with these differences:
- Not available: `watch`, `/events`, `check_feed` and pairing (no HTTP), and the admin token actions. `set_config` needs an elevated administrator.
- `register` also takes `work_dir`, `feeds_file`, `max_age_days` and `notify`:
  - **Without `work_dir`** the app pulls with `articles` / `ack` as on Linux. This is the way for new programs.
  - **With `work_dir`** (capability `file_sink`) the daemon also copies every new article into `<work_dir>\feeds.db`, or `matrix.db` for `echochamber`.
    That sink owns the `delivered` cursor, so `articles` never moves it for such an app.
- Push (capability `notify_event`): `register {notify: true}` returns `notify_event`, the name of a kernel event.
  Open it with `SYNCHRONIZE` and wait on it. It is signalled when new articles are waiting (pull app) or have been copied (file-sink app).
- `status` also returns `work_dir`, `authorized` (false = the app must register again after a reboot or logoff) and `running`.
- A daemon older than v1 answers `ping` without `api` and its errors carry no `code`.
