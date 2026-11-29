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
  serviceStatus = SERVICE_STATUS(dwServiceType: SERVICE_WIN32_OWN_PROCESS)
  checkpoint: DWORD

proc setState(state: DWORD, waitHintMs: DWORD = 0) =
  serviceStatus.dwCurrentState = state
  serviceStatus.dwWaitHint = waitHintMs
  serviceStatus.dwControlsAccepted =
    if state == SERVICE_START_PENDING or state == SERVICE_STOP_PENDING: 0
    else: SERVICE_ACCEPT_STOP or SERVICE_ACCEPT_SHUTDOWN
  serviceStatus.dwCheckPoint =
    if state == SERVICE_RUNNING or state == SERVICE_STOPPED: 0 else: (inc checkpoint; checkpoint)
  discard SetServiceStatus(statusHandle, addr serviceStatus)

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
      setState(serviceStatus.dwCurrentState, serviceStatus.dwWaitHint)

proc serviceMain(argc: DWORD, argv: ptr LPWSTR) {.stdcall.} =
  discard argc; discard argv
  {.cast(gcsafe).}:
    statusHandle = RegisterServiceCtrlHandlerW(ServiceName, ctrlHandler)
    if statusHandle == 0: return
    setState(SERVICE_START_PENDING, 10_000)
    if not runDaemon():
      serviceStatus.dwWin32ExitCode = ERROR_SERVICE_SPECIFIC_ERROR
      serviceStatus.dwServiceSpecificExitCode = 1
      setState(SERVICE_STOPPED)
      return
    setState(SERVICE_RUNNING)
    discard WaitForSingleObject(stopEvent, INFINITE)
    # shutting down can take a few seconds (a fetch in flight): keep the SCM informed
    setState(SERVICE_STOP_PENDING, 30_000)
    shutdownDaemon()
    setState(SERVICE_STOPPED)

proc runAsService(): bool =
  var serviceNameWide = newWideCString(ServiceName)
  var dispatchTable = [SERVICE_TABLE_ENTRYW(lpServiceName: cast[LPWSTR](addr serviceNameWide[0]), lpServiceProc: serviceMain),
                       SERVICE_TABLE_ENTRYW()]
  StartServiceCtrlDispatcherW(addr dispatchTable[0]) != 0

# -- Console mode -----------------------------------------------------------------

proc consoleCtrl(ctrl: DWORD): WINBOOL {.stdcall.} =
  discard ctrl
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
  let serviceManager = OpenSCManagerW(nil, nil, SC_MANAGER_CREATE_SERVICE)
  if serviceManager == 0: quit("OpenSCManager failed (run from an elevated prompt), error " & $GetLastError())
  defer: discard CloseServiceHandle(serviceManager)
  let quotedExePath = "\"" & getAppFilename() & "\""
  let serviceHandle = CreateServiceW(serviceManager, ServiceName, ServiceDisplay, SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS,
                                      SERVICE_AUTO_START, SERVICE_ERROR_NORMAL, quotedExePath, nil, nil, nil, nil, nil)
  if serviceHandle == 0: quit("CreateService failed, error " & $GetLastError())
  var descriptionText = newWideCString("Fetches RSS/Atom feeds for the desktop news apps and stores them in their databases.")
  var serviceDescription = SERVICE_DESCRIPTIONW(lpDescription: cast[LPWSTR](addr descriptionText[0]))
  discard ChangeServiceConfig2W(serviceHandle, SERVICE_CONFIG_DESCRIPTION, addr serviceDescription)
  discard CloseServiceHandle(serviceHandle)
  echo "installed ", ServiceName, "; start it with: sc start ", ServiceName

proc uninstallService() =
  let serviceManager = OpenSCManagerW(nil, nil, SC_MANAGER_CONNECT)
  if serviceManager == 0: quit("OpenSCManager failed, error " & $GetLastError())
  defer: discard CloseServiceHandle(serviceManager)
  let serviceHandle = OpenServiceW(serviceManager, ServiceName, SERVICE_STOP or DELETE)
  if serviceHandle == 0: quit("OpenService failed (not installed, or not elevated), error " & $GetLastError())
  var stopStatus: SERVICE_STATUS
  discard ControlService(serviceHandle, SERVICE_CONTROL_STOP, addr stopStatus)
  if DeleteService(serviceHandle) == 0: quit("DeleteService failed, error " & $GetLastError())
  discard CloseServiceHandle(serviceHandle)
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
