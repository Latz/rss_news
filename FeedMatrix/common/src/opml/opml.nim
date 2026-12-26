## OPML import into the FeedMatrix store and export; the scanner is feedcore/opml.
##
## Input:  see importing (database and OPML text), exporting (feed and folder lists), folderpath (database and names).
## Output: see there; this file only passes on the three modules and feedcore/opml.
import feedcore/opml as sharedopml
import folderpath, importing, exporting
export sharedopml, folderpath, importing, exporting
