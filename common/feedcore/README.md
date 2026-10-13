# feedcore

Shared RSS/Atom/JSON Feed loader for MidashiGawa (Windows, Wayland) and Newsboard.

| Module | Role |
|---|---|
| `types` | `FeedItem`, `FeedState`, `FeedResult` |
| `identity` | de-dup keys (`headlineKey` for any article type, `contentKey`, `itemKey`) |
| `parser` | one-call `parseFeed(raw, contentType, keepHtml = false)`: charset + parse, no network. `FeedItem.author` is always filled; `keepHtml = true` also fills `FeedItem.html` with the raw markup of the full content (for programs that render Markdown/rich text) |
| `feedparse`, `feedbody`, `jsonfeed` | RSS 2.0/1.0/Atom (also 0.3) and JSON Feed 1/1.1 parsing, dates, XML repair, editorial order, lead images, diagnosis of non-feed responses |
| `htmlsanitize` | tags to plain text, image URL helpers, `findPageImage` |
| `fetchschedule` | pure backoff/due/merge logic |
| `compression`, `charset` | gzip/deflate/brotli, charset detection and transcoding |
| `http` | transport: a program-provided `winhttp_backend` (rss_news/common/Windows/winhttp) on Windows, `stdhttp_backend` elsewhere (Wayland ships one on std/httpclient, needs `-d:ssl`) |
| `jsonfields` | tolerant, clamping readers for JSON object fields (`intField`, `strField`, ...) |
| `atomicwrite` | crash-safe `writeFileAtomic` |
| `appdata` | `appDataDir(app)` / `appDataFile(app, name)` in the user's config dir |
| `seenstore` | load/save/trim the "already seen" history (key -> unix time first seen), array format migrated |
| `statestore` | load/save/prune `FeedState` JSON (reads old Newsboard short keys too) |
| `fetcher` | threaded orchestrator: `fetchAllAsync`, `pollResults`, `checkFeed` |

Apps convert `FeedItem` to their own article type at the fetch boundary
(see each app's `fetcher.nim`) and pass a `NotifyProc` (e.g. `PostMessageW`
to their window) or just poll `pollResults()` on a timer.

Consumers find the package through `--path:"../../../common/feedcore/src"`
(`*.nim.cfg`). Tests: `nimble test` in this directory.

## What is not in here
feedcore holds what MidashiGawa and Newsboard share. Code shared only by the
two MidashiGawa programs (std/times seen-store view, ticker layout, model,
age settings) is in `MidashiGawa/common` (`midashigawa_common`); the
std/httpclient transport used only by the Wayland version lives in
`MidashiGawa/Wayland/src/desktopticker/stdhttp_backend.nim`.
