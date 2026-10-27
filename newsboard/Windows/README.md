# Newsboard (Windows)

Calm RSS/Atom board: a hero story, a few compact rows, category tabs, no scrolling. Optional AI prioritisation.
This folder holds the Windows-specific part; model, ranking, AI client, board view and controller live in `../common`
(see `../common/README.md` for features, configuration and the AI behaviour; user guide: `../common/Anleitung.md` (Deutsch), `../common/Manual.md` (English)).

![Newsboard with dummy articles](docs/screenshot.png)

## Layout

| Path | Contents |
|---|---|
| `src/newsboard.nim` | entry point: wires the Win32 window and OS actions (`AppOps`) into the shared controller |
| `src/newsboard/platform_win.nim` | Win32 window, message pump, platform hooks |
| `src/newsboard/ui/` | Direct2D/DirectWrite canvas, settings/advanced/debug dialogs (Dear ImGui), palette, autostart |
| `src/newsboard/fetcher/`, `ai/` | Windows backends (WinHTTP) for fetching and the AI client |
| `tests/` | `test_daemon.nim`; the shared tests run from `../common/tests` |

Feeds can come from the shared feeddaemon (named-pipe client, `common/Windows/feeddaemonclient`) or be fetched directly.

## Build

Requires Nim >= 2.0 and nimble (`winim`, `zippy`, `brotli`, `unittest2`); shared libraries are found via `--path` in `src/newsboard.nim.cfg`.

```
nimble release  # optimised small GUI exe -> newsboard.exe (nimble build ignores this task and builds without the release flags)
nimble debug    # debug build with console -> newsboard-debug.exe
nimble test     # shared tests (core, infra, boardview) + tests/test_daemon.nim
nimble pot      # regenerate lang/newsboard.pot
```

## Run

Start `newsboard.exe`. Settings and caches are created in `%APPDATA%\newsboard\` on first start; right-click the
window to open them, the gear icon opens the settings window. Set `OPENAI_API_KEY` (or `ai.apiKey` in `settings.json`) to enable AI ranking.
