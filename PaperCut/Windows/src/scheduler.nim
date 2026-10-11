## Edition calendar: when editions are generated (publication time minus lead) and when they are
## delivered (publication time). Pure functions over unix time; the UI arms a single one-shot timer.
import std/[times, strutils, sets, algorithm]
import model, store

type
  Slot* = object
    id*: string
    typ*: EditionType
    publishAt*: int64

  Plan* = object
    generate*: seq[Slot]      # slots whose edition is missing and should be built now (oldest first)
    currentId*: string        # newest stored edition that is already published ("" = none)
    nextWake*: int64          # unix time of the next interesting moment (0 = none)

proc parseHM(s: string, defH, defM: int): (int, int) =
  let p = s.split(':')
  try: result = (clamp(parseInt(p[0]), 0, 23), clamp(parseInt(p[1]), 0, 59))
  except CatchableError: result = (defH, defM)

proc slotAt(day: DateTime, hm: string, def: (int, int)): int64 =
  let (h, m) = parseHM(hm, def[0], def[1])
  dateTime(day.year, day.month, day.monthday, h, m, 0, zone = local()).toTime.toUnix

proc slotsAround(now: int64, s: Settings): seq[Slot] =
  let today = fromUnix(now).local
  for off in -1 .. 1:
    let d = today + days(off)
    let ds = d.format("yyyy-MM-dd")
    result.add Slot(id: ds & "-morning", typ: etMorning, publishAt: slotAt(d, s.morningTime, (7, 0)))
    result.add Slot(id: ds & "-evening", typ: etEvening, publishAt: slotAt(d, s.eveningTime, (18, 0)))
  result.sort(proc(a, b: Slot): int = cmp(a.publishAt, b.publishAt))

proc publishAtOf*(id: string, s: Settings): int64 =
  ## Publication time of a stored edition id. Special editions are published when printed.
  if id.len < 12: return 0
  try:
    let d = parse(id[0 .. 9], "yyyy-MM-dd", zone = local())
    let rest = id[11 .. ^1]
    if rest == "morning": return slotAt(d, s.morningTime, (7, 0))
    if rest == "evening": return slotAt(d, s.eveningTime, (18, 0))
    if rest.len >= 4:
      return dateTime(d.year, d.month, d.monthday, parseInt(rest[0 .. 1]), parseInt(rest[2 .. 3]), 0,
                      zone = local()).toTime.toUnix
  except CatchableError: discard
  0

proc plan*(now: int64, s: Settings, ids: seq[string]): Plan =
  ## `ids` = stored editions, newest first.
  let have = ids.toHashSet
  let slots = slotsAround(now, s)
  let lead = int64(s.leadMinutes) * 60
  var latest = -1
  for i, sl in slots:
    if sl.publishAt <= now: latest = i
  if latest >= 0 and slots[latest].id notin have:
    result.generate.add slots[latest]                       # catch up on the edition that should exist
  for i in latest + 1 ..< slots.len:
    if slots[i].publishAt - lead <= now:
      if slots[i].id notin have: result.generate.add slots[i]   # pre-print inside the lead window
    else: break
  for id in ids:
    let p = publishAtOf(id, s)
    if p > 0 and p <= now:
      result.currentId = id
      break
  var wake = int64.high
  for i in latest + 1 ..< slots.len:
    let sl = slots[i]
    let t = if sl.id in have: sl.publishAt else: sl.publishAt - lead
    if t > now: wake = min(wake, t)
  result.nextWake = if wake == int64.high: 0 else: wake

proc nextPublishText*(now: int64, s: Settings): string =
  ## "heute um 18:00 Uhr" / "morgen um 07:00 Uhr"
  for sl in slotsAround(now, s):
    if sl.publishAt > now:
      let d = fromUnix(sl.publishAt).local
      let today = fromUnix(now).local
      let day = if d.yearday == today.yearday and d.year == today.year: "heute"
                 elif d.yearday == (today + days(1)).yearday: "morgen" else: d.format("dd.MM.")
      return day & " um " & d.format("HH:mm") & " Uhr"
  ""
