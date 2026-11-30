#!/usr/bin/env python3
"""Writes the schema-migration fixtures in Tests/OmegaJournalTests/Fixtures/migrations/.

    python3 scripts/make_migration_fixtures.py          # rewrite the fixtures
    python3 scripts/make_migration_fixtures.py --check  # exit 1 if they are out of date

Each fixture is the SQL a build left behind at one schema version: the
DDL of every migration up to that version, in the order those builds ran it
(CREATE TABLE, then ALTER TABLE ADD COLUMN, so column order matches a real
journal), plus a small made-up journal. Nothing comes from a real journal.

Entry and revision bodies are encrypted at rest (V8+) with the per-run test key,
which a fixture can't know in advance. So bodies sit in two sidecar tables
(`fixture_bodies`, `fixture_revision_bodies`); W2EngMigrationFixtureTests seals
them with the test key into `body_enc`, drops the sidecars, and only then opens
the file with DatabaseManager, exactly as a user's journal would be opened.

When a new schema version ships, add a fixture for it here (copy the newest
step, add the new migration's DDL) and rerun this script. Older fixtures never
change: they are what old builds wrote.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Tests", "OmegaJournalTests", "Fixtures", "migrations")

# --- DDL per migration, as shipped (see Sources/OmegaJournal/Data/DatabaseManager+*Migration*.swift) ---

V1_TO_V9 = """
CREATE TABLE schema_version (id INTEGER PRIMARY KEY CHECK (id = 1), version INTEGER NOT NULL DEFAULT 0);
-- V1
CREATE TABLE entries (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    body TEXT NOT NULL DEFAULT '',
    mood INTEGER DEFAULT 3,
    tags TEXT NOT NULL DEFAULT '',
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    is_pinned INTEGER NOT NULL DEFAULT 0,
    is_favorite INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- V2
CREATE TABLE tags (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL);
CREATE TABLE entry_tags (
    entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
    tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    PRIMARY KEY (entry_id, tag_id)
);
-- V3
CREATE VIRTUAL TABLE entries_fts USING fts5(entry_id UNINDEXED, title, body, tags);
-- V4
CREATE TABLE attachments (
    id TEXT PRIMARY KEY,
    entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
    filename TEXT NOT NULL,
    mime_type TEXT NOT NULL DEFAULT '',
    created_at REAL NOT NULL
);
CREATE INDEX idx_attachments_entry ON attachments(entry_id);
-- V5
ALTER TABLE entries ADD COLUMN deleted_at REAL;
ALTER TABLE entries ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0;
CREATE TABLE templates (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    body TEXT NOT NULL DEFAULT '',
    tags TEXT NOT NULL DEFAULT '',
    icon TEXT NOT NULL DEFAULT 'doc.text',
    sort_order INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX idx_entries_created ON entries(created_at DESC);
CREATE INDEX idx_entries_deleted ON entries(deleted_at);
CREATE INDEX idx_entry_tags_tag ON entry_tags(tag_id);
-- V6
ALTER TABLE entries ADD COLUMN word_count INTEGER NOT NULL DEFAULT 0;
CREATE INDEX idx_entries_word_count ON entries(word_count DESC);
-- V7
ALTER TABLE entries ADD COLUMN is_hidden INTEGER NOT NULL DEFAULT 0;
CREATE INDEX idx_entries_hidden ON entries(is_hidden);
-- V8
ALTER TABLE entries ADD COLUMN body_enc BLOB;
-- V9
CREATE TABLE entries_fts_map (fts_rowid INTEGER PRIMARY KEY AUTOINCREMENT, entry_id TEXT NOT NULL UNIQUE);
"""

V10 = """
-- V10
CREATE TABLE entry_revisions (
    id TEXT PRIMARY KEY,
    entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
    created_at REAL NOT NULL,
    title TEXT NOT NULL DEFAULT '',
    body_enc BLOB NOT NULL,
    word_count INTEGER NOT NULL DEFAULT 0,
    is_auto INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX idx_revisions_entry ON entry_revisions(entry_id, created_at DESC);
"""

V11 = """
-- V11
ALTER TABLE tags ADD COLUMN color TEXT;
CREATE TABLE journals (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    color TEXT NOT NULL DEFAULT '#8B5CF6',
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at REAL NOT NULL
);
INSERT INTO journals (id, name, color, sort_order, created_at) VALUES ('default', 'Journal', '#8B5CF6', 0, 1790000000);
ALTER TABLE entries ADD COLUMN journal_id TEXT NOT NULL DEFAULT 'default';
CREATE INDEX idx_entries_journal ON entries(journal_id);
"""

V12 = """
-- V12
CREATE TABLE metrics (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    kind TEXT NOT NULL DEFAULT 'scale',
    unit TEXT NOT NULL DEFAULT '',
    icon TEXT NOT NULL DEFAULT 'circle',
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_builtin INTEGER NOT NULL DEFAULT 0,
    is_archived INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE entry_metrics (
    day TEXT NOT NULL,
    metric_id TEXT NOT NULL REFERENCES metrics(id) ON DELETE CASCADE,
    value REAL NOT NULL,
    updated_at REAL NOT NULL DEFAULT 0,
    PRIMARY KEY (day, metric_id)
);
CREATE INDEX idx_entry_metrics_metric ON entry_metrics(metric_id, day);
CREATE TABLE habits (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    icon TEXT NOT NULL DEFAULT 'checkmark.circle',
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_archived INTEGER NOT NULL DEFAULT 0,
    created_at REAL NOT NULL DEFAULT 0
);
CREATE TABLE habit_log (
    habit_id TEXT NOT NULL REFERENCES habits(id) ON DELETE CASCADE,
    day TEXT NOT NULL,
    PRIMARY KEY (habit_id, day)
);
CREATE INDEX idx_habit_log_day ON habit_log(day);
INSERT INTO metrics (id, name, kind, unit, icon, sort_order, is_builtin) VALUES ('builtin-sleep', 'Sleep', 'number', 'h', 'bed.double.fill', 0, 1);
INSERT INTO metrics (id, name, kind, unit, icon, sort_order, is_builtin) VALUES ('builtin-energy', 'Energy', 'scale', '', 'bolt.fill', 1, 1);
INSERT INTO metrics (id, name, kind, unit, icon, sort_order, is_builtin) VALUES ('builtin-stress', 'Stress', 'scale', '', 'waveform.path.ecg', 2, 1);
"""

# V13 (FTS purge) and V14 (word_count backfill) changed data only, no DDL.
DDL = {9: V1_TO_V9}
DDL[10] = DDL[9] + V10
DDL[11] = DDL[10] + V11
DDL[12] = DDL[11] + V12
DDL[13] = DDL[12]
DDL[14] = DDL[13]

# --- The made-up journal ---

STAMPED = "Rain on the window and a long walk.\n\n<!-- stamp: loc=Lancaster%2C%20PA; wx=Rain%2012%C2%B0 -->"
ENTRIES = [
    # id, title, body, mood, tags, created, updated, pinned, favorite, deleted_at, archived, hidden, journal (V11+)
    ("fx-visible", "Morning pages", "First words of the day. Coffee, then the list.", 4, "walk,work/projects",
     1790000100, 1790000200, 0, 0, None, 0, 0, "default"),
    ("fx-hidden", "Private letter", "Words only the owner should read.", 2, "letters",
     1790086400, 1790086500, 0, 0, None, 0, 1, "default"),
    ("fx-trashed", "Old draft", "Thrown away but still restorable.", 3, "",
     1790172800, 1790172900, 0, 0, 1790200000, 0, 0, "default"),
    ("fx-archived", "Project retro", "What went well, what didn't.", 3, "work/projects",
     1790259200, 1790259300, 0, 0, None, 1, 0, "fx-work"),
    ("fx-stamped", "Rainy walk", STAMPED, 5, "walk",
     1790345600, 1790345700, 1, 1, None, 0, 0, "default"),
]
TAGS = ["walk", "work/projects", "letters"]


def q(value):
    if value is None:
        return "NULL"
    if isinstance(value, (int, float)):
        return str(value)
    return "'" + str(value).replace("'", "''") + "'"


def raw_word_count(body):
    """What builds before V14 stored: whitespace tokens, stamp included."""
    return len(body.split()) if body else 0


def editor_word_count(body):
    """V14+: stamp comment stripped (JournalEntry.countWords). Only used for the V14 fixture."""
    text = body.split("<!-- stamp:")[0]
    return len(text.split())


def data_sql(version):
    out = ["-- Made-up journal (never real content)."]
    has_journals = version >= 11
    for (eid, title, body, mood, tags, created, updated, pinned, fav, deleted, archived, hidden, journal) in ENTRIES:
        words = editor_word_count(body) if version >= 14 else raw_word_count(body)
        cols = ["id", "title", "body", "mood", "tags", "created_at", "updated_at", "is_pinned", "is_favorite",
                "deleted_at", "is_archived", "word_count", "is_hidden", "body_enc"]
        vals = [eid, title, "", mood, tags, created, updated, pinned, fav, deleted, archived, words, hidden, None]
        if has_journals:
            cols.append("journal_id")
            vals.append(journal)
        out.append("INSERT INTO entries (%s) VALUES (%s);" % (", ".join(cols), ", ".join(q(v) for v in vals)))
    for name in TAGS:
        if has_journals and name == "walk":
            out.append("INSERT INTO tags (name, color) VALUES (%s, '#3B82F6');" % q(name))
        else:
            out.append("INSERT INTO tags (name) VALUES (%s);" % q(name))
    for (eid, _t, _b, _m, tags, *_rest) in ENTRIES:
        for name in [t for t in tags.split(",") if t]:
            out.append("INSERT INTO entry_tags (entry_id, tag_id) SELECT %s, id FROM tags WHERE name = %s;" % (q(eid), q(name)))
    # FTS as V9+ builds kept it: titles and tags only, rowids from the map.
    for i, (eid, title, _b, _m, tags, *_rest) in enumerate(ENTRIES, start=1):
        out.append("INSERT INTO entries_fts_map (fts_rowid, entry_id) VALUES (%d, %s);" % (i, q(eid)))
        out.append("INSERT INTO entries_fts (rowid, entry_id, title, body, tags) VALUES (%d, %s, %s, '', %s);"
                   % (i, q(eid), q(title), q(tags.replace(",", " "))))
    out.append("INSERT INTO attachments (id, entry_id, filename, mime_type, created_at) "
               "VALUES ('fx-att-1', 'fx-visible', 'sketch.png', 'image/png', 1790000150);")
    out.append("INSERT INTO templates (id, name, body, tags, icon, sort_order) "
               "VALUES ('fx-template', 'Evening check', '## Today\\n', 'evening', 'moon', 0);")
    out.append("INSERT INTO settings (key, value) VALUES ('fixture.marker', 'v%d');" % version)
    if version >= 10:
        out.append("INSERT INTO entry_revisions (id, entry_id, created_at, title, body_enc, word_count, is_auto) "
                   "VALUES ('fx-rev-1', 'fx-visible', 1790000150, 'Morning pages', X'00', 4, 1);")
    if has_journals:
        out.append("INSERT INTO journals (id, name, color, sort_order, created_at) "
                   "VALUES ('fx-work', 'Work', '#10B981', 1, 1790000000);")
    if version >= 12:
        out.append("INSERT INTO entry_metrics (day, metric_id, value, updated_at) VALUES ('2026-09-23', 'builtin-sleep', 7.5, 1790000300);")
        out.append("INSERT INTO entry_metrics (day, metric_id, value, updated_at) VALUES ('2026-09-23', 'builtin-energy', 4, 1790000300);")
        out.append("INSERT INTO habits (id, name, icon, sort_order, is_archived, created_at) "
                   "VALUES ('fx-habit', 'Stretch', 'figure.walk', 0, 0, 1790000000);")
        out.append("INSERT INTO habit_log (habit_id, day) VALUES ('fx-habit', '2026-09-23');")
    return "\n".join(out)


def sidecar_sql(version):
    out = ["-- Sidecars: plaintext the test seals with the per-run key, then drops."]
    out.append("CREATE TABLE fixture_bodies (entry_id TEXT PRIMARY KEY, body TEXT NOT NULL);")
    for (eid, _t, body, *_rest) in ENTRIES:
        out.append("INSERT INTO fixture_bodies (entry_id, body) VALUES (%s, %s);" % (q(eid), q(body)))
    out.append("CREATE TABLE fixture_revision_bodies (revision_id TEXT PRIMARY KEY, body TEXT NOT NULL);")
    if version >= 10:
        out.append("INSERT INTO fixture_revision_bodies (revision_id, body) VALUES ('fx-rev-1', 'First words, an older draft.');")
    return "\n".join(out)


# Public releases per schema version (git tags). V9-V11 and V13 were development builds only.
RELEASES = {12: "v1.0.0 - v1.1.0", 14: "v1.2.0"}


def fixture(version):
    shipped = RELEASES.get(version, "development builds only")
    header = ("-- Omega Journal schema V%d as a build at that version left it (released in: %s).\n"
              "-- Generated by scripts/make_migration_fixtures.py; do not edit by hand.\n" % (version, shipped))
    return (header + "BEGIN;\n" + DDL[version].strip() + "\n"
            + "INSERT INTO schema_version (id, version) VALUES (1, %d);\n" % version
            + data_sql(version) + "\n" + sidecar_sql(version) + "\nCOMMIT;\n")


def main():
    check = "--check" in sys.argv[1:]
    os.makedirs(OUT, exist_ok=True)
    stale = []
    for version in sorted(DDL):
        path = os.path.join(OUT, "schema-v%02d.sql" % version)
        text = fixture(version)
        current = open(path, encoding="utf-8").read() if os.path.exists(path) else None
        if current != text:
            stale.append(path)
            if not check:
                with open(path, "w", encoding="utf-8") as f:
                    f.write(text)
    if check and stale:
        print("Out of date: " + ", ".join(os.path.relpath(p, ROOT) for p in stale), file=sys.stderr)
        return 1
    print(("Checked" if check else "Wrote") + " %d fixtures in %s" % (len(DDL), os.path.relpath(OUT, ROOT)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
