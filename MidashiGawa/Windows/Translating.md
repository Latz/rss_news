# Translating Midashigawa

Midashigawa can be translated into any language **without touching the code and without building anything**. A translation is one text file in the standard gettext `.po` format. The program ships with English (the source language) and German (`lang/de.po`, built into the exe, and a good example).

## 1. Quick start

1. **Copy the template.** Take `lang/midashigawa.pot` and save a copy as `<code>.po` with the code of your language: `fr.po`, `es.po`, `pt-BR.po` …
2. **Fill in the header** (the first entry): at least `Language`, `X-Language-Name` (the name of the language in itself, shown in the list) and `Plural-Forms`.
3. **Translate**: write your text into each empty `msgstr ""`. [Poedit](https://poedit.net) makes this comfortable; a plain UTF-8 text editor works too.
4. **Try it.** Put the file into a folder `lang` **next to `midashigawa.exe`** (or into `%APPDATA%\midashigawa\lang`), restart Midashigawa, open *Settings → Advanced… → System & Integration* and pick the language in the **Language** list. **Automatic** follows the Windows display language.

A text without translation is shown in English, so a partial translation already works. A file with the code of a built-in language (`de.po`) replaces the built-in one.

## 2. Format

```po
msgid "{0} feed imported"
msgid_plural "{0} feeds imported"
msgstr[0] "{0} Feed importiert"
msgstr[1] "{0} Feeds importiert"
```

* `msgid` is the English original and the lookup key. **Never change it.**
* `{0}`, `{1}` … are placeholders. Keep them; the order may change in your translation.
* `msgid_plural` / `msgstr[N]`: texts with a number; one line per plural form of your language (see `Plural-Forms` in the header).
* `#, fuzzy` entries and empty `msgstr` are ignored (English is shown).
* `&&` in dialog texts is a literal `&` on screen — keep it.

## 3. For developers

* In code: `tr("Text")`, `trf("Found {0} of {1}", a, b)`, `trn("{0} feed", "{0} feeds", n)`, `trc("context", "Text")` from `src/midashigawa/i18n.nim`. The text must be a **string literal** so that the extractor finds it.
* The state is for the **main thread only**. The ticker's render thread gets its texts as values (`TickerState.textNoFeeds` …, set by `applyLanguageTexts` in `midashigawa.nim`).
* Stored data stays English (`FeedConfig.lastStatus`); it is translated only for display (`displayStatus`).
* After adding or changing a text run `nim r tools/mkpot.nim` (or `nimble pot`) to regenerate `lang/midashigawa.pot`, then add the German text to `lang/de.po`. `nim r tools/mkpot.nim --check` only verifies the template; `tests/test_i18n.nim` checks that the template is current and that German has no gaps and no leftovers.
* Use Poedit's *Update from POT* or `msgmerge` to bring other language files up to date.
