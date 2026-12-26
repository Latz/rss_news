## SQLite store of the FeedMatrix: folders, feeds, stories.
##
## Input:  see opening (path), subscriptions (database and feed or folder), search (database and words).
## Output: see there; this file only passes on the three modules and sqlite, the schema stays internal.
import sqlite
import opening, subscriptions, search
export sqlite, opening, subscriptions, search
