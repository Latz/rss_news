## What this process uses, for the benches: private memory and handles.
##
## Input:  none; the running process is asked.
## Output: privateMb: the private memory in MB; usageText: memory and handles as text.
import std/strutils
import winim/lean

type MemCounters = object
  cb, pageFaults: uint32
  peakWs, ws, peakPagedPool, pagedPool, peakNonPaged, nonPaged, pagefile, peakPagefile, privateUsage: uint
proc K32GetProcessMemoryInfo(process: HANDLE, counters: ptr MemCounters, cb: uint32): WINBOOL {.stdcall, dynlib: "kernel32", importc.}
proc GetProcessHandleCount(process: HANDLE, count: ptr DWORD): WINBOOL {.stdcall, dynlib: "kernel32", importc.}

proc privateMb*(): float =
  var counters = MemCounters(cb: uint32(sizeof(MemCounters)))
  discard K32GetProcessMemoryInfo(GetCurrentProcess(), addr counters, counters.cb)
  counters.privateUsage.float / 1048576

proc usageText*(): string =
  ## Private memory and handle count, in columns.
  var handles: DWORD
  discard GetProcessHandleCount(GetCurrentProcess(), addr handles)
  formatFloat(privateMb(), ffDecimal, 1).align(7) & " MB  handles " & ($handles).align(4)
