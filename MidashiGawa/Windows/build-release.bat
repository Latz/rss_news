@echo off
rem -d:danger drops bounds/overflow/nil checks for the smallest binary (a
rem checked build would instead panic cleanly on such a bug); useMalloc
rem stays on via midashigawa.nim.cfg regardless of this flag.
nim c -d:release -d:danger --panics:on --stacktrace:off --linetrace:off --excessiveStackTrace:off ^
  --opt:speed --app:gui --parallelBuild:0 --passL:-s --nimcache:C:/tmp/nimcache_ticker_release ^
  -o:midashigawa.exe src/midashigawa.nim
