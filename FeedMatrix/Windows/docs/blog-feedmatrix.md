# FeedMatrix: Reclaiming Your News Feed with Speed, Density, and Calm

Every morning, millions of us go through the same ritual: opening dozens of browser tabs, dodging newsletter popups, clicking past cookie consent banners, and fighting algorithms designed to keep us agitated rather than informed.

RSS was supposed to save us from this. And for years, it did. But somewhere along the line, many modern RSS readers took a wrong turn. They grew heavy, slow, and bloated with cards, giant thumbnail banners, and sluggish animations. Instead of letting you read, they make you scroll endlessly just to see three headlines.

**FeedMatrix** is built on a very different philosophy: **give the user maximum information density, zero lag, and total control.**

It is an ultra-fast, keyboard-first desktop news reader for Windows that strips away the noise and puts the joy of focused reading back into your hands. Whether you track 10 feeds or follow 1,000 sources, FeedMatrix turns what used to feel like a stressful firehose into a quiet, structured stream.

Here is a closer look at what makes FeedMatrix so special, how it works in daily life, and how you can use it to take back your reading time.

---

## 1. The Three-Pane Powerhouse: Everything in Sight

When you first launch FeedMatrix, you are immediately greeted by its signature three-column layout. Nothing is hidden behind hamburger menus or buried under subpages. Everything you need is right in front of you.

![FeedMatrix Overview: The 3-pane layout with Sources, Stories, and clean Read view](screenshots/01_feedmatrix_overview.png)

The interface divides your reading workflow into three natural zones:

### Zone 1: Sources (Left)
Your subscriptions are neatly organized in folders—Tech, News, Music, Podcasts, Blogs, or whatever taxonomy fits your life.
- **Unread Badges:** Next to each feed and folder, a crisp badge tells you exactly how many new articles are waiting.
- **24-Hour Activity Bars:** Notice the subtle sparkline bars next to each feed? They show you posting activity over the last 24 hours. You can see at a glance if a blog just published three stories in a row or has been quiet for days.
- **Health Indicators:** If a feed’s server is down or its link changed, a discreet status indicator alerts you immediately so you never wonder why you haven't heard from a favorite author.

### Zone 2: Stories (Middle)
This is your inbox. Unlike modern web apps that force you into sprawling "card" views where a single post takes up your entire monitor, FeedMatrix is deliberately compact. You can scan 20 to 30 headlines in seconds.
- **Heat-Colored Age Indicators:** Notice the small tags next to headlines like `2h`, `1d`, or `2w`? They change subtle tones based on age, making it effortless for your eyes to spot breaking news versus older unread gems.
- **Visual Hierarchy:** Articles you’ve already read are gently dimmed, while unread stories shine bright.
- **Favorites at a Glance:** Starred articles (`★`) stand out, letting you curate an enduring personal reading library.

### Zone 3: The Reading Pane (Right)
Click or navigate to any headline, and the story loads in the reading pane on the right—instantly. No loading spinners, no web fonts fetching in the background, and no ads shifting text around as you try to read.

---

## 2. A Reader Designed for Pure Focus

The reading pane in FeedMatrix isn't just an afterthought; it’s where you spend your time. It is crafted to give you the clean, focused feel of reading a high-quality paperback book, tailored for modern screens.

At the top of every article, FeedMatrix gives you a concise metadata header:
- **Author & Source:** Who wrote it and where it came from.
- **Publication Time:** Exact date and relative age.
- **Reading Time & Word Count:** For example, *"4 min · 1,058 words"*. You immediately know whether you have time to finish it now or should star it for the weekend.
- **Reading Progress:** As you scroll, a real-time percentage counter shows how far through the story you are.

### Smart Reference Links: No More Tab Clutter
Have you ever tried reading a technical article or a long essay packed with web links? In a normal browser, you click a link, get thrown into a new tab, lose your spot, and end up with 40 tabs open.

FeedMatrix handles this gracefully with **numbered reference markers**:
- Within the text, links appear cleanly as numbers like `[1]`, `[2]`, `[3]`.
- At the bottom of the article, all reference destinations are organized neatly.
- If you want to open link 3 in your browser, you don't even have to reach for your mouse—just type `3o` and your browser opens that exact link.

