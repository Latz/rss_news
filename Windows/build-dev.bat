@echo off
nim c --app:gui --parallelBuild:0 --nimcache:C:/tmp/nimcache_ticker_dev ^
  -o:midashigawa.exe src/midashigawa.nim
