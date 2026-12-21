#!/usr/bin/env python3
"""CLI do Nota. Todas as edições começam na cópia local."""

import argparse
import getpass
import json
import os
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unicodedata
import uuid
import warnings
from contextlib import closing, contextmanager
from pathlib import Path

sys.dont_write_bytecode = True

from nota_store import BODY_LIMIT, Problem, Store, home
from nota_sync import automatic, endpoint, keychain, run_sync


class Parser(argparse.ArgumentParser):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, add_help=False, allow_abbrev=False, **kwargs)
        self._positionals.title = "argumentos"
        self._optionals.title = "opções"
        self.add_argument("-h", "--help", action="help", help="mostrar esta ajuda")
        self.add_argument("--json", action="store_true", default=argparse.SUPPRESS,
                          help="saída estruturada em JSON")
        self.add_argument("--offline", action="store_true", default=argparse.SUPPRESS,
                          help="pular a sincronização automática")

    def format_help(self):
        return super().format_help().replace("usage: ", "uso: ", 1)

    def error(self, message):
        raise Problem(f"Uso inválido. Consulte ‘{self.prog} --help’.", 2)


def parse(argv):
    root = Parser(prog="nota", description="Notas em Markdown, disponíveis mesmo sem rede.",
                  epilog="Aceita UUID ou prefixo a partir de quatro dígitos. "
                         "Use ‘nota COMANDO --help’ para ver as opções.")
    root.set_defaults(json=False, offline=False)
    commands = root.add_subparsers(dest="cmd", title="comandos", metavar="COMANDO", required=True)

    def command(name, description, identifier=False):
        sub = commands.add_parser(name, help=description, description=description,
                                  aliases=ALIASES.get(name, []))
        if identifier:
            sub.add_argument("id", metavar="ID", help="UUID ou prefixo da nota")
        return sub

    for name, desc in (("list", "listar notas recentes"), ("search", "buscar no título e no texto")):
        sub = command(name, desc)
        if name == "search":
            sub.add_argument("query", metavar="TEXTO")
        sub.add_argument("--trash", action="store_true", help="consultar apenas a lixeira")
        sub.add_argument("--categoria", "-c", metavar="NOME", help="só notas desta categoria")
    for name, desc in (("new", "criar pelo editor ou entrada padrão"),
                       ("edit", "editar pelo editor ou com --stdin")):
        sub = command(name, desc, name == "edit")
        sub.add_argument("--title", "-t", metavar="TÍTULO", help="definir ou substituir o título")
        if name == "new":
            sub.add_argument("text", nargs="*", metavar="TEXTO", help="texto da nota, sem abrir o editor")
        modes = sub.add_mutually_exclusive_group()
        modes.add_argument("--stdin", action="store_true", help="ler Markdown em UTF-8 de stdin")
        modes.add_argument("--editor", action="store_true", help="abrir VISUAL ou EDITOR")
    sub = command("show", "mostrar o texto da nota", True)
    sub.add_argument("--transcricao", action="store_true", help="mostrar só a transcrição de uma nota resumida")
    sub = command("gravar", "gravar pelo microfone, transcrever, resumir e salvar")
    sub.add_argument("--nota", "-n", metavar="ID", help="acrescentar a gravação ao fim desta nota")
    sub = command("audio", "transcrever um arquivo de áudio, resumir e salvar")
    sub.add_argument("file", type=Path, metavar="ARQUIVO")
    sub.add_argument("--title", "-t", default="", metavar="TÍTULO")
    sub.add_argument("--nota", "-n", metavar="ID", help="acrescentar o áudio ao fim desta nota")
    sub = command("concluir", "concluir uma nota de tarefa e marcar todos os itens (--desfazer reabre e desmarca)", True)
    sub.add_argument("--desfazer", action="store_true", help="reabrir a tarefa")
    sub = command("marcar", "marcar ou desmarcar itens de uma nota (números de ‘nota ver’)", True)
    sub.add_argument("itens", nargs="*", type=int, metavar="N", help="número do item; sem número, lista os itens")
    sub.add_argument("--desmarcar", action="store_true", help="desmarcar em vez de alternar")
    sub = command("categoria", "definir a categoria de uma nota", True)
    sub.add_argument("valor", metavar="CATEGORIA", help="tarefa, registro, nenhuma ou um nome novo")
    command("categorias", "listar as categorias e quantas notas há em cada")
    sub = command("exportar", "exportar notas num ZIP: uma pasta por nota com nota.md e o áudio")
    sub.add_argument("ids", nargs="*", metavar="ID", help="notas a exportar (padrão: todas)")
    sub.add_argument("--categoria", "-c", metavar="NOME", help="só notas desta categoria")
    sub.add_argument("-o", "--output", metavar="ARQUIVO.zip", type=Path)
    command("mcp", "servidor MCP local (stdio) para assistentes lerem e escreverem notas")
    command("ouvir", "ouvir o áudio de uma nota gravada neste computador", True)
    command("resumir", "gerar título e resumo locais e aplicar", True)
    sub = command("summarize", "gerar e conferir um título e resumo locais", True)
    sub.add_argument("--backend", choices=["apple", "llama"], default="apple" if sys.platform == "darwin" else "llama")
    sub.add_argument("--engine", help="executável local do motor de resumo")
    sub.add_argument("--model", type=Path, help="modelo GGUF local para llama.cpp")
    sub.add_argument("--timeout", type=float, default=180)
    actions = sub.add_mutually_exclusive_group()
    actions.add_argument("--accept", action="store_true", help="aplicar a proposta já conferida")
    actions.add_argument("--discard", action="store_true", help="descartar a proposta local")
    sub = command("transcribe", "transcrever um áudio com Whisper local para conferir")
    sub.add_argument("audio", type=Path, help="arquivo de áudio local, preservado após transcrever")
    sub.add_argument("--model", type=Path, help="modelo Whisper local (padrão: o melhor encontrado)")
    sub.add_argument("--whisper", default="whisper-cli", help="executável whisper.cpp")
    sub.add_argument("--timeout", type=float, default=600, help="prazo de 1 a 7200 segundos")
    sub.add_argument("--title", default="", help="título opcional")
    sub.add_argument("--save", action="store_true", help="confirmar e criar uma nota que poderá ser sincronizada")
    sub = command("delete", "mover para a lixeira", True)
    sub.add_argument("-y", "--yes", action="store_true", help="confirmar sem perguntar")
    for name, desc in (("restore", "restaurar da lixeira ou de uma versão anterior"),
                       ("history", "consultar versões locais")):
        sub = command(name, desc, True)
        sub.add_argument("--version", type=int, metavar="N", help="número de versão local")
    sub = command("export", "exportar Markdown para stdout ou um novo arquivo", True)
    sub.add_argument("-o", "--output", metavar="ARQUIVO", type=Path)
    command("conflicts", "mostrar as cópias locais em conflito")
    sub = command("resolve", "resolver pelo ID da cópia em conflito", True)
    sub.add_argument("--use", choices=["local", "remote", "both", "editor"], required=True,
                     help="usar a cópia, manter a original, manter ambas ou combinar no editor")
    command("status", "consultar a fila local e a última sincronização")
    sub = command("sync", "enviar pendências e obter alterações")
    sub.add_argument("--timeout", type=float, metavar="SEGUNDOS", default=30,
                     help="prazo total de 1 a 600 s, padrão 30")
    sub = command("config", "ver ou alterar as preferências deste computador")
    sub.add_argument("--url", metavar="ORIGEM", help="origem HTTPS do servidor")
    sub.add_argument("--auto", choices=["on", "off"], help="sincronização oportunista")
    modes = sub.add_mutually_exclusive_group()
    modes.add_argument("--token", action="store_true", help="pedir o token e guardar nas Chaves do Mac")
    modes.add_argument("--token-stdin", action="store_true", help="ler token de stdin no Mac")
    modes.add_argument("--forget-token", action="store_true", help="remover o token das Chaves do Mac")
    if not [word for word in argv if word not in ("--json", "--offline")]:
        argv = list(argv) + ["list"]
    args = root.parse_args(argv)
    args.cmd = CANONICAL.get(args.cmd, args.cmd)
    return args


