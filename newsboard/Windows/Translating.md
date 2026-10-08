# Translating Newsboard

You can translate Newsboard into your language **without touching the code and without building anything**. A translation is one text file in the standard gettext `.po` format. Newsboard ships with English (the source language) and German (`lang/de.po`, built into the program and a good example).

## 1. Quick start

1. **Copy the template.** Take `lang/newsboard.pot` and save a copy as `<code>.po`, with the code of your language: `fr.po`, `es.po`, `pt-BR.po`, `pl.po` …
2. **Fill in the header** (the first entry of the file, see section 3): at least `Language`, `X-Language-Name` and `Plural-Forms`.
3. **Translate the texts**: write your translation into each empty `msgstr ""`. A free editor such as [Poedit](https://poedit.net) makes this comfortable (it also checks placeholders and plural forms). A plain text editor with UTF-8 works as well.
4. **Try it.** Put the file into a folder named `lang` **next to `newsboard.exe`** (or into `%APPDATA%\newsboard\lang`), start Newsboard, open *Settings → Advanced settings → Appearance* and pick your language from the **Sprache / Language** list. With **Automatic**, Newsboard chooses it on its own whenever Windows uses your language.
5. **Send it in.** The `.po` file is all that is needed. If you like, translate the user guide (`Manual.md`) too.

You do not have to translate everything. A text without translation is shown in English, so a partial translation already works and can be completed later.

## 2. How a `.po` file looks

```po
#. Age of a story in the AI request; {0} = number
#: aiservice.nim
msgctxt "ai"
msgid "{0} min ago"
msgstr "il y a {0} min"

#: advanceddialog.nim
msgid "Re-rating started: {0} story."
msgid_plural "Re-rating started: {0} stories."
msgstr[0] "Réévaluation lancée : {0} article."
msgstr[1] "Réévaluation lancée : {0} articles."
```

| Line | Meaning |
|---|---|
| `msgid "…"` | The English original. **Never change it**; it is the key under which Newsboard finds your text. |
| `msgstr "…"` | Your translation. Empty = not translated yet (English is shown). |
| `msgid_plural` and `msgstr[0]`, `msgstr[1]` … | A text with a number: one line per plural form of your language (see the header). |
| `msgctxt "…"` | Tells where a short text is used, so the same English word can be translated differently. Keep it as it is. |
| `#. …` | A hint for you from the programmer. Read it. |
| `#: file` | Which source file uses the text. Only informational. |
| `#, fuzzy` | The translation is a guess. Newsboard ignores fuzzy entries until you remove the flag. |
| `# …` | Your own comments. |

Rules for the text itself:

- **Placeholders** `{0}`, `{1}` … are replaced by numbers or names when the program runs. Keep each one exactly once and move it wherever your grammar needs it: `"Found {0} of {1}"` may become `"{1} found in total, {0} new"`. In plural entries `{0}` is the number.
- **Keep spaces and punctuation that glue texts together**, and the line breaks `\n`. The debug report is aligned with spaces; keep the leading spaces if the English has them.
- **Quotes** inside a text are written `\"`; a backslash is `\\`; a line break is `\n`. A long text may be split over several quoted lines, which are joined without a separator.
- **Keep product and file names**: Newsboard, OpenAI, RSS, Atom, API, `feeds.json`, `settings.json`, `OPENAI_API_KEY`.
- **Use your language's typographic quotation marks**, but only characters your language's alphabet needs plus the usual punctuation (see section 8).

## 3. The header

The first entry (empty `msgid ""`) holds the settings of the file:

```po
msgid ""
msgstr ""
"Language: fr\n"
"X-Language-Name: Français\n"
"X-Decimal-Separator: ,\n"
"Content-Type: text/plain; charset=UTF-8\n"
"Plural-Forms: nplurals=2; plural=(n > 1);\n"
```

| Field | Meaning |
|---|---|
| `Language` | The language code, the same as the file name: `fr`, `pt-BR`, `zh-Hans` … Windows' language names are matched against it (see below). |
| `X-Language-Name` | The name of the language **in that language**, as shown in the language list ("Français", "Español", "Deutsch"). |
| `X-Decimal-Separator` | `.` or `,`, used in numbers such as "9.4k tokens". |
| `Content-Type` | Keep it, the file is UTF-8. |
| `Plural-Forms` | How many forms your language has and which one belongs to a number *n*. Copy the line for your language from the [gettext list](https://www.gnu.org/software/gettext/manual/html_node/Plural-forms.html) (English/German/Spanish: `nplurals=2; plural=(n != 1);`, French/Portuguese(BR): `nplurals=2; plural=(n > 1);`, Japanese/Chinese: `nplurals=1; plural=0;`, Russian and Polish have three forms). Newsboard understands these expressions. |

**Automatic mode.** Windows reports a language such as `de-AT` or `pt-BR`. Newsboard takes the file with exactly that code, otherwise the one with the same language part (`de-AT` → `de`, `pt-PT` → `pt-BR`), otherwise English. So `pt-BR.po` serves Portuguese users, and a plain `fr.po` serves every French Windows.

## 4. What the texts are

About 180 entries. The most important groups:

| Group | What it is | Tips |
|---|---|---|
| Main window | Menu, status bar, "Breaking", "{0} sources", tab "All" | Short. The tab bar has room for 8 tabs, so keep "All" short. |
| Settings dialogs | Labels, buttons, hints, status messages | Fixed widths, see below. |
| Debug report | Technical lines | Less important; keep the alignment. |
| Times | "{0} min ago", "yesterday", "MMM d" | See section 6. |
| AI prompts | Long texts and labels with the context `ai` | See section 5. |

### Space is limited

Dialogs use fixed pixel sizes. A text much longer than the English original may be cut off or overlap the next control. Tight places: the buttons *Test connection* (150 px), *Add* (120 px), *Advanced settings…* (210 px), *OK* (84 px), *Cancel* (90 px), *Re-rate all stories* (240 px), *Clear click history* (190 px), *Reset learned topics* (230 px); the label column left of the input fields (130 px, 150 px in the advanced window); hint lines under a field (two lines fit, a third overlaps the next control); the status bar (the left part gets 55 % of the width). Tabs, pills and badges in the main window grow with their text. Shorten a text rather than hoping it fits, and check it on screen (section 7).

## 5. The AI prompts

The AI answers in the language of the prompt. This decides the language of **category names, one-line summaries, neutral headlines, the "Why" sentences and the learned topics**. If you do not translate the prompts, the AI keeps answering in English, which is a perfectly working fallback.

To get answers in your language, translate these entries:

1. **The long entries** (system prompt in three pieces, calibration examples, topic prompt). Easiest and safest: **copy the English text completely into `msgstr`** and change only the language instructions inside it: "1-2 English words" → "1-2 French words", "one English sentence" → "une phrase en français", "neutral English headline" … Instructions in English work fine with any answer language, and you keep the structure. For the calibration examples write five realistic headlines in your language with the same scores (10, 7, 5, 3, 1).
2. **The short labels** with context `ai` ("Categories", "Preferred", "Time", "New", "Monday" … and the age words "{0} min ago", "unknown"). They are part of the request, so keep them short and plain.

Do not change: the JSON examples and field letters (`i c s u r h t k w`), the content types `breaking analysis roundup sponsored standard`, the numbers (score bands, character limits), and the word **Sonstiges** in the category rule (the program stores that name for "nothing fits"; the reader sees it translated as "Other"/"Sonstiges" through the normal entry). A careless translation changes how the AI rates, so check the result (section 7). The system prompt is the same for every request, which lets the AI service cache it: do not put anything into it that changes from request to request.

## 6. Dates, numbers and the little formats

- **"MMM d"** (the date of stories older than two days) and **"MMM d HH:mm:ss"** (debug report) are **date patterns**, not words. Write the pattern your country uses: `dd.MM.` or `d MMM`. Letters: `d` day (`dd` two digits), `M` month number (`MM` two digits), `yyyy` year, `HH` hour, `mm` minute, `ss` second. `MMM` and `MMMM` give **English** month names whatever the language, so use the numeric form unless English month names are acceptable.
- **Numbers**: only the decimal separator is configurable (header field above); thousands separators are not used.
- **Times** like "5 min ago" are ordinary entries: `{0} min ago`, `{0} h ago`.

## 7. Testing a translation

1. Put the file into the `lang` folder and restart Newsboard (the files are read at start).
2. Choose the language in *Advanced settings → Appearance*. The main window switches at once while the dialog is open.
3. Look at **every screen**: main window with hero, rows and tabs, the hover tooltip of a row, the ▲ tooltip, the status bar, the right-click menu, the three tabs of the settings window (also the "Test connection" result and the message for a feed that cannot be added), the three tabs of the advanced settings (also the messages after *Re-rate*, *Clear*, *Reset*) and the Debug window.
4. Look for: cut-off or overlapping texts, boxes instead of letters, wrong spacing around numbers, words still in English.
5. Switch Windows to your language (or just trust the matching rules of section 3) and check that **Automatic** picks your file.
6. With an API key: *Re-rate all stories*, then check that categories, summaries and headlines come in your language, that no "Sonstiges" tab appears and that the status bar shows no AI error.

## 8. Characters and fonts

Both the main window and the dialogs draw any character the Windows fonts can show: Latin including all accented letters, Greek, Cyrillic, Vietnamese, and Chinese, Japanese and Korean (the dialogs use Segoe UI with Microsoft YaHei, Malgun Gothic and Yu Gothic as fall-backs, loaded only when a text needs them). Two limits remain:

- **Chinese and Japanese share the same kanji.** Their shapes differ slightly between the two languages. Newsboard takes the Chinese ones first (Microsoft YaHei), so a Japanese text shows Chinese-style kanji forms. That is readable, but a native Japanese reader may notice.
- **Right-to-left languages** (Arabic, Hebrew) and scripts with complex shaping (Thai, Hindi and other Indic scripts) are not supported: the letters would appear in the wrong order or unjoined.

## 9. Keeping a translation up to date

When the program changes, the maintainer regenerates the template (`nim r tools/mkpot.nim`, which scans all `tr`, `trf`, `trn` and `trc` calls in `src`). To bring your file up to date, let Poedit do *Catalog → Update from POT file*, or use `msgmerge --update fr.po newsboard.pot`. New texts appear untranslated (English is shown until you translate them), removed ones are marked obsolete.

## 10. For developers

- **Texts in code** are English and written in place: `tr("Settings…")`, `trf("Found {0} of {1}", found, total)`, `trn("{0} story", "{0} stories", count)`, `trc("ai", "Time")` (`src/newsboard/i18n.nim`). The text must be a **string literal** (several literals may be joined with `&`), so the tool can find it. Never build a sentence from pieces: translators need the whole sentence with placeholders.
- **After changing a text**, run `nim r tools/mkpot.nim` and update `lang/de.po`. The tests (`tests/test_core.nim`, suite "translation files") fail when the template is out of date, when a text has no German translation, or when `de.po` still has a text that no longer exists.
- **Worker threads must not call `tr`.** The AI request gets its texts as a plain value (`aiservice.PromptTexts`, built on the main thread by `promptTexts()`).
- **Stored data stays language-neutral**: `AllTab` ("Alle") is the id of the first tab and `FallbackCategory` ("Sonstiges") the stored fallback category; only the display (`allTabLabel()`, `displayCategory()`) is translated.
- **Shipping a language inside the exe** (so users need no file): add the file to `lang/` and one line to `BuiltInLanguages` in `i18n.nim`. A file in a `lang` folder with the same code replaces the built-in one.
- **Texts that depend on the feeds, not on the interface:** `dedup.nim` (stopwords) and `junk.nim` (advertisement and paywall markers) describe the language of the *feeds*. For readers of feeds in your language, extend these lists; it improves duplicate detection and removes advertisements. `DefaultExcludedTerms` in `config.nim` is the preset exclusion list. All three are optional and independent of the interface translation.
