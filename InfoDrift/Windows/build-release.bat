@echo off
rem -d:danger drops bounds/overflow/nil checks for the smallest binary (a
rem checked build would instead panic cleanly on such a bug); useMalloc
rem stays on via infodrift.nim.cfg regardless of this flag. The unwind-table flags drop ~80 KB of
rem .pdata/.xdata (Nim never unwinds through SEH); gc-sections removes unused ImGui/Nim code.
nim c -d:release -d:danger --panics:on --stacktrace:off --linetrace:off --excessiveStackTrace:off ^
  --opt:speed --app:gui --parallelBuild:0 --passL:-s ^
  --passC:"-ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-ident -fmerge-all-constants" ^
  --passL:-Wl,--gc-sections --passL:-Wl,--build-id=none --nimcache:C:/tmp/nimcache_infodrift_release ^
  -o:infodrift.exe src/infodrift.nim