ALIASES = {"list": ["lista", "ls"], "search": ["buscar", "busca"], "new": ["nova", "escrever"],
           "show": ["ver"], "edit": ["editar"], "delete": ["apagar", "rm"],
           "restore": ["restaurar"], "sync": ["sincronizar"], "gravar": ["rec"],
           "audio": ["voz"], "ouvir": ["play"], "resumir": ["resume"], "exportar": ["zip"]}
CANONICAL = {alias: name for name, aliases in ALIASES.items() for alias in aliases}


def output(data):
    print(json.dumps(data, ensure_ascii=False, separators=(",", ":")))


def message(text, code, structured):
    if structured:
        print(json.dumps({"code": code, "error" if code else "warning": text},
                         ensure_ascii=False), file=sys.stderr)
    else:
        print(text, file=sys.stderr)


def safe(text, multiline=False):
    return "".join(c if (multiline and c in "\n\t") or
                   unicodedata.category(c) not in ("Cc", "Cf", "Zl", "Zp") else " "
                   for c in text)


def print_markdown(body):
    if sys.stdout.isatty():
        print(safe(body, True), end="" if body.endswith("\n") else "\n")
    else:
        sys.stdout.buffer.write(body.encode("utf-8"))


def read_text(stream):
    data = stream.read(BODY_LIMIT + 1)
    if len(data) > BODY_LIMIT:
        raise Problem("O texto excede o limite de 1 MiB em UTF-8.")
    if b"\0" in data:
        raise Problem("A entrada contém bytes nulos. Use somente Markdown em UTF-8.")
    try:
        return data.decode("utf-8")
    except UnicodeError:
        raise Problem("O texto precisa estar em UTF-8.") from None


