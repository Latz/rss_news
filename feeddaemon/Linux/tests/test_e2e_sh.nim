discard """
  timeout: 300
"""
## testament wrapper: test_e2e.sh (builds its own debug daemon, uses port 8799).
import std/[os, osproc]
# nimqc:ignore(sink/exec-cmd) reason="test runner, paths quoted"
doAssert execCmd("sh " & quoteShell(currentSourcePath.parentDir / "test_e2e.sh")) == 0
