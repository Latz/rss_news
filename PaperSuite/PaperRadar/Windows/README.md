# PaperRadar

Part of **PaperSuite** (see `../../README.md`): the keyboard program. Its sibling PaperDesk (`../../PaperDesk`) is the mouse program;
the two share source code in `../../common`, nothing else (own database, topics, feeds, daemon registration).

Scientific literature and patent monitor: a dense Direct2D grid (Bloomberg-terminal look, 40+ papers on a 1080p
screen) on top of the shared feed daemon. Pipeline: ingestion -> relevance scoring -> deterministic gist -> PDF vault.

**State: all 4 phases.** The program ingests real feeds (daemon or own fetch), scores and summarizes the papers,
stores them in its own SQLite database, searches them with FTS5 and downloads the PDFs of high-scoring papers into
the vault. `Enter` opens the PDF, `v` reveals it in Explorer, `a` opens the slide-up inspector.

| Phase | Content | State |
|---|---|---|
| 1 | Win32 + Direct2D/DirectWrite window, virtualized rows, vim navigation | done |
| 2 | `engine/scorer.nim`, `engine/summarizer.nim` | done |
| 3 | `db/paper_repo.nim` (WAL, FTS5, windows), `ingest.nim`, `engine/vault.nim`, `engine/downloader.nim`, `config.nim`, daemon link | done |
| 4 | Slide-up inspector (gist / full abstract), Enter (open PDF), v (reveal in Explorer) | done |

`t` switches the theme (auto = like Windows / light / dark, saved in `config.json`). `f` opens the feed manager, a second window in the look of the grid (`src/ui/feedswin.nim`, model `feedsmodel.nim`): `j/k` move, `space` on/off, `d d` delete
(the papers stay), `a` add by address (checked before it is accepted, Ctrl+V pastes), `q`/`Esc` close. Every change applies at once: database, `feeds.txt`, daemon, fetch.

## Build / run / test

    nim c -d:release -o:paperradar.exe src/paperradar.nim
    paperradar.exe                          # run
    paperradar.exe --selftest               # 800 sample papers: windowing, search, inspector, Enter/v, watched topics, help (shell calls only logged)
    paperradar.exe --shot out.bmp           # same + screenshot
    paperradar.exe --download-test 1706.03762   # fetch one arXiv PDF into a temp vault (network)
    nimble test                             # t_model (the shared modules are tested in ../../common: nimble test there)

## Data flow

    daemon feeds.db rows ──┐
                           ├─> ingest.nim ─> scorer ─> summarizer ─> paperradar.db (papers + FTS5) ─> grid
    own fetch (feedcore) ──┘                                              │
                                                                          └─> downloader ─> PaperVault\<year>\<category>\

* **Daemon:** app id `paperradar`, work dir `%APPDATA%\PaperRadar`, rows read from `feeds.db` after the position kept
  in the `meta` table. **No daemon** (or `"feedDaemon": "never"`): the program fetches `feeds.txt` itself. **Empty database** at
  start (first run, deleted database, or feeds the daemon already delivered to an earlier registration): one own fetch
  fills it, because the daemon only delivers what it has not delivered before.
* `%APPDATA%\PaperRadar\feeds.txt` lists the feeds (created with arXiv cs.SE/cs.PL/cs.CR/cs.DB examples; HAL, bioRxiv and PubMed
  lines are in it as comments, see "Feed sources").
* A paper is identified by arXiv id, else DOI, else HAL id, else guid/link/title; the same paper in two feeds or a new arXiv
  version merges (categories are united, empty fields never overwrite known ones, vault state is kept).
* What a daemon row carries is only title/url/guid/summary/content, so **authors are empty in daemon mode** unless the
  text has an "Authors:" line, and the category comes from the feed URL (`rss.arxiv.org/rss/cs.SE`). The own fetch also
  sees the feed's author and category elements (the paper's own categories then win over the feed's).

## Feed sources

Tested with PaperRadar's own parser (2026-10-17):