---

## 3. Fast as Thought: Keyboard Navigation Meets Mouse Comfort

FeedMatrix was designed from the ground up for people who love speed. If you are comfortable keeping your hands on the keyboard, reading feeds becomes as fluid as playing an instrument:

- `j` and `k` move down and up through your story list.
- `Tab` or `h` / `l` switches focus between the folders, the headlines, and the reader pane.
- `Enter` opens the original article directly in your default web browser whenever you want the full website layout.
- `s` stars an article for later.
- `m` toggles the read status.
- `z` toggles a folder open or closed.

Once these simple keys become muscle memory, you will fly through hundreds of headlines in five minutes flat.

### Prefer the Mouse? 100% Mouse Navigation (`F11`)
Here is the best part: **FeedMatrix can be operated 100% by mouse alone.** You do not have to touch a single key on your keyboard if you don't want to.

When you want to lean back in your chair with a cup of coffee and read using only the mouse, everything you need is directly clickable:
- **Click any folder:** Expands or collapses it. Click any feed to instantly view its stories.
- **Click any headline:** Instantly loads the story in the reading pane.
- **Scroll with the mouse wheel:** Glide through your feed tree, story list, and full article text effortlessly.
- **One-click inbox clearing:** With `markAboveRead`, clicking any headline automatically marks everything above it read.
- **Clickable links:** Every numbered link `[1]`, `[2]` in the text opens directly in your browser with a click.

To give you dedicated on-screen controls, pressing **`F11`** (or clicking `F11 mouse mode` on the bottom status bar) toggles full **Mouse Mode**:

![Mouse Mode in FeedMatrix: Interactive top toolbar and pane controls](screenshots/02_mouse_mode.png)

In Mouse Mode, FeedMatrix brings up an intuitive, beautifully integrated set of toolbars:
- **Top Toolbar:** Quick buttons to **Refresh**, **Search**, toggle **Unread only**, **Undo** mistakes, open **Settings**, and call up **Help**.
- **Source Controls:** Click **+ Add** to subscribe to new feeds, **Delete** to clean up, or **Mark read**.
- **Story Controls:** Friendly **Prev**, **Next**, **Unread**, **Read**, and **Star** buttons.
- **Reader Controls:** Switch reading views, **Open in browser**, **Copy link**, or load **Pictures** with a single click.

You can also click and drag the vertical column dividers to adjust pane widths on the fly, or double-click folders to expand and collapse them. If you prefer to have the buttons always visible, you can even enable `mouseMode: true` in the Settings so FeedMatrix always launches in Mouse Mode. FeedMatrix meets you wherever you are comfortable.

---

## 4. Instant Full-Text Search: Find Anything in a Millisecond

Most RSS readers struggle when your archive grows past a few thousand posts. Searches take seconds, or worse, require querying an external cloud server that might fail when your connection is spotty.

FeedMatrix stores your library locally in a high-performance database with full-text search (FTS5). Whether you have 500 articles or 160,000 articles stored locally, pressing `/` brings up search instantly:

![Instant Full-Text Search: Searching 160,000+ stories in a split second](screenshots/03_instant_search.png)

Just hit `/`, type a keyword like `music`, `ai`, or `linux`, and watch FeedMatrix filter the entire database in real time. The middle column immediately shows matched stories, the count of results (e.g. `1/300`), and highlights the selected article in the reading pane.

When you're done, simply press `Escape`, and you are right back to your regular reading view without losing your place.

---

## 5. Visual Rhythm: The Heartbeat of Your Subscriptions

One of the most subtle yet beloved features of FeedMatrix is how it visualizes the passage of time and information volume.

### The 48-Hour Volume Sparkline
Look closely at the very top bar of the application:
```
FEEDMATRIX:58  48h [ ▂▄▅█▆▃▂ ]  UNREAD 161,994  FEEDS 907/962  55 err
```
That miniature chart next to the clock is a live sparkline of incoming news volume over the past 48 hours. When major global news breaks or your favorite blogs go on a publishing spree, you will see the peak rise in real time.

