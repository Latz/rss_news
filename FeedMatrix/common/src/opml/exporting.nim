## Feeds and folders -> OPML text.
##
## Input:  the feeds (folder id, title, url) and folders (id, parent, name) as plain lists, no database.
## Output: the OPML 2.0 document as a string.
import std/[xmltree, tables]

proc exportOpml*(feeds: seq[tuple[folderId: int64, title, url: string]],
                 folders: seq[tuple[id, parent: int64, name: string]]): string =
  ## OPML 2.0 with the folders nested as in the FeedMatrix (importOpml reads them back the same); feeds before subfolders.
  ## Input:  feeds: the feeds, folderId 0 = top level; folders: the folders, parent 0 = top level
  ## Output: the text of the OPML file
  var feedsIn = initTable[int64, seq[int]]()
  var foldersIn = initTable[int64, seq[int]]()
  for index, feed in feeds: feedsIn.mgetOrPut(feed.folderId, @[]).add index
  for index, folder in folders: foldersIn.mgetOrPut(folder.parent, @[]).add index
  var body = ""
  proc addLevel(parent: int64, indent: string) =
    ## Writes the feeds and subfolders of one folder.
    ## Input:  parent: the folder's id, 0 = top level; indent: spaces before each line
    ## Output: the lines appended to `body`
    for index in feedsIn.getOrDefault(parent):
      let name = xmltree.escape(if feeds[index].title.len > 0: feeds[index].title else: feeds[index].url)
      body.add indent & "<outline type=\"rss\" text=\"" & name & "\" title=\"" & name & "\" xmlUrl=\"" &
               xmltree.escape(feeds[index].url) & "\"/>\n"
    for index in foldersIn.getOrDefault(parent):
      let name = xmltree.escape(folders[index].name)
      body.add indent & "<outline text=\"" & name & "\" title=\"" & name & "\">\n"
      addLevel(folders[index].id, indent & "  ")
      body.add indent & "</outline>\n"
  addLevel(0, "    ")
  "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\">\n  <head><title>FeedMatrix feeds</title></head>\n  <body>\n" &
    body & "  </body>\n</opml>\n"
