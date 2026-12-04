# Static check with nimalyzer over all .nim files under the given dirs (run from a nimble task):
#   nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src
# nimalyzer has no globs or directories in `source`, so the config is generated; rules live in nimalyzer.rules.
import std/[os, strutils]

proc collect(dir: string, acc: var seq[string]) =
  for f in listFiles(dir):
    if f.endsWith(".nim"): acc.add absolutePath(f)
  for d in listDirs(dir):
    if d.extractFilename notin ["nimcache", "testresults"]: collect(d, acc)

var files: seq[string]
let script = currentSourcePath()
for i in 1 .. paramCount():
  let a = paramStr(i)
  if a.endsWith(".nims") or a.startsWith("-"): continue
  if dirExists(a): collect(a, files)

var cfg = ""
for f in files: cfg.add "source " & f & "\n"
cfg.add readFile(script.parentDir / "nimalyzer.rules")
let tmp = getTempDir() / "nimalyzer_" & $files.len & ".cfg"
writeFile(tmp, cfg)
if files.len == 0: quit("nimalyzer_run: no .nim files found", 1)
echo "nimalyzer: ", files.len, " files"
let (output, code) = gorgeEx((when defined(windows): "nimalyzer.cmd " else: "nimalyzer ") & quoteShell(tmp))
for l in output.splitLines:
  if "Parsing" notin l: echo l
if code != 0:
  # NIMALYZER_WARN=1 downgrades findings to a warning (e.g. while adding a new rule)
  if getEnv("NIMALYZER_WARN") != "": echo "nimalyzer: findings (warning only)"
  else: quit("nimalyzer: findings", 1)
