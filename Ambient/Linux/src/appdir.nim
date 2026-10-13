import std/os

proc appDir*(): string =
  ## feeds.txt, the state file and feeds.db: $XDG_CONFIG_HOME/glancenews (default ~/.config/glancenews)
  result = getEnv("XDG_CONFIG_HOME", getHomeDir() / ".config") / "glancenews"
  try: createDir(result)
  except OSError: discard
