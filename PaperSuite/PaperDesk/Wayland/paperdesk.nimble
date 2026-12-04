version       = "0.1.0"
author        = "Latz"
description   = "PaperDesk for Wayland (Qt 6): Scientific paper monitor (cards, mouse)"
license       = "MIT"
srcDir        = "src"
bin           = @["paperdesk"]
backend       = "cpp"

requires "nim >= 2.0.0"
requires "zippy >= 0.10.0"     # feedcore: gzip/deflate
requires "brotli >= 0.1.0"     # feedcore: Brotli

# System packages: qt6-base-dev (qmake6), libkf6windowsystem-dev (needed by the shared Qt kit; without it QK_NO_KF6=1),
# libssl-dev; at run time libsqlite3.so.0.

task dev, "Development build -> ./paperdesk":
  exec "scripts/build.sh"

task release, "Release build -> ./paperdesk-release":
  exec "scripts/build-release.sh"

task selftest, "Build and run the window self test (sample data in memory)":
  exec "scripts/build.sh"
  exec "./paperdesk --selftest"

task test, "The tests of the shared code (../../common/tests) on Linux":
  exec "nim e --hints:off ../../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  exec "../../common/Wayland/test.sh"

task install_user, "Install into ~/.local (program, .desktop file)":
  exec "scripts/build-release.sh"
  exec "install -Dm755 paperdesk-release ~/.local/bin/paperdesk"
  exec "install -Dm644 de.latz.paperdesk.desktop ~/.local/share/applications/de.latz.paperdesk.desktop"
  exec "update-desktop-database ~/.local/share/applications 2>/dev/null || true"
