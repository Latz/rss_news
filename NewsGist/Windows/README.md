# NewsGist

News articles with a compression slider from 100% (full text) down to 10% (the gist). Pure deterministic extractive
summarisation in Nim: no model, no API. The same article always gives the same result. Win32 + Direct2D/DirectWrite.

    build-release.bat        # newsgist.exe (gcc, -d:danger, static)
    nimble test              # engine + slider tests (they also run on Linux)

## Where the text comes from

The article list is read from EchoChamber's `matrix.db` (`%APPDATA%\echochamber\matrix.db`, read only; `NEWSGIST_MATRIX`
points elsewhere). That database keeps only about 1200 bytes per article, too little to summarise, so on selecting an
article the page is fetched in the background (feedcore + WinHTTP), reduced to its body paragraphs and cached in
`%APPDATA%\newsgist\cache.db` (`NEWSGIST_CACHE`). Until it arrives the stored excerpt is shown. Pages that block
programs (HTTP 403) or show only a teaser (paywalls, under 400 characters of text) keep the stored excerpt, and the
header line says "full text unavailable".

## Slider

Drag the track, click it, use the wheel over the bar, or the keys: Left/Right ±5%, PgUp/PgDn ±20%, Home 100%, End 10%.
Up/Down or a click selects another article, the wheel over the text scrolls, F5 reloads the list. Moving right
compresses more; the tick marks 30%, below which clauses are stripped.

## How it works (`../common/src/newsgist`)

1. `tokenizer`: sentence splitter for German and English. A sentence ends at `. ! ?` plus whitespace plus a capital,
   digit or opening quote, except after abbreviations (z.B., u.a., Dr., Mr., Abb., ...), initials, decimals and
   ordinals ("3. Mai"). A blank line always ends a sentence.
2. `scorer`: for each sentence, the sum of the article-wide frequencies of its content words (German and English stop
   words ignored) × 1.5 in the first 20% of the sentences × (1 + the share of the article title's content words the sentence
   contains) × a length penalty (under 4 words 0.3, over 45 words
   decaying). **Deviation from the plain sum:** the sum is divided by the square root of the sentence's word count,
   otherwise long sentences win by size alone. The analysis runs once per article; the slider only picks the top
   `round(n × ratio)` sentences (at least one) and restores their original order.
3. `pruner`, at 30% and below: drops comma-delimited subordinate and attribution clauses (obwohl, während, nachdem,
   *wie die Redaktion erfuhr*, *wie am Freitag bekannt wurde*, laut Berichten, although, while, ...). This is a rule
   list, not a parser; it keeps the sentence unchanged when fewer than 3 words would remain.
4. `htmltext`: page to paragraph text (drops script/nav/footer, prefers `<article>`, decodes entities).

At 10% a short article gives one sentence; a long article keeps 10% of its sentences (a 40-sentence article: 4).

## Measured (Linux, -d:danger, 5,900-word synthetic article)

`analyze` 1.7 ms once per article (a typical 800-word article is well below 1 ms), slider move without pruning
1-50 µs, with pruning about 1 ms. The memory of the Windows process has not been measured (Direct2D and DirectWrite
alone map more than 15 MB).

`common/tests/bench.nim` repeats these figures and prints gists of the first rows of the real `matrix.db`.
