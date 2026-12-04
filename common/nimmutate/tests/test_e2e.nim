## Mutates a tiny project in a temp dir with a real `nim c -r` test command.
import std/[unittest, os, strutils]
import nimmutate/[mutants, runner, report]

const calc = "proc add*(a, b: int): int = a + b\nproc isSeven*(a: int): bool = a == 7\n"
const tests = "import calc\ndoAssert add(2, 3) == 5\n"

test "killed, survived, restored":
  let dir = getTempDir() / "nimmutate_e2e"
  removeDir dir
  createDir dir
  let path = dir / "calc.nim"
  writeFile(path, calc)
  writeFile(dir / "t.nim", tests)
  let cfg = Config(testCmd: "nim c -r --hints:off --nimcache:nc t.nim", dir: dir, timeoutMs: 120_000)
  check run(cfg).code == 0
  let ms = scan(calc, "calc.nim")
  var outs: seq[Outcome]
  for m in ms: outs.add Outcome(m: m, v: evaluate(path, calc, m, cfg))
  writeFile(path, calc)
  let s = score(outs)
  check s.killed >= 1                      # add: + -> -
  check s.survived >= 1                    # isSeven is untested
  check "isSeven" in survivors(outs) or "== 7" in survivors(outs)
  check "<table>" in html(outs)
  removeDir dir
