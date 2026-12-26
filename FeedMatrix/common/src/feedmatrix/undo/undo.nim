## Ctrl-Z: the last 100 changes the user made (read / star, feeds and folders added, renamed, deleted), each one can be
## taken back alone.
##
## Input:  see recording (a change, a feed or folder to be deleted) and restoring (an entry of the log).
## Output: see there; this file only passes on the two modules, the snapshot helpers stay internal.
import recording, restoring
export restoring
export recording except scalar
