@echo off
nim c --app:gui --parallelBuild:0 --nimcache:C:/tmp/nimcache_infodrift_dev ^
  -o:infodrift.exe src/infodrift.nim
