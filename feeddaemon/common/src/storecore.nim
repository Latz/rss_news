## What the Windows and the Linux feedstore.nim share: the subscription type, the tiny SQLite query helpers, and the
## one connection with its lock. (The subscription queries themselves are common/src/subscriptions.nim.)
import std/[locks, times, strutils]
import sqlite

type
  SubSpec* = object
    url*, name*: string
    intervalMin*: int          ## 0 = the app's default interval
    maxIntervalMin*: int       ## longest gap quiet-feed backoff may reach; 0 = the app's default (itself 0 = 1 day)

  SqlArg* = object
    isText*: bool
    text*: string
    number*: int64

var storeLock*: Lock
storeLock.initLock()

var storeDb*: PDb   # guarded by storeLock; opened on first use and kept for the life of the process

# -- Tiny query helpers ----------------------------------------------------------

proc sqlArg*(text: string): SqlArg = SqlArg(isText: true, text: text)
proc sqlArg*(number: int): SqlArg = SqlArg(number: int64(number))
proc sqlArg*(number: int64): SqlArg = SqlArg(number: number)
proc sqlArg*(lines: seq[string]): SqlArg = sqlArg(lines.join("\n"))   ## a list column (one entry per line)
proc linesOf*(text: string): seq[string] = (if text.len == 0: @[] else: text.split('\n'))   ## its reverse

proc prep*(db: PDb, sql: string, args: openArray[SqlArg]): PStmt =
  result = db.prepare(sql)
  for index, arg in args:
    if arg.isText: result.bindText(index + 1, arg.text) else: result.bindInt(index + 1, arg.number)

proc run*(db: PDb, sql: string, args: varargs[SqlArg]): int =
  ## Executes one DML statement; returns the rows it changed.
  let statement = db.prep(sql, args)
  defer: finalize(statement)
  discard statement.step()
  db.changes()

proc runPrepared*(db: PDb, statement: PStmt, args: varargs[SqlArg]): int =
  ## Like run, on a statement prepared once by the caller (bulk loops).
  statement.reset()
  for index, arg in args:
    if arg.isText: statement.bindText(index + 1, arg.text) else: statement.bindInt(index + 1, arg.number)
  discard statement.step()
  db.changes()

proc scalar*(db: PDb, sql: string, args: varargs[SqlArg]): int64 =
  let statement = db.prep(sql, args)
  defer: finalize(statement)
  if statement.step(): result = statement.colInt(0)

template eachRow*(db: PDb, sql: string, args: openArray[SqlArg], row, body: untyped) =
  let row = db.prep(sql, args)
  try:
    while row.step(): body
  finally:
    finalize(row)

proc nowSec*(): int64 = getTime().toUnix

proc cutUtf8*(s: string, n: int): string =
  if s.len <= n: return s
  var cut = n
  while cut > 0 and (ord(s[cut]) and 0xC0) == 0x80: dec cut
  s[0 ..< cut]
