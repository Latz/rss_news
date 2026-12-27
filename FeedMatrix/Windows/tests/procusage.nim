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
  ## Windows: the memory use of a process.
  ## Input:  process: its handle; cb: size of `counters`
  ## Output: 0 = failed; `counters`
proc GetProcessHandleCount(process: HANDLE, count: ptr DWORD): WINBOOL {.stdcall, dynlib: "kernel32", importc.}
  ## Windows: the number of open handles of a process.
  ## Input:  process: its handle
  ## Output: 0 = failed; `count`

proc privateMb*(): float =
  ## The private memory of this process.
  ## Input:  none
  ## Output: MB
  var counters = MemCounters(cb: uint32(sizeof(MemCounters)))
  discard K32GetProcessMemoryInfo(GetCurrentProcess(), addr counters, counters.cb)
  counters.privateUsage.float / 1048576

proc usageText*(): string =
  ## Private memory and handle count, in columns.
  ## Input:  none
  ## Output: the text
  var handles: DWORD
  discard GetProcessHandleCount(GetCurrentProcess(), addr handles)
  formatFloat(privateMb(), ffDecimal, 1).align(7) & " MB  handles " & ($handles).align(4)
