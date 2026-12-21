import http.server
import json
import os
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from nota_store import Store, Problem
from nota_sync import keychain, origin, synchronize


class Isolated(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith("NOTA_") and k not in ("VISUAL", "EDITOR")}
        self.env.update(NOTA_HOME=temp.name, PYTHONUTF8="1", PYTHONDONTWRITEBYTECODE="1")

    def call(self, *args, code=0, data=b"", raw=False, env=None):
        cmd = [sys.executable, str(ROOT / "nota.py")] + list(args)
        if not raw:
            cmd.append("--json")
        result = subprocess.run(cmd, input=data, capture_output=True, cwd=self.directory,
                                env=env or self.env, timeout=10)
        self.assertEqual(result.returncode, code, (cmd, result.stdout, result.stderr))
        if raw:
            return result.stdout
        if code:
            self.assertEqual(json.loads(result.stderr)["code"], code)
        if result.stdout:
            return json.loads(result.stdout)

    def editor(self, source):
        path = self.directory / "editor de testes.py"
        path.write_text("import os, sys, pathlib, subprocess\n"
                        "path = pathlib.Path(sys.argv[-1])\n" + source, encoding="utf-8")
        command = [sys.executable, str(path)]
        self.env["EDITOR"] = (subprocess.list2cmdline(command) if os.name == "nt"
                              else shlex.join(command))

    def connect(self):
        db = Store(self.directory)
        self.addCleanup(db.close)
        return db


