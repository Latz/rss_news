# PaperSuite on Wayland (PaperRadar, PaperDesk)

The two programs of `../../README.md` on Linux / Wayland with Qt 6. Everything that is not window or drawing code is
the same source as on Windows (`../src`: types, scoring, gist, repository, ingest, vault, downloader, config,
`host.nim`; the programs' models and painters in `../../PaperRadar/Windows/src/ui` and `../../PaperDesk/Windows/src/desk`).
This folder holds the Qt stand-ins for the Windows layer, with the same interfaces:

    src/papqt.h          the Qt side: numbered windows (events to one Nim callback), timers, posted messages,
                         QPainter drawing, text formats / layouts, menu, question, clipboard
    src/gfxqt/           com, dwrite, d2d (Canvas), theme: the twins of ../src/gfx (Direct2D / DirectWrite)
    src/qtwin.nim        the window API of the Wayland programs; installs the hooks of ../src/uipost.nim
    src/qtfeeds.nim      PaperDesk's feed dialog (Windows: the shared ImGui feed editor)
    src/qttopic.nim      PaperDesk's topic dialog (Windows: ImGui)
    test.sh              the tests of ../tests on Linux (data in a temporary folder)
    qtflags.sh           compiler / linker flags for Qt 6 (qmake6) and KF6 KWindowSystem

The programs: `../../PaperRadar/Wayland` (`viewportqt`, `feedswinqt`; `src/paperradar.nim` includes the Windows program
and adds the Qt start) and `../../PaperDesk/Wayland` (`deskwindowqt`, `src/paperdesk.nim`). In each:

    nimble dev | release | selftest | test | install_user

Requirements: Nim >= 2.0, `qt6-base-dev`, `libkf6windowsystem-dev` (or `QK_NO_KF6=1`), `libssl-dev`; at run time
`libsqlite3.so.0`.

## What the shared code does per platform

* `uipost.nim`: waking the UI thread from the fetch / download / daemon threads and the main window's timers.
  Windows: PostMessage / SetTimer; Wayland: posted Qt events and QTimers (installed by `qtwin.initQt`).
* `host.nim`: opening files and links with `xdg-open`, "show in folder" through `org.freedesktop.FileManager1`
  (Dolphin, Nautilus), the window's alert instead of the flashing taskbar button. The Linux feed daemon has no
  `feeds.db`: its articles come with the event.
* `config.nim`: data in `$XDG_DATA_HOME/paperradar` and `.../paperdesk` (default `~/.local/share/...`).
* `db/winsqlite.nim`: `libsqlite3.so.0` instead of `winsqlite3.dll`.

## Differences to Windows

* PaperDesk's feed dialog is a text list ("Name | Address" per line, `#` switches a feed off); new addresses are checked
  when OK is pressed. Windows has the shared ImGui feed editor with OPML import / export.
* No single-instance lock yet (Windows: a named mutex).
* Fonts: Consolas / Segoe UI when installed, else a monospace / sans stand-in a little smaller.
* PaperRadar's help text still names Explorer and Windows' colour setting.

## Self tests

`paperradar --selftest` / `paperdesk --selftest` open the window on 800 sample papers in memory and drive it with key
presses / mouse events (shell commands, dialogs and the clipboard are only logged); `--shot FILE` also saves PNG
screenshots of the windows and dialogs.
