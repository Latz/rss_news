discard """
  timeout: 300
"""
## testament wrapper: test_robust.py against a release build (the same flags as `nimble install_user`).
import std/[os, osproc]
let root = currentSourcePath.parentDir.parentDir
let bin = getTempDir() / "feeddaemon_robust_test"
# nimqc:ignore(sink/exec-cmd) reason="test runner, paths quoted"
doAssert execCmd("nim c -d:release --opt:speed --panics:on --hints:off -o:" & quoteShell(bin) & " " &
                 quoteShell(root / "src" / "feeddaemon.nim")) == 0
# nimqc:ignore(sink/exec-cmd) reason="test runner, paths quoted"
doAssert execCmd("python3 " & quoteShell(root.parentDir / "common" / "tests" / "test_robust.py") & " " & quoteShell(bin)) == 0
