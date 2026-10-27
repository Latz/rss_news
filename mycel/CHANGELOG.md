# Changelog - mycel

Generated from the git history (`git log -- mycel`), newest first; the hash is the commit.

## 2026-10-26
- Fix stale tests: InfoDrift test_gpu/test_ticker follow the current API, mycel tests build with -d:normalRot `129495f`
- mycel: self-explanatory variable names (no behaviour change; t_aging fails the same way before and after) `bde734a`

## 2026-10-19
- NewsGist: new program (Windows UI, shared engine with tokenizer, scorer, pruner and tests); mycel: keep mycel.conf (API key) out of git `d0741ee`

## 2026-10-14
- Myzel-Reader: own fetching through feedcore/fetcher `5da4de1`

## 2026-10-13
- Commit pending work: SignalGrid nodejs/Windows updates, feedcore OPML tools, feeddaemonctl, mycel notes and aging `3be5950`

## 2026-10-12
- Switch all tests to unittest2 `a1ace6d`
- Add debug log panel opened from the settings `4417c39`
- Fit the whole cluster on fruit body click `00b362c`
- Use an inverted word index in similarLinks `7eaccbb`
- Parallelize graph build and layout, move search layout off the UI thread `77428e9`
- Make the title bar opaque `2f0f136`
- Declutter the graph, soften focus dim, fix caption buttons `57e6841`
- Glass look with borderless rounded window, own caption buttons, feed count from list `2c9eddd`
- Keep known nodes fixed on updates, zoom in on node click, hide debug overlay `fbc58fd`
- Show first graph quickly, count new articles of the last hour `a967398`
- Add 17 section feeds of the big papers and drop same-link duplicates `97b720b`
- Add 13 nationwide German newspaper feeds `245cf7e`
- Show notices in a neutral toast and keep red for errors `b5cd21a`
- Add feeddaemon mode and external daemon fields to the settings panel `50a69be`
- Support an external feeddaemon over HTTP `3ffc931`
- Draw a dark halo behind labels and shorten the feed source in the status line `2305ddf`
- Connect Myzel-Reader to the feeddaemon and feedcore `d4e133a`
- Add Myzel-Reader with character 4-gram similarity and series/roundup handling `bb0752f`
