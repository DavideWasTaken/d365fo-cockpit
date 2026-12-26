"""Turns the compiler's cross-reference files (xppc -xreffile) into the SQLite file that find_references reads.

    python -I build_references.py <out.sqlite> <folder with *.xref> [<standard.sqlite>]

With a standard file, the result is a copy of it plus the given packages.
"""
import datetime
import glob
import io
import os
import shutil
import sqlite3
import sys
import zipfile

KINDS = {"MethodCall": 1, "TypeReference": 2, "InterfaceImplementation": 3, "ClassExtended": 4, "TestCall": 5,
         "Property": 6, "Attribute": 7, "TestHelperCall": 8, "Tag": 9, "MethodOverride": 10}
TABLES = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE Modules(Id INTEGER PRIMARY KEY, Module TEXT);
CREATE TABLE Names(Id INTEGER PRIMARY KEY, Path TEXT, ModuleId INTEGER);
CREATE TABLE "References"(SourceId INTEGER, TargetId INTEGER, Kind INTEGER, Line INTEGER, "Column" INTEGER);
"""
INDEXES = """
CREATE INDEX IF NOT EXISTS NamesPath ON Names(Path COLLATE NOCASE);
CREATE INDEX IF NOT EXISTS ReferencesTarget ON "References"(TargetId);
CREATE INDEX IF NOT EXISTS ReferencesSource ON "References"(SourceId);
"""


def main(out, folder, standard=None):
    files = sorted(glob.glob(os.path.join(folder, "*.xref")))
    if not files:
        raise SystemExit(f"No .xref file in {folder}")
    part = out + ".part"
    if os.path.exists(part):
        os.remove(part)
    if standard:
        shutil.copyfile(standard, part)
    db = sqlite3.connect(part, isolation_level=None)
    # A failed run leaves only the .part file, so nothing here needs to survive a crash.
    db.executescript("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA cache_size=-1000000;")
    if not standard:
        db.executescript(TABLES)
    db.execute("BEGIN")
    modules = {name: i for i, name in db.execute("SELECT Id, Module FROM Modules")}
    names = {}
    next_name = db.execute("SELECT COALESCE(MAX(Id), 0) + 1 FROM Names").fetchone()[0]

    def name_id(path, module):
        nonlocal next_name
        found = names.get(path)
        if found is None:
            row = standard and db.execute("SELECT Id FROM Names WHERE Path = ? COLLATE NOCASE", (path,)).fetchone()
            if row:
                found = row[0]
            else:
                if module not in modules:
                    modules[module] = len(modules) + 1
                    db.execute("INSERT INTO Modules VALUES (?, ?)", (modules[module], module))
                found = next_name
                next_name += 1
                db.execute("INSERT INTO Names VALUES (?, ?, ?)", (found, path, modules[module]))
            names[path] = found
        return found

    def rows(file):
        with zipfile.ZipFile(file) as z, z.open("ElementReferences") as raw:
            for line in io.TextIOWrapper(raw, encoding="utf-16-le", newline="\n"):
                f = line.rstrip("\r\n").split("|")
                if len(f) != 9:
                    raise ValueError(f"Unexpected line in {file}: {line[:200]!r}")
                yield name_id(f[0], f[7]), name_id(f[1], f[8]), KINDS[f[2]], int(f[3]), int(f[4])

    for file in files:
        db.executemany('INSERT INTO "References" VALUES (?, ?, ?, ?, ?)', rows(file))
    db.execute("COMMIT")
    db.executescript(INDEXES)
    db.executemany("INSERT OR REPLACE INTO meta VALUES (?, ?)", [
        ("schema", "1"), ("kind", "full"), ("refs_without_source_removed", "0"),
        ("exported_at", datetime.datetime.now().astimezone().isoformat(timespec="seconds"))])
    total = db.execute('SELECT COUNT(*) FROM "References"').fetchone()[0]
    db.close()
    os.replace(part, out)
    print(f"{len(files)} packages, {total} references, {os.path.getsize(out) // 1048576} MB")


if __name__ == "__main__":
    main(*sys.argv[1:])
