## Fetching (own fetcher or the feed daemon), settings.json / feeds.json reloads, the settings window.
##
## Input:  see ownfetch (feeds), daemonevents (the daemon's events), filereload (the two files), settingswindow (its result).
## Output: see there; this file only passes on the four modules, their shared helpers stay internal.
import ownfetch, daemonevents, filereload, settingswindow
export filereload, settingswindow
export ownfetch except turnIcon
export daemonevents except daemonInfo
