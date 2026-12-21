"""Armazenamento local, fila durável e resolução de conflitos."""

import os
import re
import sqlite3
import sys
import unicodedata
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

BODY_LIMIT = 1_048_576
TITLE_LIMIT = 1024
MAX_INT = 2**63 - 1


class Problem(Exception):
    def __init__(self, message, code=1):
        super().__init__(message)
        self.code = code


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def home():
    if os.environ.get("NOTA_HOME"):
        return Path(os.environ["NOTA_HOME"]).expanduser().absolute()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Nota"
    if os.name == "nt":
        return Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData/Local") / "Nota"
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "nota"


def fold(text):
    return "".join(c for c in unicodedata.normalize("NFKD", text.casefold())
                   if not unicodedata.combining(c))


def check_text(title, body, code=1):
    for value, size, label in ((title, TITLE_LIMIT, "título"), (body, BODY_LIMIT, "texto")):
        try:
            if type(value) is not str or len(value.encode("utf-8")) > size:
                raise Problem(f"O {label} precisa ter até {size} bytes em UTF-8.", code)
        except UnicodeError:
            raise Problem(f"O {label} precisa estar em UTF-8.", code) from None


def summary(note):
    from nota_meta import content
    title = note["title"].strip() or next(
        (line.strip().lstrip("#").strip() for line in content(note["body"]).splitlines() if line.strip()),
        "")
    title = title or "Sem título"
    if note["conflictOf"]:
        hint = "Exclusão em conflito" if note["conflictDeleted"] else "Conflito"
        title = hint + " · " + title
    return title[:100]


_SCHEMA = [
    "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
    """CREATE TABLE versions (
       version INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL,
       title TEXT NOT NULL, body TEXT NOT NULL, deleted INTEGER NOT NULL,
       updatedAt TEXT NOT NULL, source TEXT NOT NULL)""",
    "CREATE INDEX history ON versions(id, version)",
    """CREATE TABLE notes (
       id TEXT PRIMARY KEY, version INTEGER NOT NULL REFERENCES versions,
       rev INTEGER NOT NULL, updatedAt TEXT NOT NULL,
       conflictOf TEXT, conflictDeleted INTEGER NOT NULL DEFAULT 0,
       conflictReason TEXT)""",
    """CREATE TABLE outbox (
       version INTEGER PRIMARY KEY REFERENCES versions,
       id TEXT NOT NULL REFERENCES notes, opId TEXT UNIQUE NOT NULL, base INTEGER)""",
    "CREATE INDEX queued ON outbox(id, version)",
]

_VIEW = """SELECT n.*, v.title, v.body, v.deleted,
                  EXISTS (SELECT 1 FROM outbox o WHERE o.id = n.id) AS pending
           FROM notes n JOIN versions v ON n.version = v.version"""


def as_note(row):
    note = dict(row)
    for key in ("pending", "deleted", "conflictDeleted"):
        note[key] = bool(note[key])
    note["displayTitle"] = summary(note)
    return note