class Commands(Isolated):
    def test_markdown_and_search(self):
        text = "Não pagar R$ 1.500.\r\n\n**Ler** kvm02.".encode()
        title = "Ideia de verão"
        value = self.call("new", "--title", title, data=text)
        identifier = value["id"]
        self.assertEqual(uuid.UUID(identifier).version, 4)
        self.assertEqual(self.call("show", identifier[:6].upper(), raw=True), text)
        self.assertEqual(self.call("search", "VERAO")[0]["id"], identifier)
        self.assertEqual(self.call("search", "nao pagar")[0]["id"], identifier)
        self.assertFalse(self.call("search", "%"))
        self.assertEqual(self.call("list")[0]["displayTitle"], title)
        markdown = "# Ideia de verão\n\n".encode() + text
        self.assertEqual(self.call("export", identifier, raw=True), markdown)
        dest = self.directory / "cópia.md"
        self.call("export", identifier, "-o", str(dest))
        self.call("export", identifier, "-o", str(dest), code=1)
        self.assertEqual(dest.read_bytes(), markdown)
        if os.name != "nt":
            for file in [dest, self.directory / "nota.sqlite3"]:
                self.assertEqual(file.stat().st_mode & 0o077, 0)

    def test_trash_history_and_cancel(self):
        first = self.call("new", data=b"primeira")
        identifier = first["id"]
        for data in [b"", b"    ", b"primeira"]:
            self.assertEqual(self.call("edit", identifier, "--stdin", data=data), {"changed": False})
        self.call("edit", identifier, "--stdin", data=b"segunda")
        self.call("delete", identifier, code=2)
        self.assertEqual(self.call("status")["pending"], 2)
        self.call("delete", identifier, "--yes")
        self.assertFalse(self.call("list"))
        self.assertEqual(self.call("search", "segunda", "--trash")[0]["id"], identifier)
        self.call("edit", identifier, "--stdin", code=1)
        self.assertEqual(self.call("restore", identifier)["body"], "segunda")
        restored = self.call("restore", identifier, "--version", str(first["version"]))
        self.assertEqual(restored["body"], "primeira")
        self.assertEqual(len(self.call("history", identifier)), 5)
        self.assertEqual(self.call("status")["pending"], 5)

    def test_input_validation_and_terminal_safety(self):
        self.call("new", data=b"\xff", code=1)
        self.call("new", data=b"a" * 1048577, code=1)
        self.call("new", "--title", "á" * 513, data=b"body", code=1)
        self.call("new", data=b"\x1b[2Jlimpar")
        self.assertNotIn(b"\x1b", self.call("list", raw=True))
        self.call("show", "ac", code=2)
        self.call("sync", "--offline", code=2)
        self.assertIn(b"Nenhum conflito", self.call("conflicts", raw=True))
        self.assertEqual(self.call("status")["pending"], 1)

    def test_editor_preserves_concurrent_changes(self):
        identifier = self.call("new", data=b"antes")["id"]
        self.env["NOTA_TOKEN"] = "credencial-de-teste"
        self.editor("path.write_bytes(b'cancelar')\nsys.exit(1)")
        self.assertFalse(self.call("edit", identifier)["changed"])
        self.editor("assert 'NOTA_TOKEN' not in os.environ\n"
                    "assert path.read_bytes() == b'antes'\n"
                    f"subprocess.run([sys.executable, {str(ROOT / 'nota.py')!r}, "
                    f"'edit', {identifier!r}, '--stdin'], input=b'concorrente', "
                    "capture_output=True, check=True)\n"
                    "path.write_bytes(b'meu texto')")
        copy = self.call("edit", identifier, code=3)
        self.assertEqual(copy["conflictOf"], identifier)
        self.assertEqual(self.call("show", identifier)["body"], "concorrente")
        self.assertEqual(self.call("conflicts")[0]["body"], "meu texto")
        self.editor("path.write_bytes(b'meu texto + concorrente')")
        merged = self.call("resolve", copy["id"], "--use", "editor")
        self.assertEqual(merged["body"], "meu texto + concorrente")
        self.assertEqual(self.call("status")["conflicts"], 0)
        self.assertFalse(list(self.directory.glob("editar-*")))
        self.editor("path.write_bytes(b'b' * 1048577)")
        self.call("edit", identifier, code=1)
        self.assertEqual(self.call("show", identifier)["body"], "meu texto + concorrente")
        backup = next(self.directory.glob("editar-*/nota.md"))
        self.assertEqual(backup.stat().st_size, 1048577)

    def test_config_and_token_privacy(self):
        self.env["NOTA_TOKEN"] = "token-somente-no-ambiente"
        self.call("config", "--url", "http://servidor.invalid", code=2)
        self.call("config", "--url", "https://notas.invalid/", "--auto", "off")
        config = self.call("config")
        self.assertFalse(config["auto"])
        self.assertEqual(config["url"], "https://notas.invalid")
        self.assertNotIn(self.env["NOTA_TOKEN"], json.dumps(config))
        self.call("new", data=b"offline")
        self.call("config", "--url", "https://outro.invalid", code=4)
        self.assertNotIn(self.env["NOTA_TOKEN"].encode(), (self.directory / "nota.sqlite3").read_bytes())
        self.assertEqual(self.call("status")["pending"], 1)

    def test_keychain_commands_never_use_tokens_in_argv(self):
        store, token = self.connect(), "token_de_teste"
        called = []

        def security(command, **kwargs):
            called.append((command, kwargs))
            self.assertNotIn(token, str(command))
            value = token.encode() if "find-generic-password" in command else b""
            return subprocess.CompletedProcess(command, 0, stdout=value)
        with patch("nota_sync.sys.platform", "darwin"), patch("nota_sync.subprocess.run", security):
            keychain(store, "save", token)
            self.assertIn(token.encode(), called[0][1]["input"])
            self.assertEqual(keychain(store), token)
            keychain(store, "remove")
            with self.assertRaises(Problem):
                keychain(store, "save", "invalido\nexit")
        self.assertEqual(len(called), 4)

    def test_origins(self):
        self.assertEqual(origin("http://[::1]:8080/"), "http://[::1]:8080")
        self.assertEqual(origin("https://NOTAS.INVALID:443/"), "https://notas.invalid")
        for value in ["http://localhost.evil", "http://localhost:123/x", "https://a.invalid#x",
                      "https://a.invalid?x", "http://[::1]evil", "http://localhost:0",
                      "http://127.0.0.2", "https://usuario:segredo@host", "http://localhost\t",
                      "http://localhost\\@evil", "file:///tmp/test"]:
            with self.subTest(value=value), self.assertRaises(Problem):
                origin(value)


