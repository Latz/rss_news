# Package
version       = "0.1.0"
author        = "Latz"
description   = "Myzel-Reader fuer Wayland: RSS-Reader als lebendiges Pilznetz (Nim + Qt 6 / QPainter)"
license       = "MIT"
srcDir        = "src"
bin           = @["mycel"]
backend       = "cpp"

requires "nim >= 2.0.0"
requires "zippy >= 0.10.0"     # feedcore: gzip/deflate
requires "brotli >= 0.1.0"     # feedcore: Brotli
requires "unittest2 >= 0.3.0"  # Tests

# Systempakete: qt6-base-dev (qmake6), libkf6windowsystem-dev (KWin-Blur; ohne: QK_NO_KF6=1), libssl-dev;
# zur Laufzeit libsqlite3.so.0.

task dev, "Entwicklungs-Build -> ./myzel":
  exec "scripts/build.sh"

task release, "Release-Build -> ./myzel-release":
  exec "scripts/build-release.sh"

task test, "Die plattformneutralen Tests aus ../Windows/tests unter Linux":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  exec "scripts/test.sh"

task install_user, "Nach ~/.local installieren (Programm, .desktop-Datei)":
  exec "scripts/build-release.sh"
  exec "install -Dm755 myzel-release ~/.local/bin/myzel"
  exec "install -Dm644 de.latz.myzel.desktop ~/.local/share/applications/de.latz.myzel.desktop"
  exec "update-desktop-database ~/.local/share/applications 2>/dev/null || true"