@contextmanager
def editing():
    path = None

    def open_editor(initial):
        nonlocal path
        path = Path(tempfile.mkdtemp(prefix="editar-", dir=home())) / "nota.md"
        return edit_text(initial, path)

    try:
        yield open_editor
    except (OSError, sqlite3.Error, Problem) as exc:
        if path and path.is_file() and path.stat().st_size:
            saved = path
            path = None
            reason = str(exc) if isinstance(exc, Problem) else "Falha ao salvar."
            raise Problem(f"{reason} Recupere o texto do editor em {saved}.",
                          getattr(exc, "code", 1)) from None
        raise
    finally:
        if path:
            shutil.rmtree(path.parent, ignore_errors=True)


def edit_text(initial, path):
    editor = os.environ.get("VISUAL") or os.environ.get("EDITOR")
    try:
        if not editor:
            command = ["notepad.exe" if os.name == "nt" else "vi"]
        else:
            command = shlex.split(editor, posix=os.name != "nt")
            if os.name == "nt":
                command = [word.strip('"') for word in command]
    except ValueError:
        raise Problem("Confira as aspas de VISUAL ou EDITOR.") from None
    if not command:
        raise Problem("Defina VISUAL ou EDITOR.")
    path.write_bytes(initial.encode("utf-8"))
    env = {key: val for key, val in os.environ.items() if key != "NOTA_TOKEN"}
    try:
        result = subprocess.run(command + [str(path)], stdout=sys.stderr, env=env)
    except OSError:
        path.unlink(missing_ok=True)
        raise Problem("Não foi possível abrir o editor. Confira VISUAL ou EDITOR.") from None
    if result.returncode or not path.is_file():
        return None
    with path.open("rb") as stream:
        return read_text(stream)


def settings(store, args):
    if args.url is not None and not args.url:
        raise Problem("Informe a origem completa do servidor.", 2)
    key_action = args.token or args.token_stdin or args.forget_token
    if key_action and sys.platform != "darwin":
        raise Problem("Use NOTA_TOKEN neste sistema. O Acesso às Chaves exige macOS.", 2)
    with store.write():
        url = endpoint(store, args.url)
        if args.url and os.environ.get("NOTA_URL") and url != endpoint(store):
            raise Problem("Remova NOTA_URL antes de configurar outra origem.", 2)
        if (args.token or args.token_stdin) and not url:
            raise Problem("Informe a origem com ‘nota config --url URL’.", 2)
        if args.url or args.token or args.token_stdin:
            store.set("url", url)
        if args.auto:
            store.set("auto", args.auto)
    if key_action:
        if args.forget_token:
            keychain(store, "remove")
        else:
            if args.token and not sys.stdin.isatty():
                raise Problem("Use --token-stdin para ler a credencial de um pipe.", 2)
            if args.token_stdin:
                token = sys.stdin.buffer.read(2052).decode("ascii").strip()
            else:
                with warnings.catch_warnings():
                    warnings.simplefilter("error", getpass.GetPassWarning)
                    try:
                        token = getpass.getpass("Token do dispositivo: ").strip()
                    except getpass.GetPassWarning:
                        raise Problem("Não foi possível ocultar a entrada do token.") from None
            keychain(store, "save", token)
        with store.write():
            store.set("keychain", int(not args.forget_token))


