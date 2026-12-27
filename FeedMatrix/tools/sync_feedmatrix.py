#!/usr/bin/env python3
"""Synchronises the FeedMatrix of Linux (~/.config/feedmatrix) with the FeedMatrix of Windows (%APPDATA%\\feedmatrix on the mounted
Windows partition) on a dual-boot PC. Both programs must be closed.

What is synchronised:
  - subscriptions (feeds.json: feeds, folders, titles, the pictures switch, the READ view): written to both sides and into both
    databases, so new feeds can take stories at once; a feed removed on one side is removed on the other (with its
    stories, as the FeedMatrix does);
  - stories: each side gets the ones it lacks (for feeds both hold), with their cached full text and share image;
  - read: read on either side wins (a story read on one side is read on both; "unread again" does not travel);
  - starred / read later: a change made on one side since the last sync wins; on the first sync (no base yet)
    starred or on the read-later list on either side counts.

Columns one side does not have yet (an older FeedMatrix there) are left alone.

The state of the last sync (`sync-base.db` next to the Linux database) makes this a three-way merge: without
timestamps, it is the only way to tell "star taken off on Linux" from "not starred yet on Windows". If both sides changed
the same feed differently (title, folder), --prefer decides (default: linux).

Not synchronised (per PC): settings.json, feedstate.json (HTTP caching), the picture cache, feed usage ranks.

  sync_feedmatrix.py                       # finds the Windows folder under /mnt/*/Users/*/AppData/Roaming/feedmatrix
  sync_feedmatrix.py --windows DIR --dry-run
  feedmatrix --autostart                    # (Linux FeedMatrix, installed as feedmatrix-sync) runs this before it opens

Input:  both folders' feeds.json and feedmatrix.db, sync-base.db; the options --linux, --windows, --prefer, --dry-run,
        --no-backup.
Output: both sides' feeds.json and feedmatrix.db made the same, sync-base.db, copies of the databases (.bak-sync); what
        changed on the console.
"""
import argparse
import glob
import json
import os
import shutil
import sqlite3
import subprocess
import sys

TEXT_COLUMNS = {"guid_key", "title", "author", "url", "html", "text", "image_url", "thumb_url"}
STORY_COLUMNS = ["guid_key", "title", "author", "url", "published", "html", "text", "read", "starred",
                 "image_url", "thumb_url", "later"]
VIEWS = ["default", "auto", "feed", "text", "story"]   # queries.nim ReadView: feed.view holds the index


# ---------------------------------------------------------------- feeds.json
def parse_feeds(text):
    """{url: {"title", "folder" (tuple), "images"}}, set of folder paths (tuples); like the FeedMatrix's wantedFeeds.

    Input:  text: the text of a feeds.json, may be empty
    Output: the feeds and the folders
    """
    root = json.loads(text) if text.strip() else {}
    feeds, folders = {}, set()
    for item in root.get("feeds", []):
        if isinstance(item, str):
            entry = {"url": item.strip(), "title": "", "folder": (), "images": False, "view": "default"}
        elif isinstance(item, dict):
            folder = item.get("folder") or []
            if isinstance(folder, str):
                folder = [folder]
            entry = {"url": str(item.get("url", "")).strip(), "title": str(item.get("title", "")).strip(),
                     "folder": tuple(n.strip() for n in folder if isinstance(n, str) and n.strip()),
                     "images": bool(item.get("images", False)),
                     "view": item.get("view") if item.get("view") in VIEWS else "default"}   # unknown: the default
        else:
            continue
        if not entry["url"].lower().startswith(("http://", "https://")) or entry["url"] in feeds:
            continue
        feeds[entry.pop("url")] = entry
    for path in root.get("folders", []):
        if isinstance(path, list):
            path = tuple(n.strip() for n in path if isinstance(n, str) and n.strip())
            if path:
                folders.add(path)
    return feeds, folders


