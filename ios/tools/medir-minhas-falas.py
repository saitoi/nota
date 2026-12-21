#!/usr/bin/env python3
"""Taxa de erro por palavra de cada modelo nas suas gravações, a partir do log do ModelLabTests
(TEST_RUNNER_NOTA_LAB_SETS=minhas-falas) e do gabarito revisado. Mesma normalização do teste:
minúsculas, sem pontuação, numerais de 2 a 10 como dígitos. Não imprime nenhum texto das falas.

Uso: python3 -I ios/tools/medir-minhas-falas.py LOG_DO_TESTE
"""
import json
import re
import sys
import unicodedata
from pathlib import Path

FIXTURE = Path(__file__).resolve().parents[1] / "NotaTests" / "Fixtures" / "minhas-falas"
ITEM = re.compile(r"^NOTA-LAB-ITEM (\S+) minhas-falas (\S+) wer=\S+ \| ?(.*)$")
TOTAL = re.compile(r"^NOTA-LAB TOTAL (\S+) minhas-falas .* tempo=([\d.]+)s audio=([\d.]+)s")
LOAD = re.compile(r"^NOTA-LAB (\S+) download=\S+ carga=([\d.]+)s")
NUMBERS = {"zero": "0", "dois": "2", "duas": "2", "três": "3", "quatro": "4", "cinco": "5",
           "seis": "6", "sete": "7", "oito": "8", "nove": "9", "dez": "10"}


def words(text):
    text = text.lower().replace("’", "'")
    kept = "".join(c if c.isalpha() or unicodedata.category(c) == "Nd" or c == "'" else " " for c in text)
    return [NUMBERS.get(w, w) for w in kept.split()]


def errors(ref, hyp):
    previous = list(range(len(hyp) + 1))
    for i, word in enumerate(ref):
        current = [i + 1] + [0] * len(hyp)
        for j, other in enumerate(hyp):
            current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (word != other))
        previous = current
    return previous[-1]


def main():
    refs = {k: words(v) for k, v in json.loads((FIXTURE / "referencias.json").read_text()).items() if v.strip()}
    found, times, loads = {}, {}, {}
    for line in Path(sys.argv[1]).read_text(errors="replace").splitlines():
        if m := ITEM.match(line):
            found.setdefault(m[1], {})[m[2]] = words(m[3])
        elif m := TOTAL.match(line):
            times[m[1]] = (float(m[2]), float(m[3]))
        elif m := LOAD.match(line):
            loads[m[1]] = float(m[2])
    total = sum(len(r) for r in refs.values())
    print(f"{len(refs)} falas com gabarito, {total} palavras")
    rows = []
    for model, hyps in found.items():
        wrong = sum(errors(ref, hyps.get(name, [])) for name, ref in refs.items())
        per = sorted(100 * errors(ref, hyps.get(name, [])) / max(1, len(ref)) for name, ref in refs.items())
        rows.append((wrong / max(1, total), model, wrong, per[len(per) // 2] if per else 0))
    for rate, model, wrong, median in sorted(rows):
        spent, audio = times.get(model, (0, 0))
        print(f"{model:20s} erro={100 * rate:5.1f}% ({wrong}/{total})  mediana/fala={median:5.1f}%  "
              f"tempo={spent:5.1f}s p/ {audio:.0f}s  preparo={loads.get(model, 0):.1f}s")


if __name__ == "__main__":
    main()
