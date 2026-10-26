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

proc parseHM(text: string, defH, defM: int): (int, int) =
  let parts = text.split(':')
  try: result = (clamp(parseInt(parts[0]), 0, 23), clamp(parseInt(parts[1]), 0, 59))
  except CatchableError: result = (defH, defM)

proc slotAt(day: DateTime, hourMinute: string, def: (int, int)): int64 =
  let (h, minute) = parseHM(hourMinute, def[0], def[1])
  dateTime(day.year, day.month, day.monthday, h, minute, 0, zone = local()).toTime.toUnix

proc slotsAround(now: int64, settings: Settings): seq[Slot] =
  let today = fromUnix(now).local
  for off in -1 .. 1:
    let day = today + days(off)
    let dayText = day.format("yyyy-MM-dd")
    result.add Slot(id: dayText & "-morning", typ: etMorning, publishAt: slotAt(day, settings.morningTime, (7, 0)))
    result.add Slot(id: dayText & "-evening", typ: etEvening, publishAt: slotAt(day, settings.eveningTime, (18, 0)))
  result.sort(proc(left, right: Slot): int = cmp(left.publishAt, right.publishAt))

proc publishAtOf*(id: string, settings: Settings): int64 =
  ## Publication time of a stored edition id. Special editions are published when printed.
  if id.len < 12: return 0
  try:
    let day = parse(id[0 .. 9], "yyyy-MM-dd", zone = local())
    let rest = id[11 .. ^1]
    if rest == "morning": return slotAt(day, settings.morningTime, (7, 0))
    if rest == "evening": return slotAt(day, settings.eveningTime, (18, 0))
    if rest.len >= 4:
      return dateTime(day.year, day.month, day.monthday, parseInt(rest[0 .. 1]), parseInt(rest[2 .. 3]), 0,
                      zone = local()).toTime.toUnix
  except CatchableError: discard
  0

proc plan*(now: int64, settings: Settings, ids: seq[string]): Plan =
  ## `ids` = stored editions, newest first.
  let have = ids.toHashSet
  let slots = slotsAround(now, settings)
  let lead = int64(settings.leadMinutes) * 60
  var latest = -1
  for i, slot in slots:
    if slot.publishAt <= now: latest = i
  if latest >= 0 and slots[latest].id notin have:
    result.generate.add slots[latest]                       # catch up on the edition that should exist
  for i in latest + 1 ..< slots.len:
    if slots[i].publishAt - lead <= now:
      if slots[i].id notin have: result.generate.add slots[i]   # pre-print inside the lead window
    else: break
  for id in ids:
    let publishAt = publishAtOf(id, settings)
    if publishAt > 0 and publishAt <= now:
      result.currentId = id
      break
  var wake = int64.high
  for i in latest + 1 ..< slots.len:
    let slot = slots[i]
    let due = if slot.id in have: slot.publishAt else: slot.publishAt - lead
    if due > now: wake = min(wake, due)
  result.nextWake = if wake == int64.high: 0 else: wake

proc nextPublishText*(now: int64, settings: Settings): string =
  ## "heute um 18:00 Uhr" / "morgen um 07:00 Uhr"
  for slot in slotsAround(now, settings):
    if slot.publishAt > now:
      let date = fromUnix(slot.publishAt).local
      let today = fromUnix(now).local
      let day = if date.yearday == today.yearday and date.year == today.year: "heute"
                 elif date.yearday == (today + days(1)).yearday: "morgen" else: date.format("dd.MM.")
      return day & " um " & date.format("HH:mm") & " Uhr"
  ""