def feeds_json(feeds, folders):
    """The file as the FeedMatrix writes it (feeds by title, `title` left out when it is the address).

    Input:  feeds, folders: as parse_feeds returns them
    Output: the file's text
    """
    feed_list = []
    for url, f in sorted(feeds.items(), key=lambda kv: ((kv[1]["title"] or kv[0]).lower(), kv[0])):
        item = {"url": url}
        if f["title"] and f["title"] != url:
            item["title"] = f["title"]
        if f["folder"]:
            item["folder"] = list(f["folder"])
        if f["images"]:
            item["images"] = True
        if f.get("view", "default") != "default":
            item["view"] = f["view"]
        feed_list.append(item)
    root = {"version": 1, "folders": [list(p) for p in sorted(folders)], "feeds": feed_list}
    return json.dumps(root, indent=2, ensure_ascii=False) + "\n"


def merge_value(linux, windows, base, prefer):
    """Three-way merge of one value: the side that changed it since the last sync wins.

    Input:  linux, windows: the values now; base: the value then, None = unknown; prefer: "linux" or "windows", who wins when
            both changed it
    Output: the value for both sides
    """
    if linux == windows:
        return linux
    if base is not None:
        if linux == base:
            return windows      # only Windows changed it
        if windows == base:
            return linux        # only Linux changed it
    return linux if prefer == "linux" else windows


def merge_feeds(linux, windows, base, prefer, log):
    """Three-way merge of (feeds, folders); base None = first sync (nothing counts as removed).

    Input:  linux, windows, base: as parse_feeds returns them; prefer: see merge_value; log: list for the messages
    Output: the feeds and folders for both sides; `log` with what was added and removed
    """
    (lf, lfold), (wf, wfold) = linux, windows
    bf, bfold = base if base else ({}, set())
    merged = {}
    for url in set(lf) | set(wf):
        if url in lf and url in wf:
            b = bf.get(url, {})
            merged[url] = {k: merge_value(lf[url][k], wf[url][k], b.get(k) if b else None, prefer)
                           for k in ("title", "folder", "images", "view")}
        elif url in lf:
            if base and url in bf:
                log.append(f"feed removed on Windows: {url}")
            else:
                merged[url] = dict(lf[url])
                log.append(f"feed added on Linux: {url}")
        else:
            if base and url in bf:
                log.append(f"feed removed on Linux: {url}")
            else:
                merged[url] = dict(wf[url])
                log.append(f"feed added on Windows: {url}")
    folders = set()
    for path in lfold | wfold:
        removed = base and path in bfold and (path not in lfold or path not in wfold)
        if not removed:
            folders.add(path)
    for f in merged.values():   # every folder a feed uses, with its parents
        for i in range(1, len(f["folder"]) + 1):
            folders.add(f["folder"][:i])
    return merged, folders


# ---------------------------------------------------------------- databases
def open_db(path):
    """Opens a FeedMatrix database.

    Input:  path: the file
    Output: the connection, texts as bytes, no transaction open
    """
    db = sqlite3.connect(path, timeout=10, isolation_level=None)
    db.text_factory = bytes   # texts are copied byte for byte: a cached page may be no valid UTF-8 (a PDF, ...)
    db.execute("PRAGMA foreign_keys = ON")   # a removed feed takes its stories, full texts and share images
    db.execute("PRAGMA busy_timeout = 10000")
    return db


def text(value):
    """A database text as str.

    Input:  value: bytes, or any other value
    Output: str for bytes, else the value itself
    """
    return value.decode("utf-8", "replace") if isinstance(value, bytes) else value


def ensure_folder(db, path, cache):
    """The folder at a path, made on the way if missing.

    Input:  db: the database; path: names from the top down; cache: {path: id} of the folders found so far
    Output: the folder's id, None for an empty path; `cache` with it
    """
    parent = None
    for i, name in enumerate(path):
        key = path[:i + 1]
        if key in cache:
            parent = cache[key]
            continue
        row = db.execute("SELECT id FROM folder WHERE coalesce(parent, 0) = coalesce(?, 0) AND name = ?",
                         (parent, name)).fetchone()
        parent = row[0] if row else db.execute("INSERT INTO folder (name, parent) VALUES (?, ?)",
                                               (name, parent)).lastrowid
        cache[key] = parent
    return parent


