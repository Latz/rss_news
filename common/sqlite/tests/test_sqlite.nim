import std/os
import unittest2
import sqlite

suite "sqlite binding":
  let path = getTempDir() / ("sqlite_binding_" & $getCurrentProcessId() & ".db")
  defer: removeFile(path)

  test "write, read back, last row id and changes":
    let db = openDb(path)
    defer: close(db)
    db.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, score REAL, note TEXT)")
    let insert = db.prepare("INSERT INTO t (name, score, note) VALUES (?1, ?2, ?3)")
    insert.bindText(1, "grün â¬"); insert.bindFloat(2, 1.5); insert.bindNull(3)
    check not insert.step()
    check db.lastRowId() == 1 and db.changes() == 1
    insert.reset()
    insert.bindText(1, "b"); insert.bindFloat(2, 2); insert.bindText(3, "n")
    discard insert.step()
    finalize(insert)
    let query = db.prepare("SELECT id, name, score, note FROM t ORDER BY id")
    defer: finalize(query)
    check query.step()
    check query.colInt(0) == 1 and query.colText(1) == "grün â¬" and query.colFloat(2) == 1.5 and query.colText(3) == ""
    check query.step() and query.colText(3) == "n"
    check not query.step()

  test "errors raise SqliteError; a read-only connection cannot write":
    expect(SqliteError): openDb(getTempDir() / "no_such_dir_xyz" / "a.db").close()
    let db = openDb(path)
    expect(SqliteError): db.exec("SELECT * FROM missing_table")
    expect(SqliteError): discard db.prepare("NOT SQL")
    close(db)
    let readOnlyDb = openDb(path, readOnly = true)
    defer: close(readOnlyDb)
    expect(SqliteError): readOnlyDb.exec("INSERT INTO t (name) VALUES ('x')")
