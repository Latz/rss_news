# PaperDesk

The mouse program of **PaperSuite** (see `../../README.md`): same paper pipeline as PaperRadar, own database and settings
(`%APPDATA%\PaperDesk`), a window made for the mouse. Labels are German.

* **Sidebar (220):** THEMEN (Alle, ★ Beobachtet, every watched topic with its number of new hits, × stops watching after a
  question, double click edits the topic, *+ Neues Thema*) and FACH (subjects with their paper counts; click again lifts the
  filter).
* **Toolbar:** search box (click, type, Backspace/Delete, arrows, ×), chips *Nur mit PDF*, *Score ≥ 50*, *Nur Neue*, sort
  *Neueste | Beste*, *★ Beobachten* (topic dialog: name, keywords one per line, subject; the search is prefilled; with a
  topic selected it edits that topic), *Feeds* (feed editor dialog), *?* (help).
* **Topic dialog** (`common/src/topicdialog.nim`, glassui like the feed editor): keywords can be added and removed; on
  OK the topic's matches are worked out again (new ones count as seen, unseen ones that still match stay unseen).
* **Cards** (height 132, virtualized, window of 300): score badge, yellow dot + NEU, title, meta line, two lines of gist,
  buttons *PDF öffnen/laden*, *Ordner*, *Details*.
* **Details overlay (right, 480):** full abstract (scrolls), authors, topics, vault path; a click outside closes it.
* **Mouse:** click selects, double click opens the PDF, right click opens a native menu (open PDF, show in folder, details,
  mark seen, copy title, copy ID/DOI, source in browser), wheel, draggable scrollbar, hand cursor, the status bar explains the
  element under the mouse. Keyboard only the minimum: typing starts a search, `Ctrl+F`, `Esc`, arrows, Page up/down, Home/End, `?`.
* **Theme:** the row *Darstellung* at the bottom of the sidebar cycles auto (like Windows) / hell / dunkel; saved as `"theme"` in `config.json`.
* Repaints only after input or data, trims its working set 3 s after the last frame. Minimum window 1200 x 640.

## Build / run / test

    nim c -d:release -o:paperdesk.exe src/paperdesk.nim
    paperdesk.exe                      # run
    paperdesk.exe --selftest           # simulated mouse messages on 800 sample papers; shell, dialogs, clipboard only logged
    paperdesk.exe --shot out.bmp       # same + screenshots (PrintWindow: only this window)
    nimble test                        # t_deskmodel (shared modules: ../../common)

## Files

    src/paperdesk.nim       entry, single-instance lock, self test
    src/desk/model.nim      pure: layout, hit testing, sidebar list, search editing, scrolling (unit-tested)
    src/desk/render.nim     Direct2D painting
    src/desk/window.nim     Win32 messages -> model -> repository; connects the `host.nim` hooks
