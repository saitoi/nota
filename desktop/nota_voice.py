"""Transcrição local por whisper.cpp instalado pelo usuário."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from nota_store import BODY_LIMIT, Problem


def transcribe(audio, model, executable="whisper-cli", timeout=600):
    audio = audio.expanduser().resolve()
    model = model.expanduser().resolve()
    if not audio.is_file() or not model.is_file():
        raise Problem("Informe um áudio existente e um modelo Whisper multilíngue local.", 2)
    if not 1 <= timeout <= 7200:
        raise Problem("Use um prazo entre 1 e 7200 segundos.", 2)
    binary = shutil.which(executable)
    if binary is None and executable == "whisper-cli":
        installed = Path.home() / ".local" / "share" / "nota-whisper" / "bin" / "whisper-cli"
        if installed.is_file() and os.access(installed, os.X_OK):
            binary = str(installed)
    if binary is None:
        raise Problem("Instale whisper.cpp e informe o executável com --whisper.", 2)
    environment = {key: value for key, value in os.environ.items() if not key.startswith("NOTA_")}
    with tempfile.TemporaryDirectory(prefix="nota-voz-") as directory:
        output = Path(directory) / "transcricao"
        command = [binary, "-m", str(model), "-f", str(audio), "-l", "pt",
                   "-otxt", "-of", str(output), "-np"]
        try:
            result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL, timeout=timeout, env=environment)
        except subprocess.TimeoutExpired:
            raise Problem("A transcrição excedeu o prazo. O áudio original está preservado.") from None
        except OSError:
            raise Problem("Não foi possível executar o Whisper local.") from None
        transcript = output.with_suffix(".txt")
        if result.returncode or not transcript.is_file():
            raise Problem("O Whisper não concluiu a transcrição. Confira o modelo e o formato do áudio.")
        with transcript.open("rb") as stream:
            data = stream.read(BODY_LIMIT + 1)
        if len(data) > BODY_LIMIT:
            raise Problem("A transcrição excede 1 MiB. Divida o áudio e tente novamente.")
        text = data.decode("utf-8").strip()
        if not text or "\0" in text:
            raise Problem("Nenhuma transcrição válida. O áudio original está preservado.")
        return text
