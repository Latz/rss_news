## Developer tool: writes a synthetic database (25 000 entities, 100 000 relation rows) for the performance targets.
##   nim c -r -d:release tests/make_stress_db.nim <path of the new db> [entities] [edges]
import std/[os, random, times, strutils, math]
import sqlite
import entitymesh/store

let path = paramStr(1)
let nEnt = if paramCount() >= 2: parseInt(paramStr(2)) else: 25_000
let nEdge = if paramCount() >= 3: parseInt(paramStr(3)) else: 100_000
for suffix in ["", "-wal", "-shm"]: removeFile(path & suffix)
var s = openStore(path)
let db = s.rawDb
let now = getTime().toUnix
var r = initRand(11)
db.exec("BEGIN")
let art = db.prepare("INSERT INTO articles (id,title,teaser,content_clean,url,publisher_domain,published_at,pos_x,pos_y,created_at) " &
  "VALUES (?1,?2,'','',?3,'stress.example',?4,0,0,?5)")
const nArt = 4000
for i in 0 ..< nArt:
  art.reset()
  art.bindText(1, "s" & $i); art.bindText(2, "Synthetic article " & $i); art.bindText(3, "http://stress.example/" & $i)
  art.bindInt(4, now - r.rand(10 * 86400)); art.bindInt(5, now)
  discard art.step()
art.finalize()
let ent = db.prepare("INSERT INTO entities (canonical_name, entity_type, aliases_json, first_seen, last_seen, mention_count) VALUES (?1,?2,'[]',?3,?4,?5)")
let types = ["ORG", "PERSON", "LOC", "TECH", "LAW"]
for i in 0 ..< nEnt:
  ent.reset()
  ent.bindText(1, "Entity " & $i); ent.bindText(2, types[r.rand(4)]); ent.bindInt(3, now - 30 * 86400); ent.bindInt(4, now)
  ent.bindInt(5, 2 + int(pow(r.rand(1.0), 4.0) * 400))
  discard ent.step()
ent.finalize()
let edge = db.prepare("INSERT OR IGNORE INTO entity_edges (source_id,target_id,relation_type,weight,last_updated,article_id) VALUES (?1,?2,?3,?4,?5,?6)")
let rels = ["CO_OCCURRENCE", "CO_OCCURRENCE", "CO_OCCURRENCE", "COOPERATION", "ACQUISITION", "CRITICIZES"]
var made = 0
while made < nEdge:
  # preferential attachment: low ids are hubs
  let a = 1 + int(pow(r.rand(1.0), 2.5) * float(nEnt - 1))
  let b = 1 + int(pow(r.rand(1.0), 2.5) * float(nEnt - 1))
  if a == b: continue
  edge.reset()
  edge.bindInt(1, a); edge.bindInt(2, b); edge.bindText(3, rels[r.rand(5)]); edge.bindFloat(4, 0.6 + r.rand(1.0))
  edge.bindInt(5, now - r.rand(20 * 86400)); edge.bindText(6, "s" & $r.rand(nArt - 1))
  discard edge.step()
  inc made
edge.finalize()
db.exec("INSERT OR IGNORE INTO em_processed (article_id) SELECT id FROM articles")
db.exec("COMMIT")
s.close()
echo "wrote ", path, " (", getFileSize(path) div 1024, " KB)"
