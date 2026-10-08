@echo off
windres echochamber.rc -O coff -o echochamber.res
nim c -d:debug --cc:gcc --app:console --nimcache:build/cache_dev -o:echochamber-dev.exe src/echochamber.nim