def remote(identifier, rev, body, deleted=False):
    return dict(id=identifier, rev=rev, body=body, deleted=deleted, title="",
                updatedAt="2026-01-01T00:00:00Z")


def page(cursor, *notes, more=False):
    return 200, {"cursor": cursor, "notes": list(notes), "hasMore": more}


class Transactions(Isolated):
    def test_outbox_rollback(self):
        db = self.connect()
        db.db.execute("""CREATE TRIGGER fail BEFORE INSERT ON outbox
                         BEGIN SELECT RAISE(ABORT, 'fila indisponível'); END""")
        with self.assertRaises(sqlite3.IntegrityError):
            db.new("", "texto")
        self.assertEqual(db.status()["active"], 0)
        self.assertEqual(db.db.execute("SELECT count(*) FROM versions").fetchone()[0], 0)

    def test_edit_during_post_and_duplicate_ack(self):
        first, other = self.connect(), self.connect()
        note = first.new("", "antes")
        op = first.head()
        server = Mock()
        sent = []
        rev1 = remote(note["id"], 1, "antes")
        rev2 = remote(note["id"], 2, "depois")

        def request(path, data=None):
            if data is None:
                return page(2, rev1, rev2)
            sent.append(data)
            if data["base"] == 0:
                other.change(note, "", "depois", False)
                self.assertEqual(other.head(), op)
                return 200, dict(note=rev1)
            self.assertFalse(other.finish(op, rev1))
            return 200, dict(note=rev2)
        server.request.side_effect = request
        self.assertEqual(synchronize(first, server)["sent"], 2)
        self.assertEqual([v["base"] for v in sent], [0, 1])
        self.assertNotEqual(sent[0]["opId"], sent[1]["opId"])
        self.assertEqual(first.find(note["id"])["body"], "depois")
        self.assertEqual(first.status()["pending"], 0)

    def test_invalid_ack_keeps_exact_payload(self):
        db = self.connect()
        note = db.new("", "original")
        initial = db.head()
        server = Mock()
        for response in [remote(note["id"], 1, "trocado"), remote(note["id"], 9, "original"),
                         remote(str(uuid.uuid4()), 1, "original")]:
            server.request.return_value = 200, dict(note=response)
            with self.assertRaises(Problem):
                synchronize(db, server)
            self.assertEqual(db.head(), initial)
            self.assertEqual(db.status()["cursor"], 0)

    def test_page_atomicity_and_replay(self):
        db = self.connect()
        identifier = str(uuid.uuid4())
        v1 = remote(identifier, 1, "texto")
        v2 = remote(identifier, 2, "texto", True)
        second = remote(str(uuid.uuid4()), 1, "outra")
        db.db.execute("""CREATE TRIGGER fail BEFORE INSERT ON settings WHEN NEW.key='cursor'
                         BEGIN SELECT RAISE(ABORT, 'sem espaço'); END""")
        with self.assertRaises(sqlite3.IntegrityError):
            db.apply_page(0, [v1], 1, False)
        self.assertEqual(db.status()["active"], 0)
        db.db.execute("DROP TRIGGER fail")
        server = Mock()
        server.request.side_effect = [page(1, v1, more=True), page(3, v2, dict(second, deleted=1))]
        with self.assertRaises(Problem):
            synchronize(db, server)
        self.assertEqual(db.status()["cursor"], 1)
        self.assertIsNone(db.status()["lastSync"])
        self.assertFalse(db.find(identifier)["deleted"])
        self.assertFalse(db.apply_page(0, [v1], 1, False))
        self.assertTrue(db.apply_page(1, [v2, second], 3, False))
        self.assertTrue(db.apply_page(3, [v1], 4, False))
        self.assertTrue(db.find(identifier)["deleted"])
        self.assertIsNotNone(db.status()["lastSync"])

    def test_edit_while_get_and_local_delete_conflict(self):
        db, other = self.connect(), self.connect()
        identifier = str(uuid.uuid4())
        one = remote(identifier, 1, "inicial")
        two = remote(identifier, 2, "novo texto")
        db.apply_page(0, [one], 1, False)
        server = Mock()
        calls = []

        def request(path, data=None):
            calls.append(path)
            if len(calls) == 1:
                other.change(other.find(identifier), "", "inicial", True)
                return page(2, two)
            if data:
                self.assertEqual(data["base"], 1)
                self.assertEqual(other.status()["cursor"], 1)
                return 409, dict(note=two, error="conflict")
            return page(2, two)
        server.request.side_effect = request
        synchronize(db, server)
        self.assertEqual(len(calls), 3)
        copy = next(db.listing(conflicts=True))
        self.assertTrue(copy["conflictDeleted"])
        self.assertFalse(copy["deleted"])
        self.assertEqual(copy["body"], "inicial")
        self.assertEqual(db.find(identifier)["body"], "novo texto")
        result, _ = db.resolve(copy, db.find(identifier), "local")
        self.assertTrue(result["deleted"])
        self.assertEqual(db.head()["base"], 2)

    def test_preserve_latest_local_against_remote_deletion(self):
        db = self.connect()
        note = db.new("", "antes")
        db.finish(db.head(), remote(note["id"], 1, "antes"))
        changed, _ = db.change(db.find(note["id"]), "", "meio", False)
        op = db.head()
        db.change(changed, "", "fim", False)
        tombstone = remote(note["id"], 2, "antes", True)
        self.assertTrue(db.finish(op, tombstone, True))
        self.assertFalse(db.finish(op, tombstone, True))
        self.assertEqual(db.status()["conflicts"], 1)
        self.assertEqual(db.status()["pending"], 0)
        copy = next(db.listing(conflicts=True))
        self.assertEqual(copy["body"], "fim")
        db.resolve(copy, db.find(note["id"]), "remote")
        self.assertTrue(db.find(note["id"])["deleted"])
        self.assertFalse(list(db.listing()))


