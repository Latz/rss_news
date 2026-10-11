## Headless pipeline check: nim c -r -p:src tests/gen.nim  (set PAPERCUT_HOME to keep AppData clean)
import std/[os, times, tables]
import winim/lean
import winim/inc/objbase
import model, store, press

discard CoInitializeEx(nil, COINIT_MULTITHREADED)
let s = loadSettings()
var st = loadState()
let id = editionIdFor(now(), etMorning)
let t0 = epochTime()
let ok = generate(s, st, id, etMorning)
saveState st
echo "ok=", ok, " in ", epochTime() - t0, " s"
if ok:
  let ed = loadEdition(id)
  echo "articles: ", ed.order.len
  for aid in ed.order:
    let a = ed.articles[aid]
    echo a.role, " | ", a.publisher, " | ", a.title, " | body ", a.fullContent.len, " | img ", a.imageW, "x", a.imageH
