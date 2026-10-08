@echo off
nim c -d:debug --cc:gcc --app:console --nimcache:build/cache_dev -o:echochamber-dev.exe src/echochamber.nim