def apply_feeds(db, feeds):
    """The database's feeds made to match `feeds`; returns (added, changed, removed). feed.view only where it exists.

    Input:  db: the database; feeds: as parse_feeds returns them
    Output: the three counts; the feeds in the database
    """
    view_col = "view" in table_columns(db, "feed")
    view_sql = "view" if view_col else "0"
    have = {text(url): (fid, text(title), folder, images, view) for fid, url, title, folder, images, view
            in db.execute(f"SELECT id, url, title, folder_id, images, {view_sql} FROM feed")}
    cache, added, changed, removed = {}, 0, 0, 0
    for url, f in feeds.items():
        folder = ensure_folder(db, f["folder"], cache) if f["folder"] else None
        view = VIEWS.index(f.get("view", "default")) if view_col else 0
        if url not in have:
            if view_col:
                db.execute("INSERT INTO feed (url, title, folder_id, images, view) VALUES (?, ?, ?, ?, ?)",
                           (url, f["title"], folder, int(f["images"]), view))
            else:
                db.execute("INSERT INTO feed (url, title, folder_id, images) VALUES (?, ?, ?, ?)",
                           (url, f["title"], folder, int(f["images"])))
            added += 1
            continue
        fid, title, old_folder, images, old_view = have[url]
        new_title = f["title"] if f["title"] else title
        if (new_title, folder, int(f["images"]), view) != (title, old_folder, images, old_view):
            db.execute(f"UPDATE feed SET title = ?, folder_id = ?, images = ?{', view = ?' if view_col else ''} WHERE id = ?",
                       (new_title, folder, int(f["images"])) + ((view,) if view_col else ()) + (fid,))
            changed += 1
    for url, (fid, *_rest) in have.items():
        if url not in feeds:
            db.execute("DELETE FROM feed WHERE id = ?", (fid,))
            removed += 1
    return added, changed, removed


def story_keys(db):
    """{(feed url, guid_key): (story id, read, starred, later)}; later 0 where the column does not exist yet.

    Input:  db: the database
    Output: the dictionary
    """
    later = "s.later" if "later" in table_columns(db, "story") else "0"
    return {(url, guid): (sid, read, starred, lat) for sid, url, guid, read, starred, lat in db.execute(
        f"SELECT s.id, f.url, s.guid_key, s.read, s.starred, {later} FROM story s JOIN feed f ON f.id = s.feed_id")}


def copy_stories(src, dst, src_keys, dst_keys, columns):
    """Stories of `src` that `dst` lacks (for feeds `dst` holds); returns how many. `columns`: those both have.

    Input:  src, dst: the databases; src_keys, dst_keys: their story_keys; columns: as above
    Output: the number; the stories in `dst`
    """
    feed_ids = dict(dst.execute("SELECT url, id FROM feed"))
    missing = [(key, v[0]) for key, v in src_keys.items() if key not in dst_keys and key[0] in feed_ids]
    cols = ", ".join(columns)
    marks = ", ".join(["?"] + [("CAST(? AS TEXT)" if c in TEXT_COLUMNS else "?") for c in columns])
    for i in range(0, len(missing), 500):
        chunk = missing[i:i + 500]
        ids = [sid for _, sid in chunk]
        url_of = {sid: key[0] for key, sid in chunk}
        rows = src.execute(f"SELECT id, {cols} FROM story WHERE id IN ({','.join('?' * len(ids))})", ids).fetchall()
        dst.executemany(f"INSERT OR IGNORE INTO story (feed_id, {cols}) VALUES ({marks})",
                        [(feed_ids[url_of[r[0]]],) + tuple(r[1:]) for r in rows])
    return len(missing)


