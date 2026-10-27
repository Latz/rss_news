# Changelog - ReleaseRadar

Generated from the git history (`git log -- ReleaseRadar`), newest first; the hash is the commit.

## 2026-10-26
- ReleaseRadar: self-explanatory variable names (no behaviour change) `777a33a`

## 2026-10-25
- ReleaseRadar: own fetch through feedcore's fetchAllAsync (parallel workers, conditional GET, unchanged bodies not parsed) `93d5708`

## 2026-10-21
- ReleaseRadar: 15 more default release feeds (languages, editors, tools, Linux, llama.cpp/ollama), test expects 18 `b15619c`

## 2026-10-19
- ReleaseRadar: own fetch is the default (feedDaemon never): the daemon's 30-60 day retention loses releases of slow projects `47a939a`

## 2026-10-16
- ReleaseRadar: tray release/changelog monitor (Nim, Direct2D drawer, feed daemon + own fetch, SECURITY/BREAKING/FEATURE/BUGFIX tagging) `88a43b3`
