import std/[os, osproc, strutils]
import mutants

type
  Verdict* = enum vKilled = "killed", vSurvived = "survived", vInvalid = "invalid", vTimeout = "timeout"
  Config* = object
    testCmd*, dir*: string
    timeoutMs*: int
  Outcome* = object
    m*: Mutant
    v*: Verdict
  RunResult* = object
    code*: int
    log*: string
    timedOut*: bool

proc run*(cfg: Config): RunResult =
  let logFile = getTempDir() / "nimmutate_" & $getCurrentProcessId() & ".log"
  # nimqc:ignore(sink/start-process) reason="testCmd is the developer's own shell command, log path quoted"
  let p = startProcess(cfg.testCmd & " > " & quoteShell(logFile) & " 2>&1",
                       workingDir = cfg.dir, options = {poEvalCommand, poUsePath})
  result.code = p.waitForExit(cfg.timeoutMs)
  if p.running:
    result.timedOut = true
    # kill the whole tree: the test binary is a grandchild of the shell
    # nimqc:ignore(sink/exec-shell) reason="only a numeric PID is added"
    when defined(windows): discard execShellCmd("taskkill /T /F /PID " & $p.processID & " > nul 2>&1")
    else: p.kill()
    discard p.waitForExit(5000)
  p.close()
  result.log = try: readFile(logFile) except IOError: ""
  discard tryRemoveFile(logFile)

proc classify*(r: RunResult): Verdict =
  if r.timedOut: vTimeout
  elif r.code == 0: vSurvived
  # shortcut: a compile error is recognised by its text, not by a separate compile step
  elif ") Error: " in r.log and "[FAILED]" notin r.log: vInvalid
  else: vKilled

proc evaluate*(path, src: string, m: Mutant, cfg: Config): Verdict =
  ## Writes the mutant over `path`; the caller restores the original.
  writeFile(path, apply(src, m))
  classify(run(cfg))
