# Changelog - MidashiGawa

Generated from the git history (`git log -- MidashiGawa`), newest first; the hash is the commit.

## 2026-10-26
- MidashiGawa: self-explanatory variable names (no behaviour change) `03d9546`

## 2026-10-25
- feedcore: self-explanatory variable names (no behaviour change) `11d9db4`
- newsboard, Ambient, EchoChamber, EntityMesh, MidashiGawa, SignalGrid: build with --opt:speed instead of --opt:size `a07c0ee`

## 2026-10-13
- Fetch and parse through feedcore in all programs when the feeddaemon is not used `16731f0`

## 2026-10-12
- Switch all tests to unittest2 `a1ace6d`
- Fix cross-thread frees of memory owned by exited threads `2d03b30`
- Make the feed fetcher gentler: server hints, size cap, redirects, jitter `ef48c80`

## 2026-10-11
- Add .gitattributes and normalise line endings to LF `702a7cc`
- Update Ambient, EchoChamber, MidashiGawa, feeddaemon and newsboard `63ada18`
- Untrack stray images, compiled resource and his.txt; ignore them `eb89b63`
- Add remaining untracked files `d6e89d1`

## 2026-10-07
- MidashiGawa: gettext translation (English source, German built in) `8e47cfa`

## 2026-10-05
- Move Windows/{gpu,winhttp,winsys} to common/Windows `5ca3f04`
- Move feedcore to common/feedcore `3628a1e`
- Switch MidashiGawa for Windows to the shared libraries `37c2b10`
- Add the shared libraries and the Wayland version, one repository `24cad58`
- Import the MidashiGawa and Newsboard histories `05c8a91`
