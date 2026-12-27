## The story shown in READ and its text: from the feed, or its page from the text loader.
##
## Input:  the selected headline, the feed's view, cached pages in the database, pages the loader finished (collectTexts).
## Output: readRow, body, full, loading and the lead picture in the shared state; pages and pictures asked for ahead; the story
##         marked read. readContent: the text to show.
import std/sets
import queries/queries, fulltext
import reader2/textloader
import win
import ../state/state, ../model/model
import pictures
import gettext_i18n

useDomain "feedmatrix"

proc cachedPage(id: int64): tuple[found: bool, text: string, links: seq[string]] =
  ## The cached page text. Found = false for a text cached before link addresses were stored (it has link marks but no
  ## addresses): it is fetched again, else its links cannot be opened.
  ## Input:  id: the story's id
  ## Output: found, the text and the addresses of its links
  let cached = database.cachedText(id)
  let links = database.cachedLinks(id)
  (cached.found and not (LinkOn in cached.text and links.len == 0), cached.text, links)

proc queuePage*(storyIndex, priority: int) =
  ## Loads a story's page in the background, so its text is ready when it is shown.
  ## Input:  storyIndex: index into view, may be out of range; priority: smaller = sooner
  ## Output: the request queued, requested; nothing when the page is cached or not wanted
  if storyIndex notin 0 ..< view.len: return
  let id = view[storyIndex].id
  if id in requested:
    queueText(hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
    return
  if cachedPage(id).found: return
  let storyContent = database.storyBody(id)
  if storyContent.url.len == 0 or not wantsPage(storyContent.text, viewOf(view[storyIndex].feedId)): return
  if storyIndex != selectedStoryIndex and storyContent.text.len >= FeedFullChars: return   # long feed text: its page (for the paragraphs) only once selected
  requested.incl id
  queueText(hwnd, id, storyContent.url, priority)

proc syncRead*() =
  ## The READ pane follows the selected story; shown in READ counts as read.
  ## While SOURCES has the focus it stays empty: a story shows once the user is in the headlines (key or click).
  ## Input:  none (selection, focus)
  ## Output: readRow, readFor, body, full, loading and leadPicture; pages and pictures requested; the story marked read
  if selectedStoryIndex >= view.len or focus == pSources:
    readFor = 0
    return
  if view[selectedStoryIndex].id == readFor: return
  readRow = view[selectedStoryIndex]
  readFor = readRow.id
  readFirstVisibleLine = 0
  readKey = ""
  body = database.storyBody(readFor)
  let cached = cachedPage(readFor)
  full = cached.text
  loadedPageLinks = cached.links
  loading = not cached.found and body.url.len > 0 and wantsPage(body.text, viewOf(readRow.feedId))
  for offset in 0 .. Prefetch: queuePage(selectedStoryIndex + offset, ReadingPriority + offset)
  beginPictures()
  leadPicture = database.storyImageUrl(readFor)
  for offset in 0 .. Prefetch:   # lead pictures of this story and the next ones; those in the text follow with it
    let storyIndex = selectedStoryIndex + offset
    if storyIndex < view.len and picturesOn(view[storyIndex].feedId):
      requestPicture(if offset == 0: leadPicture else: database.storyImageUrl(view[storyIndex].id), ReadingPriority - 1 + offset)
  if showRead and picked: markRead(selectedStoryIndex, true)
  picked = false

proc collectTexts*() =
  ## Takes the pages loaded since the last frame.
  ## Input:  none (pollText)
  ## Output: the texts in the store; full, loadedPageLinks and loading for the story shown; statusMessage after an error
  for done in pollText():
    if done.head: continue
    if done.error.len == 0: database.storeText(done.id, done.text, done.images, done.links)
    else: requested.excl done.id   # errors are not cached: the next selection tries again
    if done.id == readFor:
      full = done.text
      loadedPageLinks = done.links
      loading = false
      if done.error.len > 0: statusMessage = tr("full text: $1", [done.error])

proc pageShown*(): bool =
  ## READ shows the text of the article page, not the feed's.
  ## Input:  none (the story shown and its view)
  ## Output: true: the page's text
  let readView = viewOf(readRow.feedId)
  case readView
  of rvFeed: false
  of rvText, rvStory: full.len > 0
  else: wantsPage(body.text, readView) and preferPage(body.text, full)

proc readContent*(): string =
  ## The text READ shows.
  ## Feed: the feed text. Text / Story: the page text (the feed's while there is none). Auto: the longer of both,
  ## the feed's alone when it is complete.
  ## Input:  none (the story shown and its view)
  ## Output: the text with style, link and picture marks
  if pageShown(): full else: body.text
