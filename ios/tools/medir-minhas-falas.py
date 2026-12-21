#!/usr/bin/env python3
"""Taxa de erro por palavra de cada modelo nas suas gravações, a partir do log do ModelLabTests
(TEST_RUNNER_NOTA_LAB_SETS=minhas-falas) e do gabarito revisado. Mesma normalização do teste:
minúsculas, sem pontuação, numerais de 2 a 10 como dígitos e grafias equivalentes
de NotaTests/Fixtures/equivalencias.json (mais a lista pessoal em minhas-falas/). Não imprime nenhum texto das falas.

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


def table():
    """Variante → forma canônica, das listas geral e pessoal (NotaTests/Fixtures/…/equivalencias.json)."""
    out = {}
    for path in (FIXTURE.parent / "equivalencias.json", FIXTURE / "equivalencias.json"):
        if path.exists():
            for canon, variants in json.loads(path.read_text()).items():
                if not canon.startswith("_"):
                    for variant in variants:
                        out[tuple(words(variant))] = tuple(words(canon))
    return out


def canonical(tokens, rules):
    longest = max((len(k) for k in rules), default=0)
    out, i = [], 0
    while i < len(tokens):
        for n in range(min(longest, len(tokens) - i), 0, -1):
            if tuple(tokens[i:i + n]) in rules:
                out.extend(rules[tuple(tokens[i:i + n])])
                i += n
                break
        else:
            out.append(tokens[i])
            i += 1
    return [t.replace("'", "") for t in out]


def joined(tokens, other):
    """Junta 2 ou 3 palavras seguidas quando, coladas, formam uma palavra do outro texto (to do = todo)."""
    vocabulary = set(other)
    out, i = [], 0
    while i < len(tokens):
        for n in (3, 2):
            if i + n <= len(tokens) and "".join(tokens[i:i + n]) in vocabulary:
                out.append("".join(tokens[i:i + n]))
                i += n
                break
        else:
            out.append(tokens[i])
            i += 1
    return out


def score(ref, hyp, rules):
    """(erros, palavras do gabarito) com as equivalências aplicadas."""
    ref, hyp = canonical(ref, rules), canonical(hyp, rules)
    ref = joined(ref, hyp)
    hyp = joined(hyp, ref)
    return errors(ref, hyp), len(ref)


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
    rules = table()
    print(f"{len(refs)} falas com gabarito, {sum(len(r) for r in refs.values())} palavras, {len(rules)} equivalências")
    rows = []
    for model, hyps in found.items():
        strict = sum(errors(ref, hyps.get(name, [])) for name, ref in refs.items())
        scored = [score(ref, hyps.get(name, []), rules) for name, ref in refs.items()]
        wrong, total = sum(e for e, _ in scored), sum(n for _, n in scored)
        per = sorted(100 * e / max(1, n) for e, n in scored)
        rows.append((wrong / max(1, total), model, wrong, total, strict, per[len(per) // 2] if per else 0))
    for rate, model, wrong, total, strict, median in sorted(rows):
        spent, audio = times.get(model, (0, 0))
        print(f"{model:20s} erro={100 * rate:5.1f}% ({wrong}/{total}; sem equivalências {strict})  "
              f"mediana/fala={median:5.1f}%  tempo={spent:5.1f}s p/ {audio:.0f}s  preparo={loads.get(model, 0):.1f}s")


if __name__ == "__main__":
    main()
