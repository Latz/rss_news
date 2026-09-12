version = "0.1.0"
author  = "DesktopTicker"
description = "Standalone floating RSS/Atom ticker (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["desktopticker"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"

task build, "Release build (smallest binary)":
  exec "nim c -d:release --opt:size --app:gui --passL:-s -o:desktopticker.exe src/desktopticker.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:desktopticker-debug.exe src/desktopticker.nim"
