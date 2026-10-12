import std/[os]
import unittest2
import ../src/echochamber/usage

suite "usage ledger":
  test "adds per provider+model, persists, formats":
    let dir = getTempDir() / "echo_usage_test"
    createDir(dir)
    putEnv("ECHOCHAMBER_DATA", dir)
    removeFile(dir / "usage.json")
    var u = loadUsage()
    check u.len == 0
    u.addUsage("mistral", "small", 100, 20)
    u.addUsage("mistral", "small", 50, 5)
    u.addUsage("mistral", "large", 7, 1)
    let again = loadUsage()
    check again.len == 2
    let t = again.totals("mistral", "small")
    check t.inTokens == 150 and t.outTokens == 25 and t.calls == 2
    check again.totals("openai", "x").calls == 0
    check fmtTokens(999) == "999"
    check fmtTokens(1234) == "1.2k"
    check fmtTokens(2_500_000) == "2.50M"
    removeDir(dir)
