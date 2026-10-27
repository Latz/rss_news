# Changelog - Ambient

Generated from the git history (`git log -- Ambient`), newest first; the hash is the commit.

## 2026-10-26
- Ambient: self-explanatory variable names (no behaviour change) `b881118`

## 2026-10-25
- newsboard, Ambient, EchoChamber, EntityMesh, MidashiGawa, SignalGrid: build with --opt:speed instead of --opt:size `a07c0ee`
- Ambient (Linux): own fetching through feedcore's fetchAllAsync (OwnFetch), like the Windows version `75853fb`

## 2026-10-24
- Ambient: settings window on Windows (intervals, theme, feeddaemon, feed list in glancenews.conf) and shown headlines kept across restarts in glancenews.seen (Windows and Linux; Linux unbuilt), with tests `f7c0abb`

## 2026-10-19
- Ambient Linux: settings window (rotation and fetch interval, theme, feeddaemon, feed list) saved in glancenews.conf, with tests `f55c49e`

## 2026-10-14
- Ambient (Windows): own fetching through feedcore/fetcher `046f1ed`
- Ambient: feedcore-fetcher based own fetching in common/feeds.nim `698c608`

## 2026-10-13
- Ambient: share the layout logic in common/layout.nim and extend the tests `b83909d`
- Ambient: follow the system light/dark theme, read daemon articles from the feedlink event on Linux, fix Windows search path `6396457`
- Ambient Linux: fixed-geometry compositing window so expanding upwards does not jitter `4ad6f36`
- Ambient: two-line headline, expand upwards near the bottom edge, X11 position/pin on Linux `5fb6a2a`
- Ambient: split into common/Windows/Linux and add a GTK 4 Linux version `132cf2d`
- Fetch and parse through feedcore in all programs when the feeddaemon is not used `16731f0`

## 2026-10-12
- Switch all tests to unittest2 `a1ace6d`

## 2026-10-11
- Update Ambient, EchoChamber, MidashiGawa, feeddaemon and newsboard `63ada18`
- Add remaining untracked files `d6e89d1`

## 2026-10-05
- Add GlanceNews: ambient single-headline RSS widget for Windows `eadf64b`
