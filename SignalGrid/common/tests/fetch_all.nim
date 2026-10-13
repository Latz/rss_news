## Live check: fetch + parse every default feed.  nim c -r --path:../Linux/src tests/fetch_all.nim
import std/[strutils, times, os]
import http                      # the platform backend: put Windows/src or Linux/src on the path
import ../src/[feedparse, types]

doAssert httpPreload()
let now = getTime().toUnix
for line in readFile(currentSourcePath().parentDir.parentDir / "feeds.txt").splitLines:
  if line.strip.startsWith("#"): continue
  let p = line.split('|')
  if p.len != 3: continue
  let url = p[2].strip
  let t0 = epochTime()
  let r = httpGet(url, "", "")
  let ms = int((epochTime() - t0) * 1000)
  if r.err.len > 0:
    echo p[1].strip.alignLeft(16), " ERR ", r.err, " (", ms, "ms)"
    continue
  let items = parseFeed(r.body, url, now)
  var sample = ""
  if items.len > 0:
    sample = items[0].title.fit(50) & " | age " & $((now - items[0].t) div 60) & "m | sum " & $items[0].summary.len
  echo p[1].strip.alignLeft(16), " ", r.body.len, "B ", items.len, " items ", ms, "ms  ", sample
  if items.len > 0 and items[0].link.len == 0: echo "   !! missing link"
