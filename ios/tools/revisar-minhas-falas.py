#!/usr/bin/env python3
"""Página local para revisar o gabarito das suas gravações.

Mostra cada gravação com um player, o rascunho (Whisper turbo) num campo editável e as versões dos
outros modelos, com as palavras em que discordam do rascunho destacadas. "Salvar" grava
ios/NotaTests/Fixtures/minhas-falas/referencias.json. Tudo fica no Mac: o servidor escuta só em
127.0.0.1 e nada é enviado para fora.

Uso: python3 -I ios/tools/revisar-minhas-falas.py LOG_DO_TESTE [--porta 8765]
(LOG_DO_TESTE é a saída do ModelLabTests com TEST_RUNNER_NOTA_LAB_SETS=minhas-falas.)
"""
import argparse
import difflib
import html
import json
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "NotaTests" / "Fixtures" / "minhas-falas"
PRIVATE = Path.home() / "Library" / "Application Support" / "NotaBenchmark"
DRAFT = "whisper-turbo"
ITEM = re.compile(r"^NOTA-LAB-ITEM (\S+) minhas-falas (\S+) wer=\S+ \| ?(.*)$")
NAMES = {
    "whisper-turbo": "Whisper turbo", "whisper-distil-ptbr": "Whisper pt-BR", "cohere-nano": "Cohere Nano",
    "apple": "Apple", "parakeet-v3": "Parakeet v3", "parakeet-ultra": "Parakeet Ultra",
    "parakeet-ptbr": "Parakeet pt-BR", "nemotron-streaming": "Nemotron",
}


def read_log(path):
    found = {}
    for line in Path(path).read_text(errors="replace").splitlines():
        match = ITEM.match(line)
        if match:
            model, name, text = match.groups()
            found.setdefault(name, {})[model] = text.strip()
    return found


def marked(text, draft):
    """A versão de um modelo, com as palavras ausentes do rascunho em destaque."""
    words = text.split()
    plain = [re.sub(r"\W", "", w.lower()) for w in words]
    base = [re.sub(r"\W", "", w.lower()) for w in draft.split()]
    out = []
    for op, _, _, j1, j2 in difflib.SequenceMatcher(a=base, b=plain, autojunk=False).get_opcodes():
        chunk = html.escape(" ".join(words[j1:j2]))
        if chunk:
            out.append(chunk if op == "equal" else f"<mark>{chunk}</mark>")
    return " ".join(out) or "<i>(nada)</i>"


STRONG = ["cohere-nano", "parakeet-ultra", "apple", "parakeet-v3", "nemotron-streaming"]


def norm(word):
    return re.sub(r"\W", "", word.lower())


def heard(reference, text):
    """Para cada palavra do gabarito, o que o modelo escreveu no lugar dela."""
    hyp = [w for w in map(norm, text.split()) if w]
    out = {}
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(a=reference, b=hyp, autojunk=False).get_opcodes():
        for i in range(i1, i2):
            out[i] = reference[i] if op == "equal" else " ".join(hyp[j1:j2])
    return out


def doubts(versions, text):
    """Palavras em que o gabarito segue o Whisper, mas 3 ou mais dos outros modelos ouviram outra coisa."""
    shown = [w for w in text.split() if norm(w)]
    reference = [norm(w) for w in shown]
    draft = heard(reference, versions.get(DRAFT, ""))
    others = [heard(reference, versions[m]) for m in STRONG if m in versions]
    found = []
    for i, word in enumerate(reference):
        alternatives = [o.get(i, "") for o in others if o.get(i) != word]
        if draft.get(i) != word or not alternatives:
            continue
        best = max(set(alternatives), key=alternatives.count)
        if alternatives.count(best) < 3:
            continue
        before = html.escape(" ".join(shown[max(0, i - 5):i]))
        after = html.escape(" ".join(shown[i + 1:i + 6]))
        what = f"ouviram <mark>{html.escape(best)}</mark>" if best else "não ouviram essa palavra"
        found.append(f"<li>…{before} <b>{html.escape(shown[i])}</b> {after}… "
                     f"<span class=alt>({alternatives.count(best)} de {len(others)} modelos {what})</span></li>")
    return found


