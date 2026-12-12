discard """
  matrix: "-d:debug; -d:release"
"""
## Unit test of registry.nim's persistence: a write that fails (disk full) must not replace
## registry.json. Run from the project directory:  nim c -r tests/test_registry.nim
import unittest2
import std/[os, json, strutils]
import feeddaemon/registry

let dir = getTempDir() / ("feeddaemon_reg_" & $getCurrentProcessId())
removeDir(dir)
putEnv("FEEDDAEMON_DATA", dir)

suite "registry":
  test "a failed write raises and keeps the old registry.json":
    registerApp("feedmatrix", 15)
    let before = readFile(dir / "registry.json")
    var traps: seq[string]   # the next temp names of writeFileAtomic; every write to /dev/full fails with ENOSPC
    for n in 1 .. 9:
      traps.add dir / ("registry.json." & toHex(getCurrentProcessId(), 4) & "." & $n & ".tmp")
      createSymlink("/dev/full", traps[^1])
    expect IOError: discard createToken("newsboard")
    require not symlinkExists(dir / "registry.json")
    check readFile(dir / "registry.json") == before
    for trap in traps: removeFile(trap)
    registerApp("ambient", 15)   # the next write succeeds again
    check "ambient" in parseJson(readFile(dir / "registry.json"))["apps"]

removeDir(dir)
