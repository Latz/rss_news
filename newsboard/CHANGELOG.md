# Changelog

Newsboard, newest first. Built from the git history (`git log -- newsboard`); the hash is the commit. Pure refactors and
test-only commits are summarised in one line per period.

## 2026-12-05
- Status line no longer shows the built-in fetching message twice when the feed daemon is not usable at start.

## 2026-10-28
- **Tray button** between the settings and close icons minimizes the window to the notification area; left click restores it, right click offers Open / Quit (Windows). `5433071`

## 2026-10-27
- **Resizable window**: drag the edges; the number of headlines follows the window height (more rows when tall, rows of at most 32 px, fewer when short). `f7aa229`
- Windows README with screenshot and a demo-feed script (`Windows/docs/demo`) for screenshots. `76cbc35`, `f7aa229`
- The hero headline drops to a smaller font when it does not fit its box. `daf0adf`

## 2026-10-26
- Autostart setting in the settings dialog; translations and template updated. `343d0fc`
- Network card, feed health, per-feed refresh interval and weight, local summary, smaller checkboxes. `aaa4542`
- Internal: self-explanatory variable names (no behaviour change) `bd113c1`; more tests (salvageItems, unwrapJson, parseUsage, sourceCodes, plausiblySameStory, eventlog) `3cb03de`.

## 2026-10-25
- Release builds use `--opt:speed` instead of `--opt:size`. `a07c0ee`

## 2026-10-24
- Rows glide to their new slot and new stories fade in when articles arrive (Windows and Linux). `a075d49`
- A manual refresh looks for the feeddaemon again right away instead of at the next 5-minute ping. `90fada6`

## 2026-10-22
- Crossfade when switching category tabs. `53469ec`
- Ctrl + mouse wheel changes the window opacity. `6752499`
- Internal: `nim check` findings fixed `20860ed`; tests for crossfade and opacity `da3809d`.

## 2026-10-21
- Author pages: byline in the hero card; the context menu opens a tab with every article of that person. `55a0b98`
- Fix: no long UI stalls when many new articles arrive at start; a burst of daemon deliveries gets one finishing pass. `9205ed8`, `3753ac9`, `c6ee328`

## 2026-10-20
- Internal: redundant `common/src/newsboard` folder dropped, large modules split. `b01d6be`

## 2026-10-19
- Dialogs use the shared glass UI (glass, dialog, imgui, settings frame, feed editor); dialog colours follow the reader's theme. `f2669ae`

## 2026-10-13
- Split into `common/`, `Windows/` and `Linux/`; new GTK 4 Linux version. `28fe446`
- Linux follows the desktop colour scheme; GTK sources that an ignore rule had hidden added. `827bb0d`

## 2026-10-12
- Fix: UI freeze on large imports (indexed near-duplicate lookup in `mergeNew`); long-press window drag; staged start-up paint; stopwords file. `bfc2099`
- A long press that did not move the window opens the link; the article opens before the click re-ranks the board. `7758726`, `63d6653`
- Repeated stories are hidden within a tab (`6973e23`); text measuring is memoized (`910c78c`).
- Internal: click flow moved into `layout.activateArticle` and tested `2a7a56b`; all tests on unittest2 `a1ace6d`.

## 2026-10-09
- Reworded headlines of one event are grouped into a single story. `266795b`
- AI prompts are always English; only the answer language follows the interface. `0b6f328`

## 2026-10-08
- Feeddaemon support: daemon feed source (`8efff6e`), settings tab and an external daemon over HTTP (`bd88afd`), offered next to a local one (`3f00a17`).
- Token show/hide button; TLS certificate errors can be ignored for the external daemon. `d157a1f`
- Connects to servers that ask for a client certificate; coloured result for the connection test. `86f627d`

## 2026-10-05
- Newsboard switched to the shared libraries (`feedcore`, `gpu`, `winhttp`, `winsys` moved to `common/`). `494c30c`, `3628a1e`, `5ca3f04`
- Initial import of the MidashiGawa and Newsboard histories. `05c8a91`
