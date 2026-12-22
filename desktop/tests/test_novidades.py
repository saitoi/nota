import json
import subprocess
import sys
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import nota_meta
from test_cli import Isolated

BODY = ("---\ncategoria: tarefa\nlinha: Comprar pão e leite\ncriada: 2026-12-20T10:00:00Z\n---\n\n"
        "## Resumo\n\n- [ ] Pão\n\n## Transcrição\n\nPreciso comprar pão.")


class Meta(unittest.TestCase):
    def test_split_join_and_parts(self):
        pairs, rest = nota_meta.split(BODY)
        self.assertEqual(dict(pairs)["categoria"], "tarefa")
        self.assertEqual(nota_meta.join(pairs, rest), BODY)
        self.assertEqual(nota_meta.parts(BODY), ("- [ ] Pão", "Preciso comprar pão."))
        self.assertEqual(nota_meta.source(BODY), "Preciso comprar pão.")
        self.assertEqual(nota_meta.split("---\nsem fim"), ([], "---\nsem fim"))
        changed = nota_meta.update(BODY, categoria="")
        self.assertIsNone(nota_meta.get(changed, "categoria"))
        self.assertEqual(nota_meta.get(changed, "linha"), "Comprar pão e leite")
        self.assertEqual(nota_meta.bullets("A\n- B"), "- A\n- B")


class Tasks(unittest.TestCase):
    def test_convert_toggle_and_complete(self):
        body = ("---\ncategoria: tarefa\n---\n\n## Resumo\n\n- Pão\n* Leite\n- [x] Ovos\n\n"
                "## Transcrição\n\n- dito com hífen")
        body = nota_meta.convert_tasks(body)
        self.assertEqual(nota_meta.parts(body)[0], "- [ ] Pão\n- [ ] Leite\n- [x] Ovos")
        self.assertEqual(nota_meta.parts(body)[1], "- dito com hífen")
        self.assertEqual(nota_meta.convert_tasks(body), body)
        body = nota_meta.toggle(body, 1)
        self.assertIsNone(nota_meta.get(body, "concluida"))
        body = nota_meta.toggle(body, 2, True)
        self.assertTrue(nota_meta.get(body, "concluida"))
        self.assertEqual([d for d, _ in nota_meta.tasks(body)], [True, True, True])
        body = nota_meta.toggle(body, 3, False)
        self.assertIsNone(nota_meta.get(body, "concluida"))
        with self.assertRaises(IndexError):
            nota_meta.toggle(body, 9)
        # A regra vale em qualquer categoria, e também sem categoria.
        other = nota_meta.toggle("---\ncategoria: Obra\n---\n\n- [ ] A\n- [ ] B", 1)
        self.assertIsNone(nota_meta.get(other, "concluida"))
        self.assertTrue(nota_meta.completable(other))
        self.assertTrue(nota_meta.get(nota_meta.toggle(other, 2), "concluida"))
        self.assertTrue(nota_meta.get(nota_meta.toggle("- [ ] Só", 1), "concluida"))
        self.assertFalse(nota_meta.completable("---\ncategoria: registro\n---\n\n- só uma lista"))
        done = nota_meta.complete(body)
        self.assertEqual(nota_meta.complete(done), done)
        self.assertIsNone(nota_meta.get(nota_meta.complete(done, False), "concluida"))


class Categories(unittest.TestCase):
    def test_custom_names(self):
        self.assertEqual(nota_meta.category_name(" Tarefas "), "tarefa")
        self.assertEqual(nota_meta.category_name("Nenhuma"), "")
        self.assertEqual(nota_meta.category_name("Ideias  de   app"), "Ideias de app")
        with self.assertRaises(ValueError):
            nota_meta.category_name("a: b")
        body = "---\ncategoria: Saúde\n---\n\nx"
        self.assertTrue(nota_meta.same_category(body, "saude"))
        notes = [{"body": body}, {"body": "---\ncategoria: tarefa\n---\n\ny"}, {"body": "z"}]
        self.assertEqual(nota_meta.categories(notes), [("tarefa", 1), ("registro", 0), ("Saúde", 1)])


