## :mute and :unmute: words whose headlines are hidden.
##
## Input:  the word (may hold spaces); none lists the muted ones.
## Output: the word list in the settings, the headlines holding a muted word marked read in the database, the story list
##         rebuilt, a status message.
import std/[strutils, sequtils]
import queries/queries
import ../state/state, ../model/model
import gettext_i18n

useDomain "feedmatrix"

proc muteCmd*(args: seq[string]) =
  ## :mute <word> hides the headlines holding it (and marks them read; starred and read-later ones stay);
  ## :mute alone lists the words.
  ## Input:  args: the word or words, may be empty
  ## Output: the word saved, its headlines marked read and hidden, statusMessage
  let word = args.join(" ").strip()
  if word.len == 0:
    statusMessage = if muted.len == 0: tr("nothing muted   (:mute <word>)") else: tr("muted: $1   (:unmute <word>)", [muted.join(", ")])
    return
  if not muted.anyIt(cmpIgnoreCase(it, word) == 0):
    muted.add word
    savePrefs()
  let count = database.markMutedRead([word])
  reloadCounts()
  viewKey = ""   # a new view: the unread-only list must not keep the rows just marked read
  rebuildView()
  statusMessage = trn("muted $1: $2 unread headline marked read and hidden", "muted $1: $2 unread headlines marked read and hidden", count, word, count)

proc unmuteCmd*(args: seq[string]) =
  ## :unmute <word>: its headlines show again (they stay read).
  ## Input:  args: the word or words
  ## Output: the word removed from the settings, the list rebuilt, statusMessage
  let word = args.join(" ").strip()
  let before = muted.len
  muted.keepItIf(cmpIgnoreCase(it, word) != 0)
  if muted.len == before:
    statusMessage = if muted.len == 0: tr("nothing muted") else: tr("not muted: $1   (muted: $2)", [word, muted.join(", ")])
    return
  savePrefs()
  viewKey = ""
  rebuildView()
  statusMessage = tr("unmuted $1 (its headlines stay read)", [word])
