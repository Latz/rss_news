## What is at a point of the window: scrollbar, pane border, headline, link, title, picture, choice list row.
## Changes nothing; the geometry mirrors draw.nim.
##
## Input:  a mouse position in window coordinates, and the layout of the last frame from the shared state.
## Output: yes / no, or the row, link number, border number, text gap or picture address there (-1, 0 or "" = none).
import std/math
from std/unicode import runeLen
import gfx
import ../state/state, ../model/model, ../readtext/readtext, ../draw/draw

proc onListBar*(mouseX, mouseY: float32): bool =
  ## The right 10 px of STORIES (mirrors draw.scrollbar, which is always shown there).
  ## Input:  mouse position
  ## Output: true: it is on the scrollbar of STORIES
  view.len > 0 and mouseY >= layoutListY and mouseX < layoutStoriesX + layoutStoriesWidth and mouseX >= layoutStoriesX + layoutStoriesWidth - 10

proc onNavBar*(mouseX, mouseY: float32): bool =
  ## The right 10 px of SOURCES (mirrors the bar drawNav draws).
  ## Input:  mouse position
  ## Output: true: it is on the scrollbar of SOURCES
  nav.len > layoutNavRows and layoutNavRows > 0 and mouseY >= layoutTopY + rh and mouseX < layoutNavWidth and mouseX >= layoutNavWidth - 10

proc onReadBar*(mouseX, mouseY: float32): bool =
  ## The right 10 px of READ, only while the text is longer than the pane (mirrors draw.drawRead).
  ## Input:  mouse position
  ## Output: true: it is on the scrollbar of READ
  layoutReadRows > 0 and readWrapped.len > layoutReadRows and mouseY >= layoutTopY + rh * 1.5 and mouseX >= layoutWidth - 10

proc borderAt*(mouseX: float32): int =
  ## 1: the border between the feed list and the stories, 2: between the stories and READ (4 px either side), else 0.
  ## Input:  mouseX: x of the mouse in the window
  ## Output: 1, 2 or 0, as above
  if layoutNavWidth > 0 and abs(mouseX - layoutNavWidth) <= 4: 1
  elif layoutReadRows > 0 and abs(mouseX - layoutReadX) <= 4: 2
  else: 0

proc readGap*(mouseX, mouseY: float32): tuple[row, col: int] =
  ## The gap between two READ cells nearest the mouse (mirrors draw.drawRead: first line at layoutTopY + rh * 1.5, text
  ## at layoutReadX + 1 + cw); a mark runs from gap to gap.
  ## Input:  mouse position
  ## Output: row: index into readWrapped; col: number of cells left of the gap; both kept at 0 or more
  let row = readFirstVisibleLine + int(floor((mouseY - layoutTopY - rh * 1.5) / rh))
  (clamp(row, 0, max(0, readWrapped.high)), max(0, int(round((mouseX - layoutReadX - 1 - readMargin()) / cw))))

proc overTitle*(mouseX, mouseY: float32): bool =
  ## The mouse is on the text of a READ title line (mirrors draw.drawRead: text at layoutReadX + 1 + cw).
  ## Input:  mouse position
  ## Output: true: it is on the title's text
  if layoutReadRows == 0 or mouseX < layoutReadX or mouseY < layoutTopY + rh * 1.5: return false
  let row = readFirstVisibleLine + int((mouseY - layoutTopY - rh * 1.5) / rh)
  row in 0 ..< readWrapped.len and readWrapped[row].isTitle and
    mouseX >= layoutReadX + 1 + readMargin() and mouseX < layoutReadX + 1 + readMargin() + cw * float32(readWrapped[row].text.runeLen)

proc linkUnder*(mouseX, mouseY: float32): int =
  ## The link number under the mouse, 0 = none; clickRead opens it.
  ## Input:  mouse position
  ## Output: the link's number from 1 on, 0 = none
  if layoutReadRows > 0 and mouseX >= layoutReadX + 1 + readMargin() and mouseY >= layoutTopY + rh * 1.5:
    result = linkAt(readFirstVisibleLine + int((mouseY - layoutTopY - rh * 1.5) / rh), int((mouseX - layoutReadX - 1 - readMargin()) / cw))

proc pictureUnder*(mouseX, mouseY: float32): string =
  ## The address of the READ picture under the mouse (mirrors draw.drawRead), "" = none.
  ## Input:  mouse position
  ## Output: the picture's address, "" = none
  if layoutReadRows == 0 or mouseX < layoutReadX: return ""
  let firstY = layoutTopY + rh * 1.5
  let textX = layoutReadX + 1 + readMargin()
  if mouseY < firstY or mouseX < textX: return ""
  for lineIndex in max(0, readFirstVisibleLine - layoutReadRows) ..< min(readWrapped.len, readFirstVisibleLine + layoutReadRows):
    let line = readWrapped[lineIndex]
    let top = firstY + rh * float32(lineIndex - readFirstVisibleLine)
    if line.picture.len > 0 and mouseX < textX + line.pictureW and mouseY >= top and mouseY < top + line.pictureH: return line.picture

proc pickerRowAt*(mouseX, mouseY: float32): int =
  ## The shown picker row under the mouse, -1 = beside the rows.
  ## Input:  mouse position
  ## Output: the row counted from the first one shown, -1 = none
  let row = int(floor((mouseY - pickerY) / rh))
  if mouseX >= pickerX and mouseX < pickerX + pickerWidth and row in 0 ..< pickerRows: row else: -1

proc storyRowAt*(mouseX, mouseY: float32): int =
  ## The shown row of STORIES with a headline under the mouse, -1 = none.
  ## Input:  mouse position
  ## Output: the row counted from the first one shown, -1 = none
  result = -1
  if mouseX >= layoutStoriesX and mouseX < layoutStoriesX + layoutStoriesWidth and mouseY >= layoutListY:
    let row = rowAt(mouseY - layoutListY)
    if firstVisibleStoryIndex + row < view.len: result = row

proc appOverBorder*(mouseX: float32): bool =
  ## The mouse is on a pane border or drags one: the pointer becomes a resize arrow.
  ## Input:  mouseX: x of the mouse in the window
  ## Output: true: show the resize pointer
  dragging in 1 .. 2 or (dragging == 0 and borderAt(mouseX) != 0)

proc appOverTitle*(mouseX, mouseY: float32): bool =
  ## The mouse is on something a click opens or presses: a button, the title or a link of READ.
  ## Input:  mouse position
  ## Output: true: show the hand pointer (never while dragging)
  dragging == 0 and (buttonAt(mouseX, mouseY) >= 0 or overTitle(mouseX, mouseY) or linkUnder(mouseX, mouseY) > 0)
