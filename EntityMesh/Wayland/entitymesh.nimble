version     = "0.1.0"
author      = "Latz"
description = "EntityMesh - news knowledge graph: entities and their relations as a force-directed graph (Wayland, Qt 6 via nimqt)"
license     = "MIT"
srcDir      = "src"
bin         = @["entitymesh"]
backend     = "cpp"

requires "nim >= 2.0.0"
requires "nimqt"
requires "zippy >= 0.10.0"     # gzip/deflate bodies
requires "brotli >= 0.1.0"     # Brotli bodies
requires "unittest2 >= 0.3.0"  # test runner (tests only)

# System packages: Qt 6 (qt6-base-dev), KF6 KWindowSystem (libkf6windowsystem-dev; or build with -d:QK_NO_KF6),
# libssl-dev; at run time also libsqlite3.so.0 (loaded dynamically).

task dev, "Development build -> ./entitymesh":
  exec "scripts/build.sh"

task release, "Release build -> ./entitymesh-release (optimised, stripped)":
  exec "scripts/build-release.sh"

task test, "Unit tests of the shared code (../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "scripts/test.sh"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "scripts/build-release.sh"
  exec "install -Dm755 entitymesh-release ~/.local/bin/entitymesh"
  exec "install -Dm644 de.latz.entitymesh.desktop ~/.local/share/applications/de.latz.entitymesh.desktop"
  exec "install -Dm644 de.latz.entitymesh.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.entitymesh.svg"
  exec "update-desktop-database ~/.local/share/applications 2>/dev/null || true"
