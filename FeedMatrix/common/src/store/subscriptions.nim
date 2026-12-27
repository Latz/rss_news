## Adding feeds and folders, deleting folders.
##
## Input:  the open database; the address, title and folder of a feed, or the name, parent or id of a folder.
## Output: changed rows of the feed and folder tables; the id of the added feed or folder.
import sqlite

proc addFolder*(db: PDb, name: string, parent = 0'i64): int64 =
  ## Makes a folder.
  ## Input:  db: the store; name: its name; parent: id of the folder around it, 0 = top level
  ## Output: the folder's id
  let st = db.prepare("INSERT INTO folder (name, parent) VALUES (?1, nullif(?2, 0))")
  defer: finalize(st)
  st.bindText(1, name); st.bindInt(2, parent)
  discard st.step()
  db.lastRowId()

proc addFeed*(db: PDb, url: string, title = "", folderId = 0'i64): int64 =
  ## Returns the id of the feed, also when the url exists already (folder and title stay as they are).
  ## Input:  db: the store; url: the feed's address; title: its title, "" = not known yet; folderId: its folder, 0 = top level
  ## Output: the feed's id
  let st = db.prepare("INSERT OR IGNORE INTO feed (url, title, folder_id) VALUES (?1, ?2, nullif(?3, 0))")
  defer: finalize(st)
  st.bindText(1, url); st.bindText(2, title); st.bindInt(3, folderId)
  discard st.step()
  if db.changes() > 0: return db.lastRowId()
  let q = db.prepare("SELECT id FROM feed WHERE url = ?1")
  defer: finalize(q)
  q.bindText(1, url)
  if q.step(): q.colInt(0) else: 0

proc deleteFolder*(db: PDb, id: int64) =
  ## Deletes the folder with all its subfolders at any depth; feeds inside stay, without a folder.
  ## Input:  db: the store; id: the folder's id
  ## Output: the folders gone from the store
  db.exec("""WITH RECURSIVE sub(id) AS (SELECT """ & $id & """ UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id)
             DELETE FROM folder WHERE id IN (SELECT id FROM sub)""")
