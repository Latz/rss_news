## "Start automatically with Windows": a per-user Run-key entry. The registry
## is the source of truth; Config.autostart only mirrors it for export/import.

import winim/lean

const
  RunKey    = r"Software\Microsoft\Windows\CurrentVersion\Run"   # per-user autostart registry key
  ValueName = "InfoDrift"                                       # our entry's name inside it

proc exePath(): string =
  ## Full path of the running executable (what the Run entry should launch).
  var buf: array[520, WCHAR]
  discard GetModuleFileNameW(0, cast[LPWSTR](addr buf[0]), 520)
  $cast[WideCString](addr buf[0])

proc isAutostart*(valueName = ValueName): bool =
  ## True when the Run key has our entry. Only the size is queried (no buffer),
  ## which is enough to test existence. `valueName` is overridable for tests.
  var size: DWORD = 0
  RegGetValueW(HKEY_CURRENT_USER, RunKey, valueName, RRF_RT_REG_SZ, nil, nil, addr size) == 0

const OldValueName = "Midashigawa"   # the entry's name before the rename to InfoDrift

proc setAutostart*(enabled: bool, valueName = ValueName) =
  ## Adds (on) or removes (off) the Run entry. Silently does nothing if the key
  ## can't be opened.
  var key: HKEY
  if RegOpenKeyExW(HKEY_CURRENT_USER, RunKey, 0, KEY_SET_VALUE, addr key) != 0: return
  if enabled:
    let cmd = newWideCString("\"" & exePath() & "\"")   # quoted: the path may contain spaces
    discard RegSetValueExW(key, valueName, 0, REG_SZ, cast[ptr BYTE](unsafeAddr cmd[0]),
                           DWORD((cmd.len + 1) * 2))   # size in bytes incl. the terminating NUL
  else:
    discard RegDeleteValueW(key, valueName)
  discard RegCloseKey(key)

proc migrateAutostart*() =
  ## After the rename: an autostart entry under the old name is moved to the new one (pointing at this exe).
  if isAutostart(OldValueName):
    setAutostart(false, OldValueName)
    setAutostart(true)
