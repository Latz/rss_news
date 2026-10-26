## The "mark/remove headlines as old" settings turned into the seconds the
## ticker widget works with. "Remove" mode auto-expires old items; "dim" mode
## leaves them in and only recolors them -- at most one of the two is non-zero.

proc configuredMaxAgeSeconds*(days, hours: int): int =
  ## The "mark item as old after" threshold from Settings, in seconds.
  days * 86400 + hours * 3600

proc removeAfterSeconds*(removeOldItems: bool, maxAgeSeconds: int): int =
  if removeOldItems: maxAgeSeconds else: 0

proc dimOldAfterSeconds*(removeOldItems: bool, maxAgeSeconds: int): int =
  if removeOldItems: 0 else: maxAgeSeconds

proc ageSettingsChanged*[T](before, after: T): bool =
  ## Whether the age-related fields differ between two configs of any type
  ## that has ageBasis/removeOldItems/oldAfterDays/oldAfterHours -- used to
  ## decide whether a settings save needs an immediate refresh (remove mode
  ## only filters at fetch time).
  before.ageBasis != after.ageBasis or before.removeOldItems != after.removeOldItems or
    before.oldAfterDays != after.oldAfterDays or before.oldAfterHours != after.oldAfterHours