class HttpFailures(Isolated):
    def setUp(self):
        super().setUp()
        self.finished = threading.Event()
        self.calls = []
        self.reply = (401, {})
        case = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                status, body = case.page
                self.send_response(status)
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())

            def do_POST(self):
                case.calls.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                status, body = case.reply
                if status == 0:
                    case.finished.wait(10)
                    return
                self.send_response(status)
                self.send_header("Location", "/redirect")
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.addCleanup(self.finished.set)
        self.env.update(NOTA_URL=f"http://127.0.0.1:{server.server_port}",
                        NOTA_TOKEN="TOKEN_DO_TESTE", NOTA_AUTO_SYNC="0")
        self.call("new", data=b"texto preservado")

    def test_rejected_operations_are_retried_identically(self):
        for status, code in [(302, "redir"), (401, "denied"), (409, "unknown_note"),
                             (409, "op_id_reused"), (500, "error")]:
            self.reply = status, {"error": code}
            self.call("sync", code=4)
        self.assertEqual(len(self.calls), 5)
        self.assertTrue(all(op == self.calls[0] for op in self.calls))
        self.assertEqual(self.call("status")["pending"], 1)

    def test_timeout_and_offline_mode(self):
        self.reply = 0, {}
        start = time.monotonic()
        self.call("sync", "--timeout", "1", code=4)
        self.assertLess(time.monotonic() - start, 5)
        self.finished.set()
        self.env["NOTA_AUTO_SYNC"] = "1"
        self.assertEqual(self.call("--offline", "list")[0]["body"], "texto preservado")
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(self.call("status")["pending"], 1)
        note = remote(self.calls[0]["id"], 1, "texto preservado")
        self.reply = 200, dict(note=note)
        self.page = page(1, note)
        self.assertFalse(self.call("list")[0]["pending"])
        self.assertEqual(self.calls[0], self.calls[1])
        self.page = 409, {"error": "cursor_invalid"}
        self.call("sync", code=4)
        self.assertEqual(self.call("status")["cursor"], 1)


if __name__ == "__main__":
    unittest.main()
