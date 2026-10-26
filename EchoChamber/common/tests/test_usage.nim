import std/[os]
import unittest2
import ../src/usage

suite "usage ledger":
  test "adds per provider+model, persists, formats":
    let dir = getTempDir() / "echo_usage_test"
    createDir(dir)
    putEnv("ECHOCHAMBER_DATA", dir)
    removeFile(dir / "usage.json")
    var usage = loadUsage()
    check usage.len == 0
    usage.addUsage("mistral", "small", 100, 20)
    usage.addUsage("mistral", "small", 50, 5)
    usage.addUsage("mistral", "large", 7, 1)
    let again = loadUsage()
    check again.len == 2
    let totals = again.totals("mistral", "small")
    check totals.inTokens == 150 and totals.outTokens == 25 and totals.calls == 2
    check again.totals("openai", "x").calls == 0
    check fmtTokens(999) == "999"
    check fmtTokens(1234) == "1.2k"
    check fmtTokens(2_500_000) == "2.50M"
    removeDir(dir)
