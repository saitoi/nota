"""Cabeçalho YAML simples no início do Markdown, igual ao do iPhone e do servidor.

    ---
    categoria: tarefa
    linha: Pendências para amanhã
    criada: 2026-12-21T11:55:00Z
    ---

Fica no corpo da nota, então viaja pelo protocolo v1 sem mudanças.
"""

from datetime import datetime, timezone

CATEGORIES = ("tarefa", "registro")
HEAD = "## Resumo\n\n"
DIVIDER = "\n\n## Transcrição\n\n"


def split(body):
    """Devolve (pares [(chave, valor)], resto do texto)."""
    if not body.startswith("---\n"):
        return [], body
    rest = body[4:]
    end = rest.find("\n---\n")
    if end < 0:
        if not rest.endswith("\n---"):
            return [], body
        end, after = len(rest) - 4, ""
    else:
        after = rest[end + 5:]
    pairs = []
    for line in rest[:end].split("\n"):
        key, sep, value = line.partition(":")
        if sep and key.strip():
            pairs.append((key.strip().lower(), value.strip()))
    return pairs, after[1:] if after.startswith("\n") else after


def join(pairs, rest):
    pairs = [(k, " ".join(str(v).split())) for k, v in pairs if v]
    if not pairs:
        return rest
    order = {"categoria": 0, "linha": 1, "criada": 2}
    pairs.sort(key=lambda item: order.get(item[0], 3))
    return "---\n" + "\n".join(f"{k}: {v}" for k, v in pairs) + "\n---\n\n" + rest


def get(body, key):
    return dict(split(body)[0]).get(key)


def update(body, created=None, **values):
    """Altera chaves do cabeçalho (valor vazio remove) e garante a data de criação."""
    pairs, rest = split(body)
    known = dict(pairs)
    for key, value in values.items():
        known[key] = value or ""
    if created and not known.get("criada"):
        known["criada"] = created
    merged = [(k, known[k]) for k, _ in pairs] + [(k, v) for k, v in known.items() if k not in dict(pairs)]
    return join(merged, rest)


def content(body):
    return split(body)[1]


def parts(body):
    """(resumo, transcrição) de uma nota resumida, ou None."""
    text = content(body)
    if text.startswith(HEAD) and DIVIDER in text:
        summary, transcript = text[len(HEAD):].split(DIVIDER, 1)
        return summary, transcript
    return None


def source(body):
    """Texto que serve de fonte para o resumo: a transcrição de uma nota resumida, ou o texto inteiro."""
    found = parts(body)
    return found[1] if found else content(body)


def created(note):
    """Data de criação: a do cabeçalho ou, sem ela, a última alteração."""
    value = get(note["body"], "criada") or note["updatedAt"]
    try:
        moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return moment if moment.tzinfo else moment.replace(tzinfo=timezone.utc)
    except ValueError:
        return datetime.now(timezone.utc)


def stamp(moment):
    return moment.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def bullets(text):
    lines = []
    for line in text.strip().splitlines():
        value = line.strip()
        if value:
            lines.append(value if value.startswith(("- ", "* ")) else "- " + value)
    return "\n".join(lines)
