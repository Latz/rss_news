#!/usr/bin/env python3
"""Synchronises the reader of Linux (~/.config/reader) with the reader of Windows (%APPDATA%\\reader on the mounted
Windows partition) on a dual-boot PC. Both readers must be closed.

What is synchronised:
  - subscriptions (feeds.json: feeds, folders, titles, the pictures switch): written to both sides and into both
    databases, so new feeds can take stories at once; a feed removed on one side is removed on the other (with its
    stories, as the reader does);
  - stories: each side gets the ones it lacks (for feeds both hold), with their cached full text and share image;
  - read / starred: a change made on one side since the last sync wins; on the first sync (no base yet) read or
    starred on either side counts.

The state of the last sync (`sync-base.db` next to the Linux database) makes this a three-way merge: without
timestamps, it is the only way to tell "marked unread on Linux" from "not read yet on Windows". If both sides changed
the same feed differently (title, folder), --prefer decides (default: linux).

Not synchronised (per PC): settings.json, feedstate.json (HTTP caching), the picture cache, feed usage ranks.

  sync_readers.py                       # finds the Windows folder under /mnt/*/Users/*/AppData/Roaming/reader
  sync_readers.py --windows DIR --dry-run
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
                 "image_url", "thumb_url"]


# ---------------------------------------------------------------- feeds.json
def parse_feeds(text):
    """{url: {"title", "folder" (tuple), "images"}}, set of folder paths (tuples); like the reader's wantedFeeds."""
    root = json.loads(text) if text.strip() else {}
    feeds, folders = {}, set()
    for item in root.get("feeds", []):
        if isinstance(item, str):
            entry = {"url": item.strip(), "title": "", "folder": (), "images": False}
        elif isinstance(item, dict):
            folder = item.get("folder") or []
            if isinstance(folder, str):
                folder = [folder]
            entry = {"url": str(item.get("url", "")).strip(), "title": str(item.get("title", "")).strip(),
                     "folder": tuple(n.strip() for n in folder if isinstance(n, str) and n.strip()),
                     "images": bool(item.get("images", False))}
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
    """The file as the reader writes it (feeds by title, `title` left out when it is the address)."""
    feed_list = []
    for url, f in sorted(feeds.items(), key=lambda kv: ((kv[1]["title"] or kv[0]).lower(), kv[0])):
        item = {"url": url}
        if f["title"] and f["title"] != url:
            item["title"] = f["title"]
        if f["folder"]:
            item["folder"] = list(f["folder"])
        if f["images"]:
            item["images"] = True
        feed_list.append(item)
    root = {"version": 1, "folders": [list(p) for p in sorted(folders)], "feeds": feed_list}
    return json.dumps(root, indent=2, ensure_ascii=False) + "\n"


def merge_value(linux, windows, base, prefer):
    if linux == windows:
        return linux
    if base is not None:
        if linux == base:
            return windows      # only Windows changed it
        if windows == base:
            return linux        # only Linux changed it
    return linux if prefer == "linux" else windows


def merge_feeds(linux, windows, base, prefer, log):
    """Three-way merge of (feeds, folders); base None = first sync (nothing counts as removed)."""
    (lf, lfold), (wf, wfold) = linux, windows
    bf, bfold = base if base else ({}, set())
    merged = {}
    for url in set(lf) | set(wf):
        if url in lf and url in wf:
            b = bf.get(url, {})
            merged[url] = {k: merge_value(lf[url][k], wf[url][k], b.get(k) if b else None, prefer)
                           for k in ("title", "folder", "images")}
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
    db = sqlite3.connect(path, timeout=10, isolation_level=None)
    db.text_factory = bytes   # texts are copied byte for byte: a cached page may be no valid UTF-8 (a PDF, ...)
    db.execute("PRAGMA foreign_keys = ON")   # a removed feed takes its stories, full texts and share images
    db.execute("PRAGMA busy_timeout = 10000")
    return db


def text(value):
    return value.decode("utf-8", "replace") if isinstance(value, bytes) else value