### Feed Health That Keeps Itself Accountable
Ever subscribed to an RSS feed only to realize six months later that the blog moved to a new domain and you missed all their posts? FeedMatrix continuously tracks feed health. If a feed starts returning errors (like a 404 or a broken XML feed), it is flagged in the top bar and gathered in an optional **Errors** folder. You can inspect what went wrong or update the feed URL without losing your reading history.

---

## 6. Make It Yours: Themes, Typography, and Layouts

FeedMatrix doesn't force a one-size-fits-all look. It comes with rich visual customization options accessible right from the settings dialog (press `,` or click *Settings*):

![FeedMatrix Settings: Comprehensive visual and reading preferences](screenshots/04_settings_display.png)

You can tailor every aspect of your reading environment:
- **Typography:** Choose your preferred system font (such as *Cascadia Mono*, *JetBrains Mono*, or *Consolas*) and adjust the font size to suit your monitor and eyesight.
- **Word Wrapping:** Toggle two-line headlines for extra clarity, or keep them single-line for maximum density.
- **Pane Proportions:** Fine-tune the character width of the feed sidebar and the percentage width of the reading pane.
- **Smart Sorting:** Enable automatic ranking so feeds you open and read most often float to the top of their folders.
- **Rich Themes:** Pick from carefully balanced, high-contrast color palettes designed to be easy on the eyes during late-night reading sessions.

Prefer cool teal or deep slate over warm amber? Simply switch themes:

![Teal Dark Theme: High-contrast, cool aesthetics for focused evening reading](screenshots/06_theme_teal.png)

Themes like `amber-dark`, `teal-dark`, `blue-dark`, `grass-dark`, and `violet-dark` (as well as their light-mode counterparts) ensure your text remains razor-sharp and comfortable to read in any ambient lighting.

---

## 7. Never Lost: Built-In Cheat Sheet

You don't need a bulky manual to master FeedMatrix. Whenever you want a reminder of a shortcut or command, just press **`?`**:

![FeedMatrix Help Overlay: Instant on-screen cheat sheet](screenshots/05_help_overlay.png)

A clean, beautifully formatted cheat sheet floats right over the interface, grouping shortcuts by category:
- **Movement:** Moving through items, jumping to the top (`gg`) or bottom (`G`), switching columns.
- **Actions:** Starring, marking read, refreshing, opening links.
- **Search & Commands:** Finding text, exporting data, changing themes on the fly.

Press `Escape` or `?` again, and you're back to your article.

---

## 8. A Simple Daily Workflow for Inbox Zero

If you feel overwhelmed by the sheer number of unread items across the web, here is how many FeedMatrix users keep their reading enjoyable and stress-free:

1. **The Morning Skim (2 Minutes):** Open FeedMatrix. Glance at the top sparkline to see what the morning volume looks like. Use `j`/`k` to skim down the headlines in your favorite news folder.
2. **Star What Matters (`s`):** When a headline catches your attention, hit `s` to star it. Don't stop to read the whole 20-minute analysis right now—keep moving.
3. **Clear the Noise (`Shift+A`):** Once you've skimmed through the morning headlines, mark the folder read. Everything you wanted to save is already safely in your Starred list (`★`).
4. **Deep Reading (The Reward):** Later in the day, click **STARRED** at the top of your sources list. Now, with a quiet mind and no ticking unread counters, sit back and enjoy the high-quality articles you curated for yourself.

---

## Conclusion: A Breath of Fresh Air for the Modern Web

FeedMatrix isn't trying to be an algorithmic social network, a bloated browser, or an ad platform. It is a dedicated, precision tool for people who care about information, value their attention, and want their software to respond at the speed of thought.

If you are tired of sluggish web readers, cluttered interfaces, and reading through a straw, FeedMatrix gives you back what made RSS great in the first place: **calm, direct, unfiltered access to the writers and sources you trust.**

Give your eyes—and your attention span—the upgrade they deserve.
