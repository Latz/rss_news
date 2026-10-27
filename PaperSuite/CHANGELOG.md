# Changelog - PaperSuite

Generated from the git history (`git log -- PaperSuite`), newest first; the hash is the commit.

## 2026-10-26
- PaperSuite: self-explanatory variable names (no behaviour change) `61196f8`

## 2026-10-25
- PaperSuite: own fetch of the RSS/Atom feeds through feedcore's fetchAllAsync (parallel workers, conditional GET, unchanged bodies not parsed) `19aabcf`
- PaperSuite: feeds added to feeds.txt while the program was closed are no longer switched off in daemon mode (the daemon only takes the program's list when it holds none); they stay on and the daemon gets the full list, with a test `ef1773b`
- PaperDesk: watched topics get their own dialog (name, keywords one per line, subject), opened by ★ Beobachten (search prefilled, chosen topic is edited), a "+ Neues Thema" sidebar row and a double click on a topic; keywords can be added and removed, matches are worked out again (unseen hits that still match stay unseen), with tests `839fe35`

## 2026-10-18
- PaperSuite: sites.md: publisher feeds checked and added `0600e42`
- OpenAlex: the rest between requests grows with the number of OpenAlex feeds (free budget), README `6daf88b`
- PaperSuite README: how to get and set the OpenAlex API key `841bc5b`
- PaperSuite: OpenAlex searches as feeds (JSON API, own fetch every 6 h, DOI identity, optional key) `5b03fdc`
- PaperSuite: sites.md: more feeds checked and added `a074ae3`
- PaperSuite: sites.md: open data feeds checked `1756e7f`
- Theme: the title bar follows a theme switch (frame recalculation and caption redraw) `5d4baf6`
- PaperSuite: sites.md: computer science feeds checked `68c7d07`
- PaperSuite: environment and climate feeds (checked), PDF links for all PLOS journals, sites.md `92fdbe7`
- PaperRadar: Ctrl+S in the search box watches the search as a topic; status bar explains Enter / Esc / Ctrl+S and s `09b5ecb`
- PaperRadar, PaperDesk: light theme, auto-detects the Windows app colours, manual switch `953c020`
- PaperRadar, PaperDesk: dark title bar (DWM dark mode) for the main and feed windows `58bfeab`
- PaperRadar: own feed manager window in the look of the grid (f), shared applyFeedRows in host `f041011`

## 2026-10-17
- PaperRadar: f feeds in the status-bar hints, real feed dialog in the --shot self test `5e39ed8`
- PaperSuite: feed editor (glassui) in PaperRadar (f) and PaperDesk (Feeds chip) `1ff0ed9`
- PaperSuite: eLife and Copernicus feeds with DOI-derived PDF links `4926e34`
- PaperSuite: PLOS ONE and Frontiers feeds (PDF from the DOI), sites.md updated `07ff043`
- PaperSuite: PaperRadar and PaperDesk (mouse) as separate programs on shared common source `f261d18`
