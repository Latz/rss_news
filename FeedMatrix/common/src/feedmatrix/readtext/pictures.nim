## Pictures in READ for the feeds switched to show them (feed.images, `i`, `:images`): reader2's image loader fetches,
## caches and decodes them on its threads; here the decoded pixels of the stories around the selection and their
## Direct2D bitmaps (made on first draw, dropped with their story or a new render target).
##
## Input:  picture addresses with a priority, what the image loader finished (collectPictures), a feed id.
## Output: decoded (pixels) and failedPictures; a picture's bitmap for drawing, nil while it is not there; whether a feed shows
##         its pictures.
import std/[tables, sets]
import reader2/imageloader
import gfx
import win
import ../state/state

const
  MinPictureSide = 40             # smaller ones are icons, buttons or counting pixels: not shown
  PollPerFrame = 8

var
  decoded*: Table[string, Pixels]  # address -> pixels at reading size (at most imageloader.FullWidth wide); data "" once uploaded
  failedPictures*: HashSet[string] # not loadable, not a picture or too small: not asked for again
  askedPictures: HashSet[string]   # handed to the loader (waiting, loading or done)
  wantedPictures: HashSet[string]  # asked for since the selection last changed: what the loader brings is kept
  bitmaps: Table[string, pointer]
  bitmapGeneration = -1

proc feedPictures*(feedId: int64): bool =
  ## The feed's own setting (kept while :images all is on).
  ## Input:  feedId: the feed's id
  ## Output: true: its pictures are switched on; false also for an unknown feed
  for feed in feedList:
    if feed.id == feedId: return feed.images

proc picturesOn*(feedId: int64): bool =
  ## Switched on for all feeds, or for this one.
  ## Input:  feedId: the feed's id
  ## Output: true: READ shows the feed's pictures
  if imagesAll: return true
  for feed in feedList:
    if feed.id == feedId: return feed.images

proc setPictureCache*(dir: string) =
  ## Sets the folder the loader keeps its pictures in.
  ## Input:  dir: the folder
  ## Output: the loader's setting
  setImageCache(dir)

proc requestPicture*(url: string, priority: int) =
  ## Asks the loader for `url` (again: it moves up in the queue); a decoded or failed one is not asked for.
  ## Input:  url: the picture's address, "" is ignored; priority: smaller = sooner
  ## Output: the request queued, wantedPictures
  if url.len == 0: return
  wantedPictures.incl url
  if url in decoded or url in failedPictures: return
  queueImage(hwnd, url, priority, thumb = false, onlyRaise = url in askedPictures)
  askedPictures.incl url

proc forget(url: string) =
  ## Frees a picture; it can be asked for again.
  ## Input:  url: the picture's address
  ## Output: decoded, askedPictures and bitmaps without it
  decoded.del url
  askedPictures.excl url
  if url in bitmaps:
    releaseBitmap(bitmaps[url])
    bitmaps.del url

proc beginPictures*() =
  ## The selection changed: what the last one asked for stays (the new story was prefetched with it), the rest goes;
  ## the requests that follow make the new set.
  ## Input:  none (wantedPictures)
  ## Output: the pictures no longer wanted freed, wantedPictures empty
  var drop: seq[string]
  for url in decoded.keys:
    if url notin wantedPictures: drop.add url
  for url in drop: forget(url)
  wantedPictures.clear()

proc collectPictures*() =
  ## What the loader finished since the last frame.
  ## Input:  none (pollImages)
  ## Output: decoded, failedPictures; a repaint request when more are waiting
  let (loaded, more) = pollImages(PollPerFrame)
  for done in loaded:
    if done.failed or done.full.width < MinPictureSide or done.full.height < MinPictureSide: failedPictures.incl done.url
    elif done.url in wantedPictures: decoded[done.url] = done.full
    else: askedPictures.excl done.url   # not needed any more: asked for again when it is
  if more: invalidate()

proc dropBitmaps() =
  ## A new render target: the old bitmaps cannot be drawn on it.
  ## Input:  none (bitmaps, decoded)
  ## Output: bitmaps empty, bitmapGeneration; the uploaded pictures asked for again
  for bitmap in bitmaps.values: releaseBitmap(bitmap)
  bitmaps.clear()
  bitmapGeneration = gfxGeneration()
  var uploaded: seq[string]   # their pixels went with the upload: loaded again (from the disk cache)
  for picture, pixels in decoded:
    if pixels.data.len == 0: uploaded.add picture
  for picture in uploaded: forget(picture)
  if uploaded.len > 0: invalidate()

proc bitmapFor*(url: string): pointer =
  ## The picture's bitmap on the current render target; nil while it is not decoded.
  ## Input:  url: the picture's address
  ## Output: the bitmap or nil; it belongs to this file, the caller must not free it
  if gfxGeneration() != bitmapGeneration: dropBitmaps()
  result = bitmaps.getOrDefault(url)
  if result == nil and url in decoded and decoded[url].data.len > 0:
    result = gfxBitmap(addr decoded[url].data[0], decoded[url].width, decoded[url].height)
    if result != nil:
      bitmaps[url] = result
      decoded[url].data = ""   # the bitmap holds the pixels now (a second copy, ~2.7 MB per picture); the size stays for the layout
