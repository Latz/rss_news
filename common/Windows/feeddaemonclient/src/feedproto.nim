## Constants the feeddaemon and its clients must agree on (see feeddaemon/Windows/README.md).
## Pure std, so the daemon and every client can import it.
import std/os

const
  DefaultPipe* = r"\\.\pipe\FeedDaemonPipe"
  NotReachable* = "daemon not reachable"

proc pipeName*(): string =
  ## FEEDDAEMON_PIPE overrides the name (tests run their own daemon next to the installed one).
  let n = getEnv("FEEDDAEMON_PIPE")
  if n.len > 0: n else: DefaultPipe
