## feeds.json: the subscriptions as a file a person (or another tool) can edit, and the two ways between it and the store.
## The store stays the truth for stories and their state; the file holds only what is subscribed:
##   {"version": 1, "folders": [["News"], ["News", "Tech"]], "feeds": [{"url": "...", "title": "...", "folder": ["News", "Tech"]}]}
## A folder is the list of names from the top; "folders" also keeps the empty ones. `title` and `folder` are optional, a feed
## may also be a plain address string. Applying a file makes the store match it: a feed that is not in the file is deleted
## with its stories (as in the settings window), a folder that is not in it goes too.
##
## Input:  see exporting (database), applying (database and JSON text), atomicfile (path and text).
## Output: see there; this file only passes on the three modules, parsing stays internal.
import exporting, applying, atomicfile
export exporting, applying, atomicfile
