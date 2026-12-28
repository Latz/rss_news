## feeddaemon - Linux user daemon. Fetches feeds for local apps (Unix socket) and remote clients
## (HTTP + push stream) and keeps the articles in ~/.local/share/feeddaemon/store.db.
##
##   feeddaemon run [--http host:port] [--http-plain host:port] [--no-http] [--insecure-http] [--verbose]   run in the foreground (what the systemd unit does)
##   feeddaemon cert create [--ip a.b.c.d] [--days N]            self-signed TLS cert in <data>/tls, prints its SHA-256 fingerprint
##   feeddaemon token create <app_id> [interval_minutes]         new bearer token for a remote client
##   feeddaemon token revoke <app_id>
##   feeddaemon token create|revoke --all                        monitor token: status/feeds/refresh of every app
##   feeddaemon pair [allow|deny <code> [interval_minutes]]      list / answer token requests sent by clients
##   feeddaemon status | apps | refresh [app_id]                 talk to the running daemon
##   feeddaemon retention [days]                                 show / set retention (0 = keep forever)
import std/[os, osproc, json, strutils, posix, net, nativesockets]
import ./feeddaemon/[common, registry, scheduler, server]

const
  DefaultHttp = "127.0.0.1:8765"

proc onSignal(signalNumber: cint) {.noconv.} =
  discard signalNumber
  requestStop()

proc httpFromConfig(key: string, default: string): string =
  result = default
  try:
    let configJson = parseJson(readFile(dataDir() / "config.json"))
    if configJson.kind == JObject: result = configJson{key}.getStr(result)
  except CatchableError: discard

proc tlsPaths(): tuple[certPath, keyPath: string] =
  result = (dataDir() / "tls" / "cert.pem", dataDir() / "tls" / "key.pem")
  try:
    let configJson = parseJson(readFile(dataDir() / "config.json"))
    if configJson.kind == JObject:
      result.certPath = configJson{"tls_cert"}.getStr(result.certPath)
      result.keyPath = configJson{"tls_key"}.getStr(result.keyPath)
  except CatchableError: discard

proc isLoopback(host: string): bool =
  host in ["127.0.0.1", "localhost", "::1"]

proc splitHostPort(address: string): tuple[host: string, port: int] =
  let colonPos = address.rfind(':')
  if colonPos < 0: return ("127.0.0.1", parseInt(address))
  (address[0 ..< colonPos], parseInt(address[colonPos + 1 .. ^1]))

proc call(request: JsonNode): JsonNode =
  ## One request to the running daemon over the Unix socket.
  let daemonSocket = newSocket(Domain.AF_UNIX, SockType.SOCK_STREAM, Protocol.IPPROTO_IP)
  defer: daemonSocket.close()
  daemonSocket.connectUnix(socketPath())
  daemonSocket.send($request & "\n")
  parseJson(daemonSocket.recvLine(timeout = 10_000))

proc cmdRun(args: seq[string]) =
  var httpAddress = httpFromConfig("http", DefaultHttp)
  var plainAddress = httpFromConfig("http_plain", "") # explicit opt-in: unencrypted, tokens travel in clear text
  var allowInsecureHttp = false
  for argIndex, arg in args:
    case arg
    of "--insecure-http": allowInsecureHttp = true
    of "--no-http": (httpAddress, plainAddress) = ("", "")
    of "--verbose": consoleMode = true
    of "--http":
      if argIndex + 1 < args.len: httpAddress = args[argIndex + 1]
    of "--http-plain":
      if argIndex + 1 < args.len: plainAddress = args[argIndex + 1]
    else: discard
  signal(SIGINT, onSignal)
  signal(SIGTERM, onSignal)
  signal(SIGPIPE, SIG_IGN)
  limitArenas()
  createDir(dataDir())
  discard chmod(dataDir().cstring, 0o700)
  logLine("feeddaemon starting, data in " & dataDir())
  startScheduler()
  let (host, port) = if httpAddress.len > 0: splitHostPort(httpAddress) else: ("", 0)
  var (certPath, keyPath) = tlsPaths()
  if not (fileExists(certPath) and fileExists(keyPath)): (certPath, keyPath) = ("", "")
  if port > 0 and certPath.len == 0 and not isLoopback(host) and not allowInsecureHttp:
    quit "refusing plain HTTP on " & host & ": run `feeddaemon cert create` first (or pass --insecure-http)"
  let (plainHost, plainPort) = if plainAddress.len > 0: splitHostPort(plainAddress) else: ("", 0)
  if plainPort > 0 and plainPort == port: quit "http_plain needs its own port (" & $port & " is taken by http)"
  runServers(socketPath(), host, port, certPath, keyPath, plainHost, plainPort)
  sdNotify("STOPPING=1")
  logLine("stopping")
  joinScheduler()

