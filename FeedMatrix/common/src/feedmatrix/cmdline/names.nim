## The names the `:` line knows: commands, categories, settings and the settings' values.
##
## Input:  the name of a setting (settingValues); the program's language (categoryNames, language files).
## Output: the lists of names; nothing is changed.
from reader2/settings import Densities, Themes, BlindSearches, ReadViews
from ../prefs/theme import AutoTheme
import ../prefs/language
import gettext_i18n

useDomain "feedmatrix"

const Commands* = ["about", "add", "alert", "del", "export", "folder", "font", "go", "help", "images", "import", "language", "layout", "log", "mouse", "mute", "mv", "quit", "read", "refresh",
                  "ren", "settings", "site", "stale", "stats", "theme", "unmute", "view"]   # runCmd's, without the short q / r and the developer's reload

const Categories* = ["ALL", "STARRED", "READ LATER", "FEATURED", "ERRORS", "SEARCH", "ALERTS"]   # :go names of the rows above the tree, their sign left out; in NavKind's order

proc categoryNames*(): array[Categories.len, string] =
  ## Categories as SOURCES shows them, in the program's language.
  ## Input:  none (the language set)
  ## Output: the names in the order of Categories
  [tr("ALL"), tr("STARRED"), tr("READ LATER"), tr("FEATURED"), tr("ERRORS"), tr("SEARCH"), tr("ALERTS")]

const
  SettingsKeys* = ["bars", "blindsearch", "errors", "featured", "font", "images", "language", "layout", "markabove", "mouse",
                   "navcols", "rank", "readpct", "theme", "view", "workers", "wrap"]   # :settings <name>
  SwitchValues = ["on", "off", "1", "0"]      # of the switches
  SwitchKeys = ["bars", "errors", "images", "markabove", "mouse", "rank", "wrap"]

proc settingValues*(name: string): seq[string] =
  ## What Tab offers after :settings <name>; none for numbers and fonts.
  ## Input:  name: the setting's name in small letters
  ## Output: the values, empty = none to offer
  if name in SwitchKeys: return @SwitchValues
  case name
  of "blindsearch": @BlindSearches
  of "language": languageChoices()
  of "layout": @Densities
  of "theme": @Themes & AutoTheme
  of "view": @ReadViews
  else: @[]