class Commands(Isolated):
    def test_custom_category_command(self):
        note = self.call("new", "Consulta marcada")
        self.call("categoria", note["id"], "Saúde", raw=True)
        self.assertEqual(nota_meta.get(self.call("show", note["id"])["body"], "categoria"), "Saúde")
        self.assertIn("Saúde", self.call("categorias", raw=True).decode())
        listing = self.call("list", "--offline", "-c", "saude", raw=True).decode()
        self.assertIn(note["id"][:8], listing)
        self.call("categoria", note["id"], "x:y", code=2)

    def test_complete_and_mark_commands(self):
        note = self.call("new", "--stdin", data=BODY.encode())
        self.call("marcar", note["id"], "1")
        shown = self.call("show", note["id"])
        self.assertTrue(nota_meta.get(shown["body"], "concluida"))
        self.assertIn("- [x] Pão", shown["body"])
        listing = self.call("list", "--offline", raw=True).decode()
        self.assertIn("✓", listing)
        self.call("concluir", note["id"], "--desfazer")
        shown = self.call("show", note["id"])["body"]
        self.assertIsNone(nota_meta.get(shown, "concluida"))
        self.assertIn("- [ ] Pão", shown)
        self.call("concluir", note["id"])
        shown = self.call("show", note["id"])["body"]
        self.assertTrue(nota_meta.get(shown, "concluida"))
        self.assertIn("- [x] Pão", shown)
        other = self.call("new", "--stdin", data="- A\n- B".encode())["id"]
        self.call("categoria", other, "tarefa", raw=True)
        self.assertTrue(self.call("show", other)["body"].endswith("- [ ] A\n- [ ] B"))

    def test_category_list_export_and_order(self):
        old = self.call("new", "--stdin", data=BODY.encode())
        new = self.call("new", "Ideia solta para depois")
        listing = self.call("list", "--offline", raw=True).decode()
        lines = [line for line in listing.splitlines() if line[:8] in (old["id"][:8], new["id"][:8])]
        # Ordem pela criação: a nota de ontem fica abaixo da nova.
        self.assertTrue(lines[0].startswith(new["id"][:8]))
        self.assertIn("☐", lines[1])
        self.assertIn("Comprar pão e leite", listing)
        only = self.call("list", "--categoria", "tarefa", "--offline", raw=True).decode()
        self.assertNotIn(new["id"][:8], only)
        self.call("categoria", new["id"][:8], "registro", "--offline", raw=True)
        body = self.connect().find(new["id"])["body"]
        self.assertEqual(nota_meta.get(body, "categoria"), "registro")
        self.assertIsNotNone(nota_meta.get(body, "criada"))
        shown = self.call("ver", old["id"][:8], raw=True).decode()
        self.assertEqual(shown, BODY)
        self.assertEqual(self.call("ver", old["id"][:8], "--transcricao", raw=True).decode(), "Preciso comprar pão.")
        audio = self.directory / "audio"
        audio.mkdir(exist_ok=True)
        (audio / (old["id"] + ".wav")).write_bytes(b"RIFF")
        result = self.call("exportar", "-o", "saida.zip")
        self.assertEqual(result["notes"], 2)
        with zipfile.ZipFile(self.directory / "saida.zip") as package:
            names = package.namelist()
            self.assertTrue(any(n.endswith(" - Ideia solta para depois/nota.md") for n in names))
            self.assertTrue(any(n.endswith("/audio.wav") for n in names))
            document = package.read(next(n for n in names if "Pão" not in n and n.endswith("nota.md") and "Ideia" not in n)).decode()
            self.assertIn("categoria: tarefa\n", document)
            self.assertIn("id: " + old["id"], document)
        self.call("exportar", "-o", "saida.zip", code=2)

    def test_mcp_lists_reads_creates_and_appends(self):
        note = self.call("new", "--stdin", data=BODY.encode())
        messages = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
             "params": {"name": "listar_notas", "arguments": {"categoria": "tarefa"}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call",
             "params": {"name": "acrescentar_nota",
                        "arguments": {"id": note["id"][:8], "texto": "E leite.", "itens_resumo": "[ ] Leite"}}},
            {"jsonrpc": "2.0", "id": 5, "method": "tools/call",
             "params": {"name": "criar_nota", "arguments": {"texto": "Lembrar do dentista", "categoria": "tarefa"}}},
            {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "ler_nota", "arguments": {"id": "zzzz"}}},
            {"jsonrpc": "2.0", "id": 7, "method": "desconhecido"},
        ]
        data = "".join(json.dumps(m) + "\n" for m in messages).encode()
        result = subprocess.run([sys.executable, str(ROOT / "nota.py"), "mcp"], input=data,
                                capture_output=True, env=self.env, timeout=20)
        replies = {r["id"]: r for r in map(json.loads, result.stdout.decode().splitlines())}
        self.assertEqual(replies[1]["result"]["protocolVersion"], "2025-06-18")
        self.assertIn("listar_notas", [t["name"] for t in replies[2]["result"]["tools"]])
        listed = json.loads(replies[3]["result"]["content"][0]["text"])
        self.assertEqual([n["linha"] for n in listed], ["Comprar pão e leite"])
        self.assertFalse(replies[4]["result"].get("isError"))
        self.assertTrue(replies[6]["result"]["isError"])
        self.assertEqual(replies[7]["error"]["code"], -32601)
        store = self.connect()
        body = store.find(note["id"])["body"]
        self.assertEqual(nota_meta.parts(body), ("- [ ] Pão\n- [ ] Leite", "Preciso comprar pão.\n\nE leite."))
        created = json.loads(replies[5]["result"]["content"][0]["text"])
        self.assertEqual(created["categoria"], "tarefa")


class Append(Isolated):
    def test_voice_addition_extends_transcript_and_summary(self):
        import nota_quick
        from nota_store import Store
        store = Store(self.directory)
        self.addCleanup(store.close)
        note = store.new("", BODY)
        sample = self.directory / "novo.wav"
        sample.write_bytes(b"RIFF")
        with patch.dict("os.environ", {"NOTA_HOME": str(self.directory)}), \
                patch("nota_voice.transcribe", return_value="Também ovos."), \
                patch("nota_summary.generate", return_value=("T", "- [ ] Ovos")), \
                patch("nota_quick.engines", return_value=[("llama", None)]):
            saved = nota_quick.append(store, note["id"], sample)
        self.assertEqual(nota_meta.parts(saved["body"]),
                         ("- [ ] Pão\n- [ ] Ovos", "Preciso comprar pão.\n\nTambém ovos."))
        self.assertEqual(nota_meta.get(saved["body"], "categoria"), "tarefa")
        self.assertEqual(len(list((self.directory / "audio").glob(note["id"] + "-*.wav"))), 1)


if __name__ == "__main__":
    unittest.main()
