"""Transcrição local por whisper.cpp instalado pelo usuário."""

import array
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import wave

from nota_store import BODY_LIMIT, Problem

PROMPT = "Nota pessoal ditada em português do Brasil, com pontuação."
# Frases que o Whisper inventa em trechos silenciosos (legendas de vídeos do treino).
PHANTOMS = {"legendas pela comunidade amara.org", "legendado pela comunidade amara.org",
            "obrigado por assistir", "obrigada por assistir", "inscreva-se no canal"}
MODEL_ORDER = ("large-v3-turbo", "large", "medium", "small", "base")


class NoSpeech(Problem):
    """O áudio não tem fala reconhecível."""


def clean(text):
    lines = []
    for raw in text.splitlines():
        line = " ".join(raw.split())
        key = line.lower().strip(" .,!?;:…-—\"'")
        if (not key or key in PHANTOMS or (line[:1] in "[(" and line[-1:] in "])")
                or (key.startswith(("legenda", "legendas", "legendado", "legendagem")) and " por " in key)):
            continue
        lines.append(line)
    return "\n".join(lines)


def decode(audio, folder):
    """Converte para WAV 16 kHz mono com ffmpeg, se houver, e mede o volume.
    Mesmo critério do iPhone: pico abaixo de 1% ou RMS abaixo de 0,15% é silêncio.
    Sem ffmpeg, entrega o arquivo original ao Whisper e não decide sobre silêncio."""
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        return audio, False
    try:
        result = subprocess.run([ffmpeg, "-nostdin", "-loglevel", "error", "-i", str(audio), "-ac", "1",
                                 "-ar", "16000", "-f", "s16le", "-"], stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=600)
    except (OSError, subprocess.TimeoutExpired):
        return audio, False
    if result.returncode:
        return audio, False
    pcm = result.stdout[:len(result.stdout) // 2 * 2]
    samples = array.array("h")
    samples.frombytes(pcm)
    if sys.byteorder == "big":
        samples.byteswap()
    if not samples:
        return audio, True
    peak = max(abs(value) for value in samples) / 32768
    rms = (sum(value * value for value in samples) / len(samples)) ** 0.5 / 32768
    path = Path(folder) / "entrada.wav"
    with wave.open(str(path), "wb") as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(16000)
        output.writeframes(samples.tobytes() if sys.byteorder == "little" else pcm)
    return path, peak < 0.01 or rms < 0.0015


def model_folders():
    folders = []
    if os.environ.get("NOTA_MODELS"):
        folders.append(Path(os.environ["NOTA_MODELS"]))
    folders.append(Path.home() / ".local" / "share" / "nota-models")
    folders.append(Path.home() / "Library" / "Application Support" / "NotaModels")
    if os.environ.get("XDG_DATA_HOME"):
        folders.append(Path(os.environ["XDG_DATA_HOME"]) / "nota-models")
    if os.environ.get("LOCALAPPDATA"):
        folders.append(Path(os.environ["LOCALAPPDATA"]) / "NotaModels")
    return folders


def find_model():
    """Modelo Whisper local: NOTA_WHISPER_MODEL ou o melhor ggml-*.bin das pastas de modelos."""
    if os.environ.get("NOTA_WHISPER_MODEL"):
        return Path(os.environ["NOTA_WHISPER_MODEL"])
    found = [path for folder in model_folders() if folder.is_dir()
             for path in sorted(folder.glob("ggml-*.bin")) if ".en" not in path.name]
    for name in MODEL_ORDER:
        for path in found:
            if name in path.name:
                return path
    if found:
        return found[0]
    raise Problem("Nenhum modelo Whisper encontrado. Coloque um ggml-*.bin em "
                  "~/.local/share/nota-models ou defina NOTA_WHISPER_MODEL.", 2)


def transcribe(audio, model=None, executable="whisper-cli", timeout=600):
    audio = audio.expanduser().resolve()
    model = (model or find_model()).expanduser().resolve()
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
        source, quiet = decode(audio, directory)
        if quiet:
            raise NoSpeech("Nenhuma fala detectada.")
        command = [binary, "-m", str(model), "-f", str(source), "-l", "pt",
                   "--prompt", PROMPT, "-sns", "-otxt", "-of", str(output), "-np"]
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
        text = clean(data.decode("utf-8")).strip()
        if "\0" in text:
            raise Problem("Nenhuma transcrição válida. O áudio original está preservado.")
        if not text:
            raise NoSpeech("Nenhuma fala detectada.")
        return text
