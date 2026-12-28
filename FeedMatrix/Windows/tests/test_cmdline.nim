## The command line without a window: counts and `gg`, parsing, completion, history and jumps.
##
## Input:  typed characters, `:` lines, feed titles and folder names.
## Output: the test results.
import unittest2
import ../../common/src/feedmatrix/cmdline/cmdline

proc typed(keys: string): seq[Action] =
  ## Types keys in normal mode.
  ## Input:  keys: the characters
  ## Output: the actions they give
  var p: Pending
  for c in keys:
    let a = p.press(c)
    if a.key != '\0': result.add a

suite "keys":
  test "plain key":
    check typed("j") == @[Action(key: 'j', count: 0)]
  test "count":
    check typed("5j") == @[Action(key: 'j', count: 5)]
    check typed("12G") == @[Action(key: 'G', count: 12)]
    check typed("105k") == @[Action(key: 'k', count: 105)]
  test "zero alone is a key":
    check typed("0") == @[Action(key: '0', count: 0)]
  test "gg":
    check typed("gg") == @[Action(key: 'g', count: 0)]
    check typed("5gg") == @[Action(key: 'g', count: 5)]
  test "single g is dropped by another key":
    check typed("gj") == @[Action(key: 'j', count: 0)]
  test "count is used once":
    check typed("3jj") == @[Action(key: 'j', count: 3), Action(key: 'j', count: 0)]

suite "commands":
  test "split":
    check parseCommand(":add https://x.org/feed Tech News") == ("add", @["https://x.org/feed", "Tech", "News"])
    check parseCommand("  Q ") == ("q", newSeq[string]())
    check parseCommand("").name == ""
  test "on off":
    check onOff("on") == 1
    check onOff("OFF") == 0
    check onOff("maybe") == -1
  test "on off words":
    check onOff("1") == 1 and onOff("yes") == 1 and onOff("no") == 0 and onOff("") == -1
  test "command name is lower-cased, the leading colon and spaces are optional":
    check parseCommand("FONT Cascadia Mono 14") == ("font", @["Cascadia", "Mono", "14"])
    check parseCommand("::q").name == "q"

  test "splitSearch: the name after ' >', a '>' inside a word is searched":
    check splitSearch("linux kernel > My Kernel") == ("linux kernel", "My Kernel", true)
    check splitSearch("linux kernel >") == ("linux kernel", "linux kernel", true)
    check splitSearch("> x") == ("", "x", true)
    check splitSearch("a->b") == ("a->b", "", false)
    check parseCommand(":   ").name == ""

suite "keys, edge cases":
  test "count is capped":
    check typed("99999999999j") == @[Action(key: 'j', count: 1_000_000)]
  test "zero after a count is a digit":
    check typed("10j") == @[Action(key: 'j', count: 10)]
  test "gg keeps its count over the first g, another key after g drops the g":
    check typed("12gg") == @[Action(key: 'g', count: 12)]
    check typed("ggj") == @[Action(key: 'g', count: 0), Action(key: 'j', count: 0)]
    check typed("gG") == @[Action(key: 'G', count: 0)]


