## Linux stand-in for common/Windows/winsys, for the modules shared with Windows that import it by name
## (reader2's settings.nim, reader's prefs.nim). Only what they use: the daemon token is kept as typed (Windows encrypts
## it with DPAPI for the user); reader.nim makes its folder ~/.config/reader readable by the user only instead.
import std/strutils

const SecretPrefix* = "dpapi:"

proc protectSecret*(plain: string): string = plain

proc unprotectSecret*(stored: string): string =
  ## A DPAPI value (a settings file from Windows) cannot be decrypted here: "" = enter it again.
  if stored.startsWith(SecretPrefix): "" else: stored
