## Draws the bottom line: mode chip, search or command line with its hints, messages, link addresses, a pending count.
##
## Input:  its place in the window; mode, typed text, message, marks and what is under the mouse from the shared state.
## Output: the drawing; the chip in `buttons`; a message shown long enough is cleared. hostEnd: where an address's host ends.
import std/[strutils, times]
from std/unicode import runeLen
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import win
from feedseeker import seekBusy, seekProgress
import ../cmdline/cmdline, ../state/state, ../model/model, ../readtext/readtext
import gettext_i18n

useDomain "feedmatrix"

const Spinner = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

proc hostEnd*(url: string): int =
  ## Where scheme and host of an address end ("https://example.org" of "https://example.org/a"), 0 = no scheme.
  ## Input:  url: the address
  ## Output: the index after the host, 0 = no scheme
  let scheme = url.find("://")
  if scheme < 0: return 0
  result = url.find('/', scheme + 3)
  if result < 0: result = url.len

proc linkLine(x, y: float32, room, linkNumber: int, before, after: string) =
  ## Link `linkNumber`'s address like a browser's status bar: the host lit, so it shows where the link really goes.
  ## Input:  x, y: the line's place; room: characters that fit; linkNumber: from 1 on; before, after: text around the address
  ## Output: the line drawn
  let url = shownLinks[linkNumber - 1]
  let shown = url.fit(max(4, room - before.runeLen - after.runeLen))
  let head = if shown.startsWith(url[0 ..< hostEnd(url)]): url[0 ..< hostEnd(url)] else: ""
  text(x, y, before, colorText)
  let urlX = x + cw * float32(before.runeLen)
  text(urlX, y, head, colorBright, true)
  text(urlX + cw * float32(head.runeLen), y, shown[head.len .. ^1], colorDim)
  text(urlX + cw * float32(shown.runeLen), y, after, colorDimmer)

proc commandHints(x, y: float32) =
  ## Behind the typed command, dimmed: how it goes on and which others fit.
  ## Input:  x, y: where the typed command ends
  ## Output: the hints drawn, nothing when none fits
  let rest = suggestion(commandText, feedTitles, folderNames)
  let found = matches(commandText, feedTitles, folderNames)
  var others = ""
  if found.len > 1: others = "     " & found[0 ..< min(found.len, 12)].join("  |  ")
  if found.len > 12: others.add "  +" & $(found.len - 12)
  if choices(commandText, feedTitles, folderNames).names.len > 1: others.add "     " & tr("Tab: choose")
  if rest.len + others.len > 0: text(x, y, rest & others, lerp(colorBright, colorBackground, 0.45))

proc ageStatusMessage() =
  ## A new message is shown MessageSecs, then the line is free again; the delete question stays.
  ## Input:  none (statusMessage)
  ## Output: statusSeen, statusAt and MessageTimer for a new message; an old one cleared
  if statusMessage != statusSeen:
    statusSeen = statusMessage
    statusAt = epochTime()
    if statusMessage.len > 0: setTimer(MessageTimer, int(MessageSecs * 1000) + 50)
  if statusMessage.len > 0 and deleting.kind == nkAll and epochTime() - statusAt >= MessageSecs:
    statusMessage = ""   # cleared, so the same message once more counts as new
    statusSeen = ""

proc seekText(): string =
  ## The progress of the search for feeds.
  ## Input:  none (seekProgress, seekSite)
  ## Output: the text with spinner and per cent
  let (done, total) = seekProgress()
  let pct = min(99, done * 100 div max(1, total))   # 100 % only once the result is in
  Spinner[int(epochTime() * 10) mod Spinner.len] & " " & tr("looking for feeds on $1  $2 %", [seekSite, $pct])

proc visualText(): string =
  ## What `V` has marked: headlines or lines of READ.
  ## Input:  none (the mark)
  ## Output: the text with the size of the mark and its keys
  if storyMarkId != 0:
    let count = markedStories().len
    return trn("VISUAL: $1 story   j/k extend   r read   s star   x later   Esc ends", "VISUAL: $1 stories   j/k extend   r read   s star   x later   Esc ends", count, count)
  let marked = markedText()
  tr("LINES: $1 words, $2 characters   j/k extend   y copies   Esc ends", [$marked.splitWhitespace.len, $marked.runeLen])

