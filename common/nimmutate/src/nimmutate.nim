## nimmutate [options] <file.nim|dir>...
import std/[os, parseopt, strutils, times]
import nimmutate/[mutants, runner, report]

const usage = """nimmutate - mutation testing for Nim
usage: nimmutate [options] <file.nim|dir>...
  --test:"CMD"      test command, run in --dir (default: nimble test)
  --dir:DIR         working directory for the test command (default: .)
  --timeout:SEC     per-mutant timeout (default: max(30, 3x baseline run))
  --max:N           test only N evenly spaced mutants per file
  --html:FILE       also write an HTML report
  --min-score:PCT   exit 1 if the score is below PCT
The first run is unmutated and must pass. Mutated files are restored afterwards
(a .nimmutate.orig backup guards against crashes). Mark a line `# nomutate` to skip it."""

var curFile, curSrc: string

proc restore() {.noconv.} =
  if curFile.len > 0:
    writeFile(curFile, curSrc)
    removeFile(curFile & ".nimmutate.orig")
    curFile = ""

proc main() =
  var files: seq[string]
  var cfg = Config(testCmd: "nimble test", dir: getCurrentDir(), timeoutMs: 600_000)
  var html = ""
  var maxN, timeoutSec = 0
  var minScore = 0.0
  for kind, key, val in getopt():
    if kind == cmdArgument: files.add key
    elif kind in {cmdLongOption, cmdShortOption}:
      case key
      of "test": cfg.testCmd = val
      of "dir": cfg.dir = absolutePath val
      of "timeout": timeoutSec = parseInt val
      of "max": maxN = parseInt val
      of "html": html = val
      of "min-score": minScore = parseFloat val
      else: quit usage, 2
  var targets: seq[string]
  for f in files:
    if dirExists f:
      for p in walkDirRec(f):
        if p.endsWith(".nim") and "nimcache" notin p and "tests" notin p: targets.add absolutePath p
    elif fileExists f: targets.add absolutePath f
    else: quit "no such file: " & f, 2
  if targets.len == 0: quit usage, 2

  echo "baseline: ", cfg.testCmd
  let t0 = epochTime()
  let b = run(cfg)
  if b.timedOut or b.code != 0:
    quit "baseline run failed (exit " & $b.code & "), fix the tests first:\n" &
      b.log[max(0, b.log.len - 2000) .. ^1], 2
  cfg.timeoutMs = if timeoutSec > 0: timeoutSec * 1000 else: max(30_000, int((epochTime() - t0) * 3000))

  setControlCHook(proc() {.noconv.} =
    restore()
    quit 130)
  var all: seq[Outcome]
  for path in targets:
    if fileExists(path & ".nimmutate.orig"):
      quit path & ".nimmutate.orig exists: a previous run died; restore the file from it first", 2
    let src = readFile(path)
    var ms = scan(src, path.relativePath(getCurrentDir()))
    if maxN > 0 and ms.len > maxN:
      var pick: seq[Mutant]
      for k in 0 ..< maxN: pick.add ms[k * ms.len div maxN]
      ms = pick
    writeFile(path & ".nimmutate.orig", src)
    curFile = path
    curSrc = src
    try:
      for k, m in ms:
        let o = Outcome(m: m, v: evaluate(path, src, m, cfg))
        all.add o
        echo "[", k + 1, "/", ms.len, "] ", m.where, "  ", m.orig, " -> ", m.repl, "  ", o.v
    finally:
      restore()

  echo "\n", survivors(all), "\n", summary(all)
  if html.len > 0: writeFile(html, report.html(all))
  if score(all).pct < minScore: quit 1

main()
