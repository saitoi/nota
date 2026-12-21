"""Comandos simples: gravar, transcrever, resumir e ouvir, como no iPhone."""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import uuid

from nota_store import Problem, home


def audio_folder():
    folder = home() / "audio"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    return folder


def audio_file(note_id):
    for path in audio_files(note_id):
        return path
    return None


def audio_files(note_id):
    """Áudio da nota e dos acréscimos, em ordem de gravação."""
    return sorted(audio_folder().glob(note_id + ".*")) + sorted(audio_folder().glob(note_id + "-*.*"))


def microphone():
    """Argumentos de entrada do ffmpeg para o microfone padrão do sistema."""
    if os.environ.get("NOTA_MIC"):
        source = os.environ["NOTA_MIC"]
    elif sys.platform == "darwin":
        source = ":default"
    elif os.name == "nt":
        raise Problem("No Windows, defina NOTA_MIC com o nome do microfone "
                      "(veja ‘ffmpeg -list_devices true -f dshow -i dummy’).", 2)
    else:
        source = "default"
    kind = "avfoundation" if sys.platform == "darwin" else "dshow" if os.name == "nt" else "pulse"
    if os.name == "nt" and not source.startswith("audio="):
        source = "audio=" + source
    return ["-f", kind, "-i", source]


def record():
    """Grava até Enter. Ctrl+C descarta. Devolve o arquivo WAV 16 kHz ou None."""
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        raise Problem("Instale o ffmpeg para gravar pelo microfone (brew install ffmpeg).", 2)
    if not sys.stdin.isatty():
        raise Problem("A gravação precisa de um terminal. Para um arquivo, use ‘nota audio ARQUIVO’.", 2)
    path = audio_folder() / f"gravando-{uuid.uuid4()}.wav"
    command = [ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", *microphone(),
               "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(path)]
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stderr=subprocess.PIPE)
    started = time.monotonic()
    print("● Gravando. Enter para parar, Ctrl+C para descartar.", file=sys.stderr)
    try:
        if os.name == "nt":
            input()
        else:
            import select
            while True:
                if process.poll() is not None:
                    break
                ready, _, _ = select.select([sys.stdin], [], [], 0.5)
                elapsed = int(time.monotonic() - started)
                print(f"\r  {elapsed // 60:02d}:{elapsed % 60:02d} ", end="", file=sys.stderr, flush=True)
                if ready:
                    sys.stdin.readline()
                    break
            print(file=sys.stderr)
    except KeyboardInterrupt:
        stop(process)
        path.unlink(missing_ok=True)
        print("\nGravação descartada.", file=sys.stderr)
        return None
    stop(process)
    if process.returncode not in (0, 255, -signal.SIGINT) or not path.is_file() or path.stat().st_size < 2000:
        error = process.stderr.read().decode("utf-8", "replace").strip() if process.stderr else ""
        path.unlink(missing_ok=True)
        hint = " Permita o microfone para o Terminal em Ajustes do Sistema › Privacidade." \
            if sys.platform == "darwin" else ""
        raise Problem("Não foi possível gravar." + hint + (f" ({error[:200]})" if error else ""))
    return path


def stop(process):
    if process.poll() is None:
        process.send_signal(signal.CTRL_C_EVENT if os.name == "nt" else signal.SIGINT)
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def play(note_id):
    paths = audio_files(note_id)
    if not paths:
        raise Problem("Esta nota não tem áudio neste computador.")
    for player in (["afplay"], ["ffplay", "-nodisp", "-autoexit", "-loglevel", "error"], ["aplay", "-q"]):
        if shutil.which(player[0]):
            try:
                for path in paths:
                    subprocess.run(player + [str(path)], stdin=subprocess.DEVNULL)
            except KeyboardInterrupt:
                pass
            return
    path = paths[0]
    raise Problem(f"Nenhum reprodutor encontrado. O áudio está em {path}.")