def configuration(store):
    return {"url": endpoint(store), "auto": automatic(store),
            "credential": ("environment" if "NOTA_TOKEN" in os.environ else
                           "keychain" if store.get("keychain") == "1" else None),
            "database": str(store.path)}


def report(store, args, stats=None):
    try:
        data = configuration(store)
    except Problem as exc:
        if args.cmd != "status":
            raise
        data = {"url": store.get("url"), "auto": False, "credential": None,
                "database": str(store.path), "configurationError": str(exc)}
        message(str(exc), 0, args.json)
    if args.cmd != "config":
        data.update(store.status())
    if stats:
        data.update(stats)
    if args.json:
        output(data)
        return
    if args.cmd in ("config", "status"):
        source = {"environment": "NOTA_TOKEN", "keychain": "Chaves do Mac", None: "ausente"}
        print("Banco local      ", data["database"])
        print("Servidor         ", data["url"] or "não configurado")
        print("Credencial       ", source[data["credential"]])
        print("Sincronização    ", "automática" if data["auto"] else "manual")
    if args.cmd != "config":
        if stats:
            print(f"Operações enviadas {stats['sent']} · Revisões lidas {stats['received']}")
            if stats.get("media"):
                print(f"Áudios enviados ao VPS {stats['media']}")
            if stats.get("mediaError"):
                print("Áudio não enviado:", stats["mediaError"], "Tentaremos na próxima sincronização.")
        print(f"Notas {data['active']} · Lixeira {data['trash']} · "
              f"Pendências {data['pending']} · Conflitos {data['conflicts']}")
        print("Última sincronização completa", data["lastSync"] or "ainda não realizada")
        if data["conflicts"]:
            print("Compare as cópias com ‘nota conflicts’ e escolha com ‘nota resolve’.")


def opportunistic(store, args):
    if args.offline:
        return
    try:
        if not automatic(store) or not endpoint(store):
            return
        if "NOTA_TOKEN" not in os.environ and store.get("keychain") != "1":
            return
        run_sync(1.5)
    except Problem as exc:
        message("A cópia local está disponível. " + str(exc), 0, args.json)


def display_list(store, args):
    rows = store.listing(getattr(args, "trash", False), getattr(args, "query", None),
                         args.cmd == "conflicts")
    if args.json:
        output(list(rows))
        return
    import nota_meta
    category = getattr(args, "categoria", None)
    if category:
        rows = [note for note in rows if nota_meta.same_category(note["body"], category)]
    if args.cmd == "list":
        # Pela criação: editar ou resumir uma nota não muda o lugar dela na lista.
        rows = sorted(rows, key=nota_meta.created, reverse=True)
    found = False
    for note in rows:
        found = True
        state = "!" if note["conflictOf"] else "*" if note["pending"] else " "
        mark = (("✓" if nota_meta.get(note["body"], "concluida") else "☐")
                if nota_meta.get(note["body"], "categoria") == "tarefa" else " ")
        moment = nota_meta.created(note).astimezone().strftime("%d/%m %H:%M")
        print(f"{note['id'][:8]} {state}{mark} {moment}  " + safe(note["displayTitle"]))
        line = nota_meta.get(note["body"], "linha")
        if line:
            print(" " * 25 + safe(line))
        if args.cmd == "conflicts":
            print("            Original", note["conflictOf"])
    if not found:
        print({"search": "Nenhuma correspondência.", "conflicts": "Nenhum conflito."}.get(
            args.cmd, "Lixeira vazia." if getattr(args, "trash", False)
            else "Nenhuma nota. Crie uma com ‘nota new’."))


