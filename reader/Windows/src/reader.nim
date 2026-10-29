import store
import feedcore/appdata

when isMainModule:
  let db = openStore(appDataFile("reader", "reader.db"))
  echo "reader.db schema v", schemaVersion(db)
  close(db)
