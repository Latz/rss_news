# Changelog - EchoChamber

Generated from the git history (`git log -- EchoChamber`), newest first; the hash is the commit.

## 2026-10-26
- Share one SQLite binding (common/sqlite) and one imgui copy: point EchoChamber, EntityMesh, NewsGist, DevFeed and InfoDrift at them `74bee09`
- EchoChamber: self-explanatory variable names (no behaviour change) `2222058`
- newsboard: autostart setting in the settings dialog, translations and template updated `343d0fc`

## 2026-10-25
- newsboard, Ambient, EchoChamber, EntityMesh, MidashiGawa, SignalGrid: build with --opt:speed instead of --opt:size `a07c0ee`

## 2026-10-13
- EchoChamber: split into common/Windows/Linux and add a GTK 4 Linux version `8a4cb0b`

## 2026-10-12
- Poll the daemon status for unacked 0 in test_worker_modes `6118421`
- Switch all tests to unittest2 `a1ace6d`

## 2026-10-11
- Update Ambient, EchoChamber, MidashiGawa, feeddaemon and newsboard `63ada18`
- Untrack stray images, compiled resource and his.txt; ignore them `eb89b63`
- Add remaining untracked files `d6e89d1`

## 2026-10-09
- EchoChamber: app icon (About window, window and exe icon), ABOUT.md `e71bc5e`

## 2026-10-08
- EchoChamber: Newsboard glass look (blur-behind, glass cards), G / Ctrl+wheel glass setting, feeddaemon link `9a12917`
- EchoChamber: Feeds tab in the settings window, AI usage next to the sort control `85f883b`
- EchoChamber: story list with sceptic/optimist comparison, hamburger menu, AI settings, AI story titles `2fec41e`
