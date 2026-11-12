## The light / dark choice the user makes (pure; the platforms' gfx/theme modules add the system's current setting).

type ThemeMode* = enum
  tmAuto = "auto"      ## follows the system's colour setting
  tmLight = "light"
  tmDark = "dark"

func parseThemeMode*(text: string): ThemeMode =
  case text
  of "light": tmLight
  of "dark": tmDark
  else: tmAuto

func nextMode*(mode: ThemeMode): ThemeMode =
  ## The manual switch: auto -> light -> dark -> auto.
  case mode
  of tmAuto: tmLight
  of tmLight: tmDark
  of tmDark: tmAuto