def page(found, saved, only_doubts=False):
    mapping = json.loads((PRIVATE / "mapa.json").read_text())
    rows = []
    for name in sorted(mapping):
        versions = found.get(name, {})
        draft = saved.get(name) or versions.get(DRAFT, "")
        spots = doubts(versions, draft)
        if only_doubts and not spots:
            continue
        listed = f"<ul class=duvidas>{''.join(spots)}</ul>" if spots else ""
        others = "".join(
            f"<li><b>{NAMES.get(m, m)}:</b> {marked(t, draft)}</li>"
            for m, t in sorted(versions.items()) if m != DRAFT)
        rows.append(f"""
<section data-name="{name}">
  <h2>{name}</h2>
  <audio controls preload="none" src="/audio/{name}"></audio>
  {listed}
  <textarea rows="4">{html.escape(draft)}</textarea>
  <details><summary>Outros modelos (destaque = discorda do texto acima)</summary><ul>{others}</ul></details>
</section>""")
    return f"""<!DOCTYPE html><html lang="pt-BR"><head><meta charset="utf-8"><title>Gabarito das suas falas</title>
<style>
 body{{font:16px -apple-system,system-ui,sans-serif;max-width:760px;margin:24px auto;padding:0 16px;color:#1d1d1f}}
 h1{{font-size:22px}} h2{{font-size:15px;color:#6e6e73;margin:0 0 6px}}
 section{{border-top:1px solid #e5e5ea;padding:16px 0}} audio{{width:100%}}
 textarea{{width:100%;box-sizing:border-box;font:inherit;padding:8px;margin-top:8px;border:1px solid #c7c7cc;border-radius:8px}}
 details{{font-size:14px;color:#3a3a3c;margin-top:6px}} mark{{background:#ffe08a}}
 .bar{{position:sticky;top:0;background:#fff;padding:10px 0;display:flex;gap:12px;align-items:center;border-bottom:1px solid #e5e5ea}}
 .duvidas{{background:#fff8e1;border-radius:8px;padding:8px 8px 8px 28px;font-size:15px}} .alt{{color:#6e6e73}}
 button{{font:inherit;padding:8px 16px;border-radius:8px;border:0;background:#007aff;color:#fff}}
</style></head><body>
<div class="bar"><button id="salvar">Salvar</button><span id="status">Ouça cada áudio e corrija o texto para ficar igual ao que você falou. Pontuação e maiúsculas não contam.</span></div>
<h1>Gabarito das suas falas</h1>
{"<p>Só as falas com pontos em dúvida: em cada trecho, a palavra em negrito é a do gabarito; vários outros modelos ouviram outra coisa. Ouça e corrija só se o gabarito estiver errado.</p>" if only_doubts else ""}
{''.join(rows)}
<script>
document.getElementById('salvar').onclick = async () => {{
  const data = {{}};
  document.querySelectorAll('section').forEach(s => data[s.dataset.name] = s.querySelector('textarea').value.trim());
  const r = await fetch('/salvar', {{method: 'POST', headers: {{'Content-Type': 'application/json'}}, body: JSON.stringify(data)}});
  document.getElementById('status').textContent = r.ok ? 'Salvo às ' + new Date().toLocaleTimeString() : 'Falhou ao salvar';
}};
</script></body></html>"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("log")
    parser.add_argument("--porta", type=int, default=8765)
    parser.add_argument("--duvidas", action="store_true", help="mostra só as falas com pontos em dúvida")
    args = parser.parse_args()
    found = read_log(args.log)
    if not found:
        sys.exit("Nenhuma transcrição de minhas-falas no log.")
    mapping = json.loads((PRIVATE / "mapa.json").read_text())
    references = FIXTURE / "referencias.json"

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def reply(self, status, body, kind):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def local(self):
            return self.headers.get("Host") == f"127.0.0.1:{args.porta}"

        def do_GET(self):
            if not self.local():
                return self.reply(403, b"", "text/plain")
            if self.path == "/":
                saved = json.loads(references.read_text()) if references.exists() else {}
                return self.reply(200, page(found, saved, args.duvidas).encode(), "text/html; charset=utf-8")
            if self.path.startswith("/audio/") and self.path[7:] in mapping:
                source = (PRIVATE / "originais" / mapping[self.path[7:]]).resolve()
                if (PRIVATE / "originais").resolve() in source.parents:
                    kind = "audio/wav" if source.suffix == ".wav" else "audio/mp4"
                    return self.reply(200, source.read_bytes(), kind)
            self.reply(404, b"", "text/plain")

        def do_POST(self):
            if not self.local() or self.path != "/salvar" or self.headers.get("Content-Type") != "application/json":
                return self.reply(404, b"", "text/plain")
            data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            saved = json.loads(references.read_text()) if references.exists() else {}
            clean = {k: str(data.get(k, saved.get(k, ""))) for k in sorted(mapping)}
            references.write_text(json.dumps(clean, ensure_ascii=False, indent=1) + "\n")
            self.reply(200, b"ok", "text/plain")

    server = ThreadingHTTPServer(("127.0.0.1", args.porta), Handler)
    print(f"Revisão em http://127.0.0.1:{args.porta}/ (Ctrl+C para parar)", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
