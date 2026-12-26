## Vim-style key prefixes (counts, `gg`) and `:` command lines, without any GUI, so they can be tested.
##
## Input:  see keyprefix (typed keys), history and jumplist (lists and a new entry), parsing (an entered line), names (a
##         setting) and completion (a line being typed, feed titles, folders).
## Output: see there; this file only passes on these modules, nameposition, the command names and the settings' values stay internal.
import keyprefix, history, jumplist, parsing, names, completion
export keyprefix, history, jumplist, parsing, completion
export names.Categories, names.categoryNames, names.SettingsKeys
