# Newsboard – User Guide

*Newsboard comes with English and German and can be translated into other languages. This guide shows the English labels. The language follows Windows by default and can be changed at any time (see [Language](#language)).*

## 1. The basic idea

Newsboard is a **calm news board** for the Windows desktop. It is not an inbox full of unread items, and there is nothing to scroll. At a glance you see:

- one **main story** at the top (the most important news of the last hours),
- **5 to 7 compact rows** below it with further important stories,
- **category tabs** along the top ("All", "Energy", "Politics" …) for filtering by topic.

Newsboard collects stories from the **RSS/Atom feeds** of your favourite sites (Tagesschau, heise, Spiegel …). An optional **AI** does three jobs:

1. It **rates every story** by importance (1 to 10), so the important ones come first.
2. It **assigns each story to a topic**. The category tabs are built from these topics.
3. It **notices when several sources report the same event** and then shows the story once, with all its sources.

Without the AI, Newsboard still works. It sorts on its own: How many independent sources cover this? How fresh is it? What did you click before? The ranking is coarser, but useful.

Newsboard also **learns your taste**. What you click or mark with "Save – more like this" ranks a little higher in future. What you hide shows up less often.

---

## 2. How it works

### Getting started

1. Start Newsboard. Six example feeds are already set up.
2. Click the **settings icon** at the top of the window (or right-click → "Settings…").
3. On the **Feeds** tab, add your own feeds or untick the ones you don't want.
4. On the **AI & rating** tab, enter the **API key** of your AI provider and press "Test connection".
5. Save with **OK**. The feeds are fetched right away.

Without an API key, Newsboard runs in "AI off – local ranking" mode, shown in the status bar.

### The window

| Area | What you see |
|---|---|
| **Tab bar** (top) | "All" and the categories; on the right the settings icon and the close cross. An empty spot on the bar drags the window. |
| **Main story** | Source, age, headline, text excerpt, a picture if available, and the importance. |
| **Rows** | Source, headline and age of the other stories. |
| **Status bar** (bottom) | Number of stories, last refresh, AI state, and where the articles come from (built-in fetching or the feed daemon). It also drags the window. |

Resize the window by dragging its edges. Position and size are remembered. The **cross** at the top right quits Newsboard.

### Using it

- **Click the main story or a row** to open the article in your browser.
- **Rest the mouse on a row** for a moment to see a preview with the sources, a short text and, if available, a picture.
- **"N sources"** on the main story unfolds the other sources of the same story. Click a source to open its article.
- **Click a tab** to show only stories of that category.
- **Right-click** opens the menu. Over a story it also offers "Save – more like this" and "Hide – less like this".

### What the signs mean

| Sign | Meaning |
|---|---|
| ●●●●●●●●●○ and the thin bar along the top edge of the main story | Importance from 1 to 10 (here 9). From 8 on, both turn orange. |
| **Breaking** (orange pill or bar) | Highest importance (10). |
| **N sources** | Several independent publishers cover it. |
| **▲** | The story has become clearly more important in the last few hours. Hover over it for the numbers ("Rising: relevance up from 5 to 7 (for about 2 h)."). |
| **Why: …** | The AI's reason for the rating (only if you have enabled it). |

### How a story gets to the top

1. Newsboard fetches the feeds regularly (default: every 10 minutes) or immediately on request ("Refresh now").
2. **Duplicates and ads** are filtered out, including agency copies of the same text and "Anzeige" (advertisement) items.
3. Only the **new** stories are sent to the AI, together in one request. Stories that were already rated are not sent again.
4. The rating is adjusted over time. Fresh stories (under 6 hours) get a bonus. Stories older than 24 hours lose points. Coverage by several sources raises the rating slightly. Your "preferred" and "show less often" topics also have an effect.
5. The story with the highest rating becomes the **main story**. It stays for at least 3 hours, so the display does not keep changing. Only a story with the top rating of 10 that outscores the current one replaces it sooner.
6. For the rows below: at similar importance, the topic that is not yet on screen wins. You get variety instead of the same topic five times.

### How the category tabs come about

You do not have to maintain the tabs. They are **put together anew after every fetch**:

1. **Your preferred categories** (Settings → Categories) always come first.
2. Next come the **topics the AI found in the last 48 hours**. A new tab needs at least 2 articles.
3. There are **at most 8 tabs** besides "All".
4. The **order stays stable**, so the bar does not jump around. A tab disappears only when no story has been added to it for 48 hours.
5. "Other" (everything that fits nowhere; stored internally as "Sonstiges") never gets a tab.

Without the AI there is only "All" and your preferred categories.

### How Newsboard learns from you

- Every **click** on a story counts as interest. Recent clicks count more than old ones.
- **"Save – more like this"** and **"Hide – less like this"** (right-click) are a stronger signal. A hidden story disappears for good.
- From these signals the AI builds short lists ("more of this", "less of this"). This happens after a few new signals and at most every 6 hours.
- You can view and reset what was learned at any time (Settings → Advanced settings → Learned).

### The status bar

It shows the number of stories and the time of the last refresh. In addition:

- **"AI off – local ranking"**: no AI is active (no key, switched off, or an error).
- **"N hidden"** and **"N excluded"**: N stories are not visible, because of the minimum score or your exclusion list.
- **"today 9.4k tokens (62 % cached)"**: your AI usage today. This shows what the use costs.

---

## 3. All options

### 3.1 The settings window (settings icon)

Changes take effect only with **OK**. **Cancel** discards them.

#### Tab "Feeds"

| Option | Effect |
|---|---|
| Checkbox on the left | Switch a feed on or off without deleting it. |
| Name | Display name of the source. You can change it freely. |
| Address | The feed's address. |
| **x** | Remove the feed from the list. |
| Address field + **Add** | Add a new feed. Newsboard checks it at once and adds it only if it is a real RSS/Atom feed. The name then comes from the feed itself. Otherwise the reason is shown. |

At least one valid feed must stay in the list.

#### Tab "AI & rating"

| Option | Effect |
|---|---|
| **Provider** | Who supplies the rating (OpenAI or another compatible service). |
| **Enable AI rating** | Switches the AI on or off. Off = local ranking, no costs. |
| **API key** | Your access key at the provider. If the field is empty, the environment variable `OPENAI_API_KEY` is used. |
| **Model** | Which AI model does the rating. The default (`gpt-4o-mini`) is cheap and sufficient for this purpose. |
| **Interests** | Free text, e.g. "energy transition, public transport". Matching stories are rated higher. |
| **Minimum score** | Rated stories below this value (0 to 10) are hidden. 0 = show everything. |
| **Take my clicks into account** | Your clicks feed into the rating. Switch it off if you don't want that. |
| **Test connection** | Checks key and model with a small test request. |

#### Tab "Categories"

**One entry per line.**

| Option | Effect |
|---|---|
| **Preferred categories** | These topics are always the first tabs. The AI files stories there preferentially, and they get +1 point. |
| **Show less often** | The opposite: −1 point for stories of these categories. They get no tab priority. |
| **Exclude** | Stories of this category, or with this word in the title, are **hidden completely** and not sent to the AI. "Sport", "Sports", "Fußball" and "Soccer" are preset. Title words need at least 3 characters and must match at the start of a word ("Sport" hits "Sportler", not "Transport"). If you delete an entry, the stories come back. |

#### Buttons at the bottom

| Button | Effect |
|---|---|
| **Advanced settings…** | Rarely used options (see 3.2). |
| **Debug** | Technical report on the feeds, useful when something goes wrong. |
| **OK / Cancel** | Save / discard. |

### 3.2 Advanced settings

This window opens via "Advanced settings…". Its changes only apply once you press **OK** in the settings window. The delete and reset actions are an exception: they act at once.

| Tab | Option | Effect |
|---|---|---|
| **Analysis** | Request a reason for each score | The AI writes one sentence per rating ("Why: …"). This costs slightly more. |
| | Re-rate all stories | Rates the newest stories again with the current settings. |
| **Learned** | More of this / Less of this | Shows what Newsboard has learned about your interests. |
| | Clear click history | Forgets your previous clicks. |
| | Reset learned topics | Forgets the learned topic lists. |
| **Appearance** | Colour scheme | **Dark**, **Light** or **Automatic** (follows Windows). |
| | Sprache / Language | **Automatic** or one of the available languages (see below). |
| | Opacity | 30 to 100 %. At 100 % the window is solid; at lower values the desktop shows through (default 74 %). The effect is visible immediately. |

<a id="language"></a>
#### Language

Under **Sprache / Language** you choose the language of the whole program: the main window, the menus, the dialogs, the times ("5 min ago") and the texts the AI writes.

| Choice | Meaning |
|---|---|
| **Automatic** (default) | Follows the Windows display language: German Windows → German, every other language → English. |
| A language from the list (**English**, **Deutsch**, and every translation you have added) | Always that language, whatever Windows uses. |

The change is **visible at once** in the main window while the dialog is open. **OK** keeps it, **Cancel** returns to the previous language. A tip about the AI texts: stories the AI has already rated keep their category, summary and "Why" text in the old language. New ratings arrive in the new language. To convert the existing ones, use **Re-rate all stories**. Category names you typed yourself stay as you wrote them. The internal fallback category "Sonstiges" is shown as "Other" in English.

**More languages.** A translation is a single text file named after the language code, for example `fr.po`. Put it in a folder called `lang` next to `newsboard.exe` (or in `%APPDATA%\newsboard\lang`), restart Newsboard, and the language appears in the list. Parts that are not translated stay English. How to write such a file is described in `Translating.md`.

### 3.3 The right-click menu

| Entry | Effect |
|---|---|
| Save – more like this | (only over a story) Rank similar stories higher in future. |
| Hide – less like this | (only over a story) The story disappears for good; similar ones become rarer. |
| Refresh now | Fetch the feeds now. |
| Always on top | Keeps the window above all others. |
| Settings… | Same as the settings icon. |
| Open feeds.json / Open settings.json | Opens the configuration files (see 3.4). |
| Quit | Quits Newsboard. |

### 3.4 More options in the file `settings.json`

Some options exist only in the file. Open it via right-click → "Open settings.json". It is a plain text file you edit with any editor. **Quit Newsboard before editing** and restart it afterwards. Otherwise it may overwrite your changes the next time it saves. Invalid values are ignored and the default applies.

| Name | Default (range) | Effect |
|---|---|---|
| `refreshMinutes` | 10 (1–1440) | How often the feeds are fetched, in minutes. |
| `feedTimeoutSec` | 15 (3–120) | How long to wait for a feed. |
| `maxItemsPerFeed` | 30 (5–200) | How many stories are read per feed. |
| `minTeaserChars` | 0 (0–2000) | Stories with a shorter description are dropped. 0 = off. Careful: some feeds deliver headlines only. |
| `subRows` | 6 (5–7) | Number of rows below the main story. |
| `perCategory` | 0 (0–30) | Most headlines of one category on the board, the main story included. 0 = no limit (also in the advanced settings, Tuning). |
| `heroMaxAgeHours` | 24 (1–336) | The main story may be at most this old. |
| `heroHoldHours` | 3 (0–24) | How long a main story stays at least. 0 = it may change at once. |
| `heroBreakScore` | 10 (1–10) | From this rating on, a story may replace the current main story earlier. |
| `alwaysOnTop` | false | Window always in front (can also be switched in the menu). |
| `theme` | `"auto"` | `"auto"`, `"dark"` or `"light"` (also in the advanced settings). |
| `language` | `"auto"` | `"auto"` (follow Windows) or a language code such as `"en"`, `"de"`, `"fr"`, `"pt-BR"` (also in the advanced settings). An unknown code works like `"auto"`. |
| `windowOpacity` | 74 (30–100) | Opacity (also in the advanced settings). |
| `feedDaemon` | `"auto"` | `"never"` turns off the search for the optional feed background service. Newsboard then fetches the feeds only by itself. |
| `ai.maxBatch` | 40 (1–100) | Maximum number of stories per AI request. |
| `ai.timeoutSec` | 60 (5–300) | How long to wait for the AI. |
| `ai.maxAgeHours` | 36 (0–720) | Older stories are no longer sent to the AI (they stay visible, unrated). 0 = no limit. |
| `ai.snippetChars` | 200 (0–800) | How much of the start of the text goes to the AI. 0 = headline only. Less saves cost. |
| `ai.baseUrl` | OpenAI address | Address of another, OpenAI-compatible service. |
| `ai.embeddings`, `ai.embeddingModel`, `ai.clusterThreshold` | off | Experimental: additionally detects identical stories by text similarity. Normally not needed. |

The file `feeds.json` holds your feed list. The settings window manages it, but you can also edit it by hand.

### 3.5 Where is my data, and what goes to the AI?

- **Location:** `%APPDATA%\newsboard\`. It holds settings, feed list, stories already seen, rated articles, click history and learned topics. If you delete the folder, Newsboard starts from zero again.
- **Portable use:** If a `feeds.json` sits right next to `newsboard.exe`, it is used instead of the one in `%APPDATA%\newsboard\`.
- **What the AI receives:** per story only the source, the headline and the start of the text (200 characters by default). Your interests and the learned topic lists are added. Excluded, duplicate and ad-flagged stories are not sent. With the AI switched off, nothing leaves your computer except the feed requests.
- **Costs:** each fetch sends at most one collected request for the new stories. Today's usage is shown in the status bar.
