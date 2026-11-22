## Starts / stops a private feeddaemon.exe (console mode, own pipe + data dir) for tests of programs that use the daemon.
## FEEDDAEMON_EXE overrides the location of the executable.
import std/os
import winim/lean

proc daemonExe*(): string =
  result = getEnv("FEEDDAEMON_EXE")
  if result.len > 0: return
  var dir = getAppDir()              # walk up to the repo root that holds feeddaemon/Windows/feeddaemon.exe
  while dir.len > 3:
    if fileExists(dir / "feeddaemon" / "Windows" / "feeddaemon.exe"): return dir / "feeddaemon" / "Windows" / "feeddaemon.exe"
    dir = parentDir(dir)

proc startDaemon*(pipe, dataDir: string): PROCESS_INFORMATION =
  ## Sets FEEDDAEMON_PIPE / FEEDDAEMON_DATA for this process too, so daemonCall reaches the private instance.
  createDir(dataDir)
  if not fileExists(dataDir / "config.json"):   # the tests serve their feeds from 127.0.0.1, which the daemon refuses by default
    writeFile(dataDir / "config.json", """{"allow_private_hosts": true}""")
  putEnv("FEEDDAEMON_PIPE", pipe)
  putEnv("FEEDDAEMON_DATA", dataDir)
  var si = STARTUPINFOW(cb: DWORD(sizeof(STARTUPINFOW)))
  var cmd = newWideCString("\"" & daemonExe() & "\" run")
  doAssert CreateProcessW(nil, cast[LPWSTR](addr cmd[0]), nil, nil, FALSE, CREATE_NEW_PROCESS_GROUP, nil, nil,
                          addr si, addr result) != 0, "cannot start " & daemonExe()

proc stopDaemon*(pi: PROCESS_INFORMATION): bool =
  ## Graceful (CTRL_BREAK reaches the daemon's console handler); false if it had to be killed.
  discard GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, pi.dwProcessId)
  result = WaitForSingleObject(pi.hProcess, 15000) == WAIT_OBJECT_0
  if not result: discard TerminateProcess(pi.hProcess, 1)
  discard CloseHandle(pi.hProcess)
  discard CloseHandle(pi.hThread)
