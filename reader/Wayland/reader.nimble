version     = "0.1.0"
author      = "Reader"
description = "Dense, keyboard-first RSS reader in the SignalGrid style for Wayland (Qt 6 via nimqt, KDE Plasma)"
license     = "MIT"
srcDir      = "src"
bin         = @["reader"]
backend     = "cpp"

requires "nim >= 2.0.0"
requires "nimqt"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"
requires "unittest2 >= 0.3.0"  # tests only

task dev, "Development build -> ./reader":
  exec "scripts/build.sh"

task release, "Release build -> ./reader-release (optimised, stripped)":
  exec "scripts/build-release.sh"

task test, "Tests without a desktop (Qt parts offscreen)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "scripts/test.sh"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "scripts/build-release.sh"
  exec "install -Dm755 reader-release ~/.local/bin/reader"
  exec "install -Dm755 ../tools/sync_readers.py ~/.local/bin/reader-sync"   # run by `reader --autostart` at login
  exec "install -Dm644 de.latz.reader.desktop ~/.local/share/applications/de.latz.reader.desktop"
  exec "install -Dm644 de.latz.reader.png ~/.local/share/icons/hicolor/256x256/apps/de.latz.reader.png"
  exec "update-desktop-database ~/.local/share/applications 2>/dev/null || true"
