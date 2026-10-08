@echo off
windres echochamber.rc -O coff -o echochamber.res
nim c -d:release -d:danger --panics:on --stacktrace:off --linetrace:off --opt:speed --cc:gcc --app:gui ^
  --passL:-static --passL:-s --nimcache:build/cache_release -o:echochamber.exe src/echochamber.nim