def show(store, args, note):
    if args.cmd == "history":
        result = store.history(note["id"], args.version)
        if args.json:
            output(result)
        elif args.version is not None:
            print_markdown(result["body"])
        else:
            labels = {"local": "local", "remote": "servidor", "conflict": "conflito"}
            for row in result:
                print(row["version"], row["updatedAt"], labels[row["source"]],
                      "lixeira" if row["deleted"] else "", safe(row["title"]))
    elif args.cmd == "show":
        if args.json:
            output(note)
        else:
            import nota_meta
            pairs, body = nota_meta.split(note["body"])
            found = nota_meta.parts(note["body"])
            if args.transcricao and found:
                body = found[1]
            elif not sys.stdout.isatty():
                # Em pipes e scripts, o Markdown sai exatamente como está guardado.
                body = note["body"]
            elif pairs:
                known = dict(pairs)
                header = " · ".join(x for x in (known.get("categoria", "").capitalize(), known.get("linha")) if x)
                if header:
                    print(safe(header))
                    print()
            print_markdown(body)
    else:
        heading = " ".join(note["title"].splitlines())
        markdown = ("# " + heading + "\n\n" if note["title"] else "") + note["body"]
        if args.output:
            try:
                with args.output.open("xb") as file:
                    file.write(markdown.encode("utf-8"))
            except FileExistsError:
                raise Problem("O arquivo já existe. Escolha outro nome.") from None
            if args.json:
                output({"path": str(args.output)})
            else:
                print("Exportada para", args.output)
        elif args.json:
            output({"markdown": markdown})
        else:
            print_markdown(markdown)


def resolve(store, args, copy, editor):
    if not copy["conflictOf"]:
        raise Problem("Informe o ID da cópia exibida por ‘nota conflicts’.", 2)
    original = store.find(copy["conflictOf"])
    body = None
    if args.use == "editor":
        tag = str(uuid.uuid4())[:8]
        left = f"<<<<<<< Cópia local [{tag}]"
        middle = f"======= [{tag}]"
        right = f">>>>>>> Original [{tag}]"
        template = f"{left}\n{copy['body']}\n{middle}\n{original['body']}\n{right}\n"
        body = editor(template)
        if body is None or not body.strip() or body == template:
            return None, False
        if any(mark in body for mark in (left, middle, right)):
            raise Problem("Remova os três marcadores no editor. O conflito foi preservado.", 3)
    return store.resolve(copy, original, args.use, body)


def modify(store, args, editor):
    if args.cmd == "new":
        use_stdin = args.stdin or (not args.editor and not args.text and not sys.stdin.isatty())
        if args.text and not args.editor:
            body = " ".join(args.text)
        else:
            body = read_text(sys.stdin.buffer) if use_stdin else editor(" ".join(args.text))
        if body is None or not body.strip():
            return None, False
        return store.new(args.title or "", body), False

    note = store.find(args.id)
    if args.cmd == "resolve":
        return resolve(store, args, note, editor)
    if note["conflictOf"] and args.cmd != "edit":
        raise Problem("Escolha o destino da cópia com ‘nota resolve’.", 3)
    title, body, deleted = note["title"], note["body"], note["deleted"]
    if args.cmd == "edit":
        if deleted:
            raise Problem("A nota está na lixeira. Restaure com ‘nota restore ID’.")
        if args.title is not None:
            title = args.title
        if args.stdin:
            body = read_text(sys.stdin.buffer)
        elif args.title is None or args.editor:
            body = editor(body)
        if body is None or not body.strip():
            return None, False
    elif args.cmd == "delete" and not deleted:
        if not args.yes:
            if not sys.stdin.isatty():
                raise Problem("Confirme a exclusão com --yes.", 2)
            print(f"Mover {note['id'][:8]} para a lixeira? [s/N] ", end="", flush=True, file=sys.stderr)
            if sys.stdin.readline().strip().casefold() not in ("s", "sim"):
                return None, False
        deleted = True
    elif args.cmd == "restore":
        if args.version is not None:
            version = store.history(note["id"], args.version)
            title, body = version["title"], version["body"]
        deleted = False
    if (title, body, deleted) == (note["title"], note["body"], note["deleted"]):
        return None, False
    return store.change(note, title, body, deleted)


