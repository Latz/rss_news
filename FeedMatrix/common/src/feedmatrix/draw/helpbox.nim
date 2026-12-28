## Draws the help and the :about text over the window.
##
## Input:  the window's size; helpAbout from the shared state: which of the two.
## Output: the drawing.
from std/unicode import runeLen
import gfx
import ../state/state
import gettext_i18n

useDomain "feedmatrix"

proc aboutLines(): seq[string] =
  ## The text of :about.
  ## Input:  none (the language set)
  ## Output: its lines
  @[
  "FeedMatrix",
  "",
  tr("  A dense, keyboard-first RSS reader built for"),
  tr("  information junkies and terminal minimalists."),
  "",
  tr("  ?  keys      :help  commands      any key  close")]

# translators: in the help the spaces align the columns; keys and :commands stay as they are
proc helpLines(): seq[string] =
  ## The text of the help; a line without leading spaces is a heading.
  ## Input:  none (the language set)
  ## Output: its lines
  @[
  tr("MOVE (every pane)"),
  tr("  j k  arrows      line          gg G  Home End     first / last      5j  12G  counted moves"),
  tr("  Space S-Space    page (PgDn PgUp)    Ctrl-d Ctrl-u  half page    H M L  top / middle / bottom headline"),
  tr("  Ctrl-e Ctrl-y    scroll READ   in READ, Space at the end of the text: the next unread story"),
  "", tr("PANES AND SOURCES"),
  tr("  h l / Tab S-Tab  focus sources <-> stories <-> read     Alt-1 2 3  straight to one"),
  tr("  J K              next / previous source      n N  next / previous unread"),
  tr("  Ctrl-o Backspace  Ctrl-i     back / forth through the sources you read"),
  tr("  z  Z             close / open the folder (+ = closed)  /  all folders"),
  tr("  ★ FEATURED       with \"rank feeds\" on: the top 10 by use per story of the last 30 days, also in their folder; ⚠ ERRORS: failed feeds"),
  "", tr("READ STATE (small letter: the selection, capital: the bigger thing)"),
  tr("  r                toggle read            R  the whole source read     <N>R  everything older than N days"),
  tr("  s  x             star / read later      S  X  their views"),
  tr("  V  5r 5s 5x      mark a range of headlines (moves extend it) / the next 5: r s x act on all"),
  tr("  Enter  o         open in browser (marks read)     <N>o  link [N] of the READ text"),
  tr("  Ctrl-z           the last 100 changes (read, star, later, feeds): choose one to undo"),
  "", tr("VIEW"),
  tr("  u  e  p          unread only / hide feeds and folders without unread / the READ pane"),
  tr("  t  T             next order (time, age, source, headline) / reverse it; or click a column title"),
  tr("  i  :images on|off  pictures in READ for this feed     :images all on|off  for every feed"),
  tr("  v  :view auto|feed|text|story  what READ shows of this feed   :view default <view>  for all others"),
  tr("  + -  Ctrl-0      font size / default      F9  row spacing (:layout <name>)      F11  mouse mode      ,  settings"),
  "", tr("COPY"),
  tr("  y  Ctrl-c        copy link; in READ the marked text       drag in READ  mark text"),
  tr("  V in READ        mark lines: j/k gg G extend, y / Ctrl-c copy, Esc ends"),
  "", tr("FEEDS"),
  tr("  F5  Ctrl-r       refresh       F2  Del  in SOURCES: rename (:ren) / delete the feed or folder (asks)"),
  tr("  menu key Shift-F10  in SOURCES: the feed's menu   in windows: Tab / arrows move, Space / Enter press, Ctrl-Enter OK"),
  "", tr("COMMAND LINE"),
  tr("  /text  Ctrl-f    full-text search (Esc clears)      Up Down  earlier lines   Ctrl-w Ctrl-u  delete word / line"),
  tr("  /text > name     saves the search as a row under / SEARCH in SOURCES (:ren renames, :del deletes it)"),
  tr("  :add <url|website> [folder]   :del [<name>]   :folder <name>   :ren [<old>] <new>   :mv <feed> <folder>   :stats [<name>]   :import <file.opml>"),
  tr("  Tab completes a command (its rest shown dimmed once it is the one) and a feed name after :ren / :del / :stats / :go (shown dimmed from 3 letters on)"),
  tr("  Tab on a feed or folder name that fits several: a window to choose the one (j/k, Enter takes it, Esc back)"),
  tr("  :go <name>  feed, folder, category (Tab)     :export <file.opml>   :log  the fetch log   :alert [<name>] [on|off]  a system message for new stories"),
  tr("  :site [<name>]  the feed's website   :stale [days]  feeds without a story for 90 days   :mute <word>  :unmute <word>  hide headlines"),
  tr("  :font [name] N   :theme [name]   :language [name]   :read   :refresh   :settings [name] [value] (Tab lists them)   :q"),
  "", tr("  ? F1  this help      Esc closes it")]

proc drawHelp*(width, height: float32) =
  ## Draws the help or the "about" text in the middle of the window.
  ## Input:  width, height: the window's size
  ## Output: the box drawn
  let lines = if helpAbout: aboutLines() else: helpLines()
  var cols = 0
  for line in lines: cols = max(cols, line.runeLen)
  cols = min(cols + 3, max(20, int(width / cw)))
  let boxWidth = cw * float32(cols)
  let boxHeight = rh * float32(lines.len + 2)
  let x = max(0'f32, (width - boxWidth) / 2)
  let y = max(0'f32, (height - boxHeight) / 2)
  fillRect(x - 2, y - 2, boxWidth + 4, boxHeight + 4, colorAccent)
  fillRect(x, y, boxWidth, boxHeight, colorBar)
  for helpIndex, line in lines:
    let head = line.len > 0 and line[0] != ' '
    text(x + cw, y + rh * float32(helpIndex + 1), line, if head: colorAccent else: colorText, head)
