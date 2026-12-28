## Picture addresses: the sizes of one picture are one picture; Wix placeholders become the sharp picture.
import std/strutils

proc digitsStart(stem: string, stop: int): int =
  ## Where the digits that end before `stop` begin; `stop` if there are none.
  result = stop
  while result > 0 and stem[result - 1] in Digits: dec result

proc withoutSizeSuffix(stem: string): string =
  ## WordPress names its resized and cropped copies `name-1152x648.png`, some CDNs add `-<digits>` after that:
  ## "name-1152x648-1793391748" and "name-640x422" are both "name".
  var heightEnd = stem.len
  let last = digitsStart(stem, heightEnd)
  if last > 0 and last < heightEnd and stem[last - 1] == '-' and (last < 2 or stem[last - 2] in Digits):   # "-<digits>" after a size
    heightEnd = last - 1
  let heightStart = digitsStart(stem, heightEnd)
  if heightStart == heightEnd or heightStart == 0 or stem[heightStart - 1] != 'x': return stem
  let widthEnd = heightStart - 1
  let widthStart = digitsStart(stem, widthEnd)
  if widthStart == widthEnd or widthStart == 0 or stem[widthStart - 1] != '-': return stem
  stem[0 ..< widthStart - 1]

proc wixMedia*(url: string): string =
  ## A Wix picture without its transform (`/v1/fit/w_1000,…/file.png`, `/v1/fill/w_980,…/name.jpg`): the original
  ## `…/media/<id>`; "" for any other address.
  const Marker = "wixstatic.com/media/"
  let start = url.find(Marker)
  if start < 0: return ""
  let idEnd = url.find({'/', '?', '#'}, start + Marker.len)
  if idEnd < 0: url else: url[0 ..< idEnd]

proc wixSharp*(url: string): string =
  ## Wix pages carry a blurred 147 px placeholder (`/v1/fill/w_147,h_98,…,blur_2,…/name`) in `src` and load the real
  ## picture by script: the same picture at 1200 px, same proportions, no blur.
  # shortcut: only Wix; other lazy loaders keep their placeholder, add them when a page needs it
  result = url
  const Fill = "/v1/fill/w_"
  let start = url.find(Fill)
  if wixMedia(url).len == 0 or start < 0: return
  let nameStart = url.find('/', start + Fill.len)
  if nameStart < 0 or "blur_" notin url[start ..< nameStart]: return
  let sizes = url[start + Fill.len ..< nameStart].split(',')
  if sizes.len < 2 or not sizes[1].startsWith("h_"): return
  try:
    let (w, h) = (parseInt(sizes[0]), parseInt(sizes[1][2 .. ^1]))
    if w > 0 and h > 0: result = url[0 ..< start] & "/v1/fill/w_1200,h_" & $(1200 * h div w) & ",al_c,q_85" & url[nameStart .. ^1]
  except ValueError: discard

proc imageKey*(url: string): string =
  ## One picture in several sizes: the query (`?width=1200` / `?w=800`) and a size suffix in the file name
  ## (`-1152x648`) are not part of its identity -- but only for a path that names an image file; other addresses
  ## (`img.php?id=7`) stay whole. A Wix picture is its media id, whatever the transform.
  let wix = wixMedia(url)
  if wix.len > 0: return wix
  let cut = url.find({'?', '#'})
  let path = if cut < 0: url else: url[0 ..< cut]
  let lower = path.toLowerAscii()
  for ext in [".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif"]:
    if lower.endsWith(ext):
      return withoutSizeSuffix(path[0 ..< path.len - ext.len]) & ext
  url

proc addImage*(into: var seq[string], url: string) =
  if url.len == 0: return
  for known in into:
    if imageKey(known) == imageKey(url): return
  into.add url
