## feeddaemon - the one background authority that fetches feeds for the desktop news apps.
##
##   feeddaemon.exe              started by the Service Control Manager
##   feeddaemon.exe run          same code in the foreground (Ctrl+C stops it) - for debugging
##   feeddaemon.exe install      register the auto-start service (needs an elevated prompt)
##   feeddaemon.exe uninstall    stop and remove it
##
## Apps register over \\.\pipe\FeedDaemonPipe (see feeddaemon/pipeserver.nim); the daemon fetches with
## feedcore and writes into each app's SQLite file (feeddaemon/sinks.nim).
import std/[os, strutils]
import winim/lean
import winim/inc/winsvc
import feeddaemon/[common, registry, pipeserver, scheduler]

var
  statusHandle: SERVICE_STATUS_HANDLE
  svcStatus = SERVICE_STATUS(dwServiceType: SERVICE_WIN32_OWN_PROCESS)
  checkpoint: DWORD

proc setState(state: DWORD, waitHintMs: DWORD = 0) =
  svcStatus.dwCurrentState = state
  svcStatus.dwWaitHint = waitHintMs
  svcStatus.dwControlsAccepted =
    if state == SERVICE_START_PENDING or state == SERVICE_STOP_PENDING: 0
    else: SERVICE_ACCEPT_STOP or SERVICE_ACCEPT_SHUTDOWN
  svcStatus.dwCheckPoint =
    if state == SERVICE_RUNNING or state == SERVICE_STOPPED: 0 else: (inc checkpoint; checkpoint)
  discard SetServiceStatus(statusHandle, addr svcStatus)

proc runDaemon(): bool =
  ## Starts the pipe pool and the scheduler, blocks until stopEvent, then shuts down in order.
  loadRegistry()
  if not startPipeServer(): return false
  startScheduler()
  logLine("started, pipe " & pipeName())
  result = true

proc shutdownDaemon() =
  ## Pipe workers and the scheduler are all waiting on stopEvent, which the caller has set.
  stopPipeServer()
  joinScheduler()
  saveRegistry()
  closeAllTokens()
  logLine("stopped")

# -- Service mode ---------------------------------------------------------------

proc ctrlHandler(ctrl: DWORD) {.stdcall.} =
  {.cast(gcsafe).}:
    case ctrl
    of SERVICE_CONTROL_STOP, SERVICE_CONTROL_SHUTDOWN:
      setState(SERVICE_STOP_PENDING, 30_000)
      discard SetEvent(stopEvent)
    else:
      setState(svcStatus.dwCurrentState, svcStatus.dwWaitHint)

proc serviceMain(argc: DWORD, argv: ptr LPWSTR) {.stdcall.} =
  {.cast(gcsafe).}:
    statusHandle = RegisterServiceCtrlHandlerW(ServiceName, ctrlHandler)
    if statusHandle == 0: return
    setState(SERVICE_START_PENDING, 10_000)
    if not runDaemon():
      svcStatus.dwWin32ExitCode = ERROR_SERVICE_SPECIFIC_ERROR
      svcStatus.dwServiceSpecificExitCode = 1
      setState(SERVICE_STOPPED)
      return
    setState(SERVICE_RUNNING)
    discard WaitForSingleObject(stopEvent, INFINITE)
    # shutting down can take a few seconds (a fetch in flight): keep the SCM informed
    setState(SERVICE_STOP_PENDING, 30_000)
    shutdownDaemon()
    setState(SERVICE_STOPPED)

proc runAsService(): bool =
  var name = newWideCString(ServiceName)
  var table = [SERVICE_TABLE_ENTRYW(lpServiceName: cast[LPWSTR](addr name[0]), lpServiceProc: serviceMain),
               SERVICE_TABLE_ENTRYW()]
  StartServiceCtrlDispatcherW(addr table[0]) != 0

# -- Console mode -----------------------------------------------------------------

proc consoleCtrl(ctrl: DWORD): WINBOOL {.stdcall.} =
  discard SetEvent(stopEvent)
  TRUE

proc runInConsole() =
  consoleMode = true
  discard SetConsoleCtrlHandler(consoleCtrl, TRUE)
  if not runDaemon(): quit(1)
  discard WaitForSingleObject(stopEvent, INFINITE)
  shutdownDaemon()

# -- Install / uninstall -------------------------------------------------------------

proc installService() =
  let scm = OpenSCManagerW(nil, nil, SC_MANAGER_CREATE_SERVICE)
  if scm == 0: quit("OpenSCManager failed (run from an elevated prompt), error " & $GetLastError())
  defer: discard CloseServiceHandle(scm)
  let bin = "\"" & getAppFilename() & "\""
  let svc = CreateServiceW(scm, ServiceName, ServiceDisplay, SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS,
                           SERVICE_AUTO_START, SERVICE_ERROR_NORMAL, bin, nil, nil, nil, nil, nil)
  if svc == 0: quit("CreateService failed, error " & $GetLastError())
  var desc = newWideCString("Fetches RSS/Atom feeds for the desktop news apps and stores them in their databases.")
  var d = SERVICE_DESCRIPTIONW(lpDescription: cast[LPWSTR](addr desc[0]))
  discard ChangeServiceConfig2W(svc, SERVICE_CONFIG_DESCRIPTION, addr d)
  discard CloseServiceHandle(svc)
  echo "installed ", ServiceName, "; start it with: sc start ", ServiceName

proc uninstallService() =
  let scm = OpenSCManagerW(nil, nil, SC_MANAGER_CONNECT)
  if scm == 0: quit("OpenSCManager failed, error " & $GetLastError())
  defer: discard CloseServiceHandle(scm)
  let svc = OpenServiceW(scm, ServiceName, SERVICE_STOP or DELETE)
  if svc == 0: quit("OpenService failed (not installed, or not elevated), error " & $GetLastError())
  var st: SERVICE_STATUS
  discard ControlService(svc, SERVICE_CONTROL_STOP, addr st)
  if DeleteService(svc) == 0: quit("DeleteService failed, error " & $GetLastError())
  discard CloseServiceHandle(svc)
  echo "removed ", ServiceName

# -- Entry ----------------------------------------------------------------------------

initEvents()
case (if paramCount() > 0: paramStr(1).toLowerAscii else: "")
of "run": runInConsole()
of "install": installService()
of "uninstall": uninstallService()
of "":
  if not runAsService():
    if GetLastError() == ERROR_FAILED_SERVICE_CONTROLLER_CONNECT:
      echo "feeddaemon: not started by the Service Control Manager. Use: run | install | uninstall"
    else:
      quit("StartServiceCtrlDispatcher failed, error " & $GetLastError())
else:
  quit("usage: feeddaemon [run | install | uninstall]")