def ensure_folder(db, path, cache):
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
    """The database's feeds made to match `feeds`; returns (added, changed, removed)."""
    have = {text(url): (fid, text(title), folder, images) for fid, url, title, folder, images
            in db.execute("SELECT id, url, title, folder_id, images FROM feed")}
    cache, added, changed, removed = {}, 0, 0, 0
    for url, f in feeds.items():
        folder = ensure_folder(db, f["folder"], cache) if f["folder"] else None
        if url not in have:
            db.execute("INSERT INTO feed (url, title, folder_id, images) VALUES (?, ?, ?, ?)",
                       (url, f["title"], folder, int(f["images"])))
            added += 1
            continue
        fid, title, old_folder, images = have[url]
        new_title = f["title"] if f["title"] else title
        if (new_title, folder, int(f["images"])) != (title, old_folder, images):
            db.execute("UPDATE feed SET title = ?, folder_id = ?, images = ? WHERE id = ?",
                       (new_title, folder, int(f["images"]), fid))
            changed += 1
    for url, (fid, *_rest) in have.items():
        if url not in feeds:
            db.execute("DELETE FROM feed WHERE id = ?", (fid,))
            removed += 1
    return added, changed, removed


def story_keys(db):
    """{(feed url, guid_key): (story id, read, starred)}"""
    return {(url, guid): (sid, read, starred) for sid, url, guid, read, starred in db.execute(
        "SELECT s.id, f.url, s.guid_key, s.read, s.starred FROM story s JOIN feed f ON f.id = s.feed_id")}


def copy_stories(src, dst, src_keys, dst_keys):
    """Stories of `src` that `dst` lacks (for feeds `dst` holds); returns how many."""
    feed_ids = dict(dst.execute("SELECT url, id FROM feed"))
    missing = [(key, v[0]) for key, v in src_keys.items() if key not in dst_keys and key[0] in feed_ids]
    cols = ", ".join(STORY_COLUMNS)
    marks = ", ".join(["?"] + [("CAST(? AS TEXT)" if c in TEXT_COLUMNS else "?") for c in STORY_COLUMNS])
    for i in range(0, len(missing), 500):
        chunk = missing[i:i + 500]
        ids = [sid for _, sid in chunk]
        url_of = {sid: key[0] for key, sid in chunk}
        rows = src.execute(f"SELECT id, {cols} FROM story WHERE id IN ({','.join('?' * len(ids))})", ids).fetchall()
        dst.executemany(f"INSERT OR IGNORE INTO story (feed_id, {cols}) VALUES ({marks})",
                        [(feed_ids[url_of[r[0]]],) + tuple(r[1:]) for r in rows])
    return len(missing)


def copy_cache(src, dst, table, columns, src_keys, dst_keys):
    """Rows of a per-story cache table (full text, share image) that `dst` lacks for a story both hold."""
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
    return [text(r[1]) for r in db.execute(f"PRAGMA table_info({table})")]


# ---------------------------------------------------------------- the sync
def reader_running():
    """The Linux reader holds de.latz.reader on the session bus while it runs."""
    try:
        out = subprocess.run(["busctl", "--user", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus",
                              "org.freedesktop.DBus", "NameHasOwner", "s", "de.latz.reader"],
                             capture_output=True, text=True, timeout=5).stdout
        return "true" in out
    except (OSError, subprocess.SubprocessError):
        return False


def find_windows_dir():
    for path in sorted(glob.glob("/mnt/*/Users/*/AppData/Roaming/reader")) + \
                sorted(glob.glob("/media/*/*/Users/*/AppData/Roaming/reader")):
        if os.path.exists(os.path.join(path, "reader.db")):
            return path
    return None


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except FileNotFoundError:
        return ""


def write_atomic(path, text):
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