class Store:
    def __init__(self, directory):
        self.path = directory / "nota.sqlite3"
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.db = sqlite3.connect(str(self.path), isolation_level=None, timeout=4)
        self.db.row_factory = sqlite3.Row
        self.db.create_function("fold", 1, fold, deterministic=True)
        self.db.execute("PRAGMA foreign_keys=ON")
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.execute("PRAGMA temp_store=MEMORY")
        with self.write():
            version = self.db.execute("PRAGMA user_version").fetchone()[0]
            if version == 0:
                for sql in _SCHEMA:
                    self.db.execute(sql)
                self.db.execute("PRAGMA user_version=1")
                self.set("credential", str(uuid.uuid4()))
            elif version != 1:
                raise Problem("O banco foi criado por outra versão do Nota. Atualize a CLI.")

    def close(self):
        self.db.close()

    @contextmanager
    def write(self):
        self.db.execute("BEGIN IMMEDIATE")
        with self.db:
            yield

    def get(self, key, default=None):
        row = self.db.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        return row[0] if row else default

    def set(self, key, value):
        self.db.execute("INSERT OR REPLACE INTO settings VALUES (?,?)", (key, str(value)))

    def find(self, identifier):
        if not re.fullmatch(r"[a-fA-F0-9-]{4,36}", identifier):
            raise Problem("Informe o UUID ou pelo menos quatro dígitos iniciais.", 2)
        prefix = identifier.lower().replace("-", "")
        if not 4 <= len(prefix) <= 32:
            raise Problem("Prefixo de nota inválido.", 2)
        if len(prefix) == 32:
            rows = self.db.execute(_VIEW + " WHERE n.id=?", (str(uuid.UUID(prefix)),)).fetchall()
        else:
            rows = self.db.execute(_VIEW + " WHERE replace(n.id,'-','') LIKE ? LIMIT 2",
                                   (prefix + "%",)).fetchall()
        if not rows:
            raise Problem("Nota não encontrada.")
        if len(rows) > 1:
            raise Problem("Mais de uma nota corresponde ao prefixo. Use mais dígitos.", 2)
        return as_note(rows[0])

    def listing(self, trash=False, query=None, conflicts=False):
        sql = _VIEW + " WHERE v.deleted=?"
        params = [int(trash)]
        if conflicts:
            sql += " AND n.conflictOf IS NOT NULL"
        if query is not None:
            sql += " AND (instr(fold(v.title),?) OR instr(fold(v.body),?))"
            params.extend([fold(query)] * 2)
        sql += " ORDER BY n.updatedAt DESC, n.version DESC"
        return (as_note(row) for row in self.db.execute(sql, params))

    def history(self, identifier, version=None):
        if version is not None:
            if not 1 <= version <= MAX_INT:
                raise Problem("Versão local inválida.", 2)
            row = self.db.execute("SELECT * FROM versions WHERE id=? AND version=?",
                                  (identifier, version)).fetchone()
            if not row:
                raise Problem("Versão local não encontrada para esta nota.")
            return dict(row, deleted=bool(row["deleted"]))
        return [dict(row, deleted=bool(row["deleted"])) for row in self.db.execute(
            "SELECT version, updatedAt, source, deleted, title FROM versions "
            "WHERE id=? ORDER BY version DESC", (identifier,))]

    def status(self):
        return dict(self.db.execute("""
            SELECT
            (SELECT count(*) FROM notes n JOIN versions v ON n.version=v.version
                WHERE NOT v.deleted) AS active,
            (SELECT count(*) FROM notes n JOIN versions v ON n.version=v.version
                WHERE v.deleted) AS trash,
            (SELECT count(*) FROM notes WHERE conflictOf IS NOT NULL) AS conflicts,
            (SELECT count(*) FROM outbox) AS pending,
            (SELECT value FROM settings WHERE key='lastSync') AS lastSync,
            COALESCE((SELECT CAST(value AS INTEGER) FROM settings WHERE key='cursor'),0) AS cursor
        """).fetchone())

    def _save(self, note, source, queue=False):
        check_text(note["title"], note["body"])
        row = dict(note)
        row.setdefault("id", str(uuid.uuid4()))
        row.setdefault("rev", 0)
        row.setdefault("conflictOf", None)
        row.setdefault("conflictDeleted", False)
        row.setdefault("conflictReason", None)
        if source != "remote":
            row["updatedAt"] = now()
        row["source"] = source
        row["version"] = self.db.execute("""
            INSERT INTO versions(id, title, body, deleted, updatedAt, source)
            VALUES (:id, :title, :body, :deleted, :updatedAt, :source)""", row).lastrowid
        self.db.execute("""
            INSERT INTO notes(id, version, rev, updatedAt, conflictOf, conflictDeleted, conflictReason)
            VALUES (:id, :version, :rev, :updatedAt, :conflictOf, :conflictDeleted, :conflictReason)
            ON CONFLICT(id) DO UPDATE SET version=:version, rev=:rev, updatedAt=:updatedAt,
               conflictOf=:conflictOf, conflictDeleted=:conflictDeleted, conflictReason=:conflictReason
        """, row)
        if queue:
            # Uma operação sucessora só recebe a base ao confirmar a anterior.
            self.db.execute("""
                INSERT INTO outbox(version, id, opId, base)
                VALUES (?, ?, ?, CASE WHEN EXISTS(SELECT 1 FROM outbox WHERE id=?)
                              THEN NULL ELSE ? END)""",
                (row["version"], row["id"], str(uuid.uuid4()), row["id"], row["rev"]))
        return self.find(row["id"])

    def new(self, title, body):
        with self.write():
            return self._save(dict(title=title, body=body, deleted=False), "local", True)

    def _copy(self, note, reason):
        return self._save(dict(title=note["title"], body=note["body"], deleted=False,
                               conflictOf=note["conflictOf"] or note["id"],
                               conflictDeleted=note["deleted"] or note["conflictDeleted"],
                               conflictReason=reason), "conflict")

    def change(self, before, title, body, deleted):
        with self.write():
            newer = dict(before, title=title, body=body, deleted=deleted)
            current = self.db.execute("SELECT version FROM notes WHERE id=?",
                                      (before["id"],)).fetchone()
            if not current or current[0] != before["version"]:
                if deleted:
                    raise Problem("A nota mudou. Confira a nova versão antes de excluir.", 3)
                return self._copy(newer, "editor"), True
            newer["rev"] = self.find(before["id"])["rev"]
            return self._save(newer, "local", not newer["conflictOf"]), False

    def resolve(self, copy, original, use, body=None):
        with self.write():
            current_copy = self.db.execute("SELECT version FROM notes WHERE id=? AND "
                                           "conflictOf IS NOT NULL", (copy["id"],)).fetchone()
            target = self.find(original["id"])
            if (not current_copy or current_copy["version"] != copy["version"]
                    or target["version"] != original["version"]):
                if use == "editor":
                    return self._copy(dict(copy, body=body, conflictDeleted=False), "editor"), True
                raise Problem("Uma versão mudou. Compare as notas de novo.", 3)
            if use == "both":
                kept = dict(copy, conflictOf=None, conflictDeleted=False, conflictReason=None)
                return self._save(kept, "local", True), False
            if use != "remote":
                chosen = dict(target, title=copy["title"],
                              body=body if use == "editor" else copy["body"],
                              deleted=False if use == "editor" else copy["conflictDeleted"])
                target = self._save(chosen, "local", True)
            self.db.execute("DELETE FROM notes WHERE id=?", (copy["id"],))
            return target, False

    def head(self):
        row = self.db.execute("""
            SELECT o.opId, o.id, o.base, v.title, v.body, v.deleted
            FROM outbox o JOIN versions v ON o.version=v.version
            WHERE o.base IS NOT NULL ORDER BY o.version LIMIT 1""").fetchone()
        return dict(row, deleted=bool(row["deleted"])) if row else None

    def finish(self, op, remote, conflict=False):
        with self.write():
            queued = self.db.execute("SELECT 1 FROM outbox WHERE opId=?", (op["opId"],))
            if not queued.fetchone():
                return False
            if conflict:
                self._copy(self.find(op["id"]), "server")
                self.db.execute("DELETE FROM outbox WHERE id=?", (op["id"],))
                self._save(remote, "remote")
                return True
            self.db.execute("DELETE FROM outbox WHERE opId=?", (op["opId"],))
            advanced = self.db.execute("""
                UPDATE outbox SET base=? WHERE version=(
                    SELECT min(version) FROM outbox WHERE id=?)""", (remote["rev"], op["id"]))
            self.db.execute("""
                UPDATE notes SET rev=?, updatedAt=CASE WHEN ? THEN updatedAt ELSE ? END
                WHERE id=?""", (remote["rev"], advanced.rowcount, remote["updatedAt"], op["id"]))
            return True

    def apply_page(self, start, notes, cursor, more):
        with self.write():
            if int(self.get("cursor", 0)) != start:
                return False
            # Se houve edição durante o GET, envie primeiro e releia a página.
            if self.db.execute("SELECT 1 FROM outbox LIMIT 1").fetchone():
                return False
            for item in notes:
                old = self.db.execute("""
                    SELECT rev, conflictOf FROM notes WHERE id=?""", (item["id"],)).fetchone()
                if old and old["conflictOf"]:
                    raise Problem("Um ID remoto coincide com uma cópia de conflito local.", 4)
                if old and old["rev"] >= item["rev"]:
                    continue
                self._save(item, "remote")
            self.set("cursor", cursor)
            if not more:
                self.set("lastSync", now())
            return True
