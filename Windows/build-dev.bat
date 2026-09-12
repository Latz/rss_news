@echo off
nim c --app:gui --parallelBuild:0 --nimcache:C:/tmp/nimcache_ticker ^
  -o:desktopticker.exe src/desktopticker.nim