| Source | Feed | Notes |
|---|---|---|
| arXiv | `https://rss.arxiv.org/rss/<category>[+<category>]` | authors, categories, abstract; PDF derived |
| bioRxiv / medRxiv | `https://connect.biorxiv.org/biorxiv_xml.php?subject=<subject\|all>` (medRxiv: `connect.medrxiv.org/medrxiv_xml.php`) | RSS 1.0; the 30 newest items only; authors + abstract, no categories; PDF = article URL + `.full.pdf` |
| HAL | `https://api.archives-ouvertes.fr/search/?q=*:*&fq=language_s:de&fq=docType_s:UNDEFINED&rows=30&sort=submittedDate_tdate%20desc&wt=rss` (`wt=atom` works too) | the query is the feed; **German-language** preprints / working papers; authors yes, abstract only for about half of the items |

No usable feed found (or the page could not be fetched): OSF family (SocArXiv, PsyArXiv, ...), engrXiv, SSRN, Zenodo
(JSON API only), TechRxiv, ChemRxiv, Research Square, Preprints.org, SSOAR (bot protection), PsychArchives.

**HAL specifics.** Spaces in the query must be written `%20` (a feeds.txt line ends at the first space). Add
`&fq=domain_s:(0.info%20OR%200.spi)` for computer science / engineering; humanities papers carry the `info` tag too.
The feed has no PDF link: for `hal.science` and portal pages (`inria.hal.science`, ...) it is `<page URL>/document`
(checked on a `hal.science` and an `inria.hal.science` document). HAL titles start with `[hal-<id>]`, which is removed. The
paper's identity is the HAL id without the version, so `v1` and `v4` are one paper. The category column shows `hal.de`
(feed source and language filter), as HAL entries carry no subject category. The `language_s:de` filter also lets some
French titles through (multilingual documents).

## German-language papers

Scorer and gist know German: `defaultScoreConfig()` has German keywords (a term starting with `~` also matches inside
compound words: `~softwarearchitektur` finds "Softwarearchitekturen") and German institutions (Fraunhofer, Max Planck,
RWTH, Helmholtz); the summarizer has German cue phrases, abbreviations (z. B., d. h., bzw., Abb., vgl. ...) and does not
split after an ordinal date ("am 3. Mai 2024"). PaperRadar does not store a language; the category of HAL papers is the
only marker (`hal.de`).

## Keys