def backup(db, path):
    """A consistent copy beside the database (one, replaced each time)."""
    target = sqlite3.connect(path + ".bak-sync")
    db.backup(target)
    target.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--linux", default=os.path.join(os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")), "reader"))
    parser.add_argument("--windows", help="the Windows reader's folder (default: found under /mnt)")
    parser.add_argument("--prefer", choices=["linux", "windows"], default="linux",
                        help="which side wins when both changed the same feed (default: linux)")
    parser.add_argument("--dry-run", action="store_true", help="show what would change, write nothing")
    parser.add_argument("--no-backup", action="store_true", help="skip the reader.db.bak-sync copies")
    args = parser.parse_args()

    windows_dir = args.windows or find_windows_dir()
    if not windows_dir or not os.path.exists(os.path.join(windows_dir, "reader.db")):
        sys.exit("Windows reader not found: is the Windows partition mounted? (--windows DIR)")
    linux_db_path = os.path.join(args.linux, "reader.db")
    windows_db_path = os.path.join(windows_dir, "reader.db")
    if not os.path.exists(linux_db_path):
        sys.exit(f"no Linux reader database at {linux_db_path}")
    if reader_running():
        sys.exit("the Linux reader is running: close it first")
    if not os.access(windows_dir, os.W_OK):
        sys.exit(f"{windows_dir} is not writable (Windows hibernated / fast startup? the partition is mounted read-only)")
    print(f"Linux:   {args.linux}\nWindows: {windows_dir}")

    base_path = os.path.join(args.linux, "sync-base.db")
    base = sqlite3.connect(base_path if not args.dry_run or os.path.exists(base_path) else ":memory:")
    base.text_factory = bytes   # story keys as the databases hold them (bytes)
    base.execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    base.execute("CREATE TABLE IF NOT EXISTS story (feed_url TEXT NOT NULL, guid_key TEXT NOT NULL, read INTEGER NOT NULL, "
                 "starred INTEGER NOT NULL, PRIMARY KEY (feed_url, guid_key)) WITHOUT ROWID")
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
        print("backups (reader.db.bak-sync) …")
        backup(ldb, linux_db_path)
        backup(wdb, windows_db_path)
    ldb.execute("BEGIN IMMEDIATE")
    wdb.execute("BEGIN IMMEDIATE")
    try:
        for name, db in (("Linux", ldb), ("Windows", wdb)):
            added, changed, removed = apply_feeds(db, merged)
            print(f"{name}: feeds +{added} ~{changed} -{removed}")

        lkeys, wkeys = story_keys(ldb), story_keys(wdb)
        to_windows = copy_stories(ldb, wdb, lkeys, wkeys)
        to_linux = copy_stories(wdb, ldb, wkeys, lkeys)
        print(f"stories: {to_linux} to Linux, {to_windows} to Windows")
        lkeys, wkeys = story_keys(ldb), story_keys(wdb)

        for table in ("fulltext", "share_image"):
            columns = [c for c in table_columns(ldb, table) if c != "story_id" and c in table_columns(wdb, table)]
            if columns:
                n_l = copy_cache(wdb, ldb, table, columns, wkeys, lkeys)
                n_w = copy_cache(ldb, wdb, table, columns, lkeys, wkeys)
                print(f"{table}: {n_l} to Linux, {n_w} to Windows")

        base_state = {} if first else {(u, g): (r, s) for u, g, r, s in base.execute("SELECT * FROM story")}
        updates_l, updates_w, final = [], [], {}
        changed_read = changed_star = 0
        for key in lkeys.keys() & wkeys.keys():
            lid, lread, lstar = lkeys[key]
            wid, wread, wstar = wkeys[key]
            b = base_state.get(key)
            if b is None:   # new since the last sync (or the first sync): read / starred on either side counts
                read, star = int(lread or wread), int(lstar or wstar)
            else:           # booleans: if both changed, both hold the same new value
                read = wread if lread == b[0] else lread
                star = wstar if lstar == b[1] else lstar
            final[key] = (read, star)
            if (read, star) != (lread, lstar):
                updates_l.append((read, star, lid))
            if (read, star) != (wread, wstar):
                updates_w.append((read, star, wid))
            changed_read += (lread != wread)
            changed_star += (lstar != wstar)
        ldb.executemany("UPDATE story SET read = ?, starred = ? WHERE id = ?", updates_l)
        wdb.executemany("UPDATE story SET read = ?, starred = ? WHERE id = ?", updates_w)
        print(f"read / starred: {len(updates_l)} stories updated on Linux, {len(updates_w)} on Windows "
              f"({changed_read} read and {changed_star} starred differed)")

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
    base.executemany("INSERT INTO story VALUES (?, ?, ?, ?)", [(u, g, r, s) for (u, g), (r, s) in final.items()])
    base.execute("INSERT OR REPLACE INTO meta VALUES ('feeds', ?)", (merged_text,))
    base.execute("COMMIT")
    base.close()
    print("done")


if __name__ == "__main__":
    main()