def copy_cache(src, dst, table, columns, src_keys, dst_keys):
    """Rows of a per-story cache table (full text, share image) that `dst` lacks for a story both hold.

    Input:  src, dst: the databases; table: its name; columns: those both have; src_keys, dst_keys: their story_keys
    Output: the number of rows; the rows in `dst`
    """
    by_id = {v[0]: key for key, v in src_keys.items()}
    have = {row[0] for row in dst.execute(f"SELECT story_id FROM {table}")}
    rows = []
    for row in src.execute(f"SELECT story_id, {', '.join(columns)} FROM {table}"):
        key = by_id.get(row[0])
        if key in dst_keys and dst_keys[key][0] not in have:
            rows.append((dst_keys[key][0],) + tuple(row[1:]))
    dst.executemany(f"INSERT OR IGNORE INTO {table} (story_id, {', '.join(columns)}) VALUES "
                    f"(?, {', '.join(['CAST(? AS TEXT)'] * len(columns))})", rows)
    return len(rows)


def table_columns(db, table):
    """The columns of a table.

    Input:  db: the database; table: its name
    Output: their names, empty when there is no such table
    """
    return [text(r[1]) for r in db.execute(f"PRAGMA table_info({table})")]


def merge_databases(ldb, wdb, merged, base, first, say):
    """Feeds, stories, caches and read / starred / later of both databases made the same, inside the transactions the
    caller opened. Returns (number of changes, the new base state).

    Input:  ldb, wdb: the Linux and Windows database; merged: the feeds for both; base: the database of the last sync; first:
            True = there was none; say: prints a line
    Output: as above; the base state is {(feed url, guid_key): (read, starred, later)}
    """
    feed_changes = cache_changes = 0
    for name, db in (("Linux", ldb), ("Windows", wdb)):
        added, changed, removed = apply_feeds(db, merged)
        feed_changes += added + changed + removed
        say(f"{name}: feeds +{added} ~{changed} -{removed}")

    lkeys, wkeys = story_keys(ldb), story_keys(wdb)
    columns = [c for c in STORY_COLUMNS if c in table_columns(ldb, "story") and c in table_columns(wdb, "story")]
    to_windows = copy_stories(ldb, wdb, lkeys, wkeys, columns)
    to_linux = copy_stories(wdb, ldb, wkeys, lkeys, columns)
    say(f"stories: {to_linux} to Linux, {to_windows} to Windows")
    lkeys, wkeys = story_keys(ldb), story_keys(wdb)

    for table in ("fulltext", "share_image"):
        columns = [c for c in table_columns(ldb, table) if c != "story_id" and c in table_columns(wdb, table)]
        if columns:
            n_l = copy_cache(wdb, ldb, table, columns, wkeys, lkeys)
            n_w = copy_cache(ldb, wdb, table, columns, lkeys, wkeys)
            cache_changes += n_l + n_w
            say(f"{table}: {n_l} to Linux, {n_w} to Windows")

    base_state = {} if first else {(u, g): (r, s, lat) for u, g, r, s, lat in
                                   base.execute("SELECT feed_url, guid_key, read, starred, later FROM story")}
    updates_l, updates_w, final = [], [], {}
    changed_read = changed_star = changed_later = 0
    for key in lkeys.keys() & wkeys.keys():
        lid, lread, lstar, llater = lkeys[key]
        wid, wread, wstar, wlater = wkeys[key]
        b = base_state.get(key)
        read = int(lread or wread)   # read wins, always
        if b is None:   # new since the last sync (or the first sync): starred / on the list on either side counts
            star, later = int(lstar or wstar), max(llater, wlater)
        else:           # the side that changed it since the last sync wins
            star = wstar if lstar == b[1] else lstar
            later = wlater if llater == b[2] else llater
        final[key] = (read, star, later)
        if (read, star, later) != (lread, lstar, llater):
            updates_l.append((read, star, later, lid))
        if (read, star, later) != (wread, wstar, wlater):
            updates_w.append((read, star, later, wid))
        changed_read += (lread != wread)
        changed_star += (lstar != wstar)
        changed_later += (llater != wlater)
    for db, updates in ((ldb, updates_l), (wdb, updates_w)):
        if "later" in table_columns(db, "story"):
            db.executemany("UPDATE story SET read = ?, starred = ?, later = ? WHERE id = ?", updates)
        else:
            db.executemany("UPDATE story SET read = ?, starred = ? WHERE id = ?", [(r, s, i) for r, s, _, i in updates])
    say(f"read / starred / later: {len(updates_l)} stories updated on Linux, {len(updates_w)} on Windows "
        f"({changed_read} read, {changed_star} starred and {changed_later} read-later differed)")
    changes = (feed_changes + to_linux + to_windows + cache_changes + len(updates_l) + len(updates_w))
    return changes, final