def engines():
    """Motores locais de resumo, na ordem de preferência. Nunca usa rede."""
    choices = []
    if sys.platform == "darwin":
        choices.append(("apple", None))
    gguf = os.environ.get("NOTA_SUMMARY_MODEL")
    if not gguf:
        from nota_voice import model_folders
        gguf = next((str(path) for folder in model_folders() if folder.is_dir()
                     for path in sorted(folder.glob("*.gguf"))), None)
    if gguf:
        choices.append(("llama", Path(gguf)))
    return choices


def summarize(store, note_id, quiet=False):
    """Gera título e resumo locais e aplica direto. O título digitado é preservado."""
    from nota_summary import generate
    note = store.find(note_id)
    if note["deleted"] or note["conflictOf"]:
        raise Problem("Restaure a nota ou resolva o conflito antes de resumir.", 3)
    import nota_meta
    source = nota_meta.source(note["body"])
    problem = Problem("Nenhum motor de resumo local disponível. Veja docs/Modelos-locais.md.", 2)
    for backend, model in engines():
        try:
            title, text, line, category = generate(source, backend, model, details=True)
            break
        except Problem as exc:
            problem = exc
    else:
        if quiet:
            return note
        raise problem
    with store.write():
        current = store.find(note_id)
        if current["version"] != note["version"]:
            raise Problem("A nota mudou durante o resumo. Gere de novo com ‘nota resumir’.", 3)
        pairs = dict(nota_meta.split(current["body"])[0])
        body = nota_meta.join(list(nota_meta.split(current["body"])[0]), nota_meta.HEAD + text + nota_meta.DIVIDER + source)
        # A categoria escolhida pela pessoa prevalece; a linha-resumo acompanha o novo resumo.
        body = nota_meta.update(body, created=nota_meta.stamp(nota_meta.created(current)),
                                categoria=pairs.get("categoria") or category, linha=line or pairs.get("linha"))
        if nota_meta.get(body, "categoria") == "tarefa":
            body = nota_meta.convert_tasks(body)
        return store._save(dict(current, title=current["title"].strip() or title, body=body), "local", True)


def append(store, note_id, audio):
    """Acrescenta um trecho falado ao fim da nota e os itens novos ao fim do resumo."""
    import nota_meta
    from nota_summary import generate
    from nota_voice import NoSpeech, transcribe
    note = store.find(note_id)
    if note["deleted"] or note["conflictOf"]:
        raise Problem("Restaure a nota ou resolva o conflito antes de acrescentar.", 3)
    try:
        text = transcribe(audio).strip()
    except NoSpeech:
        return None
    items = None
    if nota_meta.parts(note["body"]):
        print("Resumindo o trecho novo…", file=sys.stderr)
        for backend, model in engines():
            try:
                items = generate(text, backend, model)[1]
                break
            except Problem:
                continue
    with store.write():
        current = store.find(note_id)
        pairs, rest = nota_meta.split(current["body"])
        found = nota_meta.parts(current["body"])
        if found:
            summary, transcript = found
            if items:
                summary = summary.rstrip() + "\n" + nota_meta.bullets(items)
            rest = nota_meta.HEAD + summary + nota_meta.DIVIDER + transcript.rstrip() + "\n\n" + text
        else:
            rest = (rest.rstrip() + "\n\n" + text) if rest.strip() else text
        saved = store._save(dict(current, body=nota_meta.join(pairs, rest)), "local", True)
    target = audio_folder() / f"{note_id}-{int(time.time())}{audio.suffix or '.wav'}"
    shutil.copy2(audio, target)
    if not found:
        return summarize(store, note_id, quiet=True)
    return saved


def voice(store, audio, keep=True, title=""):
    """Transcreve, cria a nota já confirmada, resume e guarda o áudio ao lado do banco."""
    from nota_voice import NoSpeech, transcribe
    try:
        text = transcribe(audio)
    except NoSpeech:
        return None
    note = store.new(title, text)
    if keep:
        target = audio_folder() / (note["id"] + (audio.suffix or ".wav"))
        if audio.parent == audio_folder():
            audio.rename(target)
        else:
            shutil.copy2(audio, target)
    print("Resumindo…", file=sys.stderr)
    try:
        note = summarize(store, note["id"], quiet=True)
    except Problem:
        pass
    return note