def finish(store, args, note):
    """Sincroniza se possível e mostra a nota criada pelos comandos simples."""
    opportunistic(store, args)
    note = store.find(note["id"])
    if args.json:
        output(note)
        return
    title = note["title"] or "Sem título"
    print(safe(title), f"({note['id'][:8]})")
    import nota_meta
    found = nota_meta.parts(note["body"])
    print(safe(found[0] if found else nota_meta.content(note["body"]), True))


def execute(store, args):
    if args.cmd == "mcp":
        import nota_mcp
        store.close()
        nota_mcp.serve()
        return
    if args.cmd == "categoria":
        import nota_meta
        note = store.find(args.id)
        if note["deleted"] or note["conflictOf"]:
            raise Problem("Restaure a nota ou resolva o conflito antes de alterá-la.", 3)
        try:
            value = nota_meta.category_name(args.valor)
        except ValueError:
            raise Problem("Categoria inválida: até 40 caracteres, sem ‘:’ nem ‘#’.", 2) from None
        body = nota_meta.update(note["body"], created=nota_meta.stamp(nota_meta.created(note)), categoria=value)
        if value == "tarefa":
            body = nota_meta.convert_tasks(body)
        if body != note["body"]:
            store.change(note, note["title"], body, False)
            opportunistic(store, args)
        print(safe(note["displayTitle"]), "·", args.valor.capitalize())
        return
    if args.cmd == "categorias":
        import nota_meta
        found = nota_meta.categories(store.listing())
        if args.json:
            output([{"nome": name, "notas": count} for name, count in found])
        else:
            for name, count in found:
                print(f"{count:>4}  {safe(name)}")
        return
    if args.cmd in ("concluir", "marcar"):
        import nota_meta
        note = store.find(args.id)
        if note["deleted"] or note["conflictOf"]:
            raise Problem("Restaure a nota ou resolva o conflito antes de alterá-la.", 3)
        body = note["body"]
        if args.cmd == "concluir":
            body = nota_meta.finish(body, not args.desfazer)
        else:
            try:
                for number in args.itens:
                    body = nota_meta.toggle(body, number, False if args.desmarcar else None)
            except IndexError as exc:
                raise Problem(f"Item {exc.args[0]} não existe. Veja os números com ‘nota marcar ID’.", 2) from None
        if body != note["body"]:
            store.change(note, note["title"], body, False)
            opportunistic(store, args)
        note = store.find(note["id"])
        if args.json:
            output(dict(note, tarefas=[{"n": i, "feito": d, "texto": t}
                                       for i, (d, t) in enumerate(nota_meta.tasks(note["body"]), 1)]))
            return
        done = bool(nota_meta.get(note["body"], "concluida"))
        print(safe(note["displayTitle"]), "· Concluída" if done else "· Pendente")
        for index, (state, text) in enumerate(nota_meta.tasks(note["body"]), 1):
            print(f"{index:>3}. [{'x' if state else ' '}] {safe(text)}")
        return
    if args.cmd == "exportar":
        import nota_export
        import nota_meta
        import nota_quick
        if args.ids:
            notes = [store.find(identifier) for identifier in args.ids]
        else:
            notes = [n for n in store.listing() if not n["conflictOf"]]
        if args.categoria:
            notes = [n for n in notes if nota_meta.same_category(n["body"], args.categoria)]
        if not notes:
            raise Problem("Nenhuma nota para exportar.", 2)
        notes.sort(key=nota_meta.created)
        target = args.output or Path(f"Notas {nota_meta.created(notes[-1]).astimezone():%Y-%m-%d}.zip")
        try:
            count = nota_export.archive(notes, target, nota_quick.audio_files)
        except FileExistsError:
            raise Problem("O arquivo já existe. Escolha outro nome com -o.", 2) from None
        if args.json:
            output({"path": str(target), "notes": count})
        else:
            print(f"{count} nota(s) exportada(s) para {target}")
        return
    if args.cmd in ("gravar", "audio"):
        import nota_quick
        target = store.find(args.nota)["id"] if args.nota else None
        path = nota_quick.record() if args.cmd == "gravar" else args.file
        if path is None:
            return
        if args.cmd == "audio" and not path.is_file():
            raise Problem("Arquivo de áudio não encontrado.", 2)
        print("Transcrevendo…", file=sys.stderr)
        try:
            if target:
                note = nota_quick.append(store, target, path)
            else:
                note = nota_quick.voice(store, path, title=getattr(args, "title", ""))
        finally:
            if args.cmd == "gravar" and path.exists():
                path.unlink()
        if note is None:
            print("Nenhuma fala detectada. Nada foi salvo.", file=sys.stderr)
            return
        finish(store, args, note)
        return
    if args.cmd == "ouvir":
        import nota_quick
        nota_quick.play(store.find(args.id)["id"])
        return
    if args.cmd == "resumir":
        import nota_quick
        finish(store, args, nota_quick.summarize(store, store.find(args.id)["id"]))
        return
    if args.cmd == "summarize":
        from nota_summary import execute_summary
        result = execute_summary(store, args)
        if args.json:
            output(result)
        elif "summary" in result:
            print(safe(result["title"]))
            print(safe(result["summary"], True))
            print("Confira o texto. Use --accept para aplicar ou --discard para descartar.")
        else:
            print("Proposta descartada." if args.discard else "Resumo salvo. A transcrição integral foi preservada.")
    elif args.cmd == "transcribe":
        from nota_voice import transcribe
        body = transcribe(args.audio, args.model, args.whisper, args.timeout)
        if not args.save:
            if args.json:
                output({"transcript": body, "saved": False})
            else:
                print_markdown(body)
            return
        note = store.new(args.title, body)
        if args.json:
            output(note)
        else:
            print(note["id"], "· Salvo localmente.")
    elif args.cmd == "sync":
        if args.offline or not (1 <= args.timeout <= 600):
            raise Problem("Use ‘nota sync’ sem --offline, com prazo de 1 a 600 segundos.", 2)
        stats = run_sync(args.timeout)
        report(store, args, stats)
        if store.status()["conflicts"]:
            raise Problem("Há conflitos preservados. Consulte ‘nota conflicts’.", 3)
    elif args.cmd in ("status", "config"):
        if args.cmd == "config":
            settings(store, args)
        report(store, args)
    elif args.cmd in ("list", "search", "conflicts"):
        if args.cmd == "list":
            opportunistic(store, args)
        display_list(store, args)
    elif args.cmd in ("show", "history", "export"):
        show(store, args, store.find(args.id))
    else:
        with editing() as editor:
            note, conflict = modify(store, args, editor)
        if note is None:
            if args.json:
                output({"changed": False})
            else:
                print("Nenhuma alteração.")
            return
        if not note["conflictOf"]:
            saved_version = note["version"]
            opportunistic(store, args)
            note = store.find(note["id"])
            saved_copy = next((item for item in store.listing(conflicts=True)
                               if item["conflictOf"] == note["id"]
                               and item["version"] > saved_version
                               and item["conflictReason"] == "server"), None)
            if saved_copy:
                note = saved_copy
                conflict = True
        if args.json:
            output(note)
        else:
            state = ("Cópia local" if note["conflictOf"] else "Salvo localmente"
                     if note["pending"] else "Sincronizado")
            print(note["id"], "·", state)
        if conflict:
            raise Problem("A nota mudou durante a operação. Versões preservadas em ‘nota conflicts’.", 3)


def main(argv=None):
    os.umask(0o077)
    if argv is None:
        argv = sys.argv[1:]
    for stream in (sys.stdout, sys.stderr):
        if not stream.isatty() and hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    try:
        args = parse(argv)
        with closing(Store(home())) as store:
            execute(store, args)
        return 0
    except Problem as exc:
        error, code = str(exc), exc.code
    except (EOFError, KeyboardInterrupt):
        error, code = "Operação interrompida. Confira o estado com ‘nota status’.", 1
    except (OSError, sqlite3.Error, UnicodeError):
        error, code = "Falha local. Confira permissões, espaço livre e codificação UTF-8.", 1
    message(error, code, "--json" in argv)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