# ---------------------------------------------------------------- the sync
def feedmatrix_running():
    """The Linux FeedMatrix holds de.latz.feedmatrix on the session bus while it runs.

    Input:  none (the session bus)
    Output: True: it runs; False also without a bus
    """
    try:
        out = subprocess.run(["busctl", "--user", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus",
                              "org.freedesktop.DBus", "NameHasOwner", "s", "de.latz.feedmatrix"],
                             capture_output=True, text=True, timeout=5).stdout
        return "true" in out
    except (OSError, subprocess.SubprocessError):
        return False


def find_windows_dir():
    """Looks for the Windows FeedMatrix's folder on the mounted partitions.

    Input:  none (/mnt, /media)
    Output: the path, None = not found
    """
    for path in sorted(glob.glob("/mnt/*/Users/*/AppData/Roaming/feedmatrix")) + \
                sorted(glob.glob("/media/*/*/Users/*/AppData/Roaming/feedmatrix")):
        if os.path.exists(os.path.join(path, "feedmatrix.db")):
            return path
    return None


def read_text(path):
    """Reads a text file.

    Input:  path: the file
    Output: its text, "" when it does not exist
    """
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except FileNotFoundError:
        return ""


def write_atomic(path, text):
    """Writes a text file beside the target and renames it, so nobody sees half a file.

    Input:  path: the file; text: its new content
    Output: the file
    """
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


def backup(db, path):
    """A consistent copy beside the database (one, replaced each time).

    Input:  db: the database; path: its file
    Output: the copy <path>.bak-sync
    """
    target = sqlite3.connect(path + ".bak-sync")
    db.backup(target)
    target.close()


