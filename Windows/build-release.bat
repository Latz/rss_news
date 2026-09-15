@echo off
nim c -d:release --opt:size --app:gui --parallelBuild:0 --nimcache:C:/tmp/nimcache_ticker ^
  -o:midashigawa.exe src/midashigawa.nim
