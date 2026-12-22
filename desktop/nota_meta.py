"""Cabeçalho YAML simples no início do Markdown, igual ao do iPhone e do servidor.

    ---
    categoria: tarefa
    linha: Pendências para amanhã
    criada: 2026-12-21T11:55:00Z
    ---

Fica no corpo da nota, então viaja pelo protocolo v1 sem mudanças.
"""

from datetime import datetime, timezone
import re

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
    order = {"categoria": 0, "linha": 1, "criada": 2, "concluida": 3}
    pairs.sort(key=lambda item: order.get(item[0], 4))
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


TASK = re.compile(r"^(\s*)[-*+] \[([ xX])\] (.*)$")
BULLET = re.compile(r"^(\s*)(?:[-*+]|•) (?!\[[ xX]\] )(.*\S.*)$")


def tasks_from_bullets(text):
    """Itens de lista viram caixas de marcar ("- [ ] "); tarefas e o resto ficam como estão."""
    return "\n".join(BULLET.sub(r"\1- [ ] \2", line) for line in text.split("\n"))


def convert_tasks(body):
    """Em notas de tarefa, só o resumo (ou o texto, sem resumo) ganha caixas; a transcrição fica como foi dita."""
    pairs, rest = split(body)
    found = parts(body)
    if found:
        rest = HEAD + tasks_from_bullets(found[0]) + DIVIDER + found[1]
    else:
        rest = tasks_from_bullets(rest)
    return join(pairs, rest)


def tasks(body):
    """[(feito, texto)] das caixas de marcar, na ordem do texto exibido (resumo, depois transcrição)."""
    found = []
    for line in content(body).split("\n"):
        match = TASK.match(line)
        if match:
            found.append((match.group(2) != " ", match.group(3)))
    return found


def toggle(body, number, done=None):
    """Marca, desmarca ou alterna a caixa de número `number` (a partir de 1).
    Marcar a última pendente conclui a nota, em qualquer categoria; desmarcar uma a reabre."""
    pairs, rest = split(body)
    lines, seen = rest.split("\n"), 0
    for index, line in enumerate(lines):
        match = TASK.match(line)
        if not match:
            continue
        seen += 1
        if seen == number:
            value = (match.group(2) == " ") if done is None else done
            lines[index] = f"{match.group(1)}- [{'x' if value else ' '}] {match.group(3)}"
            break
    else:
        raise IndexError(number)
    body = join(pairs, "\n".join(lines))
    if all(state for state, _ in tasks(body)):
        body = complete(body, True)
    elif get(body, "concluida"):
        body = complete(body, False)
    return body


def completable(body):
    """Nota com algo a concluir: tarefa, ou qualquer nota com caixas de marcar ou já concluída."""
    return get(body, "categoria") == "tarefa" or bool(get(body, "concluida")) or bool(tasks(body))


def finish(body, done=True):
    """Conclusão pedida pelo usuário: concluir marca todas as caixas; reabrir desmarca todas."""
    pairs, rest = split(body)
    rest = "\n".join(TASK.sub(lambda m: f"{m.group(1)}- [{'x' if done else ' '}] {m.group(3)}", line)
                     for line in rest.split("\n"))
    return complete(join(pairs, rest), done)


def complete(body, done=True):
    return update(body, concluida=(get(body, "concluida") or stamp(datetime.now(timezone.utc))) if done else "")


def fold(text):
    """Chave de comparação: sem acentos nem maiúsculas."""
    import unicodedata
    value = unicodedata.normalize("NFKD", text or "")
    return "".join(c for c in value if not unicodedata.combining(c)).casefold().strip()


def category_name(value):
    """Normaliza o nome de uma categoria. "Tarefas" vira "tarefa"; vazio ou "nenhuma" vira "".
    Levanta ValueError para nomes inválidos (mais de 40 caracteres, ':' ou '#')."""
    name = " ".join((value or "").split())
    key = fold(name)
    if key in ("", "nenhuma"):
        return ""
    if key in ("tarefa", "tarefas"):
        return "tarefa"
    if key in ("registro", "registros"):
        return "registro"
    if len(name) > 40 or ":" in name or "#" in name:
        raise ValueError(name)
    return name


def same_category(body, value):
    return fold(get(body, "categoria") or "") == fold(category_name(value))


def categories(notes):
    """[(nome, quantidade)]: as padrão primeiro, depois as usadas nas notas, em ordem alfabética."""
    counts = {}
    names = {fold(c): c for c in CATEGORIES}
    for note in notes:
        value = get(note["body"], "categoria")
        if value:
            key = fold(value)
            names.setdefault(key, value)
            counts[key] = counts.get(key, 0) + 1
    order = [fold(c) for c in CATEGORIES] + sorted(k for k in names if k not in [fold(c) for c in CATEGORIES])
    return [(names[k], counts.get(k, 0)) for k in order]
