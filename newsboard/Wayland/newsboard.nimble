version     = "0.1.0"
author      = "Newsboard"
description = "Calm RSS/Atom news board with optional AI prioritisation for Wayland (Qt 6 via nimqt, KDE Plasma)"
license     = "MIT"
srcDir      = "src"
bin         = @["newsboard"]
backend     = "cpp"

requires "nim >= 2.0.0"
requires "nimqt"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"
requires "unittest2 >= 0.3.0"  # tests only

# System libraries (development packages): Qt 6 (qmake6), KDE Frameworks 6 KWindowSystem (blur behind the window;
# build with -d:QK_NO_KF6 without it), libssl. At run time: libsystemd.so.0 (sd-bus) for the desktop integration.

task dev, "Development build -> ./newsboard":
  exec "scripts/build.sh"

task release, "Release build -> ./newsboard-release (optimised, stripped)":
  exec "scripts/build-release.sh"

task test, "Tests without a desktop (the shared ones, Qt parts offscreen)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "scripts/test.sh"

task pot, "Regenerate the translation template ../common/lang/newsboard.pot from the source":
  exec "nim r ../common/tools/mkpot.nim"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "scripts/build-release.sh"
  exec "install -Dm755 newsboard-release ~/.local/bin/newsboard"
  exec "install -Dm644 de.latz.newsboard.desktop ~/.local/share/applications/de.latz.newsboard.desktop"
  exec "install -Dm644 ../Linux/de.latz.newsboard.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.newsboard.svg"
  exec "update-desktop-database ~/.local/share/applications 2>/dev/null || true"
