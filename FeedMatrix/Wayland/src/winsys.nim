## Linux stand-in for common/Windows/winsys, for the modules shared with Windows that import it by name
## (reader2's settings.nim, FeedMatrix's prefs.nim). Only what they use: the daemon token is kept as typed (Windows encrypts
## it with DPAPI for the user); feedmatrix.nim makes its folder ~/.config/feedmatrix readable by the user only instead.
## Autostart: an XDG autostart entry instead of the Run key.
##
## Input:  a token to keep or read back; the autostart entry's name and whether it is wanted.
## Output: the token ("" for one encrypted by Windows); the .desktop file in the autostart folder, or whether it is there.
import std/[os, strutils]

const SecretPrefix* = "dpapi:"

proc protectSecret*(plain: string): string =
  ## On Linux a secret is stored as it is; the folder's rights protect it.
  ## Input:  plain: the secret
  ## Output: `plain`
  discard plain
  plain

proc unprotectSecret*(stored: string): string =
  ## A DPAPI value (a settings file from Windows) cannot be decrypted here: "" = enter it again.
  ## Input:  stored: the value from the settings file
  ## Output: the secret
  if stored.startsWith(SecretPrefix): "" else: stored

# ---------------------------------------------------------------- autostart (XDG instead of the Run key)
const AutostartDesktopId = "de.latz.feedmatrix"   # the app id: the entry is <id>.desktop, as the installed desktop file

proc autostartFile*(valueName: string): string =
  ## `$XDG_CONFIG_HOME/autostart/de.latz.feedmatrix.desktop` (`valueName` is the Run-key name on Windows; only "feedmatrix" here).
  ## Input:  valueName: as above
  ## Output: the path
  let config = getEnv("XDG_CONFIG_HOME", getHomeDir() / ".config")
  config / "autostart" / (if valueName == "feedmatrix": AutostartDesktopId else: valueName) & ".desktop"

proc isAutostart*(valueName: string): bool =
  ## "Start with the session": the autostart entry exists and is not switched off (the file is the truth).
  ## Input:  valueName: see autostartFile
  ## Output: true: the program starts with the session
  let path = autostartFile(valueName)
  if not fileExists(path): return false
  try:
    for line in readFile(path).splitLines():
      let l = line.strip().toLowerAscii()
      if l == "hidden=true" or l == "x-kde-autostart-enabled=false" or l == "x-gnome-autostart-enabled=false": return false
    true
  except IOError: false

proc setAutostart*(valueName: string, enabled: bool) =
  ## Writes (pointing at the running program, with --autostart: it syncs with Windows first) or removes the
  ## autostart entry; errors are ignored like on Windows.
  ## Input:  valueName: see autostartFile; enabled: true = start with the session
  ## Output: the autostart entry
  let path = autostartFile(valueName)
  try:
    if enabled:
      createDir(path.parentDir)
      let exe = getAppFilename()
      let command = if ' ' in exe: "\"" & exe & "\"" else: exe
      writeFile(path, "[Desktop Entry]\nType=Application\nName=FeedMatrix\nComment=Dense, keyboard-first RSS/Atom reader\n" &
                      "Exec=" & command & " --autostart\nIcon=de.latz.feedmatrix\nTerminal=false\nX-GNOME-Autostart-enabled=true\n")
    else:
      removeFile(path)
  except OSError, IOError: discard