**`?` opens a key help in the window (German); any key or a click closes it.**
`j`/`k`, Down/Up move; `g`/`G`, Home/End first/last; PgUp/PgDn and Ctrl+D/U page; wheel scrolls, click selects.
`a` opens the inspector on the 3-sentence gist (PROBLEM / METHOD / RESULT), pressing it again toggles the full abstract; it follows
the selection, the wheel over it scrolls long abstracts, `Esc` closes it. `Enter` (or double click) opens the paper's PDF in the
default viewer; if it is not in the vault yet it is downloaded first and opened on arrival. `v` shows the file in Explorer
(no file: opens the paper's vault folder, else the vault). The database follows the disk: a PDF the user deleted makes the
paper pending again.
`/` search (FTS5 over title, authors, DOI, arXiv id; words match as prefixes, "10.1145/3600062" as a phrase; Enter keeps
the filter, Esc drops it), `c` cycles the category filter, `w`/`s`/`m`/`x` watch topics (see "Watched topics"), `Esc` clears
filters, `q` quits.

## Watched topics

PaperRadar can watch topics and tell you about new matches.

1. Search with `/` (for example `memory safety`), press `Enter`, then press **`s`**: the search becomes a topic (named like
   the search; an active category filter is saved with it).
2. Papers that arrive later and match get an **amber dot** before the title. The status bar shows
   `watch: 3 new (memory safety 2, fuzzing 1)`, the window title says `PaperRadar — 3 new in watched topics`, and the
   taskbar button flashes (only while the window is not in front).
3. **`w`** cycles the topic filter: all watched topics, each topic, off. `Esc` clears it together with the other filters.
4. The dot goes away when you look at the paper: it is opened in the inspector (`a`), or you press `Enter` or `v` on it. **`m`**
   marks everything the current view lists as seen.
5. To add a term to a topic: select it with `w`, search for the term, press `s`. A topic matches when **any** of its terms
   matches. **`x`** stops watching the selected topic (press twice within 5 s).

**Matching rule.** A term is a few words; it matches a paper when every word starts a word in the **title or abstract**
(case-insensitive, umlauts included, so `fuzz` finds "Fuzzing" and `speicher` finds "Speichersicherheit"). This is the
search box's prefix rule, but the search only looks at title, authors and ids, a topic also at the abstract. A saved
category filter must be among the paper's categories. Up to 30 topics.

Papers that are already stored when a topic is created (or a term is added) are matched too, but count as **seen**: they
are listed under `w`, they do not light up. Only papers that arrive afterwards produce dots, counters and flashing. Topics
and matches live in `paperradar.db` (tables `topics`, `watch`).

## Vault

`%USERPROFILE%\Documents\PaperVault\<year>\<category>\<arxivId|doi>_<title-slug>.pdf` (`vaultDir` in config.json
overrides the root). Everything from a feed that enters a path is reduced to `[A-Za-z0-9._-]`, reserved device names are
prefixed. A paper scoring >= `vaultThreshold` (default 50) is queued; one worker downloads sequentially with 3 s between
requests (arXiv's rule), accepts only HTTP 200 whose body starts with `%PDF-`, writes `<file>.part` and renames. Responses
over 16 MB are refused by the shared HTTP layer and count as failures. A failed paper is retried hourly, three times at most.

## Config (`%APPDATA%\PaperRadar\config.json`, all optional)

`intervalMin` 30, `feedDaemon` "auto"|"never", `vaultDir`, `autoDownload` true, `vaultThreshold` 50, `minScore` 0 (grid
hides papers below), `halfLifeDays` 14, `keepDays` 365 (older papers without a vault copy are pruned), and the weight maps
`keywords`, `categories`, `institutions` merged over the defaults (0 removes a term), e.g.
`{"keywords": {"fuzzing": 6, "quantum": 0, "zero knowledge": 4}, "categories": {"cs.CR": 5}}`.
Scores are recomputed at start and hourly (recency decays) and whenever config.json changes.

## Scoring (`engine/scorer.nim`)

0..100 = `100 * (1 - exp(-raw/25))`, raw = keyword weights (title hit x3, abstract hits `1 + ln n`) + category weight
(primary full, later ones half, `cs.*` wildcard) + institution matches + recency (max 4, half-life 14 d) + 0.5 for a
PDF link.

## Gist (`engine/summarizer.nim`)

Cleans markup and arXiv boilerplate, splits sentences abbreviation-safely (e.g., et al., Fig., initials, decimals),
then picks Result, Method and Problem sentences by cue phrases and position, output in reading order.

## Deviations from the spec

* The daemon delivers `matrix.db` only to the `echochamber` app and that database has no `papers` table. PaperRadar
  reads the generic `feeds.db` (like ReleaseRadar) and keeps its own `papers` table with the spec's columns plus
  `gist`, an identity `key` and a failure counter. Spec's `p.relevance_score >= ?` / limit / offset query is
  `PageQuery` + `loadPage`.
* Bindings for Direct2D/DirectWrite/COM are the small hand-written ones from ReleaseRadar (`src/ui/win32`), not winim's.

## Measured (RDP session, software rendering)

Idle CPU 0 ms over 30 s; working set 6-7 MB while running with the fetch thread (3 MB trimmed, 29 MB untrimmed); cold
first frame 94-150 ms (paint 30-65 ms: DirectWrite/D2D warm-up) - the < 30 ms target is **not** met here; scoring +
gist 91 us/paper, 800 papers into the database in ~230 ms; real arXiv fetch of two category feeds: 140 papers, authors
and PDF links present; real PDF download (2.2 MB) verified.

### Daemon mode (tested live against the running feed daemon, 2026-10-17)

App `paperradar` registered with a scratch work dir and two feeds; the daemon delivered 117 articles (all became papers,
categories from the feed URL, **no authors**), PaperRadar acked them (`acked_up_to == delivered_up_to`, `unacked 0`).
A restart read nothing twice (position kept in `meta`: 117 papers, `last_new 0`). With the app running, a feed added
through the daemon (`cs.LO`) arrived as 11 new papers (128 total), its category showed up in the filter, and the feed
list was adopted. Afterwards the app was unregistered again. Not exercised: the daemon disappearing while the app runs
(fallback to the built-in fetch).