def main():
    """Runs the sync.

    Input:  none (the command line, see above)
    Output: both sides made the same, messages on the console; ends with an error message when it cannot start
    """
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--linux", default=os.path.join(os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")), "feedmatrix"))
    parser.add_argument("--windows", help="the Windows FeedMatrix's folder (default: found under /mnt)")
    parser.add_argument("--prefer", choices=["linux", "windows"], default="linux",
                        help="which side wins when both changed the same feed (default: linux)")
    parser.add_argument("--dry-run", action="store_true", help="show what would change, write nothing")
    parser.add_argument("--no-backup", action="store_true", help="skip the feedmatrix.db.bak-sync copies")
    args = parser.parse_args()

    windows_dir = args.windows or find_windows_dir()
    if not windows_dir or not os.path.exists(os.path.join(windows_dir, "feedmatrix.db")):
        sys.exit("Windows FeedMatrix not found: is the Windows partition mounted? (--windows DIR)")
    linux_db_path = os.path.join(args.linux, "feedmatrix.db")
    windows_db_path = os.path.join(windows_dir, "feedmatrix.db")
    if not os.path.exists(linux_db_path):
        sys.exit(f"no Linux FeedMatrix database at {linux_db_path}")
    if feedmatrix_running():
        sys.exit("the Linux FeedMatrix is running: close it first")
    if not os.access(windows_dir, os.W_OK):
        sys.exit(f"{windows_dir} is not writable (Windows hibernated / fast startup? the partition is mounted read-only)")
    print(f"Linux:   {args.linux}\nWindows: {windows_dir}")

    base_path = os.path.join(args.linux, "sync-base.db")
    base = sqlite3.connect(base_path if not args.dry_run or os.path.exists(base_path) else ":memory:")
    base.text_factory = bytes   # story keys as the databases hold them (bytes)
    base.execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    base.execute("CREATE TABLE IF NOT EXISTS story (feed_url TEXT NOT NULL, guid_key TEXT NOT NULL, read INTEGER NOT NULL, "
                 "starred INTEGER NOT NULL, later INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (feed_url, guid_key)) WITHOUT ROWID")
    if "later" not in table_columns(base, "story"):   # a base from before read later: nothing was on the list then
        base.execute("ALTER TABLE story ADD COLUMN later INTEGER NOT NULL DEFAULT 0")
    row = base.execute("SELECT CAST(value AS TEXT) FROM meta WHERE key = 'feeds'").fetchone()
    row = (row[0].decode("utf-8"),) if row else None
    first = row is None
    print("first sync: nothing counts as removed, read / starred on either side counts" if first else "three-way sync")

    log = []
    linux_feeds_path = os.path.join(args.linux, "feeds.json")
    windows_feeds_path = os.path.join(windows_dir, "feeds.json")
    merged, folders = merge_feeds(parse_feeds(read_text(linux_feeds_path)), parse_feeds(read_text(windows_feeds_path)),
                                  None if first else parse_feeds(row[0]), args.prefer, log)
    merged_text = feeds_json(merged, folders)

    ldb, wdb = open_db(linux_db_path), open_db(windows_db_path)
    if not args.dry_run and not args.no_backup:
        # backups only when something will change: copying two large databases (one on NTFS) takes far longer than
        # the sync itself, and at login the window waits for it
        ldb.execute("BEGIN IMMEDIATE")
        wdb.execute("BEGIN IMMEDIATE")
        try:
            changes, _ = merge_databases(ldb, wdb, merged, base, first, lambda *a: None)
        finally:
            ldb.execute("ROLLBACK")
            wdb.execute("ROLLBACK")
        files_change = any(read_text(p) != merged_text for p in (linux_feeds_path, windows_feeds_path))
        if changes or files_change:
            print("backups (feedmatrix.db.bak-sync) …")
            backup(ldb, linux_db_path)
            backup(wdb, windows_db_path)
        else:
            print("nothing to change: no backups")
    ldb.execute("BEGIN IMMEDIATE")
    wdb.execute("BEGIN IMMEDIATE")
    try:
        changes, final = merge_databases(ldb, wdb, merged, base, first, print)

        for line in log[:30]:
            print("  " + line)
        if len(log) > 30:
            print(f"  … {len(log) - 30} more")

        if args.dry_run:
            ldb.execute("ROLLBACK")
            wdb.execute("ROLLBACK")
            print("dry run: nothing written")
            return
        for path in (linux_feeds_path, windows_feeds_path):
            if os.path.exists(path):
                shutil.copyfile(path, path + ".bak-sync")
            write_atomic(path, merged_text)
        wdb.execute("COMMIT")
        ldb.execute("COMMIT")
    except BaseException:
        for db in (ldb, wdb):
            if db.in_transaction:
                db.execute("ROLLBACK")
        raise
    for db in (ldb, wdb):
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)")   # Windows finds one file, no WAL from another system
        db.close()

    base.execute("BEGIN")
    base.execute("DELETE FROM story")
    base.executemany("INSERT INTO story (feed_url, guid_key, read, starred, later) VALUES (?, ?, ?, ?, ?)",
                     [(u, g, r, s, lat) for (u, g), (r, s, lat) in final.items()])
    base.execute("INSERT OR REPLACE INTO meta VALUES ('feeds', ?)", (merged_text,))
    base.execute("COMMIT")
    base.close()
    print("done")


if __name__ == "__main__":
    main()
