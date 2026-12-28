## Fetching (own fetcher or the feed daemon), settings.json / feeds.json reloads, the settings window.
##
## Input:  see ownfetch (feeds), daemonevents (the daemon's events), filereload (the two files), settingswindow (its result),
##         searchcounting (the saved searches), alerting (messages for new stories).
## Output: see there; this file only passes on the six modules, their shared helpers stay internal.
import ownfetch, daemonevents, filereload, settingswindow, searchcounting, alerting
export alerting.alertStories, alerting.alertMessage, alerting.alertNew, alerting.showStartAlerts
export filereload, settingswindow, searchcounting
export ownfetch except turnIcon
export daemonevents except daemonInfo