suite "cmdline: feed name suggestion":
  let titles = @["Alpha News", "alpine"]
  test "from three letters on, case ignored, the missing rest":
    check suggestion("ren al", titles) == ""
    check suggestion("ren alp", titles) == "ha News"
    check suggestion("ren ALPI", titles) == "ne"
    check suggestion(":ren Alpha News", titles) == ""
    check suggestion("ren zzz", titles) == ""
    check suggestion("del alp", titles) == "ha News"
    check suggestion("stats alp", titles) == "ha News"
    check suggestion("alert alp", titles) == "ha News"
    check suggestion("add alp", titles) == ""
    check suggestion("ren", titles) == ""
  test ":add suggests a folder name after the url":
    let folders = @["Tech", "IT"]
    check suggestion("add https://x.org te", titles, folders) == "ch"
    check suggestion(":add x.org i", titles, folders) == "T"
    check suggestion("add https://x.org", titles, folders) == ""
    check suggestion("add https://x.org ", titles, folders) == ""
    check suggestion("add https://x.org Tech", titles, folders) == ""
    check suggestion("add https://x.org zz", titles, folders) == ""
  test ":mv suggests a feed name, after a whole one a folder name":
    let folders = @["Tech", "IT"]
    check suggestion("mv al", titles, folders) == ""
    check suggestion(":mv alp", titles, folders) == "ha News"
    check suggestion("mv Alpha News", titles, folders) == ""
    check suggestion("mv alpha news te", titles, folders) == "ch"
    check suggestion("mv Alpha News ", titles, folders) == ""
    check suggestion("mv alpine i", titles, folders) == "T"
    check suggestion("mv Alpha News zz", titles, folders) == ""
  test "all fitting names, those starting with the typed one first; Tab completes the one or the shared start":
    let folders = @["Prg", "Prg - Rust", "Prg - React", "prg - PHP", "Prg - Rust", "Web"]
    check matches("mv Alpha News prg", titles, folders) == @["Prg - Rust", "Prg - React", "prg - PHP"]   # "Prg" is typed already
    check matches("mv Alpha News rust", titles, folders) == @["Prg - Rust"]
    check matches("mv Alpha News e", titles, folders) == @["Prg - React", "Web"]
    check suggestion("mv Alpha News prg", titles, folders) == " - Rust"
    check complete("mv Alpha News rust", titles, folders) == "mv Alpha News Prg - Rust"
    check complete(":mv  Alpha News  prg - re", titles, folders) == ":mv  Alpha News  Prg - React"
    check complete("mv Alpha News prg - r", titles, folders) == "mv Alpha News prg - r"   # nothing shared beyond the typed
    check complete("mv Alpha News prg - ru", titles, folders) == "mv Alpha News Prg - Rust"
    check complete("mv Alpha News zz", titles, folders) == "mv Alpha News zz"
    check complete("mv alp", titles, folders) == "mv alp"       # "Alpha News" and "alpine" share no more than "alp"
    check complete("ren alph", titles) == "ren Alpha News"
    check complete("add x.org w", titles, folders) == "add x.org Web"
    check matches("ren al", titles).len == 0
  test "Tab completes a command's name once it is the one; its rest dimmed only then":
    check complete("ref", titles) == "refresh"
    check complete(":st", titles) == ":st"                # stale, stats
    check complete(":stat", titles) == ":stats"
    check complete("re", titles) == "re"                  # read, refresh, ren
    check complete("rea", titles) == "read"
    check complete("se", titles) == "settings"
    check complete("im", titles) == "im"                  # images, import
    check complete("i", titles) == "i"                    # not even their shared "im": only a single command completes
    check complete("", titles) == ""
    check matches("re", titles) == @["read", "refresh", "ren"]
    check matches("ea", titles).len == 0                  # only the start counts
    check matches("read", titles).len == 0                # typed whole
    check suggestion("set", titles) == "tings"
    check suggestion(":q", titles) == "uit"
    check suggestion("re", titles) == ""
    check suggestion("ren", titles) == ""
  test ":settings suggests its setting from 3 letters, after a whole one its values":
    check suggestion("settings fe", titles) == ""
    check suggestion("settings fea", titles) == "tured"
    check suggestion(":settings ERR", titles) == "ors"
    check matches("settings err", titles) == @["errors"]
    check suggestion("settings errors ", titles) == "on"
    check matches("settings errors ", titles) == @["on", "off", "1", "0"]
    check matches("settings errors o", titles) == @["on", "off"]
    check suggestion("settings errors of", titles) == "f"
    check suggestion("settings bli", titles) == "ndsearch"
    check matches("settings wrap ", titles) == @["on", "off", "1", "0"]
    check suggestion("settings blindsearch st", titles) == "andard"
    check suggestion("settings layout ins", titles) == "ane"
    check matches("settings errors off", titles).len == 0
    check matches("settings featured ", titles).len == 0
    check complete("settings err", titles) == "settings errors"
    check choices("settings errors ", titles).names == @["on", "off", "1", "0"]
  test ":layout suggests its four names":
    check matches("layout ", titles) == @["light", "normal", "dense", "insane"]
    check suggestion("layout i", titles) == "nsane"
    check matches("layout d", titles) == @["dense"]
    check matches("layout dense", titles).len == 0
    check choices("layout ", titles) == (7, @["light", "normal", "dense", "insane"])
  test "Tab's choice: a name typed whole first, then the others holding it; none for a command name":
    let titles = @["DWDL.de - Aktuelle Meldungen", "Meldungen", "BKG - Aktuelle Meldungen", "Alpha News"]
    check choices("ren meldungen", titles) == (4, @["Meldungen", "DWDL.de - Aktuelle Meldungen", "BKG - Aktuelle Meldungen"])
    check choices(":del Meld", titles).names == @["Meldungen", "DWDL.de - Aktuelle Meldungen", "BKG - Aktuelle Meldungen"]
    check choices("ren alpha", titles).names == @["Alpha News"]
    check choices("re", titles).names.len == 0
    check choices("add x.org Te", titles, @["Tech", "Tech News"]).names == @["Tech", "Tech News"]

suite "history and jumps":
  test "history: each once, newest last, capped, empty ignored":
    var history: seq[string]
    for line in ["a", "b", "  ", "a"]: history.historyAdd(line)
    check history == @["b", "a"]
    for number in 1 .. HistoryMax: history.historyAdd($number)
    check history.len == HistoryMax and history[0] == "1"
  test "history step: prefix, both ends":
    let history = ["go a", "add x", "go b"]
    check historyStep(history, "go", 3, -1) == 2
    check historyStep(history, "go", 2, -1) == 0
    check historyStep(history, "go", 0, -1) == 0
    check historyStep(history, "go", 0, 1) == 2
    check historyStep(history, "go", 2, 1) == 3
    check historyStep([], "", 0, -1) == 0
  test "jumps: noting drops what lay ahead, capped":
    var jumps: Jumps
    for source in ["a", "b", "b", "c"]: jumps.note(source)
    check jumps.list == @["a", "b", "c"] and jumps.at == 2
    jumps.at = 0
    jumps.note("d")
    check jumps.list == @["a", "d"] and jumps.at == 1
    for number in 1 .. JumpMax: jumps.note($number)
    check jumps.list.len == JumpMax and jumps.at == JumpMax - 1
