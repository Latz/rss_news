## Live check: fetch + parse every default feed through feedload (feedcore).
## nim c -r -d:ssl --path:../Linux/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src --path:src tests/fetch_all.nim
import std/[strutils, times, os]
import ../src/[feedload, types]

let now = getTime().toUnix
for line in readFile(currentSourcePath().parentDir.parentDir / "feeds.txt").splitLines:
  if line.strip.startsWith("#"): continue
  let p = line.split('|')
  if p.len != 3: continue
  let url = p[2].strip
  let t0 = epochTime()
  let r = loadFeed(url, "", "", now)
  let ms = int((epochTime() - t0) * 1000)
  if r.err.len > 0:
    echo p[1].strip.alignLeft(16), " ERR ", r.err, " (", ms, "ms)"
    continue
  var sample = ""
  if r.items.len > 0:
    sample = r.items[0].title.fit(50) & " | age " & $((now - r.items[0].t) div 60) & "m | sum " & $r.items[0].summary.len
  echo p[1].strip.alignLeft(16), " ", r.items.len, " items ", ms, "ms  ", sample
  if r.items.len > 0 and r.items[0].link.len == 0: echo "   !! missing link"
