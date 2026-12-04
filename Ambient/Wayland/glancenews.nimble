version     = "0.1.0"
author      = "Latz"
description = "GlanceNews - ambient single-headline RSS desktop widget for Wayland (Qt 6 via nimqt, KDE Plasma)"
license     = "MIT"
srcDir      = "src"
bin         = @["glancenews"]
backend     = "cpp"

requires "nim >= 2.0.0"
requires "nimqt"
requires "regex >= 0.24.0"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"
requires "unittest2 >= 0.3.0"  # tests only

# System libraries (development packages): Qt 6 (qmake6), KDE Frameworks 6 KWindowSystem (blur behind the widget;
# build with -d:QK_NO_KF6 without it), libssl. At run time: libsystemd.so.0 (sd-bus) for the desktop integration.

task dev, "Development build -> ./glancenews":
  exec "scripts/build.sh"

task release, "Release build -> ./glancenews-release (optimised, stripped)":
  exec "scripts/build-release.sh"

task test, "Tests without a desktop (the shared ones and the Wayland parts)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "scripts/test.sh"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "scripts/build-release.sh"
  exec "install -Dm755 glancenews-release ~/.local/bin/glancenews"
  exec "install -Dm644 de.latz.glancenews.desktop ~/.local/share/applications/de.latz.glancenews.desktop"
  exec "install -Dm644 ../Linux/de.latz.glancenews.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.glancenews.svg"
  exec "update-desktop-database ~/.local/share/applications 2>/dev/null || true"
