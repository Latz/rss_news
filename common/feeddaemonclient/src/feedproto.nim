## Constants the feeddaemon and its clients must agree on (see feeddaemon/API.md).
## Pure std, so the daemon and every client can import it.
import std/[os, strutils]

const
  DefaultPipe* = r"\\.\pipe\FeedDaemonPipe"
  NotReachable* = "daemon not reachable"

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8766" -> "http://host:8766"; trailing slashes and a pasted "/rpc" are dropped. "" stays "".
  result = url.strip
  if result.len == 0: return
  if "://" notin result: result = "http://" & result
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  while result.endsWith("/"): result.setLen(result.len - 1)

proc pipeName*(): string =
  ## Windows: FEEDDAEMON_PIPE overrides the name (tests run their own daemon next to the installed one).
  let overridePath = getEnv("FEEDDAEMON_PIPE")
  if overridePath.len > 0: overridePath else: DefaultPipe

proc socketPath*(): string =
  ## Linux: the daemon's local Unix socket ($XDG_RUNTIME_DIR/feeddaemon.sock); FEEDDAEMON_SOCKET overrides it.
  let overridePath = getEnv("FEEDDAEMON_SOCKET")
  if overridePath.len > 0: return overridePath
  let runtime = getEnv("XDG_RUNTIME_DIR")
  (if runtime.len > 0: runtime else: getTempDir()) / "feeddaemon.sock"   # getTempDir: the daemon's own fallback (honours TMPDIR)
