import std/os
import unittest2
import ../src/migrate

suite "takeOverOldData":
  test "the old folder and its database move to the new name":
    let root = getTempDir() / ("feedmatrix_migrate_dir_" & $getCurrentProcessId())
    createDir(root / "reader")
    writeFile(root / "reader" / "reader.db", "db")
    writeFile(root / "reader" / "feeds.json", "{}")
    takeOverOldData(root)
    check not dirExists(root / "reader")
    check readFile(root / "feedmatrix" / "feedmatrix.db") == "db"
    check fileExists(root / "feedmatrix" / "feeds.json")
    takeOverOldData(root)   # nothing left to take over
    removeDir(root)
  test "a reader folder without reader.db is another program's and stays":
    let root = getTempDir() / ("feedmatrix_migrate_dir3_" & $getCurrentProcessId())
    createDir(root / "reader")
    writeFile(root / "reader" / "settings.json", "{}")
    takeOverOldData(root)
    check dirExists(root / "reader")
    check not dirExists(root / "feedmatrix")
    removeDir(root)
  test "an existing new folder is left alone":
    let root = getTempDir() / ("feedmatrix_migrate_dir2_" & $getCurrentProcessId())
    createDir(root / "reader")
    writeFile(root / "reader" / "reader.db", "db")
    createDir(root / "feedmatrix")
    takeOverOldData(root)
    check dirExists(root / "reader")
    removeDir(root)