proc cmdToken(args: seq[string]) =
  var args = args
  if args.len >= 2 and args[1] == "--all": args[1] = MonitorAppId
  if args.len < 2 or args[0] notin ["create", "revoke"] or not validTokenTarget(args[1]):
    quit "usage: feeddaemon token create <app_id> [interval_minutes] | token revoke <app_id>  (--all: monitor token)"
  if args[0] == "create":
    let intervalMinutes = if args.len > 2: parseInt(args[2]) else: DefaultInterval
    if intervalMinutes < MinInterval or intervalMinutes > MaxInterval: quit "interval_minutes must be " & $MinInterval & ".." & $MaxInterval
    let response = try: call(%*{"action": "create_token", "app_id": args[1], "interval_minutes": intervalMinutes}) except CatchableError: nil
    if response != nil and response{"ok"}.getBool(): echo response["token"].getStr()
    elif response != nil: quit response{"error"}.getStr("failed")
    else: echo createToken(args[1], intervalMinutes) # daemon not running: write registry.json directly
  else:
    let response = try: call(%*{"action": "revoke_token", "app_id": args[1]}) except CatchableError: nil
    echo "revoked ", (if response != nil: response{"revoked"}.getInt() else: revokeTokens(args[1])), " token(s)"

proc cmdCert(args: seq[string]) =
  if args.len < 1 or args[0] != "create":
    quit "usage: feeddaemon cert create [--ip a.b.c.d] [--days N]"
  var subjectIp = ""
  var validityDays = "825"
  var argIndex = 1
  while argIndex + 1 < args.len:
    case args[argIndex]
    of "--ip": subjectIp = args[argIndex + 1]
    of "--days": validityDays = $parseInt(args[argIndex + 1])
    else: quit "unknown option: " & args[argIndex]
    argIndex += 2
  let (certPath, keyPath) = tlsPaths()
  createDir(certPath.parentDir)
  discard chmod(certPath.parentDir.cstring, 0o700)
  var subjectAltNames = "DNS:localhost,IP:127.0.0.1"
  if getHostname().len > 0: subjectAltNames &= ",DNS:" & getHostname()
  if subjectIp.len > 0: subjectAltNames &= ",IP:" & subjectIp
  let opensslCommand = "openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -sha256" &
            " -days " & validityDays & " -subj /CN=feeddaemon -addext " & quoteShell("subjectAltName=" & subjectAltNames) &
            " -keyout " & quoteShell(keyPath) & " -out " & quoteShell(certPath)
  # nimqc:ignore(sink/exec-shell) reason="days parsed as int, names and paths quoted"
  if execShellCmd(opensslCommand & " 2>/dev/null") != 0: quit "openssl failed (is it installed?)"
  discard chmod(keyPath.cstring, 0o600)
  echo "cert: ", certPath
  # nimqc:ignore(sink/exec-shell) reason="days parsed as int, names and paths quoted"
  discard execShellCmd("openssl x509 -in " & quoteShell(certPath) & " -noout -fingerprint -sha256")

proc cmdPair(args: seq[string]) =
  if args.len == 0:
    let requests = call(%*{"action": "pair_list"}){"requests"}
    if requests == nil or requests.len == 0: echo "no open pairing requests"
    for request in requests:
      echo request["code"].getStr(), "  ", request["app_id"].getStr(), " from ", request["ip"].getStr(),
           (if request["client_name"].getStr().len > 0: " (" & request["client_name"].getStr() & ")" else: ""),
           ", ", request["age_s"].getInt(), " s ago"
    return
  if args.len < 2 or args[0] notin ["allow", "deny"]: quit "usage: feeddaemon pair [allow|deny <code> [interval_minutes]]"
  var request = %*{"action": "pair_answer", "code": args[1], "approve": args[0] == "allow"}
  if args.len > 2: request["interval_minutes"] = %parseInt(args[2])
  let response = call(request)
  if not response{"ok"}.getBool(): quit response{"error"}.getStr("failed")
  echo (if args[0] == "allow": "allowed: " else: "denied: "), response["app_id"].getStr()

proc main() =
  let args = commandLineParams()
  if args.len == 0: quit "usage: feeddaemon run|token|pair|cert|status|apps|refresh|retention (see the header of src/feeddaemon.nim)"
  try:
    case args[0]
    of "run": cmdRun(args[1 .. ^1])
    of "token": cmdToken(args[1 .. ^1])
    of "cert": cmdCert(args[1 .. ^1])
    of "pair": cmdPair(args[1 .. ^1])
    of "status", "apps": echo pretty(call(%*{"action": "status"}))
    of "refresh":
      let appId = if args.len > 1: args[1] else: ""
      if appId.len == 0:
        for id in appIds(): echo id, ": ", call(%*{"action": "refresh", "app_id": id})
      else: echo call(%*{"action": "refresh", "app_id": appId})
    of "retention":
      if args.len > 1: echo call(%*{"action": "set_config", "retention_days": parseInt(args[1])})
      else: echo call(%*{"action": "get_config"})
    else: quit "unknown command: " & args[0]
  except OSError as error:
    quit "daemon not reachable (" & socketPath() & "): " & error.msg

main()