proc idleText(): (string, Color) =
  ## Nothing to report: what is under the mouse or marked, else the most used keys.
  ## Input:  none (the hover and mark variables)
  ## Output: the text and its colour
  if hoverText.len > 0: return (hoverText, colorText)
  if markFrom != markTo:
    let marked = markedText()
    return (tr("marked: $1 words, $2 characters   Ctrl-c copies", [$marked.splitWhitespace.len, $marked.runeLen]), colorText)
  if mouseMode: return (tr("click a headline to read it, double click opens it   right click a feed: menu   F11 / click the chip: keyboard mode"), colorDimmer)
  (tr("? help   j/k move   Enter open   / search   : command   F5 refresh   , settings   F11 mouse mode"), colorDimmer)

proc normalStatus(x, y: float32, room: int) =
  ## The status line of normal mode: the first of these that applies.
  ## Input:  x, y: the line's place; room: characters that fit
  ## Output: the text drawn
  let hovering = hoverLink in 1 .. shownLinks.len or hoverText.len > 0
  if seekBusy(): text(x, y, seekText().fit(room), colorWarn, true)
  elif deleting.kind != nkAll: text(x, y, statusMessage.fit(room), colorHot, true)   # the delete question stays
  elif focus == pRead and pending.count in 1 .. shownLinks.len and shownLinks[pending.count - 1].len > 0:   # "3" typed: where 3o goes
    linkLine(x, y, room, pending.count, tr("link $1: ", [$pending.count]), tr("   o opens"))
  elif storyMarkId != 0 or lineMark: text(x, y, visualText().fit(room), colorText)
  elif statusMessage.len > 0 and not (hovering and hoverAt > statusAt): text(x, y, statusMessage.fit(room), colorText)
  elif hoverLink in 1 .. shownLinks.len: linkLine(x, y, room, hoverLink, "", "   " & $hoverLink & "o")
  else:
    let (line, color) = idleText()
    text(x, y, line.fit(room), color)

proc drawStatus*(y, width: float32) =
  ## Draws the status line: mode, then the input line or the message, and the count typed so far.
  ## Input:  y: its top; width: the window's width
  ## Output: the line drawn, the mode chip added to `buttons`
  fillRect(0, y, width, rh, colorBar)
  hline(0, y, width, colorLine)
  let (label, modeColor) = case mode
    of mNormal: (" " & tr("NORMAL") & " ", colorAccent)
    of mSearch: (" " & tr("SEARCH") & " ", colorWarn)
    of mCmd: (" " & tr("COMMAND") & " ", colorHot)
  fillRect(0, y + 1, cw * float32(label.runeLen), rh - 1, modeColor)
  text(0, y, label, colorBackground, true)
  buttons.add Button(x: 0, y: y, w: cw * float32(label.runeLen), h: rh, key: ModeKey, label: tr("keyboard / mouse mode"))   # a click on the chip switches keyboard / mouse mode
  let x = cw * float32(label.runeLen + 1)
  case mode
  of mSearch:
    text(x, y, "/" & query, colorBright)
    fillRect(x + cw * float32(query.runeLen + 1), y + 3, cw * 0.6, rh - 6, colorBright)
  of mCmd:
    text(x, y, ":" & commandText, colorBright)
    commandHints(x + cw * float32(commandText.runeLen + 1), y)
    fillRect(x + cw * float32(commandText.runeLen + 1), y + 3, cw * 0.6, rh - 6, colorBright)
  of mNormal:
    ageStatusMessage()
    normalStatus(x, y, max(10, int((width - x) / cw) - 8))
    let typed = (if pending.count > 0: $pending.count else: "") & (if pending.gTyped: "g" else: "")
    if typed.len > 0: textR(width - cw, y, typed, colorWarn, true)
