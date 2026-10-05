# DesktopTicker — Development

This is the developer-facing doc for building and testing DesktopTicker
from source. If you just want to run DesktopTicker, you don't need any of
this — see [README.md](README.md) for the compiled binary instead.

DesktopTicker is written in [Nim](https://nim-lang.org/) using
[nimqt](https://github.com/jerous86/nimqt) (Qt6 Widgets bindings).

## Build-time requirements

Beyond the runtime requirements listed in [README.md](README.md#requirements)
(Qt6 runtime libraries, `qdbus6`/`journalctl`), building from source also
needs:

- [Nim](https://nim-lang.org/) ≥ 2.0.0
- Qt6 *development* packages and `qmake6` (or `qmake`) on your `PATH`
  (or point `QMAKE_PATH` at it).
- A C++ compiler (the Qt bindings compile via Nim's C++ backend).

## Building

```sh
git clone <this repo>
cd DesktopTicker
./scripts/setup-deps.sh   # one-time: installs nimqt + feednim, patches
                           # nimqt's vendored Verdigris for Qt 6.9+
./scripts/build.sh        # development build -> ./desktopticker
```

`scripts/setup-deps.sh` installs the two Nim packages this project depends
on beyond what plain `nimble install` can resolve on its own
(`nimqt`/`feednim`), and patches nimqt's bundled, outdated copy of
Verdigris (its moc replacement) so it compiles against Qt 6.9 and newer —
without the patch, compiling against a recent Qt fails in `wobjectimpl.h`.
Safe to re-run; it's idempotent.

If `qmake6`/`qmake` isn't automatically found, set `QMAKE_PATH` yourself
before building:

```sh
QMAKE_PATH=/usr/bin/qmake6 ./scripts/build.sh
```

### Release build

`./scripts/build-release.sh` produces a separate, size-optimized binary,
`./desktopticker-release` — this is how the published binary is built. It
trades Nim's runtime safety checks and debug symbols for a much smaller
binary (`-d:danger`, `--opt:size`, stripped), without touching the
development build.

## Running the tests

```sh
nimble test
```

Runs the pure-logic unit test suite (config parsing, feed parsing, ticker
layout math) — no Qt/GUI/display server required, so this also runs in CI
(`.github/workflows/tests.yml`) on a plain `ubuntu-latest` runner.

There's also `scripts/e2e-test.sh`, a local-only end-to-end suite that
drives the real compiled binary against a real, live KDE Plasma Wayland
session (drag/resize via synthesized input, window placement, config
persistence, clean shutdown). It can't run in CI — there's no display
server or KWin there — so it's meant to be run by hand on an actual Plasma
Wayland machine before a release. It backs up and restores your real
`~/.config/desktopticker/` files around the run.
