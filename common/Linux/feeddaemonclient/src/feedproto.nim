## Constants the feeddaemon and its clients must agree on (see feeddaemon/Linux/README.md).
## Pure std, so the daemon and every client can import it.
import std/os

const
  NotReachable* = "daemon not reachable"

proc socketPath*(): string =
  ## The daemon's local Unix socket ($XDG_RUNTIME_DIR/feeddaemon.sock); FEEDDAEMON_SOCKET overrides it
  ## (tests run their own daemon next to the installed one).
  let overridePath = getEnv("FEEDDAEMON_SOCKET")
  if overridePath.len > 0: return overridePath
  let runtime = getEnv("XDG_RUNTIME_DIR")
  (if runtime.len > 0: runtime else: "/tmp") / "feeddaemon.sock"
