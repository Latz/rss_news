## feeddaemon - Linux user daemon. Fetches feeds for local apps (Unix socket) and remote clients
## (HTTP + push stream) and keeps the articles in ~/.local/share/feeddaemon/store.db.
##
##   feeddaemon run [--http host:port] [--no-http] [--insecure-http] [--verbose]   run in the foreground (what the systemd unit does)
##   feeddaemon cert create [--ip a.b.c.d] [--days N]            self-signed TLS cert in <data>/tls, prints its SHA-256 fingerprint
##   feeddaemon token create <app_id> [interval_minutes]         new bearer token for a remote client
##   feeddaemon token revoke <app_id>
##   feeddaemon status | apps | refresh [app_id]                 talk to the running daemon
##   feeddaemon retention [days]                                 show / set retention (0 = keep forever)
import std/[os, osproc, json, strutils, posix, net, nativesockets]
import ./feeddaemon/[common, registry, scheduler, server]

const
  DefaultHttp = "127.0.0.1:8765"

proc onSignal(sig: cint) {.noconv.} = requestStop()

proc httpFromConfig(): string =
  result = DefaultHttp
  try:
    let n = parseJson(readFile(dataDir() / "config.json"))
    if n.kind == JObject: result = n{"http"}.getStr(result)
  except CatchableError: discard

proc tlsPaths(): tuple[cert, key: string] =
  result = (dataDir() / "tls" / "cert.pem", dataDir() / "tls" / "key.pem")
  try:
    let n = parseJson(readFile(dataDir() / "config.json"))
    if n.kind == JObject:
      result.cert = n{"tls_cert"}.getStr(result.cert)
      result.key = n{"tls_key"}.getStr(result.key)
  except CatchableError: discard

proc isLoopback(host: string): bool =
  host in ["127.0.0.1", "localhost", "::1"]

proc splitHostPort(s: string): tuple[host: string, port: int] =
  let i = s.rfind(':')
  if i < 0: return ("127.0.0.1", parseInt(s))
  (s[0 ..< i], parseInt(s[i + 1 .. ^1]))

proc call(req: JsonNode): JsonNode =
  ## One request to the running daemon over the Unix socket.
  let s = newSocket(Domain.AF_UNIX, SockType.SOCK_STREAM, Protocol.IPPROTO_IP)
  defer: s.close()
  s.connectUnix(socketPath())
  s.send($req & "\n")
  parseJson(s.recvLine(timeout = 10_000))

proc cmdRun(args: seq[string]) =
  var http = httpFromConfig()
  var insecure = false
  for i, a in args:
    case a
    of "--insecure-http": insecure = true
    of "--no-http": http = ""
    of "--verbose": consoleMode = true
    of "--http":
      if i + 1 < args.len: http = args[i + 1]
    else: discard
  signal(SIGINT, onSignal)
  signal(SIGTERM, onSignal)
  signal(SIGPIPE, SIG_IGN)
  limitArenas()
  createDir(dataDir())
  discard chmod(dataDir().cstring, 0o700)
  logLine("feeddaemon starting, data in " & dataDir())
  startScheduler()
  let (host, port) = if http.len > 0: splitHostPort(http) else: ("", 0)
  var (cert, key) = tlsPaths()
  if not (fileExists(cert) and fileExists(key)): (cert, key) = ("", "")
  if port > 0 and cert.len == 0 and not isLoopback(host) and not insecure:
    quit "refusing plain HTTP on " & host & ": run `feeddaemon cert create` first (or pass --insecure-http)"
  runServers(socketPath(), host, port, cert, key)
  sdNotify("STOPPING=1")
  logLine("stopping")
  joinScheduler()

proc cmdToken(args: seq[string]) =
  if args.len < 2 or args[0] notin ["create", "revoke"] or not validAppId(args[1]):
    quit "usage: feeddaemon token create <app_id> [interval_minutes] | token revoke <app_id>"
  if args[0] == "create":
    let interval = if args.len > 2: parseInt(args[2]) else: DefaultInterval
    if interval < MinInterval or interval > MaxInterval: quit "interval_minutes must be " & $MinInterval & ".." & $MaxInterval
    let r = try: call(%*{"action": "create_token", "app_id": args[1], "interval_minutes": interval}) except CatchableError: nil
    if r != nil and r{"ok"}.getBool(): echo r["token"].getStr()
    elif r != nil: quit r{"error"}.getStr("failed")
    else: echo createToken(args[1], interval) # daemon not running: write registry.json directly
  else:
    let r = try: call(%*{"action": "revoke_token", "app_id": args[1]}) except CatchableError: nil
    echo "revoked ", (if r != nil: r{"revoked"}.getInt() else: revokeTokens(args[1])), " token(s)"

proc cmdCert(args: seq[string]) =
  if args.len < 1 or args[0] != "create":
    quit "usage: feeddaemon cert create [--ip a.b.c.d] [--days N]"
  var ip = ""
  var days = "825"
  var i = 1
  while i + 1 < args.len:
    case args[i]
    of "--ip": ip = args[i + 1]
    of "--days": days = $parseInt(args[i + 1])
    else: quit "unknown option: " & args[i]
    i += 2
  let (cert, key) = tlsPaths()
  createDir(cert.parentDir)
  discard chmod(cert.parentDir.cstring, 0o700)
  var san = "DNS:localhost,IP:127.0.0.1"
  if getHostname().len > 0: san &= ",DNS:" & getHostname()
  if ip.len > 0: san &= ",IP:" & ip
  let cmd = "openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -sha256" &
            " -days " & days & " -subj /CN=feeddaemon -addext " & quoteShell("subjectAltName=" & san) &
            " -keyout " & quoteShell(key) & " -out " & quoteShell(cert)
  if execShellCmd(cmd & " 2>/dev/null") != 0: quit "openssl failed (is it installed?)"
  discard chmod(key.cstring, 0o600)
  echo "cert: ", cert
  discard execShellCmd("openssl x509 -in " & quoteShell(cert) & " -noout -fingerprint -sha256")

proc main() =
  let args = commandLineParams()
  if args.len == 0: quit "usage: feeddaemon run|token|cert|status|apps|refresh|retention (see the header of src/feeddaemon.nim)"
  try:
    case args[0]
    of "run": cmdRun(args[1 .. ^1])
    of "token": cmdToken(args[1 .. ^1])
    of "cert": cmdCert(args[1 .. ^1])
    of "status", "apps": echo pretty(call(%*{"action": "status"}))
    of "refresh":
      let app = if args.len > 1: args[1] else: ""
      if app.len == 0:
        for id in appIds(): echo id, ": ", call(%*{"action": "refresh", "app_id": id})
      else: echo call(%*{"action": "refresh", "app_id": app})
    of "retention":
      if args.len > 1: echo call(%*{"action": "set_config", "retention_days": parseInt(args[1])})
      else: echo call(%*{"action": "get_config"})
    else: quit "unknown command: " & args[0]
  except OSError as e:
    quit "daemon not reachable (" & socketPath() & "): " & e.msg

main()
