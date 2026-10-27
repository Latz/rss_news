# Changelog - InfoDrift

Generated from the git history (`git log -- InfoDrift`), newest first; the hash is the commit.

## 2026-10-26
- Share one SQLite binding (common/sqlite) and one imgui copy: point EchoChamber, EntityMesh, NewsGist, DevFeed and InfoDrift at them `74bee09`
- Fix stale tests: InfoDrift test_gpu/test_ticker follow the current API, mycel tests build with -d:normalRot `129495f`
- InfoDrift: self-explanatory variable names (no behaviour change) `d6ea460`
- newsboard: autostart setting in the settings dialog, translations and template updated `343d0fc`
- InfoDrift settings: smaller dialog font (15/13), higher text contrast, smaller checkboxes `9bbd687`

## 2026-10-25
- InfoDrift: ignore compiled binaries `52d8344`
- InfoDrift: add to the monorepo (Wayland and Windows), build with --opt:speed `1f137c4`
