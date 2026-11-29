## "Start automatically with Windows": a per-user Run-key entry. The registry is the source of truth
## (nothing is stored in settings.json).

import winim/lean

const
  RunKey = r"Software\Microsoft\Windows\CurrentVersion\Run"   # per-user autostart registry key
  ValueName = "Newsboard"                                      # our entry's name inside it

proc exePath(): string =
  var buf: array[520, WCHAR]
  discard GetModuleFileNameW(0, cast[LPWSTR](addr buf[0]), 520)
  $cast[WideCString](addr buf[0])

proc isAutostart*(): bool =
  ## Only the size is queried (no buffer), which is enough to test existence.
  var size: DWORD = 0
  RegGetValueW(HKEY_CURRENT_USER, RunKey, ValueName, RRF_RT_REG_SZ, nil, nil, addr size) == 0

proc setAutostart*(enabled: bool) =
  ## Adds (on) or removes (off) the Run entry. Silently does nothing if the key can't be opened.
  discard enabled
  var key: HKEY
  if RegOpenKeyExW(HKEY_CURRENT_USER, RunKey, 0, KEY_SET_VALUE, addr key) != 0: return
  if on:
    let cmd = newWideCString("\"" & exePath() & "\"")   # quoted: the path may contain spaces
    discard RegSetValueExW(key, ValueName, 0, REG_SZ, cast[ptr BYTE](unsafeAddr cmd[0]),
                           DWORD((cmd.len + 1) * 2))   # size in bytes incl. the terminating NUL
  else:
    discard RegDeleteValueW(key, ValueName)
  discard RegCloseKey(key)
